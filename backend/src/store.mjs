import { credential } from "./accounts.mjs";
import { accountDeadline, accountIdleMs } from "./deadlines.mjs";
import { attempt, networkAttempt, networks, edgeAttempt } from "./limits.mjs";
import { containsLink } from "../public/song-text.js";
import { accessHash, digest, randomToken } from "./crypto.mjs";
import { APIError, alerts, boundedInt, cleanText, djAccessKey, djEmail, durations, guestFields, invalid } from "./validation.mjs";

const minute = 60_000;
const hour = 60 * minute;
const day = 24 * hour;
const draftLifetime = 365 * day;
const draftLimit = 50;
const pendingEventLimit = 3;
const visibleEvent = "(expires_at > ? OR (expires_at IS NULL AND created_at > ?))";
const tidy = timestamp => timestamp == null ? null : new Date(timestamp).toISOString();
export const djProfile = dj => ({
  email: dj.email, apple: !!dj.apple_id, alerts: dj.alerts,
  verificationDueAt: tidy(dj.verification_due_at),
  verificationDeadline: tidy(dj.verification_deadline)
});
const unauthorized = () => new APIError(401, "unauthorized", "Sign in to continue.");
export const missing = () => new APIError(404, "not_found", "This event is unavailable.");
const closed = {
  draft: "Requests aren’t open yet.",
  paused: "The DJ has temporarily paused requests. Check again later.",
  closed: "Requests are closed."
};
export const eventState = (event, now) => {
  if (!event || (event.expires_at == null && event.created_at <= now - draftLifetime)) return "closed";
  if (event.expires_at == null) return "draft";
  return event.closed_at != null || event.expires_at <= now ? "closed" : "open";
};
// Keep the DJ wire value "closed" for compatibility with installed builds.
// For guests, distinguish reversible pauses from permanently expired invitations.
const guestState = (event, now) => event?.closed_at != null && event.expires_at > now
  ? "paused" : eventState(event, now);
const guestInfo = (event, now) => ({ name: event && (event.expires_at == null ? event.created_at > now - draftLifetime : event.expires_at > now) ? event.name : null, state: guestState(event, now) });

function rate(message, seconds) {
  return new APIError(429, "rate_limited", message, { "Retry-After": String(seconds) });
}

function asEvent(row, origin, now) {
  return {
    id: row.id,
    name: row.name,
    duration: row.extended_duration ?? row.duration,
    state: eventState(row, now),
    closesAt: tidy(row.expires_at),
    guestURL: new URL(`/r/${row.guest_token}`, origin).href,
    alerts: row.alerts,
    requestCount: row.request_count
  };
}

// Keep older queues readable without returning guest URLs from any field.
// Existing TestFlight versions require a links array, so send an empty one.
function songText({ title, artist }) {
  return { title: containsLink(title) ? null : title, artist: containsLink(artist) ? null : artist };
}

// Skipping a song gives its places back. The event still stops at twice the cap in total.
const keptRequests = `(SELECT COALESCE(SUM(s.count), 0) FROM songs s
      WHERE s.event_id = e.id AND s.status <> 'skipped')`;

const writeRequest = `
  INSERT INTO requests
    (id, event_id, song_id, submission_id, seq, created_at, ip_hash, title, artist, match_key, site_hash)
  SELECT ?1, e.id, COALESCE(
    (SELECT CASE WHEN COUNT(*) = 1 THEN MIN(s.id) END FROM songs s
      WHERE s.event_id = e.id AND s.match_key = ?2),
    ?1
  ), ?3, e.request_count + 1, ?4, ?5, ?6, ?7, ?2, ?12
  FROM events e JOIN djs d ON d.id = e.dj_id
  WHERE e.guest_token = ?8 AND e.expires_at > ?4 AND e.closed_at IS NULL AND ${accountDeadline} > ?4
    AND e.request_count < ?9 * 2 AND ${keptRequests} < ?9
    AND (SELECT COUNT(*) FROM requests r WHERE r.event_id = e.id AND r.site_hash = ?12) < ?13
    AND (SELECT COUNT(*) FROM requests r WHERE r.event_id = e.id AND r.ip_hash = ?5 AND r.created_at > ?10) < ?11
    AND (SELECT COUNT(*) FROM requests r WHERE r.ip_hash = ?5 AND r.created_at > ?10) < 30
  ON CONFLICT (event_id, submission_id) DO NOTHING
  RETURNING event_id
`;

const snapshot = `
  SELECT e.*, COALESCE((
    SELECT json_group_array(json_object(
      'id', s.id, 'title', s.title, 'artist', s.artist,
      'count', s.count, 'status', s.status, 'firstSequence', s.first_seq, 'lastSequence', s.last_seq
    )) FROM (SELECT * FROM songs WHERE event_id = e.id ORDER BY first_seq) s
  ), '[]') AS songs
  FROM events e WHERE e.id = ? AND e.dj_id = ? AND (e.expires_at > ? OR (e.expires_at IS NULL AND e.created_at > ?))
`;

export class Store {
  constructor(env, clock, request) {
    this.env = env;
    this.db = env.DB;
    this.clock = clock;
    this.request = request;
    this.origin = env.PUBLIC_ORIGIN || new URL(request.url).origin;
    this.cap = boundedInt(env.EVENT_REQUEST_CAP, 150, 250);
    this.rate = boundedInt(env.GUEST_RATE_PER_MINUTE, 20, 30);
    // The rest of the event stays open to guests on other networks.
    this.networkShare = Math.ceil(this.cap * 2 / 3);
  }

  get now() { return this.clock(); }

  query(sql, ...values) {
    return this.db.prepare(sql).bind(...values);
  }

  async network(domain) {
    const { near, site } = networks(this.request.headers.get("cf-connecting-ip") ?? "local");
    const hash = await accessHash(this.env.AUTH_PEPPER, domain, near);
    return { near: hash, site: near === site ? hash : await accessHash(this.env.AUTH_PEPPER, domain, site) };
  }

  async signIn(fields) {
    const email = cleanText(fields.email, 254, "email address")?.toLowerCase();
    const key = djAccessKey(fields.accessKey);
    if (!email || !djEmail.test(email) || !key) {
      throw new APIError(401, "bad_credentials", "Check your email and password.");
    }
    if (!await networkAttempt(this, "login", 12)) throw rate("Too many sign-in attempts. Try again shortly.", 600);
    // Counted for unknown addresses too, so the answer doesn't show which accounts exist.
    // Forgot Password still works, so a stranger's guesses can't shut the owner out.
    if (!await attempt(this, await accessHash(this.env.AUTH_PEPPER, "login-account", email), 30)) {
      throw rate("Too many sign-in attempts for this account. Use Forgot Password, or try again in 10 minutes.", 600);
    }
    const dj = await this.query("SELECT * FROM djs WHERE email=?", email).first();
    const hash = await credential(this.env, key, dj?.access_hash ?? "v1:unknown:");
    if (!dj || dj.apple_id || hash !== dj.access_hash) throw new APIError(401, "bad_credentials", "Check your email and password.");
    return this.session(dj, hash);
  }

  async session(dj, hash) {
    if (!dj) throw unauthorized();
    const token = randomToken();
    const sessionID = await digest(token);
    const now = this.now;
    const expiry = now + 30 * 24 * hour;
    // Credentials, expiry and renewal must agree even when cleanup or a reset races sign-in.
    const [current, inserted] = await this.db.batch([
      this.query(`
        UPDATE djs SET last_active_at = MAX(COALESCE(last_active_at, ?1), ?1)
        WHERE id = ?2 AND access_hash = ?3 AND (${accountDeadline} IS NULL OR ${accountDeadline} > ?1)
        RETURNING email, apple_id, alerts, verification_due_at, verification_deadline
      `, now, dj.id, hash),
      this.query(`
        INSERT INTO sessions (id, dj_id, expires_at)
        SELECT ?, id, ? FROM djs WHERE id = ? AND access_hash = ? AND ${accountDeadline} > ?
      `, sessionID, expiry, dj.id, hash, now)
    ]);
    if (!inserted.meta.changes) throw new APIError(401, "bad_credentials", "Check your email and password.");
    return { token, dj: djProfile(current.results[0]) };
  }

  async auth() {
    const token = this.request.headers.get("authorization")?.match(/^Bearer ([\w-]{43})$/)?.[1];
    if (!token) throw unauthorized();
    const sessionID = await digest(token);
    const now = this.now;
    // Read-only polling must not consume a D1 write on each refresh. Recheck the
    // session in the periodic write so a revoked session cannot renew activity.
    const lookup = () => this.query(`
      SELECT d.* FROM djs d JOIN sessions s ON s.dj_id=d.id
      WHERE s.id=?1 AND s.expires_at>?2 AND ${accountDeadline}>?2
    `, sessionID, now).first();
    let session = await lookup();
    if (!session) throw unauthorized();
    await edgeAttempt(this.env.DJ_RATE_LIMIT, `${this.origin}:dj:${session.id}`);
    if (session.last_active_at < now - hour) {
      session = await this.query(`
        UPDATE djs SET last_active_at=?2
        WHERE id=(SELECT dj_id FROM sessions WHERE id=?1 AND expires_at>?2)
          AND ${accountDeadline}>?2 AND last_active_at<?3
        RETURNING *
      `, sessionID, now, now - hour).first() ?? await lookup();
      if (!session) throw unauthorized();
    }
    return { ...session, session_id: sessionID };
  }

  async signOut(dj) {
    await this.query("DELETE FROM sessions WHERE id = ? AND dj_id = ?", dj.session_id, dj.id).run();
  }

  async preferences(dj, preference) {
    if (!alerts.has(preference)) throw invalid("Select a notification preference.");
    await this.query("UPDATE djs SET alerts = ? WHERE id = ?", preference, dj.id).run();
    return djProfile({ ...dj, alerts: preference });
  }

  async registerDevice(dj, fields) {
    const token = fields.token;
    if (typeof token !== "string" || !/^(?:[0-9a-f]{2}){16,128}$/.test(token)) throw invalid("The notification device could not be registered.");
    const result = await this.query(`
      INSERT INTO devices VALUES (?1, ?2, ?3)
      ON CONFLICT(token) DO UPDATE SET session_id = excluded.session_id, updated_at = excluded.updated_at
      WHERE NOT EXISTS (
        SELECT 1 FROM sessions s JOIN djs d ON d.id = s.dj_id
        WHERE s.id = devices.session_id AND s.dj_id <> ?4 AND s.expires_at > ?3 AND ${accountDeadline} > ?3
      )
    `, token, dj.session_id, this.now, dj.id).run();
    if (!result.meta.changes) {
      throw new APIError(409, "device_in_use", "Sign out of the other Next Hit account on this device first.");
    }
  }

  async events(dj) {
    const { results } = await this.query(`
      SELECT * FROM events WHERE dj_id = ? AND ${visibleEvent}
      ORDER BY created_at DESC, id
    `, dj.id, this.now, this.now - draftLifetime).all();
    return results.map(event => asEvent(event, this.origin, this.now));
  }

  async create(dj, fields) {
    const name = cleanText(fields.name, 90, "event name");
    const duration = fields.duration ?? 24;
    if (!name) throw invalid("Enter an event name.");
    if (!durations.has(duration)) throw invalid("Choose 6, 12, or 24 hours, or 2, 3, 5, 7, or 10 days.");
    const now = this.now;
    // Enforce per-account limits atomically, including pending accounts, rather
    // than trusting a possibly stale profile or a separate count preflight.
    const row = await this.query(`
      INSERT INTO events (id, dj_id, guest_token, name, duration, created_at, extended_duration)
      SELECT ?1, d.id, ?2, ?3, ?4, ?5, ?11 FROM djs d
      WHERE d.id=?6 AND ${accountDeadline}>?5
        AND (SELECT COUNT(*) FROM event_creation_budget WHERE dj_id=d.id AND created_at>?7)<15
        AND (SELECT COUNT(*) FROM events WHERE dj_id=d.id AND
          (expires_at>?5 OR (expires_at IS NULL AND created_at>?8))) <
          CASE WHEN d.verification_deadline IS NULL THEN ?9 ELSE ?10 END
      RETURNING *
    `, crypto.randomUUID(), randomToken(24), name, Math.min(duration, 48), now, dj.id, now-hour, now-draftLifetime, draftLimit, pendingEventLimit, duration > 48 ? duration : null).first();
    if (!row) throw rate("Event limit reached. Wait for an event to expire, or verify your account to increase the limit.", 3600);
    return asEvent(row, this.origin, this.now);
  }

  async open(dj, eventID) {
    const now = this.now;
    const row = await this.query(`
      UPDATE events SET expires_at = COALESCE(expires_at, ? + COALESCE(extended_duration, duration) * 3600000)
      WHERE id = ? AND dj_id = ? AND closed_at IS NULL AND ${visibleEvent}
      RETURNING *
    `, now, eventID, dj.id, now, now-draftLifetime).first();
    if (!row) {
      const event = await this.ownerEvent(dj, eventID);
      if (event.closed_at != null) throw new APIError(409, "event_closed", "Requests are paused. Use Resume Requests to reopen this event.");
      throw missing();
    }
    return asEvent(row, this.origin, this.now);
  }

  async close(dj, eventID) {
    const row = await this.query(`
      UPDATE events SET closed_at = COALESCE(closed_at, ?)
      WHERE id = ? AND dj_id = ? AND expires_at > ? RETURNING *
    `, this.now, eventID, dj.id, this.now).first();
    if (!row) {
      await this.ownerEvent(dj, eventID);
      throw new APIError(409, "event_not_open", "Open requests before pausing the event.");
    }
    return asEvent(row, this.origin, this.now);
  }

  // Explicit resume cannot start a draft, renew a cutoff or reopen an expired
  // event. The owner and still-valid session/account are checked in the write.
  async resume(dj, eventID) {
    const now = this.now;
    const row = await this.query(`
      UPDATE events SET closed_at = NULL
      WHERE id = ?1 AND dj_id = ?2 AND expires_at > ?3
        AND EXISTS (SELECT 1 FROM djs d JOIN sessions s ON s.dj_id = d.id
          WHERE d.id = events.dj_id AND s.id = ?4
            AND s.expires_at > ?3 AND ${accountDeadline} > ?3)
      RETURNING *
    `, eventID, dj.id, now, dj.session_id).first();
    if (!row) {
      const event = await this.ownerEvent(dj, eventID);
      if (event.expires_at == null) throw new APIError(409, "event_not_open", "Open requests before resuming the event.");
      throw missing();
    }
    return asEvent(row, this.origin, this.now);
  }

  // Explicit deletion is owner-only. A single SQL statement checks the active
  // account/session and cascades to all requests, songs and queued alerts.
  async deleteEvent(dj, eventID) {
    const now = this.now;
    const row = await this.query(`
      DELETE FROM events
      WHERE id = ?1 AND dj_id = ?2 AND EXISTS (
        SELECT 1 FROM djs d JOIN sessions s ON s.dj_id = d.id
        WHERE d.id = events.dj_id AND s.id = ?3
          AND s.expires_at > ?4 AND ${accountDeadline} > ?4
      )
      RETURNING id
    `, eventID, dj.id, dj.session_id, now).first();
    if (!row) throw missing();
  }

  async override(dj, eventID, preference) {
    if (preference !== null && !alerts.has(preference)) throw invalid("Select a notification preference.");
    const row = await this.query(`
      UPDATE events SET alerts = ? WHERE id = ? AND dj_id = ? AND ${visibleEvent}
      RETURNING *
    `, preference, eventID, dj.id, this.now, this.now-draftLifetime).first();
    if (!row) throw missing();
    return asEvent(row, this.origin, this.now);
  }

  async ownerEvent(dj, eventID) {
    const row = await this.query(`
      SELECT * FROM events WHERE id = ? AND dj_id = ? AND ${visibleEvent}
    `, eventID, dj.id, this.now, this.now-draftLifetime).first();
    if (!row) throw missing();
    return row;
  }

  async queue(dj, eventID) {
    const row = await this.query(snapshot, eventID, dj.id, this.now, this.now-draftLifetime).first();
    const now = this.now;
    if (!row || (row.expires_at != null && row.expires_at <= now)) throw missing();
    const songs = JSON.parse(row.songs).map(song => ({ ...song, ...songText(song), links: [] }));
    return { event: asEvent(row, this.origin, now), songs, updatedAt: tidy(now) };
  }

  async mark(dj, eventID, songID, status) {
    const row = await this.query(`
      UPDATE songs SET status = ? WHERE id = ? AND event_id = ? AND EXISTS (
        SELECT 1 FROM events WHERE id = ? AND dj_id = ? AND expires_at > ?
      ) RETURNING id
    `, status, songID, eventID, eventID, dj.id, this.now).first();
    if (!row) throw missing();
  }

  async guestEvent(code, submissionID = null) {
    // A replay must satisfy the same expiry checks as a new request.
    const event = await this.query(`
      SELECT e.name, e.expires_at, e.created_at, e.closed_at, e.request_count, ${accountDeadline} AS account_deadline,
             r.id AS replay, r.title, r.artist
      FROM events e JOIN djs d ON d.id = e.dj_id
      LEFT JOIN requests r ON r.event_id = e.id AND r.submission_id = ?
      WHERE e.guest_token = ? AND ${accountDeadline} > ? AND (e.expires_at IS NOT NULL OR e.created_at > ?)
    `, submissionID, code, this.now, this.now-draftLifetime).first();
    return event?.account_deadline > this.now ? event : null;
  }

  async guest(code) {
    return guestInfo(await this.guestEvent(code), this.now);
  }

  async submit(code, body) {
    const fields = guestFields(body);
    const { near, site } = await this.network("guest");
    const now = this.now;
    const result = await this.query(writeRequest,
      crypto.randomUUID(), fields.matchKey, fields.submissionId, now, near, fields.title,
      fields.artist, code, this.cap, now - minute, this.rate, site, this.networkShare
    ).first();
    if (result) return { saved: true, eventID: result.event_id, title: fields.title, artist: fields.artist };
    const event = await this.guestEvent(code, fields.submissionId);
    const state = guestState(event, this.now);
    if (state !== "open") throw new APIError(state === "closed" ? 410 : 409, state, closed[state]);
    if (event.replay) return { saved: true, eventID: null, ...songText(event) };
    const used = await this.query(`SELECT ${keptRequests} AS kept,
      (SELECT COUNT(*) FROM requests r WHERE r.event_id = e.id AND r.site_hash = ?) AS network
      FROM events e WHERE e.guest_token = ?`, site, code).first();
    if (event.request_count >= this.cap * 2 || used?.kept >= this.cap) {
      throw new APIError(503, "capacity", "This event’s request limit has been reached. Please try again later.", { "Retry-After": "60" });
    }
    if (used?.network >= this.networkShare) {
      throw rate("This Wi-Fi or connection has sent its share of requests for this event. Try again using mobile data.", 600);
    }
    throw rate("Too many requests in a short time. Try again in a minute.", 60);
  }
}

export async function cleanup(db, now) {
  await db.batch([
    db.prepare("DELETE FROM account_codes WHERE expires_at <= ?").bind(now),
    db.prepare("DELETE FROM djs WHERE verification_deadline <= ?").bind(now),
    db.prepare("DELETE FROM djs WHERE verification_deadline IS NULL AND last_active_at <= ?").bind(now - accountIdleMs),
    db.prepare("DELETE FROM events WHERE expires_at <= ?").bind(now),
    db.prepare("DELETE FROM events WHERE expires_at IS NULL AND created_at <= ?").bind(now-draftLifetime),
    db.prepare("DELETE FROM daily_limits WHERE day < ?").bind(Math.floor(now/day)),
    db.prepare("DELETE FROM event_creation_budget WHERE created_at <= ?").bind(now-hour),
    db.prepare("DELETE FROM sessions WHERE expires_at <= ?").bind(now),
    db.prepare("DELETE FROM login_limits WHERE bucket < ?").bind(Math.floor(now / (10 * minute)))
  ]);
}
