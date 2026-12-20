"""The sentences `uqs status` prints under its table say what happened (#3509)."""

from __future__ import annotations

import pytest

from uqs.cli.summary import summary_notes
from uqs.paths import paths_for_root, repo_root
from uqs.stack import heartbeat_failure, listing


def _rows(**responds: str) -> list[dict[str, str]]:
    return [{"Process": name, "Responds": cell} for name, cell in responds.items()]


def test_each_probe_outcome_is_said_as_what_it_was():
    """Y05: a refused login and a spent budget were both "did not answer within 0.5s"."""
    rows = _rows(stp1="rejected", rdb1="unprobed", hdb1="timeout", wdb1="reset")
    lines = summary_notes.silent_notes(rows, ["stp1", "rdb1", "hdb1", "wdb1"], 0.5)
    assert len(lines) == 4
    flat = "\n".join(lines)
    assert "did not answer within 0.5s:[/] hdb1" in flat
    assert "refused the status login (rejected):[/] stp1" in flat
    assert "were not probed: the --timeout budget was spent" in flat
    assert "reset the connection" in flat and "wdb1" in flat
    assert "did not answer within 0.5s:[/] stp1" not in flat


def test_a_silent_process_with_no_recorded_outcome_is_a_timeout():
    (line,) = summary_notes.silent_notes([{"Process": "rdb1"}], ["rdb1"], 2)
    assert "did not answer within 2s" in line


@pytest.mark.parametrize(
    ("message", "why"),
    [
        ("Connection reset by peer (os error 54)", "reset"),
        ("Connection refused (os error 61)", "refused"),
        ("operation timed out", "timeout"),
        ("access", "access"),
        ("something odd", "error"),
    ],
)
def test_a_failed_heartbeat_query_is_classified(message, why):
    assert heartbeat_failure.heartbeat_failure(RuntimeError(message)) == why
    assert heartbeat_failure.heartbeat_failure(TimeoutError()) == "timeout"


def test_heartbeat_states_says_why_it_failed(monkeypatch):
    monkeypatch.setattr(listing, "_monitor_port", lambda paths, base_port: 1)

    def refuse(expr, port, timeout=0):
        raise RuntimeError("Connection reset by peer")

    monkeypatch.setattr(listing, "query", refuse)
    failure: list[str] = []
    assert listing.heartbeat_states(paths_for_root(repo_root()), failure=failure) is None
    assert failure == ["reset"]


def test_unheard_processes_are_explained_each_by_its_own_reason(monkeypatch):
    """O02: the licence was named for processes monitor1 is not configured to watch and
    for ones it had not yet retried."""
    gaps = {"stp1": "unwatched", "rdb1": "dropped"}
    monkeypatch.setattr(summary_notes.monitor_gaps, "monitor_watch_gaps", lambda p, s: gaps)
    monkeypatch.setattr(summary_notes.deployment, "members", lambda p: None)
    text = "\n".join(
        summary_notes.unheard_notes(paths_for_root(repo_root()), ["stp1", "rdb1", "metrics1"])
    )
    assert "stp1: not a proctype monitor1 is configured to watch" in text
    assert "rdb1: monitor1 gave their proctype up under its connection budget" in text
    assert "metrics1: monitor1 watches their proctype but holds no handle" in text
    assert text.count("licence") == 1, "the licence is named for the dropped group alone"


def test_monitor_watch_gaps_name_the_proctypes_it_never_watches():
    """stp1 and monitor1 are not in monitor1's `.servers.CONNECTIONS`; rdb1 is."""
    from uqs.stack import monitor_gaps

    gaps = monitor_gaps.monitor_watch_gaps(paths_for_root(repo_root()))
    assert gaps.get("stp1") == "unwatched" and gaps.get("monitor1") == "unwatched"
    assert "rdb1" not in gaps


def test_w22_an_unreadable_connection_cap_is_said_in_the_note_not_raised(monkeypatch):
    from uqs.model import profiles

    monkeypatch.setenv(profiles.LICENCE_CONNECTIONS_ENV, "many")
    note = summary_notes.heartbeat_note(paths_for_root(repo_root()), True, "reset", None)
    assert "cap is unreadable" in note and "not a whole number" in note


def test_a_renamed_monitor_is_still_the_monitor_a_stack_starts(monkeypatch):
    """By proctype: renamed through an override, monitor1 read as not started at all."""
    from typing import cast

    from uqs.paths import UqsPaths
    from uqs.stack import deployment
    from uqs.stack import procs as stack_procs

    paths = cast("UqsPaths", None)  # every reader of paths is stubbed
    rows = [{"procname": "mon1", "proctype": "monitor", "startwithall": "1"}]
    monkeypatch.setattr(stack_procs, "effective_process_rows", lambda paths: rows)
    monkeypatch.setattr(deployment, "members", lambda paths: None)
    assert summary_notes.monitor_started(paths)
    monkeypatch.setattr(deployment, "members", lambda paths: {"mon1", "rdb1"})
    assert summary_notes.monitor_started(paths)
