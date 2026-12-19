-- Loads one inbox file as dw_loader, in one transaction, and validates the
-- result before it commits, so a file that fails a check never becomes
-- current. The content travels as base64 through \copy and the file name
-- through a temporary table, so no statement text, and therefore no logged
-- error, carries either.
\set ON_ERROR_STOP on
BEGIN;
CREATE TEMP TABLE load_doc (content_base64 text) ON COMMIT DROP;
\copy load_doc FROM PROGRAM 'base64 -w 0 -- "$LOAD_FILE" 2>/dev/null'
CREATE TEMP TABLE load_meta ON COMMIT DROP AS SELECT :'file_name'::text AS file_name;
SELECT CASE l.status
    WHEN 'skipped' THEN 'skipped (already loaded)'
    ELSE format(
        '%s run=%s records=%s new=%s changed=%s unchanged=%s deleted=%s',
        l.status, l.run_id, l.records_total, l.records_new, l.records_changed,
        l.records_unchanged, l.keys_deleted
    )
END
FROM meta.load_file(
    :'source', :'file_sha256', (SELECT m.file_name FROM load_meta AS m),
    to_timestamp(:'file_mtime'::bigint), :'loader_version',
    (SELECT d.content_base64 FROM load_doc AS d)
) AS l;
\i :generic_assertions
\i :source_assertions
COMMIT;