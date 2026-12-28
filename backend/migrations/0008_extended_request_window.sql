-- Keep existing event rows, request/alert children and their foreign keys intact.
-- The original duration column retains its historical constraint; new long windows
-- use this nullable override. Old drafts and published cutoffs remain unchanged.
ALTER TABLE events ADD COLUMN extended_duration INTEGER
  CHECK (extended_duration IS NULL OR (duration = 48 AND extended_duration IN (72,120,168,240)));
