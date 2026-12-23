"""One option or argument per concept, carrying the concept's completer (#1884).

An attachment, a target, a job, a table, a source or a component used to be
declared afresh by each command, so whether TAB offered anything depended on
the command, not the value: `job attachment show` completed attachments and
every `--attach` did not. Each concept is declared here once - its name, its
metavar and its completer - and a command adds only its own help.
test_cli_conventions.py holds every option and argument of a concept to its
completer, so a new `--attach` that forgets one fails there.
"""

from __future__ import annotations

from collections.abc import Callable
from typing import Annotated, Any

import typer
from typer.models import TyperPath

from uqs.cli.common import completion
from uqs.cli.common.choices import alternatives
from uqs.deploy.components import COMPONENTS


def _refuse_empty_attachment(value: str | None) -> str | None:
    """`--attachment ''` (an unset `$ATT`) names nothing: refused, never read as no option, which
    would act on this runtime instead."""
    if value is not None and not value.strip():
        raise typer.BadParameter("'' is not an attachment name")
    return value


def attach_opt(help: str, *, required: bool = False) -> Any:  # noqa: A002 - typer's name
    """`--attachment NAME`: a saved attachment."""
    option = typer.Option(
        "--attachment",
        metavar="ATTACHMENT",
        help=help,
        autocompletion=completion.attachments,
        callback=_refuse_empty_attachment,
    )
    return Annotated[str, option] if required else Annotated[str | None, option]


AttachmentArg = Annotated[
    str,
    typer.Argument(
        metavar="ATTACHMENT",
        help="The attachment's name, e.g. piggybank-uat",
        autocompletion=completion.attachments,
    ),
]

#: What every TARGET argument takes.
TARGET_HELP = (
    "A target in deploy_targets.toml, or a server pushed to from here (`uqs deploy history`)"
)


def target_arg(
    help: str = TARGET_HELP,  # noqa: A002
    *,
    latest: bool = False,
    flags: bool = False,
) -> Any:
    """A TARGET argument. `latest`: optional, and without it the most recent
    deployment - what every command that reads a server falls back to. `flags`:
    optional only because the connection flags may name the server instead -
    a command that changes a server falls back to nothing (#2243), so its help
    claims no default."""
    if latest and flags:
        raise ValueError("a TARGET falls back to the latest deployment or to nothing, not both")
    if latest:
        help = f"{help}; default: the most recent deployment"
    argument = typer.Argument(
        metavar="TARGET", help=help, autocompletion=completion.targets, show_default=False
    )
    return Annotated[str | None, argument] if latest or flags else Annotated[str, argument]


#: A TARGET a command needs named: one it changes.
TargetArg = target_arg()
#: A TARGET a command may leave out, for the most recent deployment.
LatestTargetArg = target_arg(latest=True)


def target_opt(flag: str, help: str) -> typer.models.OptionInfo:  # noqa: A002
    """An option naming a target (`uqs --target`, `query --tunnel`)."""
    return typer.Option(flag, metavar="TARGET", help=help, autocompletion=completion.targets)


def job_arg(
    help: str,  # noqa: A002
    complete: Callable[..., Any] = completion.jobs,
    *,
    required: bool = True,
) -> Any:
    """A JOB argument; `complete` narrows it - streaming jobs, bounded workers."""
    argument = typer.Argument(metavar="JOB", help=help, autocompletion=complete)
    return Annotated[str, argument] if required else Annotated[str | None, argument]


def table_arg(help: str) -> Any:  # noqa: A002
    """A TABLE argument: one plant table."""
    return Annotated[
        str, typer.Argument(metavar="TABLE", help=help, autocompletion=completion.plant_table)
    ]


def tables_opt(flag: str, help: str) -> Any:  # noqa: A002
    """A comma-separated list of plant tables."""
    option = typer.Option(
        flag, metavar="TABLE,...", help=help, autocompletion=completion.plant_tables
    )
    return Annotated[str | None, option]


def profile_opt(help: str, *, required: bool = False) -> Any:  # noqa: A002
    """`--profile`: a start profile."""
    option = typer.Option("--profile", help=help, autocompletion=completion.profiles)
    return Annotated[str, option] if required else Annotated[str | None, option]


SourceArg = Annotated[
    str,
    typer.Argument(
        metavar="SOURCE",
        help="The source, as src/etl/sources/<source>.q names it",
        autocompletion=completion.sources,
    ),
]
SourcesArg = Annotated[
    list[str],
    typer.Argument(
        metavar="SOURCE...", help="The sources to check, by name", autocompletion=completion.sources
    ),
]

#: What each bundled component is, where its name does not say.
COMPONENT_NOTES = {"q": "PeachQ", "python": "CPython"}
ComponentArg = Annotated[
    str,
    typer.Argument(
        metavar="COMPONENT",
        help=f"The component to build: {alternatives(COMPONENTS, COMPONENT_NOTES)}",
        autocompletion=completion.choices(*COMPONENTS),
    ),
]


def limit_opt(help: str, *, most: int | None = None, show_default: bool = True) -> Any:  # noqa: A002
    """`--limit N`, how many records to show, validated one way on every command (#3088
    item 50): at least 1, and at most `most` where there is a cap. A count out of range is
    a usage error, never clamped in silence or refused later by what reads it."""
    option = typer.Option("--limit", min=1, max=most, help=help, show_default=show_default)
    return Annotated[int, option]


def lines_opt(help: str) -> Any:  # noqa: A002
    """`--lines/-l N`, how many lines of a log to show, validated one way (#3088 item 50):
    0 or more - 0 shows none of the history, a negative count is a usage error."""
    return Annotated[int, typer.Option("--lines", "-l", min=0, help=help)]


def _empty_refusal(param: Any, noun: str = "path") -> str:
    flag = param.opts[0] if param is not None and param.opts else None
    out = f", or leave {flag} out" if flag and not param.required else ""
    return f"is empty - give a {noun}{out}"


def refuse_empty_text(param: typer.CallbackParam, value: Any) -> Any:
    """A `callback` doing NonEmptyPath's refusal for a path option taken as text,
    where another command's option of that name is text too (one name, one value
    type: test_cli_conventions.py rule 3)."""
    if isinstance(value, str) and not value.strip():
        raise typer.BadParameter(_empty_refusal(param), param=param)
    return value


def refuse_empty_value(ctx: typer.Context, param: typer.CallbackParam, value: Any) -> Any:
    """`refuse_empty_text` for an option that takes any text, or several (`--consumer`): an empty
    one - an unset `$HOST` - is refused, never read as the option not given (which would act on
    localhost, or the runtime's own, instead). A default of "" is the option not given."""
    source = ctx.get_parameter_source(param.name or "")  # typer vendors click: compare by name
    if source is not None and source.name == "DEFAULT":
        return value
    values = value if isinstance(value, list) else [value]
    if any(isinstance(v, str) and not v.strip() for v in values):
        raise typer.BadParameter(_empty_refusal(param, "value"), param=param)
    return value


class NonEmptyPath(TyperPath):
    """A path option's value, but an empty one refused by name rather than read as
    `.` - what Path("") is - so `--hdb ""` never acts on the working directory
    (#3063, #3246). Every path option takes it (#3345 CLIA3-1): `--stop-file ""`
    named the working directory, which always exists, so every run stopped.
    Not given, the option keeps its own default."""

    def convert(self, value: Any, param: Any, ctx: Any) -> Any:
        if isinstance(value, str) and not value.strip():
            self.fail(_empty_refusal(param), param, ctx)
        return super().convert(value, param, ctx)
