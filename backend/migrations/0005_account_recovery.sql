-- A reset code must never carry over to a new owner of the same email address.
ALTER TABLE account_codes ADD COLUMN dj_id TEXT REFERENCES djs(id) ON DELETE CASCADE;
CREATE INDEX account_codes_dj ON account_codes(dj_id);

ALTER TABLE djs ADD COLUMN verification_requested_at INTEGER;
UPDATE djs SET last_active_at = unixepoch() * 1000 WHERE last_active_at IS NULL;
