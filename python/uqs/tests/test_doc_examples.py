"""The q-example markers in docs/, checked without q.

scripts/dev/doc_examples.py turns marked ```q blocks into q sessions for the
q-docs tests (tests/qrun/test_doc_blocks.py). Running them needs an
interpreter; reading the markers does not,
so a marker that says nothing runnable - a typo'd mode, a marker adrift from
its fence, a transcript with no `q)` line - fails here, in the Python lane
every CI run has.
"""

from __future__ import annotations

import importlib.util
import subprocess
import sys
from pathlib import Path

import pytest

from uqs.interpreter import q_impl, q_interpreter

SCRIPT = Path(__file__).resolve().parents[3] / "scripts" / "dev" / "doc_examples.py"
_spec = importlib.util.spec_from_file_location("uqf_doc_examples", SCRIPT)
assert _spec and _spec.loader
docex = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = docex
_spec.loader.exec_module(docex)

DOC = Path("docs/x.md")


def test_every_marker_in_the_docs_is_well_formed():
    blocks = docex.all_blocks()
    assert blocks, "nothing is marked, so test_doc_blocks.py would run nothing"
    assert {b.mode for b in blocks} == {"run", "transcript"}


def test_a_marked_block_is_read_with_its_mode_and_reason():
    text = "<!-- q-example: run kdbx-only: needs -11! log replay -->\n```q\n1+1\n```\n"
    (block,) = docex.blocks_in(text, DOC)
    assert (block.mode, block.kdbx_only, block.body, block.line) == (
        "run",
        "needs -11! log replay",
        "1+1",
        2,
    )


def test_an_unmarked_block_is_not_run():
    assert docex.blocks_in("```q\n1+1\n```\n", DOC) == []


@pytest.mark.parametrize(
    ("text", "message"),
    [
        ("<!-- q-example: runs -->\n```q\n1\n```\n", "mode 'runs'"),
        ("<!-- q-example: run -->\n\n```q\n1\n```\n", "directly above a ```q fence"),
        ("<!-- q-example: run -->\n```sh\nls\n```\n", "directly above a ```q fence"),
        ("<!-- q-example: run -->\n```q\n1\n", "never closed"),
        ("<!-- q-example: transcript -->\n```q\n1+1\n```\n", "has none"),
        ("<!-- q-example: run -->\n```q\nq)1+1\n2\n```\n", "mark it `transcript`"),
        ("<!-- q-example: run because -->\n```q\n1\n```\n", "kdbx-only: REASON"),
        ("<!-- q-example: run kdbx-only: -->\n```q\n1\n```\n", "kdbx-only: REASON"),
    ],
)
def test_a_marker_that_says_nothing_runnable_is_refused(text, message):
    with pytest.raises(docex.MarkerError, match=message):
        docex.blocks_in(text, DOC)


def test_a_transcript_checks_a_literal_and_compares_a_display_as_text():
    body = "q)1+1\n2\nq)([] a:1 2)\na\n-\n1\n2\nq)`x set 3\n"
    assert docex.transcript_q(body) == (
        '.docex.check["1+1";"2"];\n'
        '.docex.display["([] a:1 2)";(enlist "a";enlist "-";enlist "1";enlist "2")];\n'
        '.docex.check["`x set 3";""];\n'
    )


def test_quotes_and_backslashes_survive_into_the_q_string():
    assert docex.transcript_q('q)"a\\\\b"\n') == '.docex.check["\\"a\\\\\\\\b\\"";""];\n'


def test_a_document_is_one_session_in_order_with_the_etl_stack_when_named(tmp_path):
    doc = tmp_path / "docs" / "g.md"
    doc.parent.mkdir()
    doc.write_text(
        "<!-- q-example: run -->\n```q\nx:1\n```\n\n"
        "<!-- q-example: run -->\n```q\n.qetl.cfg.audit.watch[`o;`.a.b]\n```\n"
        "<!-- q-example: run kdbx-only: no PeachQ -->\n```q\ny:2\n```\n"
    )
    out = tmp_path / "out"
    out.mkdir()
    sessions, skipped = docex.write_sessions(tmp_path, out, "peachq")
    assert [b.line for b in skipped] == [11]
    (session,) = sessions
    text = session.read_text()
    assert "\\l src/etl/init.q" in text, "a block names .qetl, so the ETL stack loads"
    assert text.index("docs/g.md:2") < text.index("docs/g.md:7"), "document order"
    assert text.rstrip().endswith("exit 0")
    kdbx, _ = docex.write_sessions(tmp_path, tmp_path / "out", "kdbx")
    assert "docs/g.md:11" in kdbx[0].read_text(), "KDB-X runs the kdbx-only block"


@pytest.mark.parametrize(
    ("body", "loads"),
    [
        ("t:([] a:`long$())", []),
        (".qf.px.cross[1;2]", ["src/init.q"]),
        (".qetl.cfg.audit.watch[`o;`.a.b]", ["src/init.q", "src/etl/init.q"]),
    ],
)
def test_a_session_loads_only_what_its_blocks_use(tmp_path, body, loads):
    """A bare block runs on a bare q - the only way it can run on an
    interpreter the library does not load on."""
    block = docex.Block(DOC, 2, "run", "", body)
    text = docex.session_q([block], [tmp_path / "b.q"])
    loaded = [line.removeprefix("\\l ") for line in text.splitlines() if line.startswith("\\l ")]
    assert [p for p in loaded if p in ("src/init.q", "src/etl/init.q")] == loads


# ------------------------------------------- a table's display, run in q (#515)
#
# The comparison itself is q (`.docex.display`), so these need an interpreter -
# $QCMD, KDB-X or PeachQ as it answers. Without one they skip; tests/qrun/test_doc_blocks.py
# still runs the docs' own table transcripts every CI run.

TABLE = """q)([] sym:`EURUSD`GBPUSD; px:1.1 1.27; n:1 2)
sym    px   n
-------------
EURUSD 1.1  1
GBPUSD 1.27 2
"""


def _run_transcript(tmp_path: Path, body: str) -> subprocess.CompletedProcess[str]:
    q = q_interpreter()
    if q is None:
        pytest.skip("no q interpreter: set QCMD or put q on PATH")
    (tmp_path / "docs").mkdir(exist_ok=True)
    (tmp_path / "docs" / "t.md").write_text(f"<!-- q-example: transcript -->\n```q\n{body}```\n")
    out = tmp_path / "out"
    out.mkdir(exist_ok=True)
    sessions, _ = docex.write_sessions(tmp_path, out, q_impl())
    return subprocess.run(
        [str(q), str(sessions[0]), "-q"],
        capture_output=True,
        text=True,
        timeout=60,
        stdin=subprocess.DEVNULL,
        check=False,
    )


def test_a_table_transcript_that_matches_passes(tmp_path):
    result = _run_transcript(tmp_path, TABLE)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "ok docs/t.md: 1 block(s)" in result.stdout


def test_a_changed_cell_fails_naming_the_line(tmp_path):
    result = _run_transcript(tmp_path, TABLE.replace("GBPUSD 1.27 2", "GBPUSD 1.28 2"))
    assert result.returncode != 0
    assert 'line 4 shows "GBPUSD 1.27 2", the doc shows "GBPUSD 1.28 2"' in result.stderr


def test_a_missing_row_fails(tmp_path):
    result = _run_transcript(tmp_path, TABLE.replace("GBPUSD 1.27 2\n", ""))
    assert result.returncode != 0
    assert 'line 4 shows "GBPUSD 1.27 2", the doc shows "(nothing)"' in result.stderr


def test_an_elided_column_passes(tmp_path):
    elided = TABLE.replace("EURUSD 1.1  1", "EURUSD ...").replace("GBPUSD 1.27 2", "GBPUSD 1...")
    result = _run_transcript(tmp_path, elided)
    assert result.returncode == 0, result.stdout + result.stderr


def test_an_elision_still_checks_what_comes_before_it(tmp_path):
    result = _run_transcript(tmp_path, TABLE.replace("GBPUSD 1.27 2", "USDJPY ..."))
    assert result.returncode != 0
    assert 'the doc shows "USDJPY ..."' in result.stderr


def test_an_elision_longer_than_the_line_does_not_wrap_round(tmp_path):
    # `#` past the end of a string pads with its start; `sublist` must be used.
    result = _run_transcript(tmp_path, TABLE.replace("EURUSD 1.1  1", "EURUSD 1.1  1  EU..."))
    assert result.returncode != 0


def test_an_indented_block_is_dedented_so_q_does_not_read_continuations():
    """T9: a block in a list item kept its indent, and q joined each line to the one before."""
    text = "- item\n  <!-- q-example: run -->\n  ```q\n  a:1\n  if[a=2; 'x]\n  ```\n"
    (block,) = docex.blocks_in(text, DOC)
    assert block.body == "a:1\nif[a=2; 'x]"


def test_a_qmd_page_is_searched_for_blocks(tmp_path):
    """T24: only .md was globbed, so a marked block in a .qmd never ran."""
    page = tmp_path / "docs" / "page.qmd"
    page.parent.mkdir()
    page.write_text("<!-- q-example: run -->\n```q\n1+1\n```\n")
    assert [b.path.name for b in docex.all_blocks(tmp_path)] == ["page.qmd"]
