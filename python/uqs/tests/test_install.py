"""Tests for `uqs job install` (stack/install.py, cli/job/install.py).

Every test builds a fake repository root and a sidecar under tmp_path, so
nothing here writes into this tree; the CLI tests patch `_paths` to point at
the fake root and the derived-file regeneration to a no-op, because that runs
the real generators over the whole tree.
"""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs import paths as stack_paths
from uqs.cli.job import install as cli_install
from uqs.cli.job import regenerate
from uqs.cli.job.regenerate import _DERIVED, _WITH_Q
from uqs.paths import SOURCE_DIR, STREAM_DIR, WORKER_DIR, UqsError
from uqs.stack import install
from uqs.stack.install import Kind, Mode, Status

SOURCE = "source_name:`acme\n.qetl.source.define[source_name;`columns!enlist `time];\n"
WORKER = (
    ".qetl.job.bounded.define[`acme_backfill;`source`outputs`width!(`acme;enlist `acme_tape;1D)];\n"
)
STREAM = (
    ".qetl.job.stream.define[`acme_spread;"
    "`procname`subscribe_to`outputs!(`acme_spread1;enlist `quote;enlist `acme_spread)];\n"
)


@pytest.fixture
def repo(tmp_path: Path, plant_tree) -> Path:
    root = tmp_path / "repo"
    for directory in (SOURCE_DIR, WORKER_DIR, STREAM_DIR):
        (root / directory).mkdir(parents=True)
    (root / STREAM_DIR / "quotes.q").write_text(
        ".qetl.job.stream.define[`quotes;`procname`outputs!(`quotes1;enlist `quote)];\n"
    )
    plant_tree(root, "quote:([]time:`timestamp$();sym:`symbol$())\n")
    return root


@pytest.fixture
def sidecar(tmp_path: Path) -> Path:
    side = tmp_path / "sidecars"
    (side / "feeds").mkdir(parents=True)
    (side / "feeds" / "acme.q").write_text(SOURCE)
    (side / "acme_backfill.q").write_text(WORKER)
    (side / "acme_spread.q").write_text(STREAM)
    (side / "test_acme.q").write_text("/ a test\n")
    (side / "util.q").write_text("/ helpers, no declaration\n")
    return side


def _by_name(items: list[install.Item]) -> dict[str, install.Item]:
    return {i.source.name: i for i in items}


def test_classify_reads_the_declaration_not_the_filename() -> None:
    assert install.classify(SOURCE) == ({Kind.SOURCE}, ())
    assert install.classify(WORKER) == ({Kind.WORKER}, ("acme_backfill",))
    assert install.classify(STREAM) == ({Kind.STREAMING}, ("acme_spread",))
    # A commented-out call declares nothing.
    assert install.classify("/ .qetl.source.define[x;y]\n") == (set(), ())


def test_plan_places_each_file_by_kind(sidecar: Path, repo: Path) -> None:
    items = _by_name(install.plan(sidecar, repo))
    assert items["acme.q"].destination == repo / SOURCE_DIR / "acme.q"
    assert items["acme_backfill.q"].destination == repo / WORKER_DIR / "acme_backfill.q"
    assert items["acme_spread.q"].destination == repo / STREAM_DIR / "acme_spread.q"
    assert {items[n].status for n in ("acme.q", "acme_backfill.q", "acme_spread.q")} == {Status.NEW}
    assert items["test_acme.q"].status is Status.SKIPPED
    assert "q test" in items["test_acme.q"].reason
    assert items["util.q"].status is Status.SKIPPED
    assert "declares no" in items["util.q"].reason


def test_plan_refuses_a_file_of_two_kinds(sidecar: Path, repo: Path) -> None:
    (sidecar / "both.q").write_text(SOURCE + WORKER.replace("acme_backfill", "both_backfill"))
    item = _by_name(install.plan(sidecar, repo))["both.q"]
    assert item.status is Status.SKIPPED
    assert "one kind per file" in item.reason


def test_a_damaged_declaration_is_refused_naming_its_file(sidecar: Path, repo: Path) -> None:
    """A sidecar file with an unclosed declaration call was refused only as
    "unterminated declaration call", naming none of the files (#3398)."""
    damaged = sidecar / "b_src.q"
    damaged.write_text(".qetl.job.bounded.define[`b_backfill;\n")
    with pytest.raises(UqsError, match=rf"^{damaged}: unterminated declaration call"):
        install.plan(sidecar, repo)
    damaged.unlink()
    (repo / STREAM_DIR / "broken.q").write_text(".qetl.job.stream.define[`broken;\n")
    with pytest.raises(UqsError, match=r"broken\.q: unterminated declaration call"):
        install.plan(sidecar, repo)


def test_plan_refuses_a_name_the_tree_already_declares(sidecar: Path, repo: Path) -> None:
    (sidecar / "quotes_again.q").write_text(STREAM.replace("acme_spread", "quotes"))
    item = _by_name(install.plan(sidecar, repo))["quotes_again.q"]
    assert item.status is Status.SKIPPED
    assert "already declared by" in item.reason


def test_plan_refuses_two_sidecar_files_with_one_name(sidecar: Path, repo: Path) -> None:
    (sidecar / "more").mkdir()
    (sidecar / "more" / "acme_spread.q").write_text(STREAM.replace("acme_spread;", "other;"))
    items = [i for i in install.plan(sidecar, repo) if i.source.name == "acme_spread.q"]
    assert [i.status for i in items] == [Status.NEW, Status.SKIPPED]
    assert "same filename" in items[1].reason


def test_plan_refuses_two_sidecar_files_declaring_one_job(sidecar: Path, repo: Path) -> None:
    """Two files, one job name: both planned new left a tree that will not
    load. The second is skipped, naming the first (#3173)."""
    (sidecar / "more").mkdir()
    (sidecar / "more" / "acme_spread_two.q").write_text(STREAM)
    items = _by_name(install.plan(sidecar, repo))
    assert items["acme_spread.q"].status is Status.NEW
    assert items["acme_spread_two.q"].status is Status.SKIPPED
    assert items["acme_spread_two.q"].reason == "`acme_spread is also declared by acme_spread.q"


def test_copy_then_same_then_conflict(sidecar: Path, repo: Path) -> None:
    item = _by_name(install.plan(sidecar, repo))["acme_spread.q"]
    install.install(item, Mode.COPY)
    dest = repo / STREAM_DIR / "acme_spread.q"
    assert dest.read_text() == STREAM and not dest.is_symlink()
    assert _by_name(install.plan(sidecar, repo))["acme_spread.q"].status is Status.SAME

    (sidecar / "acme_spread.q").write_text(STREAM + "/ changed\n")
    conflict = _by_name(install.plan(sidecar, repo))["acme_spread.q"]
    assert conflict.status is Status.CONFLICT
    with pytest.raises(FileExistsError):
        install.install(conflict, Mode.COPY)
    install.install(conflict, Mode.COPY, overwrite=True)
    assert dest.read_text().endswith("/ changed\n")


def test_symlink_points_at_the_sidecar(sidecar: Path, repo: Path) -> None:
    item = _by_name(install.plan(sidecar, repo))["acme.q"]
    install.install(item, Mode.SYMLINK)
    dest = repo / SOURCE_DIR / "acme.q"
    assert dest.is_symlink() and dest.resolve() == (sidecar / "feeds" / "acme.q").resolve()
    assert _by_name(install.plan(sidecar, repo))["acme.q"].status is Status.SAME


def test_skipped_is_not_installable(sidecar: Path, repo: Path) -> None:
    with pytest.raises(ValueError, match="not installable"):
        install.install(_by_name(install.plan(sidecar, repo))["util.q"], Mode.COPY)


# ------------------------------------------------------------------ the CLI


@pytest.fixture
def cli_repo(repo: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    monkeypatch.setattr(cli_install, "_paths", lambda: stack_paths.paths_for_root(repo))
    monkeypatch.setattr(cli_install, "report_regeneration", lambda _root: True)
    return repo


def _run(*args: str, stdin: str = "") -> tuple[int, str]:
    result = CliRunner().invoke(cli.app, ["job", "install", *args], input=stdin)
    return result.exit_code, result.output


def test_cli_dry_run_writes_nothing(sidecar: Path, cli_repo: Path) -> None:
    code, out = _run(str(sidecar), "--dry-run")
    assert code == 0, out
    assert "dry run: nothing was changed" in out
    assert not (cli_repo / STREAM_DIR / "acme_spread.q").exists()


def test_cli_yes_needs_a_mode(sidecar: Path, cli_repo: Path) -> None:
    code, _out = _run(str(sidecar), "--yes")
    assert code == 2, "a usage error (#1885)"
    assert not (cli_repo / STREAM_DIR / "acme_spread.q").exists()


def test_cli_wizard_asks_the_mode(sidecar: Path, cli_repo: Path, terminal) -> None:
    code, out = _run(str(sidecar), stdin="symlink\ny\n")
    assert code == 0, out
    assert (cli_repo / WORKER_DIR / "acme_backfill.q").is_symlink()
    assert "Next steps" in out
    assert "uqs start acme_spread1" in out
    assert "uqs job backfill acme_backfill" in out
    # Neither table is defined in the fake plant, and both are reported.
    assert "acme_spread publishes acme_spread" in out
    assert "acme_backfill fills acme_tape" in out


def test_cli_declining_installs_nothing(sidecar: Path, cli_repo: Path, terminal) -> None:
    code, _out = _run(str(sidecar), stdin="copy\nn\n")
    assert code == 1
    assert not (cli_repo / SOURCE_DIR / "acme.q").exists()


def test_cli_yes_answers_the_replace_question_yes(sidecar: Path, cli_repo: Path) -> None:
    """#3088 item 40: --yes answered "Replace it?" no, so uqs-mcp's confirm=true kept
    every differing file without a word. --yes is yes, as on every other command."""
    dest = cli_repo / STREAM_DIR / "acme_spread.q"
    dest.write_text("/ the tree's own version\n")
    code, out = _run(str(sidecar), "--copy", "--yes")
    assert code == 0, out
    assert dest.read_text() == STREAM
    assert (cli_repo / SOURCE_DIR / "acme.q").is_file()


def test_cli_overwrite_replaces_without_asking_each(sidecar: Path, cli_repo: Path, terminal):
    dest = cli_repo / STREAM_DIR / "acme_spread.q"
    dest.write_text("/ the tree's own version\n")
    code, out = _run(str(sidecar), "--copy", "--overwrite", stdin="y\n")
    assert code == 0, out
    assert dest.read_text() == STREAM


def test_cli_asks_before_replacing(sidecar: Path, cli_repo: Path, terminal) -> None:
    dest = cli_repo / STREAM_DIR / "acme_spread.q"
    dest.write_text("/ the tree's own version\n")
    code, out = _run(str(sidecar), "--copy", stdin="y\ny\n")
    assert code == 0, out
    assert dest.read_text() == STREAM


def test_cli_second_run_has_nothing_to_do(sidecar: Path, cli_repo: Path) -> None:
    assert _run(str(sidecar), "--copy", "--yes")[0] == 0
    code, out = _run(str(sidecar), "--copy", "--yes")
    assert code == 0
    assert "Nothing to install" in out


# --- queries `--trace` can see: a requirement for what is installed ----------

DIRECT_SOURCE = (
    "source_name:`acme\n"
    "query:{[h;a;b] h({[x;y] select from t where time within (x;y)};a;b)}\n"
    ".qetl.source.define[source_name;`columns`query!(enlist `time;query)];\n"
)
DIRECT_POLL = (
    "fetch:{[c] h({[c] select from t where time>c};c)}\n"
    ".qetl.job.stream.define[`acme_poll;`procname`outputs`period`poll!"
    "(`acme_poll1;enlist `quote;1s;`fetch`normalize`next_cursor!(fetch;{x};{x}))];\n"
)


def test_cli_refuses_a_backfill_source_whose_query_trace_cannot_see(
    sidecar: Path, cli_repo: Path
) -> None:
    (sidecar / "feeds" / "acme.q").write_text(DIRECT_SOURCE)
    code, out = _run(str(sidecar), "--copy", "--yes")
    assert code == 1, out
    assert "refused" in out and "acme.q:2" in out and ".qetl.source.ipc[" in out
    assert not (cli_repo / SOURCE_DIR / "acme.q").exists(), "nothing is installed"
    assert not (cli_repo / STREAM_DIR / "acme_spread.q").exists(), "not even the clean files"


def test_cli_refuses_a_polling_feed_whose_query_trace_cannot_see(
    sidecar: Path, cli_repo: Path
) -> None:
    (sidecar / "acme_poll.q").write_text(DIRECT_POLL)
    code, out = _run(str(sidecar), "--dry-run")
    assert code == 1, "a dry run says it would be refused"
    assert "acme_poll.q:1" in out and ".qetl.source.ipc_call" in out


def test_cli_installs_a_direct_line_that_says_why(sidecar: Path, cli_repo: Path) -> None:
    exempt = DIRECT_SOURCE.replace(";a;b)}", ";a;b)}  / untraced: the source logs its own")
    (sidecar / "feeds" / "acme.q").write_text(exempt)
    code, out = _run(str(sidecar), "--copy", "--yes")
    assert code == 0, out
    assert (cli_repo / SOURCE_DIR / "acme.q").exists()


def test_cli_exits_non_zero_when_a_file_fails_to_copy(
    sidecar: Path, cli_repo: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """#2839: one file copied, one refused by the filesystem - and the install
    printed "Next steps: check it is up and running" and exited 0."""
    real = install.install

    def refuse_streaming(item: install.Item, mode: Mode, overwrite: bool = False) -> None:
        if item.kind is Kind.STREAMING:
            raise PermissionError(13, "Permission denied", str(item.destination))
        real(item, mode, overwrite=overwrite)

    monkeypatch.setattr(cli_install.stack_install, "install", refuse_streaming)
    code, out = _run(str(sidecar), "--copy", "--yes")
    assert code == 1, out
    assert "✗ acme_spread.q" in out and "install incomplete" in out
    assert "Next steps" not in out


def test_cli_exits_non_zero_when_a_regeneration_fails(
    sidecar: Path, cli_repo: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """#2839: as the bundle installer does."""
    monkeypatch.setattr(cli_install, "report_regeneration", lambda _root: False)
    code, out = _run(str(sidecar), "--copy", "--yes")
    assert code == 1, out
    assert "Next steps" not in out


def test_cli_regenerates_every_derived_target_as_job_new_does(
    sidecar: Path, repo: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """#2922: install regenerated plant-schema and operational-docs only, then
    said to commit "derived files included" while q-facts and the contract
    surface were stale - the q-backed targets must run too."""
    ran: list[str] = []

    def runs(targets: tuple[tuple[str, ...], ...]):
        def run(_root: Path) -> list[subprocess.CompletedProcess[str]]:
            ran.extend(t[-1] for t in targets)
            return [subprocess.CompletedProcess([], 0, "", "")] * len(targets)

        return run

    monkeypatch.setattr(cli_install, "_paths", lambda: stack_paths.paths_for_root(repo))
    monkeypatch.setattr(regenerate, "_regenerate_derived", runs(_DERIVED))
    monkeypatch.setattr(regenerate, "_regenerate_with_q", runs(_WITH_Q))
    code, out = _run(str(sidecar), "--copy", "--yes")
    assert code == 0, out
    assert ran == [t[-1] for t in (*_DERIVED, *_WITH_Q)]
    assert "q-facts" in out and "contract-surface" in out
    assert "Next steps" in out


def test_cli_next_steps_name_a_profile_for_a_standing_process_in_none(
    sidecar: Path, cli_repo: Path
) -> None:
    """#2947: a plain install left its streaming process in no profile and with
    no exemption, which test_profiles fails on, and its next steps never said
    so - the note `uqs job new` gives for the same state."""
    code, out = _run(str(sidecar), "--copy", "--yes")
    assert code == 0, out
    flat = " ".join(out.split())
    assert "Put acme_spread1 in a profile, or exempt it" in flat
    assert "UNPROFILED" in flat


def test_cli_next_steps_leave_out_a_process_already_exempt(
    sidecar: Path, cli_repo: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    from uqs.model import unprofiled

    monkeypatch.setitem(unprofiled.UNPROFILED, "acme_spread1", "a test double")
    code, out = _run(str(sidecar), "--copy", "--yes")
    assert code == 0, out
    assert "Put acme_spread1 in a profile" not in " ".join(out.split())


# --- #3241 -------------------------------------------------------------------


def test_copy_over_a_symlink_is_a_conflict_and_replaces_it(sidecar: Path, repo: Path) -> None:
    """A link left by --link was "already installed" to --copy and kept, so
    the tree stayed live on the sidecar after the operator asked for a snapshot."""
    worker = _by_name(install.plan(sidecar, repo))["acme_backfill.q"]
    install.install(worker, Mode.SYMLINK)
    assert _by_name(install.plan(sidecar, repo))["acme_backfill.q"].status is Status.SAME
    worker = _by_name(install.plan(sidecar, repo, Mode.COPY))["acme_backfill.q"]
    assert worker.status is Status.CONFLICT
    install.install(worker, Mode.COPY, overwrite=True)
    assert worker.destination is not None and not worker.destination.is_symlink()
    assert worker.destination.read_text() == WORKER


def test_cli_copy_replaces_an_earlier_link(sidecar: Path, cli_repo: Path) -> None:
    assert _run(str(sidecar), "--link", "--yes")[0] == 0
    code, out = _run(str(sidecar), "--copy", "--yes")
    assert code == 0, out
    assert not (cli_repo / WORKER_DIR / "acme_backfill.q").is_symlink()


def test_cli_refuses_a_source_the_tree_defines_under_another_filename(
    sidecar: Path, cli_repo: Path, log_text
) -> None:
    """Sources are not parsed for names, so one redefining a tree source under
    another filename was planned "new" and copied; q kept whichever loaded last."""
    (cli_repo / SOURCE_DIR / "core_acme.q").write_text(".qpipe.source.acme.source_name:`acme\n")
    (sidecar / "feeds" / "acme.q").write_text(".qpipe.source.acme.source_name:`acme\n" + SOURCE)
    for args in (("--dry-run",), ("--copy", "--yes")):
        code, out = _run(str(sidecar), *args)
        assert code == 1, out
        assert "source acme is defined by both" in log_text()
    assert not (cli_repo / SOURCE_DIR / "acme.q").exists()


# --- #3248: a dry run refuses as the run does, and says why nothing is to do ---


def test_cli_yes_needs_a_mode_on_a_dry_run_too(sidecar: Path, cli_repo: Path) -> None:
    """CLIB-17: `--yes --dry-run` passed where the real run refuses."""
    code, _out = _run(str(sidecar), "--yes", "--dry-run")
    assert code == 2, "the real run's usage error"


def test_cli_a_folder_with_no_job_file_says_so(tmp_path: Path, cli_repo: Path) -> None:
    """ERRMSG-3: every file skipped read as "every job file is already in place"."""
    side = tmp_path / "helpers"
    side.mkdir()
    (side / "util.q").write_text("/ helpers, no declaration\n")
    code, out = _run(str(side), "--copy", "--yes")
    assert code == 0, out
    assert "already in place" not in out and "no job file in that folder" in out


def test_cli_a_dry_run_with_nothing_to_install_does_not_say_run_it_again(
    tmp_path: Path, cli_repo: Path
) -> None:
    """ERRMSG3-6: "Nothing to install" then "Run it again without --dry-run"."""
    side = tmp_path / "helpers"
    side.mkdir()
    (side / "util.q").write_text("/ helpers, no declaration\n")
    code, out = _run(str(side), "--dry-run")
    assert code == 0, out
    assert "Run it again" not in out and "there is nothing to do" in out


def test_cli_installs_under_the_tree_lock(
    sidecar: Path, cli_repo: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """CLIB-6: install wrote the tree and regenerated with no lock, beside a `job new`."""
    from contextlib import contextmanager

    held: list[str] = []

    @contextmanager
    def lock(_root: Path):
        held.append("taken")
        yield
        held.append("released")

    real = install.install
    monkeypatch.setattr(cli_install, "tree_lock", lock)
    monkeypatch.setattr(
        cli_install.stack_install, "install", lambda *a, **kw: held.append("copy") or real(*a, **kw)
    )
    code, out = _run(str(sidecar), "--copy", "--yes")
    assert code == 0, out
    assert held[0] == "taken" and held[-1] == "released" and "copy" in held[1:-1]
