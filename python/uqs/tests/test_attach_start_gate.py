"""The publisher start gate, from every route a start can take (#1441, #1442).

The gate (stack/attach_state.py) sits in start_policy.refuse_start, which
runtime.run_torq_sh applies first - so `uqs start`/`restart`, the MCP server,
the browser's lifecycle route and `uqs job attachment add` all reach it. Two
holes are pinned here:

  - #1441: `all` (and a bare `uqs start`/`restart`, which torq.sh reads as
    `all`) used to skip the gate, on the claim that a publisher is never a
    startwithall=1 row. A streaming job declared `start_with_all 1b` is one -
    `executions` is, so its publisher `executions1` is the real example here.
  - #1442: an attachment whose manifest (or attachment.json) cannot be read
    used to be skipped, which opened the gate for exactly that publisher.

Nothing here starts anything: torq.sh's launcher is replaced by one that
fails the test if it is ever reached.
"""

from __future__ import annotations

import json
import os
from pathlib import Path
from types import SimpleNamespace

import pytest
from attach_support import blocked
from mcp_support import call, refused
from typer.testing import CliRunner

from uqs import cli
from uqs.attach import config, service
from uqs.attach.config import AttachmentError
from uqs.attach.manifest import Manifest
from uqs.attach.publisher import UqsPublisher
from uqs.cli.common import shared
from uqs.paths import UqsError, default_paths, repo_root
from uqs.stack import (
    alive,
    attach_inventory,
    attach_state,
    generated,
    listing,
    occupancy,
    qtree,
    runtime,
    start_policy,
)

ROOT = repo_root()
PUBLISHER = "executions1"
STACK = 6000


@pytest.fixture
def state(tmp_path: Path, monkeypatch) -> Path:
    root = tmp_path / "attachments"
    monkeypatch.setenv(config.ATTACH_DIR_ENV, str(root))
    return root


@pytest.fixture
def att(state: Path) -> config.Attachment:
    attachment = service.create("ex-uat", "executions", None, STACK, ROOT)
    config.save(attachment)
    return attachment


@pytest.fixture(autouse=True)
def nothing_starts(monkeypatch):
    """Every refusal but the attach gate passes, and nothing reaches torq.sh."""
    monkeypatch.setattr(qtree, "refuse_unloadable", lambda *_a: None)
    monkeypatch.setattr(occupancy, "refuse_if_taken", lambda *_a: None)

    def launched(*_a, **_k):
        raise AssertionError("torq.sh was reached: the gate did not refuse the start")

    monkeypatch.setattr(runtime, "torq_launcher", launched)
    monkeypatch.setattr(runtime, "bootstrap", launched)


def with_state(att: config.Attachment, status: str) -> Path:
    m = Manifest.new(att, Manifest.path_for(att.name))
    blocked(m, [t.name for t in att.tables])  # restart-safe: the start asks no stack
    m.set_state(status, "set by the test")
    return Manifest.path_for(att.name)


def test_the_example_publisher_is_a_startwithall_row():
    """The premise #1441 rests on: `all` launches this publisher."""
    rows = listing.list_items(default_paths(), "processes")
    assert {r["procname"]: r["startwithall"] for r in rows}[PUBLISHER] is True


# Every torq.sh argument list a front end produces for a start that launches
# the publisher: by name, `all`, and nothing named (which torq.sh reads as all).
STARTS = [
    ["start", PUBLISHER],
    ["start", "all"],
    ["start"],
    ["restart", PUBLISHER],
    ["restart", "all"],
    ["restart"],
    ["start", "rdb1", PUBLISHER],
    ["start", PUBLISHER, "-extras", "-x", "1"],
    # `uqs exec -- debug`: torq.sh runs the start line in the foreground (#2756)
    ["debug", PUBLISHER],
    ["debug", PUBLISHER, "-extras", "-x", "1"],
]


@pytest.mark.parametrize("args", STARTS, ids=" ".join)
@pytest.mark.parametrize("status", ["planned", "applied", "partial", "detached", "detaching"])
def test_an_unverified_publisher_is_refused_by_every_start_that_launches_it(att, args, status):
    if status != "planned":
        with_state(att, status)
    # a removed attachment is named as removed, with how to release the gate it still holds (M06)
    said = (
        f"which was removed \\({status}\\)"
        if status in ("detached", "rolled_back")
        else f"which is {status}"
    )
    with pytest.raises(UqsError, match=f"attachment ex-uat .*{said}"):
        start_policy.refuse_start(default_paths(), args, STACK)


@pytest.mark.parametrize("args", STARTS, ids=" ".join)
@pytest.mark.parametrize("port", [None, 6100])
def test_a_verified_publisher_is_refused_under_another_stack(att, args, port):
    with_state(att, "verified")
    with pytest.raises(UqsError, match=f"on stack {STACK}.*--base-port {STACK}"):
        start_policy.refuse_start(default_paths(), args, port)


@pytest.mark.parametrize("args", STARTS, ids=" ".join)
def test_a_verified_publisher_starts_under_its_own_stack(att, args):
    with_state(att, "verified")
    start_policy.refuse_start(default_paths(), args, STACK)


@pytest.mark.parametrize("args", [["debug"], ["debug", "all"], ["debug", "rdb1", PUBLISHER]])
def test_a_debug_names_exactly_one_process(att, args):
    """torq.sh debugs one process; `all` must not be refused for all's reasons."""
    with_state(att, "verified")
    with pytest.raises(UqsError, match=r"torq.sh debug runs one process .*name exactly one"):
        start_policy.refuse_start(default_paths(), args, STACK)


def test_a_start_that_does_not_launch_the_publisher_is_not_gated(att):
    with_state(att, "applied")
    start_policy.refuse_start(default_paths(), ["start", "rdb1 wdb1"], None)
    start_policy.refuse_start(default_paths(), ["stop", PUBLISHER], None)
    start_policy.refuse_start(default_paths(), ["stop"], None)


# ---------------------------------- several attachments of one publisher (#2904)

OTHER_STACK = 7000


@pytest.fixture
def elsewhere(att) -> config.Attachment:
    """The same job attached a second time, to another stack: `ex-dev`, which
    the gate reads before `ex-uat`."""
    attachment = service.create("ex-dev", "executions", None, OTHER_STACK, ROOT)
    config.save(attachment)
    return attachment


@pytest.fixture
def asked(monkeypatch) -> list[str]:
    """The attachments the gate asked the stack about, in order."""
    names: list[str] = []
    monkeypatch.setattr(attach_state, "live_check", names.append)
    return names


def test_a_job_verified_on_two_stacks_starts_under_each(att, elsewhere, asked):
    """Each start is of the attachment whose stack it is under: the other one
    used to refuse it, naming a base port the first then refused in turn."""
    with_state(att, "verified")
    with_state(elsewhere, "verified")
    start_policy.refuse_start(default_paths(), ["start", PUBLISHER], STACK)
    start_policy.refuse_start(default_paths(), ["start", PUBLISHER], OTHER_STACK)
    assert asked == ["ex-uat", "ex-dev"]
    with pytest.raises(UqsError, match=f"on stack {OTHER_STACK}.*--base-port {OTHER_STACK}"):
        start_policy.refuse_start(default_paths(), ["start", PUBLISHER], None)


@pytest.mark.parametrize("args", STARTS, ids=" ".join)
@pytest.mark.parametrize(
    "status",
    ["planned", "applied", "partial", "detaching", "detached", "rolled_back", "unreadable"],
)
def test_an_attachment_to_another_stack_does_not_close_the_gate_for_a_verified_one(
    att, elsewhere, asked, args, status
):
    """`ex-dev` unfinished, removed or unreadable on stack 7000 says nothing of
    a start under 6000, where `ex-uat` is verified - and still holds its own."""
    with_state(att, "verified")
    if status == "unreadable":
        with_state(elsewhere, "verified").write_text("{")
    elif status != "planned":
        with_state(elsewhere, status)
    start_policy.refuse_start(default_paths(), args, STACK)
    assert asked == ["ex-uat"]
    said = (
        "whose manifest is unreadable"
        if status == "unreadable"
        else f"which was removed \\({status}\\)"
        if status in ("detached", "rolled_back")
        else f"which is {status}"
    )
    with pytest.raises(UqsError, match=f"attachment ex-dev .*{said}"):
        start_policy.refuse_start(default_paths(), args, OTHER_STACK)


@pytest.mark.parametrize("args", STARTS, ids=" ".join)
@pytest.mark.parametrize("status", ["detached", "rolled_back"])
def test_a_removed_attachment_holds_its_publisher_under_its_own_stack_only(att, args, status):
    """`remove` keeps the folder. Under the stack it was on the publisher waits
    for `add`; under any other it starts as it did before it was attached."""
    with_state(att, status)
    # a removed attachment is named as removed, with how to release the gate it still holds (M06)
    said = (
        f"which was removed \\({status}\\)"
        if status in ("detached", "rolled_back")
        else f"which is {status}"
    )
    with pytest.raises(UqsError, match=f"attachment ex-uat .*{said}"):
        start_policy.refuse_start(default_paths(), args, STACK)
    start_policy.refuse_start(default_paths(), args, None)
    start_policy.refuse_start(default_paths(), args, 6100)


@pytest.mark.parametrize("status", ["planned", "applied", "rolled_back"])
def test_a_start_under_no_attachments_stack_names_the_verified_one(att, elsewhere, status):
    """The refusal names a base port that works: the verified `ex-uat`'s, not
    the `ex-dev` read before it."""
    with_state(att, "verified")
    if status != "planned":
        with_state(elsewhere, status)
    with pytest.raises(UqsError) as caught:
        start_policy.refuse_start(default_paths(), ["start", PUBLISHER], None)
    text = str(caught.value)
    assert f"belongs to attachment ex-uat on stack {STACK}" in text
    assert "`uqs job attachment add ex-uat`" in text and f"--base-port {STACK}" in text


def test_a_removed_attachment_does_not_close_its_own_stack_to_a_verified_one(att, asked):
    """Removed as `ex-dev`, attached again to the same stack as `ex-uat`."""
    again = service.create("ex-dev", "executions", None, STACK, ROOT)
    config.save(again)
    with_state(again, "rolled_back")
    with_state(att, "applied")
    with pytest.raises(UqsError, match="publisher of attachment ex-uat .*which is applied"):
        start_policy.refuse_start(default_paths(), ["start", PUBLISHER], STACK)
    with_state(att, "verified")
    start_policy.refuse_start(default_paths(), ["start", PUBLISHER], STACK)
    assert asked == ["ex-uat"]


# ------------------------------------------------------- unreadable state (#1442)


def unreadable_mode(path: Path) -> None:
    if os.geteuid() == 0:
        pytest.skip("root reads a mode-000 file")
    path.chmod(0o000)


@pytest.fixture
def chmod_back():
    changed: list[Path] = []
    yield changed
    for path in changed:
        path.chmod(0o755 if path.is_dir() else 0o644)


MANIFESTS = {
    "mode 000": None,
    "truncated": lambda text: text[: len(text) // 2],
    "no state key": lambda _text: json.dumps({"schema": 1}),
    "state null": lambda _text: json.dumps({"state": None}),
    "not an object": lambda _text: "[1, 2]",
    "empty": lambda _text: "",
}


@pytest.mark.parametrize("damage", list(MANIFESTS))
@pytest.mark.parametrize(
    "args", [["start", PUBLISHER], ["start", "all"], ["restart"]], ids=" ".join
)
def test_an_unreadable_manifest_refuses_its_publisher(att, damage, args, chmod_back):
    path = with_state(att, "verified")
    rewrite = MANIFESTS[damage]
    if rewrite is None:
        unreadable_mode(path)
        chmod_back.append(path)
    else:
        path.write_text(rewrite(path.read_text()))
    with pytest.raises(UqsError) as caught:
        start_policy.refuse_start(default_paths(), args, STACK)
    text = str(caught.value)
    assert f"{PUBLISHER} is the publisher of attachment ex-uat" in text
    assert "whose manifest is unreadable" in text and str(path) in text
    assert "uqs job attachment add ex-uat` has verified it" in text
    # ...and only its publisher: a start that does not launch it is not stopped.
    start_policy.refuse_start(default_paths(), ["start", "rdb1"], None)


def test_an_unreadable_manifest_is_reported_as_such(att, chmod_back):
    path = with_state(att, "verified")
    path.write_text("{")
    (pub,) = attach_state.publishers()
    assert pub.state == attach_state.UNREADABLE and str(path) in pub.problem


@pytest.mark.parametrize(
    "damage", ["mode 000", "truncated", "no publisher", "folder mode 000", "remote port"]
)
def test_an_unreadable_attachment_config_refuses_every_start(att, state, damage, chmod_back):
    """Its publisher cannot be known, so no start can be shown to be unrelated."""
    with_state(att, "verified")
    path = config.directory(att.name) / config.CONFIG_FILE
    if damage == "mode 000":
        unreadable_mode(path)
        chmod_back.append(path)
    elif damage == "folder mode 000":
        unreadable_mode(path.parent)
        chmod_back.append(path.parent)
    elif damage == "truncated":
        path.write_text(path.read_text()[:40])
    elif damage == "remote port":
        # a hand edit: a discovery on another machine whose port is not a number
        cfg = json.loads(path.read_text())
        cfg["stack"] |= {"discovery_host": "otherbox.example", "discovery_port": "6001x"}
        path.write_text(json.dumps(cfg))
    else:
        path.write_text(
            json.dumps({"schema": config.SCHEMA_VERSION, "stack": {"base_port": STACK}})
        )
    for args in (["start", "rdb1"], ["start", "all"], ["restart", PUBLISHER]):
        with pytest.raises(UqsError, match="an attachment cannot be read") as caught:
            start_policy.refuse_start(default_paths(), args, STACK)
        assert "Nothing was started" in str(caught.value) and str(state) in str(caught.value)


@pytest.mark.parametrize(
    ("written_before", "missing"),
    [("2122", "stack.base_port, publisher.process"), ("1845", "native")],
)
def test_an_attachment_config_an_older_uqs_wrote_refuses_every_start(
    att, state, written_before, missing
):
    """One written before #2122 (`stack.id`, `publisher.procname`) or #1845 (no
    `native`) is not read (#2723): the refusal names what it lacks and the command
    that plans it again."""
    with_state(att, "verified")
    path = config.directory(att.name) / config.CONFIG_FILE
    old = json.loads(path.read_text())
    if written_before == "2122":
        old["stack"]["id"] = old["stack"].pop("base_port")
        old["publisher"]["procname"] = old["publisher"].pop("process")
    else:
        old.pop("native")
    path.write_text(json.dumps(old))
    said = (
        f"{path} cannot be read: it has no {missing}, which an older uqs did not write. Plan "
        "the attachment again - move its attachment.json aside, then `uqs job attachment add "
        "ex-uat JOB --base-port PORT`"
    )
    with pytest.raises(UqsError) as caught:
        start_policy.refuse_start(default_paths(), ["start", "rdb1"], STACK)
    assert said in str(caught.value) and "Nothing was started" in str(caught.value)
    with pytest.raises(AttachmentError) as loading:
        config.load(att.name)
    assert str(loading.value) == said


def test_a_folder_that_is_not_an_attachment_stops_nothing(att, state):
    with_state(att, "verified")
    (state / "scratch").mkdir()
    (state / ".DS_Store").write_text("")
    start_policy.refuse_start(default_paths(), ["start", "all"], STACK)


# ------------------------------------------------------------ the front ends


@pytest.fixture
def unverified(att):
    with_state(att, "applied")
    return att


@pytest.mark.parametrize(
    "call",
    [
        lambda: runtime.start(default_paths()),
        lambda: runtime.start(default_paths(), "all", base_port=STACK),
        lambda: runtime.restart(default_paths()),
        lambda: runtime.restart(default_paths(), PUBLISHER, base_port=STACK),
    ],
    ids=["start", "start all", "restart", "restart name"],
)
def test_the_service_layer_refuses(unverified, call):
    with pytest.raises(UqsError, match="publisher of attachment ex-uat"):
        call()


@pytest.mark.parametrize(
    "argv",
    [["start"], ["start", "all"], ["start", PUBLISHER], ["restart"], ["restart", "all"]],
    ids=" ".join,
)
def test_the_cli_refuses(unverified, argv, monkeypatch):
    # The refusal goes through loguru (cli.shared._die), which CliRunner does
    # not capture: record what `_die` logs instead (test_cli._ErrorLog).
    said: list[str] = []
    monkeypatch.setattr(
        shared, "log", SimpleNamespace(error=lambda m, *a: said.append(m.format(*a)))
    )
    result = CliRunner().invoke(cli.app, [*argv, "--base-port", str(STACK)])
    assert result.exit_code == 1
    assert any("publisher of attachment ex-uat" in line for line in said), said


@pytest.mark.parametrize(
    "tool_call",
    [
        lambda: call("uqs_start"),
        lambda: call("uqs_start", procs=["all"], base_port=STACK),
        lambda: call("uqs_restart"),
        lambda: call("uqs_start", procs=[PUBLISHER], base_port=STACK),
    ],
    ids=["start", "start all", "restart", "start name"],
)
def test_the_mcp_server_refuses(unverified, tool_call):
    assert "publisher of attachment ex-uat" in refused(tool_call())


@pytest.mark.parametrize("action", ["start", "restart"])
@pytest.mark.parametrize("procs", ["all", PUBLISHER])
def test_the_browser_lifecycle_route_refuses(unverified, action, procs):
    control = pytest.importorskip("uqf_frontend.control")
    from uqf_frontend.config import Settings
    from uqf_frontend.errors import ValidationFailed

    with pytest.raises(ValidationFailed, match="publisher of attachment ex-uat"):
        control.lifecycle(Settings(enable_writes=True, base_port=STACK), action, procs)


def test_uqs_job_attach_start_refuses(unverified):
    with pytest.raises(AttachmentError, match="did not start: .*publisher of attachment ex-uat"):
        UqsPublisher(default_paths()).start(unverified)


def test_a_backfill_style_start_is_gated_too(unverified):
    """`uqs job backfill`/`replay`/`exec` call run_torq_sh with their own args."""
    with pytest.raises(UqsError, match="publisher of attachment ex-uat"):
        runtime.run_torq_sh(default_paths(), ["start", PUBLISHER, "-extras", "-x"], STACK)


def _refusal(argv: list[str], monkeypatch) -> str:
    """The one line `uqs <argv>` dies with (cli.shared._die logs it through loguru)."""
    said: list[str] = []
    monkeypatch.setattr(
        shared, "log", SimpleNamespace(error=lambda m, *a: said.append(m.format(*a)))
    )
    result = CliRunner().invoke(cli.app, argv)
    assert result.exit_code == 1 and len(said) == 1, said
    return said[0]


def test_exec_debug_is_refused_as_start_is(unverified, monkeypatch):
    """`uqs exec -- debug <publisher>` launches the publisher in the foreground:
    the same refusal as `uqs start`, word for word (#2756)."""
    port = ["--base-port", str(STACK)]
    started = _refusal(["start", PUBLISHER, *port], monkeypatch)
    assert "publisher of attachment ex-uat" in started and "which is applied" in started
    assert _refusal(["exec", *port, "--", "debug", PUBLISHER], monkeypatch) == started


def test_exec_debug_of_a_verified_publisher_reaches_torq_sh(att, monkeypatch, tmp_path):
    """Verified and under its stack id, the debug passes the gate and runs."""
    with_state(att, "verified")
    ran: list[list[str]] = []

    def run(cmd, **_kw):
        ran.append(cmd)
        return SimpleNamespace(returncode=0, stdout="", stderr="")

    monkeypatch.setattr(runtime, "torq_launcher", lambda _p: Path("torq.sh"))
    monkeypatch.setattr(runtime, "bootstrap_publisher", lambda *_a, **_k: {})
    monkeypatch.setattr(generated, "lock_path", lambda _p: tmp_path / "lifecycle.lock")
    monkeypatch.setattr(runtime.deployment, "record", lambda *_a, **_k: None)
    monkeypatch.setattr(runtime.qtree, "is_flattened", lambda _p: False)
    monkeypatch.setattr(runtime.subprocess, "run", run)
    result = CliRunner().invoke(
        cli.app, ["exec", "--base-port", str(STACK), "--", "debug", PUBLISHER]
    )
    assert result.exit_code == 0, result.output
    assert ran == [["torq.sh", "debug", PUBLISHER]]


def test_stop_is_never_gated(unverified, monkeypatch, tmp_path):
    """A stop runs no launcher at all (stack/stopping.py, #2689): it stops
    what runs, attached publisher or not."""
    monkeypatch.setattr(generated, "lock_path", lambda _p: tmp_path / "lifecycle.lock")
    monkeypatch.setattr(alive, "instances", lambda paths, base_port, *_a, **_k: {PUBLISHER: []})
    done = runtime.stop(default_paths(), PUBLISHER, base_port=STACK, capture=True)
    assert done.returncode == 0 and f"{PUBLISHER} is not currently running" in done.stdout


def test_list_attachments_shows_a_detaching_state_as_it_is(att, state):
    with_state(att, "detaching")
    row = next(r for r in attach_inventory.inventory(state) if r["attachment"] == "ex-uat")
    assert row["state"] == "detaching"


def test_a_copy_of_an_attachment_folder_is_skipped_not_a_failure_of_every_stop(
    att, state, log_text
):
    """#3508: `cp -r ex-uat ex-uat.bak` left a folder holding a valid attachment.json
    that no attachment name allows, and the first `directory('ex-uat.bak')` -
    `registered_process_files`, called for every `uqs stop` - raised."""
    import shutil

    shutil.copytree(state / "ex-uat", state / "ex-uat.bak")
    found, broken = attach_state.scan()
    assert [pub.attachment for pub in found] == ["ex-uat"] and broken == []
    assert config.names() == ["ex-uat"]
    assert attach_state.registered_process_files(STACK) == {}
    assert "'ex-uat.bak' is not an attachment name" in log_text()
