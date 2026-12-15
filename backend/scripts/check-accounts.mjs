// Optional GitHub deployment check. Use only a new signup at Resend's delivery simulator.
// No privileged route or test clock is exposed by the deployed Worker.
import { createHash, randomBytes, randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { setTimeout as sleep } from "node:timers/promises";

const origin = "https://nexthit.cjaratech.com";
const config = JSON.parse(readFileSync(process.argv[2], "utf8"));
const database = config.d1_databases[0];
if (config.vars.PUBLIC_ORIGIN !== origin || config.name !== "next-hit-pilot" ||
    database.database_name !== config.name || !/^[a-f0-9-]{36}$/i.test(database.database_id))
  throw Error("Unexpected Next Hit configuration.");

const email = `delivered+nexthit-${randomUUID()}@resend.dev`;
const password = randomBytes(24).toString("base64url");
const options = () => ({ redirect: "error", signal: AbortSignal.timeout(15000) });
async function api(path, body, token, expected = 200) {
  const res = await fetch(origin + "/api/" + path, {
    ...options(), method: body ? "POST" : "GET",
    headers: { "Content-Type": "application/json", ...(token && { Authorization: "Bearer " + token }) },
    body: body && JSON.stringify(body)
  });
  if (res.status !== expected) throw Error("Expected HTTP " + expected + ", got " + res.status);
  return res.json();
}

// Scope every query to this run's email AND its authenticated session, even for reads.
async function fixture(token, advance = false) {
  const { CLOUDFLARE_ACCOUNT_ID: account, CLOUDFLARE_API_TOKEN: key } = process.env;
  const session = createHash("sha256").update(token).digest("base64url");
  const url = `https://api.cloudflare.com/client/v4/accounts/${account}/d1/database/${database.database_id}/query`;
  const res = await fetch(url, {
    ...options(), method: "POST", headers: { "Content-Type": "application/json", Authorization: "Bearer " + key },
    body: JSON.stringify({
      sql: (advance
        ? "UPDATE djs SET verification_due_at=unixepoch()*1000, verification_next_at=unixepoch()*1000"
        : "SELECT verification_next_at FROM djs") +
        " WHERE email=? AND id=(SELECT dj_id FROM sessions WHERE id=?) AND verification_deadline IS NOT NULL",
      params: [email, session]
    })
  });
  const result = await res.json();
  const query = result.result?.[0];
  if (!res.ok || !result.success || (advance ? query?.meta?.changes : query?.results?.length) !== 1)
    throw Error("Could not identify the isolated test signup.");
  return query.results?.[0]?.verification_next_at;
}

// Allow the new deployment to propagate before creating any test data.
for (let i = 0; ; i++) {
  const probe = await fetch(origin + "/api/dj/account/register", {
    ...options(), method: "POST", headers: { "Content-Type": "application/json" }, body: "{}"
  });
  if (probe.status === 400 && (await probe.json()).code === "invalid_input") break;
  if (i === 14) throw Error("Signup endpoint did not become ready.");
  await sleep(3000);
}

const { token, dj } = await api("dj/account/register", {email, password}, null, 201);
try {
  const due = Date.parse(dj.verificationDueAt);
  if (dj.email !== email || !(Math.abs(due - Date.now() - 86400000) < 60000) ||
      Date.parse(dj.verificationDeadline) - due !== 6 * 86400000) throw Error("Unexpected verification window.");
  const event = await api("dj/events", {name: "Next Hit release check", duration: 48}, token, 201);
  await api("dj/events/" + event.id + "/open", {}, token);
  const guest = "guest/" + new URL(event.guestURL).pathname.split("/").at(-1);
  await api(guest, {title: "Release check", submissionId: randomUUID()}, null, 201);
  const queue = await api("dj/events/" + event.id + "/queue", null, token);
  if (queue.songs?.length !== 1) throw Error("Guest request did not reach the DJ.");
  console.log("Verified immediate DJ access, 48-hour event, guest request, 24-hour mail and 7-day deadline.");
  await api("dj/account/code", {email, purpose: "reset"});
  console.log("Resend accepted the reset message for its test recipient.");

  // Only the test signup's first email is moved forward. Its seven-day deadline is unchanged.
  await fixture(token, true);
  const timeout = Date.now() + 17 * 60_000;
  let claimed = false;
  while (true) {
    await sleep(15000);
    const next = await fixture(token);
    if (next === null) break;
    // During a send the Worker claims the message for 15 minutes. A successful
    // call clears that claim. Two samples a full 15s apart exceed its 7s timeout.
    if (next > Date.now() + 60_000) {
      if (claimed) throw Error("The scheduled Worker picked up the email but delivery is waiting for a retry.");
      claimed = true;
    }
    if (Date.now() >= timeout) throw Error("The scheduled Worker did not pick up the email within 17 minutes.");
  }
  console.log("Cloudflare cron sent the verification message to the Resend delivery simulator.");
} finally {
  await api("dj/account/delete", {password}, token);
  await api("dj/me", null, token, 401);
  console.log("Deleted the synthetic signup and verified its session was revoked.");
}
