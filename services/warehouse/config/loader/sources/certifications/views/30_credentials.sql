-- Typed views for the MCP (dw_read_typed). credential has every entry with
-- the columns all four kinds share; the per-kind views add their own.

CREATE VIEW certifications.credential AS
SELECT
    e.kind,
    e.credential_key,
    e.name,
    e.organization,
    e.achieved_on,
    e.expires,
    e.expires_on,
    e.status,
    e.days_until_expiry,
    e.description,
    e.badge_url
FROM certifications.raw_entry AS e;

CREATE VIEW certifications.certification AS
SELECT
    e.credential_key AS certification_key,
    e.name,
    e.organization,
    e.achieved_on AS issued_on,
    e.expires,
    e.expires_on,
    e.status,
    e.days_until_expiry,
    e.description,
    e.badge_url
FROM certifications.raw_entry AS e
WHERE e.kind = 'certification';

-- exam_code is the provider's public exam code; certification_name names the
-- certification the exam counts towards.
CREATE VIEW certifications.exam AS
SELECT
    e.credential_key AS exam_key,
    e.name,
    e.exam_code,
    e.organization,
    e.achieved_on AS taken_on,
    e.certification_name,
    e.description
FROM certifications.raw_entry AS e
WHERE e.kind = 'exam';

CREATE VIEW certifications.training AS
SELECT
    e.credential_key AS training_key,
    e.name,
    e.organization,
    e.start_date,
    e.end_date,
    e.city,
    e.country,
    e.expires,
    e.expires_on,
    e.status,
    e.days_until_expiry,
    e.description,
    e.badge_url
FROM certifications.raw_entry AS e
WHERE e.kind = 'training';

CREATE VIEW certifications.course AS
SELECT
    e.credential_key AS course_key,
    e.name,
    e.organization,
    e.achieved_on AS completed_on,
    e.expires,
    e.expires_on,
    e.status,
    e.days_until_expiry,
    e.description,
    e.badge_url
FROM certifications.raw_entry AS e
WHERE e.kind = 'course';

-- Credentials that expire from today up to six months ahead; order by
-- days_until_expiry. Use credential with expires_on for another window.
CREATE VIEW certifications.expiring_soon AS
SELECT
    c.kind,
    c.credential_key,
    c.name,
    c.organization,
    c.expires_on,
    c.days_until_expiry,
    c.badge_url
FROM certifications.credential AS c
WHERE c.status = 'expiring_soon';
