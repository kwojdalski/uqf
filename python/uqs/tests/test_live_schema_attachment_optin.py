"""#3674: an attachment is refused for a live schema change unless it opts in, and an opted-in one
is probed: the attached plant and every subscriber of the table must take the notice."""

from __future__ import annotations

from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest

from uqs.attach import live_schema_probe
from uqs.stack import live_schema


def test_an_attachment_that_did_not_opt_in_is_refused_and_one_that_did_is_probed():
    atts: dict[str, Any] = {
        "plain": SimpleNamespace(name="plain", live_schema=False),
        "opted": SimpleNamespace(name="opted", live_schema=True),
    }
    refused, probes = live_schema_probe.split(["plain", "opted"], load=atts.__getitem__)
    assert refused == ["plain"] and list(probes) == ["opted"]


class Ipc:
    def __init__(self, said):
        self.said = said

    def call(self, endpoint, op, request):
        assert op == "live_schema" and request == {"table": "quote"}
        return self.said


def _missing(monkeypatch, said):
    tp = SimpleNamespace(up=True, endpoint="tp")
    monkeypatch.setattr(
        live_schema_probe.topology,
        "observe",
        lambda att, ipc: (SimpleNamespace(tickerplant=tp), []),
    )
    att: Any = SimpleNamespace(name="prod")
    return live_schema_probe.missing(att, Ipc(said), "quote")


def test_a_capable_plant_with_capable_subscribers_lacks_nothing(monkeypatch):
    said = {"change": True, "subscribers": [{"who": "rdb1", "capable": True}]}
    assert _missing(monkeypatch, said) == []


def test_a_plant_without_the_change_function_is_named(monkeypatch):
    (why,) = _missing(monkeypatch, {"change": False, "subscribers": []})
    assert "attachment prod" in why and "no live schema change" in why


def test_each_subscriber_that_cannot_take_the_notice_is_named(monkeypatch):
    said = {
        "change": True,
        "subscribers": [
            {"who": "rdb1", "capable": True},
            {"who": "theirs1", "capable": False},
        ],
    }
    (why,) = _missing(monkeypatch, said)
    assert "theirs1" in why and "not registered as taking the schema notice" in why


def test_a_tickerplant_that_does_not_answer_refuses(monkeypatch):
    att: Any = SimpleNamespace(name="prod")
    tp = SimpleNamespace(up=False, endpoint="tp")
    monkeypatch.setattr(
        live_schema_probe.topology,
        "observe",
        lambda att, ipc: (SimpleNamespace(tickerplant=tp), []),
    )
    (why,) = live_schema_probe.missing(att, Ipc({}), "quote")
    assert "does not answer" in why


def test_the_plan_refuses_with_every_missing_capability_named():
    class Plant:
        def has_change_function(self):
            raise AssertionError("not reached: the probe already refused")

    plant: Any = Plant()
    declared = [("time", "p"), ("sym", "s"), ("venue", "s")]
    p = live_schema.plan(
        "quote",
        declared,
        plant,
        experimental=True,
        on_target=False,
        attachments=["other"],
        wdb_dir=Path("/nonexistent"),
        attach_probes={
            "opted": lambda t: [f"attachment opted: subscriber theirs1 of {t} lacks it"]
        },
    )
    assert not p.ok
    assert any("attachments exist (other): refused unless" in r for r in p.refusals)
    assert any("theirs1 of quote" in r for r in p.refusals)
    assert any("remote apply is not supported yet" in r for r in p.refusals)


def test_an_opted_in_attachment_that_passes_the_probe_still_never_touches_the_local_plant():
    class Local:
        def __getattr__(self, name):
            raise AssertionError(f"the local plant was called: {name}")

    plant: Any = Local()
    p = live_schema.plan(
        "quote",
        [("time", "p"), ("venue", "s")],
        plant,
        experimental=True,
        on_target=False,
        attachments=[],
        wdb_dir=Path("/nonexistent"),
        attach_probes={"opted": lambda t: []},
    )
    assert not p.ok and "remote apply is not supported yet" in p.refusals[0]

    def never() -> Any:
        raise AssertionError("regenerate/fill must not run for a refused plan")

    with pytest.raises(live_schema.UqsError, match="remote apply"):
        live_schema.apply(p, plant, regenerate=never, fill=never, reload=never)
