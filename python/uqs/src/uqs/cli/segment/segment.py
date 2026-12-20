"""`uqs segment list|show` and `uqs segment model show|diff`: flow segmentation,
read back for an analyst (#3053) - and, derived from them, uqs-mcp's read-only
tools uqs_segment_list, uqs_segment_show, uqs_segment_model_show and
uqs_segment_model_diff, so an MCP client can answer a desk's questions while q
computes every number.

Each command makes one call to `.qetl.segment.tools` through stack/segments.py
and prints what q returned: the text form is a few tables of it, `--json` the
document itself. Nothing here computes a statistic, matches a centroid or
decides a refusal - q refuses an unknown segmentation or model, an unbounded or
over-long window and a breakdown limit out of range, each by name. All four
only read (ReadOnly): the registry and the snapshot store, and for `show` the
flow_segment_stats table (#3061) - the interval statistics the flow_segment_stats1
job publishes - across the RDB and the HDB through this machine's gateway,
reached as `uqs data diff` reaches it. With no stack running, `show` reads the
HDB alone and says so: its `tiers` are the tiers read.

Part of flow segmentation, and removed with it (tests/qrun/test_segmentation_removal.py).
"""

from __future__ import annotations

from pathlib import Path
from typing import Annotated, Any

import typer
from rich.markup import escape
from rich.table import Table

from uqs import timerange
from uqs.cli.common.concepts import NonEmptyPath, limit_opt
from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.pipelines import needs_pipelines
from uqs.cli.common.q_login import DEFAULT_USER, QPasswordEnvOpt, QUserOpt, q_password
from uqs.cli.common.range_options import DateOpt, LastOpt, RangeFromOpt, RangeToOpt
from uqs.cli.common.safety import ReadOnly
from uqs.cli.common.shared import (
    BasePortOpt,
    ExportOpt,
    InteractiveOpt,
    _die,
    _export,
    _paths,
    _show,
    app,
    console,
)
from uqs.cli.common.sorting import ReverseOpt, SortOpt, _sorted_items
from uqs.deploy import diff_endpoints
from uqs.paths import UqsError
from uqs.stack import data_diff, segments

segment_app = typer.Typer(
    no_args_is_help=True,
    add_completion=False,
    help="Flow segmentation, read back: list, show, model.\n\n"
    "The segmentations declared, a window's segment statistics and the stored models - "
    "only read, every number computed by q (src/etl/core/segment_tools.q).",
)
app.add_typer(segment_app, name="segment")

model_app = typer.Typer(
    no_args_is_help=True,
    add_completion=False,
    help="Stored models: show, diff.\n\n"
    "A fitted model is a write-once flow_model snapshot, named by a segment row's model_id.",
)
segment_app.add_typer(model_app, name="model")

ListJson = json_opt(
    '{"segmentations": [{name, config_id, entity, features, window, model, label, input, '
    "models, model_ids}]}"
)
ShowJson = json_opt(
    '{"segmentation", "config_id", "table", "range_from", "range_to", "tiers": ["rdb", "hdb"] - '
    'the tiers read, "reason" - why a tier was not, "entities", "trades", "notional", '
    '"other_config", "models", "segments", "by_venue", "by_sym"}'
)
ModelJson = json_opt(
    '{"model_id", "config_id", "segmentations", "model_name", "k", "n_fit", "fit_from", '
    '"fit_to", "code_revision", "grid", "segments", "standardisation", "centroids"}'
)
DiffJson = json_opt(
    '{"model_a", "model_b", "same_config", "fit_a", "fit_b", "labels", "matches", "distances"}'
)

SegmentationArg = Annotated[
    str,
    typer.Argument(metavar="SEGMENTATION", help="A segmentation, from `uqs segment list`"),
]

#: `.qetl.segment.tools.list`'s keys: an empty listing still refuses an unknown --sort
#: (CLI2-15)
_LIST_COLUMNS = ("name", "config_id", "entity", "features", "window", "model", "label", "input",
                 "models", "model_ids")  # fmt: skip


def _model_arg(which: str) -> Any:
    return Annotated[
        str,
        typer.Argument(
            metavar="SNAPSHOT_ID",
            help=f"{which} stored model's snapshot id (flow_model_...), from `uqs segment list` "
            "or a segment row's model_id",
        ),
    ]


ModelArg = _model_arg("A")
ModelAArg = _model_arg("The first")
ModelBArg = _model_arg("The second")


HdbOpt = Annotated[
    Path | None,
    typer.Option(
        "--hdb",
        click_type=NonEmptyPath(path_type=Path),
        help="An HDB directory on this machine, when nothing else names it",
    ),
]

LimitOpt = limit_opt("Show at most N venues and N syms in each breakdown", most=100)


def _table(title: str, rows: list[dict], columns: tuple[str, ...]) -> Table:
    table = Table(title=title)
    for col in columns:
        table.add_column(col)
    for row in rows:
        table.add_row(*(_cell(row.get(col)) for col in columns))
    return table


def _cell(value: Any) -> str:
    """A value as its table cell: text, never markup - a label may hold `[x]`."""
    if value is None:
        return ""
    if isinstance(value, float):
        return f"{value:.4g}"
    if isinstance(value, list):
        return escape(", ".join(str(v) for v in value))
    return escape(str(value))


@segment_app.command("list", cls=ReadOnly)
def list_segmentations(
    interactive: InteractiveOpt = False,
    export: ExportOpt = None,
    sort: SortOpt = None,
    reverse: ReverseOpt = False,
    as_json: ListJson = False,
) -> None:
    """List the segmentations this tree declares, and the models stored for each.

    A segmentation names who is grouped (entity), by what (features), how
    (model) and under which names (label); its config_id is the digest of all of
    it. model_ids are the newest stored models fitted under that configuration,
    oldest first - give one to `uqs segment model show` or two to `model diff`.
    """
    try:
        rows = _sorted_items(segments.listing(_paths()), sort, reverse, _LIST_COLUMNS)
    except UqsError as exc:
        _die(exc)
    _export(rows, export)
    if as_json:
        emit({"segmentations": rows})
        return
    if not rows:
        console.print("[dim]no segmentation is declared in this tree[/]")
        return
    columns = ("name", "entity", "features", "model", "label", "input", "models", "model_ids")
    _show(_table("segmentations", rows, columns), interactive)


@segment_app.command(
    "show",
    cls=needs_pipelines(
        "reads flow_segment_stats, which this tree's flow_segment_stats1 publishes", ReadOnly
    ),
)
def show(
    segmentation: SegmentationArg,
    range_from: RangeFromOpt = None,
    range_to: RangeToOpt = None,
    day: DateOpt = None,
    last: LastOpt = None,
    limit: LimitOpt = 20,
    hdb: HdbOpt = None,
    base_port: BasePortOpt = None,
    user: QUserOpt = DEFAULT_USER,
    password_env: QPasswordEnvOpt = None,
    as_json: ShowJson = False,
) -> None:
    """Show one segmentation's statistics over a window, read from flow_segment_stats.

    Over the five-minute intervals of the trades' source_time that start in
    [--from, --to) - at most 31 days, and a window is required: how many
    entities each segment holds, their notional and its share, the mean
    confidence and the mean curve end, peak and retain (in bps over the
    volatility), then the same shares by venue and by sym (the --limit largest
    by notional). The numbers are flow_segment_stats's cells summed - the
    flow_segment_stats1 job computes them as assignments arrive, and
    hdb_flow_segment_stats_backfill re-derives a past window. Cells made under
    another configuration of the segmentation are counted apart.

    The cells are read through this machine's gateway (--user, --password-env)
    from the HDB and the RDB - the RDB's only those stamped after the HDB's
    newest partition, so none is counted twice. With no stack running the
    --hdb's cells stand alone, and the output says which tiers were read.
    """
    try:
        window = timerange.resolve(range_from, range_to, day, last)
        passwd = q_password(password_env)
        paths = _paths()
        with diff_endpoints.reach(data_diff.LOCAL, user, passwd, paths, base_port) as gateway:
            doc = segments.stats(
                paths, segmentation, window, limit=limit,
                hdb=hdb or paths.hdb_dir, gateway=gateway, login=f"{user}:{passwd}",
            )  # fmt: skip
    except segments.NoHdb as exc:
        if (
            hdb is not None
        ):  # a named HDB that is not there is a typo; the runtime's own is nothing yet
            _die(exc)
        if as_json:
            emit({"ok": True, "present": False})
        else:
            console.print(f"{exc} - nothing to show", markup=False)
        return
    except UqsError as exc:
        _die(exc)
    if as_json:
        emit(doc)
        return
    apart = doc["other_config"]
    console.print(
        f"[bold]{doc['segmentation']}[/] on {doc['table']}, "
        f"[{doc['range_from']}, {doc['range_to']}): {doc['entities']} entities, "
        f"{doc['trades']} trades, notional {_cell(doc['notional'])}"
        + (f"; {apart} entities under another configuration" if apart else "")
    )
    console.print(f"read from {', '.join(doc['tiers'])}", style="dim")
    if doc["reason"]:
        console.print(f"not every tier was read: {doc['reason']}", markup=False, style="dim")
    columns = ("segment", "label", "entities", "notional", "share", "confidence", "curve_end",
               "curve_peak", "curve_retain")  # fmt: skip
    console.print(_table("segments", doc["segments"], columns))
    for by in ("venue", "sym"):
        part = doc[f"by_{by}"]
        cut = f" (largest {limit} of {part['values']})" if part["truncated"] else ""
        title = f"by {by}{cut}"
        cols = (by, "segment", "label", "entities", "notional", "share")
        console.print(_table(title, part["rows"], cols))


@model_app.command("show", cls=ReadOnly)
def model_show(snapshot_id: ModelArg, as_json: ModelJson = False) -> None:
    """Show one stored model: its fit window, segments, standardisation and centroids.

    Read from its write-once snapshot, digest checked; an id that names no model,
    or a snapshot of another kind, is refused by id. Each centroid is in its
    column's own units; a rule-based model has none.
    """
    try:
        doc = segments.model(_paths(), snapshot_id)
    except UqsError as exc:
        _die(exc)
    if as_json:
        emit(doc)
        return
    named = ", ".join(doc["segmentations"]) or "no segmentation declared now"
    console.print(
        f"[bold]{doc['model_id']}[/] ({doc['model_name']}, k={doc['k']}) of {named}: fitted on "
        f"{doc['n_fit']} entities in [{doc['fit_from']}, {doc['fit_to']})"
    )
    console.print(_table("segments", doc["segments"], ("segment", "label", "size", "share")))
    console.print(
        _table("standardisation", doc["standardisation"],
               ("column", "feature", "mean", "scale", "weight"))
    )  # fmt: skip
    console.print(_table("centroids", doc["centroids"], ("segment", "label", "column", "centroid")))


@model_app.command("diff", cls=ReadOnly)
def model_diff(a: ModelAArg, b: ModelBArg, as_json: DiffJson = False) -> None:
    """Compare two stored models: centroid distance, label changes and share shifts.

    Each segment of the first is matched to the nearest centroid of the second,
    both in the first's standardised space, with the distance between them, the
    labels each carries and the notional share each holds. Label shares are
    compared whole as well. Models fitted on different columns are refused:
    their centroids are in different spaces.
    """
    try:
        doc = segments.compare(_paths(), a, b)
    except UqsError as exc:
        _die(exc)
    if as_json:
        emit(doc)
        return
    same = "the same configuration" if doc["same_config"] else "different configurations"
    console.print(f"[bold]{doc['model_a']}[/] against [bold]{doc['model_b']}[/]: {same}")
    console.print(_table("labels", doc["labels"], ("label", "share_a", "share_b", "shift")))
    columns = ("segment_a", "label_a", "segment_b", "label_b", "distance", "label_changed",
               "share_a", "share_b", "shift")  # fmt: skip
    console.print(_table("matches", doc["matches"], columns))
