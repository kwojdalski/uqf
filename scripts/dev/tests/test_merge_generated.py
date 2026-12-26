"""The generated-file merge driver (#1965): a two-branch conflict on
load_plan.q merges without stopping once the driver is registered, and stops
as before without it."""

from __future__ import annotations

import fnmatch
import importlib.util
import shutil
import subprocess
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
SCRIPT = REPO / "scripts" / "dev" / "merge_generated.py"
PLAN = "src/etl/generated/load_plan.q"

_spec = importlib.util.spec_from_file_location("merge_generated", SCRIPT)
assert _spec and _spec.loader
mg = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(mg)


def git(cwd: Path, *args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True, check=check)


@pytest.fixture
def conflict(tmp_path: Path) -> Path:
    """A repository where branches `a` and `b` change the same line of
    load_plan.q, `a` checked out."""
    repo = tmp_path / "clone"
    (repo / "scripts" / "dev").mkdir(parents=True)
    shutil.copy2(SCRIPT, repo / "scripts" / "dev" / SCRIPT.name)
    shutil.copy2(REPO / ".gitattributes", repo / ".gitattributes")
    (repo / PLAN).parent.mkdir(parents=True)
    (repo / PLAN).write_text("/ generated\n.plan:`base\n")
    git(repo, "init", "-q", "-b", "master")
    git(repo, "config", "user.email", "t@example.com")
    git(repo, "config", "user.name", "t")
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "base")
    for side in ("a", "b"):
        git(repo, "checkout", "-q", "-b", side, "master")
        (repo / PLAN).write_text(f"/ generated\n.plan:`{side}\n")
        git(repo, "commit", "-q", "-am", side)
    git(repo, "checkout", "-q", "a")
    return repo


def test_without_the_driver_the_merge_stops_as_before(conflict: Path) -> None:
    r = git(conflict, "merge", "-q", "--no-edit", "b", check=False)
    assert r.returncode != 0, "control: an unregistered driver is git's text merge"
    assert "<<<<<<<" in (conflict / PLAN).read_text()


def test_with_the_driver_the_merge_completes_and_records_the_path(conflict: Path) -> None:
    assert mg.install(cwd=conflict) == 0
    r = git(conflict, "merge", "-q", "--no-edit", "b", check=False)
    assert r.returncode == 0, r.stdout + r.stderr
    assert (conflict / PLAN).read_text() == "/ generated\n.plan:`a\n", "this side is kept"
    assert git(conflict, "status", "--porcelain").stdout == "", "the merge is committed"
    head_before = git(conflict, "rev-parse", "HEAD^1").stdout.strip()
    assert mg.record_file(conflict).read_text() == f"{PLAN}\t{head_before}\n"


def test_a_rebase_does_not_stop_either(conflict: Path, capsys) -> None:
    mg.install(cwd=conflict)
    r = git(conflict, "rebase", "-q", "b", check=False)
    assert r.returncode == 0, r.stdout + r.stderr
    assert PLAN in mg.record_file(conflict).read_text()
    assert mg.regenerate(dry_run=True, cwd=conflict) == 0
    assert "derive.py operational-docs" in capsys.readouterr().out, "the rebase's record counts"


def test_a_record_left_by_an_aborted_merge_is_not_regenerated_later(conflict: Path, capsys) -> None:
    # The driver keeps load_plan.q, then the merge stops on an ordinary file
    # and is aborted: no hook runs, and the record stays (#3192 DEVSCR-19).
    for side in ("a", "b"):
        git(conflict, "checkout", "-q", side)
        (conflict / "notes.txt").write_text(f"{side}\n")
        git(conflict, "add", "notes.txt")
        git(conflict, "commit", "-q", "-m", f"notes {side}")
    git(conflict, "checkout", "-q", "a")
    mg.install(cwd=conflict)
    assert git(conflict, "merge", "-q", "--no-edit", "b", check=False).returncode != 0
    git(conflict, "merge", "--abort")
    assert PLAN in mg.record_file(conflict).read_text()
    # Later, an unrelated merge that touches no generated file.
    git(conflict, "checkout", "-q", "-b", "c", "a")
    (conflict / "other.txt").write_text("c\n")
    git(conflict, "add", "other.txt")
    git(conflict, "commit", "-q", "-m", "c")
    git(conflict, "checkout", "-q", "a")
    (conflict / "more.txt").write_text("a\n")
    git(conflict, "add", "more.txt")
    git(conflict, "commit", "-q", "-m", "more")
    git(conflict, "merge", "-q", "--no-edit", "c")
    assert mg.regenerate(dry_run=True, cwd=conflict) == 0
    out = capsys.readouterr().out
    assert "derive.py" not in out, out
    assert f"ignoring {PLAN}" in out


def test_an_aborted_merge_s_record_is_told_apart_from_the_next_merge_from_the_same_head(
    conflict: Path, capsys
) -> None:
    # #3239 (DEVSCR-19 residual): abort, then merge something else from the very same
    # HEAD - ORIG_HEAD is the same, so the old record read as this merge's.
    for side in ("a", "b"):
        git(conflict, "checkout", "-q", side)
        (conflict / "notes.txt").write_text(f"{side}\n")
        git(conflict, "add", "notes.txt")
        git(conflict, "commit", "-q", "-m", f"notes {side}")
    git(conflict, "checkout", "-q", "-b", "c", "a")
    (conflict / "other.txt").write_text("c\n")
    git(conflict, "add", "other.txt")
    git(conflict, "commit", "-q", "-m", "c")
    git(conflict, "checkout", "-q", "a")
    mg.install(cwd=conflict)
    head = git(conflict, "rev-parse", "HEAD").stdout.strip()
    assert git(conflict, "merge", "-q", "--no-edit", "b", check=False).returncode != 0
    git(conflict, "merge", "--abort")
    git(conflict, "merge", "-q", "--no-ff", "--no-edit", "c")
    assert mg.operation(conflict) == head, "control: the same ORIG_HEAD as the aborted merge"
    assert mg.regenerate(dry_run=True, cwd=conflict) == 0
    out = capsys.readouterr().out
    assert "derive.py" not in out, out
    assert f"ignoring {PLAN}" in out


def test_a_stopped_merge_still_regenerates_what_its_other_side_changed(conflict: Path) -> None:
    mg.install(cwd=conflict)
    for side in ("a", "b"):
        git(conflict, "checkout", "-q", side)
        (conflict / "notes.txt").write_text(f"{side}\n")
        git(conflict, "add", "notes.txt")
        git(conflict, "commit", "-q", "-m", f"notes {side}")
    git(conflict, "checkout", "-q", "a")
    assert git(conflict, "merge", "-q", "--no-edit", "b", check=False).returncode != 0
    assert mg._theirs_touched([PLAN], conflict) == [PLAN]


def test_a_squash_merge_from_a_merge_commit_is_regenerated(
    conflict: Path, capsys, monkeypatch
) -> None:
    """D14: a squash makes no commit, so with HEAD a merge commit the other side was
    read as HEAD^2 - an earlier merge's - and the kept file was left stale."""
    mg.install(cwd=conflict)
    git(conflict, "checkout", "-q", "-b", "d", "master")
    (conflict / "d.txt").write_text("d\n")
    git(conflict, "add", "d.txt")
    git(conflict, "commit", "-q", "-m", "d")
    git(conflict, "checkout", "-q", "a")
    git(conflict, "merge", "-q", "--no-ff", "--no-edit", "d")
    assert git(conflict, "rev-parse", "-q", "--verify", "HEAD^2", check=False).returncode == 0
    assert git(conflict, "merge", "--squash", "b", check=False).returncode == 0
    assert git(conflict, "rev-parse", "-q", "--verify", "MERGE_HEAD", check=False).returncode != 0
    monkeypatch.setenv(mg.SQUASH_ENV, "1")  # as pre-commit's post-merge hook sets it
    assert mg.regenerate(dry_run=True, cwd=conflict) == 0
    out = capsys.readouterr().out
    assert "derive.py" in out and "ignoring" not in out, out


@pytest.mark.parametrize("how", ["merge", "pull"])
def test_git_s_own_post_merge_hook_regenerates_what_was_kept(conflict: Path, how: str) -> None:
    """MERGE_HEAD is still there when git runs the hook, and HEAD is the merge commit: the
    other side read as one that had changed nothing, so the kept file stayed stale."""
    mg.install(cwd=conflict)
    hook = conflict / ".git" / "hooks" / "post-merge"
    hook.write_text(
        "#!/bin/sh\ngit rev-parse MERGE_HEAD > merge_head\n"
        "exec python3 scripts/dev/merge_generated.py regenerate --dry-run\n"
    )
    hook.chmod(0o755)
    words = ("merge",) if how == "merge" else ("pull", "--no-rebase", ".")
    r = git(conflict, *words[:1], "-q", "--no-edit", *words[1:], "b", check=False)
    assert r.returncode == 0, r.stdout + r.stderr
    assert (conflict / "merge_head").read_text().strip(), "control: it is still a merge to git"
    said = r.stdout + r.stderr
    assert "derive.py operational-docs" in said and "ignoring" not in said, said


def test_regenerate_names_the_target_and_clears_the_record(conflict: Path, capsys) -> None:
    mg.install(cwd=conflict)
    git(conflict, "merge", "-q", "--no-edit", "b")
    assert mg.regenerate(dry_run=True, cwd=conflict) == 0
    out = capsys.readouterr().out
    assert out.count("derive.py operational-docs") == 1, "each target once"
    assert mg.record_file(conflict).exists(), "a dry run keeps the record"


def test_with_nothing_recorded_regenerate_does_nothing(conflict: Path, capsys) -> None:
    assert mg.regenerate(cwd=conflict) == 0
    assert capsys.readouterr().out == ""


def test_every_attributed_path_has_a_target_and_exists() -> None:
    """.gitattributes names only files derive.py writes, each matching a
    tracked file - a pattern that matches nothing is a typo."""
    tracked = git(REPO, "ls-files").stdout.splitlines()
    for line in (REPO / ".gitattributes").read_text().splitlines():
        if not line.strip() or line.startswith("#") or f"merge={mg.NAME}" not in line:
            continue
        pattern = line.split()[0]
        matched = [p for p in tracked if fnmatch.fnmatch(p, pattern)]
        assert matched, f"{pattern} matches no tracked file"
        for path in matched:
            assert mg.target_of(path), f"{path} has no derive.py target in TARGETS"


def test_the_split_generated_producers_and_far_side_merge_by_the_driver() -> None:
    for path in (
        "python/uqs/src/uqs/generated/q_producers.py",
        "src/etl/generated/ipc_far_side.q",
        # hunt1220 roundtrip #4: every new job or table changes these too
        "scripts/torqconfig/dataaccess/tableproperties.csv",
        "scripts/torqconfig/sort.csv",
    ):
        assert mg.target_of(path), path
        out = git(REPO, "check-attr", "merge", path).stdout
        assert f"merge: {mg.NAME}" in out, out


def test_a_cherry_pick_conflicts_rather_than_dropping_the_other_side(conflict: Path) -> None:
    """No hook regenerates after a cherry-pick, so keeping this side there
    would lose `b`'s change for good (#3268): it conflicts as git would."""
    mg.install(cwd=conflict)
    r = git(conflict, "cherry-pick", "b", check=False)
    assert r.returncode != 0, "the cherry-pick stops"
    assert "<<<<<<<" in (conflict / PLAN).read_text()
    assert not mg.record_file(conflict).exists(), "nothing recorded to regenerate"


def test_a_revert_conflicts_too(conflict: Path) -> None:
    mg.install(cwd=conflict)
    (conflict / PLAN).write_text("/ generated\n.plan:`later\n")
    git(conflict, "commit", "-q", "-am", "later")
    r = git(conflict, "revert", "--no-edit", "HEAD~1", check=False)
    assert r.returncode != 0
    assert "<<<<<<<" in (conflict / PLAN).read_text()


def test_only_a_merge_or_a_rebase_is_regenerated_after(conflict: Path) -> None:
    assert mg.regenerated_after(conflict, {"GIT_REFLOG_ACTION": "merge b"})
    assert mg.regenerated_after(conflict, {"GIT_REFLOG_ACTION": "pull origin"})
    assert not mg.regenerated_after(conflict, {"GIT_REFLOG_ACTION": "cherry-pick"})
    assert not mg.regenerated_after(conflict, {})


def _stopped_merge(conflict: Path) -> None:
    """Merge `b` into `a` where notes.txt conflicts too: the driver keeps
    load_plan.q, the merge stops on notes.txt, which is then resolved."""
    for side in ("a", "b"):
        git(conflict, "checkout", "-q", side)
        (conflict / "notes.txt").write_text(f"{side}\n")
        git(conflict, "add", "notes.txt")
        git(conflict, "commit", "-q", "-m", f"notes {side}")
    git(conflict, "checkout", "-q", "a")
    mg.install(cwd=conflict)
    assert git(conflict, "merge", "-q", "--no-edit", "b", check=False).returncode != 0
    (conflict / "notes.txt").write_text("both\n")
    git(conflict, "add", "notes.txt")


def test_a_stopped_merge_is_regenerated_before_its_commit(conflict: Path, capsys) -> None:
    """`git merge --continue` runs no post-merge: the commit that concludes a
    stopped merge regenerates first instead of losing `b`'s side (#3350)."""
    _stopped_merge(conflict)
    assert mg.before_commit(dry_run=True, cwd=conflict) == 1, "the commit is stopped"
    captured = capsys.readouterr()
    assert "derive.py operational-docs" in captured.out
    assert f"no post-merge hook would regenerate {PLAN}" in captured.err


def test_git_runs_the_check_when_a_stopped_merge_is_continued(conflict: Path) -> None:
    _stopped_merge(conflict)
    hook = conflict / ".git" / "hooks" / "pre-commit"
    hook.write_text("#!/bin/sh\nexec python3 scripts/dev/merge_generated.py before-commit\n")
    hook.chmod(0o755)
    r = git(conflict, "-c", "core.editor=true", "merge", "--continue", check=False)
    assert r.returncode != 0, "derive.py cannot run here, so the first commit stops"
    assert f"no post-merge hook would regenerate {PLAN}" in r.stderr
    assert git(conflict, "rev-parse", "-q", "--verify", "MERGE_HEAD", check=False).returncode == 0


def test_outside_a_merge_the_commit_check_does_nothing(conflict: Path, capsys) -> None:
    mg.record_file(conflict).write_text(f"{PLAN}\t{mg.operation(conflict)}\n")
    assert mg.before_commit(dry_run=True, cwd=conflict) == 0
    assert capsys.readouterr().out == ""
