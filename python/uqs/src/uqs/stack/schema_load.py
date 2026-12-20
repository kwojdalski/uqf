"""The q a process loads for the experimental live schema change.

The files are scripts/processes/uqs_replay_pad.q and uqs_live_schema.q. Each entry is a (before,
after) pair that VENDORED_LOAD_OVERLAY (stack/procs.py) puts around a vendored `load` column.

* rdb1, wdb1 - BEFORE their script: rdb.q subscribes and replays the day's log while it loads (as a
  restarted rdb does), so the pad and the announce must already be in place. The pad wraps the root
  `upd` (rdb) or `.wdb.upd` (wdb, whose script then builds its replay upd from it).
* sctp1 - after its script: it subscribes only once everything is loaded (`init`).
* stp1 - after: the plant function, and the declarations (plant_registry.q, plant_tables.q) it
  asks which tables keep row numbers last. The function exists only when
  UQF_EXPERIMENTAL_LIVE_SCHEMA=1 was set when the plant started.
* tpreplay1 - BEFORE: its replay starts as tickerlogreplay.q loads and reads `.replay.upd` once.
"""

import os
from collections.abc import Mapping

#: The switch (docs/reference/environment.md): the overlay below is composed into process.csv only
#: when it is `1` where the stack starts, so a stack without it loads exactly what it always did.
SWITCH = "UQF_EXPERIMENTAL_LIVE_SCHEMA"

PAD = ("${UQF_SCRIPTS}/processes/uqs_replay_pad.q",)
LIVE = PAD + ("${UQF_SCRIPTS}/processes/uqs_live_schema.q",)
DECLARATIONS = tuple(f"${{UQF_ROOT}}/src/etl/{f}" for f in ("plant_registry.q", "plant_tables.q"))

OVERLAY: dict[str, tuple[tuple[str, ...], tuple[str, ...]]] = {
    "stp1": ((), DECLARATIONS + LIVE),
    "sctp1": ((), LIVE),
    "rdb1": (LIVE, ()),
    "wdb1": (LIVE, ()),
    "tpreplay1": (PAD, ()),
}


def active(
    environ: Mapping[str, str] | None = None,
) -> dict[str, tuple[tuple[str, ...], tuple[str, ...]]]:
    """OVERLAY with the switch on in `environ` (default: the process's), else nothing."""
    env = os.environ if environ is None else environ
    return OVERLAY if env.get(SWITCH) == "1" else {}
