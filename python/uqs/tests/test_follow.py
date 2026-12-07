"""Tests for stack/follow.py - what each `uqs logs --multitail` pane runs.

Driven on a thread against real files and a real symlink, re-pointed the way
TorQ's createalias does it (`ln -sf`), because that re-pointing is the whole
reason this exists.
"""

from __future__ import annotations

import io
import os
import threading
import time
from collections.abc import Callable, Mapping
from pathlib import Path

from uqs.stack.follow import follow, tail_lines


def _repoint(link: Path, target: str) -> None:
    """What `ln -sf target link` does: the name now means a different file."""
    tmp = link.with_suffix(".tmp")
    tmp.symlink_to(target)
    os.replace(tmp, link)


def _until(cond: Callable[[], bool], timeout: float = 5.0) -> None:
    deadline = time.monotonic() + timeout
    while not cond():
        assert time.monotonic() < deadline, "timed out"
        time.sleep(0.01)


class _Pane:
    """follow() running on a thread, with what it has written so far."""

    def __init__(self, path: Path, lines: int) -> None:
        self.out = io.StringIO()
        self._done = threading.Event()
        self._thread = threading.Thread(
            target=follow,
            args=(path, lines, self.out),
            kwargs={"stop": self._done.is_set, "poll": 0.01},
            daemon=True,
        )
        self._thread.start()

    def lines(self) -> list[str]:
        return self.out.getvalue().splitlines()

    def wait_for(self, line: str) -> None:
        _until(lambda: line in self.lines())

    def stop(self) -> None:
        self._done.set()
        self._thread.join(timeout=5)


def _append(path: Path, text: str) -> None:
    with path.open("a") as f:
        f.write(text)


def test_it_opens_on_the_last_lines_then_follows_appends(tmp_path):
    log = tmp_path / "out_p.log"
    log.write_text("".join(f"old-{i}\n" for i in range(5)))
    pane = _Pane(log, lines=2)
    pane.wait_for("old-4")
    _append(log, "new-1\n")
    pane.wait_for("new-1")
    pane.stop()
    assert pane.lines() == ["old-3", "old-4", "new-1"]


def test_a_repointed_alias_is_followed_into_the_new_file(tmp_path):
    """The bug: a pane stayed on the file the alias used to name."""
    (tmp_path / "out_p_1.log").write_text("run1-a\n")
    alias = tmp_path / "out_p.log"
    alias.symlink_to("out_p_1.log")
    pane = _Pane(alias, lines=10)
    pane.wait_for("run1-a")
    (tmp_path / "out_p_2.log").write_text("run2-a\n")
    _repoint(alias, "out_p_2.log")
    pane.wait_for("run2-a")
    _append(tmp_path / "out_p_2.log", "run2-b\n")
    pane.wait_for("run2-b")
    pane.stop()
    assert pane.lines() == ["run1-a", "run2-a", "run2-b"], "the new run is read from its start"


def test_what_the_old_file_got_before_the_switch_is_not_lost(tmp_path):
    old = tmp_path / "out_p_1.log"
    old.write_text("")
    alias = tmp_path / "out_p.log"
    alias.symlink_to("out_p_1.log")
    pane = _Pane(alias, lines=10)
    time.sleep(0.05)
    # Written and re-pointed within one poll: the last lines of the old run
    # and the switch arrive together.
    _append(old, "run1-last\n")
    (tmp_path / "out_p_2.log").write_text("run2-a\n")
    _repoint(alias, "out_p_2.log")
    pane.wait_for("run2-a")
    pane.stop()
    assert pane.lines() == ["run1-last", "run2-a"]


def test_a_file_that_does_not_exist_yet_is_waited_for(tmp_path):
    log = tmp_path / "out_p.log"
    pane = _Pane(log, lines=10)
    time.sleep(0.05)
    log.write_text("first\n")
    pane.wait_for("first")
    pane.stop()


def test_a_half_written_line_arrives_whole(tmp_path):
    log = tmp_path / "out_p.log"
    log.write_text("")
    pane = _Pane(log, lines=0)
    time.sleep(0.05)
    _append(log, "hal")
    time.sleep(0.1)
    assert pane.lines() == [], "nothing until the line is finished"
    _append(log, "f\n")
    pane.wait_for("half")
    pane.stop()
    assert pane.lines() == ["half"]


def _scripted(path: Path, lines: int, steps: Mapping[int, Callable[[], object]]) -> list[str]:
    """follow() on this thread: `steps[n]` runs on the n-th poll, and the 9th stops it.
    The writes it made, one entry per write, so a line written in two pieces shows."""
    writes: list[str] = []

    class _Out(io.StringIO):
        def write(self, text: str) -> int:
            writes.append(text)
            return len(text)

    polls = [0]

    def stop() -> bool:
        polls[0] += 1
        steps.get(polls[0], lambda: None)()
        return polls[0] > 8

    follow(path, lines, _Out(), stop=stop, poll=0.001)
    return [w for w in writes if w]


def test_a_half_written_last_line_at_open_arrives_in_one_piece(tmp_path):
    """STACK2-1 (#3175): the opening tail wrote `half-wr`, and `itten` after it."""
    log = tmp_path / "out_p.log"
    log.write_text("one\ntwo\nhalf-wr")
    assert _scripted(log, 5, {3: lambda: _append(log, "itten\nthree\n")}) == [
        "one\n",
        "two\n",
        "half-written\n",
        "three\n",
    ]


def test_truncation_does_not_join_a_half_line_to_the_new_content(tmp_path):
    """STACK2-20 (#3175): a process killed mid-line, then a restart that
    truncates its log, joined `mid-li` to the new run's first line."""
    log = tmp_path / "out_p.log"
    log.write_text("old 1\n")
    steps = {
        2: lambda: _append(log, "killed mid-li"),
        4: lambda: log.write_text("new run\n"),
    }
    assert "".join(_scripted(log, 0, steps)).splitlines() == ["killed mid-li", "new run"]


def test_tail_lines_reads_the_last_lines_back_from_the_end(tmp_path):
    """STACK-20 (#3175): the one bounded tail, across block boundaries."""
    log = tmp_path / "big.log"
    log.write_text("".join(f"line {i}\n" for i in range(1000)) + "half")
    assert tail_lines(log, 3, block=7) == ["line 998", "line 999", "half"]
    assert tail_lines(log, 0) == []
    assert tail_lines(log, 5000) == log.read_text().splitlines()
    log.write_text("")
    assert tail_lines(log, 3) == []


def test_when_it_is_stopped_it_writes_what_the_file_still_holds(tmp_path):
    # `uqs job backfill --follow` (#2677) stops as the run exits: its last lines - the RESULT -
    # are written after the follower's last poll, and must still be shown
    log = tmp_path / "run.log"
    log.write_text("first\n")
    out = io.StringIO()
    reads = {"n": 0}

    def stop() -> bool:
        reads["n"] += 1
        if reads["n"] == 3:
            _append(log, "last-1\nlast-2\n")
        return reads["n"] >= 3

    follow(log, 10**9, out, stop=stop, poll=0.01)
    assert out.getvalue().splitlines() == ["first", "last-1", "last-2"]


def test_a_file_that_is_already_finished_is_written_whole(tmp_path):
    # stopped before the first poll - a run that had exited by the time it was followed
    log = tmp_path / "run.log"
    log.write_text("a\nb\nRESULT {}")
    out = io.StringIO()
    follow(log, 10**9, out, stop=lambda: True)
    assert out.getvalue().splitlines() == ["a", "b", "RESULT {}"]


def test_starting_a_follower_reads_only_the_end_of_a_long_log(tmp_path, monkeypatch):
    """#3390: the start read every line of the file to reach its end, and from
    the first line held the whole log in memory until the first write."""
    from uqs.stack import follow as follower

    log = tmp_path / "out_p.log"
    log.write_text("".join(f"line-{i}\n" for i in range(200_000)) + "half")
    read: list[int] = []
    pread = os.pread
    monkeypatch.setattr(follower.os, "pread", lambda fd, n, at: read.append(n) or pread(fd, n, at))
    out = io.StringIO()
    follow(log, 2, out, stop=lambda: True)
    assert out.getvalue() == "line-199998\nline-199999\nhalf\n"
    assert sum(read) <= 1 << 16
    read.clear()
    follow(log, 10**9, io.StringIO(), stop=lambda: True)
    assert read == [], "from the first line, nothing is read back to find it"


def test_the_last_lines_are_found_across_block_boundaries(tmp_path):
    from uqs.stack.follow import _seek_last_lines

    log = tmp_path / "out_p.log"
    log.write_text("".join(f"l{i}\n" for i in range(50)) + "tail")
    for lines in (0, 1, 3, 49, 50, 51):
        with log.open() as handle:
            _seek_last_lines(handle, lines, block=7)
            got = handle.read().split("\n")
        assert got == [f"l{i}" for i in range(max(0, 50 - lines), 50)] + ["tail"]
