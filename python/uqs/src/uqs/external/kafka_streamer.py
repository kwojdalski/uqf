"""Hold a Kafka subscription and push its records at a tickerplant.

A q process can hold a Kafka subscription (KX's ``kfk`` interface wraps
``librdkafka``), and #1481 adds one; this consumer publishes the *same*
envelope, so ``kafka_flow1`` cannot tell the two apart, and it remains for
hosts where the native library is not built. Never run both against one group.

Run by `kafka_feed.start_kafka_feed`, not imported by the CLI: it is a
process, and its dependency (``confluent-kafka``) is optional - the rest of
the orchestrator must import without it, the same standing every bundle
connector's streamer has.

**It publishes envelopes and decodes nothing.** One row per record on
``kafka_message``: topic, partition, offset, key, the broker's timestamp and
the payload exactly as received. What the payload means is ``kafka_flow1``'s
business, per topic, so a second topic is a q declaration and not a change
here.

## The commit ordering, which is the whole point of this example

A Kafka topic and a tickerplant log are the same idea - two ordered,
replayable logs - and this file is the seam between them. There are exactly
two places to put the offset commit relative to ``.u.upd``:

1. **Commit first.** At-most-once. A crash in the gap loses the record
   permanently and *undetectably*: the plant simply never sees a row that
   existed, and no downstream query can tell a lost trade from a trade that
   was never sent.
2. **Commit after the publish returns.** At-least-once. A crash in the gap
   replays the record and the plant sees it twice - but a duplicate is
   *detectable*, because the record carries coordinates unique in the topic.

This takes the second, on the rule that a recoverable failure beats an
undetectable one. ``enable.auto.commit`` is therefore off - left on, librdkafka
commits on its own timer and the ordering above is decided by a race - and
``consumer.commit`` runs synchronously only after ``q.sync`` has returned.

The other half of the bargain lives in q: ``src/etl/streaming/kafka_flow.q``
drops anything it has already seen, keyed on ``(topic;partition;offset)``. Neither
half is correct alone. Commit-after without the dedupe is just duplicates.

## The three tickerplant rules

Transport concerns, and this is the transport (``torq_pipeline.q``):

1. ``.u.upd`` stamps its own ``time`` on receipt, so a publisher must not
   send one. The broker's clock travels as ``broker_time`` and survives as a
   column of its own - ``time`` says when we *heard*, not when it happened.
2. ``.u.upd`` derives the row count from column length, so every column is a
   list, never a bare atom, even for a single record.
3. Column ORDER must match the table, because ``.u.upd`` positions by index,
   not by name. The order is read from the q declaration at runtime rather
   than restated here, so a field added in q and forgotten here cannot
   silently transpose two columns of the same type.
"""

from __future__ import annotations

import argparse
import os
import signal
import sys
import time
from datetime import UTC, datetime
from typing import Any

from uqs.external.plant_contract import PLANT_TABLES_Q, plant_table_fields
from uqs.paths import UqsError

#: The plant's declaration of the raw table, read at runtime for rule 3.
#: `plant_tables.q` rather than a `.qetl.source` source contract, because this feed has
#: no ODBC backfill to share a contract with - replaying a topic from offset 0
#: is Kafka's own answer to backfill, and it needs a broker.
CONTRACT_Q = PLANT_TABLES_Q

#: The envelope table this pushes onto. `kafka_flow1` subscribes to it.
KAFKA_RAW_TABLE = "kafka_message"


#: The columns a Kafka record fills (`rows_from_messages`): its broker
#: coordinates, key, payload and broker timestamp.
ENVELOPE_FIELDS = frozenset({"topic", "partition", "offset", "msg_key", "payload", "broker_time"})


def contract_fields(repo_root: str, table: str = KAFKA_RAW_TABLE) -> list[str]:
    """`table`'s column order, read from its q declaration - the table the rows
    are pushed onto, so `--table` changes the layout with the destination (#3254).

    `time` is dropped because the plant stamps it (rule 1). The parser is
    `plant_contract.plant_table_fields`, shared with the other streamers.
    Refuses, by name, a table with a column a Kafka record does not fill: its
    rows could only be refused by the plant, one record at a time.
    """
    fields = plant_table_fields(repo_root, table)
    if unfilled := [f for f in fields if f not in ENVELOPE_FIELDS]:
        raise UqsError(
            f"--table {table}: a Kafka record does not fill its column(s) "
            f"{', '.join(unfilled)} - push onto an envelope table such as {KAFKA_RAW_TABLE}"
        )
    return fields


def plant_is_narrower(q: Any, table: str, fields: list[str]) -> str:
    """Why this streamer must not start, or "".

    The plant's `table` has fewer columns than plant_tables.q declares: the file was edited and the
    plant has not taken the change, so every record would be refused and retried for ever while the
    backlog grows. `uqs table apply --experimental` or a restart brings the plant to the
    declaration; a plant WIDER than the declaration is fine, the plant pads a narrower publisher.
    """
    try:
        cols = q.sync(f"cols {table}")
    except Exception as exc:  # noqa: BLE001 - kola's errors are untyped
        if (
            type(exc).__name__ != "KolaError"
        ):  # q signalled the missing table; an IO error is not that
            raise
        cols = None
    if cols is None:
        return (
            f"the plant does not publish {table} yet: apply the change (uqs table apply --table "
            f"{table} --experimental) or restart the stack, then start this streamer"
        )
    live = [str(c, "utf-8") if isinstance(c, bytes) else str(c) for c in cols]
    have = [c for c in live if c != "time"]
    if len(have) >= len(fields):
        return ""
    return (
        f"the plant's {table} has {len(have)} column(s) besides time and plant_tables.q declares "
        f"{len(fields)}: apply the change (uqs table apply --table {table} --experimental) or "
        "restart the stack, then start this streamer"
    )


def _carried(msg: Any, what: str, raw: bytes | None) -> bytes:
    """`raw` as it will cross to q, or a refusal naming the record.

    kola serializes a Python ``bytes`` as a q string by decoding it as UTF-8
    first, and has no other type that arrives as one (a ``UInt8`` series is a
    byte vector), so bytes that are not UTF-8 cannot be carried as received.
    Inside kola that was a bare ``UnicodeDecodeError`` with no coordinates;
    here it says which record, and the offset is not committed. The native
    q feed (kafka_feed1) carries any bytes.
    """
    raw = raw or b""
    try:
        raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise UqsError(
            f"{msg.topic()}[{msg.partition()}]@{msg.offset()}: the {what} is not valid "
            f"UTF-8 (byte {exc.start}) - the Python consumer cannot carry it to q as "
            "received, and does not commit it; consume this topic with kafka_feed1, "
            "which carries any bytes"
        ) from None
    return raw


def rows_from_messages(messages: list[Any], fields: list[str]) -> dict[str, list]:
    """Kafka messages as one list per column, in the contract's order.

    Separate from everything that touches a socket, so the column order, the
    coordinate extraction and the one-list-per-column rule are testable with
    no broker and no tickerplant. That is the whole of the logic here; `main`
    is plumbing.

    Nothing is decoded. The key and payload go as the bytes received, which
    kola delivers to q as a string byte for byte, so an empty or absent payload
    (a tombstone) or one that is not JSON reaches q to be dead-lettered there
    rather than being lost or repaired here. The one exception is bytes that
    are not valid UTF-8: kola makes q characters of a ``bytes`` only by
    decoding it as UTF-8, so those cannot reach q as received, and are refused
    here naming the record (`_carried`) - never repaired into other bytes.

    The coordinates do NOT come from the payload. `topic`, `partition` and
    `offset` are the broker's, read off the message, and a producer cannot
    forge them into telling the dedupe that a replay is fresh.
    """
    out: dict[str, list] = {f: [] for f in fields}
    for msg in messages:
        ts_type, ts_ms = msg.timestamp()
        for f in fields:
            if f == "topic":
                out[f].append(msg.topic())
            elif f == "partition":
                out[f].append(msg.partition())
            elif f == "offset":
                out[f].append(msg.offset())
            elif f == "msg_key":
                out[f].append(_carried(msg, "key", msg.key()))
            elif f == "payload":
                out[f].append(_carried(msg, "payload", msg.value()))
            elif f == "broker_time":
                # A datetime, not the raw millisecond int: the q column is a
                # timestamp, and handing .u.upd a long would either throw on
                # insert or - worse - land a millisecond count in a column
                # every reader will format as a date. A record the broker
                # gave no timestamp (type 0) has none: null, not 1970.
                out[f].append(
                    datetime.fromtimestamp(ts_ms / 1000, tz=UTC) if ts_type != 0 else None
                )
            else:
                raise KeyError(f"the table has a column the consumer does not fill: {f}")
    return out


#: Run ON the tickerplant in place of a bare `.u.upd`: `accept_fn` of
#: scripts/processes/torq_pipeline.q, which `.qtorq.publish` sends (#2192).
#: TorQ's segmented tickerplant runs in error mode by default (errmode:1b): its
#: `.u.upd` hands a failing update to `.stplg.badmsg` - the STP's error log - and
#: RETURNS, so a bare `.u.upd` answered success for a record the plant did not
#: store, and the consumer committed it. This keeps the error log exactly as TorQ
#: writes it and answers 1b, or the error text.
ACCEPT_Q = (
    "{[t;x] if[not `upd in key `.stp; .u.upd[t;x]; :1b];"
    " n:@[{count value x};t;0W];"
    ' r:.[{[t;x] .stp.upd[t;x]; 1b};(t;x);{[e] $[10h=type e; e; "refused"]}];'
    " if[10h=type r; if[n<@[{count value x};t;0]; t set n#value t]; .stplg.badmsg[r;t;x]]; r}"
)


def _wire(cols: dict[str, list], fields: list[str]) -> list:
    """The columns as kola must send them for q to read the declared types.

    `broker_time` goes as a timestamp series: a Python ``None`` in a list goes
    over kola as a generic null (``enlist ::``), which the plant's timestamp
    column refuses - a record without a broker timestamp was never stored.
    """
    import polars as pl  # kola's own dependency

    out = []
    for f in fields:
        col = cols[f]
        if f == "broker_time":
            col = pl.Series(f, col, dtype=pl.Datetime("ns", "UTC"))
        out.append(col)
    return out


def publish_message(q: Any, table: str, msg: Any, fields: list[str]) -> None:
    """Send one message to the tickerplant as `.u.upd` takes it: a LIST of columns.

    Not the dict `rows_from_messages` builds. Over IPC a Python dict arrives as a
    q dictionary, and the segmented tickerplant's update chain prepends its own
    `time` column with `(enlist ...),x`, which a dictionary does not accept: it
    answered `type` for every record while the consumer, whose `sync` returned,
    carried on and committed (#1492). The column order is the contract's -
    `.u.upd` places columns by position (invariant 3).

    Raises unless the plant STORED the record (`ACCEPT_Q`), so the caller's
    commit follows only a record the plant has.
    """
    cols = rows_from_messages([msg], fields)
    answer = q.sync(ACCEPT_Q, table, _wire(cols, fields))
    if isinstance(answer, str):
        raise UqsError(
            f"{msg.topic()}[{msg.partition()}]@{msg.offset()}: the tickerplant refused the "
            f"{table} row - it is in the tickerplant's error log and was NOT stored, so its "
            f"offset is not committed: {answer}"
        )


#: Seconds between attempts to publish a record the plant did not take.
RETRY_SECONDS = 1.0


def publish_until_stored(q: Any, table: str, msg: Any, fields: list[str]) -> None:
    """`publish_message`, retried until the plant stores the record.

    A failed publish is the plant's state (a restart, a schema skew mid-deploy),
    not the record's, so it is retried, as the q feed retries its backlog - never
    skipped: committing a later record would commit past this one. The handle is
    reopened between attempts, for a plant that restarted. A record that cannot
    cross to q at all (bytes that are not UTF-8) is refused for good, as before.
    """
    rows_from_messages([msg], fields)
    attempt = 0
    while True:
        try:
            publish_message(q, table, msg, fields)
            return
        except Exception as exc:  # noqa: BLE001 - any failure of the plant is retried
            attempt += 1
            if attempt == 1:
                print(
                    f"publish failed - retrying until the plant takes it: {exc}",
                    file=sys.stderr,
                    flush=True,
                )
            time.sleep(RETRY_SECONDS)
            try:
                q.connect()
            except Exception:  # noqa: BLE001, S110 - the next publish reports the plant's state
                pass


def commit_or_defer(consumer: Any, msg: Any) -> None:
    """Commit after `msg`; a commit that fails (a rebalance, a moved coordinator) is
    logged and left to the next record's commit, which covers it - one transient
    failure used to end the consumer for good, and nothing restarts it."""
    try:
        consumer.commit(msg, asynchronous=False)
    except Exception as exc:  # noqa: BLE001 - the broker redelivers what stays uncommitted
        print(
            f"offset commit failed - the next commit covers it: {exc}", file=sys.stderr, flush=True
        )


def _exit_on_sigterm(signum: int, frame: Any) -> None:
    """SIGTERM as a clean exit: Python's default terminates without unwinding,
    so `finally: consumer.close()` never ran and the member held its
    partitions until the broker's session timeout - the delay `uqs connector
    stop` sends SIGTERM rather than SIGKILL to avoid (#2629)."""
    raise SystemExit(0)


def main(argv: list[str] | None = None) -> int:
    signal.signal(signal.SIGTERM, _exit_on_sigterm)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="localhost")
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--brokers", required=True, help="bootstrap.servers")
    parser.add_argument("--topic", required=True, help="one topic, or several separated by commas")
    parser.add_argument("--group", required=True, help="consumer group id")
    parser.add_argument("--table", required=True)
    parser.add_argument("--repo-root", default=os.getcwd())
    args = parser.parse_args(argv)

    try:
        import kola
        from confluent_kafka import Consumer  # ty: ignore[unresolved-import]
    except ImportError as exc:  # pragma: no cover - depends on the extra
        from uqs.stack.kafka_extra import missing

        print(f"missing dependency: {exc}. {missing('the Kafka streamer')}", file=sys.stderr)
        return 1

    try:
        fields = contract_fields(args.repo_root, args.table)
    except UqsError as exc:
        print(exc, file=sys.stderr)
        return 2
    # stp1's user:password from the environment its launcher gave it, never
    # an argument, where ps would show it (#1853).
    from uqs.external.connection import credential_from_env

    user, password = credential_from_env()
    # passwd, not password: kola.Q's own keyword.
    q = kola.Q(args.host, args.port, user=user, passwd=password)
    q.connect()
    # only where live schema changes are on: a stack without them has no apply to name, and its
    # plant is checked by nothing else
    if os.environ.get("UQF_EXPERIMENTAL_LIVE_SCHEMA") == "1" and (
        narrower := plant_is_narrower(q, args.table, fields)
    ):
        print(narrower, file=sys.stderr)
        return 2

    consumer = Consumer(
        {
            "bootstrap.servers": args.brokers,
            "group.id": args.group,
            # Off, and the reason is the module docstring: with auto-commit on,
            # librdkafka commits on its own timer and whether a record was
            # published before its offset was committed becomes a race.
            "enable.auto.commit": False,
            # A restart with no committed offset starts at the OLDEST record
            # rather than the newest. Losing the backlog silently is the
            # failure this example is about; replaying it is the one q handles.
            "auto.offset.reset": "earliest",
        }
    )
    consumer.subscribe([t.strip() for t in args.topic.split(",") if t.strip()])

    reported: set[str] = set()
    try:
        while True:
            msg = consumer.poll(1.0)
            if msg is None:
                continue
            if msg.error():
                # Once per distinct error: a broker refusing the group or the topic
                # answers the same thing every poll, and a line a second hides the
                # one line that matters (#1492).
                text = f"{msg.error().name()}: {msg.error().str()}"
                if text not in reported:
                    reported.add(text)
                    print(f"kafka error (reported once): {text}", file=sys.stderr, flush=True)
                continue
            # PUBLISH, THEN COMMIT, and never the other way round. `sync`
            # rather than `asyn`: an asynchronous publish returns before the
            # plant has the row, which would make the commit below a lie.
            publish_until_stored(q, args.table, msg, fields)
            commit_or_defer(consumer, msg)
    finally:
        consumer.close()
    return 0


if __name__ == "__main__":  # pragma: no cover - process entry point
    raise SystemExit(main())
