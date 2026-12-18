"""sort.csv comes back byte for byte whatever order its attachments leave in (#3516)."""

from __future__ import annotations

import itertools

import pytest

from uqs.attach import sort_file

START = b"tabname,att,column,sort\ndefault,p,sym,1"
ROWS = [("p", "sym", True)]


@pytest.mark.parametrize("order", list(itertools.permutations(["ta", "tb", "tc"])))
def test_the_line_ending_an_attachment_added_goes_with_the_last_one_out(tmp_path, order):
    f, bk = tmp_path / "sort.csv", tmp_path / "state" / "a" / "backups"
    f.write_bytes(START)
    posts = {}
    for t in ("ta", "tb", "tc"):
        posts[t] = sort_file.add(f, sort_file.read(f).sha, t, ROWS, bk)
    for t in order:
        sort_file.remove(posts[t], t, bk)
    assert f.read_bytes() == START


def test_a_file_that_ended_with_a_newline_keeps_it(tmp_path):
    f, bk = tmp_path / "sort.csv", tmp_path / "state" / "a" / "backups"
    f.write_bytes(START + b"\n")
    a = sort_file.add(f, sort_file.read(f).sha, "ta", ROWS, bk)
    b = sort_file.add(f, sort_file.read(f).sha, "tb", ROWS, bk)
    sort_file.remove(a, "ta", bk)
    sort_file.remove(b, "tb", bk)
    assert f.read_bytes() == START + b"\n"


def test_a_run_with_no_separator_record_leaves_the_line_ending_alone(tmp_path):
    f, bk = tmp_path / "sort.csv", tmp_path / "state" / "a" / "backups"
    f.write_bytes(START)
    post = sort_file.add(f, sort_file.read(f).sha, "ta", ROWS, bk)
    sort_file._record_path(f, bk).unlink()
    sort_file.remove(post, "ta", bk)
    assert f.read_bytes() == START + b"\n"


def test_a_symlinked_spelling_of_the_file_shares_its_separator_record(tmp_path):
    """AT6: the record is keyed by the file, not by how an attachment spells its path."""
    real = tmp_path / "cfg" / "sort.csv"
    real.parent.mkdir()
    real.write_bytes(START)
    (tmp_path / "linkcfg").symlink_to(real.parent)
    alias = tmp_path / "linkcfg" / "sort.csv"
    a_bk, b_bk = tmp_path / "state" / "a" / "backups", tmp_path / "state" / "b" / "backups"
    a = sort_file.add(real, sort_file.read(real).sha, "ta", ROWS, a_bk)
    b = sort_file.add(alias, sort_file.read(alias).sha, "tb", ROWS, b_bk)
    sort_file.remove(a, "ta", a_bk)
    assert sort_file.removal_problems(b, "tb") == []
    sort_file.remove(b, "tb", b_bk)
    assert real.read_bytes() == START
