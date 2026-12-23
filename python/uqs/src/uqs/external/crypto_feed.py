"""The cryptorust recorders as connectors: `uqs connector start crypto|crypto-fills`.

The process code is crypto.py's; this module only declares the two feeds, so
`external.feeds.discover()` - which reads `*_feed` modules - finds them. Their
functions are looked up when called, so what crypto.py holds at call time is
what runs.
"""

from __future__ import annotations

import re
from collections.abc import Mapping
from typing import Any

from uqs.external import connection, crypto
from uqs.external.crypto import (
    CRYPTO_FILLS_RECORDER_DEFAULT_POLL_MS,
    CRYPTO_FILLS_RECORDER_DEFAULT_SYMBOL,
    CRYPTO_FILLS_RECORDER_TABLE,
    CRYPTO_PUBLIC_TRADES_TABLE,
    CRYPTO_REAL_FILLS_RECORDER_TABLE,
    CRYPTO_RECORDER_DEFAULT_BOOK_DEPTH,
    CRYPTO_RECORDER_DEFAULT_INTERVAL_MS,
    CRYPTO_RECORDER_DEFAULT_SYMBOLS,
    CRYPTO_RECORDER_DEFAULT_VENUES,
    CRYPTO_RECORDER_TABLE,
    DEFAULT_OMS_SOCKET_PATH,
)
from uqs.external.feeds import ExternalFeed, FeedOption
from uqs.model.runtime_members import planted
from uqs.model.schemas import definitions_in
from uqs.paths import TABLES_FILE, UqsError, UqsPaths, UqsUsageError

_INTERVAL = (
    "How often it publishes (crypto) or polls the OMS (crypto-fills), a DURATION in whole ms"
)
_SYMBOLS = (
    "Comma-separated symbols: the ones to record (crypto), the one to tag the OMS's fills "
    "with, which carry none (crypto-fills)"
)


def _at_least_one(what: str) -> Any:
    """A `validate` refusing an empty list: `--symbols ,` split to nothing, and
    the recorder's config then had no first symbol to name (#2633)."""

    def check(value: Any, origin: str) -> None:
        if not value:
            raise UqsUsageError(f"{origin} names no {what} - give at least one, comma-separated")

    return check


def _exactly_one_symbol(value: Any, origin: str) -> None:
    """A `validate` for crypto-fills: the OMS's fills carry no symbol, and the recorder tags
    every row with one."""
    if len(value) != 1:
        raise UqsUsageError(
            f"{origin} names {len(value)} symbols - the fills recorder tags rows with one"
        )


def _ms(seconds: float) -> int:
    """A --interval DURATION as the whole milliseconds cryptorust's recorders take."""
    return round(seconds * 1000)


def _whole_ms(value: Any, origin: str) -> None:
    """A `validate` refusing a DURATION that is not whole milliseconds: _ms would round it
    (0.4ms to 0, a different mode; 2.5ms to 2) while a dry run reported the typed value."""
    if abs(value * 1000 - round(value * 1000)) > 1e-6:
        raise UqsError(f"{origin} is not a whole number of milliseconds - give e.g. 250ms")


def _a_table_name(value: Any, origin: str) -> None:
    """A `validate` refusing a blank table name: it would reach the recorder's config
    as a table of no name, which cryptorust refuses at its own startup instead."""
    if value is not None and not str(value).strip():
        raise UqsError(f"{origin} is blank - name a plant table, e.g. {CRYPTO_PUBLIC_TRADES_TABLE}")


def _columns(definition: str) -> list[str]:
    """The column names of a one-line `([]a:...;b:...)` table definition."""
    return re.findall(r"(?:\[\]|;)\s*(\w+):", definition)


def _check_trades_table(paths: UqsPaths, options: Mapping[str, Any]) -> None:
    """Refuse a trades table the plant does not hold - the tickerplant would drop
    every trade the recorder then published to it - or one shaped otherwise than
    crypto_public_trades, whose columns are the ones cryptorust's trade rows carry."""
    table = options["trades_table"]
    if not table:
        return
    held = planted(paths)
    if table not in held:
        raise UqsError(
            f"--trades-table {table}: this runtime's {TABLES_FILE} does not define it - the "
            f"tickerplant would refuse every trade. Use {CRYPTO_PUBLIC_TRADES_TABLE} (in a "
            "runtime that holds it), or declare the table"
        )
    reference = definitions_in(_tables_text(paths)).get(CRYPTO_PUBLIC_TRADES_TABLE)
    if reference and _columns(held[table]) != _columns(reference):
        raise UqsError(
            f"--trades-table {table}: its columns {_columns(held[table])} are not "
            f"{CRYPTO_PUBLIC_TRADES_TABLE}'s {_columns(reference)}, which the recorder's "
            "trade rows fill - the tickerplant would refuse every trade"
        )


def _tables_text(paths: UqsPaths) -> str:
    path = paths.repo_root / TABLES_FILE
    return path.read_text() if path.is_file() else ""


#: What crypto_book and crypto_trades are fed by, besides the in-stack mock.
RECORDER = "cryptorust's kdb recorder, which cryptomock1 stands in for"


def _start_recorder(paths: UqsPaths, options: Mapping[str, Any]) -> int:
    return crypto.start_crypto_recorder(
        paths,
        base_port=options["base_port"],
        venues=options["venues"],
        symbols=options["symbols"],
        book_depth=options["book_depth"],
        interval_ms=_ms(options["interval"]),
        credential=options["tp_credential"],
        trades_table=options["trades_table"],
    )


def _start_fills_recorder(paths: UqsPaths, options: Mapping[str, Any]) -> int:
    return crypto.start_crypto_fills_recorder(
        paths,
        base_port=options["base_port"],
        oms_socket_path=options["oms_socket_path"],
        symbol=options["symbols"][0],
        poll_interval_ms=_ms(options["interval"]),
        credential=options["tp_credential"],
    )


FEEDS = (
    ExternalFeed(
        "crypto",
        _start_recorder,
        lambda paths, kill=False: crypto.stop_crypto_recorder(paths, kill=kill),
        lambda paths: crypto.crypto_recorder_status(paths),
        options=(
            FeedOption(
                "symbols",
                _SYMBOLS,
                default=CRYPTO_RECORDER_DEFAULT_SYMBOLS,
                many=True,
                validate=_at_least_one("symbol"),
            ),
            FeedOption(
                "venues",
                "Comma-separated cryptorust venue names",
                default=CRYPTO_RECORDER_DEFAULT_VENUES,
                many=True,
                validate=_at_least_one("venue"),
            ),
            FeedOption(
                "book_depth",
                "Book depth levels per snapshot",
                type=int,
                default=CRYPTO_RECORDER_DEFAULT_BOOK_DEPTH,
                minimum=1,
                maximum=2**31 - 1,  # the recorder's YAML integer; a larger one is its parse failure
            ),
            FeedOption(
                "interval",
                _INTERVAL,
                type=float,
                duration=True,
                default=CRYPTO_RECORDER_DEFAULT_INTERVAL_MS / 1000,
                default_help=f"{CRYPTO_RECORDER_DEFAULT_INTERVAL_MS / 1000:g}s",
                validate=_whole_ms,
                minimum=0,  # 0 is a value, given as typed (#505); a negative is not
            ),
            FeedOption(
                "trades_table",
                "Also publish every public trade into this plant table, e.g. "
                f"{CRYPTO_PUBLIC_TRADES_TABLE}; omitted, no trades are published",
                validate=_a_table_name,
                metavar="TABLE",
            ),
            connection.BASE_PORT,
            connection.TP_CREDENTIAL,
        ),  # fmt: skip
        produces={CRYPTO_RECORDER_TABLE: RECORDER},
        title="crypto recorder status",
        about="order books, and public trades with --trades-table",
        check=_check_trades_table,
    ),
    ExternalFeed(
        "crypto-fills",
        _start_fills_recorder,
        lambda paths, kill=False: crypto.stop_crypto_fills_recorder(paths, kill=kill),
        lambda paths: crypto.crypto_fills_recorder_status(paths),
        options=(
            FeedOption(
                "oms_socket_path",
                "Unix socket of an already-running cryptorust OMS",
                default=DEFAULT_OMS_SOCKET_PATH,
                validate=connection.not_blank,
            ),
            FeedOption(
                "symbols",
                _SYMBOLS,
                default=(CRYPTO_FILLS_RECORDER_DEFAULT_SYMBOL,),
                many=True,
                validate=_exactly_one_symbol,
            ),
            FeedOption(
                "interval",
                _INTERVAL,
                type=float,
                duration=True,
                default=CRYPTO_FILLS_RECORDER_DEFAULT_POLL_MS / 1000,
                default_help=f"{CRYPTO_FILLS_RECORDER_DEFAULT_POLL_MS / 1000:g}s",
                validate=_whole_ms,
                minimum=0.001,
            ),
            connection.BASE_PORT,
            connection.TP_CREDENTIAL,
        ),  # fmt: skip
        produces={
            CRYPTO_REAL_FILLS_RECORDER_TABLE: RECORDER,
            CRYPTO_FILLS_RECORDER_TABLE: (
                "cryptorust's kdb fills recorder (`uqs connector start crypto-fills`) - "
                "SIMULATED paper fills"
            ),
        },
        title="crypto fills recorder status "
        "(sim_table = paper fills, real_table = confirmed executions)",
        about="the bot's fills",
        started_note=f"{CRYPTO_FILLS_RECORDER_TABLE} is SIMULATED, "
        f"{CRYPTO_REAL_FILLS_RECORDER_TABLE} is real",
    ),
)
