#!/usr/bin/env python3
"""Make untrusted or AI-written text safe to publish in GitHub Markdown.

Standard library only (RAS-10). Release notes, PR bodies, dashboard text and
Copilot verdicts are attacker-influenceable, so the text is rendered as inert
plain text instead of being filtered as Markdown:

- the length is capped first, so truncation cannot undo a later step;
- raw HTML and HTML comments are removed, so hidden markers and tags cannot
  be planted, and control characters are dropped;
- images are dropped (no tracking pixels), and links survive only when their
  URL is in the allowlist from the evidence bundle manifest;
- every other URL gets a zero-width space after its scheme or "www", so it
  cannot autolink, whatever surrounds it;
- mentions (@user, @org/team) cannot notify anyone, and issue and PR
  references (#123, owner/repo#123, GH-123) cannot create cross-reference
  events in other threads;
- every Markdown-active character is escaped, so the text cannot form code
  spans, emphasis, reference links, images, tables or fences, or break out of
  its quote block.

CLI: reads {"text": str, "allowed_urls": [str], "max_len": int,
"block": bool} on stdin and writes the result on stdout.
"""
import json
import re
import sys
import unicodedata

ZWSP = "\u200b"
DEFAULT_MAX_LEN = 600
AI_HEADING = "AI-written, unverified"

HTML_COMMENT = re.compile(r"<!--.*?(?:-->|$)", re.DOTALL)
HTML_TAG = re.compile(r"</?[A-Za-z][^<>]*>")
IMAGE = re.compile(r"!\[[^\]\n]*\]\([^)\n]*\)")
LINK = re.compile(r"\[([^\]\n]*)\]\(\s*<?([^)\s>]+)>?(?:\s+\"[^\"\n]*\")?\s*\)")
BARE_URL = re.compile(r"(?<![A-Za-z0-9])(?:https?://|www\.)[^\s<>\"'`]+", re.IGNORECASE)
# A colon that starts "//" (even an escaped "\/") is a URL scheme separator.
SCHEME_SEP = re.compile(r":(?=\\*/)")
WWW = re.compile(r"(?<![A-Za-z0-9])(www)(?=\\*\.)", re.IGNORECASE)
# The lookbehind keeps email addresses intact; "_" and backticks no longer
# protect a mention because emphasis and unmatched backticks render it live.
MENTION = re.compile(r"(?<![A-Za-z0-9])@(?=[A-Za-z0-9])")
ISSUE_REF = re.compile(r"#(?=\d)")
GH_REF = re.compile(r"\b(GH)-(?=\d)", re.IGNORECASE)
MARKDOWN_ACTIVE = re.compile(r"([\\`*_\[\]|~])")
TOKEN = re.compile(r"\x00(\d+)\x00")


def _strip_controls(text):
    return "".join(ch for ch in text if ch in "\n\t" or unicodedata.category(ch)[0] != "C")


def _normalise_url(url):
    return url.strip().rstrip(".,;:!?")


def _inert(text):
    """Render untrusted text as plain text that cannot notify, link or format."""
    text = MENTION.sub("@" + ZWSP, text)
    text = ISSUE_REF.sub("#" + ZWSP, text)
    text = GH_REF.sub(lambda m: m.group(1) + "-" + ZWSP, text)
    text = SCHEME_SEP.sub(":" + ZWSP, text)
    text = WWW.sub(lambda m: m.group(1) + ZWSP, text)
    text = MARKDOWN_ACTIVE.sub(r"\\\1", text)
    # Entities could otherwise spell out characters neutralised above.
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def sanitize(text, allowed_urls=(), max_len=DEFAULT_MAX_LEN):
    """Return text that is safe to publish inside a GitHub Markdown block.

    max_len caps the visible text; escaping may make the Markdown longer.
    """
    if not isinstance(text, str):
        return ""
    allowed = {_normalise_url(url) for url in allowed_urls if isinstance(url, str)}

    text = _strip_controls(text.replace("\r\n", "\n").replace("\r", "\n"))
    text = HTML_COMMENT.sub("", text)
    text = HTML_TAG.sub("", text)
    text = re.sub(r"\n{3,}", "\n\n", text).strip()
    if max_len is not None and len(text) > max_len:
        text = text[: max(0, max_len - 1)].rstrip() + "\u2026"
    text = IMAGE.sub("", text)

    # Links are swapped for placeholders, rendered by this function, so the
    # escaping below cannot break them. Control characters, including NUL,
    # were removed above, so a placeholder cannot collide with input.
    tokens = []

    def token(markdown):
        tokens.append(markdown)
        return f"\x00{len(tokens) - 1}\x00"

    def link(match):
        label, url = match.group(1).strip(), _normalise_url(match.group(2))
        if url in allowed:
            return token(f"[{_inert(label) or url}]({url})")
        return token(f"{_inert(label)} (link removed)" if label else "(link removed)")

    def bare(match):
        url = _normalise_url(match.group(0))
        if url in allowed:
            return token(url) + match.group(0)[len(url):]
        return match.group(0)

    text = LINK.sub(link, text)
    text = BARE_URL.sub(bare, text)
    parts = TOKEN.split(text)
    # TOKEN.split alternates plain text and placeholder indexes.
    return "".join(tokens[int(part)] if index % 2 else _inert(part) for index, part in enumerate(parts))

def render_block(text, allowed_urls=(), max_len=DEFAULT_MAX_LEN):
    """Render sanitized text as a quote block under the fixed AI heading.

    The heading is a constant on purpose: a caller cannot relabel AI text as
    something more trustworthy.
    """
    body = sanitize(text, allowed_urls=allowed_urls, max_len=max_len)
    lines = [f"> **{AI_HEADING}**", ">"]
    lines.extend(f"> {line}" if line else ">" for line in body.split("\n"))
    return "\n".join(lines)


def main():
    try:
        request = json.load(sys.stdin)
    except json.JSONDecodeError as error:
        print(f"sanitize: invalid JSON on stdin: {error}", file=sys.stderr)
        return 2
    if not isinstance(request, dict):
        print("sanitize: expected a JSON object on stdin", file=sys.stderr)
        return 2
    allowed = request.get("allowed_urls") or []
    max_len = request.get("max_len", DEFAULT_MAX_LEN)
    if request.get("block"):
        out = render_block(request.get("text"), allowed_urls=allowed, max_len=max_len)
    else:
        out = sanitize(request.get("text"), allowed_urls=allowed, max_len=max_len)
    sys.stdout.write(out + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
