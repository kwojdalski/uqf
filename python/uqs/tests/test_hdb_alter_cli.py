"""`uqs data check --table` and `uqs data alter`, end to end on a real q (#1755).

Each case builds a temporary HDB with q: five date partitions, `pb` on the last
three only (a backfilled table), `other` on all five, both enumerated against
one shared sym file. The commands then run as an operator runs them, through
the CLI, and the files are compared byte for byte. KDB-X only: the q script
refuses PeachQ, which cannot write a partitioned HDB natively (each case is in
python/peachq_known_gaps.txt).

The --attachment cases go through a stand-in `ssh` on PATH that runs the remote
script with bash on this machine: what is tested is the script uqs sends - the
copy into a temporary directory, the run with $QCMD, the clean-up - not ssh.
The Docker lane (tests/remote) would put a real sshd in between.
"""

from __future__ import annotations

import hashlib
import json
import os
import subprocess
from pathlib import Path
from typing import Any

import pytest
from attach_backfill_support import HdbStack, save_attachment
from typer.testing import CliRunner

import uqs.cli.entry  # noqa: F401 - registers every command on the app
from uqs.attach import backfill_owner, hdb_where, service
from uqs.attach.facts import Host
from uqs.attach.schema import TableSpec
from uqs.cli.common import shared
from uqs.cli.common.shared import app

BUILD_Q = r"""
r:hsym `$getenv`HDB;
put:{[r;d;t;x] (` sv r,(`$string d),t,`) set .Q.en[r] x};
{[r;d] put[r;d;`other;([] time:3#d+0D; sym:`a`b`c; v:1 2 3f)]}[r] each 2026.01.01+til 5;
pb:{[d] ([] time:d+0D 0D01; sym:`x`a; amt:1.5 2.5; n:3 4i)};
{[r;d] put[r;d;`pb;pb d]}[r] each 2026.01.03+til 3;
if[count getenv`SKEW; @[` sv r,`2026.01.04`pb;`.d;:;`time`sym`n`amt]];
exit 0
"""

PB = TableSpec("pb", (("time", "p"), ("sym", "s"), ("amt", "f"), ("n", "i")))


@pytest.fixture
def world(q_binary, monkeypatch, tmp_path):
    """A temporary HDB built by q, the environment the CLI runs q in, and the log."""
    q, env = q_binary
    for key in ("QHOME", "QLIC"):
        if env.get(key):
            monkeypatch.setenv(key, env[key])
    monkeypatch.setenv("QCMD", q)
    hdb = tmp_path / "hdb"
    errors: list[str] = []

    class Log:
        def error(self, message, *args):
            errors.append(str(message).format(*args))

        def __getattr__(self, _name):
            return lambda *a, **k: None

    monkeypatch.setattr(shared, "log", Log())

    def build(skew: bool = False) -> Path:
        script = tmp_path / "build.q"
        script.write_text(BUILD_Q)
        subprocess.run([q, str(script), "-q"], env={**env, "HDB": str(hdb),
                       "SKEW": "1" if skew else ""}, stdin=subprocess.DEVNULL,
                       capture_output=True, check=True, timeout=60)  # fmt: skip
        return hdb

    return type("World", (), {"hdb": hdb, "build": build, "errors": errors, "tmp": tmp_path})


def run_uqs(*argv: str):
    return CliRunner().invoke(app, list(argv), env={"COLUMNS": "300"})


def digest(root: Path) -> dict[str, str]:
    """Every file under `root`, and beside it (the journal), with its sha256."""
    files = [*root.rglob("*"), *root.parent.glob(f"{root.name}.uqf-alter/*")]
    return {
        str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(files) if p.is_file()
    }


def doc(result) -> dict:
    return json.loads(result.stdout)


# ------------------------------------------------------------------ dry run


@pytest.mark.needs_kx_os
def test_a_dry_run_writes_nothing_and_creates_no_journal(world):
    hdb = world.build()
    before = digest(hdb)
    for argv in (
        ["alter", "--table", "pb", "--reorder", "n,amt,sym,time"],
        ["alter", "--table", "pb", "--rename", "amt:amount"],
        ["alter", "--table", "pb", "--attr", "sym:g"],
        ["alter", "--table", "pb", "--cast", "n:long"],
        ["check", "--table", "pb"],
    ):
        result = run_uqs("data", *argv, "--hdb", str(hdb))
        # a check that finds the table lacking is a problem found; an alter's plan is a plan
        assert result.exit_code == (argv[0] == "check"), (argv, result.output, world.errors)
        assert "dry run: nothing was changed" in result.output
    assert digest(hdb) == before, "every file's bytes are unchanged"
    assert not (hdb.parent / "hdb.uqf-alter").exists(), "and no journal was created"


@pytest.mark.needs_kx_os
def test_check_json_prints_one_document_for_a_refused_table(world, monkeypatch):
    """C04: _one printed the table's document, then the summary printed a second."""
    hdb = world.build()
    line = ["data", "check", "--hdb", str(hdb), "--table", "nosuch", "--json"]
    monkeypatch.setattr("sys.argv", ["uqs", *line])  # json_requested reads it
    result = run_uqs(*line)
    assert result.exit_code == 1, result.output
    report = doc(result)  # json.loads fails with "Extra data" on a second document
    assert report["ok"] is False
    assert "no partition holds nosuch" in report["error"]


@pytest.mark.needs_kx_os
def test_check_goes_on_past_a_refused_table_to_the_next(world):
    """#3182: `data check --table A --table B` stopped at A's refusal, B unchecked."""
    hdb = world.build()
    result = run_uqs("data", "check", "--hdb", str(hdb), "--table", "nosuch", "--table", "pb")
    assert result.exit_code == 1, result.output
    assert "2026.01.01" in result.output, "pb's plan is still shown"
    # nosuch's own refusal, by name (ERRMSG-4: it was q's bare 'rank), then the summary
    assert "refused: no partition holds nosuch and no schema declares it" in result.output
    assert world.errors == ["data check: nosuch, pb refused, failed or incomplete - see above"]


@pytest.mark.needs_kx_os
def test_a_check_that_finds_days_lacking_the_table_fails_until_they_are_filled(world):
    """The whole runtime's check exits 1 for such an HDB; the check of one table said ok."""
    hdb = world.build()
    line = ("data", "check", "--table", "pb", "--hdb", str(hdb))
    found = run_uqs(*line, "--json")
    d = doc(found)
    assert (found.exit_code, d["ok"], d["nothing_to_do"]) == (1, False, False)
    assert d["error"] == "pb is incomplete in 2 partition(s): 2026.01.01, 2026.01.02"
    text = run_uqs(*line)
    assert text.exit_code == 1 and d["error"] in " ".join(text.output.split())
    # writing what the check found is a success, and so is the check after it
    assert run_uqs(*line, "--apply", "--yes", "--json").exit_code == 0
    after = run_uqs(*line, "--json")
    assert (after.exit_code, doc(after)["ok"], doc(after)["nothing_to_do"]) == (0, True, True)


@pytest.mark.needs_kx_os
def test_the_plan_names_the_hdb_its_source_and_the_partitions(world):
    hdb = world.build()
    result = run_uqs("data", "alter", "--table", "pb", "--hdb", str(hdb),
                     "--reorder", "n,amt,sym,time", "--json")  # fmt: skip
    d = doc(result)
    assert d["ok"] and d["resolved_from"] == "--hdb" and d["hdb"] == str(hdb.resolve())
    assert d["plan"]["partitions_touched"] == ["2026.01.03", "2026.01.04", "2026.01.05"]
    assert d["plan"]["partitions_lacking"] == ["2026.01.01", "2026.01.02"]
    assert d["plan"]["journal"].startswith(str(hdb.resolve()) + ".uqf-alter/")
    assert any("writers were not checked" in w for w in d["warnings"])
    assert d["result"] is None


@pytest.mark.needs_kx_os
def test_json_without_yes_is_refused_and_writes_nothing(world, terminal, monkeypatch):
    """#2229: --json never asks - a refusal, exit 1 - though a terminal would say y."""
    hdb = world.build()
    before = digest(hdb)
    for argv in (
        ["alter", "--table", "pb", "--reorder", "n,amt,sym,time"],
        ["check", "--table", "pb"],
    ):
        line = ["data", *argv, "--hdb", str(hdb), "--apply", "--json"]
        monkeypatch.setattr("sys.argv", ["uqs", *line])  # json_requested reads it
        result = CliRunner().invoke(app, line, input="y\n")
        assert result.exit_code == 1, (argv, result.output)
        d = doc(result)
        assert d["ok"] is False and "cannot ask for confirmation: add --yes to write" in d["error"]
    assert digest(hdb) == before


# ------------------------------------------------------------------ applying


@pytest.mark.needs_kx_os
def test_check_table_apply_adds_the_empty_table_only_where_missing(world):
    hdb = world.build()
    before = digest(hdb)
    result = run_uqs("data", "check", "--hdb", str(hdb), "--table", "pb", "--apply", "--yes",
                 "--json")  # fmt: skip
    d = doc(result)
    assert result.exit_code == 0 and d["result"]["status"] == "applied", d
    assert d["result"]["final_check"]["clean"]
    after = digest(hdb)
    assert {k: after[k] for k in before} == before, "partitions with rows, other and sym unchanged"
    added = sorted(set(after) - set(before))
    # the fill's journal, beside the HDB as every alter journal is (#3190), and nothing else
    journal = d["result"]["journal"]
    assert journal == d["plan"]["journal"], "the journal the plan named is the one written"
    assert journal.startswith(str(hdb.resolve()) + ".uqf-alter/")
    assert json.loads(Path(journal).read_text())["status"] == "completed"
    beside = f"{hdb.name}.uqf-alter/{Path(journal).name}"  # digest keys hdb as given, unresolved
    tables = [a for a in added if not a.endswith(beside)]
    assert len(tables) == len(added) - 1, "the journal is among the files written"
    assert tables and all("/2026.01.01/pb/" in a or "/2026.01.02/pb/" in a for a in tables)
    template = (hdb / "2026.01.05" / "pb" / ".d").read_bytes()
    for day in ("2026.01.01", "2026.01.02"):
        assert (hdb / day / "pb" / ".d").read_bytes() == template, "the template's column order"
    assert d["plan"]["target"]["types"] == "psfi", "and its types"
    # a fill names the partitions it wrote, as every operation does: what the summary
    # and the override log count (#3246)
    assert d["result"]["partitions_touched"] == ["2026.01.01", "2026.01.02"]
    assert d["dry_run"] is False and d["nothing_to_do"] is False


@pytest.mark.needs_kx_os
def test_apply_with_nothing_to_write_is_not_a_dry_run_but_nothing_to_do(world):
    """`--apply --json` with nothing left said dry_run true (#3246): --apply was given."""
    hdb = world.build()
    first = run_uqs("data", "check", "--hdb", str(hdb), "--table", "pb", "--apply", "--yes")
    assert first.exit_code == 0, first.output
    assert "applied in 2 partition(s)" in first.output, "not 0: the fill names what it wrote"
    again = run_uqs("data", "check", "--hdb", str(hdb), "--table", "pb", "--apply", "--yes",
                    "--json")  # fmt: skip
    d = doc(again)
    assert again.exit_code == 0 and d["result"] is None, d
    assert d["dry_run"] is False and d["nothing_to_do"] is True


@pytest.mark.needs_kx_os
def test_a_plan_refused_before_the_partitions_says_nothing_of_them(world):
    """A refused --cast printed "holding 0 partition(s)" on an HDB that holds the
    table in three (#3246): alter.q refuses before it looks, so nothing is said."""
    hdb = world.build()
    result = run_uqs("data", "alter", "--table", "pb", "--hdb", str(hdb), "--cast", "n:nosuchtype")
    assert result.exit_code == 1, result.output
    assert "cannot cast to nosuchtype" in result.output
    assert "holding" not in result.output


@pytest.mark.needs_kx_os
@pytest.mark.parametrize("command", [["alter", "--rename", "amt:qty"], ["check"]])
def test_a_table_that_is_not_a_q_name_is_refused_before_any_partition(world, command):
    """A path as the table (`../2026.01.04/pb`) was joined into every partition: alter
    rewrote one directory three times and stopped part way, and check found nothing to do."""
    hdb = world.build()
    before = digest(hdb)
    verb, *rest = command
    argv = ["data", verb, "--table", "../2026.01.04/pb", "--hdb", str(hdb), *rest]
    result = run_uqs(*argv, "--apply", "--yes")
    assert result.exit_code == 1, result.output
    assert "../2026.01.04/pb is not a q table name" in result.output + "".join(world.errors)
    assert digest(hdb) == before


@pytest.mark.needs_kx_os
def test_reorder_then_undo_restores_every_file(world):
    hdb = world.build()
    before = {k: v for k, v in digest(hdb).items() if ".uqf-alter" not in k}
    applied = run_uqs("data", "alter", "--table", "pb", "--hdb", str(hdb),
                      "--reorder", "n,amt,sym,time", "--apply", "--yes", "--json")  # fmt: skip
    d = doc(applied)
    assert applied.exit_code == 0 and d["result"]["final_check"]["clean"], d
    changed = {k for k, v in digest(hdb).items() if before.get(k) not in (None, v)}
    assert changed == {str(hdb / day / "pb" / ".d") for day in d["plan"]["partitions_touched"]}
    undone = run_uqs("data", "alter", "--hdb", str(hdb), "--undo", d["plan"]["journal"],
                 "--apply", "--yes")  # fmt: skip
    assert undone.exit_code == 0, (undone.output[-600:], world.errors)
    assert {k: v for k, v in digest(hdb).items() if ".uqf-alter" not in k} == before


@pytest.mark.needs_kx_os
def test_undo_reads_a_relative_journal_from_where_the_operator_stands(world, monkeypatch):
    """ERRMSG3-5: alter.q runs with cwd = the repo root, so a relative --undo was refused
    as "no journal at ...", with "table None" and an empty operation in the plan."""
    hdb = world.build()
    applied = run_uqs("data", "alter", "--table", "pb", "--hdb", str(hdb), "--rename", "amt:amount",
                      "--apply", "--yes", "--json")  # fmt: skip
    journal = Path(doc(applied)["plan"]["journal"])
    monkeypatch.chdir(hdb.parent)
    planned = run_uqs(
        "data", "alter", "--hdb", "hdb", "--undo", str(journal.relative_to(hdb.parent))
    )
    assert planned.exit_code == 0, (planned.output[-600:], world.errors)
    assert "table      pb" in planned.output and "no journal" not in planned.output
    missing = run_uqs("data", "alter", "--hdb", "hdb", "--undo", "nosuch.json")
    assert "table      -" in missing.output and "None" not in missing.output
    assert f"refused: no journal at {hdb.parent / 'nosuch.json'}" in missing.output


# ------------------------------------------------------------------ refusals


@pytest.mark.needs_kx_os
def test_apply_without_a_terminal_and_without_yes_is_refused(world):
    hdb = world.build()
    before = digest(hdb)
    result = run_uqs(
        "data", "alter", "--table", "pb", "--hdb", str(hdb), "--rename", "amt:amount", "--apply"
    )
    assert result.exit_code == 1
    assert any("no terminal to ask on" in e and "--yes" in e for e in world.errors)
    assert digest(hdb) == before


@pytest.mark.needs_kx_os
def test_partitions_that_disagree_are_refused_naming_each_shape(world):
    hdb = world.build(skew=True)
    before = digest(hdb)
    result = run_uqs("data", "alter", "--table", "pb", "--hdb", str(hdb), "--cast", "n:long",
                     "--apply", "--yes", "--json")  # fmt: skip
    d = doc(result)
    assert result.exit_code == 1 and not d["ok"]
    assert "disagree" in d["error"]
    assert "n:i, amt:f  <- 2026.01.04" in d["error"]
    assert "amt:f, n:i  <- 2026.01.03, 2026.01.05" in d["error"]
    assert digest(hdb) == before, "before any write"


# ------------------------------------------------------------------ --attachment, over ssh


class ReloadingStack(HdbStack):
    """A scripted stack whose hdb1 answers and reloads."""

    def __init__(self, hdb: Path) -> None:
        super().__init__(hdb)
        reader = self.procs.pop(-self.named("hdb1")["port"])
        self.procs[reader["port"]] = reader
        self.reloaded: list[str] = []

    def call(self, endpoint, op, request):
        if op == "hdb_reload":
            self.reloaded.append(endpoint.procname)
            return {"status": "reloaded", "detail": ""}
        return super().call(endpoint, op, request)


@pytest.fixture
def attached(world, monkeypatch):
    """Attachment `pb` on a stack at 'testhost' - another machine - reached by a stand-in
    ssh that runs the remote script here, recording each destination it was given."""
    hdb = world.build()
    monkeypatch.setenv("UQS_ATTACH_DIR", str(world.tmp / "attachments"))
    fake = ReloadingStack(hdb.resolve())
    monkeypatch.setattr(service, "ipc_for", lambda att: fake)
    monkeypatch.setattr(hdb_where, "HOST", Host(local_names=("localhost",)))
    save_attachment("pb", hdb.resolve(), table=PB)
    bin_dir, remote_tmp = world.tmp / "bin", world.tmp / "remote-tmp"
    bin_dir.mkdir()
    remote_tmp.mkdir()
    log = world.tmp / "ssh.log"
    ssh = bin_dir / "ssh"
    ssh.write_text(f'#!/bin/sh\necho "$5" >> {log}\nexec env TMPDIR={remote_tmp} bash -s\n')
    ssh.chmod(0o755)
    monkeypatch.setenv("PATH", f"{bin_dir}{os.pathsep}{os.environ['PATH']}")
    return type("Attached", (), {"hdb": hdb, "stack": fake, "log": log, "remote_tmp": remote_tmp})


@pytest.mark.needs_kx_os
def test_attach_plans_and_applies_on_the_stack_s_host_and_reloads_its_readers(world, attached):
    hdb = attached.hdb
    plan = run_uqs("data", "alter", "--attachment", "pb", "--reorder", "n,amt,sym,time", "--json")
    d = doc(plan)
    assert plan.exit_code == 0 and d["ok"], (plan.output, world.errors)
    assert d["ssh"] == "testhost" and "pinned storage.hdb_dir" in d["resolved_from"]
    assert d["plan"]["table"] == "pb", "the attachment's own table, when none is named"
    applied = run_uqs("data", "alter", "--attachment", "pb", "--reorder", "n,amt,sym,time",
                  "--apply", "--yes", "--json")  # fmt: skip
    r = doc(applied)["result"]
    assert applied.exit_code == 0 and r["final_check"]["clean"], (applied.output, world.errors)
    assert attached.stack.reloaded == ["hdb1"]
    assert {"process": "hdb1", "ok": True, "outcome": "reloaded", "detail": ""} in r["readers"]
    # a plan, then --apply's plan and its write: each one ssh session to the stack's host
    assert attached.log.read_text().split() == ["testhost"] * 3
    assert not list(attached.remote_tmp.iterdir()), "the copied script is removed after each run"
    assert (hdb / "2026.01.05" / "pb" / "n").is_file()


@pytest.mark.needs_kx_os
def test_attach_refuses_while_a_backfill_owns_the_attachment(world, attached):
    before = digest(attached.hdb)
    backfill_owner.claim("pb", "pb_backfill", os.getpid(), "abc")
    result = run_uqs("data", "check", "--attachment", "pb", "--apply", "--yes")
    assert result.exit_code == 1
    assert any("attached backfill running" in e for e in world.errors), world.errors
    assert digest(attached.hdb) == before


def test_an_undo_plan_shows_the_current_shape_and_what_it_becomes(monkeypatch):
    """C10: the journal's source and target were printed as shape and becomes whichever
    way the run went, so an undo's plan said the opposite of its steps."""
    from types import SimpleNamespace

    from uqs.cli.data import hdb_scope

    said: list[str] = []
    monkeypatch.setattr(hdb_scope.console, "print", lambda text, *a, **k: said.append(str(text)))
    handle: Any = SimpleNamespace(hdb="/h", source="--hdb", warnings=[])
    renamed = {
        "source": {"cols": ["time", "bid"], "types": "pf"},
        "target": {"cols": ["time", "bidpx"], "types": "pf"},
        "table": "quote",
    }
    hdb_scope.show_plan(handle, {**renamed, "mode": "apply"})
    assert "shape      time:p, bid:f" in said and "becomes    time:p, bidpx:f" in said
    said.clear()
    hdb_scope.show_plan(handle, {**renamed, "mode": "undo"})
    assert "shape      time:p, bidpx:f" in said and "becomes    time:p, bid:f" in said
