import { credential } from "./accounts.mjs";
import { accountDeadline, accountIdleMs } from "./deadlines.mjs";
import { songDetails } from "./metadata.mjs";
import { accessHash, digest, randomToken } from "./crypto.mjs";
import { APIError, alerts, boundedInt, cleanText, djAccessKey, djEmail, durations, guestFields, invalid } from "./validation.mjs";

const minute = 60_000;
const hour = 60 * minute;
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
  closed: "Requests are closed."
};
export const eventState = (event, now) => {
  if (!event) return "closed";
  if (event.expires_at == null) return "draft";
  return event.closed_at != null || event.expires_at <= now ? "closed" : "open";
};
const guestInfo = (event, now) => ({ name: event && (event.expires_at == null || event.expires_at > now) ? event.name : null, state: eventState(event, now) });

function rate(message, seconds) {
  return new APIError(429, "rate_limited", message, { "Retry-After": String(seconds) });
}

function asEvent(row, origin, now) {
  return {
    id: row.id,
    name: row.name,
    duration: row.duration,
    state: eventState(row, now),
    closesAt: tidy(row.expires_at),
    guestURL: new URL(`/r/${row.guest_token}`, origin).href,
    alerts: row.alerts,
    requestCount: row.request_count
  };
}

const writeRequest = `
  INSERT INTO requests
    (id, event_id, song_id, submission_id, seq, created_at, ip_hash, title, artist, match_key, url, provider, track_key)
  SELECT ?1, e.id, COALESCE(
    (SELECT r.song_id FROM requests r
      WHERE r.event_id = e.id AND r.track_key = ?2 LIMIT 1),
    (SELECT CASE WHEN COUNT(*) = 1 THEN MIN(s.id) END FROM songs s
      WHERE s.event_id = e.id AND s.match_key = ?3 AND NOT EXISTS (
        SELECT 1 FROM requests r WHERE r.song_id = s.id AND r.provider = ?4 AND r.track_key <> ?2
      )),
    ?1
  ), ?5, e.request_count + 1, ?6, ?7, ?8, ?9, ?3, ?10, ?4, ?2
  FROM events e JOIN djs d ON d.id = e.dj_id
  WHERE e.guest_token = ?11 AND e.expires_at > ?6 AND e.closed_at IS NULL AND ${accountDeadline} > ?6
    AND e.request_count < ?12
    AND (SELECT COUNT(*) FROM requests r WHERE r.event_id = e.id AND r.ip_hash = ?7 AND r.created_at > ?13) < ?14
    AND (SELECT COUNT(*) FROM requests r WHERE r.ip_hash = ?7 AND r.created_at > ?13) < 30
  ON CONFLICT (event_id, submission_id) DO NOTHING
  RETURNING event_id, song_id
`;

// A provider lookup can outlast the event or account that accepted the request.
const activeRequestOwner = `EXISTS (
  SELECT 1 FROM events e JOIN djs d ON d.id = e.dj_id
  WHERE e.id = event_id AND e.expires_at > ? AND ${accountDeadline} > ?
)`;

const snapshot = `
  SELECT e.*, COALESCE((
    SELECT json_group_array(json_object(
      'id', s.id, 'title', s.title, 'artist', s.artist,
      'count', s.count, 'status', s.status, 'firstSequence', s.first_seq, 'lastSequence', s.last_seq,
      'links', json(COALESCE((
        SELECT json_group_array(json_object('url', l.url, 'provider', l.provider))
        FROM (
          SELECT r.url, r.provider FROM requests r WHERE r.song_id = s.id AND r.url IS NOT NULL
          GROUP BY r.url, r.provider ORDER BY MIN(r.seq)
        ) l
      ), '[]'))
    )) FROM (SELECT * FROM songs WHERE event_id = e.id ORDER BY first_seq) s
  ), '[]') AS songs
  FROM events e WHERE e.id = ? AND e.dj_id = ? AND (e.expires_at IS NULL OR e.expires_at > ?)
`;

export class Store {
  constructor(env, clock, request) {
    this.env = env;
    this.db = env.DB;
    this.clock = clock;
    this.request = request;
    this.origin = env.PUBLIC_ORIGIN || new URL(request.url).origin;
    this.cap = boundedInt(env.EVENT_REQUEST_CAP, 150, 250);
    this.rate = boundedInt(env.GUEST_RATE_PER_MINUTE, 8, 30);
  }

  get now() { return this.clock(); }

  query(sql, ...values) {
    return this.db.prepare(sql).bind(...values);
  }

  async ip(domain) {
    const address = this.request.headers.get("cf-connecting-ip") ?? "local";
    return accessHash(this.env.AUTH_PEPPER, domain, address);
  }

  async signIn(fields) {
    const email = cleanText(fields.email, 254, "email address")?.toLowerCase();
    const key = djAccessKey(fields.accessKey);
    if (!email || !djEmail.test(email) || !key) {
      throw new APIError(401, "bad_credentials", "Check your email and password.");
    }
    const ip = await this.ip("login");
    const attempts = await this.query(`
      INSERT INTO login_limits VALUES (?, ?, 1)
      ON CONFLICT(ip_hash,bucket) DO UPDATE SET attempts = attempts + 1 WHERE attempts < 12
      RETURNING attempts
    `, ip, Math.floor(this.now / (10 * minute))).first();
    if (!attempts) throw rate("Too many sign-in attempts. Try again shortly.", 600);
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
    // Only an unexpired DJ session can advance activity. Guest requests never touch it.
    const session = await this.query(`
      UPDATE djs SET last_active_at = MAX(last_active_at, ?2)
      WHERE id = (SELECT dj_id FROM sessions WHERE id = ?1 AND expires_at > ?2)
        AND ${accountDeadline} > ?2
      RETURNING *
    `, sessionID, this.now).first();
    if (!session) throw unauthorized();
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
      SELECT * FROM events WHERE dj_id = ? AND (expires_at IS NULL OR expires_at > ?)
      ORDER BY created_at DESC, id
    `, dj.id, this.now).all();
    return results.map(event => asEvent(event, this.origin, this.now));
  }

  async create(dj, fields) {
    const name = cleanText(fields.name, 90, "event name");
    const duration = fields.duration ?? 24;
    if (!name) throw invalid("Enter an event name.");
    if (!durations.has(duration)) throw invalid("Choose 6, 12, 24, or 48 hours.");
    const row = await this.query(`
      INSERT INTO events (id, dj_id, guest_token, name, duration, created_at)
      SELECT ?, ?, ?, ?, ?, ? WHERE (
        SELECT COUNT(*) FROM events WHERE dj_id = ? AND created_at > ?
      ) < 15 RETURNING *
    `, crypto.randomUUID(), dj.id, randomToken(24), name, duration, this.now, dj.id, this.now - hour).first();
    if (!row) throw rate("Too many events were created recently. Try again later.", 3600);
    return asEvent(row, this.origin, this.now);
  }

  async open(dj, eventID) {
    const now = this.now;
    const row = await this.query(`
      UPDATE events SET expires_at = COALESCE(expires_at, ? + duration * 3600000)
      WHERE id = ? AND dj_id = ? AND closed_at IS NULL AND (expires_at IS NULL OR expires_at > ?)
      RETURNING *
    `, now, eventID, dj.id, now).first();
    if (!row) {
      const event = await this.ownerEvent(dj, eventID);
      if (event.closed_at != null) throw new APIError(409, "event_closed", "Requests have already closed.");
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
      throw new APIError(409, "event_not_open", "Open requests before closing the event.");
    }
    return asEvent(row, this.origin, this.now);
  }

  async override(dj, eventID, preference) {
    if (preference !== null && !alerts.has(preference)) throw invalid("Select a notification preference.");
    const row = await this.query(`
      UPDATE events SET alerts = ? WHERE id = ? AND dj_id = ? AND (expires_at IS NULL OR expires_at > ?)
      RETURNING *
    `, preference, eventID, dj.id, this.now).first();
    if (!row) throw missing();
    return asEvent(row, this.origin, this.now);
  }

  async ownerEvent(dj, eventID) {
    const row = await this.query(`
      SELECT * FROM events WHERE id = ? AND dj_id = ? AND (expires_at IS NULL OR expires_at > ?)
    `, eventID, dj.id, this.now).first();
    if (!row) throw missing();
    return row;
  }

  async queue(dj, eventID) {
    const row = await this.query(snapshot, eventID, dj.id, this.now).first();
    const now = this.now;
    if (!row || (row.expires_at != null && row.expires_at <= now)) throw missing();
    return { event: asEvent(row, this.origin, now), songs: JSON.parse(row.songs), updatedAt: tidy(now) };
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
      SELECT e.name, e.expires_at, e.closed_at, e.request_count, ${accountDeadline} AS account_deadline,
             r.id AS replay, r.title, r.artist
      FROM events e JOIN djs d ON d.id = e.dj_id
      LEFT JOIN requests r ON r.event_id = e.id AND r.submission_id = ?
      WHERE e.guest_token = ? AND ${accountDeadline} > ?
    `, submissionID, code, this.now).first();
    return event?.account_deadline > this.now ? event : null;
  }

  async guest(code) {
    return guestInfo(await this.guestEvent(code), this.now);
  }

  async submit(code, body) {
    const fields = guestFields(body);
    const ip = await this.ip("guest");
    const now = this.now;
    const result = await this.query(writeRequest,
      crypto.randomUUID(), fields.trackKey, fields.matchKey, fields.provider, fields.submissionId,
      now, ip, fields.title, fields.artist, fields.url, code, this.cap, now - minute, this.rate
    ).first();
    if (result) {
      let { title, artist } = fields;
      // Only accepted submissions can trigger outbound requests.
      if (fields.url && (!title || !artist)) {
        const details = await songDetails(fields);
        title ??= details.title;
        artist ??= details.artist;
        if (title || artist) {
          title ??= null;
          artist ??= null;
          const { matchKey } = guestFields({ ...body, title, artist });
          try {
            const checkedAt = this.now;
            await this.db.batch([
              this.query(`UPDATE requests SET title=?, artist=?, match_key=?
                WHERE event_id=? AND submission_id=? AND ${activeRequestOwner}`,
                title, artist, matchKey, result.event_id, fields.submissionId, checkedAt, checkedAt),
              this.query(`UPDATE songs SET title=COALESCE(title, ?), artist=COALESCE(artist, ?), match_key=?
                WHERE id=? AND match_key IS NULL AND (title IS NULL OR title=?) AND (artist IS NULL OR artist=?)
                AND ${activeRequestOwner}`,
                title, artist, matchKey, result.song_id, title, artist, checkedAt, checkedAt)
            ]);
          } catch {
            console.warn("Could not save song details");
          }
        }
      }
      return { saved: true, eventID: result.event_id, title, artist };
    }
    const event = await this.guestEvent(code, fields.submissionId);
    const state = eventState(event, this.now);
    if (state !== "open") throw new APIError(state === "draft" ? 409 : 410, state, closed[state]);
    if (event.replay) return { saved: true, eventID: null, title: event.title, artist: event.artist };
    if (event.request_count >= this.cap) {
      throw new APIError(503, "capacity", "This event’s request limit has been reached. Please try again later.", { "Retry-After": "60" });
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
    db.prepare("DELETE FROM sessions WHERE expires_at <= ?").bind(now),
    db.prepare("DELETE FROM login_limits WHERE bucket < ?").bind(Math.floor(now / (10 * minute)))
  ]);
}
