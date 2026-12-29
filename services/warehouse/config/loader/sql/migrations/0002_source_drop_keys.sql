-- Top-level record keys a source strips before landing (DROP_KEYS in
-- source.conf), for example TripIt's additionalData account profile with the
-- private iCal feed URL, birth date and email addresses.
ALTER TABLE meta.sources
    ADD COLUMN drop_keys text[] NOT NULL DEFAULT '{}'
    CHECK (array_position(drop_keys, NULL) IS NULL);
