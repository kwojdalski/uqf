"""The live Databento feed handler - an external, non-TorQ publisher.

The databento bundle's connector (#1776), installed with its q half into
src/etl/connectors/databento/ - beside databento_streamer.py, which `start`
runs from there - and never loaded from the bundle's own folder.

Like uqs's cryptorust recorders, this is not a process.csv row: it
opens its own kdb+ IPC handle straight to the tickerplant and calls
``.u.upd``, so it is started and stopped here rather than by ``torq.sh``.
The reason is the same one that keeps cryptorust out of the process table -
a q process cannot hold a Databento subscription, and TorQ only drives q.

**It carries bytes and decides nothing.** Databento's MBP-10 records go onto
the tickerplant in the source contract's own field order, unfolded and
unrenamed, and ``databento1`` (``eq_orderbook.q`` in the databento bundle)
applies ``.qetl.transform.apply[`eq_orderbook;...]`` - the same transform the ODBC
backfill uses - to fold forty per-level columns into four vectors.

That split is the whole point. The fold is forty columns of index
arithmetic with a level-ordering trap in it (bids0, bids1, bids10, bids2 is
what a lexical sort gives you), it already exists in q with worked
examples, and a Python reimplementation here would be a second place for it
to be wrong - drifting the first time Databento adds a level. So this file
has no opinion about what a book is.

## What it does have an opinion about

The three tickerplant rules, because they are transport concerns and this
is the transport:

1. ``.u.upd`` stamps its own ``time`` on receipt, so a publisher must not
   send one (``torq_pipeline.q``, invariant 1). Databento's own clock goes
   over as ``ts_event`` and survives as a column of its own.
2. ``.u.upd`` derives the row count from column length, so every column is
   a list, never a bare atom - even for a single record.
3. Column ORDER must match the table, because ``.u.upd`` positions by
   index, not by name. The order comes from the source declaration rather
   than a literal here, so a field added there cannot silently transpose
   two columns of the same type here.
"""

from __future__ import annotations

import os
from collections.abc import Mapping
from pathlib import Path
from typing import Any

from uqs.external import connection
from uqs.external.feeds import ExternalFeed, FeedOption
from uqs.external.lifecycle import START_SETTLE_SECONDS, DetachedProcess
from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths

log = get_logger()

#: The raw table the handler publishes onto. `databento1` subscribes to it.
DATABENTO_RAW_TABLE = "databento_mbp10"

#: Databento's own env var name, so an existing export just works.
DATABENTO_API_KEY_ENV = "DATABENTO_API_KEY"

DEFAULT_DATASET = "XNAS.ITCH"
DEFAULT_SYMBOLS = ("AAPL", "MSFT")


def pid_path(paths: UqsPaths) -> Path:
    """The handler's pid file, under the runtime's data beside the other
    external publishers': it is one torq.sh knows nothing about and so cannot
    stop. Per runtime: a file in the checkout was every runtime's, so one
    runtime's start was refused while another's ran, and its stop killed the
    other's feed (W03, #3204)."""
    return paths.torqdata / "databento_feed.pid"


def _process(paths: UqsPaths) -> DetachedProcess:
    return DetachedProcess(
        "the databento feed",
        pid_path(paths),
        paths.log_dir / "databento_feed.log",
    )


def is_databento_feed_running(paths: UqsPaths) -> bool:
    """Whether the handler this repository started is still alive."""
    return _process(paths).running()


def start_databento_feed(
    paths: UqsPaths,
    *,
    dataset: str = DEFAULT_DATASET,
    symbols: tuple[str, ...] = DEFAULT_SYMBOLS,
    api_key: str | None = None,
    credential: str | None = None,
    base_port: int | None = None,
) -> int:
    """Start the handler against the running stack's tickerplant.

    Refuses rather than starting a second one, and refuses without an API
    key rather than starting a process that will fail its first call - the
    same "resolve what can fail before any work happens" order
    ``.qetl.job.bounded.init`` follows. The q half (the raw table, databento1)
    is installed with this module, from the same bundle (#1776): without the
    bundle there is no `databento` connector to start. `credential` - stp1's,
    not Databento's - None resolves as uqs.external.connection says.
    """
    if is_databento_feed_running(paths):
        # Before the API-key check, so a second start says why it is refused.
        raise UqsError("the databento feed is already running - stop it first")

    key = api_key or os.environ.get(DATABENTO_API_KEY_ENV)
    if not key:
        raise UqsError(
            f"no Databento API key: set ${DATABENTO_API_KEY_ENV}, or pass --api-key-env NAME. "
            "Databento gives new accounts free credit; this feed does not run "
            "against a fixture."
        )

    port = connection.tickerplant_port(paths, base_port)
    tp_credential = connection.tp_credential(credential)

    runner = Path(__file__).resolve().parent / "databento_streamer.py"
    cmd = [
        "uv",
        "run",
        "--project",
        str(paths.repo_root / "python" / "uqs"),
        "python",
        str(runner),
        "--host",
        connection.TP_HOST,
        "--port",
        str(port),
        "--dataset",
        dataset,
        "--symbols",
        ",".join(symbols),
        "--table",
        DATABENTO_RAW_TABLE,
    ]

    proc = _process(paths)
    # Both secrets in its environment, never its argv: ps and the pid file
    # would show them (#1853).
    env = connection.credential_env(tp_credential, {**os.environ, DATABENTO_API_KEY_ENV: key})
    pid = proc.start(cmd, cwd=paths.repo_root, env=env, settle_seconds=START_SETTLE_SECONDS)
    log.info(
        f"started the databento feed (pid {pid}), {dataset} "
        f"{','.join(symbols)} -> stp1:{port} {DATABENTO_RAW_TABLE} - "
        f"logging to {proc.log_path}"
    )
    return pid


def stop_databento_feed(paths: UqsPaths, *, kill: bool = False) -> int | None:
    """Stop it, and say so when there was nothing to stop. The pid it stopped, or
    None: `uqs connector stop` reports from it (ExternalFeed.stop's contract), and
    reported a feed it had just stopped as not running when this returned nothing."""
    pid = _process(paths).stop(kill=kill)
    log.info(
        "no databento feed running" if pid is None else f"stopped the databento feed (pid {pid})"
    )
    return pid


def databento_feed_status(paths: UqsPaths) -> dict[str, str]:
    """What the CLI renders. Strings, because it is a display table."""
    return _process(paths).status(
        publishes=DATABENTO_RAW_TABLE, **{"folded by": "databento1 -> eq_orderbook"}
    )


def _start(paths: UqsPaths, options: Mapping[str, Any]) -> int:
    return start_databento_feed(
        paths,
        dataset=options["databento_dataset"],
        symbols=options["symbols"],
        api_key=options["api_key"],
        credential=options["tp_credential"],
        base_port=options["base_port"],
    )


FEED = ExternalFeed(
    "databento",
    _start,
    # Looked up when called, so what this module holds at call time is what runs.
    lambda paths, kill=False: stop_databento_feed(paths, kill=kill),
    lambda paths: databento_feed_status(paths),
    options=(
        FeedOption(
            "databento_dataset",
            "Databento dataset, e.g. XNAS.ITCH",
            default=DEFAULT_DATASET,
        ),
        FeedOption(
            "api_key",
            f"API key; defaults to ${DATABENTO_API_KEY_ENV}",
            secret=True,
            env=DATABENTO_API_KEY_ENV,
        ),
        FeedOption("symbols", "Comma-separated symbols", default=DEFAULT_SYMBOLS, many=True),
        connection.BASE_PORT,
        connection.TP_CREDENTIAL,
    ),
    produces={
        DATABENTO_RAW_TABLE: (
            "the external Databento feed handler (`uqs connector start databento`) "
            "or a `databento_backfill1` run"
        ),
    },
)
