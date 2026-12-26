# Feed

A feed invents its own rows on a timer. Nothing upstream of it exists in the
stack: the synthetic FX quotes, the order flow, the mock crypto recorder are all
feeds. If your rows come from a plant table, you want [etl.md](etl.md) instead.

## Command

```bash
uqs job new pulsefeed --outputs pulse --schema "sym:symbol, px:float"
```

**There is no `--kind feed`.** A streaming job that subscribes to nothing is a
feed, and the scaffold derives that. Omitting `--subscribe-to` is the whole
signal.

<!-- scaffold-transcript: pulsefeed --outputs pulse --schema "sym:symbol, px:float" -->
```
scaffold pulsefeed:
  create src/etl/streaming/pulsefeed.q
  append to src/etl/plant_tables.q
  append to tests/q/test_stack_tables.q
  append to scripts/processes/uqs_catalog.q
  create tests/q/test_pulsefeed.q
  append to docs/architecture/stack.md
  append to docs/services/README.md
  note: describe pulse: replace its two SCAFFOLDED lines in scripts/processes/uqs_catalog.q - the description, and the .qcat.unbounded reason (or swap that for a querypolicy.csv row) - or, if the desk should not see it, delete both and add the table to .qcat.hidden with the reason
  note: implement .qpipe.job.pulsefeed.on_timer, then replace the scaffolded test
  note: describe pulsefeed1: replace its SCAFFOLDED card in docs/services/README.md and its SCAFFOLDED comment in docs/architecture/stack.md
  note: add pulsefeed1 to a profile: name it in a profile's tuple in python/uqs/src/uqs/model/profiles.py, or exempt it in python/uqs/src/uqs/model/unprofiled.py with the reason (before it is written, --profile NAME or --unprofiled REASON does either) - `uqs profile list` shows the sets and their connection budget
```

## What you get

```q
\d .

/ Where rows go. A stub until .qetl.job.stream.wire points it at the tickerplant
/ (the runner) or at a recorder (a test). Never call .u.upd from here.
.qpipe.job.pulsefeed.publish:.qetl.job.stream.unwired `pulsefeed;

.qpipe.job.pulsefeed.on_timer:{[]
    '"pulsefeed.on_timer: not implemented";
    }

\d .

.qetl.job.stream.define[`pulsefeed;`procname`subscribe_to`outputs`period`on_timer`note!(
    `pulsefeed1;
    `symbol$();                    / subscribes to nothing - this is what makes it a feed
    enlist `pulse;
    0D00:00:01;                    / the timer period, one second by default
    .qpipe.job.pulsefeed.on_timer;
    "SCAFFOLDED: say why this exists, and why it does or does not start with the stack")];
```

**`on_timer` is niladic.** That is the difference from an etl, whose
`on_batch[t;x]` is handed the rows that arrived. A feed is handed nothing and
must produce everything, so whatever it needs between ticks --- a price level, a
sequence number, an RNG seed --- is state in its own namespace.

## Rules

**Never publish `time`.** `.u.upd` stamps its own on receipt (invariant 1). A
`time` column in your output is silently overwritten, so a row you stamped in
the past arrives stamped now.

**Never call `.u.upd`.** Call `publish` in your own namespace. The runner wires
it to the tickerplant; a test wires it to a recorder and reads your output as
data. That is what lets the job be tested with no TorQ present, and
`scripts/gates/check.py etl-layering` fails the build if anything under `src/`
reaches for `.qtorq`.

**Keep the randomness in `on_timer`, and nowhere else.** This is the convention
every feed in the tree follows, and it is not about seeding --- it is about
where `rand` is allowed to appear. The row-building function takes the draws as
*arguments*, so it is deterministic and its output can be asserted; `on_timer`
is the only place that draws.

`crypto_mock.q` states it on its fill decision: *"The draws are ARGUMENTS ... so
this function is deterministic and its decisions can be asserted; on_timer
supplies the randomness."* A feed whose logic is a pure function of its draws
can be asserted exactly; one that calls `rand` inside its row builder can only
be checked for shape.

## Timer

`period` is `0D00:00:01` by default and `--period` sets it (`--period 500ms`,
written as `0D00:00:00.500`): a DURATION, or a q timespan kept as written. It is
a field in the declaration, so changing it later is a one-line edit.

## Polling a source

A feed that ticks makes rows up; a feed that polls fetches them from somewhere
else. Scaffold the second with `--poll`:

```
uqs job new rates_feed --outputs rates --schema "sym:symbol, mid:float" --poll
uqs job new book_feed --outputs books --schema "sym:symbol, px:float" \
    --poll --cursor-fields time,securityId,priceBookType
```

Instead of `on_timer` it writes `fetch`, `normalize` and `next_cursor`, each
throwing until written, and declares them as `poll`. `--cursor-fields` makes the
cursor the row's position and writes the `load`, `save` and `advances` trio and
`next_cursor` for it. `--poll` refuses a job that subscribes: the plant feeds
that one, so there is nothing to fetch.

A polling feed declares its steps as `poll` instead of writing `on_timer`, and
gets a timer built from them that fetches the page after its cursor, normalizes
it, publishes it and then advances the cursor:

```q
.qetl.job.stream.define[`vectorize2;`procname`subscribe_to`outputs`period`poll!(
    `vectorize2_1;`symbol$();enlist `wide_orderbook;0D00:00:05;
    `fetch`normalize`next_cursor`source!(
        fetch;                         / [cursor] -> the page after it
        normalize;                     / [page] -> what is published
        {[page] last page`ts};         / [page] -> the cursor that acknowledges it
        `vectorize_source))];          / optional: lets a preview say live or fixture
```

`normalize` returns a table when the feed publishes one table, else a dictionary
of table -> rows. An optional `close` releases whatever `fetch` opened, and
`cursor` names the cursor file when it is not the job's name.

A cursor that is not a timestamp declares how it is kept: `load`, `save` and
`advances`, all three or none. A source that pages through rows sharing a
timestamp needs the row's position, and the stock answer keeps every field:

```q
`load`save`advances!(
    .qetl.job.continuous.load_cursor_value;                     / a q value, types intact
    .qetl.job.continuous.save_cursor_value;
    .qetl.job.continuous.lexically_after[`time`securityId`priceBookType])
```

with `next_cursor` returning `` `time`securityId`priceBookType#last page``. The
timer checks the cursor advances before it publishes, and saves it only after
the publish succeeds; the preview runs the same check and saves nothing.

Both stock cursors survive a crash mid-save. The new cursor is written beside
the old one and renamed into place, and the old one is kept as `.bak`. A cursor
file that will not parse falls back to `.bak` - one page fetched again - and is
refused when that is unreadable too. It is never read as "no cursor", which a
feed would take as its first run and republish everything. A feed with its own
`load` and `save` should write through `.qetl.job.bounded.state.durable_lines`
or `durable_set` to get the same.

A row stamped in the future is held back. A cursor saved at such a row's time
would pass over every row until that date, so a row whose cursor time (the
timestamp, or the first field of a compound cursor) is more than five minutes
ahead of the feed's own clock is neither published nor acknowledged. The rows
before it are. The job shows `failing` in `uqs status`, naming the row, until
the row is corrected at the source or its time comes; it is then published once.
A source that stamps in another zone's time, or whose clock runs ahead, declares
how far in `poll`: `` `max_ahead`` with a timespan, such as `0D03`. A saved
cursor that is already in the future stops the feed, and the error says what to
do. One less than 14 hours ahead is most likely such a source, so it asks for
`max_ahead`: nothing was passed over, and nothing is published twice. Further
ahead, or when you know that one row was stamped wrong, put the cursor back
before the first row it passed over, in single quotes:

```bash
uqs query demo_deals_feed1 '.qetl.job.stream.rewind[`demo_deals_feed;2026.12.25D00:00]'
```

Rows after that instant are published again.

Declaring the steps is what makes the feed previewable:

```
uqs job preview vectorize2 --limit 10
```

fetches one real page and shows what it would publish and where the cursor would
move, holding each table against the plant's. Nothing is published, and the
cursor is read, never written - so it is safe beside the running feed. It exits
1 when the output would not fit the plant or the cursor would not advance. A
feed written as one `on_timer` cannot be previewed: running it would publish.
Nor can a job that subscribes, whose input comes from the plant.

`--trace` shows the queries the page's fetch sends: each one before it goes,
with the job and the cursor it fetched after, and again with its rows and
milliseconds or its error, including the fetch that hung if the preview times
out. Only a query sent through a traced path appears: for a polling feed that is
`.qetl.source.ipc_call[h;{[c] select ... where time>c};enlist cursor]`. A fetch
that writes `h(...)` itself stays invisible, so `uqs job install` refuses a
sidecar with such a line, naming it. A line that must stay direct says so with
`/ untraced: <why>`.

```
uqs job preview vectorize2 --trace
```

### Previewing recent data

The saved cursor can be far behind, and a first run's lookback wider than you
want while troubleshooting. `--last` previews a recent window instead of the
next page:

```
uqs job preview vectorize2 --last 30s --limit 1 --trace
```

The window is `[now - 30s, now)`, with `now` one UTC instant captured once.
`--last` takes a positive whole number and `ms`, `s`, `m`, `h` or `d`; a window
further back is given as every command takes a time range (`--from`/`--to`,
`--date`). The preview builds a temporary starting cursor for the window's
start, fetches after it, and keeps the rows inside the window, judging each by
the feed's own `next_cursor` and `advances`. The saved cursor is not read or
written, nothing is published, and the output says it is a recent-data sample,
not the running job's next page.

The starting cursor is the feed's own. A timestamp cursor needs nothing: it
starts 1ns before the instant. A feed with its own `load`, `save` and `advances`
must declare `start_cursor`, `[instant] -> the cursor just before instant`, in
its `poll`. Without it, `--last` refuses the feed, because only the feed knows
its tie-breakers' types. `uqs job new --poll --cursor-fields` writes the step
for you to fill in:

```q
start_cursor:{[instant] `time`securityId`priceBookType!(instant;`;0N)}
```

A feed may also declare `page_limit`, the most rows one fetch returns. A recent
preview reports it, and says so when the page was full: the window may then hold
rows past the ones shown. `--last` narrows the data asked for. It does not make
the query fast; filtering and partition pruning are the source adapter's.

"Fits the plant" is `.qetl.plant.problems`, and the timer applies the same check
before it publishes: a page that does not fit is refused whole, with nothing
published and the cursor left where it was. Each table's columns, and their
order, must match the plant's. Each plain column's type must match exactly. Each
list column - one the schema declares as `()`, like a price ladder - has every
row checked against the element type `src/etl/plant_tables.q` declares for it
beside the table:

```q
mkt_orderbook:([]time:`timestamp$(); sym:`g#`symbol$(); bid_prices:(); ask_prices:())
nested[`mkt_orderbook;`bid_prices`ask_prices!"FF"];
```

`"F"` is float vectors, `"C"` strings, `"S"` symbol lists, `"P"` timestamp
lists, and `" "` a column that holds any value on purpose. A table with an
undeclared list column fails `test_plant_tables.q`, and a page for it is
refused, because an empty `()` has no type of its own to compare against. An
empty page passes its list columns, since it has no rows to hold the wrong
thing; its columns are still checked.

## Then

Implement `on_timer`, replace `tests/q/test_pulsefeed.q` entirely, and add
`pulsefeed1` to a profile in
[`profiles.py`](../../python/uqs/src/uqs/model/profiles.py) (or scaffold with
`--profile NAME`) --- a feed is usually a *dependency* of something rather than
a leaf, so it most often arrives in a profile by being what a leaf reads, not by
being named.
