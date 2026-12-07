"""Our odbc.q against KX's odbc.k, on the same queries (#2508).

src/etl/core/odbc.q replaces `\\l odbc.k` so ODBC can run on PeachQ. This runs
tests/q/odbc_parity.q once per client through scripts/dev/odbc_rosetta.sh (the
DuckDB driver; x86_64 under Rosetta on macOS) and requires identical output:
the whole-day datetime case, timeouts, and the refusals included - all but an
empty datetime column, which odbc.q leaves a datetime (#3339).

It needs the Rosetta setup (`scripts/dev/odbc_rosetta.sh setup`) and KX's
odbc.k as the reference (`scripts/dev/odbc_rosetta.sh fetch-odbc-k`); without
either it skips and says which. The default lane never needs ODBC.

Timeouts are accepted and pass through, but never EXPIRE: DuckDB's driver does
not interrupt a statement, so no expiry is compared.
"""

from __future__ import annotations

import os
import platform
import signal
import subprocess
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
ROSETTA = REPO / "scripts" / "dev" / "odbc_rosetta.sh"
SCRIPT = "tests/q/odbc_parity.q"


def _main_root() -> Path:
    """The main checkout's root, where the script builds output/odbc-x86_64."""
    common = subprocess.run(
        ["git", "-C", str(REPO), "rev-parse", "--path-format=absolute", "--git-common-dir"],
        capture_output=True,
        text=True,
        check=True,
    ).stdout.strip()
    return Path(common).parent


def skip_reason() -> str | None:
    """Why this cannot run here, or None when the ODBC setup is present."""
    if platform.system() != "Darwin":
        return "the parity run is wired to scripts/dev/odbc_rosetta.sh, which is macOS-only"
    prefix = _main_root() / "output" / "odbc-x86_64"
    if (
        not (prefix / "qhome" / "m64" / "odbc.so").is_file()
        or not (prefix / "odbcinst.ini").is_file()
    ):
        return "ODBC under Rosetta is not set up - run scripts/dev/odbc_rosetta.sh setup"
    if not (prefix / "qhome" / "odbc.k").is_file():
        return (
            "KX's odbc.k (the reference) is absent - run scripts/dev/odbc_rosetta.sh fetch-odbc-k"
        )
    return None


def rosetta_q(args: list[str], timeout: float) -> subprocess.CompletedProcess[str] | None:
    """Run q under Rosetta in its own process group; None if it outlives `timeout`.

    subprocess.run's own timeout kills only the wrapper script, then waits for
    EOF on pipes the q grandchild still holds - forever, when q never starts
    (#2792). Killing the whole group closes them.
    """
    proc = subprocess.Popen(
        [str(ROSETTA), "q", *args],
        cwd=REPO,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        start_new_session=True,
    )
    try:
        out, err = proc.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        os.killpg(proc.pid, signal.SIGKILL)
        return None
    return subprocess.CompletedProcess(proc.args, proc.returncode, out, err)


def run_client(impl: str) -> str:
    run = rosetta_q([SCRIPT, "-impl", impl, "-q"], timeout=300)
    assert run is not None, f"-impl {impl} did not finish in 300 s"
    assert run.returncode == 0, f"-impl {impl} exited {run.returncode}:\n{run.stdout}{run.stderr}"
    return run.stdout


def drop_line(out: str, name: str) -> str:
    """The client's output without the line `name|...`."""
    return "\n".join(line for line in out.splitlines() if not line.startswith(f"{name}|"))


def test_odbc_q_answers_exactly_as_odbc_k_does(tmp_path: Path) -> None:
    why = skip_reason()
    if why:
        pytest.skip(why)
    # A q that cannot even start under Rosetta is a machine that cannot run
    # this, like the missing setup above - not a difference between clients.
    probe = tmp_path / "probe.q"
    probe.write_text("exit 0\n")
    if rosetta_q([str(probe), "-q"], timeout=30) is None:
        pytest.skip("q under Rosetta does not start (an empty script ran past 30 s)")
    reference, ours = run_client("k"), run_client("q")
    # the one chosen difference (#3339): odbc.k casts an EMPTY datetime column to
    # a date, which typed every TIMESTAMP column of a metadata query as a date
    assert drop_line(ours, "eval_empty") == drop_line(reference, "eval_empty")
    # a comparison of two empty outputs would also be equal
    assert "eval_whole_day|(1b;+`a`d`whole`part!" in ours
    assert 'eval_unknown_handle|(0b;"invalid")' in ours
