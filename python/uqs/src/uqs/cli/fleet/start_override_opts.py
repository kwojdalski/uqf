"""The start commands' named overrides (#1643, #1732): the one place that turns
`--override NAME --reason TEXT` - or its generated `--skip-NAME` (#1918), which
safety.given reads as the same - into stack/start_overrides.Overrides.

Each is refused where it would do nothing: a q-version check is never run
for a dry run, and the budget estimate is a profile's only.
"""

from __future__ import annotations

from uqs.cli.common import safety
from uqs.cli.common.shared import _die, _paths
from uqs.paths import UqsError, UqsUsageError
from uqs.stack import no_lock as no_lock_run
from uqs.stack.start_overrides import FLAGS, NAMES, Overrides


def overrides_from(
    command: str,
    names: list[str] | None,
    reason: str | None,
    *,
    profile: str | None = None,
    print_only: bool = False,
) -> Overrides:
    """The overrides a start command was given, refusing those that would
    skip nothing here - or a UqsError."""
    given = safety.given(command, names, reason)
    by_field = {field: given.get(name) for field, name in NAMES.items()}
    if by_field["q_version"] is not None and print_only:
        raise UqsUsageError(
            f"{FLAGS['q_version']} with --dry-run: a dry run starts nothing, so no "
            "q version is checked - drop one of them"
        )
    if by_field["profile_budget"] is not None and profile is None:
        raise UqsUsageError(
            f"{FLAGS['profile_budget']} needs --profile: only a profile's set is "
            "refused on the budget estimate"
        )
    return Overrides(**by_field)


def parsed(command: str, names: list[str] | None, reason: str | None, **kw) -> Overrides:
    """overrides_from, or exit with its refusal - the start commands' form."""
    try:
        return overrides_from(command, names, reason, **kw)
    except UqsError as exc:
        _die(exc)


def lock_request(
    no_lock: bool, override: list[str] | None, reason: str | None
) -> tuple[no_lock_run.NoLock | None, str | None]:
    """`--no-lock`'s request and the `--reason` left to the `--override`s (a reason with
    neither is theirs to refuse), as `uqs job backfill` reads them (#3484)."""
    request = no_lock_run.requested(no_lock, reason)
    return request, no_lock_run.reason_for_overrides(request, override, reason)


def announce(request: no_lock_run.NoLock | None, command: str, names: str) -> None:
    """The warning, and the start_overrides.jsonl record, of a start without locks."""
    if request is None:
        return
    no_lock_run.warn(request, names, f"uqs {command}")
    no_lock_run.record_start(_paths(), request, command, names)
