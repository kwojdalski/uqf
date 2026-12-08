"""A forced writer spelled short once and in full once is refused, never resolved (ATTACH-19)."""

from __future__ import annotations

import pytest

from uqs.attach import backfill_remote, forced_spelling
from uqs.paths import UqsError

WRITERS = backfill_remote.WRITERS


def _ledger(attached, name, writer, *, forced=True):
    d = attached / name
    d.mkdir(parents=True)
    backfill_remote.note_writer(d, 4242, writer, forced=forced)
    return d


@pytest.mark.parametrize(
    ("before", "now"),
    [("kdb1.example.com:6055", "kdb1:6055"), ("kdb1:6055", "KDB1.Example.com.:6055")],
)
def test_a_short_and_a_full_spelling_of_one_writer_are_refused_naming_both(tmp_path, before, now):
    _ledger(tmp_path, "pb-uat-aaaaaaaaaaaa", before)
    host, port = backfill_remote.parse_writer(now)
    mine = tmp_path / "pb-uat-bbbbbbbbbbbb"
    with pytest.raises(UqsError, match=r"may be .*pass --writer"):
        forced_spelling.refuse_other_spelling(tmp_path, "pb-uat", host, port, mine, WRITERS)


@pytest.mark.parametrize(
    "now",
    [
        "kdb1.other.com:6055",  # two full names: two machines
        "kdb1:6056",  # another port
        "kdb2:6055",  # another host
        "10.0.0.1:6055",  # an address
    ],
)
def test_other_writers_pass(tmp_path, now):
    _ledger(tmp_path, "pb-uat-aaaaaaaaaaaa", "kdb1.example.com:6055")
    host, port = backfill_remote.parse_writer(now)
    mine = tmp_path / "pb-uat-bbbbbbbbbbbb"
    forced_spelling.refuse_other_spelling(tmp_path, "pb-uat", host, port, mine, WRITERS)


def test_only_this_attachments_forced_writers_count(tmp_path):
    _ledger(tmp_path, "pb-uat-ldn-aaaaaaaaaaaa", "kdb1.example.com:6055")  # another attachment
    _ledger(tmp_path, "pb-uat-cccccccccccc", "kdb1.example.com:6055", forced=False)  # checked
    mine = tmp_path / "pb-uat-bbbbbbbbbbbb"
    forced_spelling.refuse_other_spelling(tmp_path, "pb-uat", "kdb1", 6055, mine, WRITERS)


def test_the_runs_own_ledger_is_not_another_spelling(tmp_path):
    mine = _ledger(tmp_path, "pb-uat-bbbbbbbbbbbb", "kdb1.example.com:6055")
    forced_spelling.refuse_other_spelling(tmp_path, "pb-uat", "kdb1", 6055, mine, WRITERS)
