"""Finding external publishers: the connectors `uqs connector start|stop|restart|status|logs` knows.

Every connector declares itself. A `uqs.external.*_feed` module defines
`FEED = ExternalFeed(...)`, or `FEEDS = (...)` when it holds several (the two
cryptorust recorders), and `discover()` finds every one: its start options,
the tables it publishes onto, and how to start, stop and read it. The CLI builds
`connector start`'s options from what is declared here (#1776), so a connector
with options reaches the CLI with no edit to it, and `uqs job remove` takes one
away by deleting its module.

A sidecar bundle carries its own connectors (#1776): `*_feed.py` modules beside
its q jobs, copied into src/etl/connectors/<bundle>/ when it is installed and
listed in the bundle ledger, which is where `discover(root)` finds them. They
may import `uqs` and the standard library at module level and nothing else,
and must do nothing at import: they are imported on every CLI run.

What a connector `produces` is read twice, on purpose: by importing it here, and from
its text by `model.connectors` (dependencies.external_producers), below this layer.
`discover()` refuses a module where the two disagree, so the dependency warnings
cannot describe a connector other than the one that runs.
"""

from __future__ import annotations

import importlib
import importlib.util
import inspect
import os
import pkgutil
import sys
from collections.abc import Callable, Iterable, Mapping
from dataclasses import dataclass, field
from pathlib import Path
from types import ModuleType
from typing import Any

from uqs.logger import get_logger
from uqs.model.connectors import bundle_connectors, feed_names, feed_produces
from uqs.model.runtime_members import plant_tables
from uqs.model.schemas import definitions_in
from uqs.paths import TABLES_FILE, UqsError, UqsPaths

log = get_logger()

#: The parameters `connector start` has of its own; no option may take their names.
RESERVED_OPTIONS = frozenset({"name", "dry_run"})


def split(text: str) -> tuple[str, ...]:
    """A comma-separated option as a tuple, empty items dropped."""
    return tuple(s.strip() for s in text.split(",") if s.strip())


@dataclass(frozen=True)
class FeedOption:
    """One start option. `book_depth` is `--book-depth` on the command line.

    Its value resolves in one order (#1786): given, else `$env` when it names a
    variable that is set, else `default` - see external/connection.py."""

    name: str
    help: str
    type: type = str  # str or int; a `duration` option is a float
    #: a span of time, typed as a DURATION (`2s`, `500ms`) like every other uqs option; the
    #: value `start` gets, and `default`, `minimum` and `maximum`, are in seconds
    duration: bool = False
    default: Any = None  # applied by the feed when the option is not given
    many: bool = False  # comma-separated -> tuple[str, ...]
    secret: bool = False  # masked as *** in a dry run
    #: the environment variable that supplies it when it is not given ("" for none)
    env: str = ""
    #: called with (value, where it came from) before a start or a dry run;
    #: raises UqsError - naming the origin, never a secret's value - to refuse it
    validate: Callable[[Any, str], None] | None = None
    #: the default in words, where `default` is not one to print: computed by
    #: the feed (None), or a secret's
    default_help: str = ""
    #: how --help shows its value; a comma-separated one ends ",..." (#1884)
    metavar: str = ""
    #: an int option's least and greatest value (None: no bound), refused on
    #: the command line and before a start or a dry run (#3345 CLIA3-4)
    minimum: float | None = None
    maximum: float | None = None

    @property
    def flag(self) -> str:
        return "--" + self.name.replace("_", "-")

    @property
    def shown_as(self) -> str | None:
        """Its metavar: declared, else NAME,... for a comma-separated one."""
        if self.metavar:
            return self.metavar
        return f"{self.name.upper().removesuffix('S')},..." if self.many else None

    @property
    def fallback(self) -> str:
        """Where the value comes from when the option is not given, in words:
        "default $ENV, else X", "default X" or "" - rendered from `env` and
        `default` (#1893), so a help string never restates either. A secret's
        default is never printed: it says `default_help` or nothing."""
        if self.default_help:
            default = self.default_help
        elif self.secret or self.default is None:
            default = ""
        elif isinstance(self.default, tuple | list):
            default = ",".join(str(v) for v in self.default)
        else:
            default = str(self.default)
        if self.env:
            return f"default ${self.env}" + (f", else {default}" if default else "")
        return f"default {default}" if default else ""

    @property
    def described(self) -> str:
        """`help`, then `fallback`: the option's whole help (#1893)."""
        return f"{self.help}; {self.fallback}" if self.fallback else self.help

    def check_bounds(self, value: Any, origin: str) -> None:
        """Refuse a number `value` outside `minimum`..`maximum`, naming `origin`."""
        if not isinstance(value, int | float) or isinstance(value, bool):
            return
        low, high = self.minimum, self.maximum
        if (low is not None and value < low) or (high is not None and value > high):
            span = f"{low}..{high}" if high is not None else f"at least {low}"
            raise UqsError(f"{origin} {value} is out of range - give {span}")

    def _from_env(self, environ: Mapping[str, str] | None) -> str | None:
        if not self.env:
            return None
        text = (os.environ if environ is None else environ).get(self.env, "")
        return text if text.strip() else None

    def origin(self, given: Any, environ: Mapping[str, str] | None = None) -> str:
        """Where the value for `given` comes from: the flag, `$env`, or "default"."""
        if given is not None:
            return self.flag
        return f"${self.env}" if self._from_env(environ) is not None else "default"

    def value(self, given: Any, environ: Mapping[str, str] | None = None) -> Any:
        """What `start` receives for `given`, the value as typed (None: not given).

        `is None`, not truthiness: `--interval 0` or `--symbols ""` was typed,
        and reaches the feed as typed rather than as the default. Not given, a
        set `$env` comes before the default."""
        if given is None:
            given = self._from_env(environ)
            if given is None:
                return self.default
        if self.type is int and isinstance(given, str):
            try:
                given = int(given)
            except ValueError:
                raise UqsError(f"{self.flag}: ${self.env} is not an integer") from None
        return split(given) if self.many and isinstance(given, str) else given


@dataclass(frozen=True)
class ExternalFeed:
    """A publisher outside the plant: its name, its three verbs and its options."""

    name: str
    #: every declared option, defaults applied
    start: Callable[[UqsPaths, Mapping[str, Any]], int]
    #: called as stop(paths, kill=...): `kill` SIGKILLs what outlives SIGTERM (#2688)
    stop: Callable[..., int | None]
    status: Callable[[UqsPaths], dict[str, str]]
    options: tuple[FeedOption, ...] = ()
    #: table -> who feeds it, for the dependency warnings
    produces: Mapping[str, str] = field(default_factory=dict)
    #: status table title; default "<name> connector status"
    title: str = ""
    #: appended to "<name> feed started (pid N)"
    started_note: str = ""
    #: what it publishes, in a few words - beside its name in `connector`'s help
    about: str = ""

    @property
    def status_title(self) -> str:
        return self.title or f"{self.name} connector status"

    #: called with (paths, the start options) before a start or a dry run, to
    #: refuse a setting that binds to nothing - a topic no decoder declares
    check: Callable[[UqsPaths, Mapping[str, Any]], None] | None = None

    def start_options(self, given: Mapping[str, Any]) -> dict[str, Any]:
        """Every declared option for `start`: as given, else `$env`, else its default."""
        return {o.name: o.value(given.get(o.name)) for o in self.options}

    def check_bindings(
        self,
        paths: UqsPaths,
        given: Mapping[str, Any],
        origins: Mapping[str, str] | None = None,
    ) -> dict[str, Any]:
        """The start options for `given`, refused (UqsError) unless what they and
        the feed bind to agrees: each option's own check, every table the feed
        `produces` defined in the plant, then the feed's `check`. `origins`
        names where a given value came from when it was not its flag - the
        variable `--<option>-env` named (#1853).

        Run before a start and by a dry run, so a mismatch is an error naming
        the fix rather than a publisher whose rows the tickerplant drops."""
        origins = origins or {}
        for option in self.options:
            given_value = given.get(option.name)
            origin = origins.get(option.name) or option.origin(given_value)
            option.check_bounds(option.value(given_value), origin)
            if option.validate is not None:
                option.validate(option.value(given_value), origin)
        options = self.start_options(given)
        if missing := unplanted(self, paths):
            raise UqsError(
                f"feed {self.name} publishes {', '.join(missing)}, which the "
                f"{paths.runtime_declaration.name} runtime's plant ({TABLES_FILE}) "
                "does not define - the tickerplant would refuse every row. Install the "
                "bundle that declares it (`uqs job install BUNDLE`), or correct the "
                "table its connector names"
            )
        if self.check is not None:
            self.check(paths, options)
        return options

    def started(self, pid: int) -> str:
        message = f"{self.name} feed started (pid {pid})"
        return f"{message} - {self.started_note}" if self.started_note else message


def unplanted(feed: ExternalFeed, paths: UqsPaths) -> list[str]:
    """The tables `feed` produces that `paths`' runtime's plant lacks: plant_tables.q read
    now (with a bundle's tables), less what a subset runtime leaves out (runtimes#1)."""
    path = paths.repo_root / TABLES_FILE
    defined = set(definitions_in(path.read_text()) if path.is_file() else {})
    held = plant_tables(paths.runtime_declaration)
    return sorted(set(feed.produces) - (defined if held is None else defined & held))


def _feeds_in(module: ModuleType) -> tuple[ExternalFeed, ...]:
    """The feeds `module` declares, as FEED or FEEDS - each checked."""
    declared: Iterable[Any] = getattr(module, "FEEDS", ())
    if hasattr(module, "FEED"):
        declared = (*declared, module.FEED)
    feeds = tuple(f for f in declared if isinstance(f, ExternalFeed))
    for feed in feeds:
        _check_start(feed, module.__name__)
        if clash := RESERVED_OPTIONS & {o.name for o in feed.options}:
            raise UqsError(f"{module.__name__}: feed {feed.name} declares {sorted(clash)}, "
                           "which `connector start` takes for itself - rename it")  # fmt: skip
    _check_produces(module, feeds)
    return feeds


def _check_start(feed: ExternalFeed, module: str) -> None:
    """Refuse a `start` that cannot take (paths, options) - one written before #1776."""
    try:
        inspect.signature(feed.start).bind(None, {})
    except TypeError:
        raise UqsError(
            f"{module}: feed {feed.name}'s start{inspect.signature(feed.start)} must take "
            "(paths, options) - the options it declares, with their defaults applied "
            "(#1776)"
        ) from None
    except ValueError:  # no signature to read: a builtin, which is never a feed's
        pass


def _check_produces(module: ModuleType, feeds: tuple[ExternalFeed, ...]) -> None:
    """What `module` produces, imported, must be what its text says (see module doc)."""
    path = getattr(module, "__file__", None)
    if not path:
        return
    imported = {t: who for feed in feeds for t, who in feed.produces.items()}
    try:
        read, named = feed_produces(Path(path)), feed_names(Path(path))
    except ValueError as exc:
        raise UqsError(str(exc)) from None
    if named != [feed.name for feed in feeds]:
        raise UqsError(f"{module.__name__}: its feeds are named {[f.name for f in feeds]}, "
                       f"its text names {named} - write each name as a string literal")  # fmt: skip
    if read != imported:
        raise UqsError(
            f"{module.__name__}: what its feeds produce differs from what its text says - "
            f"write `produces=` as a dict of string literals or module constants"
        )


def check_options(feeds: Mapping[str, ExternalFeed]) -> dict[str, tuple[FeedOption, list[str]]]:
    """{option name: (its declaration, the feeds that take it)}, in declaration order.

    One option two feeds declare is one CLI option, so the two must agree on
    its type and `many`; their defaults stay their own."""
    out: dict[str, tuple[FeedOption, list[str]]] = {}
    for feed in feeds.values():
        for option in feed.options:
            if option.duration and option.env:
                raise UqsError(f"feed {feed.name}'s {option.flag} is a DURATION: it takes no $env")
            if option.type not in (str, int) and not (option.duration and option.type is float):
                raise UqsError(f"feed {feed.name}'s {option.flag} is a {option.type.__name__}: "
                               "an option is a str, an int or a float DURATION")  # fmt: skip
            if option.name not in out:
                out[option.name] = (option, [feed.name])
                continue
            first, takers = out[option.name]
            if first.env != option.env:
                raise UqsError(
                    f"{option.flag} is declared by feeds {takers[0]} and {feed.name} with "
                    f"different variables (${first.env or '-'} and ${option.env or '-'}) - "
                    "one CLI option reads one"
                )
            if (first.type, first.many) != (option.type, option.many):
                raise UqsError(
                    f"{option.flag} is declared by feeds {takers[0]} and {feed.name} with "
                    f"different types ({_shape(first)} and {_shape(option)}) - one CLI option "
                    "has one type"
                )
            takers.append(feed.name)
    return out


def _shape(option: FeedOption) -> str:
    return f"{option.type.__name__}{', many' if option.many else ''}"


def discover(
    root: Path | None = None, broken: dict[str, str] | None = None
) -> dict[str, ExternalFeed]:
    """Every feed a `uqs.external.*_feed` module declares, by name - and, given
    the tree's `root`, every feed an installed bundle's connectors declare.

    A bundle connector is imported from its copy in the tree, and only when
    the bundle ledger lists it, so nothing runs from a folder that merely
    exists. Its failure stays its own: this runs whenever the CLI is imported,
    so a connector that raises on import, collides with another's name or
    disagrees on a shared option is left out and recorded in `broken`
    ({feed name, or bundle/module when its text names none: why}) while every
    other connector registers. uqs's own connectors are refused outright.
    """
    found = _from_package()
    if root is None:
        return found
    for key, path in bundle_connectors(root).items():
        bundle = key.split("/")[0]
        try:
            module = _load(f"uqs_bundle_{bundle}_{path.stem}", path)
            candidate = dict(found)
            for feed in _feeds_in(module):
                if feed.name in candidate:
                    raise UqsError(f"feed {feed.name!r} is declared twice - rename one")
                candidate[feed.name] = feed
            check_options(candidate)
        except (Exception, SystemExit) as exc:  # one bundle's fault is reported, not raised
            reason = (f"connector {path.relative_to(root)} (bundle {bundle}) does not load: "
                      f"{type(exc).__name__}: {exc}")  # fmt: skip
            if broken is None:
                log.warning(reason)
            else:
                broken.update(dict.fromkeys(_names_or(path, key), reason))
            continue
        found = candidate
    return found


def _from_package() -> dict[str, ExternalFeed]:
    """Every feed a `uqs.external.*_feed` module declares, by name."""
    import uqs.external as package

    found: dict[str, ExternalFeed] = {}
    for module in pkgutil.iter_modules(package.__path__):
        if not module.name.endswith("_feed"):
            continue
        for feed in _feeds_in(importlib.import_module(f"uqs.external.{module.name}")):
            if feed.name in found:
                raise UqsError(f"external feed {feed.name!r} is declared twice - rename one")
            found[feed.name] = feed
    check_options(found)
    return found


def _load(name: str, path: Path) -> ModuleType:
    """The module at `path`, imported under `name` - which carries the bundle,
    so two bundles' modules cannot collide."""
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise UqsError(f"{path} is not a Python module")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(name, None)
        raise
    return module


def _names_or(path: Path, key: str) -> list[str]:
    """The feed names `path`'s text declares, or `key` when it names none."""
    try:
        return feed_names(path) or [key]
    except OSError, ValueError, SyntaxError:
        return [key]
