/ superbook.q - latest direct liquidity across sources (.qpipe.job.superbook).
/ .
/ Keeps one full snapshot per (sym, source), never a concatenated history.
/ Publishes one sorted ladder per pair with aligned source, time and kind vectors.
/ Source timestamps are also watermarks: expiry does not erase them and let
/ a delayed older snapshot resurrect withdrawn liquidity.

\d .

.qpipe.job.superbook.publish:.qetl.job.stream.unwired `superbook;
/ From the plant, not from .qpipe.job.market_data: the plant loads before
/ every declaration, a peer job does not (#731).
/ Only the columns it merges: the ladders and who quoted them. The flat top (bid, ask) and the row number (rid)
/ market_data also carries (#2288) are not its business, and a batch need not bring them.
.qpipe.job.superbook.books:`sym`source xkey .qetl.plant.columns[`market_data;`sym`source`market`source_time`bid_prices`bid_sizes`ask_prices`ask_sizes`clock]
.qpipe.job.superbook.superbook:.qetl.plant.published `superbook
/ The demo feeds tick every 500ms. Override for the actual feed SLA.
.qpipe.job.superbook.max_age:0D00:00:05
/ How far a source's clock may lead this host's: every multi-venue feed has
/ some skew, and with none allowed a venue a few ms ahead vanished from the
/ book while last_value kept it live (#1033). superbook's OWN setting, taken
/ once, here, from the library's default (#2656): market_data's publish check
/ has its own, so tuning one no longer moves the other behind an audit that
/ names only superbook. Read where it is used, so an audited change applies.
.qpipe.job.superbook.max_clock_lead:.qf.mkt.max_clock_lead

/ Remove non-executable levels, keeping prices and base sizes aligned.
/ @param prices a numeric vector
/ @param sizes the matching numeric vector in base currency
/ @return a table of the levels that are prices by .qf.mkt.level_ok (#1021)
/ @throws when vectors are malformed or their lengths differ
/ @eg .qpipe.job.superbook.levels[1.1 1.2;100 0f] -> ([] price:enlist 1.1; size:enlist 100f)
.qpipe.job.superbook.levels:{[prices;sizes]
    if[not all (type each (prices;sizes)) in 0 6 7 8 9h;
        '"superbook: prices and sizes must be numeric vectors"];
    if[(count prices)<>count sizes; '"superbook: prices and sizes differ in length"];
    if[any (0h=type each (prices;sizes)) and 0<count each (prices;sizes);
        '"superbook: prices and sizes must be numeric vectors"];
    ladder:([] price:`float$prices; size:`float$sizes);
    ladder where .qf.mkt.level_ok[ladder`price;ladder`size]}

/ Replace newer source snapshots. Equal timestamps use arrival order.
/ Empty or unusable sides replace the old side too; zero size is withdrawal.
/ Rows dated after as_of are ignored, so they cannot poison a source's
/ watermark. on_batch passes the processing time plus .qpipe.job.superbook.max_clock_lead (#1033).
/ @param state latest snapshots keyed by sym and source
/ @param batch market_data rows; a plant time column may also be present
/ @param as_of the latest source_time accepted
/ @return updated keyed snapshots, without mutating state
/ @throws when columns, identities, timestamps or level vectors are malformed
/ @eg count .qpipe.job.superbook.replace_books[.qpipe.job.superbook.books;.qetl.plant.published `market_data;2026.09.19D10:00:00.000000000] -> 0
.qpipe.job.superbook.replace_books:{[state;batch;as_of]
    wanted:cols 0!state;
    .qf.util.require_cols[`superbook;`batch;batch;wanted];
    rows:wanted#batch;
    problems:.qetl.transform.problems[wanted#.qetl.plant.published `market_data;rows;1b];
    if[count problems; '"superbook: ","; " sv problems];
    if[any null rows`source_time; '"superbook: source_time must not be null"];
    if[(any null rows`source) or not all `fx=rows`market;
        '"superbook: FX rows (market `fx) with a non-null source are required"];
    i:0;
    while[i<count rows;
        row:rows i;
        bid_levels:.qpipe.job.superbook.levels[row`bid_prices;row`bid_sizes];
        ask_levels:.qpipe.job.superbook.levels[row`ask_prices;row`ask_sizes];
        row[`bid_prices`bid_sizes]:(bid_levels`price;bid_levels`size);
        row[`ask_prices`ask_sizes]:(ask_levels`price;ask_levels`size);
        previous:state `sym`source#row;
        newer:(null previous`source_time) or (row`source_time)>=previous`source_time;
        if[newer and (row`source_time)<=as_of; state:state upsert row];
        i+:1];
    state}

/ The sources .qetl.venue.ladder_sources declares full_amount.
/ @return a symbol list
/ @eg .qpipe.job.superbook.full_sources[]  ->  `LPA`LPB
.qpipe.job.superbook.full_sources:{[] key[.qetl.venue.ladder_sources] where `full_amount=value .qetl.venue.ladder_sources}

/ Flatten one side without merging liquidity belonging to different sources.
/ .
/ side is a BOOK side, `bid or `ask, as everywhere else in the library. It
/ was 1/-1 once, which read as trade direction - where 1 is a buy, and a buy
/ executes against the ASK - and anything but 1 silently meant asks (#415).
/ @param rows current source snapshots for one pair
/ @param side `bid or `ask
/ @return price, size, source, source_time and kind (`additive or `full) sorted best-first
/ @throws error if side isn't `bid or `ask
/ @eg count .qpipe.job.superbook.side_levels[.qetl.plant.published `market_data;`bid] -> 0
.qpipe.job.superbook.side_levels:{[rows;side]
    if[not $[-11h=type side; side in `bid`ask; 0b];
        '"side_levels: side must be `bid or `ask, got ",.Q.s1 side];
    price_col:$[side=`bid;`bid_prices;`ask_prices];
    size_col:$[side=`bid;`bid_sizes;`ask_sizes];
    n:count each rows price_col;
    ladder:([] price:`float$raze rows price_col; size:`float$raze rows size_col;
        source:`symbol$raze n#'rows`source;
        source_time:`timestamp$raze n#'rows`source_time);
    / a source declared full_amount quotes each level for its whole size; one nobody declared adds up, as it always did
    ladder:update kind:?[source in .qpipe.job.superbook.full_sources[];`full;`additive] from ladder;
    $[side=`bid; `price xdesc ladder; `price xasc ladder]}

/ Aggregate fresh source snapshots. Known pairs with no liquidity get empty
/ ladders, explicitly clearing downstream opportunities even in a quiet market.
/ @param state latest source snapshots keyed by sym and source
/ @param as_of UTC processing timestamp
/ @param age maximum quote age, inclusive at the boundary
/ @param lead how far a source_time may be after as_of and still count
/ @return unkeyed superbook snapshots, one row per known pair
/ @eg count .qpipe.job.superbook.snapshot[`sym`source xkey .qetl.plant.published `market_data;2026.09.19D10:00:00.000000000;0D00:00:05;0D00:00:00.250] -> 0
.qpipe.job.superbook.snapshot:{[state;as_of;age;lead]
    all_books:0!state;
    cutoff:as_of-age;
    latest:as_of+lead;
    fresh:select from all_books where source_time>=cutoff, source_time<=latest;
    result:0#.qpipe.job.superbook.superbook;
    pairs:distinct all_books`sym;
    i:0;
    while[i<count pairs;
        pair:pairs i;
        current:select from fresh where sym=pair;
        bids:.qpipe.job.superbook.side_levels[current;`bid];
        asks:.qpipe.job.superbook.side_levels[current;`ask];
        result:result upsert (pair;as_of;bids`price;bids`size;bids`source;bids`source_time;
            asks`price;asks`size;asks`source;asks`source_time;bids`kind;asks`kind);
        i+:1];
    result}

/ Publish current snapshots, including empty books after expiry.
/ @param as_of UTC timestamp, explicit for replay and deterministic tests
/ @return nothing
/ No @eg: this reads `books` and publishes, so what it does depends entirely
/ on process state a one-line example cannot set up honestly - and an
/ example whose result depends on whatever ran before it is worse than
/ none. tests/q/test_superbook.q drives it against a book it builds itself.
.qpipe.job.superbook.refresh:{[as_of]
    rows:.qpipe.job.superbook.snapshot[.qpipe.job.superbook.books;as_of;.qpipe.job.superbook.max_age;.qpipe.job.superbook.max_clock_lead];
    if[count rows; .qpipe.job.superbook.publish[`superbook;rows]];
    }

/ The FX rows of a market_data batch: those its mapping stamped `fx.
/ .
/ market_data also carries crypto venues' books (crypto_book), for posbook's
/ marks. Merging those by sym across venues is a different product - crypto
/ cross-venue arbitrage - and a decision of its own, so for now this book
/ stays the FX one it always was. Read from `market`, which the normalizer
/ records, never from how a sym is spelled: a crypto venue spelling a pair
/ XBTEUR would pass a six-letter test and land in the FX graph (#886).
/ @param x market_data rows
/ @return the rows whose market is `fx
/ @eg count .qpipe.job.superbook.fx_only ([] sym:`EURUSD`XBTEUR; market:`fx`crypto)  ->  1
.qpipe.job.superbook.fx_only:{[x] x where `fx=x`market}

/ Consume a canonical market_data batch and publish the recomputed books.
/ @param t incoming table name
/ @param x full source snapshots
/ @return nothing
/ @eg .qpipe.job.superbook.on_batch[`unrelated;()]
.qpipe.job.superbook.on_batch:{[t;x]
    if[not t=`market_data; :()];
    x:.qpipe.job.superbook.fx_only[x];
    if[0=count x; :()];
    now:.z.p;
    lead:.qpipe.job.superbook.max_clock_lead;
    latest:now+lead;
    ahead:select from x where source_time>latest;
    if[count ahead;
        .qetl.log.ch.warn[`transform;"rows dated past the allowed clock lead refused";
            (enlist[`job]!enlist `superbook),`sources`rows`max_clock_lead!(distinct ahead`source;count ahead;lead)]];
    `.qpipe.job.superbook.books set .qpipe.job.superbook.replace_books[.qpipe.job.superbook.books;x;latest];
    .qpipe.job.superbook.refresh[now];
    }

/ Recompute on the clock so silence withdraws stale liquidity.
/ @return nothing
/ No @eg, for refresh's reason: it is `refresh .z.p` and shows nothing a
/ reader can act on without the state behind it.
.qpipe.job.superbook.on_timer:{[] .qpipe.job.superbook.refresh .z.p;}

\d .

/ The expiry window and the clock lead decide which liquidity counts as live,
/ so a change to either changes every snapshot downstream - worth recording
/ (#295, #1033).
.qetl.cfg.audit.watch[`superbook;`.qpipe.job.superbook.max_age`.qpipe.job.superbook.max_clock_lead];

.qetl.job.stream.define[`superbook;`procname`subscribe_to`outputs`on_batch`period`on_timer`note`state`ephemeral!(
    `superbook1;
    enlist `market_data;
    `superbook`config_change;
    .qpipe.job.superbook.on_batch;
    0D00:00:00.500;
    .qpipe.job.superbook.on_timer;
    "latest source books merged by pair; stale liquidity expires on a timer. Middle of the marketdata1 chain - see there";
    enlist `books;
    "each source's next snapshot replaces its book, and a book older than max_age expires anyway, so a restart is whole again within one feed interval")];
