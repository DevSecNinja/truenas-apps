-- Parsing helpers that mirror the trips-repo importer (scripts/trek-import,
-- src/shared/tripit/parse.ts), so these views count trips and items the same
-- way. TripIt's XML-to-JSON export writes a single child as an object and
-- several as an array, and stores most values as strings.

-- aslist(): null -> [], array -> itself, anything else -> [value].
CREATE FUNCTION tripit.as_array(v jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE PARALLEL SAFE
RETURN CASE
    WHEN v IS NULL OR jsonb_typeof(v) = 'null' THEN '[]'::jsonb
    WHEN jsonb_typeof(v) = 'array' THEN v
    ELSE jsonb_build_array(v)
END;

-- str(): trimmed text of a scalar; objects, arrays, null and "" give NULL.
CREATE FUNCTION tripit.str(v jsonb) RETURNS text
LANGUAGE sql IMMUTABLE PARALLEL SAFE
RETURN CASE jsonb_typeof(v)
    WHEN 'string' THEN nullif(regexp_replace(v #>> '{}', '^\s+|\s+$', '', 'g'), '')
    WHEN 'number' THEN v #>> '{}'
    WHEN 'boolean' THEN v #>> '{}'
END;

-- isoDate(): a YYYY-MM-DD string as a date.
CREATE FUNCTION tripit.iso_date(v jsonb) RETURNS date
LANGUAGE sql STABLE PARALLEL SAFE
RETURN CASE
    WHEN jsonb_typeof(v) = 'string'
        AND v #>> '{}' ~ '^\d{4}-\d{2}-\d{2}$'
        AND pg_input_is_valid(v #>> '{}', 'date')
        THEN (v #>> '{}')::date
END;

-- hhmm(): "14:05:00" -> "14:05".
CREATE FUNCTION tripit.hhmm(v jsonb) RETURNS text
LANGUAGE sql IMMUTABLE PARALLEL SAFE
RETURN (
    SELECT lpad(m[1], 2, '0') || ':' || m[2]
    FROM regexp_match(coalesce(v #>> '{}', ''), '^(\d{1,2}):(\d{2})') AS m
);

-- instant(): a DateTime object (date, time, utc_offset) as a timestamp.
CREATE FUNCTION tripit.instant(dt jsonb) RETURNS timestamptz
LANGUAGE sql STABLE PARALLEL SAFE
RETURN (
    SELECT CASE WHEN pg_input_is_valid(s, 'timestamptz') THEN s::timestamptz END
    FROM (
        SELECT
            nullif(dt ->> 'date', '') || 'T' || nullif(dt ->> 'time', '')
            || coalesce(dt ->> 'utc_offset', 'Z') AS s
    ) AS x
);

-- num(): a numeric string as a number.
CREATE FUNCTION tripit.num(v jsonb) RETURNS double precision
LANGUAGE sql STABLE PARALLEL SAFE
RETURN CASE
    WHEN pg_input_is_valid(tripit.str(v), 'double precision') THEN tripit.str(v)::double precision
END;

-- isOwnReservation(): only an explicit "false" marks another traveller's.
CREATE FUNCTION tripit.is_own(r jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE PARALLEL SAFE
RETURN r -> 'is_client_traveler' IS DISTINCT FROM '"false"'::jsonb;

-- Journeys: segments within 24 hours of each other stay one booking.
CREATE FUNCTION tripit.connects_within_24h(prev jsonb, next jsonb) RETURNS boolean
LANGUAGE sql STABLE PARALLEL SAFE
RETURN coalesce(
    tripit.instant(next -> 'StartDateTime') >= tripit.instant(prev -> 'EndDateTime')
    AND tripit.instant(next -> 'StartDateTime') - tripit.instant(prev -> 'EndDateTime')
    <= interval '24 hours',
    false
);

-- clip(): truncate with an ellipsis, like the importer's titles.
CREATE FUNCTION tripit.clip(v text, max_length integer) RETURNS text
LANGUAGE sql IMMUTABLE PARALLEL SAFE
RETURN CASE
    WHEN length(v) <= max_length THEN v
    ELSE left(v, max_length - 1) || '…'
END;

-- placeEndpoint() name: station or place name, else address, else city.
CREATE FUNCTION tripit.place_name(name jsonb, address jsonb) RETURNS text
LANGUAGE sql IMMUTABLE PARALLEL SAFE
RETURN coalesce(
    tripit.str(name), tripit.str(address -> 'address'), tripit.str(address -> 'city'), 'Unknown'
);

CREATE FUNCTION tripit.flight_number(seg jsonb) RETURNS text
LANGUAGE sql IMMUTABLE PARALLEL SAFE
RETURN CASE
    WHEN tripit.str(seg -> 'marketing_flight_number') IS NOT NULL
        THEN coalesce(tripit.str(seg -> 'marketing_airline_code'), '')
        || tripit.str(seg -> 'marketing_flight_number')
END;

-- planTrip() skip rules: other travellers' trips and trips without dates.
CREATE FUNCTION tripit.skip_reason(trip jsonb) RETURNS text
LANGUAGE sql STABLE PARALLEL SAFE
RETURN CASE
    WHEN (
        SELECT count(*) > 0 AND bool_and(NOT tripit.is_own(e.value))
        FROM unnest(ARRAY['flights', 'lodging', 'rail', 'cars', 'cruise', 'transport']) AS k (key)
        CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(trip -> k.key)) AS e
    ) THEN 'all reservations belong to other travellers'
    WHEN tripit.iso_date(trip -> 'startDate') IS NULL OR tripit.iso_date(trip -> 'endDate') IS NULL
        THEN 'missing trip dates'
END;

-- tripPurpose(): "L" is leisure, anything else business.
CREATE FUNCTION tripit.purpose(trip jsonb) RETURNS text
LANGUAGE sql IMMUTABLE PARALLEL SAFE
RETURN CASE upper(coalesce(
    tripit.as_array(coalesce(trip -> 'trip' -> 'TripPurposes' -> 'Purpose', trip -> 'trip' -> 'TripPurposes'))
    -> 0 ->> 'purpose_type_code',
    trip -> 'trip' -> 'TripPurposes' ->> 'purpose_type_code'
))
    WHEN 'L' THEN 'leisure'
    ELSE 'business'
END;
