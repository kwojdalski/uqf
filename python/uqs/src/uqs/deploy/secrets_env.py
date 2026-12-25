"""How a release reads the server's shared/config/secrets.env: as data, by a program
deploy.env runs. It was sourced before, so it is still read with the shell's quoting,
but nothing in it is expanded or run."""

from __future__ import annotations

#: Prints an `export NAME='value'` line per assignment for deploy.env to eval, or names
#: the line it cannot read and exits 1. Blank lines and `#` comments are skipped, leading
#: whitespace and `export ` dropped. A value's quotes and backslashes are taken off as
#: the shell does: '..' as written, \$ \` \" \\ inside "..", any \x outside, pieces
#: joined. Three things differ, for passwords pasted as they are: `$` and backticks are
#: kept as written, and so are spaces in a value with no quote or backslash, less a
#: ` # comment`. What the shell would have read as something else again is refused: a
#: second assignment on the line, `$'..'`, a `~` for a directory, a `;`, a value going on to the
#: next line. A refusal names the line and variable, never the value.
#: Bytes that are not UTF-8 go through as they are, in any locale. Python 3.8+.
SECRETS_PY = r"""
import re, shlex, sys
path = sys.argv[1]
assign = re.compile(r"(?:export[ \t]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)", re.S)
BLANK = " \t\r\n"

def refuse(n, why):
    sys.exit("%s line %d: %s" % (path, n, why))

def value_of(text, n, name):
    out, i, quoted = [], 0, False
    while i < len(text):
        c = text[i]
        if c in "'\"":
            quoted, i = True, i + 1
            while i < len(text) and text[i] != c:
                if c == '"' and text[i] == "\\" and text[i + 1:i + 2] in tuple('$`"\\'):
                    i += 1
                out.append(text[i])
                i += 1
            if i == len(text):
                refuse(n, "the quote that opens %s's value is not closed" % name)
        elif c == "\\":
            quoted, i = True, i + 1
            if i == len(text):
                refuse(n, "%s's value ends in a backslash - single-quote the value" % name)
            out.append(text[i])
        elif c == "$" and text[i + 1:i + 2] in ("'", '"'):
            refuse(n, "%s's value holds a $ before a quote, which is not read here - "
                   "single-quote the value" % name)
        elif c == "~" and (i == 0 or text[i - 1] == ":") and re.match(
            r"~[+-]?([/: \t]|$)", text[i:]
        ):
            refuse(n, "%s's value holds a ~, which is not expanded here - write the "
                   "directory out, or single-quote the value" % name)
        elif c == ";" and text[i + 1:i + 2] in ("", " ", "\t"):
            refuse(n, "%s's value holds a ; that ends a shell command - single-quote the "
                   "value, one assignment to a line" % name)
        elif c in " \t":
            rest = text[i:].strip(BLANK)
            if not rest or rest.startswith("#"):
                break
            if re.match(r"[A-Za-z_][A-Za-z0-9_]*=", rest):
                refuse(n, "%s's value is followed by another assignment - write one to a "
                       "line, or single-quote the value" % name)
            if quoted or re.search(r"['\"\\]", rest):
                refuse(n, "text follows %s's value - single-quote the whole value" % name)
            out.append(c)
        else:
            out.append(c)
        i += 1
    return "".join(out)

lines = []
with open(path, encoding="utf-8-sig", errors="surrogateescape") as fh:
    for n, raw in enumerate(fh, 1):
        line = raw.strip(BLANK)
        if not line or line.startswith("#"):
            continue
        m = assign.fullmatch(line)
        if m is None:
            refuse(n, "not a NAME=VALUE line")
        name, text = m.groups()
        lines.append("export %s=%s" % (name, shlex.quote(value_of(text, n, name))))
sys.stdout.buffer.write("\n".join(lines + [""]).encode("utf-8", "surrogateescape"))
"""
