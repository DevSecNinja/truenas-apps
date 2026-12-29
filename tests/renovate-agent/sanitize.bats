#!/usr/bin/env bats
# scripts/renovate-agent/sanitize.py makes untrusted and AI-written text safe
# for public GitHub comments (RAS-10): no mentions, no cross-references, no
# raw HTML or images, links only from the evidence allowlist, no autolinks,
# no Markdown formatting or break-outs and a capped length.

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

@test "sanitize: mentions of users and teams cannot notify anyone" {
    run sanitize "ping @octocat and @DevSecNinja/maintainers"
    assert_success
    assert_output "ping @${ZWSP}octocat and @${ZWSP}DevSecNinja/maintainers"
}

@test "sanitize: email addresses are left alone" {
    run sanitize "mail security@example.test"
    assert_output "mail security@example.test"
}

@test "sanitize: issue and PR references cannot cross-link other threads" {
    run sanitize "fixes #12, owner/repo#34 and GH-56"
    assert_output "fixes #${ZWSP}12, owner/repo#${ZWSP}34 and GH-${ZWSP}56"
}

@test "sanitize: HTML comments and tags are removed, angle brackets escaped" {
    run sanitize 'safe<!-- renovate-agent:pr-status --><script>alert(1)</script><b>bold</b> 1 < 2'
    assert_output 'safealert(1)bold 1 &lt; 2'
    run sanitize 'a <https://evil.example.test/x> autolink'
    assert_output 'a  autolink'
}

@test "sanitize: an unterminated HTML comment cannot hide the rest of a comment" {
    run sanitize 'visible <!-- hidden marker'
    assert_output "visible"
}

@test "sanitize: entities are escaped so they cannot spell a mention" {
    run sanitize '&#64;octocat'
    assert_output "&amp;#${ZWSP}64;octocat"
}

@test "sanitize: images are dropped" {
    run sanitize 'before ![pixel](https://tracker.example.test/p.gif) after'
    assert_output "before  after"
}

@test "sanitize: links survive only when their URL is in the allowlist" {
    run sanitize 'see [notes](https://github.com/o/r/releases/tag/v1) and [bad](https://evil.example.test/x)' 'https://github.com/o/r/releases/tag/v1'
    assert_output 'see [notes](<https://github.com/o/r/releases/tag/v1>) and bad (link removed)'
}

@test "sanitize: bare URLs outside the allowlist cannot autolink" {
    run sanitize 'go to https://evil.example.test/login. or www.evil.example.test'
    assert_output "go to https:${ZWSP}//evil.example.test/login. or www${ZWSP}.evil.example.test"
}

@test "sanitize: allowlisted bare URLs stay live" {
    run sanitize 'see https://github.com/o/r.' 'https://github.com/o/r'
    assert_output "see [https:${ZWSP}//github.com/o/r](<https://github.com/o/r>)."
    # GFM drops a trailing underscore from a bare autolink; the explicit link keeps it.
    run sanitize 'tag https://github.com/o/r/releases/tag/v1_ ok' 'https://github.com/o/r/releases/tag/v1_'
    assert_output "tag [https:${ZWSP}//github.com/o/r/releases/tag/v1\\_](<https://github.com/o/r/releases/tag/v1_>) ok"
}

@test "sanitize: escaped URL schemes cannot autolink after Markdown unescapes them" {
    run sanitize 'https\://evil.example.test/path'
    assert_output "https\\\\:${ZWSP}//evil.example.test/path"
}

@test "sanitize: existing backticks cannot pair up to expose a URL" {
    run sanitize '`before https://evil.example.test/x after`'
    assert_output "\\\`before https:${ZWSP}//evil.example.test/x after\\\`"
}

@test "sanitize: reference-style links and images cannot form" {
    run sanitize $'[go][x] ![go][x]\n\n[x]: //evil.example.test/path'
    assert_output $'\\[go\\]\\[x\\] \\!\\[go\\]\\[x\\]\n\n\\[x\\]: //evil.example.test/path'
}

@test "sanitize: an exclamation mark cannot turn an allowlisted link into an image" {
    run sanitize $'![pixel](\nhttps://evidence.example.test/pixel.png)' 'https://evidence.example.test/pixel.png'
    assert_output ''
    run sanitize '!![drop](x)[pixel](https://evidence.example.test/pixel.png)' 'https://evidence.example.test/pixel.png'
    # ![drop](x) is dropped as an image; the escaped "!" leaves a plain link.
    assert_output '\![pixel](<https://evidence.example.test/pixel.png>)'
}

@test "sanitize: generated link markers count toward the visible length cap" {
    run sanitize "$(printf '[](x)%.0s' {1..120})" '' 20
    assert_output "(link removed)$(printf '\xe2\x80\xa6')"
}

@test "sanitize: unmatched backticks and emphasis cannot keep a mention or reference live" {
    run sanitize '``@octocat` `#12 _@octocat_ mail first_last@example.test'
    assert_output "\\\`\\\`@${ZWSP}octocat\\\` \\\`#${ZWSP}12 \\_@${ZWSP}octocat\\_ mail first\\_last@example.test"
}

@test "sanitize: truncating a long URL cannot make it autolink again" {
    run sanitize "x https://evil.example.test/$(printf 'a%.0s' {1..700})" '' 600
    assert_output --partial "x https:${ZWSP}//evil.example.test/aaa"
    assert_output --regexp "a$(printf '\xe2\x80\xa6')\$"
}

@test "sanitize: a link label cannot carry a mention" {
    run sanitize '[@octocat](https://github.com/o/r)' 'https://github.com/o/r'
    assert_output "[@${ZWSP}octocat](<https://github.com/o/r>)"
}

@test "sanitize: fences, emphasis and tables are escaped so text cannot break out or look official" {
    run sanitize $'```\n> **Approved by owner**\n```'
    refute_output --partial '``'
    assert_output --partial '&gt; \*\*Approved by owner\*\*'
    run sanitize '| a | ~~b~~ |'
    assert_output '\| a \| \~\~b\~\~ \|'
}

@test "sanitize: control characters are removed and the length is capped" {
    run sanitize $'a\x07b\x1bc' '' 600
    assert_output "abc"
    run sanitize "$(printf 'x%.0s' {1..50})" '' 10
    assert_output "xxxxxxxxx$(printf '\xe2\x80\xa6')"
}

@test "render_block: labels the text as AI-written and quotes every line" {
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

@test "main: invalid input fails with a clear error" {
    run bash -c "printf 'nope' | python3 '${SANITIZE}'"
    assert_failure 2
    assert_output --partial "invalid JSON"
}

@test "sanitize: an allowlisted prefix cannot carry a different host" {
    run sanitize "https://trusted.example'x@evil.example" 'https://trusted.example'
    assert_output "https:${ZWSP}//trusted.example'x@evil.example"
}

@test "sanitize: explicit link destinations keep their punctuation" {
    run sanitize '[release](https://github.com/o/r/releases/tag/v1!)' 'https://github.com/o/r/releases/tag/v1!'
    assert_output '[release](<https://github.com/o/r/releases/tag/v1!>)'
}

@test "sanitize: headings, lists, setext underlines and indentation are plain text" {
    run sanitize $'# Approved by owner\n- item\n1. one\n    code\n===\n---'
    assert_output $'\\# Approved by owner\n\\- item\n1\\. one\ncode\n\\===\n\\---'
}

@test "sanitize: a long run of brackets is processed in linear time" {
    run timeout 5 python3 -c 'import importlib.util, sys
spec = importlib.util.spec_from_file_location("s", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
m.sanitize("[" * 16384); m.sanitize("![" * 16384); print("ok")' "${SANITIZE}"
    assert_success
    assert_output ok
}
