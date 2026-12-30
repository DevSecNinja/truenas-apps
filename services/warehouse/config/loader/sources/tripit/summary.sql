-- One log line of counts after each run; never values.
SELECT format(
    'trips=%s skipped=%s deleted=%s items=%s',
    count(*) FILTER (WHERE NOT t.is_skipped AND NOT t.is_deleted),
    count(*) FILTER (WHERE t.is_skipped),
    count(*) FILTER (WHERE t.is_deleted),
    (SELECT count(*) FROM tripit.item AS i WHERE NOT i.is_deleted)
)
FROM tripit.trip AS t;
