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
hands the few words it splices into the call to q as data, runs it, and returns
the document q printed, each time in it with its offset. Nothing here writes: no
call it makes records a snapshot or touches a table.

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

import subprocess
import tempfile
from pathlib import Path
from typing import Any

from uqs import qjson
from uqs.interpreter import q_interpreter
from uqs.model import load_plan_q
from uqs.paths import UqsError, UqsPaths, UqsUsageError
from uqs.stack import data_diff, runs
from uqs.stack.env import with_interpreter
from uqs.timefmt import timestamp
from uqs.timerange import TimeRange

#: The line the answer is on.
_MARK = "UQS_SEGMENT "
#: Seconds a read may take before it is killed.
TIMEOUT = 120
#: The keys that are times, at any depth: a window's ends and a model's fit window.
#: q's `.j.j` writes a timestamp with no zone, and each of these is UTC.
_TIMES = frozenset({"range_from", "range_to", "fit_from", "fit_to"})


def _q_string(text: str) -> str:
    """`text` as a q string literal - data, never code. Not enlisted: `$ of one
    character is a symbol atom, as of several."""
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def _symbol(value: str, what: str) -> str:
    """A segmentation's name or a model's id as a q symbol, passed as data: q's
    registry and snapshot store decide whether it names one, and refuse one that
    does not naming the ones there are - one rule, whatever the spelling (#3063)."""
    if not value:
        raise UqsUsageError(f"no {what} given - see `uqs segment list`")
    return f"(`$({_q_string(value)}))"


def _utc(value: Any) -> Any:
    """Every time in a document as ISO-8601 with its offset (docs/reference/cli.md),
    as `uqs data diff` gives its own (deploy/diff_endpoints._utc)."""
    if isinstance(value, dict):
        return {k: timestamp(v, naive="utc") if k in _TIMES else _utc(v) for k, v in value.items()}
    if isinstance(value, list):
        return [_utc(v) for v in value]
    return value


#: What the q is handed for the gateway when it was not reached: why.
NOT_ASKED = "the gateway was not asked"


def script(
    call: str,
    hdb: Path | None = None,
    gateway: data_diff.Endpoint | None = None,
    login_file: str = "login",
    checks: str = "",
) -> str:
    """The q the child runs: load the tree, run `checks` - q's own refusals of
    a command line wrong as given, answered marked `usage` - then load the HDB
    (for a read of its tables), open the gateway as `gw` for a read of the
    tiers, make the one call, print its answer or its refusal on a marked line.

    The HDB's path is data: q changes into it and loads `.`, since `\\l` cannot
    take a path with a space (#3063). The login is read from `login_file`,
    never written into the script."""
    load = ""
    if hdb is not None:
        at = _q_path(hdb)
        # a failed load names the directory: `--hdb .` at the tree's root failed on a .md file
        why = f'"segment: --hdb ",{at}," does not load as an HDB: ",e'
        load = f'@[{{[p] system "cd ",p; system "l ."}};{at};{{[e] \'{why}}}]; '
    if gateway is None:
        reach = f'gw:"{NOT_ASKED}";'
    else:
        reach = f'gw:.qetl.compare.open[{gateway.q()};first read0 hsym `$"{login_file}"];'
    return "\n".join(
        [
            # the segmentations are core's and register as it loads; no job is needed (#3324)
            *load_plan_q.selected_tree([]),
            qjson.PRECISION,
            reach,
            f'u:@[{{[x] {checks}; ""}};::;{{[e] e}}];',
            f"r:$[count u; (0b;u); @[{{[x] {load}(1b;{call})}};::;{{[e] (0b;e)}}]];",
            f'-1 "{_MARK}",.j.j $[first r; `ok`result!r; `ok`error`usage!(0b;r 1;0<count u)];',
            "exit 0",
            "",
        ]
    )


def _q_path(path: Path) -> str:
    text = str(path)
    if "\n" in text or "\0" in text:
        raise UqsUsageError(f"{text!r}: an HDB path cannot hold a newline")
    return _q_string(text)


def run(
    paths: UqsPaths,
    call: str,
    hdb: Path | None = None,
    gateway: data_diff.Endpoint | None = None,
    login: str = "",
    checks: str = "",
) -> Any:
    """The answer to `call`, its times with their offset, or a UqsError carrying
    q's own refusal - a UqsUsageError where `checks` refused the command line."""
    env = with_interpreter(paths)
    q = q_interpreter(env)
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
        path.write_text(script(call, hdb, gateway, str(secret), checks))
        # no status directory is no stored model yet: q reads an empty one
        where = status if status.is_dir() else Path(tmp)
        try:
            done = subprocess.run(
                [str(q), str(path), "-q"],
                cwd=paths.repo_root,
                env={**env, "UQF_STATUS_DIR": str(where)},
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                errors="replace",  # q may print bytes that are not UTF-8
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
        raise (UqsUsageError if answer.get("usage") else UqsError)(str(answer["error"]))
    return _utc(answer["result"])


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


class NoHdb(UqsError):
    """There is no HDB to read and no gateway to read the tiers through."""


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
    why one was not. A window or limit q refuses is a UqsUsageError: the
    command line is wrong as given, as a reversed window is (#3063).

    A local HDB is needed only when the gateway was not reached: a reached
    gateway holds both tiers, so an HDB directory that does not exist yet (before
    the first end of day, the RDB alone has the cells) is no reason to refuse."""
    reached = gateway is not None and bool(gateway.address)
    local: Path | None = hdb
    start, end = window.bounds
    a, b = runs.to_q_timestamp(start), runs.to_q_timestamp(end)
    call = f".qetl.segment.tools.stats[{_symbol(name, 'segmentation')};{a};{b};{int(limit)};gw]"
    checks = (
        f".qetl.segment.tools.require_window[{a};{b}]; "
        f".qetl.segment.tools.require_limit {int(limit)}"
    )
    if not hdb.is_dir():
        if not reached:
            # a refused window or segmentation is named before the missing HDB
            run(
                paths,
                f".qetl.segment.config_id {_symbol(name, 'segmentation')}",
                None,
                None,
                login,
                checks,
            )
            raise NoHdb(f"no HDB at {hdb} - give the HDB directory with --hdb")
        local = None  # nothing local to load: the tiers are read through the gateway
    return run(paths, call, None if local is None else local.resolve(), gateway, login, checks)


def _model(model_id: str) -> str:
    return _symbol(model_id, "model id")
