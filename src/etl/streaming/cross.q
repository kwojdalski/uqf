/ cross.q - the whole of the cross-rate reprice job (.qpipe.job.cross).
/ .
/ Subscribes to `fx_orderbook`, keeps the newest quote of each sym, and after
/ every batch reprices three synthetic cross pairs through USD, keeping the
/ result as private process state. It publishes nothing: the crosses are there to be queried on the
/ process itself.
/ .
/ WHAT IS IN THIS FILE: the input's schema, the repricing transform with its
/ examples, the batch handler, the job's state, and the declaration the
/ runner reads. Every step, in the order it runs.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.
/ .
/ Nothing here grows without bound (#3341): a cross chain prices each leg from
/ its newest quote only (#3263), so no history of fx_orderbook is kept - only
/ `latest`, one row per sym - and `crosses` holds its newest max_crosses rows.

\d .

/ ------------------------------------------------------------- THE SHAPES

/ The synthetic pairs this job reprices - deliberately none of the directly
/ quoted pairs, so every one has to chain through USD. .qf.mkt.cross_book_at
/ prices a quoted pair as a single leg, so a pair in .qf.demo.pairs would just
/ echo its own quote. EURJPY is quoted directly (to close the triangle
/ cross_arbitrage.q checks) and is therefore not here (#1366). The except keeps
/ the set clear of .qf.demo.pairs if that list grows; .qf.demo is a plain module
/ loaded before the streaming declarations, not a peer job (#731).
.qpipe.job.cross.cross_pairs:(`GBPJPY`EURGBP`AUDJPY) except .qf.demo.pairs

/ The fx_orderbook table as the plant delivers it - what this process receives
/ via its subscription, and exactly what the transform reads. Read from the
/ plant, not written out: a hand copy here was refused by the transform's own
/ input check the moment the plant table gained a column, which under TorQ's
/ error trap meant a healthy-looking cross1 publishing nothing (#817).
.qpipe.job.cross.fx_orderbook_in:.qetl.plant.shape `fx_orderbook

/ This job's output: one row per (pair, reprice).
.qpipe.job.cross.cross_quotes:([] time:`timestamp$(); sym:`symbol$(); bid:`float$(); ask:`float$(); mid:`float$())

/ ---------------------------------------------------------- THE TRANSFORM

/ Reprice every cross pair from the quote mirror, as of one instant.
/ .
/ as_of is an ARGUMENT. This job used to call .z.p inside the computation,
/ twice per pair - once for the as-of quote lookup and once for the stamp -
/ so one reprice could price pairs at different instants and no two runs over
/ the same quotes agreed. The caller now reads the clock once.
/ .
/ A pair that cannot be priced - no chain of quoted legs yet, or a leg with
/ no quote before as_of, or legs too thin to fill size_unit on either side - is
/ left out, as it always was; a side they cannot fill is null, and so the mid; any other error the
/ pricer throws is raised, never read as an unpriced pair (#3153). The batch handler
/ logs which pairs are missing; the reason is not carried out, because a
/ transform has no log to write it to.
/ @param quotes the quote mirror, as this job keeps it
/ @param as_of price every pair from quotes at or before this instant
/ @return one row per pair that could be priced, in cross_pairs order
.qpipe.job.cross.reprice_crosses:{[quotes;as_of]
    if[0=count quotes; :.qpipe.job.cross.cross_quotes];
    / Each leg is priced from the one latest quote at or before as_of, so the book
    / the chain reads is the last row per sym: found without sorting the whole
    / mirror, which only grows (#3102 item 30). That row is the last in mirror
    / order only while the mirror's time never steps back; a mirror that does
    / (a late row) takes the full sort, as it always did.
    t:quotes`time;
    q:$[all (1_t)>=-1_t;
        `sym`time xasc 0!select last time, last bid_prices, last bid_sizes, last ask_prices, last ask_sizes by sym from quotes where time<=as_of;
        `sym`time xasc select time, sym, bid_prices, bid_sizes, ask_prices, ask_sizes from quotes where time<=as_of];
    / a leg quoted longer ago than max_age is not the market now: its cross is left unpriced, not priced from a stale leg
    q:select from q where time>=as_of-.qpipe.job.cross.max_age;
    if[0=count q; :.qpipe.job.cross.cross_quotes];
    rows:{[q;as_of;pair]
        / only a pair that cannot be priced yet is left out; any other error is a defect,
        / raised for on_batch to count and log rather than read as an unpriced pair (#3153)
        r:.[.qf.mkt.cross_book_at;(q;pair;as_of;enlist .qf.demo.size_unit;`bid`ask`mid);
            {[e] $[(e like "cross_book_at: no chain of available pairs*") or e like "leg_book_as_of: no quote for *"; (); 'e]}];
        if[0=count r; :.qpipe.job.cross.cross_quotes];
        / a side the legs cannot fill at size_unit is no size_unit price: null, and so the mid; neither filled, the pair is unpriced
        b:$[first r`bid_fully_filled; first r`bid; 0n];
        a:$[first r`ask_fully_filled; first r`ask; 0n];
        $[null[b] and null a; .qpipe.job.cross.cross_quotes;
            ([] time:enlist as_of; sym:enlist pair; bid:enlist b; ask:enlist a; mid:enlist $[null[b] or null a; 0n; first r`mid])]
      }[q;as_of] each .qpipe.job.cross.cross_pairs;
    raze rows}

/ --------------------------------------------------------------- THE JOB

/ Where rows go. This job publishes nothing, so nothing wires this - it
/ stays a stub, and a future edit that starts publishing without declaring
/ it gets an error naming the job rather than silent rows.
.qpipe.job.cross.publish:.qetl.job.stream.unwired `cross;

/ How old a leg's quote may be, as of the reprice, and still price a cross: the library's reference age, as posbook and last_value take it.
.qpipe.job.cross.max_age:.qf.mkt.reference_max_age

/ The newest quote of each sym, in fx_orderbook's shape: what a reprice reads (#3263). The
/ reprice prices each leg from its latest quote, so the full mirror of fx_orderbook this job
/ used to keep - read by nothing once the reprice stopped reading it - is gone (#3341).
.qpipe.job.cross.latest:.qpipe.job.cross.fx_orderbook_in;

/ Take rows into the newest quote of each sym. Of two quotes of a sym, the later `time` is
/ kept, whichever arrived last.
/ @param x fx_orderbook rows, carrying `time`
/ @return nothing
/ @eg .qpipe.job.cross.take 0#.qpipe.job.cross.fx_orderbook_in
.qpipe.job.cross.take:{[x]
    both:`time xasc .qpipe.job.cross.latest,(cols .qpipe.job.cross.fx_orderbook_in)#x;
    `.qpipe.job.cross.latest set select from both where i=(last;i) fby sym;
    }

/ The repriced crosses, appended to on every batch and trimmed to the newest max_crosses rows.
.qpipe.job.cross.crosses:.qpipe.job.cross.cross_quotes;

/ How many repriced crosses the job keeps: up to 3 rows a batch, so the newest few thousand
/ batches. The job has no end of day, so without a cap the table grew for as long as it ran (#3341).
.qpipe.job.cross.max_crosses:10000

/ The pairs the last reprice could not price, so a WARNING is logged when that
/ set changes rather than on every batch.
.qpipe.job.cross.unpriced:`symbol$();

/ Take the batch into the newest quotes, then reprice every cross pair as of one
/ instant read here.
/ .
/ A pair with no price is logged by name, as a WARNING when the set of unpriced
/ pairs changes and at DEBUG on every reprice after that - a pair whose leg is
/ never quoted would otherwise warn on every batch. The reason is not in the
/ line - the transform has no logger - so check that pair's legs are quoted.
/ @param t the table the batch arrived on
/ @param x the rows, as a table, already carrying `time`
/ @return nothing
.qpipe.job.cross.on_batch:{[t;x]
    if[not t=`fx_orderbook; :()];
    .qpipe.job.cross.take x;
    .qpipe.job.cross.reprice[.qpipe.job.cross.now[]];
    }

/ Reprice from the newest quote of each sym as of `now`, append (keeping the newest
/ max_crosses rows), and log any pair that
/ could not be priced. Separate from on_batch, and taking the instant as an
/ argument, so a test can drive it without a clock.
/ @param now the instant to price as of
/ @return the rows appended
.qpipe.job.cross.reprice:{[now]
    if[0=count .qpipe.job.cross.latest; :.qpipe.job.cross.cross_quotes];
    out:.qetl.transform.apply_as_of[`cross_quotes;enlist[`fx_orderbook]!enlist .qpipe.job.cross.latest;now];
    missing:.qpipe.job.cross.cross_pairs except out`sym;
    if[count missing;
        $[missing~.qpipe.job.cross.unpriced; .qetl.log.ch.dbg; .qetl.log.ch.warn][
            `transform;"pairs could not be priced";`job`pairs!(`cross;missing)]];
    if[count back:.qpipe.job.cross.unpriced except missing;
        .qetl.log.ch.info[`transform;"pairs priced again";`job`pairs!(`cross;back)]];
    .qpipe.job.cross.unpriced:missing;
    if[count out;
        `.qpipe.job.cross.crosses insert out;
        if[.qpipe.job.cross.max_crosses<count .qpipe.job.cross.crosses;
            `.qpipe.job.cross.crosses set neg[.qpipe.job.cross.max_crosses]#.qpipe.job.cross.crosses]];
    out}

/ The clock, as a function so a test can replace it.
/ .
/ .z.p, NOT .proc.cp[]. Both read "now", and only one of them agrees with the
/ data: `.u.upd` stamps every row with the tickerplant's own .z.p, so the
/ times this is compared against are UTC. `.proc.cp[]` is `.z.P` - LOCAL time -
/ whenever TorQ was started with -localtime, which the vendored process.csv
/ does for all 23 of its processes.
/ .
/ The comparison below is therefore off by the machine's UTC offset. It was
/ found live as markout scoring trades an hour before their horizon had
/ elapsed on a UTC+1 machine, and patched then by starting that ONE process
/ with localtime=0 - which fixed the arithmetic and left every other process
/ reading a different clock, including this one.
/ .
/ Reading .z.p here is what superbook.q and cross_arbitrage.q already do, and
/ it holds whatever flag the process was started with.
.qpipe.job.cross.now:{[] .z.p}

\d .

.qetl.transform.define[`cross_quotes;`inputs`output`fn`examples`as_of!(
    enlist[`fx_orderbook]!enlist .qpipe.job.cross.fx_orderbook_in;
    .qpipe.job.cross.cross_quotes;
    .qpipe.job.cross.reprice_crosses;
    / GBPUSD and USDJPY are quoted, so only GBPJPY can be built:
    / bid 1.30*150 = 195, ask 1.3002*150.02 = 195.056004, mid their average.
    / The GBPUSD quote AFTER as_of must not move the price - that is the
    / whole reason as_of is an argument.
    enlist `inputs`expected`as_of!(
        enlist[`fx_orderbook]!enlist ([] time:2026.09.17D10:00:00 2026.09.17D10:00:00 2026.09.17D10:00:05;
            sym:`GBPUSD`USDJPY`GBPUSD;
            bid_prices:(enlist 1.3;enlist 150f;enlist 1.4);
            bid_sizes:(enlist 5e6;enlist 5e6;enlist 5e6);
            ask_prices:(enlist 1.3002;enlist 150.02;enlist 1.4002);
            ask_sizes:(enlist 5e6;enlist 5e6;enlist 5e6));
        ([] time:enlist 2026.09.17D10:00:01; sym:enlist `GBPJPY; bid:enlist 195f; ask:enlist 195.056004; mid:enlist 195.028002);
        2026.09.17D10:00:01);
    1b)];

.qetl.job.stream.define[`cross;`procname`subscribe_to`outputs`on_batch`note`state`ephemeral!(
    `cross1;
    enlist `fx_orderbook;
    `symbol$();
    .qpipe.job.cross.on_batch;
    "keeps cross_quotes as private process state, publishes no table - so it is a leaf, and nothing downstream stalls while it is stopped. startwithall:0 to stay inside LICENCE_CONNECTION_LIMIT (#285); fxorderbookfeed1 runs by default, so `uqs start cross1` is enough";
    `latest`crosses`unpriced;
    "the newest fx_orderbook quote of each sym and the crosses priced from them: the next fx_orderbook snapshot rebuilds both, and it publishes nothing downstream to fall behind")];
