"""An attached stack's plant, as `uqs table apply --experimental --attachment` asks of it (#3674).

The same questions stack/live_schema.py's `Plant` asks of this machine's stack, answered by the
attached stack through the attachment's own channel: discovery names its tickerplant and its
consumers, and each question is one fixed q operation (attach/q/live_schema*.q) sent with the
attachment's credential, as every other `--attachment` command does (remote.py). Nothing here
touches this machine's own stack.

The attached plant must have the change function (`UQF_EXPERIMENTAL_LIVE_SCHEMA=1` and this
tree's overlay). The operations are read-only but the last, `live_schema_apply`.
"""

from __future__ import annotations

from datetime import datetime
from typing import Any

from uqs.attach import config, topology
from uqs.attach.remote import Endpoint, Ipc, IpcError
from uqs.paths import UqsError
from uqs.stack.live_schema_plant import q_timestamp, settle


class AttachedPlant:
    """The `Plant` of attachment `att`, for `table`."""

    def __init__(self, att: config.Attachment, ipc: Ipc, table: str) -> None:
        self.att, self.ipc, self.table = att, ipc, table
        obs, _ = topology.observe(att, ipc)
        if obs.tickerplant is None or not obs.tickerplant.up:
            raise UqsError(
                f"attachment {att.name}: its tickerplant does not answer, so nothing was asked "
                "or changed"
            )
        self.tp = obs.tickerplant
        self.holders = [p for p in (*obs.consumers, *obs.unmanaged, *obs.chained) if p.up]
        self._memory: dict[str, dict[str, Any]] | None = None

    def _ask(self, endpoint: Endpoint, op: str, request: dict[str, Any]) -> dict[str, Any]:
        try:
            return self.ipc.call(endpoint, op, request)
        except IpcError as exc:
            raise UqsError(f"attachment {self.att.name}: {exc.reason}") from None

    def _probed(self) -> dict[str, Any]:
        """Asked each time: the roll `apply` checks again before the plant call is a fresh one."""
        return self._ask(self.tp.endpoint, "live_schema", {"table": self.table})

    def has_change_function(self) -> bool:
        return bool(self._probed().get("change"))

    def survey(self, table: str) -> dict[str, Any] | None:
        return self._probed().get("survey") or None

    def check(self, table: str, names: list[str], types: str, declared: list[str]) -> str:
        said = self._ask(
            self.tp.endpoint,
            "live_schema_check",
            {"table": table, "names": names, "types": types, "declared": declared},
        )
        return str(said.get("why", ""))

    def _memories(self) -> dict[str, dict[str, Any]]:
        if self._memory is None:
            self._memory = {
                p.procname: {
                    **self._ask(p.endpoint, "live_schema_memory", {"table": self.table}),
                    "host": p.endpoint.host,
                    "proctype": p.proctype,
                }
                for p in self.holders
            }
        return self._memory

    def holder_stats(self, table: str) -> list[dict[str, Any]]:
        """Rows and free memory of each process of the attached stack that holds `table`: its own
        -w limit less what it uses, else its host's memory less what the stack's processes there
        use (they share it)."""
        seen = self._memories()
        out = []
        for name, s in seen.items():
            if s["rows"] < 0:
                continue
            mates = [m for m in seen.values() if m["host"] == s["host"]]
            machine_free = max(s["mphy"] - sum(m["used"] for m in mates), 0)
            free = max(s["wmax"] - s["used"], 0) if s["wmax"] else machine_free
            out.append({"process": name, "rows": s["rows"], "free": free})
        return out

    def add_column(
        self,
        table: str,
        names: list[str],
        types: str,
        declared: list[str],
        deadline: datetime | None = None,
        wait_s: float = 10.0,
    ) -> list[dict[str, Any]]:
        request = {
            "table": table,
            "names": names,
            "types": types,
            "declared": declared,
            "deadline": "" if deadline is None else q_timestamp(deadline),
        }
        sent = self._ask(self.tp.endpoint, "live_schema_apply", request).get("outcomes", [])

        # the plant's own answer is "sent": a capable subscriber that failed its notice falls back
        # to the old shape and says so only in the plant's notices
        def notices() -> list[dict[str, Any]]:
            try:
                return self._ask(self.tp.endpoint, "live_schema_notices", {"table": table}).get(
                    "notices", []
                )
            except UqsError:  # the change is made: the answer stays "sent", not a failed command
                return []

        return settle(sent, notices, wait_s)
