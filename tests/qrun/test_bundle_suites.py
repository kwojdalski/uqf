"""Each sidecar bundle's own tests, with the bundle installed into a copy (#1808).

scripts/dev/bundle_suite.py is the backend, unchanged: it copies the checkout,
installs the bundle with the real installer, runs the bundle's Python tests and
then the WHOLE q suite in the copy - which also proves the installed bundle
leaves every other test passing. A bundle's tests never enter the tree, so
nothing else runs them on KDB-X (CI's PeachQ q job installs every bundle into
the tree it runs, scripts/peachq/full_suite.py --bundles).

scripts/test.py's bundles lane until #1808: part of its release run `all`, and
so `-m release` here - a whole q suite per bundle is minutes each. One test per
bundle, so a failure names the bundle.

The fast half is not opt-in (#3025): `bundle_suite.py --load` installs each
bundle and loads the tree, running no test - seconds, the `bundle-load` hook's
check. Its tests below run whenever KDB-X is there.
"""

from __future__ import annotations

import shutil
import sys
from pathlib import Path

import pytest
from qrun_support import assert_passed, q_env, run_process

from uqs.stack.bundles import MANIFEST

REPO = Path(__file__).resolve().parents[2]

#: A bundle installs and runs the whole q suite; past this it is stuck.
BUNDLE_TIMEOUT = 2400

#: Every bundle under sidecars/, read at collection: names only.
BUNDLES = sorted(p.parent for p in (REPO / "sidecars").glob(f"*/{MANIFEST}"))


@pytest.mark.release
@pytest.mark.kdbx
@pytest.mark.parametrize("bundle", BUNDLES, ids=lambda p: p.name)
def test_the_bundle_installs_and_its_tests_pass(bundle: Path, kdbx: Path) -> None:
    run = run_process(
        [sys.executable, "scripts/dev/bundle_suite.py", str(bundle), "--q", str(kdbx)],
        cwd=REPO, env=q_env(kdbx), timeout=BUNDLE_TIMEOUT, q_errors=False,
    )  # fmt: skip
    assert_passed(run, f"scripts/dev/bundle_suite.py {bundle.name}")


#: Every bundle installs and loads in about a second; past this one is stuck.
LOAD_TIMEOUT = 300


def _load(kdbx: Path, *bundles: Path):
    return run_process(
        [sys.executable, "scripts/dev/bundle_suite.py", "--load", *map(str, bundles),
         "--q", str(kdbx)],
        cwd=REPO, env=q_env(kdbx), timeout=LOAD_TIMEOUT, q_errors=False,
    )  # fmt: skip


@pytest.mark.kdbx
def test_every_bundle_loads_against_the_tree(kdbx: Path) -> None:
    """The bundle-load hook's run, over every bundle under sidecars/."""
    run = _load(kdbx)
    assert_passed(run, "scripts/dev/bundle_suite.py --load")
    for bundle in BUNDLES:
        assert f"{bundle.name}: loads" in run.output, run.output


@pytest.mark.kdbx
def test_a_bundle_whose_example_lacks_a_plant_column_does_not_load(
    kdbx: Path, tmp_path: Path
) -> None:
    """#3000's break, rebuilt in a copy: market_data gained two_sided_rid and
    the databento bundle's transform example did not. The load fails, naming
    the bundle, its file, the transform and the missing column - and a bundle
    that does load still says so beside it."""
    broken = tmp_path / "databento"
    shutil.copytree(REPO / "sidecars" / "databento", broken)
    job = broken / "eq_orderbook.q"
    text = job.read_text()
    without = text.replace("; two_sided_rid:2#0N", "")
    assert without != text, "eq_orderbook.q's market_data example no longer has two_sided_rid"
    job.write_text(without)
    run = _load(kdbx, broken, REPO / "sidecars" / "flink")
    assert run.returncode == 1, run.output
    failure = next(line for line in run.output.splitlines() if "does not load" in line)
    assert failure.startswith("databento: does not load - "), run.output
    for part in (
        "eq_orderbook.q",
        "market_data_from_eq_orderbook",
        "missing column(s) two_sided_rid",
    ):
        assert part in failure, failure
    assert "flink: loads" in run.output
    assert "bundles that do not load: databento" in run.output


@pytest.mark.parametrize("engine", ["kdbx", "peachq"])
def test_a_bundle_the_installer_or_the_generators_would_refuse_does_not_load(
    engine: str, request, tmp_path: Path
) -> None:
    """A top-level line without its `;` printed while the tree loaded, which the generators
    read as their JSON; and `uqs job install` refuses a query --trace cannot see."""
    noisy, untraced = tmp_path / "mockups", tmp_path / "kdbx_vs_peachq"
    for copy, job, line in (
        (noisy, "mock_mids.q", "`printed_while_loading"),
        (untraced, "q_benchmark.q", '.qpipe.source.q_benchmark.zz:{[h] h"select from t"};'),
    ):
        shutil.copytree(REPO / "sidecars" / copy.name, copy)
        with (copy / job).open("a") as f:
            f.write(f"\n{line}\n")
    run = _load(Path(request.getfixturevalue(engine)), noisy, untraced)
    assert run.returncode == 1, run.output
    assert "mockups: does not load - it prints while it loads" in run.output, run.output
    assert "`printed_while_loading" in run.output, run.output
    refused = "kdbx_vs_peachq: does not load - does not install - queries --trace cannot see"
    assert refused in run.output, run.output


def test_every_bundle_is_collected() -> None:
    """Discovery parity: bundle_suite.py's own list, by its own rule."""
    assert BUNDLES, "sidecars/ holds no bundle"
    assert {p.name for p in BUNDLES} == {
        p.name for p in (REPO / "sidecars").iterdir() if (p / MANIFEST).is_file()
    }
