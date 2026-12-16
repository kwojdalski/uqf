# Upgrading

What an existing HDB needs when a release renames a stored column. Each entry
gives the exact commands, per table. The commands are run by a test
(`python/uqs/tests/test_upgrade_venue_oms.py`), so they are not prose only.

**Before any entry: roll the tickerplant's end of day.** An old tickerplant log
carries the old column names, and a replay of it into the new schema is refused
or, worse, lands in the wrong column. End the day on the old release, let the
log close, and upgrade after that.

A rename is a rename of a column file and a rewrite of the table's `.d`: the
data is not rewritten, so a memory-mapped `market_data` stays mapped and the
sort and `p#` on `sym` are untouched. Each `uqs data alter` journals before it
writes and `--undo JOURNAL` reverses it (see [`hdb.md`](hdb.md)). Without
`--apply` a command prints its plan and writes nothing; run it that way first.

## API consistency audit (#3088)

### SP3: a venue is `venue` in every table; the OMS is `oms` (#3088 SP3)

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

Stop the stack, then, with `HDB` the HDB root:

```
uqs data alter market_data --hdb $HDB --rename source:venue --apply
uqs data alter last_value --hdb $HDB --rename source:venue --apply
uqs data alter book_liquidity_1m --hdb $HDB --rename source:venue --apply
uqs data alter order_outcomes --hdb $HDB --rename source:oms --apply
uqs data check
```

`uqs data check` (the stack's HDB; `--attachment NAME` for an attached one) must
report nothing.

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

```bash
uqs data alter client_flow --hdb /path/to/hdb --map side:buy=1,sell=-1 --apply --yes
uqs data alter duckdb_deals --hdb /path/to/hdb --map side:buy=1,sell=-1 --apply --yes
uqs data alter demo_deals --hdb /path/to/hdb --map side:buy=1,sell=-1 --apply --yes
uqs data alter trades_copy --hdb /path/to/hdb --map side:buy=1,sell=-1 --apply --yes
```

### SP4: a fill's price is `price`

`trades`, `crypto_trades` and `crypto_sim_fills` spelled it `trade_price`. The
fill functions in the quant library (`.qf.port.apply_fills`, `apply_desk_fills`,
`.qf.exec.allocate`, `markout_at_horizons`) read `price`, and so do their output
columns. A column rename on disk is a hard link and a `.d` rewrite, not a
rewrite of the data.

```bash
uqs data alter trades --hdb /path/to/hdb --rename trade_price:price --apply --yes
uqs data alter crypto_trades --hdb /path/to/hdb --rename trade_price:price --apply --yes
uqs data alter crypto_sim_fills --hdb /path/to/hdb --rename trade_price:price --apply --yes
```

### SP9: `crypto_trades.fee_currency` is `fee_ccy`

```bash
uqs data alter crypto_trades --hdb /path/to/hdb --rename fee_currency:fee_ccy --apply --yes
```

A table held in only some partitions is changed only there; a partition written
after the upgrade already has the new shape and is skipped.
