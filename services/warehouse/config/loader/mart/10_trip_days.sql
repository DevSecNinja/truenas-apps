-- One row per calendar day of every planned TripIt trip that is still in
-- the newest export. Later sources join on `day` (check-ins on trips).
CREATE VIEW mart.trip_days AS
SELECT
    t.trip_uuid,
    t.name AS trip_name,
    t.purpose,
    t.planned_start_date + d.n AS day,
    d.n + 1 AS day_number
FROM tripit.trip AS t
CROSS JOIN LATERAL generate_series(0, t.planned_end_date - t.planned_start_date) AS d (n)
WHERE NOT t.is_skipped AND NOT t.is_deleted;
