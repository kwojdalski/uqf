"""A TorQ launcher for a test that runs `python -m uqs` and must start nothing (#3044).

A test that runs the real CLI in a subprocess gets none of conftest.py's
monkeypatches, so a command that reaches a start runs the checkout's torq.sh
for real. `uqs start --json` with no arguments is `torq.sh start all`:
test_json_stdout.py's contract test once left the whole uqf stack (22
processes on -stackid 6050) running after every run. Under this launcher, set
as UQS_TORQ_LAUNCHER (stack/launcher.py), a starting verb fails at once,
saying so, and every other verb - summary, print - runs the launcher it stands
in for, so a command's answer is otherwise what it would have been.
"""

from __future__ import annotations

import os
import shlex
from pathlib import Path

from uqs.paths import default_paths
from uqs.stack.launcher import LAUNCHER_ENV
from uqs.stack.start_policy import STARTING_VERBS

#: The exit status of a starting verb under this launcher.
REFUSED = 3


def launcher_that_starts_nothing(directory: Path) -> Path:
    """Write the launcher into `directory` and return its path."""
    real = os.environ.get(LAUNCHER_ENV) or str(default_paths().torqhome / "torq.sh")
    script = directory / "torq.sh"
    script.write_text(
        "#!/bin/sh\n"
        f'case "$1" in {"|".join(STARTING_VERBS)})\n'
        '  echo "test launcher: torq.sh $* is not run by a test (#3044)" >&2\n'
        f"  exit {REFUSED} ;;\n"
        "esac\n"
        f'exec {shlex.quote(real)} "$@"\n'
    )
    script.chmod(0o755)
    return script
