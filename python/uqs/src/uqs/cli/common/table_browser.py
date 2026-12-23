"""`--interactive`: browse a table in a Textual app, filtering its rows as you type.

Every table-printing command builds a Rich `Table` and hands it to `show`,
which prints it - or, with `--interactive`, opens it here. Reading the cells
back off the Rich table, rather than asking each command for its rows again,
keeps one rendering per command: the colours and dimming a command chose
(`down` in red, a configured port dimmed) are what the browser shows too.

Typing filters (see table_filter.py); up/down and page keys move through the
rows; Enter exits and prints the highlighted row, tab-separated, so a run id
or a process name can be picked and piped; Escape exits printing nothing.

A command that hands in a `refresh` gets `R` to re-read the table on demand
(`ctrl+r` when it has no row actions, because the filter box then holds focus
and takes every printable key),
and with `every` it also re-reads it on a timer - `schema -i` does, every five
seconds, so a table filling up can be watched. A timed re-read is quiet: it
keeps the filter and the highlighted row, notes the time under the filter box,
and says something only when the read fails. A tick that lands while an
action or another read is still running is skipped rather than queued.
A command may also hand in ROW ACTIONS - `status` gives s/x/r to start, stop
and restart the highlighted process. Then a letter is a command, not a filter
character, so the table holds focus and `/` opens the filter; Enter or Escape
there returns to the table. Each action runs in a worker thread, so the screen
stays live, and is followed by the command's `refresh`, which re-reads the
table so the change shows.

Textual is imported only when a browser actually opens, so the plain path -
every command without the flag - starts no slower than before.
"""

from __future__ import annotations

import sys
import time
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from typing import TYPE_CHECKING

from rich.console import Console, RenderableType
from rich.table import Table
from rich.text import Text

from uqs.cli.common.table_filter import Hits, filter_rows
from uqs.paths import UqsError

if TYPE_CHECKING:
    from textual.app import App

MATCH_STYLE = "bold reverse"


@dataclass(frozen=True)
class RowAction:
    """A key that acts on the highlighted row.

    `run` takes the row as {header: plain text} and returns what to tell the
    user; it raises UqsError to report a failure instead.
    """

    key: str
    label: str
    run: Callable[[dict[str, str]], str]


def as_text(cell: RenderableType) -> Text:
    """A Rich table cell as styled text: markup strings parsed, Text copied."""
    if isinstance(cell, Text):
        return cell.copy()
    if isinstance(cell, str):
        return Text.from_markup(cell)
    return Text(str(cell))


def table_cells(table: Table) -> tuple[list[str], list[list[Text]]]:
    """A Rich table's headers and rows, read back off its columns."""
    headers = [str(column.header) for column in table.columns]
    columns = [list(column.cells) for column in table.columns]
    rows = [
        [as_text(cells[index]) if index < len(cells) else Text() for cells in columns]
        for index in range(table.row_count)
    ]
    return headers, rows


def highlighted(cell: Text, positions: set[int] | None) -> Text:
    """The cell with the characters a filter matched on picked out."""
    if not positions:
        return cell
    shown = cell.copy()
    for position in positions:
        shown.stylize(MATCH_STYLE, position, position + 1)
    return shown


def browser(
    title: str,
    headers: list[str],
    rows: list[list[Text]],
    actions: Sequence[RowAction] = (),
    refresh: Callable[[], Table] | None = None,
    every: float | None = None,
) -> App[list[str] | None]:
    """The Textual app for one table. Its result is the chosen row's cells, or None."""
    from textual.app import App, ComposeResult
    from textual.binding import Binding
    from textual.widgets import DataTable, Footer, Input, Static

    by_key = {action.key: action for action in actions}

    class TableBrowser(App[list[str] | None]):
        TITLE = title
        CSS = "#count { height: 1; color: $text-muted; padding: 0 1; }"
        # priority: the filter box keeps focus throughout (or, with actions,
        # whenever it is open), and would otherwise take Enter as its own
        # submit and the arrows as nothing at all.
        BINDINGS = [
            Binding("escape", "leave", "Quit"),
            Binding("enter", "choose", "Print row", priority=True),
            Binding("down", "move(1)", "Down", show=False, priority=True),
            Binding("up", "move(-1)", "Up", show=False, priority=True),
            Binding("pagedown", "move(20)", show=False, priority=True),
            Binding("pageup", "move(-20)", show=False, priority=True),
            *(
                [Binding("slash", "open_filter", "Filter")]
                + [Binding(a.key, f"act('{a.key}')", a.label) for a in actions]
                if actions
                else []
            ),
            *(
                [Binding("R" if actions else "ctrl+r", "reload", "Refresh")]
                if refresh is not None
                else []
            ),
        ]

        def __init__(self) -> None:
            super().__init__()
            self.rows = rows
            self.plain = [[cell.plain for cell in row] for row in rows]
            self.busy = False
            self.refreshed: str | None = None

        def compose(self) -> ComposeResult:
            hint = "filter: type to fuzzy-match any cell, space for AND"
            yield Input(placeholder=hint + ("; Enter returns to the table" if actions else ""))
            yield Static(id="count")
            yield DataTable(zebra_stripes=True, cursor_type="row")
            yield Footer()

        def on_mount(self) -> None:
            self.query_one(DataTable).add_columns(*headers)
            self.refill("")
            (self.query_one(DataTable) if actions else self.query_one(Input)).focus()
            if refresh is not None and every:
                self.set_interval(every, self.tick)

        def on_input_changed(self, event: Input.Changed) -> None:
            self.refill(event.value)

        def refill(self, query: str, held: list[str] | None = None) -> None:
            """Redraw the rows for `query`, keeping the cursor on the row it was on.

            `held` is the cells of the row to stay on (its first cell alone, when
            a refresh changed the rest and only one row has it); without it, the row
            under the cursor now. A reorder moves rows under a cursor that
            keeps its index, and the stop key acts on whatever is under it, so
            the cursor follows the row, and falls back to its index only when
            that row is gone.
            """
            table = self.query_one(DataTable)
            at = table.cursor_row
            if held is None:
                index = self.highlighted_index()
                held = self.plain[index] if index is not None and self.plain[index] else None
            table.clear()
            kept: list[tuple[int, Hits]] = filter_rows(self.plain, query)
            for index, hits in kept:
                cells = [
                    highlighted(cell, hits.get(col)) for col, cell in enumerate(self.rows[index])
                ]
                table.add_row(*cells, key=str(index), height=None)
            if table.row_count:
                shown = [self.plain[index] for index, _ in kept]
                follow = [i for i, cells in enumerate(shown) if cells == held]
                if held is not None and not follow:
                    follow = [i for i, cells in enumerate(shown) if cells[:1] == held[:1]]
                    follow = follow if len(follow) == 1 else []
                to = (
                    follow[0]
                    if held is not None and follow
                    else min(max(at, 0), table.row_count - 1)
                )
                table.move_cursor(row=to)
            count = f"{len(kept)} of {len(self.rows)} rows"
            if every and refresh is not None:
                when = f"refreshed {self.refreshed}" if self.refreshed else "not refreshed yet"
                count += f" - {when}, every {every:g}s"
            self.query_one("#count", Static).update(count)

        def filtering(self) -> bool:
            return bool(actions) and self.query_one(Input).has_focus

        def highlighted_index(self) -> int | None:
            table = self.query_one(DataTable)
            if not table.row_count:
                return None
            key = table.coordinate_to_cell_key(table.cursor_coordinate).row_key.value
            return int(key or 0)

        def action_move(self, delta: int) -> None:
            table = self.query_one(DataTable)
            if table.row_count:
                row = min(max(table.cursor_row + delta, 0), table.row_count - 1)
                table.move_cursor(row=row)

        def action_choose(self) -> None:
            if self.filtering():
                self.query_one(DataTable).focus()
                return
            index = self.highlighted_index()
            if index is not None:
                self.exit(self.plain[index])

        def action_leave(self) -> None:
            if self.filtering():
                self.query_one(DataTable).focus()
            else:
                self.exit(None)

        def action_open_filter(self) -> None:
            self.query_one(Input).focus()

        def action_act(self, key: str) -> None:
            index = self.highlighted_index()
            if index is None:
                return
            if self.busy:
                self.notify("still running the last one", severity="warning")
                return
            action = by_key[key]
            row = dict(zip(headers, self.plain[index], strict=False))
            self.busy = True
            self.notify(f"{action.label}...")
            self.run_worker(lambda: self.perform(action, row), thread=True)

        def action_reload(self) -> None:
            if self.busy:
                self.notify("still running the last one", severity="warning")
                return
            self.busy = True
            self.notify("Refreshing...")
            self.run_worker(self.reread, thread=True)

        def tick(self) -> None:
            """The timer: re-read quietly, unless something is still running."""
            if self.busy:
                return
            self.busy = True
            self.run_worker(lambda: self.reread(quiet=True), thread=True)

        def reread(self, quiet: bool = False) -> None:
            """In a worker thread: re-read the table, with no action first."""
            assert refresh is not None  # bound only when there is one
            try:
                fresh = table_cells(refresh())[1]
            except Exception as exc:  # noqa: BLE001 - shown, never crashes the app
                self.call_from_thread(self.finish, None, f"could not refresh: {exc}", False)
                return
            self.call_from_thread(self.finish, fresh, "" if quiet else "refreshed", True)

        def perform(self, action: RowAction, row: dict[str, str]) -> None:
            """In a worker thread: run the action, then re-read the table."""
            try:
                message = action.run(row)
            except Exception as exc:  # noqa: BLE001 - shown, never crashes the app
                self.call_from_thread(self.finish, None, str(exc), False)
                return
            fresh = None
            if refresh is not None:
                try:
                    fresh = table_cells(refresh())[1]
                except Exception as exc:  # noqa: BLE001
                    message += f" - the table could not be re-read: {exc}"
            self.call_from_thread(self.finish, fresh, message, True)

        def finish(self, fresh: list[list[Text]] | None, message: str, ok: bool) -> None:
            self.busy = False
            if fresh is not None:
                index = self.highlighted_index()
                held = self.plain[index] if index is not None and self.plain[index] else None
                self.refreshed = time.strftime("%H:%M:%S")
                self.rows = fresh
                self.plain = [[cell.plain for cell in row] for row in fresh]
                self.refill(self.query_one(Input).value, held)
            if message:
                self.notify(message, severity="information" if ok else "error", timeout=8)

    return TableBrowser()


def show(
    table: Table,
    interactive: bool,
    console: Console,
    actions: Sequence[RowAction] = (),
    refresh: Callable[[], Table] | None = None,
    every: float | None = None,
) -> None:
    """Print `table`, or with `interactive` browse it and print the row chosen.

    Refused off a terminal: a browser cannot draw into a pipe, and a script
    that passed the flag by mistake should fail rather than hang.
    """
    if not interactive:
        console.print(table)
        return
    if not (sys.stdin.isatty() and sys.stdout.isatty()):
        raise UqsError("--interactive needs a terminal; drop it to print the table")
    headers, rows = table_cells(table)
    chosen = browser(str(table.title or ""), headers, rows, actions, refresh, every).run()
    if chosen is not None:
        console.print("\t".join(chosen), markup=False, highlight=False, soft_wrap=True)
