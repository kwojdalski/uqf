"""What a failed q run said, cut short without losing the error (ERRMSG-8).

A q script that signals prints the error first - `'type`, or on KDB-X
`'2026.12.06T08:20:02.233 type` - then one backtrace frame per call, each with a
caret line under it. Every refusal that quoted "the last three lines" of that
output quoted the frames and dropped the one line that names the error. This
keeps the first `'` line, then the tail.
"""

from __future__ import annotations


def said(text: str | None, keep: int = 3, sep: str = " ") -> str:
    """`text`'s first q error line (one starting with `'`), then its last `keep`
    other lines, joined by `sep`; blank and caret-only lines dropped, "" for none.
    `text` is what q wrote - its stderr, else its stdout - or None."""
    lines = [ln.rstrip() for ln in (text or "").strip().splitlines()]
    lines = [ln for ln in lines if ln.strip() not in ("", "^")]
    errors = [i for i, ln in enumerate(lines) if ln.lstrip().startswith("'")]
    tail = list(range(max(0, len(lines) - keep), len(lines)))
    chosen = sorted({*errors[:1], *tail})
    return sep.join(lines[i].strip() for i in chosen)
