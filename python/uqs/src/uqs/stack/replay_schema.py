"""A day logged under other columns than the replay's schema gives them is not replayed.

A tickerplant log holds each row as a list of columns, and TorQ's replay inserts that list into
the table of `-schemafile`. One column more or less, or one of another type, and it fails every
row, counts them and carries on: the table's day, deleted first, is saved empty and the run says
"replay complete". A renamed column it takes, under the new name. What the plant recorded with
each log (stpmeta's `schema`) says which columns its rows have, so they are compared before
anything is deleted, by the q the plant itself refuses to start with (LOG_SCHEMA_Q).

What still goes wrong in the run itself is TorQ's own count of the rows it could not insert:
`refuse_lost_rows` ends the command with it.
"""

from __future__ import annotations

import re
from pathlib import Path

from uqs import remedy
from uqs.paths import UqsError, UqsPaths
from uqs.stack.rehearsal_outcome import Marks, new_lines

#: Under scripts/processes/.
LOG_SCHEMA_Q = "uqs_old_log.q"
#: TorQ's tickerlogreplay.q, once a log: table = rows, for each table with rows refused.
LOST = re.compile(r"errors were hit when replaying the following tables: (.*)")


def require_logged_columns(
    log: str, schema_file: Path, shapes: list[tuple[str, str | None]]
) -> None:
    """Refuse the tables whose rows `schema_file` does not fit. `shapes` is the probe's: a table
    with rows and how its recorded columns differ - "" not at all, None when none is recorded.

    @raise UqsError naming table, columns and the way out"""
    differ = [f"{t}: {how}" for t, how in shapes if how]
    if differ:
        raise UqsError(
            f"{log} holds rows written under other columns than {schema_file} has - "
            f"{'; '.join(differ)}. TorQ deletes the day before it reads the log, and would then "
            "refuse these rows or store them under the wrong column, so nothing was replayed. "
            "Give the schema the log was written under as --schema-file: the database.q of the "
            "release that wrote it (docs/guides/upgrading.md, 'Replaying a day an older release "
            f"logged', says how to get it). Then {remedy.command('data check')} says what brings "
            "the replayed day to this release's columns. --table replays the other tables alone"
        )
    if unknown := sorted({t for t, how in shapes if how is None}):
        raise UqsError(
            f"{log} does not record the columns {', '.join(unknown)} was logged under (its stpmeta "
            "has no schema for it), so whether they are the schema's cannot be told, and a replay "
            "deletes the day first - nothing was replayed. --table replays the other tables alone"
        )


def refuse_lost_rows(paths: UqsPaths, procname: str, before: Marks, hdb_dir: Path) -> None:
    """Refuse when `procname`, whose logs ended at `before` when it was launched, says that rows
    failed to insert: it ends as a whole replay does, with the partition short of them."""
    text = "\n".join(new_lines(paths, procname, before))
    if lost := LOST.findall(text):
        raise UqsError(
            f"{procname} finished, but could not insert every row of the log - refused, by table: "
            f"{'; '.join(lost)}. They are not in {hdb_dir}, whose rows of the day were deleted "
            "first; the log still has them. Find why their columns do not fit the schema file, "
            "and replay the tables again"
        )
