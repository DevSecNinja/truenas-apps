-- TripIt post-load checks, run by the `warehouse` owner after every load.
\set ON_ERROR_STOP on

DO $assert$
BEGIN
    IF (SELECT count(*) FROM tripit.trip)
        <> (SELECT count(*) FROM meta.raw_current AS c WHERE c.source = 'tripit') THEN
        RAISE EXCEPTION 'assertion failed: tripit.trip does not cover every current trip';
    END IF;
    IF EXISTS (SELECT 1 FROM tripit.trip AS t GROUP BY t.trip_uuid HAVING count(*) > 1) THEN
        RAISE EXCEPTION 'assertion failed: duplicate trip_uuid in tripit.trip';
    END IF;
    IF EXISTS (SELECT 1 FROM tripit.item AS i WHERE i.item_key IS NULL OR i.title IS NULL) THEN
        RAISE EXCEPTION 'assertion failed: tripit.item has items without a key or title';
    END IF;
    -- Only current items: a reservation may move from a deleted trip to another.
    IF EXISTS (
        SELECT 1 FROM tripit.item AS i WHERE NOT i.is_deleted GROUP BY i.item_key HAVING count(*) > 1
    ) THEN
        RAISE EXCEPTION 'assertion failed: duplicate item_key in tripit.item';
    END IF;
    IF EXISTS (
        SELECT 1 FROM tripit.trip AS t
        WHERE NOT t.is_skipped AND (t.planned_start_date IS NULL OR t.planned_end_date < t.planned_start_date)
    ) THEN
        RAISE EXCEPTION 'assertion failed: a planned trip has no valid date range';
    END IF;
END
$assert$;
