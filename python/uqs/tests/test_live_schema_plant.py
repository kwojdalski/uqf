"""stack/live_schema_plant.py: what the plant's answers and refusals become for table apply."""

from __future__ import annotations

import pytest

import uqs.stack.live_schema_plant as lp
from uqs.paths import UqsError


class KolaError(Exception):
    pass


class KolaIOError(Exception):
    pass


class KolaAuthError(Exception):
    pass


@pytest.fixture
def plant(monkeypatch):
    monkeypatch.setattr(lp, "configured_ports", lambda paths, base: {"stp1": 1})
    return lp.IpcPlant(None)  # ty: ignore[invalid-argument-type]


def _raises(monkeypatch, exc):
    def query(*_a, **_k):
        raise exc

    monkeypatch.setattr(lp, "query", query)


def test_a_refusal_the_plant_signals_is_a_refusal_not_a_traceback(plant, monkeypatch):
    _raises(monkeypatch, KolaError("qtorq.schema: the deadline for this change has passed"))
    with pytest.raises(UqsError, match="refused the change: .*deadline for this change"):
        plant.add_column("quote", ["venue"], "s", ["time", "venue"])


def test_a_check_that_errors_is_a_refusal(plant, monkeypatch):
    _raises(monkeypatch, KolaError("type"))
    with pytest.raises(UqsError, match="could not check the change"):
        plant.check("quote", ["venue"], "s", ["time", "venue"])


def test_a_refused_login_is_not_reported_as_a_frozen_plant(plant, monkeypatch):
    _raises(monkeypatch, KolaAuthError("access"))
    with pytest.raises(UqsError, match="refused the login") as e:
        plant.has_change_function()
    assert "frozen" not in str(e.value)


def test_a_malformed_credential_is_said_as_it_is(plant, monkeypatch):
    monkeypatch.setenv(lp.CREDENTIAL_ENV, "ops")
    with pytest.raises(UqsError, match="must be user:password"):
        plant.has_change_function()


def test_a_refusal_says_what_stays_and_a_lost_connection_says_the_outcome_is_unknown(
    plant, monkeypatch
):
    _raises(monkeypatch, KolaError("qtorq.schema: another change is running"))
    with pytest.raises(UqsError, match="nothing was changed in the plant"):
        plant.add_column("quote", ["venue"], "s", ["time", "venue"])
    _raises(monkeypatch, KolaIOError("closed"))
    with pytest.raises(UqsError, match="not known.*status"):
        plant.add_column("quote", ["venue"], "s", ["time", "venue"])
