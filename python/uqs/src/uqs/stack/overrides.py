"""Bundle-owned and host-owned process.csv override files."""

from __future__ import annotations

import csv
import io
from collections.abc import Callable, Iterator, Mapping
from contextlib import contextmanager
from contextvars import ContextVar
from dataclasses import replace
from pathlib import Path

from uqs import portexpr, remedy, state
from uqs.paths import PACKAGE_DIR, UqsError, UqsPaths
from uqs.runtimes import RUNTIMES
from uqs.stack.bundle_blocks import BundleError
from uqs.stack.hosts import same_host

HOST_FILE = PACKAGE_DIR / "process_overrides.csv"
BUNDLE_FILE = PACKAGE_DIR / "bundle_overrides.csv"


def read_file(path: Path) -> dict[str, dict[str, str]]:
    """*path*'s procname,field,value rows by process. A hand edit's byte-order
    mark is read past; a row without three cells is refused by file and line
    (#3244) - it crashed every command with a bare KeyError or None."""
    try:
        return _read_rows(path)
    except UnicodeDecodeError as exc:  # a hand edit's Latin-1 byte
        raise UqsError(f"{path}: not UTF-8 ({exc.reason} at byte {exc.start})") from None


def _read_rows(path: Path) -> dict[str, dict[str, str]]:
    if not path.is_file():
        return {}
    overrides: dict[str, dict[str, str]] = {}
    with path.open(newline="", encoding="utf-8-sig") as f:
        reader = csv.reader(f)
        header = next(reader, None)
        if header is None:
            return {}
        if header != ["procname", "field", "value"]:
            raise UqsError(f"{path}:1: the header must be procname,field,value, not {header}")
        for row in reader:
            if not row:
                continue
            if len(row) != 3:
                raise UqsError(
                    f"{path}:{reader.line_num}: expected procname,field,value, got {row}"
                )
            overrides.setdefault(row[0], {})[row[1]] = row[2]
    return overrides


@contextmanager
def locked(directory: Path) -> Iterator[None]:
    """Hold the lock every read-modify-write of the override files in
    *directory* takes, so two commands changing them at once queue instead
    of one writing over the other's change (#3173). Beside the host file's
    real path (#3244): checkouts sharing it through a symlink share the lock."""
    directory = (directory / HOST_FILE.name).resolve().parent
    lock = directory / ".process_overrides.lock"
    with state.locked(lock, None, lock=lock, reentrant=True):
        yield


def write_file(path: Path, overrides: dict[str, dict[str, str]]) -> None:
    """Write *overrides* as procname,field,value rows, in one rename."""
    _write_rows(path, {(p, f): v for p, fields in overrides.items() for f, v in fields.items()})


def effective(paths: UqsPaths) -> dict[str, dict[str, str]]:
    """Bundle defaults followed by this host's process overrides."""
    overrides = read_file(paths.repo_root / BUNDLE_FILE)
    for procname, fields in read_file(paths.overrides_path).items():
        overrides.setdefault(procname, {}).update(fields)
    return overrides


#: Whether a `config set`/`unset` is changing the rows in this context (`repairing`).
_REPAIRING: ContextVar[bool] = ContextVar("repairing", default=False)


@contextmanager
def repairing() -> Iterator[None]:
    """`checked` refuses no row while the block runs. The command replacing or removing a
    refused row must not be refused by it (rev r6f #1), nor by another one: two rows each
    refused the other's repair. What the command changes it judges itself, and it starts
    nothing."""
    token = _REPAIRING.set(True)
    try:
        yield
    finally:
        _REPAIRING.reset(token)


def checked(paths: UqsPaths, overrides: dict[str, dict[str, str]]) -> dict[str, dict[str, str]]:
    """`overrides` (`effective`'s), each row refused by the file it came from if torq.sh's
    eval would run it (#1041), its field is no process.csv column (#1191), or `config set`
    refuses its value - naming the command that clears it - unless `repairing`."""
    if _REPAIRING.get():
        return overrides
    from uqs.stack.carriable import refuse_override_on_disk
    from uqs.stack.site_fields import refuse_unknown_field

    host = read_file(Path(paths.overrides_path))
    refused = []
    for key, fields in overrides.items():
        name = fields.get("procname", key)
        for field, value in fields.items():
            try:
                refuse_unknown_field(field, f"it sets {key}.{field}")
                refuse_override_on_disk(key, field, value or "")
            except UqsError as exc:
                if field in host.get(key, {}):
                    source, fix = (
                        paths.overrides_path,
                        (
                            f"`uqs config unset {name} {field}` takes the row out, or "
                            f"`uqs config set {name} {field}=VALUE` replaces it"
                        ),
                    )
                else:
                    source, fix = (
                        paths.repo_root / BUNDLE_FILE,
                        (
                            f"`uqs config set {name} {field}=VALUE` overrides it on this host; "
                            "fix and reinstall the bundle that set it"
                        ),
                    )
                refused.append(f"{source}: {exc} - {fix}")
    if refused:
        raise UqsError("; ".join(refused))
    return overrides


def row_key(overrides: dict[str, dict[str, str]], procname: str) -> str:
    """The process.csv row *procname* names, which keys its overrides (#2464).

    Overrides apply by the row's own procname, so a process renamed through
    one is still keyed by the name it had: a field set under the new name
    must be written under the old one, or it is reported set and never read.
    """
    renamed = {f["procname"]: row for row, f in overrides.items() if "procname" in f}
    return renamed.get(procname, procname)


def refuse_clash(
    rows: list[dict[str, str]],
    env: Mapping[str, str],
    procname: str,
    field: str,
    value: str,
    runtime: str = "",
) -> None:
    """Refuse a value another process of *rows* (the effective process rows)
    already holds: its name, a name torq.sh cannot tell from another cell, or
    its port on this host. `runtime`, when the rows are another runtime's
    (applying), is named in the refusal."""
    try:
        refuse_taken_name([row["procname"] for row in rows], procname, field, value)
        refuse_ambiguous_name(rows, procname, field, value)
        refuse_unresolved_port(env, procname, field, value)
        refuse_taken_port(rows, env, procname, field, value, runtime or None)
    except UqsError as exc:
        if not runtime:
            raise
        raise UqsError(
            f"in the {runtime} runtime, which applies the same override: {exc}"
        ) from None


def applying(
    paths: UqsPaths, procname: str, names: Callable[[UqsPaths], list[str]]
) -> list[UqsPaths]:
    """`paths` and every other runtime whose processes (`names`) include `procname`:
    HOST_FILE is one file each runtime applies, so an override set under one is
    judged against each (cliout#7)."""
    found = [paths]
    for name in RUNTIMES:
        if name == paths.runtime:
            continue
        data = paths.torqdata.parent / RUNTIMES[name].data_dir
        other = replace(paths, runtime=name, torqdata=data)
        try:
            if procname in names(other):
                found.append(other)
        except UqsError:  # a runtime this checkout cannot compose cannot apply it either
            continue
    return found


def refuse_taken_name(names: list[str], procname: str, field: str, value: str) -> None:
    """Refuse renaming *procname* onto another process's name: process names
    are the stack's identity - discovery, ports, logs, pid files - and two
    rows sharing one leave every listing showing only one of them (#2464)."""
    if field == "procname" and value != procname and value in names:
        raise UqsError(
            f"{procname}.procname cannot be {value}: {value} is another process's name, "
            "and a process name is what discovery, ports, logs and pid files find it by"
        )


def refuse_pipeline_rename(procname: str, field: str, value: str) -> None:
    """Refuse renaming a pipeline process, *procname* its row's own (declared) name, so one
    renamed already cannot be renamed again; back to that name is allowed. torq_stream.q
    picks the job it runs by its procname (a `-job` in extras would pick it, but uqs's views
    key inputs and outputs by the declared name), so a renamed fxfeed1 ran no job."""
    from uqs.model.pipelines import PIPELINES

    if field == "procname" and value != procname and procname in {p.procname for p in PIPELINES}:
        raise UqsError(
            f"{procname}.procname cannot be {value}: {procname} is a pipeline process, which "
            "runs the job declared under that name - rename the job's declaration instead"
        )


def refuse_ambiguous_name(
    rows: list[dict[str, str]], procname: str, field: str, value: str
) -> None:
    """Refuse a new process name that is also another cell of process.csv -
    a proctype, host, port, flag or header (#3244). torq.sh finds a process's
    row with ``awk '/,NAME,/'``, so a name such as `hdb` or `localhost`
    matches several lines and every lookup for it reads the wrong field.
    The other way round too: another cell set to an existing process's name."""
    others = {row["procname"] for row in rows} - {procname}
    if field != "procname" and value in others:
        raise UqsError(
            f"{procname}.{field} cannot be {value}: {value} is another process's name, and "
            "torq.sh finds a process's row by searching for its name between commas"
        )
    if field != "procname" or value == procname:
        return
    cells = {name for row in rows for name in row}
    cells.update(v for row in rows for k, v in row.items() if k != "procname" or v != procname)
    if value in cells:
        raise UqsError(
            f"{procname}.procname cannot be {value}: {value} is also a value or "
            "column of process.csv, and torq.sh finds a process's row by searching "
            "for its name between commas - pick a name nothing else in the file uses"
        )


def refuse_unresolved_port(env: Mapping[str, str], procname: str, field: str, value: str) -> None:
    """Refuse a `{NAME}+N` port that *env* (what the stack starts with) cannot
    turn into a port: an unset or non-integer NAME, or a sum past 1..65535
    (#3244). Its shape alone passed, and the process listened nowhere."""
    if field != "port" or not portexpr.is_placeholder(value):
        return
    port = portexpr.evaluate(value, env)
    if port is None:
        raise UqsError(
            f"{procname}.port cannot be {value}: its variable is not set to a whole "
            "number in the environment the stack starts with"
        )
    if not portexpr.in_range(port):
        raise UqsError(f"{procname}.port cannot be {value}: that is {port}, not a port 1-65535")


def refuse_taken_port(
    rows: list[dict[str, str]],
    env: Mapping[str, str],
    procname: str,
    field: str,
    value: str,
    runtime: str | None = None,
) -> None:
    """Refuse a port another process of this stack already resolves to, on
    the same host: the second q to start cannot bind it, and nothing before
    the start said so (#2927). *rows* are the effective process rows and
    *env* what their placeholders resolve against. A host change moves its port too;
    `runtime` names whose rows they are when not this command's runtime's, for the remedy."""
    if field not in ("port", "host"):
        return
    own = {**next(r for r in rows if r["procname"] == procname), field: value}
    if (port := portexpr.evaluate(own.get("port"), env)) is None:
        return
    from uqs.stack import alive

    host = own.get("host")
    here = alive.torq_hostnames()

    def one_machine(other: str | None) -> bool:
        # by text or loopback (#3175), or both rows are ones torq.sh starts on this machine
        return same_host(other, host) or (
            alive.starts_here(other or "", here) and alive.starts_here(host or "", here)
        )

    for row in rows:
        if (
            row["procname"] != procname
            and one_machine(row.get("host"))
            and portexpr.evaluate(row.get("port"), env) == port
        ):
            raise UqsError(
                f"{procname}.{field} cannot be {value}: it would listen on port {port}, which "
                f"{row['procname']} already listens on - two processes cannot bind one "
                f"port; {remedy.command('process list', runtime=runtime)} shows each one's"
            )


def _rows(path: Path) -> dict[tuple[str, str], str]:
    return {
        (proc, fld): value
        for proc, fields in read_file(path).items()
        for fld, value in fields.items()
    }


def _write_rows(path: Path, rows: dict[tuple[str, str], str]) -> None:
    out = io.StringIO()
    writer = csv.writer(out, lineterminator="\n")
    writer.writerow(["procname", "field", "value"])
    writer.writerows([proc, fld, value] for (proc, fld), value in rows.items())
    state.write_atomic(path, out.getvalue())


def merge_bundle(
    root: Path,
    new_rows: list[tuple[str, str, str]],
    previous: list[list[str]],
    name: str,
) -> None:
    """Replace this bundle's rows, preserving other bundles and host choices."""
    with locked((root / HOST_FILE).parent):
        _merge_bundle(root, new_rows, previous, name)


def check_bundle(
    root: Path,
    new_rows: list[tuple[str, str, str]],
    previous: list[list[str]],
    name: str,
) -> None:
    """Refuse what merge_bundle would refuse, writing nothing: an install asks
    before its ledger claim, so a refusal leaves the tree as it found it."""
    with locked((root / HOST_FILE).parent):
        _merged(root, new_rows, previous, name)


def _merge_bundle(
    root: Path, new_rows: list[tuple[str, str, str]], previous: list[list[str]], name: str
) -> None:
    rows, host_rows, migrated = _merged(root, new_rows, previous, name)
    if not rows and not (root / BUNDLE_FILE).is_file() and not migrated:
        return
    _write_rows(root / BUNDLE_FILE, rows)
    if migrated:
        _write_rows(root / HOST_FILE, host_rows)


def _merged(
    root: Path, new_rows: list[tuple[str, str, str]], previous: list[list[str]], name: str
) -> tuple[dict[tuple[str, str], str], dict[tuple[str, str], str], bool]:
    """The bundle file's rows and the host file's once this bundle's are in, and
    whether the host file lost a migrated row. Raises on another bundle's row.
    A host row set over one this bundle installed wins when the stack starts:
    it is no conflict, and it is left as it is."""
    rows = _rows(root / BUNDLE_FILE)
    # a ledger row the bundle file already holds was installed there: an equal host row is the
    # operator's own, not a leftover (hunt 1223)
    installed = {(proc, fld) for proc, fld, _value in previous if (proc, fld) in rows}
    for proc, fld, _value in previous:
        rows.pop((proc, fld), None)
    host_rows = _rows(root / HOST_FILE)
    # Earlier installs placed bundle rows in the host file. Move rows only
    # when they still match the ledger; changed values belong to the operator.
    migrated = False
    for proc, fld, value in previous:
        if (proc, fld) not in installed and host_rows.get((proc, fld)) == value:
            host_rows.pop((proc, fld))
            migrated = True
    owned = {(proc, fld) for proc, fld, _value in previous}
    for proc, fld, value in new_rows:
        # a row this bundle installed before may since have been set over by the operator: that is
        # the operator's choice, not a conflict. A host row the bundle never installed is refused.
        if (proc, fld) not in owned and host_rows.get((proc, fld), value) != value:
            raise BundleError(
                f"{HOST_FILE}: {proc} {fld} is already {host_rows[(proc, fld)]!r}, "
                f"bundle {name} sets {value!r}"
            )
        if rows.get((proc, fld), value) != value:
            raise BundleError(
                f"{BUNDLE_FILE}: {proc} {fld} is already {rows[(proc, fld)]!r}, "
                f"bundle {name} sets {value!r}"
            )
        rows[(proc, fld)] = value
    return rows, host_rows, migrated
