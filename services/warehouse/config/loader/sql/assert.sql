-- Post-load checks, run by the `warehouse` owner after every load. Any
-- failure fails the job, and with it `dccd-all`.
\set ON_ERROR_STOP on

DO $assert$
DECLARE
    v_bad text;
BEGIN
    -- Every stored file is complete.
    SELECT string_agg(left(f.file_sha256, 12), ', ') INTO v_bad
    FROM meta.raw_file AS f
    WHERE f.record_count <> (
        SELECT count(*) FROM meta.raw_file_record AS m
        WHERE m.source = f.source AND m.file_sha256 = f.file_sha256
    );
    IF v_bad IS NOT NULL THEN
        RAISE EXCEPTION 'assertion failed: files with missing records: %', v_bad;
    END IF;

    -- Keys a source drops (such as TripIt's account profile) never land.
    SELECT string_agg(DISTINCT r.source, ', ') INTO v_bad
    FROM meta.raw_record AS r
    INNER JOIN meta.sources AS s ON r.source = s.source
    WHERE r.record ?| s.drop_keys;
    IF v_bad IS NOT NULL THEN
        RAISE EXCEPTION 'assertion failed: dropped keys landed for %', v_bad;
    END IF;

    -- Keys a source drops at any depth (such as certification evidence paths)
    -- never land either; stripping a stored record must change nothing.
    SELECT string_agg(DISTINCT r.source, ', ') INTO v_bad
    FROM meta.raw_record AS r
    INNER JOIN meta.sources AS s ON r.source = s.source
    WHERE
        cardinality(s.drop_keys_any_depth) > 0
        AND meta.strip_keys(r.record, s.drop_keys_any_depth) <> r.record;
    IF v_bad IS NOT NULL THEN
        RAISE EXCEPTION 'assertion failed: keys dropped at any depth landed for %', v_bad;
    END IF;

    -- Readers never reach the landing tables.
    IF has_schema_privilege('dw_read_typed', 'meta', 'USAGE')
        OR has_schema_privilege('dw_read_mart', 'meta', 'USAGE')
        OR has_schema_privilege('dw_read_private', 'meta', 'USAGE') THEN
        RAISE EXCEPTION 'assertion failed: a reader role can use schema meta';
    END IF;

    -- MCP and BI read no raw or private relation.
    SELECT string_agg(format('%I.%I', n.nspname, c.relname), ', ') INTO v_bad
    FROM pg_class AS c
    INNER JOIN pg_namespace AS n ON c.relnamespace = n.oid
    WHERE
        n.nspname NOT IN ('pg_catalog', 'information_schema')
        AND c.relkind IN ('r', 'v', 'm', 'p', 'f')
        AND (n.nspname = 'meta' OR c.relname LIKE 'raw\_%' OR c.relname LIKE '%\_private')
        AND (
            has_table_privilege('dw_mcp', c.oid, 'SELECT')
            OR has_table_privilege('dw_bi', c.oid, 'SELECT')
        );
    IF v_bad IS NOT NULL THEN
        RAISE EXCEPTION 'assertion failed: MCP or BI can read %', v_bad;
    END IF;

    -- BI reads mart only.
    SELECT string_agg(format('%I.%I', n.nspname, c.relname), ', ') INTO v_bad
    FROM pg_class AS c
    INNER JOIN pg_namespace AS n ON c.relnamespace = n.oid
    WHERE
        n.nspname NOT IN ('pg_catalog', 'information_schema', 'mart')
        AND c.relkind IN ('r', 'v', 'm', 'p', 'f')
        AND has_table_privilege('dw_bi', c.oid, 'SELECT');
    IF v_bad IS NOT NULL THEN
        RAISE EXCEPTION 'assertion failed: BI can read outside mart: %', v_bad;
    END IF;

    -- Login, password, limits and session settings of dw_mcp and dw_bi belong
    -- to the layers that enable those logins; here only privilege flags.
    SELECT string_agg(r.rolname, ', ') INTO v_bad
    FROM pg_roles AS r
    WHERE r.rolname LIKE 'dw\_%' AND (r.rolsuper OR r.rolcreaterole OR r.rolcreatedb OR r.rolbypassrls);
    IF v_bad IS NOT NULL THEN
        RAISE EXCEPTION 'assertion failed: privileged dw_ roles: %', v_bad;
    END IF;
END
$assert$;
