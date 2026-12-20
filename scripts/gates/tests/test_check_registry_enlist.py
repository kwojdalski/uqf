"""Tests for the registry-enlist rule, `scripts/gates/policy/registry_enlist.py` (#1030)."""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]

_SPEC = importlib.util.spec_from_file_location(
    "registry_enlist", REPO / "scripts" / "gates" / "policy" / "registry_enlist.py"
)
assert _SPEC and _SPEC.loader
gate = importlib.util.module_from_spec(_SPEC)
sys.modules["registry_enlist"] = gate
_SPEC.loader.exec_module(gate)


def _tree(root: Path, body: str, rel: str = "src/etl/core/kind.q") -> Path:
    path = root / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\\d .qetl.kind\nregistry:(`symbol$())!();\n" + body)
    return root


@pytest.fixture
def no_exemptions(monkeypatch):
    monkeypatch.setattr(gate, "NOT_DICTS", {})


def test_the_real_tree_is_clean():
    assert gate.problems(REPO) == []


def test_an_enlisted_indexed_write_passes(tmp_path, no_exemptions):
    assert gate.problems(_tree(tmp_path, "define:{[n;d] registry[n]:enlist d}\n")) == []


def test_every_write_on_a_line_is_checked_not_the_first(tmp_path, no_exemptions):
    """#3542 SC-5: a good write ahead of a bad one on the same line hid it."""
    found = gate.problems(_tree(tmp_path, "define:{[n;d] registry[n]:enlist d; registry[`b]:d}\n"))
    assert len(found) == 1 and found[0].startswith("src/etl/core/kind.q:3:")
    two = gate.problems(_tree(tmp_path, "define:{[n;d] registry[n]:d; registry[`b]:d}\n"))
    assert len(two) == 2


def test_a_bare_indexed_write_fails_naming_the_line(tmp_path, no_exemptions):
    found = gate.problems(_tree(tmp_path, "define:{[n;d]\n    registry[n]:d}\n"))
    assert len(found) == 1
    assert found[0].startswith("src/etl/core/kind.q:4: registry gets a bare value")


def test_a_fully_qualified_write_is_checked_too(tmp_path, no_exemptions):
    found = gate.problems(_tree(tmp_path, "define:{[n;d] .qetl.kind.registry[n]:d}\n"))
    assert len(found) == 1


def _write(root: Path, rel: str, text: str) -> None:
    path = root / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


def test_a_bare_write_from_another_file_or_with_a_bracketed_key_fails(tmp_path, no_exemptions):
    """#2410: writes are found in every file by the registry's qualified name,
    and a key holding brackets of its own is still a key."""
    _write(
        tmp_path,
        "src/etl/core/myreg.q",
        ".qetl.myreg.decls:(`symbol$())!()\n"
        ".qetl.myreg.define:{[name;decl] .qetl.myreg.decls[name]:enlist decl}\n"
        ".qetl.myreg.put:{[d;decl] .qetl.myreg.decls[d[`name]]:decl}\n",
    )
    _write(tmp_path, "src/etl/sources/mysrc.q", ".qetl.myreg.decls[`fx]:`kind`ttl!(`feed;10)\n")
    found = gate.problems(tmp_path)
    assert len(found) == 2, found
    assert found[0].startswith("src/etl/core/myreg.q:3: decls gets a bare value")
    assert found[1].startswith("src/etl/sources/mysrc.q:1: decls gets a bare value")


def test_a_registry_declared_under_a_d_context_is_found_from_another_file(tmp_path, no_exemptions):
    _tree(tmp_path, "")
    _write(tmp_path, "src/etl/other.q", ".qetl.kind.registry[`x]:`a`b!1 2\n")
    _write(tmp_path, "src/etl/fine.q", ".qetl.kind.registry[`x]:enlist `a`b!1 2\n")
    _write(tmp_path, "src/etl/unrelated.q", ".qetl.elsewhere.registry[`x]:`a`b!1 2\n")
    found = gate.problems(tmp_path)
    assert len(found) == 1, found
    assert found[0].startswith("src/etl/other.q:1: registry gets a bare value")


def test_retentions_original_join_is_caught(tmp_path, no_exemptions):
    """#1028: one enlist is the list of values; the declaration itself still
    joined a table on the second insert."""
    once = "define:{[n;d] `.qetl.kind.registry set registry,enlist[n]!enlist d}\n"
    twice = "define:{[n;d] `.qetl.kind.registry set registry,enlist[n]!enlist enlist d}\n"
    assert len(gate.problems(_tree(tmp_path / "a", once))) == 1
    assert gate.problems(_tree(tmp_path / "b", twice)) == []


@pytest.mark.parametrize(
    "write",
    [
        "define:{[n;d] registry::registry,(enlist n)!enlist d}\n",
        "define:{[n;d] `.qetl.kind.registry set .qetl.kind.registry,(enlist n)!enlist d}\n",
        "define:{[n;d] registry::registry,(enlist first n)!enlist d}\n",
    ],
    ids=["global-assign", "set", "expression-key"],
)
def test_a_join_with_a_parenthesised_key_is_held_to_the_idiom(tmp_path, no_exemptions, write):
    """GATES3-17: `(enlist k)!` is spelt as often as `enlist[k]!`, and its
    single-enlist join passed while the same value appended in place failed."""
    (found,) = gate.problems(_tree(tmp_path / "bad", write))
    assert found.startswith("src/etl/core/kind.q:3: registry,enlist[k]!... (or (enlist k)!...)")
    good = write.replace("!enlist d", "!enlist enlist d")
    assert gate.problems(_tree(tmp_path / "good", good)) == []


def test_a_read_a_reset_and_a_comment_are_not_writes(tmp_path, no_exemptions):
    body = (
        "get:{[n] first registry n}\n"
        "reset:{[] registry::(`symbol$())!()}\n"
        "drop:{[n] registry::(enlist n)_registry}\n"
        "/ registry[n]:d would collapse it\n"
    )
    assert gate.problems(_tree(tmp_path, body)) == []


def test_a_registry_that_holds_no_dicts_may_be_exempted(tmp_path, monkeypatch):
    monkeypatch.setattr(gate, "NOT_DICTS", {("src/etl/core/kind.q", "registry"): "symbol lists"})
    assert gate.problems(_tree(tmp_path, "add:{[n;s] registry[n]:s}\n")) == []


def test_an_exemption_for_a_registry_that_is_gone_fails(tmp_path, monkeypatch):
    monkeypatch.setattr(gate, "NOT_DICTS", {("src/etl/core/gone.q", "registry"): "was tables"})
    found = gate.problems(_tree(tmp_path, ""))
    assert len(found) == 1
    assert found[0].startswith("NOT_DICTS lists registry in src/etl/core/gone.q")


@pytest.mark.parametrize(
    ("bad", "good"),
    [
        (
            "define:{[n;d] registry,:enlist[n]!enlist d}\n",
            "define:{[n;d] registry,:enlist[n]!enlist enlist d}\n",
        ),
        (
            "define:{[n;d] @[`.qetl.kind.registry;n;:;d]}\n",
            "define:{[n;d] @[`.qetl.kind.registry;n;:;enlist d]}\n",
        ),
        (
            "define:{[n;d] `.qetl.kind.registry upsert enlist[n]!enlist d}\n",
            "define:{[n;d] `.qetl.kind.registry upsert enlist[n]!enlist enlist d}\n",
        ),
        (
            "define:{[n;d] .[`.qetl.kind.registry;enlist n;:;d]}\n",
            "define:{[n;d] .[`.qetl.kind.registry;enlist n;:;enlist d]}\n",
        ),
    ],
    ids=["append-in-place", "functional-amend", "upsert", "dot-amend"],
)
def test_every_form_that_adds_an_entry_is_held_to_the_idiom(tmp_path, no_exemptions, bad, good):
    """#1061: `,:`, `@[...;:;...]` and `upsert` collapse a dict of dicts as
    surely as an indexed write, and passed the gate un-enlisted."""
    found = gate.problems(_tree(tmp_path / "bad", bad))
    assert len(found) == 1 and found[0].startswith("src/etl/core/kind.q:3: registry")
    assert gate.problems(_tree(tmp_path / "good", good)) == []


def test_a_write_inside_a_block_comment_or_after_the_end_of_file_is_not_one(
    tmp_path, no_exemptions
):
    """A block comment and the text after a lone `\\` are prose (#3187, GATES-16)."""
    body = "/\ndefine:{[n;d] registry[n]:d}\n\\\nok:1\n\\\nlater:{[n;d] registry[n]:d}\n"
    assert gate.problems(_tree(tmp_path, body)) == []


def test_the_rule_compiles_without_an_invalid_escape_warning():
    """`\\d` in a plain docstring is an invalid escape: a SyntaxWarning today,
    an error in a later Python (#3187, GATES-20)."""
    import warnings

    source = (REPO / "scripts" / "gates" / "policy" / "registry_enlist.py").read_text()
    with warnings.catch_warnings():
        warnings.simplefilter("error")
        compile(source, "registry_enlist.py", "exec")


def test_a_global_indexed_amend_is_held_to_the_idiom(tmp_path, no_exemptions):
    """`registry[k]::v` amends the global from inside a function, as `:` does at
    the top level, and was never checked (GATES-8)."""
    found = gate.problems(_tree(tmp_path, "define:{[n;d] registry[n]::d}\n"))
    assert len(found) == 1 and "bare value" in found[0], found
    assert gate.problems(_tree(tmp_path, "define:{[n;d] registry[n]::enlist d}\n")) == []


@pytest.mark.parametrize(
    "decl", ["registry:(`$())!()", "registry:(0#`)!()", "registry::(`symbol$())!()"]
)
def test_other_spellings_of_an_empty_registry_are_registries(tmp_path, no_exemptions, decl):
    """GATEMUT G1."""
    path = tmp_path / "src/etl/core/kind.q"
    path.parent.mkdir(parents=True)
    path.write_text(f"\\d .qetl.kind\n{decl};\ndefine:{{[n;d] registry[n]:d}}\n")
    assert len(gate.problems(tmp_path)) == 1


@pytest.mark.parametrize(
    "write",
    [
        "registry:@[registry;`a;:;d]",
        "registry:registry,(1#`b)!enlist d",
        "upsert[`.qetl.kind.registry;(1#`c)!enlist d]",
    ],
)
def test_value_form_one_key_join_and_bracket_upsert_are_writes(tmp_path, no_exemptions, write):
    """GATEMUT G2, G3."""
    found = gate.problems(_tree(tmp_path, f"define:{{[d] {write}}}\n"))
    assert len(found) == 1, found


def test_a_parenthesised_enlist_is_an_enlisted_value(tmp_path, no_exemptions):
    """GATEMUT G4: a false positive."""
    assert gate.problems(_tree(tmp_path, "define:{[d] registry[`ok]:(enlist d)}\n")) == []
