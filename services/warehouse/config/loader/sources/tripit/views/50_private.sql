-- Sensitive TripIt fields: booking references, costs, traveller names, loyalty
-- and ticket numbers, and free text. Only dw_read_private may read *_private
-- views, and no login role holds it by default.

CREATE VIEW tripit.trip_private AS
SELECT
    c.source_key AS trip_uuid,
    tripit.str(c.record -> 'trip' -> 'description') AS description,
    tripit.str(c.record -> 'trip' -> 'PrimaryLocationAddress' -> 'address') AS primary_location_address,
    c.deleted AS is_deleted
FROM meta.raw_current AS c
WHERE c.source = 'tripit';

CREATE VIEW tripit.booking_reference_private AS
SELECT
    c.source_key AS trip_uuid,
    k.key AS reservation_type,
    r.value ->> 'uuid' AS reservation_uuid,
    tripit.is_own(r.value) AS is_own,
    tripit.str(r.value -> 'supplier_conf_num') AS supplier_conf_num,
    tripit.str(r.value -> 'record_locator') AS record_locator,
    tripit.str(r.value -> 'booking_site_conf_num') AS booking_site_conf_num,
    tripit.str(r.value -> 'booking_site_name') AS booking_site_name,
    tripit.str(r.value -> 'booking_site_url') AS booking_site_url,
    tripit.iso_date(r.value -> 'booking_date') AS booking_date,
    tripit.str(r.value -> 'total_cost') AS total_cost,
    tripit.str(r.value -> 'notes') AS notes,
    c.deleted AS is_deleted
FROM meta.raw_current AS c
CROSS JOIN LATERAL unnest(
    ARRAY['flights', 'lodging', 'rail', 'cars', 'cruise', 'transport', 'activities', 'restaurants']
) AS k (key)
CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(c.record -> k.key)) AS r
WHERE c.source = 'tripit';

CREATE VIEW tripit.traveler_private AS
SELECT
    c.source_key AS trip_uuid,
    k.key AS reservation_type,
    r.value ->> 'uuid' AS reservation_uuid,
    p.key AS role,
    tripit.str(t.value -> 'first_name') AS first_name,
    tripit.str(t.value -> 'last_name') AS last_name,
    tripit.str(t.value -> 'ticket_num') AS ticket_num,
    tripit.str(t.value -> 'frequent_traveler_supplier') AS frequent_traveler_supplier,
    tripit.str(t.value -> 'frequent_traveler_num') AS frequent_traveler_num,
    c.deleted AS is_deleted
FROM meta.raw_current AS c
CROSS JOIN LATERAL unnest(
    ARRAY['flights', 'lodging', 'rail', 'cars', 'cruise', 'transport', 'activities', 'restaurants']
) AS k (key)
CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(c.record -> k.key)) AS r
CROSS JOIN LATERAL unnest(ARRAY['Traveler', 'Guest']) AS p (key)
CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(r.value -> p.key)) AS t
WHERE c.source = 'tripit';

CREATE VIEW tripit.note_private AS
SELECT
    c.source_key AS trip_uuid,
    n.value ->> 'uuid' AS note_key,
    tripit.str(n.value -> 'text') AS text,
    tripit.str(n.value -> 'url') AS url,
    c.deleted AS is_deleted
FROM meta.raw_current AS c
CROSS JOIN LATERAL jsonb_array_elements(tripit.as_array(c.record -> 'notes')) AS n
WHERE c.source = 'tripit';
