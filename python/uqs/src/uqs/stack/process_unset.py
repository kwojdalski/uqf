"""`uqs config unset`: an override taken out of process_overrides.csv (#1858),
so process.csv's own value applies again - beside stack/procs.py's
set_process_config, which writes one."""

from __future__ import annotations

import os

from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths
from uqs.stack import overrides as override_files
from uqs.stack import procs, site_fields
from uqs.stack.env import build_env
from uqs.stack.procs import _write_overrides, list_process_names, unknown_processes

log = get_logger()


def unset_process_config(
    paths: UqsPaths, procname: str, fields: list[str], dry_run: bool = False
) -> None:
    """Remove *procname*'s overrides of `fields` from process_overrides.csv,
    so process.csv's own values apply again (`uqs config unset`, #1858).
    Refused, naming them, when a field has no override to remove - and, for
    a field an installed bundle sets, saying so (#3173)."""
    fields = list(dict.fromkeys(fields))
    # the rows being taken out are not checked: a refused row must not block its own removal
    with override_files.repairing((procname, f) for f in fields):
        _unset(paths, procname, fields, dry_run)
    log.info("unset {}.{}", procname, ",".join(fields))


def _unset(paths: UqsPaths, procname: str, fields: list[str], dry_run: bool) -> None:
    _checked(paths, procname, fields)  # unlocked: a refusal or dry run creates nothing
    if dry_run:
        return
    with override_files.locked(paths.overrides_path.parent):
        overrides, key, have = _checked(paths, procname, fields)
        for field in fields:
            del have[field]
        if not have:
            overrides.pop(key, None)
        _write_overrides(paths, overrides)


def _checked(
    paths: UqsPaths, procname: str, fields: list[str]
) -> tuple[dict[str, dict[str, str]], str, dict[str, str]]:
    """The host overrides, *procname*'s row key and its fields, refused unless
    every one of `fields` is among them."""
    overrides = override_files.read_file(paths.overrides_path)
    key = override_files.row_key(override_files.effective(paths), procname)
    have = overrides.get(key, {})
    if missing := [f for f in fields if f not in have]:
        # a typo in the name is no process, not a missing override (#3396 CLIA3-10);
        # a stale override of a process since removed can still be taken out
        if not have and procname not in list_process_names(paths):
            raise unknown_processes(procname)
        for field in missing:  # a name that is no column is a wrong command line
            site_fields.refuse_unknown_field(field, "unknown process.csv field", usage=True)
        raise UqsError(_no_override(paths, procname, key, have, missing))
    _refuse_restored_clash(paths, key, have, fields)
    return overrides, key, have


def _refuse_restored_clash(
    paths: UqsPaths, key: str, have: dict[str, str], fields: list[str]
) -> None:
    """Refuse an unset that gives process.csv's value back where it clashes, as
    `config set` refuses the same state: a port another process holds, a name
    another row has. Each is judged as `set` judges it (set_process_configs)."""
    current = have.get("procname", key)
    # what applies once the host row goes: an installed bundle's row, else process.csv's own
    bundled = override_files.read_file(paths.repo_root / override_files.BUNDLE_FILE).get(key, {})
    # HOST_FILE is one file every runtime applies: judged in each, as `set` is (cliout#7)
    for each in override_files.applying(paths, current, list_process_names):
        base = next((r for r in procs._defaulted(each, None) if r["procname"] == key), None)
        if base is None:  # a stale override of a process since removed
            continue
        rows, env = procs.effective_process_rows(each), {**os.environ, **build_env(each)}
        restored = {f: bundled.get(f, base.get(f, "")) for f in fields}
        after = [{**r, **restored} if r["procname"] == current else r for r in rows]
        other = "" if each is paths else each.runtime
        for field, value in restored.items():
            renamed = field == "procname"
            override_files.refuse_clash(
                rows if renamed else after,
                env,
                current if renamed else restored.get("procname", current),
                field,
                value,
                other,
            )


def _no_override(
    paths: UqsPaths, procname: str, key: str, have: dict[str, str], missing: list[str]
) -> str:
    """The refusal for fields this host does not override, naming those a
    bundle sets: `uqs config list` shows them, and `none` read as a lie."""
    set_now = ", ".join(sorted(have)) or "none"
    message = f"{procname} has no override of {', '.join(missing)} - it overrides: {set_now}"
    bundled = override_files.read_file(paths.repo_root / override_files.BUNDLE_FILE).get(key, {})
    if from_bundle := [f for f in missing if f in bundled]:
        message += (
            f". {', '.join(from_bundle)} is set by an installed bundle "
            f"({override_files.BUNDLE_FILE}), which `uqs config unset` does not edit: "
            "`uqs config set` overrides it, and removing the bundle takes it out"
        )
    return message
