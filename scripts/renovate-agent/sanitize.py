#!/usr/bin/env python3
"""Make untrusted or AI-written text safe to publish in GitHub Markdown.

Standard library only (RAS-10). Release notes, PR bodies, dashboard text and
Copilot verdicts are attacker-influenceable, so the text is rendered as inert
plain text instead of being filtered as Markdown:

- the visible length is capped per segment: plain text is cut before it is
  escaped and generated links or markers are kept or dropped whole, so
  truncation cannot undo a later step;
- raw HTML and HTML comments are removed, so hidden markers and tags cannot
  be planted, and control characters are dropped;
- images are dropped (no tracking pixels), and links survive only when their
  URL is in the allowlist from the evidence bundle manifest;
- every other URL gets a zero-width space after its scheme or "www", so it
  cannot autolink, whatever surrounds it;
- mentions (@user, @org/team) cannot notify anyone, and issue and PR
  references (#123, owner/repo#123, GH-123) cannot create cross-reference
  events in other threads;
- every Markdown-active character is escaped, and line-start block markers
  (headings, list items, setext underlines, thematic breaks, indentation) are
  neutralised, so the text cannot form code spans, emphasis, reference links,
  images, tables, fences, headings or lists, or break out of its quote block;
- allowlisted links are rendered as explicit links with an angle-bracket
  destination, so every character of the URL is kept.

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
# Bounded quantifiers keep these linear on hostile input such as a long run
# of "[" characters.
IMAGE = re.compile(r"!\[[^\]\n]{0,256}\]\([^)]{0,2048}\)")
LINK = re.compile(r"\[([^\]\n]{0,256})\]\(\s{0,8}<?([^)\s>]{1,2048})>?(?:\s+\"[^\"\n]{0,256}\")?\s{0,8}\)")
# The whole candidate up to whitespace: GitHub's autolinker may continue past
# characters such as an apostrophe, so a shorter match could hide a host.
BARE_URL = re.compile(r"(?<![A-Za-z0-9])(?:https?://|www\.)\S{1,2048}", re.IGNORECASE)
TRAILING_PUNCT = ".,;:!?)'\""
SAFE_DEST = re.compile(r"^[^\s<>]+$")
# Line-start markers that would make a heading, list, setext underline or
# thematic break inside the quote block.
BLOCK_START = re.compile(r"^[ \t]*(?:([#+=-])|(\d{1,9})([.)]))", re.MULTILINE)
# A colon that starts "//" (even an escaped "\/") is a URL scheme separator.
SCHEME_SEP = re.compile(r":(?=\\*/)")
WWW = re.compile(r"(?<![A-Za-z0-9])(www)(?=\\*\.)", re.IGNORECASE)
# The lookbehind keeps email addresses intact; "_" and backticks no longer
# protect a mention because emphasis and unmatched backticks render it live.
MENTION = re.compile(r"(?<![A-Za-z0-9])@(?=[A-Za-z0-9])")
ISSUE_REF = re.compile(r"#(?=\d)")
GH_REF = re.compile(r"\b(GH)-(?=\d)", re.IGNORECASE)
# "!" too: before a restored link token it would make that link an image.
MARKDOWN_ACTIVE = re.compile(r"([\\`*_\[\]|~!])")
# Bounds the work on huge inputs; the visible cap below is the real limit.
MAX_INPUT = 16384
TOKEN = re.compile(r"\x00(\d+)\x00")


def _strip_controls(text):
    return "".join(ch for ch in text if ch in "\n\t" or unicodedata.category(ch)[0] != "C")


def _link(label, url):
    """An explicit link; the angle brackets keep every character of the URL."""
    return f"[{label}](<{url}>)"


def _block_safe(text):
    """Escape line-start block markers and drop indentation (no code blocks)."""
    def fix(match):
        if match.group(1):
            return "\\" + match.group(1)
        return match.group(2) + "\\" + match.group(3)

    return BLOCK_START.sub(fix, re.sub(r"^[ \t]+", "", text, flags=re.MULTILINE))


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
    allowed = {url.strip() for url in allowed_urls if isinstance(url, str) and SAFE_DEST.match(url.strip())}

    text = _strip_controls(text.replace("\r\n", "\n").replace("\r", "\n"))
    text = HTML_COMMENT.sub("", text)
    text = HTML_TAG.sub("", text)
    text = re.sub(r"\n{3,}", "\n\n", text[:MAX_INPUT]).strip()
    text = IMAGE.sub("", text)

    # Links are swapped for placeholders, rendered by this function, so the
    # escaping below cannot break them. Control characters, including NUL,
    # were removed above, so a placeholder cannot collide with input. Each
    # token keeps its visible length for the length cap.
    tokens = []

    def token(markdown, visible):
        tokens.append((markdown, visible))
        return f"\x00{len(tokens) - 1}\x00"

    def link(match):
        # An explicit destination is compared exactly: its punctuation is part
        # of the URL.
        label, url = match.group(1).strip(), match.group(2)
        if url in allowed:
            return token(_link(_inert(label or url), url), len(label or url))
        marker = f"{label} (link removed)" if label else "(link removed)"
        return token(_inert(marker), len(marker))

    def bare(match):
        candidate = match.group(0)
        trimmed = candidate.rstrip(TRAILING_PUNCT)
        for url in (candidate, trimmed):
            if url and url in allowed:
                return token(_link(_inert(url), url), len(url)) + candidate[len(url):]
        return candidate

    text = LINK.sub(link, text)
    text = BARE_URL.sub(bare, text)

    # TOKEN.split alternates plain text and placeholder indexes.
    out, budget = [], max_len if max_len is not None else float("inf")
    for index, part in enumerate(TOKEN.split(text)):
        markdown, visible = tokens[int(part)] if index % 2 else (None, len(part))
        if visible > budget:
            if markdown is None:
                out.append(_inert(part[: max(0, int(budget) - 1)].rstrip()))
            if budget >= 1:
                out.append("\u2026")
            break
        out.append(markdown if markdown is not None else _inert(part))
        budget -= visible
    return _block_safe("".join(out))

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
