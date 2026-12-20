"""The running stack, as `uqs table apply` asks of it (the real `Plant` of stack/live_schema.py).

Every question is a q expression sent to stp1 (or a holder) over IPC and answered as JSON text
(`.j.j`), so the transport is one string each way. The plant's own functions
(scripts/processes/uqs_live_schema.q) do the deciding; nothing here parses q.
"""

from __future__ import annotations

import json
from datetime import datetime
from typing import Any

from uqs.paths import UqsError, UqsPaths
from uqs.stack.listing import configured_ports
from uqs.stack.live_schema import HOLDERS
from uqs.stack.runtime import query

PLANT = "stp1"


def symbols(names: list[str]) -> str:
    """A q symbol list, one symbol or many (a single one is `enlist`ed so it stays a list)."""
    body = "".join(f"`{n}" for n in names)
    return f"enlist {body}" if len(names) == 1 else body or "`symbol$()"


def q_timestamp(when: datetime | None) -> str:
    """A q timestamp literal for a UTC instant (the plant's clock is UTC); `0Np` for none."""
    if when is None:
        return "0Np"
    return when.strftime("%Y.%m.%dD%H:%M:%S.%f") + "000"


def text(said: Any) -> str:
    return said.decode() if isinstance(said, bytes) else str(said)


class IpcPlant:
    """Asks stp1 (and the holders of a table) over kola, as admin."""

    def __init__(self, paths: UqsPaths, base_port: int | None = None) -> None:
        self.ports = configured_ports(paths, base_port)

    def _ask(self, proc: str, expr: str, timeout: int = 60) -> Any:
        port = self.ports.get(proc)
        if port is None:
            raise UqsError(f"{proc} is not a process of this stack")
        return json.loads(text(query(expr, int(port), timeout=timeout)))

    def has_change_function(self) -> bool:
        """False only when the plant ANSWERED that it has no function (started without the
        switch). A plant that does not answer in time is down or frozen, which is something else
        and is raised as such."""
        try:
            return bool(
                self._ask(
                    PLANT, ".j.j `.qtorq.schema.add_column_declared in key `.qtorq.schema", 10
                )
            )
        except Exception as exc:  # noqa: BLE001 - kola's errors are untyped
            raise UqsError(
                f"the plant ({PLANT}) did not answer within 10s ({exc}): it is down, frozen or "
                "busy, which is not the same as started without the switch"
            ) from None

    def survey(self, table: str) -> dict[str, Any] | None:
        return self._ask(
            PLANT, f'$[`{table} in .stpps.t; .j.j .qtorq.schema.survey `{table}; "null"]'
        )

    def check(self, table: str, names: list[str], types: str, declared: list[str]) -> str:
        return text(
            query(
                f'.qtorq.schema.check[`{table};{symbols(names)};"{types}";{symbols(declared)}]',
                int(self.ports[PLANT]),
            )
        )

    def holder_stats(self, table: str) -> list[dict[str, Any]]:
        """Rows and free memory of each process that holds `table`: HOLDERS and the jobs the plant
        lists as its subscribers. A process with a -w limit has that less what it uses; without one,
        the machine's memory less what every process of the stack uses (they share it)."""
        subs = (self.survey(table) or {}).get("subscribers", [])
        candidates = dict.fromkeys([*HOLDERS, *(s["who"] for s in subs)])
        expr = (
            "w:.Q.w[]; .j.j `rows`used`mphy`wmax!(@[{count value x};"
            f"`{table};{{-1}}]; w`used; w`mphy; w`wmax)"
        )
        seen: dict[str, dict[str, Any]] = {}
        for proc in self.ports:
            try:
                seen[proc] = self._ask(proc, expr, timeout=5)
            except Exception:  # noqa: BLE001 - a process that is down holds nothing in memory
                continue
        machine_free = max(
            max((s["mphy"] for s in seen.values()), default=0)
            - sum(s["used"] for s in seen.values()),
            0,
        )
        return [
            {
                "process": proc,
                "rows": s["rows"],
                "free": max(s["wmax"] - s["used"], 0) if s["wmax"] else machine_free,
            }
            for proc in candidates
            if (s := seen.get(proc)) and s["rows"] >= 0
        ]

    def add_column(
        self,
        table: str,
        names: list[str],
        types: str,
        declared: list[str],
        deadline: datetime | None = None,
    ) -> list[dict[str, Any]]:
        # THE call emitted: the plant refuses to start after `deadline` (0Np: no deadline)
        expr = (
            f".j.j .qtorq.schema.add_column_declared[`{table};{symbols(names)};"
            f'"{types}";{symbols(declared)};{q_timestamp(deadline)}]'
        )
        return self._ask(PLANT, expr, timeout=300)

    def status(self) -> list[dict[str, Any]]:
        """Today's live changes (table, ts, version, columns, padded); empty where the plant has
        none or is down."""
        try:
            return self._ask(PLANT, ".j.j .qtorq.schema.status[]", timeout=5)
        except Exception:  # noqa: BLE001
            return []
