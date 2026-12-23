"""--interactive's browser, driven headless through Textual's pilot."""

from __future__ import annotations

import asyncio

import pytest
from rich.console import Console
from rich.table import Table
from textual.widgets import DataTable, Input

from uqs.cli.common import table_browser
from uqs.paths import UqsError


def sample() -> Table:
    table = Table(title="processes (3)")
    for col in ("Process", "Status"):
        table.add_column(col)
    table.add_row("rdb1", "[green]up[/]")
    table.add_row("hdb1", "[red]down[/]")
    table.add_row("uqs_plant_q", "[green]up[/]")
    return table


def drive(keys: list[str]) -> tuple[list[str] | None, int]:
    """Press `keys` in a browser over sample(); its result and the rows left showing."""
    headers, rows = table_browser.table_cells(sample())
    app = table_browser.browser("processes", headers, rows)

    async def run() -> int:
        async with app.run_test() as pilot:
            await pilot.press(*keys)
            await pilot.pause()
            shown = app.query_one(DataTable).row_count
            if app.is_running:
                await pilot.press("escape")
            return shown

    shown = asyncio.run(run())
    return app.return_value, shown


def test_cells_are_read_back_as_plain_text_without_markup():
    headers, rows = table_browser.table_cells(sample())
    assert headers == ["Process", "Status"]
    assert [[cell.plain for cell in row] for row in rows] == [
        ["rdb1", "up"],
        ["hdb1", "down"],
        ["uqs_plant_q", "up"],
    ]


def test_typing_filters_the_rows():
    _, shown = drive(["u"])
    assert shown == 2


def test_typing_matches_markup_free_text():
    # "green" is in the markup of two cells, and in the text of none.
    _, shown = drive(list("green"))
    assert shown == 0


def test_enter_returns_the_highlighted_filtered_row():
    chosen, _ = drive(["d", "o", "w", "n", "enter"])
    assert chosen == ["hdb1", "down"]


def test_down_then_enter_picks_the_next_row():
    chosen, _ = drive(["down", "enter"])
    assert chosen == ["hdb1", "down"]


def test_escape_returns_nothing():
    chosen, _ = drive(["escape"])
    assert chosen is None


def test_matched_characters_are_highlighted():
    cell = table_browser.highlighted(table_browser.as_text("[green]up[/]"), {0})
    styles = [str(span.style) for span in cell.spans if span.start == 0 and span.end == 1]
    assert table_browser.MATCH_STYLE in styles


def test_off_a_terminal_interactive_is_refused():
    # pytest captures stdout, so this runs off a terminal as a pipe would.
    with pytest.raises(UqsError, match="needs a terminal"):
        table_browser.show(sample(), True, Console())


def test_without_the_flag_the_table_is_printed():
    console = Console(record=True, width=80)
    table_browser.show(sample(), False, console)
    assert "uqs_plant_q" in console.export_text()


def test_every_re_reads_the_table_on_a_timer_keeping_the_filter():
    reads = []

    def refresh() -> Table:
        reads.append(1)
        table = sample()
        table.add_row("rdb2", "[green]up[/]")
        return table

    headers, rows = table_browser.table_cells(sample())
    app = table_browser.browser("processes", headers, rows, refresh=refresh, every=0.05)

    async def run() -> tuple[int, str]:
        async with app.run_test() as pilot:
            await pilot.press("r", "d", "b")
            count = ""
            for _ in range(50):
                await pilot.pause(0.05)
                count = str(app.query_one("#count").render())
                if "refreshed " in count:
                    break
            shown = app.query_one(DataTable).row_count
            await pilot.press("escape")
            return shown, count

    shown, count = asyncio.run(run())
    assert reads, "the timer never re-read the table"
    assert shown == 2  # rdb1 and the new rdb2, still filtered by "rdb"
    assert "refreshed" in count and "every 0.05s" in count


def test_without_every_nothing_re_reads_on_its_own():
    reads = []

    def refresh() -> Table:
        reads.append(1)
        return sample()

    headers, rows = table_browser.table_cells(sample())
    app = table_browser.browser("processes", headers, rows, refresh=refresh)

    async def run() -> None:
        async with app.run_test() as pilot:
            await pilot.pause(0.3)
            await pilot.press("escape")

    asyncio.run(run())
    assert reads == []


def named(*names: str) -> Table:
    table = Table()
    for col in ("Process", "Status"):
        table.add_column(col)
    for name in names:
        table.add_row(name, "up")
    return table


def test_a_refresh_keeps_the_highlighted_row_not_its_position():
    order = [["rdb1", "wdb1", "hdb1"]]
    stopped: list[str] = []
    action = table_browser.RowAction(
        "x", "Stop", lambda row: stopped.append(row["Process"]) or "ok"
    )
    headers, rows = table_browser.table_cells(named(*order[0]))
    app = table_browser.browser(
        "t", headers, rows, actions=[action], refresh=lambda: named(*order[0]), every=0.1
    )

    async def run() -> None:
        async with app.run_test() as pilot:
            await pilot.press("down")
            await pilot.pause()
            order[0] = ["feed1", "rdb1", "wdb1", "hdb1"]
            for _ in range(40):
                await pilot.pause(0.05)
                if len(app.query_one(DataTable).rows) == 4:
                    break
            await pilot.pause(0.1)
            await pilot.press("x")
            await pilot.pause(0.3)
            await pilot.press("escape")

    asyncio.run(run())
    assert stopped == ["wdb1"]


def test_refresh_key_works_while_the_filter_box_holds_focus():
    reads: list[int] = []

    def refresh() -> Table:
        reads.append(1)
        return sample()

    headers, rows = table_browser.table_cells(sample())
    app = table_browser.browser("t", headers, rows, refresh=refresh)

    async def run() -> str:
        async with app.run_test() as pilot:
            await pilot.press("ctrl+r")
            await pilot.pause(0.3)
            value = app.query_one(Input).value
            await pilot.press("escape")
            return value

    assert asyncio.run(run()) == ""
    assert reads == [1]


def test_a_filter_keeps_the_cursor_on_its_row_when_another_shares_the_first_cell():
    """Three rows start "w1": the cursor on the third came back on the first."""
    table = Table()
    for col in ("Worker", "Day"):
        table.add_column(col)
    for day in ("mon", "tue", "wed"):
        table.add_row("w1", day)
    headers, rows = table_browser.table_cells(table)
    app = table_browser.browser("t", headers, rows)

    async def run() -> None:
        async with app.run_test() as pilot:
            await pilot.press("down", "down", "w")
            await pilot.pause()
            await pilot.press("enter")

    asyncio.run(run())
    assert app.return_value == ["w1", "wed"]
