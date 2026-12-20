"""Options a command took and did nothing with, and names it read as empty (#3183).

Each was accepted with exit 0 while it changed nothing - an option silently
dropped on one branch, or a typo answered as "nothing there". Every store and
process is stubbed: nothing here connects, signals or writes into the tree.
"""

from __future__ import annotations

import re
import sys
from types import SimpleNamespace

import pytest
from plain_cli import PlainRunner

from uqs.cli.entry import app


def _run(monkeypatch, *argv: str):
    monkeypatch.setattr(sys, "argv", ["uqs", *argv])  # what json_requested reads
    return PlainRunner().invoke(app, list(argv), env={"COLUMNS": "300"})


def test_the_sources_group_lists_only_subcommands_it_has():
    """CLI2-3: a group's help line `...: a, b, c.` names its subcommands; `config
    sources` advertised a `list` there is none of."""
    import typer

    def groups(command, path=()):
        for name, sub in getattr(command, "commands", {}).items():
            if hasattr(sub, "commands"):
                yield (*path, name), sub
                yield from groups(sub, (*path, name))

    wrong = {}
    for path, group in groups(typer.main.get_command(app)):
        line = (group.help or "").split("\n")[0]
        if m := re.match(r"^[^:]+: ([a-z0-9-]+(?:, [a-z0-9-]+)*)\.$", line):
            if missing := [w for w in m.group(1).split(", ") if w not in group.commands]:
                wrong[" ".join(path)] = missing
    assert wrong == {}


def test_attachment_logs_refuse_the_multitail_options(monkeypatch, log_text):
    """CLI2-4: --stream/--pane-columns/--show-command need --multitail, and were
    dropped without a word beside --attachment."""
    from uqs.stack import attached_logs

    shown = []
    monkeypatch.setattr(attached_logs, "run_logs", lambda paths, a: ["one"])
    monkeypatch.setattr(attached_logs, "show", lambda paths, a, **kw: shown.append(kw))
    for extra in (["--stream", "err"], ["--pane-columns", "3"], ["--show-command"]):
        result = _run(monkeypatch, "logs", "--attachment", "pb", *extra)
        assert result.exit_code == 2, result.output
        assert f"{extra[0]} does not apply with --attachment" in log_text()
    assert shown == []


def test_subscribed_logs_refuse_a_typed_lines(monkeypatch, log_text):
    """CLI2-4: --subscribe reads no history, so --lines N was ignored."""
    from uqs.stack import channel

    seen = []
    monkeypatch.setattr(channel, "follow_channel", lambda paths, procs, **kw: seen.append(kw))
    result = _run(monkeypatch, "logs", "rdb1", "--subscribe", "--lines", "5")
    assert result.exit_code == 2
    assert "--lines does not apply with --subscribe" in log_text()
    assert seen == []
    assert _run(monkeypatch, "logs", "rdb1", "--subscribe").exit_code == 0
    assert len(seen) == 1


def test_subscribed_logs_reach_the_stack_on_its_base_port(monkeypatch, log_text):
    """L05: --subscribe always read the runtime's default ports, never a --base-port stack's."""
    from uqs.stack import channel

    seen = []
    monkeypatch.setattr(channel, "follow_channel", lambda paths, procs, **kw: seen.append(kw))
    assert _run(monkeypatch, "logs", "rdb1", "--subscribe", "--base-port", "48000").exit_code == 0
    assert seen[0]["base_port"] == 48000
    result = _run(monkeypatch, "logs", "rdb1", "--base-port", "48000")
    assert result.exit_code == 2
    assert "--base-port is for --subscribe" in log_text()


def test_a_plain_sidecar_install_refuses_override_and_reason(monkeypatch, tmp_path, log_text):
    """CLI2-5: only a bundle's install takes an override; a plain sidecar dropped both."""
    for extra in (["--override", "bundle-edited-files"], ["--reason", "because"]):
        result = _run(monkeypatch, "job", "install", str(tmp_path), "--dry-run", *extra)
        assert result.exit_code == 2, result.output
        assert f"{extra[0]} applies to a BUNDLE" in log_text()


def test_a_bundle_install_refuses_overwrite(monkeypatch, tmp_path, log_text):
    """#3396 CLIB3-9: a bundle never replaces a differing tree file, so --overwrite
    was accepted and dropped."""
    from uqs.cli.job import install

    (tmp_path / "bundle.json").write_text("{}")
    monkeypatch.setattr(install.install_bundle, "install", lambda *a, **k: pytest.fail("ran"))
    result = _run(monkeypatch, "job", "install", str(tmp_path), "--overwrite", "--dry-run")
    assert result.exit_code == 2, result.output
    assert "--overwrite applies to a plain sidecar" in log_text()


def test_schema_refuses_a_process_name_on_another_host(monkeypatch, log_text):
    """CLI2-6: PROC's port is this machine's, so --host H read H at the wrong port."""
    from uqs.checks import schema_view

    calls = []
    monkeypatch.setattr(schema_view, "overview", lambda port, host, **kw: calls.append(host))
    result = _run(monkeypatch, "schema", "rdb1", "--host", "otherbox")
    assert result.exit_code == 1
    assert "PROC is looked up in this machine's stack" in log_text()
    assert calls == []


def test_runtime_prepare_dry_run_says_the_real_run_is_refused(monkeypatch):
    """CLI2-9: --dry-run said nothing of the development-checkout refusal, as
    `job install BUNDLE --dry-run` does (#2948)."""
    from uqs.stack import bundle_instance, bundles

    def refuse(root):
        raise bundles.BundleError(f"{root} is a development checkout")

    monkeypatch.setattr(bundle_instance, "refuse_development_checkout", refuse)
    result = _run(monkeypatch, "runtime", "prepare", "--dry-run")
    assert result.exit_code == 0, result.output
    assert "the real run would be refused here" in result.output
    assert "is a development checkout" in result.output


def test_a_strict_dry_run_says_in_json_that_it_would_refuse(monkeypatch):
    """CLI2-11: `ok: true` read as go-ahead for a removal --strict refuses."""
    import uqs.cli.job.remove as remove_cli

    ref = SimpleNamespace(render=lambda: "docs/x.md:3  zz_job")
    removal = SimpleNamespace(
        name="zz_job", deletes=[], rewrites=[], notes=[], references=[ref], render=lambda: ""
    )
    monkeypatch.setattr(remove_cli, "plan_removal", lambda root, name, force=False: removal)
    argv = ["job", "remove", "zz_job", "--dry-run", "--json"]
    import json

    assert json.loads(_run(monkeypatch, *argv).stdout)["ok"] is True
    assert json.loads(_run(monkeypatch, *argv, "--strict").stdout)["ok"] is False


def test_runs_audit_refuses_a_dataset_no_worker_fills(monkeypatch, log_text):
    """CLI2-12: a misspelled dataset answered "no facts for that window"."""
    from uqs.generated import q_facts
    from uqs.stack import runs

    monkeypatch.setattr(runs, "audit", lambda paths, dataset, a, b, **kw: [])
    result = _run(monkeypatch, "job", "runs", "audit", "zz_no_such_ds", "--date", "2026-09-13")
    assert result.exit_code == 1, result.output
    assert "no bounded worker fills 'zz_no_such_ds'" in log_text()
    known = sorted(q_facts.BOUNDED_DATASET_TIME_COLUMNS)[0]
    result = _run(monkeypatch, "job", "runs", "audit", known, "--date", "2026-09-13")
    assert result.exit_code == 0, result.output
    assert "no facts for that window" in result.output


def test_receiver_stop_refuses_a_name_that_is_no_attachment(monkeypatch, log_text):
    """CLI2-13: a typo stopped "none was running" and exited 0."""
    from uqs.attach import backfill_receiver

    monkeypatch.setattr(backfill_receiver, "stop_receivers", lambda a, **kw: [])
    result = _run(monkeypatch, "job", "receiver", "stop", "--attachment", "zz-no-such-att")
    assert result.exit_code == 1, result.output
    assert "zz-no-such-att" in log_text()


def test_an_unknown_sort_is_refused_on_an_empty_listing(monkeypatch, log_text):
    """CLI2-15: with no row to read the columns from, any --sort was accepted."""
    import uqs.cli.job.runs as runs_cli

    monkeypatch.setattr(runs_cli, "_history", lambda fn, attach: [])
    result = _run(monkeypatch, "job", "runs", "list", "--sort", "bogus")
    assert result.exit_code == 2, result.output
    assert "cannot sort by 'bogus'" in log_text()
    assert _run(monkeypatch, "job", "runs", "list", "--sort", "status").exit_code == 0


@pytest.mark.parametrize(
    "argv", [["rdb1", "count t"], ["count t", "--no-gateway"], ["--port", "6052", "count t"]]
)
def test_servers_is_refused_where_nothing_routes(monkeypatch, log_text, argv):
    """CLI2-17: --servers is the gateway's routing, dropped on a direct query."""
    import uqs.cli.fleet.query as query_cli

    sent = []
    monkeypatch.setattr(query_cli.runtime, "query", lambda expr, port, **kw: sent.append(expr))
    monkeypatch.setattr(query_cli, "_proc_port", lambda proc, base: 6052)
    result = _run(monkeypatch, "query", *argv, "--servers", "hdb")
    assert result.exit_code == 2, result.output
    assert "--servers is the gateway's routing" in log_text()
    assert sent == []


def test_an_output_path_that_cannot_be_written_is_refused(monkeypatch, tmp_path, log_text):
    """CLI2-20: --output into a missing directory was a traceback."""
    from uqs.attach import receiver_contract

    contract = SimpleNamespace(text=lambda: "{}", identity="c1", dataset="d")
    monkeypatch.setattr(receiver_contract, "export", lambda paths, worker: contract)
    bad = tmp_path / "missing" / "c.json"
    argv = ["job", "attachment", "contract", "export", "w", "--output", str(bad)]
    result = _run(monkeypatch, *argv)
    assert result.exit_code == 1
    assert result.exception is None or isinstance(result.exception, SystemExit)
    assert f"cannot write {bad}" in log_text()

    import uqs.cli.fleet.activity as activity_cli

    monkeypatch.setattr(activity_cli, "_read", lambda db, q, most: (tmp_path, [], 0))
    result = _run(monkeypatch, "activity", "export", "--format", "jsonl", "--output", str(bad))
    assert result.exit_code == 1, result.output
    assert result.exception is None or isinstance(result.exception, SystemExit)


@pytest.mark.parametrize(
    ("argv", "empty", "known"),
    [
        (
            ["job", "attachment", "contract", "list", "--attachment", "pb-uat"],
            ("uqs.cli.connector.receiver_contract", "receiver_contract.records"),
            "worker",
        ),
        (["segment", "list"], ("uqs.cli.segment.segment", "segments.listing"), "config_id"),
    ],
)
def test_an_unknown_sort_is_refused_on_these_empty_listings_too(
    monkeypatch, log_text, argv, empty, known
):
    """CLI2-15 (#3239): listings that learned their columns from their rows still
    accepted any --sort when they had none."""
    import importlib

    module = importlib.import_module(empty[0])
    owner, name = empty[1].split(".")
    monkeypatch.setattr(getattr(module, owner), name, lambda *a, **kw: [])
    monkeypatch.setattr("uqs.attach.config.load", lambda *a, **kw: None)  # pb-uat is a stand-in
    result = _run(monkeypatch, *argv, "--sort", "bogus")
    assert result.exit_code == 2, result.output
    assert "cannot sort by 'bogus'" in log_text()
    assert _run(monkeypatch, *argv, "--sort", known).exit_code == 0


def test_every_listing_names_its_columns_or_says_why_not():
    """CLI2-15 (#3239): a `_sorted_items` call without `columns` cannot refuse an
    unknown --sort on an empty listing. Each one left says why."""
    import ast
    from pathlib import Path

    import uqs.cli

    reasons = {
        # events are whatever the frontend's audit recorded: no fixed set of keys
        "fleet/activity.py",
        # status adds columns per option (graph, Responds, Batches): no one fixed set
        "summary/summary_table.py",
    }
    cli = Path(uqs.cli.__file__).parent
    bare = set()
    for path in cli.rglob("*.py"):
        for node in ast.walk(ast.parse(path.read_text())):
            if (
                isinstance(node, ast.Call)
                and getattr(node.func, "id", None) == "_sorted_items"
                and len(node.args) < 4
                and not any(k.arg == "columns" for k in node.keywords)
            ):
                bare.add(path.relative_to(cli).as_posix())
    assert bare == reasons
