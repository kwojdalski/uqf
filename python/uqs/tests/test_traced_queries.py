"""A polling feed's and a backfill source's queries go through a path
`--trace` can see: a file that applies its handle itself runs, and its query
never appears in the trace. `test_install.py` holds `uqs job install` to
refusing one; `test_source_queries.py` additionally requires each source's
`query` to send through a traced path.
"""

from __future__ import annotations

import pytest

from uqs.checks.traced_queries import untraced_lines
from uqs.paths import repo_root

POLL = (
    "{name}:{{[cursor] {body}}};\n"
    ".qetl.job.stream.define[`f;`period`poll!(1s;`fetch`normalize`next_cursor!(fetch;n;c))];\n"
)


@pytest.mark.parametrize(
    ("body", "flagged"),
    [
        ("h({[c] select from t where time>c};cursor)", True),
        ("h@({[c] c};cursor)", True),
        ('h"select from t"', True),
        ('h["select from t"]', True),
        ("(neg h)({[c] c};cursor)", True),
        ('neg[h] "select from t"', True),
        (".[h;({[c] c};cursor)]", True),
        ("h . ({[c] c};cursor)", True),
        ("@[h;({[c] c};cursor)]", True),
        # #3254: juxtaposition, each/peach, adverbs and value apply the handle too
        ("h q", True),
        ('h each ("select from a";"select from b")', True),
        ("h peach qs", True),
        ("h'[qs]", True),
        ("h/:[qs]", True),
        ("value(h;q)", True),
        ("select h from t", False),
        # `h _ s` drops h rows of s: no q name starts with `_`, so nothing is applied
        ("(h#s) uj select time from h _ s", False),
        ("h _s", False),
        ("(h _ s) uj h s", True),
        ("hclose h", False),
        (".qetl.source.ipc_call[h;{[c] select from t where time>c};enlist cursor]", False),
        ("h({[c] c};cursor)  / untraced: the source logs its own queries", False),
    ],
)
def test_a_direct_call_is_told_from_a_traced_one(body, flagged):
    text = POLL.format(name="fetch", body=body)
    assert bool(untraced_lines(text)) is flagged


def test_a_handle_name_inside_a_string_is_not_a_call():
    """`h` followed by text in a q string read as a direct handle call, so `uqs job
    install` refused a bundle over a log message (health #7)."""
    body = '.qetl.log.info "fetch: h rows read"; .qetl.source.ipc_call[h;q;enlist cursor]'
    assert untraced_lines(POLL.format(name="fetch", body=body)) == []


def test_a_call_after_a_string_that_spans_lines_is_still_one():
    """The string mask paired quotes per line, so on the line closing a multi-line
    q string the call after it read as string text (review of health #7)."""
    body = 'm:"select from\n t"; h"select from trade"'
    assert [n for n, _ in untraced_lines(POLL.format(name="fetch", body=body))] == [2]


def test_a_comment_mentioning_a_direct_call_is_not_one():
    text = "/ never write h(f;x) here\n" + POLL.format(name="fetch", body="1")
    assert untraced_lines(text) == []


def test_a_block_comment_is_not_code():
    """#3254: a direct call quoted inside a `/` ... `\\` block is prose."""
    text = POLL.format(name="fetch", body="1") + '/\n  Once read h"select from t".\n\\\n'
    assert untraced_lines(text) == []


def test_a_slash_inside_a_string_does_not_hide_the_call():
    """#3254: ` /` in a string is not a comment, so the call after it is seen."""
    text = POLL.format(name="fetch", body='f:"a /b"; h"select from t"')
    assert len(untraced_lines(text)) == 1


def test_a_file_that_declares_neither_a_poll_nor_a_source_is_not_checked():
    """A subscriber or a worker has no query of its own."""
    assert untraced_lines("f:{[h;x] h(x)}\n") == []


def test_a_backfill_source_is_checked_too():
    source = "query:{[h;a;b] h({[x;y] x};a;b)}\n.qetl.source.define[`s;`query!enlist query];\n"
    assert untraced_lines(source) == [(1, "query:{[h;a;b] h({[x;y] x};a;b)}")]
    traced = source.replace("h({[x;y] x};a;b)", ".qetl.source.ipc[h;{[x;y] x};a;b]")
    assert untraced_lines(traced) == []


def test_a_handle_under_another_name_is_checked_too():
    """UQSREST-5: only a handle called `h` was matched."""
    source = (
        "query:{[conn;a;b] conn({[x;y] x};a;b)}\n.qetl.source.define[`s;`query!enlist query];\n"
    )
    assert untraced_lines(source) == [(1, "query:{[conn;a;b] conn({[x;y] x};a;b)}")]
    opened = POLL.format(name="fetch", body='up:hopen 5000; up"select from t"')
    assert len(untraced_lines(opened)) == 1


def test_the_line_is_named():
    text = POLL.format(name="fetch", body="h({[c] c};cursor)")
    assert untraced_lines(text) == [(1, "fetch:{[cursor] h({[c] c};cursor)};")]


@pytest.mark.parametrize(
    "path",
    sorted(
        [
            *(repo_root() / "src" / "etl" / "streaming").glob("*.q"),
            *(repo_root() / "src" / "etl" / "sources").glob("*.q"),
            # and every shipped bundle's: `uqs job install` refuses one that fails this
            *(p for p in (repo_root() / "sidecars").glob("*/*.q") if p.stem[:5] != "test_"),
        ]
    ),
    ids=lambda p: f"{p.parent.name}/{p.stem}",
)
def test_no_feed_or_source_in_the_tree_sends_an_untraced_query(path):
    assert untraced_lines(path.read_text()) == []


@pytest.mark.parametrize(
    "body",
    [
        'conn:@[hopen;5000;0Ni]; conn "select from t"',
        'c:(hopen 5000); c "select from t"',
        '.feed.h:hopen 5000; .feed.h "select from t"',
        '(-h)("select from t")',
        '(-h)"select from t"',
        'conn:hopen 5000; (neg conn)"x"; (-conn)("select from t")',
        '.feed.h:@[hopen;5000;0Ni]; (- .feed.h)"select from t"',
        # a global amend, a conditional open and `set` hold a handle too
        'conn::hopen 5000; conn"select from t"',
        'conn:$[x;hopen 5000;0Ni]; conn"select from t"',
        '`.feed.conn set hopen 5000; .feed.conn"select from t"',
    ],
)
def test_every_spelling_of_an_opened_or_async_handle_is_checked(body):
    """Only a bare `name: hopen` was collected, and `(-h)` was not matched (UQSMISC3-6)."""
    assert len(untraced_lines(POLL.format(name="fetch", body=body))) == 1


def test_a_name_assigned_from_something_else_on_the_line_is_not_a_handle():
    body = "n:count rows; up:hopen 5000; .qetl.source.ipc[up;q]"
    assert untraced_lines(POLL.format(name="fetch", body=body)) == []
    body = "n::count rows; m:f[a;b]; up:hopen 5000; .qetl.source.ipc[up;q]; n 1"
    assert untraced_lines(POLL.format(name="fetch", body=body)) == []


@pytest.mark.parametrize(
    "body",
    [
        '(hopen 5010)"select from t"',
        'hopen[5010] "select from t"',
        "h`f",
        '(h)"select from t"',
        "(h)({[c] c};cursor)",
        '{[c;q] c q}[hopen 5000;"select from t"]',
        'd:`c`n!(hopen 5000;1); d[`c]"select from t"',
        'd[`c]:hopen 5000; d[`c]"select from t"',
    ],
)
def test_a_handle_opened_inline_or_held_in_a_slot_is_checked(body):
    """UQS-1 to UQS-4: an inline open, `h`f`, `(h)q`, a lambda parameter, a dict slot."""
    assert len(untraced_lines(POLL.format(name="fetch", body=body))) == 1


def test_a_handle_slot_used_through_the_traced_path_is_not_flagged():
    body = "d[`c]:hopen 5000; .qetl.source.ipc[d[`c];q]; (h)"
    assert untraced_lines(POLL.format(name="fetch", body=body)) == []
