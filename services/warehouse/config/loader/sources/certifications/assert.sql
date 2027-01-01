-- Certification checks. load.sql runs them as dw_loader inside each load
-- transaction, and load.sh again as the `warehouse` owner after all files.
-- They read the typed views only; messages carry no record values.
\set ON_ERROR_STOP on

DO $assert$
BEGIN
    IF EXISTS (SELECT 1 FROM certifications.credential AS c WHERE c.name IS NULL OR c.organization IS NULL) THEN
        RAISE EXCEPTION 'assertion failed: certification entries without a name or organization';
    END IF;
    IF EXISTS (SELECT 1 FROM certifications.credential AS c WHERE c.achieved_on IS NULL)
        OR EXISTS (SELECT 1 FROM certifications.training AS t WHERE t.start_date IS NULL) THEN
        RAISE EXCEPTION 'assertion failed: certification entries without a valid YYYY-MM-DD date';
    END IF;
    IF EXISTS (SELECT 1 FROM certifications.credential AS c WHERE c.expires IS NULL) THEN
        RAISE EXCEPTION 'assertion failed: certification entries without a boolean expires';
    END IF;
    IF EXISTS (SELECT 1 FROM certifications.credential AS c WHERE c.expires AND c.expires_on IS NULL) THEN
        RAISE EXCEPTION 'assertion failed: expiring certification entries without a valid expirationDate';
    END IF;
    IF EXISTS (
        SELECT 1 FROM certifications.credential AS c GROUP BY c.credential_key HAVING count(*) > 1
    ) THEN
        RAISE EXCEPTION 'assertion failed: duplicate certification entries (same kind, organization, name and date)';
    END IF;
END
$assert$;
