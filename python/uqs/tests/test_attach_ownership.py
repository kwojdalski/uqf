"""What an attachment owns stays its own across a refused or lost retry, a tickerplant
restart that hands it a table, and a replacement that drops a consumer."""

from __future__ import annotations

import dataclasses
from typing import Any

import pytest
from attach_support import FaultIpc
from test_attach_detach_logic import (  # noqa: F401 - the attach world
    ROOT,
    TABLE,
    apply_,
    detach_,
    no_real_ports,
    restart_from_schema_file,
    world,
)

from uqs.attach import block_text, config, resolution, verify
from uqs.attach.config import AttachmentError
from uqs.attach.manifest import CREATED, DONE, FAILED, PENDING, SHARED, Manifest, Op
from uqs.attach.schema import TableSpec

SECOND = "ledger_two"


class NoTickerplant:
    """rdb1 has lost its tickerplant handle: consumer_attach.q refuses, changing nothing."""

    def __init__(self, inner):
        self.inner = inner

    def call(self, ep, op, req):
        if op == "consumer_attach" and ep.procname == "rdb1":
            return {"status": "refused", "detail": "no tickerplant connection"}
        return self.inner.call(ep, op, req)


def unsubscribed(fake) -> None:
    fake.named("rdb1")["subscribed"].remove(TABLE)
    fake.named("stp1")["subscribers"][TABLE] -= 1


def rdb1_op(name: str, state) -> Op:
    op = Manifest.load(name, state).find("consumer_attach", "rdb1", TABLE)
    assert op is not None
    return op


def two_tables(att, state):
    att = dataclasses.replace(
        att, tables=(*att.tables, TableSpec(SECOND, att.tables[0].columns, ()))
    )
    config.save(att, state)
    return att


def replaced(name: str, state, **given: Any):
    att = resolution.resolve(
        name, resolution.Given(**given), ROOT, replace_saved=True, state_dir=state
    ).att
    config.save(att, state)
    return att


# ------------------------------------------------------------------ a retry


@pytest.mark.parametrize("older_uqs", [False, True])
def test_a_created_step_whose_retry_is_refused_is_still_removed(world, older_uqs):  # noqa: F811
    """The refused step ended `failed` with no owner: remove skipped it, said rolled_back
    and left the table on rdb1. A manifest an older uqs left so is settled by the token."""
    fake, make, state, schema, log = world
    a = make("pb-a")
    apply_(a, fake, state)
    unsubscribed(fake)
    with pytest.raises(AttachmentError, match="no tickerplant connection") as stopped:
        apply_(a, NoTickerplant(fake), state)
    assert f"failed: ['consumer_attach rdb1 {TABLE}: " in str(stopped.value)
    op = rdb1_op("pb-a", state)
    assert (op.status, op.ownership) == (DONE, CREATED) and "retry failed" in op.note
    if older_uqs:
        m = Manifest.load("pb-a", state)
        old = m.find("consumer_attach", "rdb1", TABLE)
        assert old is not None
        old.status, old.ownership, old.post = FAILED, "", {}
        m.save()
    assert detach_(a, fake, state).outcome == "rolled_back"
    assert TABLE not in fake.named("rdb1")["tables"] and not fake.named("rdb1")["owned"]


@pytest.mark.parametrize("lost", [False, True])
def test_a_user_whose_retry_failed_still_leaves_the_users(world, lost):  # noqa: F811
    """Left in the ledger by a remove that said rolled_back, the user held the creator's
    own remove back for good."""
    fake, make, state, schema, log = world
    a, b = make("pb-a"), make("pb-b")
    apply_(a, fake, state)
    apply_(b, fake, state)
    unsubscribed(fake)
    ipc = FaultIpc(fake, [("consumer_attach", 0, "before")]) if lost else NoTickerplant(fake)
    with pytest.raises(AttachmentError):
        apply_(b, ipc, state)
    op = rdb1_op("pb-b", state)
    assert (op.status, op.ownership) == (PENDING if lost else DONE, SHARED)
    assert detach_(b, fake, state).outcome == "rolled_back"
    fake.named("rdb1")["subscribed"].append(TABLE)
    fake.named("stp1")["subscribers"][TABLE] += 1
    assert detach_(a, fake, state).outcome == "rolled_back"


def test_a_lost_retry_that_created_the_shared_table_is_settled_as_created(world):  # noqa: F811
    """The kept `shared` is only what was so before: the stack's answer replaces it."""
    fake, make, state, schema, log = world
    a, b = make("pb-a", runtime_only=True), make("pb-b", runtime_only=True)
    apply_(a, fake, state)
    apply_(b, fake, state)
    drop(fake, TABLE)
    with pytest.raises(AttachmentError):
        apply_(b, FaultIpc(fake, [("stp_register", 0, "after")]), state)
    assert detach_(b, fake, state).outcome == "rolled_back"
    assert TABLE not in fake.named("stp1")["tables"]


# --------------------------------------------- a table that becomes ours


def drop(fake, table: str) -> None:
    """A whole-stack restart in which no block defines `table`."""
    for name in ("stp1", "rdb1", "wdb1"):
        for held in fake.named(name).values():
            if isinstance(held, dict):
                held.pop(table, None)
            elif isinstance(held, list) and table in held:
                held.remove(table)


def test_a_shared_table_that_becomes_ours_moves_to_our_own_block(world, tmp_path, q_binary):  # noqa: F811
    """The old `+uses` block stayed: the next restart made pb-b a user of its own table,
    and its remove was refused for good. pb-c's blocks are not touched."""
    fake, make, state, schema, log = world
    a, b, c = make("pb-a", runtime_only=True), make("pb-b"), two_tables(make("pb-c"), state)
    for att in (a, b, c):
        apply_(att, fake, state)
    text = schema.read_text()
    theirs = [block_text.locate(text, n) for n in ("pb-c", "pb-c+uses")]
    kept = [text[s[0] : s[1]] for s in theirs if s]
    assert len(kept) == 2
    drop(fake, TABLE)
    apply_(b, fake, state)
    text = schema.read_text()
    assert block_text.locate(text, "pb-b+uses") is None
    assert block_text.defined_by(text, TABLE) == "pb-b"
    assert all(block in text for block in kept)
    detach_(c, fake, state)
    restart_from_schema_file(fake, schema, tmp_path, q_binary)
    assert not fake.named("stp1")["owned"][TABLE].get("users")
    assert detach_(b, fake, state).outcome == "rolled_back"


def test_a_second_table_that_becomes_ours_joins_the_block(world):  # noqa: F811
    """Our block listed the other table only: every add then failed on "a different
    uqs-attach block", and after publication remove kept it, so nothing cleared it. An
    edit outside the block since is no reason to refuse; one inside it is."""
    fake, make, state, schema, log = world
    a, b = make("pb-a", runtime_only=True), two_tables(make("pb-b"), state)
    apply_(a, fake, state)
    apply_(b, fake, state)
    drop(fake, TABLE)
    fake.publish(SECOND)
    schema.write_text("quote:([] time:`timestamp$())\n" + (written := schema.read_text()))
    before = schema.read_text().replace(f"{SECOND}:(", f"{SECOND} :(")
    assert before != schema.read_text()
    schema.write_text(before)
    with pytest.raises(AttachmentError, match="was edited"):
        apply_(b, fake, state)
    assert schema.read_text() == before
    schema.write_text("quote:([] time:`timestamp$())\n" + written)
    for _ in range(2):
        assert apply_(b, fake, state).state == "applied"
    text = schema.read_text()
    assert {block_text.defined_by(text, t) for t in (TABLE, SECOND)} == {"pb-b"}
    assert verify.verify(b, fake, state, ROOT).ok
    assert detach_(b, fake, state).outcome == "detached"
    assert apply_(b, fake, state).state == "applied"


# --------------------------------------------- consumers that left


@pytest.mark.parametrize("published", [False, True])
def test_a_consumer_a_replacement_dropped_is_still_asked_to_leave(world, published):  # noqa: F811
    """wdb1 runs and discovery lists it, but the attachment no longer manages it: it read
    as gone, and --forget-consumer was accepted while its ledger kept naming the user."""
    fake, make, state, schema, log = world
    a, b = make("pb-a"), make("pb-b", runtime_only=True)
    apply_(a, fake, state)
    apply_(b, fake, state)
    b = dataclasses.replace(replaced("pb-b", state, consumers=("rdb1",)), storage=a.storage)
    config.save(b, state)
    apply_(b, fake, state)
    if published:
        fake.publish(TABLE)
    refused = detach_(b, fake, state, forget=frozenset({"wdb1"}))
    assert refused.outcome == "refused"
    assert "still in the stack's discovery" in refused.blockers[0].reason
    assert detach_(b, fake, state).outcome == ("detached" if published else "rolled_back")
    assert fake.named("wdb1")["owned"][TABLE]["users"] == []


@pytest.mark.parametrize("published", [False, True])
def test_a_consumer_removed_for_good_can_be_forgotten(world, published):  # noqa: F811
    """Before publication drift refused on the forgotten process: "start rdb1". What this
    attachment created there went with the process too. A process that is only down is
    still listed, and discovery that does not answer says nothing: neither is forgotten."""
    fake, make, state, schema, log = world
    a, b = make("pb-a"), two_tables(make("pb-b", runtime_only=True), state)
    apply_(a, fake, state)
    apply_(b, fake, state)
    if published:
        fake.publish(TABLE)
    gone, port = frozenset({"rdb1"}), fake.named("rdb1")["port"]
    fake.down = {port}
    assert detach_(b, fake, state, forget=gone).outcome == "refused"
    del fake.procs[port]
    fake.refresh_discovery()
    fake.named("stp1")["subscribers"][SECOND] -= 1
    fake.down = {fake.named("discovery1")["port"]}
    with pytest.raises(AttachmentError, match="stack cannot be read"):
        detach_(b, fake, state, forget=gone)
    fake.down = set()
    if not published:
        plain = detach_(b, fake, state)
        assert plain.outcome == "refused"
        assert "--forget-consumer rdb1" in plain.blockers[0].action
    done = detach_(b, fake, state, forget=gone)
    assert done.outcome == ("detached" if published else "rolled_back")
    assert ("rdb1", "forgotten") in [(s.process, s.outcome) for s in done.steps]
    assert fake.named("wdb1")["owned"][TABLE]["users"] == []


# --------------------------------------------- a replacement


@pytest.mark.parametrize("given", [{"user": "other"}, {"repin_storage": True}])
def test_a_replacement_keeps_the_live_schema_opt_in(world, given):  # noqa: F811
    """It was reset, and not among the changes the replacement listed."""
    fake, make, state, schema, log = world
    config.save(dataclasses.replace(make("pb-a"), live_schema=True), state)
    assert replaced("pb-a", state, **given).live_schema
