"""The plan table `uqs job install` shows before it copies or links anything.

Its own module so cli/job/install.py, the wizard around it, stays within its line budget.
"""

from __future__ import annotations

from pathlib import Path

from rich.table import Table
from rich.text import Text

from uqs.stack.install import Item, Status

_STATUS_STYLE = {
    Status.NEW: "green",
    Status.SAME: "dim",
    Status.CONFLICT: "bold yellow",
    Status.SKIPPED: "red",
}


def plan_table(items: list[Item], sidecar: Path, repo_root: Path) -> Table:
    """One row per sidecar file: its kind, what it declares, where it goes and its status."""
    table = Table(title="Plan", title_justify="left", header_style="bold cyan", expand=False)
    table.add_column("File", no_wrap=True)
    table.add_column("Kind", no_wrap=True)
    table.add_column("Declares")
    # The folder only: a file keeps its name, so the full path would repeat it.
    table.add_column("Into", no_wrap=True)
    table.add_column("Status")
    for item in items:
        status = Text(item.status.value, style=_STATUS_STYLE[item.status])
        if item.reason:
            status.append(f"\n{item.reason}", style="dim")
        table.add_row(
            str(item.source.relative_to(sidecar)),
            item.kind.value if item.kind else "-",
            ", ".join(item.names) or "-",
            f"{item.destination.parent.relative_to(repo_root)}/" if item.destination else "-",
            status,
        )
    return table
