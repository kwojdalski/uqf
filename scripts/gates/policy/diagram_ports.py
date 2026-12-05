"""Fail if a `procname :port` label in a d2 diagram disagrees with the stack.

docs/diagrams/stack-topology.d2 hand-copies every procname and port into node
labels (`fxfeed1 :6069`). Its header names docs/reference/processes.md as the
authority, and that file is generated from scripts/processes/process_ports.csv
(uqf's processes) and the vendored process.csv (TorQ's). Nothing compared the
two, so the next port move would have left the picture showing the wrong
port while every gate passed (#1369; #890 fixed the names, not the ports).

The authority is read, not copied: the same composed process rows that
operational_docs.py renders, resolved at the default base port with
the one port grammar (`uqs.portexpr`). A label whose procname is not a process
at all fails too - a renamed process whose box was left behind.

Unlike the other checks it reads the stack through uqs, so it runs under the
project environment: `uv run python scripts/gates/check.py diagram-ports`.
"""

from __future__ import annotations

import os
import re
import sys
from pathlib import Path
from unittest import mock

#: This checkout: scripts/gates/policy/<this file>. Its uqs is the one read.
REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO / "python" / "uqs" / "src"))

#: Where the d2 sources are, under the root checked.
DIAGRAMS = Path("docs") / "diagrams"

#: `fxfeed1 :6069` - a procname, one space, a four-digit port. Prose such as
#: "reachable on :6075" has no procname directly before the colon and is
#: deliberately not matched.
LABEL = re.compile(r"\b(?P<proc>[a-z][a-z0-9_]*) :(?P<port>\d{4,5})\b")

#: The variables that make uqs compose another stack than the one the diagram
#: draws: another runtime (UQS_RUNTIME), another TorQ or starter pack, another
#: data root. The verdict read them, so one shell passed a diagram another
#: failed (#3187). They are unset for the read: the diagram draws the default
#: runtime over the vendored trees, as docs/reference/processes.md does.
STACK_ENV = ("UQS_RUNTIME", "TORQHOME", "TORQAPPHOME", "UQS_DATA_ROOT")


def authoritative_ports(root: Path = REPO) -> dict[str, int]:
    """procname -> port at the default base, for every process in `root`'s stack."""
    from uqs import portexpr
    from uqs.model.registry import DEFAULT_BASE_PORT
    from uqs.paths import paths_for_root
    from uqs.stack import procs

    env = {"KDBBASEPORT": str(DEFAULT_BASE_PORT)}
    ports: dict[str, int] = {}
    with mock.patch.dict(os.environ):
        for name in STACK_ENV:
            os.environ.pop(name, None)
        rows = procs._composed_rows(paths_for_root(root))
    for row in rows:
        port = portexpr.resolve(row.get("port"), env)
        if port is not None:
            ports[row["procname"]] = port
    return ports


def labels(text: str) -> list[tuple[int, str, int]]:
    """(line number, procname, port) for each label in *text*."""
    out = []
    for n, line in enumerate(text.splitlines(), 1):
        if line.lstrip().startswith("#"):
            continue  # a d2 comment is prose, not a label
        # d2 labels write a line break as the two characters `\n`; without
        # this the `n` of `\nwdb1` glues onto the procname.
        for m in LABEL.finditer(line.replace("\\n", " ")):
            out.append((n, m["proc"], int(m["port"])))
    return out


def problems(diagrams: Path, ports: dict[str, int]) -> list[str]:
    sources = sorted(diagrams.glob("*.d2"))
    if not sources:
        return [f"no .d2 sources under {diagrams}"]
    found: list[str] = []
    seen = 0
    for source in sources:
        for line, proc, port in labels(source.read_text()):
            seen += 1
            where = f"{source.name}:{line}"
            if proc not in ports:
                found.append(f"{where}: `{proc} :{port}` names a process that does not exist")
            elif ports[proc] != port:
                found.append(f"{where}: `{proc} :{port}` but {proc} is on {ports[proc]}")
    if seen == 0:
        # Refuse to pass over nothing: a changed label format would otherwise
        # quietly turn this gate into one that checks no label.
        found.append("no `procname :port` label found in any diagram")
    return found


def run(root: Path) -> int:
    """Every label under `root`'s docs/diagrams against `root`'s stack; the
    exit status. The findings share one pointer to the authority."""
    found = problems(root / DIAGRAMS, authoritative_ports(root))
    if found:
        print("diagram-ports: diagram ports disagree with the stack:", file=sys.stderr)
        for line in found:
            print(f"  {line}", file=sys.stderr)
        print(
            "\nAuthority: scripts/processes/process_ports.csv and the vendored process.csv "
            "(see docs/reference/processes.md).",
            file=sys.stderr,
        )
        return 1
    print("diagram-ports: every diagram port label matches the stack")
    return 0
