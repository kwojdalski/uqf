"""Twin pairs: rules written in both q and Python, or twice in Python, held to
one shared case table each (#3305).

tests/lib/twins.tsv lists every pair: its two sides, its case table and the
test file of each side. The q sides read their tables in tests/q (through
`.qt.support.cases`); the Python sides read theirs here, through
twin_cases.cases - each table by both. The gate at the bottom fails when a
registered pair has no table, an empty one, a side whose test does not read
it, or a side that no longer exists - and when a case table is in tests/lib
that no pair registers.

A pair is two implementations kept on purpose (the q/Python boundary is
real); what holds them together is a row both must pass. A disagreement a new
row exposes is fixed in the side that is wrong, not tolerated in the table.
"""

from __future__ import annotations

import importlib
import json
import re
import subprocess
import sys
from pathlib import Path

import pytest
from twin_cases import CASES_DIR, cases

from uqf_airflow_provider.sensor import _untagged as sensor_untagged
from uqf_frontend import instants
from uqs import timefmt
from uqs.deploy.hdb import LIST_PY
from uqs.external import kafka_feed
from uqs.generated import q_facts
from uqs.model.qnames import column_name_reason
from uqs.paths import UqsError
from uqs.scaffold.columns import parse_columns
from uqs.stack import hdb_shape, redact, runs, source_settings

REPO = CASES_DIR.parents[1]
REGISTRY = "twins.tsv"
#: The transports q registers (`.qetl.source.transports`), as sources_csv's q side has them.
TRANSPORTS = ("ipc", "odbc", "local", "mock", "csv")


def _ids(column: str):
    return lambda case: case[column][:48] or "(empty)"


# --- inline_secret: .qetl.source.inline_secret ------------------------------


@pytest.mark.parametrize("case", cases("inline_secret_cases.tsv"), ids=_ids("setting"))
def test_inline_secret_agrees_with_q(case: dict[str, str]) -> None:
    got = source_settings.inline_secret(case["transport"], case["setting"])
    assert got is (case["inline"] == "1")


# --- redaction: .qetl.source.redact -----------------------------------------


@pytest.mark.parametrize("case", cases("redaction_cases.tsv"), ids=_ids("text"))
def test_redaction_masks_what_q_masks(case: dict[str, str]) -> None:
    # As its callers call it: the text alone, the credential unknown to them.
    out = redact.redact(case["text"])
    if case["hidden"]:
        assert case["hidden"] not in out
    assert case["kept"] in out


# --- sources_csv: .qetl.source.read_settings --------------------------------


@pytest.mark.parametrize("case", cases("sources_csv_cases.tsv"), ids=_ids("case"))
def test_sources_csv_reads_as_q_reads_it(case: dict[str, str], tmp_path: Path) -> None:
    path = tmp_path / "sources.csv"
    path.write_bytes(case["text"].encode("utf-8"))
    if case["outcome"] == "accepted":
        rows = source_settings.read(path, TRANSPORTS)
        # Every row whole, not only the last setting (#3389).
        got = "\n".join(f"{r.source}|{r.transport}|{r.setting}|{r.secret_env}" for r in rows)
        assert got == case["rows"]
    else:
        with pytest.raises(UqsError) as refused:
            source_settings.read(path, TRANSPORTS)
        assert f"source settings {path}: {case['outcome']}" in str(refused.value)


# --- run_version: .qetl.job.bounded.runtime.run_version / require_version ----


def _q_would_accept(version: str) -> bool:
    """Whether the version is one Python reads back as itself - the reason q's
    require_version refuses the rest."""
    return all(c in q_facts.VERSION_CHARS for c in version) and runs.untagged(version) == version


@pytest.mark.parametrize("case", cases("run_version_cases.tsv"), ids=_ids("version"))
def test_a_recorded_version_reads_back_as_the_release_q_accepted(case: dict[str, str]) -> None:
    assert _q_would_accept(case["version"]) is (case["allowed"] == "1")
    if case["allowed"] == "1":
        assert runs.untagged(case["tagged"]) == case["version"]
        assert sensor_untagged(case["tagged"]) == case["version"]


# --- column_name: scripts/hdb/alter.q -rename --------------------------------


@pytest.mark.parametrize("case", cases("column_name_cases.tsv"), ids=_ids("name"))
def test_a_column_name_is_refused_where_alter_refuses_it(case: dict[str, str]) -> None:
    allowed = case["allowed"] == "1"
    assert (column_name_reason(case["name"]) is None) is allowed
    if allowed:
        assert parse_columns(f"{case['name']}:float")[-1] == (case["name"], "`float$()")
    else:
        with pytest.raises(UqsError):
            parse_columns(f"{case['name']}:float")


# --- time_fraction: uqs.timefmt vs uqf_frontend.instants (Python twice) -------


@pytest.mark.parametrize("case", cases("time_fraction_cases.tsv"), ids=_ids("text"))
def test_finer_than_a_microsecond_is_one_rule(case: dict[str, str]) -> None:
    finer = case["finer"] == "1"
    assert timefmt.finer_than_a_microsecond(case["text"]) is finer
    if finer:
        with pytest.raises(instants.InstantRefused, match="finer than a"):
            instants.to_datetime(case["text"])
    else:
        instants.to_datetime(case["text"])


# --- nested_column: hdb_shape.column_names vs deploy's LIST_PY (Python twice) -


@pytest.mark.parametrize("case", cases("nested_column_cases.tsv"), ids=_ids("files"))
def test_a_nested_columns_hash_file_is_never_a_column(case: dict[str, str], tmp_path: Path) -> None:
    files = case["files"].split()
    want = sorted(case["columns"].split())
    assert sorted(hdb_shape.column_names(files)) == want
    table = tmp_path / "2026.09.15" / "t"
    table.mkdir(parents=True)
    # a `.d` that cannot be read here, so the files alone say; a table with none holds no column
    for name in {*files, ".d"}:
        (table / name).write_bytes(b"")
    assert sorted(hdb_shape.table_columns(table)) == want
    out = subprocess.run(
        [sys.executable, "-c", LIST_PY, str(tmp_path)], capture_output=True, text=True, check=True
    ).stdout
    assert json.loads(out)["partitions"]["2026.09.15"]["t"] == want


# --- kafka_topics: kafka_feed1's topics_from vs the uqs consumer's check_topics -


@pytest.mark.parametrize("case", cases("kafka_topics_cases.tsv"), ids=_ids("topics"))
def test_kafka_topics_from_the_environment_are_what_kafka_feed1_subscribes(
    case: dict[str, str], monkeypatch: pytest.MonkeyPatch
) -> None:
    """$UQF_KAFKA_TOPICS as each consumer reads it (#3352): "," was refused
    here and subscribed kafka_feed1 to no topic."""
    declared = {"uqf.client.flow": "kafka_flow"}
    monkeypatch.setattr(kafka_feed, "declared_topics", lambda _paths: declared)
    option = next(o for o in kafka_feed.FEED.options if o.name == "topics")
    topic = option.value(None, {kafka_feed.TOPICS_ENV: case["topics"]})
    if case["subscribes"] == "refused":
        with pytest.raises(UqsError):
            kafka_feed.check_topics(None, topic)  # ty: ignore[invalid-argument-type]
        return
    want = sorted(declared) if case["subscribes"] == "every" else case["subscribes"].split(",")
    assert list(kafka_feed.check_topics(None, topic)) == want  # ty: ignore[invalid-argument-type]


# --- the gate -----------------------------------------------------------------


def _registry() -> list[dict[str, str]]:
    return cases(REGISTRY)


def _q_defined(name: str) -> bool:
    """Is `name` defined at the start of a line of some q file under src/ or scripts/?"""
    pattern = re.compile(rf"^{re.escape(name)}:", re.M)
    files = [*REPO.glob("src/**/*.q"), *REPO.glob("scripts/**/*.q")]
    return any(pattern.search(p.read_text(encoding="utf-8", errors="replace")) for p in files)


def _side_exists(side: str) -> bool:
    """A q name, a script path (with its flag), or a dotted Python name."""
    if side.startswith("."):
        return _q_defined(side)
    if "/" in side:
        return (REPO / side.split()[0]).is_file()
    module, _, attr = side.rpartition(".")
    return hasattr(importlib.import_module(module), attr)


@pytest.mark.parametrize("pair", _registry(), ids=lambda p: p["pair"])
def test_a_registered_pair_has_a_table_both_sides_read(pair: dict[str, str]) -> None:
    table = CASES_DIR / pair["cases"]
    assert table.is_file(), f"{pair['pair']}: no case table {table}"
    assert cases(pair["cases"]), f"{pair['pair']}: {pair['cases']} has no case"
    for side, test in (("a", "a_test"), ("b", "b_test")):
        assert _side_exists(pair[side]), f"{pair['pair']}: side {pair[side]} no longer exists"
        path = REPO / pair[test]
        assert path.is_file(), f"{pair['pair']}: {pair[test]} does not exist"
        assert pair["cases"] in path.read_text(encoding="utf-8"), (
            f"{pair['pair']}: {pair[test]} does not read {pair['cases']}, so {pair[side]} "
            "is not held to it"
        )


def test_every_case_table_belongs_to_a_registered_pair() -> None:
    registered = {p["cases"] for p in _registry()}
    tables = {p.name for p in CASES_DIR.glob("*_cases.tsv")}
    assert tables - registered == set(), f"in tests/lib but not in {REGISTRY}"
    assert len(registered) == len(_registry()), "a table registered by two pairs"
