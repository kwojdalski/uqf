"""The q a process loads for the experimental live schema change.

The files are scripts/processes/uqs_replay_pad.q and uqs_live_schema.q. Each entry is a (before,
after) pair that VENDORED_LOAD_OVERLAY (stack/procs.py) puts around a vendored `load` column.

* rdb1, wdb1, sctp1 - after their script: the pad wraps the root `upd` their replay and live
  feed call, and the live file makes `.sub.subscribe` announce the process as one that takes a
  schema notice.
* stp1 - after: the plant function, and the declarations (plant_registry.q, plant_tables.q) it
  asks which tables keep row numbers last. The function exists only when
  UQF_EXPERIMENTAL_LIVE_SCHEMA=1 was set when the plant started.
* tpreplay1 - BEFORE: its replay starts as tickerlogreplay.q loads and reads `.replay.upd` once.
"""

PAD = ("${UQF_SCRIPTS}/processes/uqs_replay_pad.q",)
LIVE = PAD + ("${UQF_SCRIPTS}/processes/uqs_live_schema.q",)
DECLARATIONS = tuple(f"${{UQF_ROOT}}/src/etl/{f}" for f in ("plant_registry.q", "plant_tables.q"))

OVERLAY: dict[str, tuple[tuple[str, ...], tuple[str, ...]]] = {
    "stp1": ((), DECLARATIONS + LIVE),
    "sctp1": ((), LIVE),
    "rdb1": ((), LIVE),
    "tpreplay1": (PAD, ()),
}
