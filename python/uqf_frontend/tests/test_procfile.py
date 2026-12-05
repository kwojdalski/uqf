"""Reading and resolving TorQ's generated process.csv."""

from __future__ import annotations

import pytest

from uqf_frontend.procfile import DeclaredProcess, read, resolve_port

HEADER = "host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd\n"


def write_csv(tmp_path, *rows: str):
    p = tmp_path / "process.csv"
    p.write_text(HEADER + "".join(r + "\n" for r in rows))
    return p


@pytest.mark.parametrize(
    ("raw", "expected"),
    [
        ("{KDBBASEPORT}", 6050),
        ("{KDBBASEPORT}+1", 6051),
        ("{KDBBASEPORT}+31", 6081),
        ("{KDBBASEPORT}-2", 6048),
        ("7000", 7000),
        ("", None),
        ("{SOMETHING_ELSE}", None),
        ("{SOMETHING_ELSE}+1", None),
        ("garbage", None),
        ("{KDBBASEPORT}+notanumber", None),
    ],
)
def test_port_placeholder_resolution(raw, expected):
    assert resolve_port(raw, 6050) == expected


def test_an_unresolvable_port_returns_none_rather_than_raising():
    """One bad row must not make the whole fleet view unavailable."""
    assert resolve_port("!!!", 6050) is None


def test_rows_are_parsed_with_ports_resolved(tmp_path):
    path = write_csv(
        tmp_path,
        "localhost,{KDBBASEPORT}+1,discovery,discovery1,,1,0,,,x.q,1,,q",
        "localhost,{KDBBASEPORT}+31,metrics,crypto_markout1,,0,0,,,y.q,1,,q",
    )
    procs = read(path, 6050)
    assert [(p.procname, p.port, p.proctype) for p in procs] == [
        ("discovery1", 6051, "discovery"),
        ("crypto_markout1", 6081, "metrics"),
    ]


def test_startwithall_is_parsed(tmp_path):
    path = write_csv(
        tmp_path,
        "localhost,{KDBBASEPORT}+28,metrics,tap1,,1,0,,,x.q,0,,q",
        "localhost,{KDBBASEPORT}+1,metrics,cross1,,1,0,,,y.q,1,,q",
    )
    by_name = {p.procname: p for p in read(path, 6050)}
    assert by_name["tap1"].start_with_all is False
    assert by_name["cross1"].start_with_all is True


def test_rows_without_a_procname_are_skipped(tmp_path):
    path = write_csv(tmp_path, "localhost,{KDBBASEPORT},hdb,,,1,0,,,x.q,1,,q")
    assert read(path, 6050) == []


def test_the_process_type_has_one_name():
    """`group` repeated `proctype` under an access-policy word (#2232)."""
    p = DeclaredProcess("rdb1", "rdb", "localhost", 6052, True)
    assert p.proctype == "rdb"
    assert not hasattr(p, "group")


def test_a_missing_file_raises_with_the_path(tmp_path):
    with pytest.raises(FileNotFoundError, match="process.csv"):
        read(tmp_path / "nope.csv", 6050)


def test_the_real_generated_process_csv_parses(tmp_path):
    """Parse the file this repo actually generates, not just a fixture - a
    schema change upstream should fail here rather than in production.

    Generated here, into tmp_path, by the code a start writes it with - not
    read from a checkout's output/, which CI never has (#3205): a test that
    always skipped there proved nothing.
    """
    import dataclasses

    from uqs.paths import default_paths
    from uqs.stack import generated
    from uqs.stack.procs import effective_process_rows

    paths = dataclasses.replace(
        default_paths(), torqdata=tmp_path / "uqs", orchestrator_dir=tmp_path / "orchestrator"
    )
    paths.torqdata.mkdir(parents=True)
    generated.write_process_csv(paths, effective_process_rows(paths, "q"))
    procs = read(paths.generated_procs, 6050)
    assert len(procs) > 10
    assert all(p.procname for p in procs)
    assert {"metrics", "hdb"} <= {p.proctype for p in procs}
    assert all(p.port is not None for p in procs), "every generated row should resolve"
