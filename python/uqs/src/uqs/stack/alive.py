"""Which processes are up: `torq.sh summary`'s answer, in two subprocesses.

torq.sh answers it one process at a time, and for each one forks some
twenty tools - awk over process.csv three times, envsubst, `hostname -i`,
pgrep twice, then netstat, grep and awk for the port - so across the ~46
processes this tree declares it is close to a thousand forks, serially,
before a single row prints. Every `uqs start` asked twice more (the
unfed-input and connection-cap warnings), and each ask also re-ran the
bootstrap, which starts q to fill the HDB. That was most of the half-minute
an ordinary command took.

This asks the operating system once: one `ps` for every command line, one
`lsof` for the listening ports of the pids that matched. It needs no
bootstrap either - it only reads, and a status check that writes the data
directory is the wrong way round.

THE SAME MATCH torq.sh makes, so the two cannot disagree about what is up:
its `findproc` is `pgrep -f "-stackid <base> -proctype <type> -procname
<name> "`, trailing space included, and a process with several matches
reports the newest pid (by start time, so a pid wrap cannot invert it).
The output is torq.sh's `TIME | PROCESS | STATUS | PID | PORT` table too,
so `listing.summary_rows` reads either.
"""

from __future__ import annotations

import re
import socket
import subprocess
import sys
import time
from collections import defaultdict
from collections.abc import Iterable
from dataclasses import dataclass
from pathlib import Path

from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths
from uqs.ps_env import ps_env
from uqs.stack import attach_state
from uqs.stack.env import build_env
from uqs.stack.placeholders import resolve_process_config
from uqs.stack.procs import effective_process_rows

log = get_logger()

HEADER = "TIME | PROCESS | STATUS | PID | PORT"


#: What torq.sh asks `hostname` for to decide a host is this machine
#: (lib/torq/torq.sh's start: `hostname -i`, `hostname -I`, `hostname -A`):
#: an address, every address, every name.
_HOSTNAME_FLAGS = ("-i", "-I", "-A")


def _hostname_text(flag: str) -> str:
    """`hostname <flag>`'s output as torq.sh's backticks capture it - stdout,
    trailing newlines dropped, whatever the exit - or "" where it cannot run.
    BSD hostname (macOS) knows none of these flags and prints nothing."""
    try:
        result = subprocess.run(
            ["hostname", flag],
            capture_output=True,
            text=True,
            errors="surrogateescape",
            check=False,
            timeout=5,
        )
    except OSError, subprocess.SubprocessError:
        return ""
    return result.stdout.rstrip("\n")


def _hostname_words(flag: str) -> set[str]:
    """`hostname <flag>`'s words, or none where it fails."""
    return set(_hostname_text(flag).split())


def torq_hostnames() -> tuple[str, str, str]:
    """`hostname -i`, `-I` and `-A`, as torq.sh reads them once per run."""
    return _hostname_text("-i"), _hostname_text("-I"), _hostname_text("-A")


def starts_here(host: str, here: tuple[str, str, str] | None = None) -> bool:
    """Whether torq.sh starts a process.csv row with this `host` on this machine:
    its own test (lib/torq/torq.sh's start), `localhost`, `hostname -i` exactly,
    or `host` as a regular expression found in `hostname -I` or `hostname -A`.
    `here` is torq_hostnames(), asked when not given.

    So an empty host starts here - an empty pattern matches anything, and on
    macOS `hostname -i` is empty too - and `127.0.0.1`, `::1` or the machine's
    own name on macOS do not: torq.sh says "does not match current hostname".
    A rule of uqs's own disagreed both ways, and start, status and stop
    reported a state torq.sh never made (STACK4-6, #3346)."""
    if host == "localhost":
        return True
    address, addresses, names = torq_hostnames() if here is None else here
    if host == address:
        return True
    for text in (addresses, names):
        try:
            if re.search(host, text):
                return True
        except re.error:
            continue
    return False


def _local_hosts() -> set[str]:
    """Names that mean this machine - loopback, its names, every address
    `hostname` gives (#2579): what replay_hdb asks of a target host. Which
    process.csv rows torq.sh starts here is starts_here's question, not this."""
    names = {"localhost", "127.0.0.1", "::1"}
    try:
        names |= {socket.gethostname(), socket.getfqdn()}
    except OSError:  # pragma: no cover - a machine with no hostname
        pass
    for flag in _HOSTNAME_FLAGS:
        names |= _hostname_words(flag)
    return names


def _process_rows(paths: UqsPaths, base_port: int | None) -> list[dict[str, str]]:
    """process.csv as the start line sees it - vendored rows, uqf's, the
    operator's overrides - resolved, without writing anything."""
    env = build_env(paths, base_port=base_port)
    return [resolve_process_config(row, env) for row in effective_process_rows(paths)]


def _elapsed(etime: str) -> int:
    """Seconds since start from ps's portable `etime`, `[[dd-]hh:]mm:ss`
    (BSD ps has no `etimes`); -1 when it is not in that form."""
    days, _, clock = etime.rpartition("-")
    parts = clock.split(":")
    if (
        not all(p.isdigit() for p in parts)
        or not 2 <= len(parts) <= 3
        or not (days or "0").isdigit()
    ):
        return -1
    seconds = 0
    for part in parts:
        seconds = seconds * 60 + int(part)
    return int(days or 0) * 86400 + seconds


def _command_lines(timeout: float | None) -> list[tuple[int, str]]:
    """(pid, full command line) for every process on the machine, oldest
    first - by start time, not pid: after the pid counter wraps, a newer
    process can have the lower pid. A `ps` that hangs past `timeout` is a
    UqsError here, for every caller (STACKB-18): one that treats the check as
    advisory catches that, never a TimeoutExpired traceback."""
    # -ww: no truncation, or a long start line loses its -procname.
    try:
        result = subprocess.run(
            ["ps", "-eww", "-o", "pid=,etime=,args="],
            capture_output=True,
            encoding=sys.getfilesystemencoding(),  # as Path spells the same bytes
            errors="surrogateescape",
            env=ps_env(),
            check=False,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired as exc:
        raise UqsError(f"listing processes did not finish within {timeout:g}s") from exc
    if result.returncode != 0:
        raise UqsError(f"ps failed ({result.returncode}): {result.stderr.strip()[:200]}")
    found = []
    for line in result.stdout.split("\n"):
        pid, etime, args = ([*line.split(None, 2), "", "", ""])[:3]
        if pid.isdigit():
            found.append((-_elapsed(etime), int(pid), args))
    return [(pid, args) for _, pid, args in sorted(found)]


def _lsof_listening(selector: list[str], timeout: float | None) -> dict[int, list[int]] | None:
    """pid -> the TCP ports it listens on, from one lsof over `selector`
    (`-p` pids, or `-iTCP:<ports>`). None when lsof is missing or hangs."""
    try:
        result = subprocess.run(
            ["lsof", "-nP", "-a", *selector, "-sTCP:LISTEN", "-Fpn"],
            capture_output=True,
            encoding=sys.getfilesystemencoding(),  # as Path spells the same bytes
            errors="surrogateescape",
            env=ps_env(),
            check=False,
            timeout=timeout,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        log.debug("lsof unavailable: {}", exc)
        return None
    ports: dict[int, list[int]] = defaultdict(list)
    pid = 0
    for line in result.stdout.splitlines():
        if line.startswith("p") and line[1:].isdigit():
            pid = int(line[1:])
        elif line.startswith("n") and pid:
            port = line.rsplit(":", 1)[-1]
            if port.isdigit() and int(port) not in ports[pid]:
                ports[pid].append(int(port))
    return ports


def _listening_ports(pids: list[int], timeout: float | None) -> dict[int, list[str]]:
    """pid -> the TCP ports it listens on, from one lsof over just those pids.

    Empty when lsof is missing or refuses: the port then comes from
    process.csv and is marked `configured`, which is what a missing port
    already meant.
    """
    if not pids:
        return {}
    found = _lsof_listening(["-p", ",".join(map(str, pids)), "-iTCP"], timeout) or {}
    return {pid: [str(port) for port in ports] for pid, ports in found.items()}


def listeners(ports: Iterable[int], timeout: float | None = None) -> dict[int, list[int]]:
    """port -> every pid listening on it, for just `ports`, from one lsof -
    whoever the process is (#2180). Empty when lsof is missing, so a caller
    that cannot look goes ahead as it did before it looked."""
    wanted = sorted({port for port in ports if port > 0})
    if not wanted:
        return {}
    found = _lsof_listening([f"-iTCP:{','.join(map(str, wanted))}"], timeout) or {}
    held: dict[int, list[int]] = defaultdict(list)
    for pid, on in sorted(found.items()):
        for port in on:
            if port in wanted:
                held[port].append(pid)
    return dict(held)


def _matches(
    paths: UqsPaths, base_port: int | None, timeout: float | None
) -> tuple[int, dict[str, list[tuple[int, str]]]]:
    """The resolved base port, and every local process this stack declares with
    the (pid, command line) of each process that matches it, oldest first."""
    commands = _command_lines(timeout)
    base_port = paths.runtime_declaration.resolve_base_port(base_port)  # torq.sh's -stackid
    found: dict[str, list[tuple[int, str]]] = {}
    rows = _process_rows(paths, base_port)
    here = (
        torq_hostnames() if any(r.get("host", "localhost") != "localhost" for r in rows) else None
    )
    for row in rows:
        if not starts_here(row.get("host", "localhost"), here):
            continue
        needle = f"-stackid {base_port} -proctype {row['proctype']} -procname {row['procname']} "
        found[row["procname"]] = [(pid, args) for pid, args in commands if needle in args + " "]
    return base_port, found


def instances(
    paths: UqsPaths, base_port: int | None = None, timeout: float | None = None
) -> dict[str, list[int]]:
    """Every local process this stack declares, with EVERY pid whose command
    line matches it, oldest first - a duplicate started by hand included, and
    one started from any process file. status_table reports the newest, as
    torq.sh does; `uqs stop` stops only those `stoppable` calls its own."""
    return {
        name: [pid for pid, _ in hits]
        for name, hits in _matches(paths, base_port, timeout)[1].items()
    }


@dataclass(frozen=True)
class Elsewhere:
    """An attachment's publisher that matches by name and stack id but was
    started from a process file that is not this stack's to stop."""

    pid: int
    #: its `-procfile`, None when its start line has none
    procfile: Path | None


def stoppable(
    paths: UqsPaths, base_port: int | None = None, timeout: float | None = None
) -> tuple[dict[str, list[int]], dict[str, list[Elsewhere]]]:
    """`instances`, split into the pids a stop may signal and the attachment
    publishers' pids it may not.

    Its own are those started from THIS tree's process.csv (`-procfile`, which
    every start line carries) or, for an attachment's publisher, from the site
    process file that attachment's native registration wrote its row into
    (attach_state.registered_process_files, #2757) - the site's torq.sh starts
    it from there. Anything else that matches -stackid/-procname - another
    checkout's or a test's stack on the same base port, or a site process file
    no attachment recorded - is never signalled (#2689). Of those, only an
    attachment publisher's under this stack id is returned: there "not
    running" would be a lie that blocks detach, so the stop names it and how
    it is stopped. Another checkout's or test stack's process on a shared base
    port is routine, and left alone without a word."""
    base_port, found = _matches(paths, base_port, timeout)
    mine = paths.generated_procs.resolve()
    registered = attach_state.registered_process_files(base_port)
    published = {p.procname for p in attach_state.publishers() if p.stack_id == base_port}
    ours: dict[str, list[int]] = {}
    others: dict[str, list[Elsewhere]] = {}
    for name, hits in found.items():
        allowed = {mine} | registered.get(name, set())
        ours[name] = [pid for pid, args in hits if _procfile(args) in allowed]
        others[name] = [
            Elsewhere(pid, _procfile(args))
            for pid, args in hits
            if name in published and _procfile(args) not in allowed
        ]
    return ours, others


def from_process_file(paths: UqsPaths, timeout: float | None = None) -> dict[str, list[int]]:
    """procname -> pids of every local process started from THIS tree's
    process.csv (`-procfile`), under ANY stack id.

    `stoppable` asks under one base port, the default unless told another, so
    a stack this tree started with `--base-port` is invisible to it; this is
    what a command that touches the tree's own data directory asks instead,
    because the data directory is the tree's whatever base port its stack
    runs under (#3172). A start line with no `-procname` is keyed by pid."""
    commands = _command_lines(timeout)
    mine = paths.generated_procs.resolve()
    found: dict[str, list[int]] = defaultdict(list)
    for pid, args in commands:
        if _procfile(args) != mine:
            continue
        words = words_of(args)
        name = next(
            (v for f, v in zip(words, words[1:], strict=False) if f == "-procname"), f"pid {pid}"
        )
        found[name].append(pid)
    return dict(found)


def process_file_stacks(paths: UqsPaths, timeout: float | None = None) -> set[int]:
    """The base ports (torq.sh's `-stackid`) this tree's running processes were
    started under - as from_process_file finds them - so a refusal can name
    the `--base-port` that stops each (#3345 ERRMSG3-1)."""
    mine = paths.generated_procs.resolve()
    found: set[int] = set()
    for _pid, args in _command_lines(timeout):
        if _procfile(args) != mine:
            continue
        words = words_of(args)
        stack = next((v for f, v in zip(words, words[1:], strict=False) if f == "-stackid"), "")
        if stack.isdigit():
            found.add(int(stack))
    return found


def words_of(args: str) -> list[str]:
    """A command line's words. Split on the space `ps` joins them with alone: str.split
    also cuts a path at U+3000, U+00A0 and every other space Unicode knows."""
    return [word for word in args.split(" ") if word]


def _procfile(args: str) -> Path | None:
    """The process.csv a start line names with `-procfile`, resolved; None without one."""
    words = words_of(args)
    for flag, value in zip(words, words[1:], strict=False):
        if flag == "-procfile":
            return Path(value).resolve()
    return None


def status_table(
    paths: UqsPaths, base_port: int | None = None, timeout: float | None = None
) -> str:
    """torq.sh summary's table: every local process, up with pid and port or down.
    `timeout` is one budget for both of its steps: lsof gets what ps left of it."""
    deadline = None if timeout is None else time.monotonic() + timeout
    found = [
        (name, pids[-1] if pids else None)
        for name, pids in instances(paths, base_port, timeout).items()
    ]
    left = None if deadline is None else max(0.1, deadline - time.monotonic())
    ports = _listening_ports([pid for _, pid in found if pid is not None], left)
    now = time.strftime("%H:%M:%S")
    lines = [HEADER]
    for name, pid in found:
        if pid is None:
            lines.append(f"{now} | {name} | down |")
        else:
            lines.append(f"{now} | {name} | up | {pid} | {' '.join(ports.get(pid, []))}")
    return "\n".join(lines) + "\n"


def running(paths: UqsPaths, base_port: int | None = None) -> set[str]:
    """The procnames that are up."""
    return {
        line.split("|")[1].strip()
        for line in status_table(paths, base_port).splitlines()[1:]
        if line.split("|")[2].strip() == "up"
    }
