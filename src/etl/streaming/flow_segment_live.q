/ flow_segment_live.q - assign each public trade a flow segment as its markouts arrive (.qpipe.job.flow_segment_live, #3045).
/ .
/ Reads `crypto_trade_markout` (the markouts of public trades, #3013), publishes `flow_segment_live`: the live half of flow segmentation
/ (#3014). The batch job fits a model on the week before a day and assigns the day once it is over; this one assigns a trade as soon as
/ it has a priced horizon, with the newest model the batch job (or anything else that fits one) has STORED, and again when what arrives
/ later changes its segment.
/ .
/ THE KIND. Not a horizon job: that kind waits for a horizon to pass and scores an event against a reference, and every markout this job
/ reads is already scored - it has no reference and nothing to wait for. Not rolling or bars: nothing here is a statistic over a window of
/ trades or a bar. What it keeps is the other thing the framework has no kind for, a small table of things in flight that each batch
/ updates and eviction empties, so it is a custom handler. The horizon job's own pattern is borrowed where it applies: a trade is
/ identified by the md5 of (venue; sym; fill_id); completed trades are remembered for a while so a redelivery is not assigned
/ twice; and a trade that never completes expires.
/ .
/ WHAT A TRADE HOLDS is the horizons that have come in and their markouts in bps: a prefix of its curve, in the order the horizons elapse.
/ Each time a batch touches a trade it is assigned again on those, by the nearest centroid over the coordinates it HAS
/ (src/etl/core/segment_live.q says how, and why a missing coordinate is left out, not filled). A trade with no priced horizon is not
/ assigned: nothing is published before the first horizon.
/ .
/ WHEN A ROW IS PUBLISHED, once per change and not once per batch:
/   first         the trade's segment is known (its first priced horizon is in)
/   changed       a later horizon, or a newer model, gives it another segment (a newer model alone, with the same segment, publishes nothing)
/   complete      every horizon of the model is in: one last row with the whole curve's distance, margin and confidence, which for a
/                 trade whose rows arrive together is the same row as its first
/ A batch that adds a horizon without changing the segment publishes nothing. The latest row per (venue; sym; fill_id) is the trade's segment now,
/ and once it is complete it is the row flow_segment holds for the same trade, model and configuration.
/ .
/ THE MODEL. The newest `flow_model` snapshot of the segmentation's configuration (.qetl.segment.latest_model), looked for again every
/ `refresh_every` and on the timer, so a model stored while the job runs is picked up with no restart. The newest is the one fitted on the latest window (the greatest
/ fit_to), not the one stored last: a backfill of a past window stores a model while the job runs, and must not swap it for an older fit. A newer model
/ reassesses every trade in flight, and a trade whose segment under it differs is published again, naming the new model; one whose segment is the same is not (the
/ latest row of a trade names the model that last CHANGED it, and a later complete row, the one that finished it). Until a model exists nothing is
/ assigned and the markouts wait, held to the same bound as any other. Every row names its model_id and config_id.
/ .
/ BOUNDED. A trade is evicted when its last horizon is in (the row naming it published first), when nothing has arrived for it in
/ `expire_after`, and the oldest go when more than `max_open` are in flight. The volatility sample is `vol_keep` first-horizon markouts,
/ the identities remembered are those of `remember`, and a model's grid that changes the first horizon starts the sample again. Nothing
/ the job holds grows with the number of trades it has seen.
/ .
/ THE VOLATILITY the curve is divided by is estimated from the first-horizon markouts of the trades being assigned and of the sample
/ kept from before (src/etl/core/segment_live.q). For the batch job it is the window's. Where the live sample is the batch's trades, the
/ rows are the batch's exactly; where it is a trailing sample, they are the batch's up to the difference between the two estimates.
/ .
/ NOT CARRIED OVER A RESTART (`ephemeral`): the trades in flight are lost, so one whose horizons straddle a restart is assigned from the
/ ones that arrive after it. Its earlier rows stay published, and a trade whose markouts arrive together - as crypto_trade_markout's do -
/ is not touched by it.
/ .
/ THE MARKET (#3051). A segmentation whose features read the market's state (public_trade_market_state; src/etl/core/segment_market.q) also needs
/ the books each trade was made into, so a job that takes one subscribes to `market_data` as well: its `subscribe_to` below is changed with its `segmentation`
/ (require_books refuses the one without the other). The default, public_trade_curve, reads none, and the subscription, and so the job graph, are as they were. The books are kept per (sym; venue) in a bounded buffer: the last `book_keep` of each run and the book in
/ force before them, never more than `book_cap` a run, and the same functions that attach them to a batch's trades attach them here, so a coordinate is
/ the batch's on the same books. A trade whose market-state coordinate is NULL is not assigned (segment_live.q says why), and waits for books until it
/ expires: the timer and each market_data batch assess the trades still unpublished (the batch, those of the runs it touches). A trade whose window starts before
/ the books the buffer still holds, after it dropped some of that run (`lost`), is such a trade too: its feature would be over a shorter window than the batch's
/ (.qetl.segment.market.whole). The buffer must outlast the markouts' furthest horizon and the features' reach, or those trades are not assigned.
/ .
/ DRIFT (#3056). The model is refitted daily (hdb_flow_segment_backfill, on a schedule: docs/guides/flow-segmentation.md) and frozen between. Every complete row
/ this job publishes is also counted, by the interval of the plant's clock it was published in (`drift_every`); when an interval has closed, one row per
/ model in it is published to `flow_segment_drift`: the segments' shares of the notional against the model's fit-time shares (total variation distance), the
/ distance's median and 90th percentile and the mean confidence against the fit's, and `drifted` when one passes its declared threshold (`drift_thresholds`)
/ - a signal to refit early, never an action. An interval once published is never opened again: a clock stepped back counts into the first interval still open. An interval with fewer than `min_trades` complete rows is not judged: it is logged and publishes nothing.
/ The arithmetic is src/etl/core/segment_drift.q; what is counted is bounded by `drift_cap`, and is lost at a restart with the rest of the state.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.
/ `time` is not published - .u.upd stamps its own (invariant 1).

\d .

/ Where rows go. A stub until .qetl.job.stream.wire points it at the tickerplant
/ (the runner) or at a recorder (a test). Never call .u.upd from here.
.qpipe.job.flow_segment_live.publish:.qetl.job.stream.unwired `flow_segment_live;

/ The segmentation whose stored model assigns: the one the batch job runs.
.qpipe.job.flow_segment_live.segmentation:`public_trade_curve

/ How long a trade waits for the rest of its curve before it is given up on (the plant's clock).
.qpipe.job.flow_segment_live.expire_after:0D00:30

/ How long a finished or given-up trade is remembered, so a redelivery of its markouts is not assigned as a new trade.
.qpipe.job.flow_segment_live.remember:0D01

/ The most trades held in flight, and the most identities remembered: past them the oldest go.
.qpipe.job.flow_segment_live.max_open:50000
.qpipe.job.flow_segment_live.max_done:500000

/ How many first-horizon markouts the volatility is estimated from besides those of the trades being assigned.
.qpipe.job.flow_segment_live.vol_keep:5000

/ The books a segmentation of the market's state keeps: how long, and the most of one (sym; venue). The buffer must outlast the markouts' furthest horizon
/ (ten seconds) and the features' reach (five), so a trade still in flight has its window.
.qpipe.job.flow_segment_live.book_keep:0D00:15
.qpipe.job.flow_segment_live.book_cap:20000

/ The interval of the plant's clock a drift row summarises, and the most complete rows held for the intervals not yet closed (past it the oldest go).
.qpipe.job.flow_segment_live.drift_every:0D00:05
.qpipe.job.flow_segment_live.drift_cap:200000

/ When an interval is flagged: share_tv (total variation distance of the live shares from the fit's), distance_ratio (the live 90th percentile of the distance over the
/ fit's), confidence_drop (fit mean confidence less live mean), and min_trades, the complete rows an interval needs to be judged.
.qpipe.job.flow_segment_live.drift_thresholds:`share_tv`distance_ratio`confidence_drop`min_trades!0.2 1.5 0.1 30f

/ How often the stored models are looked at again.
.qpipe.job.flow_segment_live.refresh_every:0D00:01

/ The plant's clock: a seam, so a test sets the time.
/ @return the time now
/ @eg .qpipe.job.flow_segment_live.now[] > 2020.01.01D00:00:00  ->  1b
.qpipe.job.flow_segment_live.now:{[] .z.p}

/ The model that assigns: model_id and model, or () before one is stored.
.qpipe.job.flow_segment_live.model:()

/ When the models were last looked at.
.qpipe.job.flow_segment_live.checked:0Np

/ The first horizon of the model's grid, which the volatility sample is of.
.qpipe.job.flow_segment_live.vol_horizon:0Nn

/ The trades in flight, by id: what has arrived of each, what was last published for it (segment, model, horizons), and whether what has arrived since
/ is still to be assessed and published (pend: set when markouts arrive, cleared when an assessment has run to the end - a publish that throws leaves it set).
.qpipe.job.flow_segment_live.open:1!([] id:`guid$(); venue:`symbol$(); fill_id:(); sym:`symbol$(); source_time:`timestamp$(); side:`long$(); size:`float$(); price:`float$();
    hz:(); bps:(); seen:`timestamp$(); seg:`long$(); seg_model:`symbol$(); seg_horizons:`long$(); pend:`boolean$())

/ The trades finished or given up on, by id, and when.
.qpipe.job.flow_segment_live.done:(`guid$())!`timestamp$()

/ The volatility sample: the first-horizon markout of recent trades, by sym.
.qpipe.job.flow_segment_live.vol:([] id:`guid$(); sym:`symbol$(); first_bps:`float$())

/ The complete rows of the intervals not yet closed, for the drift: when the interval started, the model, and each row's segment, notional, distance and confidence.
.qpipe.job.flow_segment_live.drift_rows:([] interval_start:`timestamp$(); model_id:`symbol$(); config_id:`symbol$(); segment:`long$(); notional:`float$(); distance:`float$(); confidence:`float$())

/ The books of the market, as a tape: empty unless the segmentation reads the market's state.
/ (Built from the mapped reads' own helpers, not .qetl.segment: this file may name flow segmentation only inside its functions, so the tree loads without it.)
.qpipe.job.flow_segment_live.books:.qetl.mapped.arrange[.qetl.mapped.market_order[];.qetl.mapped.window_empty .qetl.mapped.market_order[]]

/ The runs the buffer of books has dropped books of, and the newest dropped of each: what tells a window short of books from one the market never had.
.qpipe.job.flow_segment_live.lost:update lost:`timestamp$() from 0#(-1_.qetl.mapped.market_order[])#.qetl.mapped.window_empty .qetl.mapped.market_order[]

/ The end of the latest drift interval published: the clock stepping back never opens an interval before it again.
.qpipe.job.flow_segment_live.closed_end:0Np

/ The variables above that a restart does not keep (the job's declared state, ephemeral).
.qpipe.job.flow_segment_live.kept:`model`checked`vol_horizon`open`done`vol`books`lost`drift_rows`closed_end

/ Refuse a segmentation that reads the market's state when the job is not declared to receive it.
/ .
/ The subscription is a declaration (the process registry and the job graph are read from the text below), so it cannot follow the segmentation at run time:
/ taking public_trade_market_state is a change of `segmentation` above AND of `subscribe_to` below to `crypto_trade_markout`market_data, made together, and this
/ is what stops one made without the other - before the job assigns a single trade with no books.
/ @return null
/ @throws error naming the segmentation and the subscription it needs
/ @eg .qpipe.job.flow_segment_live.require_books[]
.qpipe.job.flow_segment_live.require_books:{[]
    if[.qpipe.job.flow_segment_live.reads_market[];
        if[not `market_data in (.qetl.job.stream.def `flow_segment_live)`subscribe_to;
            '"flow_segment_live: ",string[.qpipe.job.flow_segment_live.segmentation]," reads the market's state, so the job must subscribe to market_data: declare its subscribe_to as `crypto_trade_markout`market_data"]];
    }

/ Does the job's segmentation read the market's state?
/ @return 1b when its features need the books
/ @eg .qpipe.job.flow_segment_live.reads_market[]  ->  0b
.qpipe.job.flow_segment_live.reads_market:{[] .qetl.segment.market.needed .qpipe.job.flow_segment_live.segmentation}

/ Take a batch of market_data rows into the buffer of books, and keep it bounded.
/ @param x market_data rows
/ @param now the plant's time
/ @return nothing
/ @eg .qpipe.job.flow_segment_live.take_books[0#.qetl.plant.shape `market_data;2026.09.17D10:00:00]
.qpipe.job.flow_segment_live.take_books:{[x;now]
    if[0=count x; :()];
    all_:.qpipe.job.flow_segment_live.books,.qetl.segment.market.rows_of x;
    r:.qetl.segment.market.trim[all_;now;.qpipe.job.flow_segment_live.book_keep;.qpipe.job.flow_segment_live.book_cap];
    `.qpipe.job.flow_segment_live.books set r`kept;
    `.qpipe.job.flow_segment_live.lost set .qetl.segment.market.merge_lost[.qpipe.job.flow_segment_live.lost;r`lost];
    }

/ A trade's horizons and markouts so far joined with those that have arrived: later ones replace the same horizon, and the horizons stay in order.
/ @param ho the horizons held
/ @param bo their markouts
/ @param hn the horizons that arrived
/ @param bn their markouts
/ @return the pair of horizons and markouts, ascending in horizon
/ @eg .qpipe.job.flow_segment_live.merge[enlist 0D00:00:05;enlist 2f;0D00:00:01 0D00:00:05;1 3f]  ->  (0D00:00:01 0D00:00:05;1 3f)
.qpipe.job.flow_segment_live.merge:{[ho;bo;hn;bn]
    d:(ho!bo),hn!bn;
    k:asc key d;
    (k;d k)}

/ Take trades out of those in flight.
/ @param ids the trades to drop
/ @return nothing
/ @eg .qpipe.job.flow_segment_live.drop `guid$()
.qpipe.job.flow_segment_live.drop:{[ids]
    o:0!.qpipe.job.flow_segment_live.open;
    `.qpipe.job.flow_segment_live.open set 1!select from o where not id in ids;
    }

/ Look at the stored models, once `refresh_every` has passed, and keep the newest.
/ @param now the plant's time
/ @return 1b when the model changed, else 0b
/ @eg .qpipe.job.flow_segment_live.refresh[2026.09.17D10:00:00]  ->  0b
.qpipe.job.flow_segment_live.refresh:{[now]
    last_look:.qpipe.job.flow_segment_live.checked;
    if[not null last_look; if[now<last_look+.qpipe.job.flow_segment_live.refresh_every; :0b]];
    `.qpipe.job.flow_segment_live.checked set now;
    found:@[.qetl.segment.latest_model;.qpipe.job.flow_segment_live.segmentation;
        {[e] .qetl.log.ch.warn[`transform;"the stored models could not be read - the model in use stands";enlist[`error]!enlist e]; ()}];
    held:.qpipe.job.flow_segment_live.model;
    if[0=count found;
        if[0=count held; .qetl.log.ch.warn[`transform;"no flow model is stored for the segmentation yet - the markouts wait for one";enlist[`config_id]!enlist .qetl.segment.config_id .qpipe.job.flow_segment_live.segmentation]];
        :0b];
    if[count held; if[(held`model_id)~found`model_id; :0b]];
    grid0:first (found`model)`grid;
    if[not grid0~.qpipe.job.flow_segment_live.vol_horizon;
        `.qpipe.job.flow_segment_live.vol set 0#.qpipe.job.flow_segment_live.vol;
        `.qpipe.job.flow_segment_live.vol_horizon set grid0];
    `.qpipe.job.flow_segment_live.model set found;
    .qetl.log.ch.info[`transform;"flow segmentation model in use";(enlist[`model_id]!enlist found`model_id),enlist[`config_id]!enlist (found`model)`config_id];
    1b}

/ Take a batch of markouts into the trades in flight: each trade's horizons so far, joined with what arrived before.
/ @param x crypto_trade_markout rows
/ @param now the plant's time
/ @return the ids of the trades the batch touched
/ @eg count .qpipe.job.flow_segment_live.absorb[.qetl.segment.empty_long[];2026.09.17D10:00:00]  ->  0
.qpipe.job.flow_segment_live.absorb:{[x;now]
    tr:.qetl.segment.live_trades x;
    tr:select from tr where not id in key .qpipe.job.flow_segment_live.done;
    if[0=count tr; :`guid$()];
    held:.qpipe.job.flow_segment_live.open;
    was:(tr`id) in exec id from held;
    / What is held for each arriving trade, by find rather than `lj`: PeachQ before v0.92.20261125 (#3045, #3047) gave `lj` onto ANY
    / guid-keyed table nulls or another trade's row whenever the probe ids were not in the key's own row order, where KDB-X's is right.
    / `?` finds the same row on every q, so it stays. An id not held is past the end, so it reads as the type's null, as the left join gave.
    h:0!held;
    at:(h`id)?tr`id;
    cur:([] id:tr`id; hz:(h`hz) at; bps:(h`bps) at; seg:(h`seg) at; seg_model:(h`seg_model) at; seg_horizons:(h`seg_horizons) at);
    joined:{[was;ho;bo;hn;bn] $[was; .qpipe.job.flow_segment_live.merge[ho;bo;hn;bn]; (hn;bn)]}'[was;cur`hz;cur`bps;tr`hz;tr`bps];
    rows:update hz:first each joined, bps:last each joined, seen:now, seg:cur`seg, seg_model:cur`seg_model, seg_horizons:cur`seg_horizons, pend:1b from tr;
    `.qpipe.job.flow_segment_live.open set held upsert (cols 0!held)#rows;
    tr`id}

/ Attach the market to the trades being assessed and split off those that cannot be assigned yet.
/ .
/ A trade with no market state is not assigned: the batch sets it aside, so assigning it here would assign what the batch never does. Nor is one whose window starts before
/ the books the buffer holds, after it dropped some of that run (.qetl.segment.market.whole): its feature would be over a shorter window than the batch's. The trades with no
/ state still count in the volatility the curve is divided by, as the batch's incomplete trades do: they follow the ones assigned.
/ @param seg the segmentation
/ @param grid the model's horizons
/ @param mine the trades, as held
/ @param tape the books
/ @return a dictionary: mine and t, the trades that can be assigned (as held, and framed), and unready, the framed rest
/ @eg count (.qpipe.job.flow_segment_live.settle[`public_trade_curve;enlist 0D00:00:01;0#0!.qpipe.job.flow_segment_live.open;.qetl.segment.market.empty_tape[]])`mine  ->  0
.qpipe.job.flow_segment_live.settle:{[seg;grid;mine;tape]
    n:count mine;
    t:.qetl.segment.market.frame[seg;.qetl.segment.live_frame[grid;mine];tape];
    ready:(.qetl.segment.market.known[seg;t;tape;n]) and .qetl.segment.market.whole[seg;n#t;tape;.qpipe.job.flow_segment_live.lost];
    `mine`t`unready!(mine where ready;t where ready;t where not ready)}

/ Note what was published for the trades that were news (their segment, the model and how many horizons it was of), and that every trade assessed has been:
/ what arrived of it is published, or was not news.
/ @param mine the trades assessed, as held
/ @param rows the rows assigned, one per trade of mine
/ @param news which of them were published
/ @return nothing
/ @eg .qpipe.job.flow_segment_live.record[0#0!.qpipe.job.flow_segment_live.open;0#.qetl.plant.published `flow_segment_live;`boolean$()]
.qpipe.job.flow_segment_live.record:{[mine;rows;news]
    if[0=count mine; :()];
    upd:update seg:?[news;rows`segment;mine`seg], seg_model:?[news;rows`model_id;mine`seg_model], seg_horizons:?[news;rows`horizons;mine`seg_horizons], pend:0b from mine;
    `.qpipe.job.flow_segment_live.open set .qpipe.job.flow_segment_live.open upsert (cols 0!.qpipe.job.flow_segment_live.open)#upd;
    }

/ Assign trades in flight by the model, and publish the rows that are news: a segment not published yet, a different one, or the
/ complete curve's. Nothing is published for a trade with no priced horizon on the model's grid.
/ @param ids the trades to assign
/ @param now the plant's time
/ @return the rows published
/ @eg count .qpipe.job.flow_segment_live.assess[`guid$();2026.09.17D10:00:00]  ->  0
.qpipe.job.flow_segment_live.assess:{[ids;now]
    found:.qpipe.job.flow_segment_live.model;
    if[(0=count found) or 0=count ids; :0#.qetl.plant.published `flow_segment_live];
    grid:(found`model)`grid;
    mine:0!select from .qpipe.job.flow_segment_live.open where id in ids;
    mine:mine where 0<sum each not null .qetl.segment.on_grid[grid;mine];
    n:count mine;
    if[0=n; :0#.qetl.plant.published `flow_segment_live];
    seg:.qpipe.job.flow_segment_live.segmentation;
    tape:.qpipe.job.flow_segment_live.books;
    r:.qpipe.job.flow_segment_live.settle[seg;grid;mine;tape];
    mine:r`mine;
    n:count mine;
    if[0=n; :0#.qetl.plant.published `flow_segment_live];
    context:.qetl.segment.market.frame_blank[seg;.qpipe.job.flow_segment_live.sample[grid;mine`id]];
    / a complete curve is assigned on a frame of complete curves, the batch's sample (its trades_on keeps no other): a trade still in flight
    / counted in the volatility every complete trade was divided by, and live and batch rows differed (hunt 1220 execbench #5)
    full:(count grid)=sum each not null .qetl.segment.on_grid[grid;mine];
    rest:(r`unready),context;
    done_:.qetl.segment.live_assign_with[seg;found;((r`t) where full),rest;sum full;tape];
    partial:.qetl.segment.live_assign_with[seg;found;((r`t) where not full),((r`t) where full),rest;sum not full;tape];
    rows:(done_,partial) iasc (where full),where not full;
    / a newer model alone is not news: only a segment that differs under it (the header), else a refit would republish every trade in flight
    news:(null mine`seg) or (rows[`segment]<>mine`seg) or rows`complete; / a complete row is always news: it finishes the trade, and a refit on a shorter grid completes one with fewer horizons than its prefix had
    out:`source_time xasc rows where news;
    if[count out; .qpipe.job.flow_segment_live.publish[`flow_segment_live;out]];
    .qpipe.job.flow_segment_live.note_drift[out;now];
    / state moves after the publication: a publish that throws leaves each trade pending, to be assessed again by the timer (a changed or complete row too, not only a first one)
    .qpipe.job.flow_segment_live.record[mine;rows;news];
    / only a complete curve joins the volatility sample, as the batch's trades_on keeps only those (hunt 1220 execbench #5)
    .qpipe.job.flow_segment_live.remember_first[mine where rows`complete;grid;now];
    .qpipe.job.flow_segment_live.finish[(mine`id) where rows`complete;now];
    out}

/ Count the complete rows just published towards the drift of the interval they were published in.
/ @param out the rows published
/ @param now the plant's time
/ @return nothing
/ @eg .qpipe.job.flow_segment_live.note_drift[0#.qetl.plant.published `flow_segment_live;2026.09.17D10:00:00]
.qpipe.job.flow_segment_live.note_drift:{[out;now]
    done_:select from out where complete;
    if[0=count done_; :()];
    every:`long$.qpipe.job.flow_segment_live.drift_every;
    shut:.qpipe.job.flow_segment_live.closed_end;
    start:`timestamp$every xbar `long$now;
    / an interval already published is not opened again by a clock that stepped back: the rows count into the first one still open
    if[not null shut; start|:shut];
    new:update interval_start:(count done_)#start from select model_id, config_id, segment, notional, distance, confidence from done_;
    new:`interval_start xcols new;
    all_:.qpipe.job.flow_segment_live.drift_rows,new;
    `.qpipe.job.flow_segment_live.drift_rows set (0|(count all_)-.qpipe.job.flow_segment_live.drift_cap)_all_;
    }

/ Publish the drift of every interval that has closed, one row per model in it, and forget them.
/ .
/ A model is read from the one in use or, for an interval it was replaced in, from its snapshot: where that cannot be read the interval is said so and left out,
/ not guessed. An interval with fewer complete rows than min_trades is logged and publishes nothing.
/ @param now the plant's time
/ @return the rows published
/ @eg count .qpipe.job.flow_segment_live.flush_drift 2026.09.17D10:00:00  ->  0
.qpipe.job.flow_segment_live.flush_drift:{[now]
    every:.qpipe.job.flow_segment_live.drift_every;
    held:.qpipe.job.flow_segment_live.drift_rows;
    closed:select from held where (interval_start+every)<=now;
    if[0=count closed; :0#.qetl.plant.published `flow_segment_drift];
    `.qpipe.job.flow_segment_live.drift_rows set select from held where (interval_start+every)>now;
    `.qpipe.job.flow_segment_live.closed_end set max (.qpipe.job.flow_segment_live.closed_end;exec max interval_start+every from closed);
    th:.qpipe.job.flow_segment_live.drift_thresholds;
    groups:0!select n:count i by interval_start, model_id, config_id from closed;
    rows:.qpipe.job.flow_segment_live.drift_row[closed;th;now] each groups;
    judged:rows where 0<count each rows;
    out:$[count judged; raze judged; 0#.qetl.plant.published `flow_segment_drift];
    if[count out; .qpipe.job.flow_segment_live.publish[`flow_segment_drift;out]];
    out}

/ The drift row of one (interval; model), or nothing when it is not judged or the model cannot be read.
/ @param closed the closed intervals' complete rows
/ @param th the thresholds
/ @param now the plant's time
/ @param g one (interval_start; model_id; config_id) of them
/ @return a list of the one row, as a table, or an empty list
/ @eg .qpipe.job.flow_segment_live.drift_row[0#.qpipe.job.flow_segment_live.drift_rows;.qpipe.job.flow_segment_live.drift_thresholds;2026.09.17D10:00:00;`interval_start`model_id`config_id`n!(2026.09.17D09:55:00;`m;`c;0)]  ->  ()
.qpipe.job.flow_segment_live.drift_row:{[closed;th;now;g]
    mine:select from closed where interval_start=g`interval_start, model_id=g`model_id, config_id=g`config_id;
    if[(count mine)<th`min_trades;
        .qetl.log.ch.info[`transform;"flow segmentation drift not judged - too few complete rows in the interval";`interval_start`model_id`trades`min_trades!(g`interval_start;g`model_id;count mine;`long$th`min_trades)];
        :()];
    held:.qpipe.job.flow_segment_live.model;
    model:$[(count held) and (held`model_id)~g`model_id; held`model;
        @[{[id] .qetl.segment.load_model id};g`model_id;{[e] ()}]];
    if[0=count model;
        .qetl.log.ch.warn[`transform;"flow segmentation drift not measured - the model of the interval cannot be read";`interval_start`model_id!(g`interval_start;g`model_id)];
        :()];
    m:@[{[a] .qetl.segment.drift.measure[a 0;a 1;a 2]};(model;mine;th);{[e] e}];
    if[10h=type m;
        .qetl.log.ch.warn[`transform;"flow segmentation drift not measured - the model cannot be compared";`interval_start`model_id`error!(g`interval_start;g`model_id;m)];
        :()];
    row:enlist (cols .qetl.plant.published `flow_segment_drift)#`time`interval_start`interval_end`model_id`config_id`trades`share_tv`distance_p50`distance_p90`fit_distance_p50`fit_distance_p90`confidence`fit_confidence`drifted!(
        now;g`interval_start;(g`interval_start)+.qpipe.job.flow_segment_live.drift_every;g`model_id;g`config_id;m`trades;m`share_tv;m`distance_p50;m`distance_p90;m`fit_distance_p50;m`fit_distance_p90;m`confidence;m`fit_confidence;m`drifted);
    if[m`drifted; .qetl.log.ch.warn[`transform;"flow segmentation has drifted from its model - a refit is due";`interval_start`model_id`share_tv!(g`interval_start;g`model_id;m`share_tv)]];
    row}

/ The recent trades the volatility is also estimated from, as rows a feature can read and nothing is assigned for.
/ @param grid the model's horizons
/ @param exclude the ids being assigned, whose own first horizon is already in the rows that are
/ @return a live trade frame of the sample's trades, empty when there are none
/ @eg count .qpipe.job.flow_segment_live.sample[enlist 0D00:00:01;`guid$()]  ->  0
.qpipe.job.flow_segment_live.sample:{[grid;exclude]
    v:select from .qpipe.job.flow_segment_live.vol where not id in exclude;
    n:count v;
    ([] venue:n#`; fill_id:n#enlist ""; sym:v`sym; source_time:n#0Np; side:n#0j; size:n#1f; price:n#1f; notional:n#1f;
        bps:{[g;b] @[(count g)#0n;0;:;b]}[grid] each v`first_bps)}

/ Keep the first-horizon markouts of the trades just assigned, for the volatility, the newest `vol_keep`.
/ @param mine the trades assigned, as they are held
/ @param grid the model's horizons
/ @param now the plant's time
/ @return nothing
/ @eg .qpipe.job.flow_segment_live.remember_first[0#0!.qpipe.job.flow_segment_live.open;enlist 0D00:00:01;2026.09.17D10:00:00]
.qpipe.job.flow_segment_live.remember_first:{[mine;grid;now] / noqa: QF016 the clock is part of the call's shape
    m:update first_bps:first each .qetl.segment.on_grid[grid;mine] from mine;
    new:select id, sym, first_bps from m where not null first_bps, not id in exec id from .qpipe.job.flow_segment_live.vol;
    if[0=count new; :()];
    keep:neg[.qpipe.job.flow_segment_live.vol_keep] sublist .qpipe.job.flow_segment_live.vol,new;
    `.qpipe.job.flow_segment_live.vol set keep;
    }

/ Evict trades whose curve is complete: they leave the table in flight, and their ids are remembered.
/ @param ids the trades to finish
/ @param now the plant's time
/ @return nothing
/ @eg .qpipe.job.flow_segment_live.finish[`guid$();2026.09.17D10:00:00]
.qpipe.job.flow_segment_live.finish:{[ids;now]
    if[0=count ids; :()];
    .qpipe.job.flow_segment_live.drop ids;
    `.qpipe.job.flow_segment_live.done set .qpipe.job.flow_segment_live.done,ids!(count ids)#now;
    }

/ A batch of markouts: take them in, assign the trades they touched, publish what changed.
/ @param t the table the batch arrived on
/ @param x the rows, as a table
/ @return nothing
/ @eg .qpipe.job.flow_segment_live.on_batch[`crypto_trade_markout;.qetl.segment.empty_long[]]
.qpipe.job.flow_segment_live.on_batch:{[t;x]
    if[t=`market_data; :.qpipe.job.flow_segment_live.on_books x];
    if[not t=`crypto_trade_markout; :()];
    now:.qpipe.job.flow_segment_live.now[];
    changed:.qpipe.job.flow_segment_live.refresh now;
    touched:.qpipe.job.flow_segment_live.absorb[x;now];
    / a model that has just changed assigns everything in flight, whether or not this batch touched it
    ids:$[changed; exec id from .qpipe.job.flow_segment_live.open; touched];
    .qpipe.job.flow_segment_live.assess[ids;now];
    .qpipe.job.flow_segment_live.bound now;
    .qpipe.job.flow_segment_live.flush_drift now;
    }

/ A batch of books: take them in, and assess the trades still unpublished that were made on the (sym; venue) runs they touch - the trades that waited for them.
/ @param x market_data rows
/ @return nothing
/ @eg .qpipe.job.flow_segment_live.on_books 0#.qetl.plant.shape `market_data
.qpipe.job.flow_segment_live.on_books:{[x]
    if[not .qpipe.job.flow_segment_live.reads_market[]; :()];
    now:.qpipe.job.flow_segment_live.now[];
    .qpipe.job.flow_segment_live.take_books[x;now];
    if[0=count x; :()];
    ks:-1_.qetl.segment.market.order[];
    waiting:0!select from .qpipe.job.flow_segment_live.open where null seg;
    if[0=count waiting; :()];
    mine:(flip waiting 2#.qetl.segment.market.roles) in flip (distinct ks#x) ks;
    .qpipe.job.flow_segment_live.assess[(waiting`id) where mine;now];
    .qpipe.job.flow_segment_live.flush_drift now;
    }

/ The trades in flight with something still to publish: a segment never published (the trade waited for books or a model), or markouts that arrived and were not
/ assessed to the end - a changed or a complete row whose publish failed, for a trade whose first row had gone out.
/ @return their ids
/ @eg count .qpipe.job.flow_segment_live.unpublished[]  ->  0
.qpipe.job.flow_segment_live.unpublished:{[] exec id from .qpipe.job.flow_segment_live.open where (null seg) or pend}

/ Keep what the job holds bounded: give up on trades with nothing new for `expire_after`, drop the oldest past `max_open`, and forget old identities.
/ @param now the plant's time
/ @return nothing
/ @eg .qpipe.job.flow_segment_live.bound 2026.09.17D10:00:00
.qpipe.job.flow_segment_live.bound:{[now]
    o:.qpipe.job.flow_segment_live.open;
    stale:exec id from o where seen<now-.qpipe.job.flow_segment_live.expire_after;
    spare:(count o)-.qpipe.job.flow_segment_live.max_open;
    excess:$[spare>0; spare sublist exec id from `seen xasc 0!o; `guid$()];
    gone:distinct stale,excess;
    if[count gone;
        .qetl.log.ch.warn[`transform;"flow segmentation gave up on trades whose curve did not complete";`expired`overflow!(count stale;count excess)];
        .qpipe.job.flow_segment_live.finish[gone;now]];
    ks:key .qpipe.job.flow_segment_live.done;
    at:value .qpipe.job.flow_segment_live.done;
    recent:at>=now-.qpipe.job.flow_segment_live.remember;
    ks:ks where recent;
    at:at where recent;
    newest:neg[.qpipe.job.flow_segment_live.max_done]#iasc at;
    ks:$[(count ks)>.qpipe.job.flow_segment_live.max_done; ks newest; ks];
    at:$[(count at)>.qpipe.job.flow_segment_live.max_done; at newest; at];
    `.qpipe.job.flow_segment_live.done set ks!at;
    }

/ The timer: look for a newer model and assign everything in flight under it, assess again the trades never published (for want of books, or a publish that threw), and give up on what has waited too long.
/ @return nothing
/ @eg .qpipe.job.flow_segment_live.on_timer[]
.qpipe.job.flow_segment_live.on_timer:{[]
    now:.qpipe.job.flow_segment_live.now[];
    ids:$[.qpipe.job.flow_segment_live.refresh now; exec id from .qpipe.job.flow_segment_live.open; .qpipe.job.flow_segment_live.unpublished[]];
    .qpipe.job.flow_segment_live.assess[ids;now];
    .qpipe.job.flow_segment_live.bound now;
    .qpipe.job.flow_segment_live.flush_drift now;
    }

\d .

/ The process registry is read from this declaration: `procname` is the
/ process that runs it, and `start_with_all` whether `uqs start all` starts it
/ (absent: on demand, until the connection budget has room).
.qetl.job.stream.define[`flow_segment_live;`procname`subscribe_to`outputs`on_batch`period`on_timer`state`ephemeral`on_start`note!(
    `flow_segment_live1;
    enlist `crypto_trade_markout;
    `flow_segment_live`flow_segment_drift;
    .qpipe.job.flow_segment_live.on_batch;
    0D00:00:10;
    .qpipe.job.flow_segment_live.on_timer;
    .qpipe.job.flow_segment_live.kept;
    "trades in flight are lost at a restart: one whose horizons straddle it is assigned from the horizons that arrive after, its earlier rows stay published, and the job re-reads the stored models and starts the volatility sample afresh; the markouts themselves are in crypto_trade_markout, and flow_segment (hdb_flow_segment_backfill) holds the finished day's segments";
    {[] .qetl.segment.live_check .qpipe.job.flow_segment_live.segmentation; .qpipe.job.flow_segment_live.require_books[]; .qpipe.job.flow_segment_live.refresh .qpipe.job.flow_segment_live.now[]; (::)};
    "segments each public trade as its markouts arrive, by the newest stored flow model: the nearest centroid over the horizons that have come in, published when a trade's segment is first known, when a later horizon or a newer model changes it, and when its curve completes. On demand: it needs a stored model and crypto_trade_markout1 running")];
