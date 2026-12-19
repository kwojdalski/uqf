"""Tests for `check.py doc-references` (scripts/gates/policy/doc_references.py) -
that it FIRES, and that it stays quiet on the things it must not flag.

The must-not-flag half is the important one here. A documentation gate that
cries wolf gets excluded file by file until it checks nothing, and this one
has four ways to be wrong about a reference that is perfectly fine: a q
projection passes fewer arguments than the function takes and is legal; a
niladic call is `f[]` and passes zero, not one; `src/integrations/data.q`
keeps camelCase names deliberately; and namespaces this tree does not own
(`.Q`, `.servers`, `.z`) are not ours to verify.

Each of those is a case below, and each corresponds to something the first
draft got wrong - the camelCase one reported `.qdata.databentoDir`, a
function that does exist, as missing.
"""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]

# scripts/ is not a package, so the checker is loaded by path - the same
# idiom test_check_q_traps.py uses, and for the same reason.
_SPEC = importlib.util.spec_from_file_location(
    "doc_references", REPO / "scripts" / "gates" / "policy" / "doc_references.py"
)
assert _SPEC and _SPEC.loader
cdr = importlib.util.module_from_spec(_SPEC)
sys.modules["doc_references"] = cdr
_SPEC.loader.exec_module(cdr)


@pytest.fixture
def scan(tmp_path):
    """Run the checker over one markdown file of our choosing, against this
    checkout's contract surface and src/."""
    (tmp_path / "src").symlink_to(REPO / "src")
    surface = tmp_path / cdr.SURFACE
    surface.parent.mkdir(parents=True)
    surface.symlink_to(REPO / cdr.SURFACE)

    def run(markdown: str):
        (tmp_path / "docs" / "doc.md").write_text(markdown)
        return cdr.check(tmp_path)

    return run


# --------------------------------------------------------------- it fires


def test_a_renamed_function_is_reported(scan):
    # The failure this gate exists for: prose left behind by a rename. Two
    # of these were in the tree on the gate's first run.
    problems, _ = scan("see `.qetl.coverage.stage_coverage` for details\n")
    assert len(problems) == 1
    assert "stage_coverage" in problems[0]


def test_too_many_arguments_is_reported(scan):
    problems, _ = scan("call `.qetl.coverage.require_interval[a;b;c]`\n")
    assert len(problems) == 1
    assert "would throw 'rank" in problems[0]


def test_the_line_number_points_at_the_reference(scan):
    problems, _ = scan("first\nsecond\n`.qetl.coverage.nonexistent_name`\n")
    assert ":3:" in problems[0]


# ----------------------------------------------------- it stays quiet


def test_a_correct_call_is_not_reported(scan):
    problems, _ = scan("`.qetl.coverage.stage_completion[ds;v;from;to;rows]`\n")
    assert problems == []


def test_a_projection_is_not_reported(scan):
    # Fewer arguments than the rank is a partially applied function, which is
    # ordinary q and a legitimate thing to write in a document.
    problems, _ = scan("`.qetl.coverage.require_interval[from]`\n")
    assert problems == []


@pytest.mark.parametrize(
    "inside",
    ["`limits;(`max_rows;10000)", '`EURUSD;"2026.01.01;2026.01.02"', 'a;"say \\"x;y\\"";b'],
)
def test_a_semicolon_inside_a_list_or_a_string_separates_no_argument(inside):
    """#2412: only a top-level `;` separates arguments."""
    want = 3 if inside.startswith("a;") else 2
    assert cdr._arg_count(inside) == want


def test_a_call_passing_a_general_list_is_not_reported(scan):
    problems, _ = scan(
        "```q\n.qetl.coverage.stage_completion[ds;(`a;`b);from;to;rows]\n"
        '.qetl.coverage.require_interval["a;b";(1;2)]\n```\n'
    )
    assert problems == []


def test_a_niladic_call_is_not_reported(scan):
    # `f[]` passes zero arguments, not one empty argument. Counting the empty
    # body as an argument would flag every niladic call in the docs.
    problems, _ = scan("`.qetl.coverage.ledger[]`\n")
    assert problems == []


def test_a_camelcase_name_is_not_reported(scan):
    # src/integrations/data.q keeps its original camelCase deliberately. A
    # lowercase-only name pattern truncated this to `.qdata.databento` and
    # reported a function that exists as missing.
    problems, _ = scan("`.qdata.databentoDir[]`\n")
    assert problems == []


def test_namespaces_this_tree_does_not_own_are_ignored(scan):
    # kdb's and TorQ's surfaces are not ours to verify, and a gate that
    # guesses about someone else's API is one people learn to ignore.
    problems, unverifiable = scan("`.Q.dpft`, `.servers.startup[]`, `.z.p`, `.u.upd`, `.hb.hb`\n")
    assert problems == []
    assert unverifiable == {}


def test_an_unknown_namespace_is_counted_not_flagged(scan):
    # It cannot be confirmed OR denied, so reporting it as missing would be a
    # claim the gate cannot support. It is counted instead, so the blind spot
    # stays visible rather than passing silently.
    problems, unverifiable = scan("`.qtorq.safe_timer[]` and `.qtorq.publish`\n")
    assert problems == []
    assert unverifiable == {".qtorq": 2}


@pytest.mark.parametrize("ref", ["`.qetl.coverag.gaps[x]`", "`.qetl.job.boundd.define[n;d]`"])
def test_a_misspelled_namespace_under_a_carried_root_is_reported(scan, ref):
    # #1337: the namespace, not the name, is what went stale. The surface
    # carries `.qetl`, so `.qetl.coverag` is a typo, not a blind spot.
    problems, unverifiable = scan(f"see {ref}\n")
    assert len(problems) == 1
    assert "namespace" in problems[0] and "does not exist" in problems[0]
    assert unverifiable == {}


@pytest.mark.parametrize("ref", ["`.qetl.coverag`", "`.qf.utill`", "`.qetl.nope[a;b]`"])
def test_a_stale_name_under_a_container_namespace_is_reported(scan, ref):
    # .qetl and .qf hold only namespaces: a name that is none of them is stale, not a blind spot
    problems, unverifiable = scan(f"see {ref}\n")
    assert len(problems) == 1 and "does not exist" in problems[0]
    assert unverifiable == {}


def test_a_job_namespace_a_guide_invents_stays_unverifiable(scan):
    # `.qpipe.job.<name>` is named by each declaration, and a guide walking
    # through a new job names one that does not exist yet.
    problems, unverifiable = scan("`.qpipe.job.spreadmon.on_batch` and `.qpipe.io.mine`\n")
    assert problems == []
    assert unverifiable == {".qpipe.job.spreadmon": 1, ".qpipe.io": 1}


def test_nested_modules_and_their_containers_are_verified(scan):
    problems, unverifiable = scan("`.qetl.cfg`, `.qetl.cfg.audit`, `.qetl.job`, `.qpipe.job`\n")
    assert problems == []
    assert unverifiable == {}


# ------------------------------------------------- the real tree stays clean


def test_the_repository_passes_its_own_gate():
    # The gate is only worth having if it runs green on the tree it guards;
    # a checker committed red teaches everyone to ignore its output.
    problems, _ = cdr.check(REPO)
    assert problems == [], "\n".join(problems)


def test_the_gate_actually_reads_documents():
    # The failure mode this repository has hit three times: a check scoped so
    # narrowly it matches almost nothing and passes for that reason. A floor,
    # not an exact count, so adding a document does not edit this test.
    assert len(cdr.doc_files(REPO)) >= 20


def test_every_allowed_missing_entry_names_a_real_file():
    # An exemption for a file that no longer exists is an exemption nobody
    # can evaluate, and it would silently start covering nothing.
    for path, _ref in cdr.ALLOWED_MISSING:
        assert (REPO / path).is_file(), f"{path} is exempted but does not exist"


def test_every_allowed_missing_entry_is_still_needed():
    # An exemption that would no longer fire is one to delete: it reads as a
    # known-bad reference when the prose has actually been fixed.
    saved = dict(cdr.ALLOWED_MISSING)
    try:
        cdr.ALLOWED_MISSING.clear()
        problems, _ = cdr.check(REPO)
    finally:
        cdr.ALLOWED_MISSING.update(saved)
    still_firing = {p.split(":")[0] + "|" + p.split(" ")[1] for p in problems}
    for path, ref in saved:
        assert f"{path}|{ref}" in still_firing, (
            f"{path} exempts {ref}, but it no longer fires - delete the exemption"
        )


# ------------------------------------------------------------- @private (#627)


def test_a_private_helper_exists_though_the_surface_omits_it(scan):
    """@private takes a helper out of functions.csv, not out of existence:
    prose explaining it is not a stale reference."""
    assert "side_cols" not in cdr.load_surface(REPO).get("qf.mkt", {})
    problems, _ = scan("`.qf.mkt.side_cols` names the columns a side reads.\n")
    assert problems == []


def test_private_names_follow_the_man_registry_rule(tmp_path):
    """A tagged block covers the run of definitions under it, and nothing past
    a blank line or in an untagged block."""
    (tmp_path / "m.q").write_text(
        "\\d .qzz\n"
        "/ Private: two helpers.\n"
        "/ @private\n"
        "one:{[] 1}\n"
        "two:{[] 2}\n"
        "\n"
        "three:{[] 3}\n"
        "/ The API.\n"
        "four:{[] 4}\n"
        "/ @private\n"
        ".qyy.inner.five:{[] 5}\n"
    )
    assert cdr.private_names(tmp_path) == {"qzz": {"one", "two"}, "qyy.inner": {"five"}}


def test_too_many_arguments_with_a_bracketed_argument_is_reported(scan):
    """`[^\\[\\]]*` stopped at the inner bracket and the call was never counted
    (#3187, GATES-8)."""
    problems, _ = scan("call `.qetl.coverage.require_interval[a[0];b;c]`\n")
    assert len(problems) == 1 and "shown with 3 argument(s)" in problems[0]
    assert scan('call `.qetl.coverage.require_interval[a[0];"]"]`\n')[0] == []


def test_a_quarto_document_is_checked(tmp_path, scan):
    """docs/presentation/*.qmd was never read (#3187, GATES-7)."""
    scan("nothing here\n")
    (tmp_path / "docs" / "deck.qmd").write_text("see `.qetl.coverage.stage_coverage`\n")
    problems, _ = cdr.check(tmp_path)
    assert len(problems) == 1 and problems[0].startswith("docs/deck.qmd:1:")


def test_run_fails_on_a_stale_reference_and_says_how_to_fix_it(tmp_path, scan, capsys):
    """run()'s failing verdict, not only check()'s list (#3205)."""
    scan("see `.qetl.coverage.stage_coverage`\n")
    assert cdr.run(tmp_path) == 1
    err = capsys.readouterr().err
    assert "doc-references: 1 stale reference(s)" in err
    assert "docs/doc.md:1: .qetl.coverage.stage_coverage does not exist" in err
    assert "ALLOWED_MISSING" in err


def test_run_passes_and_reports_what_it_could_not_verify(tmp_path, scan, capsys):
    scan("see `.qnotours.thing`\n")
    assert cdr.run(tmp_path) == 0
    out = capsys.readouterr().out
    assert "cite only functions that exist" in out and ".qnotours" in out


@pytest.mark.parametrize("rel", ["README.md", "python/uqs/README.md", "CLAUDE.md"])
def test_the_readmes_and_project_instructions_are_checked(tmp_path, scan, rel):
    """DOC_ROOTS never reached the root README, the uqs README or CLAUDE.md,
    so a stale call there passed (GATES3-13)."""
    scan("nothing here\n")
    path = tmp_path / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("Call `.qetl.coverage.stage_coverage[a;b]`.\n")
    problems, _ = cdr.check(tmp_path)
    assert len(problems) == 1 and rel in problems[0] and "stage_coverage" in problems[0], problems


def test_a_family_written_with_a_wildcard_exists_when_something_is_named_so(scan):
    """D21: `.qf.px.gk_*` was reported as `.qf.px.gk_`, which no name is."""
    problems, _ = scan("the pricing calls `.qf.px.gk_*` all take a spot\n")
    assert problems == []


def test_a_family_nothing_is_named_after_is_still_reported(scan):
    problems, _ = scan("the calls `.qf.px.zz_nothing_*` do not exist\n")
    assert len(problems) == 1 and "zz_nothing_" in problems[0]


def test_a_call_over_several_lines_in_a_code_block_is_counted(scan):
    """GATEMUT G23."""
    problems, _ = scan(
        "```q\n.qetl.coverage.claims[`ds;\n  2026.01.01;\n  1;\n  .z.p;\n  `extra]\n```\n"
    )
    assert len(problems) == 1 and "shown with 5 argument(s) but takes 4" in problems[0]


def test_a_semicolon_in_a_comment_of_a_multi_line_call_is_not_an_argument(scan):
    problems, _ = scan(
        "```q\n.qetl.io.kept[`upsert;     / the strategy; upsert keeps the last\n"
        "    batch;`id]\n```\n"
    )
    assert problems == []


def test_a_stale_name_in_contributing_a_frontend_readme_or_a_bundle_readme_is_found(tmp_path):
    """GATEMUT G24."""
    (tmp_path / "src").symlink_to(REPO / "src")
    surface = tmp_path / cdr.SURFACE
    surface.parent.mkdir(parents=True)
    surface.symlink_to(REPO / cdr.SURFACE)
    for rel in ("CONTRIBUTING.md", "python/uqf_frontend/README.md", "sidecars/lob/README.md"):
        f = tmp_path / rel
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text("see `.qetl.coverage.stage_coverage`\n")
    problems, _ = cdr.check(tmp_path)
    assert len(problems) == 3, problems
