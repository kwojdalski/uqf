"""What the CLI console colors on its own: the log highlighter's rule (#3118).

Rich's default ReprHighlighter colored Python reprs inside plain CLI text, in
fragments: `2026` and `11` of a date apart from the rest, `00:00:00` as an
IPv6 address, `db1:6003` of `hdb1:6003` but not the `h`, a path's directory
apart from its file name, and the bare number in `(pid 41234)`. The same
value printed by `uqs logs` was one span. This applies, for every line a
command prints as text, the rule uqs.logger.highlight applies to a log
message - the same scanner, not a copy of its patterns - so a value looks
the same in a plan, a report and a log:

  date, time, timestamp   one green span exactly as written: q (2026.11.27,
  timespan, month          2026.11.27D00:00:00.000, 0D00:00:01.5, 2026.11m,
                           10:11:12) and ISO 8601, Z or +hh:mm offset included
  q symbol `abc           yellow, each element of `a`b`c on its own
  uuid, 32/40/64 hex      bright blue
  value after `=`         `key=value` (no space): True/1b green, False/0b red,
                          None dim, path bold, number magenta (negative red),
                          other bright cyan
  everything else         not colored: numbers, units and percentages in
                          prose, paths, URLs, hosts, versions, True/None in
                          prose, quoted strings, brackets and `a .. b` ranges

Process names and endpoints: a process name, a host, the `:` and the port are
all prose, so `hdb1`, `hdb1:6003` and `prodhost:22` print alike - uncolored.
Neither the logs nor any table styles a process name, and no shape tells a
process name from any other word.

Explicit styling wins: text a command styles itself (markup, or a styled
Text) is left exactly as it styled it - a date inside a yellow warning stays
yellow. A whole-line `style=` is honored by rendering.CliConsole.

The highlighter only adds styles: the characters printed never change, and
with no terminal (a pipe, `--json`) no style is written at all.
"""

from __future__ import annotations

from rich.highlighter import Highlighter
from rich.text import Text

from uqs.logger.highlight import pieces

#: loguru's color names, as highlight.pieces gives them, in Rich's spelling.
RICH_STYLE = {
    "green": "green",
    "red": "red",
    "yellow": "yellow",
    "magenta": "magenta",
    "dim": "dim",
    "bold": "bold",
    "light-blue": "bright_blue",
    "light-cyan": "bright_cyan",
}


class CliHighlighter(Highlighter):
    """The CLI console's highlighter: highlight.pieces' colors, as Rich spans."""

    def highlight(self, text: Text) -> None:
        if text.style:  # styled whole by the command
            return
        explicit = [(span.start, span.end) for span in text.spans]
        start = 0
        for piece, color in pieces(text.plain):
            end = start + len(piece)
            if color is not None:
                for lo, hi in _unstyled(start, end, explicit):
                    text.stylize(RICH_STYLE[color], lo, hi)
            start = end


def _unstyled(start: int, end: int, explicit: list[tuple[int, int]]) -> list[tuple[int, int]]:
    """The parts of [start, end) that no explicit span covers."""
    parts = [(start, end)]
    for lo, hi in explicit:
        if hi <= start or lo >= end:
            continue
        parts = [
            part
            for a, b in parts
            for part in ((a, min(b, lo)), (max(a, hi), b))
            if part[0] < part[1]
        ]
    return parts
