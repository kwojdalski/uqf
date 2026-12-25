"""stack/gateway.py: what `uqs query` sends the gateway, and its session loop."""

from __future__ import annotations

import subprocess

import pytest

from uqs import qjson
from uqs.paths import UqsError
from uqs.stack import gateway


@pytest.mark.parametrize(
    ("expr", "sent"),
    [
        ("select from trade", '.gw.syncexec["select from trade";`rdb]'),
        ("count trade", '.gw.syncexec["count trade";`rdb]'),
        ("update px:0 from trade", '.gw.syncexec["update px:0 from trade";`rdb]'),
        # a copy, and backticks inside a string or a select, change nothing
        (
            'select from trade where note like "update x from `t"',
            '.gw.syncexec["select from trade where note like \\"update x from `t\\"";`rdb]',
        ),
        (
            "select from trade where sym in `X`Y",
            '.gw.syncexec["select from trade where sym in `X`Y";`rdb]',
        ),
        ("`trade.sym", '.gw.syncexec["`trade.sym";`rdb]'),
        ("@[f;1;0]", '.gw.syncexec["@[f;1;0]";`rdb]'),
        (
            'select from t where s like "EUR*"',
            '.gw.syncexec["select from t where s like \\"EUR*\\"";`rdb]',
        ),
        ('.gw.syncexec["select from t";`hdb]', '.gw.syncexec["select from t";`hdb]'),
        ("\\t 1", "\\t 1"),
        # a column's name, a local and the identity are not assignments
        (
            "select n:count i by sym from trade",
            '.gw.syncexec["select n:count i by sym from trade";`rdb]',
        ),
        ("{r:x+1;r}[2]", '.gw.syncexec["{r:x+1;r}[2]";`rdb]'),
        ("@[f;::;0]", '.gw.syncexec["@[f;::;0]";`rdb]'),
    ],
)
def test_everything_is_routed_but_a_gateway_call_or_a_system_command(expr, sent):
    assert gateway.expression(expr, "rdb") == sent


@pytest.mark.parametrize(
    "expr",
    [
        "delete from `trade",
        "update px:0 from `trade where sym=`X",
        # anywhere in the expression, not only at its start (#2611)
        "(update price:0f from `trade)",
        "r:update price:0f from `trade",
        "0N!delete from `trade",
        "`trade upsert ([] sym:`X; price:1f)",
        "`trade insert (`X;1f)",
        "upsert[`trade;([] sym:`X)]",
        "`trade set 0#trade",
        # a file handle or a parenthesised name changes the table just the same
        "`:db/trade/ upsert ([] a:1 2)",
        "`:/hdb/2026.01.01/trade/ set t",
        "(`trade) upsert x",
        "![`trade;();0b;`sym]",
        "@[`trade;`price;0f*]",
        ".[`trade;(::;`price);0f*]",
        # a plain assignment replaces or amends the table on every server (#3176)
        "trade:0#trade",
        "trade::0#trade",
        "trade,:2#trade",
        "count trade; trade:()",
        "{trade::x}[0#trade]",
        # an indexed amend changes the global in place too (STACKA-8)
        "trade[0;`price]:99f",
        "trade[0]:first trade",
        "trade[til 2;`price]+:1f",
        "count trade; trade[f[0];`price]:0f",
    ],
)
def test_an_in_place_change_is_refused(expr):
    """Routed, it would change the RDB's live data."""
    with pytest.raises(UqsError, match="name the process first"):
        gateway.expression(expr)


def test_servers_must_be_process_types():
    with pytest.raises(UqsError, match="process types"):
        gateway.expression("count trade", "rdb;exit 0")


def _run(lines, send=lambda e: f"<{e}>"):
    shown, failed = [], []
    script = iter(lines)

    def read(prompt):
        try:
            item = next(script)
        except StopIteration:
            raise EOFError from None
        if isinstance(item, BaseException):
            raise item
        return item

    n = gateway.session(send, read, shown.append, failed.append, "rdb")
    return n, shown, failed


def test_each_line_is_routed_and_shown():
    n, shown, failed = _run(["count trade", "", "  "])
    assert (n, shown, failed) == (1, ['<.gw.syncexec["count trade";`rdb]>'], [])


@pytest.mark.parametrize("quit_line", ["\\\\", "exit", "quit"])
def test_the_session_ends_on_a_quit_line(quit_line):
    n, shown, _ = _run([quit_line, "count trade"])
    assert (n, shown) == (0, [])


def test_a_failing_line_is_reported_and_the_session_goes_on():
    def send(expr):
        if "boom" in expr:
            raise RuntimeError("type")
        return "ok"

    n, shown, failed = _run(["boom", "count trade"], send)
    assert (n, shown, failed) == (1, ["ok"], ["type"])


def test_a_refused_line_is_reported_not_sent():
    n, _, failed = _run(["delete from `trade"])
    assert n == 0 and "name the process first" in failed[0]


def test_ctrl_c_abandons_the_line_not_the_session():
    n, shown, _ = _run([KeyboardInterrupt(), "count trade"])
    assert n == 1 and shown


def test_with_a_console_size_the_gateway_lays_out_the_joined_result():
    """The layout goes in .gw.syncexecj's join, which the gateway applies
    before its deferred reply - the only place a -30! reply still sees it."""
    q = gateway.expression("tables[]", "rdb hdb", (40, 120))
    assert q.startswith('.gw.syncexecj["tables[]";`rdb`hdb;{')
    assert f".Q.s {gateway.JOIN} x" in q and 'system"c 40 120"' in q


def test_an_as_typed_call_with_a_console_size_is_wrapped():
    q = gateway.expression("\\t 1", "rdb", (40, 120))
    assert ".Q.s value x" in q


def test_the_session_routes_each_line_with_the_current_size():
    sizes = iter([(40, 120), (30, 90)])
    shown: list = []
    lines = iter(["count trade", "count quote"])

    def read(prompt):
        try:
            return next(lines)
        except StopIteration:
            raise EOFError from None

    gateway.session(
        lambda e: e, read, shown.append, list().append, "rdb", render=lambda: next(sizes)
    )
    assert 'system"c 40 120"' in shown[0] and 'system"c 30 90"' in shown[1]


def test_an_unrouted_session_sends_each_line_as_typed():
    """The session `uqs query` opens on a process instead of qcon when the
    password is a real one (#1853): no .gw.syncexec, and an in-place delete is
    the process's own business there."""
    lines = iter(["delete from `trade", "count quote"])
    shown: list = []

    def read(prompt):
        assert prompt == "q) "
        try:
            return next(lines)
        except StopIteration:
            raise EOFError from None

    n = gateway.session(lambda e: e, read, shown.append, list().append, prompt="q) ", routed=False)
    assert (n, shown) == (2, ["delete from `trade", "count quote"])


#: A gateway whose .gw.syncexecj answers each server type with `t` and applies the join
#: - what TorQ's deferred reply sends, with nothing that encloses the call.
_FAKE_GW = (
    "t:([] a:1 0W 3);"
    ".gw.syncexecj:{[q;s;j] j {value x} each (count s)#enlist q};"
    ".gw.syncexec:.gw.syncexecj[;;raze];"
)


def _gateway_answer(q_binary, tmp_path, expr: str) -> str:
    q, env = q_binary
    script = tmp_path / "gw.q"
    script.write_text(f"{_FAKE_GW}\nr:{expr};\n-1 (-3!r);\nexit 0\n")
    run = subprocess.run(
        [q, str(script), "-q"], env=env, stdin=subprocess.DEVNULL,
        capture_output=True, text=True, timeout=60, check=False,
    )  # fmt: skip
    return run.stdout.strip() or run.stderr


def test_a_typed_syncexec_carries_its_infinities_in_the_join(q_binary, tmp_path):
    """A typed .gw.syncexec defers its reply, so qjson.carried around it was discarded
    and --json printed 0W as null: the carry goes in the join, as a routed call's does."""
    typed = gateway.expression('.gw.syncexec["select from t";`rdb`hdb]', carry=True)
    assert typed.startswith("{[q;s] .gw.syncexecj[q;s;")
    assert _gateway_answer(q_binary, tmp_path, typed) == "+(,`a)!,1 0w 3 1 0w 3"
    own = gateway.expression('.gw.syncexecj["select from t";`rdb`hdb;{first x}]', carry=True)
    assert _gateway_answer(q_binary, tmp_path, own) == "+(,`a)!,1 0w 3", (
        "its own join, then the carry"
    )


def test_a_typed_syncexec_is_laid_out_in_the_join(q_binary, tmp_path):
    typed = gateway.expression('.gw.syncexec["select from t";`rdb]', render=(40, 120))
    assert 'system"c 40 120"' in typed
    assert "0W" in _gateway_answer(q_binary, tmp_path, typed), "q's console text"


def test_a_typed_call_with_nothing_to_move_is_sent_as_typed():
    assert (
        gateway.expression('.gw.syncexec["select from t";`rdb]')
        == '.gw.syncexec["select from t";`rdb]'
    )


def _carrying_session(lines, **kw):
    """What a `--render kola` session sends for each line, and what it shows."""
    sent, shown = [], []
    script = iter(lines)

    def read(_prompt):
        try:
            return next(script)
        except StopIteration:
            raise EOFError from None

    def send(expr):
        sent.append(expr)
        return expr

    gateway.session(send, read, shown.append, lambda _m: None, "rdb", carry=True, **kw)
    return sent


def test_a_kola_session_sends_every_line_in_a_form_kola_can_decode():
    """kola aborts the process on a month column, a char vector in a dictionary or a byte that is
    not UTF-8: the one-shot query carries them (qjson), and so does each line of a session."""
    routed = _carrying_session(["select from t"])
    assert routed == [gateway.expression("select from t", "rdb", carry=True, lite=True)]
    assert qjson.CARRY_LITE in routed[0]
    plain = _carrying_session(["select from t"], routed=False)
    assert plain == [qjson.carried("select from t", lite=True)]
    typed = '.gw.syncexec["select from t";`rdb]'
    assert _carrying_session([typed], routed=False) == [gateway.deferred(typed, None, True, True)]


def test_a_typed_syncexec_keeps_a_columns_type_when_only_kola_reads_it():
    typed = '.gw.syncexec["select from t";`rdb]'
    lite = gateway.deferred(typed, None, True, True)
    assert lite is not None and qjson.CARRY_LITE in lite
    full = gateway.deferred(typed, None, True)
    assert full is not None and qjson.CARRY_INFINITIES in full and qjson.CARRY_LITE not in full
    assert gateway.expression(typed, carry=True, lite=True) == lite, "the same as a routed one"


def test_a_kola_panic_on_one_line_does_not_end_the_session():
    """polars' PanicException is a BaseException: `except Exception` let it end the session."""

    class PanicException(BaseException):  # pyo3's, by name
        pass

    shown, failed = [], []

    def show(value):
        if value == "bad":
            raise PanicException("out-of-range date")
        shown.append(value)

    script = iter(["bad", "good"])

    def read(_prompt):
        try:
            return next(script)
        except StopIteration:
            raise EOFError from None

    n = gateway.session(
        lambda e: "bad" if "bad" in e else e, read, show, failed.append, routed=False
    )
    assert failed == ["out-of-range date"] and shown == ["good"] and n == 1
