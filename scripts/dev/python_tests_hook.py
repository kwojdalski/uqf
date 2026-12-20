"""The `python-tests` pre-push hook: the Python tests a push reaches (#1879, #1965).

It runs at `git push`, not at commit (#1965): pre-commit hands it the pushed
range in PRE_COMMIT_FROM_REF/PRE_COMMIT_TO_REF, and the paths that range
changes stand where the staged paths stood. Run by hand or at commit it still
reads what is staged.

Never the whole suite by default: CI runs that, on every pull request that can
reach a Python test (scripts/dev/ci_scope.py), on a clean Linux checkout. Two
records say what each test depends on, both at the repository root and both
gitignored, and a commit runs the union of what they select:

* testmon's `.testmondata` - the Python each test EXECUTES. When a .py file is
  staged, `pytest --testmon --testmon-forceselect` runs the tests whose
  recorded execution touches what changed (and any new or changed test).
* `.testreach.json` (scripts/dev/python_test_reach.py) - what each test READS,
  LISTS and STARTS, which testmon cannot see. When anything else is staged -
  a .q, a CSV, a document, a config - the record picks the tests that read
  it, list its directory (when it is added or deleted), or start a process
  that can see it: a q, for a .q file or a file a q file names
  (scripts/dev/q_test_impact.py's q_readers, the literal edge of its graph), and
  a Python child or an unknown program, for any file. A .py file testmon has
  no record of - a gate a test runs as a script - picks the tests that start
  a Python child.

A PUSH IS LIGHT (#3018): it runs only the tests that touch a changed file BY
NAME - read it, list its directory, run it as a script, start a program
reading its tree - and testmon's pick. The fan-out the record also supports
- a .q change reaching every Python test that starts a q (a Python-started q
loads the whole tree, outside both records and the q graph), any change
reaching every test that starts a Python child or an unseen process - is
CI's PeachQ Python shards', which run every test; `--wide` adds it here. The
q suites themselves are the q-tests hook's, selected by the graph.

THE WHOLE SUITE ONLY WHEN THIS CANNOT DECIDE:

* UQF_HOOKS_FULL=1 (scripts/dev/hooks_full.py) - full mode, asked for;
* nothing staged - a manual run, or `pre-commit run --all-files`;
* a file that shapes every test: a conftest.py, pyproject.toml, uv.lock, or
  the recorder and this hook themselves.

No record yet to decide with runs the test files the push adds or changes,
recording nothing (a few modules' record would read as the whole suite's);
with `--wide`, the whole suite.

Every run updates both records - the whole suite rewrites them - so a run
leaves them current for the next. They are this worktree's own (#3018): kept
at its root, and copied to SHARED/<worktree key> in git's common directory -
the key a hash of the worktree's path and a token in its own git directory,
so a worktree made again at a removed one's path starts afresh (#3268) -
from which only the same worktree restores them; a removed worktree's copy
is pruned. A worktree never starts from another's: a record written on
another branch held reads of files this tree has not got (#2276), and two
worktrees pushing at once overwrote each other's.

Every run leaves out the q_backend tests: q-tests runs the worked examples,
q-docs the docs' q blocks, each on the interpreter it requires (#1808).

A test that JUDGES the reach record (marked `judges_reach_record`, today
test_ci_scope's check that CI and the record agree about web/) runs after
the others, once their reads are merged into the record (#2273). Run beside
them, it judged the record the push was about to correct: a branch adding a
web/ file failed the check against a record from before the file existed,
and an identical second push passed. A scan the push does not reach but
whose record predates a web/ file the tree now has (one master added) is
rerun before the judges too (python_test_reach.stale_scans, #2276).

    uv run python scripts/dev/python_tests_hook.py            # what the hook runs
    uv run python scripts/dev/python_tests_hook.py --dry-run  # say what it would run
"""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
from collections.abc import Callable, Iterable
from dataclasses import dataclass, field
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent


def _sibling(name: str):
    spec = importlib.util.spec_from_file_location(name, HERE / f"{name}.py")
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules.setdefault(name, module)
    spec.loader.exec_module(module)
    return module


_git = _sibling("_git")
hooks_full = _sibling("hooks_full")
python_test_reach = _sibling("python_test_reach")

#: pytest-testmon's database, at the rootdir it records against.
TESTMON_DATA = REPO / ".testmondata"
#: What each test reads, lists and starts (scripts/dev/python_test_reach.py).
REACH_DATA = python_test_reach.RECORD
#: Where each worktree keeps a copy of its records, under git's common directory.
SHARED = "uqf-test-records"

#: A change here shapes every test, so every test runs.
SHAPES_EVERY_TEST = {
    "pyproject.toml": "the pytest configuration and the dependencies",
    "uv.lock": "the dependencies",
    "scripts/dev/python_test_reach.py": "the recorder this hook selects by",
    "scripts/dev/python_tests_hook.py": "this hook",
}

#: The tests a q hook runs at commit (the q_backend marker, conftest.py) are
#: left out: q-tests runs the worked examples and q-docs the docs' q blocks,
#: each on the interpreter it requires, so a commit runs each test once (#1808).
NOT_Q_HOOKS = "not q_backend"
#: The marker of a test that judges the reach record: it runs after the record
#: is rewritten, never beside the tests that rewrite it (#2273).
JUDGES_RECORD = "judges_reach_record"
#: The tree the judges hold the record to: test_ci_scope's web/ rule.
JUDGED = "web/"
PYTEST = ["uv", "run", "pytest", "-q"]
#: The tests themselves, spread over the cores; a judge runs alone after them.
SPREAD = ["-n", "auto", "--dist", "loadgroup"]
#: pytest's exit status when nothing was selected: nothing failed.
NO_TESTS = 5


def staged_changes(environ: dict[str, str] | None = None) -> list[tuple[str, str]]:
    """(status letter, path) for each path the push - or, outside a push, the
    commit - adds, changes or deletes; a rename is its old path deleted and its
    new one added. A pre-push hook gets the pushed range from pre-commit."""
    env = os.environ if environ is None else environ
    start, end = env.get("PRE_COMMIT_FROM_REF"), env.get("PRE_COMMIT_TO_REF")
    which = [start, end] if start and end else ["--cached"]
    return _git.changed(*which, cwd=REPO)


def testmon_files(data: Path = TESTMON_DATA) -> set[str] | None:
    """The source files testmon's record says some test executed, or None
    when there is no record it can be asked about."""
    if not data.is_file():
        return None
    try:
        return _read_file_fp(data)
    except sqlite3.Error:
        pass
    # testmon keeps its record in WAL mode, and a read-only open of a WAL
    # database whose -shm file is gone (the state at rest) cannot start: SQLite
    # needs to create it. Read a private copy - the database and any -wal
    # beside it - instead, so a readable record is never taken for none (#3268).
    with tempfile.TemporaryDirectory(prefix="testmon-") as tmp:
        copy = Path(tmp) / data.name
        try:
            shutil.copyfile(data, copy)
            wal = data.with_name(f"{data.name}-wal")
            if wal.is_file():
                shutil.copyfile(wal, copy.with_name(f"{copy.name}-wal"))
            return _read_file_fp(copy, read_only=False)
        except (OSError, sqlite3.Error) as err:
            print(
                f"python-tests: cannot read {data} ({err}); treated as no record", file=sys.stderr
            )
            return None


def _read_file_fp(data: Path, *, read_only: bool = True) -> set[str]:
    """The distinct filenames in testmon's `file_fp` table at `data`."""
    uri = f"file:{data}?mode=ro" if read_only else f"file:{data}"
    db = sqlite3.connect(uri, uri=True)
    try:
        rows = db.execute("SELECT DISTINCT filename FROM file_fp").fetchall()
    finally:
        db.close()
    return {row[0] for row in rows}


def _is_test_module(path: str) -> bool:
    """A test file pytest collects: testmon runs a new or changed one itself.
    A Python one only: a tests/q/test_*.q suite handed to pytest is "not
    found", exit 4 (#3316)."""
    p = Path(path)
    return p.suffix == ".py" and p.name.startswith("test_") and "/tests/" in f"/{path}"


@dataclass
class Decision:
    """What a commit runs: `full`, or `testmon`'s selection and/or `tests`
    (nodeid -> why) from the reach record; nothing when neither is asked for."""

    why: str
    full: bool = False
    testmon: bool = False
    tests: dict[str, str] = field(default_factory=dict)
    #: Test modules run as they are, recording nothing: what a push without
    #: records runs - the test files it changes (#3018).
    modules: list[str] = field(default_factory=list)
    #: Whether its runs add to the reach record: not when there is none yet, or
    #: a partial run would write one that later pushes trust as whole.
    record_reach: bool = True

    @property
    def mode(self) -> str:
        if self.full:
            return "full"
        return "picked" if self.testmon or self.tests or self.modules else "none"


def decide(
    changes: list[tuple[str, str]],
    *,
    full_mode: bool,
    known: set[str] | None,
    record: dict | None,
    q_readers: Callable[[Iterable[str]], dict[str, list[str]]],
    wide: bool = False,
) -> Decision:
    """Which tests `changes` reach; the whole suite only when that cannot be
    decided (see the module docstring). `wide` adds the fan-out - every test
    that starts a q, a Python child or an unseen process - and makes a missing
    record mean the whole suite rather than the test files changed."""
    if full_mode:
        return Decision(f"{hooks_full.ENV}=1", full=True)
    if not changes:
        return Decision("nothing staged (a manual or --all-files run)", full=True)
    for _, path in changes:
        if Path(path).name == "conftest.py":
            return Decision(f"a conftest changed ({path}), which shapes the tests under it", True)
        if path in SHAPES_EVERY_TEST:
            return Decision(f"{path} changed: {SHAPES_EVERY_TEST[path]}", full=True)
    python = [(s, p) for s, p in changes if p.endswith(".py")]
    other = [(s, p) for s, p in changes if not p.endswith(".py")]
    unseen = [
        p for s, p in python if s != "D" and not _is_test_module(p) and p not in (known or ())
    ]
    no_testmon = bool(python) and known is None
    no_reach = bool(other or unseen) and record is None
    missing = (
        f"no testmon record yet ({TESTMON_DATA.name}) to select with"
        if no_testmon
        else f"no record yet ({REACH_DATA.name}) of what the tests read and start"
        if no_reach
        else None
    )
    if missing and wide:
        return Decision(missing, full=True)
    changed = sorted({p for s, p in changes if s != "D" and _is_test_module(p)})
    # Only testmon's record is missing: the reach record still picks what the other files reach.
    if missing and not (no_testmon and not no_reach and other):
        # Only the reach record is missing: testmon still picks what the Python files reach.
        testmon = bool(python) and not no_testmon
        return Decision(
            f"{missing}: {'testmon for the Python files and ' if testmon else ''}"
            f"the {len(changed)} test file(s) the push changes; CI runs the rest, "
            f"and {hooks_full.ENV}=1 runs the whole suite here and writes the records",
            testmon=testmon,
            modules=changed,
            record_reach=record is not None,
        )

    tests: dict[str, str] = {}
    if other or unseen:
        assert record is not None
        reads = q_readers([p for _, p in other]) if other else {}
        tests = python_test_reach.reached(
            record, other + [(s, p) for s, p in python], reads, wide=wide
        )
        for path in unseen if wide else ():
            for kind in ("python", "other"):
                for nodeid in python_test_reach.starters(record, kind):
                    tests.setdefault(nodeid, f"starts a child that may run {path}")
    parts = []
    if python:
        parts.append(f"testmon for {len(python)} Python file(s)")
    if other or unseen:
        parts.append(
            f"{len(tests)} test(s) the record says reach {len(other) + len(unseen)} other file(s)"
        )
    return Decision(
        "; ".join(parts),
        testmon=bool(python) and not no_testmon,
        tests=tests,
        modules=changed if no_testmon else [],
        record_reach=record is not None,
    )


# --- the records, one copy per worktree ---------------------------------------


#: In each worktree's own git directory: a token made the first time the
#: worktree is asked who it is. `git worktree remove` deletes that directory,
#: so a worktree made again at the same path gets a new one.
TOKEN = "uqf-worktree-id"


def identity(root: Path = REPO, *, create: bool = True) -> str:
    """Which worktree this is: its top-level path and its token, or "" when
    it is no git worktree (or, with `create` off, has no token yet). A path
    alone named a removed worktree's successor as the same one, which then
    restored records from a branch it has not got (#3268)."""
    top = Path(root).resolve()
    try:
        gitdir = subprocess.run(
            ["git", "rev-parse", "--absolute-git-dir"],
            capture_output=True,
            text=True,
            check=True,
            cwd=top,
        ).stdout.strip()
    except subprocess.CalledProcessError, FileNotFoundError, NotADirectoryError:
        return ""
    token_file = Path(gitdir) / TOKEN
    if not token_file.is_file():
        if not create:
            return ""
        token_file.write_text(os.urandom(8).hex() + "\n")
    return f"{top}\t{token_file.read_text().strip()}"


def worktree_key(root: Path = REPO) -> str:
    """This worktree's own name under SHARED: its identity (its path, outside
    git), hashed."""
    name = identity(root) or str(Path(root).resolve())
    return hashlib.sha256(name.encode()).hexdigest()[:12]


#: The file in each SHARED/<key> naming the worktree that wrote it.
OWNER = "owner"
#: A record younger than this is never pruned: its worktree may be writing it.
PRUNE_GRACE = 3600.0


def prune(shared_root: Path, keep: Path | None = None, *, now: float | None = None) -> list[str]:
    """Remove each SHARED/<key> whose worktree is gone - its owner file names a
    path that is no longer that worktree, or it has none (written before
    owners were) - and is older than PRUNE_GRACE; the names removed. Without
    it every worktree ever made kept its records here for good (#3268)."""
    if not shared_root.is_dir():
        return []
    moment = time.time() if now is None else now
    removed = []
    for entry in sorted(shared_root.iterdir()):
        if not entry.is_dir() or (keep is not None and entry == keep):
            continue
        try:
            if moment - entry.stat().st_mtime < PRUNE_GRACE:
                continue
            owner = (entry / OWNER).read_text().strip() if (entry / OWNER).is_file() else ""
        except OSError:
            continue
        path = owner.split("\t", 1)[0]
        if owner and Path(path).is_dir() and identity(Path(path), create=False) == owner:
            continue
        shutil.rmtree(entry, ignore_errors=True)
        removed.append(entry.name)
    return removed


def shared_dir(root: Path = REPO) -> Path | None:
    """This worktree's directory under SHARED, in git's common directory, or
    None outside git. Keyed by worktree (#3018): one worktree's records never
    seed or overwrite another's."""
    try:
        common = subprocess.run(
            ["git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
            capture_output=True,
            text=True,
            check=True,
            cwd=root,
        ).stdout.strip()
    except subprocess.CalledProcessError, FileNotFoundError:
        return None
    return Path(common) / SHARED / worktree_key(root) if common else None


def seed(records: Iterable[Path], shared: Path | None) -> list[str]:
    """Copy each record this worktree lacks from `shared`; the names copied."""
    copied = []
    for local in records:
        source = shared / local.name if shared else None
        if not local.exists() and source and source.is_file():
            shutil.copyfile(source, local)
            copied.append(local.name)
    return copied


def publish(records: Iterable[Path], shared: Path | None, root: Path = REPO) -> None:
    """Write each record back to `shared`, whole: a reader never sees half of one."""
    if shared is None:
        return
    shared.mkdir(parents=True, exist_ok=True)
    if owner := identity(root):
        (shared / OWNER).write_text(owner + "\n")
    for local in records:
        if local.is_file():
            tmp = shared / f".{local.name}.{os.getpid()}"
            shutil.copyfile(local, tmp)
            os.replace(tmp, shared / local.name)


# --- running -----------------------------------------------------------------


def commands(
    decision: Decision, ids_file: Path, reach: Path, *, judges: bool = False
) -> list[list[str]]:
    """The pytest runs `decision` takes, each recording into the records.

    `judges` False: every test it selects but those that judge the reach
    record. True: the same selection, only those - run once the first runs
    have written the record they judge (`reach` is then the record itself)."""
    reaching = decision.full or decision.record_reach
    if judges and not reaching:
        return []  # no record to judge
    record = ["--testmon", *(["--record-reach", str(reach)] if reaching else [])]
    if judges:
        base = [*PYTEST, "-m", f"{JUDGES_RECORD} and {NOT_Q_HOOKS}"]
    else:
        base = [*PYTEST, *SPREAD, "-m", f"{NOT_Q_HOOKS} and not {JUDGES_RECORD}"]
    if decision.full:
        return [[*base, *record]]
    runs = []
    modules = [m for m in decision.modules if (REPO / m).is_file()]
    if modules and not judges:
        # No record to add to: a few modules' runs would read as a whole one's.
        runs.append([*base, *modules])
    if decision.testmon:
        runs.append([*base, *record, "--testmon-forceselect"])
    if decision.tests:
        modules = sorted({t.split("::", 1)[0] for t in decision.tests})
        modules = [m for m in modules if (REPO / m).is_file()]
        if modules:
            runs.append([*base, *record, "--select-tests", str(ids_file), *modules])
    return runs


def run(decision: Decision, *, dry_run: bool = False) -> int:
    """Run what `decision` selects: the tests, then the record's judges against
    the record those tests have just rewritten. The worst exit status, with
    pytest's "nothing selected" counted a pass - unless the record's whole
    selection ran nowhere (_nothing_selected_ran)."""
    with tempfile.TemporaryDirectory(prefix="python-tests-") as tmp:
        ids_file = Path(tmp) / "tests.txt"
        ids_file.write_text("\n".join(sorted(decision.tests)) + "\n")
        # The whole suite rewrites the reach record rather than adding to it.
        reach = Path(tmp) / REACH_DATA.name if decision.full else REACH_DATA
        if dry_run:
            for cmd in [
                *commands(decision, ids_file, reach),
                *commands(decision, ids_file, REACH_DATA, judges=True),
            ]:
                print(" ".join(cmd))
            return 0
        first = commands(decision, ids_file, reach)
        codes = _run_each(first)
        code = _worst(codes)
        if decision.full and reach.is_file():
            shutil.move(reach, REACH_DATA)
        judges = commands(decision, ids_file, REACH_DATA, judges=True)
        stale = _stale_scans() if judges else set()
        if stale:
            # A scan recorded before a web/ file was added, and not rerun by
            # this push (the file came from master, say): rerun it first (#2276).
            print(
                f"python-tests: {len(stale)} scan(s) recorded before {JUDGED} changed", flush=True
            )
            stale_ids = Path(tmp) / "stale.txt"
            stale_ids.write_text("\n".join(sorted(stale)) + "\n")
            rescan = Decision("stale scans", tests=dict.fromkeys(stale, "stale"))
            code = _worst(_run_each(commands(rescan, stale_ids, REACH_DATA))) or code
        judged_codes = _run_each(judges)
        judged = _worst(judged_codes)
    return code or judged or _nothing_selected_ran(decision, first + judges, codes + judged_codes)


def _nothing_selected_ran(decision: Decision, runs: list[list[str]], codes: list[int]) -> int:
    """1 when the record selected tests and every run given that selection
    found none to run, else 0. "Nothing selected" passes a run on its own - a
    selection of judges only leaves the other run empty - but a whole
    selection that ran nowhere is a misread ids file or a stale record, and
    passing it reported green with the reached tests never run (#3316)."""
    picked = [rc for cmd, rc in zip(runs, codes, strict=True) if "--select-tests" in cmd]
    if not decision.tests or not picked or any(rc != NO_TESTS for rc in picked):
        return 0
    print(
        f"python-tests: the record selected {len(decision.tests)} test(s) and none of them "
        "was collected - a stale record, or an id the selection could not match. "
        f"{hooks_full.ENV}=1 git push runs the whole suite and rewrites the record.",
        file=sys.stderr,
    )
    return 1


def _stale_scans() -> set[str]:
    """The tests this tree recorded whose scan of JUDGED misses a file it has
    now. Another worktree's are not judged here, so are not rerun either."""
    record = python_test_reach.load(REACH_DATA)
    if record is None:
        return set()
    files = [f for f in _sibling("q_test_impact").tracked(REPO) if f.startswith(JUDGED)]
    return python_test_reach.stale_scans(
        record, files, python_test_reach.recorded_here(record, REPO)
    )


def _run_each(runs: list[list[str]]) -> list[int]:
    """Each run's exit status, in order."""
    return [subprocess.run(cmd, cwd=REPO, check=False).returncode for cmd in runs]


def _worst(codes: list[int]) -> int:
    """The first failing status, with "nothing selected" counted a pass."""
    return next((rc for rc in codes if rc not in (0, NO_TESTS)), 0)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--dry-run", action="store_true", help="say what would run, run nothing")
    ap.add_argument(
        "--wide",
        action="store_true",
        help="add the fan-out (every test starting a q or a child) the push leaves to CI",
    )
    args = ap.parse_args()

    shared = shared_dir()
    records = (TESTMON_DATA, REACH_DATA)
    if not args.dry_run:
        for name in seed(records, shared):
            print(f"python-tests: started from the shared {name} ({shared})", flush=True)
    decision = decide(
        staged_changes(),
        full_mode=hooks_full.full(),
        known=testmon_files(),
        record=python_test_reach.load(REACH_DATA),
        q_readers=_sibling("q_test_impact").q_readers,
        wide=args.wide,
    )
    print(f"python-tests: {decision.mode} - {decision.why}", flush=True)
    for nodeid, why in list(sorted(decision.tests.items()))[:5]:
        print(f"  {nodeid}  ({why})")
    if len(decision.tests) > 5:
        print(f"  ... and {len(decision.tests) - 5} more")

    code = run(decision, dry_run=args.dry_run)
    if not args.dry_run:
        publish(records, shared)
        if shared is not None and (gone := prune(shared.parent, keep=shared)):
            print(f"python-tests: pruned the records of {len(gone)} removed worktree(s)")
    return code


if __name__ == "__main__":
    sys.exit(main())
