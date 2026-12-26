"""Days whose end wdb1 did not see (stack/left_over.py): which they are, and what is left of one
once `uqs data replay` has written it."""

from __future__ import annotations

import dataclasses
import gzip
import json
import os
import subprocess
from pathlib import Path

import pytest

from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, paths_for_root
from uqs.stack import left_over

UQF_ROOT = Path(__file__).resolve().parents[3]
OLD, MON, TUE, WED = "2015.01.08", "2026.11.09", "2026.11.10", "2026.11.11"


@pytest.fixture
def paths(tmp_path):
    (tmp_path / "hdb").mkdir()
    return dataclasses.replace(paths_for_root(UQF_ROOT), torqdata=tmp_path)


def _hold(paths, *days):
    for day in days:
        (paths.torqdata / "wdbhdb" / day / "trade").mkdir(parents=True)


def _log(paths, day, size=100, name="stp1_trade_20261110120000", packed=False):
    at = paths.torqdata / "tplogs" / f"stp1_{day}"
    at.mkdir(parents=True, exist_ok=True)
    (at / "stpmeta").write_bytes(bytes(900))
    body = bytes(size)
    (at / (name + ".gz" * packed)).write_bytes(gzip.compress(body) if packed else body)


def _days(paths, up=("stp1", "wdb1")):
    return [d.day for d in left_over.days(paths, set(up))]


def test_a_day_beside_a_later_one_is_left_over_and_the_live_one_is_not(paths):
    assert _days(paths) == []
    (paths.hdb_dir / MON).mkdir()
    _hold(paths, TUE)
    _log(paths, TUE)
    _log(paths, WED)
    assert _days(paths) == [], "its end of day may be running"
    assert _days(paths, ["stp1"]) == [TUE], "no WDB is there to run it"
    _hold(paths, WED)
    assert _days(paths) == [TUE]
    text = left_over.message(paths, left_over.Day(TUE, True), 7000)
    assert "never reached the HDB" in text
    assert "`uqs data replay --date 2026-11-10 --apply --base-port 7000`" in text


def test_a_day_is_named_still_once_a_sort_process_has_moved_a_later_one(paths):
    """sort1 moves a day and the WDB opens no next one: its directory is empty until it saves."""
    _hold(paths)
    _log(paths, TUE)
    (paths.hdb_dir / MON).mkdir()
    assert _days(paths) == []
    (paths.hdb_dir / WED).mkdir()
    assert _days(paths) == [], "a later partition does not end the day the plant is on"
    _log(paths, WED)
    assert _days(paths) == [TUE], "from its log alone"
    _hold(paths, TUE)
    assert _days(paths) == [TUE]


def test_a_stopped_stack_s_last_day_is_named_once_the_date_is_past(paths, monkeypatch):
    """`uqs data check` from cron, before anyone has started the stack: it named nothing."""
    _hold(paths, TUE)
    (paths.hdb_dir / MON).mkdir()
    _log(paths, TUE)
    monkeypatch.setattr(left_over, "_utc_day", lambda: TUE)
    assert _days(paths, []) == [], "it may be started again today"
    monkeypatch.setattr(left_over, "_utc_day", lambda: WED)
    assert _days(paths, []) == [TUE]
    assert _days(paths) == [], "the plant is on it still, whatever the date"


def _unmounted_by_q(paths, tmp_path):
    q = q_interpreter(os.environ)
    if q is None:
        pytest.skip("no q interpreter - set $QCMD, or put q on PATH")
    script = tmp_path / "ask.q"
    script.write_text(
        "\\l src/etl/core/hdb_history.q\n"
        "-1 .qetl.io.unmounted . hsym `$.z.x; exit 0\n"
    )  # fmt: skip
    dirs = [str(paths.torqdata / d) for d in ("hdb", "tplogs", "wdbhdb")]
    done = subprocess.run([str(q), str(script), *dirs], cwd=UQF_ROOT, stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, check=False, timeout=60)  # fmt: skip
    assert done.returncode == 0, done.stdout + done.stderr
    return done.stdout.strip().splitlines()[-1] if done.stdout.strip() else ""


def test_an_unmounted_hdb_is_told_from_a_new_one_as_q_tells_it(paths, tmp_path):
    """Its days were named, with a replay that would write each into the mount point."""

    def both():
        said = left_over.unmounted(paths) or ""
        assert _unmounted_by_q(paths, tmp_path) == said
        return said

    assert both() == "", "a new one"
    _hold(paths, TUE)
    _log(paths, TUE)
    assert both() == "", "stopped on its first evening"
    _log(paths, MON, packed=True)
    assert "logged 2026.11.09, which wdb1 has saved" in both()
    assert _days(paths, []) == []
    (paths.torqdata / "hdb.new").touch()
    assert both() == "", "the operator says it is new"
    (paths.torqdata / "hdb.new").unlink()
    (paths.hdb_dir / OLD).mkdir()
    assert both() == "", "a day is there"
    (paths.hdb_dir / OLD).rmdir()
    (paths.torqdata / "tplogs" / f"stp1_{MON}" / "stp1_trade_20261110120000.gz").unlink()
    (paths.torqdata / "hdb.size").write_text("4096\n")
    assert "on record with 4096 bytes" in both()
    (paths.hdb_dir / "sym").touch()
    assert both() == ""


def test_an_end_of_day_that_holds_the_hdb_is_waited_for(paths):
    """The sort process moves the day while the WDB already saves into the next."""
    _hold(paths, TUE, WED)
    lock = paths.torqdata / "hdb.write.lock"
    lock.mkdir()
    (lock / "owner").write_text(json.dumps({"pid": os.getpid()}))
    assert _days(paths) == []
    (lock / "owner").write_text(json.dumps({"pid": 999999999}))
    assert _days(paths) == [TUE], "a killed WDB's lock hides nothing"


@pytest.mark.parametrize("packed", [False, True])
def test_a_day_only_the_log_has_is_named_when_it_has_rows(paths, packed):
    """The WDB was down for the whole of it."""
    _hold(paths, WED)
    (paths.hdb_dir / MON).mkdir()
    _log(paths, OLD, packed=packed)  # before the HDB's oldest: cleaned away
    _log(paths, TUE, size=8, packed=packed)
    _log(paths, TUE, name="stp1_heartbeat_20261110120000", packed=packed)
    assert _days(paths) == [], "an idle day"
    _log(paths, TUE, name="stp1_trade_20261110130000", packed=packed)
    _log(paths, WED)
    assert _days(paths) == [TUE]
    (paths.hdb_dir / TUE).mkdir()
    assert _days(paths) == [], "saved"


def test_a_day_whose_log_is_gone_is_said_to_be_kept(paths):
    _hold(paths, TUE, WED)
    (day,) = left_over.days(paths, {"wdb1"})
    text = left_over.message(paths, day)
    assert "log of it is gone" in text and "data replay" not in text
    assert str(paths.torqdata / "wdbhdb" / TUE) in text


#: Two days of one table: (rows in the HDB; rows the WDB saved; of the last column, how many).
_WRITE = """
root:first .z.x; day:`$.z.x 1; n:"J"$2_.z.x;
at:{[d] ` sv (hsym `$root,"/",d),day,`trade};
save_day:{[d;n] (` sv at[d],`) set .Q.en[hsym `$root,"/hdb"] ([] sym:n#`a; px:til n)};
save_day'[("hdb";"wdbhdb");n 0 1];
(` sv at["wdbhdb"],`px) set til n 2;
exit 0
"""


@pytest.mark.parametrize(
    ("stored", "saved", "last_column", "kept"),
    # the second: a save killed between two columns, of which the shortest counts
    [(3, 2, 2, False), (3, 5, 2, False), (3, 4, 4, True)],
)
def test_the_wdb_s_copy_goes_unless_it_has_rows_the_log_had_not(
    paths, stored, saved, last_column, kept
):
    q = q_interpreter(os.environ)
    if q is None:
        pytest.skip("no q interpreter - set $QCMD, or put q on PATH")
    root = paths.torqdata
    (root / "write.q").write_text(_WRITE)
    counts = [str(n) for n in (stored, saved, last_column)]
    done = subprocess.run(
        [str(q), str(root / "write.q"), str(root), TUE, *counts],
        stdin=subprocess.DEVNULL, capture_output=True, text=True, check=False, timeout=60,
    )  # fmt: skip
    assert done.returncode == 0, done.stdout + done.stderr
    if kept:
        with pytest.raises(UqsError, match="more rows than the log holds of: trade"):
            left_over.set_aside(paths, TUE, paths.hdb_dir)
    else:
        left_over.set_aside(paths, TUE, paths.hdb_dir)
    assert not (root / "wdbhdb" / TUE).exists(), "it keeps every backfill out of the day"
    assert (root / "wdbhdb.kept" / TUE / "trade" / "px").exists() == kept
