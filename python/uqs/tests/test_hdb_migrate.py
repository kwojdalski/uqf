"""A real splayed HDB migration: renamed and widened data survives the swap."""

from __future__ import annotations

import json
import os
import shutil
import signal
import subprocess
import sys
import threading
from datetime import date
from pathlib import Path

import pytest

from uqs.interpreter import PEACHQ, q_impl
from uqs.liveness import process_mark
from uqs.paths import UqsError, UqsPaths, UqsUsageError
from uqs.stack import hdb_layout, hdb_migrate, hdb_types

ROOT = Path(__file__).resolve().parents[3]


def test_the_lock_modules_are_the_ones_the_lock_script_loads():
    """LOCK_MODULES names what hdb/lock.q's own `\\l` lines load (#1795)."""
    from test_runs import q_loads

    proof = q_loads(ROOT / "scripts" / hdb_migrate.LOCK_SCRIPT)
    assert proof, "hdb/lock.q loads nothing this test can read"
    assert hdb_migrate.LOCK_MODULES == proof


DAY = date(2026, 1, 1)
SCHEMA = "trade:([] time:`timestamp$(); sym:`g#`symbol$(); price:`float$())\n"
BUILD = """\
root:hsym `$first .z.x;
old:([] time:2026.01.01D10:00 2026.01.01D11:00; sym:`EURUSD`USDJPY; px:12 13j);
(` sv .Q.par[root;2026.01.01;`trade],`) set .Q.en[root;old];
exit 0
"""
READ = """\
root:hsym `$first .z.x;
sym:get ` sv root,`sym;
t:select from get hsym `$(string .Q.par[root;2026.01.01;`trade]),"/";
-1 "rows=",string count t;
-1 "columns=",.Q.s1 cols t;
-1 "price_type=",string type exec price from t;
-1 "prices=",.Q.s1 exec price from t;
-1 "symbols=",.Q.s1 exec sym from t;
exit 0
"""


def _run(q_binary, script: Path, *args: Path | str) -> subprocess.CompletedProcess[str]:
    q, env = q_binary
    return subprocess.run(
        [q, str(script), *(str(arg) for arg in args)],
        capture_output=True,
        text=True,
        env=env,
        cwd=ROOT,
        check=False,
    )


def _snapshot(table_dir: Path) -> dict[str, bytes]:
    return {path.name: path.read_bytes() for path in table_dir.iterdir() if path.is_file()}


@pytest.fixture
def hdb(tmp_path: Path, q_binary) -> UqsPaths:
    torqapp = tmp_path / "starter"
    torqapp.mkdir()
    (torqapp / "database.q").write_text(SCHEMA)
    paths = UqsPaths(
        repo_root=ROOT,
        torqhome=tmp_path / "torq",
        torqapphome=torqapp,
        torqdata=tmp_path / "runtime with space",
        scripts_dir=ROOT / "scripts",
        orchestrator_dir=tmp_path / "orchestrator",
        runtime="torq",
    )
    build = tmp_path / "build.q"
    build.write_text(BUILD)
    result = _run(q_binary, build, paths.hdb_dir)
    assert result.returncode == 0, result.stdout + result.stderr
    return paths


def test_rename_and_lossless_type_change_keep_rows_and_a_rollback_copy(hdb, q_binary):
    live = hdb.hdb_dir / "2026.01.01" / "trade"
    before = _snapshot(live)
    dry = hdb_migrate.migrate(hdb, "trade", DAY, {"px": "price"}, {"price"})
    assert dry.startswith("would migrate")
    assert _snapshot(live) == before

    report = hdb_migrate.migrate(hdb, "trade", DAY, {"px": "price"}, {"price"}, apply=True)
    backup = Path(report.split("previous table retained at ", 1)[1])
    assert backup.is_dir()
    assert _snapshot(backup) == before

    read = live.parents[2] / "read.q"
    read.write_text(READ)
    result = _run(q_binary, read, hdb.hdb_dir)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "rows=2" in result.stdout
    assert "columns=`time`sym`price" in result.stdout
    assert "price_type=9" in result.stdout
    assert "prices=12 13f" in result.stdout
    assert "EURUSD`USDJPY" in result.stdout
    found = hdb_layout.inspect(hdb, hdb.hdb_dir).dirs
    assert hdb_types.type_changes(hdb, hdb.torqapphome / "database.q", found) == []


@pytest.mark.parametrize(
    ("renames", "casts", "said"),
    [
        ({"nosuch": "foo"}, set(), "rename target is not declared: foo"),
        ({"px": "price", "time": "sym"}, {"price"}, "two target columns read the same source"),
        ({"px": "sym"}, set(), "source is missing price"),
        ({"px": "price"}, {"price", "nosuchcol"}, "cast target is not declared: nosuchcol"),
        ({"px": "price"}, set(), "needs --cast price"),
    ],
)
def test_the_dry_run_refuses_what_apply_would_refuse(hdb, renames, casts, said):
    """The plan is the migration's own check without the write: a rename or
    cast the stage would refuse is refused by the dry run, with the stage's
    message, and changes nothing (#2463)."""
    live = hdb.hdb_dir / "2026.01.01" / "trade"
    before = _snapshot(live)
    with pytest.raises(UqsError, match=said):
        hdb_migrate.migrate(hdb, "trade", DAY, renames, casts)
    assert _snapshot(live) == before
    assert sorted(p.name for p in hdb.hdb_dir.iterdir()) == ["2026.01.01", "sym"]


def test_the_documented_eight_argument_form_stages_as_a_migrate(hdb, q_binary, tmp_path):
    """OPSSCR-4: the mode is an optional ninth argument, so the eight the
    header documents stage a migrate rather than refusing an unknown mode."""
    schema = tmp_path / "database.q"
    schema.write_text(SCHEMA)
    stage = tmp_path / "stage"
    script = ROOT / "scripts" / hdb_migrate.STAGE_SCRIPT
    args = (hdb.hdb_dir, schema, "2026.01.01", "trade", stage, "px", "price", "price")
    result = _run(q_binary, script, *args)
    assert "unknown mode" not in result.stderr
    assert any(line.startswith("STAGED|2|") for line in result.stdout.splitlines()), (
        result.stdout + result.stderr
    )


COMPRESS = """\
d:.Q.par[hsym `$first .z.x;2026.01.01;`trade];
{[d;c] f:` sv d,c; v:get f; t:` sv d,`$string[c],".z"; (t;17;2;6) set v; hdel f;
    system "mv '",(1_string t),"' '",(1_string f),"'"}[d] each `sym`px;
exit 0
"""
#: What each staged column's -21! says, as name:algorithm (0 for a file written plain).
ALGOS = """\
d:hsym `$first .z.x;
{[d;c] z:-21!` sv d,c; -1 string[c],":",string $[count z; z`algorithm; 0]}[d] each get ` sv d,`.d;
exit 0
"""


def test_a_compressed_column_is_staged_compressed_as_it_was(hdb, q_binary, tmp_path):
    """#3405 OPSSCR3-9: the staged rewrite was a plain set, which decompressed every
    column of a compressed partition."""
    for name, text in (("compress.q", COMPRESS), ("algos.q", ALGOS)):
        (tmp_path / name).write_text(text)
    made = _run(q_binary, tmp_path / "compress.q", hdb.hdb_dir)
    assert made.returncode == 0, made.stdout + made.stderr
    schema = tmp_path / "database.q"
    schema.write_text(SCHEMA)
    stage = tmp_path / "stage"
    script = ROOT / "scripts" / hdb_migrate.STAGE_SCRIPT
    args = (hdb.hdb_dir, schema, "2026.01.01", "trade", stage, "px", "price", "price")
    result = _run(q_binary, script, *args)
    assert any(line.startswith("STAGED|2|") for line in result.stdout.splitlines()), (
        result.stdout + result.stderr
    )
    said = _run(q_binary, tmp_path / "algos.q", stage).stdout.split()
    assert said == ["time:0", "sym:2", "price:2"], said


def test_an_hdb_named_by_hdb_is_the_one_migrated_and_locked(hdb, tmp_path):
    """#2237: `data migrate --hdb DIR` - the root it migrates, and the one whose
    write lock it takes, is DIR, not this runtime's."""
    other = tmp_path / "elsewhere" / "hdb"
    other.parent.mkdir()
    shutil.move(hdb.hdb_dir, other)
    with pytest.raises(UqsError, match="no HDB at"):
        hdb_migrate.migrate(hdb, "trade", DAY, {"px": "price"}, {"price"})
    dry = hdb_migrate.migrate(hdb, "trade", DAY, {"px": "price"}, {"price"}, hdb=other)
    assert dry.startswith("would migrate")
    report = hdb_migrate.migrate(
        hdb, "trade", DAY, {"px": "price"}, {"price"}, apply=True, hdb=other
    )
    backup = Path(report.split("previous table retained at ", 1)[1])
    assert backup.is_relative_to(other.parent)
    assert not hdb.hdb_dir.exists()


def test_an_unmapped_source_column_is_refused_without_replacing_it(hdb):
    live = hdb.hdb_dir / "2026.01.01" / "trade"
    before = (live / ".d").read_bytes()
    with pytest.raises(UqsError, match="source is missing price"):
        hdb_migrate.migrate(hdb, "trade", DAY, {}, {"price"}, apply=True)
    assert (live / ".d").read_bytes() == before


def test_a_changed_type_needs_an_explicit_cast(hdb):
    with pytest.raises(UqsError, match="needs --cast price"):
        hdb_migrate.migrate(hdb, "trade", DAY, {"px": "price"}, set(), apply=True)


def test_a_general_list_declaration_does_not_pass_a_typed_column_uncast(hdb, q_binary):
    """H8: `price:()` is a general list; a long column renamed into it kept its type unchecked."""
    (hdb.torqapphome / "database.q").write_text(
        "trade:([] time:`timestamp$(); sym:`g#`symbol$(); price:())\n"
    )
    live = hdb.hdb_dir / "2026.01.01" / "trade"
    before = _snapshot(live)
    with pytest.raises(UqsError, match="price is declared as a general list"):
        hdb_migrate.migrate(hdb, "trade", DAY, {"px": "price"}, set(), apply=True)
    assert _snapshot(live) == before


def test_a_general_list_declaration_does_not_block_a_column_it_is_not_migrating(hdb, q_binary):
    """H8 guards the column being renamed or cast: `sym:()` over a symbol column left alone (an id
    column a fill has yet to convert) is carried as it is, so another column's change goes on."""
    (hdb.torqapphome / "database.q").write_text(
        "trade:([] time:`timestamp$(); sym:(); price:`float$())\n"
    )
    hdb_migrate.migrate(
        hdb, "trade", DAY, {"px": "price"}, {"price"}, apply=True
    )  # sym was refused


def test_a_lossy_cast_is_refused_before_the_exchange(hdb, q_binary):
    live = hdb.hdb_dir / "2026.01.01" / "trade"
    rewrite = live.parents[2] / "rewrite.q"
    rewrite.write_text(
        "root:hsym `$first .z.x; "
        "t:([] time:2026.01.01D10:00 2026.01.01D11:00; "
        "sym:`EURUSD`USDJPY; px:12.5 13.5); "
        "(` sv .Q.par[root;2026.01.01;`trade],`) set .Q.en[root;t]; exit 0\n"
    )
    assert _run(q_binary, rewrite, hdb.hdb_dir).returncode == 0
    (hdb.torqapphome / "database.q").write_text(
        "trade:([] time:`timestamp$(); sym:`g#`symbol$(); price:`long$())\n"
    )
    before = _snapshot(live)
    with pytest.raises(UqsError, match="cast of price loses values"):
        hdb_migrate.migrate(hdb, "trade", DAY, {"px": "price"}, {"price"}, apply=True)
    assert _snapshot(live) == before


def test_exchange_failure_leaves_the_original_table(hdb, monkeypatch):
    live = hdb.hdb_dir / "2026.01.01" / "trade"
    before = _snapshot(live)

    def refuse(*_args):
        raise UqsError("exchange unavailable")

    monkeypatch.setattr(hdb_migrate, "_exchange", refuse)
    with pytest.raises(UqsError, match="exchange unavailable"):
        hdb_migrate.migrate(hdb, "trade", DAY, {"px": "price"}, {"price"}, apply=True)
    assert _snapshot(live) == before


def test_an_interrupt_after_the_exchange_keeps_the_previous_table(hdb, monkeypatch):
    """`swapped` was set only once _exchange returned: a Ctrl-C between the two
    deleted the stage, which by then held the previous table - the backup the
    command keeps - leaving the migrated table live with none (#3398)."""
    live = hdb.hdb_dir / "2026.01.01" / "trade"
    before = _snapshot(live)
    real = hdb_migrate._exchange

    def exchange_then_interrupt(left, right):
        real(left, right)
        raise KeyboardInterrupt

    monkeypatch.setattr(hdb_migrate, "_exchange", exchange_then_interrupt)
    with pytest.raises(KeyboardInterrupt):
        hdb_migrate.migrate(hdb, "trade", DAY, {"px": "price"}, {"price"}, apply=True)
    kept = list(hdb.hdb_dir.parent.glob(f"{hdb.hdb_dir.name}.migration-*/new/2026.01.01/trade"))
    assert len(kept) == 1
    assert _snapshot(kept[0]) == before


def test_the_shared_hdb_write_lock_is_respected(hdb):
    lock = hdb.hdb_dir.with_name(hdb.hdb_dir.name + ".write.lock")
    lock.mkdir()
    with pytest.raises(UqsError, match="write lock already held"):
        hdb_migrate.migrate(hdb, "trade", DAY, {"px": "price"}, {"price"}, apply=True)


# A backfill writer on the same root (#1168): .qetl.io.locked, the lock each
# of .qetl.io.hdb's write, flush, finish and recover takes, given the root
# as the stack would give it and waiting half a second for a live holder.
# The two modules alone, so it loads on PeachQ from a flattened copy too.
WRITER = """\
\\l src/etl/core/backfill_state.q
\\l src/etl/core/io_hdb.q
\\l src/etl/core/io_hdb_claims.q
.qetl.io.hdb_lock_wait:0D00:00:00.5;
root:hsym `$first .z.x;
-1 "LOCK|",.qetl.io.hdb_lock root;
-1 @[{.qetl.io.locked[x;{[r] "WROTE"};enlist x]};root;{"REFUSED|",x}];
exit 0
"""

# The spellings a writer's root arrives in, relative to the HDB's parent.
SPELLINGS = {
    "absolute": lambda hdb_dir: str(hdb_dir),
    "trailing slash": lambda hdb_dir: str(hdb_dir) + "/",
    "relative": lambda _hdb_dir: "hdb",
    "relative, trailing slash": lambda _hdb_dir: "hdb/",
}


def _write_as_a_q_writer(q_binary, tmp_path: Path, paths: UqsPaths, spelling: str) -> str:
    q, env = q_binary
    script = tmp_path / "writer.q"
    script.write_text(WRITER)
    hdb_dir = paths.hdb_dir
    # Run where the lock's own q loads from, the checkout; a relative root is
    # joined to the HDB's parent from there.
    code = paths.repo_root
    root = SPELLINGS[spelling](hdb_dir)
    if not root.startswith("/"):
        # Both resolved: q's cwd is the physical directory, and a temp
        # directory's name may pass through a link (/var on macOS).
        root = os.path.relpath(hdb_dir.parent.resolve(), code.resolve()) + "/" + root
    result = subprocess.run(
        [q, str(script), root],
        capture_output=True,
        text=True,
        env=env,
        cwd=code,
        check=False,
        stdin=subprocess.DEVNULL,
        timeout=120,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    return result.stdout


@pytest.mark.parametrize("spelling", list(SPELLINGS))
def test_a_live_migration_holds_the_lock_a_q_writer_takes_for_any_spelling(
    hdb, q_binary, tmp_path, monkeypatch, spelling
):
    seen: dict[str, str] = {}
    exchange = hdb_migrate._exchange

    def write_mid_migration(left: Path, right: Path) -> None:
        seen["writer"] = _write_as_a_q_writer(q_binary, tmp_path, hdb, spelling)
        exchange(left, right)

    monkeypatch.setattr(hdb_migrate, "_exchange", write_mid_migration)
    hdb_migrate.migrate(hdb, "trade", DAY, {"px": "price"}, {"price"}, apply=True)

    lock = hdb.hdb_dir.with_name(hdb.hdb_dir.name + ".write.lock")
    writer_lock = seen["writer"].split("LOCK|", 1)[1].splitlines()[0]
    assert Path(writer_lock).resolve() == lock.resolve()
    assert "REFUSED|" in seen["writer"] and "could not take the lock" in seen["writer"]
    assert not lock.exists()


KILLED_MIGRATION = """\
import os, signal, sys
from datetime import date
from pathlib import Path
from uqs.paths import UqsPaths
from uqs.stack import hdb_migrate

root = Path(sys.argv[1])
paths = UqsPaths(
    repo_root=Path(sys.argv[2]),
    torqhome=root / "torq",
    torqapphome=root / "starter",
    torqdata=root / "runtime with space",
    scripts_dir=Path(sys.argv[2]) / "scripts",
    orchestrator_dir=root / "orchestrator",
    runtime="torq",
)
hdb_migrate._exchange = lambda *_: os.kill(os.getpid(), signal.SIGKILL)
hdb_migrate.migrate(paths, "trade", date(2026, 1, 1), {"px": "price"}, {"price"}, apply=True)
"""


def test_a_killed_migrations_lock_is_broken_by_the_next_q_writer(hdb, q_binary, tmp_path):
    script = tmp_path / "killed.py"
    script.write_text(KILLED_MIGRATION)
    _, env = q_binary
    killed = subprocess.run(
        [sys.executable, str(script), str(tmp_path), str(ROOT)],
        capture_output=True,
        text=True,
        env=env,
        cwd=ROOT,
        check=False,
        timeout=300,
    )
    assert killed.returncode == -signal.SIGKILL, killed.stdout + killed.stderr
    lock = hdb.hdb_dir.with_name(hdb.hdb_dir.name + ".write.lock")
    assert lock.is_dir(), "the killed migration left its lock behind"

    out = _write_as_a_q_writer(q_binary, tmp_path, hdb, "absolute")
    assert "WROTE" in out, out
    assert not lock.exists()


# --reset-empty (#2251): an empty table with an obsolete schema, rebuilt from
# the declaration through the same lock, staging, validation and exchange.
EMPTY_BUILD = """\
root:hsym `$first .z.x;
mk:{[root;d;t] (` sv .Q.par[root;d;`trade],`) set .Q.en[root;t]};
/ an obsolete schema: px and an extra column no longer declared, empty
mk[root;2026.01.01;([] time:`timestamp$(); sym:`symbol$(); px:`long$(); legacy:`long$())];
/ a populated neighbour and the shared sym file
mk[root;2026.01.02;([] time:enlist 2026.01.02D10:00; sym:enlist `EURUSD;
  px:enlist 1j; legacy:enlist 7j)];
exit 0
"""


@pytest.fixture
def empty_hdb(hdb, q_binary, tmp_path) -> UqsPaths:
    import shutil

    shutil.rmtree(hdb.hdb_dir / "2026.01.01")
    build = tmp_path / "empty_build.q"
    build.write_text(EMPTY_BUILD)
    result = _run(q_binary, build, hdb.hdb_dir)
    assert result.returncode == 0, result.stdout + result.stderr
    return hdb


def _tree(root: Path) -> dict[str, bytes]:
    return {
        str(p.relative_to(root)): p.read_bytes() for p in sorted(root.rglob("*")) if p.is_file()
    }


def _reset(paths: UqsPaths, **kw) -> str:
    return hdb_migrate.migrate(paths, "trade", DAY, {}, set(), reset_empty=True, **kw)


def _lock(paths: UqsPaths) -> Path:
    return paths.hdb_dir.with_name(paths.hdb_dir.name + ".write.lock")


def test_reset_empty_dry_run_reports_the_change_and_writes_nothing(empty_hdb):
    before = _tree(empty_hdb.hdb_dir)
    report = _reset(empty_hdb)
    assert report.startswith("would migrate 2026.01.01/trade: reset empty table")
    assert "legacy:7" in report and "price:9" in report
    assert _tree(empty_hdb.hdb_dir) == before
    assert not _lock(empty_hdb).exists()


def test_reset_empty_rebuilds_from_the_declaration_and_keeps_the_rest(empty_hdb, q_binary):
    root = empty_hdb.hdb_dir
    live = root / "2026.01.01" / "trade"
    original = _snapshot(live)
    neighbour = _tree(root / "2026.01.02")
    sym = (root / "sym").read_bytes()

    report = _reset(empty_hdb, apply=True)
    backup = Path(report.split("previous table retained at ", 1)[1])
    assert _snapshot(backup) == original
    assert (root / "sym").read_bytes() == sym
    assert _tree(root / "2026.01.02") == neighbour
    assert not _lock(empty_hdb).exists()

    read = root.parent / "read.q"
    read.write_text(
        "root:hsym `$first .z.x; "
        't:select from get hsym `$(string .Q.par[root;2026.01.01;`trade]),"/"; '
        '-1 "cols=",.Q.s1 cols t; -1 "types=",.Q.s1 type each exec time,sym,price from t; '
        '-1 "rows=",string count t; -1 "attr=",string attr exec sym from t; exit 0'
    )
    out = _run(q_binary, read, root).stdout
    assert "cols=`time`sym`price" in out and "rows=0" in out
    assert "types=`time`sym`price!12 20 9h" in out
    if q_impl() != PEACHQ:  # PeachQ keeps no attribute on a splayed column; KDB-X judges it
        assert "attr=g" in out
    found = hdb_layout.inspect(empty_hdb, root).dirs
    assert hdb_types.type_changes(empty_hdb, empty_hdb.torqapphome / "database.q", found) == []


def _write_q(root: Path, q_binary, code: str) -> None:
    script = root.parent / "mutate.q"
    script.write_text("root:hsym `$first .z.x; " + code + " exit 0\n")
    result = _run(q_binary, script, root)
    assert result.returncode == 0, result.stdout + result.stderr


def test_reset_empty_refuses_a_populated_column(empty_hdb, q_binary):
    # Only the OBSOLETE column holds a row: still a refusal.
    root = empty_hdb.hdb_dir
    _write_q(
        root,
        q_binary,
        "d:.Q.par[root;2026.01.01;`trade]; (` sv d,`legacy) set enlist 7j;",
    )
    before = _tree(root)
    for apply in (False, True):
        with pytest.raises(UqsError, match="populated column.*legacy"):
            _reset(empty_hdb, apply=apply)
    assert _tree(root) == before
    assert not _lock(empty_hdb).exists()


def test_reset_empty_refuses_an_unreadable_column(empty_hdb):
    root = empty_hdb.hdb_dir
    (root / "2026.01.01" / "trade" / "px").write_bytes(b"not a q file")
    before = _tree(root)
    with pytest.raises(UqsError, match="unreadable column.*px"):
        _reset(empty_hdb, apply=True)
    assert _tree(root) == before
    assert not _lock(empty_hdb).exists()


def test_reset_empty_refuses_a_file_the_table_does_not_list(empty_hdb):
    stray = empty_hdb.hdb_dir / "2026.01.01" / "trade" / "orphan"
    stray.write_bytes(b"x")
    with pytest.raises(UqsError, match="files .d does not list: orphan"):
        _reset(empty_hdb)


def test_reset_empty_cannot_be_combined_with_rename_or_cast(empty_hdb):
    before = _tree(empty_hdb.hdb_dir)
    with pytest.raises(UqsError, match="cannot be combined with --rename or --cast"):
        hdb_migrate.migrate(
            empty_hdb, "trade", DAY, {"px": "price"}, set(), reset_empty=True, apply=True
        )
    with pytest.raises(UqsError, match="cannot be combined with --rename or --cast"):
        hdb_migrate.migrate(empty_hdb, "trade", DAY, {}, {"price"}, reset_empty=True)
    assert _tree(empty_hdb.hdb_dir) == before


def test_reset_empty_respects_the_writer_lock(empty_hdb):
    _lock(empty_hdb).mkdir()
    before = _tree(empty_hdb.hdb_dir)
    with pytest.raises(UqsError, match="write lock already held"):
        _reset(empty_hdb, apply=True)
    assert _tree(empty_hdb.hdb_dir) == before


def test_reset_empty_rechecks_emptiness_under_the_lock(empty_hdb, q_binary, monkeypatch):
    """A row published after the plan but before staging refuses the apply."""
    root = empty_hdb.hdb_dir
    acquire = hdb_migrate._write_lock

    def populate_then_lock(paths, q, env, action, *rest, **kw):
        if action == "acquire":
            _write_q(
                root,
                q_binary,
                "d:.Q.par[root;2026.01.01;`trade]; (` sv d,`px) set enlist 5j;",
            )
        return acquire(paths, q, env, action, *rest, **kw)

    monkeypatch.setattr(hdb_migrate, "_write_lock", populate_then_lock)
    with pytest.raises(UqsError, match="populated column.*px"):
        _reset(empty_hdb, apply=True)
    assert not _lock(empty_hdb).exists()


def test_reset_empty_failure_leaves_the_original_and_releases_the_lock(empty_hdb, monkeypatch):
    root = empty_hdb.hdb_dir
    before = _tree(root)

    def refuse(*_args):
        raise UqsError("exchange unavailable")

    monkeypatch.setattr(hdb_migrate, "_exchange", refuse)
    with pytest.raises(UqsError, match="exchange unavailable"):
        _reset(empty_hdb, apply=True)
    assert _tree(root) == before
    assert not _lock(empty_hdb).exists()
    assert not list(root.parent.glob("*.migration-*"))


def test_the_cli_passes_reset_empty_through_and_keeps_the_dry_run_default(monkeypatch):
    from typer.testing import CliRunner

    from uqs.cli.entry import app

    seen = []

    def migrate(_paths, table, day, renames, casts, **kw):
        seen.append((table, day, renames, casts, kw))
        return "plan"

    monkeypatch.setattr(hdb_migrate, "migrate", migrate)
    runner = CliRunner()
    assert (
        runner.invoke(
            app, ["data", "migrate", "--table", "trade", "--date", "2026-01-01", "--reset-empty"]
        ).exit_code
        == 0
    )
    assert seen == [("trade", DAY, {}, set(), {"apply": False, "reset_empty": True, "hdb": None})]
    seen.clear()
    result = runner.invoke(
        app,
        [
            "data",
            "migrate",
            "--table",
            "trade",
            "--date",
            "2026-01-01",
            "--reset-empty",
            "--apply",
            "--yes",
        ],
    )
    assert result.exit_code == 0, result.output
    assert seen == [("trade", DAY, {}, set(), {"apply": True, "reset_empty": True, "hdb": None})]


# ----------------------------------------- the command: --json, --yes (#2229, #2247)


@pytest.fixture
def migrating(monkeypatch):
    """Each hdb_migrate.migrate call's `apply`."""
    calls: list[bool] = []

    def migrate(paths, table, day, renames, casts, *, apply=False, hdb=None, reset_empty=False):
        calls.append(apply)
        return f"plan for {table}"

    monkeypatch.setattr(hdb_migrate, "migrate", migrate)
    return calls


def _migrate(*argv: str, **kw):
    from typer.testing import CliRunner

    from uqs.cli import app

    line = [
        "data",
        "migrate",
        "--table",
        "quote",
        "--date",
        "2026.09.13",
        "--rename",
        "bid:bid2",
        *argv,
    ]
    return CliRunner().invoke(app, line, **kw)


def test_the_json_document_is_the_plan(migrating):
    import json

    result = _migrate("--json")
    assert result.exit_code == 0, result.output
    assert json.loads(result.stdout) == {
        "ok": True, "table": "quote", "partition": "2026.09.13", "applied": False,
        "dry_run": True,
        "report": "plan for quote",
    }  # fmt: skip
    assert migrating == [False]


def test_json_without_yes_apply_is_refused(migrating, terminal, monkeypatch):
    """#2229: --json never asks, even at a terminal that would say y."""
    import json

    argv = ["data", "migrate", "--table", "quote", "--date", "2026.09.13", "--rename", "bid:bid2"]
    argv += ["--apply", "--json"]
    monkeypatch.setattr("sys.argv", ["uqs", *argv])  # json_requested reads it
    result = _migrate("--apply", "--json", input="y\n")
    assert result.exit_code == 1
    doc = json.loads(result.stdout)
    assert (
        doc["ok"] is False and "cannot ask for confirmation: add --yes to migrate" in doc["error"]
    )
    assert True not in migrating


def test_apply_yes_migrates_without_asking(migrating):
    assert _migrate("--apply", "--yes").exit_code == 0
    assert migrating == [True]


def test_an_acquire_that_waits_reports_the_wait_and_records_its_operation(hdb, q_binary, capsys):
    """A uqs acquire given a wait sits behind a live holder saying so (#3076), then
    takes the lock once the holder is gone, recording the operation it names."""
    q, env = q_binary
    holder = subprocess.Popen(["sleep", "3"])
    # reaped as it ends: an unreaped child is a zombie, which still answers as a live pid
    threading.Thread(target=holder.wait, daemon=True).start()
    try:
        hdb_migrate._run_lock_script(
            hdb, q, env, "acquire", hdb.repo_root, hdb.hdb_dir, wait_s=0, op="a holder"
        )
        # the planted hold - the root lock and the sym mutex - names the sleeper, not this test
        lock = hdb.hdb_dir.with_name(hdb.hdb_dir.name + ".write.lock")
        for held in (lock, hdb.hdb_dir.with_name(hdb.hdb_dir.name + ".write.sym")):
            owner = json.loads((held / "owner").read_text())
            owner |= {"pid": holder.pid, "proc_start": process_mark(holder.pid)}
            (held / "owner").write_text(json.dumps(owner) + "\n")
        hdb_migrate._write_lock(hdb, q, env, "acquire", wait_s=30, op="uqs data compress")
    finally:
        holder.kill()
    said = capsys.readouterr().err
    assert "hdb_lock: waiting for a lock another process holds" in said
    assert f"pid {holder.pid}" in said and "(a holder)" in said
    assert "hdb_lock: took the lock after waiting" in said
    assert json.loads((lock / "owner").read_text())["op"] == "uqs data compress"
    hdb_migrate._write_lock(hdb, q, env, "release")
    assert not lock.exists()


def test_an_acquire_without_a_wait_still_refuses_a_live_holder_at_once(hdb, q_binary):
    q, env = q_binary
    hdb_migrate._write_lock(hdb, q, env, "acquire", op="first")
    try:
        with pytest.raises(UqsError, match=r"write lock already held.*\(first\)"):
            hdb_migrate._write_lock(hdb, q, env, "acquire", op="second")
    finally:
        hdb_migrate._write_lock(hdb, q, env, "release")


def test_a_handover_moves_the_hold_to_the_writer_and_keeps_its_operation(hdb, q_binary):
    """#3106: `uqs data replay` records the hold as tpreplay1's once it runs, so a killed uqs
    leaves a hold its writer owns, not a dead holder's to be broken. Both locks move, and a
    release names the new holder; the old one cannot release it."""
    q, env = q_binary
    old = subprocess.Popen(["sleep", "30"])
    new = subprocess.Popen(["sleep", "30"])
    try:
        hdb_migrate._write_lock(hdb, q, env, "acquire", op="uqs data replay", holder=old.pid)
        hdb_migrate._write_lock(hdb, q, env, "handover", holder=old.pid, new_holder=new.pid)
        for suffix in (".write.lock", ".write.sym"):
            held = hdb.hdb_dir.with_name(hdb.hdb_dir.name + suffix)
            owner = json.loads((held / "owner").read_text())
            assert (owner["pid"], owner["op"]) == (new.pid, "uqs data replay")
        with pytest.raises(UqsError, match="not held by pid"):  # the old holder has no hold left
            hdb_migrate._write_lock(hdb, q, env, "handover", holder=old.pid, new_holder=new.pid)
        hdb_migrate._write_lock(hdb, q, env, "release", holder=new.pid)
        assert not hdb.hdb_dir.with_name(hdb.hdb_dir.name + ".write.lock").exists()
    finally:
        old.kill()
        new.kill()
        old.wait()
        new.wait()


@pytest.mark.parametrize(
    ("said", "reads"),
    [
        (
            "hdb_lock: hdb root lock: could not take the lock at /h.write.lock within 0D",
            "HDB write lock already held; stop writers first",
        ),
        (
            "hdb_lock: hdb claim: could not take /h.write.lock within 0D - a claim is held by 7",
            "HDB claimed by a running writer or compression; stop writers first",
        ),
        (
            "hdb_lock: hdb sym mutex: could not take /h.write.sym within 0D - held by pid 7",
            "HDB sym file in use by a savedown or a writer; stop writers first",
        ),
    ],
)
def test_each_kind_of_refused_lock_reads_as_its_own(hdb, monkeypatch, said, reads):
    """q names the lock it could not take; the refusal says which, not 'write lock' for all."""

    def refused(*args, **kwargs):
        return subprocess.CompletedProcess(args, 1, "", said + "\n")

    monkeypatch.setattr(hdb_migrate, "_run_lock_script", refused)
    with pytest.raises(UqsError) as raised:
        hdb_migrate._write_lock(hdb, Path("q"), {}, "acquire")
    assert str(raised.value).startswith(reads)
    assert said.split("hdb_lock: ", 1)[1] in str(raised.value)


def test_the_stage_script_loads_a_declaration_under_a_directory_with_a_space(
    hdb, q_binary, tmp_path
):
    """OPSSCR-3: q's \\l refuses a path holding a space ('nyi on KDB-X), so the
    stage refused every declaration a temporary directory with one held."""
    spaced = tmp_path / "schema with space"
    spaced.mkdir()
    (spaced / "database.q").write_text(SCHEMA)
    r = _run(
        q_binary, ROOT / "scripts" / "hdb" / "stage_migration.q", hdb.hdb_dir,
        spaced / "database.q", "2026.01.01", "trade", tmp_path / "stage",
        "px", "price", "price", "check",
    )  # fmt: skip
    assert "CHECKED|2" in r.stdout, r.stdout + r.stderr


def test_a_migration_keeps_the_sort_attribute_the_partition_holds_not_the_declarations(
    tmp_path, q_binary
):
    """OPSSCR3-3: the stage put database.q's attribute back - the tickerplant's
    in-memory g# - so a migrated market_data partition swapped its p# on sym for
    g# on KDB-X and lost it on PeachQ, and read as unsorted afterwards. The
    staged column keeps the attribute the source column holds, on both."""
    root = tmp_path / "hdb"
    build = tmp_path / "build.q"
    build.write_text(
        "root:hsym `$first .z.x;\n"
        "sym:`a`b`c; (` sv root,`sym) set sym;\n"
        "(` sv root,`2026.01.05`trade`) set ([] sym:`p#`sym$`a`a`b`c; px:1 2 3 4f; sz:1 2 3 4);\n"
        "exit 0\n"
    )
    assert _run(q_binary, build, root).returncode == 0
    schema = tmp_path / "database.q"
    schema.write_text("trade:([] sym:`g#`symbol$(); px:`float$(); size:`long$())\n")
    stage = tmp_path / "stage"
    r = _run(
        q_binary, ROOT / "scripts" / hdb_migrate.STAGE_SCRIPT, root, schema,
        "2026.01.05", "trade", stage, "sz", "size", "-",
    )  # fmt: skip
    assert "STAGED|4|" in r.stdout, r.stdout + r.stderr
    read = tmp_path / "read.q"
    read.write_text('-1 "attr=",string attr get hsym `$first .z.x; exit 0\n')
    out = _run(q_binary, read, stage / "sym").stdout
    assert "attr=p" in out, out


def test_no_operation_names_all_three(hdb):
    """ERRMSG3-13: the refusal named --rename and --cast but not --reset-empty."""
    with pytest.raises(UqsError, match="--rename, --cast or --reset-empty"):
        hdb_migrate.migrate(hdb, "trade", DAY, {}, set())


def test_a_migrate_with_no_or_two_contradictory_operations_is_a_usage_error(hdb):
    """cli.md: a usage error is exit 2, as `data alter` with no operation is."""
    with pytest.raises(UqsUsageError, match="name an operation"):
        hdb_migrate.migrate(hdb, "trade", DAY, {}, set())
    with pytest.raises(UqsUsageError, match="cannot be combined"):
        hdb_migrate.migrate(hdb, "trade", DAY, {"px": "price"}, {"price"}, reset_empty=True)


OTHER_DOMAIN = """\
root:hsym `$first .z.x;
venue:`zz`v1`v2;
(` sv root,`venue) set venue;
(` sv .Q.par[root;2026.01.01;`fx],`) set ([] v:`venue$`v2`v1; qty:1 2);
exit 0
"""
DOMAIN_OF = """\
d:hsym `$first .z.x;
venue:get hsym `$.z.x 1;
c:get ` sv d,`v;
-1 "domain=",string key c;
-1 "values=",.Q.s1 value c;
exit 0
"""


def test_a_column_enumerated_against_another_domain_is_staged_against_it(hdb, q_binary, tmp_path):
    """The rebuilt table was enumerated against sym whatever domain a column had, so a
    venue column came out as a sym one, which no query by its own domain could read."""
    for name, text in (("other.q", OTHER_DOMAIN), ("domain_of.q", DOMAIN_OF)):
        (tmp_path / name).write_text(text)
    made = _run(q_binary, tmp_path / "other.q", hdb.hdb_dir)
    assert made.returncode == 0, made.stdout + made.stderr
    schema = tmp_path / "fx.q"
    schema.write_text("fx:([] v:`symbol$(); amount:`long$())\n")
    stage = tmp_path / "stage_fx"
    script = ROOT / "scripts" / hdb_migrate.STAGE_SCRIPT
    args = (hdb.hdb_dir, schema, "2026.01.01", "fx", stage, "qty", "amount", "-")
    result = _run(q_binary, script, *args)
    assert any(line.startswith("STAGED|2|") for line in result.stdout.splitlines()), (
        result.stdout + result.stderr
    )
    said = _run(q_binary, tmp_path / "domain_of.q", stage, hdb.hdb_dir / "venue").stdout
    assert "domain=venue" in said and "values=`v2`v1" in said, said


LANDED = r"""
system "l src/init.q"; system "l src/etl/init.q";
root:hsym `$.z.x 0; m:.qetl.io.hdb[root;`time];
if["kill"~.z.x 1; `.qetl.io.touched upsert (root;2026.01.01;`trade);
  `.qetl.io.step set {if[x=`swapped_in; exit 9]}; m[`finish][::]];
r:@[{
  m[`write][`trade;([] time:enlist 2026.01.01D12; sym:enlist `EURUSD; price:enlist 14f)]};::;{x}];
-1 "WROTE ",.Q.s1 r; exit 0
"""


def test_a_date_a_killed_swap_had_landed_in_can_be_written_after_its_migration(hdb, q_binary):
    """The live directory is known for the replacement by its inode, and the exchange gives it
    another: the date was in two copies nobody could tell apart, and refused for good."""
    script = hdb.torqapphome / "landed.q"
    script.write_text(LANDED)
    assert _run(q_binary, script, hdb.hdb_dir, "kill").returncode == 9
    retired = hdb.hdb_dir.parent / f"{hdb.hdb_dir.name}.staging" / "old" / "2026.01.01" / "trade"
    assert retired.exists()
    hdb_migrate.migrate(hdb, "trade", DAY, {"px": "price"}, {"price"}, apply=True)
    assert not retired.exists()
    said = _run(q_binary, script, hdb.hdb_dir, "write")
    assert "WROTE 1" in said.stdout, said.stdout + said.stderr


@pytest.mark.parametrize("apply", [False, True])
@pytest.mark.parametrize("reset_empty", [False, True])
def test_an_unfinished_offline_compression_of_the_partition_is_refused(hdb, apply, reset_empty):
    """Its recovery moves the columns it backed up over the partition: a migration made meanwhile
    was undone by it, after "migrated" and exit 0. Another date's or table's is no concern."""
    live = hdb.hdb_dir / "2026.01.01" / "trade"
    before = _snapshot(live)
    entry = hdb.hdb_dir.parent / "journal.json"
    entry.write_text('{"state":"installing"}\n')
    markers = hdb.hdb_dir.parent / f"{hdb.hdb_dir.name}.staging" / "compress"
    markers.mkdir(parents=True)
    ops = ({}, set()) if reset_empty else ({"px": "price"}, {"price"})

    def migrate() -> str:
        return hdb_migrate.migrate(hdb, "trade", DAY, *ops, apply=apply, reset_empty=reset_empty)

    (markers / "2026.01.01.trade").write_text(f"{entry}\n")
    with pytest.raises(UqsError, match=r"an offline compression of trade is unfinished in 2026"):
        migrate()
    assert _snapshot(live) == before
    (markers / "2026.01.01.trade").rename(markers / "2026.01.02.trade")
    (markers / "2026.01.01.quote").write_text(f"{entry}\n")
    if reset_empty:
        with pytest.raises(UqsError, match="populated column"):
            migrate()
    else:
        assert "migrate" in migrate()


def test_a_plan_leaves_a_finished_compressions_marker(hdb):
    """The check deleted a marker whose compression had finished: a dry run wrote, and where the
    staging area was not writable it failed with q's own error."""
    markers = hdb.hdb_dir.parent / f"{hdb.hdb_dir.name}.staging" / "compress"
    markers.mkdir(parents=True)
    marker = markers / "2026.01.01.trade"
    marker.write_text(f"{hdb.hdb_dir.parent}/no-such-journal.json\n")
    markers.chmod(0o555)
    try:
        plan = hdb_migrate.migrate(hdb, "trade", DAY, {"px": "price"}, {"price"})
    finally:
        markers.chmod(0o755)
    assert plan.startswith("would migrate")
    assert marker.exists()


@pytest.mark.parametrize("apply", [False, True])
def test_a_position_past_the_sym_file_is_refused_not_staged_as_blank(hdb, q_binary, apply):
    """With a sym file one entry short the migrated column stored the blank symbol for good,
    and the read-back check, against the same file, agreed."""
    cut = hdb.hdb_dir.parent / "cut.q"
    cut.write_text("f:` sv (hsym `$first .z.x),`sym; f set 1#get f; exit 0\n")
    assert _run(q_binary, cut, hdb.hdb_dir).returncode == 0
    live = hdb.hdb_dir / "2026.01.01" / "trade"
    before = _snapshot(live)
    with pytest.raises(UqsError, match=r"sym on 2026\.01\.01 needs \d+ entries of `sym"):
        hdb_migrate.migrate(hdb, "trade", DAY, {"px": "price"}, {"price"}, apply=apply)
    assert _snapshot(live) == before
