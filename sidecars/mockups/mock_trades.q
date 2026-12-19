/ mock_trades.q - synthetic FX trades, generated per window (.qpipe.source.mock_trades).
/ .
/ A source with nothing behind it. Its transport, `mock`, opens no
/ connection: the credential is an integer SEED, and `query` makes the
/ window's rows from it. Each slot's draws are seeded from the seed and
/ the slot's own time, so the same seed and slot always give the same rows -
/ over any date range, with no data stored anywhere.
/ .
/ To backfill it, give it a seed as its credential:
/     UQF_SOURCE_CRED_MOCK_TRADES=42 uqs job backfill mock_trades_backfill --source-version v1 \
/         --from 2026-09-01 --to 2026-09-08
/ Without one, the worker runs on `fixture` - one hour of the same rows.

\d .

.qpipe.source.mock_trades.source_name:`mock_trades

.qpipe.source.mock_trades.columns:`time`sym`side`qty`px
.qpipe.source.mock_trades.types:"pssff"


.qpipe.source.mock_trades.time_column:`time

/ At most one trade per pair in a slot, so pair and slot identify a row.
.qpipe.source.mock_trades.row_key:`time`sym

/ Generated in UTC.
.qpipe.source.mock_trades.tz:`UTC

/ The pairs traded, and the level each starts at.
.qpipe.source.mock_trades.syms:`EURUSD`GBPUSD`USDJPY
.qpipe.source.mock_trades.base:1.0850 1.2650 149.50

/ One slot a minute; a trade in a slot with this probability, per pair.
.qpipe.source.mock_trades.step:0D00:01
.qpipe.source.mock_trades.rate:0.3

/ Run `f` with q's random seed set to `s`, putting the caller's seed back
/ whether or not `f` throws.
/ @param s a positive int seed
/ @param f a function of one argument, called with (::)
/ @return what `f` returns
.qpipe.source.mock_trades.with_seed:{[s;f]
    saved:system"S";
    system"S ",string s;
    r:@[f;::;{[saved;e] system"S ",string saved; 'e}[saved]];
    system"S ",string saved;
    r}

/ The seed a slot's draws use: the source's seed and the slot's own time, so
/ a slot's trades do not depend on where the window around it starts.
/ @param seed the source's seed, a long
/ @param slot the slot's timestamp
/ @return a positive int
/ @eg .qpipe.source.mock_trades.slot_seed[42;2026.09.01D00:00:00.000000000]
.qpipe.source.mock_trades.slot_seed:{[seed;slot] 1i+"i"$(seed+("j"$slot) div 60000000000) mod 2147483646}

/ One slot's trades: each pair kept with probability `rate`, at its base moved
/ by a slow daily cycle and a small draw. Draws from q's current seed.
/ @param slot the slot's timestamp
/ @return a table of the declared columns
.qpipe.source.mock_trades.slot_trades:{[slot]
    n:count .qpipe.source.mock_trades.syms;
    cycle:1+0.002*sin 2*acos[-1]*("j"$slot)%86400000000000*30;
    t:([] time:n#slot; sym:.qpipe.source.mock_trades.syms; side:n?`buy`sell; qty:1e6*(1+n?5);
        px:.qpipe.source.mock_trades.base*cycle*exp 0.0002*(-0.5+n?1f));
    t where (n?1f)<.qpipe.source.mock_trades.rate}

/ The window's rows: every pair's trades, in time order. Slots are on a fixed
/ grid and each is seeded by its own time, so the same slot gives the same trades
/ over any range.
/ @param seed the source's seed, a long
/ @param range_from the window's start, inclusive
/ @param range_to the window's end, exclusive
/ @return a table of the declared columns, every row in [range_from;range_to)
/ @eg count .qpipe.source.mock_trades.generate[42;2026.09.01D00:00:00.000000000;2026.09.01D01:00:00.000000000]
.qpipe.source.mock_trades.generate:{[seed;range_from;range_to]
    / In nanoseconds: PeachQ refuses a timespan `div` a timespan.
    / Slots sit on a fixed grid from q's epoch, not from range_from: a window starting
    / mid-slot (a --last 2h run) then shares its keys with any overlapping run.
    s:"j"$.qpipe.source.mock_trades.step;
    o:(s-("j"$range_from) mod s) mod s;
    n:0|neg (o-"j"$range_to-range_from) div s;
    slot:(range_from+"n"$o)+(.qpipe.source.mock_trades.step*til n);
    rows:raze {[seed;t] .qpipe.source.mock_trades.with_seed[.qpipe.source.mock_trades.slot_seed[seed;t];{[t;x] .qpipe.source.mock_trades.slot_trades t}[t]]}[seed] each slot; / noqa: QF016 with_seed applies f to ::
    $[count rows; `time`sym xasc rows; 0#([] time:`timestamp$(); sym:`symbol$(); side:`symbol$(); qty:`float$(); px:`float$())]}

/ `seed` is what the `mock` transport opened: the source's credential.
/ Nothing is read or sent - the rows are generated.
.qpipe.source.mock_trades.query:{[seed;range_from;range_to] .qpipe.source.mock_trades.generate[seed;range_from;range_to]}

/ One hour of seed 42's rows: what a run with no credential reads, and what
/ the tests assert against.
.qpipe.source.mock_trades.fixture:{[] .qpipe.source.mock_trades.generate[42;2026.01.02D00:00:00.000000000;2026.01.02D01:00:00.000000000]}

\d .

.qetl.source.define[.qpipe.source.mock_trades.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`transport!
    (.qpipe.source.mock_trades.source_name;`mock_trades;
     .qpipe.source.mock_trades.time_column;.qpipe.source.mock_trades.row_key;
     .qpipe.source.mock_trades.columns;.qpipe.source.mock_trades.types;
     .qpipe.source.mock_trades.query;.qpipe.source.mock_trades.fixture;
     .qpipe.source.mock_trades.tz;`mock)];
