#!/usr/bin/env bash
set -euo pipefail
umask 077

for name in CLOUDFLARE_ACCOUNT_ID CLOUDFLARE_API_TOKEN; do
  if [[ -z "${!name:-}" ]]; then
    printf 'Missing Cloudflare deployment setting: %s\n' "$name" >&2
    exit 1
  fi
done

# The Apple token issuer must match the team signing this app.
if [[ -n "${IOS_PROVISIONING_PROFILE_BASE64:-}" ]]; then
  APPLE_TEAM_ID=$(python3 - <<'PYCODE'
import base64, os, plistlib, subprocess
profile = base64.b64decode(os.environ['IOS_PROVISIONING_PROFILE_BASE64'])
data = subprocess.run(['openssl','smime','-inform','der','-verify','-noverify'], input=profile, capture_output=True, check=True).stdout
info = plistlib.loads(data)
team = info['TeamIdentifier'][0]
if info['Entitlements']['application-identifier'] != team + '.com.cjaratech.nexthit':
    raise SystemExit('Unexpected Next Hit signing team')
print(team)
PYCODE
)
  export APPLE_TEAM_ID
  unset IOS_PROVISIONING_PROFILE_BASE64
fi

database=next-hit-pilot
hostname=nexthit.cjaratech.com
config=$(mktemp --suffix=.json "$PWD/.next-hit-deploy.XXXXXX")
trap 'rm -f "$config"' EXIT

# Reuse the live database and secrets. Never create an empty replacement or rotate credentials here.
node --input-type=module - "$config" "$database" "$hostname" <<'JS'
import { readFileSync, writeFileSync } from "node:fs";
const [, , path, name, hostname] = process.argv;
const config = JSON.parse(readFileSync("wrangler.jsonc", "utf8"));
if (config.name !== name || config.d1_databases[0].database_name !== name) throw Error("Unexpected service.");
const { CLOUDFLARE_ACCOUNT_ID: account, CLOUDFLARE_API_TOKEN: token } = process.env;
const api = 'https://api.cloudflare.com/client/v4/accounts/' + account;
async function read(path) {
  const res = await fetch(api + path, {
    headers: {Authorization: 'Bearer ' + token}, signal: AbortSignal.timeout(15000), redirect: 'error'
  });
  if (!res.ok) throw Error('Cloudflare preflight failed: HTTP ' + res.status);
  const {success, result} = await res.json();
  if (!success) throw Error('Cloudflare preflight failed.');
  return result;
}
const {bindings} = await read('/workers/scripts/' + name + '/settings');
for (const key of ['AUTH_PEPPER','RESEND_API_KEY']) {
  if (!bindings.some(b => b.type === 'secret_text' && b.name === key)) throw Error('Missing encrypted ' + key);
}
const databaseID = bindings.find(b => b.type === 'd1' && b.name === 'DB')?.id;
if (!/^[0-9a-f-]{36}$/i.test(databaseID) || (await read('/d1/database/' + databaseID)).name !== name)
  throw Error('Unexpected live D1 binding.');
config.d1_databases[0].database_id = databaseID;
if (process.env.APPLE_TEAM_ID) config.vars.APPLE_TEAM_ID = process.env.APPLE_TEAM_ID;
config.vars.PUBLIC_ORIGIN = "https://" + hostname;
config.routes = [{ pattern: hostname, custom_domain: true }];
writeFileSync(path, JSON.stringify(config));
console.log('Verified Next Hit database and encrypted Worker bindings.');
JS

if [[ "${VERIFICATION_ONLY:-false}" == true ]]; then
  node scripts/check-accounts.mjs "$config"
  exit 0
fi

test -s public/catalog/20261217/manifest.json || { echo "Music catalog assets missing; run bash catalog/prepare.sh." >&2; exit 1; }
npx --no-install wrangler d1 time-travel info DB --config "$config" --json > /dev/null
printf 'Verified D1 point-in-time recovery before migration at %s\n' "$(date -u +%FT%TZ)"
npx --no-install wrangler d1 migrations apply DB --remote --config "$config"
npx --no-install wrangler deploy --config "$config" --keep-vars
curl --fail --silent --show-error --retry 8 --retry-all-errors --retry-delay 5 \
  --max-time 15 "https://$hostname/" > /dev/null
if [[ "${VERIFY_ACCOUNTS:-false}" == true ]]; then
  node scripts/check-accounts.mjs "$config"
fi
