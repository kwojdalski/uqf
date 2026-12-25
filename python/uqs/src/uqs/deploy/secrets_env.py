"""How a release reads the server's shared/config/secrets.env: as data, by a program
deploy.env runs, which expands and runs nothing.

Older releases sourced the file, or read it literally: quotes only around a whole value,
backslashes and `$` as they stand. A line can be right for one of the two and a wrong
password for the other - `CORP\\svc`, `"p\\$x"` - and nothing in it says which was meant.
So `prepare` (CHECK) refuses a value they read differently, before anything stops, and one
that passes reads the same to every release. deploy.env itself reads such a value
literally and warns: it was edited after the push, and refusing it there would refuse
every command on a running release, `stop` and `rollback` among them."""

from __future__ import annotations

#: The second argument that makes SECRETS_PY refuse what releases read differently.
CHECK = "check"

#: Prints an `export NAME='value'` line per assignment for deploy.env to eval, or names
#: the line it cannot read and exits 1. `literal` is the value; `shell` is a shell's
#: reading of the same text, or None where it would expand, run or split it: another
#: one is a warning, or with CHECK a refusal.
#: Blank lines and `#` comments are skipped, `export ` and a ` # comment` dropped. A
#: message names the line and variable, never the value. Bytes that are not UTF-8 go
#: through as they are, in any locale. Python 3.8+.
SECRETS_PY = r"""
import os, re, shlex, sys
path = sys.argv[1]
assign = re.compile(r"(?:export[ \t]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)")

# what may follow a $ that a shell keeps; anything else may be a name to it
inert = "/.,:=+%^~]} \t\\"

def refuse(n, why):
    sys.exit("%s line %d: %s" % (path, n, why))

def literal(text):
    if text[:1] in ("'", '"'):
        end = text.find(text[0], 1)
        rest = text[end + 1:].strip()
        return None if end < 0 or (rest and not rest.startswith("#")) else text[1:end]
    return re.sub(r"\s+#.*$", "", text).rstrip()

def shell(text):
    out, i = [], 0
    while i < len(text):
        c, after = text[i], text[i + 1:i + 2]
        if c == "'":
            end = text.find("'", i + 1)
            if end < 0:
                return None
            out.append(text[i + 1:end])
            i = end
        elif c == '"':
            i += 1
            while text[i:i + 1] != '"':
                c, after = text[i:i + 1], text[i + 1:i + 2]
                if not c or c == "`" or (c == "$" and after not in inert + "'\";&|<>"):
                    return None
                if c == "\\" and after in ("$", "`", '"', "\\"):
                    i += 1
                out.append(text[i])
                i += 1
        elif c == "\\":
            if not after:
                return None
            out.append(after)
            i += 1
        elif c in " \t":
            rest = text[i:].strip(" \t")
            return "".join(out) if not rest or rest.startswith("#") else None
        elif c in "`;&|<>()" or (c == "$" and after not in inert):
            return None
        elif c == "~" and (i == 0 or text[i - 1] == ":"):
            user = re.match(r"~[^/:\s]*", text[i:]).group()
            if re.fullmatch(r"~[+-]?\d*", user) or os.path.expanduser(user) != user:
                return None
            out.append(c)
        else:
            out.append(c)
        i += 1
    return "".join(out)

lines = []
with open(path, encoding="utf-8", errors="surrogateescape") as fh:
    for n, raw in enumerate(fh, 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        m = assign.fullmatch(line)
        if m is None:
            refuse(n, "not a NAME=VALUE line")
        name, text = m.groups()
        value = literal(text)
        if value is None or value != shell(text):
            why = ("%s's value does not read the same to every release. Write the password "
                   "itself, without backslashes added for a shell, in single quotes. One that "
                   "holds a single quote goes in double quotes; if it also holds a double "
                   "quote, dollar sign, backtick or backslash, nothing spells it - choose "
                   "another password" % name)
            if value is None or sys.argv[2:] == ["check"]:
                refuse(n, why)
            sys.stderr.write("%s line %d: warning, read as it stands: %s\n" % (path, n, why))
        lines.append("export %s=%s" % (name, shlex.quote(value)))
sys.stdout.buffer.write("\n".join(lines + [""]).encode("utf-8", "surrogateescape"))
"""
