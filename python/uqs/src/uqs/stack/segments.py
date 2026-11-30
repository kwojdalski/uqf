"""Reading flow segmentation back: what `uqs segment` shows, and so uqs-mcp's
uqs_segment_* tools (#3053).

Every answer is one call to `.qetl.segment.tools` (src/etl/core/segment_tools.q)
in a short-lived q that loads the tree: the segmentations are its registry, a
model is its write-once snapshot in the status directory (digest checked), and a
window's statistics are flow_segment_stats's cells (#3061), which the
flow_segment_stats1 job publishes and its twin re-derives: q reads them, sums
them and prints the document. q computes every number
and refuses every bad request by name - an unknown segmentation or model, an
unbounded or over-long window, a breakdown limit out of range. This module
checks the few words it splices into the call, runs it, and returns the
document q printed. Nothing here writes: no call it makes records a snapshot or
touches a table.

The cells are read across the tiers (#3061): the q opens the stack's gateway at
the address it is handed - reached the way `uqs data diff` reaches this
machine's (deploy/diff_endpoints.py) - and reads the HDB and the RDB through it,
as `uqs data diff` reads a side's schema (.qetl.compare.on_tier). A gateway that
was not reached is handed over as the reason, and the HDB the q loads is read
alone; the document's `tiers` says which were read. Which cells each tier gives,
so that none is counted twice, is q's (.qetl.segment.tools.cells).

Part of flow segmentation, and removed with it (tests/qrun/test_segmentation_removal.py).
"""

from __future__ import annotations

import os
import re
import subprocess
import tempfile
from pathlib import Path
from typing import Any

from uqs import qjson
from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, UqsPaths, UqsUsageError
from uqs.stack import data_diff, runs
from uqs.timerange import TimeRange

#: The tree the q loads: the segmentations register as it loads.
_TREE = ("src/init.q", "src/etl/init.q")
#: The line the answer is on.
_MARK = "UQS_SEGMENT "
#: A segmentation's name or a model's id: the only words that reach the q call.
_NAME = re.compile(r"[a-z][a-z0-9_]*")
#: Seconds a read may take before it is killed.
TIMEOUT = 120


def _symbol(value: str, what: str, see: str) -> str:
    if not _NAME.fullmatch(value):
        raise UqsUsageError(f"{value!r} is not a {what} - see `{see}`")
    return f"`{value}"


#: What the q is handed for the gateway when it was not reached: why.
NOT_ASKED = "the gateway was not asked"


def script(
    call: str,
    hdb: Path | None = None,
    gateway: data_diff.Endpoint | None = None,
    login_file: str = "login",
) -> str:
    """The q the child runs: load the tree (then the HDB, for a read of its
    tables), open the gateway as `gw` for a read of the tiers, make the one
    call, print its answer or its refusal on a marked line.

    The login is read from `login_file`, never written into the script."""
    load = f'system "l {_q_path(hdb)}"; ' if hdb is not None else ""
    if gateway is None:
        reach = f'gw:"{NOT_ASKED}";'
    else:
        reach = f'gw:.qetl.compare.open[{gateway.q()};first read0 hsym `$"{login_file}"];'
    return "\n".join(
        [
            *(f"\\l {f}" for f in _TREE),
            qjson.PRECISION,
            reach,
            f"r:@[{{[x] {load}(1b;{call})}};::;{{[e] (0b;e)}}];",
            f'-1 "{_MARK}",.j.j $[first r; `ok`result!r; `ok`error!r];',
            "exit 0",
            "",
        ]
    )


def _q_path(path: Path) -> str:
    text = str(path)
    if any(c in text for c in '"\\\n'):
        raise UqsUsageError(f"{text!r}: an HDB path cannot hold a quote, a backslash or a newline")
    return text


def run(
    paths: UqsPaths,
    call: str,
    hdb: Path | None = None,
    gateway: data_diff.Endpoint | None = None,
    login: str = "",
) -> Any:
    """The answer to `call`, or a UqsError carrying q's own refusal."""
    q = q_interpreter()
    if q is None:
        raise UqsError("no q interpreter - set $QCMD, or put q on PATH; segmentation is read by q")
    status = runs.status_dir(paths)
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "segment.q"
        # the login in a file only this user reads, as `uqs data diff` hands it
        # over: never on the child's command line, in its script or its environment
        secret = Path(tmp) / "login"
        secret.touch(mode=0o600)
        secret.write_text(login)
        path.write_text(script(call, hdb, gateway, str(secret)))
        # no status directory is no stored model yet: q reads an empty one
        where = status if status.is_dir() else Path(tmp)
        try:
            done = subprocess.run(
                [str(q), str(path), "-q"],
                cwd=paths.repo_root,
                env={**os.environ, "UQF_STATUS_DIR": str(where)},
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=TIMEOUT,
                check=False,
            )
        except subprocess.TimeoutExpired:
            raise UqsError(f"reading flow segmentation: no answer after {TIMEOUT}s") from None
    found = [line[len(_MARK) :] for line in done.stdout.splitlines() if line.startswith(_MARK)]
    if not found:
        text = (done.stdout + done.stderr).strip()
        raise UqsError(f"reading flow segmentation failed:\n{text[-1500:]}")
    answer = qjson.loads(found[-1])
    if not answer["ok"]:
        raise UqsError(str(answer["error"]))
    return answer["result"]


def listing(paths: UqsPaths) -> list[dict]:
    """Every registered segmentation: name, config_id, entity, features, window,
    model, label, input, models (how many are stored) and model_ids (the newest)."""
    return run(paths, ".qetl.segment.tools.list[]")


def model(paths: UqsPaths, model_id: str) -> dict:
    """A stored model: its segments, standardisation, centroids and fit window."""
    return run(paths, f".qetl.segment.tools.model {_model(model_id)}")


def compare(paths: UqsPaths, model_a: str, model_b: str) -> dict:
    """Two stored models: centroid distances, label changes and share shifts."""
    return run(paths, f".qetl.segment.tools.compare[{_model(model_a)};{_model(model_b)}]")


def stats(
    paths: UqsPaths,
    name: str,
    window: TimeRange,
    *,
    limit: int,
    hdb: Path,
    gateway: data_diff.Endpoint | None = None,
    login: str = "",
) -> dict:
    """A segmentation's statistics over `window`: flow_segment_stats's cells
    summed, read through `gateway` from the RDB and the HDB when it was reached,
    else from the HDB at `hdb`. Its `tiers` are the tiers read, and `reason`
    why one was not."""
    if not hdb.is_dir():
        raise UqsError(f"no HDB at {hdb} - give the HDB directory with --hdb")
    start, end = window.bounds
    call = (
        f".qetl.segment.tools.stats[{_symbol(name, 'segmentation', 'uqs segment list')};"
        f"{runs.to_q_timestamp(start)};{runs.to_q_timestamp(end)};"
        f"{int(limit)};gw]"
    )
    return run(paths, call, hdb.resolve(), gateway, login)


def _model(model_id: str) -> str:
    return _symbol(model_id, "model id", "uqs segment list")
