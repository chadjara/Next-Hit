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
import { createHash } from "node:crypto";
const sha = value => createHash("sha256").update(value).digest("hex");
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
if (sha(databaseID) !== "d09ff7b5f09f3e74971a6570a370079127b4e209c5332f5ed9c068d4dae9b64a") throw Error("Live database changed; stop before deployment.");
config.d1_databases[0].database_id = databaseID;
for (const key of ['EVENT_REQUEST_CAP','GUEST_RATE_PER_MINUTE']) {
  const value=bindings.find(b=>b.type==='plain_text'&&b.name===key)?.text;
  if (!/^\d+$/.test(value ?? "")) throw Error("Existing request budget is unavailable.");
  config.vars[key]=value;
}
const deployments=await read('/workers/scripts/'+name+'/deployments');
const latest=deployments.deployments?.[0];
if(latest?.versions?.length!==1 || sha(latest.versions[0].version_id)!=="bf7ee65598863c513b0a0a43d49ebd2cc01039d37a8fa8a795a4e715e7c23aa4") throw Error("Live version changed; review before deploying.");
if (process.env.APPLE_TEAM_ID) config.vars.APPLE_TEAM_ID = process.env.APPLE_TEAM_ID;
config.vars.PUBLIC_ORIGIN = "https://" + hostname;
config.routes = [{ pattern: hostname, custom_domain: true }];
writeFileSync(path, JSON.stringify(config));
console.log('Verified Next Hit database and encrypted Worker bindings.');
JS

npx --no-install wrangler d1 time-travel info DB --config "$config" --json > /dev/null
printf 'Verified D1 point-in-time recovery before migration at %s\n' "$(date -u +%FT%TZ)"
# Upload a non-active version first; Cloudflare validates bindings against the existing account.
# No new paid plan, new Worker/database, route, secret, or permission is provisioned.
log=$(mktemp)
trap 'rm -f "$config" "$log"' EXIT
NO_COLOR=1 npx --no-install wrangler versions upload --config "$config" --keep-vars --tag "ten-day-invites-${GITHUB_RUN_ID}" --message "Ten-day invite and previously verified security safeguards" | tee "$log"
version=$(sed -nE 's/^Worker Version ID: ([0-9a-f-]{36})$/\1/p' "$log" | tail -1)
[[ "$version" =~ ^[0-9a-f-]{36}$ ]] || { echo 'Version ID not confirmed; stop before applying migrations.' >&2; exit 1; }
printf 'Cloudflare accepted inactive version %s on the existing account\n' "$version"
# All migrations add tables, columns or indexes. Do not replace or wipe the database.
npx --no-install wrangler d1 migrations apply DB --remote --config "$config"
npx --no-install wrangler versions deploy "$version@100%" --config "$config" --yes --message "Enable ten-day invite windows" 
printf 'ACTIVE_WORKER_VERSION=%s\n' "$version"
curl --fail --silent --show-error --retry 8 --retry-all-errors --retry-delay 5 \
  --max-time 15 "https://$hostname/" > /dev/null
# Only an isolated synthetic account and its event are touched. No email requested.
node --input-type=module <<'JS'
import assert from 'node:assert/strict';
import {randomUUID,randomBytes} from 'node:crypto';
const origin='https://nexthit.cjaratech.com';
const email='duration-check-'+randomUUID()+'@example.invalid';
const password=randomBytes(24).toString('base64url');
async function req(path,method,body,token,expected) {
 const r=await fetch(origin+'/api/'+path,{method,headers:{'Content-Type':'application/json',...(token?{Authorization:'Bearer '+token}:{})},body:body===undefined?undefined:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(15000)});
 const data=await r.json();
 assert.equal(r.status,expected,'Unexpected status for '+path);
 return data;
}
const account=await req('dj/account/register','POST',{email,password},null,201);
try {
 const draft=await req('dj/events','POST',{name:'Synthetic ten-day invite check',duration:240},account.token,201);
 assert.equal(draft.duration,240); assert.equal(draft.closesAt,null);
 const before=Date.now();
 const opened=await req('dj/events/'+draft.id+'/open','POST',{},account.token,200);
 assert.equal(opened.duration,240); assert.ok(Math.abs(Date.parse(opened.closesAt)-before-240*3600000)<30000);
 const link=new URL(draft.guestURL);
 assert.equal(link.origin,origin);
 await req('guest/'+link.pathname.split('/').at(-1),'POST',{title:'Synthetic check',submissionId:randomUUID()},null,201);
 const queue=await req('dj/events/'+draft.id+'/queue','GET',undefined,account.token,200);
 assert.equal(queue.songs.length,1);
 console.log('LIVE_TEN_DAY_INVITE_SMOKE=PASS');
} finally {
 await req('dj/account/delete','POST',{password},account.token,200);
 console.log('Synthetic test account and its invite removed.');
}
JS
