"""Every route is behind the guard, and the opt-outs are exactly the marked ones.

The guarantee is structural (app.guard is an app-wide dependency), so these read
the routes FastAPI built, and sweep every guarded route under an access policy
that grants nothing: 403, and no data read.
"""

from __future__ import annotations

import pytest
from fastapi.testclient import TestClient

from uqf_frontend import authz, queries
from uqf_frontend.app import create_app
from uqf_frontend.config import Settings
from uqf_frontend.errors import Forbidden
from uqf_frontend.fleet import FakeFleet
from uqf_frontend.gateway import FakeGateway


def client(gw=None, **settings_kw):
    gw = gw or FakeGateway({queries.BROWSE: []})
    return (
        TestClient(
            create_app(
                gateway=gw, settings=Settings(max_rows=5000, **settings_kw), fleet=FakeFleet()
            )
        ),
        gw,
    )


def test_forbidden_is_403_not_401():
    """There is no authentication to have failed, so "unauthenticated" would
    be the wrong claim. The request was understood and declined.
    """
    assert Forbidden("x").status_code == 403
    assert Forbidden("x").transient is False


# --- every route goes through the seam -------------------------------------
#
# The guarantee is structural: the policy runs as an app-wide dependency, so a
# route added later is behind the seam without doing anything. The only way
# out is the `authz.unguarded` marker on the endpoint itself. These tests read
# the routes FastAPI actually built, not handler source text - a comment
# quoting the call, or a call made after the data read, used to pass (#1794).

#: Routes the policy may not see, and why - pinned by
#: test_health_and_catalog_are_not_behind_the_seam. Compared with the markers
#: in both directions, so neither a new opt-out nor a stale entry passes.
UNGUARDED = {
    "/health": "liveness probe - no data, no identity",
    "/me/capabilities": "what the caller may do - a refused caller must be able to see why",
}


def _api_routes():
    from fastapi.routing import APIRoute

    app_ = create_app(gateway=FakeGateway({}), settings=Settings(), fleet=FakeFleet())
    return [route for route in app_.routes if isinstance(route, APIRoute)]


def _dependency_calls(route) -> list:
    return [d.call for d in route.dependant.dependencies]


def test_every_route_carries_the_policy_dependency():
    """authz.py promises every request passes through one place. /coverage
    once did not, so a policy on its table was bypassed through it."""
    from uqf_frontend.app import guard

    missing = [r.path for r in _api_routes() if guard not in _dependency_calls(r)]
    assert missing == []


def test_the_opt_outs_are_exactly_the_marked_routes():
    """A route answers without the policy only by carrying the marker, and
    the marked set is UNGUARDED - a marker added, or one removed, fails here."""
    marked = {
        r.path: authz.unguarded_reason(r.endpoint)
        for r in _api_routes()
        if authz.unguarded_reason(r.endpoint) is not None
    }
    assert set(marked) == set(UNGUARDED)
    assert all(marked.values()), "an opt-out must give its reason"


#: A well-formed request per guarded route, so the refusal is the policy's
#: and not a 422 - valid before and after the seam moved into a dependency.
SAMPLES: dict[tuple[str, str], dict] = {
    ("DELETE", "/services/{target}/files"): {"json": {"paths": ["shared/file"], "confirmed": True}},
    # FRONTPY-20: the API's document and its viewers are guarded routes too
    ("GET", "/openapi.json"): {},
    ("GET", "/catalog"): {},
    ("GET", "/docs"): {},
    ("GET", "/redoc"): {},
    ("GET", "/ops/queue"): {},
    ("GET", "/ops/connections"): {},
    ("GET", "/ops/usage"): {},
    ("GET", "/ops/clients"): {},
    ("GET", "/ops/processes"): {},
    ("GET", "/ops/backfill"): {},
    ("GET", "/services"): {},
    ("GET", "/workspaces"): {},
    ("GET", "/workspace"): {},
    ("GET", "/services/{target}/files"): {"params": {"path": "releases"}},
    ("GET", "/services/{target}/tunnel"): {"params": {"process": "rdb1"}},
    ("GET", "/services/{target}/tunnel/check"): {"params": {"process": "rdb1"}},
    ("PUT", "/services/{target}/files"): {
        "params": {"path": "shared/config/x.csv", "push_id": "20261104T000000000Z-00000000"},
        "content": b"a,b\n",
    },
    # the config push history (#2002)
    ("POST", "/services/{target}/config/pushes"): {
        "json": {
            "config_dir": "shared/config",
            "file_count": 1,
            "total_bytes": 4,
            "confirmed": True,
        }
    },
    ("POST", "/services/{target}/config/pushes/{push_id}/close"): {"json": {"reported": []}},
    ("GET", "/services/{target}/config/pushes"): {},
    ("GET", "/services/{target}/config/pushes/{push_id}"): {},
    ("GET", "/services/{target}/config/pushes/{push_id}/diff"): {},
    ("GET", "/services/{target}/config/pushes/{push_id}/restore"): {},
    ("POST", "/services/{target}/config/pushes/{push_id}/restore"): {"json": {"confirmed": True}},
    ("GET", "/coverage"): {"params": {"dataset": "fx_quotes", "slice": "", "source_version": "v1"}},
    ("POST", "/query"): {"json": {"table": "trades", "filters": []}},
    ("GET", "/charts"): {},
    ("POST", "/charts/{name}"): {"json": {}},
    ("POST", "/compare"): {"json": {}},
    ("GET", "/control"): {},
    ("GET", "/activity"): {},
    ("GET", "/activity/export"): {"params": {"format": "jsonl"}},
    ("POST", "/activity/events"): {
        "json": {
            "events": [
                {
                    "event_id": "evt00000001",
                    "session_id": "session0001",
                    "time": "2026-01-01T00:00:00Z",
                    "kind": "navigate",
                    "action": "view.open",
                    "subject": "Control",
                    "trigger": "pointer",
                }
            ]
        }
    },
    # the admin Settings view (#2046)
    ("GET", "/settings"): {},
    ("PUT", "/settings/access"): {
        "json": {"version": "0" * 64, "policy": {"grants": [], "memberships": []}}
    },
    ("PUT", "/settings/runtime"): {
        "json": {
            "version": "0" * 64,
            "settings": {
                "activity_level": "actions",
                "activity_retention_days": 30,
                "activity_max_kept": 100000,
                "activity_interactions_retention_days": 7,
                "activity_interactions_max_kept": 50000,
                "activity_debug_retention_days": 1,
                "activity_debug_max_kept": 10000,
                "config_history_max_kept": 50,
                "config_history_retention_days": 90,
            },
        }
    },
    ("POST", "/control/lifecycle/{action}"): {"json": {"procs": "rdb1", "confirmed": True}},
    ("PUT", "/control/processes/{process}/config"): {"json": {"field": "port", "value": "1"}},
    ("POST", "/control/backfill"): {
        "json": {
            "worker": "w",
            "source_version": "v1",
            "range_from": "2026-01-01T00:00:00Z",
            "range_to": "2026-01-02T00:00:00Z",
        }
    },
}


def _guarded() -> set[tuple[str, str]]:
    return {
        (method, r.path)
        for r in _api_routes()
        if authz.unguarded_reason(r.endpoint) is None
        for method in r.methods
    }


def test_samples_cover_exactly_the_guarded_routes():
    """So the deny-all test below cannot skip a new route, nor keep one that
    is gone."""
    assert set(SAMPLES) == _guarded()


@pytest.mark.parametrize(("method", "path"), sorted(SAMPLES))
@pytest.mark.parametrize("path", sorted(UNGUARDED))
@pytest.mark.parametrize(("method", "path"), sorted(SAMPLES))
def test_an_access_policy_granting_nothing_refuses_every_guarded_route(tmp_path, method, path):
    """The same sweep under the access policy (#2045): with no grant for
    anonymous, every guarded route is 403 and reads no data."""
    policy = tmp_path / "policy.csv"
    policy.write_text("p, somebody, desk, read\n")
    c, gw = client(policy_file=policy)
    url = (
        path.replace("{action}", "start")
        .replace("{process}", "rdb1")
        .replace("{target}", "prod-a")
        .replace("{push_id}", "20261104T000000000Z-00000000")
    )
    resp = c.request(method, url, **SAMPLES[(method, path)])
    assert resp.status_code == 403, resp.text
    assert "not granted to anonymous" in resp.json()["detail"]
    metadata = {queries.CATALOG, queries.SCHEMA}
    assert [p for p, _, _ in gw.routed if p not in metadata] == []
