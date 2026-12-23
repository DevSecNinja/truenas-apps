-- Small Untappd marts for dashboards. Only current check-ins count. Months
-- and days are UTC calendar periods, as Untappd exports UTC times. Rank
-- columns order the "top" views; the views themselves are unordered.

CREATE VIEW mart.untappd_checkins_per_month AS
WITH firsts AS (
    SELECT
        c.beer_key,
        min(c.checked_in_at) AS first_checked_in_at
    FROM untappd.checkin AS c
    WHERE NOT c.is_deleted
    GROUP BY c.beer_key
)

SELECT
    date_trunc('month', c.checkin_date)::date AS month,
    count(*)::integer AS checkins,
    count(DISTINCT c.beer_key)::integer AS unique_beers,
    count(DISTINCT c.beer_key) FILTER (WHERE c.checked_in_at = f.first_checked_in_at)::integer AS new_beers,
    round(avg(c.rating_score), 2) AS avg_rating
FROM untappd.checkin AS c
INNER JOIN firsts AS f USING (beer_key)
WHERE NOT c.is_deleted
GROUP BY 1;

CREATE VIEW mart.untappd_top_styles AS
SELECT
    coalesce(c.beer_style, 'Unknown') AS beer_style,
    count(*)::integer AS checkins,
    count(DISTINCT c.beer_key)::integer AS unique_beers,
    round(avg(c.rating_score), 2) AS avg_rating,
    rank() OVER (ORDER BY count(*) DESC)::integer AS checkin_rank
FROM untappd.checkin AS c
WHERE NOT c.is_deleted
GROUP BY 1;

CREATE VIEW mart.untappd_top_breweries AS
SELECT
    b.brewery_key,
    b.brewery_name,
    b.brewery_country,
    b.checkin_count AS checkins,
    b.beer_count AS unique_beers,
    b.avg_rating,
    rank() OVER (ORDER BY b.checkin_count DESC)::integer AS checkin_rank
FROM untappd.brewery AS b;

-- Rated beers only; rating_delta is the owner's average minus Untappd's
-- weighted global rating.
CREATE VIEW mart.untappd_ratings_vs_global AS
SELECT
    b.beer_key,
    b.beer_name,
    b.brewery_name,
    b.beer_style,
    b.rating_count AS my_rating_count,
    b.avg_rating AS my_avg_rating,
    b.global_weighted_rating_score AS global_rating,
    round(b.avg_rating - b.global_weighted_rating_score, 2) AS rating_delta
FROM untappd.beer AS b
WHERE b.avg_rating IS NOT NULL AND b.global_weighted_rating_score IS NOT NULL;

-- Check-ins on planned TripIt trip days, joined on the UTC check-in day.
CREATE VIEW mart.trip_checkins AS
SELECT
    d.trip_uuid,
    d.trip_name,
    count(c.checkin_id)::integer AS checkins,
    count(DISTINCT c.beer_key)::integer AS unique_beers,
    round(avg(c.rating_score), 2) AS avg_rating
FROM mart.trip_days AS d
INNER JOIN untappd.checkin AS c ON d.day = c.checkin_date AND NOT c.is_deleted
GROUP BY d.trip_uuid, d.trip_name;
