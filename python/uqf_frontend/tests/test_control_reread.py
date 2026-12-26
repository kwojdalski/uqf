"""A job added while the API runs: uqs read the declarations once, at import, so the next
restart from the browser rewrote process.csv without it."""

from __future__ import annotations

import shutil
from collections.abc import Iterator
from pathlib import Path
from subprocess import CompletedProcess

import pytest
from fastapi.testclient import TestClient

from uqf_frontend import control
from uqf_frontend.app import create_app
from uqf_frontend.config import Settings
from uqf_frontend.errors import ValidationFailed
from uqs.model import registry
from uqs.model.pipelines import _pipeline_rows
from uqs.paths import PROCESS_PORTS_FILE, STREAM_DIR, WORKER_DIR
from uqs.stack import procs, runtime
from uqs.stack.backfill import procname_for

#: The real lock, before conftest's autouse fixture stands it in.
REAL_HOLDING = control._holding


@pytest.fixture
def tree(tmp_path, monkeypatch) -> Iterator[Path]:
    """A tree of one job, which the API's uqs has read; what it holds is put back after."""
    for folder in (STREAM_DIR, WORKER_DIR, PROCESS_PORTS_FILE.parent):
        (tmp_path / folder).mkdir(parents=True, exist_ok=True)
    (tmp_path / PROCESS_PORTS_FILE).write_text("procname,offset\ntap1,28\n")
    monkeypatch.setattr(registry, "repo_root", lambda: tmp_path)
    monkeypatch.setattr(registry.PIPELINES, "held", registry.PIPELINES.held)
    monkeypatch.setattr(registry.PIPELINES, "read_at", None)
    _add(tmp_path, "first")
    registry.refresh()
    yield tmp_path
    registry._stream_edge_cache.cache_clear()


def _add(tree: Path, name: str) -> None:
    (tree / WORKER_DIR / f"{name}.q").write_text(
        f".qetl.job.bounded.define[`{name};`source`outputs`width`transform!(`s;enlist `d;1D;`x)];\n"
    )


def _settings() -> Settings:
    return Settings(enable_writes=True, write_token="x" * 20)


def _composed() -> set[str]:
    return {row["procname"] for row in _pipeline_rows()}


def test_every_control_action_knows_a_job_added_since_the_api_started(tree, monkeypatch, tmp_path):
    seen = []
    monkeypatch.setattr(control, "_holding", REAL_HOLDING)
    monkeypatch.setattr(
        runtime,
        "restart",
        lambda *a, **k: (seen.append(_composed()), CompletedProcess([], 0, "", ""))[1],
    )
    monkeypatch.setattr("uqs.stack.generated.lock_path", lambda paths: tmp_path / "lock")
    _add(tree, "second")
    control.lifecycle(_settings(), "restart", "rdb1")
    assert seen == [{"tap1", "first1", "second1"}]

    _add(tree, "third")
    monkeypatch.setattr(procs, "set_process_config", lambda *a, **k: None)
    monkeypatch.setattr(procs, "get_process_config", lambda *a, **k: {})
    control.set_process_field(_settings(), "third1", "g", "1")
    assert "third1" in _composed()

    _add(tree, "fourth")
    monkeypatch.setattr("uqs.stack.capabilities.refuse_unsupported", lambda *a: None)
    monkeypatch.setattr(
        "uqs.stack.backfill.start", lambda *a, **k: CompletedProcess([procname_for(a[1])], 0)
    )
    day = ("2026-09-11T00:00:00Z", "2026-09-12T00:00:00Z")
    assert control.start_backfill(_settings(), "fourth", "v1", *day)["process"] == "fourth1"


@pytest.mark.parametrize("change", ["emptied", "half_written"])
def test_a_tree_that_cannot_be_read_whole_is_refused_and_forgets_no_job(tree, change):
    if change == "emptied":
        shutil.rmtree(tree / WORKER_DIR)
    else:
        (tree / WORKER_DIR / "second.q").write_text(".qetl.job.bounded.define[`second;`sou")
    with pytest.raises(ValidationFailed, match="job declarations of"):
        control.set_process_field(_settings(), "first1", "g", "1")
    assert _composed() == {"tap1", "first1"}


def test_a_broken_tree_refuses_neither_a_stop_nor_the_status(tree, monkeypatch, gw):
    """One half-written job file kept the browser from stopping the stack, and from drawing the
    controls: neither composes process.csv."""
    (tree / WORKER_DIR / "second.q").write_text(".qetl.job.bounded.define[`second;`sou")
    for verb in ("start", "stop", "restart"):
        monkeypatch.setattr(runtime, verb, lambda *a, **k: CompletedProcess([], 0, "done", ""))
    done = control.lifecycle(_settings(), "stop", "rdb1")
    assert done.ok and "last good reading" in done.output and "second.q" in done.output
    for verb in ("start", "restart"):
        with pytest.raises(ValidationFailed, match="job declarations of"):
            control.lifecycle(_settings(), verb, "rdb1")
    status = TestClient(create_app(gateway=gw, settings=_settings())).get("/control").json()
    assert "second.q" in status["declarations_error"]
    assert "first1" in {p["process"] for p in status["processes"]}
    (tree / WORKER_DIR / "second.q").unlink()
    status = TestClient(create_app(gateway=gw, settings=_settings())).get("/control").json()
    assert status["declarations_error"] is None


def test_an_unchanged_tree_is_not_read_again(tree, monkeypatch):
    monkeypatch.setattr(registry, "build_pipelines", lambda root: pytest.fail("read again"))
    registry.refresh()
