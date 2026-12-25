"""consumer_attach.q and consumer_unsubscribe.q against TorQ's own subscriptions.q.

The lambdas are the exact text `uqs` sends (remote.source), run in one q that
loads the vendored lib/torq/code/common/subscriptions.q with the few TorQ globals
it needs stubbed. The "tickerplant" is the same process, reached on handle 0, so
`.sub.subscribe` runs end to end - reducesubs, createtables, replay and
updatesubscriptions - with no stack and no licence (it runs on PeachQ too).

#1445: updatesubscriptions deletes EVERY inactive subscription row, the rows
`.sub.autoreconnect` resubscribes from; attaching one table must leave them.
#1459: a table the consumer already held but had no subscription for is answered
`subscribed`, and consumer_unsubscribe takes back exactly that subscription.
"""

from __future__ import annotations

import json
import subprocess
from pathlib import Path
from typing import Any

import pytest

from uqs.attach.remote import source
from uqs.paths import repo_root

SUBSCRIPTIONS_Q = repo_root() / "lib" / "torq" / "code" / "common" / "subscriptions.q"
COLUMNS = [["time", "p"], ["sym", "s"], ["amount", "f"]]
LEDGER = "L:([]time:`timestamp$();sym:`symbol$();amount:`float$())"

_PRELUDE = """.lg.o:{[x;y]};.lg.e:{[x;y]};
.proc.cp:{.z.p};.proc.lowpowermode:0b;
.dotz.set:{[x;y]};.dotz.getcommand:{x};
.timer.enabled:0b;.servers.enabled:0b;
system "l ",getenv`UQS_SUBSCRIPTIONS_Q;
.proc.proctype:`rdb;.proc.procname:`rdb1;.proc.params:()!();
.rdb.tickerplanttypes:enlist `segmentedtickerplant;.rdb.subtables:`quote`trade;
/ the tickerplant, answering on handle 0: a segmented one publishing quote, trade and L
tptype:`segmented;
tablelist:{`quote`trade`L};
K:`schemalist`logfilelist`rowcounts`date`logdir;
subdetails:{[t;i] K!(enlist (`L;TPSCHEMA);();()!();.z.d;`:/tmp)};
TPSCHEMA:([]time:`timestamp$();sym:`symbol$();amount:`float$());
H:([]procname:enlist `stp1;proctype:`segmentedtickerplant;w:enlist 0i);
.sub.getsubscriptionhandles:{[a;b;c] H};
/ quote and L were subscribed from stp2, whose connection then dropped (.z.pc marks them inactive);
/ trade is live from stp1
.sub.updatesubscriptions[`procname`proctype`w!(`stp2;`segmentedtickerplant;7i);;`] each `quote`L;
.sub.updatesubscriptions[`procname`proctype`w!(`stp1;`segmentedtickerplant;0i);`trade;`];
.sub.pc[::;7i];
op:{value "\\n" sv read0 hsym `$getenv x};
attach:op`UQS_ATTACH_Q;
unsubscribe:op`UQS_UNSUBSCRIBE_Q;
subs:{.j.j update string createdtime from .sub.SUBSCRIPTIONS};
out:{-1 "OUT ",.j.j x};
"""


def run_q(q_binary, tmp_path: Path, body: str) -> list[Any]:
    """Run the prelude then `body`; every `out x` line, decoded."""
    q, env = q_binary
    (tmp_path / "attach.q").write_text(source("consumer_attach") + "\n")
    (tmp_path / "unsubscribe.q").write_text(source("consumer_unsubscribe") + "\n")
    script = tmp_path / "run.q"
    script.write_text(_PRELUDE + body + "\nexit 0\n")
    run = subprocess.run(
        [q, str(script), "-q"],
        env={
            **env,
            "UQS_SUBSCRIPTIONS_Q": str(SUBSCRIPTIONS_Q),
            "UQS_ATTACH_Q": str(tmp_path / "attach.q"),
            "UQS_UNSUBSCRIBE_Q": str(tmp_path / "unsubscribe.q"),
        },
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
    )
    lines = [json.loads(line[4:]) for line in run.stdout.splitlines() if line.startswith("OUT ")]
    assert lines, f"q printed nothing:\n{run.stdout}\n{run.stderr}"
    return lines


def qstr(obj: Any) -> str:
    """`obj` as JSON in a q string literal."""
    return '"' + json.dumps(obj).replace('"', '\\"') + '"'


def req(**extra: Any) -> str:
    base = {
        "table": "L",
        "columns": COLUMNS,
        "token": "tok",
        "attachment": "pb-uat",
        "tickerplant": "stp1",
        "join": True,
    }
    return qstr(base | extra)


def rows(subs: str) -> list[dict]:
    return json.loads(subs)


def test_attaching_a_new_table_keeps_every_other_inactive_subscription(q_binary, tmp_path):
    """#1445: before the fix, stp2's inactive quote and L rows were deleted by the
    subscribe, so stp2 coming back would never resubscribe them."""
    before, answer, after = run_q(q_binary, tmp_path, f"out subs[];out attach {req()};out subs[];")
    assert json.loads(answer)["status"] == "created"
    assert any(not r["active"] for r in rows(before)), "the scenario has inactive rows"
    new = rows(after)
    assert new[: len(rows(before))] == rows(before), "every row as it was, in order"
    added = new[len(rows(before)) :]
    assert [(r["procname"], r["table"], r["active"]) for r in added] == [("stp1", "L", True)]


def test_a_failed_attach_leaves_the_subscriptions_exactly_as_they_were(q_binary, tmp_path):
    """The tickerplant hands back no usable schema: the subscribe ran its
    updatesubscriptions but the table did not take. Nothing may be lost."""
    before, answer, after = run_q(
        q_binary,
        tmp_path,
        f"TPSCHEMA:();out subs[];out attach {req()};out subs[];",
    )
    assert json.loads(answer)["status"] == "failed"
    assert rows(after) == rows(before)


def test_a_refused_retry_leaves_the_table_ours_and_removable(q_binary, tmp_path):
    """What Manifest.finish keeps a step's ownership on: with no tickerplant handle the
    retry is refused, our record is still on the table, and consumer_detach takes it out."""
    (tmp_path / "detach.q").write_text(source("consumer_detach") + "\n")
    first, again, owned, removed, held = run_q(
        q_binary,
        tmp_path,
        "delete from `.sub.SUBSCRIPTIONS where procname=`stp2;"
        f"out attach {req()};.sub.pc[::;0i];H:0#H;out attach {req()};"
        "out .uqfattach.owned`L;"
        f'detach:value "\\n" sv read0 hsym `$"{tmp_path}/detach.q";'
        f"out detach {req(dry_run=False)};out `L in tables[];",
    )
    assert json.loads(first)["status"] == "created"
    assert json.loads(again) == {"status": "refused", "detail": "no tickerplant connection"}
    assert json.loads(owned)["token"] == "tok"
    assert json.loads(removed) == {"status": "removed", "problems": []}
    assert held is False


def test_a_name_two_machines_use_is_left_only_by_its_last_token(q_binary, tmp_path):
    """Users are plain names. Joining records "name token" too, so one machine's leave does
    not take out the name another machine's attachment still uses."""
    (tmp_path / "leave.q").write_text(source("ledger_leave") + "\n")

    def leave(*tokens: str) -> str:
        return f"out leave {qstr({'table': 'L', 'attachment': 'pb-uat', 'tokens': tokens})};"

    answers = run_q(
        q_binary,
        tmp_path,
        "delete from `.sub.SUBSCRIPTIONS where procname=`stp2;"
        f'leave:value "\\n" sv read0 hsym `$"{tmp_path}/leave.q";'
        f"attach {req(token='owner', attachment='pb-c')};"
        f"attach {req(token='m1')};attach {req(token='m2')};attach {req(token='m2')};"
        "out .uqfattach.owned`L;" + leave("m1") + leave("lost", "m2"),
    )
    record, first, last = (json.loads(a) for a in answers)
    assert record["users"] == ["pb-uat"]
    assert record["joined"] == ["pb-uat m1", "pb-uat m2"]
    assert first == {"status": "left", "users": ["pb-uat"]}
    assert last == {"status": "left", "users": []}


def test_a_name_read_from_a_uses_block_is_left_only_by_that_blocks_attachment(q_binary, tmp_path):
    """After a restart the name is there with no token; the block's own attachment says
    "uses". Another of the same name that joined and leaves does not take it out."""
    (tmp_path / "leave.q").write_text(source("ledger_leave") + "\n")

    def leave(token: str, **extra: Any) -> str:
        request = {"table": "L", "attachment": "pb-uat", "tokens": [token]} | extra
        return f"out leave {qstr(request)};"

    def ledger(joined: list[str], created: str = "persisted") -> str:
        record = {"token": "c", "attachment": "pb-c", "created": created,
                  "users": ["pb-uat"], "joined": joined}  # fmt: skip
        return (
            f".uqfattach.owned:enlist[`L]!enlist {qstr(record)};"
            '.uqfattach.uses:enlist[`L]!enlist enlist "pb-uat";'
        )

    answers = run_q(
        q_binary,
        tmp_path,
        f'leave:value "\\n" sv read0 hsym `$"{tmp_path}/leave.q";'
        + ledger(["pb-uat m1"]) + leave("m1") + leave("m2", uses=True)
        + ledger(["pb-uat m1"]) + leave("m2", uses=True) + leave("m1")
        # registered since the restart: the block's name never reached this record
        + ledger(["pb-uat m1"], "2026.12.25D00:00:00") + leave("m1"),
    )  # fmt: skip
    kept, gone = ["pb-uat"], []
    assert [json.loads(a)["users"] for a in answers] == [kept, gone, kept, gone, gone]


@pytest.mark.parametrize(
    ("users", "joined", "own_user", "problem"),
    [
        (["pb-uat"], [], True, ""),
        (["pb-uat"], [], False, "pb-uat"),
        (["pb-uat"], ["pb-uat tok"], True, ""),
        (["pb-uat"], ["pb-uat other"], True, "pb-uat"),
        (["pb-uat", "pb-c"], ["pb-uat tok", "pb-uat2 x"], True, "pb-c"),
    ],
)
def test_the_plant_ignores_the_creators_name_only_when_told_and_not_joined_elsewhere(
    q_binary, tmp_path, users, joined, own_user, problem
):
    (tmp_path / "unregister.q").write_text(source("stp_unregister") + "\n")
    record = {"token": "tok", "attachment": "pb-uat", "users": users, "joined": joined}
    request = {"table": "L", "token": "tok", "empty_size": 8, "expect_subscribers": 0,
               "dry_run": True} | ({"own_user": True} if own_user else {})  # fmt: skip
    (answer,) = run_q(
        q_binary,
        tmp_path,
        f"{LEDGER};currlog:([tbl:`$()]logname:`$();handle:`int$());"
        ".stplg.msgcount:enlist[`L]!enlist 0;.stpps.subrequestall:enlist[`L]!enlist ();"
        f'.stplg.kdbtplog:hsym `$"{tmp_path}/none";'
        f'unregister:value "\\n" sv read0 hsym `$"{tmp_path}/unregister.q";'
        f".uqfattach.owned:enlist[`L]!enlist {qstr(record)};out unregister {qstr(request)};",
    )
    assert json.loads(answer) == {
        "status": "refused" if problem else "dry_run",
        "problems": [f"used by attachment(s) {problem}"] if problem else [],
    }


def test_a_held_table_without_a_subscription_is_answered_subscribed(q_binary, tmp_path):
    """#1459: rdb1 holds L (one row) but no live subscription for it. Attaching
    subscribes it and says so - not `existing` - and reports it added L to
    .rdb.subtables, so the rollback knows what to take back."""
    body = f"{LEDGER};`L insert (.z.p;`AAA;1.5);out attach {req()};out count L;out .rdb.subtables;"
    answer, n, subtables = run_q(q_binary, tmp_path, body)
    got = json.loads(answer)
    assert got["status"] == "subscribed"
    assert got["subtables"] is True
    assert n == 1
    assert "L" in subtables


def test_a_held_table_is_subscribed_without_replaying_the_log_onto_its_rows(q_binary, tmp_path):
    """TorQ's replay never clears the table, so replaying the day's log into a table that already
    holds rows (re-attaching after a detach) would hold each logged row twice."""
    body = (
        f"{LEDGER};`L insert (.z.p;`AAA;1.5);was:.sub.subscribe;"
        ".sub.subscribe:{[t;s;c;r;h] `seen set (c;r);was[t;s;c;r;h]};"
        f"out attach {req()};out seen;"
    )
    _, seen = run_q(q_binary, tmp_path, body)
    assert seen == [False, False], "no schema set and no replay for a table already held"


def test_an_empty_held_table_is_replayed(q_binary, tmp_path):
    """An empty table (left by a dropped subscription) lacks the earlier rows: replay it."""
    body = (
        f"{LEDGER};was:.sub.subscribe;"
        ".sub.subscribe:{[t;s;c;r;h] `seen set (c;r);was[t;s;c;r;h]};"
        f"out attach {req()};out seen;"
    )
    _, seen = run_q(q_binary, tmp_path, body)
    assert seen == [False, True], "no schema set, but the empty table is replayed"


def test_unsubscribing_takes_back_exactly_the_subscription_attach_added(q_binary, tmp_path):
    """#1459: after attach answered `subscribed`, consumer_unsubscribe for stp1
    leaves the table, its rows, stp2's inactive L row and every other row as
    they were before the attach, and drops the .rdb.subtables entry attach added."""
    unsub = qstr({"table": "L", "tickerplant": "stp1", "dry_run": False, "subtables": True})
    dry = qstr({"table": "L", "tickerplant": "stp1", "dry_run": True, "subtables": True})
    body = (
        f"{LEDGER};`L insert (.z.p;`AAA;1.5);"
        "out subs[];out .rdb.subtables;"
        f"out attach {req()};"
        f"out unsubscribe {dry};out subs[];"
        f"out unsubscribe {unsub};"
        "out subs[];out .rdb.subtables;out count L;out 98h=type L;"
        f"out unsubscribe {unsub};"
    )
    before, st_before, attached, dry_ans, mid, ans, after, st_after, n, table, again = run_q(
        q_binary, tmp_path, body
    )
    assert json.loads(attached)["status"] == "subscribed"
    assert json.loads(dry_ans) == {"status": "dry_run", "problems": []}
    assert any(r["table"] == "L" and r["procname"] == "stp1" for r in rows(mid)), "dry run kept it"
    assert json.loads(ans) == {"status": "removed", "problems": []}
    assert rows(after) == rows(before)
    assert any(r["table"] == "L" and r["procname"] == "stp2" for r in rows(after))
    assert st_after == st_before
    assert (n, table) == (1, True)
    assert json.loads(again) == {"status": "absent", "problems": []}


#: L held by rdb1 and created by attachment pb-a, whose record has no users yet
OWNED_BY_A = (
    f"{LEDGER};.uqfattach.owned:(enlist `L)!enlist .j.j "
    '`token`attachment`created!("AAA";"pb-a";"2026.11.23");'
)


@pytest.mark.parametrize(
    ("setup", "status"),
    [
        (".sub.getsubscriptionhandles:{[a;b;c] 0#H};", "refused"),  # no tickerplant connection
        ('.sub.subscribe:{[t;s;c;r;h] \'"boom"};', "failed"),  # the subscribe signals
    ],
)
def test_a_join_that_does_not_subscribe_leaves_the_tables_users_alone(
    q_binary, tmp_path, setup, status
):
    """#2943: the join ran before these exits, so pb-uat stayed among L's users
    although its apply stopped - and was journalled failed, which detach skips -
    so pb-a's detach was refused "used by attachment(s) pb-uat" for good."""
    body = f"{OWNED_BY_A}{setup}out attach {req()};out .uqfattach.owned`L;"
    answer, record = run_q(q_binary, tmp_path, body)
    assert json.loads(answer)["status"] == status
    assert "users" not in json.loads(record)


def test_a_join_that_subscribes_adds_the_attachment_to_the_tables_users(q_binary, tmp_path):
    answer, record = run_q(
        q_binary, tmp_path, f"{OWNED_BY_A}out attach {req()};out .uqfattach.owned`L;"
    )
    assert json.loads(answer)["status"] == "shared"
    assert json.loads(record)["users"] == ["pb-uat"]


def test_unsubscribing_without_a_tickerplant_is_refused(q_binary, tmp_path):
    bare = qstr({"table": "L", "dry_run": False})
    (answer,) = run_q(q_binary, tmp_path, f"out unsubscribe {bare};")
    assert json.loads(answer)["status"] == "refused"


@pytest.fixture(autouse=True)
def _vendored_torq() -> None:
    if not SUBSCRIPTIONS_Q.is_file():
        pytest.skip(f"{SUBSCRIPTIONS_Q} is not vendored in this checkout")


#: a consumer of two segmented plants: stp_eq comes first, the attachment's table is on stp1
_TWO_PLANTS = (
    "H:([]procname:`stp_eq`stp1;proctype:2#`segmentedtickerplant;w:99 0i);"
    ".sub.getsubscriptionhandles:{[a;b;c] H};"
)


def test_the_subscription_goes_through_the_attachments_own_tickerplant(q_binary, tmp_path):
    """#3315: `first` of the handles subscribed through stp_eq, which lacks the table."""
    answer, after = run_q(q_binary, tmp_path, _TWO_PLANTS + f"out attach {req()};out subs[];")
    assert json.loads(answer)["status"] == "created"
    added = [r for r in rows(after) if r["table"] == "L" and r["active"]]
    assert [r["procname"] for r in added] == ["stp1"]


def test_a_consumer_not_connected_to_the_attachments_tickerplant_is_refused(q_binary, tmp_path):
    before, answer, after = run_q(
        q_binary, tmp_path, f"out subs[];out attach {req(tickerplant='stp9')};out subs[];"
    )
    assert json.loads(answer) == {
        "status": "refused",
        "detail": "not connected to tickerplant stp9",
    }
    assert rows(after) == rows(before)


def test_a_request_that_names_no_tickerplant_is_refused(q_binary, tmp_path):
    body = {"table": "L", "columns": COLUMNS, "token": "tok", "attachment": "pb-uat"}
    (answer,) = run_q(q_binary, tmp_path, f"out attach {qstr(body)};")
    assert json.loads(answer) == {"status": "refused", "detail": "the request names no tickerplant"}
