"""An attached run's logs are pruned to the newest few per worker (GROWTH3-5)."""

from __future__ import annotations

import pytest

from uqs.attach import run_log_retention
from uqs.paths import UqsError


def _logs(tmp_path, worker, n):
    for i in range(n):
        (tmp_path / f"{worker}-20261201T0000{i:02d}000000.log").write_text("x\n")


def test_prune_keeps_the_newest_and_leaves_room_for_the_next(tmp_path, monkeypatch):
    monkeypatch.setenv(run_log_retention.MAX_KEPT_ENV, "3")
    _logs(tmp_path, "w", 5)
    gone = run_log_retention.prune(tmp_path, "w")
    left = sorted(p.name for p in tmp_path.glob("*.log"))
    assert left == ["w-20261201T000003000000.log", "w-20261201T000004000000.log"]
    assert len(gone) == 3


def test_prune_never_touches_another_worker_whose_name_starts_the_same(tmp_path, monkeypatch):
    monkeypatch.setenv(run_log_retention.MAX_KEPT_ENV, "1")
    _logs(tmp_path, "w", 2)
    _logs(tmp_path, "w-fx", 2)
    run_log_retention.prune(tmp_path, "w")
    assert sorted(p.name for p in tmp_path.glob("*.log")) == [
        "w-fx-20261201T000000000000.log",
        "w-fx-20261201T000001000000.log",
    ]


def test_the_default_keeps_one_hundred(tmp_path, monkeypatch):
    monkeypatch.delenv(run_log_retention.MAX_KEPT_ENV, raising=False)
    assert run_log_retention.max_kept() == 100
    _logs(tmp_path, "w", 3)
    assert run_log_retention.prune(tmp_path, "w") == []


@pytest.mark.parametrize("raw", ["0", "-2", "many"])
def test_a_max_kept_that_is_not_a_positive_count_is_refused_by_name(raw, monkeypatch):
    monkeypatch.setenv(run_log_retention.MAX_KEPT_ENV, raw)
    with pytest.raises(UqsError, match="UQS_ATTACHED_LOGS_MAX_KEPT is .* 1 or more"):
        run_log_retention.max_kept()


def test_every_attached_log_writer_prunes_before_it_opens_a_log():
    """The three writers of `<worker>-<stamp>.log`: each prunes first."""
    from inspect import getsource

    from uqs.attach import backfill_receiver, backfill_remote, backfill_run

    for module in (backfill_run, backfill_remote, backfill_receiver):
        source = getsource(module)
        assert source.index("run_log_retention.prune(") < source.index(".strftime(LOG_STAMP)")


def test_the_import_prunes_its_own_logs_not_the_receivers():
    """V5: an import log is `<name>-import-<stamp>.log`, its worker `<name>-import`."""
    from inspect import getsource

    from uqs.attach import backfill_receiver

    assert 'run_log_retention.prune(logs, f"{name}-import")' in getsource(backfill_receiver)
    from pathlib import Path

    log = Path("x.receiver-import-20261217T000000.log")
    assert run_log_retention.worker_of(log) == "x.receiver-import"
