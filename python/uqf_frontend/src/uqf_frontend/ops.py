"""Operational views: the gateway's own state, and the fleet's query log.

All three sources already exist and need no q-side work. Two of them are read
from the gateway *process itself* rather than routed to a backend tier, which
still respects the gateway-only query boundary - the gateway is the thing
being asked about.

Poll-only throughout: none of these has a subscribe mechanism to a
browser, so cadence is the caller's choice. Suggested cadences are attached
to each view rather than hardcoded, since with polling the UI
decides.
"""

from __future__ import annotations

from typing import Any

import polars as pl

from uqf_frontend.routes.common import _wire
from uqs import kola_safe

#: What to add to a time the process wrote with `.proc.cp[]` to get UTC, as a
#: q expression yielding a timespan (#3502).
#:
#: Every process of this stack runs `-localtime 1` (the process rows set it, and
#: uqs reads `localtime` as the host's own clock: stack/start_lines.local_clock),
#: where TorQ's `.proc.cp[]` is `.z.P` - the host's local time, not GMT. The
#: usage log's `time` and a client's `startp`/`lastp`/`endp` are stamped by it,
#: and this package labels every timestamp UTC (routes/common._wire), so a host
#: five hours behind showed (and archived) its readings five hours wrong, with
#: a Z. The process says what its clock is: the offset is `.z.p` (UTC) less
#: `.proc.cp[]`, 0 for a process on GMT (`-localtime 0`) and for a plain q
#: process with no `.proc`. Rounded to a quarter hour, because the two reads
#: are an instant apart; no zone's offset is anything else.
#:
#: The offset is the one NOW: a reading from before the host's last clock
#: change is shifted by the new one, an hour out at most, and only until the
#: process drops it (`.usage.flushtime`). No timezone table is consulted - a
#: process cannot be asked what its clock said an hour ago.
UTC_SHIFT = '`timespan$900000000000j*floor .5+("j"$.z.p-@[{.proc.cp[]};::;.z.p])%900000000000f'


def _in_utc(table: str) -> str:
    """The q expression *table* with every timestamp column shifted to UTC
    (`UTC_SHIFT`): for the views of a table a process stamped with
    `.proc.cp[]`, whose columns are local time under `-localtime 1` (V03). The
    null and the infinities stay as they are: shifted, 0Wp wrapped to a 1707
    date or a finite 2292 one (FE-8)."""
    return (
        "{[o;x] "
        "x:{[o;x;c] @[x;c;{[v;o] ?[v in 0Np,0Wp,-0Wp;v;v+o]};o]}[o]/"
        '[x;exec c from meta x where t="p"]; x}'
        f"[{UTC_SHIFT}; {table}]"
    )


def _text_safe(program: str, arguments: int = 0) -> str:
    """The q program *program* with its answer made valid UTF-8 (`kola_safe.UTF8_WALK`): the one
    road for every view whose rows can hold text a client wrote - a query, an error. kola
    aborts the WHOLE frontend on a byte that is not UTF-8 (exit 134, nothing catches it), and
    needs no hostile client for one: TorQ's logusage stores a long query as its first 15
    BYTES, which cuts a UTF-8 letter in two. *arguments* is the lambda's arity, 0 for an
    expression."""
    if not arguments:
        return f"{kola_safe.UTF8_WALK}[{program}]"
    names = ";".join(f"a{i}" for i in range(arguments))
    return f"{{[w;{names}] w {program}[{names}]}}[{kola_safe.UTF8_WALK}]"


#: Pending and running queries on the gateway, with the status it derives
#: from a null submittime. Read on the gateway itself.
#:
#: `query` is projected to text (#3344). It holds what each client sent: a
#: string for a text query, but a general list for a parameterised one -
#: `(`.dataaccess.getdata;dict)`, or route()'s `(program; args...)`, which is
#: every query this frontend causes. kola cannot decode a general list in a
#: column ("Not supported nested list - k type 0"), so the view failed exactly
#: while queries were pending: the same trap SERVERS avoids below.
QUEUE = _text_safe(_in_utc("update query:{$[10h=type x;x;-3!x]} each query from .gw.getqueue[]"))

#: Registered backend handles and their up/in-use state.
#:
#: Two shape fixes, both found against a live process:
#: ``.gw.servers`` is keyed by serverid, so it is unkeyed for a flat JSON
#: projection; and its ``attributes`` column holds a **dict per server**,
#: which kola cannot serialise ("Not supported nested list - k type 99").
#: Dropping that one column is what makes the rest of the table readable -
#: the alternative is the whole view failing because of a field no ops
#: dashboard displays anyway.
SERVERS = _text_safe(_in_utc("delete attributes from 0!.gw.servers"))

#: Currently connected clients, as the GATEWAY sees them.
#:
#: Gateway-only, which is the limitation `PROCESS_CLIENTS` below exists to
#: lift: a process that connects to the tickerplant rather than the gateway
#: does not appear here at all.
#:
#: CURRENT, not historical (#3185). TorQ's gateway inserts a row into
#: `.gw.clients` on every connection and never deletes one, so the bare table
#: listed every client that had ever connected, and a handle q had since
#: reused appeared once per past owner. Only the latest row per handle, and
#: only handles still open (`.z.W`), are connected now.
CLIENTS = _text_safe(_in_utc("0!select by clienth from .gw.clients where clienth in key .z.W"))

#: Clients connected to ONE process, from TorQ's own per-process client table.
#:
#: `.clients.clients` is maintained by TorQ's `trackclients.q` with a row per
#: connected client: IP, username, pid, first- and last-seen, request count and
#: bytes. It is what makes a non-TorQ process observable without pretending it
#: is a discoverable service.
#:
#: The motivating case is the cryptorust recorder. It opens an OUTBOUND q IPC
#: connection to `stp1` and never listens, so it cannot be a discovery member -
#: discovery is a connect-to registry, and registering it would put a
#: permanently null-handle row in `.servers.SERVERS` that a fleet view renders
#: exactly like a process that is down. It is already tracked here instead, in
#: the process it connects to, and nothing read this table until now. See
#: docs/architecture/cryptorust-discovery.md.
#:
#: `w` is dropped: a handle number is meaningless outside the process that
#: issued it, and two processes will happily report the same one.
#:
#: An EXPRESSION, not a `{[] ...}` lambda: a niladic lambda sent with no
#: arguments makes q return the function itself, which kola cannot
#: deserialise. That has bitten this package twice, and `test_q_programs.py`
#: caught this one before it shipped.
#:
#: Guarded on `.clients` existing, because a process without TorQ's
#: trackclients handler loaded has no such table and an unguarded read would
#: fail the whole fan-out over one process that simply does not track clients.
#: `key `` lists the namespaces; `key `.` lists the ROOT namespace's names,
#: where `clients` never is - so a guard on that was always false and this
#: view was always empty (#3185).
#:
#: Only the OPEN sessions (#3502). TorQ keeps a closed session in the table, `w`
#: null and `endp` set, for `.clients.RETAIN` (two hours by default), and every
#: call this frontend makes opens and closes a connection of its own: a poll
#: every five seconds leaves hundreds of closed rows per process, which sorted
#: least-recently-heard first and cut at the limit pushed the live clients out.
#: The question is who is connected; the table's history is TorQ's, kept for
#: its own cleanup. The timestamp columns are UTC (`UTC_SHIFT`).
PROCESS_CLIENTS = (
    "$[`clients in key `; "
    + _text_safe(_in_utc("delete w from select from 0!.clients.clients where not null w"))
    + "; ()]"
)

#: This process's own query log, newest first, capped.
#:
#: `.usage.usage` is per-process with no fleet-wide rollup, so this is
#: fanned out by :class:`uqf_frontend.fleet.Fleet` and merged here.
#: `time` is UTC (`UTC_SHIFT`): `.usage.usage.time` is `.proc.cp[]`.
USAGE = _text_safe(
    f"""{{[lim]
  r:`time xdesc update time:time+{UTC_SHIFT} from .usage.usage;
  $[lim>0; lim sublist r; r]}}""",
    1,
)

#: Rows newer than a watermark, oldest first - the usage capture query.
#:
#: Strictly greater than the supplied lower bound. Capture sends one
#: nanosecond before the watermark to replay ties, then removes archived rows.
#:
#: The watermark is a LONG - ``time`` as nanoseconds since 2000.01.01 - on
#: both sides of the wire, never a timestamp (#1316). ``.usage.usage.time``
#: is ``.z.p``, so nearly every row has a non-zero nanosecond tail, and a
#: timestamp handed to Python arrives as a ``datetime``, which stops at the
#: microsecond. Sent back as ``since``, that truncated value is up to 999 ns
#: EARLIER than the row it was taken from, so ``time>since`` matched that row
#: again on every sweep and the newest row of an idle process was appended to
#: the sink once per interval, forever. Each row carries its own ``time_ns``
#: so the caller can advance the watermark without ever touching ``time``.
#:
#: Keep timestamp groups together (#1661). Normally trim the group that
#: would straddle the limit. If that would return only the replayed instant
#: (since + 1 ns), or nothing, include the whole next group to make progress.
#:
#: THE WATERMARK IS IN THE PROCESS'S OWN CLOCK (#3502). `time_ns` and `since`
#: are `.usage.usage.time` as the process wrote it, which on a `-localtime 1`
#: process is local time; only the `time` each row carries is shifted to UTC
#: (`UTC_SHIFT`), as every other instant here is. The filter has to compare
#: what is stored, so `time_ns` is not `time` in nanoseconds. A local clock that
#: goes back at the end of daylight saving makes the rows of the repeated hour
#: older than the watermark, which this does not repair: capture.py asks for an
#: overlap before the watermark on a day the clock changes and leaves out the rows
#: it already holds (#3516).
USAGE_SINCE = _text_safe(
    f"""{{[since;lim]
  r:`time xasc select from .usage.usage where ("j"$time)>since;
  r:update time_ns:"j"$time from r;
  o:{UTC_SHIFT};
  if[(lim<=0)|lim>=count r; :update time:time+o from r];
  t:r[`time_ns] lim;
  can_trim:any (r[`time_ns]>since+1)&r[`time_ns]<t;
  update time:time+o from
    $[can_trim; select from r where time_ns<t; select from r where time_ns<=t]}}""",
    2,
)

#: What a process can say about itself over IPC.
#:
#: This is what makes fleet health work without shelling out to torq.sh and
#: without inspecting local OS processes - and therefore without caring
#: whether the process is on this machine. ``.z.i`` is
#: the pid and ``system"p"`` the listening port; ``.proc.procname`` and
#: ``.proc.proctype`` are set by TorQ from its own command line.
#:
#: ``.proc`` is absent on a plain q process, so both reads are trapped and
#: fall back to `unknown rather than failing the probe. Returns a one-row
#: table rather than a dict so it projects the same way as every other view.
#:
#: An *expression*, not a ``{[] ...}`` lambda: sending a niladic lambda with
#: no arguments makes q return the function itself, which kola cannot
#: deserialise ("Not supported k type 100"). Second time this bit, hence the
#: test asserting no program in either module is a bare niladic lambda.
IDENTITY = (
    '([] pid:enlist .z.i; port:enlist "j"$system"p"; '
    "procname:enlist @[{.proc.procname};::;`unknown]; "
    "proctype:enlist @[{.proc.proctype};::;`unknown])"
)

#: Suggested poll intervals in seconds. Ops state changes fast; coverage and
#: analytics move at their own publish cadence.
POLL_SECONDS: dict[str, int] = {
    "health": 5,
    "query": 10,
    "queue": 2,
    "connections": 5,
    "usage": 10,
    "coverage": 60,
    "processes": 5,
    "backfill": 10,
    "activity": 15,
    # a file the operator edits by hand, read locally: no server is asked
    "services": 30,
    # the access policy can change without a restart (#2045); an open tab
    # learns of it this often
    "capabilities": 60,
    # the admin Settings view (#2046): changed rarely, and by people
    "settings": 30,
    # a selected target re-proves its connection this often (#2029)
    "workspace": 30,
}


def merge_usage(results: list[Any]) -> tuple[list[dict[str, Any]], list[dict[str, str]]]:
    """Flatten per-process usage into one fleet-wide log, newest first.

    Returns the merged rows and a list of the processes that could not be
    reached, so a caller can render nine processes and name the tenth rather
    than showing an empty log as if the fleet were idle.

    Each row is tagged with the process it came from, because `.usage.usage`
    carries `procname` but a row read from a process that mislabels itself
    would otherwise be indistinguishable.
    """
    rows: list[dict[str, Any]] = []
    unreachable: list[dict[str, str]] = []

    for result in results:
        if not result.ok:
            unreachable.append({"process": result.process, "error": result.error or "unknown"})
            continue
        for row in _wired_rows(result.value):
            rows.append({**row, "source_process": result.process})

    rows.sort(key=lambda r: r.get("time") or "", reverse=True)
    return rows, unreachable


def merge_process_clients(
    results: list[Any],
) -> tuple[list[dict[str, Any]], list[dict[str, str]]]:
    """Flatten per-process client tables into one fleet-wide view.

    Same shape as `merge_usage`, and for the same reason: the unreachable list
    means a caller can render nine processes and NAME the tenth, rather than
    showing a short list as though the fleet were quiet.

    Tagged with `source_process` because a client row says who connected, not
    what it connected TO - and the second is the question being asked. A
    cryptorust row is only meaningful once you know it is stp1's.
    """
    rows: list[dict[str, Any]] = []
    unreachable: list[dict[str, str]] = []

    for result in results:
        if not result.ok:
            unreachable.append({"process": result.process, "error": result.error or "unknown"})
            continue
        for row in _wired_rows(result.value):
            rows.append({**row, "source_process": result.process})

    # Least recently heard from first (#3185): a recorder that has stopped
    # sending is the row an operator opens this view for, and sorting it last
    # put it exactly where the route's limit cuts. A row with no `lastp` at all
    # says nothing about staleness and goes after every row that does.
    rows.sort(key=lambda r: (not r.get("lastp"), r.get("lastp") or ""))
    return rows, unreachable


def _wired_rows(value: Any) -> list[dict[str, Any]]:
    """One process's rows as a route sends them. A q table is put through
    `_wire`, as every other route's rows are: a timestamp as UTC text to the
    nanosecond, which is also what the merge sorts on (fixed width, so text
    order is time order), and an infinity as "inf" rather than null (#2470)."""
    if isinstance(value, pl.DataFrame):
        return _wire(value)
    return _as_rows(value)


def _as_rows(value: Any) -> list[dict[str, Any]]:
    if value is None:
        return []
    if hasattr(value, "to_dicts"):
        return value.to_dicts()
    if isinstance(value, list):
        return value
    return []
