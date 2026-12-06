"""What the CLI console colors on its own (#3118): the log highlighter's rule, one span per
value, never over a command's own styling, and nothing at all without a terminal."""

from __future__ import annotations

import io
import json
import sys

import pytest
from rich.console import Console
from rich.text import Text

from uqs.attach import backfill_plan as planning
from uqs.cli.common import rendering
from uqs.cli.common.json_out import emit, plain

PLAN = {
    "job": "duckdb_deals_backfill",
    "attachment": "pb-uat",
    "destination": {
        "hdb_dir": "/data/uqf/hdb",
        "base_port": 6000,
        "host": "testhost",
        "identity": "6000@testhost",
        "state_dir": "/data/uqf/state",
    },
    "source": {"name": "duckdb_deals", "live": True},
    "dataset": "duckdb_deals",
    "source_version": "v1.2.3",
    "range_from": "2026-11-27T00:00:00+00:00",
    "range_to": "2026-11-29T00:00:00+00:00",
    "conflict_policy": "upsert",
    "reload_owed": False,
    "windows": [
        {
            "range_from": "2026-11-27T00:00:00+00:00",
            "range_to": "2026-11-28T00:00:00+00:00",
            "decision": "fetch",
        }
    ],
    "coverage": {"fetch": 1, "covered": 0, "deferred": 0},
    "native_partitions": [{"date": "2026-11-27", "exists": True, "has_dataset": False}],
    "writers": ["rdb1", "wdb1"],
    "coordination": {
        "active_date": "2026-12-02",
        "last_writable_date": "2026-12-01",
        "writes_stop_at": "2026-12-02T23:00:00+00:00",
        "eod_guard_minutes": 60,
        "filesystem": "local",
        "warnings": ["wdb1 sorted at 2026.12.01D23:59:59.123456789"],
        "eod_fence_bypassed": False,
    },
    "overrides": [],
    "beside_the_root": {"staging": "/data/uqf/hdb.staging", "write_lock": "/data/uqf/hdb.lock"},
    "reload_targets": [
        {"process": "hdb1", "host": "testhost", "port": 6003},
        {"process": "hdb2", "host": "testhost", "port": 6004},
    ],
    "gateway_targets": [{"process": "gw1", "host": "testhost", "port": 6007}],
    "readers_not_serving": [{"process": "hdb3", "detail": "not serving /data/uqf/hdb"}],
    "mutates": False,
}


def _terminal() -> rendering.CliConsole:
    return rendering.CliConsole(force_terminal=True, color_system="truecolor", width=300)


def _printed(text: str, **kw) -> list[Text]:
    """`text` as a terminal shows it, one Text per line with the styles it was printed in."""
    out = _terminal()
    with out.capture() as cap:
        out.print(text, **kw)
    return list(Text.from_ansi(cap.get()).split("\n"))


def _spans(line: Text) -> list[tuple[str, str]]:
    return [(line.plain[s.start : s.end], str(s.style)) for s in line.spans]


def _plan_line(prefix: str) -> list[tuple[str, str]]:
    [line] = [
        t for t in _printed(planning.render(PLAN), markup=False) if t.plain.startswith(prefix)
    ]
    return _spans(line)


def test_a_date_only_value_is_one_green_span_wherever_the_plan_prints_it():
    assert _plan_line("    2026-11-27") == [("2026-11-27", "color(2)")]
    assert _plan_line("  coordination")[:2] == [
        ("2026-12-02", "color(2)"),
        ("2026-12-01", "color(2)"),
    ]


def test_a_timestamp_with_its_utc_offset_is_one_span_not_fragments():
    stamps = [("2026-11-27T00:00:00+00:00", "color(2)"), ("2026-11-29T00:00:00+00:00", "color(2)")]
    assert _plan_line("  range") == stamps
    assert _plan_line("    fetch") == [stamps[0], ("2026-11-28T00:00:00+00:00", "color(2)")]
    assert _plan_line("  coordination")[2] == ("2026-12-02T23:00:00+00:00", "color(2)")
    for stamp in ("2026-12-02T22:00:00Z", "2026-12-02T10:11:12.123456-05:00"):
        [line] = _printed(f"next run {stamp}.")
        assert _spans(line) == [(stamp, "color(2)")]


@pytest.mark.parametrize(
    "stamp",
    ["2026.12.01D23:59:59.123456789", "2026.11.27D00:00:00", "2026.11.27", "0D00:00:01.5"],
)
def test_a_q_temporal_is_one_span_as_written(stamp):
    [line] = _printed(f"[{stamp}, later)", markup=False)
    assert _spans(line) == [(stamp, "color(2)")]


def test_every_process_name_prints_alike_with_or_without_a_port():
    """hdb1:6003 colored `db1:6003` - not the h - as an IPv6 address; a bare name nothing."""
    for prefix in ("  reload", "  writes it", "    not reloaded"):
        assert _plan_line(prefix) == [], prefix
    [line] = _printed("readers hdb1, hdb2:6004, gw1:6020, prodhost:22 and 127.0.0.1:5010")
    assert _spans(line) == []


def test_numbers_paths_and_versions_in_prose_are_not_colored():
    [line] = _printed("pid 41234 wrote 1,204 row(s) to /data/uqf/hdb (20%) with uqs 0.14.2")
    assert _spans(line) == []


def test_symbols_ids_and_key_values_follow_the_log_convention():
    uuid = "3f2a9c1e-4b5d-4e6f-8a9b-0c1d2e3f4a5b"
    [line] = _printed(f"`trade`quote run {uuid} with level=5")
    assert _spans(line) == [
        ("`trade", "color(3)"),
        ("`quote", "color(3)"),
        (uuid, "color(12)"),
        ("5", "color(5)"),
    ]


def test_a_command_s_own_styling_wins_over_the_highlighter():
    [held] = _printed("[yellow]held duckdb_deals 2026.11.27[/] then 2026.11.28")
    assert _spans(held) == [
        ("held duckdb_deals 2026.11.27", "color(3)"),
        ("2026.11.28", "color(2)"),
    ]
    [warning] = _printed("warning: q 2025.01.17 at /opt/kx/q", style="yellow", markup=False)
    assert _spans(warning) == [("warning: q 2025.01.17 at /opt/kx/q", "color(3)")]


def test_piped_output_is_the_same_bytes_as_before_and_carries_no_color(monkeypatch):
    """No terminal: the text Rich's own console printed, character for character."""
    text = planning.render(PLAN)
    monkeypatch.setattr(sys, "stdout", io.StringIO())
    ours = rendering.console()
    before = Console(width=rendering.UNBOUNDED_WIDTH, soft_wrap=True)
    for made in (ours, before):
        made.file = io.StringIO()
        made.print(text, markup=False)
        made.print("[dim]waiting (pid 41234)[/] at 2026.11.27D00:00:00")
    assert isinstance(ours, rendering.CliConsole)
    assert ours.file.getvalue() == before.file.getvalue()  # ty: ignore[unresolved-attribute]
    assert "\x1b" not in ours.file.getvalue()  # ty: ignore[unresolved-attribute]


def test_json_output_is_the_document_alone(capsys):
    emit(PLAN)
    out = capsys.readouterr().out
    assert out == json.dumps(plain(PLAN), indent=2) + "\n" and "\x1b" not in out
