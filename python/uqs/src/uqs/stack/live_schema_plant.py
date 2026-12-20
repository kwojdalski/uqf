"""The running stack, as `uqs table apply` asks of it (the real `Plant` of stack/live_schema.py).

Every question is a q expression sent to stp1 (or a holder) over IPC and answered as JSON text
(`.j.j`), so the transport is one string each way. The plant's own functions
(scripts/processes/uqs_live_schema.q) do the deciding; nothing here parses q.
"""

from __future__ import annotations

import json
import time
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
        try:
            return bool(
                self._ask(PLANT, ".j.j `.qtorq.schema.add_column_declared in key `.qtorq.schema")
            )
        except Exception:  # noqa: BLE001 - kola's errors are untyped: nothing answering is "no"
            return False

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
        out = []
        for proc in HOLDERS:
            if proc not in self.ports:
                continue
            try:
                s = self._ask(
                    proc,
                    "w:.Q.w[]; .j.j `rows`used`mphy`wmax!"
                    f"(count value `{table}; w`used; w`mphy; w`wmax)",
                )
            except Exception:  # noqa: BLE001 - a holder that is down holds nothing in memory
                continue
            limit = s["wmax"] or s["mphy"]
            out.append({"process": proc, "rows": s["rows"], "free": max(limit - s["used"], 0)})
        return out

    def add_column(
        self,
        table: str,
        names: list[str],
        types: str,
        declared: list[str],
        window_s: int = 0,
        wait_s: float = 10.0,
    ) -> list[dict[str, Any]]:
        """Call the plant, then wait for the subscribers' own answers (the plant waits on none).

        Each outcome is "applied", "FAILED: <why>", "no answer" (unanswered after `wait_s`) or
        "plain".
        """
        expr = (
            f".j.j .qtorq.schema.add_column_declared[`{table};{symbols(names)};"
            f'"{types}";{symbols(declared)};{window_s}]'
        )
        sent = self._ask(PLANT, expr, timeout=300)
        notices = f"select handle,who,state,detail from .qtorq.schema.notices where table=`{table}"
        deadline = time.monotonic() + wait_s
        while True:
            rows = self._ask(PLANT, f".j.j {notices}")
            pending = [r for r in rows if r["state"] == "sent"]
            if not pending or time.monotonic() >= deadline:
                break
            time.sleep(0.2)
        by_handle = {r["handle"]: r for r in rows}
        out = []
        for s in sent:
            r = by_handle.get(s["handle"], {})
            state = r.get("state", "plain")
            s["outcome"] = {
                "acked": "applied",
                "failed": f"FAILED: {r.get('detail', '')}",
                "sent": "no answer",
            }.get(state, s["outcome"])
            out.append(s)
        return out

    def status(self) -> list[dict[str, Any]]:
        """Today's live changes (table, ts, version, columns, padded); empty where the plant has
        none or is down."""
        try:
            return self._ask(PLANT, ".j.j .qtorq.schema.status[]", timeout=5)
        except Exception:  # noqa: BLE001
            return []
