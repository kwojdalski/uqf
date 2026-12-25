"""Talking to the gateway: what `uqs query` sends it, and its interactive session.

The gateway, gateway1, holds no tables of its own. A query sent to it as typed
- `select from trade` - fails there, so `uqs query` wraps what it is given in
TorQ's `.gw.syncexec[query;servertypes]`, which runs it on every server of
those types (the RDB and HDB by default) and joins what they return. The
interactive session wraps every line the same way, which qcon cannot: it is a
separate binary, and what is typed into it never passes through uqs.
"""

from __future__ import annotations

import re
from collections.abc import Callable
from typing import Any

from uqs import kola_safe, qjson
from uqs.paths import UqsError
from uqs.stack import render as stack_render

#: The process `uqs query` asks when told neither PROC nor --port.
DEFAULT_PROC = "gateway1"

#: Where the gateway sends an expression by default: today's rows and history.
DEFAULT_SERVERS = "rdb hdb"

#: How the answers of several server types are joined (#3508). TorQ's default,
#: `raze`, upserts keyed tables (an RDB's per-sym count was overwritten by the
#: HDB's), turns two atoms into a list (`count trades` -> `107 0`), and leaves two
#: tables whose columns differ (the HDB's carry `date`) a list of dictionaries.
#: Tables are joined by `uj`, which keeps every column; anything else of one answer
#: per server - a dictionary, a keyed table, an atom - is a per-server aggregate
#: that no join can combine for every query, so it is refused rather than
#: half-answered; lists concatenate as before.
JOIN = (
    "{[r] if[1<count r; if[any (0>type each r)|99h=type each r;"
    " '\"an atom, dictionary or keyed table from each of several servers cannot be joined"
    ' - ask one server (--servers rdb, or `uqs query rdb1 ...`) or make it a plain table"]];'
    " $[(0<count r) and all 98h=type each r; (uj/) r; raze r]}"
)

_PROCTYPE = re.compile(r"^[a-z][a-z0-9_]*$")

#: Already a gateway call, or a system command for the gateway itself: sent
#: as typed.
_AS_TYPED = re.compile(r"^\s*(\.gw\.|\\)")

#: A typed call the gateway answers with a deferred reply (-30!), which discards
#: whatever encloses it; the group is `j` for .gw.syncexecj, which names its join.
_DEFERRED = re.compile(r"^\s*\.gw\.syncexec(j?)\[")


def deferred(
    expr: str,
    render: tuple[int, int] | None = None,
    carry: bool = False,
    lite: bool = False,
) -> str | None:
    """A typed `.gw.syncexec[q;s]` or `.gw.syncexecj[q;s;j]` with the carry or the
    layout moved into its join, the one place a deferred reply still applies them -
    as `expression` does for a routed one. The call becomes a lambda of the same
    arguments, so the rest of the text is left as typed. None when `expr` is not
    such a call, or there is nothing to move. With `lite`, the carry leaves each column's
    type alone (qjson.CARRY_LITE), as `expression` does."""
    m = _DEFERRED.match(expr)
    if m is None:
        return None
    if carry:
        outer = qjson.CARRY_LITE if lite else qjson.CARRY_INFINITIES
    elif render is not None:
        outer = stack_render.printer("x", render)
    else:
        return None
    if m.group(1):
        head = f"{{[q;s;j] .gw.syncexecj[q;s;{{[o;j;x] o j x}}[{outer};j]]}}["
    else:
        head = f"{{[q;s] .gw.syncexecj[q;s;{{{outer} raze x}}]}}["
    return head + expr[m.end() :]


#: A change that names its table with a backtick changes that table in
#: place: an update or delete `from `t`, `` `t upsert/insert/set ...``, the
#: functional `![`t;...]` and the amends `@[`t;...]` and `.[`t;...]`. Routed,
#: it would change the RDB's live data on every server it reached, which a
#: default must never do; the copy form - `update ... from trade` - returns a
#: changed copy and is routed like any query. Searched for anywhere in the
#: expression outside its strings - `(update ...)`, `r:update ...`,
#: `0N!delete ...` - not only at its start (#2611). A guard against slips,
#: not a sandbox: q can build any of these at run time (`value "..."`).
_IN_PLACE = re.compile(
    r"(?<![\w.])(?:update|delete)\b[^;]*?\bfrom\s*`"
    r"|`[\w.:/]+\s*(?:upsert|insert|set)\b"  # a name or a file handle (`:db/trade/)
    r"|\(\s*`[\w.:/]+\s*\)\s*(?:upsert|insert|set)\b"
    r"|(?<![\w.])(?:upsert|insert|set)\s*\[\s*`"
    r"|(?:!|@|(?<![\w.])\.)\[\s*`",
)
#: A q string literal, \-escapes and all: what the in-place search skips.
Q_STRING = re.compile(r'"(?:[^"\\]|\\.)*"?')

#: An assignment to a name: `trade:...`, `trade::...`, `trade,:...` - on a
#: server a global, a table among them, so routed it would replace or amend
#: live data on every server reached (#3176). Searched for at the start of each
#: statement only: `select vwap:...` names a column, `{r:x}` sets a local.
_ASSIGN_NAME = re.compile(r"\s*\.?[A-Za-z][\w.]*\s*")
#: What makes the name an assignment target: an optional operator, then `:`.
_ASSIGN_OP = re.compile(r"\s*[-+*%&|^,#_!<>=~$?@.:]?:")
#: `name::` sets a global wherever it is, inside a lambda too.
_GLOBAL_SET = re.compile(r"(?<![\w.])\.?[A-Za-z][\w.]*\s*::")


def statements(expr: str) -> list[str]:
    """`expr` split at its top-level `;`, not those inside () [] {}."""
    parts, depth, start = [], 0, 0
    for i, char in enumerate(expr):
        depth += (char in "([{") - (char in ")]}")
        if char == ";" and depth <= 0:
            parts.append(expr[start:i])
            start = i + 1
    return [*parts, expr[start:]]


def _assigns(statement: str) -> bool:
    """Whether `statement` starts by assigning to a name, indexed or not.

    An indexed amend - `trade[0;`price]:99f`, `t[i]+:1` - changes the global
    in place as surely as `trade:...` does (STACKA-8), so a bracketed index,
    nested brackets and all, may sit between the name and its `:`.
    """
    name = _ASSIGN_NAME.match(statement)
    if name is None:
        return False
    at = name.end()
    if statement.startswith("[", at):
        depth = 0
        for i in range(at, len(statement)):
            depth += (statement[i] in "([{") - (statement[i] in ")]}")
            if depth == 0:
                at = i + 1
                break
        else:
            return False
    return _ASSIGN_OP.match(statement, at) is not None


def _in_place(expr: str) -> bool:
    """Whether `expr`, its strings blanked, changes a table or global in place."""
    bare = Q_STRING.sub('""', expr)
    if _IN_PLACE.search(bare) or _GLOBAL_SET.search(bare):
        return True
    return any(_assigns(part) for part in statements(bare))


def expression(
    expr: str,
    servers: str = DEFAULT_SERVERS,
    render: tuple[int, int] | None = None,
    carry: bool = False,
    lite: bool = False,
) -> str:
    """`expr` as the gateway should run it.

    Wrapped in `.gw.syncexec`, unless it is already a `.gw.*` call or a
    system command, which the gateway runs as typed. An in-place change is
    refused: to change a table, name its process: `uqs query rdb1 ...`.

    With `render`, a (rows, columns) console size, what comes back is the
    text q's console would print rather than the data. Not by wrapping the
    call in `.Q.s`: on kdb+ 3.6 and later TorQ's `.gw.syncexec` defers its
    reply with `-30!`, which sends the joined result straight to the client
    and discards whatever encloses the call - so a wrapped call still came
    back as the raw data, and kola's Python objects. The formatting goes in
    the JOIN function instead, through `.gw.syncexecj`: the gateway applies
    it to the servers' results before replying, so the deferred reply is the
    text. A call sent as typed is not deferred and is wrapped as usual.

    With `carry`, for a result read as data (`--json`), the join is also
    where its integral infinities are made floats kola keeps (qjson.carried,
    #2874), for the same reason; `lite` leaves each column's type alone (qjson.CARRY_LITE).
    """
    if _AS_TYPED.match(expr):
        if (typed := deferred(expr, render, carry, lite)) is not None:
            return typed
        if carry:
            return qjson.carried(expr, lite=lite)
        return expr if render is None else stack_render.wrap(expr, render)
    if _in_place(expr):
        raise UqsError(
            "this changes a table in place (update or delete `from `table`, `table upsert, "
            "![`table;...], table: or table,:) - routed through the gateway it would change "
            "live data; name the process first: `uqs query rdb1 ...`"
        )
    types = servers.split()
    bad = [t for t in types if not _PROCTYPE.match(t)]
    if not types or bad:
        raise UqsError(f"--servers takes process types, e.g. 'rdb hdb' - not {servers!r}")
    query = f'"{stack_render.quoted(expr)}"'
    targets = "".join("`" + t for t in types)
    # One server type has nothing to join but its own servers' lists: raze, TorQ's own.
    join = f"{JOIN} x" if len(types) > 1 else "raze x"
    if carry:
        carrier = qjson.CARRY_LITE if lite else qjson.CARRY_INFINITIES
        return f".gw.syncexecj[{query};{targets};{{{carrier} {join}}}]"
    if render is None:
        if len(types) > 1:
            return f".gw.syncexecj[{query};{targets};{JOIN}]"
        return f".gw.syncexec[{query};{targets}]"
    return f".gw.syncexecj[{query};{targets};{stack_render.printer(join, render)}]"


#: What ends the session. `\\` is q's own; the words are for everyone else.
_QUIT = {"\\\\", "exit", "quit"}


def session(
    send: Callable[[str], Any],
    read: Callable[[str], str],
    show: Callable[[Any], None],
    fail: Callable[[str], None],
    servers: str = DEFAULT_SERVERS,
    prompt: str = "gateway1) ",
    render: Callable[[], tuple[int, int]] | None = None,
    routed: bool = True,
    carry: bool = False,
) -> int:
    """An interactive session on the gateway: read a line, wrap it, send it,
    show the answer - until `\\\\`, `exit`, `quit` or end of input.

    A failing line is reported and the session goes on, as q's own console
    does: one typo should not end it. Ctrl-C abandons the line being typed,
    not the session.

    Every effect is a parameter, so this is tested without a terminal or a
    gateway; query_session below wires the real ones. `render` gives the
    console size for an answer printed as q prints it; it is asked again on
    every line, so a resized terminal is fitted from the next answer on.
    `routed` False sends each line as typed, for a process that is not the
    gateway (the session `uqs query` opens instead of qcon, #1853).
    `carry` asks q for each answer in a form kola can decode (what `--render
    kola` reads): the one road the one-shot query takes, `expression` for a
    routed line and `carried` or `deferred` for one sent as typed - kola aborts
    the process on a month column, a char vector in a dictionary or a byte that
    is not UTF-8.
    @return how many lines were sent
    """
    sent = 0
    while True:
        try:
            line = read(prompt)
        except EOFError:
            return sent
        except KeyboardInterrupt:
            continue
        text = line.strip()
        if not text:
            continue
        if text in _QUIT:
            return sent
        try:
            size = render() if render else None
            if routed:
                show(send(expression(text, servers, size, carry=carry, lite=carry)))
            elif carry:
                typed = deferred(text, size, True, True)
                show(send(typed if typed is not None else qjson.carried(text, lite=True)))
            else:
                show(send(text if size is None else stack_render.wrap(text, size)))
            sent += 1
        except BaseException as exc:  # kola's own exception types, UqsError, and its panic
            if not (isinstance(exc, Exception) or kola_safe.kola_panic(exc)):
                raise
            fail(str(exc))


def query_session(
    host: str,
    port: int,
    user: str,
    passwd: str,
    *,
    show: Callable[[Any], None],
    fail: Callable[[str], None],
    servers: str = DEFAULT_SERVERS,
    render: Callable[[], tuple[int, int]] | None = None,
    routed: bool = True,
    prompt: str = "gateway1) ",
) -> int:
    """The session over one held kola connection, with line editing and
    history from readline where Python has it. `show` and `fail` are the
    CLI's: this module does not print.

    With `render`, which gives the console size, each answer comes back as
    the text q prints (stack/render.py). It is asked again on every line, so
    a terminal resized mid-session is fitted from the next answer on."""
    import kola

    try:
        import readline  # noqa: F401 - imported for its effect on input()
    except ImportError:
        pass
    conn = kola.Q(host, port, user=user, passwd=passwd, timeout=0)
    conn.connect()
    try:

        def send(expr: str) -> Any:
            with kola_safe.kola_panics(UqsError):  # one line's answer kola cannot hold
                answer = conn.sync(expr)
            return qjson.uncarried(answer) if render is None else stack_render.text(answer)

        return session(
            send, input, show, fail, servers, prompt, render=render, routed=routed,
            carry=render is None,
        )  # fmt: skip
    finally:
        conn.disconnect()
