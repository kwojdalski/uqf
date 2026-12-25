"""The running stack, as `uqs table apply` asks of it (the real `Plant` of stack/live_schema.py).

Every question is a q expression sent to stp1 (or a holder) over IPC and answered as JSON text
(`.j.j`), so the transport is one string each way. The plant's own functions
(scripts/processes/uqs_live_schema.q) do the deciding; nothing here parses q.
"""

from __future__ import annotations

import json
import os
import time
from collections.abc import Callable
from datetime import datetime
from typing import Any

from uqs.paths import UqsError, UqsPaths
from uqs.stack.listing import configured_ports
from uqs.stack.live_schema import HOLDERS
from uqs.stack.runtime import query

PLANT = "stp1"
#: `user:password` the CLI logs in to stp1 with. Unset: the shared `admin`, which every uqf job and
#: publisher also uses, so any of them passes the plant's authorize. Set it to a login that is
#: listed in UQF_LIVE_SCHEMA_USERS (and in stp1's password file) and only that login is the control
#: path for the apply (the plant's own check must then stop allowing `admin`).
CREDENTIAL_ENV = "UQF_LIVE_SCHEMA_CREDENTIAL"


def plant_login(environ: dict[str, str] | None = None) -> tuple[str, str]:
    """(user, password) for stp1: $UQF_LIVE_SCHEMA_CREDENTIAL, else the shared admin."""
    value = (os.environ if environ is None else environ).get(CREDENTIAL_ENV, "")
    if not value:
        return "admin", "admin"
    user, sep, password = value.partition(":")
    if not (user and sep and password):
        raise UqsError(f"${CREDENTIAL_ENV} must be user:password (the login stp1 accepts)")
    return user, password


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
    return said.decode(errors="replace") if isinstance(said, bytes) else str(said)


def settle(
    sent: list[dict[str, Any]], notices: Callable[[], list[dict[str, Any]]], wait_s: float
) -> list[dict[str, Any]]:
    """The plant's immediate outcomes with each capable subscriber's own answer put in.

    `notices` returns this change's rows (handle, state, detail) from the plant. Only the capable
    subscribers are awaited: a plain one is sent nothing and answers nothing. The wait ends as soon
    as every capable one has answered, or after `wait_s`."""
    awaited = {s["handle"] for s in sent if s.get("capable")}
    stop = time.monotonic() + wait_s
    while True:
        rows = notices()
        pending = [r for r in rows if r["handle"] in awaited and r["state"] == "sent"]
        if not pending or time.monotonic() >= stop:
            break
        time.sleep(0.2)
    by_handle = {r["handle"]: r for r in rows}
    out = []
    for s in sent:
        r = by_handle.get(s["handle"], {})
        state = r.get("state", "plain") if s["handle"] in awaited else "plain"
        s["outcome"] = {
            "acked": "applied",
            "failed": f"FAILED: {r.get('detail', '')}",
            "sent": f"no answer within {wait_s:g}s",
            "closed": "the subscriber disconnected before answering",
        }.get(state, s["outcome"])
        out.append(s)
    return out


class IpcPlant:
    """Asks stp1 (and the holders of a table) over kola, as admin."""

    def __init__(self, paths: UqsPaths, base_port: int | None = None) -> None:
        self.ports = configured_ports(paths, base_port)

    def _ask(self, proc: str, expr: str, timeout: int = 60) -> Any:
        port = self.ports.get(proc)
        if port is None:
            raise UqsError(f"{proc} is not a process of this stack")
        user, password = plant_login() if proc == PLANT else ("admin", "admin")
        return json.loads(text(query(expr, int(port), user=user, passwd=password, timeout=timeout)))

    def has_change_function(self) -> bool:
        """False only when the plant ANSWERED that it has no function (started without the
        switch). A plant that does not answer in time is down or frozen, which is something else
        and is raised as such."""
        try:
            return bool(self._ask(PLANT, ".j.j `add_column_declared in key `.qtorq.schema", 10))
        except UqsError:  # a malformed credential: said as it is
            raise
        except Exception as exc:  # noqa: BLE001 - kola's errors are untyped
            if type(exc).__name__ == "KolaAuthError":
                raise UqsError(
                    f"the plant ({PLANT}) refused the login ({exc}): check "
                    f"${CREDENTIAL_ENV} (or unset it for the shared admin)"
                ) from None
            raise UqsError(
                f"the plant ({PLANT}) did not answer within 10s ({exc}): it is down, frozen or "
                "busy, which is not the same as started without the switch"
            ) from None

    def survey(self, table: str) -> dict[str, Any] | None:
        return self._ask(
            PLANT, f'$[`{table} in .stpps.t; .j.j .qtorq.schema.survey `{table}; "null"]'
        )

    def check(self, table: str, names: list[str], types: str, declared: list[str]) -> str:
        user, password = plant_login()
        try:
            return text(
                query(
                    f'.qtorq.schema.check[`{table};{symbols(names)};"{types}";{symbols(declared)}]',
                    int(self.ports[PLANT]),
                    user=user,
                    passwd=password,
                )
            )
        except Exception as exc:  # noqa: BLE001 - kola's errors are untyped
            raise UqsError(f"the plant could not check the change: {exc}") from None

    def holder_stats(self, table: str) -> list[dict[str, Any]]:
        """Rows and free memory of each process that holds `table`: HOLDERS and the jobs the plant
        lists as its subscribers. A process with a -w limit has that less what it uses; without one,
        the machine's memory less what every process of the stack uses (they share it)."""
        subs = (self.survey(table) or {}).get("subscribers", [])
        candidates = dict.fromkeys([*HOLDERS, *(s["who"] for s in subs)])
        # a lambda: a bare `w:` would set a global `w` in the process asked
        expr = (
            "{[t] w:.Q.w[]; .j.j `rows`used`mphy`wmax!(@[{count value x};t;{-1}];"
            f"w`used;w`mphy;w`wmax)}}[`{table}]"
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
        wait_s: float = 10.0,
    ) -> list[dict[str, Any]]:
        """Call the plant, then wait for the subscribers' own answers (the plant waits on none).

        THE call emitted: `add_column_declared[t;names;types;declared;deadline]` - the plant
        refuses to start after `deadline` (a UTC timestamp, `0Np` for none). Each outcome is
        "applied", "FAILED: <why>", "no answer within Ns" (a capable subscriber that did not ack in
        `wait_s`; the wait ends as soon as every capable one has answered) or "plain" (not awaited).
        """
        expr = (
            f".j.j .qtorq.schema.add_column_declared[`{table};{symbols(names)};"
            f'"{types}";{symbols(declared)};{q_timestamp(deadline)}]'
        )
        try:
            sent = self._ask(PLANT, expr, timeout=300)
        except UqsError:
            raise
        except Exception as exc:  # noqa: BLE001 - kola's errors are untyped
            if type(exc).__name__ == "KolaIOError":
                raise UqsError(
                    f"the connection to the plant failed during the change ({exc}): whether it was "
                    "made is not known - look at `uqs status` before retrying"
                ) from None
            raise UqsError(
                f"the plant refused the change: {exc}: nothing was changed in the plant (the HDB "
                "fill and the reload before it stay; a retry skips them)"
            ) from None
        # this change's notices only (the latest version)
        notices = (
            "select handle,who,state,detail from .qtorq.schema.notices "
            f"where table=`{table}, version=max version"
        )
        return settle(sent, lambda: self._ask(PLANT, f".j.j {notices}"), wait_s)

    def status(self) -> list[dict[str, Any]]:
        """Today's live changes (table, ts, version, columns, padded); empty where the plant has
        none or is down."""
        try:
            return self._ask(PLANT, ".j.j .qtorq.schema.status[]", timeout=5)
        except Exception:  # noqa: BLE001
            return []
