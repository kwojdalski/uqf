"""Refuse a q test assertion given the wrong number of arguments (#3193).

q applies a function to fewer arguments than it takes without complaint: the
result is a PROJECTION, which a test statement builds and throws away. So
`.qunit.assertEquals[count p;12]` - the message forgotten - checks nothing,
and the test it sits in passes whatever `count p` is. Sixty-five assertions in
seven suites were like that, one test of them with no working assertion at all.

The harness now fails a test that makes no assertion (tests/lib/support.q),
but that catches only a test whose EVERY assertion is under-applied. This
catches each one, in the text: every call of a qUnit or `.qt.support`
assertion under tests/ must be given exactly the arguments the function takes.
Too many is refused as well - q throws 'rank there, but only when the line runs.

A call is found by its full name followed by `[`, and its arguments are split
on the semicolons at the bracket's own depth, outside strings. An EMPTY
argument - `f[a;b;]`, an elided last one - is missing, not given: q builds a
projection over it exactly as it does over a dropped one. Comments, block
comments and the text after a file-ending `\\` are read through the shared
comment model (scripts/gates/q_source.py), so a call quoted there is not
judged. A call that is not applied with brackets (passed as a value, or
applied with `.` or `@`) is not judged.

    python3 scripts/gates/check.py assert-arity
"""

from __future__ import annotations

import importlib.util
import re
import sys
from pathlib import Path


def _load_q_source():
    """scripts/gates/q_source.py: the q comment model every rule shares (#3187)."""
    path = Path(__file__).resolve().parents[1] / "q_source.py"
    loaded = sys.modules.get("q_source")
    if loaded is not None and Path(getattr(loaded, "__file__", "") or "").resolve() == path:
        return loaded
    spec = importlib.util.spec_from_file_location("q_source", path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules["q_source"] = module
    spec.loader.exec_module(module)
    return module


q_source = _load_q_source()

#: Where the assertions are called.
SCOPE = ("tests", "sidecars")

#: Each assertion's full name -> the arguments it takes. The vendored qUnit's
#: (tests/lib/qunit.q) and the shared helpers' (tests/lib/support.q).
ARITY: dict[str, int] = {
    ".qunit.assertEquals": 3,
    ".qunit.assertTrue": 2,
    ".qunit.assertFalse": 2,
    ".qunit.assertThrows": 4,
    ".qunit.assertError": 3,
    ".qunit.assertEmpty": 2,
    ".qunit.assertNotEmpty": 2,
    ".qunit.assertThat": 4,
    ".qunit.assertKnown": 3,
    ".qt.support.assertApprox": 4,
}

#: The files that define the assertions, not call them.
DEFINERS = ("tests/lib/qunit.q",)

#: `.qunit.assertEquals [x;y]` with a space is the same bracket call (#3542 SC-4): it is a
#: projection when short of arguments, which never runs and passes.
_CALL = re.compile(
    r"(?<![\w.])("
    + "|".join(re.escape(n) for n in sorted(ARITY, key=len, reverse=True))
    + r")[ \t]*\["
)


def arguments(text: str) -> list[str] | None:
    """The arguments of a bracket call whose `[` ends just before `text`, or None
    when the bracket is never closed. Semicolons inside nested brackets, braces,
    parentheses or strings do not split; a ` /` comment runs to the line's end."""
    depth = 0
    out: list[str] = []
    cur: list[str] = []
    i = 0
    in_string = False
    while i < len(text):
        c = text[i]
        if in_string:
            cur.append(c)
            if c == "\\" and i + 1 < len(text):
                cur.append(text[i + 1])
                i += 1
            elif c == '"':
                in_string = False
        elif c == '"':
            in_string = True
            cur.append(c)
        elif c == "/" and (i == 0 or text[i - 1] in " \t\n"):
            end = text.find("\n", i)
            i = len(text) if end < 0 else end
            continue
        elif c in "([{":
            depth += 1
            cur.append(c)
        elif c in ")]}":
            if depth == 0:
                out.append("".join(cur))
                return out
            depth -= 1
            cur.append(c)
        elif c == ";" and depth == 0:
            out.append("".join(cur))
            cur = []
        else:
            cur.append(c)
        i += 1
    return None


def file_problems(rel: str, text: str) -> list[str]:
    """Every assertion call in one file's text given the wrong number of arguments."""
    out: list[str] = []
    # Find calls with strings blanked (a hint that quotes one is no call), read arguments from
    # the text; a line's blanked form is padded back to its length (an open string loses its tail).
    plain = q_source.code_lines(text)
    blank = q_source.code_lines(text, blank_strings=True)
    text = "\n".join(plain)
    masked = "\n".join(b.ljust(len(p)) for p, b in zip(plain, blank, strict=True))
    for m in _CALL.finditer(masked):
        name = m.group(1)
        args = arguments(text[m.end() :])
        if args is None:
            continue
        given = [a for a in args if a.strip()]
        if len(args) == ARITY[name] and len(given) == len(args):
            continue
        line = text.count("\n", 0, m.start()) + 1
        if len(args) > ARITY[name]:
            kind = "'rank when it runs"
        elif len(given) < len(args):
            kind = "an elided argument is missing - a projection that never runs"
        else:
            kind = "a projection that never runs"
        out.append(
            f"{rel}:{line}: {name} given {len(given)} argument(s), takes {ARITY[name]} - {kind}"
        )
    return out


def problems(root: Path) -> list[str]:
    out: list[str] = []
    for top in SCOPE:
        for path in sorted((root / top).rglob("*.q")):
            rel = path.relative_to(root).as_posix()
            if rel in DEFINERS:
                continue
            out.extend(file_problems(rel, path.read_text()))
    return out
