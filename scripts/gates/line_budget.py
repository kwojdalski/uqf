"""The line-budget rule the three module-size gates share (#3307).

A line budget is an ALARM, not a wall. Each gate sets a default - 400 lines for
a uqs module (python/uqs/tests/test_module_split.py) and for a frontend area
module (python/uqf_frontend/tests/test_module_size.py), 800 for a q module
under src/ (scripts/gates/policy/q_module_size.py) - because past it a file
stops being readable in one sitting, and that is usually a sign it holds more
than one responsibility. Usually, not always: a file that is one responsibility
is better whole than cut at an arbitrary line to make room, so a file MAY pass
the default when its gate's one EXEMPT table records it, with a cap, the reason
it is one responsibility, and the issue or PR that argued it.

What fails, each on its own:

* a file over the default with no entry - unrecorded growth;
* a file over its recorded cap - an exempt file may not grow silently: split
  it, or raise the cap in a reviewed change whose reason says why;
* a cap more than SLACK lines above the file's size - stale headroom, so the
  cap ratchets down as the file shrinks and cannot be banked for later;
* an entry with no reason, or no `#NNN` issue/PR reference;
* an entry for a file within the default, or for a file that does not exist -
  remove it, or it would silently exempt whatever later takes that name.

The default itself is never raised to fit one file: that would exempt every file.
"""

from __future__ import annotations

import re
from collections.abc import Mapping
from typing import NamedTuple

#: How far a cap may sit above its file's size: room for a small fix without a
#: table edit, too little to bank for a feature. Past it, lower the cap.
SLACK = 10

_REF = re.compile(r"#\d+")


class Exemption(NamedTuple):
    """One file allowed past its gate's default."""

    #: The most lines the file may have: at most SLACK above its size today.
    cap: int
    #: Why the file is one responsibility that splitting would cut in two.
    reason: str
    #: The issue or PR that recorded it, as `#NNN`.
    ref: str


def problems(
    sizes: Mapping[str, int],
    default: int,
    exempt: Mapping[str, Exemption],
    table: str,
    slack: int = SLACK,
) -> list[str]:
    """Every breach of the budget, one message each, sorted by file.

    `sizes` maps every file in the gate's scope to its line count, `default`
    is the gate's budget, `exempt` its table and `table` the table's name as a
    contributor finds it (named in each message).

    >>> problems({"a": 5, "b": 12}, 10, {"b": Exemption(12, "one thing", "#1")}, "EXEMPT")
    []
    >>> problems({"a": 11}, 10, {}, "EXEMPT")[0].startswith("a: 11 lines is over the default")
    True
    """
    out: list[str] = []
    for name, n in sorted(sizes.items()):
        entry = exempt.get(name)
        if entry is None:
            if n > default:
                out.append(
                    f"{name}: {n} lines is over the default budget of {default} - split it "
                    f"along its responsibilities, or record it in {table} with a cap, the "
                    "reason it is one responsibility, and the issue or PR"
                )
            continue
        if not entry.reason.strip():
            out.append(f"{name}: its {table} entry gives no reason - say why it is one piece")
        if not _REF.fullmatch(entry.ref.strip()):
            out.append(f"{name}: its {table} entry names no issue or PR (#NNN): {entry.ref!r}")
        if n <= default:
            out.append(
                f"{name}: {n} lines is within the default budget of {default} - "
                f"remove its {table} entry"
            )
        elif n > entry.cap:
            out.append(
                f"{name}: {n} lines is over its recorded cap of {entry.cap} - split it; a "
                f"higher cap is a reviewed edit to {table} whose reason says why, never "
                "a way to make room"
            )
        elif n < entry.cap - slack:
            out.append(
                f"{name}: {n} lines is {entry.cap - n} under its cap of {entry.cap} "
                f"(more than {slack} of headroom) - lower the cap to {n}"
            )
    for name in sorted(set(exempt) - set(sizes)):
        out.append(f"{table} lists {name}, which does not exist - remove it")
    return out
