-- Retain only a short-lived creation timestamp so deleting an event cannot
-- reset the existing 15-events-per-hour abuse limit. No name, QR or song data.
CREATE TABLE event_creation_budget (
  id INTEGER PRIMARY KEY,
  dj_id TEXT NOT NULL REFERENCES djs(id) ON DELETE CASCADE,
  created_at INTEGER NOT NULL
);
CREATE INDEX event_creation_budget_dj ON event_creation_budget(dj_id, created_at);
CREATE INDEX event_creation_budget_expiry ON event_creation_budget(created_at);

INSERT INTO event_creation_budget(dj_id, created_at)
SELECT dj_id, created_at FROM events WHERE created_at > (unixepoch() * 1000 - 3600000);

CREATE TRIGGER record_event_creation AFTER INSERT ON events BEGIN
  INSERT INTO event_creation_budget(dj_id, created_at)
  VALUES (NEW.dj_id, NEW.created_at);
END;
