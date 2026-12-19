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
#: The range options, which Click also keeps the last of when one is repeated.
ONCE = (DATE, "--from", "--to", "--last", "--days")


def refuse_repeated(command: Any, ctx: Any, args: Sequence[str]) -> None:
    """Fail `ctx` (a usage error, exit 2) when `args` give `--date`, `--from`, `--to`,
    `--last` or `--days` more than once to a `command` whose such option takes one value.
    Words after `--` and the value of another option are not read as a flag, so
    `--reason --date` is a reason."""
    once = {
        opt
        for p in command.params
        if not getattr(p, "multiple", False)
        for opt in getattr(p, "opts", ())
        if opt in ONCE
    }
    if not once:
        return
    takes_value = {
        opt
        for p in command.params
        if getattr(p, "param_type_name", "") == "option"
        and not getattr(p, "is_flag", False)
        and not getattr(p, "count", False)
        for opt in p.opts
        if opt not in once
    }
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
        elif name in takes_value and not eq:
            next(words, None)
    for name, n in given.items():
        if n > 1:
            what = "one day" if name == DATE else "one value"
            ctx.fail(
                f"{name} was given {n} times, but `{ctx.command_path}` takes {what}: "
                "pass it once"
                + (" (`uqs job backfill` alone takes several)" if name == DATE else "")
            )
