"""Offline, lossless migration of one HDB table partition (#1096).

The q stage rebuilds the table from an explicit rename/cast declaration and
checks the rows it wrote. The final exchange is one filesystem operation; the
old table remains beside the HDB as a rollback copy. The migration holds the
root exclusively, so backfills, compression and the stack's end of day (#3076)
wait for it; the operator still stops the stack before applying a schema
migration, because its HDB processes map the table being replaced.

The write lock is taken and given up by q (scripts/hdb/lock.q, #1168), so
its path, owner record and staleness rule are the q writers' own. It names
this process as the holder: q writers wait while it runs and break the lock
once it is gone, however it ended.
"""

from __future__ import annotations

import contextlib
import ctypes
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from datetime import date
from pathlib import Path

from uqs.interpreter import q_interpreter
from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths, UqsUsageError
from uqs.qsaid import said as q_said
from uqs.stack.env import with_interpreter
from uqs.stack.hdb_types import declared_schema

log = get_logger()

STAGE_SCRIPT = Path("hdb") / "stage_migration.q"
LOCK_SCRIPT = Path("hdb") / "lock.q"
SETTLE_SCRIPT = Path("hdb") / "settle.q"
#: An acquire's wait meaning "as long as a q writer waits" (.qetl.io.hdb_lock_wait), read by q.
WRITER_WAIT = "writer"
#: What LOCK_SCRIPT loads, relative to its working directory (the checkout):
#: the lock protocol, what a wait reports, and the HDB lock path, and nothing else.
LOCK_MODULES = (
    "src/etl/core/backfill_state.q",
    "src/etl/core/lock_wait.q",
    "src/etl/core/io_hdb.q",
    "src/etl/core/io_hdb_claims.q",
)
_NAME = re.compile(r"[A-Za-z_][A-Za-z_0-9]*")


def _name(value: str) -> str:
    if not _NAME.fullmatch(value):
        raise UqsError(f"{value!r} is not a q table or column name")
    return value


def _is_inode(path: Path, inode: int | None) -> bool:
    """Whether `path` is the directory whose inode is `inode`."""
    try:
        return inode is not None and path.stat().st_ino == inode
    except OSError:
        return False


def _exchange(left: Path, right: Path) -> None:
    """Exchange two populated directories atomically, or change neither."""
    libc = ctypes.CDLL(None, use_errno=True)
    if sys.platform == "darwin":
        function = getattr(libc, "renameatx_np", None)
        at_fdcwd = -2
    elif sys.platform.startswith("linux"):
        function = getattr(libc, "renameat2", None)
        at_fdcwd = -100
    else:
        function = None
        at_fdcwd = 0
    if function is None:
        raise UqsError("this platform has no atomic directory exchange")
    function.argtypes = (
        ctypes.c_int,
        ctypes.c_char_p,
        ctypes.c_int,
        ctypes.c_char_p,
        ctypes.c_uint,
    )
    function.restype = ctypes.c_int
    # RENAME_SWAP on macOS, RENAME_EXCHANGE on Linux: both are flag 2.
    result = function(at_fdcwd, os.fsencode(left), at_fdcwd, os.fsencode(right), 2)
    if result != 0:
        err = ctypes.get_errno()
        raise UqsError(f"atomic HDB partition exchange failed: {os.strerror(err)}")


#: The prefix scripts/hdb/lock.q gives every line it writes to stderr.
LOCK_SAID = "hdb_lock: "
#: The phrases of take_lock_file's wait reports (lock_wait_text) passed on as
#: they come; a refusal is not among them, and is reported once, by _write_lock's error.
LOCK_WAIT_PHRASES = ("waiting for a lock", "took the lock after waiting", "gave up waiting")


#: What a refusal to acquire is called, by the lock kind q's own message names (#3106): the root's
#: write lock, a live claim of a writer or compression the exclusive take waits out, or the sym
#: mutex a TorQ savedown holds. The text is q's (.qetl.job.bounded.state.lock_kind and
#: .qetl.io.exclusive_take), so each kind is told apart rather than all read as the first.
LOCK_REFUSALS = (
    ("hdb root lock: could not take", "HDB write lock already held"),
    ("hdb claim: could not take", "HDB claimed by a running writer or compression"),
    ("hdb sym mutex: could not take", "HDB sym file in use by a savedown or a writer"),
)


def _run_lock_script(
    paths: UqsPaths,
    q: Path,
    env: dict[str, str],
    action: str,
    code: Path,
    hdb: Path,
    *,
    wait_s: int | str = 0,
    op: str = "",
    holder: int | None = None,
    new_holder: int | None = None,
) -> subprocess.CompletedProcess[str]:
    """Run LOCK_SCRIPT. A wait's reports go on to stderr as they come (#3076): an
    acquire behind another writer says so at once, then every heartbeat, rather
    than sitting silent for the whole wait."""
    argv = [
        str(q),
        str(paths.scripts_dir / LOCK_SCRIPT),
        action,
        str(hdb.absolute()),
        str(holder if holder is not None else os.getpid()),
    ]
    if action == "handover":
        argv.append(str(new_holder))
    if action == "acquire":
        argv += [str(wait_s), op or "uqs"]
    proc = subprocess.Popen(
        argv,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        errors="replace",  # q may print bytes that are not UTF-8
        cwd=code,
        env=env,
        stdin=subprocess.DEVNULL,
        # a terminal's Ctrl-C would kill q between the two locks a hand-over rewrites
        start_new_session=action == "handover",
    )
    assert proc.stdout is not None and proc.stderr is not None
    said: list[str] = []
    for line in proc.stderr:
        said.append(line)
        if line.startswith(LOCK_SAID) and any(p in line for p in LOCK_WAIT_PHRASES):
            print(line.rstrip("\n"), file=sys.stderr, flush=True)
    out = proc.stdout.read()
    return subprocess.CompletedProcess(argv, proc.wait(timeout=120), out, "".join(said))


def _write_lock(
    paths: UqsPaths,
    q: Path,
    env: dict[str, str],
    action: str,
    hdb: Path | None = None,
    *,
    wait_s: int | str = 0,
    op: str = "",
    code: Path | None = None,
    holder: int | None = None,
    new_holder: int | None = None,
) -> str:
    """Acquire, release or hand over the HDB root's write lock through q, for this pid.

    `holder` names another pid on this host as the one the lock is released from or
    handed over from (default: this process); `new_holder` is the pid a handover gives
    the hold to - the process that really writes under it (#3106).

    The root is passed as the writers are given it (KDBHDB), made absolute but
    not resolved: .qetl.io.hdb_lock computes the path, so both sides agree.
    `hdb` is a root named by --hdb; None, this runtime's. An acquire waits up to
    `wait_s` seconds for a live holder - WRITER_WAIT: as long as a backfill's
    write waits - and records `op` as what holds the lock. `code` is the checkout
    lock.q loads src/ from; None, the runtime's repository root.
    """
    result = _run_lock_script(
        paths, q, env, action, code or paths.repo_root, hdb or paths.hdb_dir,
        wait_s=wait_s, op=op, holder=holder, new_holder=new_holder,
    )  # fmt: skip
    tag = {"acquire": "LOCKED|", "handover": "HANDED|"}.get(action, "RELEASED|")
    lines = [line for line in result.stdout.split("\n") if line.startswith(tag)]
    if result.returncode != 0 or len(lines) != 1:
        said = q_said(result.stderr or result.stdout)
        if action == "acquire":
            for kind, refusal in LOCK_REFUSALS:
                if kind in said:
                    raise UqsError(f"{refusal}; stop writers first: {said}")
        raise UqsError(f"HDB write lock {action} failed: {said}")
    return lines[0].split("|", 1)[1]


def settle_staging(paths: UqsPaths, q: Path, env: dict[str, str], hdb: Path) -> None:
    """Put back what a killed write left in `hdb`'s staging area, under the hold this process has
    on the root (scripts/hdb/settle.q says why)."""
    done = subprocess.run(  # noqa: S603 - argv, never a shell
        [str(q), str(paths.scripts_dir / SETTLE_SCRIPT), str(hdb.absolute()), str(os.getpid())],
        cwd=paths.repo_root, env=env, stdin=subprocess.DEVNULL,
        capture_output=True, text=True, errors="replace", check=False,
    )  # fmt: skip
    said = [ln for ln in done.stdout.split("\n") if ln.startswith("SETTLED|")]
    if done.returncode != 0 or not said:
        raise UqsError(
            f"what a killed write left in {hdb}.staging could not be put back, so nothing was "
            f"changed: {q_said(done.stderr or done.stdout)}"
        )
    for line in filter(None, done.stderr.split("\n")):
        log.warning("{}", line)
    if (n := said[-1].split("|", 1)[1]) != "0":
        log.warning("put back {} table(s) a killed write left in {}.staging", n, hdb)


def _run_stage(
    paths: UqsPaths,
    q: Path,
    env: dict[str, str],
    root: Path,
    partition: date,
    table: str,
    stage: Path,
    mode: str,
    renames: dict[str, str] | None = None,
    casts: set[str] | None = None,
) -> str:
    """Run STAGE_SCRIPT; return the staged row count, for `check` the row count
    it would stage, or for `reset-check` the `stored|declared` column specs it
    printed. Raises with q's last words."""
    renames, casts = renames or {}, casts or set()
    schema = declared_schema(paths)
    # q's system "l <path>" cannot load a path with spaces. Load a copy from
    # the OS temp directory whose generated name has no spaces.
    with tempfile.TemporaryDirectory(prefix="uqf_migration_schema_") as schema_tmp:
        schema_file = Path(schema_tmp) / "database.q"
        schema_file.write_text(schema)
        try:
            result = subprocess.run(
                [
                    str(q),
                    str(paths.scripts_dir / STAGE_SCRIPT),
                    str(root),
                    str(schema_file),
                    partition.strftime("%Y.%m.%d"),
                    table,
                    str(stage),
                    ",".join(renames) or "-",
                    ",".join(renames.values()) or "-",
                    ",".join(sorted(casts)) or "-",
                    mode,
                ],
                capture_output=True,
                text=True,
                errors="replace",  # q may print bytes that are not UTF-8
                check=False,
                cwd=paths.repo_root,
                env=env,
                stdin=subprocess.DEVNULL,
                timeout=600,
            )
        except subprocess.TimeoutExpired:
            # A refusal naming the check, not a traceback (#3398).
            raise UqsError(f"{STAGE_SCRIPT} did not finish within 600s") from None
    tag = {"reset-check": "PLAN|", "check": "CHECKED|"}.get(mode, "STAGED|")
    lines = [line for line in result.stdout.split("\n") if line.startswith(tag)]
    if result.returncode != 0 or len(lines) != 1:
        raise UqsError(f"HDB migration stage failed: {q_said(result.stderr or result.stdout)}")
    if mode in ("reset-check", "check"):
        return lines[0].split("|", 1)[1]
    _, count, source = lines[0].split("|", 2)
    live = root / partition.strftime("%Y.%m.%d") / table
    if Path(source).resolve() != live.resolve() or not count.isdecimal():
        raise UqsError("HDB migration stage reported an unexpected source path or row count")
    return count


def migrate(
    paths: UqsPaths,
    table: str,
    partition: date,
    renames: dict[str, str],
    casts: set[str],
    *,
    apply: bool = False,
    reset_empty: bool = False,
    hdb: Path | None = None,
) -> str:
    """Migrate one date/table to this release's schema; dry-run by default.

    `hdb` is the HDB root, `--hdb DIR`; None is this runtime's (#2237).

    `renames` maps old to new column names. Any type change must also be
    listed in `casts`, and q accepts it only when casting back reproduces
    every original value. `apply` stages, validates and atomically exchanges
    the table; the previous table is retained at the reported backup path.

    `reset_empty` (#2251) instead rebuilds a table whose every stored column
    is empty - obsolete ones included - from its current declaration, through
    this same lock, staging, validation, exchange and backup. q checks the
    emptiness (and checks it again under the lock, just before staging); the
    dry run reports the schema change from that same check and writes nothing.
    It takes no renames or casts.

    A dry run of renames and casts is likewise q's own check - the stored
    columns against the declaration, each cast round-tripped - with nothing
    staged, so a migration `apply` would refuse is refused here with the same
    message (#2463). Either dry run needs q.
    """
    _name(table)
    for old, new in renames.items():
        _name(old)
        _name(new)
    for column in casts:
        _name(column)
    if len(set(renames.values())) != len(renames):
        raise UqsError("two source columns cannot rename to the same target")
    if reset_empty and (renames or casts):
        raise UqsUsageError(
            "--reset-empty rebuilds an empty table from its declaration; "
            "it cannot be combined with --rename or --cast"
        )
    if not reset_empty and not renames and not casts:
        raise UqsUsageError("name an operation: --rename, --cast or --reset-empty")

    given = hdb if hdb is not None else paths.hdb_dir
    if given.is_symlink():
        raise UqsError("symlinked HDB roots need a migration that shares the writer's lock path")
    root = given.resolve()
    if not root.is_dir():
        raise UqsError(f"no HDB at {root}")
    if (root / "par.txt").exists():
        raise UqsError("segmented HDBs need a segment-aware migration; no files changed")
    live = root / partition.strftime("%Y.%m.%d") / table
    if not (live.is_dir() and (live / ".d").is_file()):
        raise UqsError(f"no splayed table at {live}")
    if reset_empty:
        description = f"{partition:%Y.%m.%d}/{table}: reset empty table to its declaration"
    else:
        description = (
            f"{partition:%Y.%m.%d}/{table}: rename {renames or '{}'}, cast {sorted(casts)}"
        )
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        raise UqsError("HDB migration needs q; set QCMD")
    if not apply:
        if reset_empty:
            plan = _run_stage(paths, q, env, root, partition, table, Path("-"), "reset-check")
            old, new = plan.split("|", 1)
            return (
                f"would migrate {description}; every stored column is empty\n"
                f"  stored:   {old.replace(',', ', ')}\n"
                f"  declared: {new.replace(',', ', ')}\n"
                "pass --apply after stopping the stack"
            )
        rows = _run_stage(paths, q, env, root, partition, table, Path("-"), "check", renames, casts)
        return f"would migrate {description}; {rows} row(s); pass --apply after stopping the stack"

    _write_lock(paths, q, env, "acquire", given, op="uqs data migrate")

    stage_root: Path | None = None
    swapped = False
    staged: int | None = None  # the staged table's inode, once it is staged
    try:
        settle_staging(paths, q, env, given)
        stage_root = Path(tempfile.mkdtemp(prefix=root.name + ".migration-", dir=root.parent))
        stage = stage_root / "new" / partition.strftime("%Y.%m.%d") / table
        stage.mkdir(parents=True)
        (stage_root / "database.q").write_text(declared_schema(paths))
        (stage_root / "migration.json").write_text(
            json.dumps(
                {
                    "hdb": str(root),
                    "partition": partition.isoformat(),
                    "table": table,
                    "renames": renames,
                    "casts": sorted(casts),
                    "reset_empty": reset_empty,
                },
                indent=2,
            )
        )
        mode = "reset" if reset_empty else "migrate"
        count = _run_stage(paths, q, env, root, partition, table, stage, mode, renames, casts)
        staged = stage.stat().st_ino
        _exchange(live, stage)
        swapped = True
        return f"migrated {description}; {count} row(s); previous table retained at {stage}"
    finally:
        # Swapped is judged by what is live, not only the flag: an interrupt
        # between the exchange and the flag left stage_root holding the
        # previous table - the backup this command keeps - and deleted it (#3398).
        if stage_root is not None and not swapped and not _is_inode(live, staged):
            shutil.rmtree(stage_root)
        # A release that fails must not hide the migration's own outcome, and
        # cannot strand the root: the lock names this pid, so the next q
        # writer breaks it once uqs has exited.
        with contextlib.suppress(UqsError):
            _write_lock(paths, q, env, "release", given)
