"""A backfill shipped to the stack's machine (#3548): spool, rsync, import, coverage.

`--writer [USER@]HOST:/ABS/PATH`. ssh and rsync are faked - the "remote" is a directory here, and
the import it runs is `uqs job receiver import`'s own function, on the same world - everything else
is real: the extractor's q, the spool, the receiver's admission and journal, the HDB, coverage.
"""

from __future__ import annotations

import json
import os
import shlex
import shutil
import subprocess
from datetime import UTC, datetime
from pathlib import Path

import pytest
import typer
from attach_backfill_support import UQF_ROOT
from test_attach_backfill_remote import (  # noqa: F401
    FROM,
    TO,
    WORKER,
    approved,
    exported,
    read_rows,
    receivers,
    upstream,
    world,
)

from uqs.attach import (
    backfill_child,
    backfill_owner,
    backfill_plan,
    backfill_receiver,
    backfill_remote,
    backfill_ship,
    config,
    ship_state,
    ship_writer,
)
from uqs.attach.backfill import Destination, state_dir_of
from uqs.cli.job import backfill_attached, backfill_receive, backfill_shipped, backfill_ssh
from uqs.deploy import targets
from uqs.interpreter import q_interpreter
from uqs.liveness import process_mark
from uqs.paths import UqsError, paths_for_root

WRITER = "deploy@stack.example.test:/opt/uqf"

# --- the three forms -------------------------------------------------------------------------


def test_the_three_writer_forms_are_told_apart_by_their_shape():
    assert backfill_remote.split_writer("stack:7090") == ("stack:7090", None)
    assert backfill_remote.split_writer("ssh://me@stack:7090") == ("stack:7090", "me@stack")
    assert backfill_remote.split_writer(WRITER) == (WRITER, None)
    assert ship_writer.parse(WRITER) == ship_writer.Ship("deploy@stack.example.test", "/opt/uqf")
    assert ship_writer.parse("stack:/opt/uqf/") == ship_writer.Ship("stack", "/opt/uqf")


@pytest.mark.parametrize(
    ("text", "why"),
    [
        ("stack:opt/uqf", "must be absolute"),
        ("stack:opt", "must be absolute"),
        (":/opt/uqf", "with a host and an absolute path"),
        ("me@:/opt/uqf", "with a host and an absolute path"),
        ("stack:/opt/a b", "with a host and an absolute path"),
        ("-oProxyCommand=x@stack:/opt/uqf", "with a host and an absolute path"),  # U8
    ],
)
def test_a_writer_that_is_not_a_host_and_an_absolute_path_is_refused(text, why):
    with pytest.raises(UqsError, match=why):
        backfill_remote.split_writer(text)


def test_any_writer_is_refused_for_a_shipped_backfill(monkeypatch):
    def die(exc):  # _die logs and exits; the test wants the refusal itself
        raise exc

    monkeypatch.setattr(backfill_receive, "_die", die)
    with pytest.raises(UqsError, match="no receiver to bypass"):
        backfill_receive.extract(
            "pb-uat", WORKER, "v1", FROM, TO, writer=WRITER, mode="run", port=None,
            fixture=False, on_conflict=None, as_json=False, wait=True, verbose=False,
            trace=False, force=True,
        )  # fmt: skip


def test_a_shipped_backfill_must_be_waited_on():
    with pytest.raises(UqsError, match="needs --wait"):
        backfill_ssh.split(WRITER, wait=False, mode="run")
    assert backfill_ssh.split(WRITER, wait=False, mode="plan") == (WRITER, None)


# --- an inspection-only target ---------------------------------------------------------------


def test_an_inspection_target_is_refused_before_any_ssh_or_run(tmp_path, monkeypatch):
    declaration = tmp_path / "deploy_targets.toml"
    declaration.write_text(
        "[environments.production]\ninspection = true\n\n[targets.prod]\n"
        'ssh = "deploy@stack.example.test"\ndest = "/opt/uqf"\nprofile = "essential"\n'
        'environment = "production"\n'
    )
    monkeypatch.setenv(targets.DECLARATION_ENV, str(declaration))

    def never(*_a, **_k):
        raise AssertionError("reached past the inspection refusal")

    monkeypatch.setattr(backfill_remote, "launch_remote", never)
    with pytest.raises(UqsError, match="inspection mode"):
        backfill_ship.ship(
            paths_for_root(UQF_ROOT), "pb-uat", WORKER, "v1", FROM, TO,
            writer=WRITER, mode="run", runner=never,
            guard=lambda: backfill_ssh.refuse_ship(UQF_ROOT, WRITER),
        )  # fmt: skip


# --- the whole path --------------------------------------------------------------------------


class Remote:
    """ssh and rsync, faked: the stack's machine is a directory here."""

    def __init__(self, base: Path, importer, rsync_fails: int = 0) -> None:
        self.base, self.importer, self.calls = base, importer, []
        self.rsync_fails = rsync_fails
        self.copied: list[str] = []

    def local(self, path: str) -> Path:
        return self.base / path.lstrip("/")

    def __call__(self, argv, **_kw):
        self.calls.append(argv)
        ok = subprocess.CompletedProcess(argv, 0, "", "")
        if argv[0] == "rsync":
            if self.rsync_fails:
                self.rsync_fails -= 1
                return subprocess.CompletedProcess(argv, 23, "", "link dropped")
            self.copied.append(argv[-1])
            self.local(argv[-1].split(":", 1)[1]).parent.mkdir(parents=True, exist_ok=True)
            shutil.copytree(argv[-2], self.local(argv[-1].split(":", 1)[1]), dirs_exist_ok=True)
            return ok
        command = argv[-1]
        if command.startswith("mkdir"):
            self.local(shlex.split(command)[-1]).mkdir(parents=True, exist_ok=True)
            return ok
        if command.startswith("rm -rf"):
            shutil.rmtree(self.local(shlex.split(command)[-1]), ignore_errors=True)
            return ok
        words = shlex.split(command)
        spool = self.local(words[words.index("--spool") + 1])
        report = self.importer(words[words.index("--contract") + 1], spool)
        code = 1 if report["refused"] else 3 if backfill_ship.readers_owe(report) else 0
        return subprocess.CompletedProcess(argv, code, json.dumps(report) + "\n", "")


def _ship(world, remote, **kw):  # noqa: F811
    return backfill_ship.ship(
        world.paths, "pb-uat", WORKER, "v1", FROM, TO, writer=WRITER, mode="run",
        on_conflict="replace", runner=remote, guard=lambda: None, **kw,
    )  # fmt: skip


def test_a_shipped_backfill_is_imported_once_and_covers_what_was_committed(
    world,  # noqa: F811
    approved,  # noqa: F811
    receivers,  # noqa: F811
):
    def importer(contract, spool):
        return backfill_receiver.import_spool(
            world.paths, "pb-uat", contract, spool, ipc=world.stack
        )

    remote = Remote(world.tmp / "remote", importer)
    state = state_dir_of(world.paths, "pb-uat")
    report, code = _ship(world, remote)
    assert code == 0, report
    got = report["import"]
    assert got["committed"] and not got["refused"] and not got["duplicate"]
    assert read_rows(world.hdb, "2015.01.07") > 0, "the import wrote the stack's HDB"
    assert (state / "etl_coverage").is_file(), "coverage moved for what was committed"
    assert [c[0] for c in remote.calls] == ["ssh", "rsync", "ssh", "ssh"]
    assert not list((state / "ship").glob("*")), "the covered spool is deleted here"
    assert not remote.local(remote.copied[0].split(":", 1)[1].rstrip("/")).exists()
    assert all("BatchMode=yes" in " ".join(c) for c in remote.calls)
    # a second run plans from coverage: nothing is left to fetch, so nothing is shipped
    again, code = _ship(world, remote)
    assert again["shipped"] is False and code == 0


def test_coverage_moves_only_for_the_batches_the_import_reports(world, approved, receivers):  # noqa: F811
    """And a report that names none of them does not finish the spool: it was deleted on both
    sides, exit 0, with nothing committed."""
    seen = {}

    def importer(contract, spool):
        seen["spool"] = sorted(p.name for p in spool.glob("*.msg"))
        return {"committed": [], "duplicate": [], "unreloaded": [], "refused": []}

    remote = Remote(world.tmp / "remote", importer)
    state = state_dir_of(world.paths, "pb-uat")
    before = sorted(p.relative_to(world.hdb) for p in world.hdb.rglob("*"))
    report, code = _ship(world, remote)
    assert seen["spool"], "the extractor spooled its windows"
    assert report["covered"] == [] and code == 1
    assert report["unreported"] and report["kept"] is True
    (left,) = (state / "ship").glob("*")
    assert ship_state.read(left)["stage"] == "copied", "so the next run imports it again"
    assert remote.local(report["remote_spool"]).is_dir() and any((left / "spool").glob("*.msg"))
    assert not (state / "etl_coverage").exists(), "nothing was committed, so nothing is covered"
    after = sorted(p.relative_to(world.hdb) for p in world.hdb.rglob("*"))
    assert after == before, "the ship path wrote no HDB itself"


def _batch_ids(spool: Path) -> list[str]:
    """The batches `spool` holds, as q reads them."""
    return _q(
        spool.parent / "state",
        f'-1 "OUT ",/:string .qetl.io.remote.spool.batches "{spool}";',
    )


def test_a_rerun_ships_the_spool_a_dropped_link_left_and_extracts_nothing_twice(
    world,  # noqa: F811
    approved,  # noqa: F811
    receivers,  # noqa: F811
):
    def importer(contract, spool):
        return backfill_receiver.import_spool(
            world.paths, "pb-uat", contract, spool, ipc=world.stack
        )

    remote = Remote(world.tmp / "remote", importer, rsync_fails=1)
    state = state_dir_of(world.paths, "pb-uat")
    with pytest.raises(UqsError, match="run the command again to resume"):
        _ship(world, remote)
    (left,) = (state / "ship").glob("*")
    assert ship_state.read(left)["stage"] == "spooled"
    assert not (state / "etl_coverage").exists()
    report, code = _ship(world, remote)
    assert code == 0 and len(report["resumed"]) == 1
    assert report["resumed"][0]["import"]["committed"], "the left spool was imported"
    assert report["shipped"] is False, "its windows were covered, so none is extracted again"
    assert read_rows(world.hdb, "2015.01.07") > 0
    assert not list((state / "ship").glob("*")), "nothing is left over"
    assert [c for c in remote.calls if c[0] == "rsync"][0][-1] == remote.copied[0], (
        "the same remote path, so rsync --partial resumes"
    )


def test_a_spool_holding_a_refused_batch_is_kept_and_named(world, approved, receivers):  # noqa: F811
    def importer(_contract, spool):
        refused = [{"batch_id": i, "error": "no"} for i in _batch_ids(spool)]
        return {"committed": [], "duplicate": [], "unreloaded": [], "refused": refused}

    remote = Remote(world.tmp / "remote", importer)
    report, code = _ship(world, remote)
    assert code == 1 and report["kept"] is True
    assert (Path(report["spool"])).is_dir()
    assert remote.local(report["remote_spool"]).is_dir()
    # a kept spool is covered as far as it goes: a re-run does not import it again
    again, _ = _ship(world, remote)
    assert again["resumed"] == []


def test_the_import_prefers_the_projects_uqs_and_names_both_when_neither_is_found():
    seen = []

    def missing(argv, **_kw):
        seen.append(argv[-1])
        return subprocess.CompletedProcess(argv, 127, "", "uqs: not found")

    to = ship_writer.parse(WRITER)
    with pytest.raises(UqsError, match=r"/opt/uqf/\.venv/bin/uqs and `uqs`"):
        backfill_ship.run_import(to, "abc123", "pb-uat", "/opt/uqf/state/ship/x", missing)
    assert "[ -x .venv/bin/uqs ]" in seen[0] and '"$U" job receiver import' in seen[0]


def test_cover_files_a_chunked_batch_once_from_chunks_that_each_carry_the_window(
    tmp_path, monkeypatch
):
    monkeypatch.setenv(config.ATTACH_DIR_ENV, str(tmp_path / "attachments"))
    spool, state = tmp_path / "spool", tmp_path / "state"
    spool.mkdir()
    state.mkdir()
    script = tmp_path / "write.q"
    script.write_text(
        "\\l src/init.q\n.qetl.load.only:`symbol$()\n\\l src/etl/init.q\n"
        "o:`on_conflict`row_key`time_column`range_from`range_to`partition_column`partition"
        "`source_version!"
        "(`append;`sym`time;`time;2026.01.02D00:00;2026.01.03D00:00;`;`;`v1);\n"
        "n:.qetl.io.remote.chunk_rows+5;\n"
        "b:([] time:2026.01.02D09:00:00+til n; sym:n#`EURUSD; notional:n#1e6);\n"
        f'k:.qetl.io.remote.spool.call["{spool}"];\n'
        ".qetl.io.write_keyed[.qetl.io.remote.manager[k;`uat;`deals];`deals;b;o];\n"
        f'm:{{-9!get hsym `$"{spool}/",string x}} each .qetl.io.remote.spool.files "{spool}";\n'
        "w:{all `range_from`range_to in key (x 1)`opts} each m;\n"
        '-1 "CHUNKS ",.j.j `n`window!(count m;all w);\n'
        '-1 "ID ",string ((m 0) 1)`batch_id;\nexit 0;\n'
    )
    done = subprocess.run(
        [str(q_interpreter(os.environ)), str(script)], cwd=UQF_ROOT, stdin=subprocess.DEVNULL,
        capture_output=True, text=True, timeout=120, check=False,
    )  # fmt: skip
    lines = done.stdout.splitlines()
    chunks = json.loads(next(ln for ln in lines if ln.startswith("CHUNKS "))[7:])
    batch_id = next(ln for ln in lines if ln.startswith("ID "))[3:]
    assert chunks == {"n": 2, "window": True}, done.stdout + done.stderr
    paths = paths_for_root(UQF_ROOT)
    for _ in range(2):  # the second run finds the window covered and files nothing more
        backfill_ship.cover(
            paths, state, spool, {"committed": [batch_id]}, attachment="a1", worker="w"
        )
    ledger = tmp_path / "ledger.q"
    ledger.write_text(
        f't:get hsym `$"{state}/etl_coverage";\n'
        '-1 "LEDGER ",.j.j `n`rows!(count t;first t`rows_published);exit 0;\n'
    )
    out = subprocess.run(
        [str(q_interpreter(os.environ)), str(ledger)], stdin=subprocess.DEVNULL,
        capture_output=True, text=True, timeout=60, check=False,
    )  # fmt: skip
    got = json.loads(next(ln for ln in out.stdout.splitlines() if ln.startswith("LEDGER "))[7:])
    assert got == {"n": 1, "rows": 50005}, out.stdout


def test_the_extractor_gets_the_destinations_fits_with_its_coverage(tmp_path):
    """A rebuild runs the fitted models the snapshot store holds; without them it made none."""
    dest = tmp_path / "dest"
    dest.mkdir()
    names = ("etl_coverage", "etl_config_snapshots", "etl_config_snapshots.tail")
    for name in names:
        (dest / name).write_text(name)
    (dest / "etl_runs").write_text("not the extractor's")
    where = Destination("pb-uat", 6000, "localhost", tmp_path, "vol_measure", "0" * 12, dest)
    mine = ship_state.scratch(where, tmp_path / "ship" / "r1" / "spool")
    assert {p.name: p.read_text() for p in mine.iterdir()} == {n: n for n in names}


def test_the_rsync_remote_path_is_quoted_for_the_remote_shell(tmp_path):
    """U1: the root may hold `;` or `$()`; rsync hands the path to the remote shell."""
    calls = []

    def runner(argv, **_):
        calls.append(argv)
        return subprocess.CompletedProcess(argv, 0, "", "")

    backfill_ship.copy(ship_writer.Ship("h", "/r"), tmp_path, "/r;touch x/state/ship", runner)
    assert calls[1][-1] == "h:'/r;touch x/state/ship'/"


def _kept_run(state, name, **fields):
    run = state / "ship" / name
    (run / "spool").mkdir(parents=True)
    (run / "spool" / "w1.msg").write_bytes(b"x")
    if fields:
        ship_state.write(run, **fields)
    return run


def test_a_spool_from_an_interrupted_extract_is_pending(tmp_path):
    """AT2: stage.json is written before the extractor runs, so a kill leaves it findable."""
    run = _kept_run(tmp_path, "r1", worker="w", writer="h:/r", stage="extracting")
    assert ship_state.pending(tmp_path, "w", "h:/r") == [run]


def test_a_pending_spool_is_found_whatever_the_writer_trailing_slash(tmp_path):
    """AT3: ship_writer.parse strips a trailing `/`, so `h:/r/` and `h:/r` are one remote."""
    run = _kept_run(tmp_path, "r1", worker="w", writer="h:/r", stage="spooled")
    assert ship_state.pending(tmp_path, "w", "h:/r/") == [run]


def test_a_remote_line_that_is_not_json_is_the_no_report_refusal():
    """AT5: an error text starting with `{` is not the report."""

    def runner(argv, **_):
        return subprocess.CompletedProcess(argv, 1, "{error: contract 1a not approved}\n", "")

    with pytest.raises(UqsError, match="printed no report"):
        backfill_ship.run_import(ship_writer.Ship("u@h", "/r"), "c", "a", "/r/s", runner)


_WHOLE = {
    "committed": ["b0", "b1"],
    "duplicate": [],
    "unreloaded": [],
    "refused": [],
    "reload": "ok",
}


@pytest.mark.parametrize(
    ("said", "code", "why"),
    [
        ('{"motd": "welcome to prod", "host": "kdb1"}', 1, "printed no report"),
        ('{"ok": false, "error": "the attachment is not verified"}', 1, "printed no report"),
        ('{"dry_run": true, "batches": ["b0"], "held": []}', 0, "printed no report"),
        (json.dumps({**_WHOLE, "committed": "b0"}), 0, "printed no report"),
        (json.dumps(_WHOLE), 137, "did not end as it reported"),
        (json.dumps(_WHOLE), 255, "did not end as it reported"),
        (json.dumps({**_WHOLE, "refused": [{"batch_id": "b2", "error": "no"}]}), 0, "did not end"),
    ],
)
def test_only_the_imports_own_report_with_its_own_exit_is_one(said, code, why):
    """Any JSON object on stdout was the report and ssh's exit was dropped: an import that died
    behind a login banner in JSON read as nothing committed, nothing refused - exit 0."""

    def runner(argv, **_):
        return subprocess.CompletedProcess(argv, code, f"{said}\n", "")

    with pytest.raises(UqsError, match=why):
        backfill_ship.run_import(ship_writer.Ship("u@h", "/r"), "c", "a", "/r/s", runner)


def test_a_report_is_found_behind_a_banner():
    def runner(argv, **_):
        said = json.dumps(_WHOLE) + '\n{"motd": "bye"}\n'
        return subprocess.CompletedProcess(argv, 0, said, "")

    got = backfill_ship.run_import(ship_writer.Ship("u@h", "/r"), "c", "a", "/r/s", runner)
    assert got == _WHOLE


def test_a_report_of_another_spool_files_and_deletes_nothing(world, approved, receivers):  # noqa: F811
    def importer(_contract, spool):
        ids = [*_batch_ids(spool), "zz9"]
        return {"committed": ids, "duplicate": [], "unreloaded": [], "refused": []}

    remote = Remote(world.tmp / "remote", importer)
    state = state_dir_of(world.paths, "pb-uat")
    with pytest.raises(UqsError, match="reported batch.*zz9, which .* does not hold"):
        _ship(world, remote)
    assert not (state / "etl_coverage").exists()
    (left,) = (state / "ship").glob("*")
    assert ship_state.read(left)["stage"] == "copied", "the next run imports it again"
    assert not any(c[-1].startswith("rm -rf") for c in remote.calls)


def test_a_refused_resumed_batch_is_signalled_before_an_unreloaded_one(
    world,  # noqa: F811
    monkeypatch,
):
    """AT7: with nothing new to ship, the first non-zero resumed code is the exit."""
    state = state_dir_of(world.paths, "pb-uat")
    for name in ("r1", "r2"):
        _kept_run(state, name, worker=WORKER, writer=WRITER, stage="spooled", remote_spool="/x")
    codes = iter([1, 3])
    monkeypatch.setattr(backfill_ship, "deliver", lambda *a, **k: ({}, next(codes)))
    monkeypatch.setattr(
        backfill_ship.receiver_contract, "export", lambda *a: type("C", (), {"identity": "c"})
    )
    monkeypatch.setattr(backfill_ship.backfill_owner, "refuse_while_active", lambda *a, **k: None)
    monkeypatch.setattr(backfill_ship.backfill_remote, "launch_remote", lambda *a, **k: (None, {}))
    monkeypatch.setattr(backfill_ship.backfill_run, "follow", lambda launched: (0, {}))
    _report, code = _ship(world, None)
    assert code == 1


def test_cover_claims_the_destination_calendar_s_partitions_not_utc_dates(tmp_path, monkeypatch):
    """The real load path (#3548): the import's report names the stack's roll calendar, and the
    cover script adopts it: a 23:00 row of a stack rolling at 22:00 UTC claims the next day."""
    monkeypatch.setenv(config.ATTACH_DIR_ENV, str(tmp_path / "attachments"))
    spool, state = tmp_path / "spool", tmp_path / "state"
    spool.mkdir()
    state.mkdir()
    script = tmp_path / "write.q"
    script.write_text(
        "\\l src/init.q\n.qetl.load.only:`symbol$()\n\\l src/etl/init.q\n"
        "o:`on_conflict`row_key`time_column`range_from`range_to`partition_column`partition"
        "`source_version!"
        "(`append;`sym`time;`time;2026.01.02D00:00;2026.01.04D00:00;`;`;`v1);\n"
        "b:([] time:enlist 2026.01.02D23:00:00; sym:enlist `EURUSD; notional:enlist 1e6);\n"
        f'k:.qetl.io.remote.spool.call["{spool}"];\n'
        ".qetl.io.write_keyed[.qetl.io.remote.manager[k;`uat;`deals];`deals;b;o];\n"
        f'm:{{-9!get hsym `$"{spool}/",string x}} each .qetl.io.remote.spool.files "{spool}";\n'
        '-1 "ID ",string ((m 0) 1)`batch_id;\nexit 0;\n'
    )
    done = subprocess.run(
        [str(q_interpreter(os.environ)), str(script)], cwd=UQF_ROOT, stdin=subprocess.DEVNULL,
        capture_output=True, text=True, timeout=120, check=False,
    )  # fmt: skip
    batch_id = next(ln for ln in done.stdout.splitlines() if ln.startswith("ID "))[3:]
    roll22 = "off=-7200000000000,adj=0"
    backfill_ship.cover(
        paths_for_root(UQF_ROOT), state, spool, {"committed": [batch_id], "calendar": roll22},
        attachment="a1", worker="w",
    )  # fmt: skip
    ledger = tmp_path / "ledger.q"
    ledger.write_text(
        f't:get hsym `$"{state}/etl_coverage";\n-1 "LEDGER ",-3!last flip t;exit 0;\n'
    )
    out = subprocess.run(
        [str(q_interpreter(os.environ)), str(ledger)], stdin=subprocess.DEVNULL,
        capture_output=True, text=True, timeout=60, check=False,
    )  # fmt: skip
    assert out.stdout.strip().endswith(",2026.01.03"), out.stdout


def test_a_dry_run_delivers_nothing_a_failed_run_left_and_names_it(world, approved, receivers):  # noqa: F811
    def importer(contract, spool):
        return backfill_receiver.import_spool(
            world.paths, "pb-uat", contract, spool, ipc=world.stack
        )

    remote = Remote(world.tmp / "remote", importer, rsync_fails=1)
    state = state_dir_of(world.paths, "pb-uat")
    with pytest.raises(UqsError, match="run the command again to resume"):
        _ship(world, remote)
    (left,) = (state / "ship").glob("*")
    remote.calls.clear()
    report, _ = backfill_ship.ship(
        world.paths, "pb-uat", WORKER, "v1", FROM, TO, writer=WRITER, mode="dry-run",
        on_conflict="replace", runner=remote, guard=lambda: None,
    )  # fmt: skip
    assert report["resumed"] == [] and report["pending"] == [left.name]
    assert not remote.calls, "no ssh or rsync: a dry run changes nothing"
    assert ship_state.read(left)["stage"] == "spooled"
    assert not (state / "etl_coverage").exists()


def test_a_rerun_asks_readers_that_did_not_reload_again_and_exits_3_until_they_do(
    world,  # noqa: F811
    approved,  # noqa: F811
    receivers,  # noqa: F811
):
    """The spool is gone and every window covered, so the re-run fetched nothing, sent nothing
    and exited 0 "queryable" over coverage no reader had been released to."""

    def importer(contract, spool):
        return backfill_receiver.import_spool(
            world.paths, "pb-uat", contract, spool, ipc=world.stack
        )

    def owed() -> bool:
        dest = backfill_remote.resolve(world.paths, "pb-uat", WORKER, on_this_machine=False)
        return backfill_plan.evaluate(world.paths, dest, WORKER, "v1", FROM, TO, None)[
            "reload_owed"
        ]

    remote = Remote(world.tmp / "remote", importer)
    ship_dir = state_dir_of(world.paths, "pb-uat") / "ship"
    world.reader.flag.touch()  # it refuses to reload
    first, code = _ship(world, remote)
    assert code == 3 and first["import"]["unreloaded"] and first["extract"]["queryable"] is False
    assert not list(ship_dir.glob("*")), "the covered spool is gone"
    rows = read_rows(world.hdb, "2015.01.07")

    still, code = _ship(world, remote)
    assert code == 3 and still["asked_readers"] and not still["shipped"]
    assert still["extract"]["outcome"] == "written_not_queryable" and owed()

    world.reader.flag.unlink()
    now, code = _ship(world, remote)
    assert code == 0 and now["asked_readers"] and now["import"]["reload"] == "reloaded"
    assert now["extract"]["outcome"] == "queryable" and not owed()
    assert read_rows(world.hdb, "2015.01.07") == rows, "nothing was written again"
    assert not list(ship_dir.glob("*"))

    remote.calls.clear()
    settled, code = _ship(world, remote)
    assert code == 0 and settled["asked_readers"] is False and not remote.calls


def test_an_imported_spool_of_any_length_is_covered_without_its_ids_on_the_command_line(
    tmp_path, monkeypatch
):
    """Linux refuses an argument over 128 KiB, some 3,900 ids: the spool of a long backfill
    stayed at "imported", and every re-run stopped at it."""
    monkeypatch.setenv(config.ATTACH_DIR_ENV, str(tmp_path / "attachments"))
    ids = [f"{i:032x}" for i in range(4000)]
    report = {"committed": ids, "duplicate": [], "unreloaded": ids, "refused": []}
    run = _kept_run(
        tmp_path / "a1-dest", "r1", worker="w", writer=WRITER, stage="imported",
        remote_spool="/opt/uqf/state/ship/a1/r1", report=report,
    )  # fmt: skip
    seen = {}

    def start(argv, *, claim, **_kw):
        seen["argv"], seen["ids"] = argv, (run / "committed.ids").read_text().split()
        _kw["out"].write(b'COVERED {"filed":[],"already":[],"held":0}\n')
        done = subprocess.Popen(["true"])
        claim(done.pid)
        seen["owner"] = [r["worker"] for r in backfill_owner.active("a1")]
        return done

    monkeypatch.setattr(backfill_child, "start", start)
    ssh = []

    def runner(argv, **_):
        ssh.append(argv[-1])
        return subprocess.CompletedProcess(argv, 0, "", "")

    _out, code = backfill_ship.deliver(
        paths_for_root(UQF_ROOT), ship_writer.parse(WRITER), "a1", run, "c", 0, runner
    )
    assert max(map(len, seen["argv"])) < 4096 and seen["ids"] == ids
    assert "-unreloaded" in seen["argv"] and code == 3
    assert [c.split()[0] for c in ssh] == ["rm"], "it was not imported again"
    assert not run.exists() and not backfill_owner.active("a1")


def _q(state: Path, body: str) -> list[str]:
    script = state.parent / "body.q"
    script.write_text(
        "\\l src/init.q\n.qetl.load.only:`symbol$()\n\\l src/etl/init.q\n" + body + "\nexit 0;\n"
    )
    done = subprocess.run(
        [str(q_interpreter(os.environ)), str(script)], cwd=UQF_ROOT, stdin=subprocess.DEVNULL,
        env={**os.environ, "UQF_STATUS_DIR": str(state)}, capture_output=True, text=True,
        timeout=120, check=False,
    )  # fmt: skip
    return [ln[4:] for ln in done.stdout.splitlines() if ln.startswith("OUT ")]


def test_a_report_covered_late_releases_no_claim_filed_since_its_import(tmp_path, monkeypatch):
    """v1's import reloaded its readers, but its coverage was filed only later: by then v2 was
    filed, whose readers failed, and v1's report released it."""
    monkeypatch.setenv(config.ATTACH_DIR_ENV, str(tmp_path / "attachments"))
    state = tmp_path / "a1-dest"
    state.mkdir()

    def spool(name: str, version: str, hour: int) -> tuple[Path, str]:
        where = tmp_path / name / "spool"
        where.mkdir(parents=True)
        (found,) = _q(
            state,
            "o:`on_conflict`row_key`time_column`range_from`range_to`partition_column`partition"
            f"`source_version!(`append;`sym`time;`time;2026.01.02D0{hour}:00;"
            f"2026.01.02D0{hour + 1}:00;`;`;`{version});\n"
            f"b:([] time:enlist 2026.01.02D0{hour}:30; sym:enlist `X; notional:enlist 1f);\n"
            f'k:.qetl.io.remote.manager[.qetl.io.remote.spool.call["{where}"];`uat;`deals];\n'
            ".qetl.io.write_keyed[k;`deals;b;o];\n"
            f'-1 "OUT ",string first .qetl.io.remote.spool.batches "{where}";',
        )
        return where, found

    def cover(where, batch, asked, **report):
        return backfill_ship.cover(
            paths_for_root(UQF_ROOT), state, where, {"committed": [batch], **report},
            attachment="a1", worker="w", asked=asked,
        )  # fmt: skip

    def owed() -> str:
        (line,) = _q(
            state,
            ".qetl.coverage.attach[];\n"
            '-1 "OUT ",raze string .qetl.coverage.outstanding[`deals;`] each `v1`v2;',
        )
        return line

    one, two, three = spool("r1", "v1", 1), spool("r2", "v2", 1), spool("r3", "v2", 2)
    early = datetime.now(UTC)
    assert cover(*two, early, unreloaded=[two[1]])[1] is False and owed() == "01"
    assert cover(*one, early)[1] is True, "v2 is reported still held"
    assert owed() == "01", "v1's report releases its own claim, not the later one"
    assert cover(*three, early)[1] is True and owed() == "01", "nor in the key it files into"
    # an import begun after every claim asks its readers for all of them
    asked = datetime.now(UTC)
    ids = backfill_ship.cover(
        paths_for_root(UQF_ROOT), state, one[0], {"committed": [], "reload": "reloaded"},
        attachment="a1", worker="w", owed="deals", asked=asked,
    )  # fmt: skip
    assert (ids.held, ids.unnamed) == (False, [one[1]]) and owed() == "00"


def test_a_ship_killed_before_its_first_message_leaves_no_run_behind(tmp_path):
    done = subprocess.Popen(["true"])
    done.wait()
    me = ship_state.this_uqs()

    def run(name: str, uqs: dict) -> Path:
        where = tmp_path / "ship" / name
        (where / "spool").mkdir(parents=True)
        ship_state.write(where, worker="w", writer="h:/r", stage="extracting", uqs=uqs)
        return where

    dead = run("dead", {**me, "pid": done.pid})
    reused = run("reused", {**me, "proc_start": "another-boot/1"})
    starting = run("starting", me)
    # a state directory shared with another machine: its pid is no process here
    elsewhere = run("elsewhere", {**me, "pid": done.pid, "host": "another-host"})
    kept = _kept_run(tmp_path, "kept", worker="w", writer="h:/r", uqs={**me, "pid": done.pid})
    ship_state.drop_abandoned(tmp_path)
    assert not dead.exists() and not reused.exists(), "they hold nothing to ship"
    assert starting.is_dir() and kept.is_dir(), "a live run's, and one with messages, stay"
    assert elsewhere.is_dir(), "nor is one of another machine shown dead from here"


def test_a_spool_a_running_uqs_is_shipping_is_not_taken_over(world, approved, receivers):  # noqa: F811
    """A second ship delivered and deleted it under the first, which then failed at its rsync."""
    state = state_dir_of(world.paths, "pb-uat")
    parent = {"pid": os.getppid(), "proc_start": process_mark(os.getppid())}
    me = {**ship_state.this_uqs(), **parent}
    run = _kept_run(state, "first", worker=WORKER, writer=WRITER, stage="spooled", uqs=me)

    def never(argv, **_kw):
        raise AssertionError(f"reached the remote: {argv}")

    with pytest.raises(UqsError, match=rf"another uqs \(pid {os.getppid()}, .*is shipping"):
        _ship(world, never)
    assert ship_state.read(run)["uqs"] == me and any((run / "spool").glob("*.msg"))
    # once it is gone, the spool is this one's to resume, and no third uqs's
    ship_state.write(run, uqs={**me, "proc_start": "another-boot/1"})
    ship_state.take(run)
    assert ship_state.read(run)["uqs"]["pid"] == os.getpid()


def test_a_spool_another_uqs_has_just_finished_is_skipped_not_made_again(tmp_path):
    """The run it made again had no spool and no destination, and the ship died on it."""
    gone = tmp_path / "ship" / "r1"
    assert ship_state.take(gone) is False and not gone.exists()


def test_a_stage_of_an_older_uqs_is_unknown_not_a_crash(tmp_path):
    me = ship_state.this_uqs()
    del me["pid_space"], me["proc_start"]
    fields = {"worker": "w", "writer": "h:/r"}
    live = _kept_run(tmp_path, "live", **fields, uqs={**me, "pid": os.getppid()})
    with pytest.raises(UqsError, match="is shipping"):
        ship_state.take(live)
    bare = _kept_run(tmp_path, "bare", **fields, uqs={"pid": os.getppid()})
    empty = tmp_path / "ship" / "empty"
    (empty / "spool").mkdir(parents=True)
    ship_state.write(empty, **fields, uqs={"pid": 1})
    ship_state.drop_abandoned(tmp_path)
    assert empty.is_dir() and ship_state.take(bare)


@pytest.mark.parametrize("where", ["import", "resumed"])
def test_an_unsorted_day_is_said_wherever_its_import_ran(monkeypatch, where):
    """The usual recovery finds the spool of the run that was cut short: its report is under
    `resumed`, and the day it named was not said."""
    one = {"committed": ["a"], "left_unsorted": ["2026.01.02 deals"]}
    report = {"shipped": where == "import", "resumed": [], "import": {}}
    report |= {"import": one} if where == "import" else {"resumed": [{"import": one}]}
    said = []
    monkeypatch.setattr(backfill_ship, "ship", lambda *a, **k: (report, 0))
    monkeypatch.setattr(backfill_attached, "_report", lambda _r, _json, text: said.append(text))
    with pytest.raises(typer.Exit):
        backfill_shipped.shipped("a1", "w", "v1", FROM, TO, as_json=False, writer=WRITER)
    assert "Not sorted: 2026.01.02 deals" in said[0]
    assert "the next uqf backfill that writes a day sorts it" in said[0]
    assert "something else" not in said[0], "who changed it is not known"
