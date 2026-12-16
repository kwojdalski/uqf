# Upgrading

What an existing deployment does when a release changes the stored shape of a
table. Each entry gives the exact commands, per table. The commands below are
run by `python/uqs/tests/test_upgrade_3088d.py` against a fixture HDB in the old
layout, which must then pass `uqs data check` against the new schema: they are
not prose only.

**Before any entry, roll the tickerplant's end of day, then upgrade.** An old
tickerplant log carries the old column names, and replaying it into the new
schema would fail or drop the column. Roll the day first, so the log that starts
after the upgrade is written under the new names.

Every command below is a dry run until `--apply`, which asks once (`--yes` skips
the question). Name the HDB with `--hdb DIR`, `--attachment NAME` or `--target`;
the examples use `--hdb /path/to/hdb`. Each run writes an undo journal beside
the HDB (`<hdb>.uqf-alter/`), and `uqs data alter --undo JOURNAL` reverses it.
See [the HDB guide](hdb.md) for what `data alter` writes.

## API consistency audit (#3088)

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
