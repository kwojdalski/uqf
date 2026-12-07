"""Two runtimes side by side (#761), and a start refused by name when
another stack holds its ports (#762)."""

from __future__ import annotations

from pathlib import Path

import pytest

from uqs import paths as stack_paths
from uqs import runtimes
from uqs.paths import UqsError
from uqs.stack import alive, occupancy
from uqs.stack.env import build_env

REPO = Path(stack_paths.__file__).resolve().parents[4]
#: The torq runtime's declared base port: the fixtures' "this runtime".
TORQ = runtimes.RUNTIMES["torq"].base_port


def _ports(runtime: str, base_port: int | None = None) -> set[int]:
    paths = stack_paths.paths_for_root(REPO, runtime)
    return {
        int(row["port"])
        for row in alive._process_rows(paths, base_port)
        if str(row.get("port", "")).isdigit()
    }


# ------------------------------------------------------------------ #761


def test_each_runtime_defaults_to_its_own_base_port(tmp_path):
    for runtime in runtimes.RUNTIMES.values():
        env = build_env(stack_paths.paths_for_root(tmp_path, runtime.name))
        assert env["KDBBASEPORT"] == str(runtime.base_port)


def test_port_still_wins_over_the_runtime_default(tmp_path):
    env = build_env(stack_paths.paths_for_root(tmp_path, "torq"), base_port=7000)
    assert env["KDBBASEPORT"] == "7000"


def test_the_runtimes_default_port_spans_do_not_overlap():
    """What lets two runtimes run at once with no flags: every port each
    one's processes listen on, resolved from its own process.csv."""
    spans = {name: _ports(name) for name in runtimes.RUNTIMES}
    names = list(spans)
    for i, a in enumerate(names):
        assert spans[a], f"{a} resolved no ports"
        for b in names[i + 1 :]:
            assert not spans[a] & spans[b], f"{a} and {b} share {sorted(spans[a] & spans[b])}"


# ------------------------------------------------------------------ #762


def _procfile(data_dir: Path, rows: dict[str, str]) -> Path:
    data_dir.mkdir(parents=True, exist_ok=True)
    path = data_dir / "process.csv"
    lines = ["host,port,proctype,procname"]
    lines += [f"localhost,{port},t,{name}" for name, port in rows.items()]
    path.write_text("\n".join(lines) + "\n")
    return path


def _line(stackid: int, procname: str, procfile: Path) -> str:
    return f"q torq.q -stackid {stackid} -proctype t -procname {procname} -procfile {procfile}"


@pytest.fixture
def stack(monkeypatch, tmp_path):
    """This runtime (torq) wants ports TORQ (a1) and TORQ+2 (a2); `ps` is
    whatever the test puts in `lines`."""
    paths = stack_paths.paths_for_root(tmp_path, "torq")
    lines: list[tuple[int, str]] = []
    monkeypatch.setattr(alive, "_command_lines", lambda timeout=None: lines)

    def rows(_paths, base):
        return [
            {"procname": "a1", "port": str(base), "startwithall": "1"},
            {"procname": "a2", "port": str(base + 2), "startwithall": "1"},
        ]

    monkeypatch.setattr(alive, "_process_rows", rows)
    return paths, lines


def test_another_runtime_on_our_ports_is_refused_by_name(stack):
    paths, lines = stack
    uqf = _procfile(paths.repo_root / "output" / "uqs", {"rdb1": "{KDBBASEPORT}+2"})
    lines.append((4242, _line(TORQ, "rdb1", uqf)))
    with pytest.raises(UqsError) as exc:
        occupancy.refuse_if_taken(paths, None)
    message = str(exc.value)
    assert f"the uqf runtime's stack (base port {TORQ})" in message
    assert f"rdb1 :{TORQ + 2} (pid 4242)" in message
    assert f"`uqs stop --base-port {TORQ}`" in message


def test_a_stack_on_other_ports_is_no_conflict(stack):
    paths, lines = stack
    uqf = _procfile(paths.repo_root / "output" / "uqs", {"rdb1": "{KDBBASEPORT}+2"})
    uqf_base = runtimes.RUNTIMES["uqf"].base_port
    lines.append((4242, _line(uqf_base, "rdb1", uqf)))  # the uqf default
    occupancy.refuse_if_taken(paths, None)


def test_this_stack_s_own_processes_are_not_a_conflict(stack):
    paths, lines = stack
    ours = _procfile(paths.torqdata, {"a1": "{KDBBASEPORT}"})
    lines.append((1, _line(TORQ, "a1", ours)))
    occupancy.refuse_if_taken(paths, None)


def test_the_same_runtime_on_another_port_is_named_with_its_port(stack):
    """This runtime, started earlier with --base-port TORQ-2: its a2 holds TORQ+2."""
    paths, lines = stack
    ours = _procfile(paths.torqdata, {"a2": "{KDBBASEPORT}+4"})
    lines.append((7, _line(TORQ - 2, "a2", ours)))
    with pytest.raises(UqsError) as exc:
        occupancy.refuse_if_taken(paths, None)
    assert f"the torq runtime's stack (base port {TORQ - 2})" in str(exc.value)
    assert f"`uqs --runtime torq stop --base-port {TORQ - 2}`" in str(exc.value)


def test_only_the_processes_being_started_are_checked(stack):
    paths, lines = stack
    uqf = _procfile(paths.repo_root / "output" / "uqs", {"rdb1": "{KDBBASEPORT}+2"})
    lines.append((4242, _line(TORQ, "rdb1", uqf)))
    occupancy.refuse_if_taken(paths, None, "a1")  # a1 is TORQ, free
    with pytest.raises(UqsError):
        occupancy.refuse_if_taken(paths, None, "a2")


def test_a_stack_from_another_checkout_is_named_by_its_directory(stack, tmp_path):
    paths, lines = stack
    elsewhere = _procfile(tmp_path / "other" / "output" / "uqs", {"x1": str(TORQ + 2)})
    lines.append((9, _line(9999, "x1", elsewhere)))
    with pytest.raises(
        UqsError,
        match=r"data is in .*other/output/uqs.*its x1, pid 9, runs from .*other/output/uqs/process",
    ):
        occupancy.refuse_if_taken(paths, None)


def test_a_stack_under_a_data_root_names_no_checkout_it_cannot_know(monkeypatch, tmp_path):
    """STACKB-20: under UQS_DATA_ROOT the data directory's grandparent is the
    data root's parent, not a checkout, so it was named as one wrongly."""
    (tmp_path / "dataroot").mkdir()
    monkeypatch.setenv("UQS_DATA_ROOT", str(tmp_path / "dataroot"))
    paths = stack_paths.paths_for_root(tmp_path / "release", "uqf")
    holder = occupancy.Holder("x1", 77, TORQ, 9999, tmp_path / "dataroot" / "elsewhere")
    _what, how = occupancy.describe(paths, holder)
    assert f"({tmp_path})" not in how
    assert f"pid 77, runs from {holder.data_dir / 'process.csv'}" in how


def test_this_stack_reached_through_a_symlink_is_still_its_own(stack, tmp_path):
    """STACK3-11: the data directory spelled through a link was taken for
    another stack's, and the start refused against itself."""
    paths, lines = stack
    ours = _procfile(paths.torqdata, {"a1": "{KDBBASEPORT}"})
    link = tmp_path / "link"
    link.symlink_to(paths.torqdata)
    lines.append((1, _line(TORQ, "a1", link / ours.name)))
    assert occupancy.holders(paths, None) == []


@pytest.mark.parametrize("flag", ["", "2", "yes"])
def test_start_all_starts_only_a_startwithall_of_1(stack, monkeypatch, flag):
    """STACKB-12: torq.sh starts a row under `all` only when startwithall is
    exactly 1; an empty or other value was counted as started."""
    paths, _lines = stack
    rows = [{"procname": "a1", "port": "1", "startwithall": flag}]
    assert not occupancy._needed(rows[0], "all")
    assert occupancy._needed(rows[0], "a1")


def test_a_hanging_ps_leaves_the_start_advisory(monkeypatch, tmp_path):
    """STACKB-18: a `ps` past its timeout was a TimeoutExpired traceback that
    aborted the start the docstring calls advisory."""
    import subprocess

    def hang(cmd, **kw):
        raise subprocess.TimeoutExpired(cmd, kw["timeout"])

    monkeypatch.setattr(alive.subprocess, "run", hang)
    monkeypatch.setattr(alive, "_process_rows", lambda _p, _b: [])
    occupancy.refuse_if_taken(stack_paths.paths_for_root(tmp_path, "torq"), None)
    with pytest.raises(UqsError, match="listing processes did not finish within 10s"):
        alive._command_lines(10)


def test_a_failing_ps_does_not_block_a_start(monkeypatch, tmp_path):
    def broken(timeout=None):
        raise UqsError("ps failed (1)")

    monkeypatch.setattr(alive, "_command_lines", broken)
    monkeypatch.setattr(alive, "_process_rows", lambda _p, _b: [])
    occupancy.refuse_if_taken(stack_paths.paths_for_root(tmp_path, "torq"), None)


def test_another_runtime_under_uqs_data_root_is_named_by_its_runtime(monkeypatch, tmp_path):
    """#2396: a deployed release sets UQS_DATA_ROOT, so each runtime's data is
    <UQS_DATA_ROOT>/<data_dir>, not <checkout>/output/<data_dir>."""
    data_root = tmp_path / "dataroot"
    data_root.mkdir()
    monkeypatch.setenv("UQS_DATA_ROOT", str(data_root))
    root = tmp_path / "release"
    paths = stack_paths.paths_for_root(root, "uqf")
    other = stack_paths.paths_for_root(root, "torq")
    what, how = occupancy.describe(
        paths, occupancy.Holder("rdb1", 1234, TORQ + 1, TORQ, other.torqdata)
    )
    assert what == f"the torq runtime's stack (base port {TORQ})"
    assert "`uqs --runtime torq stop`" in how


def test_start_all_does_not_need_the_port_of_a_process_it_does_not_start(stack, monkeypatch):
    """#3172: `all` launches the startwithall=1 rows only, so whoever listens on
    an optional process's port is no reason to refuse it - but naming that
    process outright still is."""
    paths, lines = stack

    def rows(_paths, base):
        return [
            {"procname": "a1", "port": str(base), "startwithall": "1"},
            {"procname": "opt1", "port": str(base + 2), "startwithall": "0"},
        ]

    monkeypatch.setattr(alive, "_process_rows", rows)
    lines.append((4242, f"python -m http.server {TORQ + 2}"))
    monkeypatch.setattr(
        alive, "listeners", lambda ports, timeout=None: {p: [4242] for p in ports if p == TORQ + 2}
    )
    monkeypatch.setattr(alive, "instances", lambda *a, **k: {})
    occupancy.refuse_if_taken(paths, None, "all")
    occupancy.refuse_if_taken(paths, None)
    with pytest.raises(UqsError, match=rf"port {TORQ + 2} \(opt1\) is held by pid 4242"):
        occupancy.refuse_if_taken(paths, None, "opt1")


def test_a_port_this_stack_uses_only_on_another_host_is_no_conflict(stack, monkeypatch):
    """#3390: another stack listening locally on a port this stack assigns only
    to a remote row is not a port a start here binds."""
    paths, lines = stack

    def rows(_paths, base):
        return [{"procname": "a2", "port": str(base + 2), "startwithall": "1", "host": "far.test"}]

    monkeypatch.setattr(alive, "_process_rows", rows)
    uqf = _procfile(paths.repo_root / "output" / "uqs", {"rdb1": "{KDBBASEPORT}+2"})
    lines.append((4242, _line(TORQ, "rdb1", uqf)))
    assert occupancy.holders(paths, None) == []
