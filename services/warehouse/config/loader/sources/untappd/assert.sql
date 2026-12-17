-- Untappd checks. load.sql runs them as dw_loader inside each load
-- transaction, and load.sh again as the `warehouse` owner after all files.
-- Messages carry no record values.
\set ON_ERROR_STOP on

DO $assert$
BEGIN
    IF (SELECT count(*) FROM untappd.checkin)
        <> (SELECT count(*) FROM meta.raw_current AS c WHERE c.source = 'untappd') THEN
        RAISE EXCEPTION 'assertion failed: untappd.checkin does not cover every current check-in';
    END IF;
    IF EXISTS (SELECT 1 FROM untappd.checkin AS c WHERE c.checkin_id IS NULL) THEN
        RAISE EXCEPTION 'assertion failed: untappd check-ins without a positive integer checkin_id';
    END IF;
    IF EXISTS (SELECT 1 FROM untappd.checkin AS c GROUP BY c.checkin_id HAVING count(*) > 1) THEN
        RAISE EXCEPTION 'assertion failed: duplicate checkin_id in untappd.checkin';
    END IF;
    IF EXISTS (
        SELECT 1 FROM untappd.checkin AS c
        WHERE c.beer_name IS NULL OR c.brewery_name IS NULL OR c.checked_in_at IS NULL
    ) THEN
        RAISE EXCEPTION 'assertion failed: untappd check-ins without beer_name, brewery_name or a valid created_at';
    END IF;
    -- Present values must parse; empty strings and null mean absent. An object,
    -- array or boolean is never a number, so it fails instead of reading as absent.
    IF EXISTS (
        SELECT 1 FROM meta.raw_current AS c
        WHERE c.source = 'untappd'
            AND (untappd.str(c.record -> 'rating_score') IS NOT NULL
                OR jsonb_typeof(c.record -> 'rating_score') IN ('object', 'array', 'boolean'))
            AND coalesce(untappd.num(c.record -> 'rating_score') NOT BETWEEN 0 AND 5, true)
    ) THEN
        RAISE EXCEPTION 'assertion failed: untappd rating_score outside 0 to 5';
    END IF;
    IF EXISTS (
        SELECT 1 FROM meta.raw_current AS c
        WHERE c.source = 'untappd'
            AND (
                ((untappd.str(c.record -> 'venue_lat') IS NOT NULL
                    OR jsonb_typeof(c.record -> 'venue_lat') IN ('object', 'array', 'boolean'))
                    AND coalesce(untappd.num(c.record -> 'venue_lat') NOT BETWEEN -90 AND 90, true))
                OR ((untappd.str(c.record -> 'venue_lng') IS NOT NULL
                    OR jsonb_typeof(c.record -> 'venue_lng') IN ('object', 'array', 'boolean'))
                    AND coalesce(untappd.num(c.record -> 'venue_lng') NOT BETWEEN -180 AND 180, true))
            )
    ) THEN
        RAISE EXCEPTION 'assertion failed: untappd venue_lat or venue_lng out of range';
    END IF;
END
$assert$;
