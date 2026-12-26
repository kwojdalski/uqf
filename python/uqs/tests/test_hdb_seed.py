"""`uqs data seed` (#766): copying one runtime's HDB partitions into another's.

The q-backed tests build two real HDBs whose sym files enumerate in
different orders - the case a file copy gets silently wrong - and run the
seed script on whatever q is configured (QCMD), skipping when none is.
"""

from __future__ import annotations

import hashlib
import os
import shutil
import subprocess
from dataclasses import replace
from datetime import date
from pathlib import Path

import pytest
from plain_cli import PlainRunner
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.data import seed as cli_seed
from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, UqsPaths
from uqs.stack import hdb_lock_path, hdb_seed

ROOT = Path(__file__).resolve().parents[3]

SCHEMA = """trade:([]time:`timestamp$();sym:`g#`symbol$();price:`float$();size:`long$())
quote:([]time:`timestamp$();sym:`g#`symbol$();bid:`float$();ask:`float$())
"""

#: The source enumerates EURUSD GBPUSD USDJPY; the target already holds
#: USDJPY AUDUSD, so the source's indices 0 1 2 mean different symbols there.
MAKE = r"""
/ Roots from strings: a temporary path holds `-`, which ends a `:path literal.
src:hsym `$"SRC"; dst:hsym `$"DST";
t:([]time:2026.01.01D10:00 2026.01.01D11:00 2026.01.01D12:00;
    sym:`EURUSD`GBPUSD`USDJPY;price:1.1 1.3 150f;size:1 2 3)
(` sv src,`sym) set `EURUSD`GBPUSD`USDJPY
sym:get ` sv src,`sym
w:{[dir;t] {[dir;c;v] (` sv dir,c) set v}[dir]'[cols t;value flip t]; (` sv dir,`.d) set cols t}
w[.Q.par[src;2026.01.01;`trade];update `sym$sym from t]
w[.Q.par[src;2026.01.02;`trade];update `sym$sym from update time+1D from t]
(` sv dst,`sym) set `USDJPY`AUDUSD
sym:get ` sv dst,`sym
w[.Q.par[dst;2026.01.03;`trade];
    ([]time:enlist 2026.01.03D00:00;sym:`sym$enlist`AUDUSD;price:enlist 0.6;size:enlist 9)]
exit 0
"""

#: Each partition's trade rows as `date,time,sym,price,size` lines.
READ = r"""
root:hsym `$"DST"
sym:get ` sv root,`sym
parts:asc "D"$string k where (k:key root) like "[0-9]*"
{[root;p]
    dir:.Q.par[root;p;`trade];
    if[()~key ` sv dir,`.d; :()];
    c:get ` sv dir,`.d;
    v:{[dir;c] x:get ` sv dir,c; $[20h=type x; value x; x]}[dir] each c;
    t:flip c!v;
    {[p;r] -1 string[p],",",string[r`time],",",string[r`sym],",",
        string[r`price],",",string r`size}[p] each t;
    }[root] each parts;
exit 0
"""


def _q() -> Path:
    q = q_interpreter()
    if q is None:
        pytest.skip("no q interpreter (QCMD) to build and read an HDB with")
    return q


def _run(q: Path, script: str, tmp: Path) -> str:
    f = tmp / "script.q"
    f.write_text(script)
    out = subprocess.run([str(q), str(f)], capture_output=True, text=True, timeout=60, check=False)
    assert out.returncode == 0, out.stdout + out.stderr
    return out.stdout


def _paths(tmp: Path, runtime: str) -> UqsPaths:
    return UqsPaths(
        repo_root=tmp,
        torqhome=tmp / "lib" / "torq",
        torqapphome=tmp / "lib" / "torq-finance-starter-pack",
        torqdata=tmp / "output" / f"uqs-{runtime}",
        scripts_dir=ROOT / "scripts",
        orchestrator_dir=tmp / "python" / "uqs",
        runtime=runtime,
    )


@pytest.fixture
def hdbs(tmp_path: Path) -> tuple[UqsPaths, UqsPaths, Path]:
    q = _q()
    src, dst = _paths(tmp_path, "uqf"), _paths(tmp_path, "torq")
    for p in (src, dst):
        (p.torqdata / "hdb").mkdir(parents=True)
    dst.generated_schema.write_text(SCHEMA)
    _run(
        q,
        MAKE.replace("SRC", str(src.torqdata / "hdb")).replace("DST", str(dst.torqdata / "hdb")),
        tmp_path,
    )
    return src, dst, q


def _rows(dst: UqsPaths, q: Path, tmp: Path) -> list[str]:
    out = _run(q, READ.replace("DST", str(dst.torqdata / "hdb")), tmp)
    return [line for line in out.splitlines() if line[:4].isdigit()]


def _tree(root: Path) -> str:
    h = hashlib.sha256()
    for f in sorted(p for p in root.rglob("*") if p.is_file()):
        h.update(str(f.relative_to(root)).encode() + f.read_bytes())
    return h.hexdigest()


@pytest.mark.needs_kx_os
def test_symbols_decode_in_the_target_as_they_did_in_the_source(hdbs, tmp_path):
    src, dst, q = hdbs
    hdb_seed.seed(dst, src)
    rows = _rows(dst, q, tmp_path)
    assert [r.split(",")[2] for r in rows if r.startswith("2026.01.01")] == [
        "EURUSD",
        "GBPUSD",
        "USDJPY",
    ], "re-enumerated against the target's sym file, not copied as indices"
    assert sum(r.startswith("2026.01.02") for r in rows) == 3
    assert [r for r in rows if r.startswith("2026.01.03")][0].split(",")[2] == "AUDUSD", (
        "the target's own partition still decodes - its sym file was extended, not replaced"
    )


@pytest.mark.needs_kx_os
def test_the_source_is_only_read(hdbs):
    src, dst, _ = hdbs
    before = _tree(src.torqdata / "hdb")
    hdb_seed.seed(dst, src)
    assert _tree(src.torqdata / "hdb") == before


@pytest.fixture
def declared(monkeypatch):
    """The tables SCHEMA declares, as the target runtime's: a dry run counts them."""
    monkeypatch.setattr(hdb_seed, "declared_tables", lambda paths: {"trade", "quote"})


def test_a_dry_run_names_the_partitions_and_writes_nothing(hdbs, declared):
    """`uqs data seed --dry-run` (#1732)."""
    src, dst, _ = hdbs
    before = _tree(dst.torqdata / "hdb")
    said = hdb_seed.seed(dst, src, first=date(2026, 1, 2), dry_run=True)
    assert said.startswith(
        "would copy 1 table partition(s) of quote, trade from 1 partition(s) "
        "(2026.01.02..2026.01.02)"
    ), said
    assert _tree(dst.torqdata / "hdb") == before


def test_a_dry_run_refuses_a_column_type_the_copy_refuses(hdbs, declared):
    """runtimes#8: the plan said "would copy" a trade whose size is long in the source
    and int in the target's declaration; --apply then refused it with nothing written."""
    src, dst, _ = hdbs
    dst.generated_schema.write_text(SCHEMA.replace("size:`long$()", "size:`int$()"))
    with pytest.raises(UqsError, match="column size is j in the source but i in the target"):
        hdb_seed.seed(dst, src, dry_run=True)


def test_a_dry_run_refuses_at_once_while_a_writer_holds_the_source(hdbs, declared):
    """runtimes#8 review: -check's read claims waited out the lock wait (minutes) behind
    a writer holding the source; a plan refuses at once, naming what holds it."""
    import time

    from uqs.stack import hdb_migrate
    from uqs.stack.env import with_interpreter

    src, dst, q = hdbs
    env = with_interpreter(dst)
    root = src.torqdata / "hdb"
    hdb_migrate._write_lock(dst, q, env, "acquire", root, op="a test writer", code=ROOT)
    try:
        began = time.monotonic()
        with pytest.raises(UqsError, match="of the source"):
            hdb_seed.seed(dst, src, dry_run=True)
        assert time.monotonic() - began < 30
    finally:
        hdb_migrate._write_lock(dst, q, env, "release", root, code=ROOT)


def test_a_dry_run_refuses_a_table_the_target_does_not_declare(hdbs, declared):
    """The plan counted an undeclared table and --apply then refused it after the
    operator confirmed; the dry run refuses it as the copy does (#3398)."""
    src, dst, _ = hdbs
    with pytest.raises(UqsError, match="the target does not declare nosuch - only a table"):
        hdb_seed.seed(dst, src, ["trade", "nosuch"], dry_run=True)


@pytest.mark.needs_kx_os
def test_a_dry_run_counts_what_the_copy_writes_not_what_it_skips(hdbs, declared):
    """STACK3-8: after a seed, the plan an --apply confirms named every partition
    again; the copy skips each table the destination holds, and so does the plan."""
    src, dst, _ = hdbs
    hdb_seed.seed(dst, src)
    said = hdb_seed.seed(dst, src, dry_run=True)
    assert said.startswith("would copy 0 table partition(s)"), said
    assert "2 the destination already holds would be skipped" in said
    again = hdb_seed.seed(dst, src, dry_run=True, overwrite=True)
    assert again.startswith("would copy 2 table partition(s)"), again


EMPTY_TRADE = r"""
dst:hsym `$"DST";
d:.Q.par[dst;2026.01.01;`trade];
(` sv d,`.d) set `time`sym`price`size
(` sv d,`time) set `timestamp$()
(` sv d,`sym) set `symbol$()
(` sv d,`price) set `float$()
(` sv d,`size) set `long$()
exit 0
"""


def test_a_dry_run_does_not_count_the_empty_table_the_filler_left_as_held(hdbs, declared, tmp_path):
    """C01 (#3508): the plan said the destination already held a trade partition the
    filler had written empty, and would skip it; seed.q (held_rows) copies over it."""
    src, dst, q = hdbs
    _run(q, EMPTY_TRADE.replace("DST", str(dst.torqdata / "hdb")), tmp_path)
    said = hdb_seed.seed(
        dst, src, ["trade"], first=date(2026, 1, 1), last=date(2026, 1, 1), dry_run=True
    )
    assert said.startswith("would copy 1 table partition(s) of trade"), said
    assert "already holds" not in said, said


def test_a_dry_run_of_a_segmented_source_is_refused_as_the_copy_is(hdbs, declared, tmp_path):
    """STACKA-11: the plan said "0 partitions" of a par.txt source the copy refuses."""
    src, dst, _ = hdbs
    (tmp_path / "segment").mkdir()
    (src.torqdata / "hdb" / "par.txt").write_text(f"{tmp_path / 'segment'}\n")
    with pytest.raises(UqsError, match="the source is a segmented HDB"):
        hdb_seed.seed(dst, src, dry_run=True)


@pytest.mark.needs_kx_os
def test_a_relative_hdb_is_the_directory_named_from_here(hdbs, tmp_path, monkeypatch):
    """STACKA-3: a relative --hdb was checked from this directory but handed to a
    q running in the repository root, where it names another directory."""
    src, dst, q = hdbs
    here = tmp_path / "work"
    (here / "rel").mkdir(parents=True)
    shutil.copytree(dst.torqdata / "hdb", here / "rel" / "hdb")
    monkeypatch.chdir(here)
    hdb_seed.seed(dst, src, hdb=Path("rel/hdb"), schema=dst.generated_schema)
    moved = replace(dst, torqdata=here / "rel")
    assert {r.split(",")[0] for r in _rows(moved, q, tmp_path)} >= {"2026.01.01", "2026.01.02"}


@pytest.mark.parametrize("spelling", ["link", "dot", "inside"])
def test_seeding_an_hdb_into_itself_is_refused_however_it_is_spelled(hdbs, tmp_path, spelling):
    """STACK3-4: seed.q compared the two roots as text, so a symlink, `./` or a
    directory inside the source seeded the HDB into itself."""
    src, dst, _ = hdbs
    own = src.torqdata / "hdb"
    if spelling == "link":
        (tmp_path / "alias").symlink_to(own)
        dest = tmp_path / "alias"
    elif spelling == "dot":
        dest = own.parent / "." / "hdb"
    else:
        dest = own / "2026.01.01"
    before = _tree(own)
    for dry_run in (True, False):
        with pytest.raises(UqsError, match="are the same HDB, or one lies inside the other"):
            hdb_seed.seed(dst, src, hdb=dest, schema=dst.generated_schema, dry_run=dry_run)
    assert _tree(own) == before


def test_the_script_refuses_one_hdb_however_its_directory_is_spelled(tmp_path):
    """#3542 SC-12: seed.q compared the two roots as text, so `hdb1/` was not `hdb1`."""
    (tmp_path / "hdb1").mkdir()
    (tmp_path / "schema.q").write_text("")
    q = q_interpreter()
    if q is None:
        pytest.skip("no q interpreter (QCMD)")
    out = subprocess.run(
        [str(q), str(ROOT / "scripts/hdb/seed.q"), "hdb1", "hdb1/", "schema.q",
         "none", "none", "-", "plan", "-q"],
        capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL,
        check=False, cwd=tmp_path,
    )  # fmt: skip
    assert out.returncode == 1 and "are the same HDB" in out.stderr + out.stdout


@pytest.mark.needs_kx_os
def test_a_partition_already_there_is_skipped_unless_overwritten(hdbs):
    src, dst, _ = hdbs
    hdb_seed.seed(dst, src)
    again = hdb_seed.seed(dst, src)
    assert "seeded 0 table partition(s)" in again and "skipped 2" in again
    assert "seeded 2 table partition(s)" in hdb_seed.seed(dst, src, overwrite=True)


@pytest.mark.needs_kx_os
def test_only_the_dates_asked_for_are_copied(hdbs, tmp_path):
    src, dst, q = hdbs
    hdb_seed.seed(dst, src, first=date(2026, 1, 2), last=date(2026, 1, 2))
    dates = {r.split(",")[0] for r in _rows(dst, q, tmp_path)}
    assert dates == {"2026.01.02", "2026.01.03"}


@pytest.mark.needs_kx_os
def test_an_hdb_named_by_hdb_is_the_destination(hdbs, tmp_path):
    """#2237: `data seed --hdb DIR` copies into DIR, re-enumerated against DIR's
    sym file, and leaves this runtime's own HDB alone."""
    src, dst, q = hdbs
    own = dst.torqdata / "hdb"
    other = tmp_path / "elsewhere" / "hdb"
    other.parent.mkdir()
    shutil.copytree(own, other)
    before = _tree(own)
    hdb_seed.seed(dst, src, hdb=other)
    assert _tree(own) == before
    moved = replace(dst, torqdata=other.parent)
    assert {r.split(",")[0] for r in _rows(moved, q, tmp_path)} >= {"2026.01.01", "2026.01.02"}


@pytest.mark.needs_kx_os
def test_an_hdb_dir_seeds_against_the_schema_given_not_the_runtimes_own(hdbs, tmp_path):
    """#3182: `--hdb DIR` hands the declared schema in a file of its own, so a
    runtime never bootstrapped - no database.q in its data dir - still seeds DIR."""
    src, dst, q = hdbs
    other = tmp_path / "elsewhere" / "hdb"
    other.parent.mkdir()
    shutil.copytree(dst.torqdata / "hdb", other)
    schema = tmp_path / "declared.q"
    schema.write_text(SCHEMA)
    dst.generated_schema.unlink()
    before = _tree(dst.torqdata)
    hdb_seed.seed(dst, src, hdb=other, schema=schema)
    assert _tree(dst.torqdata) == before and not dst.generated_schema.exists()
    moved = replace(dst, torqdata=other.parent)
    assert {r.split(",")[0] for r in _rows(moved, q, tmp_path)} >= {"2026.01.01", "2026.01.02"}


def test_an_hdb_that_is_not_a_directory_is_refused(hdbs, tmp_path):
    src, dst, _ = hdbs
    with pytest.raises(UqsError, match="--hdb .*: no such directory on this machine"):
        hdb_seed.seed(dst, src, hdb=tmp_path / "nowhere")


def test_the_command_hands_hdb_on_as_the_destination(seeded, tmp_path):
    seen = seeded("--from-runtime", "uqf", "--hdb", str(tmp_path))
    assert seen["hdb"] == tmp_path


def test_a_column_whose_type_differs_is_refused_with_nothing_written(hdbs):
    src, dst, _ = hdbs
    dst.generated_schema.write_text(SCHEMA.replace("price:`float$()", "price:`long$()"))
    with pytest.raises(UqsError, match="column price is f in the source but j in the target"):
        hdb_seed.seed(dst, src)
    assert not (dst.torqdata / "hdb" / "2026.01.01").exists()


def test_a_seed_the_filler_cannot_complete_is_refused_before_the_copy(hdbs, tmp_path):
    """The filler run after the copy needs kx.os (dbmaint): on a q without it the seed
    copied first and failed after, leaving a partition holding the seeded table only."""
    src, dst, q = hdbs
    probe = "exit $[@[{use`kx.os; 1b};::;{0b}]; 0; 1]\n"
    has = subprocess.run([str(q), "-q"], input=probe, capture_output=True, text=True, timeout=60)
    if has.returncode == 0:
        pytest.skip(f"{q} has kx.os: the refusal is for a q without it")
    before = _tree(dst.torqdata / "hdb")
    with pytest.raises(UqsError, match="the filler that completes a seed needs the kx.os module"):
        hdb_seed.seed(dst, src)
    assert _tree(dst.torqdata / "hdb") == before


#: A source partition with a string id (#3010): a nested column on disk.
MAKE_IDS = r"""
src:hsym `$"SRC"
sym:get ` sv src,`sym
t:([]time:enlist 2026.01.04D10:00;sym:`sym$enlist`EURUSD;fill_id:enlist "F-1";size:enlist 5)
dir:.Q.par[src;2026.01.04;`fills_log]
{[dir;c;v] (` sv dir,c) set v}[dir]'[cols t;value flip t]
(` sv dir,`.d) set cols t
exit 0
"""


@pytest.mark.needs_kx_os
def test_a_string_id_column_is_seeded(hdbs, tmp_path):
    """#3189: a declared general list (`fill_id:()`) takes the source's string column."""
    src, dst, q = hdbs
    dst.generated_schema.write_text(
        SCHEMA + "fills_log:([]time:`timestamp$();sym:`symbol$();fill_id:();size:`long$())\n"
    )
    _run(q, MAKE_IDS.replace("SRC", str(src.torqdata / "hdb")), tmp_path)
    said = hdb_seed.seed(dst, src, ["fills_log"])
    assert "2026.01.04 fills_log: 1 row(s)" in said, said
    ids = _run(
        q,
        'v:get hsym `$"DIR/fill_id"; -1 "ids:",raze v; exit 0\n'.replace(
            "DIR", str(dst.torqdata / "hdb" / "2026.01.04" / "fills_log")
        ),
        tmp_path,
    )
    assert "ids:F-1" in ids


def test_a_symbol_id_column_is_refused_naming_its_type_and_the_fix(hdbs, tmp_path):
    """#3405 OPSSCR3-12: a pre-#3010 source stores the id as a symbol; the refusal named
    the declared type as a blank and no remedy."""
    src, dst, q = hdbs
    dst.generated_schema.write_text(
        SCHEMA + "fills_log:([]time:`timestamp$();sym:`symbol$();fill_id:();size:`long$())\n"
    )
    _run(
        q,
        MAKE_IDS.replace('enlist "F-1"', "`sym$enlist`GBPUSD").replace(
            "SRC", str(src.torqdata / "hdb")
        ),
        tmp_path,
    )
    with pytest.raises(UqsError) as exc:
        hdb_seed.seed(dst, src, ["fills_log"])
    said = str(exc.value)
    assert "column fill_id is s in the source but a general list (string) in the target" in said
    assert "uqs data check --apply" in said
    assert not (dst.torqdata / "hdb" / "2026.01.04").exists()


def test_a_source_table_directory_without_d_is_refused_by_name(hdbs):
    """#3405 OPSSCR3-13: a table directory a stopped writer left, with no .d, gave a q trace."""
    src, dst, _ = hdbs
    left = src.torqdata / "hdb" / "2026.01.06" / "trade"
    left.mkdir(parents=True)
    with pytest.raises(
        UqsError, match=r"trade on 2026\.01\.06: .* holds no \.d, so it is not a table"
    ):
        hdb_seed.seed(dst, src)
    assert not (dst.torqdata / "hdb" / "2026.01.01").exists()


def test_a_segmented_source_is_refused_with_nothing_written(hdbs, tmp_path):
    """#3189: a par.txt source keeps its partitions in the segments; seeding it copied nothing."""
    src, dst, _ = hdbs
    seg = tmp_path / "segment"
    seg.mkdir()
    (src.torqdata / "hdb" / "par.txt").write_text(f"{seg}\n")
    before = _tree(dst.torqdata / "hdb")
    with pytest.raises(UqsError, match="the source is a segmented HDB"):
        hdb_seed.seed(dst, src)
    assert _tree(dst.torqdata / "hdb") == before


@pytest.mark.needs_kx_os
def test_a_target_held_by_a_writer_is_refused_with_nothing_written(hdbs):
    """#3189: the seed takes the target's root exclusively, as the filler does."""
    src, dst, q = hdbs
    root = str(dst.torqdata / "hdb")
    lock = [str(q), str(ROOT / "scripts" / "hdb" / "lock.q")]

    def held(action: str) -> None:
        r = subprocess.run(
            [*lock, action, root, str(os.getpid())],
            capture_output=True,
            text=True,
            timeout=60,
            check=False,
            cwd=ROOT,
            stdin=subprocess.DEVNULL,
        )
        assert r.returncode == 0, r.stdout + r.stderr

    held("acquire")
    try:
        before = _tree(dst.torqdata / "hdb")
        with pytest.raises(UqsError, match="the target's HDB write lock is held"):
            hdb_seed.seed(dst, src)
        assert _tree(dst.torqdata / "hdb") == before
    finally:
        held("release")
    assert "seeded 2 table partition(s)" in hdb_seed.seed(dst, src)


def test_a_q_error_is_reported_with_its_message_not_only_its_caret(hdbs):
    """STACK2-13 (#3174): a corrupt source partition signals inside q; the
    refusal carries q's message and where it was raised, not the `^` under it."""
    src, dst, _ = hdbs
    (src.torqdata / "hdb" / "2026.01.01" / "trade" / ".d").write_bytes(b"not a q file")
    with pytest.raises(UqsError) as raised:
        hdb_seed.seed(dst, src)
    said = str(raised.value)
    assert said.startswith("seeding failed (exit 1):"), said
    assert said.splitlines()[-1].strip() != "^"
    assert "seed.q" in said, said


@pytest.mark.needs_kx_os
def test_the_seed_runs_on_the_runtimes_interpreter_with_stdin_closed(hdbs, monkeypatch):
    """STACK2-12 and STACK2-10 (#3174): q's stdin is closed, so a signal while
    loading cannot wait on an inherited terminal, and q is the runtime's own
    (stack/env.with_interpreter), not whatever the shell's QCMD names."""
    src, dst, q = hdbs
    seen: dict = {}
    real = subprocess.run

    def run(argv, **kw):
        seen.setdefault("argv", argv)
        seen.setdefault("kw", kw)
        return real(argv, **kw)

    monkeypatch.setattr(hdb_seed.subprocess, "run", run)
    monkeypatch.setattr("uqs.stack.env.interpreter_env", lambda paths: {"QCMD": str(q)})
    monkeypatch.setenv("QCMD", "no-such-q-on-this-path")
    hdb_seed.seed(dst, src)
    assert seen["argv"][0] == str(q)
    assert seen["kw"]["stdin"] is subprocess.DEVNULL
    assert seen["kw"]["env"]["QCMD"] == str(q)


def test_a_table_the_target_does_not_declare_is_refused(hdbs):
    src, dst, _ = hdbs
    with pytest.raises(UqsError, match="the target does not declare packets"):
        hdb_seed.seed(dst, src, ["trade", "packets"])


def test_seeding_a_runtime_from_itself_is_refused(tmp_path):
    p = _paths(tmp_path, "torq")
    with pytest.raises(UqsError, match="is the runtime being seeded"):
        hdb_seed.seed(p, p)


def test_a_source_with_no_hdb_is_refused_naming_it(tmp_path):
    with pytest.raises(UqsError, match="the uqf runtime has no HDB"):
        hdb_seed.seed(_paths(tmp_path, "torq"), _paths(tmp_path, "uqf"))


# --- the command's range (#1735) ----------------------------------------------


@pytest.fixture
def seeded(monkeypatch, tmp_path):
    """What `data seed` hands hdb_seed.seed."""
    seen: dict = {}
    monkeypatch.setattr(cli_seed, "_paths", lambda: _paths(tmp_path, "torq"))
    monkeypatch.setattr(cli_seed.runtime, "bootstrap", lambda p: None)

    def refuse(exc: Exception) -> None:
        seen["refused"] = str(exc)
        raise SystemExit(1)

    monkeypatch.setattr(cli_seed, "_die", refuse)

    def seed(
        target, source, tables, first, last, overwrite, dry_run=False, hdb=None, schema=None, **_kw
    ):
        seen.update(source=source.runtime, tables=tables, first=first, last=last, hdb=hdb)
        return "seeded"

    monkeypatch.setattr(cli_seed.hdb_seed, "seed", seed)

    def run(*argv: str) -> dict:
        CliRunner().invoke(cli.app, ["data", "seed", *argv])
        return seen

    return run


@pytest.mark.parametrize(
    ("argv", "want"),
    [
        ([], (None, None)),
        (["--from", "2026-09-01", "--to", "2026-10-01"], (date(2026, 9, 1), date(2026, 9, 30))),
        (["--date", "2026-09-05"], (date(2026, 9, 5), date(2026, 9, 5))),
        (["--from", "2026-09-01"], (date(2026, 9, 1), None)),
        (["--to", "2026-09-03"], (None, date(2026, 9, 2))),
    ],
)
def test_the_partitions_are_the_dates_in_the_range(seeded, argv, want):
    seen = seeded("--from-runtime", "uqf", *argv)
    assert (seen["source"], seen["first"], seen["last"]) == ("uqf", *want)


@pytest.mark.parametrize(
    ("argv", "said"),
    [
        # a partial first day was dropped, a partial last one copied whole past --to
        (["--from", "2026-09-01T06:00"], "--from 2026-09-01T06:00:00 is not a day boundary"),
        (["--to", "2026-09-03T06:00"], "give --to 2026-09-03 or 2026-09-04"),
    ],
)
def test_a_range_off_whole_days_is_refused_with_nothing_copied(seeded, argv, said):
    """#2245: `data seed` rounded a partial day - and `--days 1` replaced
    today's live partition. It refuses instead, naming the whole days."""
    seen = seeded("--from-runtime", "uqf", *argv)
    assert "first" not in seen
    assert seen["refused"].startswith("`data seed` copies whole partitions: ")
    assert said in seen["refused"]


@pytest.mark.parametrize(
    "argv", [["--table", "trade", "--table", "quote,trade"], ["--table", "trade,quote,trade"]]
)
def test_a_table_named_twice_is_seeded_once(seeded, argv):
    """Its partitions were staged once and swapped in twice: --apply stopped halfway, at the
    second swap of the first partition, on every rerun."""
    assert seeded("--from-runtime", "uqf", *argv)["tables"] == ["trade", "quote"]


def test_no_runtime_to_copy_from_is_refused(seeded):
    seen = seeded("--from", "2026-09-01")
    assert seen["refused"].startswith("name the runtime to copy from: --from-runtime")


# ------------------------------------------------- a dry run unless --apply (#2235)


@pytest.fixture
def copying(monkeypatch, tmp_path):
    """Each hdb_seed.seed call's dry_run, and whether the target was bootstrapped."""
    calls: list = []
    monkeypatch.setattr(cli_seed, "_paths", lambda: _paths(tmp_path, "torq"))
    monkeypatch.setattr(cli_seed.runtime, "bootstrap", lambda p: calls.append("bootstrap"))

    def seed(
        target, source, tables, first, last, overwrite, dry_run=False, hdb=None, schema=None, **_kw
    ):
        calls.append("plan" if dry_run else ("copy", schema.read_text()) if schema else "copy")
        return "2026.09.01 trade"

    monkeypatch.setattr(cli_seed.hdb_seed, "seed", seed)
    return calls


def _seed(*argv: str, **kw):
    # Plain text: on CI Typer colours the usage error, an escape inside "--dry-run".
    return PlainRunner().invoke(cli.app, ["data", "seed", "--from-runtime", "uqf", *argv], **kw)


def test_without_apply_it_names_the_partitions_and_writes_nothing(copying):
    result = _seed("--on-conflict", "replace")
    assert result.exit_code == 0, result.output
    assert copying == ["plan"]
    assert "Run it again with --apply" in result.output


def test_dry_run_is_no_option(copying):
    result = _seed("--dry-run")
    assert result.exit_code == 2 and "No such option: --dry-run" in result.output
    assert copying == []


def test_apply_asks_and_a_no_copies_nothing(copying, terminal):
    result = _seed("--on-conflict", "replace", "--apply", input="n\n")
    assert result.exit_code == 1
    assert "copying over the tables already here?" in result.output
    assert copying == ["plan"]


def test_apply_without_a_terminal_refuses_naming_yes(copying, log_text):
    assert _seed("--apply").exit_code == 1
    assert "there is no terminal to ask on: add --yes" in log_text()
    assert copying == ["plan"]


def test_apply_yes_copies_without_asking(copying):
    assert _seed("--apply", "--yes").exit_code == 0
    assert copying == ["bootstrap", "copy"]


def test_json_without_yes_apply_is_refused(copying, terminal, monkeypatch):
    """#2229: --json never asks, even at a terminal that would say y."""
    import json

    argv = ["data", "seed", "--from-runtime", "uqf", "--apply", "--json"]
    monkeypatch.setattr("sys.argv", ["uqs", *argv])  # json_requested reads it
    result = CliRunner().invoke(cli.app, argv, input="y\n")
    assert result.exit_code == 1
    doc = json.loads(result.stdout)
    assert doc["ok"] is False and "cannot ask for confirmation: add --yes to seed" in doc["error"]
    assert "copy" not in copying


def test_apply_into_an_hdb_dir_neither_bootstraps_nor_writes_this_runtime(
    copying, monkeypatch, tmp_path
):
    """#3182: `data seed --hdb DIR --apply` bootstrapped this runtime - its data dir,
    sample HDB and database.q - though DIR is the only HDB it writes."""
    monkeypatch.setattr(cli_seed.hdb_types, "declared_schema", lambda p: SCHEMA)
    dest = tmp_path / "elsewhere"
    dest.mkdir()
    assert _seed("--hdb", str(dest), "--apply", "--yes").exit_code == 0
    assert copying == [("copy", SCHEMA)]
    assert not (tmp_path / "output").exists()


def test_a_seed_into_this_runtime_bootstraps_under_the_lifecycle_lock(copying, tmp_path):
    """RACES-15: the seed's bootstrap rewrote process.csv and database.q while a
    start held the lifecycle lock; it is refused while another command holds it."""
    import threading

    from uqs.stack import generated

    holding, done = threading.Event(), threading.Event()

    def a_start():
        with generated.lifecycle_lock(_paths(tmp_path, "torq"), wait=0):
            holding.set()
            done.wait(30)

    t = threading.Thread(target=a_start)
    t.start()
    try:
        assert holding.wait(10)
        with pytest.raises(generated.StackBusy):
            cli_seed._copy(_paths(tmp_path, "torq"), None, None, None, None, False, None)
    finally:
        done.set()
        t.join()
    assert "bootstrap" not in copying
    cli_seed._copy(_paths(tmp_path, "torq"), None, None, None, None, False, None)
    assert copying == ["bootstrap", "copy"]


@pytest.mark.needs_kx_os
def test_a_seeded_table_takes_the_targets_declared_column_order(hdbs, tmp_path):
    """OPSSCR-4: the seed wrote the source's order, and `uqs data alter` then
    refused the table as partitions that disagree with the target's own."""
    src, dst, q = hdbs
    dst.generated_schema.write_text(SCHEMA.replace(
        "trade:([]time:`timestamp$();sym:`g#`symbol$();price:`float$();size:`long$())",
        "trade:([]sym:`g#`symbol$();time:`timestamp$();size:`long$();price:`float$())",
    ))  # fmt: skip
    hdb_seed.seed(dst, src, ["trade"])
    d = dst.torqdata / "hdb" / "2026.01.01" / "trade" / ".d"
    out = _run(q, f'-1 " " sv string get hsym `$"{d}"; exit 0\n', tmp_path)
    assert out.split() == ["sym", "time", "size", "price"]
    assert [r.split(",")[2] for r in _rows(dst, q, tmp_path) if r.startswith("2026.01.01")] == [
        "EURUSD", "GBPUSD", "USDJPY",
    ], "every column still holds its own values"  # fmt: skip


@pytest.mark.needs_kx_os
def test_a_target_declaration_under_a_directory_with_a_space_is_loaded(tmp_path):
    """OPSSCR-3: q's \\l refuses a path holding a space ('nyi on KDB-X)."""
    q = _q()
    base = tmp_path / "with space"
    src, dst = _paths(base, "uqf"), _paths(base, "torq")
    for p in (src, dst):
        (p.torqdata / "hdb").mkdir(parents=True)
    dst.generated_schema.parent.mkdir(parents=True, exist_ok=True)
    dst.generated_schema.write_text(SCHEMA)
    _run(
        q,
        MAKE.replace("SRC", str(src.torqdata / "hdb")).replace("DST", str(dst.torqdata / "hdb")),
        tmp_path,
    )
    said = hdb_seed.seed(dst, src, ["trade"])
    assert "2026.01.01 trade: 3 row(s)" in said, said


#: A quote partition in the source on 2026.01.01, beside its trade.
MAKE_QUOTE = r"""
src:hsym `$"SRC"
sym:get ` sv src,`sym
t:([]time:enlist 2026.01.01D10:00;sym:`sym$enlist`EURUSD;bid:enlist 1.1;ask:enlist 1.2)
(` sv .Q.par[src;2026.01.01;`quote],`) set t
exit 0
"""


@pytest.mark.needs_kx_os
def test_an_empty_table_the_filler_wrote_is_seeded_over_not_skipped(hdbs, tmp_path):
    """OPSSCR3-5: the filler, run straight after a seed, writes an empty table of
    every declared table into each new partition; a later seed of another table
    took that empty one for one the target holds, skipped it and copied nothing."""
    src, dst, q = hdbs
    _run(q, MAKE_QUOTE.replace("SRC", str(src.torqdata / "hdb")), tmp_path)
    hdb_seed.seed(dst, src, ["trade"])
    filled = dst.torqdata / "hdb" / "2026.01.01" / "quote" / ".d"
    assert filled.is_file(), "the filler's empty quote"
    said = hdb_seed.seed(dst, src, ["quote"])
    assert "seeded 1 table partition(s)" in said and "skipped" not in said, said
    assert "2026.01.01 quote: 1 row(s)" in said, said


@pytest.mark.needs_kx_os
def test_a_seed_whose_staging_fails_leaves_the_target_as_it_was(hdbs):
    """OPSSCR3-4: an overwrite wrote each column straight into the live partition,
    so a write that stopped part way left new columns beside old ones of another
    length, and a query read rows nobody wrote. Staged beside the target and only
    then swapped in, a write that stops leaves the target as it was."""
    src, dst, _ = hdbs
    hdb_seed.seed(dst, src, ["trade"])
    root = dst.torqdata / "hdb"
    staging = root.parent / "hdb.staging"
    shutil.rmtree(staging / "new", ignore_errors=True)  # the first seed's, empty
    staging.mkdir(exist_ok=True)
    (staging / "new").write_text("not a directory\n")
    before = _tree(root)
    with pytest.raises(UqsError, match="staging a table stopped"):
        hdb_seed.seed(dst, src, ["trade"], overwrite=True)
    assert _tree(root) == before


@pytest.mark.needs_kx_os
def test_the_copy_and_the_fill_run_under_one_hold_of_the_target(hdbs, monkeypatch):
    """#3239: seed.q and the fill each took the target's root for themselves, so a writer
    could land between the copy and the fill. Now this process holds it across both: the
    fill adopts the hold (-holder) while the root's lock is still taken, and it is given
    back after."""
    src, dst, _ = hdbs
    root = dst.torqdata / "hdb"
    seen: list[tuple[int | None, bool]] = []
    real = hdb_seed.fill_hdb_partitions

    def fill(*args, **kwargs):
        seen.append((kwargs.get("holder"), hdb_lock_path.write_lock(root).exists()))
        return real(*args, **kwargs)

    monkeypatch.setattr(hdb_seed, "fill_hdb_partitions", fill)
    assert "seeded 2 table partition(s)" in hdb_seed.seed(dst, src)
    assert seen == [(os.getpid(), True)], "the fill adopts this process's hold, still taken"
    assert not hdb_lock_path.write_lock(root).exists(), "and the hold is given back"
