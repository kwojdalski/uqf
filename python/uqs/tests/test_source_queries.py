"""Every source sends its query through a path `--trace` can see.

`uqs job backfill --trace` logs each query a source is sent, at TRACE, from a few
places: `.qetl.source.ipc` for a q lambda over IPC, `.qetl.source.csv` for a csv
file, and `.qetl.io.odbc.run_sql` for SQL (`window_query` sends through it too).
A source whose `query` calls the handle itself - `h({...};from;to)` - still works,
and its queries are invisible to the switch that exists to show them. Nothing would fail: the
trace would just be missing the one query someone turned it on to see.

Read as text, so it needs no q.
"""

from __future__ import annotations

import re

import pytest

from uqs.checks.traced_queries import DIRECT
from uqs.paths import repo_root

SOURCES = sorted((repo_root() / "src" / "etl" / "sources").glob("*.q"))

#: The calls that log a query at TRACE before sending it.
TRACED = (
    ".qetl.source.ipc[",
    ".qetl.source.ipc_call[",
    ".qetl.source.ipc_span[",
    ".qetl.source.local[",
    ".qetl.source.csv[",
    ".qetl.io.odbc.run_sql[",
    ".qetl.io.odbc.window_query[",
)


#: Readers a `query` hands its handle to, each of which sends every read through
#: a TRACED call itself - held to that by test_a_delegated_reader_sends_through_a_traced_path.
#: A reference price's reads are the framework's mapped-window primitives, run where
#: the HDB maps its partitions (src/etl/core/refprice.q), not a lambda of the source's.
#: An HDB read is one description served over IPC or from the files (#3488):
#: .qetl.source.hdb_read sends it through .qetl.source.ipc or .qetl.source.local.
TRACED_READERS = (
    ".qetl.refprice.hdb ",
    ".qetl.source.hdb_read[",
    ".qetl.source.hdb_call[",
    ".qetl.source.mapped_call[",
    # a rebuild reads a sym at a time, and a source with no sym whole (date_sources,
    # read_whole): every read goes through `read`, which is hdb_read
    ".qetl.job.stream.normalizer.rebuild_stream[",
    ".qetl.job.stream.normalizer.date_sources[",
    ".qetl.job.stream.normalizer.read_whole[",
    ".qetl.job.stream.normalizer.read[",
)


def definition_body(name: str) -> str:
    """The definition `name:{...}` under src/etl, from its line to the next blank line."""
    for path in sorted((repo_root() / "src" / "etl").rglob("*.q")):
        match = re.search(rf"(?ms)^{re.escape(name)}:\{{.*?(?=^\s*$)", path.read_text())
        if match:
            return match.group(0)
    raise AssertionError(f"no definition of {name} under src/etl")


def query_body(text: str) -> str:
    """The `query:{...}` definition: from its line to the next blank line."""
    match = re.search(r"(?ms)^(?:\.[A-Za-z_][\w.]*\.)?query:\{.*?(?=^\s*$)", text)
    assert match, "no `query:{` definition found"
    return match.group(0)


def test_the_sources_are_found():
    assert len(SOURCES) >= 6


@pytest.mark.parametrize("path", SOURCES, ids=lambda p: p.stem)
def test_a_source_sends_its_query_through_a_traced_path(path):
    body = query_body(path.read_text())
    assert any(call in body for call in TRACED + TRACED_READERS), (
        f"{path.name}: `query` sends through none of {', '.join(TRACED)} - "
        "an IPC source uses .qetl.source.ipc[h;{[from_ts;to_ts] ...};range_from;range_to]"
    )


@pytest.mark.parametrize("reader", TRACED_READERS)
def test_a_delegated_reader_sends_through_a_traced_path(reader):
    body = definition_body(reader.strip().rstrip("["))
    others = tuple(r for r in TRACED_READERS if r != reader)
    assert any(call in body for call in TRACED + others), (
        f"{reader.strip()} sends through none of {TRACED} nor another traced reader"
    )
    assert not DIRECT.search(body), f"{reader.strip()} applies the handle directly"


@pytest.mark.parametrize("path", SOURCES, ids=lambda p: p.stem)
def test_a_source_never_calls_the_handle_itself(path):
    body = query_body(path.read_text())
    assert not DIRECT.search(body), (
        f"{path.name}: `query` applies the handle directly, so --trace cannot show "
        "what it sends - use .qetl.source.ipc"
    )


@pytest.mark.parametrize(
    ("body", "direct"),
    [
        ("query:{[h;a;b]\n    h({[x;y] select from t};a;b)}\n", True),
        ("query:{[h;a;b] h@({[x;y] x};a;b)}\n", True),
        ("query:{[h;a;b]\n    .qetl.source.ipc[h;{[x;y] select from t};a;b]}\n", False),
        ("query:{[h;a;b] adapt .qetl.io.odbc.run_sql[h;sql_for[a;b]]}\n", False),
    ],
)
def test_the_check_tells_a_direct_call_from_a_traced_one(body, direct):
    assert bool(DIRECT.search(query_body(body + "\n"))) is direct
