"""Fixes of the second hunt's `stack` batch (#3508)."""

from __future__ import annotations

import re
import subprocess
import textwrap

import pytest

from uqs import paths as stack_paths
from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, paths_for_root, repo_root
from uqs.stack import alive, gateway, occupancy, odbc_home, start_lines


def _section(text: str, name: str) -> str:
    return text.split(f"\\d .{name}", 1)[1].split("\n\\d ", 1)[0]


def test_the_stacks_subscribers_resubscribe_to_a_restarted_tickerplant():
    """L03: TorQ's own settings turn AUTORECONNECT off, so after `uqs restart stp1`
    rdb1 and wdb1 stayed unsubscribed for good while `uqs status` showed them up.
    uqf's settings, loaded after TorQ's into every process, turn it on."""
    paths = stack_paths.default_paths()
    torq = (paths.torqhome / "config" / "settings" / "default.q").read_text()
    assert re.search(r"(?m)^AUTORECONNECT:0b", _section(torq, "sub")), (
        "TorQ no longer turns AUTORECONNECT off - the uqf setting may be redundant"
    )
    ours = (paths.repo_root / "scripts" / "torqconfig" / "settings" / "default.q").read_text()
    assert re.search(r"(?m)^AUTORECONNECT:1b", _section(ours, "sub"))


# ----------------------------------------------- C05: a base port past 65535 is refused


@pytest.fixture
def tree(tmp_path, monkeypatch):
    monkeypatch.setenv("UQS_DATA_ROOT", str(tmp_path))
    for var in ("UQS_TORQ_LAUNCHER", "TORQHOME", "TORQAPPHOME", "UQS_RUNTIME"):
        monkeypatch.delenv(var, raising=False)
    return paths_for_root(repo_root())


def test_a_start_whose_ports_pass_65535_is_refused_not_looked_past(tree, monkeypatch):
    """C05 (#2609): the range refusal was raised inside the advisory port lookup,
    which logged it as a failed look and let the start go on."""
    monkeypatch.setattr(alive, "_command_lines", lambda timeout=None: [])
    with pytest.raises(UqsError, match=r"would listen on port 65536.*choose a lower --base-port"):
        occupancy.refuse_if_taken(tree, 65500)


def test_the_dry_run_of_such_a_start_refuses_too(tree):
    with pytest.raises(UqsError, match=r"would listen on port 65536.*choose a lower --base-port"):
        start_lines.plan(tree, "all", base_port=65500)


# ------------------------------------------------ L02: a gateway answer across RDB and HDB


def _q(tmp_path, body: str) -> str:
    q = q_interpreter()
    if q is None:
        pytest.skip("no q interpreter")
    script = tmp_path / "join.q"
    script.write_text(f"join:{gateway.JOIN}\n{textwrap.dedent(body)}\nexit 0\n")
    done = subprocess.run(
        [str(q), str(script), "-q"],
        capture_output=True,
        text=True,
        timeout=60,
        stdin=subprocess.DEVNULL,
    )
    return done.stdout + done.stderr


def test_the_gateway_join_keeps_every_column_of_tables_from_rdb_and_hdb(tmp_path):
    """L02: a plain select came back as a list of dictionaries, because the HDB's
    rows carry `date` and the RDB's do not; `raze` of such tables is a list."""
    said = _q(
        tmp_path,
        """
        r:([] sym:`a`b; n:1 2); h:([] date:2#2026.01.01; sym:`c`a; n:3 4)
        j:join (r;h)
        0N!(98h=type j; cols j; count j; j`n)
        """,
    )
    assert "(1b;`sym`n`date;4;1 2 3 4)" in said, said


@pytest.mark.parametrize(
    "answers",
    ["(5;7)", "(`a`b!1 2;`a`b!3 4)", "(([sym:enlist `a] n:enlist 1);([sym:enlist `a] n:enlist 2))"],
)
def test_the_gateway_join_refuses_what_it_cannot_combine(tmp_path, answers):
    """L02: the RDB's per-sym counts were overwritten by the HDB's (a keyed table's
    raze upserts), and `count trades` came back as `107 0`."""
    said = _q(tmp_path, f'-1 @[join;{answers};{{"ERR ",x}}]')
    assert "ERR an atom, dictionary or keyed table from each of several servers" in said, said
    assert "--servers rdb" in said


def test_the_gateway_join_concatenates_lists_and_passes_one_answer_through(tmp_path):
    said = _q(tmp_path, "0N!(join (1 2;3 4);join enlist 9;join ())")
    assert "(1 2 3 4;,9;())" in said, said


def test_a_query_over_one_server_type_still_uses_torqs_own_join():
    assert gateway.expression("1", "rdb") == '.gw.syncexec["1";`rdb]'
    assert gateway.expression("1").startswith(f'.gw.syncexecj["1";`rdb`hdb;{gateway.JOIN}')


def test_an_approved_packages_row_with_an_extra_cell_is_refused_by_file_and_line(tmp_path):
    """C06: a trailing comma was a bare AttributeError traceback."""
    (tmp_path / odbc_home.APPROVED).write_text(
        "name,version,platform,sha256\nok,1,linux,AB\nother,0.9,linux-x86_64,abc,\n"
    )
    with pytest.raises(UqsError, match=r"approved_packages\.csv:3: expected name,version"):
        odbc_home.approved(tmp_path)
    (tmp_path / odbc_home.APPROVED).write_text("name,version,platform,sha256\nok,1,linux,AB\n")
    assert list(odbc_home.approved(tmp_path)) == ["ab"]


def test_a_replays_remedies_name_the_runtime_and_base_port_they_refuse_for(monkeypatch):
    """C07: `uqs start stp1` as printed started the default runtime's plant, and the
    replay asked for another's refused again."""
    from uqs.stack import replay

    monkeypatch.setenv("UQS_RUNTIME", "torq")
    monkeypatch.delenv("UQS_VIA_TARGET", raising=False)
    monkeypatch.setattr(replay, "running_plants", lambda timeout=None: [])
    with pytest.raises(UqsError, match=r"`uqs --runtime torq start stp1 --base-port 47300`"):
        replay.resolve_plant(base_port=47300, strict=True)
    monkeypatch.setattr(replay, "_command_lines", lambda timeout=None: [])
    with pytest.raises(UqsError, match=r"`uqs --runtime torq start hdb1 --base-port 47300`"):
        replay.running_hdb_dir(47300)


def test_a_rehearsals_refusal_names_the_start_for_its_runtime_and_port(tmp_path, monkeypatch):
    from uqs.stack import rehearsal

    monkeypatch.setenv("UQS_RUNTIME", "torq")
    monkeypatch.delenv("UQS_VIA_TARGET", raising=False)
    monkeypatch.setenv("UQS_DATA_ROOT", str(tmp_path))
    paths = paths_for_root(repo_root(), "torq")
    with pytest.raises(UqsError, match=r"run `uqs --runtime torq start --base-port 47300` first"):
        rehearsal.refuse_unbootstrapped(paths, ["start", "rdb1"], 47300)
