"""Refuse a `\\d` that names more than one level, in this repository's own q (#1411).

PeachQ cannot switch into a nested working context (`\\d .qf.px`,
`\\d .qpipe.job.demo`): it fails the line it appears on, and with it the file.
Everything this tree writes therefore defines its names fully qualified from
the root, and at most opens one level:

    \\d .                          allowed (back to the root)
    \\d .qtorq                     allowed (one level)
    .qpipe.job.demo.facts:{...}   how a name is defined
    \\d .qetl.job                  refused
    system"d .qf.px"              refused (the same switch, spelled as a command)

WHAT IS SCANNED is the single list SCOPE below: every `.q` file under those
paths, and the ```q fences of every `.md`/`.qmd` file there. Add a path to the
list to bring it under the rule; tests/ joins when its own conversion lands
(#1412). lib/ is vendored and never scanned. It is the tree's OWN q the rule is
about: a site's declarations written nested still load on KDB-X, and
uqs deploy build converts them for kdb+ 4.0.

    python3 scripts/gates/check.py nested-contexts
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

#: The one list. Directories are scanned for `.q` (and `.md`/`.qmd` q fences);
#: a file is scanned as itself.
SCOPE = (
    "src",
    "scripts",
    "sidecars",
    "tests",
    "docs",
    "README.md",
    "python/uqs/README.md",
)

_NESTED = re.compile(r"^\\d\s+\.[A-Za-z_]\w*\.\S")
# `system"d .a.b"`, `system("d .a.b")` and `value"\\d .a.b"` all switch (#3542 SC-3).
# So do the trapped `@[system;"d .a.b";::]` and `system each enlist "d .a.b"`.
_COMMAND = re.compile(
    r'(?:system|value)(?:\s+each)?\s*[\[(;]?\s*(?:enlist\s+)?"(?:d|\\\\d)\s+\.[A-Za-z_]\w*\.\S'
)
_FENCE_OPEN = re.compile(r"^\s*```+\s*q\s*$")
_FENCE_CLOSE = re.compile(r"^\s*```+\s*$")


def files(root: Path, scope: tuple[str, ...] = SCOPE) -> list[Path]:
    out: list[Path] = []
    for entry in scope:
        path = root / entry
        if path.is_file():
            out.append(path)
        elif path.is_dir():
            out += sorted(p for p in path.rglob("*") if p.suffix in {".q", ".md", ".qmd"})
    return out


def q_lines(path: Path) -> list[tuple[int, str]]:
    """The (line number, code) pairs of q in `path`: all of a `.q` file, the
    fenced ```q blocks of a document - each read through the shared comment
    model (scripts/gates/q_source.py), so a `\\d` quoted in a block comment or
    after a file-ending `\\` is prose, not a switch."""
    text = path.read_text(encoding="utf-8", errors="replace")
    if path.suffix == ".q":
        return list(enumerate(q_source.code_lines(text), 1))
    out: list[tuple[int, str]] = []
    block: list[tuple[int, str]] = []
    inside = False
    for n, line in enumerate(text.splitlines(), 1):
        if not inside and _FENCE_OPEN.match(line):
            inside, block = True, []
        elif inside and _FENCE_CLOSE.match(line):
            inside = False
            out += _code_of(block)
        elif inside:
            block.append((n, line))
    return out + (_code_of(block) if inside else [])


def _code_of(block: list[tuple[int, str]]) -> list[tuple[int, str]]:
    """One fenced block's lines through the shared comment model, numbers kept."""
    code = q_source.code_lines("\n".join(line for _, line in block))
    return [(n, c) for (n, _), c in zip(block, code, strict=True)]


def problems(root: Path, scope: tuple[str, ...] = SCOPE) -> list[str]:
    found = []
    for path in files(root, scope):
        for n, line in q_lines(path):
            if _NESTED.match(line) or _COMMAND.search(line):
                found.append(
                    f"{path.relative_to(root).as_posix()}:{n}: `{line.strip()}` names more than "
                    "one level - define the names fully qualified from the root instead "
                    "(`.qpipe.job.x.f:{...}`), with at most a one-level `\\d .name`"
                )
    return found
