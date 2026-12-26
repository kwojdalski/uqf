# Recording drop copy and reading the lifecycle

`crypto_trades` holds our fills. It holds no acknowledgement, cancel, replace or
reject, and no link from a child order to its parent. A venue's FIX drop copy
carries all of those, and this tree records it in two tables: `order_events`,
one row per ExecutionReport, and `order_lifecycle`, one row per child order
built from it. Crypto comes first; the parser and the tag map are not crypto's.

## The pieces

  | Process                         | Does                                                                                                                |
  | ---                             | ---                                                                                                                 |
  | `kafka_feed1`                   | consumes the venue's drop-copy topic (`uqf.dropcopy.crypto`) onto `kafka_message`                                   |
  | `dropcopy_file_feed1`           | tails a FIX log named by `UQF_DROPCOPY_FILE` onto `kafka_message` (`uqf.dropcopy.file`)                             |
  | `dropcopy_synth1`               | a synthetic drop copy priced off `crypto_book` (`uqf.dropcopy.synthetic`), for a demo and for tests                 |
  | `dropcopy_decoder1`             | reads those three topics and publishes `order_events`; what it cannot read goes to `kafka_dead_letter`              |
  | `order_lifecycle1`              | builds `order_lifecycle` from `order_events`                                                                        |
  | `hdb_order_events_backfill1`    | rebuilds `order_events` from the HDB's `kafka_message`, with the decoder's own code                                 |
  | `hdb_order_lifecycle_backfill1` | rebuilds `order_lifecycle` from the HDB's `order_events`, a day at a time, with the live job's state machine        |

None starts with the stack. A live FIX session (logon, sequence numbers) is not
part of this: the input is a topic or a log, not a session.

## Run it on the synthetic source

The synthetic source needs `crypto_book`, so start the crypto profile first.

```
uqs start --profile crypto
uqs start dropcopy_decoder1 dropcopy_synth1 order_lifecycle1
```

Every `every`-th book update opens a parent order, sliced into four children
that take five courses between them: filled, part-filled then canceled, replaced
then filled, rejected, canceled with nothing filled. Each report is a FIX
message, and the fills' ExecIDs are what `crypto_trades.fill_id` would hold, so
the two reconcile. Every id of a run starts with its session (`S`, the instant
of the run's first parent in milliseconds, and a dot), so a restarted process,
which numbers its parents from 0 again, never reissues an id of the run before
it.

## Reading it

`order_events` is one row per report. `exec_type` and `ord_status` are words,
`side` is +1/-1, `parent_id` is the tag the venue's dialect names, and a tag the
message did not carry is null, never a default. `topic`, `partition` and
`offset` name the Kafka record: the offsets of a topic run without a gap, so a
jump is a lost message.

```q
select time, exec_type, cum_qty, leaves_qty from order_events where cl_ord_id like "*C0-2*"
```

`order_lifecycle` is one row per order, published when it ends and, at the end
of each day, once more for every order still working (`final_status` open, no
`done_time`). An order that spans days therefore has an open row each day and
one terminal row: read the latest per `(venue, cl_ord_id)`. `cl_ord_id` is the
order's first ClOrdID, whatever it was replaced by; `fill_ids` are the ExecIDs
of its fills, comma joined.

```q
select by venue, cl_ord_id from order_lifecycle where parent_id like "*P0000*"
.qf.exec.parent_rollup select from order_lifecycle
```

`.qf.exec.parent_rollup` gives one row per parent: children by how they ended,
the quantity asked and filled, and the VWAP of the fills.

## A bad message does not stop the feed

A message with a bad checksum or length, a missing required tag or an unknown
ExecType is refused by name (`fix: bad_checksum: ...`), counted in
`.qetl.fix.counts`, logged once, and sent to `kafka_dead_letter` with the
message exactly as received. The next record is read.

An illegal transition in an order's story is never repaired either. A fill after
a cancel, CumQty going down, fills that do not add up to CumQty, a repeated
ExecID, a replace reported twice: each is logged with the order and the report,
counted by name in `.qpipe.job.order_lifecycle.violations`, and counted on the
order's own row in `violations` when the order has not yet ended - a report the
machine refuses as much as one it applies.

## Another venue's dialect

The tag map is data. A venue that puts the parent's id in tag 9000, say,
declares a dialect over the default and names it as the topic's `format`; no
code changes (`src/etl/core/fix_dialect.q`).

## Refilling

`uqs job gaps dropcopy_decoder --from .. --to ..` (and `order_lifecycle`) names
the windows to refill, and the two twins above refill them. They are held to the
live jobs row for row by `tests/q/test_hdb_order_events_backfill.q` and
`tests/q/test_hdb_order_lifecycle_backfill.q`. The `order_events` twin keys a
row by `(topic, partition, offset, broker_time)`, as the decoder drops
redeliveries, so a producer that restarted its offsets keeps both runs. The
lifecycle twin is cut to whole days of the plant's `time`, the clock the live
job's day ends on, and replaces the day's rows: an order whose reports were
corrected keeps no row of how it ended before. It deletes nothing on a doubt: a
row goes only when the run read the order's creation and another end of it. The
row of an order with a missing report stays, and the run logs a warning with the
venues and statuses. When such rows are wrong rather than incomplete, run the
day again with `--on-conflict replace`. After correcting a day of
`order_events`, rebuild that day and the next under a new `--source-version`,
then `order_latency` with `hdb_order_latency_orders_backfill`. Its open rows
land where the live job's do: the live job publishes a day's open rows after the
plant's roll, into the next day's partition, so the twin's window for a day
publishes the open rows of the day before's end, stamped the window's first
nanosecond, and replaces them there. It is told its window by its reports, so a
day with no report gets no open snapshot from it, where the live job would
publish one; an order working for longer than seven days before the window is
not known to it.

## Order latency

`order_latency` says how long an order's steps took at a venue: one row per hour
(`bar_start`), venue and metric, with the count, nearest-rank `p50`, `p90`,
`p99`, `max_latency` and a fixed-edge histogram (`lt_100us` up to `ge_60s`,
half-open, summing to `n_valid`). The metrics:

  | metric               | per     | from              | latency                                                                 |
  | -------------------- | ------- | ---------------   | --------------------------------------------------------                |
  | `venue_to_receipt`   | report  | `order_events`    | `receipt_time` minus `source_time` (FIX 60)                             |
  | `sending_to_receipt` | report  | `order_events`    | `receipt_time` minus `sending_time` (FIX 52)                            |
  | `submit_to_ack`      | order   | `order_lifecycle` | `ack_time` minus `created_time` (pending_new to `new`)                  |
  | `ack_to_first_fill`  | order   | `order_lifecycle` | `first_fill_time` minus `ack_time`                                      |

The receipt is OURS of the raw record: `receipt_time`, the `time` of the
record's `kafka_message` row, carried into `order_events` by the live decoder
and by `hdb_order_events_backfill` alike, so the same records give the same
latency either way. It is not the order_events `time` (the decoded row's stamp,
which also counts the decoder's own delay) and not `broker_time`. A bar is cut
on the plant's `time`: a report belongs to the hour its `order_events` row was
stamped in (a rebuilt row, the hour its record was received in), an order to the
hour its ended row was. A report received just before an hour ends and decoded
just after it is in the later hour's bar, with the receipt's latency; rebuilding
the window can move it to the earlier bar.

`receipt_time` is a column added in #3472. Partitions written before it get it
as a null column from `uqs data check --apply` (every bootstrapping command runs
that fill), and their reports count in `n_missing`. To put the receipt on past
dates, rebuild them: `uqs job backfill hdb_order_events_backfill`, then
`hdb_order_latency_events_backfill` over the same range.

An order still working (`final_status` open) is counted once, when it ends.

A stamp that is absent is counted in `n_missing` and never read as zero (a
rejected order has no ack, a canceled one may have no fill, and an order first
seen at its ack, with no pending_new, has no submit). A latency below zero is a
clock problem: counted in `n_negative`, kept out of the percentiles and the
histogram. `n_valid + n_missing + n_negative` is every report or order the bar
saw. The `source` column names the table a metric is measured from.

Two jobs publish it, because a bars job reads one table: `order_latency_events1`
(`order_events`) and `order_latency_orders1` (`order_lifecycle`). Their twins,
`hdb_order_latency_events_backfill1` and `hdb_order_latency_orders_backfill1`,
rebuild an hour from the HDB with the same aggregation
(`src/etl/transforms/order_latency.q`); live equals batch, row for row
(`tests/q/test_order_latency.q`). The twins are cut to whole hours and
partitioned by `source`, so a `replace` of one never clears the other's rows.

The histogram is a row of fixed columns rather than a list, because a list
column cannot be splayed in the HDB. Counts and buckets add across bars;
percentiles do not, so there is no daily rollup of the hourly rows. A daily bar
is the same job with `.qpipe.transform.order_latency.width` set to `1D`, rebuilt
from the HDB.

```
uqs query 'select from order_latency where metric=`submit_to_ack'
```
