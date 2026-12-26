"""Run each sidecar bundle's own q tests, installed into a throwaway tree.

A bundle (docs/guides/sidecar-bundles.md) carries its tests beside its jobs,
and installing it never copies them: a q test runs only from tests/q/, where
the tree's runner finds a suite by the tests it holds. So nothing ran a
bundle's tests. This does, without touching the checkout:

  1. copies the checkout's files (tracked, plus untracked ones git does not
     ignore) into a temporary directory;
  2. installs the bundle there with the real installer, as
     `uqs job install` would;
  3. copies the bundle's test_*.q into tests/q/ - there is no list to add them
     to, and a test that enters a namespace with `\\d` is refused (below);
  4. runs the bundle's own Python tests (its test_*.py) with pytest there,
     against the installed connector copies (#1776) - copied beside uqs's
     tests, so its fixtures and helpers apply;
  5. runs the WHOLE q suite there - which also proves the installed bundle
     leaves every other test passing.

    uv run python scripts/dev/bundle_suite.py                    # every bundle under sidecars/
    uv run python scripts/dev/bundle_suite.py sidecars/mockups   # one
    uv run python scripts/dev/bundle_suite.py --install-into DIR # install only, run nothing
    uv run python scripts/dev/bundle_suite.py --load             # install, load, run no test

--load is the fast half (#3025): each bundle installed alone into its own
copy, then the tree loaded there in one q process - src/init.q, then
src/etl/init.q, which loads every declaration under src/etl/, the bundle's
among them. Declarations and transform examples are checked when they are
defined, so a plant table that gained a column the bundle's example lacks, or
a declaration the tree's define machinery now refuses, fails the load, named
by the bundle and q's own message. So does a file that prints as it loads (a
top-level line with no closing `;`): the generators read q's stdout, so every
later install would fail in the tree that has it. And a bundle is held to the
trace check `uqs job install` refuses on (uqs.checks.traced_queries). No test
runs: about a second a bundle, not the minutes of a whole suite. The
`bundle-load` hook runs it on a change to the plant tables, the ETL tree, the
installer or sidecars/, on KDB-X or PeachQ: CI's hooks job runs it on PeachQ
(#3132).

Run through `uv run pytest tests/qrun/test_bundle_suites.py -m release`, a test
per bundle (#1808). --install-into is how CI's
PeachQ lane (scripts/peachq/full_suite.py --bundles) puts every bundle and
its tests into the tree it flattens, so the bundles are tested on every PR
on the q CI has (#925).
"""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from uqs.checks.traced_queries import untraced_in
from uqs.paths import INSTALLED_CONNECTORS, PACKAGE_DIR, TEST_DIR
from uqs.scaffold import write
from uqs.scaffold.plan import FileAction, ScaffoldPlan
from uqs.stack import bundles

REPO = Path(__file__).resolve().parents[2]
SIDECARS = REPO / "sidecars"


def find_bundles(paths: list[str]) -> list[Path]:
    """The bundles named, or every bundle folder under sidecars/."""
    if paths:
        found = [Path(p).resolve() for p in paths]
    else:
        found = sorted(p.parent for p in SIDECARS.glob("*/" + bundles.MANIFEST))
    for folder in found:
        if not bundles.is_bundle(folder):
            raise SystemExit(f"{folder} holds no {bundles.MANIFEST} - it is not a bundle")
    return found


def copy_checkout(into: Path) -> None:
    """The checkout's files at `into`: tracked, and untracked but not ignored,
    so a bundle being written right now is tested as it stands."""
    listed = subprocess.run(
        ["git", "-C", str(REPO), "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
        capture_output=True,
        check=True,
    ).stdout.split(b"\0")
    for rel in (f.decode() for f in listed if f):
        src = REPO / rel
        if src.is_file():
            (into / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, into / rel)


def check_test(test: Path) -> None:
    """Refuse a bundle test that enters a namespace.

    Suites define everything from the root as `.qt.<owner>.<suite>.<name>`
    (tests/lib/discovery.q, #1412): q 4.0 rejects a nested `\\d`, and a suite
    declared that way would be found only by the transitional root-level rule.
    """
    for number, line in enumerate(test.read_text().splitlines(), start=1):
        if line.startswith("\\d .") and line.strip() != "\\d .":
            raise SystemExit(
                f"{test}:{number}: `{line.strip()}` enters a namespace - define "
                ".qt.<owner>.<suite>.<name> from the root instead"
            )


def install(folder: Path, tree: Path) -> list[str]:
    """Install the bundle at `folder` into `tree`, tests included; return the
    test files added to tests/q/."""
    bundle = bundles.read_bundle(folder)
    plan = bundles.plan(bundle, tree)
    actions, names = [], []
    # Every test checked before the bundle is installed, so a refusal leaves the tree as it was.
    for test in sorted(plan.tests):
        check_test(test)
        names.append(test.name)
        target = tree / TEST_DIR / test.name
        if not target.exists():
            actions.append(FileAction(TEST_DIR / test.name, test.read_text()))
        elif target.read_text() != test.read_text():  # the same copy again is a reinstall
            raise SystemExit(f"{target} already exists and differs from {test} - remove it first")
    bundles.install(plan, tree)
    write.apply_plan(ScaffoldPlan(bundle.name, actions), tree)
    return names


#: Where a bundle's Python tests go in the throwaway tree: beside uqs's own, so
#: its conftest fixtures and helpers apply to them.
PY_TEST_DIR = PACKAGE_DIR / "tests"


def python_tests(folder: Path, name: str, tree: Path) -> list[Path]:
    """Copy the bundle's test_*.py into the tree; return where they went."""
    tests = sorted(folder.glob("test_*.py"))
    if not tests:
        return []
    into = tree / PY_TEST_DIR / f"bundle_{name}"
    into.mkdir(parents=True, exist_ok=True)
    for test in tests:
        shutil.copy2(test, into / test.name)
    return [into / t.name for t in tests]


def run_python(name: str, tests: list[Path], tree: Path, timeout: float) -> int:
    """pytest over `tests` in `tree`: uqs imported from the tree's own source (so
    `repo_root()` is the tree, and discovery finds the installed connectors),
    and the bundle's installed connector folder importable by module name."""
    path = [str(tree / PACKAGE_DIR / "src"), str(tree / INSTALLED_CONNECTORS / name)]
    env = dict(os.environ, PYTHONPATH=os.pathsep.join(path))
    return subprocess.run(
        [sys.executable, "-m", "pytest", "-q", "-p", "no:cacheprovider", *map(str, tests)],
        cwd=tree,
        env=env,
        stdin=subprocess.DEVNULL,
        timeout=timeout,
        check=False,
    ).returncode


def run(folder: Path, q: str, timeout: float) -> int:
    """Install `folder` into a copy of the checkout and run its Python tests,
    then the q suite: 0 when both pass. `timeout` is the bundle's whole budget,
    shared by the two runs; running out fails this bundle, not the whole
    command, so the next bundle still runs (#3268)."""
    deadline = time.monotonic() + timeout
    try:
        return _run(folder, q, deadline)
    except subprocess.TimeoutExpired as exc:
        print(
            f"{folder.name}: timed out after {timeout:g}s ({Path(str(exc.cmd[0])).name})",
            file=sys.stderr,
        )
        return 1


def _left(deadline: float) -> float:
    """Seconds left before `deadline`, never negative."""
    return max(0.0, deadline - time.monotonic())


def _run(folder: Path, q: str, deadline: float) -> int:
    with tempfile.TemporaryDirectory(prefix="uqf-bundle-suite-") as tmp:
        tree = Path(tmp)
        copy_checkout(tree)
        try:
            added = install(folder, tree)
        except bundles.BundleError as exc:
            print(f"{folder.name}: does not install - {exc}", file=sys.stderr)
            return 1
        print(f"== {folder.name}: installed; its tests: {' '.join(added) or 'none'} ==", flush=True)
        if not added:
            print(f"{folder.name}: carries no test_*.q - nothing of its own was run", flush=True)
        name = bundles.read_bundle(folder).name
        if tests := python_tests(folder, name, tree):
            print(f"== {folder.name}: its Python tests ==", flush=True)
            if run_python(name, tests, tree, _left(deadline)) != 0:
                print(f"{folder.name}: its Python tests failed", file=sys.stderr)
                return 1
        r = subprocess.run(
            [q, "tests/run_tests.q", "-q"],
            cwd=tree,
            env=os.environ,
            stdin=subprocess.DEVNULL,
            timeout=_left(deadline),
            check=False,
        )
        return r.returncode


#: What the load probe prints when the whole tree loaded, and what it prefixes
#: the error with when it did not.
LOADED = "UQF_BUNDLE_LOADED"
LOAD_FAILED = "UQF_BUNDLE_LOAD_FAILED: "

#: The load every pipeline process does, trapped so q's message comes back on
#: one line: the library, then the ETL tree with every declaration in it. q can
#: exit 0 after a failure part-way, so only LOADED counts as a pass.
LOAD_PROBE = (
    f'@[system;"l src/init.q";{{-2 "{LOAD_FAILED}",x; exit 1}}];\n'
    f'@[system;"l src/etl/init.q";{{-2 "{LOAD_FAILED}",x; exit 1}}];\n'
    f'-1 "{LOADED}";\nexit 0\n'
)
LOAD_SCRIPT = ".uqf_bundle_load.q"


def load_tree(tree: Path, q: str, timeout: float) -> str | None:
    """Load `tree` as a pipeline process does, on `q`; None when it loads,
    else why not - q's own message when the probe trapped one.

    Against the vendored starter pack's schema (TORQAPPHOME unset), as
    uqs.stack.qtree's probe loads: every declaration is loaded, and a managed
    schema without the demo's tables cannot load them all by design."""
    (tree / LOAD_SCRIPT).write_text(LOAD_PROBE)
    env = {k: v for k, v in os.environ.items() if k != "TORQAPPHOME"}
    try:
        r = subprocess.run(
            [q, LOAD_SCRIPT, "-q"],
            cwd=tree,
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return f"the tree did not load within {timeout:g}s"
    printed = r.stdout.splitlines()
    if LOADED in printed:
        if noise := [line for line in printed if line.strip() and line != LOADED]:
            return "it prints while it loads, and the generators read what q prints - end each " + (
                "top-level line with `;`:\n" + "\n".join(noise[:8])
            )
        return None
    said = [line for line in r.stderr.splitlines() if line.startswith(LOAD_FAILED)]
    if said:
        return said[0].removeprefix(LOAD_FAILED)
    tail = "\n".join((r.stderr or r.stdout).strip().splitlines()[-8:]) or "(nothing)"
    return f"the tree did not load (exit {r.returncode}, and no {LOADED}):\n{tail}"


def check_load(folder: Path, q: str, timeout: float) -> str | None:
    """Install the bundle at `folder` alone into a copy of the checkout and load
    the tree there; None when it loads, else why not. Nothing is written to
    the checkout, and the bundle's tests are neither copied nor run."""
    with tempfile.TemporaryDirectory(prefix="uqf-bundle-load-") as tmp:
        tree = Path(tmp)
        copy_checkout(tree)
        try:
            plan = bundles.plan(bundles.read_bundle(folder), tree)
            if untraced := untraced_in(item.source for item in plan.jobs):
                return "does not install - queries --trace cannot see:\n" + "\n".join(untraced)
            bundles.install(plan, tree)
        except bundles.BundleError as exc:
            return f"does not install - {exc}"
        return load_tree(tree, q, timeout)


def run_load(found: list[Path], q: str, timeout: float) -> int:
    """check_load over `found`, a line per bundle; 1 when any failed."""
    failed = []
    for folder in found:
        started = time.monotonic()
        why = check_load(folder, q, timeout)
        took = time.monotonic() - started
        if why is None:
            print(f"{folder.name}: loads ({took:.1f}s)", flush=True)
        else:
            print(f"{folder.name}: does not load - {why}", file=sys.stderr, flush=True)
            failed.append(folder.name)
    if failed:
        print(f"bundles that do not load: {', '.join(failed)}", file=sys.stderr)
        return 1
    print(f"{len(found)} bundle(s) load against this tree")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("bundles", nargs="*", help="bundle folders (default: sidecars/*)")
    parser.add_argument("--q", default=os.environ.get("QCMD") or "q", help="the q binary")
    parser.add_argument("--timeout", type=float, default=1200, help="seconds per bundle")
    parser.add_argument(
        "--install-into",
        type=Path,
        help="install every bundle, tests included, into this tree and run nothing",
    )
    parser.add_argument(
        "--load",
        action="store_true",
        help="install each bundle into its own copy and load the tree there; run no test",
    )
    args = parser.parse_args(argv)
    if args.install_into is not None:
        for folder in find_bundles(args.bundles):
            added = install(folder, args.install_into)
            print(f"{folder.name}: installed into {args.install_into}; tests {' '.join(added)}")
        return 0
    q = shutil.which(args.q)
    if q is None:
        raise SystemExit(f"no q at {args.q!r}: set QCMD or put q on PATH")
    # Every child that starts a q - the installer evaluating the plant tables (#1781), the
    # suites - starts the one chosen here, not whatever QCMD or PATH names.
    os.environ["QCMD"] = q
    found = find_bundles(args.bundles)
    if not found:
        print(f"no bundles under {SIDECARS.relative_to(REPO)}/ - nothing to test")
        return 0
    if args.load:
        return run_load(found, q, args.timeout)
    failed = [f.name for f in found if run(f, q, args.timeout) != 0]
    if failed:
        print(f"bundle suites failed: {', '.join(failed)}", file=sys.stderr)
        return 1
    print(f"{len(found)} bundle suite(s) passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
