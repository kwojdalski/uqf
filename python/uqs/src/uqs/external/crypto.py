"""The cryptorust recorders - two external, non-TorQ publishers.

Neither is a process.csv-registered process: each is a Rust binary that
opens its own kdb+ IPC handle straight to the tickerplant and calls .u.upd,
the same wire protocol the q feeds use. So they are started and stopped
here rather than by torq.sh."""

from __future__ import annotations

import json
import os
import subprocess
from pathlib import Path

from uqs.external import connection
from uqs.external.lifecycle import START_SETTLE_SECONDS, DetachedProcess
from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths

log = get_logger()


# ---------------------------------------------------------------------------
# crypto recorder - spawns ~/github_projects/cryptorust's own
# kdb-market-data-recorder binary (Rust, entirely separate project/language)
# pointed at this demo's stp1. A proof of concept that this demo's kdb+
# infra isn't TorQ/q-specific: any process that can speak kdb+ IPC can
# publish onto the same tickerplant, alongside the q feeds above. Not a
# process.csv row - torq.sh only drives q processes, so this gets its own
# minimal subprocess + pidfile lifecycle instead.
# ---------------------------------------------------------------------------

CRYPTORUST_ROOT_ENV = "CRYPTORUST_ROOT"

# stp1 enforces access control on every incoming connection via .z.pw; the
# credential both recorders present is the one every connector shares,
# resolved by external/connection.py (#1786) - never a password of their own.
CRYPTO_RECORDER_TABLE = "crypto_book"
#: The table public trades go to when they are switched on (`--trades-table`): the plant's own.
CRYPTO_PUBLIC_TRADES_TABLE = "crypto_public_trades"
CRYPTO_RECORDER_DEFAULT_VENUES = ("binance_spot",)
CRYPTO_RECORDER_DEFAULT_SYMBOLS = ("BTC-USDT", "ETH-USDT")
CRYPTO_RECORDER_DEFAULT_BOOK_DEPTH = 5
CRYPTO_RECORDER_DEFAULT_INTERVAL_MS = 1000


def cryptorust_root(paths: UqsPaths) -> Path:
    """Where the sibling cryptorust checkout lives - override via
    $CRYPTORUST_ROOT; defaults to a sibling of this repo
    (~/github_projects/cryptorust), matching how both are normally checked
    out side by side under the same github_projects/ parent.
    """
    override = os.environ.get(CRYPTORUST_ROOT_ENV)
    if override:
        return Path(override)
    return paths.repo_root.parent / "cryptorust"


def _crypto_recorder_config_yaml(
    stp1_port: int,
    venues: list[str],
    symbols: list[str],
    credential: str,
    table: str,
    book_depth: int,
    interval_ms: int,
    trades_table: str | None = None,
) -> str:
    """cryptorust's ServiceConfig::from_yaml merges this onto its own
    embedded config/default.yaml, so only fields worth overriding need
    appear here - no PyYAML dependency needed for a handful of flat/list
    fields like this. `trades_table` names the table the recorder also publishes
    every public trade into (cryptorust's `kdb_market_data_recorder.trades_table`);
    None leaves the key out, which is how it is off.
    """
    # Each item a JSON string - a YAML double-quoted scalar - so `#x` is not
    # a comment nor `a: b` a mapping (#2633).
    venues_yaml = "\n".join(f"  - {json.dumps(v)}" for v in venues)
    symbols_yaml = "\n".join(f"  - {json.dumps(s)}" for s in symbols)
    return (
        f"market_symbol: {json.dumps(symbols[0])}\n"
        f"market_symbols:\n{symbols_yaml}\n"
        f"venues:\n{venues_yaml}\n"
        "kdb_market_data_recorder:\n"
        "  enabled: true\n"
        f"  host: {connection.TP_HOST}\n"
        f"  port: {stp1_port}\n"
        f"  credential: {json.dumps(credential)}\n"
        f"  table: {table}\n"
        f"  book_depth: {book_depth}\n"
        f"  interval_ms: {interval_ms}\n"
        + (f"  trades_table: {json.dumps(trades_table)}\n" if trades_table else "")
    )


def _write_owner_only(path: Path, text: str) -> None:
    """`text` into `path`, readable by its owner only - made so before the
    credential is written into it."""
    path.parent.mkdir(parents=True, exist_ok=True)
    path.touch(mode=0o600, exist_ok=True)
    path.chmod(0o600)
    path.write_text(text)


def _recorder(paths: UqsPaths) -> DetachedProcess:
    return DetachedProcess(
        "crypto recorder",
        paths.crypto_recorder_pid_path,
        paths.log_dir / "crypto_recorder.log",
    )


def is_crypto_recorder_running(paths: UqsPaths) -> bool:
    return _recorder(paths).running()


def start_crypto_recorder(
    paths: UqsPaths,
    base_port: int | None = None,
    venues: tuple[str, ...] = CRYPTO_RECORDER_DEFAULT_VENUES,
    symbols: tuple[str, ...] = CRYPTO_RECORDER_DEFAULT_SYMBOLS,
    book_depth: int = CRYPTO_RECORDER_DEFAULT_BOOK_DEPTH,
    interval_ms: int = CRYPTO_RECORDER_DEFAULT_INTERVAL_MS,
    credential: str | None = None,
    trades_table: str | None = None,
) -> int:
    """Build (if needed) and launch cryptorust's kdb-market-data-recorder,
    pointed at this demo's own stp1, publishing into `crypto_book` (defined
    in src/etl/plant_tables.q) - and, when `trades_table` names one, every
    public trade into it (`crypto_public_trades`). `credential` None resolves
    as external/connection.py says. Returns the spawned PID.
    """
    root = cryptorust_root(paths)
    if not (root / "Cargo.toml").is_file():
        raise UqsError(
            f"{root} doesn't look like a cryptorust checkout (no Cargo.toml) - "
            f"set ${CRYPTORUST_ROOT_ENV} if it's checked out somewhere else"
        )
    if is_crypto_recorder_running(paths):
        raise UqsError("crypto recorder is already running - stop it first")

    port = connection.tickerplant_port(paths, base_port)
    tp_credential = connection.tp_credential(credential)

    _write_owner_only(
        paths.crypto_recorder_config_path,
        _crypto_recorder_config_yaml(
            stp1_port=port,
            venues=list(venues),
            symbols=list(symbols),
            credential=tp_credential,
            table=CRYPTO_RECORDER_TABLE,
            book_depth=book_depth,
            interval_ms=interval_ms,
            trades_table=trades_table,
        ),
    )

    # cryptorust's pyo3 dependency's build script rejects a system Python
    # newer than PyO3 currently supports - this repo doesn't need pyo3 at
    # all (no Python extension built here), so forward-compatibility mode
    # is safe to force rather than requiring a specific Python on PATH.
    env = {**os.environ, "PYO3_USE_ABI3_FORWARD_COMPATIBILITY": "1"}
    log.info("building cryptorust's kdb-market-data-recorder (first run may take a while)...")
    _cargo_build(root, env, "kdb-market-data-recorder")

    binary = root / "target" / "debug" / "kdb-market-data-recorder"
    proc = _recorder(paths)
    pid = proc.start(
        [str(binary), "--config", str(paths.crypto_recorder_config_path)],
        cwd=root,
        env=env,
        new_session=False,
        settle_seconds=START_SETTLE_SECONDS,
    )
    log.info(
        "started cryptorust kdb-market-data-recorder (pid {}), publishing {} to {} - logging to {}",
        pid,
        ",".join(venues),
        CRYPTO_RECORDER_TABLE,
        proc.log_path,
    )
    return pid


def _cargo_build(root: Path, env: dict[str, str], binary: str) -> None:
    """`cargo build` of one cryptorust binary, or a UqsError: a failed build, or no
    cargo on PATH - the likeliest prerequisite to be absent, and from cron or
    launchd the PATH is short (D09)."""
    try:
        build = subprocess.run(
            ["cargo", "build", "--quiet", "--features", "standalone", "--bin", binary],
            cwd=root,
            env=env,
            capture_output=True,
            text=True,
            errors="replace",
            check=False,
        )
    except OSError as exc:
        raise UqsError(
            f"cannot run cargo to build {binary} ({exc.strerror or exc}) - install Rust "
            "(https://rustup.rs) or put cargo on the PATH uqs runs with"
        ) from None
    if build.returncode != 0:
        raise UqsError(f"cargo build failed:\n{build.stderr}")


def stop_crypto_recorder(paths: UqsPaths, *, kill: bool = False) -> int | None:
    """Stop the recorder; the pid stopped, or None when none was running - as
    every connector's stop reports it (#3247)."""
    # SIGTERM, not the ManagedService graceful-shutdown path (that only fires
    # on SIGINT/ctrl_c) - fine here: on_stop is a no-op, and an unhandled
    # SIGTERM just terminates the process, dropping its kdb+ IPC socket,
    # which stp1 sees as an ordinary disconnect.
    pid = _recorder(paths).stop(kill=kill)
    if pid is None:
        log.info("no cryptorust kdb-market-data-recorder running")
    else:
        log.info("stopped cryptorust kdb-market-data-recorder (pid {})", pid)
    return pid


def crypto_recorder_status(paths: UqsPaths) -> dict[str, str]:
    return _recorder(paths).status(
        table=CRYPTO_RECORDER_TABLE, config=str(paths.crypto_recorder_config_path)
    )


# ---------------------------------------------------------------------------
# crypto fills recorder - kdb-fills-recorder, cryptorust's fills publisher
# (src/bin/kdb_fills_recorder.rs) - polls BOTH get_recent_fills
# (SIMULATED/paper, -> crypto_sim_fills) and get_recent_real_fills (real
# confirmed executions, -> crypto_trades) each tick, into two separate
# tables. Independent lifecycle from start_crypto_recorder above: that one
# owns a Supervisor + live exchange connectors and needs a generated YAML
# config; this one just polls an already-running cryptorust service's OMS
# IPC socket (no connectors of its own), so plain CLI flags are enough for
# everything but stp1's credential, which goes in an owner-only config file
# (`--config`) rather than on its command line, where ps and the pid file
# would show it (#1853). Can run with or without the book recorder.
# ---------------------------------------------------------------------------

CRYPTO_FILLS_RECORDER_TABLE = "crypto_sim_fills"
CRYPTO_REAL_FILLS_RECORDER_TABLE = "crypto_trades"
DEFAULT_OMS_SOCKET_PATH = "/tmp/beacon.sock"
CRYPTO_FILLS_RECORDER_DEFAULT_SYMBOL = "BTC-USDT"
CRYPTO_FILLS_RECORDER_DEFAULT_POLL_MS = 1000


def _fills_recorder(paths: UqsPaths) -> DetachedProcess:
    return DetachedProcess(
        "crypto fills recorder",
        paths.crypto_fills_recorder_pid_path,
        paths.log_dir / "crypto_fills_recorder.log",
    )


def is_crypto_fills_recorder_running(paths: UqsPaths) -> bool:
    return _fills_recorder(paths).running()


def start_crypto_fills_recorder(
    paths: UqsPaths,
    base_port: int | None = None,
    oms_socket_path: str = DEFAULT_OMS_SOCKET_PATH,
    symbol: str = CRYPTO_FILLS_RECORDER_DEFAULT_SYMBOL,
    poll_interval_ms: int = CRYPTO_FILLS_RECORDER_DEFAULT_POLL_MS,
    credential: str | None = None,
) -> int:
    """Build (if needed) and launch cryptorust's kdb-fills-recorder,
    pointed at this demo's own stp1 - publishes SIMULATED (paper) fills
    into `crypto_sim_fills` and real confirmed executions into
    `crypto_trades` (both defined in src/etl/plant_tables.q)
    - see that binary's own doc header for the full trace of how each
    source differs. `oms_socket_path` must point at an already-running
    cryptorust service's IPC socket (its own `ipc.socket_path` config,
    default /tmp/beacon.sock) - this recorder has no exchange connectors
    of its own, it only polls that socket. `credential` None resolves as
    external/connection.py says. Returns the spawned PID.
    """
    root = cryptorust_root(paths)
    if not (root / "Cargo.toml").is_file():
        raise UqsError(
            f"{root} doesn't look like a cryptorust checkout (no Cargo.toml) - "
            f"set ${CRYPTORUST_ROOT_ENV} if it's checked out somewhere else"
        )
    if is_crypto_fills_recorder_running(paths):
        raise UqsError("crypto fills recorder is already running - stop it first")

    port = connection.tickerplant_port(paths, base_port)
    tp_credential = connection.tp_credential(credential)
    # cryptorust merges this onto its embedded defaults, as the book recorder's.
    _write_owner_only(
        paths.crypto_fills_recorder_config_path,
        f"kdb_fills_recorder:\n  credential: {json.dumps(tp_credential)}\n",
    )

    # same PyO3/system-Python workaround as start_crypto_recorder above.
    env = {**os.environ, "PYO3_USE_ABI3_FORWARD_COMPATIBILITY": "1"}
    log.info("building cryptorust's kdb-fills-recorder (first run may take a while)...")
    _cargo_build(root, env, "kdb-fills-recorder")

    binary = root / "target" / "debug" / "kdb-fills-recorder"
    proc = _fills_recorder(paths)
    pid = proc.start(
        [
            str(binary),
            "--config",
            str(paths.crypto_fills_recorder_config_path),
            "--oms-socket-path",
            oms_socket_path,
            "--kdb-host",
            connection.TP_HOST,
            "--kdb-port",
            str(port),
            "--kdb-table",
            CRYPTO_FILLS_RECORDER_TABLE,
            "--real-kdb-table",
            CRYPTO_REAL_FILLS_RECORDER_TABLE,
            "--poll-interval-ms",
            str(poll_interval_ms),
            "--symbol",
            symbol,
        ],
        cwd=root,
        env=env,
        new_session=False,
        settle_seconds=START_SETTLE_SECONDS,
    )
    log.info(
        "started cryptorust kdb-fills-recorder (pid {}), polling {} - "
        "SIMULATED fills -> {}, real fills -> {} - logging to {}",
        pid,
        oms_socket_path,
        CRYPTO_FILLS_RECORDER_TABLE,
        CRYPTO_REAL_FILLS_RECORDER_TABLE,
        proc.log_path,
    )
    return pid


def stop_crypto_fills_recorder(paths: UqsPaths, *, kill: bool = False) -> int | None:
    """Stop the fills recorder; the pid stopped, or None when none was running."""
    pid = _fills_recorder(paths).stop(kill=kill)
    if pid is None:
        log.info("no cryptorust kdb-fills-recorder running")
    else:
        log.info("stopped cryptorust kdb-fills-recorder (pid {})", pid)
    return pid


def crypto_fills_recorder_status(paths: UqsPaths) -> dict[str, str]:
    return _fills_recorder(paths).status(
        sim_table=CRYPTO_FILLS_RECORDER_TABLE, real_table=CRYPTO_REAL_FILLS_RECORDER_TABLE
    )
