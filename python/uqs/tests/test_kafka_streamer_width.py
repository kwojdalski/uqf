"""A Kafka streamer started against a plant narrower than plant_tables.q refuses, naming the apply,
instead of retrying every record for ever (external/kafka_streamer.py)."""

from __future__ import annotations

import pytest

from uqs.external import kafka_streamer


class Q:
    def __init__(self, cols):
        self.cols = cols

    def sync(self, expr):
        assert expr == "cols kafka_message"
        return self.cols


FIELDS = ["topic", "partition", "offset", "msg_key", "broker_time", "payload"]


def test_a_plant_as_wide_as_the_declaration_is_fine():
    live = ["time", *FIELDS]
    assert kafka_streamer.plant_is_narrower(Q(live), "kafka_message", FIELDS) == ""


def test_a_wider_plant_is_fine_the_plant_pads_a_narrower_publisher():
    live = ["time", *FIELDS, "extra"]
    assert kafka_streamer.plant_is_narrower(Q(live), "kafka_message", FIELDS) == ""


def test_a_narrower_plant_is_refused_naming_the_apply_and_the_restart():
    live = [b"time", *(f.encode() for f in FIELDS[:-1])]
    said = kafka_streamer.plant_is_narrower(Q(live), "kafka_message", FIELDS)
    assert "has 5 column(s) besides time and plant_tables.q declares 6" in said
    assert "uqs table apply --table kafka_message --experimental" in said
    assert "restart the stack" in said


def test_a_table_the_plant_does_not_publish_yet_is_refused_not_a_traceback():
    class KolaError(Exception):
        pass

    class Missing:
        def sync(self, expr):
            raise KolaError("newtab")

    said = kafka_streamer.plant_is_narrower(Missing(), "newtab", FIELDS)
    assert "does not publish newtab yet" in said and "restart the stack" in said


def test_a_connection_failure_is_not_taken_for_a_missing_table():
    class KolaIOError(Exception):
        pass

    class Down:
        def sync(self, expr):
            raise KolaIOError("closed")

    with pytest.raises(KolaIOError):
        kafka_streamer.plant_is_narrower(Down(), "kafka_message", FIELDS)
