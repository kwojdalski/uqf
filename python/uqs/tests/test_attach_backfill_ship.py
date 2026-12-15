"""A backfill shipped to the stack's machine (#3548): spool, rsync, import, coverage.

`--writer [USER@]HOST:/ABS/PATH`. ssh and rsync are faked - the "remote" is a directory here, and
the import it runs is `uqs job receiver import`'s own function, on the same world - everything else
is real: the extractor's q, the spool, the receiver's admission and journal, the HDB, coverage.
"""

from __future__ import annotations

import json
import shlex
import shutil
import subprocess
from pathlib import Path

import pytest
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

from uqs.attach import backfill_receiver, backfill_remote, backfill_ship, ship_writer
from uqs.attach.backfill import state_dir_of
from uqs.cli.job import backfill_receive, backfill_ssh
from uqs.deploy import targets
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

    def __init__(self, base: Path, importer) -> None:
        self.base, self.importer, self.calls = base, importer, []

    def local(self, path: str) -> Path:
        return self.base / path.lstrip("/")

    def __call__(self, argv, **_kw):
        self.calls.append(argv)
        ok = subprocess.CompletedProcess(argv, 0, "", "")
        if argv[0] == "rsync":
            self.local(argv[-1].split(":", 1)[1]).parent.mkdir(parents=True, exist_ok=True)
            shutil.copytree(argv[-2], self.local(argv[-1].split(":", 1)[1]), dirs_exist_ok=True)
            return ok
        command = argv[-1]
        if command.startswith("mkdir"):
            self.local(shlex.split(command)[-1]).mkdir(parents=True, exist_ok=True)
            return ok
        words = shlex.split(command)
        spool = self.local(words[words.index("--spool") + 1])
        report = self.importer(words[words.index("--contract") + 1], spool)
        return subprocess.CompletedProcess(argv, 0, json.dumps(report) + "\n", "")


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
    assert [c[0] for c in remote.calls] == ["ssh", "rsync", "ssh"]
    assert all("BatchMode=yes" in " ".join(c) for c in remote.calls)
    # a second run plans from coverage: nothing is left to fetch, so nothing is shipped
    again, code = _ship(world, remote)
    assert again["shipped"] is False and code == 0


def test_coverage_moves_only_for_the_batches_the_import_reports(world, approved, receivers):  # noqa: F811
    seen = {}

    def importer(contract, spool):
        seen["spool"] = sorted(p.name for p in spool.glob("*.msg"))
        return {"committed": [], "duplicate": [], "unreloaded": [], "refused": []}

    remote = Remote(world.tmp / "remote", importer)
    state = state_dir_of(world.paths, "pb-uat")
    before = sorted(p.relative_to(world.hdb) for p in world.hdb.rglob("*"))
    report, code = _ship(world, remote)
    assert seen["spool"], "the extractor spooled its windows"
    assert report["covered"] == [] and code == 0
    assert not (state / "etl_coverage").exists(), "nothing was committed, so nothing is covered"
    after = sorted(p.relative_to(world.hdb) for p in world.hdb.rglob("*"))
    assert after == before, "the ship path wrote no HDB itself"
