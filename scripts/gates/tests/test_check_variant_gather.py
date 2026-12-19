"""The variant-gather rule, `scripts/gates/policy/variant_gather.py`: the reference-variant
gather reads the deduped rids once, and no variant code reaches the market (#2289)."""

from __future__ import annotations

import importlib.util
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]

_SPEC = importlib.util.spec_from_file_location(
    "variant_gather", REPO / "scripts" / "gates" / "policy" / "variant_gather.py"
)
assert _SPEC and _SPEC.loader
vg = importlib.util.module_from_spec(_SPEC)
sys.modules["variant_gather"] = vg
_SPEC.loader.exec_module(vg)


def _tree(tmp_path: Path) -> Path:
    """A copy of just the files the rule reads, to damage one at a time."""
    for rel in (*vg.NO_MARKET, vg.DEPTH_READER):
        dst = tmp_path / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(REPO / rel, dst)
    for d in vg.DECLARATIONS:
        shutil.copytree(REPO / d, tmp_path / d)
    return tmp_path


def _edit(root: Path, rel: str, old: str, new: str) -> None:
    f = root / rel
    text = f.read_text()
    assert old in text, (rel, old)
    f.write_text(text.replace(old, new, 1))


def test_the_real_tree_is_clean():
    assert vg.problems(REPO) == []


def test_the_command_runs_and_passes():
    r = subprocess.run(
        [sys.executable, "scripts/gates/check.py", "variant-gather"],
        cwd=REPO,
        capture_output=True,
        text=True,
        check=False,
    )
    assert r.returncode == 0, r.stderr
    assert "reads the deduped rids once" in r.stdout


def test_a_variant_that_selects_the_market_is_refused(tmp_path):
    root = _tree(tmp_path)
    (root / "src/etl/core/variants/greedy.q").write_text(
        "x:select bid_prices from market_data where date=d;\n"
    )
    out = vg.problems(root)
    assert len(out) == 1 and "greedy.q" in out[0] and "market_data" in out[0], out


def test_a_comment_naming_the_market_is_not_code(tmp_path):
    root = _tree(tmp_path)
    (root / "src/etl/core/variants/quiet.q").write_text(
        "/ never reads market_data\nx:1; / nor market_data\n"
    )
    assert vg.problems(root) == []


def test_a_second_ladder_reader_outside_the_gather_is_refused(tmp_path):
    root = _tree(tmp_path)
    (root / "src/etl/core/sneaky.q").write_text("x:.qetl.mapped.depth_at arg;\n")
    out = vg.problems(root)
    assert len(out) == 1 and "sneaky.q" in out[0] and "depth_at" in out[0], out


def test_a_gather_that_does_not_dedupe_is_refused(tmp_path):
    root = _tree(tmp_path)
    _edit(root, vg.DEPTH_READER, "books:distinct raze parts;", "books:raze parts;")
    out = vg.problems(root)
    assert any("DISTINCT books" in m for m in out), out


def test_a_gather_that_reads_twice_is_refused(tmp_path):
    root = _tree(tmp_path)
    _edit(
        root,
        vg.DEPTH_READER,
        "    reads:.qetl.mapped.depth_reads-before;",
        "    .qetl.mapped.depth_at`books`cols!(books;arg`cols);\n"
        "    reads:.qetl.mapped.depth_reads-before;",
    )
    out = vg.problems(root)
    assert any("exactly once" in m for m in out), out


def test_a_gather_that_stops_counting_what_it_reads_is_refused(tmp_path):
    root = _tree(tmp_path)
    _edit(root, vg.DEPTH_READER, "if[reads<>count books;", "if[0b;")
    out = vg.problems(root)
    assert any("depth_reads" in m for m in out), out


def test_a_variant_calling_a_mapped_reader_is_refused(tmp_path):
    """`.qetl.mapped.read_books` and `window_books` name market_data themselves, so a variant
    calling one read the market once per variant and passed (GATES3-2)."""
    root = _tree(tmp_path)
    (root / "src/etl/core/variants/reader.q").write_text(
        ".qetl.variant.starter.bad:{[arg] "
        ".qetl.mapped.read_books[0Ni;arg`probes;arg`read_from;0D;`]}\n"
        ".qetl.variant.starter.bad2:{[arg] .qetl.mapped.window_books arg}\n"
    )
    out = vg.problems(root)
    assert len(out) == 2, out
    assert all("reader.q" in o and "slice helpers" in o for o in out), out
    assert ".qetl.mapped.read_books" in out[0] and ".qetl.mapped.window_books" in out[1], out


def test_a_call_by_namespace_indexing_is_read_like_a_dotted_one(tmp_path):
    """D5: `.qetl.mapped[`read_books][s]` calls what `.qetl.mapped.read_books[s]` does."""
    root = _tree(tmp_path)
    (root / "src/etl/core/variants/reader.q").write_text("x:{[s] .qetl.mapped[`read_books][s]};\n")
    (root / "src/etl/core/sneaky.q").write_text("x:.qetl.mapped[`depth_at][b];\n")
    out = vg.problems(root)
    assert len(out) == 2, out
    assert any("reader.q" in o and "read_books" in o for o in out), out
    assert any("sneaky.q" in o and "depth_at" in o for o in out), out


def test_a_declaration_calling_the_gather_is_refused(tmp_path):
    """Only variant_run.q sends the one gather per batch; a declaration would gather per variant."""
    root = _tree(tmp_path)
    (root / "src/etl/core/variants/greedy.q").write_text("x:{[a] .qetl.mapped.gather a};\n")
    out = vg.problems(root)
    assert len(out) == 1 and ".qetl.mapped.gather" in out[0], out


def test_a_slice_helper_passes(tmp_path):
    root = _tree(tmp_path)
    (root / "src/etl/core/variants/fine.q").write_text("o:.qetl.mapped.market_order[];\n")
    assert vg.problems(root) == []


def test_the_name_list_is_exempt_but_another_generated_file_is_read(tmp_path):
    root = _tree(tmp_path)
    gen = root / "src/etl/generated"
    gen.mkdir(parents=True, exist_ok=True)
    (gen / "ipc_far_side.q").write_text(".x:`.qetl.mapped.depth_at\n")
    assert vg.problems(root) == []
    (gen / "other.q").write_text(".x:.qetl.mapped.depth_at[1]\n")
    assert any("other.q: calls .qetl.mapped.depth_at" in p for p in vg.problems(root))


def test_a_variant_in_a_subfolder_is_read(tmp_path):
    """GATEMUT G12."""
    root = _tree(tmp_path)
    sub = root / "src/etl/core/variants/fx"
    sub.mkdir()
    (sub / "zz.q").write_text(".qetl.variant.zz.sel:{[d] select from market_data where date=d}\n")
    assert any("zz.q: names market_data" in f for f in vg.problems(root))


@pytest.mark.parametrize(
    "call",
    [
        "(.qetl.mapped@`read_books)[s]",
        "(.qetl.mapped `window_books)[s]",
        "(.qetl.mapped@`depth_at)[b]",
    ],
)
def test_a_mapped_reader_applied_by_at_or_juxtaposition_is_refused(tmp_path, call):
    """GATEMUT G13."""
    root = _tree(tmp_path)
    (root / "src/etl/core/variants/zz.q").write_text(f".qetl.variant.zz.c:{{[s;b] {call}}}\n")
    assert any("zz.q" in f for f in vg.problems(root))


def test_another_namespace_s_market_reader_is_refused(tmp_path):
    """GATEMUT G14."""
    root = _tree(tmp_path)
    (root / "src/etl/core/variants/zz.q").write_text(
        ".qetl.variant.zz.c:{[r;d] .qetl.source.local_store[r][`part][d]}\n"
    )
    assert any("calls .qetl.source.local_store" in f for f in vg.problems(root))
