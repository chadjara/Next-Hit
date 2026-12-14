import { APIError, invalid } from "./validation.mjs";
import { accessHash, base64url, randomToken } from "./crypto.mjs";
import { createRemoteJWKSet, importPKCS8, jwtVerify, SignJWT } from "jose";

const minute = 60000;
const encoder = new TextEncoder();
const unavailable = () => new APIError(503, "configuration", "This sign-in method is temporarily unavailable.");
const denied = () => invalid("Check the code or request a new one.");
const limited = () => new APIError(429, "limit", "Too many attempts. Try again in a few minutes.");

async function limit(store, key, max) {
  const row = await store.query(`INSERT INTO login_limits VALUES (?, ?, 1)
    ON CONFLICT(ip_hash,bucket) DO UPDATE SET attempts=attempts+1 WHERE attempts < ?
    RETURNING attempts`, key, Math.floor(store.now / (10 * minute)), max).first();
  if (!row) throw limited();
}

// Workers Web Crypto caps PBKDF2 at 100,000 iterations. Pepper independently of the salt.
export async function passwordHash(env, password, salt = randomToken(16)) {
  const input = await accessHash(env.AUTH_PEPPER, "password", password);
  const key = await crypto.subtle.importKey("raw", encoder.encode(input), "PBKDF2", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits({
    name: "PBKDF2", salt: encoder.encode(salt), iterations: 100000, hash: "SHA-256"
  }, key, 256);
  return "v1:" + salt + ":" + base64url(new Uint8Array(bits));
}

export function credential(env, key, stored) {
  return stored.startsWith("v1:") ? passwordHash(env, key, stored.split(":")[1]) : accessHash(env.AUTH_PEPPER, "pilot", key);
}

export async function emailAccount(store, fields, send) {
  const { env, now } = store;
  const email = typeof fields.email === "string" ? fields.email.trim().toLowerCase() : "";
  const { purpose, password } = fields;
  if (email.length > 254 || !/^[a-z0-9._%+'-]+@[a-z0-9.-]+\.[a-z]{2,}$/.test(email)) throw invalid("Enter a valid email address.");
  if (!["register", "reset"].includes(purpose)) throw invalid("Choose an account action.");
  const address = await accessHash(env.AUTH_PEPPER, "address", email);
  const proof = code => accessHash(env.AUTH_PEPPER, purpose, address + ":" + code);
  if (send) {
    if (!env.RESEND_API_KEY || !env.ACCOUNT_FROM) throw unavailable();
    await limit(store, await store.ip("send"), 8);
    await limit(store, address, 3);
    await limit(store, "account-mail", 60);
    const code = String(crypto.getRandomValues(new Uint32Array(1))[0] % 100000000).padStart(8, "0");
    const hash = await proof(code);
    const inserted = await store.query(`INSERT INTO account_codes VALUES (?,?,?,0)
      ON CONFLICT(address_hash) DO UPDATE SET proof=excluded.proof, expires_at=excluded.expires_at, attempts=0
      WHERE account_codes.expires_at <= ? RETURNING proof`, address, hash, now + 10 * minute, now + 9 * minute).first();
    if (!inserted) throw limited();
    const existing = await store.query("SELECT apple_id FROM djs WHERE email=?", email).first();
    const action = purpose === "register" ? "create your account" : "reset your password";
    const text = existing?.apple_id ? "Use Sign in with Apple for this Next Hit account."
      : existing && purpose === "register" ? "You already have a Next Hit account. Sign in or choose Forgot Password."
      : !existing && purpose === "reset" ? "There is no Next Hit account for this email. Choose Create Account to register."
      : `Use ${code} to ${action}. This code expires in 10 minutes.`;
    try {
      const response = await fetch("https://api.resend.com/emails", {
        method: "POST", headers: { Authorization: "Bearer " + env.RESEND_API_KEY, "Content-Type": "application/json" },
        body: JSON.stringify({ from: env.ACCOUNT_FROM, to: [email], subject: "Next Hit account request",
          text: text + "\n\nIf you didn’t request this, ignore this message." }),
        signal: AbortSignal.timeout(7000)
      });
      if (!response.ok) throw unavailable();
    } catch {
      await store.query("DELETE FROM account_codes WHERE address_hash=? AND proof=?", address, hash).run();
      throw new APIError(503, "mail", "Couldn’t send the email. Try again later.");
    }
    return { ok: true };
  }

  if (typeof password !== "string" || password.length < 12 || password.length > 128 || password !== password.trim())
    throw invalid("Use 12–128 characters with no spaces at either end.");
  if (typeof fields.code !== "string" || !/^\d{8}$/.test(fields.code)) throw denied();
  await limit(store, await store.ip("verify"), 15);
  const record = await store.query(`UPDATE account_codes SET attempts=attempts+1 WHERE address_hash=? AND
    expires_at>? AND attempts<5 RETURNING proof`, address, now).first();
  if (!record || record.proof !== await proof(fields.code)) throw denied();
  const hash = await passwordHash(env, password);
  const valid = "SELECT 1 FROM account_codes WHERE address_hash=? AND proof=? AND expires_at>?";
  const args = [address, record.proof, store.now];
  const change = purpose === "register"
    ? store.query(`INSERT OR IGNORE INTO djs(id,email,access_hash) SELECT ?,?,? WHERE EXISTS (${valid})`,
        crypto.randomUUID(), email, hash, ...args)
    : store.query(`UPDATE djs SET access_hash=? WHERE email=? AND apple_id IS NULL AND EXISTS (${valid})`,
        hash, email, ...args);
  const [result] = await store.db.batch([change,
    store.query("DELETE FROM account_codes WHERE address_hash=? AND proof=?", address, record.proof)]);
  if (!result.meta.changes) throw denied();
  const dj = await store.query("SELECT id,email,alerts FROM djs WHERE email=?", email).first();
  return store.session(dj, hash);
}

const issuer = "https://appleid.apple.com";
const client = "com.cjaratech.nexthit";
const keys = createRemoteJWKSet(new URL(issuer + "/auth/keys"));
export async function appleAccount(store, fields, deleting) {
  const { APPLE_TEAM_ID, APPLE_KEY_ID, APPLE_PRIVATE_KEY } = store.env;
  if (!APPLE_PRIVATE_KEY || !APPLE_TEAM_ID || !APPLE_KEY_ID) throw unavailable();
  if (typeof fields.code !== "string" || !fields.code) throw invalid("Sign in with Apple again.");
  await limit(store, await store.ip("apple"), 12);
  const secret = await new SignJWT({}).setProtectedHeader({ alg: "ES256", kid: APPLE_KEY_ID })
    .setIssuer(APPLE_TEAM_ID).setSubject(client).setAudience(issuer).setIssuedAt().setExpirationTime("5m")
    .sign(await importPKCS8(APPLE_PRIVATE_KEY.replaceAll("\\n", "\n"), "ES256"));
  const post = async (path, params) => {
    const response = await fetch(issuer + "/auth/" + path, {
      method: "POST", body: new URLSearchParams({ client_id: client, client_secret: secret, ...params }),
      signal: AbortSignal.timeout(5000)
    });
    if (!response.ok) throw invalid("Apple couldn’t confirm your account. Sign in with Apple again.");
    return response;
  };
  // Apple exchanges each authorization code only once, for this bundle ID.
  const tokens = await (await post("token", { grant_type: "authorization_code", code: fields.code })).json();
  const { payload } = await jwtVerify(tokens.id_token, keys, {
    issuer, audience: client, algorithms: ["RS256"], requiredClaims: ["exp","sub","iat"], maxTokenAge: "10m"
  });
  if (!payload.sub) throw invalid("Missing Apple identity.");
  if (deleting) {
    if (deleting.apple_id !== payload.sub || !tokens.refresh_token) throw invalid("Use the same Apple account to delete this account.");
    await post("revoke", { token: tokens.refresh_token, token_type_hint: "refresh_token" });
    return;
  }
  if (typeof payload.email === "string" && [true,"true"].includes(payload.email_verified)) {
    await store.query("INSERT OR IGNORE INTO djs(id,email,access_hash,apple_id) VALUES (?,?,?,?)",
      crypto.randomUUID(), payload.email.toLowerCase(), randomToken(), payload.sub).run();
  }
  const dj = await store.query("SELECT * FROM djs WHERE apple_id=?", payload.sub).first();
  if (!dj) throw invalid("Try signing in with your existing email and password, or share a verified email with Apple.");
  return store.session(dj, dj.access_hash);
}

export async function removeAccount(store, dj, fields) {
  if (dj.apple_id) await appleAccount(store, fields, dj);
  else {
    await limit(store, await store.ip("delete"), 5);
    if (typeof fields.password !== "string" ||
        await credential(store.env, fields.password, dj.access_hash) !== dj.access_hash)
      throw invalid("Check your password.");
  }
  const address = await accessHash(store.env.AUTH_PEPPER, "address", dj.email);
  const [deleted] = await store.db.batch([
    store.query("DELETE FROM djs WHERE id=? AND access_hash=? AND EXISTS (SELECT 1 FROM sessions WHERE id=? AND dj_id=? AND expires_at>?)",
      dj.id, dj.access_hash, dj.session_id, dj.id, store.now),
    store.query("DELETE FROM account_codes WHERE address_hash=?", address)
  ]);
  if (!deleted.meta.changes) throw invalid("Sign in again and retry.");
  return { ok: true };
}
