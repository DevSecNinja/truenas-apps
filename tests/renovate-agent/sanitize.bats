#!/usr/bin/env bats
# scripts/renovate-agent/sanitize.py makes untrusted and AI-written text safe
# for public GitHub comments (RAS-10): no mentions, no cross-references, no
# raw HTML or images, links only from the evidence allowlist, no fence
# break-outs and a capped length.

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    SANITIZE="${REPO_ROOT}/scripts/renovate-agent/sanitize.py"
    export PYTHONIOENCODING=utf-8
    # Importing the module must not leave __pycache__ in the repository.
    export PYTHONDONTWRITEBYTECODE=1
}

# sanitize TEXT [ALLOWED_URL] [MAX_LEN]: prints the sanitized text.
sanitize() {
    python3 - "${SANITIZE}" "$@" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("sanitize", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
allowed = [sys.argv[3]] if len(sys.argv) > 3 and sys.argv[3] else []
max_len = int(sys.argv[4]) if len(sys.argv) > 4 else 600
sys.stdout.write(mod.sanitize(sys.argv[2], allowed_urls=allowed, max_len=max_len))
EOF
}

# U+200B ZERO WIDTH SPACE as UTF-8 bytes; $'\u200b' depends on the locale.
ZWSP=$(printf '\xe2\x80\x8b')

@test "mentions of users and teams cannot notify anyone" {
    run sanitize "ping @octocat and @DevSecNinja/maintainers"
    assert_success
    assert_output "ping @${ZWSP}octocat and @${ZWSP}DevSecNinja/maintainers"
}

@test "email addresses are left alone" {
    run sanitize "mail security@example.test"
    assert_output "mail security@example.test"
}

@test "issue and PR references cannot cross-link other threads" {
    run sanitize "fixes #12, owner/repo#34 and GH-56"
    assert_output "fixes #${ZWSP}12, owner/repo#${ZWSP}34 and GH-${ZWSP}56"
}

@test "HTML comments and tags are removed, angle brackets escaped" {
    run sanitize 'safe<!-- renovate-agent:pr-status --><script>alert(1)</script><b>bold</b> 1 < 2'
    assert_output 'safealert(1)bold 1 &lt; 2'
}

@test "an unterminated HTML comment cannot hide the rest of a comment" {
    run sanitize 'visible <!-- hidden marker'
    assert_output "visible"
}

@test "entities are escaped so they cannot spell a mention" {
    run sanitize '&#64;octocat'
    assert_output "&amp;#${ZWSP}64;octocat"
}

@test "images are dropped" {
    run sanitize 'before ![pixel](https://tracker.example.test/p.gif) after'
    assert_output "before  after"
}

@test "links survive only when their URL is in the allowlist" {
    run sanitize 'see [notes](https://github.com/o/r/releases/tag/v1) and [bad](https://evil.example.test/x)' 'https://github.com/o/r/releases/tag/v1'
    assert_output 'see [notes](https://github.com/o/r/releases/tag/v1) and bad (link removed)'
}

@test "bare URLs outside the allowlist become inert code spans" {
    run sanitize 'go to https://evil.example.test/login.'
    assert_output 'go to `https://evil.example.test/login`.'
}

@test "a link label cannot carry a mention" {
    run sanitize '[@octocat](https://github.com/o/r)' 'https://github.com/o/r'
    assert_output "[@${ZWSP}octocat](https://github.com/o/r)"
}

@test "code fences are flattened so text cannot break out of its block" {
    run sanitize $'```\n> **Approved by owner**\n```'
    refute_output --partial '```'
    assert_output --partial '&gt; **Approved by owner**'
}

@test "control characters are removed and the length is capped" {
    run sanitize $'a\x07b\x1bc' '' 600
    assert_output "abc"
    run sanitize "$(printf 'x%.0s' {1..50})" '' 10
    assert_output "xxxxxxxxx$(printf '\xe2\x80\xa6')"
}

@test "render_block labels the text as AI-written and quotes every line" {
    run python3 "${SANITIZE}" <<'EOF'
{"text": "line one\n\nline @two", "block": true}
EOF
    assert_success
    assert_line --index 0 "> **AI-written, unverified**"
    assert_line --index 1 ">"
    assert_line --index 2 "> line one"
    assert_line --index 3 ">"
    assert_line --index 4 "> line @${ZWSP}two"
}

@test "invalid input fails with a clear error" {
    run bash -c "printf 'nope' | python3 '${SANITIZE}'"
    assert_failure 2
    assert_output --partial "invalid JSON"
}
