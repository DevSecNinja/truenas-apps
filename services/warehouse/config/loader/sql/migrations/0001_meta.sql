-- Generic raw landing shared by every source. Applied once, in one
-- transaction, by load.sh as the `warehouse` owner. Never edit an applied
-- migration: load.sh refuses a changed checksum. Add a new numbered file.
--
-- Every source lands here unchanged, keyed by file and record hashes, so
-- history survives the 48-hour dump rotation. Source schemas such as `tripit`
-- and `mart` hold only views and are rebuilt on every run.

CREATE TABLE meta.sources (
    source text PRIMARY KEY CHECK (source ~ '^[a-z][a-z0-9_]{0,30}$'),
    snapshot text NOT NULL CHECK (snapshot IN ('full', 'incremental')),
    records_path text NOT NULL,
    key_expr text NOT NULL,
    config_sha256 text NOT NULL CHECK (config_sha256 ~ '^[0-9a-f]{64}$'),
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE meta.import_runs (
    run_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source text NOT NULL REFERENCES meta.sources,
    file_sha256 text NOT NULL CHECK (file_sha256 ~ '^[0-9a-f]{64}$'),
    status text NOT NULL CHECK (status IN ('loaded', 'failed')),
    finished_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    loader_version text NOT NULL,
    records_total integer,
    records_new integer,
    records_changed integer,
    records_unchanged integer,
    keys_deleted integer,
    error text
);

CREATE TABLE meta.raw_file (
    source text NOT NULL REFERENCES meta.sources,
    file_sha256 text NOT NULL CHECK (file_sha256 ~ '^[0-9a-f]{64}$'),
    file_name text NOT NULL,
    -- Snapshot order: the export's modification time, then import time.
    file_mtime timestamptz NOT NULL,
    imported_at timestamptz NOT NULL DEFAULT now(),
    run_id bigint NOT NULL UNIQUE REFERENCES meta.import_runs,
    record_count integer NOT NULL CHECK (record_count > 0),
    is_full_snapshot boolean NOT NULL,
    PRIMARY KEY (source, file_sha256)
);

-- One row per distinct version of a record. An unchanged record only moves
-- last_seen_at; a changed one adds a row.
CREATE TABLE meta.raw_record (
    source text NOT NULL,
    source_key text NOT NULL CHECK (source_key <> ''),
    record_sha256 text NOT NULL CHECK (record_sha256 ~ '^[0-9a-f]{64}$'),
    record jsonb NOT NULL CHECK (jsonb_typeof(record) = 'object'),
    first_file_sha256 text NOT NULL,
    first_seen_at timestamptz NOT NULL DEFAULT now(),
    last_seen_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (source, source_key, record_sha256),
    FOREIGN KEY (source, first_file_sha256) REFERENCES meta.raw_file
);

-- Which record versions each file contained; drives the current view and the
-- deleted flag for full snapshots.
CREATE TABLE meta.raw_file_record (
    source text NOT NULL,
    file_sha256 text NOT NULL,
    source_key text NOT NULL,
    record_sha256 text NOT NULL,
    PRIMARY KEY (source, file_sha256, source_key),
    FOREIGN KEY (source, file_sha256) REFERENCES meta.raw_file,
    FOREIGN KEY (source, source_key, record_sha256) REFERENCES meta.raw_record
);

CREATE INDEX raw_file_record_key_idx ON meta.raw_file_record (source, source_key);
