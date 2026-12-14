ALTER TABLE djs ADD COLUMN apple_id TEXT;
CREATE UNIQUE INDEX dj_apple_id ON djs(apple_id);
CREATE TABLE account_codes (
  address_hash TEXT PRIMARY KEY,
  proof TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX account_expiry ON account_codes(expires_at);
