/ book_levels_mock.q - a stand-in for a liquidity provider's level-per-row order book feed
/ (.qpipe.job.book_levels_mock).
/ .
/ WHY. marketdata1 reads book_levels through market_data_from_book_levels (#3581), and nothing else in the
/ tree publishes it: a deployment's connector does (uqs/external/book_levels_feed.py). Without one the table
/ stays empty and an empty table cannot say whether the wiring is wrong or the publisher is idle. This job
/ makes that path demonstrable with q alone, the way cryptomock1 does for crypto.
/ .
/ WHAT IT PUBLISHES. Two synthetic liquidity providers, LPA and LPB, each quoting every .qf.demo pair three
/ levels a side, one row per level, all FULL_AMOUNT spot (settle SP). Both are declared full_amount in
/ .qetl.venue.ladder_sources, which the adapter requires; a feed named here but not there is refused by it.
/ LPB quotes one pip off LPA's mid, so the two books differ. `time` is not published: .u.upd stamps it.
/ .
/ OFF BY DEFAULT: no start_with_all, in no default profile. If a real LP connector feeds book_levels, do not
/ run this beside it - an invented ladder must not interleave with a real one.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.

\d .

/ Where rows go. A stub until .qetl.job.stream.wire points it at a tickerplant (the runner) or a recorder (a test).
.qpipe.job.book_levels_mock.publish:.qetl.job.stream.unwired `book_levels_mock;

/ The feeds, each with its mid's offset from the shared one in pips.
.qpipe.job.book_levels_mock.feeds:`LPA`LPB
.qpipe.job.book_levels_mock.feed_pips:0 1f

/ How deep each feed quotes.
.qpipe.job.book_levels_mock.n_levels:3

/ A pair as an instrument: EURUSD as EUR/USD, the spelling a feed's book carries.
/ @param pair a six-letter pair
/ @return the instrument symbol
/ @eg .qpipe.job.book_levels_mock.instrument `EURUSD -> `$"EUR/USD"
.qpipe.job.book_levels_mock.instrument:{[pair] `$"/" sv 0 3 cut string pair}

/ One tick's book_levels rows from a mid per pair, in .qf.demo.pairs order: per feed, pair and side,
/ n_levels rows best level first.
/ @param mids one mid per .qf.demo pair
/ @param ts the feed's own time for the tick
/ @return the rows: ts, instrument, venue, category, settle, side, lvl, px, qty
/ @eg count first .qpipe.job.book_levels_mock.level_rows[.qf.demo.spot;2026.09.17D10:00:00] -> 60
.qpipe.job.book_levels_mock.level_rows:{[mids;ts]
    n:.qpipe.job.book_levels_mock.n_levels;
    sz:.qf.demo.levels_size n;
    np:count .qf.demo.pairs;
    fd:raze np#'.qpipe.job.book_levels_mock.feeds;
    pi:(count fd)#til np;
    m:mids[pi]+((raze np#'.qpipe.job.book_levels_mock.feed_pips)*.qf.demo.pip pi);
    t:raze {[n;sz;f;pair;m;pip]
        ([] instrument:(2*n)#.qpipe.job.book_levels_mock.instrument pair; venue:(2*n)#f;
            side:(n#`bid),n#`ask; lvl:til[n],til n;
            px:(.qf.demo.levels_one[m;pip;-1;n]),.qf.demo.levels_one[m;pip;1;n];
            qty:sz,sz)}[n;sz]'[fd;.qf.demo.pairs pi;m;.qf.demo.pip pi];
    r:count t;
    (r#ts; t`instrument; t`venue; r#`FULL_AMOUNT; r#`SP; t`side; t`lvl; t`px; t`qty)}

/ The timer period.
.qpipe.job.book_levels_mock.period:0D00:00:01.000

/ Publish this tick's levels from the shared synthetic mids.
.qpipe.job.book_levels_mock.on_timer:{[]
    .qpipe.job.book_levels_mock.publish[`book_levels;.qpipe.job.book_levels_mock.level_rows[.qf.demo.source_level .z.p;.z.p]];
    }

\d .

.qetl.job.stream.define[`book_levels_mock;`procname`subscribe_to`outputs`period`on_timer`note!(
    `booklevelsmock1;
    `symbol$();
    enlist `book_levels;
    .qpipe.job.book_levels_mock.period;
    .qpipe.job.book_levels_mock.on_timer;
    "stands in for a liquidity provider's level-per-row book feed (LPA and LPB, declared full_amount). startwithall:0: start it INSTEAD of a real book_levels connector, never as well as - an invented ladder must not interleave with a real one")];
