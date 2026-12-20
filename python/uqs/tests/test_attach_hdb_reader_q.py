"""hdb_reader.q run for real: the reader compares the pin with its own directory on its own host."""

from __future__ import annotations

import json
import os
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[3]
READER_Q = ROOT / "python" / "uqs" / "src" / "uqs" / "attach" / "q" / "hdb_reader.q"


@pytest.fixture(params=["kdbx", "peachq"])
def q(request, monkeypatch) -> Path:
    binary = Path(request.getfixturevalue(request.param))
    if request.param == "kdbx":
        monkeypatch.setenv("QHOME", str(Path.home() / ".kx"))
    return binary


def ask(q: Path, tmp: Path, loaded: Path, req: dict, cwd: Path | None = None) -> dict:
    """What the lambda answers in a q that loaded the HDB at `loaded`, as a reader's would."""
    script = tmp / "rd.q"
    asked = json.dumps(json.dumps(req))[1:-1]
    script.write_text(
        f'system "l ",first .z.x;\nf:value "\\n" sv read0 hsym `$"{READER_Q}";\n'
        f'-1 f "{asked}";\nexit 0\n'
    )
    out = subprocess.run(
        [str(q), str(script), str(loaded), "-q"], capture_output=True, text=True, timeout=120,
        stdin=subprocess.DEVNULL, check=False, cwd=cwd or tmp,
        env={**os.environ, "PWD": str(cwd or tmp)},
    )  # fmt: skip
    assert out.returncode == 0, out.stdout + out.stderr
    return json.loads(next(ln for ln in out.stdout.splitlines() if ln.startswith("{")))


def test_a_reader_loaded_through_a_link_serves_the_pin_written_through_it(q, tmp_path):
    real = tmp_path / "real" / "hdb"
    real.mkdir(parents=True)
    build = tmp_path / "build.q"
    build.write_text(f'(hsym `$"{real}/sym") set `a`b;\nexit 0\n')  # a loadable database root
    subprocess.run([str(q), str(build), "-q"], check=True, stdin=subprocess.DEVNULL, timeout=60)
    (tmp_path / "link").symlink_to(tmp_path / "real")
    r = ask(q, tmp_path, tmp_path / "link" / "hdb", {"dir": str(tmp_path / "link" / "hdb")})
    assert Path(r["hdbdir"]).resolve() == real.resolve(), "the physical path, as q reports it"
    assert r["serves"] is True, r
    other = tmp_path / "other"
    other.mkdir()
    assert ask(q, tmp_path, tmp_path / "link" / "hdb", {"dir": str(other)})["serves"] is False
    assert (
        ask(q, tmp_path, tmp_path / "link" / "hdb", {"dir": str(tmp_path / "gone")})["serves"]
        is False
    )
    assert ask(q, tmp_path, tmp_path / "link" / "hdb", {})["serves"] is None, (
        "not asked, not answered"
    )


def test_a_reader_started_in_a_linked_directory_still_serves_its_physical_path(q, tmp_path):
    """`pwd` reports $PWD, the link the process was started from; the pin is `pwd -P`."""
    real = tmp_path / "real" / "hdb"
    real.mkdir(parents=True)
    build = tmp_path / "build.q"
    build.write_text(f'(hsym `$"{real}/sym") set `a`b;\nexit 0\n')
    subprocess.run([str(q), str(build), "-q"], check=True, stdin=subprocess.DEVNULL, timeout=60)
    (tmp_path / "link").symlink_to(tmp_path / "real")
    start = tmp_path / "link" / "hdb"
    for pin in (start, real):
        assert ask(q, tmp_path, Path("."), {"dir": str(pin)}, cwd=start)["serves"] is True, pin
