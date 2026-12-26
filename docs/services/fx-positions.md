# FX positions and limits

Processes: `fxordersfeed1` (synthetic order flow) and `fxpositions1` (positions
and limit breaches).

A running book of what the desk is holding, along the dimensions the desk
reports on, with limits and breach alerts - and it runs on stock kdb+ with no
TorQ. Modelled on Data Intellect's [TorQ FX positions
engine](https://dataintellect.com/blog/building-a-torq-fx-positions-engine-with-claude/),
built on this repository's own machinery.

## Which fills it nets

`fxpositions1` nets **`executions`**, the one fill tape: `trades`,
`crypto_trades` and the filled rows of the `orders` tape that `fxordersfeed1`
publishes, mapped by `executions1`. `posbook1` nets the same tape for P&L, so
the exposure here and the positions in `position` reconcile per symbol. An
order's `book` and `product` travel with its fill. A fill that has neither, such
as an FX `trades` fill or a crypto fill, is held under a null book and product
rather than dropped.

## Running it

### On the stack

An ordinary registered process: `uqs start` brings it and `fxordersfeed1` up
with everything else, and it can be named on its own:

```bash
uqs start fxpositions1        # or just `uqs start` for the whole fleet
uqs status                   # lists it with its port and heartbeat
uqs logs -f fxpositions1
uqs restart fxpositions1
```

Reading the book needs no handle of your own --- `--port` is the one
`uqs status` shows for it (`KDBBASEPORT`+39, so 6089 on a default stack):

```bash
uqs query --port 6089 "0!.qpipe.job.fx_positions.positions"
uqs query rdb1 "select from fx_limit_breach"   # the breaches, as rdb1 stores them
uqs query --port 6089                    # an interactive qcon session
```

Breaches need limits, and the job loads them when it starts: a CSV named by
`UQF_FX_POSITION_LIMITS`, one row per limit, with a header naming the scope
columns it caps on (`sym`, and any of `book` and `product`), then `metric`,
`cap` and `severity`:

```text
sym,book,product,metric,cap,severity
EURUSD,london,spot,base_qty,1000000,hard
```

A file that is missing or malformed stops the job from starting, rather than
letting it police nothing. With no file the job starts and logs a warning, and
`fx_limit_breach` stays empty until limits are loaded over IPC with
`.qpipe.job.fx_positions.load_limits`. The limits are watched, so a change made
over IPC, or a restart that drops one, is recorded in `config_change`.

### Without TorQ, on stock kdb+

The same job runs with no TorQ and no orchestrator:

```bash
# Everything in one process: plant, feed, normalizer and service. No ports needed.
# The executions normalizer starts because fx_positions subscribes to its table.
q scripts/jobs/run_stream.q -job fx_positions -feed fx_orders_feed

# Or as separate processes, the way it would run for real.
q scripts/jobs/run_stream.q -plant 5010
q scripts/jobs/run_stream.q -job fx_orders_feed -tp 5010
q scripts/jobs/run_stream.q -job executions    -tp 5010
q scripts/jobs/run_stream.q -job fx_positions  -tp 5010 -port 5011
```

Then, from any q session:

```q
h:hopen `::5011
h"0!.qpipe.job.fx_positions.positions"
```

`lib/torq` is never loaded on any of these: a job is TorQ-free code and the
runner decides the transport.

## What it is made of

Exposure and limits are `.qf.port` (`src/portfolio/desk_positions.q`,
`limits.q`); the service is `.qpipe.job.fx_positions`
(`src/etl/streaming/fx_positions.q`) with `fx_orders_feed.q` as its synthetic
input; `.qetl.tick` (`src/etl/core/tick.q`) is a pub/sub tickerplant in stock
kdb+, and `scripts/jobs/run_stream.q` (`.qproc.standalone`) runs any registered
job with no TorQ.

![The FX positions service](../diagrams/fx-positions-service.svg)

## Four decisions worth knowing

### 1. Risk, not P&L

`positions.q` (`.qf.port`) already tracks a book per sym at weighted-average
cost, carrying realised P&L, and `.qpipe.job.posbook` already publishes it. This
service answers a different question --- *what are we holding* --- along
dimensions `positions.q` cannot be keyed on, and it deliberately has **no marks
and no P&L**.

Marking needs a price source, a convention for a pair never quoted, and a
currency for the answer; `posbook` makes all three, and two modules marking the
same book two ways would drift. Exposure is a fact about the fills alone. The
tree has three position modules, and each earns its place:

  | File                                       | Keyed on | Cost basis                 | Cost per fill         |
  | ---                                        | ---      | ---                        | ---                   |
  | `positions.q` (`.qf.port`)                 | `sym`    | weighted average           | O(1)                  |
  | `allocation.q` (`.qf.exec`)                | anything | matched lots (FIFO/LIFO/…) | O(trades), recomputed |
  | `desk_positions.q` (`.qf.port`)            | anything | none — netted only         | O(1)                  |

### 2. A position is two currencies

Every row carries `base_qty` **and** `quote_qty`. Reporting one of them is how a
cross position hides: a desk long EURUSD and short EURGBP is not long two
things, it is long GBP and roughly flat EUR, and only a per-currency netting
(`.qf.port.desk_ccy_exposure`) says so. Both are running sums over fills, so
`quote_qty` is the cash that actually moved rather than `base_qty` revalued ---
and the difference between them is the trading result, which is what
`break_even` reports.

### 3. Limits are flat data

A limit is a row --- a scope, a metric and a cap --- not a registered function.
Desks change them daily and they arrive from a risk system, so they have to be
loadable and diffable rather than editable.

There is deliberately no notion of a desk-level limit versus a pair-level one. A
limits table scoped on `(sym, book, product)` polices each position; one scoped
on `(sym, book)` caps each pair across a book's products, and one on `sym` alone
caps each pair across the desk. The caller rolls its book up to the level its
limits are written at --- that is a `.qf.port.rollup` call --- so one mechanism
serves every level.

Every scope keeps `sym`, and `load_limits` refuses one that does not (#1260).
`base_qty` is in each pair's base currency and `quote_qty` in its quote
currency, so a total across pairs would add EUR to USD and USD to JPY: a book
long 1mm EURUSD and short 1mm USDJPY would show a `base_qty` of 0 against a book
cap. The service holds no rates to revalue with --- no marks, by design --- so
it refuses the limit rather than compare a meaningless number.

### 4. Breaches are states, so alerts throttle

A position over its limit is over it on every tick until someone trades out of
it. Without throttling the desk gets one alert per timer tick and stops reading
them. `.qf.port.throttle` turns the state back into an event.

The identity it throttles on is **the scope and the metric, never the observed
value**. Including the value would mean a breached position that merely *moved*
looked like a new breach and alerted again. (Taking the scope in
`.qf.port.measure` from anything but the book's own key lets a fill count into
the identity; a test is named after it.)

## Recovery

The plant logs every message it carries. `fx_positions` declares `replay 1b`, so
when it starts against an existing log it replays it **before subscribing**, and
a restart mid-session rebuilds the book it had rather than starting flat - under
TorQ as well as here (`.qetl.job.stream.start` runs the same sequence for both).
Publish is muted during the replay, so the snapshots already sent are not sent
again:

```
run_stream: recovered 19 message(s) from :tplog/uqflocal20260918
```

Replaying *after* subscribing would interleave historical and live batches.

**Across days, the book carries.** The job declares
`carry:`state`table!(`positions;`fx_position_open)`, and the streaming shell
does the rest (#943, #963):

- **At end of day** it publishes the whole book onto `fx_position_open`. The
  plant has already rolled its log, so those rows open the new day's log.
- **On a restart's replay** it sets the book from those rows. The plant tells
  the job its day ended asynchronously, so a fill can be logged ahead of the
  snapshot even though the live job applied it after. Each snapshot row carries
  `carried_to`, the plant time of the last fill the book held, so the shell
  re-applies exactly the replayed fills later than that, however late the
  snapshot reached the log (#960, #1015).
- **Live** it ignores the job's own opening rows.
- **After downtime across one or more end of days** nothing was running to write
  the snapshot, so it first replays the earlier days' logs in order, from the
  day after the last end of day it saw (`catch_up`). The transport must supply
  `earlier_days`, `plant_day` and `has_log`, or state `recovery:0b`; TorQ's
  does.
- **When the carried state is incomplete** - the log of a missed day is gone,
  unreadable or cut off, the end-of-day marker cannot be read, or the snapshot
  would not restore - the job runs, but reads as `failing` in `uqs status`,
  which names the day. Until that is settled it publishes no snapshot and moves
  no marker, so the loss is not carried forward. [When it
  breaks](../guides/when-it-breaks.md#a-job-that-carries-positions-says-its-state-is-incomplete)
  has the two ways out. A first start, a flat book and a day the plant did not
  run on are not incomplete.

So a process restarted at noon holds the same book as one that ran through
midnight. `posbook1` declares the same with `position_open`. Under
`run_stream.q` the plant in the process rolls its own day when the date changes.

The plant logs the **table**, exactly what subscribers receive, not the
list-of-columns form a feed may have published; the raw form would give a job
one shape live and another on recovery.

## What this is not

`.qetl.tick` is not a replacement for TorQ. No discovery, no process manager, no
HDB writedown, no chained plants, no access control. It is the part a single
service needs to stand on its own: subscribe, publish, log, replay. The TorQ
path still exists and still works --- `scripts/processes/torq_stream.q` runs the
same jobs, unchanged, and [the stack architecture](../architecture/stack.md)
describes it. Both plants keep the same [three
invariants](../architecture/pipeline-architecture-example.md#2--the-tickerplant),
so a job behaves identically on either.
