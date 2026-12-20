"""Generate python/uqs/src/uqs/generated/q_facts.py from the q tree (#818).

uqs runs without starting q, so the q facts it needs - the conflict
strategies, the run modes, the log levels, the run ledgers' columns - used to
be hand-copied into Python, each pinned to q's SOURCE TEXT by a regex of its
own in test_q_vocabularies.py. That pinned only what someone remembered to
pin, and broke on a reformat as readily as on a real change.

This runs scripts/generate/export_q_facts.q under KDB-X, which loads the tree
and prints the values themselves, and writes them as a Python module. The
module is committed, so uqs imports it without q.

The status file's facts (its states, its keys and its name, #1362) go to a second
module too, inside uqf_airflow_provider: that package runs in Airflow's own
environment and does not depend on uqs, so it cannot import the first. `--check` regenerates it in
memory and fails when the committed file differs - the same contract as every
other derived artefact here (docs/man.q, the contract surface).

KDB-X or PeachQ, like the contract surface: the hook runs it locally, and
CI's hooks job on PeachQ (#3132).

It is derive.py's `q-facts` target; this module exports and renders, and
derive.py compares or writes:

    uv run python scripts/generate/derive.py q-facts           # write
    uv run python scripts/generate/derive.py q-facts --check   # fail if stale
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "python" / "uqs" / "src"))

EXPORTER = REPO / "scripts" / "generate" / "export_q_facts.q"
OUT = REPO / "python" / "uqs" / "src" / "uqs" / "generated" / "q_facts.py"
#: The table -> producing jobs map grows with every plant table, so it has a module of
#: its own: kept in q_facts.py it pushed that module past its 400-line budget (#3056).
PRODUCERS_OUT = REPO / "python" / "uqs" / "src" / "uqs" / "generated" / "q_producers.py"
PROVIDER_OUT = (
    REPO / "python" / "uqf_airflow_provider" / "src" / "uqf_airflow_provider" / "q_facts.py"
)

#: What each fact is, for the module's comments - and the set the exporter
#: must print, so a fact added on one side only fails here.
FACTS = {
    "IO_STRATEGIES": "what a write may do with a row whose key exists - .qetl.io.strategies",
    "WINDOW_ORDERS": "the order a backfill does its windows in - .qetl.window_order.known",
    "FILL_WHENS": "which gaps make an on_conflict fill patch a row - .qetl.io.fill_whens",
    "DEFAULT_IO_STRATEGY": (
        "the strategy a worker that declares none writes with - .qetl.io.default_strategy"
    ),
    "RUN_MODES": "what a bounded run may do - .qetl.job.bounded.runtime.modes",
    "READ_ONLY_RUN_MODES": (
        "the run modes that open no source and write nothing - "
        ".qetl.job.bounded.runtime.read_only_modes"
    ),
    "LOG_LEVELS": "the levels .qetl.log writes, least to most severe - .qetl.log.levels",
    "LOG_CHANNELS": "the log channels a record may carry in its id - .qetl.log.channels (#2274)",
    "ETL_RUNS_COLUMNS": "the run ledger's columns - cols .qetl.run.init_runs[]",
    "ETL_RUN_META_COLUMNS": "the run facts ledger's columns - cols .qetl.run.init_meta[]",
    "STATUS_STATES": "every state a worker's status file may record - .qetl.status.status_states",
    "STATUS_TERMINAL_STATES": "the states that end a run - .qetl.status.terminal_states",
    "STATUS_FIELDS": "every key of a worker's status file, in order - .qetl.status.fields",
    "STATUS_SUCCESS_STATES": (
        "the states a worker's process exits 0 for - .qetl.job.bounded.exit_code"
    ),
    "STATUS_FILE_PREFIX": "a status file's name before the instance id - .qetl.status.file_prefix",
    "STATUS_FILE_SUFFIX": "a status file's name after the instance id - .qetl.status.file_suffix",
    "STOP_FILE_SUFFIX": (
        "a stop file's name after <worker>.<pid> - .qetl.job.bounded.stop.suffix (#2677)"
    ),
    "STOP_EXIT_CODE": (
        "the exit code of a run that stopped on request - .qetl.job.bounded.stop.code"
    ),
    "ONCE_OUTCOMES": "the outcomes a --once unit ends in - .qetl.once.outcomes (#2798)",
    "ONCE_KINDS": "every job kind a --once unit is defined for - .qetl.once.kinds",
    "ONCE_FILE_PREFIX": "an outcome file's name before the instance - .qetl.once.file_prefix",
    "ONCE_FILE_SUFFIX": "an outcome file's name after the instance - .qetl.once.file_suffix",
    "ONCE_EXIT_DONE": "the exit code of a unit that ran to its end - .qetl.once.codes",
    "ONCE_EXIT_FAILED": "the exit code of a unit that failed - .qetl.once.codes",
    "ONCE_EXIT_NO_WORK": "the exit code of a unit that found nothing to do - .qetl.once.codes",
    "ONCE_DEFAULT_TIMEOUT_SECONDS": (
        "how long a subscriber waits for its one batch by default - .qetl.once.default_timeout"
    ),
    "ONCE_MAX_TIMEOUT_SECONDS": "the longest an input wait may be set to - .qetl.once.max_timeout",
    "BOUNDED_DATASET_TIME_COLUMNS": (
        "dataset -> time column getdata reads it by - .qetl.job.bounded.read_time_column"
    ),
    "BOUNDED_DATASET_INSTRUMENT_COLUMNS": (
        "dataset -> its instrument column, empty if none - .qetl.job.bounded.read_instrument_column"
    ),
    "DAG_PRODUCERS": (
        "table -> the jobs that write it, reactions included - .qetl.dag.producers (#1862)"
    ),
    "SOURCE_TRANSPORTS": "source -> its transport, as its declaration resolved it (#1865)",
    "SOURCE_SHARED_CREDENTIALS": (
        "source -> the shared credential it takes when it has none of its own (#3488)"
    ),
    "CFG_SOURCES": "the worker-config layers, most significant first - .qetl.cfg.sources",
    "CFG_ENV_LAYER": "the layer that outranks a worker-config override - .qetl.cfg.env_layer",
    "CFG_OVERRIDE_LAYER": "the layer a worker-config override sits in - .qetl.cfg.override_layer",
    "CFG_ENV_PREFIX": "a worker-config key's environment variable prefix - .qetl.cfg.env_prefix",
    "SOURCE_CREDENTIAL_PREFIX": (
        "what a source's credential variable starts with - .qetl.source.credential_prefix"
    ),
    "VERSION_CHARS": (
        "the characters a source_version may hold - .qetl.job.bounded.version_chars (#3129)"
    ),
    "FIXTURE_TAG": "what a fixture run's release ends with - .qetl.source.fixture_tag",
    "REVISION_TAG": (
        "what precedes a worker's output revision in a release - "
        ".qetl.job.bounded.runtime.revision_tag"
    ),
    "REMOTE_CHUNK_ROWS": "the least a grant's max_rows may be - .qetl.io.remote.chunk_rows",
    "HORIZON_INSTALLED": (
        "what a horizon job's define installs in .qpipe.job.<name> - "
        ".qetl.job.stream.horizons.installed"
    ),
    "Q_TYPE_NAMES": "q's type characters (`meta`'s `t`) -> the names a cast takes (#1785)",
    "Q_TYPE_CHARS": "the names a q cast takes -> q's type characters (#1785)",
    "Q_ATTRIBUTES": "q's column attributes, as `attr` and `meta`'s `a` report them (#1785)",
    "VENDORED_LIB_FILES": (
        "the lib/ files the tree loads, which a release carries - .qetl.load.vendored (#3042)"
    ),
}

#: Each generated module: the package that reads it, and the facts it carries.
MODULES = {
    OUT: ("uqs", [n for n in FACTS if n != "DAG_PRODUCERS"]),
    PRODUCERS_OUT: ("uqs", ["DAG_PRODUCERS"]),
    PROVIDER_OUT: (
        "uqf_airflow_provider",
        [
            n
            for n in FACTS
            if n.startswith("STATUS_") or n in ("FIXTURE_TAG", "REVISION_TAG", "RUN_MODES")
        ],
    ),
}

HEADER = '''"""q facts {who} reads, generated from the q tree - DO NOT EDIT.

Written by scripts/generate/q_facts.py, which loads src/ under KDB-X and
reads each value (#818). A hook runs it with --check, so a change to any of
these in q fails the commit until this file is regenerated.
"""
'''


def export() -> dict[str, list[str] | str | int | dict[str, str] | dict[str, list[str]]]:
    """Run the q exporter and return its facts."""
    from uqs.interpreter import q_interpreter

    env = os.environ.copy()
    q = q_interpreter(env)
    if q is None:
        raise SystemExit("no q interpreter - set $QCMD, or put q on PATH")
    env.setdefault("QHOME", str(Path.home() / ".kx"))
    result = subprocess.run(
        [str(q), str(EXPORTER.relative_to(REPO)), "-q"],
        cwd=REPO,
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=120,
        check=False,
    )
    lines = result.stdout.strip().splitlines()
    if result.returncode != 0 or not lines:
        raise SystemExit(f"the q exporter failed:\n{result.stdout}\n{result.stderr}")
    facts = json.loads(lines[-1])
    if set(facts) != set(FACTS):
        raise SystemExit(f"the exporter printed {sorted(facts)}, expected {sorted(FACTS)}")
    return facts


def render(
    facts: dict[str, list[str] | str | int | dict[str, str] | dict[str, list[str]]], out_path: Path
) -> str:
    """The module, already ruff-formatted - the format hook would otherwise
    rewrite it, and --check would then call every commit's copy stale."""
    who, names = MODULES[out_path]
    out = [HEADER.format(who=who)]
    for name in names:
        value = facts[name]
        if isinstance(value, str):
            out.append(f"\n#: {FACTS[name]}\n{name}: str = {json.dumps(value)}\n")
            continue
        if isinstance(value, int):
            out.append(f"\n#: {FACTS[name]}\n{name}: int = {value}\n")
            continue
        # an empty dict has no list to show it is the tuple kind: it is the str map (T28)
        if isinstance(value, dict) and value and all(isinstance(v, list) for v in value.values()):
            items = ", ".join(
                f"{json.dumps(k)}: ({''.join(f'{json.dumps(w)}, ' for w in v)})"
                for k, v in value.items()
            )
            out.append(f"\n#: {FACTS[name]}\n{name}: dict[str, tuple[str, ...]] = {{{items}}}\n")
            continue
        names = facts.get("Q_TYPE_NAMES")
        if (
            name == "Q_TYPE_CHARS"
            and isinstance(names, dict)
            and {v: k for k, v in names.items()} == value
            and "Q_TYPE_NAMES" in MODULES[out_path][1]
        ):
            # the exact inverse of the table above it, so it is derived from it: 22 lines
            # fewer in a module held to 400, and the two cannot disagree
            out.append(
                f"\n#: {FACTS[name]}\n{name}: dict[str, str] = "
                "{v: k for k, v in Q_TYPE_NAMES.items()}\n"
            )
            continue
        if isinstance(value, dict):
            items = ", ".join(f"{json.dumps(k)}: {json.dumps(v)}" for k, v in value.items())
            out.append(f"\n#: {FACTS[name]}\n{name}: dict[str, str] = {{{items}}}\n")
            continue
        # each word as a string literal, escaped as the others are, and an
        # empty list as (), not the (,) ruff cannot parse (#2636)
        words = "".join(f"{json.dumps(w)}, " for w in value)
        out.append(f"\n#: {FACTS[name]}\n{name}: tuple[str, ...] = ({words})\n")
    formatted = subprocess.run(
        [sys.executable, "-m", "ruff", "format", "--stdin-filename", str(out_path), "-"],
        input="".join(out),
        cwd=REPO,
        capture_output=True,
        text=True,
        check=True,
    )
    return formatted.stdout
