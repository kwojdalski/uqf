"""Has anything been published? Read off the stack, never taken from a flag.

A row that was published leaves a mark in several places, and no single one is
enough: the tickerplant's counters reset at end of day, a log rolls, the rdb
and wdb are cleared into the HDB. So every place is read - counters, log sizes,
buffered rows, the consumers' rows, earlier days' logs, the wdb's save directory
and the HDB, with every segment its `par.txt` names - and anything that cannot
be read counts as publication, because absence is unproven - a recorded
directory that does not exist (an unmounted volume) or cannot be listed as
much as a log that cannot be sized (#3177). An earlier day's log counts zipped
as well as as written (#2913).

The disk is read here when the stack is on this machine, and by the
tickerplant (q/disk_marks.q) when it is on another (#1651): one stack, one
host, so the tickerplant's machine holds its logs, the wdb's save directory
and the HDB. The paths are never looked for on this machine.
"""

from __future__ import annotations

import gzip
from dataclasses import dataclass, field
from fnmatch import fnmatchcase
from pathlib import Path

from uqs.attach.config import Attachment
from uqs.attach.facts import Host
from uqs.attach.remote import Ipc, IpcError
from uqs.attach.topology import Observation, Proc

#: What the plant writes into a log when it opens it, before any message.
EMPTY_LOG = 8

#: The one recorded directory that may be missing without hiding anything: the
#: wdb makes its save directory on its first save (TorQ's wdb.q checks `key
#: savedir` before using it). Every other recorded directory that is missing -
#: the HDB, the log directory - is unknown: an unmounted volume globs empty.
LAZY = "wdb save directory"


@dataclass
class Evidence:
    """Has anything been published to the tables?"""

    published: bool = False
    reasons: list[str] = field(default_factory=list)
    #: what could not be read; counted as publication, because absence is unproven
    unknown: list[str] = field(default_factory=list)


def evidence(att: Attachment, obs: Observation, host: Host, ipc: Ipc) -> Evidence:
    """Read every place a published row leaves a mark."""
    ev = Evidence()
    tp = obs.tickerplant
    probe = (tp.probe or {}) if tp else {}
    plant = tp.procname if tp else "*"
    for spec in att.tables:
        t = spec.name
        if int(probe.get("msgcount", {}).get(t, 0)) or int(probe.get("rowcount", {}).get(t, 0)):
            ev.reasons.append(f"{t}: the tickerplant counted messages")
        for f in probe.get("logfiles", {}).get(t, []):
            if int(f["size"]) < 0:  # the probe could not size it: not "empty" (ATTACH-7)
                ev.unknown.append(f"{t}: log {Path(f['name']).name} could not be sized")
            elif int(f["size"]) > EMPTY_LOG:
                ev.reasons.append(f"{t}: log {Path(f['name']).name} holds {f['size']} bytes")
        if int(probe.get("buffered", {}).get(t, 0)) > 0:
            ev.reasons.append(f"{t}: the tickerplant holds buffered rows")
        for c in obs.consumers:
            n = int((c.probe or {}).get("rows", {}).get(t, 0))
            if n > 0:
                ev.reasons.append(f"{t}: {c.procname} holds {n} row(s)")
        if host.is_local(att.stack.host):
            _on_disk(att, t, plant, ev)
        else:
            _on_stack_disk(att, t, tp, ipc, ev)
    ev.published = bool(ev.reasons or ev.unknown)
    return ev


def _on_stack_disk(att: Attachment, table: str, tp: Proc | None, ipc: Ipc, ev: Evidence) -> None:
    """`_on_disk`, read by the tickerplant on the stack's machine."""
    st, labels = att.storage, ("wdb save directory", "HDB")
    for label, root in zip(labels, (st.wdb_savedir, st.hdb_dir), strict=True):
        if not root:
            ev.unknown.append(f"{table}: no {label} was recorded for this attachment")
    if not st.tplogdir:
        ev.unknown.append(f"{table}: no tickerplant log directory was recorded")
    if tp is None or not tp.up:
        ev.unknown.append(
            f"{table}: storage is on {att.stack.host} and the tickerplant does not answer"
        )
        return
    request = {"logdir": st.tplogdir, "plant": tp.procname, "table": table,
               "dirs": [st.wdb_savedir, st.hdb_dir], "lazy": [True, False]}  # fmt: skip
    try:
        answer = ipc.call(tp.endpoint, "disk_marks", request)
    except IpcError as exc:
        ev.unknown.append(f"{table}: {tp.procname} could not read the stack's disk: {exc.reason}")
        return
    for what in answer.get("unread", []):
        ev.unknown.append(f"{table}: on {att.stack.host}, {what}")
    for log in answer.get("logs", []):
        if int(log["size"]) < 0:
            ev.unknown.append(f"{table}: an earlier log {log['name']} could not be sized")
        elif int(log["size"]) > EMPTY_LOG:
            ev.reasons.append(f"{table}: an earlier log {log['name']} holds {log['size']} bytes")
    for label, root, held in zip(
        labels, request["dirs"], answer.get("partitions", []), strict=False
    ):
        if root and held:
            ev.reasons.append(f"{table}: the {label} holds a partition of it")


def _log_size(log: Path) -> int:
    """The bytes a log holds as the plant wrote it: a gzipped one, as housekeeping
    leaves an earlier day's (scripts/processes/uqs_housekeeping_config.q's
    `tplogzip`), by the size its gzip trailer records - so an empty log is still
    empty once zipped (#2913)."""
    if log.suffix != ".gz":
        return log.stat().st_size
    with log.open("rb") as fh:
        fh.seek(-4, 2)
        size = int.from_bytes(fh.read(4), "little")
    if size > EMPTY_LOG:
        return size
    # the trailer is the size mod 2**32 (and of the last member only): a log of exactly
    # 4 GiB reads 0 there, so count what the stream holds, as far as the answer needs
    with gzip.open(log, "rb") as fh:
        return len(fh.read(EMPTY_LOG + 1))


def _segments(root: Path) -> list[Path]:
    """Where an HDB's partitions are: the HDB itself, and each directory its
    `par.txt` names, which TorQ's wdb moves a partition into (`.Q.par`). A
    relative one is read from the HDB, as q loads it. Raises OSError for a
    `par.txt` that cannot be read."""
    par = root / "par.txt"
    if not par.exists():
        return [root]
    # par.txt is the site's: its names are paths, so bytes that are not UTF-8 stay as they are
    named = [
        line.strip()
        for line in par.read_text(errors="surrogateescape").splitlines()
        if line.strip()
    ]
    return [root, *(root / n for n in named)]


def _listing(folder: Path, what: str) -> list[Path]:
    """The entries of `folder`. Raises OSError naming `what` when it does not
    exist - an unmounted volume reads as an empty one to a glob - or cannot be
    listed: either way absence is unproven (#3177)."""
    try:
        return list(folder.iterdir())
    except FileNotFoundError:
        raise OSError(f"the {what} {folder} does not exist") from None
    except OSError as exc:
        raise OSError(f"the {what} {folder} cannot be read: {exc.strerror or exc}") from None


def _there(path: Path) -> bool:
    """Is anything at `path`? Raises OSError when that cannot be told - a
    partition that cannot be looked into - rather than answering no."""
    try:
        path.lstat()
    except FileNotFoundError, NotADirectoryError:
        return False
    return True


def _unmade(folder: Path) -> bool:
    """Is `folder` provably not there yet? False when that cannot be told."""
    try:
        return not _there(folder)
    except OSError:
        return False


def _logs(att: Attachment, table: str, plant: str, ev: Evidence) -> None:
    """Earlier days' logs of `table`: <logdir>/<day>/<plant>_<table><14>[.gz]."""
    name = f"{plant}_{table}" + "?" * 14
    try:
        days = [d for d in _listing(Path(att.storage.tplogdir), "log directory") if d.is_dir()]
    except OSError as exc:
        ev.unknown.append(f"{table}: {exc}")
        return
    for day in days:
        try:
            entries = _listing(day, "log directory")
        except OSError as exc:
            ev.unknown.append(f"{table}: {exc}")
            continue
        for log in entries:
            if not (fnmatchcase(log.name, name) or fnmatchcase(log.name, f"{name}.gz")):
                continue
            try:
                size = _log_size(log)
            except OSError as exc:
                ev.unknown.append(f"{table}: the earlier log {log} cannot be read: {exc}")
                continue
            if size > EMPTY_LOG:
                ev.reasons.append(f"{table}: an earlier log {log.name} holds {size} bytes")


def _held(segment: Path, table: str, label: str) -> bool:
    """Does `segment` hold a partition of `table`? Raises OSError when that
    cannot be established."""
    held = False
    for partition in _listing(segment, label):
        try:
            held = _there(partition / table) or held
        except OSError as exc:
            why = exc.strerror or exc
            raise OSError(f"the partition {partition} cannot be read: {why}") from None
    return held


def _on_disk(att: Attachment, table: str, plant: str, ev: Evidence) -> None:
    """Earlier days' logs, the wdb's save directory and the HDB: what a published
    row leaves that the processes' own counters no longer show. A recorded
    directory that is missing or cannot be read is unknown, never empty (#3177)."""
    if att.storage.tplogdir:
        _logs(att, table, plant, ev)
    else:
        ev.unknown.append(f"{table}: no tickerplant log directory was recorded")
    for label, root in (
        ("wdb save directory", att.storage.wdb_savedir),
        ("HDB", att.storage.hdb_dir),
    ):
        if not root:
            ev.unknown.append(f"{table}: no {label} was recorded for this attachment")
            continue
        try:
            segments = _segments(Path(root))
        except OSError as exc:
            ev.unknown.append(f"{table}: the {label}'s par.txt cannot be read: {exc}")
            continue
        if label == LAZY and _unmade(Path(root)):
            continue
        what = label if label.endswith("directory") else f"{label} directory"
        held = False
        for segment in segments:
            try:
                held = _held(segment, table, what) or held
            except OSError as exc:
                ev.unknown.append(f"{table}: {exc}")
        if held:
            ev.reasons.append(f"{table}: the {label} holds a partition of it")
