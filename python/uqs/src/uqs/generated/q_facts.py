"""q facts uqs reads, generated from the q tree - DO NOT EDIT.

Written by scripts/generate/q_facts.py, which loads src/ under KDB-X and
reads each value (#818). A hook runs it with --check, so a change to any of
these in q fails the commit until this file is regenerated.
"""

#: what a write may do with a row whose key exists - .qetl.io.strategies
IO_STRATEGIES: tuple[str, ...] = (
    "upsert",
    "replace",
    "ignore",
    "fill",
    "append",
    "fail",
)

#: the order a backfill does its windows in - .qetl.window_order.known
WINDOW_ORDERS: tuple[str, ...] = (
    "oldest_first",
    "newest_first",
)

#: which gaps make an on_conflict fill patch a row - .qetl.io.fill_whens
FILL_WHENS: tuple[str, ...] = (
    "any",
    "all",
)

#: the strategy a worker that declares none writes with - .qetl.io.default_strategy
DEFAULT_IO_STRATEGY: str = "upsert"

#: what a bounded run may do - .qetl.job.bounded.runtime.modes
RUN_MODES: tuple[str, ...] = (
    "validate",
    "plan",
    "dry_run",
    "run",
)

#: the run modes that open no source and write nothing - .qetl.job.bounded.runtime.read_only_modes
READ_ONLY_RUN_MODES: tuple[str, ...] = (
    "validate",
    "plan",
)

#: the levels .qetl.log writes, least to most severe - .qetl.log.levels
LOG_LEVELS: tuple[str, ...] = (
    "TRACE",
    "DEBUG",
    "INFO",
    "WARNING",
    "ERROR",
)

#: the log channels a record may carry in its id - .qetl.log.channels (#2274)
LOG_CHANNELS: tuple[str, ...] = (
    "lifecycle",
    "ipc",
    "source",
    "transform",
    "storage",
    "coverage",
    "eod",
    "config",
)

#: the run ledger's columns - cols .qetl.run.init_runs[]
ETL_RUNS_COLUMNS: tuple[str, ...] = (
    "run_id",
    "worker",
    "process",
    "host",
    "pid",
    "started_at",
    "ended_at",
    "status",
    "dataset",
    "source_version",
    "range_from",
    "range_to",
    "width",
    "windows_planned",
    "windows_completed",
    "windows_failed",
    "rows_published",
)

#: the run facts ledger's columns - cols .qetl.run.init_meta[]
ETL_RUN_META_COLUMNS: tuple[str, ...] = (
    "run_id",
    "dataset",
    "range_from",
    "range_to",
    "label",
    "text",
    "recorded_at",
)

#: every state a worker's status file may record - .qetl.status.status_states
STATUS_STATES: tuple[str, ...] = (
    "starting",
    "running",
    "idle",
    "completed",
    "failed",
    "stopped",
)

#: the states that end a run - .qetl.status.terminal_states
STATUS_TERMINAL_STATES: tuple[str, ...] = (
    "idle",
    "completed",
    "failed",
    "stopped",
)

#: every key of a worker's status file, in order - .qetl.status.fields
STATUS_FIELDS: tuple[str, ...] = (
    "worker",
    "instance_id",
    "state",
    "source_version",
    "range_from",
    "range_to",
    "cursor",
    "rows_published",
    "rows_fetched",
    "windows_completed",
    "reactions_owed",
    "error",
    "updated_at",
    "pid",
    "host",
    "pid_space",
    "proc_start",
    "run_id",
    "mode",
    "clipped_to",
    "deadline",
)

#: the states a worker's process exits 0 for - .qetl.job.bounded.exit_code
STATUS_SUCCESS_STATES: tuple[str, ...] = (
    "idle",
    "completed",
)

#: a status file's name before the instance id - .qetl.status.file_prefix
STATUS_FILE_PREFIX: str = "airflow_status_"

#: a status file's name after the instance id - .qetl.status.file_suffix
STATUS_FILE_SUFFIX: str = ".txt"

#: a stop file's name after <worker>.<pid> - .qetl.job.bounded.stop.suffix (#2677)
STOP_FILE_SUFFIX: str = ".stop"

#: the exit code of a run that stopped on request - .qetl.job.bounded.stop.code
STOP_EXIT_CODE: int = 4

#: the outcomes a --once unit ends in - .qetl.once.outcomes (#2798)
ONCE_OUTCOMES: tuple[str, ...] = (
    "done",
    "failed",
    "stopped",
    "no_work",
)

#: every job kind a --once unit is defined for - .qetl.once.kinds
ONCE_KINDS: tuple[str, ...] = (
    "poll",
    "timer",
    "subscriber",
    "bounded",
    "reaction",
)

#: an outcome file's name before the instance - .qetl.once.file_prefix
ONCE_FILE_PREFIX: str = "once_"

#: an outcome file's name after the instance - .qetl.once.file_suffix
ONCE_FILE_SUFFIX: str = ".json"

#: the exit code of a unit that ran to its end - .qetl.once.codes
ONCE_EXIT_DONE: int = 0

#: the exit code of a unit that failed - .qetl.once.codes
ONCE_EXIT_FAILED: int = 1

#: the exit code of a unit that found nothing to do - .qetl.once.codes
ONCE_EXIT_NO_WORK: int = 6

#: how long a subscriber waits for its one batch by default - .qetl.once.default_timeout
ONCE_DEFAULT_TIMEOUT_SECONDS: int = 60

#: the longest an input wait may be set to - .qetl.once.max_timeout
ONCE_MAX_TIMEOUT_SECONDS: int = 3600

#: dataset -> time column getdata reads it by - .qetl.job.bounded.read_time_column
BOUNDED_DATASET_TIME_COLUMNS: dict[str, str] = {
    "book_liquidity_1m": "time",
    "crypto_book_1s": "time",
    "crypto_markout": "time",
    "crypto_trade_markout": "time",
    "demo_deals": "time",
    "duckdb_deals": "time",
    "eq_markout": "time",
    "event_tape": "time",
    "exec_bar": "time",
    "exec_benchmark": "time",
    "exec_benchmark_fit": "time",
    "executions": "time",
    "flow_segment": "time",
    "flow_segment_stats": "time",
    "fx_markout": "time",
    "fx_markout_wide": "time",
    "imported_trades": "time",
    "market_data": "time",
    "order_events": "time",
    "order_latency": "time",
    "order_lifecycle": "time",
    "order_quality": "time",
    "reference_price": "time",
    "trades_copy": "time",
    "vol_fit": "time",
    "vol_measure": "time",
}

#: dataset -> its instrument column, empty if none - .qetl.job.bounded.read_instrument_column
BOUNDED_DATASET_INSTRUMENT_COLUMNS: dict[str, str] = {
    "book_liquidity_1m": "sym",
    "crypto_book_1s": "sym",
    "crypto_markout": "sym",
    "crypto_trade_markout": "sym",
    "demo_deals": "sym",
    "duckdb_deals": "sym",
    "eq_markout": "sym",
    "event_tape": "sym",
    "exec_bar": "sym",
    "exec_benchmark": "sym",
    "exec_benchmark_fit": "sym",
    "executions": "sym",
    "flow_segment": "sym",
    "flow_segment_stats": "sym",
    "fx_markout": "sym",
    "fx_markout_wide": "sym",
    "imported_trades": "sym",
    "market_data": "sym",
    "order_events": "sym",
    "order_latency": "",
    "order_lifecycle": "sym",
    "order_quality": "book",
    "reference_price": "sym",
    "trades_copy": "sym",
    "vol_fit": "sym",
    "vol_measure": "sym",
}

#: source -> its transport, as its declaration resolved it (#1865)
SOURCE_TRANSPORTS: dict[str, str] = {
    "demo_deals": "ipc",
    "demo_events": "ipc",
    "duckdb_deals": "odbc",
    "eq_fills": "csv",
    "hdb_crypto_book": "ipc",
    "hdb_crypto_markouts": "ipc",
    "hdb_crypto_trade_markouts": "ipc",
    "hdb_dropcopy_message": "ipc",
    "hdb_ended_orders": "ipc",
    "hdb_eq_markouts": "ipc",
    "hdb_exec_benchmark_fills": "ipc",
    "hdb_exec_benchmark_history": "ipc",
    "hdb_exec_benchmark_trades": "ipc",
    "hdb_executions": "ipc",
    "hdb_executions_sources": "ipc",
    "hdb_flow_segment": "ipc",
    "hdb_flow_segment_stats": "ipc",
    "hdb_fx_markouts": "ipc",
    "hdb_market_data": "ipc",
    "hdb_market_data_sources": "ipc",
    "hdb_order_events": "ipc",
    "hdb_order_stamps": "ipc",
    "hdb_orders": "ipc",
    "hdb_reference_price": "ipc",
    "hdb_transfer": "local",
    "hdb_vol_book": "ipc",
    "hdb_vol_history": "ipc",
    "hdb_vol_trades": "ipc",
    "upstream_trades": "ipc",
}

#: source -> the shared credential it takes when it has none of its own (#3488)
SOURCE_SHARED_CREDENTIALS: dict[str, str] = {
    "hdb_executions_sources": "hdb",
    "hdb_market_data": "hdb",
    "hdb_market_data_sources": "hdb",
    "hdb_reference_price": "hdb",
}

#: the worker-config layers, most significant first - .qetl.cfg.sources
CFG_SOURCES: tuple[str, ...] = (
    "env",
    "overrides",
    "yaml",
    "default",
)

#: the layer that outranks a worker-config override - .qetl.cfg.env_layer
CFG_ENV_LAYER: str = "env"

#: the layer a worker-config override sits in - .qetl.cfg.override_layer
CFG_OVERRIDE_LAYER: str = "overrides"

#: a worker-config key's environment variable prefix - .qetl.cfg.env_prefix
CFG_ENV_PREFIX: str = "UQF_"

#: what a source's credential variable starts with - .qetl.source.credential_prefix
SOURCE_CREDENTIAL_PREFIX: str = "UQF_SOURCE_CRED_"

#: the characters a source_version may hold - .qetl.job.bounded.version_chars (#3129)
VERSION_CHARS: str = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_0123456789.:-@+"

#: what a fixture run's release ends with - .qetl.source.fixture_tag
FIXTURE_TAG: str = "~fixture"

#: what precedes a worker's output revision in a release - .qetl.job.bounded.runtime.revision_tag
REVISION_TAG: str = "@r"

#: the least a grant's max_rows may be - .qetl.io.remote.chunk_rows
REMOTE_CHUNK_ROWS: int = 50000

#: what a horizon job's define installs in .qpipe.job.<name> - .qetl.job.stream.horizons.installed
HORIZON_INSTALLED: tuple[str, ...] = (
    "pending",
    "history",
    "publish",
    "now",
    "on_batch",
    "score_ready",
    "on_timer",
    "completed",
    "expired",
)

#: q's type characters (`meta`'s `t`) -> the names a cast takes (#1785)
Q_TYPE_NAMES: dict[str, str] = {
    "b": "boolean",
    "g": "guid",
    "x": "byte",
    "h": "short",
    "i": "int",
    "j": "long",
    "e": "real",
    "f": "float",
    "c": "char",
    "s": "symbol",
    "p": "timestamp",
    "m": "month",
    "d": "date",
    "z": "datetime",
    "n": "timespan",
    "u": "minute",
    "v": "second",
    "t": "time",
}

#: the names a q cast takes -> q's type characters (#1785)
Q_TYPE_CHARS: dict[str, str] = {v: k for k, v in Q_TYPE_NAMES.items()}

#: q's column attributes, as `attr` and `meta`'s `a` report them (#1785)
Q_ATTRIBUTES: tuple[str, ...] = (
    "s",
    "u",
    "p",
    "g",
)

#: the lib/ files the tree loads, which a release carries - .qetl.load.vendored (#3042)
VENDORED_LIB_FILES: tuple[str, ...] = (
    "lib/ml/LICENSE-ml",
    "lib/ml/NOTICE.md",
    "lib/ml/ml/ml.q",
    "lib/ml/ml/clust/utils.q",
    "lib/ml/ml/clust/kdtree.q",
    "lib/ml/ml/clust/kmeans.q",
    "lib/ml/ml/clust/score.q",
    "lib/ml/ml/util/utilities.q",
    "lib/ml/ml/optimize/utils.q",
    "lib/ml/ml/optimize/optimize.q",
)
