-- One row per entry of the four arrays in the current data.json, with the
-- array it came from and every field parsed. Readers get the typed views in
-- 30_credentials.sql instead: roles.sql grants no raw_* view. evidenceFilePath
-- never reaches meta (DROP_KEYS_ANY_DEPTH), so no entry carries it.
--
-- achieved_on is the issue date of a certification, the exam date, the end
-- date of a training and the completion date of a course. Exams never expire.
-- status and days_until_expiry follow the database's current date;
-- expiring_soon means within six months.
--
-- credential_key hashes the kind, organization, name, first date and exam
-- code as a JSON array, so it stays stable when entries are reordered and a
-- missing field cannot make two entries collide.
CREATE VIEW certifications.raw_entry AS
WITH entries AS (
    SELECT
        k.kind,
        e.ord::integer AS position,
        e.value AS r
    FROM meta.raw_current AS c
    CROSS JOIN (
        VALUES
        ('certification', 'certifications'),
        ('exam', 'exams'),
        ('training', 'trainings'),
        ('course', 'courses')
    ) AS k (kind, array_key)
    CROSS JOIN LATERAL jsonb_array_elements(
        CASE jsonb_typeof(c.record -> k.array_key) WHEN 'array' THEN c.record -> k.array_key ELSE '[]' END
    ) WITH ORDINALITY AS e (value, ord)
    WHERE c.source = 'certifications' AND NOT c.deleted
),

parsed AS (
    SELECT
        e.kind,
        e.position,
        e.r,
        certifications.str(e.r -> 'name') AS name,
        certifications.str(e.r -> 'organization') AS organization,
        certifications.day(e.r -> CASE e.kind WHEN 'training' THEN 'endDate' ELSE 'date' END) AS achieved_on,
        CASE e.kind WHEN 'exam' THEN false ELSE certifications.flag(e.r -> 'expires') END AS expires
    FROM entries AS e
),

expiry AS (
    SELECT
        p.*,
        CASE WHEN p.expires THEN certifications.day(p.r -> 'expirationDate') END AS expires_on
    FROM parsed AS p
)

SELECT
    x.kind,
    md5(jsonb_build_array(
        x.kind, x.organization, x.name,
        certifications.str(x.r -> CASE x.kind WHEN 'training' THEN 'startDate' ELSE 'date' END),
        CASE x.kind WHEN 'exam' THEN certifications.str(x.r -> 'identifier') END
    )::text) AS credential_key,
    x.position,
    x.name,
    x.organization,
    x.achieved_on,
    x.expires,
    x.expires_on,
    CASE
        WHEN x.expires IS NULL THEN NULL
        WHEN NOT x.expires THEN 'no_expiry'
        WHEN x.expires_on IS NULL THEN NULL
        WHEN x.expires_on < current_date THEN 'expired'
        WHEN x.expires_on <= (current_date + interval '6 months')::date THEN 'expiring_soon'
        ELSE 'active'
    END AS status,
    x.expires_on - current_date AS days_until_expiry,
    CASE WHEN x.kind = 'exam' THEN certifications.str(x.r -> 'identifier') END AS exam_code,
    CASE WHEN x.kind = 'exam' THEN certifications.str(x.r -> 'certificationName') END AS certification_name,
    CASE WHEN x.kind = 'training' THEN certifications.day(x.r -> 'startDate') END AS start_date,
    CASE WHEN x.kind = 'training' THEN certifications.day(x.r -> 'endDate') END AS end_date,
    CASE WHEN x.kind = 'training' THEN certifications.str(x.r -> 'city') END AS city,
    CASE WHEN x.kind = 'training' THEN certifications.str(x.r -> 'country') END AS country,
    certifications.str(x.r -> 'description') AS description,
    certifications.str(x.r -> 'badgeUrl') AS badge_url
FROM expiry AS x;
