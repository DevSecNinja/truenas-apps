-- Record keys a source strips at every depth before landing
-- (DROP_KEYS_ANY_DEPTH in source.conf), for example the evidenceFilePath of
-- every entry in the certifications data.json. DROP_KEYS only reaches
-- top-level keys. Key names are plain identifiers, so they can be written
-- into a JSON path safely.
ALTER TABLE meta.sources
    ADD COLUMN drop_keys_any_depth text[] NOT NULL DEFAULT '{}'
    CHECK (array_to_string(drop_keys_any_depth, ',', '') ~ '^([A-Za-z0-9_]+(,[A-Za-z0-9_]+)*)?$');
