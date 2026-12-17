"""The HDB scripts run from a tree whose path holds a space (#3392, OPSSCR3-8).

q's `\\l` refuses a path holding a space ('nyi on KDB-X). OPSSCR-3 routed the
declaration loads through each script's load_file; the loads built from the
script's own path (`.z.f`) or the TorQ home still went to `\\l` directly, so
`uqs data check` (sort order), `check --apply`'s migration and
`compress --report` failed from a checkout under such a directory.
"""

from __future__ import annotations

import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[3]


@pytest.fixture
def spaced(tmp_path: Path) -> Path:
    """A copy of what the HDB scripts load, under a directory with a space."""
    tree = tmp_path / "tree with space"
    for part in (
        "scripts/hdb",
        "src/etl",
        "src/foundation",
        "lib/kx-dbmaint",
        "lib/torq/code/common",
    ):
        shutil.copytree(ROOT / part, tree / part)
    return tree


def _run(q_binary, *args: Path | str, cwd: Path) -> str:
    q, env = q_binary
    r = subprocess.run(
        [q, *(str(a) for a in args), "-q"],
        capture_output=True, text=True, env=env, cwd=cwd, check=False, timeout=120,
    )  # fmt: skip
    return r.stdout + r.stderr


def test_the_sort_order_report_loads_its_library_from_a_spaced_tree(spaced, tmp_path, q_binary):
    (tmp_path / "hdb").mkdir()
    (tmp_path / "parts.txt").write_text("")
    out = _run(q_binary, spaced / "scripts/hdb/sort_order.q", tmp_path / "hdb",
               tmp_path / "parts.txt", cwd=tmp_path)  # fmt: skip
    assert "nyi" not in out and out.rstrip().endswith("DONE"), out


@pytest.mark.needs_kx_os
def test_the_migration_loads_src_etl_from_a_spaced_tree(spaced, tmp_path, q_binary):
    (tmp_path / "hdb").mkdir()
    (tmp_path / "schema.q").write_text("trade:([] time:`timestamp$(); sym:`symbol$())\n")
    q, env = q_binary
    status = tmp_path / "status"
    status.mkdir()
    q_env = (q, {**env, "UQF_STATUS_DIR": str(status)})
    out = _run(q_env, spaced / "scripts/hdb/fill.q", "hdb", "schema.q", "migrate", cwd=tmp_path)
    assert "nyi" not in out and "nothing to do" in out, out


def test_the_compression_report_loads_torq_from_a_spaced_home(spaced, tmp_path, q_binary):
    (tmp_path / "hdb").mkdir()
    out = _run(q_binary, "scripts/hdb/compression_report.q", tmp_path / "hdb", "-", "5",
               spaced / "lib/torq", cwd=ROOT)  # fmt: skip
    assert "nyi" not in out and out.rstrip().endswith("DONE"), out
