"""schema_file.q run for real (the attach tests answer it with a fake): what it says is
writable, and what a cut says when it cannot write beside the file."""

from __future__ import annotations

import hashlib
import json
import os
import stat
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[3]
SCHEMA_Q = ROOT / "python" / "uqs" / "src" / "uqs" / "attach" / "q" / "schema_file.q"
BLOCK = "/ BEGIN uqs-attach b1 tok1\nt:([] a:`long$())\n/ END uqs-attach b1\n"

pytestmark = pytest.mark.skipif(os.geteuid() == 0, reason="root can write anywhere")


@pytest.fixture(params=["kdbx", "peachq"])
def q(request, monkeypatch) -> Path:
    binary = Path(request.getfixturevalue(request.param))
    if request.param == "kdbx":
        monkeypatch.setenv("QHOME", str(Path.home() / ".kx"))
    return binary


def ask(q: Path, tmp: Path, schema: Path, req: dict) -> dict:
    script = tmp / "run.q"
    script.write_text(
        f'f:value "\\n" sv read0 hsym `$"{SCHEMA_Q}";\n'
        f'.proc.params:enlist[`schemafile]!enlist enlist "{schema}";\n'
        f'-1 f "{json.dumps(json.dumps(req))[1:-1]}";\n'
        "exit 0\n"
    )
    out = subprocess.run(
        [str(q), str(script), "-q"], capture_output=True, text=True, timeout=120,
        stdin=subprocess.DEVNULL, check=False, cwd=tmp,
    )  # fmt: skip
    assert out.returncode == 0, out.stdout + out.stderr
    return json.loads(next(ln for ln in out.stdout.splitlines() if ln.startswith("{")))


def test_a_file_in_a_directory_that_takes_no_new_file_is_not_writable(q, tmp_path):
    """The cut writes its backup and its copy beside the file: a file the user may append to,
    in a directory it may not write, cannot be changed back."""
    d = tmp_path / "ro"
    d.mkdir()
    schema = d / "schema.q"
    schema.write_text("x:1\n")
    try:
        d.chmod(stat.S_IRUSR | stat.S_IXUSR)
        assert ask(q, tmp_path, schema, {"action": "read"})["writable"] is False
    finally:
        d.chmod(stat.S_IRWXU)
    assert ask(q, tmp_path, schema, {"action": "read"})["writable"] is True
    assert not (d / "schema.q.uqs-attach.tmp").exists(), "the probe leaves nothing behind"


def test_a_cut_that_cannot_write_its_backup_says_nothing_was_changed(q, tmp_path):
    d = tmp_path / "ro"
    d.mkdir()
    schema = d / "schema.q"
    base = "x:1\n"
    schema.write_text(base + BLOCK)
    md5 = hashlib.md5(schema.read_bytes(), usedforsecurity=False).hexdigest()
    cut = {"action": "cut", "expect": md5, "block": "b1", "token": "tok1",
           "start": len(base), "end": len(base + BLOCK), "trim": False}  # fmt: skip
    try:
        d.chmod(stat.S_IRUSR | stat.S_IXUSR)
        r = ask(q, tmp_path, schema, cut)
    finally:
        d.chmod(stat.S_IRWXU)
    assert r["status"] == "failed", r
    assert "the backup could not be written" in r["detail"] and "nothing was changed" in r["detail"]
    assert "the old bytes are in" not in r["detail"], "no backup exists to point at"
    assert schema.read_text() == base + BLOCK


def test_a_cut_with_bytes_replaces_the_block_where_it_stands(q, tmp_path):
    """One request holds the old block out and the new one in (a cut and an append left a
    file with neither in between); anything but one whole block of that name is refused."""
    schema, new = tmp_path / "schema.q", BLOCK.replace("a:`long$()", "a:`long$();b:`float$()")
    base, after = "x:1\n", "/ BEGIN uqs-attach b2 tok2\ny:2\n/ END uqs-attach b2"  # no newline
    schema.write_text(base + BLOCK + after)
    md5 = hashlib.md5(schema.read_bytes(), usedforsecurity=False).hexdigest()
    cut = {"action": "cut", "expect": md5, "block": "b1", "token": "tok1",
           "start": len(base), "end": len(base + BLOCK), "trim": False}  # fmt: skip
    for bad in ("", new[:-1], new + "z:1\n", new.replace("tok1", "tok9"), new + new):
        r = ask(q, tmp_path, schema, cut | {"bytes": bad.encode().hex()})
        assert (r["status"], r["detail"]) == ("refused", "not exactly one whole uqs-attach block")
        assert schema.read_text() == base + BLOCK + after
    r = ask(q, tmp_path, schema, cut | {"bytes": new.encode().hex()})
    assert r["status"] == "cut", r
    assert schema.read_text() == base + new + after
    assert sorted(f.name for f in tmp_path.glob("schema.q*")) == ["schema.q"]
