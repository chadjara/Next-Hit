CREATE TABLE djs (
  id TEXT PRIMARY KEY,
  email TEXT NOT NULL UNIQUE,
  access_hash TEXT NOT NULL UNIQUE,
  alerts TEXT NOT NULL DEFAULT 'off' CHECK (alerts IN ('off','grouped','every'))
);

CREATE TABLE sessions (
  id TEXT PRIMARY KEY,
  dj_id TEXT NOT NULL REFERENCES djs(id) ON DELETE CASCADE,
  expires_at INTEGER NOT NULL
);
CREATE INDEX sessions_expiry ON sessions(expires_at);
CREATE INDEX sessions_dj ON sessions(dj_id);

CREATE TABLE login_limits (
  ip_hash TEXT NOT NULL,
  bucket INTEGER NOT NULL,
  attempts INTEGER NOT NULL,
  PRIMARY KEY (ip_hash, bucket)
);
CREATE INDEX login_limits_bucket ON login_limits(bucket);

CREATE TABLE events (
  id TEXT PRIMARY KEY,
  dj_id TEXT NOT NULL REFERENCES djs(id) ON DELETE CASCADE,
  guest_token TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  duration INTEGER NOT NULL CHECK (duration IN (6,12,24,48)),
  created_at INTEGER NOT NULL,
  expires_at INTEGER,
  closed_at INTEGER,
  alerts TEXT CHECK (alerts IN ('off','grouped','every')),
  request_count INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX events_dj ON events(dj_id, created_at DESC);
CREATE INDEX events_expiry ON events(expires_at) WHERE expires_at IS NOT NULL;

CREATE TABLE songs (
  id TEXT PRIMARY KEY,
  event_id TEXT NOT NULL REFERENCES events(id) ON DELETE CASCADE,
  first_seq INTEGER NOT NULL,
  last_seq INTEGER NOT NULL,
  title TEXT,
  artist TEXT,
  match_key TEXT,
  count INTEGER NOT NULL DEFAULT 1,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','next','played','skipped'))
);
CREATE INDEX songs_queue ON songs(event_id, first_seq);
CREATE INDEX songs_match ON songs(event_id, match_key) WHERE match_key IS NOT NULL;

CREATE TABLE requests (
  id TEXT PRIMARY KEY,
  event_id TEXT NOT NULL REFERENCES events(id) ON DELETE CASCADE,
  song_id TEXT NOT NULL REFERENCES songs(id) ON DELETE CASCADE DEFERRABLE INITIALLY DEFERRED,
  submission_id TEXT NOT NULL,
  seq INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  ip_hash TEXT NOT NULL,
  title TEXT,
  artist TEXT,
  match_key TEXT,
  url TEXT,
  provider TEXT,
  track_key TEXT,
  UNIQUE (event_id, submission_id)
);
CREATE INDEX requests_song ON requests(song_id, seq);
CREATE INDEX requests_track ON requests(event_id, track_key) WHERE track_key IS NOT NULL;
CREATE INDEX requests_rate ON requests(event_id, ip_hash, created_at);
CREATE INDEX requests_ip_rate ON requests(ip_hash, created_at);

CREATE TRIGGER add_song_request AFTER INSERT ON requests BEGIN
  INSERT INTO songs (id, event_id, first_seq, last_seq, title, artist, match_key)
    VALUES (NEW.song_id, NEW.event_id, NEW.seq, NEW.seq, NEW.title, NEW.artist, NEW.match_key)
    ON CONFLICT (id) DO UPDATE SET
      last_seq = excluded.last_seq,
      count = songs.count + 1,
      title = CASE WHEN songs.match_key IS NULL AND excluded.match_key IS NOT NULL
        THEN excluded.title ELSE COALESCE(songs.title, excluded.title) END,
      artist = CASE WHEN songs.match_key IS NULL AND excluded.match_key IS NOT NULL
        THEN excluded.artist ELSE COALESCE(songs.artist, excluded.artist) END,
      match_key = COALESCE(songs.match_key, excluded.match_key);
  UPDATE events SET request_count = NEW.seq WHERE id = NEW.event_id;
END;

CREATE TABLE devices (
  token TEXT PRIMARY KEY,
  session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
  updated_at INTEGER NOT NULL
);
CREATE INDEX devices_session ON devices(session_id, updated_at DESC);

CREATE TABLE alert_outbox (
  event_id TEXT PRIMARY KEY REFERENCES events(id) ON DELETE CASCADE,
  pending INTEGER NOT NULL,
  due_at INTEGER,
  last_sent_at INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX alert_outbox_due ON alert_outbox(due_at) WHERE due_at IS NOT NULL;
