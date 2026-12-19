"""`uqs job`, `deploy`, `target` and `status` edges a bug hunt found (#3248): a flag
accepted and ignored, a refusal that named the wrong thing, a message that read one
case as another. Each test fails on the code before its fix.

Nothing here starts, stops or reaches a process: every launcher, ssh and q is
replaced, and every file written is under tmp_path.
"""

from __future__ import annotations

import json
from contextlib import contextmanager
from datetime import UTC, datetime
from pathlib import Path
from types import SimpleNamespace

import pytest
import typer
from rich.console import Console
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.common import sorting
from uqs.cli.common.shared import app
from uqs.cli.job import gaps as gaps_cli
from uqs.cli.job import remove as cli_remove
from uqs.cli.job import runs as cli_runs
from uqs.cli.job import stream as cli_stream
from uqs.cli.summary.summary_table import exported
from uqs.cli.target import target as cli_target
from uqs.deploy import build_checks, history, inspection, targets
from uqs.deploy.artifact import ReleaseError
from uqs.deploy.config import DeployError
from uqs.model.pipeline import PipelineKind
from uqs.paths import UqsError, default_paths
from uqs.scaffold.remove import Removal
from uqs.stack import alive, probe, stopping, stream_preview

runner = CliRunner()


def _json_help(*words: str) -> str:
    """The --json option's help of `uqs WORDS...`: the document it promises."""
    command = typer.main.get_command(app)
    for word in words:
        command = command.commands[word]  # ty: ignore[unresolved-attribute]
    (option,) = [p for p in command.params if p.name == "as_json"]
    return str(getattr(option, "help", ""))


@pytest.mark.parametrize(
    ("words", "shape"),
    [
        (("job", "runs", "list"), "{run_id, worker,"),
        (("job", "runs", "show"), '{"run": {run_id, worker,'),
        (("job", "gaps"), '"refills": [{worker,'),
        (("job", "receiver", "stop"), '"stopped": [{worker,'),
    ],
)
def test_json_help_names_the_key_the_document_has(words, shape):
    """CLIB-1: the help said `job` where each document's rows carry `worker`."""
    assert shape in _json_help(*words)


# ------------------------------------------------------------- job preview


def test_a_sampled_value_that_looks_like_markup_is_printed_literally(monkeypatch):
    """CLIB-2: a sampled `[/]` was read as a closing tag - a MarkupError, no preview."""
    answer = {"mode": "next_page", "state": "previewed", "live": "live", "cursor": None,
              "next_cursor": "2026.01.01", "advances": True, "fetched": 1,
              "rows": {"deals": 1}, "sample": {"deals": [{"sym": "[/]", "note": "[b]x"}]},
              "failures": []}  # fmt: skip
    monkeypatch.setattr(cli_stream.stream_preview, "preview", lambda *a, **kw: answer)
    result = runner.invoke(cli.app, ["job", "preview", "demo_deals_feed"])
    assert result.exit_code == 0, result.exception
    assert "[/]" in result.output and "[b]x" in result.output


def test_previewing_a_bounded_worker_says_it_is_one():
    """ERRMSG-17: a worker `uqs job list` lists was "no streaming job - uqs job list names
    them"."""
    with pytest.raises(UqsError, match=r"^demo_deals_backfill is a bounded worker: .*--mode plan"):
        stream_preview.preview(default_paths(), "demo_deals_backfill")


# ------------------------------------------------------------ deploy history


@pytest.fixture
def recorded(tmp_path, monkeypatch) -> Path:
    """A history of two pushes from this machine, and no declared target."""
    path = tmp_path / "deploy_history.json"
    monkeypatch.setenv(history.HISTORY_ENV, str(path))
    monkeypatch.setenv(targets.DECLARATION_ENV, str(tmp_path / "none.toml"))
    common = {"dest": "/srv/uqf", "status": "ok", "stage": None}
    path.write_text(
        json.dumps(
            {
                "deployments": [
                    {
                        **common,
                        "at": "2026-09-02 10:00:00",
                        "target": "uat",
                        "ssh": "svc@uat.example",
                        "release": "r2",
                        "profile": "[core]",
                    },
                    {
                        **common,
                        "at": "2026-09-01 10:00:00",
                        "target": "prod",
                        "ssh": "svc@prod.example",
                        "release": "r1",
                        "profile": "essential",
                    },
                ]
            }
        )  # fmt: skip
    )
    return path


def test_history_prints_a_bracketed_value_rather_than_reading_it_as_markup(recorded):
    """CLIB-2: a `[core]` profile came out blank."""
    result = runner.invoke(cli.app, ["deploy", "history"])
    assert result.exit_code == 0, result.output
    assert "[core]" in result.output


def test_history_sorts_by_the_column_titles_it_shows(recorded):
    """CLIB-3: `--sort when` and `--sort server` were refused as no such column."""
    for title in ("when", "server"):
        result = runner.invoke(cli.app, ["deploy", "history", "--sort", title, "--json"])
        assert result.exit_code == 0, result.output
        assert [d["release"] for d in json.loads(result.output)["deployments"]] == ["r1", "r2"]


def test_a_title_is_matched_only_where_the_rows_hold_its_key():
    rows = [{"at": "2", "ssh": "b"}, {"at": "1", "ssh": "a"}]
    assert sorting._sorted_items(rows, "when", False, titles={"when": "at"})[0]["at"] == "1"


def test_history_of_a_word_that_is_no_target_is_refused(recorded, log_text):
    """CLIB-9: a typo read as "no deployments recorded", exit 0."""
    result = runner.invoke(cli.app, ["deploy", "history", "uta"])
    assert result.exit_code == 1, result.output  # cli.md: an unknown target is refused, 1
    assert "'uta' is no target or server" in log_text() and "prod, prod.example" in log_text()
    assert runner.invoke(cli.app, ["deploy", "history", "uat.example"]).exit_code == 0
    # a host is the machine however spelled, as `uqs --target` reads it
    shown = runner.invoke(cli.app, ["deploy", "history", "UAT.Example", "--json"])
    assert shown.exit_code == 0 and [
        d["release"] for d in json.loads(shown.output)["deployments"]
    ] == ["r2"]


def test_two_ports_on_one_host_are_two_servers_in_history():
    from uqs.cli.deploy.deploy_history import _same_host

    assert _same_host("ssh://deploy@LOCALHOST:2223", "deploy@localhost:2223")
    assert _same_host("localhost", "svc@localhost:22")  # no port is 22
    assert not _same_host("ssh://deploy@localhost:2223", "deploy@localhost:2222")


# --------------------------------------------------------------- deploy build


def test_a_dry_run_build_checks_kfk_home(monkeypatch, tmp_path):
    """CLIB-4: `deploy build --dry-run --kfk-home DIR` passed a DIR the build refuses."""
    monkeypatch.setattr(build_checks, "composition_members", lambda *a: [])
    with pytest.raises(ReleaseError, match="--kfk-home .* is not a directory"):
        build_checks.checked(tmp_path, "uqf", kafka_home=tmp_path / "missing")


@pytest.mark.parametrize(
    ("argv", "message"),
    [
        (["torq", "--python", "3.12"], "--python and --arch are for python, not torq"),
        (["q", "--arch", "aarch64"], "--python and --arch are for python, not q"),
        (["python", "--python", "three", "--dry-run"], "must be major.minor"),
    ],
)
def test_component_build_refuses_what_its_build_would_not_use(log_text, argv, message):
    """CLIB-7: --python and --arch were taken for torq and q, a malformed --python by a dry run."""
    result = runner.invoke(cli.app, ["deploy", "component", "build", *argv, "--dry-run"])
    assert result.exit_code == 2, result.output
    assert message in log_text()


def test_status_refuses_a_health_timeout_by_its_own_name(monkeypatch):
    """CLIB-13: `--health-timeout 0` was refused as --verify-timeout."""
    monkeypatch.setattr("sys.argv", ["uqs", "deploy", "status", "--json"])
    args = ["deploy", "status", "--ssh", "h", "--dest", "/d", "--health-timeout", "0", "--json"]
    result = runner.invoke(cli.app, args)
    assert result.exit_code == 2, result.output
    assert "--health-timeout must be positive" in json.loads(result.output)["error"]


def test_a_target_named_twice_is_refused(tmp_path, monkeypatch):
    """CLIB-18: `deploy push ART a a` pushed to a twice."""
    monkeypatch.setenv(targets.DECLARATION_ENV, str(tmp_path / "t.toml"))
    (tmp_path / "t.toml").write_text('[targets.a]\nssh = "h"\ndest = "/d"\nprofile = "p"\n')
    with pytest.raises(DeployError, match="target a is named twice"):
        targets.configs("a,a", "x", {}, True, tmp_path)


def test_two_targets_on_one_server_and_directory_are_refused(monkeypatch):
    """CLIB-18: two targets for one server and dest each installed the release."""
    monkeypatch.setattr(inspection, "refuse_deploy", lambda *a, **kw: None)
    cfgs = [SimpleNamespace(target=t, ssh="svc@h", dest="/d") for t in ("a", "b")]
    with pytest.raises(DeployError, match="targets a and b both deploy to svc@h:/d"):
        inspection.refuse_push(Path("."), cfgs, dry_run=True)


def test_a_label_key_holding_a_dot_is_refused(log_text):
    """CLIB-10: `--label a.b=c` was saved, and `target set labels.a.b` split it again."""
    with pytest.raises(typer.Exit):
        cli_target._labels(["a.b=c"])
    assert "a key holds no '.'" in log_text()
    assert cli_target._labels(["tier=uat"]) == {"tier": "uat"}


# ------------------------------------------------------------- uqs status


def test_status_export_is_text_without_its_internal_column():
    """CLIB-12: --export wrote markup, the graph cells' wrapping, and PortSource."""
    row = {"Process": "rdb1", "Port": "[dim]6012[/]", "Inputs": "quote,\ntrade",
           "PortSource": "configured", "PID": "7"}  # fmt: skip
    plain = {"Process": "rdb1", "Port": "6012", "Inputs": "quote, trade", "PID": "7"}
    assert exported(row) == plain


def test_a_probe_timeout_of_zero_skips_the_probe_and_reports_no_one_silent():
    """CLIB-15: `--probe-timeout 0` ("skips the probe") reported every up process as silent."""
    rows = [{"Process": "rdb1", "Status": "up", "Port": "6012"}]
    assert probe.attach_probe_column(rows, 0, None) == []
    assert rows[0]["Responds"] == "-"


def test_a_stop_dry_run_leaves_out_a_named_process_that_is_down(monkeypatch):
    """CLIB-16: "would stop" listed processes that were not running."""
    monkeypatch.setattr(stopping.stack_procs, "assert_known_procnames", lambda *_a: None)
    monkeypatch.setattr(alive, "stoppable", lambda *_a, **_k: ({"rdb1": [7], "tp1": []}, {}))
    assert stopping.would_stop(default_paths(), "rdb1 tp1") == ["rdb1"]


# ----------------------------------------------------------------- job remove


def test_remove_replans_under_the_tree_lock_so_a_concurrent_append_is_kept(tmp_path, monkeypatch):
    """CLIB-6: the plan held profiles.py's whole new text from before the prompt, and
    writing it back dropped the lines another `uqs job new` appended meanwhile."""
    profiles = tmp_path / "profiles.py"
    profiles.write_text("A\nOLDJOB\n")
    held: list[bool] = []

    def plan(root, name, force=False):
        kept = profiles.read_text().replace("OLDJOB\n", "")
        return Removal(name, rewrites={Path("profiles.py"): kept})

    def confirm(*_a, **_k):
        profiles.write_text(profiles.read_text() + "NEWJOB\n")  # the other run, while asked

    @contextmanager
    def lock(_root):
        held.append(True)
        yield

    monkeypatch.setattr(cli_remove, "_paths", lambda: SimpleNamespace(repo_root=tmp_path))
    monkeypatch.setattr(cli_remove, "plan_removal", plan)
    monkeypatch.setattr(cli_remove.safety, "confirm", confirm)
    monkeypatch.setattr(cli_remove, "tree_lock", lock)
    monkeypatch.setattr(cli_remove, "report_regeneration", lambda _root: True)
    result = runner.invoke(cli.app, ["job", "remove", "oldjob"])
    assert result.exit_code == 0, result.output
    assert profiles.read_text() == "A\nNEWJOB\n"
    assert held == [True]


# ------------------------------------------------------------------- job runs


def test_auditing_a_bundled_workers_dataset_is_not_refused(monkeypatch):
    """CLIB-20: a dataset an installed bundle's worker fills read as filled by none - the
    generated list is the core tree's."""
    bundled = SimpleNamespace(kind=PipelineKind.BACKFILL, dataset="bundled_measure")
    monkeypatch.setattr("uqs.model.declarations.read_declarations", lambda _root: [bundled])
    monkeypatch.setattr(cli_runs.stack_runs, "audit", lambda *a, **kw: [])
    result = runner.invoke(cli.app, ["job", "runs", "audit", "bundled_measure", "--date",
                                     "2026-09-13"])  # fmt: skip
    assert result.exit_code == 0, result.output
    assert "no facts for that window" in result.output


# ------------------------------------------------------------------- job gaps


@pytest.mark.parametrize("separator", ["T", "D"])
def test_a_gap_today_is_not_refillable_however_q_spells_the_time(separator):
    """TWINS-6: PeachQ spells a ledger time with `D`, which sorts before `T` - so today's
    gap read as before midnight and a refill of today was offered."""
    today = datetime(2026, 9, 13, tzinfo=UTC)  # when the plant's day began (#3516)
    hole = {"range_from": f"2026-09-13{separator}10:20:00.000000000",
            "range_to": f"2026-09-13{separator}11:00:00.000000000"}  # fmt: skip
    assert gaps_cli.refillable([hole], today) == ([], True)
    across = {"range_from": f"2026-09-12{separator}23:00:00.000000000",
              "range_to": f"2026-09-13{separator}01:00:00.000000000"}  # fmt: skip
    kept, cut = gaps_cli.refillable([across], today)
    assert cut and kept[0]["range_to"] == "2026-09-13T00:00:00.000000000"


def test_next_steps_say_what_the_responds_column_shows():
    """CLIB-11: they said to look for "Responds: yes"; the column shows a round trip."""
    from uqs.cli.job import install as cli_install

    console = Console(record=True, width=200)
    console.print(cli_install._next_steps([], []))
    text = console.export_text()
    assert "Responds: yes" not in text and "round trip in ms" in text


# ------------------------------------------------------------- third hunt (#3396)


def test_a_markup_cursor_is_printed_literally(monkeypatch):
    """CLIB3-15: CLIB-2 escaped the samples but not the cursors - `[/x]` raised a
    MarkupError and `[bold]` was eaten."""
    answer = {"mode": "next_page", "state": "previewed", "live": "live",
              "cursor": {"ts": "2026.01.01D00:00", "id": "[/x]"},
              "next_cursor": {"ts": "2026.01.01D00:01", "id": "[bold]B7"}, "advances": True,
              "fetched": 1, "rows": {"t": 1}, "sample": {"t": [{"a": 1}]},
              "failures": []}  # fmt: skip
    monkeypatch.setattr(cli_stream.stream_preview, "preview", lambda *a, **kw: answer)
    result = runner.invoke(cli.app, ["job", "preview", "demo_deals_feed"])
    assert result.exit_code == 0, result.exception
    assert "id=[/x]" in result.output and "id=[bold]B7" in result.output


def test_reverse_keeps_the_empty_cells_last():
    """CLIB3-10: the help says empty cells last; --reverse put them first."""
    rows = [{"Port": "5010"}, {"Port": ""}, {"Port": "900"}]
    assert [r["Port"] for r in sorting._sorted_items(rows, "Port", True)] == ["5010", "900", ""]
    assert [r["Port"] for r in sorting._sorted_items(rows, "Port", False)] == ["900", "5010", ""]


def test_responds_sorts_by_its_round_trip():
    """CLIB3-11: the cells are "3ms"/"105ms"/"timeout", sorted as text: 105ms < 12ms < 3ms.
    An outcome that is no round trip is the slowest; "-" (not asked) is empty."""
    rows = [{"Responds": c} for c in ("-", "105ms", "12ms", "3ms", "timeout")]
    keys = {"Responds": probe.sort_key}
    ordered = [r["Responds"] for r in sorting._sorted_items(rows, "Responds", False, keys=keys)]
    assert ordered == ["3ms", "12ms", "105ms", "timeout", "-"]
    backwards = sorting._sorted_items(rows, "Responds", True, keys=keys)
    assert [r["Responds"] for r in backwards] == ["timeout", "105ms", "12ms", "3ms", "-"]


def test_columns_takes_the_json_key_spelling_sort_takes():
    """CLIB3-12: `--sort depends_on` worked, `--columns depends_on` was refused."""
    from uqs.cli.summary.summary_columns import resolve_columns, resolve_sort_column

    title = resolve_sort_column("depends_on")
    assert title is not None and resolve_columns("Process,depends_on") == ["Process", title]
