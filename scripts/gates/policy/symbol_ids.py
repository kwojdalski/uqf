"""Refuse a symbol column named like an id in the plant's declarations (#3010).

A symbol column on disk is enumerated against the HDB's sym file: every new value appends
an entry that is never removed, and every process that loads the HDB loads the whole file.
In memory interned symbols are never freed either. Symbols pay off for values that repeat;
an id that is unique per row (`fill_id`, `request_id`) never does, so
the sym file and every long-running process grew with every row. They are strings now.

The rule, over the table declarations in src/etl/plant_tables.q (the plant's own tables):

* a column NAMED LIKE AN ID may not be declared `symbol` - `fill_id`, `request_id`, `id`,
  a camel-case `fillID` (case does not matter), or a glued `orderid` - unless it is in
  ALLOWED with the reason. A glued name needs three letters before `id`, and an English
  word that ends so (`bid`, `mid`, `rid`, `paid`, `valid`...) is not an id: WORDS lists
  them. `rid` (a row number, a long) and `bid` (a price) were never symbols anyway.
* ALLOWED only ratchets down. An entry naming a column that is no longer a symbol id (the
  column went, or became a string) fails, so an exemption is removed with the reason for
  it rather than left to be reused.

What would bring a name back to the allowlist is its values repeating: `config_id` names a
configuration snapshot, one value per configuration (a handful a day, not one per row).
A column of ids that DO repeat much (a few thousand venues, say) belongs there too, with
that reason; one that is unique per row never does.

Market data tables carry no id column today; this keeps a future per-update quote id from
being declared a symbol.

    python3 scripts/gates/check.py symbol-ids
"""

from __future__ import annotations

import importlib.util
import json
import re
import sys
from pathlib import Path


def _load_q_source():
    """scripts/gates/q_source.py: the q comment model every rule shares (#3187)."""
    path = Path(__file__).resolve().parents[1] / "q_source.py"
    loaded = sys.modules.get("q_source")
    if loaded is not None and Path(getattr(loaded, "__file__", "") or "").resolve() == path:
        return loaded
    spec = importlib.util.spec_from_file_location("q_source", path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules["q_source"] = module
    spec.loader.exec_module(module)
    return module


q_source = _load_q_source()

#: The declarations the rule reads.
DECLARATIONS = "src/etl/plant_tables.q"

#: What the plant's tables ARE once loaded: each column's type as q reports it, exported by q
#: from the same declarations (`derive.py`, held current by its --check). A column of type
#: `s` is a symbol however it was spelt - `"S"$()`, ``0#`x`` and ``0#``` are all 11h, and a
#: spelling list missed them (GATES3-7).
SCHEMA = "src/etl/generated/plant_schema.json"

#: (table, column) -> why a symbol id is right. Only ratchets down.
ALLOWED: dict[tuple[str, str], str] = {
    (table, "config_id"): (
        "names a configuration snapshot - one value per configuration, a handful a day, "
        "never one per row"
    )
    for table in (
        "crypto_markout",
        "crypto_trade_markout",
        "eq_markout",
        "fx_markout",
        "fx_markout_wide",
        "flow_segment",
        "flow_segment_live",
        "flow_segment_drift",
        "flow_segment_stats",
        "reference_price",
    )
}
ALLOWED[("flow_segment", "model_id")] = (
    "names a fitted model's write-once snapshot - one per window assigned, a handful a day, "
    "never one per row"
)
ALLOWED[("flow_segment_live", "model_id")] = (
    "names a fitted model's write-once snapshot - one per window fitted, a handful a day, "
    "never one per row"
)
ALLOWED[("flow_segment_drift", "model_id")] = (
    "names a fitted model's write-once snapshot - one per window fitted, a handful a day, "
    "never one per row"
)
ALLOWED[("flow_segment_stats", "model_id")] = (
    "names a fitted model's write-once snapshot - one per window fitted, a handful a day, "
    "never one per row"
)
ALLOWED[("vol_measure", "model_id")] = (
    "names a fitted volatility model's write-once snapshot - one per sym, venue and model per day, "
    "never one per row"
)
ALLOWED[("vol_fit", "model_id")] = (
    "names a fitted volatility model's write-once snapshot - one per sym, venue and model per day, "
    "never one per row"
)

ALLOWED[("exec_benchmark", "model_id")] = (
    "names a fitted pre-trade cost model's write-once snapshot - one per sym per day, "
    "never one per row"
)
ALLOWED[("exec_benchmark_fit", "model_id")] = (
    "names a fitted pre-trade cost model's write-once snapshot - one per sym per day, "
    "never one per row"
)

#: English words that end in `id` and are not identifiers.
WORDS = frozenset(
    "acid avoid android bid grid humid hybrid lipid liquid mid paid rapid rid rigid solid "
    "squid stupid timid valid vivid void fluid orchid placid candid morbid florid "
    "frigid insipid lucid tepid torrid turbid "
    "amid arid laid maid raid said skid slid quid braid staid ovoid".split()
)

#: A last word that names a unique-per-row id (GATES3-8): `fill_id`, `trade_ids`, `order_uuid`.
ID_WORDS = frozenset({"id", "ids", "uid", "uids", "uuid", "uuids", "guid", "guids"})

#: A plant table declaration, keyed (`([k:...] v:...)`) or not (`([] v:...)`).
_TABLE = re.compile(r"^\.qetl\.plant\.(?P<table>\w+)\s*:\s*\(\s*\[")
#: An empty symbol column, by every spelling q has for one: `symbol$() or `$()
#: - the shorter one, and a keyed table's key columns, were not read (#3187) -
#: and "s"$() or 0#` (an empty take of the null symbol), which were not either
#: (GATES-9).
#: ``"S"$()``, ``0#`x`` and ``0#``` - 11h as well - were not either (GATES3-7): any empty
#: take of a symbol now counts. The spelling is the fallback; SCHEMA's type is the authority.
_SYMBOL = re.compile(r"`(?:symbol)?\$\(\)|\"[sS]\"\$\(\)|\b0\s*#\s*`")


def is_id_name(name: str) -> bool:
    """Is `name` spelt like an id? Case does not matter.

    Its last word is an id word (ID_WORDS: `id`, `fill_id`, `fillID`, `trade_ids`,
    `order_uuid`), or it is ONE glued word of two or more letters before `id` or `ids`
    (`orderid`, `txid`, `uuid`, `guid`) that is not an English word (`paid`). A name of
    several words that ends in a word merely spelt `...id` (`predicted_mid`,
    `predictedMid`) is not an id.
    """
    name = name.rstrip("_0123456789")  # `order_id2`, `legId1` and `id_1` name ids too
    words = re.findall(r"[A-Z]{2,}s(?![a-z])|[A-Z]+(?![a-z])|[A-Z]?[a-z]+|\d+", name)
    if not words:
        return False
    last = words[-1].lower()
    if last in ID_WORDS:
        return True
    glued = name.lower()
    stem = glued[:-1] if glued.endswith("ids") else glued
    return len(words) == 1 and stem.endswith("id") and stem not in WORDS and len(stem) - 2 >= 2


def _body(text: str, start: int) -> str:
    """The text of the parenthesis that opens at `start`, up to its close."""
    depth = 0
    for i in range(start, len(text)):
        if text[i] == "(":
            depth += 1
        elif text[i] == ")":
            depth -= 1
            if depth == 0:
                return text[start + 1 : i]
    return text[start + 1 :]


def _close(text: str, start: int) -> int:
    """Where the bracket that opens at `start` closes; the end of `text` if never."""
    depth = 0
    for i in range(start, len(text)):
        if text[i] in "([{":
            depth += 1
        elif text[i] in ")]}":
            depth -= 1
            if depth == 0:
                return i
    return len(text)


def _split(body: str) -> list[str]:
    """`body` cut at the semicolons that are not inside brackets."""
    parts, depth, cur = [], 0, []
    for ch in body:
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        if ch == ";" and depth == 0:
            parts.append("".join(cur))
            cur = []
        else:
            cur.append(ch)
    parts.append("".join(cur))
    return parts


def columns(text: str) -> list[tuple[str, int, str, str]]:
    """(table, line, column, declaration) for every column of every plant table in `text`.

    A declaration may run over continuation lines: it is read from its first
    line to the parenthesis that closes it, and reported at its first line
    (GATES-10: only the first line was read). Comments are not read (q_source's
    model). A keyed table's key columns count as columns.
    """
    found: list[tuple[str, int, str, str]] = []
    lines = q_source.code_lines(text)
    for number, first in enumerate(lines, 1):
        m = _TABLE.match(first)
        if not m:
            continue
        line = _declaration(lines, number - 1)
        open_at = line.index("(", m.start())
        inner = _body(line, open_at).lstrip()
        # `[keys]` then the value columns
        keys_end = _close(inner, 0)
        for part in [*_split(inner[1:keys_end]), *_split(inner[keys_end + 1 :])]:
            name, sep, decl = part.strip().partition(":")
            if sep and re.fullmatch(r"\w+", name.strip()):
                found.append((m.group("table"), number, name.strip(), decl.strip()))
    return found


def _declaration(lines: list[str], index: int) -> str:
    """The declaration that starts at `lines[index]`, joined over the lines
    after it until its first parenthesis closes; to the end of `lines` if never."""
    joined = lines[index]
    j = index + 1
    while _close(joined, joined.index("(")) == len(joined) and j < len(lines):
        joined += " " + lines[j]
        j += 1
    return joined


def unclosed(text: str) -> list[tuple[str, int]]:
    """(table, line) of every plant table declaration whose parenthesis never closes."""
    lines = q_source.code_lines(text)
    out = []
    for number, line in enumerate(lines, 1):
        m = _TABLE.match(line)
        if m:
            joined = _declaration(lines, number - 1)
            if _close(joined, joined.index("(")) == len(joined):
                out.append((m.group("table"), number))
    return out


def schema_symbols(root: Path) -> set[tuple[str, str]]:
    """(table, column) of every column SCHEMA types `s`; empty when SCHEMA is absent."""
    path = root / SCHEMA
    if not path.is_file():
        return set()
    tables = json.loads(path.read_text()).get("tables", {})
    return {
        (table, col["name"])
        for table, spec in tables.items()
        for col in spec.get("columns", [])
        if col.get("type") == "s"
    }


def symbol_ids(
    text: str, symbols: set[tuple[str, str]] | frozenset[tuple[str, str]] = frozenset()
) -> list[tuple[str, int, str]]:
    """(table, line, column) of every symbol column in `text` that is named like an id: typed
    `s` in `symbols` (SCHEMA's), or spelt as an empty symbol list.

    SCHEMA's type is the authority, so a column it types `s` is found though the text
    declares it some way no spelling matches - a `flip` of a cast list, a
    table not written as a `([...` literal at all (D20). It is reported at its table's
    line, or line 1 where the text has no such declaration."""
    found = [
        (table, line, name)
        for table, line, name, decl in columns(text)
        if is_id_name(name) and ((table, name) in symbols or _SYMBOL.search(decl))
    ]
    seen = {(table, name) for table, _, name in found}
    at: dict[str, int] = {}
    for number, line in enumerate(q_source.code_lines(text), 1):
        if m := re.match(r"^\.qetl\.plant\.(\w+)\s*:", line):
            at.setdefault(m.group(1), number)
    found += [
        (table, at.get(table, 1), name)
        for table, name in sorted(symbols)
        if is_id_name(name) and (table, name) not in seen
    ]
    return found


def problems(root: Path) -> list[str]:
    """Every symbol id column not in ALLOWED, and every ALLOWED entry that is not a symbol id."""
    out: list[str] = []
    seen: set[tuple[str, str]] = set()
    # A bundle's tables are installed into plant_tables.q later, so they are read here too (G8);
    # SCHEMA types only the installed tree's tables.
    sources = [(DECLARATIONS, (root / DECLARATIONS).read_text(), schema_symbols(root))]
    sources += [
        (p.relative_to(root).as_posix(), p.read_text(), set())
        for p in sorted((root / "sidecars").glob("*/tables.q"))
    ]
    for rel, text, symbols in sources:
        for table, line in unclosed(text):
            out.append(
                f"{rel}:{line}: the declaration of {table} never closes its parenthesis "
                "- its columns cannot be read"
            )
        for table, line, name in symbol_ids(text, symbols):
            key = (table, name)
            seen.add(key)
            if key not in ALLOWED:
                out.append(_finding(rel, line, table, name))
    for key in sorted(set(ALLOWED) - seen):
        out.append(
            f"scripts/gates/policy/symbol_ids.py: ALLOWED names {key[0]}.{key[1]}, which is "
            f"not a symbol id column of {DECLARATIONS} - remove the entry"
        )
    return out


def _finding(rel: str, line: int, table: str, name: str) -> str:
    return (
        f"{rel}:{line}: {table}.{name} is a symbol column named like an id - an id "
        f"that is unique per row grows the sym file and every process for ever; declare it "
        f"a string ({name}:() with .qetl.plant.nested[`{table};(enlist `{name})!enlist "
        f'"C"]), or add it to ALLOWED in scripts/gates/policy/symbol_ids.py with the '
        f"reason its values repeat"
    )
