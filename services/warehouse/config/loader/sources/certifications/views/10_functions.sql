-- Parsing helpers for the certification-records data.json. Dates are
-- YYYY-MM-DD strings, flags are JSON booleans, and an empty string or a
-- missing key means absent.

-- str: trimmed text of a string; anything else, and "", gives NULL.
CREATE FUNCTION certifications.str(v jsonb) RETURNS text
LANGUAGE sql IMMUTABLE PARALLEL SAFE
RETURN CASE jsonb_typeof(v)
    WHEN 'string' THEN nullif(regexp_replace(v #>> '{}', '^\s+|\s+$', '', 'g'), '')
END;

-- day: a YYYY-MM-DD string as a date; anything else gives NULL.
CREATE FUNCTION certifications.day(v jsonb) RETURNS date
LANGUAGE sql STABLE PARALLEL SAFE
RETURN CASE
    WHEN certifications.str(v) ~ '^\d{4}-\d{2}-\d{2}$' AND pg_input_is_valid(certifications.str(v), 'date')
        THEN certifications.str(v)::date
END;

-- flag: a JSON boolean; anything else gives NULL.
CREATE FUNCTION certifications.flag(v jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE PARALLEL SAFE
RETURN CASE jsonb_typeof(v)
    WHEN 'boolean' THEN (v #>> '{}')::boolean
END;
