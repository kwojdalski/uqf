"""GET /catalog: the queryable surface."""

from __future__ import annotations

from fastapi import FastAPI, Request

from uqf_frontend import catalog
from uqf_frontend.config import Settings
from uqf_frontend.models.query import CatalogResponse, ColumnInfo, TableInfo
from uqf_frontend.routes.common import ScopeOf


def install(app: FastAPI, *, settings: Settings) -> None:
    """Add these routes to *app*. Called by create_app in the order its
    routes are declared: FastAPI lists the OpenAPI paths in registration
    order, and test_openapi_snapshot.py holds that order."""

    # Behind the access policy as desk:read (FRONT4-3): every table's name and
    # column types is what a closed policy refuses, as /openapi.json's shapes.
    @app.get("/catalog", response_model=CatalogResponse)
    def get_catalog(request: Request, scope: ScopeOf) -> CatalogResponse:
        return CatalogResponse(
            tables=[
                TableInfo(
                    name=t.name,
                    description=t.description,
                    columns=[
                        ColumnInfo(
                            name=c,
                            type=qt.value,  # held to ColumnType by test_browsable_types
                            filterable=c in t.filterable,
                            operators=catalog.column_operators(qt, c in t.filterable),
                            decimals=t.decimals_for(c),
                        )
                        for c, qt in t.columns.items()
                    ],
                )
                for t in scope.catalog.tables().values()
            ],
            operators=sorted(catalog.OPERATORS),
            max_rows=settings.max_rows,
        )
