"""Files uqs did not write may hold a byte that is not UTF-8 (a latin-1 name): another stack's
process.csv, /proc, a mount table, a site's par.txt, a q log. A strict read raised
UnicodeDecodeError, which is no OSError, out of code meant to answer "not there" or "not mine"."""

from __future__ import annotations

import types
from pathlib import Path

from uqs import process_stop
from uqs.attach import evidence, facts
from uqs.stack import gateway_access, occupancy


def test_another_stacks_process_csv_with_a_latin1_byte_is_still_read(tmp_path):
    csv = tmp_path / "process.csv"
    csv.write_bytes(
        (
            "host,port,proctype,procname,extras\nlocalhost,{KDBBASEPORT}+2,rdb,rdb1,-c caf\xe9\n"
        ).encode("latin-1")
    )
    assert occupancy._port_in(csv, "rdb1", 7000) == 7002


def test_a_mount_table_with_a_latin1_mount_point_still_names_it(tmp_path, monkeypatch):
    mounts = tmp_path / "mounts"
    mounts.write_bytes(
        b"/dev/sda1 / ext4 rw 0 0\nnfs:/x /hdb nfs4 rw 0 0\n/dev/sdb1 /media/caf\xe9 vfat rw 0 0\n"
    )
    monkeypatch.setattr(facts, "MOUNTS", mounts)
    assert facts.filesystem_of(Path("/hdb/x")) == "nfs4"


def test_a_par_txt_naming_a_latin1_directory_keeps_the_name_as_the_path_it_is(tmp_path):
    (tmp_path / "par.txt").write_bytes("/data/caf\xe9\n".encode("latin-1"))
    segments = evidence._segments(tmp_path)
    assert segments[1] == Path(b"/data/caf\xe9".decode("utf-8", "surrogateescape"))
    paths = types.SimpleNamespace(hdb_dir=tmp_path)
    assert gateway_access.hdb_tables(paths) == set()  # ty: ignore[invalid-argument-type]


def test_a_proc_stat_whose_command_name_is_not_utf8_still_gives_the_start_mark(
    tmp_path, monkeypatch
):
    folder = tmp_path / "4242"
    folder.mkdir()
    fields = " ".join(["S"] + ["0"] * 18 + ["987654"] + ["0"] * 5)
    (folder / "stat").write_bytes(b"4242 (caf\xe9) " + fields.encode())
    monkeypatch.setattr(process_stop, "_PROC", tmp_path)
    assert process_stop.process_start_mark(4242) == "boot+987654"
