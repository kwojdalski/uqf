"""Running a preset (#3491): its command, with options for this one time, as a child uqs.

The child runs on the run's runtime (`UQS_RUNTIME`), the one it was saved on,
whatever this shell says, as a cron entry's does (uqs.cron.runs). Its output is
the terminal's; one outcome record per run - the run, when it started and ended,
the command and its exit code - is appended beside the machine's runs
(uqs.preset.store.record), whichever layer the run comes from. `uqs preset run`
exits with the command's own code.

The words are composed here, not checked: the CLI parses them with the real
command tree first (uqs.cli.preset.preset).
"""

from __future__ import annotations

import os
import sys
from collections.abc import Iterable
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

from uqs.cron import child
from uqs.paths import UqsError
from uqs.preset import store
from uqs.runtimes import RUNTIME_ENV

#: Names the preset a child uqs runs for, as UQS_CRON_ENTRY names a cron entry's.
ENV = "UQS_PRESET"


def option_names(words: Iterable[str]) -> set[str]:
    """The option names `words` give - `--from` for `--from=x` - up to a bare `--`."""
    out = set()
    for w in words:
        if w == "--":
            break
        if w.startswith("-") and len(w) > 1 and not w[1:2].isdigit():
            out.add(w.split("=", 1)[0])
    return out


def clashes(params: Iterable[Any], saved: list[str], extra: list[str]) -> list[str]:
    """The options both `saved` and `extra` give, among the command's single-valued ones:
    `params` are its Click parameters. A repeatable option (`--date`, `--set`) adds a value
    and is no clash; any other given twice would let the later silently win."""
    given, more = option_names(saved), option_names(extra)
    out = []
    for p in params:
        opts = set(getattr(p, "opts", ())) | set(getattr(p, "secondary_opts", ()))
        is_option = any(o.startswith("-") for o in opts)  # an argument's opts is its bare name
        if not is_option or getattr(p, "multiple", False) or getattr(p, "count", False):
            continue
        if opts & given and opts & more:
            out.append("/".join(sorted(opts & (given | more))))
    return sorted(out)


def execute(
    r: store.Run, args: list[str], cwd: Path | None = None, machine_root: Path | None = None
) -> int:
    """Run `args` as a child uqs on `r`'s runtime, in the caller's directory (`cwd` None), as
    typed there would; record the outcome, return its exit code."""
    env = {**os.environ, RUNTIME_ENV: r.runtime, ENV: r.name}
    started = datetime.now(UTC)
    code = child.run([sys.executable, "-m", "uqs", *args], cwd=cwd, env=env).returncode
    try:
        store.record(
            r.name,
            {
                "run": r.name,
                "layer": r.layer,
                "started": started.isoformat(),
                "ended": datetime.now(UTC).isoformat(),
                "command": ["uqs", *args],
                "runtime": r.runtime,
                "exit_code": code,
            },
            machine_root,
        )
    except (OSError, UqsError) as exc:  # the command's code is the answer, not this
        print(f"uqs preset run {r.name}: its outcome could not be recorded: {exc}", file=sys.stderr)
    return code
