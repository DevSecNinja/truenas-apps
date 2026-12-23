-- Generic landing functions and the current-record view. Re-applied on every
-- run, in the definitions transaction, by the `warehouse` owner.
--
-- Errors must never carry record values: psql prints them and PostgreSQL
-- writes them to the server log, which Vector ships to the local VictoriaLogs.
-- Every load error is therefore re-raised as a fixed message plus SQLSTATE.

CREATE VIEW meta.raw_current AS
WITH ranked AS (
    SELECT
        f.source,
        f.file_sha256,
        f.is_full_snapshot,
        row_number() OVER (
            PARTITION BY f.source
            ORDER BY f.file_mtime DESC, f.imported_at DESC, f.file_sha256
        ) AS file_rank
    FROM meta.raw_file AS f
),

latest_full AS (
    SELECT DISTINCT ON (r.source)
        r.source,
        r.file_sha256,
        r.file_rank
    FROM ranked AS r
    WHERE r.is_full_snapshot
    ORDER BY r.source, r.file_rank
),

picked AS (
    SELECT DISTINCT ON (m.source, m.source_key)
        m.source,
        m.source_key,
        m.record_sha256,
        m.file_sha256,
        r.file_rank
    FROM meta.raw_file_record AS m
    INNER JOIN ranked AS r USING (source, file_sha256)
    ORDER BY m.source, m.source_key, r.file_rank
)

SELECT
    p.source,
    p.source_key,
    rec.record,
    p.record_sha256,
    p.file_sha256 AS latest_file_sha256,
    rec.first_seen_at,
    rec.last_seen_at,
    -- A full snapshot newer than the key's latest occurrence, and without the
    -- key, marks it deleted; the last known version stays visible. An older
    -- full snapshot never deletes a key seen in a newer incremental file.
    (
        lf.file_sha256 IS NOT NULL
        AND lf.file_rank < p.file_rank
        AND NOT EXISTS (
            SELECT 1
            FROM meta.raw_file_record AS x
            WHERE
                x.source = p.source
                AND x.file_sha256 = lf.file_sha256
                AND x.source_key = p.source_key
        )
    ) AS deleted
FROM picked AS p
INNER JOIN meta.raw_record AS rec USING (source, source_key, record_sha256)
LEFT JOIN latest_full AS lf ON p.source = lf.source;

-- Removes the given keys from every object at any depth of a JSON value, for
-- DROP_KEYS_ANY_DEPTH. Without keys it returns the value unchanged. PL/pgSQL,
-- because a SQL-language body cannot call itself when first created.
CREATE OR REPLACE FUNCTION meta.strip_keys(p_value jsonb, p_keys text[])
RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE PARALLEL SAFE
SET search_path = pg_catalog
AS $fn$
BEGIN
    IF coalesce(cardinality(p_keys), 0) = 0 THEN
        RETURN p_value;
    END IF;
    CASE jsonb_typeof(p_value)
        WHEN 'object' THEN
            RETURN (
                SELECT coalesce(jsonb_object_agg(e.key, meta.strip_keys(e.value, p_keys)), '{}'::jsonb)
                FROM jsonb_each(p_value) AS e
                WHERE e.key <> ALL (p_keys)
            );
        WHEN 'array' THEN
            RETURN (
                SELECT coalesce(jsonb_agg(meta.strip_keys(a.value, p_keys) ORDER BY a.ord), '[]'::jsonb)
                FROM jsonb_array_elements(p_value) WITH ORDINALITY AS a (value, ord)
            );
        ELSE
            RETURN p_value;
    END CASE;
END;
$fn$;

CREATE OR REPLACE FUNCTION meta.load_file(
    p_source text,
    p_file_sha256 text,
    p_file_name text,
    p_file_mtime timestamptz,
    p_loader_version text,
    p_content_base64 text
)
RETURNS TABLE (
    run_id bigint,
    status text,
    records_total integer,
    records_new integer,
    records_changed integer,
    records_unchanged integer,
    keys_deleted integer
)
LANGUAGE plpgsql
SET search_path = pg_catalog, pg_temp
AS $fn$
#variable_conflict use_column
DECLARE
    v_source meta.sources;
    v_bytes bytea;
    v_doc jsonb;
    v_run bigint;
    v_total integer;
    v_new integer;
    v_changed integer;
    v_unchanged integer;
    v_deleted integer;
    v_bad bigint;
    v_stage text := 'reading the file';
    -- load.sh enforces MAX_FILE_BYTES first; this is the server-side ceiling.
    c_max_file_bytes constant bigint := 33554432;
BEGIN
    IF octet_length(coalesce(p_content_base64, '')) > 4 * ((c_max_file_bytes + 2) / 3) THEN
        RAISE EXCEPTION 'file is larger than % bytes', c_max_file_bytes USING ERRCODE = 'WH007';
    END IF;

    SELECT s.* INTO v_source FROM meta.sources AS s WHERE s.source = p_source;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'unknown source %', p_source USING ERRCODE = 'WH001';
    END IF;

    IF EXISTS (
        SELECT 1 FROM meta.raw_file AS f
        WHERE f.source = p_source AND f.file_sha256 = p_file_sha256
    ) THEN
        RETURN QUERY SELECT NULL::bigint, 'skipped'::text, NULL::integer,
            NULL::integer, NULL::integer, NULL::integer, NULL::integer;
        RETURN;
    END IF;

    BEGIN
        v_bytes := decode(coalesce(p_content_base64, ''), 'base64');
        -- The base64 guard above allows a few bytes over; check the real size
        -- before the hash, so a read capped at the limit plus one byte is
        -- reported as too large rather than as changed.
        IF octet_length(v_bytes) > c_max_file_bytes THEN
            RAISE EXCEPTION 'file is larger than % bytes', c_max_file_bytes USING ERRCODE = 'WH007';
        END IF;
        IF encode(sha256(v_bytes), 'hex') <> p_file_sha256 THEN
            RAISE EXCEPTION 'file changed while loading' USING ERRCODE = 'WH002';
        END IF;
        -- Exports saved on Windows may start with a UTF-8 byte order mark.
        IF substring(v_bytes FROM 1 FOR 3) = '\xefbbbf'::bytea THEN
            v_bytes := substring(v_bytes FROM 4);
        END IF;

        v_stage := 'parsing the file as UTF-8 JSON';
        v_doc := convert_from(v_bytes, 'UTF8')::jsonb;

        v_stage := 'extracting records';
        -- drop_keys are removed before hashing, so they never land and a
        -- change confined to them is not a new version.
        EXECUTE format(
            $q$
            CREATE TEMP TABLE load_records ON COMMIT DROP AS
            SELECT
                q.ord,
                (%s)::text AS source_key,
                q.rec - $3 AS record,
                encode(sha256(convert_to((q.rec - $3)::text, 'UTF8')), 'hex') AS record_sha256
            FROM jsonb_path_query($1, $2::jsonpath) WITH ORDINALITY AS q (rec, ord)
            $q$,
            v_source.key_expr
        ) USING v_doc, v_source.records_path, v_source.drop_keys;

        -- drop_keys_any_depth are removed from nested objects too, also
        -- before hashing. Sources without them keep their record hashes.
        IF cardinality(v_source.drop_keys_any_depth) > 0 THEN
            v_stage := 'dropping keys at any depth';
            UPDATE pg_temp.load_records AS l
            SET record = meta.strip_keys(l.record, v_source.drop_keys_any_depth);
            UPDATE pg_temp.load_records AS l
            SET record_sha256 = encode(sha256(convert_to(l.record::text, 'UTF8')), 'hex');
        END IF;

        v_stage := 'validating records';
        SELECT count(*) INTO v_total FROM pg_temp.load_records;
        IF v_total = 0 THEN
            RAISE EXCEPTION 'no records at % (an empty snapshot would delete every key)',
                v_source.records_path USING ERRCODE = 'WH003';
        END IF;
        SELECT count(*) INTO v_bad FROM pg_temp.load_records AS l
        WHERE jsonb_typeof(l.record) <> 'object';
        IF v_bad > 0 THEN
            RAISE EXCEPTION '% records are not JSON objects', v_bad USING ERRCODE = 'WH004';
        END IF;
        SELECT count(*) INTO v_bad FROM pg_temp.load_records AS l
        WHERE l.source_key IS NULL OR btrim(l.source_key) = '';
        IF v_bad > 0 THEN
            RAISE EXCEPTION '% records have no key', v_bad USING ERRCODE = 'WH005';
        END IF;
        SELECT count(*) - count(DISTINCT l.source_key) INTO v_bad FROM pg_temp.load_records AS l;
        IF v_bad > 0 THEN
            RAISE EXCEPTION '% records repeat a key', v_bad USING ERRCODE = 'WH006';
        END IF;

        v_stage := 'storing records';
        SELECT
            count(*) FILTER (WHERE NOT EXISTS (
                SELECT 1 FROM meta.raw_record AS r
                WHERE r.source = p_source AND r.source_key = l.source_key
            )),
            count(*) FILTER (WHERE EXISTS (
                SELECT 1 FROM meta.raw_record AS r
                WHERE r.source = p_source AND r.source_key = l.source_key
            ) AND NOT EXISTS (
                SELECT 1 FROM meta.raw_record AS r
                WHERE r.source = p_source AND r.source_key = l.source_key
                    AND r.record_sha256 = l.record_sha256
            )),
            count(*) FILTER (WHERE EXISTS (
                SELECT 1 FROM meta.raw_record AS r
                WHERE r.source = p_source AND r.source_key = l.source_key
                    AND r.record_sha256 = l.record_sha256
            ))
        INTO v_new, v_changed, v_unchanged
        FROM pg_temp.load_records AS l;

        INSERT INTO meta.import_runs (source, file_sha256, status, loader_version)
        VALUES (p_source, p_file_sha256, 'loaded', p_loader_version)
        RETURNING import_runs.run_id INTO v_run;

        INSERT INTO meta.raw_file (
            source, file_sha256, file_name, file_mtime, run_id, record_count, is_full_snapshot
        )
        VALUES (
            p_source, p_file_sha256, p_file_name, p_file_mtime, v_run, v_total,
            v_source.snapshot = 'full'
        );

        INSERT INTO meta.raw_record AS r (source, source_key, record_sha256, record, first_file_sha256)
        SELECT p_source, l.source_key, l.record_sha256, l.record, p_file_sha256
        FROM pg_temp.load_records AS l
        ON CONFLICT (source, source_key, record_sha256) DO UPDATE SET last_seen_at = now();

        INSERT INTO meta.raw_file_record (source, file_sha256, source_key, record_sha256)
        SELECT p_source, p_file_sha256, l.source_key, l.record_sha256
        FROM pg_temp.load_records AS l;

        SELECT count(*) INTO v_deleted FROM meta.raw_current AS c
        WHERE c.source = p_source AND c.deleted;

        UPDATE meta.import_runs AS i SET
            records_total = v_total,
            records_new = v_new,
            records_changed = v_changed,
            records_unchanged = v_unchanged,
            keys_deleted = v_deleted,
            finished_at = clock_timestamp()
        WHERE i.run_id = v_run;
    EXCEPTION WHEN OTHERS THEN
        IF SQLSTATE LIKE 'WH%' THEN
            RAISE;
        END IF;
        -- SQLERRM and DETAIL can quote record values; keep only the stage.
        RAISE EXCEPTION 'failed while % (SQLSTATE %)', v_stage, SQLSTATE
            USING ERRCODE = 'WH000';
    END;

    RETURN QUERY SELECT v_run, 'loaded'::text, v_total, v_new, v_changed, v_unchanged, v_deleted;
END;
$fn$;

CREATE OR REPLACE FUNCTION meta.record_failure(
    p_source text,
    p_file_sha256 text,
    p_loader_version text,
    p_error text
)
RETURNS bigint
LANGUAGE sql
SET search_path = pg_catalog
AS $fn$
    INSERT INTO meta.import_runs (source, file_sha256, status, loader_version, error)
    VALUES (p_source, p_file_sha256, 'failed', p_loader_version, left(p_error, 500))
    RETURNING run_id
$fn$;
