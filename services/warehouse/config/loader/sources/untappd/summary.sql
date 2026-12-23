-- One log line of counts after each run; never values.
SELECT format(
    'checkins=%s deleted=%s beers=%s breweries=%s venues=%s',
    count(*) FILTER (WHERE NOT c.is_deleted),
    count(*) FILTER (WHERE c.is_deleted),
    (SELECT count(*) FROM untappd.beer),
    (SELECT count(*) FROM untappd.brewery),
    (SELECT count(*) FROM untappd.venue)
)
FROM untappd.checkin AS c;
