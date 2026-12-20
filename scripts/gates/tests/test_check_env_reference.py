"""Tests for the env-reference rule, `scripts/gates/policy/env_reference.py`.

The gate had no tests at all, which for a checker means nobody has seen it
fail - the repository's own recurring failure mode (a hook scoped to nothing,
a drift test that skipped every case). So each branch of the new check gets a
case it must flag and one it must not, and the flag cases are the three
themes the file's header says must stay out: a secret, a per-run argument and
a key nothing reads.
"""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]

_SPEC = importlib.util.spec_from_file_location(
    "env_reference", REPO / "scripts" / "gates" / "policy" / "env_reference.py"
)
assert _SPEC and _SPEC.loader
cer = importlib.util.module_from_spec(_SPEC)
sys.modules["env_reference"] = cer
_SPEC.loader.exec_module(cer)


def test_only_the_dotenv_reader_s_variables_count_as_read_from_dotenv():
    """`.qdata.cfg` is the one reader with a file fallback. The check must
    rest on that pattern alone - a variable read by os.environ.get or getenv
    is NOT read from .env, however documented it is."""
    names = cer.dotenv_read_names(REPO)
    assert "DATABENTO_DATA_DIR" in names
    assert "UQF_FRONTEND_GATEWAY_PASSWORD" not in names, "read by Settings.from_env, not from .env"
    assert "UQF_STATUS_DIR" not in names, "read by getenv in status.q"


def test_the_example_file_parses_keys_and_ignores_comments(monkeypatch, tmp_path):
    example = tmp_path / ".env.example"
    example.write_text("# comment\n\nA=1\n  B = two  \n# C=not a key\nNOEQUALS\n")
    monkeypatch.setattr(cer, "ENV_EXAMPLE", example)
    assert cer.env_example_keys(REPO) == {"A", "B"}


def test_a_missing_example_file_is_an_empty_set_not_an_error(monkeypatch, tmp_path):
    monkeypatch.setattr(cer, "ENV_EXAMPLE", tmp_path / "absent")
    assert cer.env_example_keys(REPO) == set()


def _run_with_example(monkeypatch, tmp_path, text: str) -> tuple[int, str]:
    import io
    from contextlib import redirect_stderr

    example = tmp_path / ".env.example"
    example.write_text(text)
    monkeypatch.setattr(cer, "ENV_EXAMPLE", example)
    err = io.StringIO()
    with redirect_stderr(err):
        rc = cer.run(REPO)
    return rc, err.getvalue()


def test_the_real_example_file_passes():
    """The committed file is the reference; the gate must accept it."""
    assert cer.env_example_keys(REPO) <= cer.dotenv_read_names(REPO)


def test_the_variable_that_is_read_from_dotenv_is_accepted(monkeypatch, tmp_path):
    rc, err = _run_with_example(monkeypatch, tmp_path, "DATABENTO_DATA_DIR=/x\n")
    assert rc == 0
    assert "In .env.example" not in err


def test_a_secret_in_the_example_is_refused_naming_its_real_reader(monkeypatch, tmp_path):
    """Environment only, no file fallback, because a file fallback is
    how a credential ends up committed. The message says WHERE it is really
    read, so the fix is obvious."""
    rc, err = _run_with_example(
        monkeypatch, tmp_path, "DATABENTO_DATA_DIR=/x\nUQF_FRONTEND_GATEWAY_PASSWORD=pw\n"
    )
    assert rc == 1
    assert "UQF_FRONTEND_GATEWAY_PASSWORD" in err
    assert "config.py" in err


def test_an_environment_only_variable_in_the_example_is_refused(monkeypatch, tmp_path):
    """A variable read straight from the environment is ignored in .env, so
    the refusal names the file that really reads it - here status.q, for
    wiring build_env sets on every TorQ process."""
    rc, err = _run_with_example(
        monkeypatch, tmp_path, "DATABENTO_DATA_DIR=/x\nUQF_STATUS_DIR=/tmp/status\n"
    )
    assert rc == 1
    assert "UQF_STATUS_DIR" in err and "status.q" in err


def test_a_key_nothing_reads_is_refused_and_says_so(monkeypatch, tmp_path):
    rc, err = _run_with_example(monkeypatch, tmp_path, "DATABENTO_DATA_DIR=/x\nMYSTERY=1\n")
    assert rc == 1
    assert "MYSTERY" in err and "nothing reads it at all" in err


def test_the_refusal_points_at_the_header_that_explains_the_themes(monkeypatch, tmp_path):
    _, err = _run_with_example(monkeypatch, tmp_path, "DATABENTO_DATA_DIR=/x\nLOG_LEVEL=DEBUG\n")
    assert "Outside uqs, only .qdata.cfg reads .env" in err
    assert "header of .env.example" in err


# ------------------------------- the documented DEFAULT, not just the name


def test_the_documented_gateway_port_is_the_one_the_code_actually_defaults_to():
    """The gate above checks every variable is NAMED in the reference. It
    does not read the Default column, and that column was wrong for a
    release: #235 moved the frontend's default from 6052 (which is rdb1) to
    the gateway's port, and `docs/reference/environment.md` went on saying
    6052 with every check green.

    A name-only gate is the shape of the bug it was written to prevent -
    documentation that exists and is wrong reads as documentation that is
    right. Asserted against `Settings()` rather than the literal, so
    changing the default fails here until the reference is updated.
    """
    from uqf_frontend.config import Settings

    reference = REPO / "docs" / "reference" / "environment.md"
    # `lstrip` because the markdown formatter indents tables by two spaces,
    # which every renderer still reads as a table and this test did not.
    row = next(
        line.lstrip()
        for line in reference.read_text().splitlines()
        # The gateway port is derived from the stack root since #1536; that
        # row states what it is without one.
        if line.lstrip().startswith("| `UQF_FRONTEND_STACK_ROOT`")
    )
    assert str(Settings().port) in row, (
        f"environment.md documents a default the code does not use; "
        f"Settings().port is {Settings().port}, the row reads: {row}"
    )


# ----------------------------------------- the producer side, added with #371


def test_every_variable_build_env_exports_is_consumed_by_something():
    """The check itself, against the real tree.

    `build_env` writes every key into the generated setenv.sh, which every
    process torq.sh starts inherits, so an export nothing reads is pure cost.
    Nothing verified that until now: produced names were exempted from the
    stale direction because *we* never read them back, and the exemption was
    read as "no consumer needed at all". `KDBSTACKID` sat there exporting
    `-stackid <port>` to nobody, while torq.sh and launchprocess.sh built that
    flag themselves out of KDBBASEPORT.
    """
    produced = cer.produced_names(REPO)
    assert produced, "parsed no keys out of build_env - the dict literal moved"
    unconsumed = {n for n, files in cer.producer_consumers(REPO, produced).items() if not files}
    assert not unconsumed, f"exported by build_env, consumed by nothing: {sorted(unconsumed)}"


def test_the_vendored_process_csv_counts_as_a_consumer():
    """`.csv` is absent from SCANNED_SUFFIXES, and process.csv is where most of
    build_env is consumed - every `${KDBHDB}`-style placeholder in a row. The
    first version of this check scanned the read side's suffixes and reported
    KDBAPPCODE, whose only consumer is that file, as dead.

    A false positive on a live variable is worse than the hole the check was
    added to close, because it teaches the reader to disbelieve the gate."""
    consumers = cer.producer_consumers(REPO, {"KDBAPPCODE"})
    assert any(f.endswith("process.csv") for f in consumers["KDBAPPCODE"]), consumers["KDBAPPCODE"]


def test_a_variable_used_only_by_the_vendored_test_harness_is_not_consumed():
    """The distinction the check draws is not "does any file mention it" but
    "is the consuming file on a path this repository executes".

    lib/torq/tests/**/run.sh is the vendored framework's own harness, which
    this repository never runs, so a hit there must not keep a variable alive.
    KDBTESTS is the control: it appears all over that harness AND in
    lib/torq/torq.q, which every process loads, so it stays consumed."""
    assert "lib/torq/tests/" in cer.NON_CONSUMERS
    files = cer.producer_consumers(REPO, {"KDBTESTS"})["KDBTESTS"]
    assert files, "KDBTESTS is read by lib/torq/torq.q and must count as consumed"
    assert not any("lib/torq/tests/" in f for f in files), files


def test_the_mac_launcher_is_not_a_consumer_because_it_assigns_the_variable():
    """start_torq_demo_mac.sh is excluded for a stronger reason than disuse: it
    ASSIGNS the variables it reads (`KDBSTACKID="-stackid ${KDBBASEPORT}"`), so
    a hit there could never show that OUR exported value is wanted. Keeping it
    in scope would have made KDBSTACKID look live for ever."""
    assert any("start_torq_demo_mac" in skip for skip in cer.NON_CONSUMERS)


def test_self_names_this_file_where_it_sits_in_the_tree():
    """The gate skips its own source, whose regexes name example variables.
    It finds itself by its place in the tree checked, so that place must be
    where it really is."""
    assert REPO / cer.SELF == Path(str(cer.__file__)).resolve()
    assert str(cer.SELF) not in {f for fs in cer.read_names(REPO).values() for f in fs}


def test_a_uqs_variable_is_read_only_by_the_uqs_package():
    """UQS_ is the uqs Python's own prefix; a variable q reads is UQF_ (#1890):
    UQS_REQUIRE_LIVE_SOURCES was read by src/etl/core/source_credentials.q."""
    reads = {
        "UQS_RUNTIME": ["python/uqs/src/uqs/paths.py"],
        "UQS_REQUIRE_LIVE_SOURCES": ["src/etl/core/source_credentials.q", "python/uqs/x.py"],
        "UQF_ROOT": ["src/init.q"],
    }
    assert cer.prefix_problems(reads) == {
        "UQS_REQUIRE_LIVE_SOURCES": ["src/etl/core/source_credentials.q"]
    }


def test_a_duration_variable_must_name_its_unit():
    """#2111: a timeout, interval or retention whose name omits its unit is
    flagged; one that ends in its unit, or holds no duration, is not."""
    flagged = cer.unitless_durations(
        {
            "UQF_FRONTEND_TIMEOUT",
            "UQF_FRONTEND_CAPTURE_INTERVAL",
            "UQF_X_RETENTION",
            "UQF_FRONTEND_TIMEOUT_SECONDS",
            "UQF_HDB_RELOAD_SECONDS",
            "UQF_FRONTEND_ACTIVITY_RETENTION_DAYS",
            "UQF_POLL_INTERVAL_MS",
            "UQF_FRONTEND_MAX_ROWS",
            "UQF_Q_COVERAGE_RAN",
        }
    )
    assert flagged == ["UQF_FRONTEND_CAPTURE_INTERVAL", "UQF_FRONTEND_TIMEOUT", "UQF_X_RETENTION"]


def test_every_duration_variable_in_the_tree_names_its_unit():
    reads = set(cer.read_names(REPO)) | cer.produced_names(REPO) | cer.documented(REPO)[0]
    assert cer.unitless_durations(reads) == []


def test_a_constant_named_plain_ENV_is_a_read(tmp_path):
    """`ENV = "NAME"` is as much a declared read as `X_ENV = "NAME"`: the pattern
    wanted a prefix, so scripts/gates/qlint_graph.py's variable was undocumented
    and the gate passed (#3187, GATES-1)."""
    tool = tmp_path / "scripts" / "tool.py"
    tool.parent.mkdir(parents=True)
    tool.write_text('ENV = "UQF_SYNTH_KNOB"\nNOT_ENVELOPE = "UQF_SYNTH_OTHER"\n')
    assert set(cer.read_names(tmp_path)) == {"UQF_SYNTH_KNOB"}


def test_a_shell_or_yaml_read_of_a_tree_variable_is_a_read(tmp_path):
    """.sh and .yaml are scanned, but no pattern read them (GATES3-11): a
    script's `${UQF_X:-default}` was never asked for a row. A local is not."""
    sh = tmp_path / "scripts" / "dev" / "launch.sh"
    sh.parent.mkdir(parents=True)
    sh.write_text('q="${UQF_SYNTH_SHELL:-/opt/q}"\necho "$PREFIX $UQS_SYNTH_PLAIN"\n')
    yml = tmp_path / "sidecars" / "x.yaml"
    yml.parent.mkdir(parents=True)
    yml.write_text("root: ${UQF_SYNTH_YAML}\n")
    assert set(cer.read_names(tmp_path)) == {
        "UQF_SYNTH_SHELL",
        "UQS_SYNTH_PLAIN",
        "UQF_SYNTH_YAML",
    }


def test_a_q_read_in_a_block_or_trailing_comment_is_not_a_read(tmp_path):
    """q_source's comment model, shared by the rules (#3187, GATES-16)."""
    q = tmp_path / "src" / "a.q"
    q.parent.mkdir(parents=True)
    g = "get" + "env"  # spelt apart: this file is under scripts/, which the gate scans
    q.write_text(f"a:{g}`UQF_SYNTH_LIVE / {g}`UQF_SYNTH_TRAIL\n/\n{g}`UQF_SYNTH_BLOCK\n\\\n")
    assert set(cer.read_names(tmp_path)) == {"UQF_SYNTH_LIVE"}


def _verdict(monkeypatch, *, reads=None, produced=(), exact=(), consumers=None):
    """run() over this checkout's page with what the code reads replaced: (rc, stderr).

    Every input run() judges is stubbed, so each case moves exactly one of them
    off agreement and the failing verdict is run()'s own, not a helper's (#3205).
    """
    import io
    from contextlib import redirect_stderr, redirect_stdout

    reads = reads if reads is not None else {n: ["src/a.q"] for n in exact}
    monkeypatch.setattr(cer, "read_names", lambda root: dict(reads))
    monkeypatch.setattr(cer, "produced_names", lambda root: set(produced))
    monkeypatch.setattr(cer, "documented", lambda root: (set(exact), set()))
    monkeypatch.setattr(
        cer,
        "producer_consumers",
        lambda root, names: consumers if consumers is not None else {n: ["lib/x"] for n in names},
    )
    monkeypatch.setattr(cer, "dotenv_read_names", lambda root: set())
    monkeypatch.setattr(cer, "env_example_keys", lambda root: set())
    err = io.StringIO()
    with redirect_stderr(err), redirect_stdout(io.StringIO()):
        rc = cer.run(REPO)
    return rc, err.getvalue()


def test_run_passes_when_page_and_code_agree(monkeypatch):
    assert _verdict(monkeypatch, exact={"UQF_SYNTH_A"}) == (0, "")


def test_run_fails_on_a_read_the_page_does_not_list(monkeypatch):
    rc, err = _verdict(monkeypatch, reads={"UQF_SYNTH_NEW": ["src/a.q"]})
    assert rc == 1
    assert "absent from docs/reference/environment/read.csv" in err and "UQF_SYNTH_NEW" in err


def test_run_fails_on_a_row_nothing_reads(monkeypatch):
    rc, err = _verdict(monkeypatch, reads={}, exact={"UQF_SYNTH_GONE"})
    assert rc == 1 and "read by nothing" in err and "UQF_SYNTH_GONE" in err


def test_run_fails_on_a_produced_variable_the_page_does_not_list(monkeypatch):
    rc, err = _verdict(monkeypatch, reads={}, produced={"KDBSYNTH"})
    assert rc == 1 and "Produced by build_env, absent" in err and "KDBSYNTH" in err


def test_run_fails_on_a_produced_variable_nothing_consumes(monkeypatch):
    rc, err = _verdict(
        monkeypatch, reads={}, produced={"KDBSYNTH"}, exact={"KDBSYNTH"}, consumers={"KDBSYNTH": []}
    )
    assert rc == 1 and "consumed by nothing" in err and "KDBSYNTH" in err


def test_run_fails_on_a_uqs_variable_read_outside_uqs(monkeypatch):
    rc, err = _verdict(monkeypatch, reads={"UQS_SYNTH": ["src/a.q"]}, exact={"UQS_SYNTH"})
    assert rc == 1 and "UQS_ variable read outside" in err and "UQS_SYNTH" in err


def test_run_fails_on_a_duration_without_its_unit(monkeypatch):
    rc, err = _verdict(monkeypatch, exact={"UQF_SYNTH_TIMEOUT"})
    assert rc == 1 and "does not say its unit" in err and "UQF_SYNTH_TIMEOUT" in err


def test_a_row_split_by_an_unquoted_comma_is_refused_by_line(tmp_path):
    """A description holding an unquoted comma used to lose everything after it
    from the rendered table, silently (#3202)."""
    table = Path("read.csv")
    (tmp_path / table).write_text(
        "variable,read_by,required,unset\n`A`,x,no,fine\n`B`,x,no,cut here, and this is lost\n"
    )
    with pytest.raises(ValueError, match=r"read\.csv:3: 4 columns expected"):
        cer.declared_rows(tmp_path, table)
    (tmp_path / table).write_text('variable,read_by,required,unset\n`B`,x,no,"kept, whole"\n')
    assert cer.declared_rows(tmp_path, table)[0]["unset"] == "kept, whole"


def test_an_aliased_read_and_a_click_envvar_are_reads_and_an_assignment_is_not(tmp_path):
    """A read through an alias of os.environ, and click's envvar option, read the
    environment with no `os.` the patterns knew; a subscript assigned builds a
    child's environment and reads nothing (GATES-13)."""
    tool = tmp_path / "scripts" / "tool.py"
    tool.parent.mkdir(parents=True)
    e, q = "env", '"'  # spelt apart: this file is under scripts/, which the gate scans
    tool.write_text(
        f"{e} = os.environ if environ is None else environ\n"
        f"a = {e}.get({q}UQF_SYNTH_GET{q})\n"
        f"b = environ[{q}UQF_SYNTH_SUB{q}]\n"
        f"{e}[{q}UQF_SYNTH_SET{q}] = a\n"
        f"os.{e}iron[{q}UQF_SYNTH_OSSET{q}] = a\n"
        f"c = {e}[{q}UQF_SYNTH_CMP{q}] == a\n"
        f"opt = click.option('--x', {e}var={q}UQF_SYNTH_CLICK{q})\n"
    )
    assert set(cer.read_names(tmp_path)) == {
        "UQF_SYNTH_GET",
        "UQF_SYNTH_SUB",
        "UQF_SYNTH_CMP",
        "UQF_SYNTH_CLICK",
    }


def test_tz_is_a_prerequisite_q_reads_without_naming_it():
    assert "TZ" in cer.PREREQUISITES
    assert "`TZ`" in (REPO / cer.DOC).read_text()


# The sources below are written in pieces: this file is scanned by the gate it tests,
# and a read spelled out whole in a string would be a read of this file.
_READ_OF_A = "getenv" + '("ZZ_A")'
_READ_OF_E = "os.environ" + '.get("ZZ_E")'


def test_every_way_python_reads_the_environment_is_a_read(tmp_path):
    """D19: only the `.get` form was seen of five spellings."""
    (tmp_path / "python" / "x" / "src").mkdir(parents=True)
    (tmp_path / "python" / "x" / "src" / "m.py").write_text(
        "from os import getenv\n"
        "import os\n"
        f"a = {_READ_OF_A}\n"
        'b = "ZZ_B" in os.environ\n'
        'c = os.environ.setdefault("ZZ_C", "1")\n'
        'd = os.environ.pop("ZZ_D")\n'
        f"e = {_READ_OF_E}\n"
        'f = "not_a_name" in os.environ\n'
        'g = "ZZ_G" in some_dict\n'
    )
    names = cer.read_names(tmp_path)
    assert {"ZZ_A", "ZZ_B", "ZZ_C", "ZZ_D", "ZZ_E"} <= set(names)
    assert "ZZ_G" not in names and "not_a_name" not in names


def test_q_reads_through_a_cast_symbol_and_a_parenthesized_list_are_reads(tmp_path):
    (tmp_path / "src").mkdir()
    (tmp_path / "src" / "m.q").write_text(
        "a:getenv" + '`$"ZZ_A";\n' + "b:getenv each " + "(`ZZ_B;`ZZ_C);\n"
    )
    assert {"ZZ_A", "ZZ_B", "ZZ_C"} <= set(cer.read_names(tmp_path))


def test_reads_by_symbol_application_keyword_list_and_subscript_are_reads(tmp_path):
    """GATEMUT G33: four spellings of a read the patterns passed over. Spelt in pieces: this
    file is under scripts/, which the gate scans."""
    g, e, pe = "get" + "env", "env" + "var", "process" + ".env"
    files = {
        "src/a.q": f"x:{g}@`UQF_SYNTH_A\n",
        "python/uqs/src/uqs/m.py": f'import os\nos.{g}(key="UQF_SYNTH_B")\n'
        f'opt({e}=["UQF_SYNTH_C", "UQF_SYNTH_D"])\n',
        "web/src/e.ts": f'const v = {pe}["UQF_SYNTH_E"];\n',
    }
    for rel, text in files.items():
        f = tmp_path / rel
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(text)
    assert set(cer.read_names(tmp_path)) == {f"UQF_SYNTH_{c}" for c in "ABCDE"}
