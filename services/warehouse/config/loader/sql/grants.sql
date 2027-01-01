-- Grants on every object the view rebuild recreates. load.sh includes this
-- file inside the rebuild transaction, so readers see either the old views
-- with their grants or the new views with theirs, never views without grants.
-- The roles come from roles.sql, which runs before the rebuild.
\set ON_ERROR_STOP on

SELECT set_config('warehouse.source_schemas', :'source_schemas', true) AS source_schemas_set \gset

-- Loader: the current-record view and the load functions. meta.strip_keys
-- runs inside meta.load_file and the assertions, both as dw_loader.
GRANT SELECT ON meta.raw_current TO dw_loader;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA meta FROM PUBLIC;
GRANT EXECUTE ON FUNCTION
    meta.load_file(text, text, text, timestamptz, text, text),
    meta.record_failure(text, text, text, text),
    meta.strip_keys(jsonb, text[])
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
