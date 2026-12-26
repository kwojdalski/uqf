"""`uqs query`: one q expression, or an interactive session, on a process.

Split out of cli/fleet/inspect.py when that file passed the 400-line budget adding
`--render`, the choice between q's own printing and kola's Python objects.
The line it was split on is the transport: everything here opens a
connection to a running process - kola, qcon or the gateway's session - while
what stays in inspect.py reads files or asks one fixed question.

Imported immediately before `inspect` in cli/entry.py, which keeps `--help`
listing `query` exactly where it was before the split.
"""

from __future__ import annotations

import os
import shutil
from typing import Annotated

import typer

from uqs import kola_safe, qjson, remedy
from uqs.cli.common import completion
from uqs.cli.common.choices import ChoiceOpt
from uqs.cli.common.concepts import target_opt
from uqs.cli.common.json_out import Verbatim, emit, json_opt
from uqs.cli.common.q_login import (
    DEFAULT_PASSWORD,
    DEFAULT_USER,
    QPasswordEnvOpt,
    QUserOpt,
    q_password,
)
from uqs.cli.common.safety import Effect, marked
from uqs.cli.common.shared import (
    LOCAL_Q_HOSTS,
    REMOTE_PROC,
    ExportOpt,
    ProcArg,
    QHostOpt,
    _die,
    _export,
    _paths,
    _proc_first,
    app,
    console,
    log,
)
from uqs.deploy import query_target as via_target
from uqs.paths import UqsError, UqsUsageError
from uqs.stack import alive, listing, runtime
from uqs.stack import gateway as stack_gateway
from uqs.stack import procs as stack_procs
from uqs.stack import render as stack_render


def _exec_qcon(host: str, port: int, user: str, passwd: str) -> None:
    """Replace this process with an interactive qcon session on host:port.

    On a refusal (qcon not installed, or it would not start) `_die` exits.
    """
    if shutil.which("qcon") is None:
        _die(
            UqsError(
                "qcon is not on PATH. It ships with kdb+ rather than with this "
                "repository (macOS: it is beside q in your KDB-X install). "
                'Without it, `uqs query <name> "<expr>"` still works over IPC.'
            )
        )
    argv = runtime.qcon_command(host, port, user, passwd, rlwrap=shutil.which("rlwrap") is not None)
    log.debug("exec: {}", " ".join(argv[:-1] + [f"{host}:{port}:{user}:***"]))
    # execvp, not subprocess: qcon owns the terminal from here, and replacing
    # this process rather than wrapping it is what makes Ctrl-C, Ctrl-D and
    # the exit code behave as they would if you had typed `qcon` yourself.
    try:
        os.execvp(argv[0], argv)
    except OSError as exc:
        # `which` found it a moment ago, so this is a race or a broken binary -
        # either way a message beats a traceback.
        _die(UqsError(f"could not start {argv[0]}: {exc}"))


def _proc_port(procname: str, base_port: int | None) -> int:
    """The port `procname` listens on in the stack at `base_port`, refusing a
    process that is not declared or not running.

    A process that is down is refused with how to start it, rather than left
    to qcon's or kola's bare connection refusal, which reads the same as a
    wrong port.
    """
    paths = _paths()
    ports = listing.configured_ports(paths, base_port=base_port)
    if procname not in ports:
        raise stack_procs.unknown_processes(procname)
    # Advisory: a check that cannot answer does not stop the call, since the
    # connection will say for itself whether anything is listening.
    try:
        up = procname in alive.running(paths, base_port=base_port)
    except (UqsError, OSError) as exc:  # ps failed or timed out, or is missing
        log.debug("could not tell whether {} is running: {}", procname, exc)
        up = True
    if not up:
        start = remedy.command(f"start {procname}", base_port)
        raise UqsError(f"{procname} is not running - start it with {start}")
    return int(ports[procname])


def _show_q(text: str) -> None:
    """Print what q's console would, exactly: no markup, no re-wrapping, and
    nothing at all for a result the console shows as nothing."""
    if text:
        typer.echo(text, nl=not text.endswith("\n"))


def _show_kola(value: object) -> None:
    """Print a kola-rendered answer as sent: a string result is not Rich markup."""
    console.print(qjson.printable(value), markup=False, highlight=False)


def _gateway_session(
    host: str,
    port: int,
    user: str,
    passwd: str,
    servers: str,
    render: str,
    via: via_target.Via | None = None,
    *,
    routed: bool = True,
) -> None:
    """The gateway's interactive session: every line through .gw.syncexec.
    Not `routed`: a session on any process, each line sent as typed - what
    `query` opens instead of qcon when the password is a real one, since
    qcon takes it on its command line (#1853)."""
    types = "".join("`" + t for t in servers.split())
    where = f"{host}:{port}" if via is None else via.where
    if routed:
        said = (f"gateway1 at {where} - each line runs as .gw.syncexec[...;{types}]. "
                "\\\\ or Ctrl-D to leave; uqs query --no-gateway for plain qcon.")  # fmt: skip
    else:
        said = (f"{where} - each line runs as typed (not qcon, which would put the "
                "password on its command line). \\\\ or Ctrl-D to leave.")  # fmt: skip
    console.print(said, markup=False, style="dim")
    try:
        stack_gateway.query_session(
            host,
            port,
            user,
            passwd,
            show=_show_q if render == stack_render.Q else _show_kola,
            fail=lambda msg: console.print(msg, markup=False, style="red"),
            servers=servers,
            render=stack_render.console_size if render == stack_render.Q else None,
            routed=routed,
            prompt="gateway1) " if routed else "q) ",
        )
    except Exception as exc:  # kola's own exception types on connect
        said = str(exc) if via is None else via.scrub(exc)
        what = "gateway1 at " if routed else ""
        _die(UqsError(f"could not open a session on {what}{where}: {said}"))


QueryJson = json_opt(
    '{"expression", "result"} - a table as [{column: value}], a dictionary as an object, '
    "a list as an array, a time as ISO text. Needs an expression"
)
_RenderOpt = ChoiceOpt(
    stack_render.RENDERERS,
    "--render",
    "How results print",
    notes=stack_render.NOTES,
    default=stack_render.DEFAULT_RENDERER,
    case_sensitive=False,
    envvar=stack_render.RENDER_ENV,
)


@app.command(
    cls=marked(
        Effect.CHANGES_STATE,
        no_dry_run="runs any q on a process - so it may change it, which is its Effect - "
        "and what it changes is the expression's: there is nothing to check without "
        "running it",
    )
)
def query(
    ctx: typer.Context,
    proc: ProcArg = None,
    expr: Annotated[
        str | None,
        typer.Argument(
            metavar="EXPR",
            help='q expression, e.g. "select count i by sym from quote"; omit it for an '
            "interactive session on the process",
        ),
    ] = None,
    port: Annotated[
        int | None,
        typer.Option(
            min=1,
            max=65535,
            help="Port to query directly, instead of naming PROC",
            autocompletion=completion.process_ports,
        ),
    ] = None,
    base_port: Annotated[
        int | None,
        typer.Option(
            min=1,
            max=65535,
            help="Stack base port PROC is resolved against (default: the runtime's)",
        ),
    ] = None,
    host: QHostOpt = "localhost",
    target: Annotated[
        str | None,
        target_opt(
            "--tunnel",
            "Deployment target (deploy_targets.toml) to query from here, through an "
            "ssh tunnel opened for the call; ports are the target's release's own",
        ),
    ] = None,
    user: QUserOpt = DEFAULT_USER,
    password_env: QPasswordEnvOpt = None,
    servers: Annotated[
        str,
        typer.Option(help="With the gateway: the process types an expression is routed to"),
    ] = stack_gateway.DEFAULT_SERVERS,
    gateway: Annotated[
        bool,
        typer.Option(
            "--via-gateway/--no-gateway",
            help="With the gateway: send through .gw.syncexec (the default), or as typed "
            "(and, with no expression, open plain qcon)",
        ),
    ] = True,
    render: _RenderOpt = None,
    export: ExportOpt = None,
    as_json: QueryJson = False,
) -> None:
    """Run a q expression on a running process, or open a session on it.

    With no expression,
    open an interactive session on it.

    Name the process first, `uqs query rdb1 'count quote'`, or give its
    `--port`. A lone word that names a process is PROC; any other is the
    expression. With neither it
    asks the gateway, gateway1 - the stack's front door, and the one process
    whose answer does not depend on which part of the day the data is in.

    On the gateway every expression is routed for you - it runs as
    `.gw.syncexec[expr;`rdb`hdb]`, across today's rows and history, and
    `--servers` names other process types - and so is every line of its
    interactive session. A `.gw.*` call or a `\\` command is sent as typed; an
    in-place `update`/`delete ... from `t` is refused (it would change live
    data); `--no-gateway` sends anything as typed. Any other process gets qcon.

    Results print as q's console prints them; `--render kola` shows the
    Python objects kola makes of them instead. `--export` always writes the
    data itself: a .csv spells an infinity `inf`; a .parquet keeps each column's
    type, which has none for an integer or a time, and a warning counts the
    values that changed.

    `--tunnel TARGET` asks a deployed target instead, from this machine: an
    ssh tunnel to it opens on a free loopback port for the call and closes
    after, and PROC (or the gateway) is resolved to a port by the
    target's own release. `--port` is then a port on the target. `uqs
    --target TARGET query` runs the whole command on the target instead; with
    --tunnel, `--export` writes here.
    """
    try:
        render = stack_render.renderer(render)
        proc, expr = _proc_first(proc, expr, port is not None)
        passwd = q_password(password_env)
    except UqsError as exc:
        _die(exc)
    if proc is not None and port is not None:
        _die(UqsUsageError("name the process to query once: PROC or --port N, not both"))
    if as_json and expr is None:
        _die(UqsError("--json needs an expression whose result it can print"))
    if proc is None and port is None:
        proc = stack_gateway.DEFAULT_PROC
    raw = not gateway
    routed = proc == stack_gateway.DEFAULT_PROC and not raw
    # by value, not by where it came from: uqs-mcp passes every default it states
    if not routed and servers != stack_gateway.DEFAULT_SERVERS:
        how = "--no-gateway" if raw else f"querying {proc or f'port {port}'} directly"
        _die(UqsUsageError(f"--servers is the gateway's routing: it does not apply with {how}"))
    if target is not None:
        if getattr(ctx.get_parameter_source("host"), "name", None) != "DEFAULT":
            _die(
                UqsUsageError(
                    "--tunnel names the machine to query - give --tunnel or --host, not both"
                )
            )
        try:
            # any q expression, or a q session, may change the server (#2179)
            change = f"`uqs query --tunnel {target}`"
            with via_target.connect(
                target, proc, port, base_port, user, passwd, change=change
            ) as via:
                _ask(expr, routed, via_target.LOOPBACK, via.port, user, passwd,
                     servers, render, export, via, as_json=as_json)  # fmt: skip
        except UqsError as exc:
            _die(exc)
        return
    if proc is not None and host not in LOCAL_Q_HOSTS:
        # PROC reads this machine's registry and process list, so on another
        # host both the port and the up/down check would describe the wrong one.
        _die(UqsError(REMOTE_PROC))
    if port is None:
        try:
            port = _proc_port(str(proc), base_port)
        except UqsError as exc:
            _die(exc)
        log.debug("query {} -> {}:{}", proc, host, port)
    _ask(expr, routed, host, port, user, passwd, servers, render, export, as_json=as_json)


@kola_safe.told_on_panic(_die)
def _ask(
    expr: str | None,
    routed: bool,
    host: str,
    port: int,
    user: str,
    passwd: str,
    servers: str,
    render: str,
    export,
    via: via_target.Via | None = None,
    *,
    as_json: bool = False,
) -> None:
    """Run `expr` - or, with none, a session - on host:port: the gateway's
    routing when `routed`. `via` is the target reached through a tunnel."""
    if expr is None:
        if export is not None:
            _die(UqsError("--export needs an expression whose result it can write"))
        if routed:
            _gateway_session(host, port, user, passwd, servers, render, via)
            return
        if passwd != DEFAULT_PASSWORD:
            # qcon takes the password as an argument, where ps shows it: a
            # real one gets uqs's own session instead (#1853).
            _gateway_session(host, port, user, passwd, servers, render, via, routed=False)
            return
        if via is not None:
            via_target.run_qcon(host, port, user, passwd)
            return
        _exec_qcon(host, port, user, passwd)
        return
    # --export and --json need the data, not its picture, so they take kola's.
    picture = render == stack_render.Q and export is None and not as_json
    size = stack_render.console_size() if picture else None
    # Who lays the answer out: runtime.query wraps it for a process asked
    # directly, while a routed expression carries its own layout - the
    # gateway's deferred reply skips any wrapper (stack/gateway.expression).
    wrap_size, shown = size, expr
    # kola makes an integral 0W null and aborts the process on a month, a char vector in a
    # dictionary or a byte that is not UTF-8: whatever reads the data, not q's picture, asks
    # q for a form it can decode. A document or a CSV, which spell an infinity, get every
    # column in the form that keeps it; Parquet and --render kola keep a column's type, so
    # only what kola cannot decode is changed (#2874)
    carry = not picture
    lite = carry and not (as_json or (export is not None and export.suffix.lower() == ".csv"))
    if routed:
        try:
            expr = stack_gateway.expression(expr, servers, size, carry=carry, lite=lite)
        except UqsError as exc:
            _die(exc)
        wrap_size = None
        log.debug("routed through the gateway: {}", expr)
    elif (typed := stack_gateway.deferred(expr, size, carry, lite)) is not None:
        # a .gw.syncexec typed to the gateway defers its reply: the join carries it
        expr, wrap_size = typed, None
    elif carry:
        expr = qjson.carried(expr, lite=lite)
    try:
        result = runtime.query(expr, port, host=host, user=user, passwd=passwd, render=wrap_size)
    except Exception as exc:  # kola raises its own exception types on connect/query failure
        if via is not None:
            _die(via.failed(exc))
        _die(UqsError(f"query failed: {exc}"))
    if carry:
        parquet = export is not None and export.suffix.lower() == ".parquet"
        if (lite or parquet) and (changed := qjson.lost(result)):
            log.warning("{}", qjson.lost_text(changed))
        result = qjson.uncarried(result)
    if as_json:
        _export(result, export)  # first: a result it cannot write is refused alone
        emit({"expression": shown, "result": Verbatim(result)})
        return
    if size is not None:
        _show_q(stack_render.text(result))
        return
    _export(
        result, export
    )  # first, as for --json: a frame the console cannot show is still written
    console.print(qjson.printable(result), markup=False, highlight=False)  # not Rich markup
