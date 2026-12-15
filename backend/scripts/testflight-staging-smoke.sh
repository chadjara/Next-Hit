#!/usr/bin/env bash
set -euo pipefail
umask 077
: "${CLOUDFLARE_ACCOUNT_ID:?Missing Cloudflare account ID}"
: "${CLOUDFLARE_API_TOKEN:?Missing Cloudflare token}"
# Fixed, distinct names; this script never reads, writes, or grants access to production data.
stage=next-hit-tf-qa
scratch=$(mktemp -d)
config=$(mktemp --suffix=.json "$PWD/.next-hit-stage.XXXXXX")
trap 'rm -rf "$scratch"; rm -f "$config"' EXIT

curl --fail --silent --show-error --max-time 15 -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
  "https://api.cloudflare.com/client/v4/accounts/$CLOUDFLARE_ACCOUNT_ID/workers/subdomain" >"$scratch/subdomain.json"
subdomain=$(node --input-type=module - "$scratch/subdomain.json" <<'JS'
import {readFileSync} from "node:fs";
const payload = JSON.parse(readFileSync(process.argv[2],"utf8"));
const name = payload.result?.subdomain;
if (!payload.success || !/^[a-z0-9-]+$/.test(name ?? "")) throw Error("The scoped token needs access to an existing workers.dev subdomain.");
process.stdout.write(name);
JS
)
origin="https://$stage.$subdomain.workers.dev"
db_id() {
  npx --no-install wrangler d1 list --json >"$scratch/db-list.json"
  node --input-type=module - "$scratch/db-list.json" "$stage" <<'JS'
import {readFileSync} from "node:fs";
const rows = JSON.parse(readFileSync(process.argv[2],"utf8"));
const database = rows.find(d => d.name === process.argv[3]);
if (database) process.stdout.write(database.uuid);
JS
}
id=$(db_id)
if [[ -z "$id" ]]; then
  npx --no-install wrangler d1 create "$stage"
  id=$(db_id)
fi
[[ "$id" =~ ^[[:xdigit:]-]{36}$ ]] || { echo 'Could not resolve isolated D1 UUID.' >&2; exit 1; }
node --input-type=module - "$config" "$stage" "$id" "$origin" "$scratch/secrets.json" <<'JS'
import {readFileSync,writeFileSync} from "node:fs";
import {randomBytes} from "node:crypto";
const [path,name,id,origin,secrets] = process.argv.slice(2);
const config = JSON.parse(readFileSync("wrangler.jsonc","utf8"));
config.name = name;
config.main = "src/staging-smoke.mjs";
config.workers_dev = true;
config.preview_urls = false;
delete config.routes;
delete config.route;
config.d1_databases = [{...config.d1_databases[0],database_name:name,database_id:id}];
config.vars = {PUBLIC_ORIGIN:origin,EVENT_REQUEST_CAP:"18",GUEST_RATE_PER_MINUTE:"3"};
writeFileSync(path, JSON.stringify(config));
writeFileSync(secrets, JSON.stringify({
  AUTH_PEPPER:randomBytes(32).toString("base64url"), STAGE_SMOKE_KEY:randomBytes(32).toString("base64url")
}));
JS

# No mail or Apple credentials are provided. Real email delivery is a separate gate.
npx --no-install wrangler d1 migrations apply "$stage" --remote --config "$config"
npx --no-install wrangler deploy --config "$config" --secrets-file "$scratch/secrets.json"

node --input-type=module - "$origin" "$scratch/secrets.json" "$scratch/fixture.json" <<'JS'
import assert from "node:assert/strict";
import {randomUUID,randomBytes} from "node:crypto";
import {readFileSync,writeFileSync} from "node:fs";
import {setTimeout as wait} from "node:timers/promises";
const [origin, secrets, fixture] = process.argv.slice(2);
const key = JSON.parse(readFileSync(secrets)).STAGE_SMOKE_KEY;
if (typeof key !== "string" || !/^[A-Za-z0-9_-]{43}$/.test(key)) {
  throw new Error("The staging smoke credential is invalid.");
}

async function waitForDeployment() {
  const url = origin + "/api/dj/me";
  let status = "no response";
  for (let attempt = 0; attempt < 20; attempt++) {
    if (attempt) await wait(3_000);
    try {
      const [unprotected, authenticated] = await Promise.all([
        fetch(url, {redirect:"error", signal:AbortSignal.timeout(4_000)}),
        fetch(url, {headers:{"Authorization-Stage":key}, redirect:"error", signal:AbortSignal.timeout(4_000)})
      ]);
      status = `without credential: ${unprotected.status}, with credential: ${authenticated.status}`;
      const guard = await unprotected.text();
      const data = await authenticated.json().catch(() => null);
      const type = authenticated.headers.get("Content-Type")?.split(";")[0];
      if (unprotected.status === 401 && guard === "Unlisted test environment" &&
          authenticated.status === 401 && type === "application/json" && data?.code === "unauthorized") {
        console.log("Cloudflare staging accepted the new smoke credential and rejected public requests.");
        return;
      }
    } catch {
      status = "staging request did not complete";
    }
  }
  throw new Error(`Isolated staging did not become ready (${status}). No account was registered.`);
}

await waitForDeployment();

const email = `stage-${randomUUID()}@example.invalid`;
const send = async (path, body, token) => {
  const response = await fetch(origin + path, {method:"POST", headers:{
    "Authorization-Stage": key, "Content-Type":"application/json",
    ...(token ? {Authorization:"Bearer " + token} : {})
  }, body:JSON.stringify(body), redirect:"error", signal:AbortSignal.timeout(15_000)});
  return {status:response.status, data:await response.json()};
};
const registered = await send("/api/dj/account/register", {email, password:randomBytes(24).toString("base64url")});
assert.equal(registered.status,201,"signup");
assert.ok(Date.parse(registered.data.dj.verificationDueAt) - Date.now() > 23.9 * 3_600_000);
const event = await send("/api/dj/events",{name:"Staging test event"},registered.data.token);
assert.equal(event.status,201,"create event while unverified");
assert.equal((await send(`/api/dj/events/${event.data.id}/open`,{},registered.data.token)).status,200,"open event");
const guestCode = new URL(event.data.guestURL).pathname.split("/").at(-1);
assert.equal((await send("/api/guest/" + guestCode,{title:"Staging test request",submissionId:randomUUID()})).status,201,"guest request");
writeFileSync(fixture, JSON.stringify({email,eventID:event.data.id}));
console.log("Cloudflare staging accepted signup, DJ event, and a guest request.");
JS

email=$(node -p 'JSON.parse(require("fs").readFileSync(process.argv[1])).email' "$scratch/fixture.json")
event=$(node -p 'JSON.parse(require("fs").readFileSync(process.argv[1])).eventID' "$scratch/fixture.json")
[[ "$email" =~ ^stage-[0-9a-f-]{36}@example\.invalid$ && "$event" =~ ^[0-9a-f-]{36}$ ]]
npx --no-install wrangler d1 execute "$stage" --remote --config "$config" \
  --command "UPDATE djs SET verification_deadline=1, verification_next_at=NULL WHERE email='$email';" >/dev/null
for ((attempt=0; attempt<37; attempt++)); do
  if npx --no-install wrangler d1 execute "$stage" --remote --config "$config" --json \
      --command "SELECT (SELECT COUNT(*) FROM djs WHERE email='$email') + (SELECT COUNT(*) FROM events WHERE id='$event') AS remaining;" >"$scratch/check.json"; then
    if node -e 'const rows=JSON.parse(require("fs").readFileSync(process.argv[1]));process.exit(rows[0]?.results[0]?.remaining===0?0:1)' "$scratch/check.json"; then
      echo 'An actual Cloudflare scheduled invocation removed the staging account and event.'
      exit 0
    fi
  fi
  sleep 30
done
echo 'The scheduled Cloudflare run did not remove the fixture within the verification window.' >&2
exit 1
