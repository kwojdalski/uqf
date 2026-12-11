"""The entries in the user's crontab: one managed, commented block (#2987).

    # >>> uqs cron (managed by `uqs cron install`; edit with `uqs cron`, not by hand) >>>
    # uqs-cron-block: sha=<hash of the lines below, as installed>
    # uqs-cron: entry=deals-daily managed-by=uqs schedules=/abs/cron.toml repo=/abs/repo \
    #   tz=UTC sha=<entry>   (one line in the crontab)
    # deals-daily: job backfill upstream_trades_backfill --last 3d --source-version v1
    #   10 6 * * 1-5 UTC (06:10, Mon-Fri, UTC); log: /abs/cron/deals-daily.log
    10 6 * * 1-5 cd /abs/repo && UQS_CRON_ENTRY=deals-daily /abs/uqs cron run deals-daily
    # <<< uqs cron <<<

Read with `crontab -l` and written with `crontab -`; every line outside the
block is written back exactly as read. cron has no trailing comments - all
after the command is the command - so what traces a line back to uqs is on
comment lines: the `uqs-cron:` annotation above each schedule line, in
shell-quoted `key=value` words, names the entry, the schedules file, the
checkout and a hash of the entry as installed. The command also carries
`UQS_CRON_ENTRY=<name>`, set after the `cd` so that the uqs process - and
whatever it starts - inherits it (an assignment before `cd` would reach only
the `cd`). Paths are absolute: cron's PATH and working directory are minimal.

The block's own hash is of what was installed; a block whose lines no longer
hash to it was edited by hand, and `install` refuses it rather than lose the
edit. `findings` reports a block line no entry owns or whose entry has changed,
and any line OUTSIDE the block that calls `uqs cron run` - one uqs owns but
does not manage. None of them is ever changed here.

Another checkout's lines in the block are kept by `install` - unless their
checkout is gone (moved, re-cloned or deleted): a line that `cd`s into a
directory that is not there can never run, so `install` drops it and status
reports it as `dead` (#3253).

`crontab -l` then `crontab -` is not atomic, so `install` holds a per-user
lock across the two and reads the crontab again just before writing: a
change made in between - another install, or a `crontab -e` - is refused
rather than written over (#3253).

`COMMAND` is the crontab program; the tests replace it, and must: this machine's
real crontab holds lines that are not uqs's.
"""

from __future__ import annotations

import difflib
import hashlib
import os
import re
import shlex
import subprocess
import tempfile
from collections.abc import Iterator, Sequence
from contextlib import contextmanager
from dataclasses import dataclass, replace
from datetime import datetime
from pathlib import Path

from uqs.cron import schedule
from uqs.cron.entries import Entry
from uqs.paths import UqsError

#: The crontab program, as argv. Replaced by tests: never this machine's real one there.
COMMAND: Sequence[str] = ("crontab",)
BEGIN = "# >>> uqs cron (managed by `uqs cron install`; edit with `uqs cron`, not by hand) >>>"
END = "# <<< uqs cron <<<"
BLOCK_SHA = "# uqs-cron-block: sha="
ANNOTATION = "# uqs-cron: "
ENTRY_ENV = "UQS_CRON_ENTRY"
_CALLS_RUN = re.compile(r"\bcron\s+run\b")
_DAYS = "Sun Mon Tue Wed Thu Fri Sat".split()


class CrontabError(UqsError):
    """The crontab cannot be read, written or changed as asked."""


def entry_sha(e: Entry) -> str:
    """A short hash of the entry as written: changes when its schedule, zone or command does."""
    return hashlib.sha256(f"{e.name}\0{e.cron}\0{e.tz}\0{e.run}".encode()).hexdigest()[:12]


def _lines_sha(lines: Sequence[str]) -> str:
    return hashlib.sha256("\n".join(lines).encode()).hexdigest()[:12]


def in_words(e: Entry) -> str:
    """The schedule said plainly where it is simple - `06:10, Mon-Fri, UTC` - else the fields."""
    m, h, dom, mon, dow = e.cron.split()
    if not (m.isdigit() and h.isdigit()):
        return f"{e.cron}, {e.tz}"
    days = []
    if "/" in dow:  # a step's digits are a count, not days (#3181)
        days.append(f"weekdays {dow}")
    elif dow != "*":
        days.append(re.sub(r"\d", lambda d: _DAYS[int(d.group()) % 7], dow))
    if dom != "*":
        days.append(f"day {dom}")
    if mon != "*":
        days.append(f"month {mon}")
    return ", ".join([f"{int(h):02d}:{int(m):02d}", *(days or ["every day"]), e.tz])


@dataclass(frozen=True)
class Context:
    """What every line names: the checkout, the uqs that runs, the files and the host's zone."""

    repo: Path
    #: The uqs to run: one path, or the argv words (`python -m uqs`); shell-quoted on the line.
    uqs: str | Sequence[str]
    schedules: Path
    log_dir: Path
    host_tz: str | None
    now: datetime


def entry_lines(e: Entry, ctx: Context) -> list[str]:
    """One entry's annotation, its comments and its schedule line."""
    fields = schedule.line_schedule(e.parsed, e.tz, ctx.host_tz, ctx.now)
    tag = {
        "entry": e.name,
        "managed-by": "uqs",
        "schedules": str(ctx.schedules),
        "repo": str(ctx.repo),
        "tz": e.tz,
        "sha": entry_sha(e),
    }
    annotation = ANNOTATION + " ".join(f"{k}={shlex.quote(v)}" for k, v in tag.items())
    uqs = shlex.join([ctx.uqs] if isinstance(ctx.uqs, str) else ctx.uqs)
    command = f"cd {shlex.quote(str(ctx.repo))} && {ENTRY_ENV}={e.name} {uqs} cron run {e.name}"
    # cron reads a bare % as a newline and `\%` as a %, and unescapes nothing else: a
    # backslash is left as it is, and one before a % cannot be written at all (#3253)
    if "\\%" in command:
        raise CrontabError(
            f"entry {e.name}: its crontab line would hold a backslash before a %, which "
            f"cron cannot be given: {command}"
        )
    command = command.replace("%", "\\%")
    guard = "" if fields == e.cron else f"; fires {fields} on this host, run checks the zone"
    return [
        annotation,
        f"# {e.name}: {e.run}",
        f"#   {e.cron} {e.tz} ({in_words(e)}){guard}; log: {ctx.log_dir / (e.name + '.log')}",
        f"{fields} {command}",
    ]


def render(
    entries: dict[str, Entry], ctx: Context, kept: Sequence[Sequence[str]] = ()
) -> list[str]:
    """The whole block for `entries` and the `kept` entries' lines (another schedules
    file's), in annotation order, markers and hash included; none for neither. A line break
    inside a line would make what follows it a live crontab line: refused (#3181)."""
    groups = [*kept, *(entry_lines(e, ctx) for e in entries.values())]
    body = [line for g in sorted(groups, key=lambda g: g[0]) for line in g]
    for line in body:
        if any(ord(c) < 0x20 or ord(c) == 0x7F for c in line):
            raise CrontabError(f"a crontab line would hold a control character: {line!r}")
    return [BEGIN, BLOCK_SHA + _lines_sha(body), *body, END] if body else []


def _ours(fields: dict[str, str], ctx: Context | None) -> bool:
    """Whether an annotation is this schedules file's: another checkout's is left alone."""
    return ctx is None or fields.get("schedules", str(ctx.schedules)) == str(ctx.schedules)


def _dead(fields: dict[str, str]) -> bool:
    """Whether an annotation's checkout is gone: its line `cd`s into nothing (#3253)."""
    repo = fields.get("repo")
    return bool(repo) and not Path(repo).is_dir()


def foreign(block: Sequence[str], ctx: Context) -> list[list[str]]:
    """The block's lines for each of another schedules file's entries - another
    checkout's - as they are: `install` keeps them, and replaces only its own (#3204).
    A group whose checkout is gone is not kept: its line can never run (#3253)."""
    groups: list[list[str]] = []
    for line in block[2:-1]:
        if line.startswith(ANNOTATION) or not groups:
            groups.append([line])
        else:
            groups[-1].append(line)
    return [
        g for g in groups for a in annotations_of(g[:1])
        if not _ours(a.fields, ctx) and not _dead(a.fields)
    ]  # fmt: skip


@dataclass(frozen=True)
class Split:
    before: list[str]
    block: list[str] | None
    after: list[str]


def split(text: str) -> Split:
    """The crontab around the block, and the block (markers included), or None."""
    # Only a newline ends a line: str.splitlines also breaks at form feed, U+0085, U+2028 and
    # \x1c, which cron does not, so a user's line holding one would be cut in two (#3501).
    lines = (text[:-1] if text.endswith("\n") else text).split("\n") if text else []
    if BEGIN not in lines:
        return Split(lines, None, [])
    i = lines.index(BEGIN)
    try:
        j = lines.index(END, i)
    except ValueError:
        raise CrontabError(
            "the crontab has the start of the uqs cron block but not its end - fix it with "
            "`crontab -e` (delete the block from its first line), then `uqs cron install`"
        ) from None
    return Split(lines[:i], lines[i : j + 1], lines[j + 1 :])


@dataclass(frozen=True)
class Annotation:
    """One `uqs-cron:` comment and the schedule line beneath it."""

    fields: dict[str, str]
    line: str

    @property
    def entry(self) -> str:
        return self.fields.get("entry", "")


def annotations_of(block: Sequence[str]) -> list[Annotation]:
    """Every annotation in `block` with the first non-comment line after it."""
    out = []
    for i, line in enumerate(block):
        if not line.startswith(ANNOTATION):
            continue
        try:
            words = shlex.split(line[len(ANNOTATION) :])
        except ValueError:
            words = []
        fields = dict(w.split("=", 1) for w in words if "=" in w)
        command = next((x for x in block[i + 1 :] if not x.startswith("#")), "")
        out.append(Annotation(fields, command))
    return out


def edited(block: Sequence[str]) -> bool:
    """Whether the block's lines no longer hash to what was installed."""
    body = block[1:-1]
    if not body or not body[0].startswith(BLOCK_SHA):
        return True
    return body[0][len(BLOCK_SHA) :] != _lines_sha(body[1:])


@dataclass(frozen=True)
class Finding:
    kind: str  # unknown | stale | missing | orphan | zone | edited | dead
    entry: str
    line: str
    message: str


#: A CRON_TZ assignment line: its value.
_CRON_TZ = re.compile(r"(?m)^[ \t]*CRON_TZ[ \t]*=[ \t]*(.*?)[ \t]*$")


def printable(text: str) -> str:
    """`text` as read (`read`) made fit to print: a byte that was not UTF-8, kept as a
    surrogate for the write back, shown as the replacement character."""
    return text.encode("utf-8", errors="surrogateescape").decode("utf-8", errors="replace")


def findings(text: str, entries: dict[str, Entry], ctx: Context | None = None) -> list[Finding]:
    """`_findings`, its lines made printable."""
    return [replace(f, line=printable(f.line)) for f in _findings(text, entries, ctx)]


def _findings(text: str, entries: dict[str, Entry], ctx: Context | None = None) -> list[Finding]:
    """What in the crontab does not match the entries; reported, never changed. With `ctx`,
    another schedules file's lines are not reported, and a line whose five fields are not
    what this host's zone now needs is stale (#3181: the zone changed since install)."""
    parts = split(text)
    out = []
    if parts.block is not None:
        if edited(parts.block):
            out.append(Finding("edited", "", "", "the uqs cron block was edited by hand"))
        mine = [a for a in annotations_of(parts.block) if _ours(a.fields, ctx)]
        host = ctx.host_tz if ctx else None
        for a in mine:
            e = entries.get(a.entry)
            wanted = (
                None if e is None or ctx is None
                else schedule.line_schedule(e.parsed, e.tz, ctx.host_tz, ctx.now)
            )  # fmt: skip
            if e is None:
                out.append(Finding("unknown", a.entry, a.line,
                                   f"the crontab runs {a.entry or '(no entry)'}, which is no "
                                   "entry: `uqs cron install` removes it"))  # fmt: skip
            elif a.fields.get("sha") != entry_sha(e):
                out.append(Finding("stale", a.entry, a.line,
                                   f"{a.entry} changed since it was installed: `uqs cron "
                                   "install` writes it again"))  # fmt: skip
            elif wanted is not None and a.line.split()[:5] != wanted.split():
                out.append(Finding("stale", a.entry, a.line,
                                   f"{a.entry}'s line fires on `{' '.join(a.line.split()[:5])}` "
                                   f"but this host's zone ({host or 'unknown'}) needs "
                                   f"`{wanted}`: `uqs cron install` writes it again"))  # fmt: skip
        out += [
            Finding(
                "dead",
                a.entry,
                a.line,
                f"the crontab runs {a.entry or '(no entry)'} from {a.fields['repo']}, "
                "which is gone: `uqs cron install` removes it",
            )  # fmt: skip
            for a in annotations_of(parts.block)
            if not _ours(a.fields, ctx) and _dead(a.fields)
        ]
        named = {a.entry for a in mine}
        out += [
            Finding("missing", n, "", f"{n} is not in the crontab: `uqs cron install` adds it")
            for n in sorted(set(entries) - named)
        ]
    else:
        out += [
            Finding("missing", n, "", f"{n} is not in the crontab: `uqs cron install` adds it")
            for n in sorted(entries)
        ]
    zone = _CRON_TZ.findall("\n".join(parts.before))
    if zone and zone[-1].strip("\"' ") and (ctx is None or zone[-1].strip("\"' ") != ctx.host_tz):
        out.append(Finding("zone", "", f"CRON_TZ={zone[-1]}",
                           "a CRON_TZ line above the uqs cron block applies to every line "
                           "after it on cronie, so the entries fire in that zone, not their "
                           "own: move the block above it, or set CRON_TZ= to the host's "
                           "zone before the block"))  # fmt: skip
    for line in [*parts.before, *parts.after]:
        if not line.lstrip().startswith("#") and _CALLS_RUN.search(line) and "uqs" in line:
            out.append(Finding("orphan", "", line,
                               "a line outside the uqs cron block calls `uqs cron run`: uqs "
                               "does not manage it, and never changes it"))  # fmt: skip
    return out


def read() -> str:
    """`crontab -l`, or "" when the user has no crontab yet."""
    try:
        done = subprocess.run([*COMMAND, "-l"], capture_output=True, check=False)
    except OSError as exc:
        raise CrontabError(f"{COMMAND[0]} cannot be run: {exc}") from None
    if done.returncode:
        said = done.stderr.decode(errors="replace")
        if "no crontab" in said.lower():
            return ""
        raise CrontabError(f"`crontab -l` failed: {said.strip()}")
    # The user's crontab is theirs, in whatever bytes: a byte that is not UTF-8 is kept as a
    # lone surrogate and written back as the byte it was (see `write`), line endings as read.
    return done.stdout.decode("utf-8", errors="surrogateescape")


@contextmanager
def locked(wait: float = 30.0) -> Iterator[None]:
    """Hold this user's crontab lock: one `install` at a time, whichever checkout runs
    it, since every checkout writes the one crontab (#3253)."""
    from uqs.stack.generated import file_lock

    lock = Path(tempfile.gettempdir()) / f"uqs-crontab-{os.getuid()}.lock"
    with file_lock(lock, wait, f"another `uqs cron install` holds {lock}"):
        yield


def write_over(read_as: str, text: str) -> None:
    """`crontab -` with `text`, unless the crontab is no longer `read_as`: a change
    made since it was read - a `crontab -e`, say - is refused, never lost (#3253)."""
    if read() != read_as:
        raise CrontabError(
            "the crontab changed while `uqs cron install` was planning (a `crontab -e`, "
            "or another install?) - nothing written; run `uqs cron install` again"
        )
    write(text)


def write(text: str) -> None:
    """`crontab -`, with `text` on its stdin."""
    done = subprocess.run(
        [*COMMAND, "-"],
        input=text.encode("utf-8", errors="surrogateescape"),
        capture_output=True,
        check=False,
    )
    if done.returncode:
        raise CrontabError(f"`crontab -` failed: {done.stderr.decode(errors='replace').strip()}")


@dataclass(frozen=True)
class Install:
    before: str
    after: str

    @property
    def changed(self) -> bool:
        return self.before != self.after

    def diff(self) -> str:
        return "".join(
            difflib.unified_diff(
                printable(self.before).splitlines(keepends=True),
                printable(self.after).splitlines(keepends=True),
                "crontab (now)",
                "crontab (installed)",
            )
        )


def plan(current: str, entries: dict[str, Entry], ctx: Context) -> Install:
    """The crontab with the block replaced by the entries', every other line as it was.

    Refuses a block edited by hand, showing what the edit was against what was installed."""
    parts = split(current)
    if parts.block is not None and edited(parts.block):
        raise CrontabError(
            "the uqs cron block in the crontab was edited by hand since `uqs cron install` "
            "wrote it, so installing would lose the edit:\n"
            + "\n".join(parts.block)
            + "\nTo keep the change, make it with `uqs cron add`/`remove`; then delete the "
            "block (from its `>>> uqs cron` line to its `<<< uqs cron` line) with "
            "`crontab -e` and run `uqs cron install` again"
        )
    block = render(entries, ctx, foreign(parts.block, ctx) if parts.block else ())
    lines = [*parts.before, *block, *parts.after]
    after = "\n".join(lines) + "\n" if lines else ""
    if parts.block is None and not block:
        after = current  # nothing of ours, before or after: not even a newline changed
    return Install(current, after)
