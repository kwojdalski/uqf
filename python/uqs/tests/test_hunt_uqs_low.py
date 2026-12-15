"""UQS-9 to UQS-13 and UQS2-4 to UQS2-7: boundary values the hunt of #3540 ran."""

from __future__ import annotations

import io
import tarfile

import pytest

from uqs.attach.service import parse_discovery
from uqs.cli.data.compress_plan import _size as compress_size
from uqs.cli.fleet.cleanup import _human_bytes
from uqs.deploy import config_values
from uqs.deploy.artifact import ReleaseError, checked_archive
from uqs.deploy.overrides import _size
from uqs.deploy.target_file import parse_value
from uqs.model.q_source import code_lines, strip_q_comments
from uqs.paths import UqsError
from uqs.stack import bundle_blocks
from uqs.stack.startup import parse_kdb_timestamp


def test_a_float_inside_a_list_or_table_stays_text():
    assert parse_value("[1.10]") == "[1.10]"
    assert parse_value("{a = 1.10}") == "{a = 1.10}"
    assert parse_value("[1, 2]") == [1, 2]


def test_a_superscript_port_is_refused_by_name():
    with pytest.raises(UqsError, match="--discovery must be HOST:PORT"):
        parse_discovery("h:²")


@pytest.mark.parametrize("text", ["2026.09.24D08:12:33.12x", "2026.09.24D08:12:33.-5"])
def test_a_timestamp_with_a_bad_fraction_is_none(text):
    assert parse_kdb_timestamp(text) is None


def test_a_port_below_one_says_higher():
    from uqs.stack.placeholders import PortOutOfRange, resolve_process_config

    row = {"procname": "p", "port": "{KDBBASEPORT}+1"}
    with pytest.raises(PortOutOfRange, match="choose a higher --base-port"):
        resolve_process_config(row, {"KDBBASEPORT": "-5"})


@pytest.mark.parametrize(
    ("fn", "n", "text"),
    [
        (_size, 1023.96 * 1024, "1.0 MiB"),
        (_human_bytes, int(1023.96 * 1024), "1.0M"),
        (compress_size, 1023.96 * 1024, "1.0 MB"),
    ],
)
def test_just_under_a_unit_boundary_rolls_to_the_next_unit(fn, n, text):
    assert fn(n) == text


def test_a_form_feed_or_line_separator_outside_a_block_is_kept():
    text = "a\n/ b\x0cc\n/ b c\nd\n"
    assert bundle_blocks.with_block(text, "x", [], "f") == text
    assert [n for n, _ in code_lines(text)] == [1, 2, 3, 4]
    assert "c" not in strip_q_comments(text)


def test_dest_dot_is_refused_like_root():
    with pytest.raises(ValueError, match="absolute path"):
        config_values.absolute("--dest", "/.")


@pytest.mark.parametrize("names", [["src/x.q", "src/./x.q"], ["src/./x.q", "src/x.q"]])
def test_two_spellings_of_one_member_are_refused(tmp_path, names):
    path = tmp_path / "a.tar.gz"
    with tarfile.open(path, "w:gz") as tar:
        for name in [*names, "m.json"]:
            info = tarfile.TarInfo(name)
            info.size = 1
            tar.addfile(info, io.BytesIO(b"x" if name != "m.json" else b"{"))
    with pytest.raises(ReleaseError, match="appears twice"):
        checked_archive(path, "m.json")
