-- Beers, breweries and venues from the owner's current check-ins. Names and
-- attributes come from the newest check-in, because Untappd renames beers and
-- breweries and restyles beers over time. Check-ins missing from the newest
-- export are left out.

CREATE VIEW untappd.beer AS
WITH latest AS (
    SELECT DISTINCT ON (c.beer_key)
        c.beer_key,
        c.beer_id,
        c.beer_name,
        c.beer_style,
        c.beer_abv,
        c.beer_ibu,
        c.brewery_key,
        c.brewery_name,
        c.beer_url,
        c.global_rating_score,
        c.global_weighted_rating_score
    FROM untappd.checkin AS c
    WHERE NOT c.is_deleted
    ORDER BY c.beer_key, c.checked_in_at DESC NULLS LAST, c.checkin_id DESC
),

stats AS (
    SELECT
        c.beer_key,
        count(*) AS checkin_count,
        count(c.rating_score) AS rating_count,
        round(avg(c.rating_score), 2) AS avg_rating,
        min(c.checked_in_at) AS first_checked_in_at,
        max(c.checked_in_at) AS last_checked_in_at
    FROM untappd.checkin AS c
    WHERE NOT c.is_deleted
    GROUP BY c.beer_key
)

SELECT
    l.beer_key,
    l.beer_id,
    l.beer_name,
    l.beer_style,
    l.beer_abv,
    l.beer_ibu,
    l.brewery_key,
    l.brewery_name,
    l.beer_url,
    l.global_rating_score,
    l.global_weighted_rating_score,
    s.checkin_count::integer AS checkin_count,
    s.rating_count::integer AS rating_count,
    s.avg_rating,
    s.first_checked_in_at,
    s.last_checked_in_at
FROM latest AS l
INNER JOIN stats AS s USING (beer_key);

CREATE VIEW untappd.brewery AS
WITH latest AS (
    SELECT DISTINCT ON (c.brewery_key)
        c.brewery_key,
        c.brewery_id,
        c.brewery_name,
        c.brewery_city,
        c.brewery_state,
        c.brewery_country,
        c.brewery_url
    FROM untappd.checkin AS c
    WHERE NOT c.is_deleted
    ORDER BY c.brewery_key, c.checked_in_at DESC NULLS LAST, c.checkin_id DESC
),

stats AS (
    SELECT
        c.brewery_key,
        count(*) AS checkin_count,
        count(DISTINCT c.beer_key) AS beer_count,
        count(c.rating_score) AS rating_count,
        round(avg(c.rating_score), 2) AS avg_rating,
        min(c.checked_in_at) AS first_checked_in_at,
        max(c.checked_in_at) AS last_checked_in_at
    FROM untappd.checkin AS c
    WHERE NOT c.is_deleted
    GROUP BY c.brewery_key
)

SELECT
    l.brewery_key,
    l.brewery_id,
    l.brewery_name,
    l.brewery_city,
    l.brewery_state,
    l.brewery_country,
    l.brewery_url,
    s.checkin_count::integer AS checkin_count,
    s.beer_count::integer AS beer_count,
    s.rating_count::integer AS rating_count,
    s.avg_rating,
    s.first_checked_in_at,
    s.last_checked_in_at
FROM latest AS l
INNER JOIN stats AS s USING (brewery_key);

-- Venues are businesses where the owner checked in; check-ins without a
-- venue are left out.
CREATE VIEW untappd.venue AS
WITH latest AS (
    SELECT DISTINCT ON (c.venue_key)
        c.venue_key,
        c.venue_name,
        c.venue_city,
        c.venue_state,
        c.venue_country,
        c.venue_lat,
        c.venue_lng
    FROM untappd.checkin AS c
    WHERE NOT c.is_deleted AND c.venue_key IS NOT NULL
    ORDER BY c.venue_key, c.checked_in_at DESC NULLS LAST, c.checkin_id DESC
),

stats AS (
    SELECT
        c.venue_key,
        count(*) AS checkin_count,
        count(DISTINCT c.beer_key) AS beer_count,
        min(c.checked_in_at) AS first_checked_in_at,
        max(c.checked_in_at) AS last_checked_in_at
    FROM untappd.checkin AS c
    WHERE NOT c.is_deleted AND c.venue_key IS NOT NULL
    GROUP BY c.venue_key
)

SELECT
    l.venue_key,
    l.venue_name,
    l.venue_city,
    l.venue_state,
    l.venue_country,
    l.venue_lat,
    l.venue_lng,
    s.checkin_count::integer AS checkin_count,
    s.beer_count::integer AS beer_count,
    s.first_checked_in_at,
    s.last_checked_in_at
FROM latest AS l
INNER JOIN stats AS s USING (venue_key);
