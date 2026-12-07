"""The authorisation seam.

A seam only proven with a policy that never refuses is not proven at all, so
these tests install refusing policies and check the seam actually stops the
request - including that it stops it *before* the gateway is touched.
"""

from __future__ import annotations

import pytest
from fastapi.testclient import TestClient

from uqf_frontend import authz, queries
from uqf_frontend.app import create_app
from uqf_frontend.authz import Request_, allow_all, deny_paths, deny_tables, enforce
from uqf_frontend.config import Settings
from uqf_frontend.errors import Forbidden
from uqf_frontend.fleet import FakeFleet
from uqf_frontend.gateway import FakeGateway
from uqs import paths as stack_paths

OPS = ("/ops/queue", "/ops/connections", "/ops/usage", "/ops/processes")


HEADER = "host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd\n"


@pytest.fixture
def configured(tmp_path, monkeypatch):
    """Settings with every data route actually configured.

    /ops/processes and /ops/backfill report themselves unconfigured (422)
    without these, which would make an allow-all test pass for the wrong
    reason - the policy permitting a route that then fails anyway.
    """
    csv = tmp_path / "process.csv"
    csv.write_text(HEADER + "localhost,{KDBBASEPORT}+2,rdb,rdb1,,1,0,,,x.q,1,,q\n")
    status_dir = tmp_path / "status"
    status_dir.mkdir()
    # The workers' own variable, read against this checkout's stack.
    monkeypatch.setenv("UQF_STATUS_DIR", str(status_dir))
    root = stack_paths.repo_root()
    return {"process_csv": csv, "base_port": 6050, "stack_root": root}


def client(policy=None, gw=None, **settings_kw):
    gw = gw or FakeGateway({queries.BROWSE: []})
    return (
        TestClient(
            create_app(
                gateway=gw,
                settings=Settings(max_rows=5000, **settings_kw),
                fleet=FakeFleet(),
                policy=policy,
            )
        ),
        gw,
    )


# --- the policy functions themselves ---------------------------------------


def test_allow_all_permits_everything():
    assert allow_all(Request_(identity="anyone", path="/query", table="trades")) is None


def test_deny_paths_refuses_only_listed_paths():
    p = deny_paths({"/ops/usage"})
    assert p(Request_(identity="a", path="/ops/usage")) is not None
    assert p(Request_(identity="a", path="/ops/queue")) is None


def test_deny_tables_refuses_whatever_route_asks():
    p = deny_tables({"position"})
    assert p(Request_(identity="a", path="/query", table="position")) is not None
    assert p(Request_(identity="a", path="/query", table="trades")) is None
    assert p(Request_(identity="a", path="/ops/queue", table=None)) is None


def test_enforce_raises_forbidden_with_the_reason():
    with pytest.raises(Forbidden, match="not available"):
        enforce(deny_paths({"/query"}), Request_(identity="bob", path="/query"))


def test_routes_apply_the_policy_through_enforce(monkeypatch):
    """enforce is the one implementation of "a policy's answer becomes a
    refusal" (#3205): the routes call it rather than keep a copy of it, so
    the test above is a test of what a route does."""
    seen: list[Request_] = []
    real = authz.enforce

    def spy(policy, request):  # noqa: ANN001, ANN202
        seen.append(request)
        return real(policy, request)

    monkeypatch.setattr(authz, "enforce", spy)
    c, _ = client(policy=deny_tables({"trades"}))
    resp = c.post("/query", json={"table": "trades", "filters": []})
    assert resp.status_code == 403
    assert "trades" in resp.json()["detail"]
    assert [(r.path, r.table) for r in seen if r.table] == [("/query", "trades")]


def test_forbidden_is_403_not_401():
    """There is no authentication to have failed, so "unauthenticated" would
    be the wrong claim. The request was understood and declined.
    """
    assert Forbidden("x").status_code == 403
    assert Forbidden("x").transient is False


# --- the seam in the app ---------------------------------------------------


def test_default_policy_allows_every_route(configured):
    c, _ = client(**configured)
    assert c.post("/query", json={"table": "trades", "filters": []}).status_code == 200
    for path in (*OPS, "/ops/backfill"):
        assert c.get(path).status_code == 200, f"{path} was not allowed"


@pytest.mark.parametrize("path", OPS)
def test_a_refusing_policy_blocks_each_ops_route(path):
    c, _ = client(policy=deny_paths({path}))
    resp = c.get(path)
    assert resp.status_code == 403
    assert resp.json()["error"] == "Forbidden"
    assert resp.json()["transient"] is False


def test_a_root_path_prefix_does_not_take_a_route_out_of_the_policy():
    """The policy sees the path the router matched, without the ASGI
    root_path a proxy adds - else `deny_paths` is bypassed under a prefix
    (#2018)."""
    app = create_app(
        gateway=FakeGateway({queries.BROWSE: []}),
        settings=Settings(max_rows=5000),
        fleet=FakeFleet(),
        policy=deny_paths({"/ops/usage"}),
    )
    resp = TestClient(app, root_path="/api").get("/api/ops/usage")
    assert resp.status_code == 403, resp.text
    assert resp.json()["error"] == "Forbidden"


def test_a_refusing_policy_blocks_query():
    c, _ = client(policy=deny_tables({"trades"}))
    resp = c.post("/query", json={"table": "trades", "filters": []})
    assert resp.status_code == 403
    assert "trades" in resp.json()["detail"]


def test_refusal_happens_before_any_data_is_read():
    """The property that makes this a gate rather than a filter on the way
    out - a refused request must not have read any data.

    "No IPC at all" is no longer the same statement: building the whitelist
    asks the stack what tables exist and what they are for, which is
    metadata, carries none of the caller's input, and happens whether or not
    the request is refused. What must not happen is a SELECT.
    """
    c, gw = client(policy=deny_tables({"trades"}))
    c.post("/query", json={"table": "trades", "filters": []})
    metadata = {queries.CATALOG, queries.SCHEMA}
    assert [p for p, _, _ in gw.routed if p not in metadata] == [], (
        "no query may reach q after a refusal"
    )
    assert [p for p, _ in gw.calls if p not in metadata] == []


def test_an_unknown_table_is_422_not_403():
    """Authorisation runs after catalog validation, so a caller gets the
    accurate error: the table does not exist, rather than being told they are
    not allowed something that was never there.
    """
    c, _ = client(policy=deny_tables({"trades"}))
    assert c.post("/query", json={"table": "nope", "filters": []}).status_code == 422


def test_the_claimed_header_never_reaches_the_policy():
    """x-uqf-user is a claim anyone can make (#2045): the policy sees the
    identity identity.py vouches for, which without a trusted proxy is
    anonymous whatever the header says. test_access.py covers the proxy."""
    seen: list[str] = []

    def spy(req: Request_) -> str | None:
        seen.append(req.identity)
        return None

    c, _ = client(policy=spy)
    c.get("/ops/queue", headers={authz.IDENTITY_HEADER: "desk-user-7"})
    assert seen == [authz.ANONYMOUS]


def test_a_missing_identity_header_is_anonymous_not_an_error():
    """On a single-host demo the header is normally absent, and that must not
    be treated as a failure.
    """
    seen: list[str] = []

    def spy(req: Request_) -> str | None:
        seen.append(req.identity)
        return None

    c, _ = client(policy=spy)
    assert c.get("/ops/queue").status_code == 200
    assert seen == [authz.ANONYMOUS]


def test_the_policy_receives_the_route_path_and_table():
    seen: list[Request_] = []

    def spy(req: Request_) -> str | None:
        seen.append(req)
        return None

    c, _ = client(policy=spy)
    c.post("/query", json={"table": "position", "filters": []})
    # Twice: `guard` asks about the path before the handler runs, and the
    # handler asks about the table once the body has named it.
    assert [(r.path, r.table) for r in seen] == [("/query", None), ("/query", "position")]


def test_health_is_not_behind_the_seam():
    """Liveness carries no data, and gating it would make an unauthorised
    caller unable to discover why."""
    c, _ = client(policy=deny_paths({"/health"}))
    assert c.get("/health").status_code == 200


def test_catalog_is_behind_the_seam_and_lists_only_permitted_tables():
    """/catalog lists every table's name and column types (FRONT4-3): a path
    policy refuses it, and a table policy hides the tables /query refuses."""
    c, _ = client(policy=deny_paths({"/catalog"}))
    assert c.get("/catalog").status_code == 403
    c, _ = client(policy=deny_tables({"position"}))
    resp = c.get("/catalog")
    assert resp.status_code == 200, resp.text
    names = [t["name"] for t in resp.json()["tables"]]
    assert names and "position" not in names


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
    once did not, so a deny_tables policy was bypassed through it."""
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


def _deny_all(req: Request_) -> str | None:
    return f"{req.path} is refused to everyone"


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
def test_a_deny_all_policy_refuses_every_guarded_route(method, path):
    """Each route refused with 403, and before any data is read."""
    c, gw = client(policy=_deny_all)
    url = (
        path.replace("{action}", "start")
        .replace("{process}", "rdb1")
        .replace("{target}", "prod-a")
        .replace("{push_id}", "20261104T000000000Z-00000000")
        .replace("{name}", "markout_curve")
    )
    resp = c.request(method, url, **SAMPLES[(method, path)])
    assert resp.status_code == 403, resp.text
    assert resp.json()["error"] == "Forbidden"
    metadata = {queries.CATALOG, queries.SCHEMA}
    assert [p for p, _, _ in gw.routed if p not in metadata] == []
    assert [p for p, _ in gw.calls if p not in metadata] == []


@pytest.mark.parametrize("path", sorted(UNGUARDED))
def test_a_deny_all_policy_never_sees_the_opt_outs(path):
    seen: list[str] = []

    def spy(req: Request_) -> str | None:
        seen.append(req.path)
        return "refused"

    c, _ = client(policy=spy)
    assert c.get(path).status_code == 200
    assert seen == []


def test_a_denied_table_is_refused_on_coverage_too():
    c, _ = client(policy=deny_tables({"fx_quotes"}))
    r = c.get(
        "/coverage",
        params={"dataset": "fx_quotes", "slice": "", "source_version": "v1"},
    )
    assert r.status_code == 403, r.text
    assert "fx_quotes" in r.text


def test_a_denied_coverage_dataset_is_refused_on_query_too():
    """#1044: require_coverage reads the named dataset's coverage, so a policy
    refusing that dataset must refuse the query - not answer 409 with its gaps."""
    c, gw = client(policy=deny_tables({"etl_coverage"}))
    r = c.post(
        "/query",
        json={
            "table": "trades",
            "filters": [],
            "require_coverage": {
                "dataset": "etl_coverage",
                "slice": "",
                "source_version": "v1",
                "range_from": "2026-09-13T00:00:00Z",
                "range_to": "2026-09-16T00:00:00Z",
            },
        },
    )
    assert r.status_code == 403, r.text
    assert "etl_coverage" in r.json()["detail"]
    metadata = {queries.CATALOG, queries.SCHEMA}
    assert [p for p, _, _ in gw.routed if p not in metadata] == [], "no coverage read"
    assert [p for p, _ in gw.calls if p not in metadata] == []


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
