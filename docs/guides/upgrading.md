# Upgrading stored data

A release that renames a stored column does not rename it in the HDB you already
have. This page lists each such rename and the exact commands that bring an
existing HDB to it. Run them in the order given, on the HDB the release writes
to (add `--hdb DIR` or `--attachment NAME` to name another; see
[`hdb.md`](hdb.md)).

Every command is `uqs data alter TABLE --rename OLD:NEW`. A rename is a file
rename per partition (the column's data is not rewritten, and `.d` is
rewritten), it keeps an undo journal beside the HDB, and without `--apply` it
only prints its plan. Undo one with `uqs data alter --undo JOURNAL --apply`. A
table that no partition holds is refused: skip its line.

**Before any rename here, roll the tickerplant's end of day.** A tickerplant log
written by the old release carries the old column names, and replaying it into
the new schema fails. Stop the feeds, let the end of day run, then upgrade and
start.

## Window start and fill id spelling (#3088, SP6 and SP7)

A bucket's start is `bar_start` and our own fill's id is `fill_id`; a client
deal's id is `deal_id`. Rename, in any order:

```bash
uqs data alter deal_positions --rename window:bar_start --apply
uqs data alter flow_segment --rename period:bar_start --apply
uqs data alter flow_segment_live --rename period:bar_start --apply
uqs data alter crypto_trades --rename exchange_fill_id:fill_id --apply
uqs data alter client_flow --rename trade_id:deal_id --apply
```

Then check the HDB against the new schema, which must report nothing:

```bash
uqs data check
```

Things the rename does not touch:

- `client_flow` is decoded from a Kafka record, whose JSON field is now
  `deal_id`. A producer that still sends `trade_id` has its records
  dead-lettered as malformed: change the producer with the release.
- A `crypto_trades` partition written before #3010 still stores
  `exchange_fill_id` as symbols. Rename it as above first, then
  `uqs data check --apply` converts `fill_id` to strings.
- `crypto_public_trades.trade_id`, `exec_benchmark.trade_id`,
  `trades_copy.trade_id` and `order_outcomes.request_id` keep their names: they
  hold a public print's id, a print's or a fill's id, a copied foreign trade's
  id and an order request's id, none of which is only our fill's.
