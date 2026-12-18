# Upgrading

What an existing HDB needs when a release renames a stored column. Each entry
gives the exact commands, per table. One test
(`python/uqs/tests/test_upgrade_guide.py`) builds an HDB in the old layout, runs
every command on this page in order and requires `uqs data check` to find
nothing, so the page is not prose only.

**Before any entry: roll the tickerplant's end of day.** An old tickerplant log
carries the old column names, and a replay of it into the new schema is refused
or, worse, lands in the wrong column. End the day on the old release, let the
log close, and upgrade after that.

Stop the stack, then run every command below, in the order given, with `HDB` the
HDB root (see [`hdb.md`](hdb.md)).

A rename is a rename of a column file and a rewrite of the table's `.d`: the
data is not rewritten, so a memory-mapped `market_data` stays mapped and the
sort and `p#` on `sym` are untouched. Each `uqs data alter` journals before it
writes and `--undo JOURNAL` reverses it. Without `--apply` a command prints its
plan and writes nothing; run it that way first. A table held in only some
partitions is changed only there, a partition written after the upgrade already
has the new shape and is skipped, and a table no partition holds is refused:
skip its line.

## API consistency audit (#3088)

### SP3: a venue is `venue` in every table; the OMS is `oms`

A venue was `venue` in 19 tables and `source` in four. `order_outcomes` held
both: its `venue` was the venue and its `source` the OMS that reported the
request. Now a venue is `venue` everywhere, and the OMS is `oms`:

  | Table               | Old column | New column |
  | ------------------- | ---------- | ---------- |
  | `market_data`       | `source`   | `venue`    |
  | `last_value`        | `source`   | `venue`    |
  | `book_liquidity_1m` | `source`   | `venue`    |
  | `order_outcomes`    | `source`   | `oms`      |

`market_data` is now sorted by `sym`, `venue`, `source_time` with `p#` on `sym`.
The rename keeps that order, because the values are the same and in the same
rows. `source_time` is unchanged: it is the source's clock, not a venue.

```
uqs data alter --table market_data --hdb "$HDB" --rename source:venue --apply --yes
uqs data alter --table last_value --hdb "$HDB" --rename source:venue --apply --yes
uqs data alter --table book_liquidity_1m --hdb "$HDB" --rename source:venue --apply --yes
uqs data alter --table order_outcomes --hdb "$HDB" --rename source:oms --apply --yes
```

Anything of yours that reads these tables by the old name needs the same rename:
a query on `market_data`, `last_value` or `book_liquidity_1m` that names
`source`, a `sort.csv` row for `market_data`, a worker or a job whose input is
one of them. The parameters that held a venue are `venue` too: the
`mid_spread_fills` chart takes `venue`, not `source`.

### SP1: `side` is a long, +1 buy and -1 sell, in every table

`client_flow`, `duckdb_deals`, `demo_deals` and `trades_copy` held `side` as a
symbol (`` `buy `` / `` `sell ``). Their producers now map the source's spelling
at ingest and refuse any other value by name. Stored partitions are rewritten by
`--map`, which needs a one-to-one map naming every value the column holds: a
value outside `buy`/`sell` stops the run before any write.

```
uqs data alter --table client_flow --hdb "$HDB" --map side:buy=1,sell=-1 --apply --yes
uqs data alter --table duckdb_deals --hdb "$HDB" --map side:buy=1,sell=-1 --apply --yes
uqs data alter --table demo_deals --hdb "$HDB" --map side:buy=1,sell=-1 --apply --yes
uqs data alter --table trades_copy --hdb "$HDB" --map side:buy=1,sell=-1 --apply --yes
```

### SP4: a fill's price is `price`

`trades`, `crypto_trades` and `crypto_sim_fills` spelled it `trade_price`. The
fill functions in the quant library (`.qf.port.apply_fills`, `apply_desk_fills`,
`.qf.exec.allocate`, `markout_at_horizons`) read `price`, and so do their output
columns.

```
uqs data alter --table trades --hdb "$HDB" --rename trade_price:price --apply --yes
uqs data alter --table crypto_trades --hdb "$HDB" --rename trade_price:price --apply --yes
uqs data alter --table crypto_sim_fills --hdb "$HDB" --rename trade_price:price --apply --yes
```

### SP6: a bucket's start is `bar_start`

`deal_positions` called it `window`; `flow_segment` and `flow_segment_live`
called it `period`.

```
uqs data alter --table deal_positions --hdb "$HDB" --rename window:bar_start --apply --yes
uqs data alter --table flow_segment --hdb "$HDB" --rename period:bar_start --apply --yes
uqs data alter --table flow_segment_live --hdb "$HDB" --rename period:bar_start --apply --yes
```

### SP7: our fill's id is `fill_id`; a client deal's id is `deal_id`

```
uqs data alter --table crypto_trades --hdb "$HDB" --rename exchange_fill_id:fill_id --apply --yes
uqs data alter --table client_flow --hdb "$HDB" --rename trade_id:deal_id --apply --yes
```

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

### SP9: `crypto_trades.fee_currency` is `fee_ccy`

```
uqs data alter --table crypto_trades --hdb "$HDB" --rename fee_currency:fee_ccy --apply --yes
```

### Then check

Check the stack's HDB (`--attachment NAME` for an attached one) against the new
schema. It must report no changed column, type or order; the tables your HDB
never held are reported as missing, and `uqs data check --apply` fills them.

```
uqs data check
```
