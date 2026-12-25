"""Regression tests for the 2026-12-19 frontend API sweep (one per fix)."""

from __future__ import annotations

import pytest
from fastapi.testclient import TestClient
from pydantic import ValidationError

from uqf_frontend.app import create_app
from uqf_frontend.config import Settings
from uqf_frontend.gateway import FakeGateway
from uqf_frontend.models.activity import BrowserDropIn, BrowserEventIn
from uqf_frontend.models.config_push import ConfigPushOpenRequest
from uqf_frontend.models.settings import RuntimeSettingsBody


def test_compare_with_source_version_needs_coverage_read(tmp_path):
    policy = tmp_path / "policy.csv"
    policy.write_text("p, *, desk, read\np, *, compare, read\n")
    client = TestClient(create_app(gateway=FakeGateway(), settings=Settings(policy_file=policy)))
    body = {
        "left": "local",
        "right": "local",
        "tables": ["trades"],
        "range_from": "2026-01-01T00:00:00Z",
        "range_to": "2026-01-02T00:00:00Z",
        "source_version": "v1",
        "slice": "",
    }
    r = client.post("/compare", json=body)
    assert r.status_code == 403, r.text
    assert "coverage:read" in r.text


@pytest.mark.parametrize("bad", [True, "7"])
def test_runtime_settings_ints_are_strict(bad):
    fields = {n: 5 for n, f in RuntimeSettingsBody.model_fields.items() if f.annotation is int}
    assert len(fields) == 8
    for name in fields:
        with pytest.raises(ValidationError):
            RuntimeSettingsBody.model_validate({"activity_level": "actions", **fields, name: bad})


@pytest.mark.parametrize(
    "field,bad",
    [
        ("file_count", True),
        ("file_count", "1"),
        # an empty push would cost retention a restorable one
        ("file_count", 0),
        ("total_bytes", True),
        ("total_bytes", 2**64),
    ],
)
def test_config_push_open_ints_are_strict_and_bounded(field, bad):
    body = {"config_dir": "shared/config", "file_count": 1, "total_bytes": 1, "confirmed": True}
    ConfigPushOpenRequest.model_validate(body)
    with pytest.raises(ValidationError):
        ConfigPushOpenRequest.model_validate({**body, field: bad})


@pytest.mark.parametrize("bad", [True, "7"])
def test_browser_numbers_are_strict(bad):
    with pytest.raises(ValidationError):
        BrowserDropIn.model_validate({"level": "actions", "reason": "sampled", "count": bad})
    assert BrowserEventIn.model_fields["duration_ms"].metadata
    with pytest.raises(ValidationError):
        BrowserEventIn.model_validate(
            {
                "event_id": "e" * 12,
                "session_id": "s" * 10,
                "time": "2026-12-19T00:00:00Z",
                "kind": "navigate",
                "action": "view.open",
                "trigger": "pointer",
                "duration_ms": bad,
            }
        )


@pytest.mark.parametrize("path", ["/health", "/settings", "/activity", "/me/capabilities"])
def test_a_malformed_target_header_is_ignored_by_neutral_routes(path):
    client = TestClient(create_app(gateway=FakeGateway(), settings=Settings()))
    r = client.get(path, headers={"x-uqf-target": "bad name!"})
    assert r.status_code != 422, r.text
    assert client.get("/catalog", headers={"x-uqf-target": "bad name!"}).status_code == 422


@pytest.mark.parametrize("raw", [" all ", "all\n", "\tall"])
def test_a_lifecycle_selector_is_stripped_before_torq_sh_sees_it(raw):
    from uqf_frontend.models.control import LifecycleRequest

    assert LifecycleRequest(procs=raw).procs == "all"
    with pytest.raises(ValidationError):
        LifecycleRequest(procs="  ")


def _document() -> dict:
    return create_app(gateway=FakeGateway(), settings=Settings()).openapi()


def test_the_document_declares_the_error_shape_served_not_fastapis():
    doc = _document()
    responses = doc["paths"]["/query"]["post"]["responses"]
    for status in ("422", "default"):
        ref = responses[status]["content"]["application/json"]["schema"]["$ref"]
        assert ref.endswith("/ErrorResponse")
    assert "HTTPValidationError" not in doc["components"]["schemas"]
    assert doc["components"]["schemas"]["ErrorResponse"]["properties"]["detail"]["type"] == "string"


def test_the_export_declares_the_types_it_serves():
    ok = _document()["paths"]["/activity/export"]["get"]["responses"]["200"]
    assert set(ok["content"]) == {"application/x-ndjson", "text/csv", "text/plain"}


def test_an_upload_declares_its_binary_body():
    body = _document()["paths"]["/services/{target}/files"]["put"]["requestBody"]
    assert body["required"] is True
    assert body["content"]["application/octet-stream"]["schema"]["format"] == "binary"


def test_the_lifecycle_document_says_when_confirmed_is_required():
    schema = _document()["components"]["schemas"]["LifecycleRequest"]
    assert "stop" in schema["properties"]["confirmed"]["description"]
