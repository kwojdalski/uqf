#!/usr/bin/env python3
"""Generated files merge themselves: a git merge driver, and the regeneration after it (#1965).

The files scripts/generate/derive.py writes are never resolved by hand - the
right answer to a conflict in one is always "regenerate". Yet they stopped
merges again and again: on 2026-11-03 alone, about six times, in
src/etl/generated/load_plan.q, docs/reference/surfaces/current/*.csv,
src/etl/generated/plant_schema.json and docs/diagrams/*.svg.

.gitattributes gives those paths `merge=uqf-generated`. Three parts:

  driver      git calls it for a generated file both sides changed. It cannot
              regenerate there - the tree is half merged, and the generators
              read the whole tree - so it keeps this side's file (%A, already
              in place), records the path, and exits 0: the merge does not
              stop. Only in a merge, pull or rebase, which a hook below
              follows: in a cherry-pick, revert, `git am` or stash apply
              nothing regenerates, so it text-merges and conflicts as git
              would (#3268).
  regenerate  the post-merge and post-rewrite hook (.pre-commit-config.yaml,
              `regenerate-merged`): after the merge or rebase completes, it runs
              derive.py for each target a recorded path belongs to and leaves
              the result in the working tree, to commit. A target that cannot
              run here (contract-surface, q-facts and table-properties need
              a q, diagrams the pinned d2) is named with the command to run.
  before-commit
              the pre-commit hook (`regenerate-merge-commit`): a merge that
              stopped on another file and is concluded with `git commit` or
              `git merge --continue` runs no post-merge, so the side the
              driver kept would be committed as it is and the other side's
              change lost (#3350). With MERGE_HEAD present and a record of
              this merge, it regenerates as above and stops the commit when
              that changed a file or a target could not run here: stage the
              result and commit again.
  install     registers the driver in this clone's git config. git reads merge
              drivers only from config, never from the tree, so each clone
              needs it once; install.sh --dev runs it. A clone without it merges
              these files as text, as before - CI and Kodiak never merge
              locally, so they need nothing.

Nothing stale reaches master unnoticed: the file the driver kept is checked
by the gates that always checked it. operational-docs and rendered-diagrams
run in CI on every file, and so do contract-surface, q-facts and
plant-schema, on PeachQ (#3132).

    python3 scripts/dev/merge_generated.py install
    python3 scripts/dev/merge_generated.py regenerate [--dry-run]
    python3 scripts/dev/merge_generated.py before-commit
    python3 scripts/dev/merge_generated.py driver %O %A %B %P     # git's call

Standard library only: git's merge driver runs it with the system python3,
so it must stay parseable by an older one; the regenerate-merged hook runs it
as `uv run python` (#2449).
"""

from __future__ import annotations

import os
import re
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
NAME = "uqf-generated"
DRIVER = "python3 scripts/dev/merge_generated.py driver %O %A %B %P"
#: Where the driver records the paths it kept, under this worktree's git dir.
RECORD = "uqf-generated-merged"

#: derive.py's target for each generated path, in the order they are rerun:
#: q-facts first, since table-properties and the docs read the facts, and
#: plant-schema before table-properties and sort-config, which read it. Every
#: path .gitattributes names must match one (test_merge_generated.py holds them
#: equal).
TARGETS: tuple[tuple[str, str], ...] = (
    ("q-facts", r"^python/(uqs/src/uqs/generated|uqf_airflow_provider/src/[^/]+)/q_facts\.py$"),
    ("q-facts", r"^python/uqs/src/uqs/generated/q_producers\.py$"),
    ("plant-schema", r"^src/etl/generated/plant_schema\.json$"),
    ("table-properties", r"^scripts/torqconfig/dataaccess/tableproperties\.csv$"),
    ("sort-config", r"^scripts/torqconfig/sort\.csv$"),
    ("operational-docs", r"^src/etl/generated/(load_plan|pipeline_dag|ipc_far_side)\.q$"),
    ("operational-docs", r"^docs/reference/processes\.md$"),
    ("contract-surface", r"^docs/reference/surfaces/current/[^/]+\.csv$"),
    ("diagrams", r"^docs/diagrams/[^/]+\.svg$"),
)


def git(*args: str, cwd: Path | None = None) -> str:
    return subprocess.run(
        ["git", *args], cwd=cwd, capture_output=True, text=True, check=True
    ).stdout.strip()


def record_file(cwd: Path | None = None) -> Path:
    """This worktree's record of the paths the driver kept."""
    path = Path(git("rev-parse", "--git-path", RECORD, cwd=cwd))
    return path if path.is_absolute() else (cwd or Path.cwd()) / path


def target_of(path: str) -> str | None:
    """derive.py's target that writes `path`, or None."""
    return next((t for t, rx in TARGETS if re.match(rx, path)), None)


def operation(cwd: Path | None = None) -> str:
    """The merge or rebase under way, as git's ORIG_HEAD: both write it when
    they start, before any driver runs, and a later one rewrites it."""
    r = subprocess.run(
        ["git", "rev-parse", "-q", "--verify", "ORIG_HEAD"],
        cwd=cwd, capture_output=True, text=True, check=False,
    )  # fmt: skip
    return r.stdout.strip()


def regenerated_after(cwd: Path | None = None, environ: dict[str, str] | None = None) -> bool:
    """Is the operation running the driver one a hook regenerates after: a
    merge or pull (post-merge; git names it in GIT_REFLOG_ACTION) or a rebase
    (post-rewrite; its state directory exists)? A cherry-pick, revert, `git am`
    or stash apply runs no such hook, so a side kept there is never
    regenerated and the other side's change is silently lost (#3268)."""
    env = os.environ if environ is None else environ
    if env.get("GIT_REFLOG_ACTION", "").split(" ", 1)[0] in ("merge", "pull"):
        return True
    for state in ("rebase-merge", "rebase-apply"):
        path = Path(git("rev-parse", "--git-path", state, cwd=cwd))
        path = path if path.is_absolute() else (cwd or Path.cwd()) / path
        # rebase-apply/applying marks `git am`, which runs no post-rewrite.
        if path.is_dir() and not (path / "applying").exists():
            return True
    return False


def driver(ancestor: str, ours: str, theirs: str, path: str) -> int:
    """Keep ours (git left it at %A), record `path` with the operation it was
    kept in, never stop the merge - when a hook regenerates afterwards. Else
    git's own text merge, conflict and all, as without the driver."""
    if not regenerated_after():
        labels = ["-L", "ours", "-L", "base", "-L", "theirs"]
        r = subprocess.run(["git", "merge-file", *labels, ours, ancestor, theirs], check=False)
        if r.returncode:
            print(
                f"{NAME}: {path} conflicts outside a merge or rebase, where nothing "
                "regenerates it: resolve it, or regenerate it with scripts/generate/derive.py",
                file=sys.stderr,
            )
        return 1 if r.returncode else 0
    del ancestor, ours, theirs  # %A already holds the side kept
    with record_file().open("a") as out:
        out.write(f"{path}\t{operation()}\n")
    print(
        f"{NAME}: kept this side of {path}; it is regenerated after the merge "
        f"(derive.py {target_of(path) or '?'})",
        file=sys.stderr,
    )
    return 0


def regenerate(dry_run: bool = False, cwd: Path | None = None) -> int:
    """Rerun derive.py for each target the recorded paths belong to; always 0 -
    a post-merge hook cannot undo the merge, and the gates still check."""
    _regenerate(dry_run, cwd)
    return 0


def before_commit(dry_run: bool = False, cwd: Path | None = None) -> int:
    """Regenerate before the commit that concludes a stopped merge (#3350):
    1 - stop the commit - when that changed a recorded file or a target could
    not run here, so the result is staged or the gap seen; else 0. Outside a
    merge, and for a merge that kept nothing, it does nothing."""
    r = subprocess.run(
        ["git", "rev-parse", "-q", "--verify", "MERGE_HEAD"],
        cwd=cwd, capture_output=True, text=True, check=False,
    )  # fmt: skip
    if r.returncode:
        return 0
    paths, failed = _regenerate(dry_run, cwd)
    if not paths:
        return 0
    changed = git("diff", "--name-only", "--", *paths, cwd=cwd or REPO)
    if not (changed or failed or dry_run):
        return 0
    print(
        f"{NAME}: this merge stopped on another file, so no post-merge hook would "
        f"regenerate {', '.join(paths)}: stage the regenerated files and commit again",
        file=sys.stderr,
    )
    return 1


def _rev(name: str, cwd: Path | None) -> str | None:
    r = subprocess.run(
        ["git", "rev-parse", "-q", "--verify", f"{name}^{{commit}}"],
        cwd=cwd, capture_output=True, text=True, check=False,
    )  # fmt: skip
    return r.stdout.strip() or None


#: pre-commit sets this to "1" in a post-merge hook run after `git merge --squash`.
SQUASH_ENV = "PRE_COMMIT_IS_SQUASH_MERGE"


def _theirs_touched(
    paths: list[str], cwd: Path | None, environ: dict[str, str] | None = None
) -> list[str]:
    """Of `paths`, those the merge's other side changed. A merge aborted and followed
    by another from the same HEAD left a record that reads as this one's (both have
    its ORIG_HEAD): a path the other side never changed cannot have been kept by
    this merge, so it is not regenerated. The other side is MERGE_HEAD while a
    merge is stopped, the merge commit's second parent after it - when git's own
    post-merge hook runs, MERGE_HEAD is still there and names that same parent; a rebase has
    neither, and its record stands as it is (#3239). A squash merge makes no commit
    and sets no MERGE_HEAD, so there is no other side to ask: HEAD is not the merge
    commit it may happen to be, and its second parent belongs to an earlier merge
    (D14) - the record stands as it is there too."""
    env = os.environ if environ is None else environ
    if env.get(SQUASH_ENV) == "1":
        return paths
    ours, theirs = _rev("HEAD", cwd), _rev("MERGE_HEAD", cwd)
    merged = _rev("HEAD^2", cwd)
    if merged and theirs in (None, merged):
        ours, theirs = _rev("HEAD^1", cwd), merged
    if not (paths and ours and theirs):
        return paths
    base = subprocess.run(
        ["git", "merge-base", ours, theirs], cwd=cwd, capture_output=True, text=True, check=False
    ).stdout.strip()
    if not base:
        return paths
    changed = git("diff", "--name-only", base, theirs, "--", *paths, cwd=cwd).splitlines()
    return [p for p in paths if p in changed]


def _regenerate(dry_run: bool, cwd: Path | None) -> tuple[list[str], list[str]]:
    """The recorded paths this operation kept, and the targets that failed."""
    record = record_file(cwd)
    if not record.is_file():
        return [], []
    # A merge the driver ran in that then stopped on another file and was
    # aborted leaves its record behind, and no hook clears it; only what this
    # operation kept is regenerated (#3192).
    now = operation(cwd)
    lines = [ln.partition("\t") for ln in record.read_text().splitlines() if ln]
    paths = _theirs_touched(sorted({p for p, _, op in lines if op == now}), cwd)
    stale = sorted({p for p, _, _ in lines} - set(paths))
    if stale:
        print(f"{NAME}: ignoring {', '.join(stale)}: kept by a merge or rebase that did not finish")
    if not paths:
        if not dry_run:
            record.unlink()
        return [], []
    wanted = {target_of(p) for p in paths} - {None}
    targets = list(dict.fromkeys(t for t, _ in TARGETS if t in wanted))
    print(
        f"{NAME}: {len(paths)} generated file(s) were merged by keeping one side: "
        f"{', '.join(paths)}"
    )
    failed = []
    for target in targets:
        cmd = ["uv", "run", "python", "scripts/generate/derive.py", target]
        print(f"{NAME}: {' '.join(cmd)}", flush=True)
        if dry_run:
            continue
        r = subprocess.run(cmd, cwd=cwd or REPO, capture_output=True, text=True, check=False)
        if r.returncode:
            failed.append(target)
            tail = "\n".join((r.stdout + r.stderr).strip().splitlines()[-5:])
            print(f"{NAME}: {target} did not regenerate here:\n{tail}", file=sys.stderr)
    if not dry_run:
        record.unlink()
    changed = git("status", "--porcelain", "--", *paths, cwd=cwd or REPO) if paths else ""
    if changed:
        print(f"{NAME}: regenerated - commit these:\n{changed}")
    for target in failed:
        print(
            f"{NAME}: still to do - uv run python scripts/generate/derive.py {target}; "
            "its --check gate fails until it is current",
            file=sys.stderr,
        )
    return paths, failed


def install(cwd: Path | None = None) -> int:
    """Register the driver in this clone's config (shared by its worktrees)."""
    git(
        "config",
        f"merge.{NAME}.name",
        "uqf generated file: keep one side, regenerate after",
        cwd=cwd or REPO,
    )
    git("config", f"merge.{NAME}.driver", DRIVER, cwd=cwd or REPO)
    print(f"{NAME}: merge driver registered (git config merge.{NAME}.driver)")
    return 0


def main(argv: list[str] | None = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if len(args) == 5 and args[0] == "driver":
        return driver(*args[1:])
    if args in (["regenerate"], ["regenerate", "--dry-run"]):
        return regenerate(dry_run=len(args) == 2)
    if args == ["before-commit"]:
        return before_commit()
    if args == ["install"]:
        return install()
    print(__doc__.split("\n\n")[-2], file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
