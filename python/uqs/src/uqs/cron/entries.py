"""The scheduled entries, one TOML file per machine (#2987).

    [deals-daily]
    cron = "10 6 * * 1-5"     # standard five-field cron
    tz   = "UTC"              # optional; UTC when absent
    run  = "job backfill upstream_trades_backfill --last 3d --source-version v1"
    runtime = "uqf"           # optional; the default runtime when absent

`run` runs on the runtime `uqs cron add` was given (`uqs --runtime`), which
the entry records: cron's environment names none, and an entry checked on one
runtime must not run on another (#3253).

`run` is exactly what one would type after `uqs`, split as a shell splits it.
The file is per machine, not in the repository, because entries name
attachments: it lives beside the attachments directory (uqs.stack.attach_state's
rules - `$UQS_ATTACH_DIR`'s parent, else `$UQS_DATA_ROOT` or the checkout's
`output/`), in `cron/`, with each entry's log and outcome records. A change
holds the directory's lock from reading the file to writing it (`locked`), so
two `uqs cron add`s at once cannot lose one another's entry (#3253).

Imports only schedule.py and attach_state, both light, because guard.py reads
an entry here before anything slow loads.
"""

from __future__ import annotations

import shlex
import tomllib
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path

from uqs import state
from uqs.cron import schedule
from uqs.paths import UqsError
from uqs.runtimes import DEFAULT_RUNTIME, RUNTIMES
from uqs.stack import attach_state

FILE = "cron.toml"
#: An entry's name: the attachments' rule, so it is safe in a file name and a crontab comment.
NAME = attach_state.NAME
_KEYS = {"cron", "tz", "run", "runtime"}
#: The lock a change of the entries file holds, beside it.
LOCK = ".cron.lock"
#: How long a change waits for another to finish before it is refused.
LOCK_WAIT_SECONDS = 30.0


@dataclass(frozen=True)
class Entry:
    name: str
    cron: str
    run: str
    tz: str = schedule.DEFAULT_TZ
    #: The runtime `run` runs on: the one the entry was added and checked on.
    runtime: str = DEFAULT_RUNTIME

    @property
    def args(self) -> list[str]:
        """`run` as the words uqs is given."""
        return shlex.split(self.run)

    @property
    def parsed(self) -> schedule.Cron:
        return schedule.parse(self.cron)


def directory() -> Path:
    """Where the entries, their logs and their outcomes live: beside the attachments."""
    return attach_state.state_root().parent / "cron"


def path(root: Path | None = None) -> Path:
    return (root or directory()) / FILE


def log_path(name: str, root: Path | None = None) -> Path:
    return (root or directory()) / f"{name}.log"


def outcomes_path(name: str, root: Path | None = None) -> Path:
    return (root or directory()) / f"{name}.outcomes.jsonl"


def check_name(name: str) -> str:
    if not NAME.fullmatch(name):
        raise UqsError(
            f"{name!r} is not an entry name - lowercase letters, digits and '-', starting "
            "with a letter"
        )
    return name


def _refuse_control(name: str, what: str, text: str) -> None:
    """A line break or other control character would end the crontab comment it is written
    in, and what follows would be a live crontab line: refused, never escaped (#3181)."""
    bad = next((c for c in text if ord(c) < 0x20 or ord(c) == 0x7F), None)
    if bad is not None:
        raise UqsError(
            f"entry {name}: `{what}` holds the control character {bad!r} - one line only"
        )


def entry(
    name: str, cron: str, run: str, tz: str | None = None, runtime: str | None = None
) -> Entry:
    """An entry, checked: its name, its five fields, its zone (spelled as the zone
    database spells it) and its runtime; `run` must say something."""
    check_name(name)
    for what, text in (("cron", cron), ("run", run), ("tz", tz or "")):
        _refuse_control(name, what, text)
    if tz is not None and not tz.strip():
        raise UqsError(f"entry {name}: `tz` is empty - give an IANA zone, or leave it out for UTC")
    try:
        schedule.parse(cron)
        key = schedule.canonical(tz or schedule.DEFAULT_TZ)
        words = shlex.split(run)
    except (schedule.CronError, ValueError) as exc:
        raise UqsError(f"entry {name}: {exc}") from None
    if not words:
        raise UqsError(f"entry {name}: `run` is empty - give the uqs command to run")
    if runtime is not None and runtime not in RUNTIMES:
        raise UqsError(
            f"entry {name}: `runtime` {runtime!r} is not a runtime - one of {', '.join(RUNTIMES)}"
        )
    return Entry(
        check_name(name), " ".join(cron.split()), shlex.join(words), key,
        runtime or DEFAULT_RUNTIME,
    )  # fmt: skip


def load(root: Path | None = None, only: str | None = None) -> dict[str, Entry]:
    """Every entry by name; none when the file is not there. With `only`, just that
    entry, the others unread: one a hand edit or an upgrade left invalid does not stop
    a good entry from running."""
    file = path(root)
    try:
        data = tomllib.loads(file.read_text())
    except FileNotFoundError:
        return {}
    except (OSError, tomllib.TOMLDecodeError) as exc:
        raise UqsError(f"{file} cannot be read: {exc}") from None
    out = {}
    for name, fields in data.items():
        if only is not None and name != only:
            continue
        if not isinstance(fields, dict) or not {"cron", "run"} <= set(fields) <= _KEYS:
            raise UqsError(
                f"{file}: [{name}] takes `cron` and `run`, and optionally `tz` and `runtime` - "
                "nothing else"
            )
        wrong = [k for k, v in fields.items() if not isinstance(v, str)]
        if wrong:
            raise UqsError(
                f"{file}: [{name}] {', '.join(f'`{k}`' for k in wrong)} must be a string, e.g. "
                'run = "job backfill JOB --last 1d"'
            )
        out[name] = entry(
            name, fields["cron"], fields["run"], fields.get("tz"), fields.get("runtime")
        )
    return out


def names(root: Path | None = None) -> list[str]:
    """The entry names as written, unchecked: an invalid entry is listed, so it can be removed."""
    try:
        return list(tomllib.loads(path(root).read_text()))
    except FileNotFoundError:
        return []
    except (OSError, tomllib.TOMLDecodeError) as exc:
        raise UqsError(f"{path(root)} cannot be read: {exc}") from None


def drop(name: str, root: Path | None = None) -> None:
    """Take `name`'s table out of the file, whatever else in it is wrong; comments stay."""
    import tomlkit

    doc = tomlkit.parse(path(root).read_text())
    del doc[name]
    state.write_atomic(path(root), tomlkit.dumps(doc))


@contextmanager
def locked(root: Path | None = None) -> Iterator[None]:
    """Hold the entries file's lock: a change reads the file and writes it inside, so
    a concurrent one waits rather than writes over it (#3253)."""
    lock = (root or directory()) / LOCK
    busy = f"another `uqs cron` change holds {lock}"
    with state.locked(path(root), LOCK_WAIT_SECONDS, lock=lock, busy=busy):
        yield


def save(entries: dict[str, Entry], root: Path | None = None) -> Path:
    """Write every entry, in name order, through tomlkit; the zone and the runtime are
    always written. Through a file of this process's own, so two writers never share one."""
    import tomlkit

    doc = tomlkit.document()
    doc.add(tomlkit.comment("uqs cron entries (managed by `uqs cron add`/`remove`)"))
    for name in sorted(entries):
        e = entries[name]
        table = tomlkit.table()
        table.add("cron", e.cron)
        table.add("tz", e.tz)
        table.add("run", e.run)
        table.add("runtime", e.runtime)
        doc.add(name, table)
    file = path(root)
    state.write_atomic(file, tomlkit.dumps(doc))
    return file
