/ posbook.q - the whole of the position-book job (.qpipe.job.posbook).
/ .
/ Subscribes to `executions` and `market_data`, folds every fill through
/ .qf.port into a running book, marks each fill to the mid as of its own
/ source_time (see WHEN THE MARK IS TAKEN), and publishes `position`.
/ .
/ EXECUTIONS AND MARKET_DATA, NOT TRADES AND QUOTE. This job used to
/ subscribe to the FX tables directly, and a second job - crypto_posbook -
/ ran the same transform over the crypto ones, because the two markets spell
/ a fill and a book differently. The normalizers (executions.q,
/ market_data.q) now spell them one way, so this file knows nothing about
/ where a fill or a book came from: FX and crypto positions land in one
/ book, from one subscription each, and a third market is a mapping in a
/ normalizer rather than a branch here.
/ .
/ The mark is the level-0 mid of a market_data book, or for a market priced
/ across venues the best mid over live venues: .qf.mkt's per-market rule
/ (.qf.mkt.price_rules, #998), which last_value publishes by too.
/ A `marks` normalizer used to publish that mid as a table of its own, for
/ this job alone - a process, a plant connection and a stored table for
/ (bid+ask)%2.
/ .
/ WHEN THE MARK IS TAKEN (#1229). A fill is marked to the last mid known AS OF
/ THE FILL'S OWN EVENT TIME (its source_time): a book stamped after the fill
/ never marks it, however early it was delivered. Books at 12:00:00 (1.10)
/ and 12:00:10 (1.20) and a fill at 12:00:05 delivered after both: marked
/ 1.10. The job keeps an event-time history of mids (.qetl.enrich buffers)
/ and asks .qf.mkt.lookup, the shared as-of rule. FX: a history per sym, the
/ mid of the latest book at or before the fill (a book AT the fill's time
/ counts), with no age limit, as the last mid never had one. Crypto: a
/ history of each venue's top per sym and venue, and the best mid across the
/ venues whose top at the fill's time is within .qpipe.job.posbook.reference_max_age of
/ it (#886), so a venue silent for longer than that does not mark the fill.
/ .
/ A late, older book (#1088, #1049) is inserted at its own time. It marks only
/ fills stamped between it and the next newer book, and cannot rewind a mark
/ that a newer book already set for later fills. No mid at or before the fill
/ - a sym never quoted, or the fill older than every book held - marks the
/ fill at its own price (zero unrealized), the long-standing fallback.
/ .
/ HOW FAR BACK. history_retention (one minute) is how long before a sym's
/ (or venue's) newest book its rows are kept, plus one anchor row older than
/ that, so the latest book is never dropped. It is twelve times
/ reference_max_age and far above how late an execution is reported
/ (seconds). A fill stamped before the retained history cannot be marked as
/ of its time, and takes the fill-price fallback rather than a mark from
/ AFTER it; the job logs a warning counting such fills.
/ .
/ REPLAY. Live and replay mark identically: replay hands the job the same
/ log in the same order, the history is rebuilt from the replayed books (it is
/ declared state, not carried), and a mark depends only on the books seen
/ before the fill, in that order. After a restart across end of day, catch-up
/ replays earlier days' books before their fills, and a fill with no book yet
/ replayed takes the fallback exactly as it did live. test_replay_equivalence.q
/ restarts at every point.
/ .
/ WHAT A RESTART CANNOT REPLAY (#2460). A clean restart on a new day replays
/ that day's log alone, and the previous day's last mid of a pair that has not
/ quoted yet today is in no log it reads. A running job holds it (the FX mark
/ has no age limit); a restarted one would mark the fill at its own price. So
/ once the replay is done, seed_mids reads the latest two-sided top of book of every
/ (sym; venue) from before the plant's log began from the HDB, on the
/ mapped partitions (.qetl.mapped.last_tops: the as-of join runs where the
/ market is mapped, never a copy of it), and adds each sym's latest mid to the
/ history at its own time. It is older than every book of today, so it marks
/ only the fills that precede them, as the running job's would. Crypto is not
/ seeded: its marks expire after .qf.mkt.reference_max_age, which a day-old top
/ is far past. A process with no HDB restarts as before, and says so.
/ .
/ WHAT IS IN THIS FILE: the schemas, the marking transform with its examples,
/ the batch handler, the book and the mark cache, and the declaration the
/ runner reads. Every step, in the order it runs.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.
/ .
/ The output schema is the published table in src/etl/plant_tables.q
/ WITHOUT `time`, which .u.upd stamps on receipt (invariant 1).

\d .

/ ------------------------------------------------------------- THE SHAPES

.qpipe.job.posbook.position_book:([] sym:`symbol$(); qty:`float$(); avg_price:`float$(); realized_pnl:`float$())
/ The fills the transform reads: an `executions` row renamed - when it
/ happened (source_time, not the plant's stamp) as time, its price as
/ price. ONE reshaping, used both for the transform's declared input
/ and for every live batch, so the declaration is the plant's own table run
/ through the same select: a column the plant renames fails here, at load,
/ rather than in a trapped error on every batch (#817).
.qpipe.job.posbook.as_trades:{[x] select time:source_time, sym, side, price, size from x}
/ The transform's trades also carry mark_mid: the mid prevailing at the
/ fill's own time, null when there is none (the handler computes it).
.qpipe.job.posbook.position_trades:update mark_mid:`float$() from .qpipe.job.posbook.as_trades[.qetl.plant.shape `executions]
.qpipe.job.posbook.position:.qetl.plant.published `position

/ ---------------------------------------------------------- THE TRANSFORM

/ Apply a batch of fills to the position book and mark each result.
/ .
/ The book is an INPUT, not a global the transform updates: the batch
/ handler passes its current book in and rebuilds it from the output, whose
/ last row per sym is that sym's new position. That is what lets a batch of
/ fills against a given book have an expected answer at all.
/ .
/ One output row per fill, in fill order, each marked to its mark_mid - the
/ mid prevailing at the fill's own time - or to the fill's own price when
/ that is null, which is this job's long-standing fallback.
/ .
/ The declared input is exactly what this reads: time, sym, side,
/ price, size, mark_mid - the normalized `executions` table, renamed on the way
/ in by on_batch (source_time to time). It used to
/ carry pip_factor too, which nothing here touched - and a transform that
/ demands a column it does not read cannot serve a fill table that lacks
/ it. A crypto fill has no pip (its price is in quote units), and crypto
/ fills reach this transform through `executions` like any other. Declare
/ what you read.
/ @param book the current positions, unkeyed
/ @param batch the fills, in arrival order, each with the mid
/   prevailing at its time (null for none)
/ @return one position row per fill
.qpipe.job.posbook.mark_positions:{[book;batch]
    if[0=count batch; :.qpipe.job.posbook.position];
    step:{[acc;trade]
        s:trade`sym;
        b:.qf.port.apply_fill[acc 0;s;trade`size;trade`price;trade`side];
        row:b s;
        mark:$[null trade`mark_mid; trade`price; trade`mark_mid];
        unrealized:.qf.port.unrealized_pnl[b;s;mark];
        (b;acc[1],enlist `sym`qty`avg_price`realized_pnl`mark_price`unrealized_pnl`total_pnl!
            (s;row`qty;row`avg_price;row`realized_pnl;mark;unrealized;unrealized+row`realized_pnl))};
    last step/[(1!book;.qpipe.job.posbook.position);batch]}

/ The book a position batch leaves behind: the last row per sym, over the
/ book it started from.
/ @param book the book before the batch, unkeyed
/ @param positions mark_positions' output for that batch
/ @return the new book, unkeyed
.qpipe.job.posbook.next_book:{[book;positions]
    0!(1!book),select last qty, last avg_price, last realized_pnl by sym from positions}

/ --------------------------------------------------------------- THE JOB

/ Where rows go. A stub until .qetl.job.stream.wire points it at the tickerplant
/ (the runner) or at a recorder (a test).
.qpipe.job.posbook.publish:.qetl.job.stream.unwired `posbook;

/ The running book - .qf.port's own keyed shape (sym -> qty/avg_price/
/ realized_pnl). The transform takes it as an input and the batch handler
/ rebuilds it from the transform's output, so the book only ever changes
/ through a computation that has expected tables.
.qpipe.job.posbook.book:1!.qpipe.job.posbook.position_book;

/ The fills the book has applied, by identity - (venue; sym; fill_id),
/ .qf.port.fill_identity (#2878, #3312): a filled order delivered twice is
/ one fill, as order_quality and the markouts count it,
/ so its repeat is dropped (.qf.port.first_deliveries). Rebuilt by a replay
/ from the fills it replays, and forgotten after `remember`.
.qpipe.job.posbook.applied:.qf.port.no_fills_applied[];
.qpipe.job.posbook.remember:1D

/ How far back, before a sym's (or venue's) newest book, its history is kept
/ - see HOW FAR BACK in the header.
.qpipe.job.posbook.history_retention:0D00:01:00

/ The FX mid history: every own-book market's level-0 mid per sym, by the
/ book's source_time, off the `market_data` subscription. A late older book
/ is inserted at its own time (#1088).
.qpipe.job.posbook.mid_history:.qetl.enrich.new`keys`time`retention`schema!(enlist `sym;`source_time;.qpipe.job.posbook.history_retention;([] sym:`symbol$(); source_time:`timestamp$(); mid:`float$()))

/ Each crypto venue's top-of-book history, per sym and venue, off the same
/ subscription. A crypto fill is marked to the BEST MID ACROSS VENUES whose
/ top as of the fill's time is fresh (crypto_marks) - the library's one
/ reference price, which crypto_markout scores against too (#886). `time` is
/ the venue's source_time, not the plant's arrival stamp; an older book that
/ arrives late is inserted at its own time (#1049).
.qpipe.job.posbook.crypto_tob:.qetl.enrich.new`keys`time`retention`schema!(`sym`venue;`time;.qpipe.job.posbook.history_retention;([] sym:`symbol$(); venue:`symbol$(); time:`timestamp$(); bid:`float$(); ask:`float$()))

/ The mid prevailing at each fill's own time, for the FX syms: .qf.mkt.lookup
/ over the history, no age limit. Null where no book is held at or before the
/ fill.
/ @param hist the mid_history buffer
/ @param batch fills as as_trades gives them (time is the fill's source_time)
/ @return a float list, one per fill, null for none
/ @eg .qpipe.job.posbook.fx_marks[.qetl.enrich.add[.qpipe.job.posbook.mid_history;([] sym:2#`EURUSD; source_time:2026.09.17D12:00:00 2026.09.17D12:00:10; mid:1.10 1.20)];([] time:enlist 2026.09.17D12:00:05; sym:enlist `EURUSD)]  ->  enlist 1.1
.qpipe.job.posbook.fx_marks:{[hist;batch]
    ev:select sym, time from batch;
    h:hist,enlist[`rows]!enlist select from hist[`rows] where sym in ev`sym;
    (.qetl.enrich.lookup[h;ev;`event_time`attach`tolerance!(`time;enlist `mid;0Nn)])`mid}

/ The oldest a venue's top may be and still set a crypto mark: posbook's OWN
/ setting, taken once from the library's cross-venue default (#2656), not the
/ library constant itself - last_value has its own, so tuning one no longer
/ moves the other. Read where it is used. Not audited: posbook has no
/ config_change output, which test_config_audit.q requires of an audited job.
.qpipe.job.posbook.reference_max_age:.qf.mkt.reference_max_age

/ The crypto marks for a batch of fills: per fill, the best mid across the
/ venues whose top AS OF THE FILL'S TIME is within .qpipe.job.posbook.reference_max_age
/ of it. Null for a fill with no fresh venue, so the transform falls back to
/ the fill's own price, as it does for a sym never quoted.
/ .
/ This reverses #1058, which priced at the later of the batch's newest fill
/ and the newest held top because only each venue's NEWEST top was held. The
/ history is now held, so the mark is the value at the fill, not "now".
/ @param tob the crypto_tob buffer
/ @param batch fills as as_trades gives them: `time` is the fill's
/   source_time, the clock crypto_tob's books are stamped on
/ @return a float list, one per fill, null for none
/ @eg .qpipe.job.posbook.crypto_marks[.qetl.enrich.add[.qpipe.job.posbook.crypto_tob;([] sym:2#`$"BTC-USDT"; venue:`a`b; time:2026.09.17D10:00:00.1 2026.09.17D10:00:00.2; bid:100 101f; ask:102 103f)];([] time:enlist 2026.09.17D10:00:00.5; sym:enlist `$"BTC-USDT")]  ->  enlist 101.5
.qpipe.job.posbook.crypto_marks:{[tob;batch]
    t:select from (tob`rows) where sym in batch`sym;
    if[(0=count t) or 0=count batch; :(count batch)#0n];
    .qf.mkt.best_mid_across_venues[t;select sym, time from batch;.qpipe.job.posbook.reference_max_age]}

/ The canonical tables this job reads, as the plant delivers them - the
/ normalizers' outputs with `time` stamped in front. Declared so that
/ tests/q/test_stack_tables.q can hold them to the plant's own.
.qpipe.job.posbook.executions:.qetl.plant.shape `executions
.qpipe.job.posbook.market_data:.qetl.plant.shape `market_data

/ Net one executions batch into the book and publish its position rows.
/ @param x the executions rows, as a table
/ @return nothing
.qpipe.job.posbook.apply_fills:{[x]
    / A fill the book cannot apply is dropped and said out loud, as fx_positions does (#2565), BEFORE its identity
    / is recorded: recorded first, the corrected redelivery of that fill was dropped as already applied and the
    / book never saw it (#3506). apply_fill refuses a fill it cannot apply (#2380, #2533) and a throw here loses
    / the whole batch for good - it is not redelivered. A price or size that is zero, negative or infinite is not
    / a fill either (.qf.mkt.level_ok, #3263): one infinite price carried in the book made its P&L -0w for good.
    bad:(not .qf.mkt.level_ok["f"$x`price;"f"$x`size]) or not (x`side) in -1 1;
    if[any bad;
        .qetl.log.ch.warn[`transform;"dropped fills with a price or size that is not positive and finite, or a side that is not 1 or -1 - they cannot be applied";
            (enlist[`job]!enlist `posbook),enlist[`fills]!enlist `long$sum bad];
        x:x where not bad];
    / a fill delivered again is one fill, not two (#2878)
    r:.qf.port.first_deliveries[.qpipe.job.posbook.applied;x;.qpipe.job.posbook.remember];
    `.qpipe.job.posbook.applied set r`seen;
    if[any r`repeat;
        .qetl.log.ch.warn[`transform;"dropped fills already applied - a fill delivered again is not applied again";
            (enlist[`job]!enlist `posbook),enlist[`fills]!enlist `long$sum r`repeat];
        x:x where not r`repeat];
    / nothing left to apply: a zero-row batch is not published (#3263)
    if[0=count x; :()];
    trades:.qpipe.job.posbook.as_trades[x];
    fx:.qpipe.job.posbook.fx_marks[.qpipe.job.posbook.mid_history;trades];
    cr:.qpipe.job.posbook.crypto_marks[.qpipe.job.posbook.crypto_tob;trades];
    / a crypto sym has no FX history (own_book_mids skips it), so the
    / crypto mark leads and the FX mark fills where it is null
    marks:fx^cr;
    .qpipe.job.posbook.note_unmarked[trades;marks];
    out:.qetl.transform.apply[`position;`book`batch!(
        0!.qpipe.job.posbook.book;
        update mark_mid:marks from trades)];
    `.qpipe.job.posbook.book set 1!.qpipe.job.posbook.next_book[0!.qpipe.job.posbook.book;out];
    .qpipe.job.posbook.publish[`position;out];
    }

/ Warn about fills that took the fill-price fallback although their sym has
/ history, each for its own reason (#3199): a fill stamped before the oldest
/ book retained for its sym is older than the history, and any other is
/ unmarked because no book was fresh at its time (a crypto venue quiet for
/ longer than reference_max_age). A never-quoted sym is the ordinary fallback
/ and is not warned about.
/ @param trades the batch of fills, time being each fill's source_time
/ @param marks their mids, null for none
/ @return nothing
/ @private
.qpipe.job.posbook.note_unmarked:{[trades;marks]
    held:(select sym, at:source_time from .qpipe.job.posbook.mid_history[`rows]),select sym, at:time from .qpipe.job.posbook.crypto_tob[`rows];
    oldest:exec min at by sym from held;
    unmarked:(null marks) & trades[`sym] in key oldest;
    before:unmarked & trades[`time]<oldest trades`sym;
    stale:unmarked & not before;
    job:enlist[`job]!enlist `posbook;
    if[any before; .qetl.log.ch.warn[`transform;"fills older than the retained mid history were marked at their own price";job,`fills`retention!("j"$sum before;.qpipe.job.posbook.history_retention)]];
    if[any stale; .qetl.log.ch.warn[`transform;"fills with no book fresh at their time were marked at their own price";job,`fills`max_age!("j"$sum stale;.qpipe.job.posbook.reference_max_age)]];
    }

/ Executions: apply every fill in the batch in arrival order, mark each to the
/ mid prevailing at its own source_time, and publish one position row per fill. The book is rebuilt from those rows BEFORE
/ publishing, as it was when this was inline: the fills will not be
/ redelivered, so a failed publish must not also lose them from the book.
/ Market data: just add each book's mid (FX) or top (crypto) to its history.
/ .
/ A fill's `time` for the transform is its source_time - when it happened -
/ not the plant's stamp on the normalized row, which is when it was
/ reshaped. An FX mark is per sym and, of two books at the same time, the
/ last to arrive wins; .qf.port keys a book on sym alone, so that is the
/ resolution it has. A crypto mark is the best mid across venues fresh at the
/ fill's time (crypto_marks, #1229).
/ @param t the table the batch arrived on
/ @param x the rows, as a table
/ @return nothing
.qpipe.job.posbook.on_batch:{[t;x]
    $[t=`executions;
        .qpipe.job.posbook.apply_fills[x];
      t=`market_data;
        [`.qpipe.job.posbook.mid_history set .qetl.enrich.add[.qpipe.job.posbook.mid_history;
            select sym, source_time, mid from .qf.mkt.own_book_mids x];
         `.qpipe.job.posbook.crypto_tob set .qetl.enrich.add[.qpipe.job.posbook.crypto_tob;.qf.mkt.venue_tops x]];
      ()];
    }

/ How far before the plant's log began an HDB book may be and still seed the
/ mid history: a weekend and a holiday on top of it, the reach hdb_fx_markouts
/ gives its own look-back cap.
.qpipe.job.posbook.seed_lookback:7D

/ Seed the mid history with the market as it stood before `before`: the latest
/ mid of every sym priced on its own book, from the HDB, at the book's own time: the newest book quoted on
/ BOTH sides, as own_book_mids drops a one-sided one and the running job keeps the mid
/ before it. A sym with several venues takes the newest of theirs and, of two at one source_time, the one
/ the plant received last, as the history does.
/ Adds to the history and publishes nothing.
/ @param before the exclusive instant, when the plant's log began
/ @return the number of syms seeded
/ @eg .qpipe.job.posbook.seed_mids[2026.10.10D00:00:00]  ->  0
.qpipe.job.posbook.seed_mids:{[before]
    t:.qetl.job.stream.hdb_tops[before;.qpipe.job.posbook.seed_lookback];
    t:select from t where `own_book=.qf.mkt.price_rule market;
    if[0=count t; :0];
    t:select sym, source_time, mid:(bid+ask)%2 from `source_time`time xasc t;
    seed:select last source_time, last mid by sym from t;
    `.qpipe.job.posbook.mid_history set .qetl.enrich.add[.qpipe.job.posbook.mid_history;0!seed];
    .qetl.log.ch.info[`transform;"seeded the mid history from the HDB";(`job`syms`before!(`posbook;count seed;before))];
    count seed}

/ After the replay: seed the mid history from before the plant's log began.
/ The instant is the plant's own roll (the transport's plant_roll), else the
/ start of the current day.
/ @return nothing
/ @eg .qpipe.job.posbook.on_replayed[]
.qpipe.job.posbook.on_replayed:{[]
    b:.qetl.job.stream.rolling.plant_roll[`posbook;.z.p];
    if[null b; b:.qetl.job.stream.rolling.day_start .z.p];
    .qpipe.job.posbook.seed_mids[b];
    }

\d .

.qetl.transform.define[`position;`inputs`output`fn`examples!(
    `book`batch!(.qpipe.job.posbook.position_book;.qpipe.job.posbook.position_trades);
    .qpipe.job.posbook.position;
    .qpipe.job.posbook.mark_positions;
    (
    / From flat: buy 1mm EURUSD at 1.10, marked at 1.104 -> 1e6*0.004 = 4000
    / unrealized. Sell 400k at 1.105 -> 400000*0.005 = 2000 realized, 600k
    / left open at 1.10, marked at 1.104 -> 6e5*0.004 = 2400 unrealized. A USDJPY sell with a null mark_mid
    / is marked at its own price, so nothing unrealized.
    `inputs`expected!(
        `book`batch!(
            .qpipe.job.posbook.position_book;
            ([] time:2026.09.17D10:00:00 2026.09.17D10:00:01 2026.09.17D10:00:02;
                sym:`EURUSD`EURUSD`USDJPY;
                side:1 -1 -1;
                price:1.1 1.105 150;
                size:1e6 4e5 1e6;
                mark_mid:1.104 1.104 0n));
        ([] sym:`EURUSD`EURUSD`USDJPY;
            qty:1e6 6e5 -1e6;
            avg_price:1.1 1.1 150;
            realized_pnl:0 2000 0f;
            mark_price:1.104 1.104 150;
            unrealized_pnl:4000 2400 0f;
            total_pnl:4000 4400 0f));
    / Against an existing book: short 1mm USDJPY at 150, buy 1mm back at
    / 149 -> flat, 1mm*1 = 1,000,000 JPY realized. A flat position's
    / avg_price is 0 by .qf.port.apply_fill's convention, not the closing price.
    `inputs`expected!(
        `book`batch!(
            ([] sym:enlist `USDJPY; qty:enlist -1e6; avg_price:enlist 150f; realized_pnl:enlist 0f);
            ([] time:enlist 2026.09.17D10:00:05; sym:enlist `USDJPY; side:enlist 1; price:enlist 149f; size:enlist 1e6; mark_mid:enlist 148.5));
        ([] sym:enlist `USDJPY; qty:enlist 0f; avg_price:enlist 0f; realized_pnl:enlist 1e6; mark_price:enlist 148.5; unrealized_pnl:enlist 0f; total_pnl:enlist 1e6))
    ))];

/ replay 1b: the book is this process's memory, so a restart used to start it
/ flat and publish every later position from zero. Replaying the day's
/ executions and market_data rebuilds it; publish is muted while it does, so the
/ positions already published are not published twice.
/ The book carries across days (#943, #963): the shell publishes it onto
/ position_open at end of day and, on replay, sets it from that snapshot and
/ re-applies whatever was logged ahead of it - fills included, in order.
/ Only executions change the book (inputs): market_data marks the fills but is
/ neither recorded for the snapshot nor read by a catch-up of missed days (#3153).
.qetl.job.stream.define[`posbook;`procname`subscribe_to`outputs`on_batch`start_with_all`replay`on_replayed`carry`memory`note`state!(
    `posbook1;
    `executions`market_data;
    `position`position_open;
    .qpipe.job.posbook.on_batch;
    1b;
    1b;
    .qpipe.job.posbook.on_replayed;
    `state`table`inputs`seen!(`book;`position_open;enlist `executions;`applied);
    1;
    "reads the normalizers' outputs - executions and market_data, not trades and quote - so one book carries FX and crypto and a new market is a mapping, not a job";
    `book`applied`mid_history`crypto_tob)];
