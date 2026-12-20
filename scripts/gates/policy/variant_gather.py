"""Refuse a reference-variant change that lets the gather read beyond the deduped rids (#2289).

A list of variants is evaluated over a SLICE: the few books their SELECTs matched, with their
ladders, gathered once by `rid`. The market is touched in exactly one place,
`.qetl.mapped.gather` (src/etl/core/mapped_depth.q), and that is what keeps the cost of a
thousand variants the cost of one gather. Three things would break it, and each is visible in
the text of the code:

* variant code that reaches the market. The variant engine, the transform library and the
  declarations in src/etl/core/variants/ receive a slice and never name `market_data`: a variant
  that selected from it would read the market once per variant, not once per batch. Nor may
  they call a `.qetl.mapped.` reader that names it for them (`read_books`, `window_books`):
  only the slice helpers in SLICE_HELPERS, and the gather from variant_run.q alone.
* a ladder read that does not go through the gather. `depth_at` is the one reader of
  ladders; outside mapped_depth.q only `gather` may reach it (the twin side calls `gather`).
* a gather that does not dedupe, or does not count what it reads. `gather` must take the
  DISTINCT books, hand them to `depth_at` once, and compare the ladder rows read
  (`depth_reads`) with the books it was given.

    python3 scripts/gates/check.py variant-gather
"""

from __future__ import annotations

import importlib.util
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

#: Files that must never name the market: the variant engine, its library, the declarations.
NO_MARKET = (
    "src/etl/core/variant_run.q",
    "src/etl/core/reference_library.q",
    "src/etl/core/reference_consolidated.q",
    "src/etl/core/reference_variant.q",
    "src/etl/core/reference_policy.q",
    "src/etl/transforms/markout_variants.q",
)
#: Directories whose every .q file is a variant declaration.
DECLARATIONS = ("src/etl/core/variants",)

DEPTH_READER = "src/etl/core/mapped_depth.q"
NAME_LIST = "src/etl/generated/ipc_far_side.q"

#: The `.qetl.mapped.*` names variant code may call: the slice helpers, each of which reads
#: only what it is handed or the plant's declaration of market_data (its sort, its conditions,
#: its stored columns), never a row. Every other `.qetl.mapped.` name is refused in NO_MARKET
#: and DECLARATIONS: `read_books`, `window_books`, `tob_at`, the `win.*` readers and the rest
#: name market_data themselves, so a variant calling one reads the market once per variant
#: without naming it (GATES3-2). An allow-list, so a new reader is refused until it is judged.
SLICE_HELPERS = frozenset(
    {
        "after",
        "arrange",
        "asof",
        "asof_in",
        "checking",
        "computable",
        "condition_reads",
        "market_conditions",
        "market_order",
        "nested",
        "order_of",
        "plain",
        "require_arranged",
        "require_match",
        "runs",
        "stored",
        "with_pointers",
    }
)
#: The one file that may call the gather: it sends ONE gather per batch to the process that
#: maps the market. A declaration calling it would gather once per variant.
GATHER_CALLER = "src/etl/core/variant_run.q"

_MARKET = re.compile(r"\bmarket_data\b")
# `.qetl.mapped.name` and the same call by namespace indexing, `.qetl.mapped[`name]`
# and by application, `.qetl.mapped@`name` / `.qetl.mapped `name` (GATEMUT G13)
_MAPPED_CALL = re.compile(r"(?<![\w.])\.qetl\.mapped(?:\.|\[\s*`|\s*@\s*`|\s+`)([\w.]+)")
_DEPTH_AT = re.compile(r"\.qetl\.mapped(?:\.|\[\s*`|\s*@\s*`|\s+`)depth_at\b")
#: Another namespace's market reader (`local_store` holds `market_data`'s partitions mapped):
#: a variant calling it reads the market per variant without naming it (GATEMUT G14).
_MARKET_READER = re.compile(r"(?<![\w.])\.qetl\.source\.local_(?:store|parts)\b")
_GATHER = re.compile(r"^\.qetl\.mapped\.gather:", re.M)


def code(text: str) -> str:
    """A q file with its comments removed (q_source's model), line structure kept."""
    return q_source.code(text)


def _gather_body(text: str) -> str | None:
    """The body of `.qetl.mapped.gather`: from its definition to the next top-level one."""
    m = _GATHER.search(text)
    if m is None:
        return None
    rest = text[m.start() :]
    nxt = re.search(r"^\.\w", rest[1:], re.M)
    return rest if nxt is None else rest[: nxt.start() + 1]


def problems(root: Path) -> list[str]:
    found: list[str] = []
    files = list(NO_MARKET)
    for d in DECLARATIONS:
        files += sorted(str(p.relative_to(root)) for p in (root / d).rglob("*.q"))
    for rel in files:
        f = root / rel
        if not f.is_file():
            found.append(f"{rel}: listed but not there - remove it or restore it")
            continue
        text = code(f.read_text(encoding="utf-8"))
        for line in text.splitlines():
            if _MARKET.search(line):
                found.append(
                    f"{rel}: names market_data - a variant is evaluated over the gathered "
                    "slice and never reads the market itself (the gather is the one reader)"
                )
                break
        for m in sorted(set(_MARKET_READER.findall(text))):
            found.append(
                f"{rel}: calls {m} - it maps the market's partitions; a variant reads only "
                "the gathered slice"
            )
        allowed = SLICE_HELPERS | ({"gather"} if rel == GATHER_CALLER else set())
        for name in sorted({m.rstrip(".") for m in _MAPPED_CALL.findall(text)} - allowed):
            found.append(
                f"{rel}: calls .qetl.mapped.{name} - variant code may call only the slice "
                "helpers (SLICE_HELPERS in scripts/gates/policy/variant_gather.py); a mapped "
                "reader reads the market once per variant, not once per batch"
            )
    for p in sorted((root / "src").rglob("*.q")):
        rel = str(p.relative_to(root))
        # ipc_far_side.q is a list of names, not code; any other generated file is still read
        if rel in (DEPTH_READER, NAME_LIST):
            continue
        if _DEPTH_AT.search(code(p.read_text(encoding="utf-8"))):
            found.append(
                f"{rel}: calls .qetl.mapped.depth_at - ladders are read only through "
                ".qetl.mapped.gather, which reads the deduped rids once"
            )
    src = root / DEPTH_READER
    body = _gather_body(code(src.read_text(encoding="utf-8"))) if src.is_file() else None
    if body is None:
        found.append(f"{DEPTH_READER}: .qetl.mapped.gather is missing")
    else:
        if not re.search(r"distinct\s+raze", body):
            found.append(
                f"{DEPTH_READER}: gather must take the DISTINCT books "
                "across the selects (distinct raze ...)"
            )
        if len(_DEPTH_AT.findall(body)) != 1:
            found.append(
                f"{DEPTH_READER}: gather must call depth_at exactly once, over the deduped books"
            )
        if "depth_reads" not in body or not re.search(r"reads\s*<>\s*count\s+books", body):
            found.append(
                f"{DEPTH_READER}: gather must hold the ladder rows it read "
                "(depth_reads) equal to the books it was given"
            )
    return found
