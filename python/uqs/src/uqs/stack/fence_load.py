"""The q that puts TorQ's own HDB writes inside uqf's coordinator, as VENDORED_LOAD_OVERLAY
(stack/procs.py) loads it around a vendored script.

* COORDINATOR_LOAD - src/etl/core/io_hdb_claims.q and what it needs, the log first: lock_wait
  reports a wait through it, and says nothing where it is not loaded.
* FENCE_LOAD - uqs_hdb_fence.q, AFTER wdb.q, whose functions it wraps.
* SYM_CHECK_LOAD - uqs_sym_check.q, BEFORE wdb.q and tickerlogreplay.q: both enumerate into the
  HDB while they load, so its sym file is judged first and the process does not start on one that
  lost entries. REPLAY_LOAD is tpreplay1's, after what it needs to empty a day.
"""

from uqs.stack.hdb_migrate import LOCK_MODULES

COORDINATOR_LOAD = (
    "${UQF_ROOT}/src/etl/core/log.q",
    *(f"${{UQF_ROOT}}/{m}" for m in LOCK_MODULES),
)
FENCE_LOAD = ("${UQF_SCRIPTS}/processes/uqs_hdb_fence.q",)
SYM_CHECK_LOAD = (*COORDINATOR_LOAD, "${UQF_SCRIPTS}/processes/uqs_sym_check.q")
REPLAY_LOAD = ("${UQF_SCRIPTS}/processes/uqs_replay_clean.q", *SYM_CHECK_LOAD)
