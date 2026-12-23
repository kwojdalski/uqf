/ last_value.q - the current price of every sym, in one place (.qpipe.job.last_value).
/ .
/ Reads `market_data`; publishes `last_value`: one row for every change to a
/ sym's latest top of book. "The current price of EURUSD" is the last row per
/ sym - `select by sym from last_value` - from the RDB or through the
/ gateway, so a consumer and the browser read the same answer instead of
/ each keeping its own cache (posbook's last_mid is one such).
/ .
/ WHY A PUBLISHED TABLE, NOT A TABLE HELD IN THIS PROCESS. The gateway
/ serves the RDB, and the RDB serves what the plant publishes; a keyed table
/ inside this process would be reachable by nobody but a direct connection to
/ it. The latest-row-per-sym is therefore a query, the same one
/ docs/services/superbook.md gives for `arbitrage`, over a table that only
/ grows by an actual change. The job keeps the keyed state it needs to know
/ what changed, and rebuilds it by replay (a restart does not start it
/ empty), which the published table cannot do for it.
/ .
/ WHICH ROW WINS. For an FX sym, the newest source_time per sym, whatever
/ the source: the row says which `source` it was.
/ .
/ A CRYPTO SYM IS PRICED ACROSS VENUES (#990). Its row is the shared
/ reference .qf.mkt.best_across_venues gives - the best bid and best ask over
/ every venue quoting within .qpipe.job.last_value.reference_max_age, and their mid - with
/ `source` `venues. That is the price crypto_markout and posbook already use
/ (#886); the last venue's own book would be a third answer to "the current
/ price", and this table exists to be the one. So the job also holds the
/ newest top per (sym; venue), each venue's own book never rewound. A sym
/ with no live venue left has no row published for it. A row OLDER than the sym's current one is
/ dropped, so a delayed or replayed book cannot rewind the price; an equal
/ source_time follows arrival order, as superbook's does. Prices are level 0
/ of the book, and a book with an empty or non-positive side is dropped, not
/ marked at null: an empty ladder is that source withdrawing, and the last
/ price is the better answer than none (posbook's rule too). A CROSSED price -
/ a best bid above the best ask, as two venues each sane on its own give when
/ one's bid is over the other's ask - is dropped and logged the same way
/ (#3199): it is no one price a consumer can read as the current one.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.
/ `time` is not published - .u.upd stamps its own (invariant 1).

\d .

/ Where rows go. A stub until .qetl.job.stream.wire points it at the tickerplant
/ (the runner) or at a recorder (a test). Never call .u.upd from here.
.qpipe.job.last_value.publish:.qetl.job.stream.unwired `last_value;

.qpipe.job.last_value.last_value:.qetl.plant.published `last_value
.qpipe.job.last_value.market_data:.qetl.plant.shape `market_data
/ The oldest a venue's top may be and still count towards a crypto sym's
/ reference: last_value's OWN setting, taken once from the library's
/ cross-venue default (#2656), not the library constant itself - posbook has
/ its own, so tuning one no longer moves the other. Read where it is used. Not
/ audited: last_value has no config_change output, which test_config_audit.q
/ requires of an audited job.
.qpipe.job.last_value.reference_max_age:.qf.mkt.reference_max_age

/ The latest row per sym: what the job compares an arriving book with.
/ Rebuilt by replay after a restart.
.qpipe.job.last_value.state:1!.qpipe.job.last_value.last_value

/ Apply a batch of books to the latest rows.
/ .
/ Within the batch the newest source_time per sym wins (the last arrival on a
/ tie); against the state, a row older than the held one is dropped. A crypto
/ sym's books are applied one at a time in arrival order when they are out of source-time order or tied (strictly
/ increasing ones are the same whole), as a plant that cut the batch at every row would deliver them: the price held then does not depend on where the batches were cut, which no consolidation of the
/ whole batch gives once venues' books arrive out of source-time order. Its published row is the last change.
/ @param state the latest row per sym, keyed by sym
/ @param tob each crypto venue's newest top, keyed by sym and venue
/ @param batch market_data rows
/ @return a dict: `state the new keyed state, `tob the new venue tops, `changed the rows that replaced
/   or added a sym's latest, as published
/ @eg .qpipe.job.last_value.apply[.qpipe.job.last_value.state;.qpipe.job.last_value.tob;0#.qpipe.job.last_value.market_data]`changed  ->  0#.qpipe.job.last_value.last_value
.qpipe.job.last_value.apply:{[state;tob;batch]
    cs:distinct (.qf.mkt.venue_tops batch)`sym;
    / a sym whose books arrive in strictly increasing source_time is the same applied whole as one at a time; only one with
    / an out-of-order or tied source_time is walked row by row (the walk is interpreted, per row)
    g:group batch`sym;
    walk:$[count cs; cs where not {[st] all 0<1_deltas st} each (batch`source_time) g cs; cs];
    r:.qpipe.job.last_value.apply_cut[state;tob;batch where not batch[`sym] in walk];
    ch:r`changed;
    cr:r`crossed;
    one:{[r;row] n:.qpipe.job.last_value.apply_cut[r`state;r`tob;enlist row];
        `state`tob`changed`crossed!(n`state;n`tob;r[`changed],n`changed;r[`crossed],n`crossed)};
    r:one/[`state`tob`changed`crossed!(r`state;r`tob;0#ch;cr);batch where batch[`sym] in walk];
    c:r`changed;
    if[count r`crossed;
        .qetl.log.ch.warn[`transform;"crossed prices dropped - a best bid above the best ask is not a current price";(enlist[`job]!enlist `last_value),`syms`rows!(distinct r`crossed;count r`crossed)]];
    `state`tob`changed!(r`state;r`tob;ch,c asc last each value group c`sym)}

/ Private: apply for one cut of the books: the whole of a batch at once. `crossed holds the sym of each crossed price dropped.
/ @private
.qpipe.job.last_value.apply_cut:{[state;tob;batch]
    / each market by its rule (.qf.mkt.price_rules, #998), as posbook marks:
    / a book's own mid, or each venue's newest top - a withdrawn side
    / included, so it stops counting - then the best across live venues
    t:.qf.mkt.own_book_mids batch;
    / a crossed consolidation at the batch's last instant drops only itself: the newest valid one before it stands, as it
    / would had the plant cut the batch there, so the price held does not depend on the batch cuts. Only a sym whose
    / newest consolidation is crossed, or none (every side withdrawn), is stepped back, an instant at a time, through its own updates
    vt:.qf.mkt.venue_tops batch;
    mk:exec last market by sym from batch;
    r:.qpipe.job.last_value.consolidated[mk;tob;vt];
    tob:r 0;
    v:r 1;
    back:{[mk;tob0;vt;s]
        rs:select from vt where sym=s;
        / no bid, or no ask, anywhere in the sym's books and held tops: no instant can have a price, so the walk (a consolidation per
        / instant, over a growing prefix) is skipped - a sym whose every book is withdrawn would otherwise cost the square of them
        if[not all {[x] any not null x} each ((rs`bid),(0!tob0)[where s=(0!tob0)`sym]`bid; (rs`ask),(0!tob0)[where s=(0!tob0)`sym]`ask); :()];
        ts:desc distinct rs`time;
        k:1;
        while[k<count ts;
            / k, not i: inside a select, i is the row index
            at:ts k;
            c:(.qpipe.job.last_value.consolidated[mk;tob0;select from rs where time<=at]) 1;
            c:c where c[`bid]<=c`ask;
            if[count c; :c];
            k+:1];
        ()}[mk;r 2;vt] each (exec sym from v where bid>ask),(distinct vt`sym) except v`sym;
    t:t,v,raze back where 0<count each back;
    crossed:t[`bid]>t`ask;
    dropped:t[`sym] where crossed;
    t:t where not crossed;
    t:.qf.mkt.newer_by_sym[exec sym!source_time from 0!state;t];
    `state`tob`changed`crossed!(state upsert t;tob;cols[.qpipe.job.last_value.last_value]#t;dropped)}

/ Private: the venue tops applied to the held ones, and each touched sym's consolidated top as of its newest venue time.
/ @param mk sym -> market
/ @param tob each venue's newest top, keyed by sym and venue
/ @param vt venue tops, as .qf.mkt.venue_tops gives them
/ @return (the new tob; the consolidated rows, last_value's columns less time; the tob given)
/ @private
.qpipe.job.last_value.consolidated:{[mk;tob;vt]
    c:.qf.mkt.newer_venue_tops[tob;vt];
    n:tob upsert c;
    at:0!select time:max time by sym from n where sym in distinct c`sym;
    best:.qf.mkt.best_across_venues[0!n;at;.qpipe.job.last_value.reference_max_age];
    (n;select from ([] sym:at`sym; market:mk at`sym; venue:`venues; source_time:at`time; bid:best`bid; ask:best`ask; mid:best`mid) where not null mid;tob)}

/ Each crypto venue's newest top of book: what a crypto sym's reference is
/ priced from. Rebuilt by replay after a restart.
.qpipe.job.last_value.tob:2!([] sym:`symbol$(); venue:`symbol$(); time:`timestamp$(); bid:`float$(); ask:`float$())

/ Market data: hold the newest top of book per sym and publish what changed.
/ The state is advanced BEFORE publishing, as posbook's book is: the books
/ will not be redelivered, so a failed publish must not also lose them.
/ @param t the table the batch arrived on
/ @param x the rows, as a table
/ @return nothing
.qpipe.job.last_value.on_batch:{[t;x]
    if[not t=`market_data; :()];
    r:.qpipe.job.last_value.apply[.qpipe.job.last_value.state;.qpipe.job.last_value.tob;x];
    `.qpipe.job.last_value.state set r`state;
    `.qpipe.job.last_value.tob set r`tob;
    if[count r`changed; .qpipe.job.last_value.publish[`last_value;r`changed]];
    }

\d .

/ The state is this process's memory, so a restart used to start it empty
/ until every sym ticked again. Replaying the day's market_data rebuilds it;
/ publish is muted while it does, so rows already published are not repeated.
.qetl.job.stream.define[`last_value;`procname`subscribe_to`outputs`on_batch`replay`note`state!(
    `last_value1;
    enlist `market_data;
    enlist `last_value;
    .qpipe.job.last_value.on_batch;
    1b;
    "the newest top of book per sym, FX and crypto, as a published table: read the last row per sym (select by sym) for one shared answer to the current price instead of each consumer's own cache; on demand, in the fx profile";
    `state`tob)];
