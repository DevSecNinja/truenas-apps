-- One log line of counts after each run; never values.
SELECT format(
    'certifications=%s exams=%s trainings=%s courses=%s expiring_soon=%s expired=%s',
    count(*) FILTER (WHERE c.kind = 'certification'),
    count(*) FILTER (WHERE c.kind = 'exam'),
    count(*) FILTER (WHERE c.kind = 'training'),
    count(*) FILTER (WHERE c.kind = 'course'),
    count(*) FILTER (WHERE c.status = 'expiring_soon'),
    count(*) FILTER (WHERE c.status = 'expired')
)
FROM certifications.credential AS c;
