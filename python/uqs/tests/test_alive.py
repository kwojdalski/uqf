"""Tests for stack/alive.py - the up/down check that replaced `torq.sh summary`.

`ps` and `lsof` are faked, and so is the process list, so nothing here
depends on what is running on the machine.
"""

from __future__ import annotations

import dataclasses
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

import pytest

from uqs import paths as stack_paths
from uqs.paths import UqsError
from uqs.stack import alive, listing, runtime

ROWS = [
    {"host": "localhost", "proctype": "rdb", "procname": "rdb1"},
    {"host": "localhost", "proctype": "hdb", "procname": "hdb1"},
    {"host": "localhost", "proctype": "rdb", "procname": "rdb10"},
    {"host": "elsewhere.example", "proctype": "rdb", "procname": "remote1"},
]

PS = """\
  101  1-02:00:00 q torq.q -stackid 6050 -proctype rdb -procname rdb1 -U x
  102    01:00:00 q torq.q -stackid 6100 -proctype hdb -procname hdb1 -U x
  103       20:00 grep -stackid 6050 -proctype rdb -procname rdb1
  104       10:00 q torq.q -stackid 6050 -proctype rdb -procname rdb1 -U x
  105       09:00 q torq.q -stackid 6050 -proctype rdb -procname rdb10 -U x
"""

LSOF = "p104\nf5\nn*:6052\np105\nf6\nn127.0.0.1:6062\nf7\nn[::1]:6062\n"


@pytest.fixture
def fake_os(monkeypatch: pytest.MonkeyPatch) -> dict[str, Any]:
    seen: dict[str, Any] = {"calls": []}

    def run(cmd, **kw):
        seen["calls"].append(cmd)
        out = PS if cmd[0] == "ps" else LSOF
        return subprocess.CompletedProcess(cmd, 0, out, "")

    monkeypatch.setattr(alive.subprocess, "run", run)
    monkeypatch.setattr(alive, "_process_rows", lambda paths, base_port: ROWS)
    monkeypatch.setattr(alive, "_hostname_text", lambda flag: "")
    return seen


def _rows(table: str) -> dict[str, list[str]]:
    return {
        cells[1]: cells[2:]
        for cells in ([c.strip() for c in line.split("|")] for line in table.splitlines()[1:])
    }


def test_it_matches_what_torq_sh_findproc_matches(fake_os: dict[str, Any]) -> None:
    rows = _rows(alive.status_table(stack_paths.default_paths(), base_port=6050))
    # The newest of several matching pids, as torq.sh reports it.
    assert rows["rdb1"] == ["up", "104", "6052"]
    # Another stack's hdb1 (base port 6100) is not this stack's.
    assert rows["hdb1"] == ["down", ""]
    # rdb1's pattern ends in a space, so it does not match rdb10.
    assert rows["rdb10"] == ["up", "105", "6062"]
    # torq.sh prints no row for a process on another host.
    assert "remote1" not in rows


def test_it_is_two_subprocesses_however_many_processes(fake_os: dict[str, Any]) -> None:
    alive.status_table(stack_paths.default_paths(), base_port=6050)
    assert [c[0] for c in fake_os["calls"]] == ["ps", "lsof"]
    assert "104,105" in fake_os["calls"][1], "lsof is asked about the matched pids only"


def test_the_table_is_what_summary_rows_reads(fake_os: dict[str, Any]) -> None:
    table = alive.status_table(stack_paths.default_paths(), base_port=6050)
    parsed = listing.summary_rows(table, {"hdb1": "6053"}, None)
    by_name = {row["Process"]: row for row in parsed}
    assert by_name["rdb1"]["PortSource"] == "reported"
    assert (by_name["hdb1"]["Port"], by_name["hdb1"]["PortSource"]) == ("6053", "configured")


def test_running_is_the_up_procnames(fake_os: dict[str, Any]) -> None:
    assert alive.running(stack_paths.default_paths(), base_port=6050) == {"rdb1", "rdb10"}


def test_summary_no_longer_runs_torq_sh(fake_os: dict[str, Any], monkeypatch) -> None:
    def refuse(*_a, **_kw):
        raise AssertionError("summary must not bootstrap or shell out to torq.sh")

    monkeypatch.setattr(runtime, "run_torq_sh", refuse)
    result = runtime.summary(stack_paths.default_paths(), base_port=6050)
    assert result.returncode == 0
    assert result.stdout.startswith(alive.HEADER)


def test_a_missing_lsof_falls_back_to_configured_ports(monkeypatch) -> None:
    def run(cmd, **kw):
        if cmd[0] == "lsof":
            raise FileNotFoundError("lsof")
        return subprocess.CompletedProcess(cmd, 0, PS, "")

    monkeypatch.setattr(alive.subprocess, "run", run)
    monkeypatch.setattr(alive, "_process_rows", lambda paths, base_port: ROWS)
    rows = _rows(alive.status_table(stack_paths.default_paths(), base_port=6050))
    assert rows["rdb1"] == ["up", "104", ""]


def test_a_ps_that_hangs_is_a_refusal(monkeypatch) -> None:
    def run(cmd, **kw):
        raise subprocess.TimeoutExpired(cmd, kw["timeout"])

    monkeypatch.setattr(alive.subprocess, "run", run)
    with pytest.raises(UqsError, match="within 2s"):
        alive.status_table(stack_paths.default_paths(), timeout=2)


def test_ps_and_lsof_share_one_budget(monkeypatch) -> None:
    """lsof was handed the whole timeout again after ps had spent it."""
    given: dict[str, float] = {}

    def run(cmd, **kw):
        given[cmd[0]] = kw["timeout"]
        if cmd[0] == "ps":
            time.sleep(0.5)
            return subprocess.CompletedProcess(cmd, 0, PS, "")
        return subprocess.CompletedProcess(cmd, 0, "", "")

    monkeypatch.setattr(alive.subprocess, "run", run)
    monkeypatch.setattr(alive, "_process_rows", lambda paths, base_port: ROWS)
    alive.status_table(stack_paths.default_paths(), base_port=6050, timeout=2)
    assert given["ps"] == 2 and given["lsof"] <= 1.6


def test_a_process_on_one_of_this_machines_addresses_is_local(monkeypatch) -> None:
    """torq.sh starts a row whose host is any `hostname -I` address or
    `hostname -A` name; a check that left it out could neither see nor stop
    what torq.sh started (#2579)."""
    answers = {"-i": "10.0.0.5\n", "-I": "10.0.0.5 192.168.1.7 \n", "-A": "box.lan \n"}

    def run(cmd, **kw):
        if cmd[0] == "hostname":
            return subprocess.CompletedProcess(cmd, 0, answers[cmd[1]], "")
        return subprocess.CompletedProcess(cmd, 0, PS, "")

    monkeypatch.setattr(alive.subprocess, "run", run)
    rows = [
        {"host": "192.168.1.7", "proctype": "rdb", "procname": "rdb1"},
        {"host": "box.lan", "proctype": "rdb", "procname": "rdb10"},
        {"host": "192.168.1.70", "proctype": "hdb", "procname": "hdb1"},
    ]
    monkeypatch.setattr(alive, "_process_rows", lambda paths, base_port: rows)
    found = alive.instances(stack_paths.default_paths(), base_port=6050)
    assert set(found) == {"rdb1", "rdb10"}


def test_a_hostname_without_the_flags_adds_nothing(monkeypatch) -> None:
    """BSD hostname (macOS) refuses -I and -A: that is not a failure."""

    def run(cmd, **kw):
        if cmd[0] == "hostname":
            return subprocess.CompletedProcess(cmd, 1, "", "hostname: illegal option")
        raise FileNotFoundError(cmd[0])

    monkeypatch.setattr(alive.subprocess, "run", run)
    assert alive._local_hosts() >= {"localhost", "127.0.0.1", "::1"}
    assert "" not in alive._local_hosts()


def test_newest_is_by_start_time_not_pid(monkeypatch) -> None:
    """STACK-17 (#3174): after the pid counter wraps, the newer process has the
    lower pid; the newest is the one that started last."""
    wrapped = (
        "  312       00:10 q torq.q -stackid 6050 -proctype rdb -procname rdb1 -U x\n"
        "99812  3-00:00:00 q torq.q -stackid 6050 -proctype rdb -procname rdb1 -U x\n"
    )
    monkeypatch.setattr(
        alive.subprocess,
        "run",
        lambda cmd, **kw: subprocess.CompletedProcess(
            cmd, 0, wrapped if cmd[0] == "ps" else "", ""
        ),
    )
    monkeypatch.setattr(alive, "_process_rows", lambda paths, base_port: ROWS[:1])
    monkeypatch.setattr(alive, "_hostname_text", lambda flag: "")
    assert alive.instances(stack_paths.default_paths(), 6050) == {"rdb1": [99812, 312]}
    assert "| rdb1 | up | 312 |" in alive.status_table(stack_paths.default_paths(), 6050)


def test_etime_is_read_in_every_ps_form() -> None:
    assert alive._elapsed("05:07") == 307
    assert alive._elapsed("01:00:00") == 3600
    assert alive._elapsed("2-00:00:01") == 172801
    assert alive._elapsed("q") == -1


@pytest.mark.parametrize(
    ("host", "local"),
    [("localhost", True), ("", True), ("127.0.0.1", False), ("::1", False),
     ("box.local", False), ("10.0.0.5", True), ("192.168.1.7", True), ("box.lan", True),
     ("192.168.1.70", False), ("elsewhere.example", False)],
)  # fmt: skip
def test_a_host_is_local_exactly_when_torq_sh_starts_it_here(host, local) -> None:
    """STACK4-6 (#3346): uqs's own rule took 127.0.0.1, ::1 and a macOS hostname
    for local - torq.sh starts none of them - and skipped an empty host, which
    torq.sh starts here (an empty pattern matches). Its test, exactly."""
    here = ("10.0.0.5", "10.0.0.5 192.168.1.7 ", "box.lan ")
    assert alive.starts_here(host, here) is local
    assert alive.starts_here("", ("", "", "")) and not alive.starts_here("box.local", ("", "", ""))


def test_a_process_with_an_empty_host_is_seen_and_stoppable(fake_os, monkeypatch) -> None:
    """STACK4-6 (#3346): `config set rdb1 host=` is accepted and torq.sh starts it
    here, so status and stop must see it."""
    rows = [{"host": "", "proctype": "rdb", "procname": "rdb1"}]
    monkeypatch.setattr(alive, "_process_rows", lambda paths, base_port: rows)
    assert 104 in alive.instances(stack_paths.default_paths(), base_port=6050)["rdb1"]


def _runs(argv: list[str]) -> subprocess.Popen[bytes]:
    return subprocess.Popen([sys.executable, "-c", "import time; time.sleep(120)", *argv])


@pytest.mark.parametrize("lang", ["C", "en_US.ISO8859-1", "en_US.UTF-8"])
@pytest.mark.parametrize("folder", ["José", "東京　本店"])
def test_a_stack_under_a_non_ascii_path_is_found_whatever_the_callers_locale(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, lang: str, folder: str
) -> None:
    """`ps` escapes a non-ASCII byte in the C locale (macOS: `JosM-CM-)`), so a cron or
    LaunchAgent caller's `uqs stop` said nothing ran and its `uqs clean` deleted the data."""
    paths = dataclasses.replace(stack_paths.default_paths(), torqdata=tmp_path / folder)
    paths.generated_procs.parent.mkdir(parents=True, exist_ok=True)
    monkeypatch.setenv("LC_ALL", lang)
    argv = ["-stackid", "26100", "-proctype", "rdb", "-procname", "rdb1"]
    up = _runs([*argv, "-procfile", str(paths.generated_procs)])
    try:
        until = time.monotonic() + 10
        while not (found := alive.from_process_file(paths, 10)) and time.monotonic() < until:
            time.sleep(0.05)
        assert found == {"rdb1": [up.pid]}
        assert alive.process_file_stacks(paths, 10) == {26100}
    finally:
        up.kill()
        up.wait()
