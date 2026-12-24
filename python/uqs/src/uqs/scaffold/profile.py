"""Putting a scaffolded process into a start profile, or exempting it.

Every standing process has to be reachable by `--profile` or listed in
UNPROFILED (model/unprofiled.py) with a reason -
`test_every_standing_process_is_reachable_or_exempt` fails otherwise. A
scaffold used to leave that as a note, so every new job turned the suite red
until someone edited model/profiles.py by hand. Choosing
the profile is still a person's judgement; writing the line is not.

A process that starts with the stack also goes into `default`, because
`default` is defined as what `uqs start all` runs, and a test holds the two
equal.

The edit is to Python source, so it refuses rather than guesses: the profile
must be a tuple literal of names, on one line or wrapped one name a line as
`ruff format` leaves it. The result is written on one line while it fits the
line limit and wrapped once it does not, and a wrapped tuple stays wrapped. A
process already in the profile is left there: the profile already says what
the scaffold came to say (#2917).
"""

from __future__ import annotations

import ast
import json
import re
from collections.abc import Iterable, Mapping
from pathlib import Path

from uqs.paths import PACKAGE_DIR, UqsError
from uqs.scaffold.plan import FileAction, WriteMode

PROFILES_FILE = PACKAGE_DIR / "src" / "uqs" / "model" / "profiles.py"
#: Its own module, not profiles.py: an exemption adds lines, a member does not (#2462).
UNPROFILED_FILE = PACKAGE_DIR / "src" / "uqs" / "model" / "unprofiled.py"
DEFAULT_PROFILE = "default"
UNPROFILED_ANCHOR = "unprofiled"
_PROFILE_PREFIX = "profile:"
_LINE_LIMIT = 100
#: The note membership() leaves when given neither answer; a bundle rewrites it.
NO_CHOICE = re.compile(r"^add (\S+) to a profile:")


def bundle_route(proc: str) -> str:
    """How a bundle's process joins a stack, where a tree's names a profile:
    --profile and --unprofiled are refused with --bundle (#2488)."""
    return (
        f"{proc} joins a stack through a runtime, never a profile: name the bundle in "
        "runtime_bundles.json, then `uqs deploy push --jobs`"
    )


#: The profile model/profiles.py derives, as the union of the others.
ALL_PROFILE = "all"


def _holds_no_job(profile: str) -> str | None:
    """Why a job cannot be written into `profile`, or None (#2827, #2828)."""
    from uqs.model.infra import PROFILE_INFRA

    if profile == ALL_PROFILE:
        return "is derived, the union of the other profiles: a job is in it once it is in one"
    if profile in PROFILE_INFRA:
        return "is TorQ infrastructure alone (model/infra.py's PROFILE_INFRA) and holds no job"
    return None


def profile_names(known: Iterable[str] | None) -> tuple[str, ...]:
    """The profile names to validate against: the caller's, or the registry's."""
    if known is not None:
        return tuple(known)
    from uqs.model.profiles import PROFILES

    return tuple(PROFILES)


def membership(
    proc: str,
    *,
    profile: str | None,
    unprofiled: str | None,
    start_with_all: bool,
    known_profiles: Iterable[str],
    inputs: Iterable[str] = (),
    outputs: Iterable[str] = (),
) -> tuple[list[FileAction], list[str]]:
    """The profiles.py / unprofiled.py edits for `proc`, and their notes.

    With neither a profile nor a reason, nothing is written and the note says
    what to do - the scaffold cannot know which set a job belongs in. A
    profile the process would take past its connection budget is refused;
    `inputs`, the tables it subscribes to, bring their producers in with it;
    `outputs`, the tables it publishes, bring it into every profile whose
    members read them, --unprofiled or not.
    """
    known = set(known_profiles)
    if profile and unprofiled:
        raise UqsError("--profile and --unprofiled are two answers to one question - pick one")
    if start_with_all and unprofiled is not None:
        # --start-with-all is membership of the default profile (#1591).
        raise UqsError(
            "--start-with-all and --unprofiled are two answers to one question: starting "
            "with the stack puts the process in the default profile - pick one"
        )
    if profile is not None and profile not in known:
        raise UqsError(
            f"--profile {profile!r} is not a profile - there are {', '.join(sorted(known))}"
        )
    if profile is not None and (why := _holds_no_job(profile)):
        joinable = sorted(p for p in known if not _holds_no_job(p))
        raise UqsError(f"--profile {profile} {why} - a job joins one of {', '.join(joinable)}")
    if profile == DEFAULT_PROFILE and not start_with_all:
        raise UqsError(
            "--profile default is what `uqs start all` runs, so it needs --start-with-all too"
        )
    targets = [p for p in (profile, DEFAULT_PROFILE if start_with_all else None) if p]
    for p in dict.fromkeys(targets):
        if problem := _left_unfed(proc, p, inputs) or _past_budget(proc, p, inputs):
            raise UqsError(problem)
    pulled = [p for p in _pulled_into(outputs) if p not in targets]
    for p in pulled:
        if problem := _past_budget(proc, p, inputs, pulled=True):
            raise UqsError(problem)
    actions = [
        FileAction(PROFILES_FILE, proc, mode=WriteMode.APPEND, anchor=f"{_PROFILE_PREFIX}{p}")
        for p in dict.fromkeys(targets)
    ]
    if unprofiled is not None:
        if not unprofiled.strip():
            raise UqsError("--unprofiled needs the reason, as the other exemptions state theirs")
        actions.append(
            FileAction(
                UNPROFILED_FILE,
                _unprofiled_entry(proc, unprofiled.strip()),
                mode=WriteMode.APPEND,
                anchor=UNPROFILED_ANCHOR,
            )
        )
    notes = []
    if pulled:
        kept = ", --unprofiled or not" if unprofiled else ""
        notes.append(f"{proc} starts with {', '.join(pulled)}{kept}: they read what it publishes")
    if start_with_all:
        notes.append(
            f"{proc} starts with the stack: pin it in test_core.py's always_on, and check "
            "`uqs profile list` - the default start must fit the connection budget, and "
            "everything it reads must start with the stack too"
        )
    if actions or pulled:
        # `default` alone, from --start-with-all, is enough: the process is
        # reachable by a profile, so nothing is red without another.
        return actions, notes
    # Not "--profile NAME" alone: once the job is written, `uqs job new`
    # refuses it as existing - so the note names the edit to make (#3204).
    return [], [
        f"add {proc} to a profile: name it in a profile's tuple in {PROFILES_FILE}, or "
        f"exempt it in {UNPROFILED_FILE} with the reason (before it is written, "
        "--profile NAME or --unprofiled REASON does either) - `uqs profile list` shows the "
        "sets and their connection budget"
    ]


def _left_unfed(proc: str, profile: str, inputs: Iterable[str]) -> str | None:
    """Why `proc` cannot join `profile` because it reads a table the profile
    leaves unfed on purpose, or None (MODSCAF3-17).

    PROFILE_UNFED_INPUTS exempts the normalizers it names. A new subscriber
    is not one of them: in the profile it would start up and idle, never
    receiving a row, and pulling the table's producer in would start the
    feed the exemption keeps out."""
    from uqs.model import profiles as model

    left = {t: why for t in dict.fromkeys(inputs) if (why := model.unfed_reason(profile, t))}
    if not left:
        return None
    named = "; ".join(f"{t} ({why})" for t, why in left.items())
    return (
        f"{proc} reads what the {profile} profile leaves unfed on purpose: {named}. "
        f"`uqs start --profile {profile}` would start {proc} with nothing to feed it. "
        f"Nothing was written - put {proc} in a profile that feeds "
        f"{', '.join(left)}, or exempt it with --unprofiled REASON"
    )


def _pulled_into(outputs: Iterable[str]) -> list[str]:
    """The profiles whose start brings in a publisher of `outputs`: the ones
    resolve() reaches through a member reading one of them (model/profiles.py's
    closure rule - external and unfed inputs pull no producer)."""
    from uqs.model import profiles as model
    from uqs.model.dependencies import external_producers, inputs_by_process
    from uqs.paths import repo_root

    wanted = set(outputs) - set(external_producers(repo_root()))
    readers = {r: wanted & set(ts) for r, ts in inputs_by_process().items() if wanted & set(ts)}
    pulled = []
    for name in model.PROFILES:
        if _holds_no_job(name):
            continue
        unfed = model.unfed_inputs([name])
        members = set(model.resolve([name]))
        if any((r, t) not in unfed for r in readers if r in members for t in readers[r]):
            pulled.append(name)
    return pulled


def _past_budget(
    proc: str, profile: str, inputs: Iterable[str], *, pulled: bool = False
) -> str | None:
    """Why `proc` cannot join `profile`, or None: the budget `uqs profile list`
    shows and `uqs start --profile` refuses on (model/profiles.py's
    over_budget_procs), on the profile with `proc` and whatever it reads (#2921).
    """
    from uqs.model import profiles as model
    from uqs.model.dependencies import external_producers, producers_by_table
    from uqs.paths import repo_root

    if profile not in model.PROFILES:
        return None
    unfed = model.unfed_inputs([profile])
    fed = set(external_producers(repo_root()))
    producers = producers_by_table()
    feeders = [p for t in inputs if t not in fed for p in sorted(producers.get(t, ()))]
    members = {*model.resolve([profile]), *model.closure(feeders, unfed)}
    problem = model.over_budget_procs(members, f"profile(s) {profile} with {proc}", [proc])
    if problem is None:
        return None
    # The default profile comes only from --start-with-all, beside which
    # --unprofiled is refused and --profile still adds default (#3402).
    if pulled:
        return (
            f"{proc} publishes a table the {profile} profile reads, so `uqs start --profile "
            f"{profile}` would start it too - past the connection budget, and then be "
            f"refused: {problem} Nothing was written - publish onto a table no {profile} "
            "member reads, or make room in the profile"
        )
    drop = "drop --start-with-all, then " if profile == DEFAULT_PROFILE else ""
    return (
        f"{proc} would take the {profile} profile past its connection budget, and "
        f"`uqs start --profile {profile}` would then be refused: {problem} Nothing was "
        f"written - {drop}put {proc} in another profile (`uqs profile list` shows each "
        "one's slots), or exempt it with --unprofiled REASON"
    )


def producers_note(inputs: Iterable[str], fed_from_outside: Mapping[str, str] | None = None) -> str:
    """What to start beside a job reading `inputs`: the PROCESSES publishing
    them, as `uqs start` takes them - the tables themselves were listed, which
    no command starts (MODSCAF-14). A table fed from outside the stack says so
    (cryptomock1 stands in for such a feed, never beside it), and one nothing
    publishes is named as such: the job would never receive a row. `fed_from_outside`
    is what the same plan makes the outside producer of a table - a connector's own
    feed module, which does not exist in the tree yet (#3509, I01)."""
    from uqs.model.dependencies import external_producers, producers_by_table
    from uqs.model.infra import PROFILE_INFRA, VENDORED_PUBLISHES
    from uqs.paths import repo_root

    tables = sorted(set(inputs))
    producers = producers_by_table()
    outside = {**external_producers(repo_root()), **(fed_from_outside or {})}
    procs = sorted({p for t in tables for p in producers.get(t, ())})
    note = "start it with its producers: " + (" ".join(procs) or "none is declared")
    named = [f"{t} (from {outside[t]})" for t in tables if t in outside]
    # The starter pack's own publishers, which only some profiles start (#3402).
    vendored = {t: p for p, published in VENDORED_PUBLISHES.items() for t in published}
    for proc in sorted({vendored[t] for t in tables if t in vendored}):
        starts = sorted(name for name, infra in PROFILE_INFRA.items() if proc in infra)
        what = ", ".join(t for t in tables if vendored.get(t) == proc)
        note += f"; the starter pack's {proc} publishes {what} (--profile {' / '.join(starts)})"
    unfed = [t for t in tables if t not in producers and t not in outside and t not in vendored]
    if named:
        note += f"; fed from outside the stack: {', '.join(named)}"
    if unfed:
        note += f"; nothing publishes {', '.join(unfed)} - scaffold its producer first"
    return note


def _literal(text: str) -> str:
    """`text` as a string literal quoted as ruff format quotes it: double,
    unless single needs fewer escapes.

    JSON's string syntax is Python's only up to the BMP: an ASCII-escaped
    character beyond it is a surrogate pair, which Python reads back as two
    lone surrogates. Written unescaped, every character reads back as given."""
    quoted = json.dumps(text, ensure_ascii=False)
    if text.count('"') <= text.count("'"):
        return quoted
    inner = re.sub(
        r"\\(.)|'",
        lambda m: '"' if m.group(1) == '"' else m.group(0) if m.group(1) else "\\'",
        quoted[1:-1],
    )
    return f"'{inner}'"


def _unprofiled_entry(proc: str, reason: str) -> str:
    """One UNPROFILED entry, written as ruff format leaves it (#2946): on one
    line when it fits, else the reason alone inside the parentheses, else in
    pieces of about 70 characters - which ruff would join again if the whole
    reason fitted on its own line. Each piece keeps its own whitespace, so they
    concatenate to exactly the reason given: a token too long for a piece is
    never cut, and a run of spaces is never collapsed."""
    one = f'    "{proc}": ({_literal(reason)}),\n'
    if len(one) - 1 <= _LINE_LIMIT:
        return one
    if len(whole := f"        {_literal(reason)}") <= _LINE_LIMIT:
        return f'    "{proc}": (\n{whole}\n    ),\n'
    pieces = [""]
    for token in re.findall(r"\s*\S+\s*|\s+", reason):
        if pieces[-1] and len((pieces[-1] + token).rstrip()) > 70:
            pieces.append("")
        pieces[-1] += token
    body = "\n".join(f"        {_literal(piece)}" for piece in pieces)
    return f'    "{proc}": (\n{body}\n    ),\n'


def apply(existing: str, action: FileAction) -> str:
    """profiles.py, or unprofiled.py, with `action` applied at its anchor."""
    if action.anchor == UNPROFILED_ANCHOR:
        return _with_unprofiled(existing, action.body)
    if action.anchor.startswith(_PROFILE_PREFIX):
        return _with_member(existing, action.anchor.removeprefix(_PROFILE_PREFIX), action.body)
    raise UqsError(f"unknown profiles.py anchor {action.anchor!r}")


def _block(lines: list[str], header: str, path: Path = PROFILES_FILE) -> tuple[int, int]:
    """(first line after `header`, index of its closing `}`)."""
    starts = [i for i, line in enumerate(lines) if line.startswith(header)]
    if len(starts) != 1:
        raise UqsError(f"{path} has {len(starts)} `{header}` lines, expected 1 - edit it by hand")
    start = starts[0] + 1
    for i in range(start, len(lines)):
        if lines[i].rstrip("\n") == "}":
            return start, i
    raise UqsError(f"{path}'s `{header}` block has no closing brace - edit it by hand")


def _with_member(existing: str, profile: str, proc: str) -> str:
    lines = existing.splitlines(keepends=True)
    start, end = _block(lines, "PROFILES:")
    head = re.compile(rf"^(\s+){re.escape(json.dumps(profile))}: \((.*)$")
    for i in range(start, end):
        if not (m := head.match(lines[i].rstrip("\n"))):
            continue
        last = next((j for j in range(i, end) if lines[j].rstrip().endswith("),")), None)
        members = None if last is None else _members(lines[i : last + 1])
        if last is None or members is None:
            raise UqsError(
                f"the {profile} profile is not a tuple of names in {PROFILES_FILE}, one line "
                f"or one name a line - add {proc} by hand"
            )
        if proc in members:
            return existing
        lines[i : last + 1] = _member_lines(m.group(1), profile, (*members, proc), last > i)
        return "".join(lines)
    raise UqsError(f"{PROFILES_FILE} has no {profile} profile - add {proc} by hand")


def _members(span: list[str]) -> tuple[str, ...] | None:
    """The names a profile's lines hold, or None when they are not only names:
    a comment would be lost by rewriting them, so that is refused too."""
    source = "".join(span).split(": ", 1)[1].rstrip().removesuffix(",")
    if "#" in source:
        return None
    try:
        members = ast.literal_eval(source)
    except SyntaxError, ValueError:
        return None
    if not isinstance(members, tuple) or not all(isinstance(p, str) for p in members):
        return None
    return members


def _member_lines(indent: str, profile: str, members: tuple[str, ...], wrapped: bool) -> list[str]:
    """A profile's entry: one line while it fits and was one line, else one
    name a line with a trailing comma, the shape `ruff format` keeps."""
    key = json.dumps(profile)
    inner = ", ".join(json.dumps(p) for p in members) + ("," if len(members) == 1 else "")
    line = f"{indent}{key}: ({inner}),\n"
    if not wrapped and len(line.rstrip("\n")) <= _LINE_LIMIT:
        return [line]
    return [
        f"{indent}{key}: (\n",
        *(f"{indent}    {json.dumps(p)},\n" for p in members),
        f"{indent}),\n",
    ]


def _with_unprofiled(existing: str, entry: str) -> str:
    lines = existing.splitlines(keepends=True)
    start, end = _block(lines, "UNPROFILED:", UNPROFILED_FILE)
    proc = entry.split('"')[1]
    if any(line.startswith(f'    "{proc}":') for line in lines[start:end]):
        raise UqsError(f"{proc} is already exempt in UNPROFILED")
    lines[end:end] = [entry]
    return "".join(lines)
