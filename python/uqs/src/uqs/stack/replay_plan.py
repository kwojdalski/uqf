"""What a `uqs data replay` was aimed at, and where each part came from (see stack/replay.py).

Split from stack/replay.py, which finds the plant, the HDB and the log day; this is
only the answer it hands to `--dry-run` and to the start.
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING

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

    def flags(self) -> list[str]:
        return replay_flags(self.log_dir, self.hdb_dir, self.schema_file, list(self.tables))

    def rows(self) -> list[tuple[str, str, str]]:
        """(what, value, where it came from), for the printed plan."""
        log, hdb, schema, port = self.origins
        return [
            ("log", str(self.log_dir), log),
            ("hdb", str(self.hdb_dir), hdb),
            ("schema", str(self.schema_file), schema),
            ("base port", str(self.base_port), port),
            ("tables", ", ".join(self.tables) if self.tables else "all", "--table"),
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
