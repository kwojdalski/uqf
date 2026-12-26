"""Presets: a name for a uqs command, run by it with `uqs preset run NAME` (#3491).

    [deals-catchup]
    run     = "job backfill demo_deals_backfill --date 2026-10-19 --source-version v1"
    runtime = "uqf"                     # optional: the default runtime when absent
    note    = "one day"     # optional

`run` is exactly what one would type after `uqs`, split as a shell splits it -
the same form a cron entry's `run` takes (uqs.cron.entries).

TWO LAYERS. `runs.toml` at the repository root is tracked: the tree's shared
presets (`uqs preset add --shared`). The per-machine `runs.toml` lives beside the
cron entries - `$UQS_ATTACH_DIR`'s parent, else `$UQS_DATA_ROOT` or the
checkout's `output/`, in `runs/` - because a run may name an attachment or a
host, which are this machine's. A machine run overrides a shared run of the
same name, whole. Each run's outcomes are recorded beside the machine file,
whichever layer the run comes from.

What a job always uses (its declared source_version, on_conflict, settings,
fill_columns) is its declaration's, in q; a preset holds the invocation.
"""

from __future__ import annotations

import json
import shlex
import tomllib
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from uqs import state
from uqs.paths import UqsError, repo_root
from uqs.runtimes import DEFAULT_RUNTIME, RUNTIMES
from uqs.stack import attach_state

FILE = "runs.toml"
#: A run's name: the attachments' rule, so it is safe in a file name.
NAME = attach_state.NAME
_KEYS = {"run", "runtime", "note"}
LOCK_WAIT_SECONDS = 30.0
#: `uqs preset`'s own commands: a preset is never named as one, so `uqs preset list` is always the
#: listing and never reads like running a preset - and the name stays free for a shorthand later.
RESERVED = frozenset({"add", "run", "list", "show", "remove"})
#: The layers, most significant first.
LAYERS = ("machine", "shared")


@dataclass(frozen=True)
class Run:
    name: str
    run: str
    runtime: str = DEFAULT_RUNTIME
    note: str = ""
    #: The layer it was read from: `machine` or `shared`.
    layer: str = "machine"

    @property
    def args(self) -> list[str]:
        """`run` as the words uqs is given."""
        return shlex.split(self.run)


def machine_directory() -> Path:
    """The per-machine runs, and every run's outcomes: beside the cron entries."""
    return attach_state.state_root().parent / "runs"


def path(layer: str, machine_root: Path | None = None, repo: Path | None = None) -> Path:
    """The file a layer is kept in."""
    if layer == "shared":
        return (repo or repo_root()) / FILE
    return (machine_root or machine_directory()) / FILE


def outcomes_path(name: str, machine_root: Path | None = None) -> Path:
    return (machine_root or machine_directory()) / f"{name}.outcomes.jsonl"


def check_name(name: str) -> str:
    if not NAME.fullmatch(name):
        raise UqsError(
            f"{name!r} is not a preset name - lowercase letters, digits and '-', "
            "starting with a letter"
        )
    if name in RESERVED:
        raise UqsError(
            f"{name!r} is one of `uqs preset`'s own commands ({', '.join(sorted(RESERVED))}) - "
            "name the preset otherwise"
        )
    return name


def run(
    name: str,
    command: str,
    runtime: str | None = None,
    note: str | None = None,
    layer: str = "machine",
) -> Run:
    """A preset, checked: its name, its command (one line, something to run), its runtime."""
    check_name(name)
    for what, text in (("run", command), ("note", note or "")):
        bad = next((c for c in text if ord(c) < 0x20 or ord(c) == 0x7F), None)
        if bad is not None:
            raise UqsError(
                f"run {name}: `{what}` holds the control character {bad!r} - one line only"
            )
    try:
        words = shlex.split(command)
    except ValueError as exc:
        raise UqsError(f"run {name}: {exc}") from None
    if not words:
        raise UqsError(f"run {name}: `run` is empty - give the uqs command to run")
    if runtime is not None and runtime not in RUNTIMES:
        raise UqsError(
            f"run {name}: `runtime` {runtime!r} is not a runtime - one of {', '.join(RUNTIMES)}"
        )
    return Run(name, shlex.join(words), runtime or DEFAULT_RUNTIME, note or "", layer)


def load_layer(
    layer: str,
    machine_root: Path | None = None,
    repo: Path | None = None,
    only: str | None = None,
) -> dict[str, Run]:
    """One layer's runs by name; none when its file is not there. With `only`, just that
    run, the others unread: an invalid one does not stop another from running."""
    file = path(layer, machine_root, repo)
    try:
        data = tomllib.loads(_text(file))
    except FileNotFoundError:
        return {}
    except (OSError, tomllib.TOMLDecodeError) as exc:
        raise UqsError(f"{file} cannot be read: {exc}") from None
    out = {}
    for name, fields in data.items():
        if only is not None and name != only:
            continue
        if not isinstance(fields, dict) or not {"run"} <= set(fields) <= _KEYS:
            raise UqsError(
                f"{file}: [{name}] takes `run`, and optionally `runtime` and `note` - nothing else"
            )
        wrong = [k for k, v in fields.items() if not isinstance(v, str)]
        if wrong:
            raise UqsError(
                f"{file}: [{name}] {', '.join(f'`{k}`' for k in wrong)} must be a string, e.g. "
                'run = "job backfill JOB --last 1d"'
            )
        out[name] = run(name, fields["run"], fields.get("runtime"), fields.get("note"), layer)
    return out


def names(layer: str, machine_root: Path | None = None, repo: Path | None = None) -> list[str]:
    """A layer file's preset names as written, unchecked: a name `check_name` refuses is
    listed, so `remove` can still take it out (W18)."""
    try:
        return list(tomllib.loads(_text(path(layer, machine_root, repo))))
    except FileNotFoundError:
        return []
    except (OSError, tomllib.TOMLDecodeError) as exc:
        raise UqsError(f"{path(layer, machine_root, repo)} cannot be read: {exc}") from None


def drop(layer: str, name: str, machine_root: Path | None = None, repo: Path | None = None) -> None:
    """Take `name`'s table out of a layer file, whatever else in it is wrong; every other
    line stays, the comment above the next run's header included."""
    from uqs import toml_blocks

    file = path(layer, machine_root, repo)
    state.write_atomic(file, toml_blocks.remove(_text(file), (name,)))


def load(
    machine_root: Path | None = None, repo: Path | None = None, only: str | None = None
) -> dict[str, Run]:
    """Every run by name: the shared layer's, each overridden whole by a machine run of its name."""
    return {
        **load_layer("shared", machine_root, repo, only),
        **load_layer("machine", machine_root, repo, only),
    }


def overridden(machine_root: Path | None = None, repo: Path | None = None) -> set[str]:
    """The shared runs a machine run of the same name hides."""
    return set(load_layer("shared", machine_root, repo)) & set(
        load_layer("machine", machine_root, repo)
    )


def get(name: str, machine_root: Path | None = None, repo: Path | None = None) -> Run:
    current = load(machine_root, repo, only=name)
    if name not in current:
        raise UqsError(f"{name} is not a preset (`uqs preset list` names them)")
    return current[name]


@contextmanager
def locked(
    layer: str, machine_root: Path | None = None, repo: Path | None = None
) -> Iterator[None]:
    """Hold a layer file's lock: a change reads the file and writes it inside, so a concurrent
    one waits rather than writes over it."""
    file = path(layer, machine_root, repo)
    lock = file.parent / ".runs.lock"
    busy = f"another `uqs preset` change holds {lock}"
    with state.locked(file, LOCK_WAIT_SECONDS, lock=lock, busy=busy):
        yield


def save(
    layer: str, runs: dict[str, Run], machine_root: Path | None = None, repo: Path | None = None
) -> Path:
    """Write a layer's runs, the runtime always, a note when there is one: a new or changed
    run's table is appended or replaced, a gone one cut out, and every other line - comments,
    order, an unchanged run as it was typed - stays as it is."""
    from uqs import toml_blocks

    file = path(layer, machine_root, repo)
    try:
        text = _text(file)
    except FileNotFoundError:
        text = "# uqs presets (managed by `uqs preset add`/`remove`; see `uqs preset --help`)\n"
    except (OSError, UnicodeDecodeError) as exc:
        raise UqsError(f"{file} cannot be read: {exc}") from None
    try:
        written = load_layer(layer, machine_root, repo) if text.strip() else {}
    except UqsError:
        written = {}  # an invalid file: every run is written again
    for name in [n for n in tomllib.loads(text) if n not in runs]:
        text = toml_blocks.remove(text, (name,))
    for name in sorted(runs):
        r = runs[name]
        if written.get(name) == r:
            continue  # unchanged: as it was typed, its comments with it
        fields = {"run": r.run, "runtime": r.runtime, **({"note": r.note} if r.note else {})}
        block = toml_blocks.render((name,), fields)
        if name in tomllib.loads(text):
            text = toml_blocks.replace(text, (name,), block)
        else:
            text = toml_blocks.append(text, block)
    state.write_atomic(file, text)
    return file


def _text(file: Path) -> str:
    """The file as written: its line endings kept, a BOM (a Windows editor's) read past."""
    return file.read_bytes().decode("utf-8-sig")


def record(name: str, outcome: dict[str, Any], machine_root: Path | None = None) -> Path:
    """Append one run's outcome to its outcomes file, rotated at the cron logs' size limit."""
    from uqs.cron import retention

    file = outcomes_path(name, machine_root)
    file.parent.mkdir(parents=True, exist_ok=True)
    # the size check, the rotation and the append are one step: two runs rotating at once renamed
    # the first's fresh file over its .1 and lost the generation it had kept
    with state.locked(
        file, LOCK_WAIT_SECONDS, busy=f"another run is recording an outcome in {file}"
    ):
        retention.rotate(file)
        return state.append_lines(file, [json.dumps(outcome, sort_keys=True)])


def _of_layer(line: str, layer: str) -> dict[str, Any] | None:
    """The outcome `line` holds when it is of `layer`'s preset; one naming none is of any."""
    try:
        found = json.loads(line)
    except json.JSONDecodeError:
        return None
    return found if isinstance(found, dict) and found.get("layer", layer) == layer else None


def _generations(name: str, machine_root: Path | None) -> list[tuple[Path, list[str]]]:
    """The outcomes file and the one a rotation kept, those there are, with their lines."""
    from uqs.cron import retention

    file, found = outcomes_path(name, machine_root), []
    for at in (file, retention.rotated(file)):
        try:
            found.append((at, [ln for ln in at.read_text().split("\n") if ln.strip()]))
        except FileNotFoundError:
            continue
    return found


def last_outcome(
    name: str, layer: str = "machine", machine_root: Path | None = None
) -> dict[str, Any] | None:
    """The outcome of the last finished run of `layer`'s preset `name`, or None when it has never
    run here. The other layer's preset of that name, which it hides or is hidden by, is another."""
    for _file, lines in _generations(name, machine_root):
        for line in reversed(lines):
            if (found := _of_layer(line, layer)) is not None:
                return found
    return None


def forget(name: str, layer: str, machine_root: Path | None = None) -> None:
    """Drop the outcomes of `layer`'s preset `name`: one saved later under it has not run. The
    other layer's preset of that name keeps its own."""
    if not _generations(name, machine_root):
        return
    with state.locked(outcomes_path(name, machine_root), LOCK_WAIT_SECONDS):
        for file, lines in _generations(name, machine_root):
            left = [ln for ln in lines if _of_layer(ln, layer) is None]
            if left:
                state.write_atomic(file, "".join(f"{ln}\n" for ln in left))
            else:
                file.unlink(missing_ok=True)
