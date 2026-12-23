-- One row per Untappd check-in in the current snapshot, including check-ins
-- missing from the newest export (is_deleted). Times are UTC, as Untappd
-- exports them; checkin_date is the UTC calendar day.
--
-- Personal fields stay out of this view: comment and photo_url are in
-- checkin_private, and tagged friends appear only as a count. All three stay
-- in meta.raw_record unchanged.
--
-- The export has no venue id, and the beer or brewery id can be missing in
-- other tools' output, so beer_key, brewery_key and venue_key fall back to a
-- hash of the names. The hashed JSON array keeps each field's position, so a
-- missing city or state cannot make two venues collide.
CREATE VIEW untappd.checkin AS
WITH parsed AS (
    SELECT
        c.source_key,
        c.record AS r,
        c.deleted,
        c.first_seen_at,
        c.last_seen_at,
        coalesce(untappd.id(c.record -> 'bid'), untappd.id(c.record -> 'beer_id')) AS beer_id,
        untappd.id(c.record -> 'brewery_id') AS brewery_id,
        untappd.str(c.record -> 'beer_name') AS beer_name,
        untappd.str(c.record -> 'brewery_name') AS brewery_name,
        untappd.str(c.record -> 'venue_name') AS venue_name,
        untappd.str(c.record -> 'venue_city') AS venue_city,
        untappd.str(c.record -> 'venue_state') AS venue_state,
        untappd.str(c.record -> 'venue_country') AS venue_country
    FROM meta.raw_current AS c
    WHERE c.source = 'untappd'
)

SELECT
    untappd.id(p.r -> 'checkin_id') AS checkin_id,
    untappd.instant(p.r -> 'created_at') AS checked_in_at,
    (untappd.instant(p.r -> 'created_at') AT TIME ZONE 'UTC')::date AS checkin_date,
    coalesce(p.beer_id::text, 'n:' || md5(lower(jsonb_build_array(p.brewery_name, p.beer_name)::text))) AS beer_key,
    p.beer_id,
    p.beer_name,
    untappd.str(p.r -> 'beer_type') AS beer_style,
    untappd.num(p.r -> 'beer_abv') AS beer_abv,
    untappd.num(p.r -> 'beer_ibu') AS beer_ibu,
    coalesce(p.brewery_id::text, 'n:' || md5(lower(coalesce(p.brewery_name, '')))) AS brewery_key,
    p.brewery_id,
    p.brewery_name,
    untappd.str(p.r -> 'brewery_city') AS brewery_city,
    untappd.str(p.r -> 'brewery_state') AS brewery_state,
    untappd.str(p.r -> 'brewery_country') AS brewery_country,
    CASE
        WHEN p.venue_name IS NOT NULL
            THEN md5(lower(jsonb_build_array(p.venue_name, p.venue_city, p.venue_state, p.venue_country)::text))
    END AS venue_key,
    p.venue_name,
    p.venue_city,
    p.venue_state,
    p.venue_country,
    untappd.num(p.r -> 'venue_lat')::double precision AS venue_lat,
    untappd.num(p.r -> 'venue_lng')::double precision AS venue_lng,
    -- Untappd's smallest rating is 0.25; 0 or empty means not rated.
    nullif(untappd.num(p.r -> 'rating_score'), 0) AS rating_score,
    untappd.str(p.r -> 'serving_type') AS serving_type,
    untappd.str(p.r -> 'purchase_venue') AS purchase_venue,
    untappd.list(p.r -> 'flavor_profiles') AS flavor_profiles,
    cardinality(untappd.list(p.r -> 'tagged_friends')) AS tagged_friend_count,
    untappd.num(p.r -> 'total_toasts')::integer AS total_toasts,
    untappd.num(p.r -> 'total_comments')::integer AS total_comments,
    nullif(untappd.num(p.r -> 'global_rating_score'), 0) AS global_rating_score,
    nullif(untappd.num(p.r -> 'global_weighted_rating_score'), 0) AS global_weighted_rating_score,
    untappd.str(p.r -> 'comment') IS NOT NULL AS has_comment,
    untappd.str(p.r -> 'photo_url') IS NOT NULL AS has_photo,
    untappd.str(p.r -> 'checkin_url') AS checkin_url,
    untappd.str(p.r -> 'beer_url') AS beer_url,
    untappd.str(p.r -> 'brewery_url') AS brewery_url,
    p.deleted AS is_deleted,
    p.first_seen_at AS version_first_seen_at,
    p.last_seen_at AS version_last_seen_at
FROM parsed AS p;
