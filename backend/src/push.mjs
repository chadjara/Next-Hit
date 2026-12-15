import { base64url } from "./crypto.mjs";
import { accountDeadline } from "./deadlines.mjs";

const minute = 60_000;
const encoder = new TextEncoder();

export const pushEnabled = env => Boolean(env.APNS_TEAM_ID && env.APNS_KEY_ID && env.APNS_PRIVATE_KEY && env.APNS_TOPIC);

export function alertPayload(eventID, count, mode) {
  const message = count === 1 ? "You have a new song request." : `You have ${count} new song requests.`;
  return {
    aps: { alert: { title: "Next Hit", body: message }, sound: "default", "thread-id": eventID },
    eventID,
    alertMode: mode
  };
}

async function signProviderToken(env, now) {
  const pem = env.APNS_PRIVATE_KEY.replace(/\\n/g, "\n").replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  const der = Uint8Array.from(atob(pem), character => character.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const header = { alg: "ES256", kid: env.APNS_KEY_ID };
  const claims = { iss: env.APNS_TEAM_ID, iat: Math.floor(now / 1000) };
  const body = [header, claims].map(value => base64url(encoder.encode(JSON.stringify(value)))).join(".");
  const bytes = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, encoder.encode(body));
  return `${body}.${base64url(new Uint8Array(bytes))}`;
}

let cachedProviderToken;

function providerToken(env, now) {
  if (cachedProviderToken?.key === env.APNS_PRIVATE_KEY && cachedProviderToken.until > now) {
    return cachedProviderToken.token;
  }
  const token = signProviderToken(env, now);
  cachedProviderToken = { key: env.APNS_PRIVATE_KEY, until: now + 50 * minute, token };
  token.catch(() => {
    if (cachedProviderToken?.token === token) cachedProviderToken = undefined;
  });
  return token;
}

const notificationEligibility = `
  SELECT e.id, e.dj_id, COALESCE(e.alerts, d.alerts) AS mode
  FROM events e JOIN djs d ON d.id = e.dj_id
  WHERE e.id = ?1 AND e.closed_at IS NULL AND e.expires_at > ?2 AND ${accountDeadline} > ?2
    AND COALESCE(e.alerts, d.alerts) <> 'off'
`;

export async function queueAlert(env, eventID, now, clock = Date.now, send = fetch) {
  const queued = await env.DB.prepare(`
    INSERT INTO alert_outbox (event_id, pending, due_at)
    SELECT event.id, 1, ?2 + CASE WHEN event.mode = 'grouped' THEN 30000 ELSE 0 END
    FROM (${notificationEligibility}) event WHERE EXISTS (
      SELECT 1 FROM sessions s JOIN devices dev ON dev.session_id = s.id
      WHERE s.dj_id = event.dj_id AND s.expires_at > ?2
    )
    ON CONFLICT(event_id) DO UPDATE SET
      pending = pending + 1,
      due_at = COALESCE(due_at, MAX(excluded.due_at, last_sent_at + 2000))
    RETURNING (SELECT mode FROM (${notificationEligibility})) AS mode
  `).bind(eventID, now).first();
  if (queued?.mode === "every") await flushAlert(env, eventID, clock(), send, clock);
}

export async function flushAlert(env, eventID, now, send = fetch, clock = () => now) {
  // Claim the observed batch atomically. Requests that arrive during delivery get a new batch.
  const [before, update] = await env.DB.batch([
    env.DB.prepare("SELECT pending FROM alert_outbox WHERE event_id = ? AND due_at <= ?").bind(eventID, now),
    env.DB.prepare(`UPDATE alert_outbox SET pending = 0, due_at = NULL, last_sent_at = ?
      WHERE event_id = ? AND due_at <= ?`).bind(now, eventID, now)
  ]);
  if (!update.meta.changes) return;
  const event = await env.DB.prepare(notificationEligibility).bind(eventID, clock()).first();
  if (!event) return;
  const { results: devices } = await env.DB.prepare(`
    SELECT dev.token FROM sessions s JOIN devices dev ON dev.session_id = s.id
    WHERE s.dj_id = ? AND s.expires_at > ? ORDER BY dev.updated_at DESC LIMIT 3
  `).bind(event.dj_id, now).all();
  if (!devices.length) return;
  const token = await providerToken(env, now);
  const endpoint = env.APNS_SANDBOX === "true" ? "https://api.sandbox.push.apple.com" : "https://api.push.apple.com";
  const payload = JSON.stringify(alertPayload(eventID, before.results[0].pending, event.mode));
  const headers = {
    authorization: `bearer ${token}`,
    "apns-topic": env.APNS_TOPIC,
    "apns-push-type": "alert",
    "apns-priority": "10",
    "apns-expiration": "0",
    ...(event.mode === "grouped" ? { "apns-collapse-id": eventID } : {})
  };
  await Promise.allSettled(devices.map(async device => {
    // A session can be revoked or a token reassigned while the APNs request is prepared.
    const eligible = await env.DB.prepare(`
      SELECT 1 FROM (${notificationEligibility}) event
      JOIN sessions s ON s.dj_id = event.dj_id JOIN devices dev ON dev.session_id = s.id
      WHERE s.expires_at > ?2 AND dev.token = ?3
    `).bind(eventID, clock(), device.token).first();
    if (!eligible) return;
    try {
      const response = await send(`${endpoint}/3/device/${device.token}`, { method: "POST", headers, body: payload, signal: AbortSignal.timeout(8000) });
      const reason = response.ok ? null : (await response.json().catch(() => ({}))).reason;
      if (response.status === 410 || reason === "BadDeviceToken") {
        await env.DB.prepare("DELETE FROM devices WHERE token = ? AND updated_at <= ?").bind(device.token, now).run();
      }
      if (!response.ok) console.warn("APNs delivery status", response.status, reason ?? "");
    } catch {
      console.warn("APNs delivery could not be completed");
    }
  }));
}

export async function flushDueAlerts(env, now, clock = Date.now) {
  const { results } = await env.DB.prepare("SELECT event_id FROM alert_outbox WHERE due_at <= ? ORDER BY due_at LIMIT 5").bind(now).all();
  await Promise.allSettled(results.map(({ event_id }) => flushAlert(env, event_id, now, fetch, clock)));
}

export function cleanupDue(scheduledTime) {
  return Math.floor(scheduledTime / minute) % 15 === 0;
}
