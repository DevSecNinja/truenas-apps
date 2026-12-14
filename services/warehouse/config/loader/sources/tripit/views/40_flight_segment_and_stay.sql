-- Per flown segment of the owner's own flights (parseFlights in the trips
-- repo): route, schedule, airline, class, distance and duration.
CREATE VIEW tripit.flight_segment AS
SELECT
    i.trip_uuid,
    r.value ->> 'uuid' AS reservation_uuid,
    s.value ->> 'uuid' AS segment_uuid,
    s.ord::integer AS segment_index,
    tripit.iso_date(s.value -> 'StartDateTime' -> 'date') AS departure_date,
    tripit.hhmm(s.value -> 'StartDateTime' -> 'time') AS departure_time,
    tripit.str(s.value -> 'StartDateTime' -> 'utc_offset') AS departure_utc_offset,
    tripit.iso_date(s.value -> 'EndDateTime' -> 'date') AS arrival_date,
    tripit.hhmm(s.value -> 'EndDateTime' -> 'time') AS arrival_time,
    tripit.str(s.value -> 'EndDateTime' -> 'utc_offset') AS arrival_utc_offset,
    tripit.instant(s.value -> 'StartDateTime') AS departs_at,
    tripit.instant(s.value -> 'EndDateTime') AS arrives_at,
    tripit.str(s.value -> 'start_airport_code') AS from_code,
    tripit.str(s.value -> 'start_airport_name') AS from_airport,
    tripit.str(s.value -> 'start_city_name') AS from_city,
    tripit.str(s.value -> 'start_country_code') AS from_country,
    tripit.num(s.value -> 'start_airport_latitude') AS from_lat,
    tripit.num(s.value -> 'start_airport_longitude') AS from_lng,
    tripit.str(s.value -> 'end_airport_code') AS to_code,
    tripit.str(s.value -> 'end_airport_name') AS to_airport,
    tripit.str(s.value -> 'end_city_name') AS to_city,
    tripit.str(s.value -> 'end_country_code') AS to_country,
    tripit.num(s.value -> 'end_airport_latitude') AS to_lat,
    tripit.num(s.value -> 'end_airport_longitude') AS to_lng,
    tripit.str(s.value -> 'marketing_airline') AS airline,
    tripit.str(s.value -> 'marketing_airline_code') AS airline_code,
    tripit.flight_number(s.value) AS flight_number,
    tripit.str(s.value -> 'operating_airline') AS operating_airline,
    tripit.str(s.value -> 'aircraft_display_name') AS aircraft,
    tripit.str(s.value -> 'service_class') AS service_class,
    tripit.str(s.value -> 'seats') AS seat,
    (
        SELECT CASE WHEN pg_input_is_valid(d, 'numeric') THEN d::numeric END
        FROM (SELECT regexp_replace(tripit.str(s.value -> 'distance'), '[^0-9.]', '', 'g') AS d) AS x
    ) AS distance_km,
    (
        SELECT coalesce((regexp_match(d, '(\d+)\s*h'))[1]::integer * 60, 0)
            + coalesce((regexp_match(d, '(\d+)\s*m'))[1]::integer, 0)
        FROM (SELECT tripit.str(s.value -> 'duration') AS d) AS x
        WHERE x.d IS NOT NULL
    ) AS duration_min,
    s.value ->> 'is_international' IN ('true', '1') AS is_international,
    i.is_deleted
FROM (SELECT DISTINCT t.trip_uuid, t.is_deleted FROM tripit.trip AS t WHERE NOT t.is_skipped) AS i
INNER JOIN meta.raw_current AS c ON c.source = 'tripit' AND i.trip_uuid = c.source_key
CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(c.record -> 'flights')) AS r
CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(r.value -> 'Segment')) WITH ORDINALITY AS s (value, ord)
WHERE tripit.is_own(r.value);

-- Per stay of the owner's own lodging reservations.
CREATE VIEW tripit.stay AS
SELECT
    i.trip_uuid,
    i.item_key AS stay_key,
    i.title AS name,
    tripit.str(l.value -> 'Address' -> 'address') AS address,
    tripit.str(l.value -> 'Address' -> 'city') AS city,
    tripit.str(l.value -> 'Address' -> 'country') AS country,
    tripit.num(l.value -> 'Address' -> 'latitude') AS lat,
    tripit.num(l.value -> 'Address' -> 'longitude') AS lng,
    i.start_date AS check_in_date,
    i.end_date AS check_out_date,
    i.end_date - i.start_date AS nights,
    i.start_time AS check_in_time,
    i.end_time AS check_out_time,
    tripit.str(l.value -> 'room_type') AS room_type,
    tripit.str(l.value -> 'number_guests') AS number_guests,
    i.is_deleted
FROM tripit.item AS i
INNER JOIN meta.raw_current AS c ON c.source = 'tripit' AND i.trip_uuid = c.source_key
CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(c.record -> 'lodging')) AS l
WHERE i.category = 'stays' AND l.value ->> 'uuid' = i.item_key;
