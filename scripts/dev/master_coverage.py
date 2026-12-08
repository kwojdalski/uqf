#!/usr/bin/env python3
"""Run the whole q suite under coverage on master's tip, on KDB-X (#1719).

The q-coverage push hook runs over a SUBSET when the change reaches one
(scripts/dev/q_test_impact.py's coverage_for): q-tests' suites and a suite that
enters each judged function, judging only the production files the change
reaches. What that gives up - a function in a module the change does not
reach that went uncovered, a baseline entry only an outside suite now enters -
is what a whole run catches. Hosted CI runs the q suite on PeachQ but not the
coverage gate, which is held to a KDB-X baseline (#3132): this is that run.

WHERE IT RUNS. scripts/dev/ship.sh starts it in the background after every
merge it makes (`--if-new`, so a tip already judged is not run again, and a
lock so two merges do not run it twice at once). It can also be scheduled
nightly on a machine with KDB-X:

    0 3 * * * cd ~/github_projects/uqf && uv run python scripts/dev/master_coverage.py --if-new

and ship.sh prints its last verdict (`--status`) before every ship, so a
failing or missing run is seen by whoever merges next.

It checks `--ref` (default origin/master, fetched first) out into a
throwaway detached worktree, so it never touches a checkout in use, and runs
there what the q-coverage hook runs when the selector says ALL:

    pytest -m coverage tests/qrun/test_q_coverage.py --q-coverage-map ...
                                     every function judged against
                                     tests/q/coverage_baseline.txt
    and every test's outcome from that same run, as q-tests' q-unit verdict

The same run writes the coverage map - which suite files enter each function
- and compares it with the tree's tests/q/coverage_map.txt. A stale map is
not a failure (a subset then hands more verdicts to a whole run, which is
slow, never wrong); `--write-map PATH` saves the fresh one to commit.

The verdict is kept in the git directory (uqf-master-coverage/last.json),
shared by every worktree. Exit 0 when both pass, 1 when either fails - the
output says which - and 2 when the ref cannot be checked out.

    uv run python scripts/dev/master_coverage.py [--ref REF] [--no-fetch]
                                                 [--if-new] [--write-map PATH]
    uv run python scripts/dev/master_coverage.py --status   # the last verdict
"""

from __future__ import annotations

import argparse
import contextlib
import datetime as dt
import fcntl
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
MAP = "tests/q/coverage_map.txt"
RUN_HINT = "uv run python scripts/dev/master_coverage.py"


def _sibling(name: str):
    """scripts/dev/`name`.py, loaded by path (scripts/ is not a package)."""
    spec = importlib.util.spec_from_file_location(
        name, Path(__file__).resolve().parent / f"{name}.py"
    )
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules.setdefault(name, module)
    spec.loader.exec_module(module)
    return module


#: scripts/dev/_git.py's runner. Every call here reads the return code
#: itself, so each passes check=False.
git = _sibling("_git").git


def common_dir(root: Path = REPO) -> Path:
    """The git directory every worktree shares."""
    common = git("rev-parse", "--path-format=absolute", "--git-common-dir", cwd=root, check=False)
    return Path(common.stdout.strip()) if common.returncode == 0 else root / ".git"


def state_dir(root: Path = REPO) -> Path:
    """Where the verdict is kept: in the git directory every worktree shares,
    so it outlives the worktree that started the run."""
    return common_dir(root) / "uqf-master-coverage"


def read_last(root: Path = REPO) -> dict | None:
    try:
        last = json.loads((state_dir(root) / "last.json").read_text())
    except OSError, ValueError:
        return None
    return last if isinstance(last, dict) else None


def status_line(root: Path = REPO, now: dt.datetime | None = None) -> str:
    """One line on the last whole-suite coverage run on master's tip."""
    last = read_last(root)
    if not last or "sha" not in last:
        return (
            "the whole-suite coverage run on master has not run on this machine - "
            f"`{RUN_HINT}` runs it (ship.sh starts it after each merge)"
        )
    when = ""
    try:
        finished = dt.datetime.fromisoformat(last["finished"])
        hours = ((now or dt.datetime.now(dt.UTC)) - finished).total_seconds() / 3600
        when = f" {hours:.0f}h ago" if hours >= 1 else " under an hour ago"
    except KeyError, TypeError, ValueError:
        pass
    verdict = last.get("verdict", "?")
    line = f"the whole-suite coverage run on master {str(last['sha'])[:12]}{when}: {verdict}"
    if verdict == NO_VERDICT:
        line += f" - see {state_dir(root) / 'log'}; the next run tries again"
    elif verdict != "passed":
        line += f" - see {state_dir(root) / 'log'}, and fix master"
    drift = last.get("map_drift")
    if drift:
        line += f"; {MAP} differs from it in {drift} line(s) - `{RUN_HINT} --write-map {MAP}`"
    return line


def map_drift(fresh: Path, committed: Path) -> int:
    """Lines in one map and not the other, comments aside."""

    def rows(p: Path) -> set[str]:
        try:
            text = p.read_text()
        except OSError:
            return set()
        return {ln for ln in text.splitlines() if ln.strip() and not ln.startswith("#")}

    return len(rows(fresh) ^ rows(committed))


#: tests/run_tests.q's outcome files (tests/lib/support.q writes both), which
#: tests/q/run_coverage.q writes too: every test the run ran, and those that
#: did not pass.
RESULTS_ENV = "UQF_TEST_RESULTS"
#: What a run that recorded no test outcome is: neither a pass nor a failure of
#: master, so --if-new runs that commit again rather than keeping it (#3268).
NO_VERDICT = "no verdict"
FAILURES_ENV = "UQF_TEST_FAILURES"


def outcome_env(outcomes: Path) -> dict[str, str]:
    """What makes the coverage run record its tests in `outcomes`."""
    return {
        RESULTS_ENV: str(outcomes / "results.tsv"),
        FAILURES_ENV: str(outcomes / "failures.tsv"),
    }


def unit_verdict(outcomes: Path) -> str | None:
    """Why the q suite, as the coverage run ran it, did not pass - or None.

    The instrumented run executes every test, so its outcomes are the whole
    suite's q-unit verdict on master's tip (#1704). A run that recorded
    nothing - no outcome files, or no test - is no verdict, and is refused
    rather than read as a pass."""
    env = outcome_env(outcomes)
    results, failures = Path(env[RESULTS_ENV]), Path(env[FAILURES_ENV])
    if not results.is_file() or not failures.is_file():
        return "the q-coverage run recorded no test outcomes"
    if not [line for line in results.read_text().splitlines() if line.strip()]:
        return "the q-coverage run ran no test"
    bad = [line for line in failures.read_text().splitlines() if line.strip()]
    if not bad:
        return None
    shown = "\n  ".join(bad[:20]) + (f"\n  and {len(bad) - 20} more" if len(bad) > 20 else "")
    return f"{len(bad)} test(s) did not pass in the q-coverage run:\n  {shown}"


def interpreter(tree: Path, launcher: Path = REPO) -> tuple[list[str], dict[str, str]]:
    """How `tree`'s suite is run: (the Python command, the environment it adds).

    This process's venv has the LAUNCHING checkout's packages installed editable,
    so a bare `sys.executable` ran master's tests against this worktree's uqs
    (DEVSCR-14). The tree's own sources (`python/*/src`) go first on PYTHONPATH,
    so the code under test is the tree's. When the tree's uv.lock differs from
    the launcher's, its third-party dependencies may too: the run then takes
    `uv run --frozen --project <tree>`, which syncs a venv for the tree - the
    cost paid only when it buys something."""
    lock, mine = tree / "uv.lock", launcher / "uv.lock"
    if lock.is_file() and mine.is_file() and lock.read_bytes() != mine.read_bytes():
        return ["uv", "run", "--frozen", "--project", str(tree), "python"], {}
    sources = sorted(str(p) for p in (tree / "python").glob("*/src") if p.is_dir())
    path = os.pathsep.join([*sources, *filter(None, [os.environ.get("PYTHONPATH")])])
    return [sys.executable], {"PYTHONPATH": path}


def run(tree: Path, scratch: Path) -> tuple[int, Path]:
    """The whole-suite coverage gate in `tree`, and q-unit's verdict from it:
    (0 passed, 1 failed or 2 no verdict - it recorded no test outcome -, where
    the run wrote the coverage map)."""
    outcomes = scratch / "outcomes"
    outcomes.mkdir()
    fresh = scratch / "coverage_map.txt"
    python, python_env = interpreter(tree)
    env = {**os.environ, **outcome_env(outcomes), **python_env}
    cov = subprocess.run(
        [
            *python,
            "-m",
            "pytest",
            "-q",
            "-p",
            "no:cacheprovider",
            "-m",
            "coverage",
            "--require-q",
            "kdbx",
            "tests/qrun/test_q_coverage.py",
            "--q-coverage-map",
            str(fresh),
        ],
        cwd=tree,
        env=env,
        check=False,
    )
    why = unit_verdict(outcomes)
    if why:
        print(f"master_coverage: q-unit failed: {why}", file=sys.stderr)
    if cov.returncode:
        print("master_coverage: q-coverage failed - see above", file=sys.stderr)
    if not _recorded(outcomes):
        return 2, fresh
    return (1 if cov.returncode or why else 0), fresh


def _recorded(outcomes: Path) -> bool:
    """Did the run record any test outcome: a verdict on master at all?"""
    results = Path(outcome_env(outcomes)[RESULTS_ENV])
    return results.is_file() and any(line.strip() for line in results.read_text().splitlines())


@contextlib.contextmanager
def _lock(state: Path):
    """Held for the run; None when another run holds it."""
    state.mkdir(parents=True, exist_ok=True)
    with open(state / "lock", "w") as fh:
        try:
            fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            yield None
            return
        yield fh


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.strip().splitlines()[0])
    parser.add_argument(
        "--ref", default="origin/master", help="what to run (default origin/master)"
    )
    parser.add_argument("--no-fetch", action="store_true", help="do not `git fetch origin` first")
    parser.add_argument(
        "--if-new", action="store_true", help="skip a commit the last run already judged"
    )
    parser.add_argument("--write-map", metavar="PATH", help="save the coverage map the run wrote")
    parser.add_argument(
        "--status", action="store_true", help="print the last run's verdict, and run nothing"
    )
    args = parser.parse_args(argv)
    if args.status:
        print(status_line())
        return 0
    state = state_dir()
    with _lock(state) as held:
        if held is None:
            print("master_coverage: another run holds the lock - nothing to do")
            return 0
        # From the git directory, not this checkout: ship.sh starts this from
        # a worktree that may be removed while it runs.
        common = common_dir()
        if not args.no_fetch:
            git("fetch", "-q", "origin", cwd=common, check=False)
        sha = git("rev-parse", "--verify", f"{args.ref}^{{commit}}", cwd=common, check=False)
        if sha.returncode:
            print(f"master_coverage: no commit {args.ref}: {sha.stderr.strip()}", file=sys.stderr)
            return 2
        commit = sha.stdout.strip()
        last = read_last()
        if args.if_new and last and last.get("sha") == commit and last.get("verdict") != NO_VERDICT:
            print(f"master_coverage: {commit[:12]} already judged: {last.get('verdict')}")
            return 0 if last.get("verdict") == "passed" else 1
        with tempfile.TemporaryDirectory(prefix="master_coverage.") as tmp:
            tree = Path(tmp) / "tree"
            added = git("worktree", "add", "--detach", str(tree), commit, cwd=common, check=False)
            if added.returncode:
                print(
                    f"master_coverage: cannot check out {commit}: {added.stderr}", file=sys.stderr
                )
                return 2
            try:
                print(f"master_coverage: {args.ref} = {commit[:12]}, the whole suite", flush=True)
                scratch = Path(tmp) / "scratch"
                scratch.mkdir()
                code, fresh = run(tree, scratch)
                drift = map_drift(fresh, tree / MAP) if fresh.exists() else None
                if args.write_map and fresh.exists():
                    shutil.copyfile(fresh, args.write_map)
                    print(f"master_coverage: wrote the coverage map to {args.write_map}")
            finally:
                git("worktree", "remove", "--force", str(tree), cwd=common, check=False)
        verdict = {0: "passed", 2: NO_VERDICT}.get(code, "FAILED")
        record = {
            "sha": commit,
            "verdict": verdict,
            "finished": dt.datetime.now(dt.UTC).isoformat(timespec="seconds"),
            "map_drift": drift,
        }
        (state / "last.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f"master_coverage: {commit[:12]}: whole-suite coverage and q-unit {verdict}")
    if drift:
        print(f"master_coverage: {MAP} differs from this run's map in {drift} line(s)")
    return code


if __name__ == "__main__":
    sys.exit(main())
