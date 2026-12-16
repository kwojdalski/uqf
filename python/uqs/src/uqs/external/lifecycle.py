"""The lifecycle every external publisher shares: a detached process and its pid file.

Kafka, cryptorust's two recorders and bundles' connectors are processes this repository
starts but TorQ does not - they are not `process.csv` rows - so each needs
the same four things: start it detached with its output in a log, remember
its pid, say whether it is still alive, and stop it. Each feed module carried
its own copy of all four; they now share this one, and keep only what is
genuinely theirs - the command line, the environment, and what their status
says beyond running/pid/log (#715).

What the copies differed on is kept as a choice, not flattened:

  new_session   Kafka and the bundle feeds start in a new session, so a shell's
                Ctrl-C or hang-up does not reach them; the cryptorust
                recorders never did, and still do not.
  stop          a feed with no pid file logs "not running" (Kafka, the bundles')
                or raises it (the recorders) - `missing_ok` says which.

The pid file holds the pid and, on its second line, the process's identity -
its start time and argv: on Linux the kernel's start time in ticks since
boot, elsewhere ps's lstart (see `process_identity`, #1167). A pid alone
outlives the process: once the OS gives it to something else, `running` would say the feed
is up and `stop` would SIGTERM a stranger (#1043). A pid whose identity no
longer matches, or a file with no identity to check, is stale: it is never
signalled. Only the start time is compared - the kernel's ticks on Linux, ps's
lstart elsewhere: it is fixed at fork, while the argv can be recorded
mid-exec, before the kernel has set it (#1398), and changes when a launcher
script execs its real program (#1492). The argv is kept for the operator and
for telling a formatting-only mismatch from a stranger.

`ps` prints the start time in the caller's locale and timezone, so the
identity is always read under a fixed one: a feed started from an en_GB
terminal and stopped from cron is the same process (#1055). A pid file
written before that, in another environment - or on Linux before #1167,
with ps's lstart - can mismatch on the start time's form alone; when the
live process's command line is the one recorded it is neither signalled nor
forgotten - its pid file stays and the operator decides.
"""

from __future__ import annotations

import os
import subprocess
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path

from uqs import state
from uqs.liveness import process_state
from uqs.logger import get_logger
from uqs.paths import UqsError
from uqs.process_stop import stop_pids

log = get_logger()

#: Bound at import, so a test that stubs `subprocess.run` for a cargo build
#: does not also stub the ps that identifies the process it spawned.
_run = subprocess.run

#: How long `stop` waits for a SIGTERMed process to exit. A Kafka consumer
#: leaving its group takes a poll interval and a round trip; a restart that
#: started the next one sooner would race the old one for the partitions.
STOP_GRACE_SECONDS = 15.0

#: How long a connector's start waits for it to stay up before calling it
#: started: a configuration it refuses exits at once (#3007). Every connector
#: passes it (#3176); `start` keeps 0 for callers that poll on their own.
START_SETTLE_SECONDS = 2.0

#: The locale and timezone every identity is read in, whoever asks (#1055).
_PS_ENV = {"LC_ALL": "C", "TZ": "UTC0"}


def _ps(pid: int, *fields: str, fixed: bool = True) -> str | None:
    """ps's `fields` for `pid`, whitespace-normalised; None when it has none."""
    args = ["ps"] + [a for f in fields for a in ("-o", f"{f}=")] + ["-p", str(pid)]
    try:
        out = _run(  # noqa: S603
            args,
            capture_output=True,
            text=True,
            check=False,
            env={**os.environ, **_PS_ENV} if fixed else None,
        ).stdout
    except OSError:
        return None
    return " ".join(out.split()) or None


#: How many whitespace-separated fields ps's lstart has in the C locale:
#: "Tue Oct 20 19:43:43 2026". The identity's argv follows them.
_LSTART_FIELDS = 5

#: Where Linux keeps each process's start time as the kernel stored it.
_PROC = Path("/proc")


def _boot_ticks(pid: int) -> str | None:
    """`pid`'s start time as Linux stores it - clock ticks since boot, field 22
    of /proc/<pid>/stat - or None where there is no /proc (macOS).

    Linux's `ps -o lstart` is not this number: it adds it to a boot time ps
    derives from the wall clock at the moment it runs, so one process's lstart
    can move by a second between two calls - and stop would then refuse the
    feed it started as "another process" (#1167). The ticks never move."""
    try:
        stat = (_PROC / str(pid) / "stat").read_text()
    except OSError:
        return None
    # Field 2, the command name, is parenthesised and may itself hold spaces
    # or ")": the fixed fields start after the LAST ")", at field 3.
    fields = stat[stat.rfind(")") + 1 :].split()
    return f"boot+{fields[19]}" if len(fields) > 19 else None


def _proc_state(pid: int) -> str | None:
    """`pid`'s state letter as Linux reports it (field 3 of /proc/<pid>/stat,
    "Z" for a zombie), or None where there is no /proc."""
    try:
        stat = (_PROC / str(pid) / "stat").read_text()
    except OSError:
        return None
    fields = stat[stat.rfind(")") + 1 :].split()
    return fields[0] if fields else None


def process_identity(pid: int) -> str | None:
    """`pid`'s start time and argv, whitespace-normalised, or None when it
    has no such process. The start time plus the command line is what tells
    a pid's current holder from the process that once had it.

    On Linux the start time is the kernel's own (`boot+<ticks>`), since ps's
    lstart there is recomputed from the wall clock on every call (#1167).
    Elsewhere it is ps's lstart, which macOS reads from a stored timestamp,
    read in the C locale and UTC so it does not depend on who asks (#1055).

    On Linux the ticks alone are an identity (DetachedProcess._ours compares
    nothing else), so a missing argv - no `ps` in a slim container, or an
    empty answer - leaves the ticks rather than nothing: a pid file with no
    identity can never be stopped (#2515)."""
    ticks = _boot_ticks(pid)
    if ticks is None:
        return _ps(pid, "lstart", "args")
    args = _ps(pid, "args")
    return f"{ticks} {args}" if args else ticks


# What a detached start does once its process exists (#3007, #3253): record its
# pid whole, give it a moment to refuse its configuration, and stop it when the
# start goes no further - so no process is left that no pid file tracks.


def _record_pid(pid_path: Path, pid: int, identity: str) -> None:
    """Write the pid file whole or not at all: a reader never sees half of it (#3253)."""
    state.write_atomic(pid_path, f"{pid}\n{identity}\n")


def _abandon(process: subprocess.Popen[bytes], grace: float) -> None:
    """Stop `process`, a start that went no further: SIGTERM, then SIGKILL after `grace`."""
    if process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=grace)
    except subprocess.TimeoutExpired:
        process.kill()


def _require_settled(
    process: subprocess.Popen[bytes], seconds: float, label: str, pid_path: Path, log_path: Path
) -> None:
    """Raise unless `process` is still up after `seconds` with no parse error in its
    log (#3007); a failed start leaves no pid file behind."""
    try:
        code = process.wait(timeout=seconds)
    except subprocess.TimeoutExpired:
        code = None
    tail = log_path.read_text(errors="replace").strip().splitlines()[-3:]
    parse_error = any("ParseError" in line for line in tail)
    if code is None and not parse_error:
        return
    if code is None:
        process.terminate()
        process.wait()
    pid_path.unlink(missing_ok=True)
    how = f"exited with status {code}" if code is not None else "refused its configuration"
    said = " | ".join(tail) or "(no output)"
    raise UqsError(f"{label} {how} right after starting: {said} - see {log_path}")


@dataclass(frozen=True)
class DetachedProcess:
    """One external publisher's process, by its pid file and log."""

    #: How messages name it: "the kafka feed".
    label: str
    pid_path: Path
    log_path: Path

    def _recorded(self) -> tuple[int, str] | None:
        """The pid file's pid and identity ("" when it records none)."""
        if not self.pid_path.is_file():
            return None
        first, _, identity = self.pid_path.read_text().partition("\n")
        try:
            pid = int(first.strip())
        except ValueError:
            return None
        # 0 and -N name process groups, never one process: unreadable (#2983)
        return (pid, " ".join(identity.split())) if pid > 0 else None

    def pid(self) -> int | None:
        """The recorded pid, or None when there is no readable pid file."""
        recorded = self._recorded()
        return recorded[0] if recorded else None

    def _alive(self, pid: int) -> bool:
        """Signal 0 asks the kernel about the process without touching it. A
        pid owned by another user (PermissionError) is not ours to report on,
        so it reads as not running - what every copy of this did.

        A zombie answers signal 0 too, and a connector started by a long-lived
        uqs (uqs-mcp) stays one after it exits until that process reaps it -
        so it read as running, and a start was refused (#2630). It is reaped
        here when it is this process's child, and otherwise read as dead from
        its /proc state - or, with no /proc (macOS), from `ps` (UQSMISC3-5)."""
        if pid <= 0:
            return False  # 0 and -N name process groups to kill and waitpid
        try:
            if os.waitpid(pid, os.WNOHANG)[0]:
                return False
        except ChildProcessError:
            pass  # not this process's child: nothing to reap
        try:
            os.kill(pid, 0)
        except OSError:
            return False
        letter = _proc_state(pid)
        return not (process_state(pid) if letter is None else letter).startswith("Z")

    def _ours(self) -> bool:
        """Whether the recorded pid is alive AND still the process we started."""
        recorded = self._recorded()
        if recorded is None or not self._alive(recorded[0]):
            return False
        pid, identity = recorded
        if identity.startswith("boot+"):
            # Linux: the kernel's start ticks alone. They are set at fork and
            # never change, and no two processes holding one pid share them.
            # The argv beside them can be read before it exists: Popen returns
            # once exec closes the child's close-on-exec fds, but the kernel
            # sets the new argv only later in that exec, so a start read in
            # between records ps's "[comm]" - and would disown its own feed
            # on every later look (#1398).
            return identity.split(" ", 1)[0] == _boot_ticks(pid)
        if not identity:
            return False
        # Elsewhere (macOS) the start time alone decides too: exec keeps the
        # pid and the start time but replaces the argv, so a launcher script
        # that execs its real program - kafka-server-start.sh execs the JVM -
        # would otherwise read as a stranger a moment after start (#1492).
        if " ".join(identity.split()[:_LSTART_FIELDS]) == _ps(pid, "lstart"):
            return True
        # A pid file from before #1055, in the caller's environment: it still
        # matches when read back in the same one.
        return identity == _ps(pid, "lstart", "args", fixed=False)

    def _unconfirmed(self) -> int | None:
        """The pid, when it is alive and not provably ours but runs the very
        command line recorded: a start time formatted in another locale or
        timezone (#1055) looks just like that, so it may well be the feed."""
        recorded = self._recorded()
        if recorded is None or not recorded[1] or self._ours():
            return None
        pid, identity = recorded
        args = _ps(pid, "args")
        if args and self._alive(pid) and identity.endswith(" " + args):
            return pid
        return None

    def _refuse_unconfirmed(self, pid: int) -> UqsError:
        return UqsError(
            f"{self.label}: cannot confirm pid {pid} is the one it started - it runs "
            "the recorded command line, but its start time was recorded in another "
            f"format. Not signalled; check it with `ps -p {pid}`, stop it by hand "
            f"if it is the feed, then remove {self.pid_path}"
        )

    def running(self) -> bool:
        """Whether the recorded process is still alive and still ours."""
        return self._ours()

    def start(
        self,
        cmd: Sequence[str],
        *,
        cwd: Path,
        env: dict[str, str] | None = None,
        new_session: bool = True,
        settle_seconds: float = 0.0,
    ) -> int:
        """Start `cmd` detached, its output in the log, and record its pid.

        With `settle_seconds`, wait that long for it to stay up (#3007): a process
        that exits inside it, or whose log already holds a configuration parse
        error, is a failed start - its pid is forgotten and this raises, naming
        the log, instead of returning a pid nothing is running under.

        Refuses a second start while the first is alive: two consumers in
        one Kafka group split the partitions, and two recorders publish
        every row twice - either looks like it worked. A lock beside the pid
        file is held from that check to the pid's record, so two starts at
        once cannot both pass it (#3176).
        """
        with state.locked(
            self._lock,
            None,
            lock=self._lock,
            busy=f"another start of {self.label} holds {self._lock}",
            reentrant=True,
        ):
            return self._start(cmd, cwd, env, new_session, settle_seconds)

    @property
    def _lock(self) -> Path:
        """Held by a start from its running check to its pid's record, and by a stop
        from reading the pid to forgetting it (#3176, #3253)."""
        return self.pid_path.with_name(f".{self.pid_path.name}.lock")

    def _start(
        self,
        cmd: Sequence[str],
        cwd: Path,
        env: dict[str, str] | None,
        new_session: bool,
        settle_seconds: float,
    ) -> int:
        """`start`, under its lock."""
        if self.running():
            raise UqsError(f"{self.label} is already running - stop it first")
        if (unconfirmed := self._unconfirmed()) is not None:
            raise self._refuse_unconfirmed(unconfirmed)
        self.log_path.parent.mkdir(parents=True, exist_ok=True)
        with self.log_path.open("w") as log_file:
            process = subprocess.Popen(  # noqa: S603
                list(cmd),
                stdout=log_file,
                stderr=subprocess.STDOUT,
                cwd=cwd,
                env=env,
                start_new_session=new_session,
            )
        try:
            return self._record_started(process, settle_seconds)
        except BaseException:
            # a Ctrl-C before the pid is on record left a process nothing tracked, and the
            # next start ran a second one beside it (#3253); a stale pid file is no record (#3346)
            if self.pid() != process.pid:
                _abandon(process, STOP_GRACE_SECONDS)
            raise

    def _record_started(self, process: subprocess.Popen[bytes], settle_seconds: float) -> int:
        """Identify the process `_start` just started and record its pid."""
        identity = process_identity(process.pid)
        if identity is None and process.poll() is None:
            # Alive but unidentifiable (no /proc and no answer from ps): a pid
            # file without an identity is never signalled, so recording it
            # would leave a process nothing can stop and the next start would
            # run a second one beside it (#2515).
            process.terminate()
            process.wait()
            raise UqsError(
                f"{self.label}: started pid {process.pid} but could not read its start "
                "time (no /proc, and `ps` gave no answer) - stopped it rather than "
                "leave a process `stop` cannot recognise. Is `ps` installed?"
            )
        _record_pid(self.pid_path, process.pid, identity or "")
        if settle_seconds > 0:
            _require_settled(process, settle_seconds, self.label, self.pid_path, self.log_path)
        return process.pid

    def stop(self, *, missing_ok: bool = True, kill: bool = False) -> int | None:
        """SIGTERM the process, wait until it is gone, then forget its pid;
        return the pid stopped.

        SIGTERM, not SIGKILL, so a streamer's `finally` runs - a Kafka
        consumer leaves its group cleanly instead of holding its partitions
        until the broker's session timeout. It waits for the process to exit
        (STOP_GRACE_SECONDS), so a restart does not start the next consumer
        while the old one is still leaving (#2629). One still running then is
        SIGKILLed with `kill`; without it - or if even that fails - the pid
        file is KEPT and this raises: forgetting a live process made `running`
        say False and the next start run a second one beside it (#2688).

        Under the start's lock (#3253): a stop that read a pid file a start then
        replaced would otherwise delete the new process's record.
        """
        with state.locked(
            self._lock,
            None,
            lock=self._lock,
            busy=f"a start of {self.label} holds {self._lock}",
            reentrant=True,
        ):
            return self._stop(missing_ok=missing_ok, kill=kill)

    def _stop(self, *, missing_ok: bool, kill: bool) -> int | None:
        """`stop`, under the lock."""
        pid = self.pid()
        if pid is None:
            if not missing_ok:
                raise UqsError(f"{self.label} is not running (no pid file)")
            self.pid_path.unlink(missing_ok=True)
            return None
        if self._unconfirmed() is not None:
            # Maybe the feed, maybe not: neither signal it nor lose track of it -
            # nor report "nothing ran", with missing_ok or not (#3176).
            raise self._refuse_unconfirmed(pid)
        if self._alive(pid) and not self._ours():
            # The pid is held by a process we cannot show is the one we
            # started: never signal it (#1043).
            self.pid_path.unlink(missing_ok=True)
            log.warning("{}: stale pid file - pid {} is now another process", self.label, pid)
            if not missing_ok:
                raise UqsError(
                    f"{self.label}: stale pid file: pid {pid} is now another process "
                    "(its start time or command line differs) - not signalled"
                )
            return None
        if missing_ok and not self._alive(pid):
            # A stale pid file: nothing to stop. (With missing_ok=False the
            # dead pid is still reported as stopped, as the recorders always did.)
            self.pid_path.unlink(missing_ok=True)
            return None
        [done] = stop_pids([pid], kill=kill, grace=STOP_GRACE_SECONDS, running=self._alive)
        if not done.gone:
            raise UqsError(
                f"{self.label}: pid {pid} is still running {STOP_GRACE_SECONDS:g}s after "
                + ("SIGTERM and SIGKILL" if done.killed else "SIGTERM - --kill SIGKILLs it")
                + f"; its pid file {self.pid_path} is kept, so a start is still refused"
            )
        self.pid_path.unlink(missing_ok=True)
        return pid

    def status(self, **extra: str) -> dict[str, str]:
        """What `uqs connector status` renders: running and pid, the feed's own
        fields, then the log. Strings, because it is a display table."""
        pid = self.pid()
        return {
            "running": str(self.running()),
            "pid": str(pid) if pid is not None else "",
            **extra,
            "log": str(self.log_path),
        }
