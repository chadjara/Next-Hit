-- Dedicated global daily budgets persist across Workers and sessions.
CREATE TABLE daily_limits (
  scope TEXT NOT NULL,
  day INTEGER NOT NULL,
  attempts INTEGER NOT NULL CHECK(attempts > 0),
  PRIMARY KEY(scope, day)
);
CREATE INDEX daily_limits_day ON daily_limits(day);
CREATE INDEX events_draft_age ON events(created_at) WHERE expires_at IS NULL;
