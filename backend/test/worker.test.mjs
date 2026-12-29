import assert from "node:assert/strict";
import { readFile, readdir } from "node:fs/promises";
import { webcrypto } from "node:crypto";
import { before, after, test } from "node:test";
import { Miniflare } from "miniflare";
import { unstable_splitSqlQuery } from "wrangler";
import { makeWorker } from "../src/index.mjs";
import { networks } from "../src/limits.mjs";
import { accessHash, randomToken } from "../src/crypto.mjs";
import { alertPayload, flushAlert, queueAlert } from "../src/push.mjs";

const base = Date.UTC(2026, 11, 10, 18);
const hr = 3_600_000;
const secret = "worker-test-pepper-used-only-by-tests";
let now = base;
let mf, db, a, b, aID, bID, open, second, mainCode;
const worker = makeWorker(() => now);
const allow = { limit: async () => ({ success: true }) };
const env = { DJ_RATE_LIMIT: allow, DJ_GLOBAL_LIMIT: allow, AUTH_PEPPER: secret, GUEST_RATE_PER_MINUTE: "8", EVENT_REQUEST_CAP: "18" };
const ctx = { waitUntil: promise => { void promise; } };

async function call(path, { method = "GET", body, token, ip = "203.0.113.10" } = {}) {
  const headers = { "cf-connecting-ip": ip };
  if (token) headers.authorization = `Bearer ${token}`;
  if (body) headers["content-type"] = "application/json";
  const response = await worker.fetch(new Request(`https://next-hit.test${path}`, {
    method, headers, body: body && JSON.stringify(body)
  }), env, ctx);
  return { status: response.status, headers: response.headers, body: await response.json() };
}

async function dj(path, method, body, token = a) {
  return call(`/api/dj/${path}`, { method, body, token });
}
const guest = (code, body, ip) => call(`/api/guest/${code}`, body ? {
  method: "POST", body: { submissionId: crypto.randomUUID(), ...body }, ip
} : {});
const codeFor = event => new URL(event.guestURL).pathname.split("/").at(-1);
const eventAction = (event, action) => `events/${event.id}/${action}`;

before(async () => {
  mf = new Miniflare({
    workers: [{ config: {
      name: "worker-tests",
      compatibilityDate: "2026-06-01",
      manifest: { mainModule: "test-runtime.mjs", modules: {
        "test-runtime.mjs": { type: "esm", contents: "export default {}" }
      } },
      env: { DB: { type: "d1", id: "worker-test-db" } }
    } }]
  });
  db = env.DB = await mf.getD1Database("DB");
  const migrations = await readdir(new URL("../migrations/", import.meta.url));
  for (const name of migrations.filter(name => name.endsWith(".sql")).sort()) {
    const sql = await readFile(new URL(`../migrations/${name}`, import.meta.url), "utf8");
    await db.batch(unstable_splitSqlQuery(sql).map(statement => db.prepare(statement)));
  }
  for (const address of ["a@example.com", "b@example.com"]) {
    const key = randomToken();
    const id = crypto.randomUUID();
    await db.prepare("INSERT INTO djs (id,email,access_hash) VALUES (?,?,?)")
      .bind(id, address, await accessHash(secret, "pilot", key)).run();
    const signedIn = await dj("sign-in", "POST", { email: address, accessKey: key });
    assert.equal(signedIn.status, 200);
    assert.equal(signedIn.body.dj.alerts, "off");
    if (address.startsWith("a")) [aID, a] = [id, signedIn.body.token];
    else [bID, b] = [id, signedIn.body.token];
  }
});
after(async () => { await mf?.dispose(); });

test("redirects plain HTTP to HTTPS on the public host only", async () => {
  const live = {
    ...env,
    PUBLIC_ORIGIN: "https://next-hit.test",
    ASSETS: { fetch: async () => new Response("page") }
  };
  const visit = (url, init, bindings = live) => worker.fetch(new Request(url, init), bindings, ctx);

  for (const path of ["/", "/r/some-code?from=qr", "//evil.example/x", "/api/dj/me"]) {
    const response = await visit(`http://next-hit.test${path}`);
    assert.equal(response.status, 308);
    assert.equal(response.headers.get("location"), `https://next-hit.test${path}`);
    assert.equal(new URL(response.headers.get("location")).host, "next-hit.test");
  }
  const post = await visit("http://next-hit.test/api/dj/sign-in", { method: "POST", body: "{}" });
  assert.equal(post.status, 308);

  const page = await visit("https://next-hit.test/");
  assert.equal(page.status, 200);
  assert.match(page.headers.get("Strict-Transport-Security"), /^max-age=\d{7,}$/);
  assert.equal((await visit("http://localhost:3000/", {}, { ...live, PUBLIC_ORIGIN: undefined })).status, 200);
});

test("accepts a short DJ test code and revokes old sessions on key rotation", async () => {
  const email = "passphrase@example.com";
  const id = crypto.randomUUID();
  const oldKey = randomToken();
  const testCode = "beets";
  await db.prepare("INSERT INTO djs (id, email, access_hash) VALUES (?, ?, ?)")
    .bind(id, email, await accessHash(secret, "pilot", oldKey)).run();
  const signIn = accessKey => call("/api/dj/sign-in", {
    method: "POST", body: { email, accessKey }, ip: "203.0.113.120",
  });
  const oldSession = await signIn(oldKey);
  assert.equal(oldSession.status, 200);
  const originalEvent = await dj("events", "POST", { name: "Keep this event" }, oldSession.body.token);
  assert.equal(originalEvent.status, 201);

  await db.prepare(`
    INSERT INTO djs (id, email, access_hash) VALUES (?, ?, ?)
    ON CONFLICT(email) DO UPDATE SET access_hash = excluded.access_hash
  `).bind(crypto.randomUUID(), email, await accessHash(secret, "pilot", testCode)).run();

  assert.equal((await signIn(oldKey)).status, 401);
  assert.equal((await dj("events", "GET", null, oldSession.body.token)).status, 401);
  assert.equal((await signIn("beet")).status, 401);
  const newSession = await signIn(` ${testCode} `);
  assert.equal(newSession.status, 200);
  const events = await dj("events", "GET", null, newSession.body.token);
  assert.deepEqual(events.body.events.map(event => event.id), [originalEvent.body.id]);
});

test("isolates simultaneous same-name events, with independent draft guest QR links", async () => {
  const responses = await Promise.all([
    dj("events", "POST", { name: "Orchard wedding" }),
    dj("events", "POST", { name: "Orchard wedding", duration: 12 }, b)
  ]);
  responses.forEach(response => assert.equal(response.status, 201));
  [open, second] = responses.map(response => response.body);
  mainCode = codeFor(open);
  assert.notEqual(mainCode, codeFor(second));
  assert.equal(open.duration, 24);
  assert.equal(open.closesAt, null);
  assert.deepEqual((await guest(mainCode)).body, { name: open.name, state: "draft" });
  assert.equal((await guest(mainCode, { title: "September" })).status, 409);
  assert.deepEqual((await dj("events", "GET")).body.events.map(event => event.id), [open.id]);
  for (const [action, method, body] of [
    ["queue", "GET"], ["open", "POST"], ["close", "POST"], ["alerts", "PATCH", { alerts: "every" }]
  ]) assert.equal((await dj(eventAction(open, action), method, body, b)).status, 404);
  assert.equal((await call(`/api/dj/${eventAction(open, "queue")}`, { token: mainCode })).status, 401);
  assert.equal((await dj("events", "POST", { name: "Invalid", duration: 49 })).status, 400);
  now += 2 * hr;
  const opened = await dj(eventAction(open, "open"), "POST");
  assert.equal(opened.body.closesAt, new Date(now + 24 * hr).toISOString());
  assert.equal(opened.body.guestURL, open.guestURL);
  assert.equal((await guest(mainCode)).body.state, "open");
  assert.equal((await guest(codeFor(second))).body.state, "draft");
  await dj(eventAction(second, "open"), "POST", undefined, b);
  assert.equal((await guest(codeFor(second))).body.state, "open");
  assert.equal((await guest(codeFor(second), { title: "Private to second event" }, "203.0.113.30")).status, 201);
  assert.equal((await dj(eventAction(open, "queue"), "GET")).body.songs.length, 0);
  assert.equal((await dj(eventAction(second, "queue"), "GET", undefined, b)).body.songs[0].title, "Private to second event");
});

test("requires a title, rejects links in every field and never contacts a music provider", async t => {
  const outbound = t.mock.method(globalThis, "fetch", () => { throw Error("Unexpected request"); });
  for (const url of [
    "https://youtu.be/Gs069dndIYk", "https://music.amazon.com/tracks/B000000001",
    "https://music.apple.com/us/album/song/144081?i=144082",
    "https://open.spotify.com/track/2grjqo0Frpf2okJLNjiUJV",
    "https://www.pandora.com/track/TR12345", "https://example.test"
  ]) {
    assert.equal((await guest(mainCode, { url })).status, 400);
    assert.equal((await guest(mainCode, { title: "September", url })).status, 400);
  }
  for (const text of [
    "See www.example.test", "bit.ly/example", "listen at example.com", "https://localhost",
    "[Listen](https://example.test)", "spotify:track:example", "//example.test",
    "https%3A%2F%2Fexample%2Etest", "127.0.0.1/path", "ｈｔｔｐｓ：／／example．com",
    "foo\u200b.\u200btest", "mailto:hello@example.test", "javascript:alert(1)", "例子。测试"
  ]) {
    assert.equal((await guest(mainCode, {title: text})).status, 400, text);
    assert.equal((await guest(mainCode, {title: "Song", artist: text})).status, 400, text);
  }
  for (const fields of [{artist:"Artist"}, {title:"  "}, {title:"x", links:[]},
                        {title:"Song", link:"example.test"}, {title:"Song", url:123}]) {
    assert.equal((await guest(mainCode, fields)).status, 400);
  }
  assert.equal(outbound.mock.callCount(), 0);
  assert.equal((await dj(eventAction(open, "queue"), "GET")).body.event.requestCount, 0);
});

test("text requests group clear repeats and keep versions and title-only requests distinct", async () => {
  const replayID = crypto.randomUUID();
  const input = { submissionId: replayID, title: "September", artist: "Earth, Wind & Fire" };
  const results = await Promise.all([
    guest(mainCode, input, "203.0.113.60"),
    guest(mainCode, input, "203.0.113.60"),
    guest(mainCode, { title: " SEPTEMBER ", artist: "earth,  wind & fire" }, "203.0.113.60")
  ]);
  results.forEach(result => assert.equal(result.status, 201));
  for (const body of [
    { title: "September (Live)", artist: "Earth, Wind & Fire" },
    { title: "September (Remix)", artist: "Earth, Wind & Fire" },
    { title: "September" },
    { title: "September" },
    // An open tab from the previous release includes a blank URL field.
    { title: "Mr. Brightside", artist: "The Killers", url: "" },
    { title: "T.N.T.", artist: "AC/DC" },
    { title: "Scream & Shout", artist: "will.i.am" }
  ]) assert.equal((await guest(mainCode, body, "203.0.113.65")).status, 201);
  const snapshot = (await dj(eventAction(open, "queue"), "GET")).body;
  assert.equal(snapshot.event.requestCount, 9);
  assert.equal(snapshot.songs.reduce((sum, song) => sum + song.count, 0), 9);
  assert.ok(snapshot.songs.every(song => song.links.length === 0));
  const savedLinks = await db.prepare("SELECT COUNT(*) AS n FROM requests WHERE url IS NOT NULL OR track_key IS NOT NULL OR provider IS NOT NULL").first();
  assert.equal(savedLinks.n, 0);
  assert.equal(snapshot.songs[0].count, 2);
  assert.equal(snapshot.songs[0].title, "September");
  assert.ok(snapshot.songs.some(song => song.title === "September (Live)" && song.count === 1));
  assert.ok(snapshot.songs.some(song => song.title === "September (Remix)" && song.count === 1));
  assert.equal(snapshot.songs.filter(song => song.title === "September" && !song.artist).length, 2);
  assert.deepEqual(snapshot.songs.map(song => song.firstSequence), snapshot.songs.map(song => song.firstSequence).toSorted((x, y) => x - y));
  const song = snapshot.songs[0];
  const markPath = eventAction(open, `songs/${song.id}`);
  assert.equal((await dj(markPath, "PATCH", { status: "played" }, b)).status, 404);
  for (const status of ["next", "played", "skipped"]) {
    assert.equal((await dj(markPath, "PATCH", { status })).status, 200);
    assert.equal((await dj(eventAction(open, "queue"), "GET")).body.songs[0].status, status);
  }
  assert.equal((await dj(eventAction(second, `songs/${song.id}`), "PATCH", { status: "played" }, b)).status, 404);
});

// These tests move the shared clock and add accounts. Put both back for the tests that follow.
function restoreAfter(t) {
  const started = now;
  t.after(async () => {
    now = started;
    await db.batch([
      db.prepare("DELETE FROM djs WHERE email LIKE 'bulk%' OR email IN ('limits@example.com','honest@example.com')"),
      db.prepare("DELETE FROM login_limits"),
      db.prepare("DELETE FROM daily_limits")
    ]);
  });
}

test("groups addresses by the network they belong to", () => {
  const cases = [
    ["203.0.113.7", "203.0.113.7", "203.0.113.7"],
    ["::ffff:203.0.113.7", "203.0.113.7", "203.0.113.7"],
    ["2001:db8:1:2::1", "2001:db8:1:2::/64", "2001:db8:1::/48"],
    ["2001:0DB8:0001:0002:aaaa:bbbb:cccc:dddd", "2001:db8:1:2::/64", "2001:db8:1::/48"],
    ["2001:db8::1", "2001:db8:0:0::/64", "2001:db8:0::/48"],
    ["::1", "0:0:0:0::/64", "0:0:0::/48"],
    ["local", "local", "local"]
  ];
  for (const [address, near, site] of cases) assert.deepEqual(networks(address), { near, site }, address);
});

test("limits sign-in by network and by account, and keeps account recovery open", async t => {
  restoreAfter(t);
  const email = "limits@example.com";
  const password = "A private password!";
  assert.equal((await call("/api/dj/account/register", { method: "POST", body: { email, password }, ip: "192.0.2.1" })).status, 201);
  const signIn = (accessKey, ip, address = email) =>
    call("/api/dj/sign-in", { method: "POST", body: { email: address, accessKey }, ip });
  const count = (responses, status) => responses.filter(response => response.status === status).length;

  const sameLine = [];
  for (let i = 1; i <= 20; i++) sameLine.push(await signIn("wrong guess", `2001:db8:a:1::${i.toString(16)}`));
  assert.deepEqual([count(sameLine, 401), count(sameLine, 429)], [12, 8]);

  // Eighteen guesses are left for the account, however many places they come from.
  const elsewhere = [];
  for (let i = 1; i <= 25; i++) elsewhere.push(await signIn("wrong guess", `198.51.100.${i}`));
  assert.deepEqual([count(elsewhere, 401), count(elsewhere, 429)], [18, 7]);
  assert.equal(elsewhere.at(-1).headers.get("Retry-After"), "600");
  assert.equal((await signIn(password, "198.51.100.77")).status, 429);
  assert.equal((await signIn("wrong guess", "198.51.100.78", "someone-else@example.com")).status, 401);

  let code;
  Object.assign(env, { RESEND_API_KEY: "mock", ACCOUNT_FROM: "accounts@example.com" });
  t.after(() => { delete env.RESEND_API_KEY; delete env.ACCOUNT_FROM; });
  t.mock.method(globalThis, "fetch", async (url, init) => {
    code = JSON.parse(init.body).text.match(/\d{8}/)?.[0];
    return Response.json({});
  });
  const recover = (route, body) => call(`/api/dj/account/${route}`, { method: "POST", body: { purpose: "reset", email, ...body }, ip: "198.51.100.90" });
  assert.equal((await recover("code")).status, 200);
  assert.equal((await recover("verify", { code, password: password + " new" })).status, 200);
  now += 10 * 60_000;
  assert.equal((await signIn(password + " new", "198.51.100.77")).status, 200);
});

test("one connection cannot use up new sign-ups for everyone", async t => {
  restoreAfter(t);
  now += 10 * 60_000;
  const register = (name, ip) => call("/api/dj/account/register", {
    method: "POST", body: { email: `${name}@example.com`, password: "A private password!" }, ip
  });
  const statuses = [];
  // Different /64s inside one /48.
  for (let i = 0; i < 40; i++) statuses.push((await register(`bulk${i}`, `2001:db8:b:${i.toString(16)}::1`)).status);
  assert.equal(statuses.filter(status => status === 201).length, 18);
  assert.equal((await register("honest", "192.0.2.77")).status, 201);
});

test("one connection cannot fill an event, and skipping a song makes room", async () => {
  const created = (await dj("events", "POST", { name: "Fair share" })).body;
  await dj(eventAction(created, "open"), "POST");
  const code = codeFor(created);
  const accepted = [];
  let refused;
  for (let i = 0; i < 40; i++) {
    const response = await guest(code, { title: `Flood ${i}` }, `2001:db8:c:${i.toString(16)}::1`);
    if (response.status === 201) accepted.push(response); else refused = response;
  }
  assert.equal(accepted.length, 12);
  assert.equal(refused.status, 429);
  assert.match(refused.body.message, /mobile data/);
  for (let i = 0; i < 6; i++) assert.equal((await guest(code, { title: `Guest ${i}` }, `203.0.113.${200 + i}`)).status, 201);
  assert.equal((await guest(code, { title: "Full" }, "203.0.113.210")).body.code, "capacity");

  const flood = (await dj(eventAction(created, "queue"), "GET")).body.songs.filter(song => song.title.startsWith("Flood"));
  for (const song of flood) assert.equal((await dj(eventAction(created, `songs/${song.id}`), "PATCH", { status: "skipped" })).status, 200);
  assert.equal((await guest(code, { title: "Room again" }, "203.0.113.210")).status, 201);
  assert.equal((await guest(code, { title: "Flood again" }, "2001:db8:c:ff::1")).status, 429);

  // Skipping can't be used to grow an event without end.
  await db.prepare("UPDATE events SET request_count = 36 WHERE id = ?").bind(created.id).run();
  assert.equal((await guest(code, { title: "Past the limit" }, "203.0.113.211")).body.code, "capacity");
});

test("rate limits atomically, enforces capacity, and retains paused queues", async () => {
  const created = (await dj("events", "POST", { name: "Capacity" })).body;
  await dj(eventAction(created, "open"), "POST");
  const code = codeFor(created);
  const responses = await Promise.all(Array.from({ length: 10 }, (_, index) =>
    guest(code, { title: `Song ${index}` }, "203.0.113.70")
  ));
  assert.equal(responses.filter(response => response.status === 201).length, 8);
  assert.equal(responses.filter(response => response.status === 429).length, 2);
  assert.equal(responses.find(response => response.status === 429).headers.get("Retry-After"), "60");
  for (let index = 0; index < 10; index++) {
    assert.equal((await guest(code, { title: `More ${index}` }, `203.0.113.${80 + index}`)).status, 201);
  }
  assert.equal((await guest(code, { title: "Limit" }, "203.0.113.94")).body.code, "capacity");
  const end = (await dj(eventAction(created, "close"), "POST")).body;
  assert.equal(end.state, "closed");
  assert.equal((await guest(code, { title: "Too late" })).status, 409);
  assert.equal((await dj(eventAction(created, "queue"), "GET")).body.songs.length, 18);
  assert.equal((await dj(eventAction(created, "open"), "POST")).status, 409);
});

test("pause and explicit resume preserve QR, queue, capacity, ownership and original expiry", async () => {
  const anchor = now;
  const draft = (await dj("events", "POST", { name: "Pause pilot", duration: 240 })).body;
  const code = codeFor(draft);
  const action = name => eventAction(draft, name);
  const submit = (title, id, ip) => guest(code, { title, submissionId: id }, ip);
  const firstID = crypto.randomUUID();
  try {
    assert.equal((await dj(action("resume"), "POST")).status, 409);
    assert.equal((await dj(action("resume"), "POST", undefined, b)).status, 404);
    const opened = (await dj(action("open"), "POST")).body;
    const cutoff = opened.closesAt;
    assert.equal(cutoff, new Date(anchor + 240 * hr).toISOString());
    assert.equal((await submit("Before pause", firstID, "198.51.100.101")).status, 201);

    const paused = (await dj(action("close"), "POST")).body;
    assert.equal(paused.state, "closed"); // Old app decoders keep working.
    assert.equal(paused.guestURL, opened.guestURL);
    assert.equal(paused.closesAt, cutoff);
    assert.deepEqual((await guest(code)).body, { name: "Pause pilot", state: "paused" });
    assert.equal((await submit("While paused", crypto.randomUUID(), "198.51.100.102")).body.code, "paused");
    assert.equal((await submit("Before pause", firstID, "198.51.100.101")).body.code, "paused");
    assert.equal((await dj(action("resume"), "POST", undefined, b)).status, 404);
    assert.equal((await call("/api/dj/" + action("resume"), { method: "POST" })).status, 401);
    assert.equal((await dj(action("open"), "POST")).status, 409); // stale old-client open retry
    assert.equal((await dj(action("queue"), "GET")).body.songs.length, 1);

    now = anchor + 24 * hr;
    const resumed = (await dj(action("resume"), "POST")).body;
    assert.equal(resumed.state, "open");
    assert.equal(resumed.guestURL, opened.guestURL);
    assert.equal(resumed.closesAt, cutoff);
    assert.equal((await dj(action("resume"), "POST")).body.closesAt, cutoff);
    assert.equal((await guest(code)).body.state, "open");
    assert.equal((await submit("Before pause", firstID, "198.51.100.101")).status, 201);
    assert.equal((await submit("After resume", crypto.randomUUID(), "198.51.100.103")).status, 201);
    assert.equal((await dj(action("queue"), "GET")).body.event.requestCount, 2);
    assert.equal((await dj(action("close"), "POST")).body.state, "closed");

    now = anchor + 240 * hr;
    assert.equal((await dj(action("resume"), "POST")).status, 404);
    assert.deepEqual((await guest(code)).body, { name: null, state: "closed" });
    assert.equal((await submit("Expired", crypto.randomUUID(), "198.51.100.104")).status, 410);
  } finally {
    now = anchor;
    await db.prepare("DELETE FROM events WHERE id=?").bind(draft.id).run();
  }
});

test("owner-only event deletion cascades and does not reset hourly creation budget", async () => {
  const anchor = now;
  const key = randomToken();
  const id = crypto.randomUUID();
  const email = "delete-event-fixture@example.invalid";
  await db.prepare("INSERT INTO djs (id,email,access_hash,last_active_at) VALUES (?,?,?,?)")
    .bind(id,email,await accessHash(secret,"pilot",key),now).run();
  const signed = await dj("sign-in", "POST", {email,accessKey:key});
  assert.equal(signed.status,200);
  const owner=signed.body.token;
  const create=async name=>await dj("events","POST",{name},owner);
  const remove=async event=>dj("events/"+event.id,"DELETE",null,owner);
  try {
    const draft=(await create("Draft to delete")).body;
    const kept=(await create("Keep the other event")).body;
    const target=(await create("Live to delete")).body;
    const code=codeFor(target);
    const path="events/"+target.id;
    assert.equal((await dj(path+"/open","POST",null,owner)).status,200);
    assert.equal((await guest(code,{title:"Synthetic deletion test"},"192.0.2.90")).status,201);
    const song=(await dj(path+"/queue","GET",null,owner)).body.songs[0];
    assert.ok(song);
    await db.prepare("INSERT INTO alert_outbox(event_id,pending,due_at) VALUES (?,?,?)").bind(target.id,1,now).run();

    // Non-owner, malformed, anonymous, and GET cannot delete.
    assert.equal((await dj(path,"DELETE",null,b)).status,404);
    assert.equal((await call("/api/dj/"+path,{method:"DELETE"})).status,401);
    assert.equal((await dj("events/not-a-uuid","DELETE",null,owner)).status,404);
    assert.equal((await dj(path,"GET",null,owner)).status,405);
    assert.equal((await guest(code)).body.state,"open");

    assert.equal((await dj(path+"/close","POST",null,owner)).status,200);
    assert.equal((await remove(target)).status,200);
    assert.equal((await remove(target)).status,404);
    assert.deepEqual((await guest(code)).body,{name:null,state:"closed"});
    assert.equal((await guest(code,{title:"Cannot send"})).status,410);
    assert.equal((await dj(path+"/resume","POST",null,owner)).status,404);
    assert.equal((await dj(path+"/queue","GET",null,owner)).status,404);
    for (const [table,column] of [["events","id"],["songs","event_id"],["requests","event_id"],["alert_outbox","event_id"]]) {
      assert.equal(await db.prepare(`SELECT 1 FROM ${table} WHERE ${column}=?`).bind(target.id).first(),null);
    }
    assert.equal((await remove(draft)).status,200);
    assert.deepEqual((await guest(codeFor(draft))).body,{name:null,state:"closed"});
    assert.deepEqual((await dj("events","GET",null,owner)).body.events.map(e=>e.id),[kept.id]);
    assert.equal((await guest(codeFor(kept))).body.state,"draft");

    // Deleting and recreating must not bypass the original rolling hourly cap.
    for(let i=0;i<12;i++){
      const r=await create("Deleted event "+i);
      assert.equal(r.status,201);
      assert.equal((await remove(r.body)).status,200);
    }
    assert.equal((await create("Budget reached")).status,429);
    now=anchor+hr;
    const newEvent=await create("New rolling hour");
    assert.equal(newEvent.status,201);
    await worker.scheduled({scheduledTime:now},env);
    const count=await db.prepare("SELECT COUNT(*) AS count FROM event_creation_budget WHERE dj_id=?").bind(id).first();
    assert.equal(count.count,1);
  } finally {
    now=anchor;
    await db.prepare("DELETE FROM djs WHERE id=?").bind(id).run();
  }
});

test("long draft starts its timer only when opened, rejects unsupported windows and preserves legacy rows", async () => {
  const anchor = now;
  for (const duration of [0, -1, 49, 241, 264, 240.5, "240"]) {
    assert.equal((await dj("events", "POST", { name: "Invalid duration", duration })).status, 400);
  }
  const initial = await dj("events", "POST", { name: "Advance requests", duration: 240 });
  assert.equal(initial.status, 201);
  const draft = initial.body;
  assert.equal(draft.duration, 240);
  assert.equal(draft.closesAt, null);
  assert.equal((await guest(codeFor(draft))).body.state, "draft");
  assert.equal((await guest(codeFor(draft), { title: "Not yet" })).status, 409);
  const stored = await db.prepare("SELECT duration,extended_duration FROM events WHERE id=?").bind(draft.id).first();
  assert.deepEqual(stored, { duration: 48, extended_duration: 240 });
  await assert.rejects(db.prepare("UPDATE events SET extended_duration=241 WHERE id=?").bind(draft.id).run(), /CHECK constraint/i);

  // A legacy writer can still create an old 48-hour draft, with no override.
  const legacy = crypto.randomUUID();
  await db.prepare("INSERT INTO events(id,dj_id,guest_token,name,duration,created_at) VALUES(?,?,?,?,?,?)")
    .bind(legacy, aID, randomToken(24), "Legacy draft", 48, now).run();
  assert.equal((await dj(eventAction({id:legacy}, "queue"), "GET")).body.event.duration, 48);

  now = anchor + 3 * hr;
  try {
    const opened = (await dj(eventAction(draft, "open"), "POST")).body;
    assert.equal(opened.closesAt, new Date(now + 240 * hr).toISOString());
    assert.equal((await dj(eventAction(draft, "open"), "POST")).body.closesAt, opened.closesAt);
    const legacyOpen = (await dj(eventAction({id:legacy}, "open"), "POST")).body;
    assert.equal(legacyOpen.closesAt, new Date(now + 48 * hr).toISOString());
  } finally {
    now = anchor;
    await db.prepare("DELETE FROM events WHERE id IN (?,?)").bind(draft.id,legacy).run();
  }
});

test("server commits all eight expiry options and scheduled cleanup cascades without traffic", async () => {
  const anchor = now;
  const initials = [];
  for (const duration of [6, 12, 24, 48, 72, 120, 168, 240]) {
    const created = (await dj("events", "POST", { name: `Duration ${duration}`, duration })).body;
    assert.equal(created.duration, duration);
    assert.equal(created.closesAt, null);
    const path = eventAction(created, "open");
    const opened = (await dj(path, "POST")).body;
    assert.equal(opened.duration, duration);
    assert.equal(opened.closesAt, new Date(anchor + duration * hr).toISOString());
    assert.equal((await dj(path, "POST")).body.closesAt, opened.closesAt);
    assert.equal((await guest(codeFor(created), { title: "Keep until cutoff" }, `203.0.113.${duration}`)).status, 201);
    initials.push({ duration, event: created });
  }

  for (const { duration, event } of initials) {
    now = anchor + duration * hr - 1;
    assert.equal((await dj(eventAction(event, "queue"), "GET")).status, 200);
    assert.equal((await guest(codeFor(event))).body.state, "open");
    if (duration === 240) {
      assert.equal((await guest(codeFor(event), { title: "Final day request" }, "198.51.100.201")).status, 201);
      assert.equal((await dj(eventAction(event, "queue"), "GET", undefined, b)).status, 404);
    }
    now++;
    assert.equal((await dj(eventAction(event, "queue"), "GET")).status, 404);
    assert.equal((await guest(codeFor(event), { title: "At cutoff" })).status, 410);
    assert.ok(await db.prepare("SELECT id FROM events WHERE id=?").bind(event.id).first());
    await worker.scheduled({ scheduledTime: now }, env);
    for (const table of ["events", "songs", "requests"]) {
      const column = table === "events" ? "id" : "event_id";
      assert.equal(await db.prepare(`SELECT id FROM ${table} WHERE ${column}=?`).bind(event.id).first(), null);
    }
    assert.equal((await guest(codeFor(event))).body.state, "closed");
  }
});

test("notification mode and override scope alerts to current owner, open events and active devices", async () => {
  const keys = await webcrypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
  const privateBytes = await webcrypto.subtle.exportKey("pkcs8", keys.privateKey);
  const pushEnv = { ...env, APNS_TEAM_ID: "team", APNS_KEY_ID: "key", APNS_PRIVATE_KEY: Buffer.from(privateBytes).toString("base64"), APNS_TOPIC: "test.next.hit" };
  const active = (await dj("events", "POST", { name: "Alerts" })).body;
  const id = active.id;
  await dj(eventAction(active, "open"), "POST");
  const aDevice = "a1".repeat(32);
  const bDevice = "b2".repeat(32);
  assert.equal((await dj("device", "PUT", { token: aDevice })).status, 200);
  assert.equal((await dj("device", "PUT", { token: bDevice }, b)).status, 200);
  assert.equal((await dj("device", "PUT", { token: bDevice })).status, 409);
  assert.equal((await dj("me", "GET")).body.alerts, "off");
  await queueAlert(pushEnv, id, now);
  assert.equal(await db.prepare("SELECT pending FROM alert_outbox WHERE event_id=?").bind(id).first(), null);
  assert.equal((await dj("me", "PATCH", { alerts: "grouped" })).body.alerts, "grouped");
  assert.equal((await dj(eventAction(active, "alerts"), "PATCH", { alerts: "off" })).body.alerts, "off");
  await queueAlert(pushEnv, id, now);
  assert.equal(await db.prepare("SELECT pending FROM alert_outbox WHERE event_id=?").bind(id).first(), null);
  assert.equal((await dj(eventAction(active, "alerts"), "PATCH", { alerts: null })).body.alerts, null);
  await Promise.all([queueAlert(pushEnv, id, now), queueAlert(pushEnv, id, now)]);
  const delivered = [];
  const send = async (url, options) => {
    delivered.push([url, JSON.parse(options.body), options.headers]);
    return new Response(null, { status: 200 });
  };
  await flushAlert(pushEnv, id, now + 29_999, send);
  assert.equal(delivered.length, 0);
  await flushAlert(pushEnv, id, now + 30_000, send);
  assert.equal(delivered.length, 1);
  assert.ok(delivered[0][0].endsWith(aDevice));
  assert.deepEqual(delivered[0][1], alertPayload(id, 2, "grouped"));
  assert.equal(delivered[0][2]["apns-expiration"], "0");
  now += 40_000;
  assert.equal((await dj(eventAction(active, "alerts"), "PATCH", { alerts: "every" })).body.alerts, "every");
  await queueAlert(pushEnv, id, now, () => now, send);
  assert.equal(delivered.length, 2);
  assert.deepEqual(delivered[1][1], alertPayload(id, 1, "every"));
  assert.equal(delivered[1][2]["apns-collapse-id"], undefined);
  await queueAlert(pushEnv, id, now, () => now, send);
  assert.equal(delivered.length, 2);
  const draft = (await dj("events", "POST", { name: "Draft alerts" })).body;
  await queueAlert(pushEnv, draft.id, now, () => now, send);
  assert.equal(delivered.length, 2);
  await dj(eventAction(active, "close"), "POST");
  await flushAlert(pushEnv, id, now + 30_000, send);
  assert.equal(delivered.length, 2);
  assert.notEqual(aID, bID);
  assert.equal((await dj("sign-out", "POST", undefined, b)).status, 200);
  assert.equal((await dj("events", "GET", undefined, b)).status, 401);
  assert.equal(await db.prepare("SELECT token FROM devices WHERE token=?").bind(bDevice).first(), null);
});

test("old URL-only entries and embedded addresses are safe on queue refresh and retry", async () => {
  const event = (await dj("events", "POST", { name: "Earlier requests" })).body;
  await dj(eventAction(event, "open"), "POST");
  const submissionId = crypto.randomUUID();
  const url = "https://example.test/old";
  for (const [index, [title, artist]] of [[null, null], ["One", url], [url, "Artist"]].entries()) {
    const id = crypto.randomUUID();
    await db.prepare(`INSERT INTO requests
        (id, event_id, song_id, submission_id, seq, created_at, ip_hash, title, artist, url, provider, track_key)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`)
      .bind(id, event.id, id, index === 1 ? submissionId : crypto.randomUUID(), index+1, now, "test",
        title, artist, url, "spotify", "short:" + url).run();
  }
  const snapshot = (await dj(eventAction(event, "queue"), "GET")).body;
  assert.equal(snapshot.event.requestCount, 3);
  assert.deepEqual(snapshot.songs.map(s => [s.title, s.artist, s.links]),
    [[null, null, []], ["One", null, []], [null, "Artist", []]]);
  assert.ok(!JSON.stringify(snapshot).includes(url));
  const replay = await guest(codeFor(event), {submissionId, title:"One"});
  assert.equal(replay.status, 201);
  assert.deepEqual(replay.body, {saved:true, title:"One", artist:null});
});

test("email ownership, single-use codes, session rotation and permanent deletion", async t => {
  env.RESEND_API_KEY = "mock";
  env.ACCOUNT_FROM = "accounts@example.com";
  let code;
  t.mock.method(globalThis, "fetch", async (url, init) => {
    assert.equal(url, "https://api.resend.com/emails");
    code = JSON.parse(init.body).text.match(/\d{8}/)?.[0];
    return Response.json({});
  });
  const email = "new@example.com";
  const password = "A private password!";
  const send = purpose => dj("account/code", "POST", { purpose, email });
  const verify = (purpose, password, value = code) => dj("account/verify", "POST", { purpose, password, email, code: value });
  assert.equal((await send("register")).status, 400);
  const registered = await dj("account/register", "POST", { email, password }, null);
  assert.equal(registered.status, 201);
  assert.equal(code, undefined);
  const token = registered.body.token;
  const login = key => dj("sign-in", "POST", { email, accessKey: key });
  assert.equal((await login(password)).status, 200);
  const created = await dj("events", "POST", { name: "Private", duration: 6 }, token);
  assert.equal(created.status, 201);
  assert.equal((await send("reset")).status, 200);
  assert.match(code, /^\d{8}$/);
  assert.equal((await send("reset")).status, 429);
  assert.equal((await verify("reset", password, "invalid")).status, 400);
  const next = password + " changed";
  const reset = await verify("reset", next);
  assert.equal(reset.status, 200);
  assert.equal(reset.body.dj.verificationDeadline, registered.body.dj.verificationDeadline);
  assert.equal((await verify("reset", next)).status, 400);
  assert.equal((await dj("me", "GET", undefined, token)).status, 401);
  assert.equal((await login(password)).status, 401);
  assert.equal((await login(next)).status, 200);
  const remove = password => dj("account/delete", "POST", { password }, reset.body.token);
  assert.equal((await remove(password)).status, 400);
  assert.equal((await remove(next)).status, 200);
  assert.equal((await dj("me", "GET", undefined, reset.body.token)).status, 401);
  assert.equal(await db.prepare("SELECT id FROM djs WHERE email=?").bind(email).first(), null);
  assert.equal(await db.prepare("SELECT id FROM events WHERE name='Private'").first(), null);
});

test("Apple checks the signed identity, prevents email takeover and revokes before deletion", async t => {
  const { generateKeyPair, exportPKCS8, exportJWK, SignJWT } = await import("jose");
  const client = await generateKeyPair("ES256", { extractable: true });
  const apple = await generateKeyPair("RS256");
  env.APPLE_TEAM_ID = "team";
  env.APPLE_KEY_ID = "key";
  env.APPLE_PRIVATE_KEY = await exportPKCS8(client.privateKey);
  const issuer = "https://appleid.apple.com";
  let revoked = false;
  t.mock.method(globalThis, "fetch", async (url, init) => {
    if (String(url) === issuer + "/auth/keys") {
      return Response.json({ keys: [{ ...await exportJWK(apple.publicKey), kid: "test" }] });
    }
    if (String(url) === issuer + "/auth/revoke") {
      revoked = init.body.get("token") === "refresh";
      return new Response("");
    }
    assert.equal(url, issuer + "/auth/token");
    const code = init.body.get("code");
    const email = code === "collision" ? "a@example.com" : code + "@example.com";
    const id_token = await new SignJWT({ email, email_verified: true })
      .setProtectedHeader({ alg: "RS256", kid: "test" }).setIssuer(issuer).setSubject(code)
      .setAudience("com.cjaratech.nexthit").setIssuedAt().setExpirationTime("5m").sign(apple.privateKey);
    return Response.json({ id_token, refresh_token: "refresh" });
  });
  const sign = code => dj("account/apple", "POST", { code });
  assert.equal((await sign("collision")).status, 400);
  const login = await sign("apple-user");
  assert.equal(login.status, 200);
  assert.equal(login.body.dj.apple, true);
  assert.equal((await sign("apple-user")).status, 200);
  const remove = code => dj("account/delete", "POST", { code }, login.body.token);
  assert.equal((await remove("different")).status, 400);
  assert.equal(revoked, false);
  assert.equal((await remove("apple-user")).status, 200);
  assert.equal(revoked, true);
  assert.equal((await dj("me", "GET", undefined, login.body.token)).status, 401);
});

test("verification codes expire, lock after five guesses and cannot be spent twice concurrently", async t => {
  env.RESEND_API_KEY = "mock";
  env.ACCOUNT_FROM = "accounts@example.com";
  let code;
  t.mock.method(globalThis, "fetch", async (_, init) => {
    code = JSON.parse(init.body).text.match(/\d{8}/)[0];
    return Response.json({});
  });
  const details = { email: "verify@example.com", purpose: "reset" };
  assert.equal((await dj("account/register", "POST", {
    email: details.email, password: "my long test password"
  }, null)).status, 201);
  const send = () => dj("account/code", "POST", details);
  const verify = value => dj("account/verify", "POST", { ...details, code: value, password: "my long test password" });
  assert.equal((await send()).status, 200);
  const wrong = code === "00000000" ? "11111111" : "00000000";
  for (let i = 0; i < 5; i++) assert.equal((await verify(wrong)).status, 400);
  assert.equal((await verify(code)).status, 400);
  now += 61000;
  assert.equal((await send()).status, 200);
  now += 600000;
  assert.equal((await verify(code)).status, 400);
  assert.equal((await send()).status, 200);
  const results = await Promise.all([verify(code), verify(code)]);
  assert.deepEqual(results.map(r => r.status).sort(), [200, 400]);
});

test("signup opens requests immediately and schedules the first email for exactly 24 hours", async t => {
  env.RESEND_API_KEY = "mock";
  env.ACCOUNT_FROM = "accounts@example.com";
  now = base + 10 * hr;
  const joined = now;
  const delivered = [];
  t.mock.method(globalThis, "fetch", async (_, init) => {
    delivered.push(JSON.parse(init.body));
    return Response.json({});
  });
  const email = "immediate@example.invalid", password = "Only a test password!";
  const r = await dj("account/register", "POST", { email, password }, null);
  assert.equal(r.status, 201);
  assert.equal(Date.parse(r.body.dj.verificationDueAt), joined + 24 * hr);
  assert.equal(Date.parse(r.body.dj.verificationDeadline), joined + 7 * 24 * hr);
  const token = r.body.token;
  const e = await dj("events", "POST", { name: "Play now" }, token);
  assert.equal(e.status, 201);
  assert.equal((await dj(eventAction(e.body, "open"), "POST", {}, token)).status, 200);
  assert.equal((await guest(codeFor(e.body), { title: "Test song" })).status, 201);
  assert.equal((await dj("account/resend", "POST", {}, token)).status, 400);
  now += 24 * hr - 1;
  await worker.scheduled({scheduledTime: now}, env);
  assert.equal(delivered.filter(m => m.to[0] === email).length, 0);
  now++;
  await Promise.all([worker.scheduled({scheduledTime: now}, env), worker.scheduled({scheduledTime: now}, env)]);
  assert.equal(delivered.filter(m => m.to[0] === email).length, 1);
  const code = delivered.find(m => m.to[0] === email).text.match(/\d{8}/)[0];
  const confirm = () => dj("account/confirm", "POST", { code }, token);
  const results = await Promise.all([confirm(), confirm()]);
  assert.deepEqual(results.map(r => r.status).sort(), [200, 400]);
  assert.equal((await dj("me", "GET", null, token)).body.verificationDeadline, null);
  assert.equal((await dj("sign-out", "POST", null, token)).body.ok, true);
});

test("provider retry keeps the same email code and resend does not extend the deadline", async t => {
  now = base + 60 * hr;
  const email = "retry@example.invalid";
  const r = await dj("account/register", "POST", { email, password: "A secure test password!" }, null);
  assert.equal(r.status, 201);
  const target = [];
  t.mock.method(globalThis, "fetch", async (_, init) => {
    const body = JSON.parse(init.body);
    if (body.to[0] !== email) return Response.json({});
    target.push([init.headers["Idempotency-Key"], body.text]);
    return new Response(null, { status: target.length === 1 ? 503 : 200 });
  });
  now += 24 * hr;
  await worker.scheduled({scheduledTime: now}, env);
  now += 15 * 60_000 - 1;
  await worker.scheduled({scheduledTime: now}, env);
  assert.equal(target.length, 1);
  now++;
  await worker.scheduled({scheduledTime: now}, env);
  assert.deepEqual(target[0], target[1]);
  assert.equal((await dj("account/resend", "POST", {}, r.body.token)).status, 200);
  await worker.scheduled({scheduledTime: now}, env);
  assert.notEqual(target[1][0], target[2][0]);
  assert.equal((await dj("account/resend", "POST", {}, r.body.token)).status, 429);
  now += 60_000;
  assert.equal((await dj("account/resend", "POST", {}, r.body.token)).status, 200);
  assert.equal((await dj("me", "GET", null, r.body.token)).body.verificationDeadline, r.body.dj.verificationDeadline);
});

test("an unverified DJ expires at seven days despite activity and their QR stops taking requests", async t => {
  now = base + 90 * hr;
  const email = "pending-expiry@example.invalid", password = "An isolated test password!";
  t.mock.method(globalThis, "fetch", async () => Response.json({}));
  const r = await dj("account/register", "POST", { email, password }, null);
  assert.equal(r.status, 201);
  const deadline = Date.parse(r.body.dj.verificationDeadline);
  now = deadline - hr;
  assert.equal((await dj("sign-in", "POST", { email, accessKey: password }, null)).status, 200);
  const evt = await dj("events", "POST", {name: "Pending verification event"}, r.body.token);
  assert.equal((await dj(eventAction(evt.body, "open"), "POST", {}, r.body.token)).status, 200);
  assert.equal((await guest(codeFor(evt.body))).body.state, "open");
  now = deadline - 1;
  const reset = { purpose: "reset", email };
  assert.equal((await dj("account/code", "POST", reset, null)).status, 200);
  const id = (await db.prepare("SELECT id FROM djs WHERE email=?").bind(email).first()).id;
  const resetRow = () => db.prepare("SELECT 1 FROM account_codes WHERE dj_id=?").bind(id).first();
  assert.ok(await resetRow());
  now = deadline;
  assert.equal((await dj("me", "GET", null, r.body.token)).status, 401);
  assert.equal((await dj("sign-in", "POST", { email, accessKey: password }, null)).status, 401);
  assert.deepEqual((await guest(codeFor(evt.body))).body, { state: "closed", name: null });
  assert.equal((await guest(codeFor(evt.body), { title: "Late" })).status, 410);
  await worker.scheduled({ scheduledTime: now }, env);
  assert.equal(await db.prepare("SELECT 1 FROM djs WHERE email=?").bind(email).first(), null);
  assert.equal(await resetRow(), null);
  assert.equal((await guest(codeFor(evt.body), { title: "Too late" })).status, 410);
});

test("cleanup expires verified DJs by last DJ activity, not guest visits", async () => {
  now = base + 365 * 24 * hr;
  const seed = async (email, active) => {
    const id = crypto.randomUUID();
    await db.prepare("INSERT INTO djs (id,email,access_hash,last_active_at) VALUES (?,?,?,?)")
      .bind(id, email, await accessHash(secret, "pilot", email), active).run();
    return id;
  };
  const expired = await seed("inactive@example.invalid", base);
  const kept = await seed("active@example.invalid", base + hr);
  const going = await seed("recent-signin@example.invalid", base + hr);
  const early = now - 15 * 60_000;
  now = early;
  const login = await dj("sign-in", "POST", { email: "recent-signin@example.invalid", accessKey: "recent-signin@example.invalid" }, null);
  assert.equal(login.status, 200);
  const draft = await dj("events", "POST", { name: "Guest cannot prolong account" }, login.body.token);
  await db.prepare("UPDATE events SET dj_id=? WHERE id=?").bind(expired, draft.body.id).run();
  assert.equal((await guest(codeFor(draft.body))).body.state, "draft");
  now += 15 * 60_000;
  assert.equal((await guest(codeFor(draft.body))).body.state, "closed");
  assert.equal((await dj("sign-in", "POST", {
    email: "inactive@example.invalid", accessKey: "inactive@example.invalid"
  }, null)).status, 401);
  await worker.scheduled({scheduledTime: now}, env);
  assert.equal(await db.prepare("SELECT id FROM djs WHERE id=?").bind(expired).first(), null);
  assert.ok(await db.prepare("SELECT id FROM djs WHERE id=?").bind(kept).first());
  assert.equal((await db.prepare("SELECT last_active_at FROM djs WHERE id=?").bind(going).first()).last_active_at, early);
});

test("a reset code cannot be reused after deletion and re-registration", async t => {
  now = base + 370 * 24 * hr;
  const email = "rejoin@example.invalid";
  const password = "A password for this test!";
  let code;
  t.mock.method(globalThis, "fetch", async (_, init) => {
    code = JSON.parse(init.body).text.match(/\d{8}/)[0];
    return Response.json({});
  });
  const register = () => dj("account/register", "POST", { email, password }, null);
  const initial = await register();
  const details = { purpose: "reset", email };
  assert.equal((await dj("account/code", "POST", details, null)).status, 200);
  assert.match(code, /^\d{8}$/);
  assert.equal((await dj("account/delete", "POST", {password}, initial.body.token)).status, 200);
  const next = await register();
  assert.equal(next.status, 201);
  assert.equal((await dj("account/verify", "POST", { ...details, password, code }, null)).status, 400);
  assert.equal((await dj("me", "GET", null, next.body.token)).status, 200);
});

test("authenticated polling refreshes activity no more than once per hour and respects admission budgets", async t => {
  now += 24 * hr;
  const email = "polling@example.invalid", password = "Synthetic polling password";
  const signed = await dj("account/register", "POST", { email, password }, null);
  assert.equal(signed.status, 201);
  const token = signed.body.token;
  const { id } = await db.prepare("SELECT id FROM djs WHERE email=?").bind(email).first();
  await db.batch([
    db.prepare("CREATE TABLE test_activity_writes (id TEXT NOT NULL)"),
    db.prepare(`CREATE TRIGGER test_record_activity_update AFTER UPDATE OF last_active_at ON djs
      BEGIN INSERT INTO test_activity_writes VALUES (NEW.id); END`)
  ]);
  t.after(async () => {
    env.DJ_RATE_LIMIT = allow;
    env.DJ_GLOBAL_LIMIT = allow;
    await db.batch([db.prepare("DROP TRIGGER test_record_activity_update"), db.prepare("DROP TABLE test_activity_writes")]);
  });
  const count = async () => (await db.prepare("SELECT count(*) AS n FROM test_activity_writes WHERE id=?").bind(id).first()).n;
  const evt = await dj("events", "POST", { name: "Poll safely" }, token);
  assert.equal(evt.status, 201);
  now += hr / 2;
  for (let i=0;i<5;i++) assert.equal((await dj(eventAction(evt.body, "queue"), "GET", null, token)).status, 200);
  assert.equal(await count(), 0);
  now += hr;
  const reads = await Promise.all(Array.from({length:10}, () => dj("events", "GET", null, token)));
  assert.ok(reads.every(r => r.status === 200));
  assert.equal(await count(), 1);

  // A denied rate-limit binding must stop before any auth activity write.
  now += 2 * hr;
  env.DJ_GLOBAL_LIMIT = {limit: async () => ({success:false})};
  assert.equal((await dj("events", "GET", null, token)).status, 429);
  env.DJ_GLOBAL_LIMIT = allow;
  env.DJ_RATE_LIMIT = {limit: async ({key}) => ({success:!key.includes(":dj:")})};
  assert.equal((await dj(eventAction(evt.body, "queue"), "GET", null, token)).status, 429);
  assert.equal(await count(), 1);
  env.DJ_RATE_LIMIT = allow;
  assert.equal((await dj(eventAction(evt.body, "queue"), "GET", null, token)).status, 200);
  assert.equal(await count(), 2);
  // The guest QR is independent of authenticated DJ throttles.
  env.DJ_GLOBAL_LIMIT = {limit: async () => ({success:false})};
  assert.equal((await guest(codeFor(evt.body))).body.state, "draft");
});

test("pending and verified event limits are atomic and old preprinted QR links age out", async () => {
  now += 24 * hr;
  const email = "draft-cap@example.invalid", password = "Synthetic draft password";
  const reg = await dj("account/register", "POST", {email,password}, null);
  assert.equal(reg.status, 201);
  const token = reg.body.token;
  const results = await Promise.all(Array.from({length:8},(_,i) => dj("events", "POST", {name:`Draft ${i}`},token)));
  assert.equal(results.filter(r=>r.status===201).length,3);
  assert.equal(results.filter(r=>r.status===429).length,5);
  const event=results.find(r=>r.status===201).body;
  const qr=codeFor(event);
  assert.equal((await guest(qr)).body.state,"draft");
  assert.equal((await dj(eventAction(event,"open"),"POST",null,token)).status,200);
  assert.equal((await guest(qr,{title:"Legitimate request"},"192.0.2.35")).status,201);
  assert.equal((await dj("events","POST",{name:"Over pending cap"},token)).status,429);
  // Simulate verified status, then pre-existing long-lived drafts. The ordinary
  // user flow still opens a QR until its documented 365-day draft cutoff.
  const {id:owner}=await db.prepare("UPDATE djs SET verification_deadline=NULL, verification_due_at=NULL, verification_generation=NULL, verification_next_at=NULL WHERE email=? RETURNING id").bind(email).first();
  const stale = now-365*24*hr;
  const oldDraft = crypto.randomUUID(), validDraft = crypto.randomUUID(), oldCode=randomToken(24), validCode=randomToken(24);
  await db.batch([
    db.prepare("INSERT INTO events(id,dj_id,guest_token,name,duration,created_at) VALUES (?,?,?,?,?,?)")
      .bind(oldDraft,owner,oldCode,"Expired old draft",24,stale),
    db.prepare("INSERT INTO events(id,dj_id,guest_token,name,duration,created_at) VALUES (?,?,?,?,?,?)")
      .bind(validDraft,owner,validCode,"Valid draft",24,stale+1),
    ...Array.from({length:46},(_,i)=>db.prepare("INSERT INTO events(id,dj_id,guest_token,name,duration,created_at) VALUES (?,?,?,?,?,?)")
      .bind(crypto.randomUUID(),owner,randomToken(24),`Retained draft ${i}`,24,now-2*hr))
  ]);
  assert.equal((await dj("events","GET",null,token)).body.events.length,50);
  assert.equal((await dj("events","POST",{name:"Over verified cap"},token)).status,429);
  assert.deepEqual((await guest(oldCode)).body,{name:null,state:"closed"});
  assert.equal((await dj(`events/${oldDraft}/open`,"POST",null,token)).status,404);
  assert.equal((await dj(`events/${oldDraft}/queue`,"GET",null,token)).status,404);
  assert.equal((await dj(`events/${oldDraft}/alerts`,"PATCH",{alerts:"off"},token)).status,404);
  assert.equal((await guest(validCode)).body.state,"draft");
  assert.equal((await dj(`events/${validDraft}/open`,"POST",null,token)).status,200);
  assert.equal((await guest(validCode)).body.state,"open");
  await worker.scheduled({scheduledTime:now}, {...env,RESEND_API_KEY:undefined});
  assert.equal(await db.prepare("SELECT id FROM events WHERE id=?").bind(oldDraft).first(),null);
});

test("signup and provider mail quotas are shared and reserved before delivery", async t => {
  now = Math.ceil((now+24*hr)/(24*hr))*(24*hr);
  const day=Math.floor(now/(24*hr));
  await db.prepare("INSERT INTO daily_limits VALUES ('signup',?,19)").bind(day).run();
  const register=(name,ip)=>call("/api/dj/account/register",{method:"POST",body:{email:`${name}@example.invalid`,password:"Synthetic quota password!"},ip});
  const signups=await Promise.all([register("quota-one","192.0.2.71"),register("quota-two","192.0.2.72")]);
  assert.equal(signups.filter(r=>r.status===201).length,1);
  assert.equal(signups.filter(r=>r.status===429).length,1);
  const allowedEmail=signups[0].status===201?"quota-one@example.invalid":"quota-two@example.invalid";
  const delivered=[];
  Object.assign(env,{RESEND_API_KEY:"mock",ACCOUNT_FROM:"accounts@example.com"});
  t.mock.method(globalThis,"fetch",async (url,init)=>{
    assert.equal(url,"https://api.resend.com/emails");
    delivered.push(JSON.parse(init.body).to[0]);
    return Response.json({});
  });
  await db.batch([
    db.prepare("INSERT INTO daily_limits VALUES ('recovery-mail',?,24)").bind(day),
    db.prepare("INSERT INTO daily_limits VALUES ('verification-mail',?,24)").bind(day)
  ]);
  const secondID=crypto.randomUUID();
  await db.prepare("INSERT INTO djs(id,email,access_hash,last_active_at,verification_due_at,verification_deadline,verification_generation,verification_next_at) VALUES (?,?,?,?,?,?,?,?)")
    .bind(secondID,"quota-second@example.invalid",await accessHash(secret,"pilot","synthetic-only"),now,now,now+6*24*hr,crypto.randomUUID(),now).run();
  await db.prepare("UPDATE djs SET verification_due_at=?,verification_next_at=? WHERE email=?").bind(now,now,allowedEmail).run();
  // Isolate scheduled verification candidates from earlier fixture accounts.
  await db.prepare("UPDATE djs SET verification_next_at=NULL WHERE email NOT IN (?,?)").bind(allowedEmail,"quota-second@example.invalid").run();
  const reset=(email,ip)=>call("/api/dj/account/code",{method:"POST",body:{email,purpose:"reset"},ip});
  const recoveries=await Promise.all([reset(allowedEmail,"192.0.2.81"),reset("quota-second@example.invalid","192.0.2.82")]);
  assert.deepEqual(recoveries.map(r=>r.status).sort(),[200,429]);
  assert.equal(delivered.length,1);
  await Promise.all([worker.scheduled({scheduledTime:now},env),worker.scheduled({scheduledTime:now},env)]);
  assert.equal(delivered.length,2);
  const deferred=await db.prepare("SELECT COUNT(*) AS n FROM djs WHERE verification_next_at=?").bind(now+24*hr).first();
  assert.equal(deferred.n,1);
  // Exactly one deferred verification can resume on the next day without
  // resetting the still-valid account deadline or reusing the previous quota.
  now+=24*hr;
  await worker.scheduled({scheduledTime:now},env);
  assert.equal(delivered.length,3);
});

test("synthetic SQL and markup-like text stays literal and accounts remain isolated", async () => {
  now += 24 * hr;
  const details=[["literal-a@example.invalid","192.0.2.91"],["literal-b@example.invalid","192.0.2.92"]];
  const accounts=[];
  for(const [email,ip] of details) {
    const r=await call("/api/dj/account/register",{method:"POST",body:{email,password:"Only a synthetic safe password"},ip});
    assert.equal(r.status,201);
    accounts.push(r.body.token);
  }
  const bad=await call("/api/dj/sign-in",{method:"POST",body:{email:details[0][0],accessKey:"' OR 1=1 --"},ip:"192.0.2.93"});
  assert.equal(bad.status,401);
  const name="DJ's <b>literal</b>";
  const evt=await dj("events","POST",{name},accounts[0]);
  assert.equal(evt.status,201);
  await dj(eventAction(evt.body,"open"),"POST",null,accounts[0]);
  const title="Track ' OR 1=1 -- <b>literal</b>";
  const r=await guest(codeFor(evt.body),{title},"192.0.2.95");
  assert.equal(r.status,201);
  const own=await dj(eventAction(evt.body,"queue"),"GET",null,accounts[0]);
  assert.equal(own.body.event.name,name);
  assert.equal(own.body.songs[0].title,title);
  assert.equal((await dj(eventAction(evt.body,"queue"),"GET",null,accounts[1])).status,404);
  assert.equal((await dj("events","GET",null,accounts[1])).body.events.length,0);
});

test("catalog selection validates UUID against bounded static asset, keeps manual submission and queues isolated", async () => {
  async function fixtureAccount(label, ip) {
    const email=label+"-"+crypto.randomUUID()+"@example.test", key=randomToken();
    await db.prepare("INSERT INTO djs (id,email,access_hash) VALUES (?,?,?)")
      .bind(crypto.randomUUID(),email,await accessHash(secret,"pilot",key)).run();
    const login=await call("/api/dj/sign-in",{method:"POST",body:{email,accessKey:key},ip});
    assert.equal(login.status,200);
    return login.body.token;
  }
  const owner=await fixtureAccount("catalog-owner","192.0.2.190");
  const other=await fixtureAccount("catalog-other","198.51.100.190");
  const create = await dj("events", "POST", { name: "Catalog security fixture", duration: 24 }, owner);
  assert.equal(create.status, 201);
  const event = create.body;
  await dj(eventAction(event, "open"), "POST", null, owner);
  const id="abcdef00-1234-4abc-8abc-012345678901";
  const originalAssets=env.ASSETS;
  env.ASSETS={fetch:async request=>{
    assert.equal(new URL(request.url).pathname,"/catalog/20261217/lookup/abc.json");
    return new Response(JSON.stringify([[id,"Canción de prueba","Catalog Test Artist"]]));
  }};
  try {
    const code=codeFor(event);
    assert.equal((await guest(code,{catalogId:"../abc"}, "198.51.100.191")).status,400);
    assert.equal((await guest(code,{catalogId:id,title:"Forged"}, "198.51.100.191")).status,400);
    assert.equal((await guest(code,{catalogId:"abcdef00-1234-4abc-8abc-012345678902"},"198.51.100.191")).status,400);
    assert.equal((await guest(code,{catalogId:id},"198.51.100.191")).status,201);
    assert.equal((await guest(code,{catalogId:id},"192.0.2.192")).status,201);
    const queue=await dj(eventAction(event,"queue"),"GET",null,owner);
    assert.equal(queue.body.songs.length,1);
    assert.equal(queue.body.songs[0].title,"Canción de prueba");
    assert.equal(queue.body.songs[0].count,2);
    assert.equal((await dj(eventAction(event,"queue"),"GET",null,other)).status,404);
    // Bound SQL values and display text never change database schema.
    const manual=await guest(code,{title:"Robert'); DROP TABLE songs; --",artist:"Manual artist"},"198.51.101.193");
    assert.equal(manual.status,201);
    const safe=await dj(eventAction(event,"queue"),"GET",null,owner);
    assert.equal(safe.body.songs.length,2);
    assert.ok(safe.body.songs.some(s=>s.title.includes("DROP TABLE")));
    await dj(`events/${event.id}`,"DELETE",null,owner);
  } finally { env.ASSETS=originalAssets; }
});
