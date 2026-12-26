"""An attachment's HDB, for `uqs data check` / `alter --attachment NAME` (#1755).

The operator names the attachment, not a path: every attachment already knows
its HDB, and asking a person to remember production paths is how the wrong
directory gets changed. Resolution, in order:

  1. the attachment's pinned `storage.hdb_dir`;
  2. otherwise the live wdb's `.wdb.hdbdir`, as its `probe` reports it - when
     exactly one directory is reported. Only for a read: `data check` without
     `--apply`, whose plan writes nothing (#2769).

A command that writes (`data check --apply`, `data alter`, its dry run too, as
`uqs job backfill --attachment` refuses its own plan) follows an attached
backfill's rule (`backfill.require_verified`): the attachment must be
`verified` - a detached, rolled-back or never-verified attachment's stack is
not known to be the one named, or is no longer ours to write - and must pin its
HDB, so the directory written is the one verification checked, not whichever a
wdb reports today. `--hdb DIR` stays the explicit way to name a directory
nothing has verified.

A pin that a live wdb contradicts is refused: the attachment and the stack
then disagree on which directory is the HDB, and nothing is changed until a
person says which. The commands read and write files, so they run on the
stack's host: over ssh to the attachment's `ssh` destination when it sets
one, else to `stack.host` as the current user - and on this machine without
ssh when `stack.host` IS this machine and no destination is set.

Before a change is written: no attached backfill may own the attachment
(backfill_owner), and no wdb writing that HDB may report an end-of-day reload
in progress or be within an attached backfill's end-of-day fence of its roll
(`writer_state`, #2740): an attached stack's end of day takes no uqf lock -
the fence (uqs_hdb_fence.q, #3076) is loaded only into stacks uqs runs - and a partition it
writes during a change would be left in the old shape. Each refusal names its
guardrail (hdb_write_policy.py): `data check --apply` may waive the end-of-day
fence and either command an unverified attachment, with `--override ID --reason
TEXT`; the rest never are (#3065). After: each HDB reader
serving the directory is asked to reload (`hdb_reload`), and the ones that did
not are reported.
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from uqs.attach import backfill_owner, config, journal_owner
from uqs.attach import hdb_write_policy as policy
from uqs.attach.backfill import _PIN, canonical, manifest_state, require_verified
from uqs.attach.backfill_admission import gateways_of, readers_of
from uqs.attach.backfill_coordination import EOD_GUARD
from uqs.attach.backfill_fence import fence
from uqs.attach.config import Attachment, AttachmentError
from uqs.attach.facts import Host
from uqs.attach.findings import Finding
from uqs.attach.remote import Endpoint, Ipc, IpcError
from uqs.attach.topology import Observation, observe, probe_dir
from uqs.paths import UqsError, UqsPaths, default_paths
from uqs.stack.hdb_alter import reader_row

#: This machine, as the resolution asks about it (a test replaces it).
HOST = Host()


@dataclass
class AttachedHdb:
    """Where an attachment's HDB is, how that was decided, and how to reach it."""

    att: Attachment
    hdb: str
    source: str
    #: the ssh destination, None to run on this machine
    ssh: str | None
    #: what names `ssh`, for a refusal when it cannot connect
    ssh_setting: str
    observation: Observation | None = None
    warnings: list[str] = field(default_factory=list)
    #: the guardrails a waiver lifted while resolving (`unverified-attachment`), `accepted`
    accepted: list[Finding] = field(default_factory=list)

    @property
    def table(self) -> str | None:
        """The table the commands default to: the attachment's, when it has one."""
        return self.att.tables[0].name if len(self.att.tables) == 1 else None


def _dir(probe: dict[str, Any]) -> str:
    """A wdb's `.wdb.hdbdir` as a path on its host (topology.probe_dir)."""
    return probe_dir(probe, "hdbdir")


def _same(a: str, b: str, ssh: str | None) -> bool:
    """Two names of one directory: resolved through links on this machine; on
    another, as written - its links cannot be followed from here."""
    return canonical(a) == canonical(b) if ssh is None else a == b


def ssh_destination(
    att: Attachment, host: Host = HOST, obs: Observation | None = None
) -> tuple[str | None, str]:
    """(where to ssh, the setting that says so); None when the HDB is on this machine.
    Else the stack's host, or - on a stack whose host is this machine - the one machine
    its wdbs are listed on, since their HDB is where they write (Host.elsewhere)."""
    if att.stack.ssh:
        return att.stack.ssh, f"attachment {att.name}'s ssh {att.stack.ssh!r}"
    if not host.is_local(att.stack.host):
        return att.stack.host, (
            f"attachment {att.name}'s stack.host {att.stack.host!r}, as the current user "
            "(no ssh destination is set)"
        )
    wdbs = obs.hdb_wdbs() if obs else []
    where = {host.elsewhere(p.endpoint.host, att.stack.host) for p in wdbs}
    if len(where) > 1:
        named = ", ".join(sorted(w or "this machine" for w in where))
        raise AttachmentError(
            f"attachment {att.name}'s wdbs are on {named}: which machine holds the HDB is "
            "ambiguous, so nothing is planned - set the attachment's ssh destination, or name "
            "the directory with --hdb DIR"
        )
    if where and (at := where.pop()):
        return at, f"the host {at!r} its wdbs are listed on, as the current user"
    return None, ""


def resolve(
    name: str,
    ipc: Ipc,
    root: Path | None = None,
    host: Host = HOST,
    *,
    writes: bool,
    waived: Mapping[str, str] | None = None,
    command: str = "data alter",
) -> AttachedHdb:
    """The attachment's HDB, or a refusal naming why it cannot be told - or, when
    the command `writes`, why this attachment's HDB may not be written, naming the
    guardrail (hdb_write_policy). `waived` ({id: reason}, checked for `command`) lifts
    `unverified-attachment`; the lifted finding is kept on the result as `accepted`."""
    att = config.load(name, root)
    waivers = policy.check_waivers(waived, command)
    accepted: list[Finding] = []
    if writes:
        try:
            require_verified(name, root, needs="a write to its HDB")
        except UqsError as exc:
            state = manifest_state(name, root)
            code = policy.DETACHED if state == "detached" else policy.UNVERIFIED
            policy.judge(code, name, str(exc), waivers, command, accepted, state=state)
        if not att.storage.hdb_dir:
            raise policy.HdbWriteRefused(
                policy.UNPINNED,
                f"attachment {name} pins no HDB directory (storage.hdb_dir is empty): a write "
                f"through --attachment never falls back to a live wdb's .wdb.hdbdir"
                + _PIN.format(name=name)
                + " (or name the directory with --hdb DIR)",
                command,
            )
    obs, structural = observe(att, ipc)
    warnings = []
    if structural and not obs.discovery.up:
        warnings.append(f"the stack does not answer ({structural[0].message})")
    live = {p.procname: _dir(p.probe or {}) for p in obs.hdb_wdbs()}
    live = {k: v for k, v in live.items() if v}
    pinned = att.storage.hdb_dir.rstrip("/")
    ssh, setting = ssh_destination(att, host, obs)
    if pinned:
        against = {k: v for k, v in live.items() if not _same(v, pinned, ssh)}
        if against:
            said = ", ".join(f"{k} reports {v}" for k, v in sorted(against.items()))
            raise policy.HdbWriteRefused(
                policy.PIN_CONTRADICTED,
                f"attachment {name} pins its HDB at {pinned}, but {said}: which directory is "
                "the HDB is ambiguous, so nothing is planned. If the stack moved its HDB, "
                f"re-pin it: {config.repin(name)}",
                command,
            )
        source = f"attachment {name}'s pinned storage.hdb_dir"
        return AttachedHdb(att, pinned, source, ssh, setting, obs, warnings, accepted)
    found = set(live.values())
    if len(found) != 1:
        what = "no live wdb reports one" if not found else (
            "its wdbs report different ones: "
            + ", ".join(f"{k} {v}" for k, v in sorted(live.items()))
        )  # fmt: skip
        raise AttachmentError(
            f"attachment {name} pins no HDB (storage.hdb_dir is empty) and {what} - pin it "
            f"by re-running `uqs job attachment add {name}` while its wdb is up"
        )
    (proc, hdb), *_ = live.items()
    return AttachedHdb(att, hdb, f"the live {proc}'s .wdb.hdbdir (attachment {name} pins none)",
                       ssh, setting, obs, warnings)  # fmt: skip


def require_coordinator(
    where: AttachedHdb, *, waived: Mapping[str, str] | None = None, command: str
) -> None:
    """Refuse (`no-hdb-coordinator`) a write that adds a column to an attached HDB's earlier
    partitions while the stack's own writers - its wdb, sort and compression jobs, its end of
    day - take no part in uqf's HDB write lock: nothing fences them. `waived` lifts it, recorded
    on `where.accepted`; only `uqs table apply` may waive it."""
    policy.judge(
        policy.NO_COORDINATOR,
        where.att.name,
        f"attachment {where.att.name}'s writers (its wdb, sort and compression jobs, its end of "
        "day) take no part in uqf's HDB write lock, so what writes its HDB while the column is "
        "added to the earlier partitions is not fenced",
        policy.check_waivers(waived, command),
        command,
        where.accepted,
    )


def refuse_running_writers(
    where: AttachedHdb,
    ipc: Ipc,
    root: Path | None = None,
    *,
    waived: Mapping[str, str] | None = None,
    command: str = "data alter",
    paths: UqsPaths | None = None,
) -> list[Finding]:
    """Refuse while an attached backfill owns the attachment - or a receiver or an import works on
    a journal in `paths`' status directory, from any attach root (journal_owner) - or a wdb writing
    this HDB reports an end-of-day reload in progress, or its clock is within
    EOD_GUARD of a roll - or it does not report its clock - each refusal naming its
    guardrail (hdb_write_policy). `waived` ({id: reason}) lifts `eod-fence` where
    `command` may waive it: the findings it lifted are returned, level `accepted`."""
    waivers = policy.check_waivers(waived, command)
    accepted: list[Finding] = []
    try:
        backfill_owner.refuse_while_active(where.att.name, root, then="run this command again")
        journal_owner.refuse_while_any(
            paths or default_paths(), where.att.name, then="run this command again"
        )
    except AttachmentError as exc:
        raise policy.HdbWriteRefused(policy.BACKFILL_RUNNING, str(exc), command) from None
    if where.observation is None or not where.observation.discovery.up:
        raise policy.HdbWriteRefused(
            policy.STACK_UNANSWERED,
            f"the stack of attachment {where.att.name} does not answer: whether a wdb is in "
            "its end of day cannot be checked, so nothing is written",
            command,
        )
    obs = where.observation
    for proc in [*obs.consumers, *obs.unmanaged_down]:
        if proc.proctype == "wdb" and not proc.up:
            # The attachment's own wdb writes this HDB; down, it cannot say it is
            # not about to (a restart replays and writes down), and "down" is not
            # "idle" (AD2-5, #3177). A down wdb it does not manage may write it
            # too, and cannot say where it writes (ATTACH2-1).
            raise policy.HdbWriteRefused(
                policy.WRITER_UNREACHABLE,
                f"{proc.procname} does not answer ({proc.error or 'down'}): whether it is "
                "merging into the HDB cannot be established, so nothing is written",
                command,
                accepted,
            )
    for proc in where.observation.hdb_writers():
        if not _same(_dir(proc.probe or {}), where.hdb, where.ssh):
            continue
        try:
            state = ipc.call(proc.endpoint, "writer_state", {})
        except IpcError as exc:
            raise policy.HdbWriteRefused(
                policy.WRITER_UNREACHABLE,
                f"{proc.procname} does not answer writer_state ({exc.reason}): whether it is "
                "merging into the HDB cannot be established, so nothing is written",
                command,
                accepted,
            ) from None
        if state.get("reloadcomplete") is False:
            raise policy.HdbWriteRefused(
                policy.RELOAD_IN_PROGRESS,
                f"{proc.procname} reports an end-of-day reload in progress: run this once "
                "its end of day has finished",
                command,
                accepted,
            )
        found: list[Finding] = []
        fence(state, [], EOD_GUARD, found)
        for f in found:
            if f.code not in (policy.EOD_FENCE, policy.CLOCK_UNKNOWN):
                continue
            policy.judge(
                f.code,
                f.component,
                f"{f.message}. An end of day during the change could write or reload a "
                "partition under it, so nothing is written: run this away from end of day",
                waivers,
                command,
                accepted,
                **f.facts,
            )
    return accepted


def _inform(ipc: Ipc, gateway: Endpoint, message: str) -> str:
    """Tell one gateway `message` (reloadstart or reloadend); "" when it took it,
    else why not."""
    try:
        said = ipc.call(gateway, "gateway_reload", {"message": message})
    except IpcError as exc:
        return f"{message}: {exc.reason}"
    return "" if said.get("status") == "done" else f"{message}: {said.get('detail', '')}"


def reload_readers(where: AttachedHdb, ipc: Ipc) -> list[dict[str, Any]]:
    """Ask each HDB reader serving the directory to reload; one row per reader
    discovery lists: `ok` whether it reloaded, `outcome` "reloaded", "failed"
    or "skipped" (serves something else). Called after the write: a reader that
    cannot be asked is a failed row, and every other one is still reloaded (#3177).

    The stack's gateways are told around it as a native end of day tells them
    (TorQ wdb.q informgateway): `reloadstart` before, `reloadend` after, which makes
    each re-read the dates and tables its servers hold (#3315). One row per gateway,
    "reloaded" when it took both; `reloadend` is sent even after a failed start, so no
    gateway is left holding its queries for an end of day."""
    if where.observation is None or not where.observation.discovery.up:
        return [reader_row("?", "failed", "the stack does not answer")]
    gateways = gateways_of(where.att, where.observation)
    started = {g.procname: _inform(ipc, g, "reloadstart") for g in gateways}
    out = _reload_each(where, ipc)
    for g in gateways:
        why = "; ".join(w for w in (started[g.procname], _inform(ipc, g, "reloadend")) if w)
        out.append(reader_row(g.procname, "failed" if why else "reloaded", why or "gateway"))
    return out


def _reload_each(where: AttachedHdb, ipc: Ipc) -> list[dict[str, Any]]:
    """reload_readers' rows for the HDB readers."""
    assert where.observation is not None
    out = []
    hdb = canonical(where.hdb) if where.ssh is None else Path(where.hdb)
    remote = where.ssh is not None
    for r in readers_of(where.att, where.observation, hdb, ipc, lenient=True, remote=remote):
        if r.unanswered:
            out.append(reader_row(r.procname, "failed", r.detail))
            continue
        if not r.serves:
            out.append(reader_row(r.procname, "skipped", r.detail))
            continue
        try:
            said = ipc.call(Endpoint(r.procname, r.host, r.port), "hdb_reload", {})
        except IpcError as exc:
            out.append(reader_row(r.procname, "failed", exc.reason))
            continue
        outcome = "reloaded" if said.get("status") == "reloaded" else "failed"
        out.append(reader_row(r.procname, outcome, str(said.get("detail", ""))))
    return out
