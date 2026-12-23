-- Parsing helpers for the Untappd check-in export. Untappd writes most values
-- as strings ("6.5", "11215"), some as numbers (global ratings), and an empty
-- string or null for a missing value. The helpers accept either form.

-- str: trimmed text of a scalar; objects, arrays, null and "" give NULL.
CREATE FUNCTION untappd.str(v jsonb) RETURNS text
LANGUAGE sql IMMUTABLE PARALLEL SAFE
RETURN CASE jsonb_typeof(v)
    WHEN 'string' THEN nullif(regexp_replace(v #>> '{}', '^\s+|\s+$', '', 'g'), '')
    WHEN 'number' THEN v #>> '{}'
END;

-- num: a numeric string or number as numeric; anything else gives NULL.
CREATE FUNCTION untappd.num(v jsonb) RETURNS numeric
LANGUAGE sql STABLE PARALLEL SAFE
RETURN CASE
    WHEN pg_input_is_valid(untappd.str(v), 'numeric') THEN untappd.str(v)::numeric
END;

-- id: a positive integer identifier, as a string or a number.
CREATE FUNCTION untappd.id(v jsonb) RETURNS bigint
LANGUAGE sql IMMUTABLE PARALLEL SAFE
RETURN CASE
    WHEN untappd.str(v) ~ '^[1-9][0-9]{0,17}$' THEN untappd.str(v)::bigint
END;

-- instant: created_at as a timestamp. Untappd writes UTC without a zone
-- ("2024-05-01 18:52:02"); a value with an explicit offset or Z keeps it.
CREATE FUNCTION untappd.instant(v jsonb) RETURNS timestamptz
LANGUAGE sql STABLE PARALLEL SAFE
RETURN (
    SELECT CASE
        WHEN s ~ '^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}(:\d{2}(\.\d+)?)?$'
            AND pg_input_is_valid(s, 'timestamp')
            THEN s::timestamp AT TIME ZONE 'UTC'
        WHEN s ~ '^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}(:\d{2}(\.\d+)?)?\s*(Z|[+-]\d{2}(:?\d{2})?)$'
            AND pg_input_is_valid(s, 'timestamptz')
            THEN s::timestamptz
    END
    FROM (SELECT untappd.str(v) AS s) AS x
);

-- list: a comma-separated string or a JSON array of strings as text[],
-- without empty entries. flavor_profiles and tagged_friends use it.
CREATE FUNCTION untappd.list(v jsonb) RETURNS text[]
LANGUAGE sql IMMUTABLE PARALLEL SAFE
RETURN coalesce(
    (
        SELECT array_agg(btrim(t.e) ORDER BY t.o)
        FROM unnest(
            CASE jsonb_typeof(v)
                WHEN 'string' THEN string_to_array(v #>> '{}', ',')
                WHEN 'array' THEN ARRAY(SELECT jsonb_array_elements_text(v))
            END
        ) WITH ORDINALITY AS t (e, o)
        WHERE btrim(t.e) <> ''
    ),
    '{}'
);
