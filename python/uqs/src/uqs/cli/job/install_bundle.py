"""`uqs job install <bundle>`: the bundle half of `uqs job install` (#800).

A folder holding bundle.json is a bundle (stack/bundles.py): its jobs AND its
tables, catalog entries and process overrides go in together, as copies,
replacing whatever an earlier version of the same bundle put there. Nothing
is asked about individual files - a bundle's contents are decided by its
owner, and every refusal (a conflict with the tree or another bundle) comes
before anything is written.
"""

from __future__ import annotations

import filecmp
from contextlib import nullcontext
from pathlib import Path

import typer
from rich.markup import escape
from rich.table import Table

from uqs.checks.traced_queries import untraced_lines
from uqs.cli.common import safety
from uqs.cli.common.safety import dry_run_note
from uqs.cli.common.shared import _die, console, log
from uqs.cli.job.regenerate import _DERIVED, _regenerate_derived, derived_command, tree_lock
from uqs.paths import INSTALLED_CONNECTORS, UqsError
from uqs.stack import bundle_edits, bundle_instance, bundles
from uqs.stack.install import Mode, Status


def _summary(plan: bundles.Plan, root: Path) -> Table:
    table = Table(
        title=f"Bundle {plan.bundle.name} {plan.bundle.version}",
        title_justify="left",
        header_style="bold cyan",
    )
    table.add_column("What")
    table.add_column("Into")
    table.add_column("Status")
    for item in plan.jobs:
        assert item.destination is not None
        table.add_row(item.source.name, str(item.destination.relative_to(root)), item.status.value)
    for path in plan.stale:
        table.add_row("-", str(path.relative_to(root)), "removed: no longer in the bundle")
    for path in plan.shared:
        table.add_row(path.name, str(path.relative_to(root)), "the tree's own: left as it is")
    if plan.tables:
        table.add_row(", ".join(plan.tables), "src/etl/plant_tables.q", "block")
    if plan.catalog_body:
        table.add_row("catalog entries", "scripts/processes/uqs_catalog.q", "block")
    for proc, fld, value in plan.overrides:
        table.add_row(f"{proc} {fld}={value}", str(bundles.OVERRIDES_FILE), "override")
    for source in plan.connectors:
        table.add_row(source.name, str(INSTALLED_CONNECTORS / plan.bundle.name), "connector")
    return table


def refuse_untraced(sources: list[Path]) -> None:
    """Refuse, naming each `file:line`, when a .q file among `sources` sends a
    query `--trace` cannot see (uqs.checks.traced_queries).

    Before anything is copied, and on a dry run too: a polling feed or a
    backfill source whose query the trace cannot show is refused, not warned
    about - the trace is needed exactly when it is too late to add it. A
    bundle is held to it as a loose folder is (DOCS-14).
    """
    untraced = [
        f"{source.name}:{number}  {line}"
        for source in sources
        if source.suffix == ".q"
        for number, line in untraced_lines(source.read_text(errors="replace"))
    ]
    if not untraced:
        return
    console.print(
        f"[red]✗ refused:[/] {len(untraced)} query line(s) send through the handle "
        "directly, where `--trace` cannot see them:"
    )
    for where in untraced:
        console.print(f"  {where}", markup=False, highlight=False)
    console.print(
        "Send each through .qetl.source.ipc_call[h;f;enlist cursor] (a polling feed), "
        ".qetl.source.ipc[h;f;from;to] (a backfill source), .qetl.source.local or "
        ".qetl.io.odbc.run_sql - or, where it must stay direct, end the line with "
        "`/ untraced: <why>`.",
        markup=False,
    )
    raise typer.Exit(code=1)


def install(
    folder: Path,
    root: Path,
    *,
    mode: Mode | None,
    dry_run: bool,
    yes: bool,
    runtime: str | None = None,
    override: list[str] | None = None,
    reason: str | None = None,
) -> None:
    try:
        waived = safety.given("job install", override, reason)
    except UqsError as exc:
        _die(exc)
    allow_edited = bundle_edits.EVEN_IF_EDITED in waived
    if allow_edited:
        log.warning(
            "uqs job install: --override {} ({})",
            bundle_edits.EVEN_IF_EDITED,
            waived[bundle_edits.EVEN_IF_EDITED],
        )
    if mode is Mode.SYMLINK:
        _die(bundles.BundleError("a bundle installs as copies only - drop --link"))
    # From the plan to the last regeneration, under the tree's write lock: two
    # installs at once each wrote back the ledger they had read, and one
    # bundle's entry was lost (#3241). A dry run writes nothing and takes none.
    with nullcontext() if dry_run else tree_lock(root):
        _plan_and_install(folder, root, dry_run, yes, runtime, allow_edited)


def _plan_and_install(
    folder: Path, root: Path, dry_run: bool, yes: bool, runtime: str | None, allow_edited: bool
) -> None:
    try:
        plan = bundles.plan(bundles.read_bundle(folder), root, allow_edited)
    except bundles.BundleError as exc:
        _die(exc)
    console.print(_summary(plan, root))
    refuse_untraced([item.source for item in plan.jobs])
    if plan.tests:
        console.print(f"[dim]not installed (q tests): {', '.join(p.name for p in plan.tests)}[/]")
    if dry_run:
        try:
            bundle_instance.refuse_development_checkout(root)
        except bundles.BundleError as exc:
            # --dry-run works anywhere; the run it previews does not (#2948)
            console.print(f"[yellow]the real run would be refused here:[/] {escape(str(exc))}")
            console.print("[dim]dry run: nothing was changed.[/]")
            return
        console.print(dry_run_note())
        return
    try:
        bundle_instance.refuse_development_checkout(root)
    except bundles.BundleError as exc:
        _die(exc)
    copies = [(s, root / INSTALLED_CONNECTORS / plan.bundle.name / s.name) for s in plan.connectors]
    changes = (
        any(i.status is not Status.SAME for i in plan.jobs)
        or plan.stale
        or any(not (c.is_file() and filecmp.cmp(s, c, shallow=False)) for s, c in copies)
    )
    try:
        safety.confirm(f"Install bundle {plan.bundle.name} {plan.bundle.version}?", yes=yes)
    except UqsError as exc:
        _die(exc)
    try:
        # in the runtime it was installed under (#852), as `runtime prepare` does
        entry = bundles.install(plan, root, runtime)
    except (bundles.BundleError, OSError) as exc:
        _die(bundles.BundleError(str(exc)))
    console.print(
        f"[green]✓[/] bundle {plan.bundle.name} {entry['version']}: "
        f"{len(entry['files'])} job file(s), {len(entry['tables'])} table(s), "
        f"{len(entry['overrides'])} override(s), {len(entry['connectors'])} connector file(s)"
        + ("" if changes else " - unchanged")
    )
    for derived, regen in zip(_DERIVED, _regenerate_derived(root), strict=True):
        if regen.returncode:
            console.print(
                f"[red]✗ could not regenerate[/] - run `{derived_command(derived)}`:\n"
                f"{regen.stdout}{regen.stderr}"
            )
            raise typer.Exit(code=1)
        console.print(f"[green]✓[/] regenerated via {' '.join(derived)}")
    streaming = [j["procname"] for j in entry["jobs"] if j["kind"] == "streaming"]
    workers = [j["name"] for j in entry["jobs"] if j["kind"] == "worker"]
    if streaming:
        console.print(f"Start: [green]uqs start {' '.join(streaming)}[/]")
    for worker in workers:
        run = f"uqs job backfill {worker} --source-version <v> --from <date> --to <date>"
        console.print(f"Installed, not run: [green]{run}[/]")
