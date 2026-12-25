"""uqs.kola_safe - what keeps text q cannot hold out of kola.

kola aborts the WHOLE process (polars-arrow panics: no catching it) on a byte that is not UTF-8, and
raises a BaseException on an answer polars cannot represent. These are the roads for a program whose
answer holds text a client wrote, and for the panic that remains.
"""

from __future__ import annotations

import contextlib
import functools
from collections.abc import Callable, Iterator
from typing import Any

from uqs.qjson import UTF8

#: A q lambda of one result: every char vector in it, at any depth - a list's item, a table's
#: general column, a dictionary's value, a keyed table's side - made valid UTF-8 (UTF8), and a char
#: COLUMN's non-ASCII byte a "?", as `_carry` does; nothing else is touched, so a result without
#: such text comes back as it was. The ONE road for a program whose answer holds text a client
#: wrote (a query, an error): kola aborts the whole process on a byte that is not UTF-8
#: (polars-arrow panics: no catching it), and TorQ's own logusage stores a long query as its
#: first 15 BYTES, which cuts a UTF-8 letter in two.
UTF8_WALK = (
    "{[x] s:" + UTF8 + "; f:{[s;x] t:type x; z:.z.s;"
    " if[10h=t; :s x];"
    " if[0h=t; :z[s;] each x];"
    " if[99h=t; :(z[s;key x])!z[s;value x]];"
    " if[98h=t; d:flip x; if[not any (type each d) in 0 10h; :x];"
    '  :flip {[z;s;v] $[10h=type v; ?[127<"i"$v;"?";v]; 0h=type v; z[s;] each v; v]}[z;s] each d];'
    " x}[s]; f x}"
)


def trapped(expr: str) -> str:
    """`expr` as q text that evaluates it as typed at a prompt and signals an error's text
    made valid UTF-8: an error text holding a byte that is not UTF-8 would abort kola, and
    with it the whole process (the carry's own trap, without its carry). A gateway call is
    sent as typed: its reply is deferred, so no trap sees its error, and TorQ's permissions
    know the call by its name, not inside a lambda."""
    if expr.lstrip().startswith(".gw.syncexec"):
        return expr
    quoted = (
        expr.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t")
    )
    return f'@[value;"{quoted}";{{\'{UTF8} x}}]'


def kola_panic(exc: BaseException) -> bool:
    """Whether `exc` is kola's Rust panic reaching Python (pyo3's PanicException, a
    BaseException that `except Exception` misses): polars cannot represent the answer, as a
    list holding a 0Wd for `exec d from t`. A byte that is not UTF-8 aborts the process
    instead (exit 134) and cannot be caught: UTF8, UTF8_WALK and trapped keep it out."""
    return type(exc).__name__ == "PanicException"


@contextlib.contextmanager
def kola_panics(error: Callable[[str], BaseException]) -> Iterator[None]:
    """A block whose use of a kola answer may panic: the panic raised as `error(message)`."""
    try:
        yield
    except BaseException as exc:
        if not kola_panic(exc):
            raise
        raise error(f"kola could not represent the answer: {exc}") from None


def told_on_panic(fail: Callable[[Any], Any]) -> Callable[[Callable[..., Any]], Any]:
    """A decorator: the function's kola panic is passed to `fail` as a UqsError (a command's
    own way of dying) rather than ending the process."""

    def decorate(f: Callable[..., Any]) -> Callable[..., Any]:
        @functools.wraps(f)
        def inner(*args: Any, **kwargs: Any) -> Any:
            from uqs.paths import UqsError

            try:
                with kola_panics(UqsError):
                    return f(*args, **kwargs)
            except UqsError as exc:
                return fail(exc)

        return inner

    return decorate
