"""A table's declared TorQ sort rule through attach, verify and detach (#1517).

The stack here sorts by default on `securityId`, a column the attached table
does not have - the case that made SORT_CONFIG a dead end. The table declares
its own rule (`sorting[...]` beside it in tables.q); these tests hold the
lifecycle to the issue: planned and shown without a change, written only as
declared rows into a file left otherwise byte for byte as it was, live on every
process that sorts before the publisher may start, and taken out again only
while exactly as written and needed by nobody else.

The stack is scripted (attach_support.FakeStack); the sort.csv is a real file.
test_attach_sorting_q.py runs the same rows through TorQ's own sort code.
"""

from __future__ import annotations

import dataclasses
import stat
from pathlib import Path

import pytest
from attach_support import LEDGER_Q, FakeStack, ListedHosts, make_bundle

from uqs.attach import apply as applying
from uqs.attach import (
    config,
    facts,
    jobs,
    plan,
    resolution,
    service,
    sort_file,
    sort_pending,
    sorting,
    verify,
    workflow,
)
from uqs.attach import detach as detaching
from uqs.attach.config import AttachmentError, Storage
from uqs.attach.manifest import Manifest, Op
from uqs.attach.preflight import Host
from uqs.attach.schema import SchemaError, TableSpec, check_sorting, parse_sorting
from uqs.paths import repo_root
from uqs.stack import bundle_additions, bundles

ROOT = repo_root()
TABLE = "piggybank_general_ledger"
DECLARED = f"sorting[`{TABLE};`sym`time!`p`]"
ORIGINAL = "tabname,att,column,sort\ndefault,p,securityId,1\ndefault,,time,1\nquote,g,sym,0\n"
LOCAL = Host(lambda h, p: False, ("localhost",))


class Publisher:
    def __init__(self) -> None:
        self.on, self.started = False, 0

    def running(self, att) -> bool:
        return self.on

    def start(self, att) -> None:
        self.on, self.started = True, self.started + 1

    def stop(self, att) -> None:
        self.on = False


@pytest.fixture(autouse=True)
def no_real_ports(monkeypatch):
    monkeypatch.setattr(facts, "_tcp_open", lambda host, port: False)


@pytest.fixture
def world(tmp_path: Path):
    csv = tmp_path / "appconfig" / "sort.csv"
    csv.parent.mkdir()
    csv.write_text(ORIGINAL)
    csv.chmod(0o640)
    fake = FakeStack(6000)
    fake.use_sort_file(csv, sort_process=True)
    state = tmp_path / "attachments"
    for name in ("tplogs", "wdb", "hdb"):  # empty: the evidence that nothing was published
        (tmp_path / name).mkdir()
    storage = Storage(str(tmp_path / "tplogs"), "", str(tmp_path / "wdb"), str(tmp_path / "hdb"))
    fake.named("stp1")["tplogdir"] = str(tmp_path / "tplogs")
    fake.named("wdb1")["savedir"] = f":{tmp_path / 'wdb'}"
    fake.named("wdb1")["hdbdir"] = f":{tmp_path / 'hdb'}"

    def make(
        name: str = "pb-uat", tables_q: str = LEDGER_Q + "\n" + DECLARED, folder="b", table=TABLE
    ):
        bundle = make_bundle(tmp_path / folder, tables_q, table)
        att = service.create(
            name, "pb_general_ledger", bundle, 6000, ROOT, runtime_only=True, storage=storage
        )
        config.save(att, state)
        return att

    return fake, make, state, csv


def apply_(att, fake, state, **kw):
    return applying.apply(att, fake, ROOT, state_dir=state, **kw)


def detach_(att, fake, state, **kw):
    return detaching.detach(att, fake, Publisher(), host=LOCAL, state_dir=state, **kw)


def live(fake: FakeStack, proc: str, table: str = TABLE) -> list[tuple]:
    return [
        (r["att"], r["col"], r["sort"])
        for r in fake.named(proc)["sortrows"]
        if r["tabname"] == table
    ]


def codes(p: plan.Plan, level: str = "blocker") -> set[str]:
    return {f.code for f in p.findings if f.level == level}


# ----------------------------------------------------------------- the declaration


def test_a_sorting_line_reads_as_columns_in_order_with_their_attributes():
    assert parse_sorting(DECLARED) == (TABLE, (("sym", "p"), ("time", "")))
    assert parse_sorting(".qetl.plant.sorting[`t;(enlist `time)!enlist `];") == (
        "t",
        (("time", ""),),
    )
    assert parse_sorting("t:([] time:`timestamp$())") is None
    with pytest.raises(SchemaError, match="one attribute per column"):
        parse_sorting("sorting[`t;`sym`time!`p]")


@pytest.mark.parametrize(
    ("rule", "why"),
    [
        ((("securityId", "p"),), "is not one of the table's columns"),
        ((("ladder", ""),), "holds a list per row"),
        ((("sym", "x"),), "is not one TorQ's sort.csv takes"),
        ((("time", ""), ("sym", "p")), "only holds on the first sort column"),
        ((("sym", "p"), ("sym", "")), "is named twice"),
    ],
)
def test_an_invalid_declaration_is_refused(rule, why):
    spec = TableSpec(TABLE, (("time", "p"), ("sym", "s"), ("ladder", "F")), rule)
    with pytest.raises(SchemaError, match=why):
        check_sorting(spec)


def test_an_invalid_declaration_is_refused_before_the_stack_is_asked_anything(world):
    fake, make, state, csv = world
    with pytest.raises(AttachmentError, match="sort column securityId is not one of"):
        make(tables_q=LEDGER_Q + f"\nsorting[`{TABLE};(enlist `securityId)!enlist `p]")
    assert fake.calls == [] and csv.read_text() == ORIGINAL


def test_a_bundle_takes_a_sorting_line_only_for_a_table_it_defines(tmp_path):
    good = bundles.read_bundle(make_bundle(tmp_path / "a", LEDGER_Q + "\n" + DECLARED))
    lines, tables = bundle_additions.table_lines(good, set())
    assert tables == [TABLE] and lines[-1] == ".qetl.plant." + DECLARED
    bad = bundles.read_bundle(make_bundle(tmp_path / "b", LEDGER_Q + "\nsorting[`other;`x!`]"))
    with pytest.raises(bundles.BundleError, match="sorting\\[\\] for other"):
        bundle_additions.table_lines(bad, set())


@pytest.mark.parametrize(
    "spaced", [f"sorting[`{TABLE} ;`sym`time!`p`]", f"sorting [`{TABLE};`x!`]"]
)
def test_a_sorting_line_install_refuses_is_refused_by_attach_too(tmp_path, spaced):
    """A spelling q accepts and the sorting reader does not was dropped by attach, with the
    declared sort rule, while install refused the same tables.q."""
    folder = make_bundle(tmp_path / "pb", LEDGER_Q + "\n" + spaced)
    with pytest.raises(AttachmentError, match="expected `name:\\(\\[\\]...\\)`"):
        jobs.from_bundle("pb_general_ledger", folder)


def test_the_declaration_is_saved_with_the_attachment(world):
    fake, make, state, csv = world
    att = make()
    assert att.table(TABLE).sort == (("sym", "p"), ("time", ""))
    assert config.load("pb-uat", state).table(TABLE).sort == att.table(TABLE).sort


# ------------------------------------------------------------------------ plan


def test_without_a_declaration_the_incompatible_default_is_still_a_blocker(world):
    fake, make, state, csv = world
    fake.named("wdb1")["sortrows"] = [
        {"tabname": "default", "att": "p", "col": "securityId", "sort": True}
    ]
    p = plan.build(make(tables_q=LEDGER_Q), fake, ROOT)
    assert "SORT_CONFIG" in codes(p) and not p.ok and p.sort_changes == []


def test_a_missing_rule_is_planned_as_an_addition_read_by_every_process_that_sorts(world):
    fake, make, state, csv = world
    p = plan.build(make(), fake, ROOT)
    assert p.ok, [f for f in p.findings if f.level == "blocker"]
    assert "SORT_CONFIG" not in codes(p) and "SORT_RULES_ADD" in codes(p, "info")
    (change,) = p.as_dict()["sorting"]
    assert change == {
        "table": TABLE,
        "file": str(csv),
        "status": "add",
        "declared": [["p", "sym", True], ["", "time", True]],
        "existing": [],
        "processes": ["rdb1", "wdb1", "sort1"],
        "reload": ["rdb1", "wdb1", "sort1"],
        "sha": sort_file.sha(ORIGINAL),
    }
    assert any(c["process"] == "sort.csv" and "add 2" in c["action"] for c in p.changes())


def test_planning_changes_nothing(world):
    """`--dry-run` is the plan: no write to the file, no manifest, no reload."""
    fake, make, state, csv = world
    before = (csv.read_bytes(), csv.stat().st_mtime_ns)
    plan.build(make(), fake, ROOT)
    assert (csv.read_bytes(), csv.stat().st_mtime_ns) == before
    assert fake.ops() == {"probe"} and not Manifest.exists("pb-uat", state)
    assert live(fake, "wdb1") == [] and live(fake, "sort1") == []


def test_an_existing_compatible_rule_is_reused_and_nothing_is_written(world):
    fake, make, state, csv = world
    csv.write_text(ORIGINAL + f"{TABLE},p,sym,1\n{TABLE},,time,1\n")
    fake.use_sort_file(csv)
    fake._load_sort(fake.named("sort1"))
    att = make()
    p = plan.build(att, fake, ROOT)
    assert p.ok and p.sort_changes[0].status == "present" and p.sort_changes[0].reload == []
    text = csv.read_bytes()
    apply_(att, fake, state)
    assert csv.read_bytes() == text and "sort_reload" not in fake.ops()
    op = Manifest.load("pb-uat", state).find("sort_rows", str(csv), TABLE)
    assert op is not None and op.ownership == "existing"


def test_a_conflicting_rule_is_a_blocker_and_nothing_is_touched(world):
    fake, make, state, csv = world
    csv.write_text(ORIGINAL + f"{TABLE},p,account,1\n")
    fake.use_sort_file(csv)
    att = make()
    p = plan.build(att, fake, ROOT)
    assert "SORT_CONFLICT" in codes(p)
    with pytest.raises(applying.ApplyRefused, match="SORT_CONFLICT"):
        apply_(att, fake, state)
    assert csv.read_text() == ORIGINAL + f"{TABLE},p,account,1\n"
    assert "sort_reload" not in fake.ops()


def test_a_conflicting_live_rule_set_by_hand_is_a_blocker(world):
    fake, make, state, csv = world
    fake.named("sort1")["sortrows"].append(
        {"tabname": TABLE, "att": "", "col": "account", "sort": True}
    )
    assert "SORT_CONFLICT" in codes(plan.build(make(), fake, ROOT))


def test_live_rules_that_differ_from_the_file_for_other_tables_block_the_reload(world):
    """A reload reads the whole file: it would also apply someone else's edit."""
    fake, make, state, csv = world
    csv.write_text(ORIGINAL + "trade,g,sym,0\n")
    p = plan.build(make(), fake, ROOT)
    assert "SORT_DRIFT" in codes(p)
    assert {f.component for f in p.findings if f.code == "SORT_DRIFT"} == {"rdb1", "wdb1", "sort1"}


def test_a_running_process_that_cannot_be_reloaded_is_a_blocker_naming_the_manual_step(
    world, monkeypatch
):
    fake, make, state, csv = world
    fake.down.add(6006)
    monkeypatch.setattr(facts, "_tcp_open", lambda host, port: port == 6006)  # up, not answering
    p = plan.build(make(), fake, ROOT)
    found = [f for f in p.findings if f.code == "SORT_RELOAD_UNAVAILABLE"]
    assert found and found[0].component == "sort1" and "by hand" in found[0].action


def test_a_sort_process_that_is_not_running_reads_the_file_when_it_starts(world):
    fake, make, state, csv = world
    fake.down.add(6006)
    att = make()
    p = plan.build(att, fake, ROOT)
    assert p.ok and "SORT_READER_STOPPED" in codes(p, "warning")
    assert [r.procname for r in p.sort_changes[0].reload] == ["rdb1", "wdb1"]
    apply_(att, fake, state)
    assert verify.verify(att, fake, state, ROOT).ok


def test_a_sort_process_on_a_second_host_is_asked_reloaded_and_verified_there(world):
    """Discovery lists sort1 on another machine than the wdb. Asked at the stack's
    host it read as not running: it was never reloaded, and the attachment verified
    while the process that sorts at end of day held no rule for the table (#2907)."""
    fake, make, state, csv = world
    fake.named("sort1")["host"] = "hostb.example.com"
    fake.refresh_discovery()
    ipc, att = ListedHosts(fake), make()
    p = plan.build(att, ipc, ROOT)
    assert "SORT_READER_STOPPED" not in codes(p, "warning")
    # its sort.csv is hostb's, not this machine's file of the same path: never edited from here
    assert "SORT_FILE" in codes(p) and csv.read_text() == ORIGINAL
    assert any(f"{csv} is on hostb.example.com" in f.message for f in p.findings)
    assert [r.procname for r in p.sort_changes[0].reload] == ["rdb1", "wdb1"]
    # once hostb's own process holds the rule (added there by hand), the attach goes ahead
    fake.named("sort1")["sortrows"] += [
        {"tabname": TABLE, "att": "p", "col": "sym", "sort": True},
        {"tabname": TABLE, "att": "", "col": "time", "sort": True},
    ]
    p = plan.build(att, ipc, ROOT)
    assert p.ok and "SORT_FILE_UNCHECKED" in codes(p, "warning")
    apply_(att, ipc, state)
    assert live(fake, "sort1") == [("p", "sym", True), ("", "time", True)]
    assert verify.verify(att, ipc, state, ROOT).ok
    assert {host for name, host, _ in ipc.asked if name == "sort1"} == {"hostb.example.com"}
    # and verify notices when THAT process loses the rule, which it could not ask before
    fake.named("sort1")["sortrows"] = [
        r for r in fake.named("sort1")["sortrows"] if r["tabname"] != TABLE
    ]
    failed = [c.name for c in verify.verify(att, ipc, state, ROOT).checks if not c.ok]
    assert failed == [
        f"sort1: {TABLE} is sorted by the declared rule, live",
        "sort.csv: no unaccepted SORT_FILE blocker",  # hostb's file is no longer vouched for
    ]


def test_detach_leaves_another_machines_file_of_the_same_path_alone(world):
    """Readers were matched by path only: sort1 on hostb, holding the rule from its own
    file, "did not reload" it away, and the rollback stayed partial on every retry. This
    machine is matched by name whatever its case (q's .z.h is lower-case)."""
    fake, make, state, csv = world
    fake.named("sort1")["host"] = "hostb.example.com"
    fake.named("rdb1")["host"] = "MyBox"
    fake.refresh_discovery()
    ipc, att = ListedHosts(fake), make()
    here = Host(lambda h, p: False, ("localhost", "mybox"))
    fake.named("sort1")["sortrows"] += [
        {"tabname": TABLE, "att": "p", "col": "sym", "sort": True},
        {"tabname": TABLE, "att": "", "col": "time", "sort": True},
    ]
    theirs = list(fake.named("sort1")["sortrows"])
    apply_(att, ipc, state, facts=facts.Facts(host=here))
    reload = ipc.asked.copy()
    result = detaching.detach(att, ipc, Publisher(), host=here, state_dir=state)
    assert result.outcome == "rolled_back" and csv.read_text() == ORIGINAL
    assert live(fake, "rdb1") == live(fake, "wdb1") == []
    asked = ipc.asked[len(reload) :]
    assert sorted(p for p, _, op in asked if op == "sort_reload") == ["rdb1", "wdb1"]
    assert fake.named("sort1")["sortrows"] == theirs


def test_rows_already_in_place_do_not_set_the_hash_the_next_table_starts_from(world):
    """The first table's rows went in, then a reload failed; sort.csv was edited to fix
    it. The rows recorded the hash of THAT write, so the second table's was refused as
    "changed since it was planned" on every re-run."""
    fake, make, state, csv = world
    att = make()
    second = TableSpec("ledger_two", att.tables[0].columns, att.tables[0].sort)
    att = dataclasses.replace(att, tables=(*att.tables, second))
    config.save(att, state)
    fake.named("wdb1")["reload_fails"] = "a bad row"
    with pytest.raises(applying.ApplyFailed, match="a bad row"):
        apply_(att, fake, state)
    del fake.named("wdb1")["reload_fails"]
    csv.write_text(csv.read_text() + "trade,p,sym,1\n")
    for proc in ("rdb1", "wdb1", "sort1"):
        fake._load_sort(fake.named(proc))
    assert apply_(att, fake, state).state == "applied"
    assert live(fake, "wdb1", "ledger_two") == [("p", "sym", True), ("", "time", True)]


def test_a_sort_process_beside_the_tickerplant_on_another_host_leaves_the_local_file_local(world):
    """sort1 and stp1 on hostb, rdb1 and wdb1 here: only sort1's file is another machine's.
    Judged by the tickerplant's host, the local readers' file read as remote and was refused."""
    fake, make, state, csv = world
    for proc in ("sort1", "stp1"):
        fake.named(proc)["host"] = "hostb.example.com"
    fake.refresh_discovery()
    p = plan.build(make(), ListedHosts(fake), ROOT)
    by = {tuple(r.procname for r in c.readers): c for c in p.sort_changes}
    assert by[("rdb1", "wdb1")].status == "add", "this machine's file is planned as an edit"
    assert by[("sort1",)].status == "unchecked"
    assert any(f"{csv} is on hostb.example.com" in f.message for f in p.findings)


def test_a_file_on_another_machine_cannot_be_written(world):
    fake, make, state, csv = world
    att = make()
    away = dataclasses.replace(att, stack=dataclasses.replace(att.stack, host="far.invalid"))
    p = plan.build(away, fake, ROOT)
    assert "SORT_FILE" in codes(p)
    assert any("can only be edited from that machine" in f.message for f in p.findings)


def test_a_file_in_a_directory_this_user_cannot_write_is_refused_by_the_plan(world):
    """#2910: the rows go in by writing a new file beside sort.csv and renaming it
    over, so a writable file in a read-only directory is the plan's blocker, not a
    failure after the tickerplant and consumers were changed."""
    fake, make, state, csv = world
    att = make()
    csv.chmod(0o660)
    csv.parent.chmod(0o555)
    try:
        p = plan.build(att, fake, ROOT)
        with pytest.raises(applying.ApplyRefused, match="SORT_FILE"):
            apply_(att, fake, state)
    finally:
        csv.parent.chmod(0o755)
    (refused,) = [f for f in p.findings if f.code == "SORT_FILE"]
    assert refused.level == "blocker" and refused.message == (
        f"{csv.parent} is not writable by this user, and {csv} is replaced by writing a "
        "new file there and renaming it over the old one"
    )
    assert "stp_register" not in fake.ops() and csv.read_text() == ORIGINAL


def test_a_parted_writedown_needs_a_p_column(world):
    fake, make, state, csv = world
    fake.named("wdb1")["writedownmode"] = "partbyattr"
    p = plan.build(make(tables_q=LEDGER_Q + f"\nsorting[`{TABLE};`sym`time!`g`]"), fake, ROOT)
    assert "SORT_DECLARATION" in codes(p)


# ----------------------------------------------------------------------- apply


def test_apply_adds_only_the_declared_rows_keeps_the_file_and_makes_them_live(world):
    fake, make, state, csv = world
    att = make()
    result = apply_(att, fake, state)
    assert result.state == "applied"
    assert csv.read_text() == ORIGINAL + f"{TABLE},p,sym,1\n{TABLE},,time,1\n"
    assert stat.S_IMODE(csv.stat().st_mode) == 0o640, "the file's permissions are kept"
    want = [("p", "sym", True), ("", "time", True)]
    assert live(fake, "wdb1") == want and live(fake, "sort1") == want
    op = Manifest.load("pb-uat", state).find("sort_rows", str(csv), TABLE)
    assert op is not None and op.ownership == "created" and op.status == "done"
    assert Path(op.post["backup"]).read_text() == ORIGINAL, "a copy was kept before the write"
    assert op.post["run"] == f"{TABLE},p,sym,1\n{TABLE},,time,1\n"
    assert verify.verify(att, fake, state, ROOT).ok


def test_the_rows_follow_the_files_column_order_and_line_endings(world):
    fake, make, state, csv = world
    csv.write_bytes(b"tabname,column,att,sort\r\ndefault,sym,p,1")  # no final newline either
    fake.use_sort_file(csv, sort_process=False)
    fake._load_sort(fake.named("sort1"))
    apply_(make(), fake, state)
    assert csv.read_bytes() == (
        b"tabname,column,att,sort\r\ndefault,sym,p,1\r\n"
        + f"{TABLE},sym,p,1\r\n{TABLE},time,,1\r\n".encode()
    )


def test_applying_again_adds_no_duplicate_rows(world):
    fake, make, state, csv = world
    att = make()
    apply_(att, fake, state)
    text = csv.read_text()
    fake.calls.clear()
    again = apply_(att, fake, state)
    assert csv.read_text() == text and again.mutations() == 0
    assert "sort_reload" not in fake.ops()


def test_a_file_changed_since_the_confirmed_plan_is_refused_before_anything_changes(world):
    fake, make, state, csv = world
    att = make()
    shown = plan.build(att, fake, ROOT)
    with csv.open("a") as fh:  # the operator edits it after looking at the plan
        fh.write("trade,g,sym,0\n")
    fake.use_sort_file(csv, sort_process=False)
    fake._load_sort(fake.named("sort1"))
    edited = csv.read_text()
    with pytest.raises(AttachmentError, match="changed since the plan you confirmed"):
        apply_(att, fake, state, expected_sort={c.path: c.sha for c in shown.sort_changes})
    assert csv.read_text() == edited and "stp_register" not in fake.ops()


def test_a_file_changed_between_planning_and_writing_is_refused(world, monkeypatch):
    """Apply's own plan read the file; someone appends to it before the write."""
    fake, make, state, csv = world
    real = sorting.read

    def racing(path: Path) -> sort_file.SortFile:
        found = real(path)
        path.write_text(found.text + "trade,g,sym,0\n")
        return found

    att = make()
    monkeypatch.setattr(sorting, "read", racing)  # what apply_change reads just before writing
    with pytest.raises(applying.ApplyFailed, match="changed since it was planned"):
        apply_(att, fake, state)
    assert TABLE not in csv.read_text(), "nothing of ours was written"
    op = Manifest.load("pb-uat", state).find("sort_rows", str(csv), TABLE)
    assert op is not None and op.status == "failed"


def test_rows_another_attachment_added_while_one_waited_for_the_file_are_kept(world, monkeypatch):
    """#2909: the file is shared by every attachment on the stack, and the lock
    on an attachment is one per name. B's whole apply lands before A takes the
    file's own lock: A's compare then sees B's rows and refuses, instead of
    replacing the file with its own text built from the bytes before them."""
    from contextlib import contextmanager

    fake, make, state, csv = world
    other = "piggybank_other_ledger"
    a = make()
    b = make(
        "pb-b", LEDGER_Q.replace(TABLE, other) + "\n" + DECLARED.replace(TABLE, other), "b2", other
    )
    real, fired = sort_file.file_locked, []

    @contextmanager
    def b_first(path):
        if not fired:
            fired.append("B")  # before B's apply, whose own write comes through here too
            fired.append(apply_(b, fake, state).state)
        with real(path):
            yield

    monkeypatch.setattr(sort_file, "file_locked", b_first)
    with pytest.raises(applying.ApplyFailed, match="changed since it was planned"):
        apply_(a, fake, state)
    monkeypatch.setattr(sort_file, "file_locked", real)
    assert fired == ["B", "applied"]
    assert f"{other},p,sym,1\n" in csv.read_text(), "B's rows are kept"
    assert TABLE + "," not in csv.read_text()
    assert live(fake, "wdb1", other) == [("p", "sym", True), ("", "time", True)]


def test_a_failed_reload_leaves_the_publisher_stopped_and_a_rerun_finishes(world):
    fake, make, state, csv = world
    att = make()
    fake.named("sort1")["reload_fails"] = "failed to open sort.csv"
    publisher = Publisher()
    shown = plan.build(att, fake, ROOT)
    resolved = resolution.Resolved(att, "new", config.directory("pb-uat", state))
    out = workflow.execute(resolved, shown, fake, ROOT, publisher, state_dir=state)
    assert not out.ok and [s.name for s in out.stages] == ["save", "apply"]
    assert "a file alone is not configuration" in out.stages[-1].detail
    assert publisher.started == 0 and not publisher.on
    m = Manifest.load("pb-uat", state)
    assert m.state == "partial"
    op = m.find("sort_rows", str(csv), TABLE)
    assert op is not None and op.ownership == "created" and "not live on sort1" in op.note
    assert "stp_register" not in fake.ops(), "nothing after the sort rules was started"

    del fake.named("sort1")["reload_fails"]
    out = workflow.execute(resolved, plan.build(att, fake, ROOT), fake, ROOT, publisher,
                           state_dir=state)  # fmt: skip
    assert out.ok and publisher.started == 1
    assert csv.read_text().count(f"{TABLE},p,sym,1") == 1, "the retry did not write twice"


def test_verify_fails_when_a_process_lost_the_live_rule(world):
    fake, make, state, csv = world
    att = make()
    apply_(att, fake, state)
    assert verify.verify(att, fake, state, ROOT).ok
    fake.named("sort1")["sortrows"] = [r for r in fake.named("sort1")["sortrows"]
                                       if r["tabname"] != TABLE]  # fmt: skip  # a restart, say
    result = verify.verify(att, fake, state, ROOT)
    failed = [c.name for c in result.checks if not c.ok]
    assert failed == [f"sort1: {TABLE} is sorted by the declared rule, live"]
    assert result.state == "applied", "the start gate closes again"


# ---------------------------------------------------------------------- detach


def test_detach_removes_exactly_the_rows_it_added_and_reloads(world):
    fake, make, state, csv = world
    att = make()
    apply_(att, fake, state)
    with csv.open("a") as fh:  # an unrelated operator edit after attaching is kept
        fh.write("trade,g,sym,0\n")
    for name in ("rdb1", "wdb1", "sort1"):
        fake._load_sort(fake.named(name))
    result = detach_(att, fake, state)
    assert result.outcome == "rolled_back", result.blockers
    assert csv.read_text() == ORIGINAL + "trade,g,sym,0\n"
    assert live(fake, "wdb1") == [] and live(fake, "sort1") == []
    assert stat.S_IMODE(csv.stat().st_mode) == 0o640
    op = Manifest.load("pb-uat", state).find("sort_rows", str(csv), TABLE)
    assert op is not None and op.status == "reverted"


def test_detach_leaves_a_reused_rule_in_place(world):
    fake, make, state, csv = world
    csv.write_text(ORIGINAL + f"{TABLE},p,sym,1\n{TABLE},,time,1\n")
    for name in ("rdb1", "wdb1", "sort1"):
        fake._load_sort(fake.named(name))
    att = make()
    apply_(att, fake, state)
    text = csv.read_text()
    assert detach_(att, fake, state).outcome == "rolled_back"
    assert csv.read_text() == text and live(fake, "wdb1") == [
        ("p", "sym", True),
        ("", "time", True),
    ]


def test_detach_refuses_rows_an_operator_modified(world):
    fake, make, state, csv = world
    att = make()
    apply_(att, fake, state)
    csv.write_text(csv.read_text().replace(f"{TABLE},,time,1", f"{TABLE},,time,0"))
    for name in ("rdb1", "wdb1", "sort1"):
        fake._load_sort(fake.named(name))
    edited = csv.read_text()
    result = detach_(att, fake, state)
    assert result.outcome == "refused"
    assert any("an operator changed them" in b.reason for b in result.blockers)
    assert csv.read_text() == edited


def test_detach_refuses_when_the_operator_added_rows_for_the_table(world):
    fake, make, state, csv = world
    att = make()
    apply_(att, fake, state)
    with csv.open("a") as fh:
        fh.write(f"{TABLE},g,account,0\n")
    for name in ("rdb1", "wdb1", "sort1"):
        fake._load_sort(fake.named(name))
    result = detach_(att, fake, state)
    assert result.outcome == "refused"
    assert any("besides the ones this attachment added" in b.reason for b in result.blockers)


def test_detach_hands_rows_another_attachment_relies_on_to_it(world):
    """Two attachments that share a sorted table could refuse each other's removal for
    good: one owned the sort.csv rows, the other the plant's tables, each used by the
    other. The creator's detach keeps the rows and hands them over; the user, now their
    owner, removes them when it is the last."""
    fake, make, state, csv = world
    att = make()
    apply_(att, fake, state)
    other = Manifest(
        "other-att", "tok", state="verified", path=Manifest.path_for("other-att", state)
    )
    other.operations.append(Op(1, "sort_rows", str(csv), TABLE, "done", "existing"))
    other.save()
    other_att = make("other-att", folder="b2")
    config.save(other_att, state)
    text = csv.read_text()
    result = detach_(att, fake, state)
    assert result.outcome == "rolled_back"
    assert csv.read_text() == text, "the rows stay: the other attachment still sorts by them"
    mine = Manifest.load("pb-uat", state).find("sort_rows", str(csv), TABLE)
    assert mine is not None and mine.status == "retained"
    theirs = Manifest.load("other-att", state).find("sort_rows", str(csv), TABLE)
    assert theirs is not None and theirs.ownership == "created" and theirs.post == mine.post
    assert detach_(other_att, fake, state).outcome == "rolled_back"
    assert csv.read_text() == ORIGINAL and live(fake, "sort1") == []


def test_the_heir_is_judged_again_under_its_lock_and_another_is_chosen(world, monkeypatch):
    """An heir detached between the choice and its lock must not be handed rows nobody removes."""
    from uqs.attach import sort_handover

    fake, make, state, csv = world
    att = make()
    apply_(att, fake, state)
    for name, manifest_state in (("a-gone", "rolled_back"), ("z-user", "verified")):
        other = Manifest(name, "tok", state=manifest_state, path=Manifest.path_for(name, state))
        other.operations.append(Op(1, "sort_rows", str(csv), TABLE, "done", "existing"))
        other.save()
        config.save(make(name, folder=f"b-{name}"), state)
    monkeypatch.setattr(sort_handover, "heirs", lambda *a: ["a-gone", "z-user"])
    assert detach_(att, fake, state).outcome == "rolled_back"
    assert Manifest.load("a-gone", state).operations[0].ownership == "existing"
    assert Manifest.load("z-user", state).operations[0].ownership == "created"


def test_a_busy_heir_stops_the_detach_rather_than_losing_its_rows(world):
    fake, make, state, csv = world
    att = make()
    apply_(att, fake, state)
    other = Manifest("busy", "tok", state="verified", path=Manifest.path_for("busy", state))
    other.operations.append(Op(1, "sort_rows", str(csv), TABLE, "done", "existing"))
    other.save()
    config.save(make("busy", folder="b-busy"), state)
    text = csv.read_text()
    with config.locked("busy", state), pytest.raises(AttachmentError, match="cannot take them now"):
        detach_(att, fake, state)
    assert csv.read_text() == text
    assert Manifest.load("busy", state).operations[0].ownership == "existing"


def test_a_failed_reload_during_detach_is_partial_and_a_retry_finishes(world):
    fake, make, state, csv = world
    att = make()
    apply_(att, fake, state)
    fake.named("sort1")["reload_fails"] = "disk unreadable"
    with pytest.raises(AttachmentError, match="rollback stopped"):
        detach_(att, fake, state)
    m = Manifest.load("pb-uat", state)
    assert m.state == "rollback_partial"
    op = m.find("sort_rows", str(csv), TABLE)
    assert op is not None and op.status == "done" and op.post["removed"]
    assert csv.read_text() == ORIGINAL, "the file is reverted, the live state is not yet"
    del fake.named("sort1")["reload_fails"]
    assert detach_(att, fake, state).outcome == "rolled_back"
    assert csv.read_text() == ORIGINAL and live(fake, "sort1") == []


def test_a_write_whose_outcome_was_lost_is_settled_by_the_files_hash(world):
    fake, make, state, csv = world
    att = make()
    apply_(att, fake, state)
    m = Manifest.load("pb-uat", state)
    op = m.find("sort_rows", str(csv), TABLE)
    assert op is not None
    op.status, op.ownership, op.post = "pending", "", {}  # as if the connection dropped mid-write
    m.save()
    assert detach_(att, fake, state).outcome == "rolled_back"
    assert csv.read_text() == ORIGINAL


def test_a_lost_write_settled_by_applying_again_can_still_be_detached(world):
    fake, make, state, csv = world
    att = make()
    apply_(att, fake, state)
    m = Manifest.load("pb-uat", state)
    op = m.find("sort_rows", str(csv), TABLE)
    assert op is not None
    op.status, op.ownership, op.post = "pending", "", {}  # as if the connection dropped mid-write
    m.save()
    apply_(att, fake, state)
    op = Manifest.load("pb-uat", state).find("sort_rows", str(csv), TABLE)
    assert op is not None and (op.status, op.ownership) == ("done", "created")
    assert detach_(att, fake, state).outcome == "rolled_back"
    assert csv.read_text() == ORIGINAL


def test_a_lost_write_another_edit_followed_is_refused_by_apply_as_by_detach(world):
    """ATTACH3-12 (#3343): a file hash that is neither before nor after the lost write
    was "unknown, remove by hand" to detach but "not this attachment's write" - EXISTING,
    never removed - to apply's re-run. Both refuse it now."""
    fake, make, state, csv = world
    att = make()
    apply_(att, fake, state)
    m = Manifest.load("pb-uat", state)
    op = m.find("sort_rows", str(csv), TABLE)
    assert op is not None
    op.status, op.ownership, op.post = "pending", "", {}  # as if the connection dropped mid-write
    m.save()
    csv.write_text(csv.read_text() + "othertable,p,sym,1\n")  # another edit lands after it
    for proc in ("rdb1", "wdb1", "sort1"):  # and is live, as the editor reloaded it
        fake.named(proc)["sortrows"].append(
            {"tabname": "othertable", "att": "p", "col": "sym", "sort": True}
        )
    with pytest.raises(AttachmentError, match="have an unknown outcome"):
        apply_(att, fake, state)
    op = Manifest.load("pb-uat", state).find("sort_rows", str(csv), TABLE)
    assert op is not None and (op.status, op.ownership) == ("pending", "")


def test_a_lost_write_and_its_retry_are_settled_by_one_rule():
    op = Op(1, "sort_rows", "/x/sort.csv", TABLE, "pending", "",
            pre={"sha": "before", "expected_sha": "after"})  # fmt: skip
    assert [sort_pending.lost_write(op, now) for now in ("after", "before", "other", "")] == [
        "created",
        "reverted",
        sort_pending.UNKNOWN,
        sort_pending.UNKNOWN,
    ]


def test_after_publication_the_rows_are_retained(world):
    fake, make, state, csv = world
    att = make()
    apply_(att, fake, state)
    fake.publish(TABLE)
    text = csv.read_text()
    result = detach_(att, fake, state)
    assert result.outcome == "detached" and csv.read_text() == text
    op = Manifest.load("pb-uat", state).find("sort_rows", str(csv), TABLE)
    assert op is not None and op.status == "retained"


def _added_trade_rows(tmp_path: Path, before: str) -> tuple[Path, dict]:
    csv = tmp_path / "sort.csv"
    csv.write_text(before)
    post = sort_file.add(
        csv, sort_file.sha(before), "trade", [("p", "sym", True)], tmp_path / "bak"
    )
    return csv, post


#: (line, what TorQ's `("SSSB";enlist",")0:` reads from it under KDB-X) (#2914)
AS_Q_READS = [
    ("a,,c,1", ("a", "", "c", True)),
    ("a,,c,t", ("a", "", "c", True)),
    ("a,,c,Y", ("a", "", "c", True)),
    ("a,,c, 1 ", ("a", "", "c", True)),
    ('a,,c,"1"', ("a", "", "c", True)),
    ("a,,c,true", ("a", "", "c", False)),
    ("a,,c,TRUE", ("a", "", "c", False)),
    ("a,,c,yes", ("a", "", "c", False)),
    ("a,,c,10", ("a", "", "c", False)),
    ("a,,c,", ("a", "", "c", False)),
    ('"trade",p,"sym",1', ("trade", "p", "sym", True)),
    ('" r ",p,c,1', ("r", "p", "c", True)),
    (' "r",p,c,1', ('"r"', "p", "c", True)),
    ('"v,w",,c,1', ("v,w", "", "c", True)),
    ('"a""c",p,c,1', ('a""c', "p", "c", True)),
    ('"x"y,p,c,1', ('x"y', "p", "c", True)),
    ('ab"c,p,c,1', ('ab"c', "p", "c", True)),
    ("s , p , c d ,1", ("s", "p", "c d", True)),
    ("t,,c", ("t", "", "c", False)),
    ("x", ("x", "", "", False)),
    ("u,,c,1,extra", ("u", "", "c", True)),
    ("", ("", "", "", False)),
]


@pytest.mark.parametrize(("line", "q_reads"), AS_Q_READS)
def test_a_row_is_read_as_torqs_loader_reads_it(tmp_path, line, q_reads):
    """#2914: read differently, a hand-written rule for another table was drift no
    reload could clear, and a short row a blocker on a file TorQ runs with.
    test_attach_sorting_q.py reads such a file with TorQ's own loader."""
    (rule,) = sort_file.parse(
        tmp_path / "sort.csv", f"{','.join(sort_file.HEADER)}\n{line}\n"
    ).rules
    assert (rule.table, rule.att, rule.column, rule.sort) == q_reads


def test_the_header_is_read_as_torqs_loader_reads_it(tmp_path):
    read = sort_file.parse(tmp_path / "sort.csv", '"tabname", att ,column,"sort"\na,p,c,1\n')
    assert read.header == sort_file.HEADER and read.rules[0].key == ("p", "c", True)


def test_rows_of_a_table_whose_name_ends_with_ours_are_not_ours(tmp_path):
    # `trade,p,sym,1` is also the tail of `fxtrade,p,sym,1`: only whole lines count (#1662)
    before = "tabname,att,column,sort\nfxtrade,p,sym,1\n"
    csv, post = _added_trade_rows(tmp_path, before)
    assert sort_file.removal_problems(post, "trade") == []
    sort_file.remove(post, "trade", tmp_path / "bak")
    assert csv.read_text() == before


def test_an_equivalent_respelling_of_our_row_is_refused_not_cut_from_another_row(tmp_path):
    # the parsed rules still agree, but the text we wrote survives only inside fxtrade's row
    csv, post = _added_trade_rows(tmp_path, "tabname,att,column,sort\nfxtrade,p,sym,1\n")
    csv.write_text(csv.read_text().replace("\ntrade,p,sym,1\n", "\ntrade,p,sym,true\n"))
    edited = csv.read_text()
    assert any("no longer in" in p for p in sort_file.removal_problems(post, "trade"))
    with pytest.raises(AttachmentError, match="an operator changed them"):
        sort_file.remove(post, "trade", tmp_path / "bak")
    assert csv.read_text() == edited


def test_an_unreadable_sibling_manifest_is_its_own_blocker_not_an_error(tmp_path):
    """ATTACH-10 (#3250): one sibling attachment's corrupt manifest raised out of
    the sort-row check, stopping every detach with advice about the stack."""
    for name in ("a", "b"):
        (tmp_path / name).mkdir()
        (tmp_path / name / "attachment.json").write_text("{}")
    (tmp_path / "b" / "manifest.json").write_text("{not json")
    users, unread = sorting._needed_elsewhere("a", "/stack/config/sort.csv", "t", tmp_path)
    assert users == []
    assert [name for name, _ in unread] == ["b"]
    assert "is not a readable manifest" in unread[0][1]


def test_verifying_a_remote_stack_does_not_read_a_local_file_at_its_sort_csv_path(tmp_path):
    """ATTACH-15 (#3250): verify read the file at the stack's sort.csv path on
    THIS machine - another file - and judged the remote stack by it."""
    from uqs.attach.topology import observe

    fake = FakeStack()
    table = "piggybank_general_ledger"
    for wdb in (fake.named("wdb1"), fake.named("rdb1")):  # both sort at end of day (#3373)
        wdb["cwd"] = str(tmp_path)
        wdb["sortrows"] = [*wdb["sortrows"],
                           {"tabname": table, "att": "p", "col": "sym", "sort": True},
                           {"tabname": table, "att": "", "col": "time", "sort": True}]  # fmt: skip
    (tmp_path / "config").mkdir()
    (tmp_path / "config" / "sort.csv").write_text("tabname,att,column,sort\ndefault,p,sym,1\n")
    att = service.create(
        "a", "pb_general_ledger", make_bundle(tmp_path / "pb"), 6000, ROOT, host="testhost"
    )
    att = dataclasses.replace(
        att, tables=(dataclasses.replace(att.tables[0], sort=(("sym", "p"), ("time", ""))),)
    )
    obs, _ = observe(att, fake)
    remote = Host(port_open=lambda h, p: True, local_names=("localhost",))
    found = sorting.checks(att, obs, fake, remote)
    assert found and all(ok for _, ok, _ in found), found
    assert not any(str(tmp_path) in name for name, _, _ in found)


def test_a_shared_stack_file_keeps_its_owner_when_uqs_replaces_it(tmp_path, monkeypatch):
    """#3392 (ATTACH3-14): registry.write keeps a replaced file's owner, but the
    local schema file and sort.csv became the file of whoever ran uqs, so the
    stack's own account could lose write access to them."""
    import os

    from uqs.attach import schema_files

    chowned: list[str] = []
    monkeypatch.setattr(os, "chown", lambda path, uid, gid: chowned.append(Path(path).name))
    schema = tmp_path / "database.q"
    schema.write_text("trade:([] time:`timestamp$())\n")
    text = schema.read_text()
    schema_files.LocalFile(str(schema))._replace(text, text + "/ added\n")
    sort_csv = tmp_path / "sort.csv"
    sort_csv.write_text("tabname,att,column,sort\n")
    sort_file._replace(sort_csv, "tabname,att,column,sort\nfx,p,sym,1\n", tmp_path / "backup")
    assert [n.split(".")[1] for n in chowned] == ["database", "sort"], chowned


def test_a_hard_linked_shared_stack_file_is_refused_not_split_from_its_links(tmp_path):
    """ATTACH3-14: a replace gives the path a new inode, so every other hard
    link to a stack's schema file, sort.csv or process.csv went on holding the
    old text, unseen. The plan refuses it up front and the write refuses it
    too, and the file and its link are left as they were."""
    import os

    from uqs.attach import registry, schema_files
    from uqs.attach.config import unreplaceable

    schema = tmp_path / "database.q"
    schema.write_text("trade:([] time:`timestamp$())\n")
    sort_csv = tmp_path / "sort.csv"
    sort_csv.write_text("tabname,att,column,sort\n")
    procs = tmp_path / "process.csv"
    procs.write_text("host,port,proctype,procname\n")
    for f in (schema, sort_csv, procs):
        os.link(f, f.with_name(f.name + ".link"))
        assert "2 hard links" in unreplaceable(f)
    text = schema.read_text()
    with pytest.raises(AttachmentError, match="has 2 hard links"):
        schema_files.LocalFile(str(schema))._replace(text, text + "/ added\n")
    with pytest.raises(AttachmentError, match="has 2 hard links"):
        sort_file._replace(sort_csv, "tabname,att,column,sort\nfx,p,sym,1\n", tmp_path / "bk")
    with pytest.raises(AttachmentError, match="has 2 hard links"):
        registry.write(procs, b"host,port,proctype,procname\nlocalhost,1,x,y\n")
    for f in (schema, sort_csv, procs):
        assert f.read_text() == f.with_name(f.name + ".link").read_text()
        assert f.stat().st_nlink == 2


def test_a_bundle_takes_the_row_ids_and_condition_lines_the_scaffold_writes(tmp_path):
    """`job new --bundle --schema-from market_data` wrote them; install refused its output."""
    ledger = LEDGER_Q.replace("note:`symbol$())", "note:`symbol$(); rid:`long$())")
    row_ids = f".qetl.plant.row_ids[`{TABLE}]:`rid;"
    cond = f'.qetl.plant.condition[`{TABLE};`two_sided;"(not null bid) & not null ask"];'
    good = bundles.read_bundle(
        make_bundle(tmp_path / "a", "\n".join([ledger, DECLARED, row_ids, cond]))
    )
    lines, tables = bundle_additions.table_lines(good, set())
    assert tables == [TABLE] and lines[-2:] == [row_ids, cond]

    def refused(name: str, text: str, match: str) -> None:
        bundle = bundles.read_bundle(make_bundle(tmp_path / name, text))
        with pytest.raises(bundles.BundleError, match=match):
            bundle_additions.table_lines(bundle, set())

    refused("b", LEDGER_Q + "\n" + cond, "no sorting\\[\\] above")
    commented = bundles.read_bundle(
        make_bundle(tmp_path / "h", "\n".join([ledger, f"row_ids[`{TABLE}]:`rid;  / the rid"]))
    )
    assert bundle_additions.table_lines(commented, set())[0][-1].startswith(".qetl.plant.row_ids")
    refused("c", LEDGER_Q + "\nrow_ids[`other]:`x", "row_ids\\[\\] for other")
    refused("d", f"{ledger}\nrow_ids[`{TABLE}]:`amount", "does not declare as a long column")
    refused("e", f"{ledger}\nrow_ids[`{TABLE}]:`rid\nrow_ids[`{TABLE}]:`rid", "declared twice")
    refused("f", f"{ledger}\nrow_ids[`{TABLE}]:`rid junk", "expected")
    refused("g", f"{ledger}\nnested[`{TABLE}]", "expected")
