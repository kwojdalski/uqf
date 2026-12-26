# Real-time subscribers

An outside process can follow a table live, the way kdb+tick's real-time
subscriber (RTS) does: it subscribes to a tickerplant and receives every update
as it is published. The first such client is cryptorust's engine, which shows
`crypto_markout` in its terminal.

```text
feed -> stp1 -> rdb1 / wdb1 ...
          \
           sctp1 -> outside subscriber (subscribe, then snapshot)
```

## Where to connect

**`sctp1`, the chained tickerplant, and never `stp1`.** `stp1` is on the
critical path and its connection budget is tight. A slow subscriber's unsent
messages queue on the publisher, so a slow GUI on `sctp1` grows `sctp1`'s queue,
not `stp1`'s. `stp1` and the data tiers do not accept the subscriber's login at
all.

  | Runtime  | `sctp1` (base + 15) | `gateway1` (base + 7) |
  | -------- | ------------------- | --------------------- |
  | `uqf`    | `6065`              | `6057`                |
  | `crypto` | `6465`              | `6457`                |
  | `fx`     | `6665`              | `6657`                |

`--base-port` moves both, as it moves every process.

**The login is `rts`.** `sctp1` is started with its own access list: the starter
pack's logins plus the users in
[`scripts/torqconfig/permissions/subscriber_users.csv`](../../scripts/torqconfig/permissions/subscriber_users.csv).
On the gateway, `rts` holds the `analyst` role, which may call
`.dataaccess.getdata` under the query policies and nothing else. Raw q is
refused. On `sctp1`, a login outside the starter pack's access list may only
subscribe, and only to an [open table](#which-tables-are-open): `.u.sub` and
TorQ's `tablelist` and `subdetails`, with symbol arguments, and no HTTP or
websocket ([`subscribers.q`](../../scripts/torqcode/handlers/subscribers.q)).

## Which tables are open

A table is open to an outside login when it is in the catalog (described in
[`uqs_catalog.q`](../../scripts/processes/uqs_catalog.q) and not hidden there)
and has a row with no role that allows `raw` in
[`querypolicy.csv`](../../scripts/torqconfig/dataaccess/querypolicy.csv). Today
that is `mkt_orderbook`, `crypto_markout`, `duckdb_deals` and `last_value`.
`sctp1` reads both files when it starts. To open another table, add what it
lacks and restart `sctp1` and `gateway1`. If either file cannot be read, no
table is open and `sctp1`'s log says why. A sidecar bundle cannot add a policy
row, so the operator adds one for its table.

- A request naming any other table, alone or in a list, is refused whole, with
  the table's name and the tables that are open.
- `` ` `` for the table means every open table the plant publishes.
- `tablelist` and `subdetails` answer for the open tables only.
- `subdetails` names no log file (`logfilelist` is empty and `logdir` is null),
  because a tickerplant log holds every table's rows. An outside process cannot
  replay the day; it takes a [snapshot](#snapshot).

The stack's own processes and the starter pack's logins are not limited.

## Subscribe

Call `.u.sub` synchronously, once per table, with `` ` `` for every symbol:

```q
h:hopen `:localhost:6465:rts:rts
h(".u.sub";`crypto_markout;`)
/ (`crypto_markout; empty table with the schema)
```

The reply is the table's name and an empty copy of it: its columns and types.
After that, `sctp1` pushes asynchronous messages:

```q
(`upd; `crypto_markout; table)
```

`table` is a q table, already stamped with `time` by `stp1`. `sctp1` batches on
its 200 ms timer, so one message usually carries several rows.

## Snapshot

A subscriber that starts mid-session has no rows until the next update. So
subscribe first, then ask the gateway for recent rows, then apply the live
updates. A row can then appear in both. Rows carry no sequence number, so
de-duplicate on the table's identity columns (for `crypto_markout`, `venue`,
`fill_id`, `horizon`, `kind` and `step`).

```q
g:hopen `:localhost:6457:rts:rts
g(`.dataaccess.getdata;`tablename`starttime`endtime!(`crypto_markout;.z.p-0D00:05;.z.p))
```

The request is held to the table's row in
[`querypolicy.csv`](../../scripts/torqconfig/dataaccess/querypolicy.csv), as any
ordinary user's is. Every table open to a subscriber has one.

cryptorust's `kdb_subscriber.tables` defaults to `crypto_execution_quality`,
which `crypto_markout` replaced: a terminal pointed at this plant lists
`tables: [crypto_markout]` explicitly. `crypto_markout` is a long dataset;
filter `kind = total` for one row per fill and horizon.

## Never publish back

A subscriber must never publish what it receives onto a tickerplant: every row
would come back to it as a new update. cryptorust's kdb subscriber marks
received rows as display data that can reach neither a recorder nor the trading
path.

## Testing a subscriber on this machine

Check delivery with a real client: cryptorust's `kxkdb`, or `kola` from Python.
Hand-run q scripts did not reliably process asynchronous pushes here, and that
looks like a tickerplant that publishes nothing. On the tickerplant,
`.stpps.subrequestall` lists each table's subscribed handles and
`.stplg.msgcount` counts what it received.
