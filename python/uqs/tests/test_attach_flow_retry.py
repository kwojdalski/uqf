"""A failure between a file change and its journal or record write can be repeated."""

from __future__ import annotations

import os

import pytest
import test_attach_detach_logic as T
from test_attach_detach_logic import apply_, detach_, no_real_ports, world  # noqa: F401

from uqs.attach import manifest as M
from uqs.attach import sort_file as sf
from uqs.attach.manifest import Manifest

START = b"tabname,att,column,sort\ntrade,p,sym,1"
ROWS = [("p", "sym", True)]


def _file(tmp_path):
    f = tmp_path / "sort.csv"
    f.write_bytes(START)
    return f, tmp_path / "state"


def _readonly(root):
    os.chmod(root / "sort_separators", 0o500)  # the record cannot be written


def test_an_add_whose_record_cannot_be_written_leaves_the_file_alone(tmp_path):
    f, root = _file(tmp_path)
    (root / "sort_separators").mkdir(parents=True)
    _readonly(root)
    try:
        with pytest.raises(OSError):
            sf.add(f, sf.read(f).sha, "ta", ROWS, root / "a" / "backups")
        assert f.read_bytes() == START
    finally:
        os.chmod(root / "sort_separators", 0o700)
    post = sf.add(f, sf.read(f).sha, "ta", ROWS, root / "a" / "backups")  # the retry works
    sf.remove(post, "ta", root / "a" / "backups")
    assert f.read_bytes() == START


def test_an_add_whose_file_write_fails_puts_the_record_back(tmp_path, monkeypatch):
    f, root = _file(tmp_path)
    bk = root / "a" / "backups"

    def boom(*a, **kw):
        raise OSError("disk full")

    monkeypatch.setattr(sf, "replace_shared", boom)
    with pytest.raises(OSError):
        sf.add(f, sf.read(f).sha, "ta", ROWS, bk)
    assert not sf._record_path(f, bk).exists()
    monkeypatch.undo()
    post = sf.add(f, sf.read(f).sha, "ta", ROWS, bk)
    sf.remove(post, "ta", bk)
    assert f.read_bytes() == START


def test_a_remove_killed_between_the_file_and_the_record_is_finished_by_its_retry(tmp_path):
    f, root = _file(tmp_path)
    bk = root / "a" / "backups"
    post = sf.add(f, sf.read(f).sha, "ta", ROWS, bk)
    _readonly(root)
    try:
        with pytest.raises(OSError):
            sf.remove({**post, "removing": True}, "ta", bk)
    finally:
        os.chmod(root / "sort_separators", 0o700)
    assert f.read_bytes() == START, "the rows are out"
    sf.remove({**post, "removing": True}, "ta", bk)  # the retry finishes the record
    assert not sf._record_path(f, bk).exists()
    with pytest.raises(
        sf.AttachmentError, match="no longer in"
    ):  # an operator's edit still refuses
        sf.remove(post, "ta", bk)


def test_an_unblock_killed_after_the_cut_is_finished_by_its_retry(world, monkeypatch):  # noqa: F811
    fake, make, state, schema, log = world
    before = schema.read_bytes()
    att = make()
    apply_(att, fake, state)
    real = Manifest.finish

    def finish(self, op, status, *a, **k):
        if op.op == "schema_block" and status == M.REVERTED:
            raise KeyboardInterrupt("killed right after the cut")
        return real(self, op, status, *a, **k)

    monkeypatch.setattr(Manifest, "finish", finish)
    with pytest.raises(KeyboardInterrupt):
        detach_(att, fake, state)
    monkeypatch.setattr(Manifest, "finish", real)
    assert schema.read_bytes() == before
    assert T.detach_(att, fake, state).blockers == []
