"""Python names an HDB root's lock as q does (#3106): one path for every spelling of a root."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

from uqs.stack import hdb_compress_offline as offline
from uqs.stack.hdb_lock_path import beside, claims_register, normalized, write_lock

ROOT = Path(__file__).resolve().parents[3]

#: Spellings of one root, and some that name different ones. Relative ones resolve against the cwd.
SPELLINGS = (
    "/data/hdb",
    "/data/hdb/",
    "/data/hdb/.",
    "/data//hdb",
    "/data/x/../hdb",
    "/data/./x/./../hdb/",
    "/data/hdb/../hdb",
    "/../data/hdb",
    "/data/hdb/..",
    "build/lock-path/hdb",
    "./build/lock-path/../lock-path/hdb/",
)

Q_PRINT = """\
\\l src/etl/core/backfill_state.q
\\l src/etl/core/io_hdb.q
\\l src/etl/core/io_hdb_claims.q
{r:hsym `$x; -1 .qetl.io.hdb_lock r; -1 .qetl.io.hdb_claims r;
    -1 .qetl.io.hdb_sym_lock r} each .z.x;
exit 0
"""


def _q_names(q_binary, tmp_path: Path) -> list[str]:
    q, env = q_binary
    script = tmp_path / "paths.q"
    script.write_text(Q_PRINT)
    out = subprocess.run(
        [q, str(script), *SPELLINGS],
        capture_output=True,
        text=True,
        env=env,
        cwd=ROOT,
        stdin=subprocess.DEVNULL,
        check=True,
        timeout=60,
    ).stdout
    return [line for line in out.splitlines() if line.startswith("/")]


def test_python_names_the_lock_claims_and_sym_mutex_as_q_does(q_binary, tmp_path, monkeypatch):
    monkeypatch.chdir(ROOT)
    got = _q_names(q_binary, tmp_path)
    assert len(got) == 3 * len(SPELLINGS)
    for i, spelling in enumerate(SPELLINGS):
        lock, claims, sym = got[3 * i : 3 * i + 3]
        assert str(write_lock(spelling)) == lock, spelling
        assert str(claims_register(spelling)) == claims, spelling
        assert str(beside(spelling, "write.sym")) == sym, spelling


@pytest.mark.parametrize(
    ("spelling", "want"),
    [
        ("/data/x/../hdb", "/data/hdb"),
        ("/data/hdb/", "/data/hdb"),
        ("/data//hdb/.", "/data/hdb"),
        ("/../data/hdb", "/data/hdb"),
    ],
)
def test_a_dot_dot_is_folded_not_kept(spelling, want):
    assert normalized(spelling) == want


def test_the_quiesced_precheck_looks_at_the_lock_a_q_writer_holds(tmp_path):
    """A writer was given `<dir>/link/../hdb`, link being a symlink to somewhere deeper: q folds
    the `..` lexically, so its lock is `<dir>/hdb.write.lock`. The OS would walk out of the link's
    target, which is where the pre-check used to look."""
    deep = tmp_path / "sub" / "deep"
    deep.mkdir(parents=True)
    (tmp_path / "link").symlink_to(deep)
    lock = tmp_path / "hdb.write.lock"
    lock.mkdir()
    (lock / "owner").write_text('{"host": "nowhere", "pid": 1}')
    held = offline.live_holders(tmp_path / "link" / ".." / "hdb")
    assert held and str(lock) in held[0]
