"""The guardrails of a write into an attachment's HDB, and their waivers (#3065).

`uqs data check --apply --attachment` and `uqs data alter --attachment` check the attachment
and its writers before writing (attach/hdb_where.py). Two of those checks may be waived with
the mechanism `uqs job backfill` uses - `--override ID --reason TEXT`, and data check's
`--skip-eod-fence` - warned about and recorded in the destination's override log; the rest
never are (attach/hdb_write_policy.py). No q and no stack: a scripted HdbStack answers, and
Handle.run stands in for scripts/hdb/alter.q.
"""

from __future__ import annotations

import json
import os

import pytest
from attach_backfill_support import HdbStack, save_attachment
from typer.testing import CliRunner

import uqs.cli.entry  # noqa: F401 - registers every command on the app
from uqs.attach import backfill_audit, backfill_owner, hdb_where, service
from uqs.attach import hdb_write_policy as policy
from uqs.attach.backfill import state_dir_of
from uqs.attach.facts import Host
from uqs.attach.hdb_write_policy import HdbWriteRefused
from uqs.cli.common import safety, shared
from uqs.cli.common.shared import app
from uqs.cli.data import hdb_scope, hdb_waivers
from uqs.paths import UqsError

REASON = "the wdb's end of day finished early; checked on the host"
#: 30 minutes before the fake wdb's midnight roll: within the one-hour fence
NEAR_EOD = {"now": "2026.10.16D23:30:00.000000000"}


@pytest.fixture
def stack(monkeypatch, tmp_path):
    """Attachment `pb` on a scripted stack whose wdb writes `tmp_path/hdb`."""
    monkeypatch.setenv("UQS_ATTACH_DIR", str(tmp_path / "attachments"))
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path / "status"))
    hdb = tmp_path / "hdb"
    hdb.mkdir()
    fake = HdbStack(hdb)
    monkeypatch.setattr(hdb_where, "HOST", Host(local_names=("localhost",)))
    return fake, hdb


class Said:
    """What a command logged, by level."""

    def __init__(self) -> None:
        self.error: list[str] = []
        self.warning: list[str] = []

    def logger(self, level: str):
        said = self

        class Log:
            def __getattr__(self, name):
                def log(message, *args, **_k):
                    if name == level or (level == "*" and name in ("error", "warning")):
                        getattr(said, name).append(str(message).format(*args))

                return log

        return Log()


@pytest.fixture
def cli(stack, monkeypatch):
    """`uqs data ...` against `pb`: its q replaced by a plan with one step, and an apply."""
    fake, hdb = stack
    monkeypatch.setattr(service, "ipc_for", lambda att: fake)
    ran: list[bool] = []

    def run(self, req, *, apply):
        ran.append(apply)
        if apply:
            return {"status": "applied", "partitions_touched": ["2026.10.15"]}
        return {"status": "planned", "operation": req.operation, "table": req.table,
                "steps": [{"partition": "2026.10.15", "actions": ["fill"]}]}  # fmt: skip

    monkeypatch.setattr(hdb_scope.Handle, "run", run)
    monkeypatch.setattr(hdb_scope, "readers", lambda handle: [])
    said = Said()
    monkeypatch.setattr(shared, "log", said.logger("error"))
    monkeypatch.setattr(hdb_waivers, "log", said.logger("warning"))

    def invoke(*argv: str):
        return CliRunner().invoke(app, list(argv), env={"COLUMNS": "300"})

    return type("Cli", (), {"ran": ran, "said": said, "invoke": staticmethod(invoke),
                            "fake": fake, "hdb": hdb})  # fmt: skip


CHECK = ("data", "check", "--attachment", "pb", "--table", "duckdb_deals")


def _doc(result) -> dict:
    return json.loads(result.stdout)


def _log() -> list[dict]:
    return backfill_audit.read(backfill_audit.path_for(state_dir_of(shared._paths(), "pb")))


# ------------------------------------------------------------------ the registry


def test_the_waivable_guardrails_are_eod_fence_and_unverified_attachment():
    waivable = {
        (g.id, c) for g in safety.registry() for c in g.commands
        if g.overridable and c in policy.COMMANDS
    }  # fmt: skip
    assert waivable == {
        ("eod-fence", "data check"),
        ("unverified-attachment", "data check"),
        ("unverified-attachment", "data alter"),
    }


def test_every_absolute_guardrail_says_why_in_the_registry():
    absolute = {code for code, p in policy.POLICY.items() if not p.overridable}
    assert absolute == {
        "attachment-detached", "hdb-unpinned", "hdb-pin-contradicted", "backfill-running",
        "stack-unanswered", "writer-unreachable", "clock-unknown", "reload-in-progress",
    }  # fmt: skip
    for code in absolute:
        assert policy.POLICY[code].risk.strip(), code


def test_override_list_shows_them_for_data_check_and_alter():
    result = CliRunner().invoke(app, ["override", "list", "--json"])
    assert result.exit_code == 0, result.output
    rows = {r["override"]: r for r in json.loads(result.stdout)["overrides"]}
    assert rows["eod-fence"]["commands"] == ["job backfill", "data check"]
    assert rows["unverified-attachment"]["commands"] == ["data check", "data alter"]
    assert "never detached" in rows["unverified-attachment"]["effect"]
    assert not {"hdb-unpinned", "backfill-running", "clock-unknown"} & set(rows)


@pytest.mark.parametrize(
    ("command", "name"),
    [
        ("data check", "hdb-unpinned"),
        ("data check", "hdb-pin-contradicted"),
        ("data check", "backfill-running"),
        ("data check", "reload-in-progress"),
        ("data check", "clock-unknown"),
        ("data check", "attachment-detached"),
        ("data alter", "writer-unreachable"),
    ],
)
def test_an_absolute_guardrail_is_refused_by_name_with_its_reason(command, name):
    with pytest.raises(UqsError, match=f"{name} is never overridden: "):
        safety.given(command, [name], REASON)


def test_alter_never_waives_the_end_of_day_fence():
    with pytest.raises(UqsError, match=r"`uqs data alter` has no override 'eod-fence'"):
        safety.given("data alter", ["eod-fence"], REASON)


def test_a_waiver_needs_a_reason_named_by_its_spelling():
    with pytest.raises(UqsError, match="--override eod-fence needs --reason"):
        safety.given("data check", ["eod-fence"], None)


# ------------------------------------------------------------------ the end-of-day fence


def test_near_end_of_day_the_write_is_refused_naming_the_waiver(cli):
    save_attachment("pb", cli.hdb)
    cli.fake.state_over["wdb1"] = NEAR_EOD
    result = cli.invoke(*CHECK, "--apply", "--yes")
    assert result.exit_code == 1
    said = " ".join(cli.said.error)
    assert "30 minutes away" in said
    assert "[eod-fence: waived by --override eod-fence (or --skip-eod-fence) --reason TEXT" in said
    assert cli.ran == [False], "the plan ran; nothing was written"


@pytest.mark.parametrize("spelling", [["--skip-eod-fence"], ["--override", "eod-fence"]])
def test_the_fence_waived_writes_warns_and_records(cli, spelling):
    save_attachment("pb", cli.hdb)
    cli.fake.state_over["wdb1"] = NEAR_EOD
    result = cli.invoke(*CHECK, "--apply", "--yes", "--json", *spelling, "--reason", REASON)
    assert result.exit_code == 0, (result.output, cli.said.error)
    assert cli.ran == [False, True]
    doc = _doc(result)
    [o] = doc["overrides"]
    assert (o["override"], o["reason"], o["requested"], o["needed"]) == (
        "eod-fence",
        REASON,
        True,
        True,
    )
    assert o["effect"] == policy.EFFECTS["eod-fence"]
    assert {f["level"] for f in o["accepted"]} == {"accepted"}
    assert all(f["code"] == "eod-fence" and f["reason"] == REASON for f in o["accepted"])
    assert any("ACCEPTED RISK (eod-fence, waived)" in w for w in cli.said.warning)
    assert any("--override eod-fence: accepted" in w for w in cli.said.warning)
    entries = _log()
    assert doc["overrides_log"] and entries
    override, outcome = entries
    assert override["event"] == "override" and override["override"] == "eod-fence"
    assert override["reason"] == REASON and override["mode"] == "apply"
    assert override["command"] == (
        "uqs data check --attachment pb --table duckdb_deals --apply --override eod-fence"
    )
    assert override["observed"][0]["component"] == "wdb1"
    assert outcome == {**outcome, "event": "outcome", "run": override["run"], "outcome": "applied"}


def test_a_waived_write_that_raises_still_records_its_outcome(cli, monkeypatch):
    """CLIA3-7: a run that raised (a timeout, an ssh drop) left the override entry with no
    outcome, though a write that timed out may have changed partitions."""
    save_attachment("pb", cli.hdb)
    cli.fake.state_over["wdb1"] = NEAR_EOD

    def run(self, req, *, apply):
        if apply:
            raise UqsError("hdb/alter.q did not finish within 3600s")
        return {"status": "planned", "operation": req.operation, "table": req.table,
                "steps": [{"partition": "2026.10.15", "actions": ["fill"]}]}  # fmt: skip

    monkeypatch.setattr(hdb_scope.Handle, "run", run)
    result = cli.invoke(*CHECK, "--apply", "--yes", "--skip-eod-fence", "--reason", REASON)
    assert result.exit_code == 1
    override, outcome = _log()
    assert (outcome["event"], outcome["run"], outcome["outcome"]) == (
        "outcome", override["run"], "unknown")  # fmt: skip
    assert "did not finish within 3600s" in outcome["error"]


def test_the_waiver_lifts_nothing_else(cli):
    """Near end of day AND an end-of-day reload open: the reload still refuses."""
    save_attachment("pb", cli.hdb)
    cli.fake.state_over["wdb1"] = {**NEAR_EOD, "reloadcomplete": False}
    result = cli.invoke(*CHECK, "--apply", "--yes", "--skip-eod-fence", "--reason", REASON)
    assert result.exit_code == 1
    said = " ".join(cli.said.error)
    assert "end-of-day reload in progress" in said
    assert "[reload-in-progress: never waived by `uqs data check`" in said
    assert cli.ran == [False] and _log() == []


def test_a_clock_that_is_not_reported_is_never_waived(stack):
    fake, hdb = stack
    save_attachment("pb", hdb)
    where = hdb_where.resolve("pb", fake, writes=True, command="data check")
    fake.state_over["wdb1"] = {"next_roll": ""}
    with pytest.raises(HdbWriteRefused, match="does not report its clock") as caught:
        hdb_where.refuse_running_writers(
            where, fake, waived={"eod-fence": REASON}, command="data check"
        )
    assert caught.value.json_details()["guardrail"] == "clock-unknown"
    assert caught.value.json_details()["overridable"] is False


def test_a_waiver_not_needed_is_reported_and_still_recorded(cli):
    save_attachment("pb", cli.hdb)
    result = cli.invoke(*CHECK, "--apply", "--yes", "--json", "--skip-eod-fence",
                        "--reason", REASON)  # fmt: skip
    assert result.exit_code == 0, (result.output, cli.said.error)
    [o] = _doc(result)["overrides"]
    assert o["needed"] is False and o["accepted"] == [] and o["effect"] == ""
    assert [e["needed"] for e in _log() if e["event"] == "override"] == [False]


def test_the_refusal_under_json_names_the_guardrail(cli, monkeypatch):
    save_attachment("pb", cli.hdb)
    cli.fake.state_over["wdb1"] = NEAR_EOD
    argv = (*CHECK, "--apply", "--yes", "--json")
    monkeypatch.setattr("sys.argv", ["uqs", *argv])  # json_requested reads it
    result = cli.invoke(*argv)
    assert result.exit_code == 1
    doc = _doc(result)
    assert doc["ok"] is False and doc["guardrail"] == "eod-fence" and doc["overridable"] is True
    assert "30 minutes away" in doc["error"]


# ------------------------------------------------------------------ the attachment


@pytest.mark.parametrize("state", ["applied", "rolled_back", None], ids=str)
def test_an_unverified_attachment_is_refused_then_waived(cli, state):
    save_attachment("pb", cli.hdb, state=state)
    refused = cli.invoke(*CHECK, "--apply", "--yes")
    assert refused.exit_code == 1 and cli.ran == []
    said = " ".join(cli.said.error)
    assert "not verified: a write to its HDB needs" in said
    assert "[unverified-attachment: waived by --override unverified-attachment --reason" in said
    result = cli.invoke(*CHECK, "--apply", "--yes", "--json",
                        "--override", "unverified-attachment", "--reason", REASON)  # fmt: skip
    assert result.exit_code == 0, (result.output, cli.said.error)
    [o] = _doc(result)["overrides"]
    assert o["needed"] and o["accepted"][0]["facts"] == {"state": state or "planned"}
    assert [e["override"] for e in _log() if e["event"] == "override"] == ["unverified-attachment"]


def test_alter_takes_the_unverified_waiver_for_its_plan_and_records_nothing(cli):
    save_attachment("pb", cli.hdb, state="applied")
    argv = ("data", "alter", "--attachment", "pb", "--reorder", "a,b", "--json")
    assert cli.invoke(*argv).exit_code == 1
    result = cli.invoke(*argv, "--override", "unverified-attachment", "--reason", REASON)
    assert result.exit_code == 0, (result.output, cli.said.error)
    assert cli.ran == [False], "the plan alone"
    assert _doc(result)["overrides"][0]["needed"] is True
    assert _log() == [], "a plan writes nothing, so nothing is recorded"


def test_a_detached_attachment_is_never_waived(cli):
    save_attachment("pb", cli.hdb, state="detached")
    result = cli.invoke(*CHECK, "--apply", "--yes",
                        "--override", "unverified-attachment", "--reason", REASON)  # fmt: skip
    assert result.exit_code == 1 and cli.ran == []
    said = " ".join(cli.said.error)
    assert "a detached attachment's stack is not ours to write" in said
    assert "[attachment-detached: never waived" in said


def test_an_unpinned_hdb_is_never_waived(cli):
    save_attachment("pb", cli.hdb, state="applied", pin=False)
    result = cli.invoke(*CHECK, "--apply", "--yes",
                        "--override", "unverified-attachment", "--reason", REASON)  # fmt: skip
    assert result.exit_code == 1 and cli.ran == []
    assert "[hdb-unpinned: never waived" in " ".join(cli.said.error)


def test_a_pin_a_live_wdb_contradicts_is_never_waived(cli, tmp_path):
    save_attachment("pb", tmp_path / "elsewhere", state="applied")
    result = cli.invoke(*CHECK, "--apply", "--yes",
                        "--override", "unverified-attachment", "--reason", REASON)  # fmt: skip
    assert result.exit_code == 1 and cli.ran == []
    assert "[hdb-pin-contradicted: never waived" in " ".join(cli.said.error)


def test_a_running_backfill_is_never_waived(cli):
    save_attachment("pb", cli.hdb)
    backfill_owner.claim("pb", "duckdb_deals_backfill", os.getpid(), "abc")
    result = cli.invoke(*CHECK, "--apply", "--yes", "--skip-eod-fence", "--reason", REASON)
    assert result.exit_code == 1 and cli.ran == [False]
    said = " ".join(cli.said.error)
    assert "attached backfill running" in said and "[backfill-running: never waived" in said


def test_a_stack_that_does_not_answer_is_never_waived(cli):
    save_attachment("pb", cli.hdb)
    cli.fake.down.update(p["port"] for p in cli.fake.procs.values())
    result = cli.invoke(*CHECK, "--apply", "--yes", "--skip-eod-fence", "--reason", REASON)
    assert result.exit_code == 1 and cli.ran in ([], [False])
    assert "never waived" in " ".join(cli.said.error)


# ------------------------------------------------------------------ where a waiver is refused


def test_a_waiver_without_an_attachment_is_refused(cli):
    result = cli.invoke("data", "check", "--hdb", str(cli.hdb), "--table", "t", "--apply",
                        "--yes", "--skip-eod-fence", "--reason", REASON)  # fmt: skip
    assert result.exit_code == 1 and cli.ran == []
    assert "only a write into an attachment's HDB (--attachment)" in " ".join(cli.said.error)


def test_the_whole_runtime_check_refuses_a_waiver(cli):
    result = cli.invoke("data", "check", "--skip-eod-fence", "--reason", REASON)
    assert result.exit_code == 1
    assert "only a write into an attachment's HDB (--attachment)" in " ".join(cli.said.error)


def test_the_plan_needs_no_waiver_and_one_given_lifts_nothing(cli):
    """Without --apply nothing is checked: a waiver is said to lift nothing, never recorded."""
    save_attachment("pb", cli.hdb, state="applied")
    cli.fake.state_over["wdb1"] = NEAR_EOD
    plain = cli.invoke(*CHECK, "--json")
    # planned, not refused: exit 1 is the partition the check found lacking the table
    assert (plain.exit_code, _doc(plain)["plan"]["status"]) == (1, "planned"), cli.said.error
    assert _doc(plain)["overrides"] == []
    result = cli.invoke(*CHECK, "--json", "--skip-eod-fence", "--reason", REASON)
    assert _doc(result)["plan"]["status"] == "planned"
    assert [o["needed"] for o in _doc(result)["overrides"]] == [False]
    assert any("without --apply writes nothing" in w for w in cli.said.warning)
    assert _log() == []


def test_a_reason_without_a_waiver_is_refused(cli):
    save_attachment("pb", cli.hdb)
    result = cli.invoke(*CHECK, "--reason", REASON)
    assert result.exit_code == 2, "a usage error"
    assert "none was given" in " ".join(cli.said.error)


def test_every_mistake_in_the_waiver_flags_is_a_usage_error_alike(cli):
    """A reason without an override exited 1, an override without a reason 2, an
    unknown override 1 (#3246): each is the command line wrong as given, exit 2."""
    save_attachment("pb", cli.hdb)
    for argv in (
        ("--reason", REASON),
        ("--override", "eod-fence"),
        ("--override", "no-such-check", "--reason", REASON),
    ):
        assert cli.invoke(*CHECK, *argv).exit_code == 2, argv


def test_a_record_that_cannot_be_written_writes_nothing(cli, monkeypatch):
    save_attachment("pb", cli.hdb)
    cli.fake.state_over["wdb1"] = NEAR_EOD

    def full(path, lines):
        raise OSError("disk full")

    monkeypatch.setattr(backfill_audit, "_append", full)
    result = cli.invoke(*CHECK, "--apply", "--yes", "--skip-eod-fence", "--reason", REASON)
    assert result.exit_code == 1 and cli.ran == [False]
    assert "could not record the override" in " ".join(cli.said.error)


def test_a_library_caller_is_held_to_the_same_rule(stack):
    fake, hdb = stack
    save_attachment("pb", hdb)
    with pytest.raises(UqsError, match="never waives 'eod-fence'"):
        hdb_where.resolve("pb", fake, writes=True, waived={"eod-fence": REASON})
    with pytest.raises(UqsError, match="needs a reason"):
        hdb_where.resolve(
            "pb", fake, writes=True, waived={"unverified-attachment": " "}, command="data check"
        )


def test_an_rdb_writing_the_hdb_is_asked_for_its_end_of_day_too(tmp_path):
    """AT4: an up rdb saves into the HDB at end of day; its roll is fenced as a wdb's is."""
    from types import SimpleNamespace

    from uqs.attach.remote import Endpoint
    from uqs.attach.topology import Observation, Proc

    asked: list[str] = []

    class Ipc:
        def call(self, endpoint, op, request):
            asked.append(endpoint.procname)
            return {"procname": "rdb1", "proctype": "rdb", "now": "2026.12.18D23:57:00.000000000",
                    "next_roll": "2026.12.19D00:00:00.000000000", "rolltimeoffset": "0",
                    "rolltz_adj": "0", "datatz_adj": "0", "native_day": "2026.12.18",
                    "rolltimezone": "", "datatimezone": "",
                    "partitions": ["2026.12.18"]}  # fmt: skip

    rdb = Proc("rdb1", "rdb", Endpoint("rdb1", "h", 1), {"hdbdir": "/data/hdb"})
    disc = Proc("discovery1", "discovery", Endpoint("d", "h", 1), {})
    where = hdb_where.AttachedHdb(
        SimpleNamespace(name="a1"),  # ty: ignore[invalid-argument-type]
        "/data/hdb", "pin", "remotehost", "",
        Observation(disc, consumers=[rdb]),
    )  # fmt: skip
    with pytest.raises(HdbWriteRefused, match="end of day"):
        hdb_where.refuse_running_writers(where, Ipc(), tmp_path)
    assert asked == ["rdb1"]
