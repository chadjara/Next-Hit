ALTER TABLE djs ADD COLUMN last_active_at INTEGER;
ALTER TABLE djs ADD COLUMN verification_due_at INTEGER;
ALTER TABLE djs ADD COLUMN verification_deadline INTEGER;
ALTER TABLE djs ADD COLUMN verification_generation TEXT;
ALTER TABLE djs ADD COLUMN verification_next_at INTEGER;
ALTER TABLE djs ADD COLUMN verification_attempts INTEGER NOT NULL DEFAULT 0;

-- Existing DJs keep access and get a full year from rollout.
UPDATE djs SET last_active_at = unixepoch() * 1000;

CREATE INDEX dj_verification_due ON djs(verification_next_at)
  WHERE verification_next_at IS NOT NULL;
CREATE INDEX dj_verification_deadline ON djs(verification_deadline)
  WHERE verification_deadline IS NOT NULL;
CREATE INDEX dj_account_activity ON djs(last_active_at)
  WHERE verification_deadline IS NULL;
