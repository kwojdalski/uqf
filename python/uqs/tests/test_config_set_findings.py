"""`config set` / `unset` findings of the 2026-12-18 hunt: a multi-pair set is
judged as a whole, unset runs set's clash checks, required fields are not empty."""

from __future__ import annotations

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.common import shared
from uqs.paths import UqsError, UqsPaths
from uqs.stack import overrides as override_files
from uqs.stack import procs as stack_procs

runner = CliRunner()

BASE = [
    {"procname": "rdb1", "host": "localhost", "port": "6052"},
    {"procname": "hdb1", "host": "localhost", "port": "6053"},
]


@pytest.fixture
def stack(monkeypatch, tmp_path):
    """Two processes whose rows are BASE with tmp_path/o.csv applied, as bootstrap reads them."""
    paths = UqsPaths.__new__(UqsPaths)
    path = tmp_path / "o.csv"
    monkeypatch.setattr("uqs.cli.config.config._paths", lambda: paths)
    monkeypatch.setattr(type(paths), "overrides_path", path, raising=False)
    monkeypatch.setattr(type(paths), "repo_root", tmp_path, raising=False)
    monkeypatch.setattr(type(paths), "orchestrator_dir", tmp_path, raising=False)
    monkeypatch.setattr(override_files, "applying", lambda p, *_: [p])  # this runtime alone

    def rows(_p):
        over = override_files.read_file(path)
        return [{**r, **over.get(r["procname"], {})} for r in BASE]

    monkeypatch.setattr(stack_procs, "effective_process_rows", rows)
    monkeypatch.setattr(stack_procs, "_defaulted", lambda _p, _q: [dict(r) for r in BASE])
    monkeypatch.setattr(stack_procs, "build_env", lambda _p: {"KDBBASEPORT": "6050"})
    monkeypatch.setattr("uqs.stack.process_unset.build_env", lambda _p: {"KDBBASEPORT": "6050"})
    return path


class Errors:
    """What `_die` logged: it goes to loguru, not to the result's output."""

    def __init__(self):
        self.messages: list[str] = []

    def error(self, message, *args):
        self.messages.append(message.format(*args))


@pytest.fixture
def errors(monkeypatch):
    seen = Errors()
    monkeypatch.setattr(shared, "log", seen)
    return seen


def _run(*words):
    return runner.invoke(cli.app, ["config", *words])


def test_a_pair_refused_against_the_final_state_writes_none_of_them(stack):
    """host=X port=P is judged with both applied; a refusal leaves the file alone."""
    ok = _run("set", "hdb1", "port=6052", "host=otherbox")  # free once the host moves
    assert ok.exit_code == 0, ok.output
    stack.unlink()
    bad = _run("set", "hdb1", "host=otherbox", "port=6052", "procname=rdb1")
    assert bad.exit_code == 1
    assert not stack.exists()


def test_unset_refuses_a_value_set_would_refuse(stack, errors):
    assert _run("set", "rdb1", "port=6099").exit_code == 0
    assert _run("set", "hdb1", "port=6052").exit_code == 0
    gone = _run("unset", "rdb1", "port")  # process.csv's 6052 is hdb1's now
    assert gone.exit_code == 1
    assert "hdb1 already listens on" in errors.messages[-1]
    assert "rdb1,port,6099" in stack.read_text()


def test_unset_still_removes_a_value_that_clashes_with_nothing(stack):
    assert _run("set", "rdb1", "port=6099").exit_code == 0
    assert _run("unset", "rdb1", "port").exit_code == 0


@pytest.mark.parametrize("field", ["port", "proctype", "host", "startwithall", "procname"])
def test_set_refuses_an_empty_required_field(stack, field):
    result = _run("set", "rdb1", f"{field}=")
    assert result.exit_code == 1
    assert not stack.exists()


def test_set_allows_an_empty_optional_field_and_refuses_a_padded_value(stack, errors):
    assert _run("set", "rdb1", "extras=").exit_code == 0
    padded = _run("set", "rdb1", "host= localhost ")
    assert padded.exit_code == 1
    assert "leading or trailing space" in errors.messages[-1]


@pytest.mark.parametrize(
    "lock", [".runs.lock", "lib/torq-finance-starter-pack/appconfig/.sources.csv.lock"]
)
def test_the_locks_a_shared_change_leaves_are_not_committed_by_git_add_all(lock):
    """A lock file beside a tracked file is gitignored like the other locks."""
    import subprocess
    from pathlib import Path

    root = Path(__file__).resolve().parents[3]
    assert subprocess.run(["git", "check-ignore", "-q", lock], cwd=root).returncode == 0


def test_two_rows_torq_sh_starts_here_cannot_share_a_port_whatever_their_host_says(monkeypatch):
    """A row on this machine's own name starts beside a localhost one: one port, one bind."""
    from uqs.stack import alive, overrides

    monkeypatch.setattr(
        alive, "torq_hostnames", lambda: ("10.0.0.5", "10.0.0.5 ", "db1.example.com ")
    )
    rows = [
        {"procname": "rdb1", "host": "localhost", "port": "6099"},
        {"procname": "hdb1", "host": "db1.example.com", "port": "6053"},
    ]
    with pytest.raises(UqsError, match="rdb1 already listens"):
        overrides.refuse_taken_port(rows, {}, "hdb1", "port", "6099")
    rows[1]["host"] = "other.example.com"  # another machine: no clash
    overrides.refuse_taken_port(rows, {}, "hdb1", "port", "6099")


def test_another_cell_set_to_a_process_name_is_refused(stack, errors):
    """torq.sh's `awk '/,hdb1,/'` then matched rdb1's line too: only a procname set to
    another cell was refused, not another cell set to a procname."""
    assert _run("set", "rdb1", "proctype=hdb1").exit_code == 1
    assert "hdb1 is another process's name" in errors.messages[-1]
    assert not stack.exists()


def test_a_host_change_onto_a_held_port_is_refused_as_a_port_change_is(stack, errors):
    """host=H alone moved a process onto a port already held there; host=H port=P was refused."""
    assert _run("set", "hdb1", "host=otherbox", "port=6052").exit_code == 0
    assert _run("set", "hdb1", "host=localhost").exit_code == 1
    assert "rdb1 already listens on" in errors.messages[-1]
    assert _run("unset", "hdb1", "host").exit_code == 1  # back to localhost, port 6052


def test_a_port_is_judged_in_the_environment_torq_sh_starts_with(stack, errors, monkeypatch):
    """build_env alone: a `{VAR}+N` torq.sh resolves from the caller's own environment was
    refused as unset, and a clash with it missed."""
    monkeypatch.setenv("UQS_TEST_PORT", "9000")
    assert _run("set", "rdb1", "port={UQS_TEST_PORT}+1").exit_code == 0
    assert _run("set", "hdb1", "port=9001").exit_code == 1
    assert "rdb1 already listens on" in errors.messages[-1]


def test_a_pipeline_process_cannot_be_renamed():
    """torq_stream.q runs the job declared under its procname: renamed, it exits running none."""
    from uqs.model.pipelines import PIPELINES

    name = PIPELINES[0].procname
    with pytest.raises(UqsError, match="is a pipeline process"):
        override_files.refuse_pipeline_rename(name, "procname", f"{name}x")
    override_files.refuse_pipeline_rename(name, "procname", name)
    override_files.refuse_pipeline_rename("rdb1", "procname", "rdb9")


def test_a_renamed_pipeline_process_cannot_be_renamed_again(stack, errors, monkeypatch):
    """Keyed on the current name, a pipeline renamed by an override passed as no pipeline."""
    from types import SimpleNamespace

    monkeypatch.setattr("uqs.model.pipelines.PIPELINES", [SimpleNamespace(procname="rdb1")])
    assert _run("set", "rdb1", "procname=rdbx").exit_code == 1
    stack.write_text("procname,field,value\nrdb1,procname,rdbx\n")
    assert _run("set", "rdbx", "procname=rdby").exit_code == 1
    assert "rdb1 is a pipeline process" in errors.messages[-1]
    assert _run("set", "rdbx", "procname=rdb1").exit_code == 0  # back to its own name


def test_unset_judges_the_bundle_value_it_hands_back_not_process_csv_s(stack, errors):
    """What applies once the host row goes is the installed bundle's row (hunt 1223 #1)."""
    bundle = stack.parent / override_files.BUNDLE_FILE
    bundle.parent.mkdir(parents=True, exist_ok=True)
    bundle.write_text("procname,field,value\nrdb1,port,6053\n")  # hdb1's port
    assert _run("set", "rdb1", "port=6099").exit_code == 0
    gone = _run("unset", "rdb1", "port")
    assert gone.exit_code == 1
    assert "hdb1 already listens on" in errors.messages[-1]
    assert "rdb1,port,6099" in stack.read_text()


def test_unset_is_judged_in_every_runtime_that_applies_the_host_file(stack, errors, monkeypatch):
    """`set` judges the one host file in each runtime; so must `unset` (hunt 1223 #3)."""
    from types import SimpleNamespace

    other = SimpleNamespace(runtime="torq")
    monkeypatch.setattr(override_files, "applying", lambda p, *_: [p, other])
    mine = stack_procs.effective_process_rows
    # in torq, hdb1 holds process.csv's own rdb1 port, 6052
    clash = [{**BASE[0], "port": "6099"}, {**BASE[1], "port": "6052"}]
    monkeypatch.setattr(
        stack_procs, "effective_process_rows", lambda p: clash if p is other else mine(p)
    )
    assert _run("set", "rdb1", "port=6099").exit_code == 0
    gone = _run("unset", "rdb1", "port")
    assert gone.exit_code == 1
    assert "torq" in errors.messages[-1]
