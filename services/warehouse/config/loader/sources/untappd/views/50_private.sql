-- Personal check-in fields. Only dw_read_private may read *_private views,
-- and no login role holds it by default. Tagged friends are not exposed
-- here either; untappd.checkin has only their count, and the names stay in
-- meta.raw_record.
CREATE VIEW untappd.checkin_private AS
SELECT
    untappd.id(c.record -> 'checkin_id') AS checkin_id,
    untappd.str(c.record -> 'comment') AS comment,
    untappd.str(c.record -> 'photo_url') AS photo_url,
    c.deleted AS is_deleted
FROM meta.raw_current AS c
WHERE c.source = 'untappd';
