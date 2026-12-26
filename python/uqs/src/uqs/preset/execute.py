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

import contextlib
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


def _gives(words: Iterable[str], opts: set[str]) -> bool:
    """Whether `words` give one of `opts`, in any spelling Click reads: `--from x`, `--from=x`,
    and a short option with its value attached (`-l5` is `-l 5`; #3519). Up to a bare `--`."""
    shorts = {o for o in opts if len(o) == 2 and o[0] == "-" and o[1] != "-"}
    for w in words:
        if w == "--":
            break
        if not w.startswith("-") or len(w) < 2 or w[1].isdigit():
            continue
        if w.split("=", 1)[0] in opts or (not w.startswith("--") and w[:2] in shorts):
            return True
    return False


def clashes(params: Iterable[Any], saved: list[str], extra: list[str]) -> list[str]:
    """The options both `saved` and `extra` give, among the command's single-valued ones:
    `params` are its Click parameters. A repeatable option (`--date`, `--set`) adds a value
    and is no clash; any other given twice would let the later silently win."""
    out = []
    for p in params:
        opts: set[str] = {*getattr(p, "opts", ()), *getattr(p, "secondary_opts", ())}
        is_option = any(o.startswith("-") for o in opts)  # an argument's opts is its bare name
        if not is_option or getattr(p, "multiple", False) or getattr(p, "count", False):
            continue
        if _gives(saved, opts) and _gives(extra, opts):
            out.append("/".join(sorted(opts)))
    return sorted(out)


def _record(r: store.Run, outcome: dict[str, Any], machine_root: Path | None) -> None:
    """Record a run's outcome, unless its preset was removed meanwhile, or removed and saved
    again as another command: its outcomes went with it, and one saved later under the name must
    not inherit this one's. Under the layer's lock, as `preset remove` is; in a repository this
    user cannot write there is no lock to take, and no one to remove a shared preset."""
    writable = os.access(store.path(r.layer, machine_root).parent, os.W_OK)
    with store.locked(r.layer, machine_root) if writable else contextlib.nullcontext():
        try:
            now = store.load_layer(r.layer, machine_root, only=r.name).get(r.name)
        except UqsError:  # an unreadable file cannot say it was removed
            now = r
        if now is not None and (now.run, now.runtime) == (r.run, r.runtime):
            store.record(r.name, outcome, machine_root)


def execute(
    r: store.Run, args: list[str], cwd: Path | None = None, machine_root: Path | None = None
) -> int:
    """Run `args` as a child uqs on `r`'s runtime, in the caller's directory (`cwd` None), as
    typed there would; record the outcome, return its exit code."""
    env = {**os.environ, RUNTIME_ENV: r.runtime, ENV: r.name}
    started = datetime.now(UTC)
    code = child.run([sys.executable, "-m", "uqs", *args], cwd=cwd, env=env).returncode
    try:
        _record(
            r,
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
