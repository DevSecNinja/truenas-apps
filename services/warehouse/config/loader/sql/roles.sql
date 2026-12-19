-- Roles and grants. Re-applied on every run by the `warehouse` owner after the
-- views are rebuilt, so a single-database restore (which carries no roles and,
-- without --create, no database grants) is repaired by the next run.
--
-- Group roles carry the privileges; login roles only inherit them:
--   dw_read_mart     mart views
--   dw_read_typed    typed source views and mart (MCP)
--   dw_read_private  *_private views; granted to nobody by default
-- dw_mcp and dw_bi belong to the layers that give them a login (the mTLS
-- route's warehouse-db-roles one-shot owns dw_mcp). This file only creates
-- them, NOLOGIN, when missing and grants them read access. It never alters
-- their LOGIN, password, limits or settings and never drops them, or every
-- deployment would switch the route's login off.
\set ON_ERROR_STOP on

SELECT set_config('warehouse.source_schemas', :'source_schemas', false);

DO $roles$
DECLARE
    r record;
BEGIN
    FOR r IN
        SELECT * FROM (VALUES
            ('dw_read_mart'), ('dw_read_typed'), ('dw_read_private'),
            ('dw_loader'), ('dw_mcp'), ('dw_bi')
        ) AS v (name)
    LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r.name) THEN
            BEGIN
                EXECUTE format('CREATE ROLE %I NOLOGIN', r.name);
            EXCEPTION WHEN duplicate_object THEN
                -- Another layer's one-shot created it concurrently.
                NULL;
            END;
        END IF;
    END LOOP;
END
$roles$;

-- A CREATEROLE owner cannot grant SUPERUSER, CREATEDB, REPLICATION or BYPASSRLS,
-- so these roles keep the defaults; assert.sql checks it on every run.
ALTER ROLE dw_read_mart NOLOGIN;
ALTER ROLE dw_read_typed NOLOGIN;
ALTER ROLE dw_read_private NOLOGIN;

-- The password reaches the server as \copy data, never in statement text, and
-- a failure is re-raised without the inner statement, so no server log line
-- can carry it.
BEGIN;
CREATE TEMP TABLE loader_secret (value text) ON COMMIT DROP;
\copy loader_secret FROM PROGRAM 'printenv DW_LOADER_PASSWORD'
DO $password$
DECLARE
    v text;
BEGIN
    SELECT s.value INTO v FROM pg_temp.loader_secret AS s;
    IF v IS NULL OR v = '' THEN
        RAISE EXCEPTION 'DW_LOADER_PASSWORD is empty';
    END IF;
    BEGIN
        EXECUTE format('ALTER ROLE dw_loader LOGIN CONNECTION LIMIT 2 PASSWORD %L', v);
    EXCEPTION WHEN OTHERS THEN
        RAISE EXCEPTION 'could not set the dw_loader password (SQLSTATE %)', SQLSTATE;
    END;
END
$password$;
COMMIT;ALTER ROLE dw_loader SET statement_timeout = '15min';
ALTER ROLE dw_loader SET lock_timeout = '1min';

GRANT dw_read_mart TO dw_read_typed;
-- The loader validates each file against the typed views before it commits.
GRANT dw_read_typed TO dw_loader;
GRANT dw_read_typed TO dw_mcp;
GRANT dw_read_mart TO dw_bi;

GRANT CONNECT ON DATABASE warehouse TO dw_loader, dw_mcp, dw_bi;
-- meta.load_file stages each file in a temporary table.
GRANT TEMPORARY ON DATABASE warehouse TO dw_loader;

-- Loader: append-only landing plus last_seen_at, nothing else.
REVOKE ALL ON SCHEMA meta FROM PUBLIC;
GRANT USAGE ON SCHEMA meta TO dw_loader;
REVOKE ALL ON ALL TABLES IN SCHEMA meta FROM dw_loader;
GRANT SELECT ON meta.sources, meta.raw_current TO dw_loader;
GRANT SELECT, INSERT ON meta.import_runs, meta.raw_file, meta.raw_file_record TO dw_loader;
GRANT UPDATE (records_total, records_new, records_changed, records_unchanged, keys_deleted, finished_at)
    ON meta.import_runs TO dw_loader;
GRANT SELECT, INSERT ON meta.raw_record TO dw_loader;
GRANT UPDATE (last_seen_at) ON meta.raw_record TO dw_loader;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA meta FROM PUBLIC;
GRANT EXECUTE ON FUNCTION
    meta.load_file(text, text, text, timestamptz, text, text),
    meta.record_failure(text, text, text, text)
    TO dw_loader;

-- Readers: views only. Source schemas and mart are rebuilt on every run, so
-- every grant below is re-created from scratch.
DO $grants$
DECLARE
    s text;
    v record;
BEGIN
    EXECUTE 'GRANT USAGE ON SCHEMA mart TO dw_read_mart';
    FOR v IN
        SELECT c.relname FROM pg_class AS c
        WHERE c.relnamespace = 'mart'::regnamespace AND c.relkind IN ('v', 'm')
    LOOP
        EXECUTE format('GRANT SELECT ON mart.%I TO dw_read_mart', v.relname);
    END LOOP;

    FOREACH s IN ARRAY string_to_array(current_setting('warehouse.source_schemas'), ' ') LOOP
        EXECUTE format('GRANT USAGE ON SCHEMA %I TO dw_read_typed, dw_read_private', s);
        FOR v IN
            SELECT c.relname FROM pg_class AS c
            WHERE c.relnamespace = s::regnamespace AND c.relkind IN ('v', 'm')
        LOOP
            IF v.relname LIKE '%\_private' THEN
                EXECUTE format('GRANT SELECT ON %I.%I TO dw_read_private', s, v.relname);
            ELSIF v.relname NOT LIKE 'raw\_%' THEN
                EXECUTE format('GRANT SELECT ON %I.%I TO dw_read_typed', s, v.relname);
            END IF;
        END LOOP;
    END LOOP;
END
$grants$;
