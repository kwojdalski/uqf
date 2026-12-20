"""POST /compare: two endpoints' tables over one window (#2033)."""

from __future__ import annotations

from collections.abc import Callable
from typing import Any

from fastapi import FastAPI, Request

from uqf_frontend import compare, queries, workspaces, write_guard
from uqf_frontend.catalog import QType
from uqf_frontend.config import Settings
from uqf_frontend.errors import GatewayUnavailable, WriteTokenRequired
from uqf_frontend.models.compare import CompareRequest, CompareResponse
from uqf_frontend.routes.common import require_feature, require_target_access


def install(app: FastAPI, *, settings: Settings, _tunnel_gate: Callable[[str], None]) -> None:
    """Add these routes to *app*. Called by create_app in the order its
    routes are declared: FastAPI lists the OpenAPI paths in registration
    order, and test_openapi_snapshot.py holds that order."""

    @app.post("/compare", response_model=CompareResponse)
    def post_compare(request: Request, req: CompareRequest) -> CompareResponse:
        """One or more tables on two endpoints - this stack (`local`) or a
        registered target - over an explicit window, as `uqs data diff --json`
        compares them (compare.py). Each table must be one this stack's
        catalog lists, and is put to the policy, like /query's; each side is
        read to at most max_rows. A target side is held to what /services/{target}/... is,
        since only the body names it (#2066): the write token while writes
        are on (the middleware's gates - by path, and `_reaches_target`'s by
        header on scoped routes, #2067 - cannot see a side named in the body),
        services:read, and remote operations, as it is reached over ssh with
        the operator's key. The Host check ran in the middleware already."""
        # The diff carries row data - each row's key, and both sides of every
        # column that differs - so it is refused as /query is to a caller
        # without desk:read, before any side is reached (#3344), as a chart
        # is refused as its view is (#2476).
        require_feature(request, "desk", "read")
        if req.source_version is not None:
            # Each side's coverage is read: the coverage view, as /query's
            # require_coverage holds it (#3344).
            require_feature(request, "coverage", "read")
        targets = compare.sides(req.left, req.right)
        if targets and settings.enable_writes:
            refused = write_guard.token_refusal(
                settings, request.headers.get("authorization"), write_guard.OVER_SSH
            )
            if refused is not None:
                raise WriteTokenRequired(refused)
        for name in targets:
            require_target_access(request, f"target {name}")
        if targets:
            _tunnel_gate("a comparison with a target")
        # The catalog first, as /query does (#2524): a comparison reads only
        # what the browser may browse, and an unknown table is a 422. This
        # stack's catalog when it is a side, else the left target's; a side
        # that cannot be reached hands over to the other - it is the
        # comparison's own outcome, endpoint_unavailable, whichever box it was
        # picked in, never a 502/503 here (#3185).
        # Each filter is held to /query's validators on every table it is
        # applied to (TWINS-11): q's text parser typed some values /query
        # refuses - 0Wi, a timestamp with a lowercase z - and read others
        # another way. Its types then render each value as q reads it alike.
        # A value typed as text is typed by its column first (#3344): the
        # Compare view sends `size gt 100` as "100", which /query's coercion
        # refuses for a long column.
        filters: list[tuple[str, str, Any]] = [(f.column, f.op, f.value) for f in req.filters]
        types: dict[str, QType] = {}
        order = sorted(dict.fromkeys((req.left, req.right)), key=lambda s: s != compare.LOCAL)
        for side in order:
            try:
                with request.app.state.workspaces.lease(side) as scope:
                    for table in req.tables:
                        tbl = scope.catalog.table(table)
                        queries.build_filters(
                            tbl,
                            [
                                (column, op, compare.typed_value(value, tbl.columns.get(column)))
                                for column, op, value in filters
                            ],
                        )
                        for column, _, _ in filters:
                            types.setdefault(column, tbl.columns[column])
                break
            except workspaces.TargetUnavailable, GatewayUnavailable:
                continue  # neither side reachable: uqs reports both as unavailable
        return CompareResponse(**compare.run(settings, req, types))
