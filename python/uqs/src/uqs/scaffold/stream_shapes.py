"""What a streaming `--transform` may wire, refused before anything is written.

Split from scaffold/transform.py, which writes the q: this module only reads
the shapes of the one table in and the one out and refuses what the scaffold
cannot write honestly - a feed, two tables, a timer, or a passthrough whose
input and output differ, a list column's element type included (MODSCAF-2).
"""

from __future__ import annotations

from collections.abc import Mapping

from uqs.paths import UqsError
from uqs.scaffold.columns import Columns, Shape, as_columns, definition_columns, type_char
from uqs.scaffold.samples import Nested
from uqs.scaffold.transform import check_mode, without_time


def check_streaming(
    name: str,
    mode: str,
    subscribe_to: list[str],
    publishes: list[str],
    *,
    poll: bool,
    period: str | None,
) -> None:
    """Refuse a streaming transform the scaffold cannot write honestly."""
    check_mode(mode)
    if poll:
        raise UqsError(
            f"--transform {mode} wires a subscribed table to a published one, and --poll scaffolds "
            "a feed that fetches its own pages - drop one of them"
        )
    if not subscribe_to:
        raise UqsError(
            f"--transform {mode} needs --subscribe-to: a feed subscribes to nothing, so there is "
            "no batch to transform"
        )
    if len(subscribe_to) != 1 or len(publishes) != 1:
        raise UqsError(
            f"--transform {mode} scaffolds one table in and one out, and {name} reads "
            f"{len(subscribe_to)} and publishes {len(publishes)} - joining or splitting tables is "
            "the job's own logic: drop --transform for the custom-handler scaffold"
        )
    if period is not None:
        raise UqsError(
            f"--transform {mode} publishes as each batch arrives; --period adds a timer whose "
            "work the scaffold cannot know - drop --period, or drop --transform for the "
            "custom-handler scaffold"
        )


def _described(cols: list[tuple[str, str]], nested: Nested) -> list[str]:
    """Each column as `name:char`, a list column with what it holds: `fill_id:list(C)`."""
    return [
        f"{c}:list({nested.get(c, '?')})" if type_char(lit) == " " else f"{c}:{type_char(lit)}"
        for c, lit in cols
    ]


def check_passthrough_shapes(
    sub: str,
    pub: str,
    in_cols: list[tuple[str, str]],
    out_cols: list[tuple[str, str]],
    in_nested: Nested | None = None,
    out_nested: Nested | None = None,
) -> None:
    """Refuse a passthrough whose input and output differ, saying how - a list
    column's element type included: `fill_id` as strings published into a
    table declaring float vectors is withheld whole by the plant (MODSCAF-2)."""
    have = _described(in_cols, in_nested or {})
    want = _described(out_cols, out_nested or {})
    if have == want:
        return
    raise UqsError(
        f"--transform passthrough publishes {sub}'s rows unchanged, but {pub} is not that shape: "
        f"{sub} has {', '.join(have)}; {pub} has {', '.join(want)} (time aside). "
        f"Use --transform derive to reshape them"
        + (f", or --schema-from {sub} to define {pub} as a copy" if not want else "")
    )


def streaming_shapes(
    mode: str,
    sub: str,
    pub: str,
    columns: Columns | None,
    definitions: Mapping[str, str] | None,
    nested: Mapping[str, Nested] | None,
) -> tuple[list[tuple[str, str]], Columns | None]:
    """`sub`'s columns without `time`, and the shape `pub` is defined with.

    `pub`'s columns are --schema's when the scaffold defines it, else the
    plant's, like `sub`'s; `nested` is what each plant table's list columns
    hold. A passthrough defining `pub` from --schema copies `sub`'s element
    types onto the list columns they share, rather than guessing "F" for a
    column whose every live row then fails the plant's contract (MODSCAF-2) -
    and either way its two shapes are held equal, element types included."""
    defs = definitions or {}
    held = nested or {}
    if sub not in defs:
        raise UqsError(f"--transform needs {sub}'s shape, and no plant table definition was found")
    in_cols = without_time(definition_columns(defs[sub]))
    if not in_cols:
        raise UqsError("a transform's input needs at least one column besides time")
    in_nested = held.get(sub, {})
    if columns:
        cols = as_columns(columns)
        if mode == "passthrough" and not isinstance(columns, Shape):
            listed = [c for c, lit in cols if type_char(lit) == " " and c in in_nested]
            columns = Shape(tuple(cols), tuple((c, in_nested[c]) for c in listed))
        out_cols = without_time(cols)
        out_nested: Nested = dict(columns.nested) if isinstance(columns, Shape) else {}
    elif pub not in defs:
        raise UqsError(f"--transform needs {pub}'s shape: give --schema, or publish a plant table")
    else:
        out_cols = without_time(definition_columns(defs[pub]))
        out_nested = held.get(pub, {})
    if mode == "passthrough":
        check_passthrough_shapes(sub, pub, in_cols, out_cols, in_nested, out_nested)
    return in_cols, columns
