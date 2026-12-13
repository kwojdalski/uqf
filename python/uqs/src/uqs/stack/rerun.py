"""The command that re-runs a ledger run: `uqs job runs show`'s "re-run", and a gap's range.

Split from stack/runs.py, which reads the ledger; this turns one of its rows, and the facts the
run recorded, back into the command line that repeats it.
"""

from __future__ import annotations

from uqs import remedy
from uqs.generated.q_facts import FIXTURE_TAG
from uqs.stack.runs import ledger_moment, untagged


def as_bound(ledger_value: str, *, upper: bool = False) -> str:
    """A ledger timestamp as `uqs job backfill --from/--to` takes it.

    The ledger's JSON spells nanoseconds - 2026-09-13T00:00:00.000000000 -
    which `datetime.fromisoformat` refuses, so the command would not run as
    printed. A whole second is printed as ISO (the common case); a fraction
    becomes the q literal `timerange.parse_bound` reads.

    `parse_bound` stops at the microsecond, and q's `.z.p` does not - on Linux
    an uptime edge carries nine digits (#1253). So a finer value is rounded
    outwards to the microsecond: down for a range's start, up (`upper`) for
    its end. The range only widens, which is safe because a backfill skips
    the windows already covered; narrowing it would leave a sliver unfilled.
    """
    moment = ledger_moment(ledger_value, upper=upper).replace(tzinfo=None)
    if not moment.microsecond:
        return moment.isoformat()
    return f"{moment:%Y.%m.%dD%H:%M:%S}.{moment.microsecond:06d}000"


def rerun_command(
    run: dict,
    attach: str | None = None,
    writer: dict | None = None,
    facts: list[dict] | None = None,
) -> str | None:
    """The command that re-runs `run`'s range - which, because coverage skips
    what is already covered, is also how a failed or interrupted run resumes.

    None when the row lacks what the command needs (a run begun before the
    ledger recorded ranges; see `migrate`). `attach` names the attachment a run
    into a native stack's HDB was for: the command must say so, or it would write
    the runtime's own HDB (#1454). `writer` is what the run recorded of the
    receiver it wrote through (uqs.attach.backfill_remote.writer_of), which the
    command names again (#2950); a forced run's override with it, whose
    --reason is the operator's to give.
    """
    needed = ("worker", "range_from", "range_to", "source_version")
    if any(not run.get(k) for k in needed):
        return None
    # A run records its release tagged: `@r<n>` for the worker's output
    # revision (#1097), which the worker declares, and `~fixture` for a run on
    # the fixture (#1082), which the command asks for again.
    recorded = str(run["source_version"])
    fixture = recorded.endswith(FIXTURE_TAG)
    version = untagged(recorded)
    days = _dates(facts)
    span = (
        "".join(f" --date {d}" for d in days)
        if days
        else f" --from {as_bound(str(run['range_from']))} "
        f"--to {as_bound(str(run['range_to']), upper=True)}"
    )
    words = (
        f"job backfill {run['worker']}{span} --source-version {version}"
        + (" --fixture" if fixture else "")
        + (f" --attachment {attach}" if attach else "")
        + (f" --writer {writer['writer']}" if writer else "")
        + (" --override any-writer" if writer and writer.get("forced") else "")
        + (" --window-order newest-first" if _newest_first(facts) else "")
        + "".join(f" {flag} {text}" for flag, text in _conflict(facts))
        + "".join(f" --set {setting}" for setting in _settings(facts))
    )
    # scoped as the command that prints it ran: on its runtime, through its target (#3345)
    return remedy.command(words).strip("`")


def _dates(facts: list[dict] | None) -> list[str]:
    """The days a run over named days recorded (#3481), as `--date` takes them - empty for a range.
    q records them as the `dates` fact, 2026.10.19 2026.11.04, ascending."""
    return [
        d.replace(".", "-")
        for f in facts or ()
        if str(f.get("label")) == "dates"
        for d in str(f["text"]).split()
    ]


def _settings(facts: list[dict] | None) -> list[str]:
    """The `KEY=VALUE` words the run's `--set` gave (#3480), from the `set_<key>` facts q
    records (.qetl.settings.run_facts). Only what the command line gave is recorded: a worker's
    declared settings come back on their own when it is re-run."""
    return [
        f"{str(f['label'])[4:]}={f['text']}"
        for f in facts or ()
        if str(f.get("label")).startswith("set_")
    ]


#: The conflict-policy facts a run records when config gave them
#: (.qetl.job.bounded.conflict.run_facts, #3486), and the option each is replayed as - in this
#: order, --on-conflict before what needs it.
_CONFLICT_FLAGS = (
    ("on_conflict", "--on-conflict"),
    ("fill_when", "--fill-when"),
    ("fill_columns", "--fill-columns"),
    # not conflict policy, but a fact replayed as given all the same: without it the rest of a
    # widened run misses the late fills again (#3499)
    ("date_skew", "--date-skew"),
)


def _conflict(facts: list[dict] | None) -> list[tuple[str, str]]:
    """The (option, value) pairs that re-run `facts`' conflict policy: a run given --on-conflict, or
    a fill policy, writes again the way it did. A worker's declared policy is not recorded, and
    comes back on its own."""
    given = {str(f.get("label")): str(f.get("text")) for f in facts or ()}
    return [(flag, given[label]) for label, flag in _CONFLICT_FLAGS if given.get(label)]


def _newest_first(facts: list[dict] | None) -> bool:
    """Did the run record that it went newest window first (#3461)? A run that did
    is re-run the same way, or its newest-first checkpoint is not the one resumed."""
    return any(
        str(f.get("label")) == "window_order" and str(f.get("text")) == "newest_first"
        for f in facts or ()
    )
