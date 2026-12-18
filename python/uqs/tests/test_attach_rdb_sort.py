"""#3373 ATTACH3-17: TorQ's rdb sorts every table it saves at end of day (rdb.q `savetable`
runs `.sort.sorttab` from `.rdb.sortcsv`), so its sort rows count as much as a wdb's.

Every process here is a fake: no transport is opened and nothing is started."""

from __future__ import annotations

from types import SimpleNamespace
from typing import cast

from uqs.attach import backfill_coordination, preflight_components, sort_plan
from uqs.attach.backfill import Destination
from uqs.attach.config import Attachment, Publisher, Stack
from uqs.attach.facts import Facts, Host
from uqs.attach.remote import Endpoint, Ipc
from uqs.attach.schema import TableSpec
from uqs.attach.topology import Observation, Proc, sorts_at_end_of_day

#: no process is asked: an rdb names no sort or sortworker process to probe
NO_IPC = cast(Ipc, None)
COLS = (("time", "p"), ("ccy", "s"), ("px", "f"))
DEFAULT_BY_SYM = [{"tabname": "default", "att": "p", "col": "sym", "sort": True}]


def _rdb(savetables: object = True, rows: list[dict] | None = None) -> Proc:
    probe = {
        "sortrows": DEFAULT_BY_SYM if rows is None else rows,
        "sortcsv": "/stack/config/sort.csv",
        "sortreload": True,
        "cwd": "/stack",
        "subscribeto": [""],
        "subscribesyms": [""],
        "schemas": {},
        "ignorelist": [],
    }
    if savetables is not None:
        probe["savetables"] = savetables
    return Proc("rdb1", "rdb", Endpoint("rdb1", "localhost", 6011), probe)


def _attachment(spec: TableSpec) -> Attachment:
    return Attachment("a1", Stack(6000, "localhost", "localhost", 6001), Publisher("j", "pub1"),
                      (spec,))  # fmt: skip


def _observed(*consumers: Proc) -> Observation:
    discovery = Proc("discovery", "discovery", Endpoint("d", "localhost", 6001), {})
    return Observation(discovery, consumers=list(consumers))


def test_a_saving_rdb_sorts_at_end_of_day_and_one_that_does_not_save_does_not():
    assert sorts_at_end_of_day(_rdb(True))
    assert sorts_at_end_of_day(_rdb(None)), "TorQ's default .rdb.savetables is 1b"
    assert not sorts_at_end_of_day(_rdb(False))


def test_an_rdb_only_stack_holds_a_declared_sort_rule():
    """It was refused any declared rule: 'no wdb to hold the declared sort rules'."""
    spec = TableSpec("fx", COLS, (("ccy", "p"), ("time", "")))
    att = _attachment(spec)
    remote = Facts(host=Host(lambda h, p: False))
    rs = sort_plan.readers(att, _observed(_rdb()), NO_IPC)
    assert [r.procname for r in rs] == ["rdb1"]
    _, found = sort_plan.assess(att, _observed(_rdb()), NO_IPC, remote)
    assert not any("no wdb" in f.message for f in found), found


def test_an_rdb_that_does_not_save_is_not_a_sort_reader():
    spec = TableSpec("fx", COLS, (("ccy", "p"), ("time", "")))
    assert sort_plan.readers(_attachment(spec), _observed(_rdb(False)), NO_IPC) == []


def test_an_rdb_default_sort_row_naming_a_missing_column_is_a_sort_config_finding():
    """Its end-of-day sort would fail and the table be saved unsorted, without attributes."""
    plain = TableSpec("fx", COLS)
    found = preflight_components.consumer(_attachment(plain), _rdb(), (plain,))
    assert [(f.code, f.component) for f in found] == [("SORT_CONFIG", "rdb1")]
    assert "sym" in found[0].message
    assert preflight_components.consumer(_attachment(plain), _rdb(False), (plain,)) == []


def test_a_backfill_is_refused_when_a_saving_rdb_sorts_the_table_otherwise():
    spec = TableSpec("fx", COLS, (("time", "s"), ("ccy", "")))
    rows = [
        {"tabname": "fx", "att": "p", "col": "ccy", "sort": True},
        {"tabname": "fx", "att": "", "col": "time", "sort": True},
    ]
    blockers: list = []
    dest = cast(Destination, SimpleNamespace(dataset="fx"))  # only the dataset is read
    backfill_coordination._sort_config(_attachment(spec), dest, [_rdb(rows=rows)], blockers)
    assert [(b.code, b.component) for b in blockers] == [("sort-policy", "rdb1")]
    blockers.clear()
    backfill_coordination._sort_config(_attachment(spec), dest, [_rdb(False, rows)], blockers)
    assert blockers == []
