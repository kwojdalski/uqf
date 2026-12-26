"""What a start may start: the refusals every front end applies (#887).

`uqs start`, the MCP server's `uqs_start` and the browser's
`POST /control/lifecycle/start` are three front ends over one stack. The
refusals used to live in the CLI, so the other two started what the CLI
refused - a misspelt name exited 0 and the HTTP route answered `ok: true`.
They live here now, below every front end:

  - a name that is not a process, a q too old for the tree, a q a started
    job's `q` key does not name (#2747), and ports another stack holds are
    refused by refuse_start, which `runtime.run_torq_sh`
    applies to every `start` and `restart` - so neither a front end nor
    another launcher of q processes (`uqs job backfill`, `uqs replay`, `uqs exec`)
    can skip them (#964); `stop` refuses an unknown name itself;
  - a profile is resolved here, with its refusals: an undeclared profile, a
    set past the licence's connection budget, a member the runtime lacks.

What stays in a front end is how it TELLS the operator: the CLI's warnings
about unfed inputs and the connection cap for a positional start, which is
the operator's call rather than this tree's mistake (see resolve_profiles).

Two refusals may be skipped for one start, by name and with a reason
(stack/start_overrides.py, #1643): the q-version refusals (the tree's, and a
job's `q`) and the profile's connection-budget estimate. The default skips
nothing, so a front end that passes no overrides keeps every refusal.
"""

from __future__ import annotations

import itertools
from collections.abc import Mapping, Sequence

from uqs.interpreter import q_impl, q_interpreter, q_version
from uqs.model import profiles, q_support
from uqs.model.declarations import read_declarations
from uqs.paths import UqsError, UqsPaths
from uqs.stack import (
    access_check,
    attach_state,
    occupancy,
    qtree,
    runtime_profiles,
    start_overrides,
)
from uqs.stack import procs as stack_procs
from uqs.stack.env import with_interpreter

#: torq.sh verbs that start q processes, and so load the tree. `debug` is one:
#: torq.sh evaluates the process's start line in the foreground with `-debug`,
#: `-extras` included, so it is refused, prepared and recorded as a start is
#: (#2756). `top` runs a q too, but only TorQ's profiler against a running pid.
STARTING_VERBS = ("start", "restart", "debug")


def refuse_start(
    paths: UqsPaths,
    args: Sequence[str],
    base_port: int | None,
    overrides: start_overrides.Overrides | None = None,
) -> None:
    """Raise if torq.sh `args` would start what a start may not: an unknown
    process (#887), a q too old for the tree as written (#882), or ports
    another stack holds. Anything but a starting verb passes untouched.

    The processes are the words between the verb and torq.sh's first flag
    (`-extras`, `-csv`): `uqs job backfill` starts `<procname> -extras ...`.

    So is one that would leave a process open; a login of the stack's own that a list
    lacks is a warning (stack/access_check.py).

    The publisher of an attachment (`uqs job attachment add`, #1424) is refused here
    too, unless the attachment is verified and the start is under its stack id.

    A `debug` names exactly one process, as torq.sh's own check demands - which
    it makes only after these, so a `debug all` would be refused for `all`'s
    reasons rather than its own.

    `overrides` None is a command that offers none (`uqs job backfill`, a
    replay): it skips nothing, and a refusal names no override it lacks (#3398).
    """
    if not args or args[0] not in STARTING_VERBS:
        return
    procs = started_procs(args)
    if args[0] == "debug" and (procs == "all" or len(procs.split()) != 1):
        raise UqsError(
            f"torq.sh debug runs one process in the foreground: name exactly one "
            f"process, not `{procs}`. Nothing was started"
        )
    stack_procs.assert_known_procnames(paths, procs)
    given = start_overrides.NONE if overrides is None else overrides
    if not start_overrides.skipped(paths, given, "q_version", args[0], procs):
        env = with_interpreter(paths)
        qtree.refuse_unloadable(paths, env)
        refuse_unsupported(paths, procs, env, skippable=overrides is not None)
    occupancy.refuse_if_taken(paths, base_port, procs)
    attach_state.refuse_unverified_start(paths, procs, base_port)
    access_check.refuse_open(paths, procs)
    access_check.warn(paths, procs)


def refuse_unsupported(
    paths: UqsPaths, procs: str, env: Mapping[str, str], *, skippable: bool = True
) -> None:
    """Refuse a start whose q a started job's `q` key does not name (#2747).
    `skippable` False is a command with no `--skip-q-version-check`: its
    refusal names only QCMD (#3398).

    `procs` is torq.sh's selector: process names, or `all` - the rows that
    start with the stack. Only the jobs that declare a `q` are asked about,
    and the interpreter is asked which q it is only when one does. No q at
    all is torq.sh's to report, in its own words."""
    declaring = [d for d in read_declarations(paths.repo_root) if d.q]
    if not declaring:
        return
    if procs.strip() == "all":
        started = {r["procname"] for r in stack_procs.effective_process_rows(paths)
                   if r.get("startwithall") == "1"}  # fmt: skip
    else:
        started = set(procs.split())
    declared = {d.name: d.q for d in declaring if d.procname in started}
    if not declared or (q := q_interpreter(env)) is None:
        return
    impl = q_impl(env)
    version = q_version(str(q))
    if found := q_support.unsupported(declared, impl, version):
        raise UqsError(
            q_support.problem(
                found,
                impl,
                version,
                (
                    "set QCMD to a q it names, or start it with --skip-q-version-check "
                    "--reason REASON. Nothing was started"
                    if skippable
                    else "set QCMD to a q it names. Nothing was started"
                ),
            )
        )


def with_publisher_extras(
    paths: UqsPaths, args: Sequence[str], base_port: int | None = None
) -> list[str]:
    """`args`, plus the `-extras` an attachment's publisher needs to find a
    stack on another machine (attach_state.publisher_extras). Only a starting
    verb is changed: torq.sh's `debug` builds its line as `start` does, so the
    extras reach a debugged publisher too."""
    args = list(args)
    if not args or args[0] not in STARTING_VERBS:
        return args
    extras = attach_state.publisher_extras(paths, started_procs(args), base_port)
    if not extras:
        return args
    return [*args, *extras] if "-extras" in args else [*args, "-extras", *extras]


def started_procs(args: Sequence[str]) -> str:
    """The processes torq.sh `args` start: the words between the verb and its
    first flag (`-extras`, `-csv`), or `all` when there are none."""
    names = itertools.takewhile(lambda word: not word.startswith("-"), args[1:])
    return " ".join(names) or "all"


def resolve_profiles(
    paths: UqsPaths,
    names: str,
    extra: Sequence[str] = (),
    overrides: start_overrides.Overrides = start_overrides.NONE,
    verb: str = "start",
    dry_run: bool = False,
) -> tuple[tuple[str, ...], str]:
    """The processes `names` (comma-separated profiles) stands for, plus
    `extra` process names, and a description of the set - or a UqsError.

    A REFUSAL where a positional start only warns, and the asymmetry is
    deliberate. A positional start is an operator naming processes they chose;
    over the cap is their call, and several orderings that exceed it briefly
    are legitimate. A profile is a set THIS TREE defined and named, so one
    that cannot run is this tree's mistake to report - not theirs to discover
    when the plant resets a handle and the process wedges while reporting
    `up`.

    `extra` is processes named beside the profile (`--profile essential
    vectorize1`). They join the set as named - no closure over their inputs -
    after the profile's own members, without duplicates. The budget is checked
    on the whole set: a profile that fits plus names that do not is still a
    start that wedges. A skipped budget is recorded under the real `verb`
    (STACKB-6), and not at all for a `dry_run`, which changes nothing (STACKB-5).
    """
    members, what = profile_members(paths, names, extra)
    problem = profiles.over_budget_procs(members, what)
    if problem and not start_overrides.skipped(
        paths, overrides, "profile_budget", verb, " ".join(members), record=not dry_run
    ):
        raise UqsError(problem)
    return members, what


def profile_members(
    paths: UqsPaths, names: str, extra: Sequence[str] = ()
) -> tuple[tuple[str, ...], str]:
    """`resolve_profiles` without the budget: the set a profile names, for
    `uqs stop --profile`, which a set too big to start must still be able to
    stop (#1734). Refuses what this runtime does not declare or have."""
    wanted = [name.strip() for name in names.split(",") if name.strip()]
    if not wanted:
        raise UqsError("--profile needs at least one name")
    added = list(dict.fromkeys(extra))
    if "all" in added:
        raise UqsError(
            "--profile cannot be combined with `all` - `all` is every "
            "startwithall=1 process already; name the processes to add instead"
        )
    if added:
        stack_procs.assert_known_procnames(paths, " ".join(added))
    runtime_profiles.refuse_undeclared(paths, wanted)
    resolved = profiles.resolve(wanted)
    members = resolved + tuple(name for name in added if name not in resolved)
    what = f"profile(s) {', '.join(sorted(wanted))}" + (
        f" with {', '.join(added)}" if added else ""
    )
    runtime_profiles.refuse_what_the_runtime_lacks(paths, members, what)
    return members, what
