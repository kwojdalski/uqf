"""What a `uqs data replay` was aimed at, and where each part came from (see stack/replay.py).

Split from stack/replay.py, which finds the plant, the HDB and the log day; this is
only the answer it hands to `--dry-run` and to the start.
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, Any

from uqs.stack.replay_flags import replay_flags

if TYPE_CHECKING:
    from uqs.stack.replay import RunningPlant

#: Where log, hdb, schema and base port came from when the operator gave them all.
GIVEN = ("--tplogdir", "--hdb", "--schema-file", "--base-port")


@dataclass(frozen=True)
class ReplayPlan:
    """Everything a replay was aimed at, and where each part came from.

    Carried as one object so `--dry-run` prints exactly what a real run would
    use - a dry run that recomputes its own answer is not a dry run.
    """

    log_dir: Path
    hdb_dir: Path
    schema_file: Path
    base_port: int
    tables: tuple[str, ...]
    #: The plant that was consulted, or None when the operator supplied every
    #: path and no plant was.
    plant: RunningPlant | None
    #: Where each of log, hdb, schema and base port came from, field by field:
    #: a path the operator typed is credited to its flag even when a plant
    #: supplied the rest (STACKB-7).
    origins: tuple[str, str, str, str] = GIVEN
    #: What stack/replay_tables.py settled: the log's day (None until it has), whether the
    #: operator named the tables, whether the HDB holds the day, the coverage claims
    #: the replay withdraws, and the commands that refill them.
    day: str | None = None
    named: bool = True
    day_in_hdb: bool = True
    claims: tuple[dict[str, Any], ...] = ()
    refills: tuple[str, ...] = ()
    #: What to do for the claims no command puts back safely (replay_tables.refills).
    by_hand: tuple[str, ...] = ()
    #: Both again, each with the table it is for: a table the replay did not delete needs none.
    told: tuple[tuple[str, str], ...] = ()

    #: Status directories in whose ledger nothing is withdrawn: it may be another HDB's too.
    leaving: tuple[Path, ...] = ()
    #: (table, text) of the claims of those that stay: said again once the table's day is deleted.
    left: tuple[tuple[str, str], ...] = ()
    #: What a refusal says was not done.
    undone: str = "nothing was replayed"

    #: The (day, table) pairs whose rows were gone before, of the tables of the schema.
    absent: frozenset[tuple[str, str]] = frozenset()

    @property
    def over(self) -> tuple[str, ...]:
        """The tables whose claims over the day matter: those it empties, and those it finds gone
        and writes empty (stack/replay_tables.py)."""
        return tuple(dict.fromkeys((*self.tables, *sorted(t for _, t in self.absent))))

    def holds(self, _day: str) -> bool:
        """Whether the HDB had the day's partition when the plan was made."""
        return self.day_in_hdb

    @property
    def days(self) -> tuple[str, ...]:
        """The partitions whose rows go, once the log's day is known."""
        return (self.day,) if self.day else ()

    def flags(self) -> list[str]:
        """tpreplay1's switches. TorQ's own default, every table of the schema, only for a day
        the HDB does not hold: there it deletes nothing, and it gives the new partition the
        empty tables a partitioned HDB needs."""
        whole = not self.named and not self.day_in_hdb
        return replay_flags(
            self.log_dir, self.hdb_dir, self.schema_file, None if whole else list(self.tables)
        )

    def rows(self) -> list[tuple[str, str, str]]:
        """(what, value, where it came from), for the printed plan."""
        log, hdb, schema, port = self.origins
        return [
            ("log", str(self.log_dir), log),
            ("hdb", str(self.hdb_dir), hdb),
            ("schema", str(self.schema_file), schema),
            ("base port", str(self.base_port), port),
            ("day", str(self.day), "the log's file names"),
            ("tables", ", ".join(self.tables), "--table" if self.named else "the log's messages"),
        ]


def origins(
    plant: RunningPlant | None,
    *,
    log_given: bool,
    hdb_given: bool,
    schema_given: bool,
    port_given: bool,
) -> tuple[str, str, str, str]:
    """Where each of log, hdb, schema and base port came from: its flag when the
    operator gave it, otherwise what was consulted for it."""
    source = f"{plant.procname} (pid {plant.pid})" if plant else ""
    return (
        "--tplogdir" if log_given else source,
        "--hdb" if hdb_given else "hdb process",
        "--schema-file" if schema_given else source,
        "--base-port" if port_given else ("-stackid" if plant else "runtime default"),
    )
