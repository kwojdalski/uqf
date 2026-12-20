/ market_data.q - every venue's book in one shape (.qpipe.job.market_data).
/ .
/ A row replaces the whole book for (sym, venue); empty ladders withdraw it.
/ source identifies independent liquidity, not a transport connection. Two
/ adapters carrying the same liquidity must use the same source identifier.
/ The quote and fx_orderbook feeds carry no exchange event timestamp, so
/ source_time preserves their ORIGINAL plant timestamp, before normalization;
/ crypto_book carries the venue's own, and that is what source_time holds.
/ .
/ WHOSE CLOCK (#1925). source_time is on different clocks by source, so each
/ row says which in `clock`: `receipt for quote and fx_orderbook (the plant's
/ own time, as above), `venue for crypto_book. The mapping stamps it because
/ the mapping is the only place that knows, and check refuses a row that
/ does not carry one of the two.
/ .
/ FX FROM quote AND fx_orderbook, CRYPTO FROM crypto_book, and each row says
/ which in `market` (#886): the mapping knows, so it records it. The one path from a
/ vendor's book to a standard shape: posbook1 marks positions to the level-0
/ mid of these rows, and superbook1 merges the FX ones by pair. A separate
/ `marks` normalizer used to compute that mid from quote and crypto_book on
/ its own, a second reading of the same books for one consumer.

\d .

.qpipe.job.market_data.publish:.qetl.job.stream.unwired `market_data;
.qpipe.job.market_data.market_data:.qetl.plant.published `market_data
.qpipe.job.market_data.quote:.qetl.plant.columns[`quote;`time`sym`bid`ask`bsize`asize`src]
.qpipe.job.market_data.fx_orderbook:.qetl.plant.shape `fx_orderbook
.qpipe.job.market_data.crypto_book:.qetl.plant.shape `crypto_book
/ How far a source's clock may lead this host's before its book is refused
/ (`bad_time, #1021). market_data's OWN setting, taken once from the library's
/ default (#2656), not the library constant itself: superbook has its own, so
/ tuning one no longer silently changes what the other accepts.
.qpipe.job.market_data.max_clock_lead:.qf.mkt.max_clock_lead

/ Which of these syms are canonical FX pairs: each DISTINCT sym is classified once
/ and looked up, not each row (a batch repeats a handful of syms many times).
/ @param syms symbols, one per row
/ @return a boolean per row
/ @eg .qpipe.job.market_data.fx_syms `EURUSD`AAPL`EURUSD  ->  101b
/ @private
.qpipe.job.market_data.fx_syms:{[syms]
    if[0=count syms; :`boolean$()];
    u:distinct syms;
    (u!.qf.px.is_ccy_pair each u) syms}

/ One venue's ladder, as the plant contract takes it: each side's prices and sizes float vectors, and a level priced exactly
/ 0, or sized exactly 0 - how a feed says a level is gone - dropped. A withdrawn side arrives as a generic empty list and a size as an integer, which
/ the contract refuses and so withheld the whole batch, every other venue's good book with it (#3537 ETL2-2, ETL2-3). A price
/ ladder and a size ladder of different lengths are left as they are, for the check to name. A negative or infinite price stays.
/ @param p the price ladders, one list per row
/ @param s the size ladders
/ @return a dict of `p and `s, the cleaned ladders
/ @private
.qpipe.job.market_data.levels:{[p;s]
    r:{[p;s] p:`float$p; s:`float$s; $[(count p)=count s; [k:where (not p=0f) and not s=0f; (p k;s k)]; (p;s)]}'[p;s];
    `p`s!$[count r; (r[;0];r[;1]); (();())]}

/ Direct top-of-book quotes, with the feed's own source identifier.
/ The shared quote table also carries equities; only canonical FX pairs pass.
/ A side the quote has pulled - a null or zero price, or a size that is null or not
/ positive - is an empty ladder, the market_data withdrawal, not a one-level
/ ladder the publish check would withhold as `bad_level with the row's live
/ side (#2418). A level that claims a price and is not one (negative or
/ infinite, with a positive size) is kept, for the check to refuse.
/ @param batch quote rows
/ @return complete single-level market_data snapshots, sizes in base currency
/ @eg count .qpipe.job.market_data.from_quote[.qpipe.job.market_data.quote] -> 0
/ @eg exec bid_prices from .qpipe.job.market_data.from_quote[([] time:enlist 2026.09.19D10:00:00; sym:enlist `EURUSD; bid:enlist 0n; ask:enlist 1.2; bsize:enlist 0; asize:enlist 1000; src:enlist `LP_A)] -> enlist `float$()
.qpipe.job.market_data.from_quote:{[batch]
    fx:batch where .qpipe.job.market_data.fx_syms batch`sym;
    ladder:{[on;v] $[on; enlist v; `float$()]};
    bsz:`float$fx`bsize;
    asz:`float$fx`asize;
    bid_on:(not null fx`bid) & (0<>fx`bid) & 0<bsz;
    ask_on:(not null fx`ask) & (0<>fx`ask) & 0<asz;
    .qetl.plant.with_flat ([] sym:fx`sym; venue:fx`src; market:count[fx]#`fx; source_time:fx`time;
        bid_prices:ladder'[bid_on;fx`bid]; bid_sizes:ladder'[bid_on;bsz];
        ask_prices:ladder'[ask_on;fx`ask]; ask_sizes:ladder'[ask_on;asz]; clock:count[fx]#`receipt)}

/ The single synthetic depth feed, identified separately from UQFFX.
/ fx_orderbook has no source column: another publisher must use market_data or
/ add its own declared mapping, rather than interleave unidentified books.
/ @param batch fx_orderbook rows
/ @return complete market_data snapshots with the original receipt time
/ @eg count .qpipe.job.market_data.from_fx_orderbook[.qpipe.job.market_data.fx_orderbook] -> 0
.qpipe.job.market_data.from_fx_orderbook:{[batch]
    fx:batch where .qpipe.job.market_data.fx_syms batch`sym;
    b:.qpipe.job.market_data.levels[fx`bid_prices;fx`bid_sizes];
    a:.qpipe.job.market_data.levels[fx`ask_prices;fx`ask_sizes];
    .qetl.plant.with_flat ([] sym:fx`sym; venue:count[fx]#`UQFDEPTH; market:count[fx]#`fx; source_time:fx`time;
        bid_prices:b`p; bid_sizes:b`s; ask_prices:a`p; ask_sizes:a`s; clock:count[fx]#`receipt)}

/ A crypto venue's ladder, already level-0-first, with the venue as source.
/ .
/ source_time is crypto_book's `source_time` - the VENUE's stamp - never its
/ `time`, the plant's receipt stamp: a row replayed or backfilled hours later
/ must not claim the venue quoted it when the plant happened to receive it.
/ No FX filter, and `market` is `crypto by construction: the mapping knows
/ which market it reads, so no reader downstream guesses it from how a sym
/ is spelled (#886) - a venue spelling a pair XBTEUR stays crypto. And the
/ clock is `venue for the same reason: that is whose stamp source_time is.
/ .
/ A book that carries no venue stamp - a recorder that sent none - falls back
/ to the plant's `time` on the `receipt clock, as executions' crypto mapping
/ does for a fill (#2883). Published with a null stamp on the `venue clock, it
/ was a book no consumer could place: last_value never showed it and
/ book_liquidity_1m dropped it as late.
/ @param batch crypto_book rows
/ @return complete market_data snapshots, one per venue and sym
/ @eg count .qpipe.job.market_data.from_crypto_book[.qpipe.job.market_data.crypto_book] -> 0
.qpipe.job.market_data.from_crypto_book:{[batch]
    b:.qpipe.job.market_data.levels[batch`bid_prices;batch`bid_sizes];
    a:.qpipe.job.market_data.levels[batch`ask_prices;batch`ask_sizes];
    .qetl.plant.with_flat ([] sym:batch`sym; venue:batch`venue; market:count[batch]#`crypto; source_time:(batch`time)^batch`source_time;
        bid_prices:b`p; bid_sizes:b`s; ask_prices:a`p; ask_sizes:a`s; clock:(`venue`receipt) "j"$null batch`source_time)}

/ The rows market_data is about to publish, held to the .qf.mkt check (#944)
/ for a crossed book (bid through the ask; a locked one, bid at the ask,
/ passes, #1176). And to what a book must be before ANY consumer reads
/ it (#1021), judged here once rather than by each: a level 0 that is not a
/ price by .qf.mkt.level_ok (`bad_level), and a source_time further ahead of
/ this host than .qpipe.job.market_data.max_clock_lead (`bad_time), and a book superbook
/ could not hold (#2564): a price ladder and its size ladder of different
/ lengths, or a null source, sym or source_time (`malformed, #2883: a book
/ that names no instrument or no time is one each consumer would place
/ differently) - left in, superbook threw on it
/ and dropped the whole batch, good books included. And a book of a market
/ with no pricing rule (`unpriced_market, #3263), which posbook and
/ last_value refuse by name. And a ladder that is not best first (`unordered_book):
/ a deeper bid above a better one, which superbook re-sorts into a crossed book. A book with an empty side is NOT a failure - the
/ withdrawal is how a venue pulls its book, and `one_sided is the check's
/ word for it - and a wide spread is a thin market, not bad data, so neither
/ is withheld.
/ .
/ A book's AGE is not judged here (#2456). It was, against the newest row of
/ its own batch, and so the same book was withheld or published depending on
/ which other venues' books the plant delivered with it; a series' own history
/ would be forgotten by a restart instead. How old a book may be is each
/ consumer's decision, already made by its max_age (.qf.mkt.reference_max_age).
/ @param rows market_data rows (sym, venue, source_time, the four ladders, clock)
/ @return failures: check, status, detail, and `row`, the index in rows
/ @throws error when any row's clock is null or neither `venue nor `receipt (#1925): a mapping that did not stamp it is a bug, and the whole batch is withheld
/ @eg count .qpipe.job.market_data.check[0#.qpipe.job.market_data.market_data] -> 0
.qpipe.job.market_data.check:{[rows]
    if[0=count rows; :.qetl.job.bounded.no_failures[]];
    .qetl.plant.require_clock[`market_data;rows];
    / The tops are the flat bid and ask the mapping just wrote (.qetl.plant.with_flat);
    / a batch that does not carry them is extracted once, never once per check.
    t:$[all `bid`ask in cols rows; ([] bid:"f"$rows`bid; ask:"f"$rows`ask); .qf.mkt.top_sides rows];
    / The quality grade sorts its answer, so it is handed the row index as its
    / `time` (a timestamp is a long underneath) and the index comes back with it.
    / A table literal, not `select time:`timestamp$til count rows, ...`: on
    / KDB-X that select collapses to ONE row of nested columns (PeachQ gives
    / one row per book), and the check then threw 'type there - unseen by CI,
    / whose q suite runs on PeachQ only.
    q:([] time:`timestamp$til count rows; sym:rows`sym);
    graded:.qf.mkt.grade_tops[q;t`bid;t`ask;0w];
    bad:select from graded where status=`crossed;
    crossed:([] check:count[bad]#`crossed_book; status:bad`status; detail:.qf.util.full each bad; row:`long$bad`time);
    / against the row's plant `time` when it has one: a rebuild judges the book as of when live had it (normalizer_rebuild.q)
    ahead:where rows[`source_time]>$[`time in cols rows; rows`time; .z.p]+.qpipe.job.market_data.max_clock_lead;
    / An empty ladder is a withdrawal, not a bad level: only a level that is
    / there and is not a price fails - a non-empty side whose top came out null.
    bad:where ((0<count each rows`bid_prices) and null t`bid) or (0<count each rows`ask_prices) and null t`ask;
    level:([] check:count[bad]#`bad_level; status:count[bad]#`bad_level;
        detail:count[bad]#enlist "a level-0 price or size that is not positive and finite"; row:bad);
    timed:([] check:count[ahead]#`bad_time; status:count[ahead]#`future;
        detail:count[ahead]#enlist "source_time is further ahead of this host than .qpipe.job.market_data.max_clock_lead"; row:ahead);
    uneven:((count each rows`bid_prices)<>count each rows`bid_sizes) or (count each rows`ask_prices)<>count each rows`ask_sizes;
    blank:{[rows;c] null rows c}[rows] each `venue`sym`source_time;
    bad:where uneven or any blank;
    why:{[u;b] $[u; "a price ladder and its size ladder differ in length";
        "the ",(", " sv string `venue`sym`source_time where b)," is null"]};
    shape:([] check:count[bad]#`malformed_book; status:count[bad]#`malformed;
        detail:why'[uneven bad;flip blank[;bad]]; row:bad);
    / A market with no pricing rule (.qf.mkt.price_rules) is one every consumer that prices from
    / market_data refuses by name - posbook and last_value threw on it and lost the whole batch,
    / its good books included (#3263). Withheld here, once, instead.
    bad:$[`market in cols rows; where not rows[`market] in key .qf.mkt.price_rules; `long$()];
    unpriced:([] check:count[bad]#`unpriced_market; status:count[bad]#`unpriced;
        detail:{[m] "market ",string[m]," has no pricing rule in .qf.mkt.price_rules"} each rows[`market] bad; row:bad);
    / level 0 alone is not the book: a deeper bid above the top (or ask below it) is a ladder superbook re-sorts into a
    / crossed one and book_liquidity refuses as unusable - judged on the usable levels, exactly as lob.q judges them
    side:{[rows;s] u:.qf.mkt.lob_usable[rows`$string[s],"_prices";rows`$string[s],"_sizes"]; .qf.mkt.lob_unordered[s;u 0;u 1]}[rows];
    bad:asc distinct (side `bid),side `ask;
    unordered:([] check:count[bad]#`unordered_book; status:count[bad]#`unordered;
        detail:count[bad]#enlist "a ladder is not best first: a deeper bid above a better one, or a deeper ask below"; row:bad);
    crossed,level,timed,shape,unpriced,unordered}

\d .

.qetl.transform.define[`market_data_from_quote;`inputs`output`fn`examples!(
    (enlist `quote)!enlist .qpipe.job.market_data.quote;
    .qpipe.job.market_data.market_data;
    .qpipe.job.market_data.from_quote;
    enlist `inputs`expected!(
        (enlist `quote)!enlist ([] time:enlist 2026.09.19D10:00:00.000000000;
            sym:enlist `EURUSD; bid:enlist 1.1; ask:enlist 1.2;
            bsize:enlist 1000; asize:enlist 2000; src:enlist `LP_A);
        ([] sym:enlist `EURUSD; venue:enlist `LP_A; market:enlist `fx;
            source_time:enlist 2026.09.19D10:00:00.000000000;
            bid_prices:enlist enlist 1.1; bid_sizes:enlist enlist 1000f;
            ask_prices:enlist enlist 1.2; ask_sizes:enlist enlist 2000f; clock:enlist `receipt;
            bid:enlist 1.1; ask:enlist 1.2; rid:enlist 0N; two_sided_rid:enlist 0N)))];

.qetl.transform.define[`market_data_from_fx_orderbook;`inputs`output`fn`examples!(
    (enlist `fx_orderbook)!enlist .qpipe.job.market_data.fx_orderbook;
    .qpipe.job.market_data.market_data;
    .qpipe.job.market_data.from_fx_orderbook;
    enlist `inputs`expected!(
        (enlist `fx_orderbook)!enlist ([] time:enlist 2026.09.19D10:00:00.000000000;
            sym:enlist `EURUSD; bid_prices:enlist 1.1 1.09; bid_sizes:enlist 1000 2000f;
            ask_prices:enlist 1.2 1.21; ask_sizes:enlist 3000 4000f);
        ([] sym:enlist `EURUSD; venue:enlist `UQFDEPTH; market:enlist `fx;
            source_time:enlist 2026.09.19D10:00:00.000000000;
            bid_prices:enlist 1.1 1.09; bid_sizes:enlist 1000 2000f;
            ask_prices:enlist 1.2 1.21; ask_sizes:enlist 3000 4000f; clock:enlist `receipt;
            bid:enlist 1.1; ask:enlist 1.2; rid:enlist 0N; two_sided_rid:enlist 0N)))];

.qetl.transform.define[`market_data_from_crypto_book;`inputs`output`fn`examples!(
    (enlist `crypto_book)!enlist .qpipe.job.market_data.crypto_book;
    .qpipe.job.market_data.market_data;
    .qpipe.job.market_data.from_crypto_book;
    enlist `inputs`expected!(
        (enlist `crypto_book)!enlist ([] time:enlist 2026.09.17D14:32:09.000000000;
            source_time:enlist 2026.09.17D10:00:01.000000000;
            venue:enlist `binance_spot; sym:enlist `$"BTC-USDT";
            bid_prices:enlist 61999 61998f; bid_sizes:enlist 0.5 1f;
            ask_prices:enlist 62001 62002f; ask_sizes:enlist 0.5 1f);
        ([] sym:enlist `$"BTC-USDT"; venue:enlist `binance_spot; market:enlist `crypto;
            source_time:enlist 2026.09.17D10:00:01.000000000;
            bid_prices:enlist 61999 61998f; bid_sizes:enlist 0.5 1f;
            ask_prices:enlist 62001 62002f; ask_sizes:enlist 0.5 1f; clock:enlist `venue;
            bid:enlist 61999f; ask:enlist 62001f; rid:enlist 0N; two_sided_rid:enlist 0N)))];

/ on_fail `drop, not `hold: market_data is every venue's book in one stream,
/ and a batch is whatever the plant delivered together. One venue's crossed
/ book must not withhold the other venues' good ones - posbook1 marks
/ positions to these mids, and a gap in them is worse than a missing bad row.
/ The bad row is withheld, logged and counted (`uqs status` shows the job
/ failing), and the next snapshot for that (sym, venue) replaces the book.
.qetl.job.stream.normalize[`market_data;`procname`output`input`start_with_all`note`check`on_fail!(
    `marketdata1;
    .qpipe.job.market_data.market_data;
    `quote`fx_orderbook`crypto_book`book_levels!`market_data_from_quote`market_data_from_fx_orderbook`market_data_from_crypto_book`market_data_from_book_levels;
    1b;
    "every venue's book in one shape, with venue identity and the venue's own time: FX from quote and fx_orderbook, crypto from crypto_book. posbook1 marks positions to its level-0 mids, so it starts with the stack; superbook1 merges the FX books by pair for the arbitrage chain, which stays on demand (`uqs start --profile arbitrage`, #285)";
    .qpipe.job.market_data.check;
    `drop)];
