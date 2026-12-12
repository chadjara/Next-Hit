CREATE TRIGGER revoke_sessions_on_dj_key_change
AFTER UPDATE OF access_hash ON djs
WHEN OLD.access_hash <> NEW.access_hash
BEGIN
  DELETE FROM sessions WHERE dj_id = NEW.id;
END;
