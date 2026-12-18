"""`uqs cron remove`: split off uqs.cli.cron.cron to keep that module within its line budget."""

from __future__ import annotations

from uqs import remedy
from uqs.cli.common import safety
from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.shared import _die, console
from uqs.cli.cron.cron import EntryArg, _entry, _load, cron_app
from uqs.cron import entries
from uqs.paths import UqsError

RemoveJson = json_opt('{"entry", "file", "dry_run", "ok"}')


@cron_app.command("remove", cls=safety.ChangesState)
def remove(
    name: EntryArg,
    dry_run: safety.DryRunOpt = False,
    yes: safety.YesOpt = False,
    as_json: RemoveJson = False,
) -> None:
    """Remove an entry, after asking; `uqs cron install` then takes it out of the crontab."""
    _entry(name, _load())
    doc = {"entry": name, "file": str(entries.path()), "dry_run": dry_run, "ok": True}
    if dry_run:
        if as_json:
            return emit(doc)
        console.print(f"would remove {name}")
        console.print(safety.dry_run_note())
        return
    try:
        safety.json_needs_yes(as_json, yes, "remove the entry")
        safety.confirm(f"Remove cron entry {name}?", yes=yes)
        with entries.locked():  # read again: another change may have saved since (#3253)
            current = entries.load()
            _entry(name, current)
            entries.save({k: v for k, v in current.items() if k != name})
    except UqsError as exc:
        _die(exc)
    if as_json:
        return emit(doc)
    console.print(f"removed {name}: {remedy.command('cron install')} takes it out of the crontab")
