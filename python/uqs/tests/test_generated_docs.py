"""Guards on `scripts/generate/operational_docs.py`, the generator of
derive.py's `operational-docs` target.

The decision those questions record: operational docs are generated at
build, committed so a clone has them, and checked in CI — and where the
source and the document disagree, **the source is right by definition**.

These tests exist because the document is worthless if nothing notices it
going stale, and that is not hypothetical here: the hand-written
`docs/architecture/stack.md` listed uqf's processes in prose and had already lost
`tap1`, which had been in the registry since the tap pipeline landed. Nobody
noticed, because prose cannot fail.
"""

from __future__ import annotations

import importlib.util
import os
import re
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
DERIVE = REPO / "scripts" / "generate" / "derive.py"
GENERATOR = REPO / "scripts" / "generate" / "operational_docs.py"
GENERATED = REPO / "docs" / "reference" / "processes.md"

_spec = importlib.util.spec_from_file_location("derive", DERIVE)
assert _spec and _spec.loader
derive = importlib.util.module_from_spec(_spec)
sys.modules["derive"] = derive
_spec.loader.exec_module(derive)
# Through derive.load, so a test that patches it patches what the target runs.
gen = derive.load("operational_docs")

from uqs.model.pipelines import PIPELINE_OFFSETS  # noqa: E402
from uqs.model.registry import DEFAULT_BASE_PORT, PIPELINES  # noqa: E402
from uqs.portexpr import resolve  # noqa: E402


def test_the_generator_and_its_output_both_exist():
    """A missing generator or output would make every check below vacuous."""
    assert GENERATOR.is_file()
    assert GENERATED.is_file()


def test_the_committed_document_matches_the_registry():
    """The CI-facing check, run here too so a commit cannot land stale.

    `--check` regenerates in memory and diffs; this asserts the exit code
    rather than re-deriving the comparison, so the test and CI agree by
    construction rather than by coincidence.
    """
    result = subprocess.run(
        [sys.executable, str(DERIVE), "operational-docs", "--check"],
        capture_output=True,
        text=True,
        cwd=REPO,
    )
    assert result.returncode == 0, result.stderr


@pytest.mark.parametrize(
    ("name", "value"),
    [("UQS_RUNTIME", "torq"), ("UQS_RUNTIME", "no-such-runtime"), ("TORQAPPHOME", "/no/such")],
)
def test_the_document_does_not_depend_on_the_shell_s_stack(monkeypatch, name, value):
    """processes.md read the vendored rows through UQS_RUNTIME, TORQHOME,
    TORQAPPHOME and UQS_DATA_ROOT, so one shell's --check passed what another's
    failed (GATES-19). Every one is unset for the render."""
    expected = gen.render()
    monkeypatch.setenv(name, value)
    assert gen.render() == expected
    assert os.environ[name] == value, "the caller's environment is restored"


def test_check_fails_on_a_stale_document(monkeypatch, capsys):
    """A checker nobody has seen fail might be comparing nothing.

    Makes the generator's rendering of the document differ from the committed
    file, and requires `--check` to exit non-zero and say so. The difference
    is made on the generated side, in this process: this test used to edit the
    committed file and restore it, and under pytest-xdist another worker
    reading docs/reference/processes.md in that window saw the edited copy.
    """
    committed = GENERATED.read_text()
    monkeypatch.setattr(
        gen, "render", lambda: committed.replace("# uqf stack processes", "# Edited by hand", 1)
    )
    assert derive.main(["operational-docs", "--check"]) == 1
    err = capsys.readouterr().err
    assert "docs/reference/processes.md is stale" in err
    assert GENERATED.read_text() == committed


def test_every_bundle_process_has_a_locked_port():
    """A bundle's process left out of the lock took the next free offset in the
    tree that installed it, so its port moved with the other bundles beside it."""
    from uqs.model.registry import read_port_lock

    bundled = gen.bundle_offsets()
    assert {"lob_measure1", "pagerduty1"} <= set(bundled)
    locked = read_port_lock(REPO)
    assert {n: locked.get(n) for n in bundled} == bundled


def test_every_pipeline_appears_in_the_document():
    """The failure that motivated this: `tap1` was missing from the prose.

    Generated output cannot omit a pipeline, but this asserts the property
    directly rather than trusting the loop — if someone adds a filter to the
    generator, this is what catches it.
    """
    text = GENERATED.read_text()
    missing = [p.procname for p in PIPELINES if f"`{p.procname}`" not in text]
    assert not missing, f"generated document omits {missing}"


def test_the_ports_shown_are_the_resolved_ones():
    """`Pipeline.offset` is None for every auto-allocated pipeline.

    Only `fxfeed1` pins an offset; the rest are allocated contiguously and
    live in `PIPELINE_OFFSETS`. Reading the raw field produced a TypeError
    comparing None to int, and a laxer version of that bug would have
    printed the base port for eight of the nine processes.
    """
    text = GENERATED.read_text()
    for name, offset in PIPELINE_OFFSETS.items():
        port = gen.DEFAULT_BASE_PORT + offset
        row = next((ln for ln in text.splitlines() if ln.startswith(f"| `{name}` |")), None)
        assert row, f"no row for {name}"
        assert str(port) in row, f"{name} should show port {port}, row was: {row}"


def test_the_document_carries_a_do_not_edit_banner():
    """Without it the next person edits the output and loses the edit."""
    assert "DO NOT EDIT" in GENERATED.read_text().splitlines()[0]


def test_the_generator_refuses_when_the_edges_disagree(monkeypatch):
    """A diagram from a wrong declaration is worse than a stale one.

    It looks authoritative. So the generator refuses rather than rendering
    unverified edges — verified by making the edge check report a problem.
    """
    monkeypatch.setattr(
        gen, "verify_pipeline_edges", lambda _dir, _pipelines: ["cross1: declares nonsense"]
    )
    try:
        gen.render()
    except SystemExit as exc:
        assert "refusing to generate" in str(exc)
        assert "cross1" in str(exc)
    else:
        raise AssertionError("render() should refuse when the edge check fails")


def test_the_vendored_count_is_read_not_remembered():
    """`docs/architecture/stack.md` says "the vendored 14-process stack" in prose.

    The real count is whatever `process.csv` holds, and a number in prose is
    a number nobody re-counts. This asserts the generator reports the read
    value rather than a literal.
    """
    vendored = [r["procname"] for r in gen._vendored_rows()]
    text = GENERATED.read_text()
    assert f"**{len(vendored)} vendored processes**" in text
    ours = {p.procname for p in PIPELINES}
    assert not (set(vendored) & ours), "uqf's own processes must not be counted as vendored"


def test_the_vendored_ports_are_resolved_from_their_rows():
    """Each vendored process is listed with its port at the default base, read
    from its own process.csv cell - the hand-kept table this replaced (#1837)
    had already dropped reporter1 and the dq processes."""
    text = GENERATED.read_text()
    for row in gen._vendored_rows():
        port = resolve(row["port"], {"KDBBASEPORT": str(DEFAULT_BASE_PORT)})
        assert port is not None, f"{row['procname']}'s port cell {row['port']!r} does not resolve"
        assert f"| `{row['procname']}` | {port} | {row['proctype']} |" in text


def test_the_prose_architecture_doc_is_consistent_with_the_registry():
    """`docs/architecture/stack.md` is authored — diagrams and explanation — but the
    process names in it are facts, and facts in prose go stale.

    This is the check that would have caught the missing `tap1`. It is
    deliberately here rather than in the generator: the README stays
    hand-written (which of the stack's parts its three d2 diagrams show is a
    judgement), so the right gate is one that verifies its facts, not one that
    overwrites its wording.
    """
    readme = (REPO / "docs" / "architecture" / "stack.md").read_text()
    missing = [p.procname for p in PIPELINES if not re.search(rf"\b{p.procname}\b", readme)]
    assert not missing, (
        f"docs/architecture/stack.md does not mention {missing}; it is "
        f"authored prose, so add "
        f"them there by hand — or if the diagram deliberately omits a process, say so "
        f"in the text and this test will still fail, which is the prompt to reconsider"
    )
