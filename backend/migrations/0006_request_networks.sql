-- A keyed digest of the guest's wider network, so one connection can't use up a whole event.
ALTER TABLE requests ADD COLUMN site_hash TEXT;
CREATE INDEX requests_site ON requests(event_id, site_hash);
