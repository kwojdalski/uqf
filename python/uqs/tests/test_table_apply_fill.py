"""`uqs table apply`'s fill step with nothing stood in: the real write lock, the real fill.q.

The lock is taken for this process, so the filler has to adopt that hold (`holder=`) rather than
wait on a root its own parent holds - which a mocked fill never notices."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

from uqs.cli.table import apply as table_apply
from uqs.interpreter import q_interpreter
from uqs.paths import UqsPaths

ROOT = Path(__file__).resolve().parents[3]

SCHEMA = "book:([] time:`timestamp$(); sym:`symbol$(); px:`float$(); venue:`symbol$())\n"

BUILD = """\
root:hsym `$.z.x 0;
(` sv .Q.par[root;2026.01.01;`book],`) set .Q.en[root;([] time:2#.z.p; sym:`EUR`USD; px:1 2f)];
d2:([] time:1#.z.p; sym:enlist `EUR; px:enlist 3f; venue:enlist `LMAX);
(` sv .Q.par[root;2026.01.02;`book],`) set .Q.en[root;d2];
exit 0
"""


@pytest.mark.needs_kx_os
def test_fill_runs_under_the_apply_lock(tmp_path: Path) -> None:
    q = q_interpreter()
    if q is None:
        pytest.skip("no q interpreter (QCMD)")
    paths = UqsPaths(
        repo_root=ROOT,
        torqhome=tmp_path / "lib" / "torq",
        torqapphome=tmp_path / "lib" / "torq-finance-starter-pack",
        torqdata=tmp_path / "output" / "uqs-uqf",
        scripts_dir=ROOT / "scripts",
        orchestrator_dir=tmp_path / "python" / "uqs",
    )
    paths.hdb_dir.mkdir(parents=True)
    paths.generated_schema.parent.mkdir(parents=True, exist_ok=True)
    paths.generated_schema.write_text(SCHEMA)
    (tmp_path / "build.q").write_text(BUILD)
    subprocess.run(
        [str(q), str(tmp_path / "build.q"), str(paths.hdb_dir), "-q"],
        stdin=subprocess.DEVNULL,
        check=True,
        timeout=60,
    )
    assert table_apply._fill(paths) is True
    assert (paths.hdb_dir / "2026.01.01" / "book" / "venue").exists()
