/ hdb_vol_history.q - the books' history the volatility models are fitted on, out of the local HDB (.qpipe.source.hdb_vol_history, #3064).
/ .
/ hdb_vol_fit_backfill fits the model measures (garch, gjr, har, kalman, hawkes) once a day on a trailing history. This source reads it:
/   `market_data       the window's day - the day the fit is made at the end of
/   `history_before    the days before it, as many as the history is long (.qpipe.source.hdb_vol_history.days, less the window's own)
/ and from each only what a fit reads - the venue stamp, sym, source and the best bid and ask, the flat columns the HDB holds (never a ladder,
/ which a day of books would make impossible to hold) - and only the books at which the MID changed: a book whose mid is that of the one before
/ it adds no return and no event to a mid series, even when both of its sides moved (#3264). The look-back and the window are read as ONE
/ series and split at the window's start, so the window's first book is a move only if it moved from the look-back's last (#3102, #3264).
/ .
/ COMPLETE THROUGH the newest book the HDB holds, for the reason hdb_vol_book's header gives.
/ .
/ Live: export UQF_SOURCE_CRED_HDB_VOL_HISTORY=localhost:<hdb1's port> in the shell `uqs job backfill` runs from. Without it, the fixture is used.

\d .

.qpipe.source.hdb_vol_history.source_name:`hdb_vol_history

/ The flat columns of market_data a mid is made of.
.qpipe.source.hdb_vol_history.columns:`source_time`sym`source`bid`ask
.qpipe.source.hdb_vol_history.types:"pssff"

.qpipe.source.hdb_vol_history.time_column:`source_time

.qpipe.source.hdb_vol_history.row_key:`sym`source`source_time

/ How many days a fit's history spans, the window's day included.
.qpipe.source.hdb_vol_history.days:3

/ The supporting input: the days before the window.
.qpipe.source.hdb_vol_history.supporting:enlist[`history_before]!enlist .qetl.plant.columns[`market_data;.qpipe.source.hdb_vol_history.columns]

.qpipe.source.hdb_vol_history.tz:`UTC

/ Venue time against the plant's `time` the HDB is partitioned by: see .qetl.io.venue_skew for the default and what a row beyond it costs.
.qpipe.source.hdb_vol_history.skew:.qetl.io.venue_skew

/ The books of [from_ts; to_ts) at which the mid of the top changed, both sides quoting, with enumerated symbols decoded on the HDB.
/ What runs on the HDB: `query` sends it through .qetl.source.ipc, once over the look-back and the window together.
/ @param from_ts inclusive lower bound
/ @param to_ts exclusive upper bound
/ @return source_time, sym, source, bid, ask by source_time
/ @private
.qpipe.source.hdb_vol_history.rows:{[from_ts;to_ts;span]
    r:select source_time, sym, source, bid, ask from `market_data
        where date within span, source_time>=from_ts, source_time<to_ts, not null bid, not null ask;
    r:`source_time xasc r;
    r:select from (update moved:differ 0.5*(bid+ask) by sym, source from r) where moved;
    flip {[c] $[(abs type c) within 20 76h; value c; c]} each flip `source_time`sym`source`bid`ask#r}

/ The window's day, and the days before it.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return `market_data`history_before!(the window's books; the earlier days')
.qpipe.source.hdb_vol_history.query:{[h;range_from;range_to]
    back:(.qpipe.source.hdb_vol_history.days-1)*1D;
    / one read, split: two reads would each start their own series, and each one's first book would read as a move
    r:.qetl.source.ipc_span[h;.qpipe.source.hdb_vol_history.rows;range_from-back;range_to;.qpipe.source.hdb_vol_history.skew];
    w:r[`source_time]>=range_from;
    `market_data`history_before!(r where w;r where not w)}

/ The instant through which the HDB holds the books: its newest book's source stamp, capped by its newest partition's date, -0Wp when it holds none.
/ @param h an open handle to the HDB
/ @return the exclusive instant through which the books are present
/ @eg .qpipe.source.hdb_vol_history.complete_through[{2026.09.17D10:00:25}]  ->  2026.09.17D10:00:25.000000000
.qpipe.source.hdb_vol_history.complete_through:{[h]
    .qetl.source.ipc_call[h;{[a] .qetl.mapped.newest a};enlist `order`market!(.qetl.mapped.market_order[];`)]}

/ A fixture of a fittable history: sym X on source LP_A, a mid that walks on a seeded wiggle, a change a second for 3000 seconds on
/ 2026.09.17 from midnight (the window's day) and 3000 more ending at that midnight (the day before). Deterministic, so a fit on it is.
/ @return `market_data`history_before!(...)
/ @eg count .qpipe.source.hdb_vol_history.fixture[]`market_data  ->  3000
.qpipe.source.hdb_vol_history.fixture:{[]
    day:{[start]
        n:3000;
        mid:100f*exp sums 0.0004*(sin 1.7*til n)*(1f+(0.5*cos 0.31*til n));
        ([] source_time:start+(1000000000*til n); sym:n#`X; source:n#`LP_A; bid:mid-0.01; ask:mid+0.01)};
    `market_data`history_before!(day 2026.09.17D00:00:00;day 2026.09.16D23:10:00)}

.qetl.source.define[.qpipe.source.hdb_vol_history.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`supporting`complete_through!
    (.qpipe.source.hdb_vol_history.source_name;`market_data;.qpipe.source.hdb_vol_history.time_column;.qpipe.source.hdb_vol_history.row_key;.qpipe.source.hdb_vol_history.columns;.qpipe.source.hdb_vol_history.types;.qpipe.source.hdb_vol_history.query;.qpipe.source.hdb_vol_history.fixture;.qpipe.source.hdb_vol_history.tz;.qpipe.source.hdb_vol_history.supporting;.qpipe.source.hdb_vol_history.complete_through)];

\d .
