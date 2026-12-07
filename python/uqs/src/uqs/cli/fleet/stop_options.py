"""The option every stop command shares, declared once (#2689).

`uqs stop`, `uqs job receiver stop`, `uqs job attachment remove`, `uqs
connector stop` and `uqs job runs stop` (#2690, once its stop file has not
worked) all stop a process by the one policy (uqs/process_stop.py): SIGTERM,
wait until it is confirmed gone, and report one still running rather than
call it stopped. `--kill` is the same escalation on each of them, so it is
written here and held to one meaning by tests/test_stop_options.py.
"""

from __future__ import annotations

from typing import Annotated, Any

import typer

from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.safety import dry_run_note, nothing_to_do_note
from uqs.cli.common.shared import console

KillOpt = Annotated[
    bool,
    typer.Option(
        "--kill",
        help="SIGKILL whatever is still running after SIGTERM and its grace - for a "
        "process that ignores a normal stop. The last resort: no clean shutdown, and a "
        "tickerplant may leave its log's last message torn",
    ),
]


#: `uqs stop --json`'s document (#3088 item 41), as `start --json` says what it started.
StopJson = json_opt(
    '{"dry_run", "stopped": [{process, pid, outcome}], "not_running", "left_running", '
    '"ok"} - outcome stopped, killed or still running; with --dry-run, {"dry_run", '
    '"would_stop", "ok"}'
)


def stop_document(paths: Any, names: str, port: int | None, kill: bool) -> int:
    """Stop `names` as `uqs stop` does, print the one document, and return the exit code:
    1 when a pid survives or one is left running that uqs may not stop, as without --json."""
    from uqs.stack import stopping

    idle, stopped, left = stopping.stop_stack(paths, names, port, kill=kill)
    ok = not left and all(s.result.gone for s in stopped)
    emit({
        "dry_run": False,
        "stopped": [{"process": s.name, "pid": s.result.pid, "outcome": s.result.verdict}
                    for s in stopped],
        "not_running": idle,
        "left_running": left,
        "ok": ok,
    })  # fmt: skip
    return 0 if ok else 1


def print_would_stop(wanted: list[str], kill: bool) -> None:
    """`uqs stop --dry-run`'s report: what it would stop, or that nothing of it
    runs - "would stop: " then "run it again" sent the operator to a real run
    that stops nothing (ERRMSG3-6)."""
    if not wanted:
        console.print("would stop: nothing - none of it is running", markup=False)
        console.print(nothing_to_do_note())
        return
    how = "stop, SIGKILL if need be" if kill else "stop"
    console.print(f"would {how}: {' '.join(wanted)}", markup=False)
    console.print(dry_run_note())
