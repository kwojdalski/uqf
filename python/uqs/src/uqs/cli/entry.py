"""cli/entry.py - Typer CLI for the vendored uqf stack (see
docs/guides/uqs.md). Bridges lib/torq + lib/torq-finance-starter-pack
without editing either vendored tree.

All the actual bootstrapping/config logic lives in the model/, stack/ and
external/ modules, which uqs.mcp's FastMCP server calls too, so the
two front ends can't drift apart.

Reached through the `uqs` script entry point (pyproject.toml
[project.scripts]):

    uv run --project python/uqs uqs start all

or, after a one-time `uv tool install --editable python/uqs`:

    uqs start all

There was also a `uqs.py` shim next to the package, for invoking the CLI
by path before the entry point existed. Nothing executed it - every reference
was prose - so it was removed rather than maintained.
"""

from __future__ import annotations

# Imported for their side effect: each module registers its commands onto the
# shared `app`. That is what keeps `uqs start` spelled `uqs start`
# after the split - the alternative, a sub-Typer per module, would have made it
# `uqs lifecycle start` and broken every script and document that calls
# this CLI.
#
# The import ORDER is the order `--help` lists commands in, so isort is turned
# off for it: the fleet first, then the summary of it, then what reads it, then
# what writes code, then the external connectors and the machine's setup, then
# deploying a release. The groups (`data`, `config`, `job`, `connector`,
# `setup`) list after every flat command, in the order their modules register
# them; `job`'s operations (backfill, runs, gaps, preview) register on it from
# their own modules, under a help panel of their own (#1417).
#
# isort: off
from uqs.cli.fleet import exec_verb  # noqa: F401
from uqs.cli.fleet import lifecycle  # noqa: F401
from uqs.cli.job import backfill  # noqa: F401
from uqs.cli.job import job_run  # noqa: F401
from uqs.cli.fleet import cleanup  # noqa: F401
from uqs.cli.job import runs  # noqa: F401
from uqs.cli.job import progress  # noqa: F401
from uqs.cli.job import state as job_state_cmd  # noqa: F401
from uqs.cli.job import runs_stop  # noqa: F401
from uqs.cli.connector import receiver_contract  # noqa: F401
from uqs.cli.job import gaps  # noqa: F401
from uqs.cli.job import stranded  # noqa: F401
from uqs.cli.job import stream  # noqa: F401
from uqs.cli.job import verify  # noqa: F401
from uqs.cli.data import replay  # noqa: F401
from uqs.cli.data import seed  # noqa: F401
from uqs.cli.data import sample  # noqa: F401
from uqs.cli.data import migrate  # noqa: F401
from uqs.cli.data import compress  # noqa: F401
from uqs.cli.data import hdb_check  # noqa: F401
from uqs.cli.data import hdb_alter  # noqa: F401
from uqs.cli.data import hdb_sym  # noqa: F401
from uqs.cli.data import hdb_locks  # noqa: F401
from uqs.cli.data import snapshot  # noqa: F401
from uqs.cli.data import data_diff  # noqa: F401
from uqs.cli.table import apply as table_apply  # noqa: F401
from uqs.cli.segment import segment  # noqa: F401
from uqs.cli.summary import summary  # noqa: F401
from uqs.cli.summary import graph  # noqa: F401
from uqs.cli.fleet import query  # noqa: F401
from uqs.cli.fleet import inspect  # noqa: F401
from uqs.cli.config import config  # noqa: F401
from uqs.cli.fleet import logs  # noqa: F401
from uqs.cli.config import runtime_diff  # noqa: F401
from uqs.cli.config import runtime_prepare  # noqa: F401
from uqs.cli.config import sources  # noqa: F401
from uqs.cli.config import source_check  # noqa: F401
from uqs.cli.job import create  # noqa: F401
from uqs.cli.job import remove  # noqa: F401
from uqs.cli.job import install  # noqa: F401
from uqs.cli.connector import attach  # noqa: F401
from uqs.cli.connector import attachment_show  # noqa: F401
from uqs.cli.connector import attachment_state  # noqa: F401
from uqs.cli.connector import external  # noqa: F401
from uqs.cli.connector import connector_logs  # noqa: F401
from uqs.cli.connector import odbc  # noqa: F401
from uqs.cli.deploy import deploy  # noqa: F401
from uqs.cli.deploy import deploy_component  # noqa: F401
from uqs.cli.deploy import deploy_server  # noqa: F401
from uqs.cli.target import target  # noqa: F401
from uqs.cli.target import target_log  # noqa: F401
from uqs.cli.deploy import deploy_history  # noqa: F401
from uqs.cli.target import target_edit  # noqa: F401
from uqs.cli.target import target_adopt  # noqa: F401
from uqs.cli.target import target_set  # noqa: F401
from uqs.cli.target import target_tunnel  # noqa: F401
from uqs.cli.target import target_config  # noqa: F401
from uqs.cli.target import target_config_push  # noqa: F401
from uqs.cli.fleet import activity  # noqa: F401
from uqs.cli.config import lists  # noqa: F401
from uqs.cli.cron import cron  # noqa: F401
from uqs.cli.cron import cron_remove  # noqa: F401
from uqs.cli.preset import preset  # noqa: F401

# isort: on
import errno
import os
import signal
import sys
from typing import TYPE_CHECKING, NoReturn

import typer.main
from loguru import logger as loguru_logger
from typer import Abort
from typer._click.exceptions import ClickException, UsageError

from uqs import remedy
from uqs.cli.common.shared import EXIT_REFUSED, EXIT_USAGE, _env_log_level, app, json_refusal
from uqs.cli.common.zsh_completion import patch_zsh_completion_script
from uqs.deploy import control
from uqs.interpreter import removed_variables_problem
from uqs.logger import configure_logging, get_logger, json_requested
from uqs.paths import UqsError, UqsUsageError
from uqs.stack.envfiles import load_repo_env_files

if TYPE_CHECKING:
    from loguru import Record

log = get_logger()


def main() -> None:
    """Entry point for the `uqs` script."""
    try:
        _main()
    except OSError as exc:  # a full disk, a data root this user cannot write
        said = _os_refusal(exc)
        if said is None:
            raise
        log.opt(exception=exc).debug("{}", said)  # --debug: where it came from
        _refuse(said, EXIT_REFUSED)


#: What a write that has no path of its own can fail with, and no code is to blame for.
_DISK_ERRORS = {errno.ENOSPC, errno.EDQUOT, errno.EROFS, errno.EIO}


def _os_refusal(exc: OSError) -> str | None:
    """What the operating system refused, and on which path; None for an error that names
    none and is not the disk's, which is left to its traceback."""
    if exc.filename is None and exc.errno not in _DISK_ERRORS:
        return None
    paths = [os.fsdecode(p) for p in (exc.filename, exc.filename2) if isinstance(p, str | bytes)]
    why = exc.strerror or str(exc)
    return f"{' -> '.join(paths)}: {why}" if paths else why


def _main() -> None:
    # SIGTERM is how the MCP server cancels a call (mcp_server._stop). By default it
    # kills the process on the spot - no rollback, a held lock, an ssh child left
    # running; as Ctrl-C it unwinds through every `finally` (#3612).
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    configure_logging(component="uqs", level=_env_log_level())
    # Before any command, so every process a command starts inherits them -
    # see uqs.stack.envfiles. Logging is configured twice because the files may
    # set LOG_LEVEL, and a warning about the files needs a logger to land in.
    try:
        load_repo_env_files()
    except UqsError as exc:  # an unreadable .env: nothing runs on the wrong data
        _refuse(str(exc), 1)
    configure_logging(component="uqs", level=_env_log_level())
    # Under `uqs --target T`, every remedy this server's uqs logs - a refusal,
    # a warning, a hint - names the target it was reached through (#3376).
    if os.environ.get(remedy.VIA_TARGET_ENV):
        loguru_logger.configure(patcher=_scope_remedies)
    # The variables that chose an interpreter before #1753 (QCMD alone does
    # now): refused before any command, so none of them is silently ignored.
    removed = removed_variables_problem()
    if removed:
        _refuse(removed, 1)
    # Before app(): --install-completion and --show-completion are handled
    # inside it, and both read the template this swaps out.
    patch_zsh_completion_script()
    # `uqs --target TARGET <command>` runs the command on a deployed release
    # (#956). Here, before Typer parses anything, because what follows is the
    # SERVER's command line: the server's uqs parses it, and a command this
    # checkout no longer has, or has changed, still means what it means there.
    name, yes, rest = control.split_global(sys.argv[1:])
    if name is not None:
        interactive = sys.stdin.isatty() and sys.stdout.isatty()
        try:
            sys.exit(target.forward(name, yes, rest, interactive=interactive))
        except UqsError as exc:
            _refuse(str(exc), _exit_code(exc))
    if json_requested():
        _run_for_json()
    try:
        # prog_name: Click names the program from argv, so under `python -m uqs`
        # (the MCP server's child, cron, a source-only release) a remedy read
        # "`python -m uqs ... --help`", a command the reader cannot run (#3402).
        app(prog_name="uqs")
    except UqsError as exc:  # one a command did not catch: a refusal, not a traceback
        _refuse(str(exc), _exit_code(exc))


def _scope_remedies(record: Record) -> None:
    """A log record's message with its remedies scoped (remedy.scoped)."""
    record["message"] = remedy.scoped(record["message"])


def _exit_code(exc: UqsError) -> int:
    """2 for a command line wrong as given, 1 for any other refusal (#1885)."""
    return EXIT_USAGE if isinstance(exc, UqsUsageError) else EXIT_REFUSED


def _refuse(message: str, code: int) -> NoReturn:
    """Log `message`, print it as the --json refusal when --json was asked
    for (#1882), and exit `code`."""
    message = remedy.scoped(message)
    log.error("{}", message)
    json_refusal(message)
    sys.exit(code)


def _run_for_json() -> NoReturn:
    """The app, with what Click would print as its own error box turned into
    the one JSON document `--json` promises (#1882).

    Standalone, Click shows a usage error - a missing argument, an unknown
    option - as a box on stderr and exits 2, leaving stdout empty, so a caller
    parsing it reads a refusal as a broken pipe. Run non-standalone, the error
    reaches here: it is still exit 2 (a usage error), but stdout carries
    `{"ok": false, "error"}` like every other refusal."""
    command = typer.main.get_command(app)
    try:
        code = command.main(args=sys.argv[1:], prog_name="uqs", standalone_mode=False)
    except UsageError as exc:
        where = f" - `{exc.ctx.command_path} --help` shows its usage" if exc.ctx else ""
        _refuse(f"{exc.format_message()}{where}", exc.exit_code)
    except ClickException as exc:
        _refuse(exc.format_message(), exc.exit_code)
    except Abort:
        _refuse("aborted", 1)
    except UqsError as exc:
        _refuse(str(exc), _exit_code(exc))
    # Non-standalone, Click returns an Exit's code - and a command's own
    # return value, which no command here uses for anything but None.
    sys.exit(code if isinstance(code, int) else 0)


if __name__ == "__main__":
    main()
