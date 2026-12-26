"""The real IPC classes, KolaGateway and KolaFleet, against a live q process.

Every other frontend test runs through FakeGateway and FakeFleet, which is
right for testing the API layer - and means the two classes that actually
open connections sat at 68% and 72%, their error paths never run. What those
paths decide is what an operator sees: an unreachable gateway, a q error, the
EOD reload window and a timeout are four different messages with four
different next steps, told apart only by classifying q's error text.

The q process is plain q, not a TorQ gateway. For `route` it defines a
`.gw.syncexec` that simply evaluates the query list it receives - which is
enough to check the thing worth checking there: that the program crosses the
wire as a CHAR VECTOR q can `value`. kola maps a Python str to a symbol, and a
symbol at the head of the list makes `value` look for a variable named the
whole lambda; gateway.py sends bytes for that reason, and nothing tested it.
"""

from __future__ import annotations

from pathlib import Path
from typing import Any

import pytest

from uqf_frontend.config import Settings
from uqf_frontend.errors import GatewayReloading, GatewayUnavailable, QueryRejected, QueryTimedOut
from uqf_frontend.fleet import KolaFleet
from uqf_frontend.gateway import KolaGateway, _classify
from uqf_frontend.stack import Process

SERVER_SCRIPT = """
/ Stands in for TorQ's gateway entry point: evaluate the query list as given.
.gw.syncexec:{[query;tiers] value query};
/ How many connections have been opened, and a gateway restart as one
/ client sees it: every OTHER client's connection closed under it.
opens:0;
.z.po:{opens+:1};
drop_others:{[unused] h:(key .z.W) except .z.w; hclose each h; count h};
/ TorQ's queue, as lib/torq/code/processes/gateway.q's getqueue reads it, with
/ a text query, a getdata call and a routed program pending - the shapes a
/ client, the dataaccess API and this frontend's route() send (#3344).
.gw.queryqueue:([] queryid:1 2 3; time:3#2026.11.30D10:00; clienth:3#5i;
    query:("select from trades";
        (`.dataaccess.getdata;`tablename`starttime!(`trades;2026.11.30D10:00));
        (".uqf.browse";`trades;`sym));
    servertype:3#enlist `rdb`hdb; submittime:0N 2026.11.30D10:00 0Np; returntime:3#0Np);
.gw.getqueue:{select queryid,time,clienth,query,servertype,
    status:?[null submittime;`pending;`running],submittime
    from .gw.queryqueue where null returntime};
"""


@pytest.fixture(scope="module")
def q_port(start_q, tmp_path_factory) -> Any:
    script = tmp_path_factory.mktemp("gw") / "gateway.q"
    script.write_text(SERVER_SCRIPT)
    with start_q(str(script)) as port:
        yield port


# --------------------------------------------------------------- KolaGateway


def test_call_evaluates_a_program_with_arguments(q_port):
    assert KolaGateway(Settings(port=q_port)).call("{x+y}", 2, 3) == 5


def test_route_sends_the_program_as_something_q_can_value(q_port):
    """The bytes-not-str rule. Sent as a str, the lambda would arrive as a
    symbol and `value` would look for a variable with that name."""
    out = KolaGateway(Settings(port=q_port)).route("{[a;b] a*b}", (6, 7), ["rdb"])
    assert out == 42


def test_route_sends_an_argument_less_program_as_a_plain_expression(q_port):
    """`value` of a one-item list throws 'length on KDB-X (PeachQ accepts it),
    which took /catalog and every /query down on the stack's default
    interpreter: the SCHEMA program has no argument, so it goes as the bare
    char vector, not as `enlist` of it."""
    assert KolaGateway(Settings(port=q_port)).route("1+41", (), ["rdb"]) == 42


def test_an_unreachable_gateway_is_unavailable_not_rejected(q_port, unused_port):
    """Nothing is listening, so the query was never judged. Reporting it as
    rejected would send the operator to debug a query that is fine."""
    with pytest.raises(GatewayUnavailable, match="not reachable"):
        KolaGateway(Settings(port=unused_port)).call("1")


def test_the_queue_reads_while_parameterised_queries_are_pending(q_port):
    """A getdata call or a routed program in the queue is a general list,
    which kola cannot decode in a column: the Queue view failed exactly while
    queries were pending (#3344). Each query reads as text."""
    from uqf_frontend import ops
    from uqf_frontend.routes.common import _rows

    rows = _rows(KolaGateway(Settings(port=q_port)).call(ops.QUEUE))
    assert [r["queryid"] for r in rows] == [1, 2, 3]
    assert rows[0]["query"] == "select from trades"
    assert rows[1]["query"].startswith("(`.dataaccess.getdata;")
    assert ".uqf.browse" in rows[2]["query"]
    assert [r["status"] for r in rows] == ["pending", "running", "pending"]


def test_an_answer_kola_cannot_decode_is_not_a_rejection(q_port):
    """kola refusing q's answer is not q refusing the query: a 502 the view
    keeps polling through, not a 400 that stops it (#3344)."""
    from uqf_frontend.errors import GatewayAnswerUnreadable

    with pytest.raises(GatewayAnswerUnreadable, match="could not be decoded") as raised:
        KolaGateway(Settings(port=q_port)).call("([] q:(1;`a))")
    assert raised.value.status_code == 502 and raised.value.transient


def test_a_q_error_is_a_rejection_that_carries_q_s_message(q_port):
    with pytest.raises(QueryRejected, match="nope"):
        KolaGateway(Settings(port=q_port)).call("{'`nope}", 1)


def test_a_failing_call_does_not_leak_its_connection(q_port):
    """A failed call's handle is discarded, never returned to the pool - and
    it must be disconnected too, or the licence's connection cap is reached
    one error at a time."""
    gw = KolaGateway(Settings(port=q_port))
    for _ in range(20):
        with pytest.raises(QueryRejected):
            gw.call("{'`nope}", 1)
    assert gw.call("{x}", 1) == 1


def test_requests_reuse_a_connection_rather_than_opening_one_each(q_port):
    """#635: connect-per-call opened 72-84 connections a minute for two tabs
    on the Ops views. Ten calls now open none beyond the first."""
    gw = KolaGateway(Settings(port=q_port))
    before = gw.call("{opens}", 0)
    for i in range(10):
        gw.call("{x}", i)
    assert gw.call("{opens}", 0) == before


def test_a_connection_the_gateway_drops_is_reopened_by_the_next_request(q_port):
    """The acceptance case, against a real q: the server closes the pooled
    connection. The request that finds it dead fails as transient - the
    browser keeps polling - and the next one reconnects."""
    gw = KolaGateway(Settings(port=q_port))
    gw.call("{x}", 1)
    # a bare handle: a client's own is inside the budget, and may close gw's idle one for room
    KolaGateway(Settings(port=q_port))._kola_connect().sync("{drop_others x}", 0)
    with pytest.raises(GatewayUnavailable):
        gw.call("{x}", 2)
    assert gw.call("{x}", 3) == 3


BROWSE_Q = Path(__file__).resolve().parents[3] / "scripts" / "torqcode" / "gateway" / "browse.q"


@pytest.fixture(scope="module")
def browse_port(start_q, tmp_path_factory) -> Any:
    script = tmp_path_factory.mktemp("browse") / "browse.q"
    # Stand-ins for what a TorQ gateway gives .uqf.browse: a policy capping a
    # read at 3 rows, and a getdata that returns as many rows as it is asked.
    stand_ins = (
        "\n.checkinputs.querypolicyfor:{[t] `maxrange`maxrows!(1D;3)};"
        "\n.dataaccess.getdata:{[req] ([] n:til req`sublist)};\n"
    )
    script.write_text(BROWSE_Q.read_text() + stand_ins)
    with start_q(str(script)) as port:
        yield port


def test_a_guid_filter_value_reaches_q_as_a_guid(browse_port):
    """#1042: kola refuses a uuid.UUID and sends a str as a symbol, which a
    guid column rejects with 'type. coerce sends bytes; over a real kola
    connection they must come out of .uqf.browse's filter as guids - for eq a
    guid atom, for `in` a guid vector."""
    from uqf_frontend.catalog import QType
    from uqf_frontend.queries import coerce

    one = coerce("8c6b8b64-6815-6084-0a3e-178401251b68", QType.GUID, "run_id", as_list=False)
    many = coerce(
        ["8c6b8b64-6815-6084-0a3e-178401251b68", "11111111-2222-3333-4444-555555555555"],
        QType.GUID,
        "run_id",
        as_list=True,
    )
    gw = KolaGateway(Settings(port=browse_port))
    types = gw.call("{[o;v] {type last x} each .uqf.browse_pair'[o;v]}", ["eq", "in"], [one, many])
    assert list(types) == [-2, 2]


#: A timespan column as a table holds it, and a where clause built from one
#: .uqf.browse_pair - the filter getdata would apply.
SPAN_FILTER = """{[o;v]
    t:([] s:"n"$1000 1234 1500 1999 2000);
    p:.uqf.browse_pair[o;v];
    exec "j"$s from ?[t;enlist (p 0;`s;p 1);0b;()]}"""


@pytest.mark.parametrize(
    ("op", "value", "matched"),
    [
        ("eq", 1234, [1234]),
        ("lt", 1500, [1000, 1234]),
        ("ge", 1500, [1500, 1999, 2000]),
        ("in", [1234, 1999], [1234, 1999]),
    ],
)
def test_a_timespan_filter_reaches_q_to_the_nanosecond(browse_port, op, value, matched):
    """#1329: a timespan filter went to q as a timedelta, rounded to the
    microsecond - `eq 1234` asked for 1000 ns and matched nothing, `lt 1500`
    asked for < 2000 - and since #1317 it was refused instead. It now crosses
    kola as nanoseconds, and .uqf.browse compares with the column exactly."""
    from uqf_frontend.catalog import QType
    from uqf_frontend.queries import coerce

    v = coerce(value, QType.TIMESPAN, "s", as_list=op == "in")
    gw = KolaGateway(Settings(port=browse_port))
    assert list(gw.call(SPAN_FILTER, op, v)) == matched


#: A `.z.p`-stamped column, and a where clause built from one
#: .uqf.browse_pair - the filter getdata would apply.
STAMP_FILTER = """{[o;v]
    t:([] p:2026.10.14D10:00:00.000001 + 0 1234 1999 2000);
    p:.uqf.browse_pair[o;v];
    exec "j"$p-2026.10.14D10:00:00.000001 from ?[t;enlist (p 0;`p;p 1);0b;()]}"""


@pytest.mark.parametrize(
    ("op", "value", "matched"),
    [
        ("eq", "2026-10-14T10:00:00.000002234Z", [1234]),
        ("lt", "2026-10-14T12:00:00.000002999+02:00", [0, 1234]),
        ("ge", "2026-10-14T10:00:00.000002999Z", [1999, 2000]),
        ("in", ["2026-10-14T10:00:00.000002234Z", "2026-10-14T10:00:00.000002999Z"], [1234, 1999]),
    ],
)
def test_a_timestamp_filter_reaches_q_to_the_nanosecond(browse_port, op, value, matched):
    """#1371: a timestamp filter went to q as a datetime, which stops at the
    microsecond, and since #1317 a finer one was refused - so the time the
    Desk showed for a `.z.p`-stamped row could not be asked for. It now
    crosses kola as nanoseconds, and .uqf.browse compares with the column
    exactly."""
    from uqf_frontend.catalog import QType
    from uqf_frontend.queries import coerce

    v = coerce(value, QType.TIMESTAMP, "p", as_list=op == "in")
    gw = KolaGateway(Settings(port=browse_port))
    assert list(gw.call(STAMP_FILTER, op, v)) == matched


def test_a_timestamp_bound_sets_the_read_window_to_the_nanosecond(browse_port):
    """The `time` filters also bound getdata's window (browse_window), which
    a one-item timestamp vector must not turn into a vector."""
    from uqf_frontend.catalog import QType
    from uqf_frontend.queries import coerce

    lo = coerce("2026-10-14T10:00:00.000001234Z", QType.TIMESTAMP, "time", as_list=False)
    hi = coerce("2026-10-14T10:00:00.000001999Z", QType.TIMESTAMP, "time", as_list=False)
    gw = KolaGateway(Settings(port=browse_port))
    window = gw.call("{[a;b] .Q.s1 .uqf.browse_window[`time`time;`ge`lt;(a;b);1D;.z.p]}", lo, hi)
    assert window == "2026.10.14D10:00:00.000001234 2026.10.14D10:00:00.000001999"


def test_a_timestamp_reaches_the_browser_to_the_nanosecond(browse_port):
    """#1371: through real kola and _rows, two `.z.p` stamps 765 ns apart
    stay apart, and 0Wp/-0Wp go as infinities rather than as the dates of
    2262 and 1707 their bit patterns spell."""
    from uqf_frontend.routes.common import _rows

    gw = KolaGateway(Settings(port=browse_port))
    got = gw.call(
        "{[unused] ([] p:2026.10.14D10:00:00.000001234 2026.10.14D10:00:00.000001999,"
        '("p"$0W -0W),0Np)}',
        0,
    )
    assert _rows(got) == [
        {"p": "2026-10-14T10:00:00.000001234Z"},
        {"p": "2026-10-14T10:00:00.000001999Z"},
        {"p": "inf"},
        {"p": "-inf"},
        {"p": None},
    ]


def test_infinities_reach_the_browser_as_infinities_not_nulls(browse_port):
    """#1330: kola turns a long's 0W into null, and pydantic writes a float's
    inf as null, so an infinite level showed as a missing one. Through
    .uqf.browse_infinite and _rows each comes out as INFINITY, signed, and a
    null stays null."""
    from uqf_frontend.routes.common import _rows

    gw = KolaGateway(Settings(port=browse_port))
    got = gw.call(
        '{[unused] .uqf.browse_infinite ([] l:1 0W -0W 0N; f:1.5 0w -0w 0n; s:"n"$5 0W -0W 0N)}',
        0,
    )
    assert _rows(got) == [
        {"l": 1.0, "f": 1.5, "s": 5},
        {"l": "inf", "f": "inf", "s": "inf"},
        {"l": "-inf", "f": "-inf", "s": "-inf"},
        {"l": None, "f": None, "s": None},
    ]


def test_a_time_past_a_day_and_a_non_utf8_string_reach_the_browser_without_killing_it(browse_port):
    """kola clamps a Time to one day (25:00 showed as inf) and aborts the whole process on a
    byte that is not UTF-8: both go through .uqf.browse_infinite in a form it reads."""
    from uqf_frontend.routes.common import _rows

    gw = KolaGateway(Settings(port=browse_port))
    got = gw.call(
        r"{[unused] .uqf.browse_infinite ([] t:(09:00:00.000;25:00:00.000;-0Wt);"
        r' s:("\377a";"ok";""))}',
        0,
    )
    gw.close()
    assert _rows(got) == [
        {"t": 32400 * 10**9, "s": "\ufffda"},
        {"t": 90000 * 10**9, "s": "ok"},
        {"t": "-inf", "s": ""},
    ]


def test_a_symbol_first_list_column_is_refused_not_fatal_to_the_server(browse_port):
    """kola aborts its whole process on a column whose first cell is a symbol vector and a
    later one is not (a symbol atom): the Desk read goes through .uqf.browse_infinite, which
    makes it an answer kola refuses, and the process is still here to be asked again."""
    from uqf_frontend.errors import GatewayAnswerUnreadable

    gw = KolaGateway(Settings(port=browse_port))
    with pytest.raises(GatewayAnswerUnreadable):
        gw.call(r"{[unused] .uqf.browse_infinite ([] b:(`x`y;`z))}", 0)
    assert gw.call("{[unused] 1+1}", 0) == 2
    gw.close()


GUID_TEXT = "8c6b8b64-6815-6084-0a3e-178401251b68"


def test_a_guid_reaches_the_browser_as_its_text_and_goes_back_as_a_filter(browse_port):
    """#2036: kola hands a guid column over as 16 raw bytes. A real one failed
    JSON serialisation (a 500 for the whole response), and 0Ng went as 16 NUL
    characters. Now a guid goes as its canonical text - the form a filter
    takes back - and 0Ng as null."""
    from uqf_frontend.catalog import QType
    from uqf_frontend.queries import coerce
    from uqf_frontend.routes.common import _rows

    gw = KolaGateway(Settings(port=browse_port))
    got = gw.call(f'{{[unused] ([] g:("G"$"{GUID_TEXT}"),0Ng)}}', 0)
    rows = _rows(got)
    assert rows == [{"g": GUID_TEXT}, {"g": None}]
    back = coerce(rows[0]["g"], QType.GUID, "g", as_list=False)
    matched = gw.call(f'{{[v] p:.uqf.browse_pair[`eq;v]; p[1]~"G"$"{GUID_TEXT}"}}', back)
    assert matched is True


def test_a_guid_column_through_query_is_not_a_500(browse_port):
    from fastapi.testclient import TestClient

    from uqf_frontend import queries
    from uqf_frontend.app import create_app
    from uqf_frontend.gateway import FakeGateway

    frame = KolaGateway(Settings(port=browse_port)).call(
        f'{{[unused] ([] time:2#.z.p; g:("G"$"{GUID_TEXT}"),0Ng)}}', 0
    )
    gw = FakeGateway({queries.BROWSE: frame})
    client = TestClient(create_app(gw, Settings()), raise_server_exceptions=False)
    resp = client.post("/query", json={"table": "trades", "tier": "rdb"})
    assert resp.status_code == 200, resp.text
    assert [r["g"] for r in resp.json()["rows"]] == [GUID_TEXT, None]


def test_a_time_reaches_the_browser_in_the_form_its_filter_takes(browse_port):
    """#2037: a time went as "10:00:00.123000", six digits both filters refuse,
    and 0Wt as the clock time 23:59:59.999999. Now HH:MM:SS.fff, and 0Wt as
    INFINITY. (-0Wt reaches Python as 00:00:00, which kola makes of midnight
    too: it cannot be told apart here.)"""
    from uqf_frontend.catalog import QType
    from uqf_frontend.queries import coerce
    from uqf_frontend.routes.common import _rows

    gw = KolaGateway(Settings(port=browse_port))
    got = gw.call('{[unused] ([] t:"t"$(36000123;0;86399999;0W;0N))}', 0)
    rows = _rows(got)
    assert rows == [
        {"t": "10:00:00.123"},
        {"t": "00:00:00.000"},
        {"t": "23:59:59.999"},
        {"t": "inf"},
        {"t": None},
    ]
    for row in rows[:3]:
        coerce(row["t"], QType.TIME, "t", as_list=False)  # accepted back as a filter


def test_a_date_infinity_is_infinity_not_a_500(browse_port):
    """#2037: 0Wd made polars panic inside to_dicts, a BaseException, and
    /query answered 500."""
    import datetime as dt

    from uqf_frontend.routes.common import _rows

    gw = KolaGateway(Settings(port=browse_port))
    got = gw.call("{[unused] ([] d:(2026.01.01;0Wd;-0Wd;0Nd))}", 0)
    assert _rows(got) == [
        {"d": dt.date(2026, 1, 1)},
        {"d": "inf"},
        {"d": "-inf"},
        {"d": None},
    ]


def test_browse_brings_back_the_cap_the_policy_set(browse_port):
    """#1255: over a real kola connection .uqf.browse's answer is the rows
    and the cap it read under - the policy's 3, not the 50 asked for - so
    /query can tell a policy cut from a complete result."""
    gw = KolaGateway(Settings(port=browse_port, data_user="browser", data_passwd="pw"))
    read = gw.browse("t", [], [], [], 50, ["rdb"])
    assert (read.cap, len(read.rows)) == (3, 3)


@pytest.mark.parametrize(
    ("text", "kind"),
    [
        ("stop: query timeout", QueryTimedOut),
        ("request timed out", QueryTimedOut),
        ("error: unable to query multiple servers during eod reload", GatewayReloading),
        ("error: query did not return prior to eod reload", GatewayReloading),
        ("service not available", QueryRejected),
        ("type", QueryRejected),
        ("error: query has exceeded specified timeout value", QueryTimedOut),
        # a name or message that merely contains "timeout" is not the timeout firing (Y02)
        ('Internal Server Error - "timeouts"', QueryRejected),
        ("no timeout configured for this source", QueryRejected),
    ],
)
def test_q_error_text_is_classified_into_what_the_operator_does_next(text, kind):
    """A reload is transient and retried, a timeout says the query is
    too heavy, anything else is the query's own fault."""
    assert isinstance(_classify(Exception(text)), kind)


def test_classification_ignores_case():
    assert isinstance(_classify(Exception("QUERY TIMEOUT")), QueryTimedOut)


# ----------------------------------------------------------------- KolaFleet


def _fleet(q_port: int, *extra: Process) -> KolaFleet:
    return KolaFleet(Settings(processes=(Process("rdb1", "localhost", q_port), *extra)))


def test_one_reaches_a_configured_process(q_port):
    r = _fleet(q_port).one("rdb1", "{x*2}", 21)
    assert (r.ok, r.value, r.process) == (True, 42, "rdb1")


def test_one_reports_an_unconfigured_name_rather_than_guessing_an_address(q_port):
    r = _fleet(q_port).one("typo1", "{x}", 1)
    assert not r.ok
    assert r.error == "not a configured process"


def test_one_down_process_does_not_blank_the_fan_out(q_port, unused_port):
    """The module's design rule. Nine processes and a named tenth is useful;
    an empty view because one is down is not."""
    fleet = _fleet(q_port, Process("hdb1", "localhost", unused_port))
    results = {r.process: r for r in fleet.per_process("{x}", 7)}
    assert results["rdb1"].ok and results["rdb1"].value == 7
    assert not results["hdb1"].ok
    assert "not reachable" in (results["hdb1"].error or "")


def test_a_process_error_is_reported_against_that_process(q_port):
    r = _fleet(q_port).one("rdb1", "{'`broken}", 1)
    assert not r.ok
    assert "broken" in (r.error or "")


def test_probe_reaches_an_address_nothing_declared(q_port):
    """Fleet health probes every process.csv row by address, including ones
    not in the fan-out configuration."""
    r = _fleet(q_port).probe("localhost", q_port, "{x+1}", 1)
    assert (r.ok, r.value, r.process) == (True, 2, f"localhost:{q_port}")


def test_probe_reports_an_unreachable_address(q_port, unused_port):
    port = unused_port
    r = _fleet(q_port).probe("localhost", port, "{x}", 1)
    assert not r.ok
    assert r.process == f"localhost:{port}"


def test_the_process_names_are_the_configured_ones_in_order(q_port):
    fleet = _fleet(q_port, Process("hdb1", "localhost", 1))
    assert fleet.processes == ("rdb1", "hdb1")


def test_a_query_that_outruns_the_frontends_timeout_is_a_timeout_not_an_outage(q_port):
    """kola words its own read timeout as EAGAIN ("Resource temporarily
    unavailable"), which was claimed as a dropped connection: a 503 'will be
    reopened' for a query that was only slow (Y02)."""
    gw = KolaGateway(Settings(port=q_port, timeout=1))
    with pytest.raises(QueryTimedOut, match="UQF_FRONTEND_TIMEOUT_SECONDS"):
        gw.call('{[x] system"sleep 3"; x}', 1)


def test_a_fleet_call_leaves_at_most_one_pooled_connection_and_close_ends_it(start_q):
    """O01: a per-call client dropped in a reference cycle kept its socket open
    until a full GC, and a process holds only 16. The fleet's handles are pooled
    now (#3587), one per process at most, and closed explicitly: reused calls do
    not grow the count, and closing the fleet gives every handle back."""
    import gc

    def handles(port: int) -> int:
        # the counting client's own handle is in the count, the same each time
        counter = KolaGateway(Settings(port=port))
        try:
            return counter.call("{count key .z.W}", 0)
        finally:
            counter.close()

    with start_q("-q") as port:
        gc.collect()
        gc.disable()
        try:
            fleet = _fleet(port)
            before = handles(port)
            for _ in range(3):
                assert fleet.one("rdb1", "{x}", 1).ok
            assert fleet.probe("localhost", port, "{x}", 1).ok
            assert handles(port) == before + 1  # the one idle handle, reused by every call
            fleet.close()
            assert handles(port) == before
        finally:
            gc.enable()


# ----------------------------------------------- text a client wrote, not valid UTF-8

BYTES_SERVER = """
/ what a client's query leaves in TorQ's usage log and in the gateway's queue: a byte that is
/ not UTF-8 (count "caf\\351"), and a long UTF-8 query cut by logusage at BYTE 15 across a letter
bad:"c"$99 97 102 233;
chopped:(14#"a"),"c"$195;
.usage.usage:([] time:2026.11.30D10:00 2026.11.30D10:01; query:(bad;chopped);
    cmd:2#enlist "x"; error:("'",bad;""));
.gw.getqueue:{([] queryid:1 2; time:2#2026.11.30D10:00; clienth:2#5i; query:(bad;chopped);
    servertype:2#enlist `rdb`hdb; status:2#`pending; submittime:2#0Np)};
"""

BYTES_CLIENT = """
import json, sys
from uqf_frontend import ops
from uqf_frontend.config import Settings
from uqf_frontend.gateway import KolaGateway
gw = KolaGateway(Settings(port=int(sys.argv[1])))
out = {
    "usage": gw.call(ops.USAGE, 0)["query"].to_list(),
    "errors": gw.call(ops.USAGE, 0)["error"].to_list(),
    "since": gw.call(ops.USAGE_SINCE, -(2**62), 0)["query"].to_list(),
    "queue": gw.call(ops.QUEUE)["query"].to_list(),
}
print(json.dumps(out))
"""


def test_text_a_client_wrote_that_is_not_utf8_reaches_the_views_repaired_not_as_a_crash(
    start_q, tmp_path
):
    """One byte that is not UTF-8 in a query or an error made kola's polars code abort the WHOLE
    frontend (exit 134, nothing can catch it), and a restarted one read the same usage row and
    died again. No hostile byte is needed: logusage cuts a long query at byte 15. Run in its own
    process, since a panic would end this one."""
    import json
    import subprocess
    import sys

    script = tmp_path / "bytes.q"
    script.write_text(BYTES_SERVER)
    with start_q(str(script)) as port:
        done = subprocess.run(
            [sys.executable, "-c", BYTES_CLIENT, str(port)],
            capture_output=True,
            text=True,
            timeout=60,
        )
    assert done.returncode == 0, done.stdout + done.stderr
    got = json.loads(done.stdout)
    assert "caf\ufffd" in got["usage"] and "a" * 14 + "\ufffd" in got["usage"]
    assert "caf\ufffd" in got["since"] and "caf\ufffd" in got["queue"]
    assert "'caf�" in got["errors"]
