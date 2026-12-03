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
from pathlib import Path

import typer
from rich.markup import escape
from rich.table import Table

from uqs.cli.common import safety
from uqs.cli.common.safety import dry_run_note
from uqs.cli.common.shared import _die, console, log
from uqs.cli.job.regenerate import _DERIVED, _regenerate_derived, derived_command
from uqs.paths import INSTALLED_CONNECTORS, UqsError
from uqs.stack import bundles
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
    if plan.tables:
        table.add_row(", ".join(plan.tables), "src/etl/plant_tables.q", "block")
    if plan.catalog_body:
        table.add_row("catalog entries", "scripts/processes/uqs_catalog.q", "block")
    for proc, fld, value in plan.overrides:
        table.add_row(f"{proc} {fld}={value}", str(bundles.OVERRIDES_FILE), "override")
    for source in plan.connectors:
        table.add_row(source.name, str(INSTALLED_CONNECTORS / plan.bundle.name), "connector")
    return table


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
    allow_edited = bundles.EVEN_IF_EDITED in waived
    if allow_edited:
        log.warning(
            "uqs job install: --override {} ({})",
            bundles.EVEN_IF_EDITED,
            waived[bundles.EVEN_IF_EDITED],
        )
    if mode is Mode.SYMLINK:
        _die(bundles.BundleError("a bundle installs as copies only - drop --link"))
    try:
        plan = bundles.plan(bundles.read_bundle(folder), root, allow_edited)
    except bundles.BundleError as exc:
        _die(exc)
    console.print(_summary(plan, root))
    if plan.tests:
        console.print(f"[dim]not installed (q tests): {', '.join(p.name for p in plan.tests)}[/]")
    if dry_run:
        try:
            bundles.refuse_development_checkout(root)
        except bundles.BundleError as exc:
            # --dry-run works anywhere; the run it previews does not (#2948)
            console.print(f"[yellow]the real run would be refused here:[/] {escape(str(exc))}")
            console.print("[dim]dry run: nothing was changed.[/]")
            return
        console.print(dry_run_note())
        return
    try:
        bundles.refuse_development_checkout(root)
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
