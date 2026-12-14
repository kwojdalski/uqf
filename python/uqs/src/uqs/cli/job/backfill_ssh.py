"""`uqs job backfill --writer ssh://[USER@]HOST:PORT`: the writer reached through an ssh forward
(#3544). The writer's identity stays HOST:PORT (uqs.attach.backfill_remote.split_writer); this
is the way to reach it."""

from __future__ import annotations

from contextlib import AbstractContextManager
from pathlib import Path

from uqs.attach import backfill_remote
from uqs.deploy import control, inspection, tunnel
from uqs.paths import UqsError
from uqs.stack import run_modes


def split(writer: str, *, wait: bool, mode: str) -> tuple[str, str | None]:
    """(HOST:PORT, ssh destination or None) for --writer as typed; refused when an ssh:// writer
    is not waited on: the tunnel lasts only as long as the command, and a run left behind would
    lose its writer. A plan or validate run opens none."""
    found, dest = backfill_remote.split_writer(writer)
    if dest and not wait and mode not in run_modes.READ_ONLY_MODES:
        raise UqsError("--writer ssh://... needs --wait: the ssh tunnel lasts only as long as "
                       "this command, and a run left behind would lose its writer")  # fmt: skip
    return found, dest


def forward(root: Path, dest: str, writer: str) -> AbstractContextManager[int]:
    """The local port of `ssh -N -L` to the writer's port on DEST, for the block: the forward
    `uqs query --tunnel` opens (deploy/tunnel.py), to 127.0.0.1 on DEST. A backfill writes, so
    DEST being an inspection-only target refuses it before any ssh."""
    inspection.refuse(root, "`uqs job backfill --writer ssh://...`", ssh=dest, dest=None)
    _host, port = backfill_remote.parse_writer(writer)
    return tunnel.tunnel(control.Remote(name=dest, host=dest, dest=""), port)
