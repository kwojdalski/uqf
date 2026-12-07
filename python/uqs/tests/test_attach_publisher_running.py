"""`UqsPublisher.running` is the publisher, not its port (ATTACH3-3, #3343).

With PORT_CONFLICT accepted another process holds the publisher's port. A running()
that asked only whether the port listened skipped the start as "already running" and
refused every detach as "still listening after stop". Nothing here starts, probes or
lists a real process: the port check and the process listing are stand-ins."""

from __future__ import annotations

from types import SimpleNamespace
from typing import Any

import pytest

from uqs.attach import publisher
from uqs.attach.config import Attachment, Publisher, Stack
from uqs.paths import UqsError

ATT = Attachment("a1", Stack(6000, "localhost", "localhost", 6001), Publisher("j", "pub1"), ())
OURS = "q torq.q -stackid 6000 -proctype pub -procname pub1 -procfile /x/process.csv"
FOREIGN = "python -m http.server 6123"
#: running() reads no checkout path
NO_PATHS: Any = None


@pytest.fixture
def listening(monkeypatch) -> Any:
    """The publisher's port 6123 is listening here, whoever holds it."""
    monkeypatch.setattr(
        publisher.planning, "publisher_port", lambda att, root: SimpleNamespace(port=6123)
    )
    return SimpleNamespace(listening=lambda host, port: port == 6123)


def _with(monkeypatch, *commands: str) -> None:
    monkeypatch.setattr(
        publisher.alive, "_command_lines", lambda timeout: list(enumerate(commands, 100))
    )


def test_a_foreign_process_on_the_port_is_not_the_publisher(listening, monkeypatch):
    _with(monkeypatch, FOREIGN)
    assert publisher.UqsPublisher(NO_PATHS, listening).running(ATT) is False


def test_the_publishers_own_process_on_its_port_is_running(listening, monkeypatch):
    _with(monkeypatch, FOREIGN, OURS)
    assert publisher.UqsPublisher(NO_PATHS, listening).running(ATT) is True


def test_another_stacks_publisher_of_the_same_name_is_not_this_one(listening, monkeypatch):
    _with(monkeypatch, OURS.replace("-stackid 6000", "-stackid 7000"))
    assert publisher.UqsPublisher(NO_PATHS, listening).running(ATT) is False


def test_when_processes_cannot_be_listed_the_port_decides(listening, monkeypatch):
    def no_ps(timeout):
        raise UqsError("ps failed")

    monkeypatch.setattr(publisher.alive, "_command_lines", no_ps)
    assert publisher.UqsPublisher(NO_PATHS, listening).running(ATT) is True


def test_detach_does_not_refuse_on_a_port_a_foreign_process_holds(listening, monkeypatch):
    _with(monkeypatch, FOREIGN)
    pub = publisher.UqsPublisher(NO_PATHS, listening)
    monkeypatch.setattr(pub, "stop", lambda att: pytest.fail("nothing of ours to stop"))
    assert publisher.stop_publisher(ATT, pub) is False
