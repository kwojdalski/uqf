"""Bundle-owned and host-owned process.csv override files."""

from __future__ import annotations

import csv
import io
from collections.abc import Iterator, Mapping
from contextlib import contextmanager
from pathlib import Path

from uqs import portexpr
from uqs.paths import PACKAGE_DIR, UqsError, UqsPaths
from uqs.stack import generated
from uqs.stack.bundle_blocks import BundleError
from uqs.stack.hosts import same_host

HOST_FILE = PACKAGE_DIR / "process_overrides.csv"
BUNDLE_FILE = PACKAGE_DIR / "bundle_overrides.csv"


def read_file(path: Path) -> dict[str, dict[str, str]]:
    if not path.is_file():
        return {}
    overrides: dict[str, dict[str, str]] = {}
    with path.open(newline="") as f:
        for row in csv.DictReader(f):
            overrides.setdefault(row["procname"], {})[row["field"]] = row["value"]
    return overrides


@contextmanager
def locked(directory: Path) -> Iterator[None]:
    """Hold the lock every read-modify-write of the override files in
    *directory* takes, so two commands changing them at once queue instead
    of one writing over the other's change (#3173)."""
    busy = f"another command is changing the process overrides in {directory}"
    with generated.file_lock(directory / ".process_overrides.lock", None, busy):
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


def row_key(overrides: dict[str, dict[str, str]], procname: str) -> str:
    """The process.csv row *procname* names, which keys its overrides (#2464).

    Overrides apply by the row's own procname, so a process renamed through
    one is still keyed by the name it had: a field set under the new name
    must be written under the old one, or it is reported set and never read.
    """
    renamed = {f["procname"]: row for row, f in overrides.items() if "procname" in f}
    return renamed.get(procname, procname)


def refuse_taken_name(names: list[str], procname: str, field: str, value: str) -> None:
    """Refuse renaming *procname* onto another process's name: process names
    are the stack's identity - discovery, ports, logs, pid files - and two
    rows sharing one leave every listing showing only one of them (#2464)."""
    if field == "procname" and value != procname and value in names:
        raise UqsError(
            f"{procname}.procname cannot be {value}: {value} is another process's name, "
            "and a process name is what discovery, ports, logs and pid files find it by"
        )


def refuse_taken_port(
    rows: list[dict[str, str]], env: Mapping[str, str], procname: str, field: str, value: str
) -> None:
    """Refuse a port another process of this stack already resolves to, on
    the same host: the second q to start cannot bind it, and nothing before
    the start said so (#2927). *rows* are the effective process rows and
    *env* what their placeholders resolve against."""
    if field != "port" or (port := portexpr.evaluate(value, env)) is None:
        return
    host = next(r.get("host") for r in rows if r["procname"] == procname)
    for row in rows:
        if (
            row["procname"] != procname
            and same_host(row.get("host"), host)
            and portexpr.evaluate(row.get("port"), env) == port
        ):
            raise UqsError(
                f"{procname}.port cannot be {value}: that is port {port}, which "
                f"{row['procname']} already listens on - two processes cannot bind one "
                "port; `uqs process list` shows each one's"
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
    generated.write_text(path, out.getvalue())


def merge_bundle(
    root: Path,
    new_rows: list[tuple[str, str, str]],
    previous: list[list[str]],
    name: str,
) -> None:
    """Replace this bundle's rows, preserving other bundles and host choices."""
    with locked((root / HOST_FILE).parent):
        _merge_bundle(root, new_rows, previous, name)


def _merge_bundle(
    root: Path, new_rows: list[tuple[str, str, str]], previous: list[list[str]], name: str
) -> None:
    path = root / BUNDLE_FILE
    host_path = root / HOST_FILE
    rows = _rows(path)
    for proc, fld, _value in previous:
        rows.pop((proc, fld), None)
    host_rows = _rows(host_path)
    # Earlier installs placed bundle rows in the host file. Move rows only
    # when they still match the ledger; changed values belong to the operator.
    migrated = False
    for proc, fld, value in previous:
        if host_rows.get((proc, fld)) == value:
            host_rows.pop((proc, fld))
            migrated = True
    for proc, fld, value in new_rows:
        if (proc, fld) in host_rows and host_rows[(proc, fld)] != value:
            raise BundleError(
                f"{host_path}: {proc} {fld} is already {host_rows[(proc, fld)]!r}, "
                f"bundle {name} sets {value!r}"
            )
        if rows.get((proc, fld), value) != value:
            raise BundleError(
                f"{BUNDLE_FILE}: {proc} {fld} is already {rows[(proc, fld)]!r}, "
                f"bundle {name} sets {value!r}"
            )
        rows[(proc, fld)] = value
    if not rows and not path.is_file() and not migrated:
        return
    _write_rows(path, rows)
    if migrated:
        _write_rows(host_path, host_rows)
