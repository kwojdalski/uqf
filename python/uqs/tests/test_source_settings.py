"""sources.csv (#718): which file is read, what it may hold, and the stub.

The rules mirror `.qetl.source.read_settings` and `.qtorq.load_source_settings`
in q; the last tests hold the Python constants to the q ones, so the two
cannot quietly disagree about a column, a secret key or a path variable.
"""

from __future__ import annotations

import fcntl
import re
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.paths import UqsError, paths_for_root
from uqs.stack import source_settings as ss

UQF_ROOT = Path(__file__).resolve().parents[3]
CREDENTIALS_Q = UQF_ROOT / "src" / "etl" / "core" / "source_credentials.q"
TORQ_PIPELINE_Q = UQF_ROOT / "scripts" / "processes" / "torq_pipeline.q"

TRANSPORTS = ("ipc", "odbc", "local")
HEADER = "source,transport,setting,secret_env\n"

runner = CliRunner()


def _layers(root: Path) -> tuple[Path, Path, Path]:
    """(application, service, base) sources.csv for a tree at `root`."""
    app, serv, base = ss.layers(paths_for_root(root, "uqf"))
    return app, serv, base


def _write(path: Path, text: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


# --- which file ---------------------------------------------------------------


def test_the_layers_are_torqs_application_service_base(tmp_path):
    app, serv, base = _layers(tmp_path)
    assert app == tmp_path / "lib/torq-finance-starter-pack/appconfig/sources.csv"
    assert serv == tmp_path / "scripts/torqconfig/sources.csv"
    assert base == tmp_path / "lib/torq/config/sources.csv"


def test_the_most_specific_file_wins_whole(tmp_path):
    app, serv, base = _layers(tmp_path)
    paths = paths_for_root(tmp_path, "uqf")
    assert ss.selected(paths) is None
    _write(base, HEADER)
    assert ss.selected(paths) == base
    _write(serv, HEADER)
    assert ss.selected(paths) == serv
    _write(app, HEADER)
    assert ss.selected(paths) == app


def test_the_pure_torq_runtime_has_no_service_layer(tmp_path):
    assert len(ss.layers(paths_for_root(tmp_path, "torq"))) == 2


# --- what it may hold -----------------------------------------------------------


def test_a_header_alone_configures_nothing(tmp_path):
    assert ss.read(_write(tmp_path / "s.csv", HEADER), TRANSPORTS) == []


def test_a_row_is_read_with_its_line(tmp_path):
    f = _write(tmp_path / "s.csv", HEADER + "\nhdb_transfer,local,${KDBHDB},\n")
    (row,) = ss.read(f, TRANSPORTS)
    assert (row.source, row.transport, row.setting, row.secret_env) == (
        "hdb_transfer",
        "local",
        "${KDBHDB}",
        "",
    )


@pytest.mark.parametrize(
    ("text", "complaint"),
    [
        ("", "empty"),
        ("source,transport,setting\n", "lacks secret_env"),
        (HEADER.strip() + ",password\n", "password is not a column"),
        ("transport,source,setting,secret_env\n", "in the order"),
        (HEADER + "a,ipc,,\n", "line 2 needs a source, a transport and a setting"),
        (HEADER + "a,ftp,x,\n", "transport ftp is not one of"),
        (HEADER + "a,ipc,h:1,\na,ipc,h:2,\n", "a has more than one row - lines 2, 3"),
        (HEADER + "a,odbc,DRIVER=x;PWD=hunter2,\n", "secret inline"),
        (HEADER + "a,ipc,db1:5010:svc:hunter2,\n", "secret inline"),
        (HEADER + "a,odbc,DRIVER=x;ACCESSKEY=fake,\n", "secret inline"),  # #2334
        # a key holding a secret name anywhere, as q's is_secret_key reads it (#3244)
        (HEADER + "a,odbc,DRIVER=x;client_secret=fake,\n", "secret inline"),
        (HEADER + "a,odbc,DRIVER=x;PRIV_KEY_FILE_PWD=fake,\n", "secret inline"),
        (HEADER + "a,odbc,DRIVER=x;Auth_AccessToken=fake,\n", "secret inline"),
        # q's rules: a tab is text, not blank, and nothing follows a closing quote
        (HEADER + "\t\na,odbc,DRIVER=x,\n", "line 2 needs a source, a transport and a setting"),
        (HEADER + 'a,odbc,"DRIVER=x"  ,\n', "line 2 has text after a quoted field's closing"),
        # the file's own line, blank lines counted, as the q reader names it (#3173)
        (HEADER + "\nok,local,x,\n\nb,odbc,DSN=b;PWD=fake,\n", "line 5 holds a secret inline"),
        (HEADER + "\na,ipc,h:1,\n\na,ipc,h:2,\n", "a has more than one row - lines 3, 5"),
    ],
)
def test_a_malformed_file_is_refused_naming_what_is_wrong(tmp_path, text, complaint):
    f = _write(tmp_path / "s.csv", text)
    with pytest.raises(UqsError, match=re.escape(complaint)):
        ss.read(f, TRANSPORTS)


def test_a_file_opening_with_a_byte_order_mark_is_read(tmp_path):
    """#3244: q reads past it (#2550); uqs refused the header."""
    f = tmp_path / "s.csv"
    f.write_bytes(b"\xef\xbb\xbf" + (HEADER + "a,ipc,h:5010,\n").encode())
    assert [r.source for r in ss.read(f, TRANSPORTS)] == ["a"]


def test_a_secret_referenced_through_its_variable_is_accepted(tmp_path):
    f = _write(tmp_path / "s.csv", HEADER + "a,odbc,DRIVER=x;PWD={secret},A_PWD\n")
    assert ss.read(f, TRANSPORTS)[0].secret_env == "A_PWD"


@pytest.mark.parametrize(
    ("setting", "secret_env", "environ", "complaint"),
    [
        ("SCAFFOLDED", "", {}, "still the SCAFFOLDED stub"),
        ("${HOME}/hdb", "", {}, "${HOME} is not a path it may use"),
        ("${KDBHDB}", "", {}, "${KDBHDB} is not set"),
        ("PWD={secret}", "", {}, "{secret} with no secret_env"),
        ("h:1", "A_PWD", {}, "secret_env with no {secret}"),
        ("PWD={secret}", "A_PWD", {}, "A_PWD is not set"),
    ],
)
def test_what_would_stop_a_row_resolving_is_named(setting, secret_env, environ, complaint):
    row = ss.Row("a", "odbc", setting, secret_env, 2)
    assert complaint in ss.problems(row, {"KDBHDB": ""}, environ)


@pytest.mark.parametrize(
    ("setting", "complaint"),
    [
        ("${UQF_ROOT/hdb", "an unclosed ${"),
        ("${UQF_ROOT}/a/${KDBWDB", "an unclosed ${"),
        ("${UQF_ROOT}/hdb", "${UQF_ROOT}'s value holds a ${ of its own"),
    ],
)
def test_a_path_variable_q_refuses_is_named(setting, complaint):
    """q's expand_path_vars refuses an unclosed ${ and a value holding one of its
    own; `uqs config sources` reported neither (#3398)."""
    row = ss.Row("a", "odbc", setting, "", 2)
    assert complaint in ss.problems(row, {"UQF_ROOT": "/x/${UQF_ROOT}", "KDBWDB": "/w"}, {})


def test_an_odbc_row_holding_a_filesystem_path_is_named():
    """q's transport_accepts refuses it at connect; `config sources` said nothing."""
    row = ss.Row("duckdb_deals", "odbc", "/data/file.duckdb", "", 2)
    assert "an odbc setting is a connection string, not a filesystem path" in ss.problems(
        row, {}, {}
    )
    assert ss.problems(ss.Row("a", "local", "/data/hdb", "", 2), {}, {}) == []


def test_a_complete_row_has_no_problems():
    row = ss.Row("a", "odbc", "PWD={secret}", "A_PWD", 2)
    assert ss.problems(row, {}, {"A_PWD": "s3cret"}) == []


def test_describing_never_shows_a_secret(tmp_path, monkeypatch):
    _, serv, _ = _layers(tmp_path)
    _write(serv, HEADER + "a,odbc,DRIVER=x;PWD={secret},A_PWD\n")
    monkeypatch.setenv("A_PWD", "s3cret")
    monkeypatch.setenv("UQF_SOURCE_CRED_A", "override-value")
    path, rows = ss.describe(paths_for_root(tmp_path, "uqf"), TRANSPORTS)
    assert path == serv
    assert rows[0]["origin"] == "UQF_SOURCE_CRED_A", "the explicit override wins"
    assert "s3cret" not in repr(rows) and "override-value" not in repr(rows)


# --- the stub -----------------------------------------------------------------


def test_a_stub_with_no_file_anywhere_starts_one(tmp_path):
    app, _, _ = _layers(tmp_path)
    note = ss.add_stub(paths_for_root(tmp_path, "uqf"), "a", "odbc", TRANSPORTS)
    assert app.read_text() == HEADER + "a,odbc,SCAFFOLDED,\n"
    assert str(app) in note


def test_a_stub_keeps_every_row_the_stack_was_reading(tmp_path):
    app, serv, _ = _layers(tmp_path)
    _write(serv, HEADER + "b,local,${KDBHDB},\n")
    note = ss.add_stub(paths_for_root(tmp_path, "uqf"), "a", "odbc", TRANSPORTS)
    assert app.read_text() == HEADER + "b,local,${KDBHDB},\na,odbc,SCAFFOLDED,\n"
    assert serv.read_text() == HEADER + "b,local,${KDBHDB},\n", "the tree's file is untouched"
    assert f"a copy of {serv}" in note


def test_a_stub_copies_the_file_byte_for_byte(tmp_path):
    """hunt1220 configedit #11: read_text made a lone \\r inside a setting a line break."""
    app, serv, _ = _layers(tmp_path)
    serv.parent.mkdir(parents=True, exist_ok=True)
    serv.write_bytes((HEADER.replace("\n", "\r\n") + "b,odbc,DSN=a\rb,\r\n").encode())
    ss.add_stub(paths_for_root(tmp_path, "uqf"), "a", "odbc", TRANSPORTS)
    assert app.read_bytes() == serv.read_bytes() + b"a,odbc,SCAFFOLDED,\n"


def test_a_stub_never_overwrites_an_operators_row(tmp_path):
    app, _, _ = _layers(tmp_path)
    _write(app, HEADER + "a,odbc,DRIVER=x;Database=/live.duckdb,\n")
    before = app.read_text()
    note = ss.add_stub(paths_for_root(tmp_path, "uqf"), "a", "odbc", TRANSPORTS)
    assert app.read_text() == before
    assert "left as it is" in note


def test_a_stub_refuses_to_build_on_a_malformed_file(tmp_path):
    app, _, _ = _layers(tmp_path)
    _write(app, HEADER + "a,odbc,PWD=hunter2,\n")
    with pytest.raises(UqsError, match="secret inline"):
        ss.add_stub(paths_for_root(tmp_path, "uqf"), "b", "odbc", TRANSPORTS)


def test_a_stub_reads_and_writes_under_one_lock(tmp_path, monkeypatch):
    """#3244 (RACES-2): two stubs at once each wrote back what it had read, so
    one row was lost. The read now happens with the file's lock held."""
    app, _, _ = _layers(tmp_path)
    _write(app, HEADER)
    lock = app.parent / ".sources.csv.lock"
    real, held = ss.read, []

    def read(path, transports):
        with lock.open("a") as other:
            try:
                fcntl.flock(other, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                held.append(True)
            else:
                fcntl.flock(other, fcntl.LOCK_UN)
        return real(path, transports)

    monkeypatch.setattr(ss, "read", read)
    ss.add_stub(paths_for_root(tmp_path, "uqf"), "a", "odbc", TRANSPORTS)
    assert held == [True]
    assert app.read_text() == HEADER + "a,odbc,SCAFFOLDED,\n"


def test_a_sources_transport_is_what_q_resolved():
    assert ss.declared_transport("duckdb_deals") == "odbc"
    assert ss.declared_transport("hdb_transfer") == "local"
    assert ss.declared_transport("demo_deals") == "ipc"
    with pytest.raises(UqsError, match="no source 'nope'"):
        ss.declared_transport("nope")


def test_the_cli_shows_the_selected_file(monkeypatch, tmp_path):
    monkeypatch.setattr("uqs.cli.config.sources._paths", lambda: paths_for_root(tmp_path, "uqf"))
    _, serv, _ = _layers(tmp_path)
    _write(serv, HEADER + "a,odbc,PWD={secret},A_PWD\n")
    monkeypatch.delenv("A_PWD", raising=False)
    result = runner.invoke(cli.app, ["config", "sources"])
    assert result.exit_code == 0, result.output
    assert str(serv) in result.output.replace("\n", "")
    assert "A_PWD is not set" in result.output


# --- held to the q ------------------------------------------------------------


def _q_value(path: Path, name: str) -> str:
    found = re.search(rf"^(?:\.[A-Za-z_][\w.]*\.)?{name}:(.*)$", path.read_text(), re.MULTILINE)
    assert found, f"{name} is no longer defined in {path.name}"
    return found.group(1).strip()


def test_the_columns_are_the_ones_q_reads():
    assert _q_value(CREDENTIALS_Q, "settings_cols") == "`" + "`".join(ss.COLUMNS)


def test_the_secret_keys_and_markers_are_the_ones_q_uses():
    keys = re.findall(r'"([^"]*)"', _q_value(CREDENTIALS_Q, "secret_keys"))
    assert frozenset(keys) == ss.SECRET_KEYS
    assert _q_value(CREDENTIALS_Q, "settings_stub") == f'upper "{ss.STUB.lower()}"'
    assert _q_value(CREDENTIALS_Q, "secret_placeholder") == f'"{ss.SECRET_PLACEHOLDER}"'


def test_the_path_variables_are_the_ones_the_torq_adapter_allows():
    assert _q_value(TORQ_PIPELINE_Q, "source_settings_path_vars") == "`" + "`".join(ss.PATH_VARS)


def test_the_trees_own_file_is_a_header_and_nothing_else():
    """Demo sources stay on their fixtures until an operator configures one."""
    assert (UQF_ROOT / "scripts/torqconfig/sources.csv").read_text() == HEADER


def test_a_dry_run_stub_says_what_it_would_add_and_writes_nothing(tmp_path):
    """`uqs config sources stub --dry-run` (#1732)."""
    app, _, _ = _layers(tmp_path)
    note = ss.add_stub(paths_for_root(tmp_path, "uqf"), "a", "odbc", TRANSPORTS, dry_run=True)
    assert note.startswith("would add") and not app.exists()
