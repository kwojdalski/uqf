"""The q that puts TorQ's own HDB writes inside uqf's coordinator, as VENDORED_LOAD_OVERLAY
(stack/procs.py) loads it around a vendored script.

* COORDINATOR - src/etl/core/io_hdb_claims.q and what it needs, the log first: lock_wait
  reports a wait through it, and says nothing where it is not loaded.
* FENCE - uqs_hdb_fence.q, AFTER wdb.q, whose functions it wraps.
* SYM_CHECK - uqs_sym_check.q, BEFORE wdb.q and tickerlogreplay.q: both enumerate into the
  HDB while they load, so its sym file is judged first and the process does not start on one that
  lost entries. REPLAY is tpreplay1's, after what it needs to empty a day.
"""

from uqs.stack.hdb_migrate import LOCK_MODULES

COORDINATOR = (
    "${UQF_ROOT}/src/etl/core/log.q",
    *(f"${{UQF_ROOT}}/{m}" for m in LOCK_MODULES),
)
FENCE = ("${UQF_SCRIPTS}/processes/uqs_hdb_fence.q",)
#: Whether an HDB that holds no day is new or not mounted: hdb1, hdb2 and wdb1 do not start on one
#: that is not mounted.
HISTORY = (
    *COORDINATOR,
    "${UQF_ROOT}/src/etl/core/hdb_history.q",
    "${UQF_SCRIPTS}/processes/uqs_mounted.q",
)
SYM_CHECK = (*HISTORY, "${UQF_SCRIPTS}/processes/uqs_sym_check.q")
#: rdb1 and wdb1, after their script: a tickerplant that comes back on a later day begins it there.
DAY_PASSED = ("${UQF_SCRIPTS}/processes/uqs_day_passed.q",)
#: hdb1 and hdb2, after their database: the declared tables it does not hold yet, empty.
FIRST_DAY = (*HISTORY, "${UQF_SCRIPTS}/processes/uqs_first_day.q")
REPLAY = ("${UQF_SCRIPTS}/processes/uqs_replay_clean.q", *SYM_CHECK)
