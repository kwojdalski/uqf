#!/usr/bin/env python3
"""Run `qlinter analyze graph` and read its JSON (#1690).

q-lint's file dependency graph - which q file reads a global another defines,
or loads it by a literal path - read without running anything. Two callers:
scripts/gates/policy/module_deps.py (the library's module edges) and
scripts/dev/q_test_impact.py (which q tests a change reaches).

WHICH BINARY. `$QLINTER` if set, else `qlinter` on PATH - the same lookup as
the q-traps hook, so the gates that lint and the gates that draw the graph ask
one binary. It once read its own `$UQF_QLINTER`, from when the graph needed a
newer release than the pin; the pin has long passed it, and two variables let
a commit's hooks lint with one q-lint and draw edges with another (#3188).

WHICH RELEASE. A gate passes `root`, and is then refused unless the binary is
the release `.qlinter-version` pins under it: a build whose graph draws other
edges (or none) would otherwise turn module-deps and core-cycles green over a
tree that breaks them (#3188). q_test_impact.py, which picks tests rather than
gating, passes no root.

NO SILENT FALL-BACK. A binary without the subcommand raises GraphUnavailable,
naming the binary and the q-lint it needs. 0.14.14 reads `analyze` as a path
to lint and fails on it, so asking for `analyze graph --help` tells the two
apart without guessing from a version string (master still calls itself
0.14.14 until it is released).
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
from pathlib import Path

#: This checkout: scripts/gates/<this file>.
REPO = Path(__file__).resolve().parents[2]

#: Where the graph's binary is named, ahead of PATH.
ENV = "QLINTER"

#: The one place the qlinter release is pinned, under the root (q_traps.py reads it too).
VERSION_FILE = Path(".qlinter-version")

#: What a binary has to be to draw the graph - said in every refusal.
NEEDED = (
    "the q-lint release pinned in .qlinter-version, which has `qlinter analyze graph` "
    f"(v0.14.15 or later; install it, or point ${ENV} at a build of it)"
)


class GraphUnavailable(RuntimeError):
    """The qlinter found cannot draw the dependency graph."""


def binary() -> str:
    """The qlinter to ask: `$QLINTER` - a path, or a command on PATH - else the
    one on PATH. q_traps.py asks this too, so the two never resolve it apart
    (GATES-20): it took a bare `$QLINTER` for a missing linter."""
    explicit = os.environ.get(ENV)
    if explicit:
        if Path(explicit).is_file():
            return explicit
        found = shutil.which(explicit)
        if not found:
            raise GraphUnavailable(
                f"${ENV} names {explicit}, which is neither a file nor a command on PATH. "
                f"Needed: {NEEDED}"
            )
        return found
    found = shutil.which("qlinter")
    if not found:
        raise GraphUnavailable(f"no qlinter: ${ENV} is unset and none is on PATH. Needed: {NEEDED}")
    return found


def available(qlinter: str | None = None) -> bool:
    """Whether `qlinter` (default: binary()) has the `analyze graph` subcommand."""
    try:
        qlinter = qlinter or binary()
    except GraphUnavailable:
        return False
    try:
        result = subprocess.run(
            [qlinter, "analyze", "graph", "--help"], capture_output=True, text=True, timeout=60
        )
    except OSError:
        return False
    return result.returncode == 0 and "--direction" in result.stdout


def pinned_version(root: Path | None = None) -> str:
    """The release `root/.qlinter-version` pins, e.g. `v0.14.15` - this
    checkout's pin when that tree has none (a test's crafted tree, a
    `--root` that is not a checkout)."""
    pin = (root or REPO) / VERSION_FILE
    if not pin.is_file():
        pin = REPO / VERSION_FILE
    return pin.read_text(encoding="utf-8").strip()


def installed_version(qlinter: str) -> str:
    """`v<release>` from `qlinter --version`, or "unknown" when it does not say."""
    try:
        out = subprocess.run([qlinter, "--version"], capture_output=True, text=True, timeout=60)
    except OSError:
        return "unknown"
    words = out.stdout.split()
    return f"v{words[-1]}" if out.returncode == 0 and words else "unknown"


def require(qlinter: str | None = None, *, root: Path | None = None) -> str:
    """The binary, or GraphUnavailable saying which q-lint is needed.

    With `root`, the binary must also be the release `root/.qlinter-version`
    pins - this checkout's pin when that tree has none (a test's crafted tree).
    """
    qlinter = qlinter or binary()
    if not available(qlinter):
        raise GraphUnavailable(f"{qlinter} has no `qlinter analyze graph`. Needed: {NEEDED}")
    if root is not None:
        pinned = pinned_version(root)
        installed = installed_version(qlinter)
        if installed != pinned:
            raise GraphUnavailable(
                f"{qlinter} is qlinter {installed}, but {VERSION_FILE} pins {pinned}: another "
                "release draws other edges, so this gate would judge a different graph. "
                f"Install the pin, or point ${ENV} at a build of it."
            )
    return qlinter


def graph(
    paths: list[str],
    *,
    cwd: Path,
    direction: str = "dependencies",
    detail: bool = False,
    symbols: bool = False,
    qlinter: str | None = None,
    root: Path | None = None,
) -> dict:
    """`qlinter analyze graph` over `paths`, run in `cwd`, as parsed JSON.

    Paths in the result are relative to `cwd`. Raises GraphUnavailable when
    the binary cannot draw the graph (or, given `root`, is not the release pinned
    there), and RuntimeError when it fails on input.
    """
    qlinter = require(qlinter, root=root)
    cmd = [qlinter, "analyze", "graph", "--direction", direction]
    if detail:
        cmd.append("--detail")
    if symbols:
        cmd.append("--symbols")
    result = subprocess.run([*cmd, *paths], cwd=cwd, capture_output=True, text=True, timeout=600)
    if result.returncode != 0:
        raise RuntimeError(
            f"qlinter analyze graph failed ({result.returncode}): {result.stderr.strip()}"
        )
    return json.loads(result.stdout)
