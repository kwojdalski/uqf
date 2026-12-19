"""A repeated `--date` is refused by every command that takes one day (#3481).

Click keeps the last of an option given twice, silently: `uqs data replay --date A --date B`
replayed B and never said A was dropped. `uqs job backfill` alone takes several days
(range_options.DatesOpt, a repeatable option); on every other command a second `--date` is a
usage error naming the command. One check, in the command class every command carries
(skip_options.SkipOptions), so a new command gets it without asking.
"""

from __future__ import annotations

from collections.abc import Sequence
from typing import Any

DATE = "--date"


def refuse_repeated(command: Any, ctx: Any, args: Sequence[str]) -> None:
    """Fail `ctx` (a usage error, exit 2) when `args` give a single-valued long option
    (not a flag, a count or a `multiple` one) more than once to a `command`. Words after
    `--` and the value of another option are not read as a flag, so `--reason --date` is a
    reason."""
    once = {
        opt
        for p in command.params
        if getattr(p, "param_type_name", "") == "option"
        and not getattr(p, "multiple", False)
        and not getattr(p, "is_flag", False)
        and not getattr(p, "count", False)
        for opt in p.opts
        if opt.startswith("--")
    }
    if not once:
        return
    given: dict[str, int] = {}
    words = iter(args)
    for word in words:
        if word == "--":
            break
        name, eq, _ = word.partition("=")
        if name in once:
            given[name] = given.get(name, 0) + 1
            if not eq:
                next(words, None)
    for name, n in given.items():
        if n > 1:
            what = "one day" if name == DATE else "one value"
            ctx.fail(
                f"{name} was given {n} times, but `{ctx.command_path}` takes {what}: "
                "pass it once"
                + (" (`uqs job backfill` alone takes several)" if name == DATE else "")
            )
