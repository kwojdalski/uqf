"""The attached job's own process: held stopped until verified, started under
the attachment's stack, stopped on detach.

The gate itself is in stack/attach_state.py (the start path is below this
package); this is the other direction - what the attach commands do to the
publisher. Every start goes through `runtime.start`, so the same refusals
apply to it as to `uqs start`, and with the attachment's base port passed
explicitly: it is never left to the runtime's default. What a start of the
publisher alone prepares is its own launch configuration, never the stack's
(stack/attached_publisher.py, #1847).
"""

from __future__ import annotations

from typing import Protocol

from uqs.attach import live as _registers_live_check  # noqa: F401 - the start gate's (#1651)
from uqs.attach import plan as planning
from uqs.attach.config import Attachment, AttachmentError
from uqs.attach.facts import Host
from uqs.paths import UqsError, UqsPaths, repo_root
from uqs.stack import alive, runtime
from uqs.stack.attach_state import PUBLISHER_HOST


class Publisher(Protocol):
    def running(self, att: Attachment) -> bool: ...
    def start(self, att: Attachment) -> None: ...
    def stop(self, att: Attachment) -> None: ...


def stop_publisher(att: Attachment, publisher: Publisher) -> bool:
    """Stop the publisher if it runs; True when it did. Still listening afterwards is an error."""
    if not publisher.running(att):
        return False
    publisher.stop(att)
    if publisher.running(att):
        raise AttachmentError(
            f"{att.publisher.procname} is still listening after stop - detach will not touch the "
            f"stack while the publisher may be publishing. {stop_hint(att)}, then detach again"
        )
    return True


def stop_hint(att: Attachment) -> str:
    """The commands that stop the publisher when `uqs stop` did not: what the
    site's torq.sh started from the attachment's registered process file, it
    stops (#2757); one ignoring SIGTERM, `--kill` stops."""
    proc = att.publisher.procname
    hint = f"Stop it with `uqs stop {proc} --base-port {att.stack.id} --kill`"
    if att.native.process_file:
        hint += (
            f" or, if the site's torq.sh started it, `torq.sh stop {proc} -csv "
            f"{att.native.process_file}` with that torq.sh"
        )
    return hint


class UqsPublisher:
    """The publisher as `uqs start` / `uqs stop` see it."""

    def __init__(
        self, paths: UqsPaths, host: Host | None = None, *, trace: bool = False, kill: bool = False
    ) -> None:
        """`trace` starts it with `-trace` on its start line, as `uqs start --trace`
        does (start_extras.TRACE_EXTRAS, #2687): its process script reads it. `kill`
        stops it as `uqs stop --kill` does: SIGKILL if SIGTERM and the grace
        leave it running (#2689)."""
        self._paths, self._host, self._trace, self._kill = paths, host or Host(), trace, kill

    def running(self, att: Attachment) -> bool:
        """Listening HERE: the publisher runs where `start` started it, not on
        the stack's host, which may hold another process on that port (#1651).

        And a process of this publisher is running: a listening port alone is not
        it, since another process may hold the port (an accepted PORT_CONFLICT). A
        start would then be skipped as "already running" and every detach refused
        as "still listening after stop" (#3343)."""
        port = planning.publisher_port(att, repo_root()).port
        if port is None or not self._host.listening(PUBLISHER_HOST, port):
            return False
        return publisher_process(att)

    def start(self, att: Attachment) -> None:
        try:
            done = runtime.start(
                self._paths,
                att.publisher.procname,
                base_port=att.stack.id,
                trace=self._trace,
                capture=True,
            )
        except UqsError as exc:
            raise AttachmentError(f"{att.publisher.procname} did not start: {exc}") from None
        if done.returncode != 0:
            raise AttachmentError(
                f"{att.publisher.procname} did not start (exit {done.returncode}): "
                f"{(done.stdout or '') + (done.stderr or '')}".strip()
            )

    def stop(self, att: Attachment) -> None:
        try:
            done = runtime.stop(
                self._paths,
                att.publisher.procname,
                base_port=att.stack.id,
                kill=self._kill,
                capture=True,
            )
        except UqsError as exc:
            raise AttachmentError(f"{att.publisher.procname} did not stop: {exc}") from None
        if done.returncode != 0:
            raise AttachmentError(
                f"{att.publisher.procname} did not stop (exit {done.returncode}): "
                f"{(done.stdout or '') + (done.stderr or '')}".strip()
            )


def publisher_process(att: Attachment) -> bool:
    """Whether a process on this machine has the publisher's start line: torq.sh's
    own match (stack/alive.py), `-stackid <base port>` and `-procname <name>`. When
    the processes cannot be listed, True: the listening port decides, as it did."""
    try:
        lines = alive._command_lines(10)
    except UqsError:
        return True
    stack, proc = f"-stackid {att.stack.id} ", f"-procname {att.publisher.procname} "
    return any(stack in args + " " and proc in args + " " for _, args in lines)
