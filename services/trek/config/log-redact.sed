# Redacts credentials from TREK's console log lines before Docker stores them
# (GNU sed -E; services/trek/compose.yaml pipes the app's stdout and stderr
# through it). TREK logs request paths verbatim, and several routes carry a
# token as a path segment: invitations, share and journey links, calendar
# feeds and webhooks (32 to 43 characters of hex, base64url or UUID).
# Tests: tests/trek/integration/log-redact.bats.

# A query string, whatever its parameters.
s/\?[^[:space:]"'<>]+/?[REDACTED]/g

# A path segment of 32 or more token characters (the shortest TREK token), also
# before an extension such as .ics. TREK logs the raw path, so a percent-encoded
# octet (%66) counts as one token character. Each pass replaces one segment, so
# adjacent segments loop. Shorter names, such as stack-frame file names, stay
# readable.
:segment
s#/([A-Za-z0-9_-]|%[0-9A-Fa-f]{2}){32,}([/.?[:space:]"'<>]|$)#/[REDACTED]\2#
t segment

# Bearer credentials and TREK's own token formats, anywhere in a line.
s/([Bb]earer)[[:space:]]+[^[:space:]"'<>]+/\1 [REDACTED]/g
s/(trek(oa)?_)[0-9A-Fa-f]{16,}/\1[REDACTED]/g
