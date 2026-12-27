import { APIError, invalid } from "./validation.mjs";
import { accessHash, base64url, randomToken } from "./crypto.mjs";
import { accountDeadline } from "./deadlines.mjs";
import { attempt, networkAttempt, dailyAttempt } from "./limits.mjs";
import { createRemoteJWKSet, importPKCS8, jwtVerify, SignJWT } from "jose";

const minute = 60000;
const encoder = new TextEncoder();
const unavailable = () => new APIError(503, "configuration", "This sign-in method is temporarily unavailable.");
const denied = () => invalid("Check the code or request a new one.");
const limited = () => new APIError(429, "limit", "Too many attempts. Try again in a few minutes.");

async function limit(store, key, max) {
  if (!await attempt(store, key, max)) throw limited();
}

async function limitNetwork(store, domain, max) {
  if (!await networkAttempt(store, domain, max)) throw limited();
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

const day = 24 * 60 * minute;
// Conservative app-local daily ceilings leave room for other uses of the
// shared email provider. Never auto-upgrade a service plan or retry unboundedly.
const dailySignups = 20;
const dailyVerificationMail = 25;
const dailyRecoveryMail = 25;

function emailAddress(value) {
  const email = typeof value === "string" ? value.trim().toLowerCase() : "";
  if (email.length > 254 || !/^[a-z0-9._%+'-]+@[a-z0-9.-]+\.[a-z]{2,}$/.test(email))
    throw invalid("Enter a valid email address.");
  return email;
}

function checkPassword(password) {
  if (typeof password !== "string" || password.length < 12 || password.length > 128 || password !== password.trim())
    throw invalid("Use 12–128 characters with no spaces at either end.");
}

export async function registerAccount(store, fields) {
  const email = emailAddress(fields.email);
  checkPassword(fields.password);
  await limitNetwork(store, "signup", 6);
  await limit(store, "signup-global", 120);
  const now = store.now;
  if (!await dailyAttempt(store.db, "signup", now, dailySignups)) throw limited();
  const hash = await passwordHash(store.env, fields.password);
  const dj = await store.query(`INSERT INTO djs (
    id,email,access_hash,last_active_at,verification_due_at,verification_deadline,
    verification_generation,verification_next_at
  ) VALUES (?,?,?,?,?,?,?,?) ON CONFLICT(email) DO NOTHING RETURNING *`,
    crypto.randomUUID(), email, hash, now, now + day, now + 7 * day,
    crypto.randomUUID(), now + day).first();
  if (!dj) throw new APIError(409, "account_exists", "Could not create an account. Try signing in or using Forgot Password.");
  return store.session(dj, hash);
}

async function confirmationCode(env, generation) {
  const value = await accessHash(env.AUTH_PEPPER, "email-confirmation", generation);
  const bytes = Uint8Array.from(atob(value.replaceAll("-", "+").replaceAll("_", "/")), x => x.charCodeAt(0));
  const number = new DataView(bytes.buffer).getBigUint64(0);
  return String(number % 100000000n).padStart(8, "0");
}

export async function confirmAccount(store, dj, fields) {
  if (!dj.verification_deadline || !dj.verification_generation ||
      store.now < dj.verification_due_at || typeof fields.code !== "string" || !/^\d{8}$/.test(fields.code)) throw denied();
  await limitNetwork(store, "confirmation", 15);
  const attempt = await store.query(`UPDATE djs SET verification_attempts=verification_attempts+1
    WHERE id=? AND verification_generation=? AND verification_deadline>? AND verification_attempts<5
    RETURNING verification_generation`, dj.id, dj.verification_generation, store.now).first();
  if (!attempt || await confirmationCode(store.env, attempt.verification_generation) !== fields.code) throw denied();
  const confirmed = await store.query(`UPDATE djs SET verification_due_at=NULL,
    verification_deadline=NULL, verification_generation=NULL, verification_next_at=NULL,
    verification_attempts=0, verification_requested_at=NULL, last_active_at=MAX(last_active_at, ?)
    WHERE id=? AND verification_generation=? AND verification_deadline>? RETURNING *`,
    store.now, dj.id, attempt.verification_generation, store.now).first();
  if (!confirmed) throw denied();
  return confirmed;
}

export async function resendConfirmation(store, dj) {
  if (!store.env.RESEND_API_KEY || !store.env.ACCOUNT_FROM) throw unavailable();
  if (!dj.verification_deadline || store.now < dj.verification_due_at)
    throw invalid("You can resend after the first verification email is due.");
  await limitNetwork(store, "confirmation-resend", 8);
  await limit(store, "confirmation-resend:" + dj.id, 3);
  if (dj.verification_requested_at != null && dj.verification_requested_at > store.now - minute) throw limited();
  // Keep the first automatic send (including retries) intact until delivered.
  const queued = await store.query(`UPDATE djs SET verification_generation=?,
    verification_next_at=?, verification_requested_at=?, verification_attempts=0
    WHERE id=? AND verification_deadline>? AND verification_next_at IS NULL
      AND (verification_requested_at IS NULL OR verification_requested_at<=?) RETURNING id`,
    crypto.randomUUID(), store.now, store.now, dj.id, store.now, store.now - minute).first();
  if (!queued) throw invalid("A verification email is already queued.");
  return { ok: true };
}

export async function sendDueConfirmations(db, env, now) {
  if (!env.RESEND_API_KEY || !env.ACCOUNT_FROM) return;
  const { results } = await db.prepare(`SELECT id FROM djs
    WHERE verification_next_at<=? AND verification_deadline>?
    ORDER BY verification_next_at LIMIT 10`).bind(now, now).all();
  await Promise.all(results.map(async ({ id }) => {
    // Claim before sending; a failed provider call is eligible again in 15 minutes.
    const row = await db.prepare(`UPDATE djs SET verification_next_at=?
      WHERE id=? AND verification_next_at<=? AND verification_deadline>?
      RETURNING email, verification_generation`).bind(now + 15 * minute, id, now, now).first();
    if (!row) return;
    if (!await dailyAttempt(db, "verification-mail", now, dailyVerificationMail)) {
      // Defer until the next UTC day rather than hammering the provider or D1.
      await db.prepare(`UPDATE djs SET verification_next_at=?
        WHERE id=? AND verification_generation=? AND verification_next_at=?`)
        .bind((Math.floor(now/day)+1)*day, id, row.verification_generation, now+15*minute).run();
      return;
    }
    try {
      const response = await fetch("https://api.resend.com/emails", {
        method: "POST",
        headers: { Authorization: "Bearer " + env.RESEND_API_KEY, "Content-Type": "application/json",
          "Idempotency-Key": "next-hit-verify/" + row.verification_generation },
        body: JSON.stringify({ from: env.ACCOUNT_FROM, to: [row.email], subject: "Verify your Next Hit email",
          text: "Your Next Hit verification code is " + await confirmationCode(env, row.verification_generation) +
          ". Enter it in the app before your verification deadline. If you didn’t sign up, ignore this email." }),
        signal: AbortSignal.timeout(7000)
      });
      if (!response.ok) throw unavailable();
    } catch {
      console.warn("Could not send a Next Hit verification email; will retry");
      return;
    }
    await db.prepare(`UPDATE djs SET verification_next_at=NULL
      WHERE id=? AND verification_generation=?`).bind(id, row.verification_generation).run();
  }));
}

export async function emailAccount(store, fields, send) {
  const { env, now } = store;
  const email = emailAddress(fields.email);
  const { purpose, password } = fields;
  if (purpose !== "reset") throw invalid("Use Create Account to sign up.");
  const address = await accessHash(env.AUTH_PEPPER, "address", email);
  const proof = code => accessHash(env.AUTH_PEPPER, purpose, address + ":" + code);
  if (send) {
    if (!env.RESEND_API_KEY || !env.ACCOUNT_FROM) throw unavailable();
    await limitNetwork(store, "send", 8);
    await limit(store, address, 3);
    const existing = await store.query(`SELECT id FROM djs WHERE email=? AND apple_id IS NULL
      AND ${accountDeadline}>?`, email, now).first();
    if (!existing) return { ok: true };
    await limit(store, "account-mail", 60);
    const code = String(crypto.getRandomValues(new Uint32Array(1))[0] % 100000000).padStart(8, "0");
    const hash = await proof(code);
    const inserted = await store.query(`INSERT INTO account_codes(address_hash,proof,expires_at,attempts,dj_id)
      VALUES (?,?,?,0,?) ON CONFLICT(address_hash) DO UPDATE SET
      proof=excluded.proof, expires_at=excluded.expires_at, attempts=0, dj_id=excluded.dj_id
      WHERE account_codes.expires_at <= ? RETURNING proof`, address, hash, now + 10 * minute, existing.id, now + 9 * minute).first();
    if (!inserted) throw limited();
    if (!await dailyAttempt(store.db, "recovery-mail", now, dailyRecoveryMail)) {
      await store.query("DELETE FROM account_codes WHERE address_hash=? AND proof=?", address, hash).run();
      throw limited();
    }
    const text = `Use ${code} to reset your password. This code expires in 10 minutes.`;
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

  checkPassword(password);
  if (typeof fields.code !== "string" || !/^\d{8}$/.test(fields.code)) throw denied();
  await limitNetwork(store, "verify", 15);
  const record = await store.query(`UPDATE account_codes SET attempts=attempts+1 WHERE address_hash=? AND
    expires_at>? AND attempts<5 RETURNING proof,dj_id`, address, now).first();
  if (!record || record.proof !== await proof(fields.code)) throw denied();
  const hash = await passwordHash(env, password);
  const change = store.query(`UPDATE djs SET access_hash=? WHERE id=? AND email=? AND apple_id IS NULL
    AND ${accountDeadline}>? AND EXISTS (
      SELECT 1 FROM account_codes WHERE dj_id=djs.id AND proof=? AND expires_at>?
    ) RETURNING *`, hash, record.dj_id, email, store.now, record.proof, store.now);
  const [result] = await store.db.batch([change,
    store.query("DELETE FROM account_codes WHERE address_hash=? AND proof=?", address, record.proof)]);
  if (!result.results.length) throw denied();
  return store.session(result.results[0], hash);
}

const issuer = "https://appleid.apple.com";
const client = "com.cjaratech.nexthit";
const keys = createRemoteJWKSet(new URL(issuer + "/auth/keys"));
export async function appleAccount(store, fields, deleting) {
  const { APPLE_TEAM_ID, APPLE_KEY_ID, APPLE_PRIVATE_KEY } = store.env;
  if (!APPLE_PRIVATE_KEY || !APPLE_TEAM_ID || !APPLE_KEY_ID) throw unavailable();
  if (typeof fields.code !== "string" || !fields.code) throw invalid("Sign in with Apple again.");
  await limitNetwork(store, "apple", 12);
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
    await store.query("INSERT OR IGNORE INTO djs(id,email,access_hash,apple_id,last_active_at) VALUES (?,?,?,?,?)",
      crypto.randomUUID(), payload.email.toLowerCase(), randomToken(), payload.sub, store.now).run();
  }
  const dj = await store.query("SELECT * FROM djs WHERE apple_id=?", payload.sub).first();
  if (!dj) throw invalid("Try signing in with your existing email and password, or share a verified email with Apple.");
  return store.session(dj, dj.access_hash);
}

export async function removeAccount(store, dj, fields) {
  if (dj.apple_id) await appleAccount(store, fields, dj);
  else {
    await limitNetwork(store, "delete", 5);
    if (typeof fields.password !== "string" ||
        await credential(store.env, fields.password, dj.access_hash) !== dj.access_hash)
      throw invalid("Check your password.");
  }
  const deleted = await store.query(
    "DELETE FROM djs WHERE id=? AND access_hash=? AND EXISTS (SELECT 1 FROM sessions WHERE id=? AND dj_id=? AND expires_at>?)",
    dj.id, dj.access_hash, dj.session_id, dj.id, store.now).run();
  if (!deleted.meta.changes) throw invalid("Sign in again and retry.");
  return { ok: true };
}
