"""/charts: prepared charts (#2044)."""

from __future__ import annotations

import typing
from typing import Any

from fastapi import Body, Depends, FastAPI, Request

from uqf_frontend import charts, workspaces
from uqf_frontend.models.charts import ChartInfo, ChartResponse, ChartsResponse
from uqf_frontend.routes.common import (
    ScopeOf,
    require_feature,
    require_target_access,
    run_policy,
)


def refuse_local_only(name: str, request: Request) -> None:
    """Refuse a chart that reads only this server's files in a target
    workspace, before ScopeOf leases the target's scope: that opened its ssh
    for nothing, and an unreachable target answered 502 where the chart meant
    409 TargetNotScoped (FRONT4-6). A dependency, declared before ScopeOf, so
    it runs first."""
    target = workspaces.requested(request.headers)
    if target == workspaces.LOCAL or name not in charts.CHARTS:
        return
    require_target_access(request, f"workspace {target}")
    charts.refuse_outside_local(charts.CHARTS[name], target)


def install(app: FastAPI) -> None:
    """Add these routes to *app*. Called by create_app in the order its
    routes are declared: FastAPI lists the OpenAPI paths in registration
    order, and test_openapi_snapshot.py holds that order."""

    @app.get("/charts", response_model=ChartsResponse)
    def list_charts() -> ChartsResponse:
        """Every prepared chart and the schema of its parameters (#2044)."""
        return ChartsResponse(
            charts=[
                ChartInfo(
                    name=c.name,
                    title=c.title,
                    description=c.description,
                    point_limit=c.max_points,
                    params=c.params.model_json_schema(),
                )
                for c in charts.CHARTS.values()
            ]
        )

    @app.post("/charts/{name}", response_model=ChartResponse)
    def draw_chart(
        name: str,
        request: Request,
        body: typing.Annotated[dict[str, Any], Body()],
        _local: typing.Annotated[None, Depends(refuse_local_only)],
        scope: ScopeOf,
    ) -> ChartResponse:
        """One prepared chart's figure. The body is validated against the
        chart's own schema; it reads only through the chart's vetted query
        (charts.py), and a table it reads is put to the policy like /query's.
        It needs the feature of the view whose data it reads, as well as
        charts:read (#2476)."""
        chart = charts.chart(name)
        require_feature(request, *chart.requires)
        drawn = charts.render(
            chart,
            charts.Sources(
                gateway=scope.gateway,
                catalog=scope.catalog,
                fleet=scope.fleet,
                settings=scope.settings,
                authorize=lambda table: run_policy(request, table=table),
                target=scope.target,
            ),
            body,
        )
        return ChartResponse(name=chart.name, **vars(drawn))
