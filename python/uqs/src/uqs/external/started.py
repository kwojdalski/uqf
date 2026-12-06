"""What a detached start does once its process exists (#3007, #3253): record its
pid whole, give it a moment to refuse its configuration, and stop it when the
start goes no further - so no process is left that no pid file tracks.

lifecycle.DetachedProcess's, split out of it to keep that module readable.
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

from uqs.paths import UqsError


def record_pid(pid_path: Path, pid: int, identity: str) -> None:
    """Write the pid file whole or not at all: a reader never sees half of it (#3253)."""
    pid_path.parent.mkdir(parents=True, exist_ok=True)
    tmp = pid_path.with_name(f".{pid_path.name}.{os.getpid()}.tmp")
    tmp.write_text(f"{pid}\n{identity}\n")
    tmp.replace(pid_path)


def abandon(process: subprocess.Popen[bytes], grace: float) -> None:
    """Stop `process`, a start that went no further: SIGTERM, then SIGKILL after `grace`."""
    if process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=grace)
    except subprocess.TimeoutExpired:
        process.kill()


def require_settled(
    process: subprocess.Popen[bytes], seconds: float, label: str, pid_path: Path, log_path: Path
) -> None:
    """Raise unless `process` is still up after `seconds` with no parse error in its
    log (#3007); a failed start leaves no pid file behind."""
    try:
        code = process.wait(timeout=seconds)
    except subprocess.TimeoutExpired:
        code = None
    tail = log_path.read_text(errors="replace").strip().splitlines()[-3:]
    parse_error = any("ParseError" in line for line in tail)
    if code is None and not parse_error:
        return
    if code is None:
        process.terminate()
        process.wait()
    pid_path.unlink(missing_ok=True)
    how = f"exited with status {code}" if code is not None else "refused its configuration"
    said = " | ".join(tail) or "(no output)"
    raise UqsError(f"{label} {how} right after starting: {said} - see {log_path}")
