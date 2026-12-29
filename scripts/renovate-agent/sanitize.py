#!/usr/bin/env python3
"""Make untrusted or AI-written text safe to publish in GitHub Markdown.

Standard library only (RAS-10). Release notes, PR bodies, dashboard text and
Copilot verdicts are attacker-influenceable. Before any of it reaches a
public comment or issue:

- mentions (@user, @org/team) cannot notify anyone;
- issue and PR references (#123, owner/repo#123, GH-123) cannot create
  cross-reference events in other threads;
- raw HTML and HTML comments are removed, so hidden markers and tags cannot
  be planted;
- images are dropped (no tracking pixels), and links survive only when their
  URL is in the allowlist from the evidence bundle manifest;
- code fences are flattened, so text cannot break out of its quote block;
- control characters are removed and the length is capped.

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
IMAGE = re.compile(r"!\[[^\]]*\]\([^)]*\)")
LINK = re.compile(r"\[([^\]]*)\]\(\s*<?([^)\s>]+)>?(?:\s+\"[^\"]*\")?\s*\)")
BARE_URL = re.compile(r"(?<![\w/`])(?:https?://|www\.)[^\s<>()`]+", re.IGNORECASE)
MENTION = re.compile(r"(?<![\w`])@(?=[A-Za-z0-9])")
ISSUE_REF = re.compile(r"(?<![&`])#(?=\d)")
GH_REF = re.compile(r"\b(GH)-(?=\d)", re.IGNORECASE)
FENCE = re.compile(r"`{3,}|~{3,}")


def _strip_controls(text):
    return "".join(ch for ch in text if ch in "\n\t" or unicodedata.category(ch)[0] != "C")


def _normalise_url(url):
    return url.strip().rstrip(".,;:!?")


def _neutralise(text):
    """Stop mentions and issue references from notifying or cross-linking."""
    text = MENTION.sub("@" + ZWSP, text)
    text = ISSUE_REF.sub("#" + ZWSP, text)
    return GH_REF.sub(lambda m: m.group(1) + "-" + ZWSP, text)


def sanitize(text, allowed_urls=(), max_len=DEFAULT_MAX_LEN):
    """Return text that is safe to publish inside a GitHub Markdown block."""
    if not isinstance(text, str):
        return ""
    allowed = {_normalise_url(url) for url in allowed_urls if isinstance(url, str)}

    text = _strip_controls(text.replace("\r\n", "\n").replace("\r", "\n"))
    text = HTML_COMMENT.sub("", text)
    text = HTML_TAG.sub("", text)
    # Entities could spell out characters the steps below neutralise.
    text = text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
    text = IMAGE.sub("", text)

    # Kept links are swapped for placeholders so the bare-URL pass below
    # cannot touch them. Control characters were removed above, so the
    # placeholder cannot collide with input.
    kept = []

    def link(match):
        label, url = _neutralise(match.group(1).strip()), _normalise_url(match.group(2))
        if url in allowed:
            kept.append(f"[{label or url}]({url})")
            return f"\x00{len(kept) - 1}\x00"
        return f"{label} (link removed)" if label else "(link removed)"

    text = LINK.sub(link, text)

    def bare(match):
        url = _normalise_url(match.group(0))
        trailing = match.group(0)[len(url):]
        if url in allowed:
            return match.group(0)
        # A code span never autolinks; the URL stays readable but inert.
        return f"`{url}`{trailing}"

    text = BARE_URL.sub(bare, text)
    text = FENCE.sub("`", text)
    text = _neutralise(text)
    text = re.sub(r"\x00(\d+)\x00", lambda m: kept[int(m.group(1))], text)
    text = re.sub(r"\n{3,}", "\n\n", text).strip()

    if max_len is not None and len(text) > max_len:
        text = text[: max(0, max_len - 1)].rstrip() + "\u2026"
    return text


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
