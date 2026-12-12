#!/usr/bin/env python3
r"""Which parts of a q file are code: the one comment model the policy rules share (#3187).

Six rules each carried their own copy of "a line starting `/`, and a trailing
` /`", and every copy missed the same two things q itself reads as comments:

  - a BLOCK comment: a line holding only `/` opens one, a line holding only
    `\` closes it, and everything between is prose however code-like it looks;
  - the END OF THE FILE: a line holding only `\` outside a block ends the
    script - q reads nothing after it.

So a function named in a block comment, or in the notes after a lone `\`,
counted as a call, a definition or a declaration, depending on the rule.

`code_lines` returns one entry per line of the text (so a finding's line
number is still the file's), with every comment blanked. A trailing comment is
a `/` that follows whitespace OUTSIDE a string literal - the string scan is
what lets this strip trailing comments at all, where the copies either left
them in or cut a string that held ` / `. `blank_strings=True` also blanks the
inside of every string, for a rule that must not read prose in a message as
code. A string may span lines (W04): one left open at the end of a line goes on into the
next line when that begins with whitespace, as q's own continuation does, and
that line is prose up to the closing quote - a leading `/` there is no comment.
Escapes honored. A system command
line (`\cd /tmp`, `\l x.q`) is kept whole: q hands it the rest of the line.

    python3 -c 'import q_source; print(q_source.code_lines(open("f.q").read()))'
"""

from __future__ import annotations

import re

#: A line that is only `/` (opens a block comment) or only `\` (closes one, or
#: ends the file), trailing whitespace allowed.
_BLOCK_OPEN = re.compile(r"^/\s*$")
_BLOCK_CLOSE = re.compile(r"^\\\s*$")


def _strip_line(line: str, blank_strings: bool, in_string: bool = False) -> tuple[str, bool]:
    """One line without its trailing comment, strings blanked if asked, and whether a
    string is still open at its end. `in_string`: the line starts inside one."""
    if not in_string:
        if line.lstrip().startswith("/"):
            return "", False
        if line.startswith("\\"):
            return line.rstrip(), False  # a system command takes the rest: `\cd /tmp`
    out: list[str] = []
    i = 0
    while i < len(line):
        ch = line[i]
        if in_string:
            if ch == "\\" and i + 1 < len(line):
                out.append("  " if blank_strings else line[i : i + 2])
                i += 2
                continue
            if ch == '"':
                in_string = False
                out.append(ch)
            else:
                out.append(" " if blank_strings else ch)
        elif ch == '"':
            in_string = True
            out.append(ch)
        elif ch == "/" and i > 0 and line[i - 1] in " \t":
            break
        else:
            out.append(ch)
        i += 1
    return "".join(out).rstrip(), in_string


def code_lines(text: str, *, blank_strings: bool = False) -> list[str]:
    """The lines of q source `text` with every comment blanked: as many strings
    as `text.splitlines()`, each the code on that line. `blank_strings` also
    blanks the inside of every string literal."""
    out: list[str] = []
    in_block = False
    ended = False
    open_string = False
    for line in text.splitlines():
        if open_string and line[:1] not in (" ", "\t"):
            open_string = False  # a statement starts at column 0: the quote was never closed
        if open_string:
            kept, open_string = _strip_line(line, blank_strings, True)
            out.append(kept)
        elif ended:
            out.append("")
        elif in_block:
            in_block = not _BLOCK_CLOSE.match(line)
            out.append("")
        elif _BLOCK_OPEN.match(line):
            in_block = True
            out.append("")
        elif _BLOCK_CLOSE.match(line):
            ended = True
            out.append("")
        else:
            kept, open_string = _strip_line(line, blank_strings)
            out.append(kept)
    return out


def code(text: str, *, blank_strings: bool = False) -> str:
    """`code_lines` joined back into one text, newlines kept."""
    return "\n".join(code_lines(text, blank_strings=blank_strings))
