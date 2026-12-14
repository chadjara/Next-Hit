#!/usr/bin/env bash
set -euo pipefail
umask 077

for name in CLOUDFLARE_ACCOUNT_ID CLOUDFLARE_API_TOKEN AUTH_PEPPER; do
  if [[ -z "${!name:-}" ]]; then
    printf 'Missing Cloudflare deployment setting: %s\n' "$name" >&2
    exit 1
  fi
done
if [[ ${#AUTH_PEPPER} -lt 32 ]]; then
  echo 'NEXT_HIT_AUTH_PEPPER must contain at least 32 characters.' >&2
  exit 1
fi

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
secrets_file=$(mktemp --suffix=.json)
database_list=$(mktemp)
trap 'rm -f "$config" "$secrets_file" "$database_list"' EXIT

find_database() {
  npx --no-install wrangler d1 list --json > "$database_list"
  node --input-type=module - "$database_list" "$database" <<'JS'
import { readFileSync } from "node:fs";
const [, , path, name] = process.argv;
const databases = JSON.parse(readFileSync(path, "utf8"));
const database = databases.find(entry => entry.name === name);
if (database && !database.uuid) throw new Error("D1 database ID is missing.");
if (database) process.stdout.write(database.uuid);
JS
}

database_id=$(find_database)
if [[ -z "$database_id" ]]; then
  npx --no-install wrangler d1 create "$database"
  database_id=$(find_database)
fi
if [[ ! "$database_id" =~ ^[0-9a-fA-F-]{36}$ ]]; then
  echo 'D1 database ID could not be resolved.' >&2
  exit 1
fi

node --input-type=module - "$config" "$secrets_file" "$database_id" "$hostname" <<'JS'
import { readFileSync, writeFileSync } from "node:fs";
const [, , path, secretsPath, databaseID, hostname] = process.argv;
const config = JSON.parse(readFileSync("wrangler.jsonc", "utf8"));
config.d1_databases[0].database_id = databaseID;
if (process.env.APPLE_TEAM_ID) config.vars.APPLE_TEAM_ID = process.env.APPLE_TEAM_ID;
config.vars.PUBLIC_ORIGIN = "https://" + hostname;
config.routes = [{ pattern: hostname, custom_domain: true }];
writeFileSync(path, JSON.stringify(config));
writeFileSync(secretsPath, JSON.stringify({ AUTH_PEPPER: process.env.AUTH_PEPPER }));
JS

npx --no-install wrangler d1 migrations apply DB --remote --config "$config"
npx --no-install wrangler deploy --config "$config" --secrets-file "$secrets_file"
curl --fail --silent --show-error --retry 8 --retry-all-errors --retry-delay 5 \
  --max-time 15 "https://$hostname/" > /dev/null
