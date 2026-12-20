"""Attach states said as what they are, not as a neighboring failure (#3405).

Each test is one finding of the third bug hunt: a refusal or finding that named
the wrong cause, the wrong fix, or nothing at all.
"""

from __future__ import annotations

from datetime import date, timedelta
from pathlib import Path
from typing import Any, cast

import pytest

from uqs.attach import (
    backfill_admission,
    backfill_fence,
    backfill_owner,
    overrides,
    reach,
    sort_plan,
    topology,
    verify,
    writer_calendar,
)
from uqs.attach import plan as planmod
from uqs.attach.config import Attachment, AttachmentError, Publisher, Stack
from uqs.attach.facts import Host
from uqs.attach.manifest import Manifest
from uqs.attach.remote import Endpoint, IpcError
from uqs.attach.schema import TableSpec
from uqs.attach.topology import Observation, Proc
from uqs.paths import UqsError

REMOTE = Attachment(
    "a1", Stack(6000, "kdb2", "kdb2", 6001), Publisher("j", "pub1", "", "me.lan"), ()
)


class Raising:
    def __init__(self, exc_args: tuple, **kw) -> None:
        self.args, self.kw = exc_args, kw

    def call(self, endpoint: Endpoint, op: str, request: dict[str, Any]) -> dict[str, Any]:
        raise IpcError(endpoint, op, *self.args, **self.kw)


class NoCalls:
    def call(self, endpoint: Endpoint, op: str, request: dict[str, Any]) -> dict[str, Any]:
        raise AssertionError("nothing listed at no port may be asked")


# ATTACH3-2 ----------------------------------------------------------------------


def test_discovery_refusing_uqs_is_said_as_that_not_as_a_firewall():
    found = reach.check(REMOTE, Raising(("the credential of user 'admin' was refused", True)), 6123)
    assert found is not None and found.code == "STACK_REFUSES_ATTACH_CREDENTIALS", found
    assert "firewall" not in found.action


def test_discovery_not_answering_is_said_as_that_not_as_a_firewall():
    ipc = Raising(("did not answer within 5s",), unresponsive=True)
    found = reach.check(REMOTE, ipc, 6123)
    assert found is not None and found.code == "DISCOVERY_UNREACHABLE", found
    assert "did not answer within 5s" in found.message and "firewall" not in found.action


# ATTACH3-6 ----------------------------------------------------------------------


@pytest.mark.parametrize("procname", ["stale_px_feed", "px_feed"])
def test_an_acceptance_no_longer_needed_never_fails_verify(monkeypatch, procname):
    ov = overrides.Override("PORT_CONFLICT", procname, "shared", "me", "t", {"port": "6123"})
    _, problems = overrides.evaluate((ov,), [])
    assert [p.kind for p in problems] == [overrides.UNNEEDED]
    att = Attachment("a1", REMOTE.stack, Publisher("j", procname), (), overrides=(ov,))
    plan = planmod.Plan(att, cast(Any, None), [], cast(Any, None), override_problems=problems)
    monkeypatch.setattr(planmod, "build", lambda *a, **k: plan)
    ipc, root = cast(Any, None), cast(Path, None)
    assert verify.preflight_now(att, ipc, root, Manifest("a1", "tok")) == []


def test_overrides_has_no_text_matching_stale_helper():
    assert not hasattr(overrides, "stale")


# ATTACH3-7 ----------------------------------------------------------------------


def test_an_unreadable_owner_record_names_its_worker_and_the_way_out(tmp_path: Path):
    f = backfill_owner.owner_file("a1", "fx_backfill", tmp_path)
    f.parent.mkdir(parents=True)
    f.write_text('{"pid": 4242, "host": ')  # truncated mid-write
    with pytest.raises(AttachmentError) as exc:
        backfill_owner.refuse_while_active("a1", tmp_path)
    said = str(exc.value)
    assert "fx_backfill (pid ?" in said
    assert f"{f} is unreadable: remove it once fx_backfill's run is gone" in said
    assert "--worker ?" not in said and "runs stop ?" not in said


# ATTACH3-8 ----------------------------------------------------------------------


@pytest.mark.parametrize("zone", ["Etc/UCT", "Universal", "Zulu", "GMT0", "Etc/GMT+0", "Greenwich"])
def test_every_spelling_of_utc_is_utc(zone):
    st = {
        "procname": "wdb1", "proctype": "wdb", "partition": "2026.12.06",
        "now": "2026-12-06T10:00:00", "next_roll": "2026-12-07T00:00:00",
        "rolltimeoffset": "0", "rolltz_adj": "0", "datatz_adj": "0",
        "rolltimezone": zone, "datatimezone": zone, "native_day": "2026.12.06",
    }  # fmt: skip
    cal = writer_calendar.of(st)
    assert cal is not None and cal.data_is_utc and cal.is_utc and cal.runner_text == ""
    found: list = []
    backfill_fence.fence(st, [date(2026, 12, 1)], timedelta(hours=1), found)
    assert [f.code for f in found] == []


@pytest.mark.parametrize("zone", ["Europe/London", "America/New_York", "Etc/GMT+1"])
def test_a_zone_with_any_offset_is_not_utc(zone):
    assert not writer_calendar.is_utc_zone(zone)


# ATTACH3-13 ---------------------------------------------------------------------

SPEC = TableSpec("fx", (("time", "p"), ("sym", "s")), (("sym", "p"), ("time", "")))
LOCAL = Attachment(
    "a1", Stack(6000, "localhost", "localhost", 6001), Publisher("j", "pub1"), (SPEC,)
)
DISCOVERY = Proc("discovery", "discovery", Endpoint("d", "localhost", 6001), {})


def test_a_sort_process_listed_at_no_port_is_down_not_dropped():
    wdb = Proc("wdb1", "wdb", Endpoint("wdb1", "localhost", 6012), {"sorttypes": ["sort"]})
    obs = Observation(
        DISCOVERY,
        consumers=[wdb],
        others=[{"procname": "sort1", "proctype": "sort", "hpup": ":kdb1:"}],
    )
    rs = {r.procname: r for r in sort_plan.readers(LOCAL, obs, NoCalls())}
    assert set(rs) == {"wdb1", "sort1"} and not rs["sort1"].proc.up
    assert "names no port" in rs["sort1"].proc.error
    assert not sort_plan.stopped(rs["sort1"], Host(lambda h, p: False))


def test_an_hdb_reader_listed_at_no_port_refuses_or_is_kept_unanswered(tmp_path: Path):
    obs = Observation(DISCOVERY, others=[{"procname": "hdb9", "proctype": "hdb", "hpup": ":kdb1:"}])
    with pytest.raises(UqsError, match="HDB reader hdb9 cannot be asked: .* names no port"):
        backfill_admission.readers_of(LOCAL, obs, tmp_path, NoCalls())
    [r] = backfill_admission.readers_of(LOCAL, obs, tmp_path, NoCalls(), lenient=True)
    assert r.procname == "hdb9" and not r.serves and "names no port" in r.unanswered


def test_an_unmanaged_wdb_listed_at_no_port_is_a_down_writer():
    class Discovery:
        def call(self, endpoint: Endpoint, op: str, request: dict[str, Any]) -> dict[str, Any]:
            assert endpoint.procname == "discovery", "nothing listed at no port may be asked"
            services = [{"procname": "wdb9", "proctype": "wdb", "hpup": ":kdb1:"}]
            return {"procname": "discovery", "services": services}

    stack = Stack(6000, "localhost", "localhost", 6001, consumers=("rdb1",))
    att = Attachment("a1", stack, Publisher("j", "pub1"), (SPEC,))
    obs, _ = topology.observe(att, Discovery())
    assert [p.procname for p in obs.unmanaged_down] == ["wdb9"]
    assert "names no port" in obs.unmanaged_down[0].error


def test_a_chained_tickerplant_listed_at_no_port_is_kept_down_not_dropped():
    class Discovery:
        def call(self, endpoint: Endpoint, op: str, request: dict[str, Any]) -> dict[str, Any]:
            assert endpoint.procname == "discovery", "nothing listed at no port may be asked"
            services = [{"procname": "ctp1", "proctype": topology.CHAINED, "hpup": ":kdb1:"}]
            return {"procname": "discovery", "services": services}

    obs, _ = topology.observe(LOCAL, Discovery())
    assert [(p.procname, p.up) for p in obs.chained] == [("ctp1", False)]
    assert "names no port" in obs.chained[0].error
