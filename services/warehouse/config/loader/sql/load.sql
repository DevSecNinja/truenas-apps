-- Loads one inbox file as dw_loader, in one transaction, and validates the
-- result before it commits, so a file that fails a check never becomes
-- current. The content and the file name travel as base64 through \copy,
-- never in statement text, so no logged error carries either. The read stops
-- one byte past the size limit, which meta.load_file then rejects.
\set ON_ERROR_STOP on
BEGIN;
CREATE TEMP TABLE load_doc (content_base64 text) ON COMMIT DROP;
\copy load_doc FROM PROGRAM 'head -c "$LOAD_READ_BYTES" -- "$LOAD_FILE" 2>/dev/null | base64 -w 0'
CREATE TEMP TABLE load_meta (name_base64 text) ON COMMIT DROP;
\copy load_meta FROM PROGRAM 'printf %s "$LOAD_FILE_NAME" | base64 -w 0'
SELECT CASE l.status
    WHEN 'skipped' THEN 'skipped (already loaded)'
    ELSE format(
        '%s run=%s records=%s new=%s changed=%s unchanged=%s deleted=%s',
        l.status, l.run_id, l.records_total, l.records_new, l.records_changed,
        l.records_unchanged, l.keys_deleted
    )
END
FROM meta.load_file(
    :'source', :'file_sha256',
    (SELECT convert_from(decode(m.name_base64, 'base64'), 'UTF8') FROM load_meta AS m),
    to_timestamp(:'file_mtime'::bigint), :'loader_version',
    (SELECT d.content_base64 FROM load_doc AS d)
) AS l;
\i :generic_assertions
\i :source_assertions
COMMIT;
