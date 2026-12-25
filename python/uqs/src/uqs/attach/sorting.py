"""A table's declared TorQ sort rule, through the attachment lifecycle (#1517).

A stack's sort.csv `default` rows fit the tables it was built for. A table
attached later may lack the columns they name - and then end of day cannot sort
it. A job that knows how its table should be stored DECLARES it beside the
table (`sorting[`t;`sym`time!`p`]`, schema.parse_sorting); nothing here infers
a layout from column names. This module takes that declaration to the stack:

  PLAN    Which processes hold sort rules for the table - every managed wdb, and
          the sort / sortworker processes those wdbs name (`.wdb.sorttypes`,
          `.wdb.sortworkertypes`) - which file each reads, and what the file and
          the live `.sort.params` say for the table: the declared rows already
          (`present`), none (`add`), or other ones (`conflict`, a blocker: an
          attachment never replaces an operator's sort policy).
  APPLY   Append exactly the declared rows to the file, nothing else: a copy is
          kept first, the write is an atomic replace with the file's mode kept,
          and it is refused if the file changed since it was planned. Then each
          process reloads its own file with TorQ's own loader
          (q/sort_reload.q -> `.sort.getsortcsv`) and must report the declared
          rows live. A file written but not live is NOT configured: apply fails
          and the publisher stays stopped.
  DETACH  Remove only rows this attachment added, only while they are exactly as
          written, only when no other attachment relies on them; reload; and
          verify the live rules before calling it reverted.

TorQ's loader reads sort.csv with `("SSSB";enlist",")0:` - no comment lines, so
no marked block can live in the file. Ownership is therefore kept OUTSIDE it, in
the manifest: the exact text added, the rows, and the file's hash before and
after (op `sort_rows`, one per file and table).

A reload re-reads the WHOLE file. So it is refused when a process's live rules
for other tables differ from its file - reloading would also apply someone
else's pending edit - and the operator is told to reconcile it first.
"""

from __future__ import annotations

from pathlib import Path

from uqs.attach.config import Attachment, AttachmentError
from uqs.attach.facts import Host
from uqs.attach.manifest import (
    CREATED,
    DONE,
    EXISTING,
    FAILED,
    PENDING,
    RETAINED,
    REVERTED,
    Manifest,
    Op,
)
from uqs.attach.remote import Ipc
from uqs.attach.sort_file import (
    Key,
    add,
    as_lists,
    declared,
    describe,
    others,
    own,
    read,
    removal_problems,
    remove,
    sha,
)
from uqs.attach.sort_pending import (
    SORT_OPS,
    UNKNOWN,
    lost_write,
    probed_post,
    unknown_outcome,
)
from uqs.attach.sort_plan import Change, Reader, readers, remote_host, resolve_path, stopped
from uqs.attach.topology import Observation

# --------------------------------------------------------------------- apply


def _reload(ipc: Ipc, r: Reader, table: str, want: list[Key]) -> str:
    """Reload `r`'s rules from its own file and confirm `want` is live for `table`.
    Returns "" on success, else why not."""
    answer = ipc.call(r.proc.endpoint, "sort_reload", {"table": table})
    if answer.get("status") != "reloaded":
        return f"{answer.get('status')}: {answer.get('detail')}"
    cwd = (r.proc.probe or {}).get("cwd", "")
    if resolve_path({"sortcsv": answer.get("path", ""), "cwd": cwd}) != r.path:
        return f"it reloaded {answer.get('path')}, not {r.path}"
    live = [(x.get("att", ""), x.get("col", ""), bool(x.get("sort"))) for x in answer["rows"]]
    if live != want:
        return f"after the reload it sorts {table} by {describe(live) or 'nothing'}"
    return ""


def apply_change(
    m: Manifest, ipc: Ipc, ch: Change, expected: str, backup_dir: Path
) -> list[tuple[str, str, str, str, str]]:
    """Make `ch` true on the stack: rows into the file (`add`), then every reload it
    needs, each confirmed live. Steps as (op, process, table, outcome, detail).

    `expected` is the file's hash this write may start from. Raises AttachmentError
    (the manifest saying how far it got) when anything fails."""
    steps: list[tuple[str, str, str, str, str]] = []
    prior = m.find("sort_rows", ch.path, ch.table)
    if ch.status == "add":
        text = read(Path(ch.path))
        after = text.text + text.separator() + text.run(ch.table, ch.declared)
        pre = {"sha": expected, "expected_sha": sha(after), "rows": as_lists(ch.declared)}
        op = m.begin("sort_rows", ch.path, ch.table, pre)
        op.pre = pre  # a retry's: the file a refused or lost earlier attempt saw is not this one
        op.ownership, op.post = "", {}  # the rows are not in the file: an earlier write's are gone
        m.save()
        try:
            post = add(Path(ch.path), expected, ch.table, ch.declared, backup_dir)
        except (OSError, AttachmentError) as exc:
            m.finish(op, FAILED, note=str(exc))
            raise AttachmentError(f"sort.csv {ch.path}: {exc}") from None
        post["readers"] = [r.procname for r in ch.readers]
        m.finish(op, DONE, CREATED, post, "rows added; not live until reloaded")
        steps.append(("sort_rows", ch.path, ch.table, "created", f"{len(ch.declared)} row(s)"))
    elif ch.status == "present":
        op = prior
        if prior is not None and prior.status == PENDING and not prior.ownership:
            # an earlier apply lost track mid-write: the hash says whose rows these are, by
            # the one rule detach settles the same write by (#3343)
            found = lost_write(prior, read(Path(ch.path)).sha)
            if found == UNKNOWN:
                _, what, action = unknown_outcome(prior)
                raise AttachmentError(f"{what}: {action}, then apply again")
            ours = found == CREATED
            # not ours (the file as it was before the write): recorded as reused rows are
            # (below), which detach never removes
            adopted = {"path": ch.path, "rows": as_lists(ch.declared), "run": ""}
            post = probed_post(prior) if ours else adopted
            note = "written by this attachment" if ours else "the rows were there before its write"
            m.finish(prior, DONE, CREATED if ours else EXISTING, post, "outcome probed: " + note)
        elif prior is None or prior.status not in (DONE, RETAINED):
            op = m.begin("sort_rows", ch.path, ch.table, {"sha": ch.sha})
            post = {"path": ch.path, "rows": as_lists(ch.declared), "run": ""}
            m.finish(op, DONE, EXISTING, post, "pre-existing rows reused; never removed")
            steps.append(("sort_rows", ch.path, ch.table, "adopted", "pre-existing rows"))
        else:
            steps.append(("sort_rows", ch.path, ch.table, "already", ""))
    op = m.find("sort_rows", ch.path, ch.table)
    assert op is not None
    for r in ch.reload:
        why = _reload(ipc, r, ch.table, ch.declared)
        if why:
            op.note = f"in {ch.path}, not live on {r.procname}: {why}"
            m.save()
            raise AttachmentError(
                f"{r.procname} did not take the sort rules for {ch.table} ({why}). The rows are "
                f"in {ch.path} but a file alone is not configuration: the publisher stays "
                f"stopped. Reload it by hand (`.sort.getsortcsv[.{r.proc.proctype}.sortcsv]` on "
                f"{r.procname}) or restart it, then attach again"
            )
        steps.append(("sort_reload", r.procname, ch.table, "reloaded", "live rules confirmed"))
    if ch.reload:
        op.note = "live on " + ", ".join(r.procname for r in ch.readers)
        m.save()
    return steps


def apply_all(
    m: Manifest, ipc: Ipc, changes: list[Change], backup_dir: Path
) -> list[tuple[str, str, str, str, str]]:
    """Every change, in order; a second table's rows in a file start from the hash
    the first one's write left."""
    steps: list[tuple[str, str, str, str, str]] = []
    start: dict[str, str] = {}
    for ch in changes:
        steps += apply_change(m, ipc, ch, start.get(ch.path, ch.sha), backup_dir)
        done = m.find("sort_rows", ch.path, ch.table)
        # only a write of this run: rows already in place record the hash an earlier run left
        if ch.status == "add" and done is not None:
            start[ch.path] = done.post["sha_after"]
    return steps


def refuse_moved(changes: list[Change], expected: dict[str, str] | None) -> None:
    """A sort.csv that is not as the plan the operator confirmed saw it is a plan
    nobody saw: refuse before anything is touched."""
    if expected is None:
        return
    moved = {c.path for c in changes if c.status == "add" and expected.get(c.path) != c.sha}
    if moved:
        raise AttachmentError(
            f"{', '.join(sorted(moved))} changed since the plan you confirmed: nothing was "
            "changed - plan again and review the sort rules it shows"
        )


# -------------------------------------------------------------------- verify


def checks(
    att: Attachment, obs: Observation, ipc: Ipc, host: Host | None = None
) -> list[tuple[str, bool, str]]:
    """Read-only: the declared rows are in each file and live on each process."""
    specs = [s for s in att.tables if s.sort]
    if not specs:
        return []
    out: list[tuple[str, bool, str]] = []
    host = host or Host()
    rs = [r for r in readers(att, obs, ipc) if not stopped(r, host)]
    for spec in specs:
        want = declared(spec)
        for r in rs:
            if not r.proc.up:
                out.append((f"{r.procname} answers (it holds sort rules)", False, r.proc.error))
                continue
            live = own(r.live, spec.name)
            out.append(
                (
                    f"{r.procname}: {spec.name} is sorted by the declared rule, live",
                    live == want,
                    describe(live) or "no rows: the default rule applies",
                )
            )
        # A remote reader's sort.csv is on its machine: a file at that path here is
        # another one, and reading it would verify the wrong file (ATTACH-15).
        for path in sorted({r.path for r in rs if r.path and not remote_host(r, att, host)}):
            if not Path(path).is_file():
                continue
            try:
                rows = own(read(Path(path)).rules, spec.name)
            except AttachmentError as exc:
                out.append((f"{path} is readable", False, str(exc)))
                continue
            name = f"{path} holds the declared sort rows for {spec.name}"
            out.append((name, rows == want, describe(rows)))
    return out


# -------------------------------------------------------------------- detach


def _needed_elsewhere(
    name: str, path: str, table: str, state_dir: Path | None
) -> tuple[list[str], list[tuple[str, str]]]:
    """Other attachments whose manifests rely on the rows for `table` in `path`,
    and (name, why) for each whose manifest cannot be read - which may, so each
    is its own blocker rather than an error stopping every detach (ATTACH-10)."""
    from uqs.attach import config

    users: list[str] = []
    unread: list[tuple[str, str]] = []
    for other in config.names(state_dir):
        if other == name or not Manifest.exists(other, state_dir):
            continue
        try:
            om = Manifest.load(other, state_dir)
        except AttachmentError as exc:
            unread.append((other, str(exc)))
            continue
        if om.state in ("rolled_back", "detached"):
            continue
        if any(
            o.op in SORT_OPS and o.process == path and o.table == table
            and o.status in (DONE, PENDING, RETAINED)
            for o in om.operations
        ):  # fmt: skip
            users.append(other)
    return users, unread


def _heir(name: str, path: str, table: str, state_dir: Path | None) -> tuple[Manifest, Op] | None:
    """The first other attachment with a settled use of the rows for `table` in `path`: it
    takes them over when `name` detaches, so a detach is never refused for rows the user
    holds the plant's tables against (each blocking the other for good, #3714)."""
    from uqs.attach import config

    for other in config.names(state_dir):
        if other == name or not Manifest.exists(other, state_dir):
            continue
        try:
            om = Manifest.load(other, state_dir)
        except AttachmentError:
            continue  # `_needed_elsewhere` names it as its own blocker
        if om.state in ("rolled_back", "detached"):
            continue
        for o in om.operations:
            if o.op in SORT_OPS and (o.process, o.table, o.status) == (path, table, DONE):
                return om, o
    return None


def _hand_over(op: Op, heir: tuple[Manifest, Op], state_dir: Path | None) -> None:
    """Pass the ownership of `op`'s rows to the heir: its record becomes the creator's, with
    the creator's post, so its own detach removes them when it is the last."""
    from uqs.attach import config

    om, o = heir
    with config.locked(om.attachment, state_dir):
        om = Manifest.load(om.attachment, state_dir)
        o = om.find(o.op, o.process, o.table) or o
        o.ownership, o.post = CREATED, dict(op.post)
        o.note = "the creator detached: its rows are this attachment's to remove"
        om.save()


def _reads_here(r: Reader, att: Attachment, host: Host | None) -> bool:
    """Whether `r`'s sort.csv is on this machine, where every file this attachment changes
    is: the same path on another machine is another file (sort_plan.assess's rule)."""
    return not remote_host(r, att, host or Host())


def blockers(
    att: Attachment,
    obs: Observation,
    ipc: Ipc,
    m: Manifest,
    state_dir: Path | None,
    host: Host | None = None,
) -> list[tuple[str, str, str]]:
    """Everything that makes removing this attachment's sort rows unsafe right now:
    an operator edit to them, another attachment relying on them, a process that
    cannot be reloaded, or one whose reload would also apply someone else's edit."""
    ops = [
        o
        for o in m.operations
        if o.op in SORT_OPS and o.ownership == CREATED and o.status in (DONE, PENDING)
    ]
    if not ops:
        return []
    out: list[tuple[str, str, str]] = []
    rs = [r for r in readers(att, obs, ipc) if not stopped(r, host or Host())]
    rs = [r for r in rs if _reads_here(r, att, host)]
    for op in ops:
        removed = bool(op.post.get("removed"))
        if not removed:
            out += [
                (
                    "sort.csv",
                    p,
                    f"restore the rows in {op.process} as they were added, or remove them by hand",
                )
                for p in removal_problems(op.post, op.table)
            ]
            users, unread = _needed_elsewhere(att.name, op.process, op.table, state_dir)
            if _heir(att.name, op.process, op.table, state_dir) is not None:
                users = []  # revert hands the rows to one of them
            for user in users:
                out.append(
                    (
                        "sort.csv",
                        f"the sort.csv rows for {op.table} in {op.process} are relied on by "
                        f"attachment {user}",
                        f"detach {user} first, or keep the rows",
                    )
                )
            for user, why in unread:
                out.append(
                    (
                        "sort.csv",
                        f"whether attachment {user} relies on the sort.csv rows for {op.table} "
                        f"in {op.process} cannot be told: {why}",
                        f"repair or remove attachment {user}'s manifest, then detach again",
                    )
                )
        if not Path(op.process).is_file():
            continue
        after = [r for r in read(Path(op.process)).rules if removed or r.table != op.table]
        for r in [r for r in rs if r.path == op.process or not r.proc.up]:
            if not r.proc.up or not r.reloadable:
                out.append(
                    (
                        r.procname,
                        "cannot be asked to reload its sort rules",
                        f"start {r.procname}; or remove the rows and restart it by hand",
                    )
                )
            elif r.live and others(r.live, {op.table}) != others(after, {op.table}):
                out.append(
                    (
                        r.procname,
                        f"its live sort rules differ from {op.process} for other tables: a "
                        "reload would also apply that edit",
                        f"reconcile the file with {r.procname} first",
                    )
                )
    return out


def revert(
    att: Attachment, obs: Observation, ipc: Ipc, m: Manifest, op: Op, backup_dir: Path,
    host: Host | None = None, state_dir: Path | None = None,
) -> list[tuple[str, str, str, str, str]]:  # fmt: skip
    """Remove `op`'s rows, reload every process reading the file, and confirm the
    live rules match the file - only then is `op` reverted. Rows another attachment uses
    are not removed: they pass to it, and it removes them when it is the last."""
    steps: list[tuple[str, str, str, str, str]] = []
    if not op.post.get("removed") and (
        heir := _heir(m.attachment, op.process, op.table, state_dir)
    ):
        _hand_over(op, heir, state_dir)
        m.finish(
            op,
            RETAINED,
            note=f"rows kept: attachment {heir[0].attachment} uses them and owns them now",
        )
        return [("sort_rows", op.process, op.table, "handed over", heir[0].attachment)]
    if not op.post.get("removed"):
        # journaled first: a retry after a kill between the file and the record finds
        # its own work (sort_file.remove), not rows an operator took out
        op.post = {**op.post, "removing": True}
        m.save()
        done = remove(op.post, op.table, backup_dir)
        op.post = {**op.post, **done, "removed": True}
        op.note = "rows removed from the file; not yet reloaded"
        m.save()
        steps.append(("sort_rows", op.process, op.table, "removed", "rows removed"))
    want = own(read(Path(op.process)).rules, op.table)
    for r in [r for r in readers(att, obs, ipc) if r.path == op.process and r.proc.up]:
        if not _reads_here(r, att, host):
            continue
        why = _reload(ipc, r, op.table, want)
        if why:
            op.note = f"rows removed; {r.procname} not reloaded: {why}"
            m.save()
            raise AttachmentError(
                f"{r.procname} did not reload its sort rules ({why}); the rows are out of "
                f"{op.process} but may still be live there"
            )
        steps.append(("sort_reload", r.procname, op.table, "reloaded", "live rules confirmed"))
    m.finish(op, REVERTED, note="rows removed; live rules reloaded and verified")
    return steps
