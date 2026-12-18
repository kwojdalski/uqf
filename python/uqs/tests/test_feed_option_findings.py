"""Feed option findings of the 2026-12-18 hunt: a whole-ms interval, no blank brokers or group."""

from __future__ import annotations

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.common import shared

runner = CliRunner()


class Errors:
    def __init__(self):
        self.messages: list[str] = []

    def error(self, message, *args):
        self.messages.append(message.format(*args))


def _start(monkeypatch, *argv):
    seen = Errors()
    monkeypatch.setattr(shared, "log", seen)
    result = runner.invoke(cli.app, ["connector", "start", *argv, "--dry-run"])
    return result, " ".join(seen.messages) + result.output


@pytest.mark.parametrize("interval", ["0.4ms", "2.5ms", "3.5ms"])
def test_a_crypto_interval_that_is_not_whole_ms_is_refused(monkeypatch, interval):
    result, said = _start(monkeypatch, "crypto", "--interval", interval)
    assert result.exit_code != 0 and "whole number of milliseconds" in said


def test_a_whole_ms_crypto_interval_is_accepted(monkeypatch):
    result, said = _start(monkeypatch, "crypto", "--interval", "250ms")
    assert result.exit_code == 0, said


def test_blank_kafka_brokers_and_group_are_refused(monkeypatch):
    result, said = _start(monkeypatch, "kafka", "--brokers", " ", "--group", "")
    assert result.exit_code != 0 and "is blank" in said


@pytest.mark.parametrize("argv", [["query", "--port", "70000", "1+1"], ["schema", "--port", "0"]])
def test_an_out_of_range_port_is_a_usage_error(argv):
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 2
