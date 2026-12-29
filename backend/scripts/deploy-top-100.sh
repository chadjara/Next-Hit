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
if(latest?.versions?.length!==1 || Number(latest.versions[0].percentage)!==100 || latest.versions[0].version_id!=="d04f7d1b-e414-47c4-92df-38481746fbef") throw Error("Live version changed; review before deploying.");
if (process.env.APPLE_TEAM_ID) config.vars.APPLE_TEAM_ID = process.env.APPLE_TEAM_ID;
config.vars.PUBLIC_ORIGIN = "https://" + hostname;
config.routes = [{ pattern: hostname, custom_domain: true }];
writeFileSync(path, JSON.stringify(config));
console.log('Verified Next Hit database and encrypted Worker bindings.');
JS

node -e 'const m=require("./public/catalog/20261217/manifest.json");if(m.recordings!==728751||m.artists!==1548||m.files>19500||m.maxLookup>230000||m.maxSearch>1048576||Object.keys(m.collections||{}).length!==9||Object.values(m.collections).some(n=>n!==100))process.exit(1);console.log("REAL_CATALOG_VALIDATED",JSON.stringify(m))'
pending=$(NO_COLOR=1 npx --no-install wrangler d1 migrations list DB --remote --config "$config")
printf '%s\n' "$pending"
if printf '%s\n' "$pending" | grep -qE '[0-9]{4}_[a-z_]+\.sql'; then echo "Unexpected pending database migration; no schema changes authorized." >&2; exit 1; fi
printf '%s\n' "$pending" | grep -qi 'No migrations to apply' || { echo 'Could not establish migration status; stop safely.' >&2; exit 1; }
log=$(mktemp)
trap 'rm -f "$config" "$log"' EXIT
NO_COLOR=1 npx --no-install wrangler versions upload --config "$config" --keep-vars --tag "top-100-${GITHUB_RUN_ID}" --message "Verified curated metadata collections and artist favorites" | tee "$log"
version=$(sed -nE 's/^Worker Version ID: ([0-9a-f-]{36})$/\1/p' "$log" | tail -1)
[[ "$version" =~ ^[0-9a-f-]{36}$ ]] || { echo 'Version ID not confirmed; stop before deployment.' >&2; exit 1; }
printf 'Cloudflare accepted inactive version %s on the existing account\n' "$version"
npx --no-install wrangler versions deploy "$version@100%" --config "$config" --yes --message "Activate Top 100 collections" 
printf 'ACTIVE_WORKER_VERSION=%s\n' "$version"
curl --fail --silent --show-error --retry 8 --retry-all-errors --retry-delay 5 --max-time 15 "https://$hostname/catalog/20261217/manifest.json" > /dev/null
sleep 15
node --input-type=module <<'JS'
import assert from 'node:assert/strict';
import {randomUUID,randomBytes} from 'node:crypto';
const origin='https://nexthit.cjaratech.com';
const manifestResponse=await fetch(origin+'/catalog/20261217/manifest.json',{signal:AbortSignal.timeout(15000),redirect:'error'});
assert.equal(manifestResponse.status,200);
const manifest=await manifestResponse.json();
assert.equal(manifest.recordings,728751);
assert.equal(manifest.artists,1548);
assert.equal(Object.keys(manifest.collections).length,9);
assert(Object.values(manifest.collections).every(n=>n===100));
const collectionResponse=await fetch(origin+'/catalog/20261217/categories/pop.json',{signal:AbortSignal.timeout(15000),redirect:'error'});
assert.equal(collectionResponse.status,200);
const collection=await collectionResponse.json();
assert.equal(collection.length,100);
const id='f980fc14-e29b-481d-ad3a-5ed9b4ab6340';
const shardResponse=await fetch(origin+'/catalog/20261217/lookup/'+id.slice(0,3)+'.json',{signal:AbortSignal.timeout(15000),redirect:'error'});
assert.equal(shardResponse.status,200);
assert.equal(collection[0][0],id);
assert((await shardResponse.json()).some(r=>r[0]===id && r[1]==='Billie Jean' && r[2]==='Michael Jackson'));
const email='catalog-check-'+randomUUID()+'@example.invalid';
const password=randomBytes(24).toString('base64url');
async function req(path,method,body,token,expected) {
 const r=await fetch(origin+'/api/'+path,{method,headers:{'Content-Type':'application/json',...(token?{Authorization:'Bearer '+token}:{})},body:body===undefined?undefined:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(15000)});
 const data=await r.json();
 assert.equal(r.status,expected,'Unexpected status for '+method+' '+path);
 return data;
}
const account=await req('dj/account/register','POST',{email,password},null,201);
try {
 const draft=await req('dj/events','POST',{name:'Synthetic catalog verification',duration:24},account.token,201);
 const path='dj/events/'+draft.id, guestPath='guest/'+new URL(draft.guestURL).pathname.split('/').at(-1);
 const page=await fetch(draft.guestURL,{signal:AbortSignal.timeout(15000),redirect:'error'});
 assert.equal(page.status,200);assert((await page.text()).includes('browse-category'));
 await req(path+'/open','POST',{},account.token,200);
 await req(guestPath,'POST',{catalogId:id,submissionId:randomUUID()},null,201);
 await req(guestPath,'POST',{catalogId:id,submissionId:randomUUID()},null,201);
 const grouped=await req(path+'/queue','GET',undefined,account.token,200);
 assert.equal(grouped.songs.length,1);assert.equal(grouped.songs[0].count,2);assert.equal(grouped.songs[0].title,'Billie Jean');
 await req(guestPath,'POST',{catalogId:id,title:'Tampered',submissionId:randomUUID()},null,400);
 await req(guestPath,'POST',{title:'Synthetic manual request',artist:'Synthetic artist',submissionId:randomUUID()},null,201);
 assert.equal((await req(path+'/queue','GET',undefined,account.token,200)).songs.length,2);
 await req(path,'DELETE',undefined,account.token,200);
 console.log('LIVE_TOP_100_SMOKE=PASS');
} finally {
 await req('dj/account/delete','POST',{password},account.token,200);
 console.log('Synthetic test account and its invites removed.');
}
JS
