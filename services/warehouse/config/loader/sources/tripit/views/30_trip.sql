-- One row per TripIt trip in the current snapshot, including the trips the
-- importer skips (flagged) and trips missing from the newest export (deleted).
-- planned_* dates widen the TripIt dates to cover every item, as the importer does.
CREATE VIEW tripit.trip AS
WITH trips AS (
    SELECT
        c.source_key AS trip_uuid,
        c.record AS trip,
        c.deleted,
        c.first_seen_at,
        c.last_seen_at
    FROM meta.raw_current AS c
    WHERE c.source = 'tripit'
),

item_stats AS (
    SELECT
        i.trip_uuid,
        count(*) AS item_count,
        least(min(i.start_date), min(i.end_date)) AS first_date,
        greatest(max(i.start_date), max(i.end_date)) AS last_date
    FROM tripit.item AS i
    GROUP BY i.trip_uuid
)

SELECT
    t.trip_uuid,
    tripit.str(t.trip -> 'name') AS name,
    tripit.iso_date(t.trip -> 'startDate') AS start_date,
    tripit.iso_date(t.trip -> 'endDate') AS end_date,
    CASE
        WHEN tripit.skip_reason(t.trip) IS NULL
            THEN least(tripit.iso_date(t.trip -> 'startDate'), s.first_date)
    END AS planned_start_date,
    CASE
        WHEN tripit.skip_reason(t.trip) IS NULL
            THEN greatest(tripit.iso_date(t.trip -> 'endDate'), s.last_date)
    END AS planned_end_date,
    tripit.str(t.trip -> 'primaryLocation') AS primary_location,
    tripit.purpose(t.trip) AS purpose,
    tripit.skip_reason(t.trip) IS NOT NULL AS is_skipped,
    tripit.skip_reason(t.trip) AS skip_reason,
    coalesce(s.item_count, 0)::integer AS item_count,
    t.deleted AS is_deleted,
    t.first_seen_at AS version_first_seen_at,
    t.last_seen_at AS version_last_seen_at
FROM trips AS t
LEFT JOIN item_stats AS s ON t.trip_uuid = s.trip_uuid;
