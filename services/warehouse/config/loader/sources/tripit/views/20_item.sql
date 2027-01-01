-- One row per travel item, counted like the earlier TripIt-to-TREK importer:
-- flight and train journeys, other transport
-- segments, stays, bookings and notes of trips that are not skipped. The
-- acceptance check on the full export is 51 trips and 212 items.
CREATE VIEW tripit.item AS
WITH trips AS (
    SELECT
        c.source_key AS trip_uuid,
        c.record AS trip,
        c.deleted
    FROM meta.raw_current AS c
    WHERE c.source = 'tripit' AND tripit.skip_reason(c.record) IS NULL
),

-- Flights: connecting segments (same airport, within 24 hours) form one journey.
flight_segments AS (
    SELECT
        t.trip_uuid,
        t.deleted,
        r.ord AS res_ord,
        r.value AS res,
        s.ord AS seg_ord,
        s.value AS seg,
        lag(s.value) OVER (PARTITION BY t.trip_uuid, r.ord ORDER BY s.ord) AS prev
    FROM trips AS t
    CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(t.trip -> 'flights'))
        WITH ORDINALITY AS r (value, ord)
    CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(r.value -> 'Segment'))
        WITH ORDINALITY AS s (value, ord)
    WHERE tripit.is_own(r.value)
),

flight_groups AS (
    SELECT
        f.*,
        sum(
            CASE
                WHEN
                    f.prev IS NOT NULL
                    AND tripit.str(f.prev -> 'end_airport_code') IS NOT NULL
                    AND f.prev -> 'end_airport_code' = f.seg -> 'start_airport_code'
                    AND tripit.connects_within_24h(f.prev, f.seg)
                    THEN 0
                ELSE 1
            END
        ) OVER (PARTITION BY f.trip_uuid, f.res_ord ORDER BY f.seg_ord) - 1 AS gi
    FROM flight_segments AS f
),

flights AS (
    SELECT
        g.trip_uuid,
        g.deleted,
        g.gi,
        any_value(g.res) AS res,
        (array_agg(g.seg ORDER BY g.seg_ord))[1] AS first_seg,
        (array_agg(g.seg ORDER BY g.seg_ord DESC))[1] AS last_seg,
        string_agg(tripit.flight_number(g.seg), ', ' ORDER BY g.seg_ord) AS numbers,
        string_agg(
            coalesce(tripit.str(g.seg -> 'end_airport_code'), '???'), ' → ' ORDER BY g.seg_ord
        ) AS arrivals,
        count(*) AS legs
    FROM flight_groups AS g
    GROUP BY g.trip_uuid, g.deleted, g.res_ord, g.gi
),

-- Trains: connecting segments (same station, within 24 hours) form one journey.
rail_segments AS (
    SELECT
        t.trip_uuid,
        t.deleted,
        r.ord AS res_ord,
        r.value AS res,
        s.ord AS seg_ord,
        s.value AS seg,
        lag(s.value) OVER (PARTITION BY t.trip_uuid, r.ord ORDER BY s.ord) AS prev
    FROM trips AS t
    CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(t.trip -> 'rail'))
        WITH ORDINALITY AS r (value, ord)
    CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(r.value -> 'Segment'))
        WITH ORDINALITY AS s (value, ord)
    WHERE tripit.is_own(r.value)
),

rail_groups AS (
    SELECT
        f.*,
        sum(
            CASE
                WHEN
                    f.prev IS NOT NULL
                    AND tripit.str(f.prev -> 'end_station_name') IS NOT NULL
                    AND tripit.str(f.prev -> 'end_station_name')
                    = tripit.str(f.seg -> 'start_station_name')
                    AND tripit.connects_within_24h(f.prev, f.seg)
                    THEN 0
                ELSE 1
            END
        ) OVER (PARTITION BY f.trip_uuid, f.res_ord ORDER BY f.seg_ord) - 1 AS gi
    FROM rail_segments AS f
),

rails AS (
    SELECT
        g.trip_uuid,
        g.deleted,
        g.gi,
        any_value(g.res) AS res,
        (array_agg(g.seg ORDER BY g.seg_ord))[1] AS first_seg,
        (array_agg(g.seg ORDER BY g.seg_ord DESC))[1] AS last_seg,
        string_agg(
            tripit.place_name(g.seg -> 'start_station_name', g.seg -> 'StartStationAddress'),
            ' → ' ORDER BY g.seg_ord
        ) AS departures,
        count(*) AS legs
    FROM rail_groups AS g
    GROUP BY g.trip_uuid, g.deleted, g.res_ord, g.gi
),

-- Ground transport, hire cars and cruises: one item per segment. Cars and
-- cruises without segments are one item.
other_segments AS (
    SELECT
        t.trip_uuid,
        t.deleted,
        k.key AS res_type,
        r.value AS res,
        s.value AS seg,
        s.ord - 1 AS idx
    FROM trips AS t
    CROSS JOIN LATERAL unnest(ARRAY['transport', 'cars', 'cruise']) AS k (key)
    CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(t.trip -> k.key))
        WITH ORDINALITY AS r (value, ord)
    CROSS JOIN LATERAL jsonb_array_elements(
        CASE
            WHEN k.key = 'transport' OR jsonb_array_length(tripit.as_array(r.value -> 'Segment')) > 0
                THEN tripit.as_array(r.value -> 'Segment')
            ELSE jsonb_build_array(r.value)
        END
    ) WITH ORDINALITY AS s (value, ord)
    WHERE tripit.is_own(r.value)
),

others AS (
    SELECT
        o.*,
        CASE o.res_type
            WHEN 'transport' THEN coalesce(tripit.str(o.seg -> 'carrier_name'), 'Transport')
            WHEN 'cars' THEN coalesce(tripit.str(o.res -> 'supplier_name'), 'Car rental')
            ELSE coalesce(
                tripit.str(o.res -> 'supplier_name'), tripit.str(o.res -> 'display_name'), 'Cruise'
            )
        END AS label,
        tripit.place_name(o.seg -> 'start_location_name', o.seg -> 'StartLocationAddress') AS from_name,
        tripit.place_name(o.seg -> 'end_location_name', o.seg -> 'EndLocationAddress') AS to_name
    FROM other_segments AS o
)

SELECT
    f.trip_uuid,
    coalesce(tripit.str(f.first_seg -> 'uuid'), coalesce(f.res ->> 'uuid', 'undefined') || '#' || f.gi)
        AS item_key,
    'flights' AS category,
    'transport' AS kind,
    'flight' AS type,
    tripit.clip(
        coalesce(f.numbers || ' ', 'Flight ')
        || coalesce(tripit.str(f.first_seg -> 'start_airport_code'), '???') || ' → ' || f.arrivals,
        200
    ) AS title,
    tripit.iso_date(f.first_seg -> 'StartDateTime' -> 'date') AS start_date,
    tripit.iso_date(f.last_seg -> 'EndDateTime' -> 'date') AS end_date,
    tripit.hhmm(f.first_seg -> 'StartDateTime' -> 'time') AS start_time,
    tripit.hhmm(f.last_seg -> 'EndDateTime' -> 'time') AS end_time,
    coalesce(
        tripit.str(f.first_seg -> 'start_airport_name'), tripit.str(f.first_seg -> 'start_airport_code'), 'Airport'
    ) AS from_name,
    coalesce(
        tripit.str(f.last_seg -> 'end_airport_name'), tripit.str(f.last_seg -> 'end_airport_code'), 'Airport'
    ) AS to_name,
    tripit.str(f.first_seg -> 'start_airport_code') AS from_code,
    tripit.str(f.last_seg -> 'end_airport_code') AS to_code,
    f.legs::integer AS leg_count,
    f.deleted AS is_deleted
FROM flights AS f

UNION ALL

SELECT
    r.trip_uuid,
    coalesce(tripit.str(r.first_seg -> 'uuid'), coalesce(r.res ->> 'uuid', 'undefined') || '#' || r.gi),
    'trains',
    'transport',
    'train',
    tripit.clip(
        'Train ' || r.departures || ' → '
        || tripit.place_name(r.last_seg -> 'end_station_name', r.last_seg -> 'EndStationAddress'),
        200
    ),
    tripit.iso_date(r.first_seg -> 'StartDateTime' -> 'date'),
    tripit.iso_date(r.last_seg -> 'EndDateTime' -> 'date'),
    tripit.hhmm(r.first_seg -> 'StartDateTime' -> 'time'),
    tripit.hhmm(r.last_seg -> 'EndDateTime' -> 'time'),
    tripit.place_name(r.first_seg -> 'start_station_name', r.first_seg -> 'StartStationAddress'),
    tripit.place_name(r.last_seg -> 'end_station_name', r.last_seg -> 'EndStationAddress'),
    NULL,
    NULL,
    r.legs::integer,
    r.deleted
FROM rails AS r

UNION ALL

SELECT
    o.trip_uuid,
    coalesce(tripit.str(o.seg -> 'uuid'), coalesce(o.res ->> 'uuid', 'undefined') || '#' || o.idx),
    'transport',
    'transport',
    CASE o.res_type
        WHEN 'cars' THEN 'car'
        WHEN 'cruise' THEN 'cruise'
        ELSE CASE WHEN upper(coalesce(o.seg ->> 'detail_type_code', '')) = 'F' THEN 'ferry' ELSE 'transport_other' END
    END,
    tripit.clip(
        CASE
            WHEN o.from_name <> 'Unknown' AND o.to_name <> 'Unknown'
                THEN o.label || ': ' || o.from_name || ' → ' || o.to_name
            ELSE o.label
        END,
        200
    ),
    tripit.iso_date(o.seg -> 'StartDateTime' -> 'date'),
    tripit.iso_date(o.seg -> 'EndDateTime' -> 'date'),
    tripit.hhmm(o.seg -> 'StartDateTime' -> 'time'),
    tripit.hhmm(o.seg -> 'EndDateTime' -> 'time'),
    o.from_name,
    o.to_name,
    NULL,
    NULL,
    1,
    o.deleted
FROM others AS o

UNION ALL

SELECT
    t.trip_uuid,
    l.value ->> 'uuid',
    'stays',
    'stay',
    'stay',
    tripit.clip(
        coalesce(tripit.str(l.value -> 'supplier_name'), tripit.str(l.value -> 'display_name'), 'Stay'), 200
    ),
    d.check_in,
    greatest(d.check_in, d.check_out),
    tripit.hhmm(l.value -> 'StartDateTime' -> 'time'),
    tripit.hhmm(l.value -> 'EndDateTime' -> 'time'),
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    t.deleted
FROM trips AS t
CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(t.trip -> 'lodging')) AS l
CROSS JOIN LATERAL (
    SELECT
        coalesce(
            tripit.iso_date(l.value -> 'StartDateTime' -> 'date'), tripit.iso_date(t.trip -> 'startDate')
        ) AS check_in,
        coalesce(
            tripit.iso_date(l.value -> 'EndDateTime' -> 'date'), tripit.iso_date(t.trip -> 'endDate')
        ) AS check_out
) AS d
WHERE tripit.is_own(l.value)

UNION ALL

SELECT
    t.trip_uuid,
    a.value ->> 'uuid',
    'bookings',
    'booking',
    CASE upper(coalesce(a.value ->> 'detail_type_code', ''))
        WHEN 'C' THEN 'event'
        WHEN 'T' THEN 'event'
        WHEN 'M' THEN 'other'
        ELSE 'activity'
    END,
    tripit.clip(
        coalesce(tripit.str(a.value -> 'display_name'), tripit.str(a.value -> 'location_name'), 'Activity'), 200
    ),
    tripit.iso_date(a.value -> 'StartDateTime' -> 'date'),
    -- Multi-day activities widen the trip to their last day.
    tripit.iso_date(a.value -> 'EndDateTime' -> 'date'),
    tripit.hhmm(a.value -> 'StartDateTime' -> 'time'),
    tripit.hhmm(coalesce(a.value -> 'EndDateTime' -> 'time', a.value -> 'end_time')),
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    t.deleted
FROM trips AS t
CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(t.trip -> 'activities')) AS a
WHERE tripit.is_own(a.value)

UNION ALL

SELECT
    t.trip_uuid,
    r.value ->> 'uuid',
    'bookings',
    'booking',
    'restaurant',
    tripit.clip(
        coalesce(tripit.str(r.value -> 'supplier_name'), tripit.str(r.value -> 'display_name'), 'Restaurant'), 200
    ),
    tripit.iso_date(r.value -> 'DateTime' -> 'date'),
    NULL,
    tripit.hhmm(r.value -> 'DateTime' -> 'time'),
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    t.deleted
FROM trips AS t
CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(t.trip -> 'restaurants')) AS r
WHERE tripit.is_own(r.value)

UNION ALL

-- Notes have no traveller flag; every note is kept.
SELECT
    t.trip_uuid,
    n.value ->> 'uuid',
    'notes',
    'note',
    'note',
    tripit.clip(coalesce(tripit.str(n.value -> 'display_name'), 'Note'), 500),
    tripit.iso_date(n.value -> 'DateTime' -> 'date'),
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    t.deleted
FROM trips AS t
CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(t.trip -> 'notes')) AS n;
