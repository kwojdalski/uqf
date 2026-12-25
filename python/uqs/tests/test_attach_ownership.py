"""What an attachment owns stays its own across a refused or lost retry, a tickerplant
restart that hands it a table, and a replacement that drops a consumer."""

from __future__ import annotations

import copy
import dataclasses
from typing import Any

import pytest
from attach_support import FaultIpc, probe
from test_attach_detach_logic import (  # noqa: F401 - the attach world
    ROOT,
    TABLE,
    apply_,
    detach_,
    no_real_ports,
    restart_from_schema_file,
    world,
)

from uqs.attach import (
    apply_schema,
    block_text,
    config,
    facts,
    live,
    persist,
    plan,
    resolution,
    schema_files,
    verify,
)
from uqs.attach.config import AttachmentError
from uqs.attach.manifest import CREATED, DONE, FAILED, PENDING, SHARED, Manifest, Op
from uqs.attach.remote import Endpoint, IpcError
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


def test_a_kill_after_the_answer_keeps_our_rebuilt_copy_ours(world, monkeypatch):  # noqa: F811
    """`existing` was saved first and `created` after it: killed in between, the consumer's
    handle was nobody's, and stp_unregister refused it as a stranger's for good."""
    fake, make, state, schema, log = world
    a = make("pb-a")
    apply_(a, fake, state)
    for c in ("rdb1", "wdb1"):  # restarted: the copy is rebuilt from the plant, unrecorded
        fake.named(c)["owned"].clear()
    real = Manifest.finish

    def finish(m, op, *args, **kw):
        real(m, op, *args, **kw)
        if op.op == "consumer_attach":
            raise KeyboardInterrupt

    with monkeypatch.context() as mp:
        mp.setattr(Manifest, "finish", finish)
        with pytest.raises(KeyboardInterrupt):
            apply_(a, fake, state)
    assert rdb1_op("pb-a", state).ownership == CREATED
    assert detach_(a, fake, state).outcome == "rolled_back"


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


def second_becomes_shared_first_ours(world):  # noqa: F811
    """pb-b's published SECOND is in its block, and a restart hands it TABLE as well. pb-c
    shares SECOND, its block last in the file."""
    fake, make, state, schema, log = world
    a, b = make("pb-a", runtime_only=True), two_tables(make("pb-b"), state)
    c = two_tables(make("pb-c"), state)
    c = dataclasses.replace(c, tables=c.tables[1:])
    config.save(c, state)
    for att in (a, b, c):
        apply_(att, fake, state)
    fake.publish(SECOND)
    drop(fake, TABLE)
    return b


def test_a_file_that_takes_no_append_still_takes_the_replacement(world):  # noqa: F811
    """The block was cut first and the append then refused (no final newline after pb-c's
    block): the published table's definition was gone, and every retry said the same."""
    fake, make, state, schema, log = world
    b = second_becomes_shared_first_ours(world)
    schema.write_text(schema.read_text().removesuffix("\n"))
    rows = [s for s in plan.build(b, fake, ROOT, token_of(b, state)).changes()
            if s["process"] == "schema file"]  # fmt: skip
    said = [s["action"] for s in rows]
    assert (
        len(said) == 2 and f"block for {SECOND} in {schema} by one for {TABLE}, {SECOND}" in said[0]
    )
    assert "removes this attachment's +uses block" in said[1]
    apply_(b, fake, state)
    text = schema.read_text()
    assert {block_text.defined_by(text, t) for t in (TABLE, SECOND)} == {"pb-b"}
    assert block_text.locate(text, "pb-b+uses") is None


def token_of(att, state) -> facts.Facts:
    return facts.Facts(token=Manifest.load(att.name, state).token, state_dir=state)


def test_a_kill_in_the_replacement_never_loses_the_table(world, monkeypatch):  # noqa: F811
    """Killed before or after every write of the schema file or the manifest: SECOND's
    block is in the file, and the next add finishes."""
    fake, make, state, schema, log = world
    b = second_becomes_shared_first_ours(world)
    start = copy.deepcopy(fake.procs), schema.read_text(), Manifest.path_for("pb-b", state)
    before, seen = start[2].read_text(), []
    real_file, real_save = schema_files.replace_shared, Manifest.save

    def faulty(real, at):
        def call(*a, **k):
            for point in ("before", "after"):
                seen.append(point)
                if len(seen) == at:
                    raise KeyboardInterrupt
                if point == "before":
                    real(*a, **k)
                    assert block_text.defined_by(schema.read_text(), SECOND) == "pb-b"

        return call

    def rewind():
        fake.procs, _ = copy.deepcopy(start[0]), schema.write_text(start[1])
        start[2].write_text(before)
        seen.clear()

    at, killed_with_new_block = 0, 0
    while True:
        at += 1
        rewind()
        with monkeypatch.context() as mp:
            mp.setattr(schema_files, "replace_shared", faulty(real_file, at))
            mp.setattr(Manifest, "save", faulty(real_save, at))
            try:
                apply_(b, fake, state)
                break  # past the last write
            except KeyboardInterrupt:
                pass
        text = schema.read_text()
        assert block_text.defined_by(text, SECOND) == "pb-b", at
        killed_with_new_block += block_text.defined_by(text, TABLE) == "pb-b"
        assert apply_(b, fake, state).state == "applied", at
        text = schema.read_text()
        assert {block_text.defined_by(text, t) for t in (TABLE, SECOND)} == {"pb-b"}, at
        assert block_text.locate(text, "pb-b+uses") is None, at
        assert verify.verify(b, fake, state, ROOT).ok, at
    assert killed_with_new_block >= 4 and at > 20


@pytest.mark.parametrize("when", ["before", "after"])
def test_a_replacement_whose_answer_is_lost_keeps_the_published_table(world, when):  # noqa: F811
    """Through the tickerplant: one `schema_file` call holds the old block out, new one in."""
    fake, make, state, schema, log = world
    fake.remote_schema("/far/database.q", "trade:([] time:`timestamp$())\n")

    def remote(name, **kw):
        att = make(name, **kw)
        att = dataclasses.replace(att, storage=dataclasses.replace(att.storage, schema_file=""))
        config.save(att, state)
        return att

    a = remote("pb-a", runtime_only=True)
    b = two_tables(remote("pb-b", schema_writer="tickerplant"), state)
    apply_(a, fake, state)
    apply_(b, fake, state)
    fake.publish(SECOND)
    drop(fake, TABLE)

    class Lost:
        def call(self, ep, op, req):
            if op != "schema_file" or req["action"] == "read":
                return fake.call(ep, op, req)
            if when == "after":
                fake.call(ep, op, req)
            raise IpcError(ep, op, "did not answer")

    def owner(table):
        return block_text.defined_by(fake.stack_files["/far/database.q"].decode(), table)

    with pytest.raises(AttachmentError, match="did not answer"):
        apply_(b, Lost(), state)
    assert owner(SECOND) == "pb-b" and owner(TABLE) == ("pb-b" if when == "after" else "")
    apply_(b, fake, state)
    assert owner(SECOND) == owner(TABLE) == "pb-b"
    assert verify.verify(b, fake, state, ROOT).ok


def of_tables(att, state, *names: str):
    att = dataclasses.replace(
        att, tables=tuple(TableSpec(n, att.tables[0].columns, ()) for n in names)
    )
    config.save(att, state)
    return att


class SwapStops:
    """The run ends right after the schema file's swap: killed, or its answer lost; or
    killed at the manifest save that follows."""

    def __init__(self, monkeypatch, fake, how: str):
        self.fake, self.how, self.swapped = fake, how, False
        real = {c: c.swap for c in (schema_files.LocalFile, schema_files.RemoteFile)}
        real_save = Manifest.save

        def swap(file, *a):
            real[type(file)](file, *a)
            self.swapped = True
            if how == "write":
                raise KeyboardInterrupt
            if how == "lost":
                raise IpcError(Endpoint("stp1", "h", 1), "schema_file", "did not answer")

        def save(m):
            if self.swapped:
                raise KeyboardInterrupt
            real_save(m)

        for c in real:
            monkeypatch.setattr(c, "swap", swap)
        if how == "save":
            monkeypatch.setattr(Manifest, "save", save)


@pytest.mark.parametrize("published", [False, True])
@pytest.mark.parametrize("uses", [False, True])
@pytest.mark.parametrize("how", ["write", "save", "lost"])
def test_remove_after_an_interrupted_swap_knows_its_own_block(
    world,  # noqa: F811
    monkeypatch,
    how,
    uses,
    published,
):
    """The manifest listed the old block, so the new one read as edited: remove refused,
    and following its advice (cut the block out) made it refuse for good."""
    fake, make, state, schema, log = world
    lost = how == "lost"
    if lost:
        fake.remote_schema("/far/database.q", schema.read_text())

    def text() -> str:
        return fake.stack_files["/far/database.q"].decode() if lost else schema.read_text()

    def attach(name: str, durable: bool, *tables: str):
        kind = {"schema_writer": "tickerplant"} if durable and lost else {}
        att = make(name, runtime_only=not durable, **kind)
        if lost:
            pins = dataclasses.replace(att.storage, schema_file="")
            att = dataclasses.replace(att, storage=pins)
        att = of_tables(att, state, *tables)
        apply_(att, fake, state)
        return att

    # pb-b holds a +uses block for both, or a block for SECOND: a restart hands it TABLE
    if uses:
        attach("pb-a", True, SECOND)
    attach("pb-t", False, TABLE)
    others = text()
    b = attach("pb-b", True, TABLE, SECOND)
    drop(fake, TABLE)
    if published:
        fake.publish(SECOND)
    with monkeypatch.context() as mp:
        stops = SwapStops(mp, fake, how)
        with pytest.raises(AttachmentError if lost else KeyboardInterrupt):
            apply_(b, fake, state)
        assert stops.swapped
    result = detach_(b, fake, state)
    if published:
        assert result.outcome == "detached"
        if not uses:
            assert not result.restart_loss, "its block defines both tables"
        return
    assert (result.outcome, result.blockers) == ("rolled_back", [])
    assert text() == others


def test_an_edited_block_after_an_interrupted_swap_is_still_refused(world, monkeypatch):  # noqa: F811
    fake, make, state, schema, log = world
    a, b = make("pb-a", runtime_only=True), two_tables(make("pb-b"), state)
    apply_(a, fake, state)
    apply_(b, fake, state)
    drop(fake, TABLE)
    with monkeypatch.context() as mp:
        SwapStops(mp, fake, "write")
        with pytest.raises(KeyboardInterrupt):
            apply_(b, fake, state)
    written = schema.read_text()
    schema.write_text(written.replace(f"{SECOND}:(", f"{SECOND} :("))
    refused = detach_(b, fake, state)
    assert refused.outcome == "refused" and "was edited" in refused.blockers[0].reason
    with pytest.raises(AttachmentError, match="was edited.*[Rr]estore it as it was written"):
        apply_(b, fake, state)
    # the advice works: the whole block out, add, remove
    schema.write_text(block_text.outside(schema.read_text(), "pb-b"))
    assert apply_(b, fake, state).state == "applied"
    assert detach_(b, fake, state).outcome == "rolled_back"


def test_ownership_that_changes_again_after_a_killed_swap_converges(world, monkeypatch):  # noqa: F811
    """Every add failed, telling the operator to take a published table's block out."""
    fake, make, state, schema, log = world
    third = "ledger_three"
    a = of_tables(make("pb-a", runtime_only=True), state, TABLE)
    b = of_tables(make("pb-b", runtime_only=True), state, third)
    c = of_tables(make("pb-c"), state, TABLE, SECOND, third)
    for att in (a, b, c):
        apply_(att, fake, state)
    drop(fake, TABLE)
    drop(fake, third)
    apply_(b, fake, state)
    fake.publish(SECOND)
    with monkeypatch.context() as mp:
        SwapStops(mp, fake, "write")
        with pytest.raises(KeyboardInterrupt):
            apply_(c, fake, state)
    drop(fake, third)
    assert apply_(c, fake, state).state == "applied"
    text = schema.read_text()
    assert {block_text.defined_by(text, t) for t in (TABLE, SECOND, third)} == {"pb-c"}
    assert block_text.locate(text, "pb-c+uses") is None
    assert verify.verify(c, fake, state, ROOT).ok


def self_user(world, monkeypatch):  # noqa: F811
    """pb-a's +uses step lists TABLE, which became its own; a kill left the +uses block in the
    file, and a restart read it: pb-a is a user of its own table."""
    fake, make, state, schema, log = world
    t, a = make("pb-t", runtime_only=True), make("pb-a")
    apply_(t, fake, state)
    apply_(a, fake, state)
    drop(fake, TABLE)
    with monkeypatch.context() as mp:
        mp.setattr(apply_schema, "unblock", lambda *x: (_ for _ in ()).throw(KeyboardInterrupt))
        with pytest.raises(KeyboardInterrupt):
            apply_(a, fake, state)
    fake.named("stp1")["owned"][TABLE] |= {"users": ["pb-a"], "created": "persisted"}
    return a


@pytest.mark.parametrize("own_too", [False, True])
def test_a_table_another_machine_uses_under_the_same_name_is_kept(world, monkeypatch, own_too):  # noqa: F811
    """Users are plain names, and the creator's own was ignored: M1's remove dropped the
    table under M2's attachment of the same name, whose manifest stayed as verified."""
    fake, make, state, schema, log = world
    a = self_user(world, monkeypatch) if own_too else make("pb-a")
    if not own_too:
        apply_(a, fake, state)
    m2 = state.parent / "m2"
    theirs = dataclasses.replace(a, persist="runtime-only")
    config.save(theirs, m2)
    apply_(theirs, fake, m2)
    refused = detach_(a, fake, state)
    assert refused.outcome == "refused"
    assert "pb-a (of another machine)" in refused.blockers[0].reason
    assert TABLE in fake.named("stp1")["tables"] and TABLE in fake.named("rdb1")["tables"]
    assert verify.verify(theirs, fake, m2, ROOT).ok
    assert detach_(theirs, fake, m2).outcome == "rolled_back"
    if not own_too:  # with both, the name was one entry and left with M2
        assert not fake.named("stp1")["owned"][TABLE]["users"]
    assert detach_(a, fake, state).outcome == "rolled_back"


def test_a_restart_and_a_re_add_do_not_hide_another_machines_use(world, monkeypatch):  # noqa: F811
    """The restart kept the name alone, from M1's block, and M2's re-add said "already"
    without joining: M1's remove dropped the table under it."""
    fake, make, state, schema, log = world
    a = self_user(world, monkeypatch)
    m2 = state.parent / "m2"
    theirs = dataclasses.replace(a, persist="runtime-only")
    config.save(theirs, m2)
    apply_(theirs, fake, m2)
    record = fake.named("stp1")["owned"][TABLE]
    record["users"], record["joined"] = ["pb-a"], []  # a restart
    probe_now = fake.named("stp1")
    assert live.forgotten(theirs, Manifest.load("pb-a", m2), probe_now) == [TABLE]
    apply_(theirs, fake, m2)
    assert record["joined"] == [f"pb-a {Manifest.load('pb-a', m2).token}"]
    assert live.forgotten(theirs, Manifest.load("pb-a", m2), probe_now) == []
    assert detach_(a, fake, state).outcome == "refused"
    assert TABLE in fake.named("stp1")["tables"]


def test_a_name_joined_since_the_creators_record_is_not_its_own(world, monkeypatch):  # noqa: F811
    """No restart read our block (`created` is a time), so the name can only be another's:
    one an older uqs joined, with no token."""
    fake, make, state, schema, log = world
    a = self_user(world, monkeypatch)
    fake.named("stp1")["owned"][TABLE]["created"] = "2026.12.25D00:00:00"
    assert detach_(a, fake, state).outcome == "refused"


@pytest.mark.parametrize("durable_leaves_first", [False, True])
def test_two_users_of_one_name_each_hold_the_creator_back(world, durable_leaves_first):  # noqa: F811
    """M2's name came back from its +uses block at the restart; M1, transient, re-added."""
    fake, make, state, schema, log = world
    c, m2, m1 = make("pb-c"), state.parent / "m2", state.parent / "m1"
    durable = dataclasses.replace(make("pb-a"))
    transient = dataclasses.replace(durable, persist="runtime-only")
    config.save(durable, m2)
    config.save(transient, m1)
    apply_(c, fake, state)
    apply_(durable, fake, m2)
    apply_(transient, fake, m1)
    tp = fake.named("stp1")  # a restart: the name from the block, no joins
    tp["owned"][TABLE] |= {"users": ["pb-a"], "joined": [], "created": "persisted"}
    tp["uses"] = {TABLE: ["pb-a"]}
    for proc in ("rdb1", "wdb1"):
        fake.named(proc)["owned"].clear()
    apply_(transient, fake, m1)
    order = [(durable, m2), (transient, m1)]
    for att, where in order if durable_leaves_first else order[::-1]:
        refused = detach_(c, fake, state)
        assert refused.outcome == "refused", where
        assert TABLE in tp["tables"]
        assert detach_(att, fake, where).outcome == "rolled_back"
    assert detach_(c, fake, state).outcome == "rolled_back"


def test_a_use_left_under_an_earlier_token_goes_with_the_attachment(world):  # noqa: F811
    """rdb1 was forgotten while it ran, so its ledger kept the first token's join. Added
    again, the attachment left under its new token only, and the creator never could."""
    fake, make, state, schema, log = world
    a, b = make("pb-a"), make("pb-b", runtime_only=True)
    apply_(a, fake, state)
    apply_(b, fake, state)
    rdb1 = fake.procs.pop(fake.named("rdb1")["port"])
    fake.refresh_discovery()
    fake.named("stp1")["subscribers"][TABLE] -= 1
    assert detach_(b, fake, state, forget=frozenset({"rdb1"})).outcome == "rolled_back"
    fake.add(rdb1)
    fake.refresh_discovery()
    fake.named("stp1")["subscribers"][TABLE] += 1
    apply_(b, fake, state)
    assert len(rdb1["owned"][TABLE]["joined"]) == 2
    assert detach_(b, fake, state).outcome == "rolled_back"
    assert rdb1["owned"][TABLE]["users"] == []
    assert detach_(a, fake, state).outcome == "rolled_back"


def test_a_use_whose_manifest_was_lost_says_how_to_get_out(world):  # noqa: F811
    fake, make, state, schema, log = world
    a, b = make("pb-a"), make("pb-b", runtime_only=True)
    apply_(a, fake, state)
    apply_(b, fake, state)
    Manifest.path_for("pb-b", state).unlink()
    apply_(b, fake, state)
    assert detach_(b, fake, state).outcome == "rolled_back"
    refused = detach_(a, fake, state)
    assert refused.outcome == "refused"
    assert "manifest was lost" in refused.blockers[0].action
    assert "a restart of stp1 forgets" in refused.blockers[0].action
    for proc in ("stp1", "rdb1", "wdb1"):  # as advised
        fake.named(proc)["owned"][TABLE] |= {"users": [], "joined": []}
    assert detach_(a, fake, state).outcome == "rolled_back"


def test_another_machines_block_is_not_called_edited(world):  # noqa: F811
    fake, make, state, schema, log = world
    a = make("pb-a")
    apply_(a, fake, state)
    text = block_text.outside(schema.read_text(), "pb-a")
    other = (TableSpec(SECOND, a.tables[0].columns, ()),)
    schema.write_text(text + persist.render("pb-a", "0" * 24, other))
    refused = detach_(a, fake, state)
    (said,) = [b for b in refused.blockers if b.component == "schema file"]
    assert "another machine's" in said.reason and "edited" not in said.reason
    assert "leave that block" in said.action and "take all of it out" not in said.action
    schema.write_text(text)  # as advised: removed on that machine
    apply_(a, fake, state)
    assert detach_(a, fake, state).outcome == "rolled_back"


def test_a_name_its_own_uses_block_put_there_holds_nothing_back(world, monkeypatch):  # noqa: F811
    fake, make, state, schema, log = world
    a = self_user(world, monkeypatch)
    assert detach_(a, fake, state).outcome == "rolled_back"
    assert TABLE not in fake.named("stp1")["tables"]


def test_a_name_another_machines_uses_block_put_there_is_theirs(world, monkeypatch):  # noqa: F811
    """After our +uses block went, M2 of the same name wrote its own, which a restart read."""
    fake, make, state, schema, log = world
    a = self_user(world, monkeypatch)
    apply_(a, fake, state)
    theirs = persist.render_uses("pb-a", "0" * 24, (TABLE,))
    schema.write_text(schema.read_text() + theirs)
    refused = detach_(a, fake, state)
    assert refused.outcome == "refused"
    assert "pb-a (of another machine)" in refused.blockers[0].reason


def test_a_cut_another_machines_block_took_the_place_of_is_finished(world, monkeypatch):  # noqa: F811
    """Killed after our +uses block was cut and before that was journalled; then M2 of the
    same name wrote its own there. It was read as ours, edited, and every add refused."""
    fake, make, state, schema, log = world
    a = self_user(world, monkeypatch)
    text = block_text.outside(schema.read_text(), "pb-a+uses")
    schema.write_text(text + (theirs := persist.render_uses("pb-a", "0" * 24, (TABLE,))))
    assert apply_(a, fake, state).state == "applied"
    assert schema.read_text() == text + theirs
    assert verify.verify(a, fake, state, ROOT).ok


def test_a_block_never_written_is_not_settled_by_another_machines(world, monkeypatch):  # noqa: F811
    """Killed before our block went in; M2 of the same name then wrote its own. Nothing could
    settle ours, and neither add nor remove got past it."""
    fake, make, state, schema, log = world
    a = make("pb-a")
    with monkeypatch.context() as mp:
        mp.setattr(persist, "write", lambda *x: (_ for _ in ()).throw(KeyboardInterrupt))
        with pytest.raises(KeyboardInterrupt):
            apply_(a, fake, state)
    theirs = persist.render("pb-a", "0" * 24, (TableSpec(SECOND, a.tables[0].columns, ()),))
    schema.write_text(text := schema.read_text() + theirs)
    with pytest.raises(AttachmentError, match="add it under another name"):
        apply_(a, fake, state)
    assert detach_(a, fake, state).outcome == "rolled_back"
    assert schema.read_text() == text


@pytest.mark.parametrize("uses", [False, True])
def test_a_block_an_older_uqs_worded_differently_follows_the_files_own_edits(  # noqa: F811
    world,  # noqa: F811
    monkeypatch,
    uses,
):
    """Rendered again it did not match, so the add that remove advised failed with "already
    holds a different block", and nothing got the attachment out."""
    fake, make, state, schema, log = world
    if uses:
        apply_(make("pb-t"), fake, state)
    a = make("pb-a")
    with monkeypatch.context() as mp:
        mp.setattr(persist, "_CREATED_BY", "/ Added by an older uqs.")
        mp.setattr(persist, "_USES_REMOVED_BY", "/ attachment created.")
        apply_(a, fake, state)
    schema.write_text("quote:([] time:`timestamp$())\n" + schema.read_text())
    refused = detach_(a, fake, state)
    assert refused.outcome == "refused"
    assert "add pb-a --no-start`" in refused.blockers[0].action
    assert "start nothing before the detach" in refused.blockers[0].action
    before = schema.read_text()
    assert apply_(a, fake, state).state == "applied" and schema.read_text() == before
    assert verify.verify(a, fake, state, ROOT).ok
    assert detach_(a, fake, state).outcome == "rolled_back"


def test_a_block_with_one_tables_lines_taken_out_is_edited(world):  # noqa: F811
    """What is left renders as a block for the other table, and was taken for one."""
    fake, make, state, schema, log = world
    a = two_tables(make("pb-a"), state)
    apply_(a, fake, state)
    token = Manifest.load("pb-a", state).token
    whole = persist.render("pb-a", token, a.tables)
    cut = persist.render("pb-a", token, a.tables[1:])
    assert whole in schema.read_text()
    schema.write_text(schema.read_text().replace(whole, cut))
    with pytest.raises(AttachmentError, match="already holds a different uqs-attach block"):
        apply_(a, fake, state)
    refused = detach_(a, fake, state)
    assert refused.outcome == "refused" and "was edited" in refused.blockers[0].reason


def test_a_detach_stopped_at_a_uses_block_gives_one_instruction(world):  # noqa: F811
    fake, make, state, schema, log = world
    apply_(make("pb-t"), fake, state)
    a = make("pb-a")
    apply_(a, fake, state)
    fake.publish(TABLE)
    schema.write_text("quote:([] time:`timestamp$())\n" + schema.read_text())
    with pytest.raises(AttachmentError) as stopped:
        detach_(a, fake, state)
    said = str(stopped.value)
    assert "add pb-a --no-start`" in said and "start nothing before the detach" in said
    assert "Make the stack readable" not in said
    apply_(a, fake, state)
    assert detach_(a, fake, state).outcome == "detached"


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
    for table in (TABLE, SECOND) if not published else (TABLE,):
        # discovery lost it but the tickerplant still sends to it: it runs, and is not forgotten
        running = detach_(b, fake, state, forget=gone)
        assert running.outcome == "refused"
        assert f"sends {table} to 2 subscriber(s), and 1" in running.blockers[-1].reason
        fake.named("stp1")["subscribers"][table] -= 1
    fake.named("stp1")["subscribers"][SECOND] = 1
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


def test_a_chained_tickerplant_accounts_for_its_subscription(world):  # noqa: F811
    """sctp1 takes every table from stp1, so with one --forget-consumer was always refused."""
    fake, make, state, schema, log = world
    a, b = make("pb-a"), make("pb-b", runtime_only=True)
    apply_(a, fake, state)
    apply_(b, fake, state)
    sid = str(fake.stack_id)
    kind = "segmentedchainedtickerplant"
    fake.add(probe("sctp1", kind, fake.stack_id + 9, sid, tables=[TABLE], published=[TABLE]))
    del fake.procs[fake.named("rdb1")["port"]]
    fake.refresh_discovery()
    fake.named("stp1")["subscribers"][TABLE] = 3  # wdb1, sctp1, and rdb1 which still runs
    refused = detach_(b, fake, state, forget=frozenset({"rdb1"}))
    assert refused.outcome == "refused"
    assert "3 subscriber(s), and 2 are accounted for (wdb1, sctp1)" in refused.blockers[0].reason
    fake.named("stp1")["subscribers"][TABLE] = 2
    # sctp1's subscription is filtered, so the second handle is not its own but rdb1's
    fake.named("stp1")["filtered"][TABLE] = 1
    assert detach_(b, fake, state, forget=frozenset({"rdb1"})).outcome == "refused"
    fake.named("stp1")["filtered"].clear()
    assert detach_(b, fake, state, forget=frozenset({"rdb1"})).outcome == "rolled_back"


def test_only_a_consumer_can_be_forgotten(world):  # noqa: F811
    """`schema-file` is the process name on the shared +uses block's step: it was accepted."""
    fake, make, state, schema, log = world
    a, b = make("pb-a"), make("pb-b")
    apply_(a, fake, state)
    apply_(b, fake, state)
    with pytest.raises(AttachmentError, match="schema-file.*nothing to forget"):
        detach_(b, fake, state, forget=frozenset({"schema-file"}))


# --------------------------------------------- a replacement


@pytest.mark.parametrize("given", [{"user": "other"}, {"repin_storage": True}])
def test_a_replacement_keeps_the_live_schema_opt_in(world, given):  # noqa: F811
    """It was reset, and not among the changes the replacement listed."""
    fake, make, state, schema, log = world
    config.save(dataclasses.replace(make("pb-a"), live_schema=True), state)
    assert replaced("pb-a", state, **given).live_schema
