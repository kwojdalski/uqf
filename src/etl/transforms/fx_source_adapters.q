/ fx_source_adapters.q - two source adapters onto the canonical contracts
/ (.qpipe.transform.fx_source_adapters, #1395).
/ .
/ WHAT AN ADAPTER IS. A declared .qetl.transform from one source's table to
/ `executions` or `market_data`, written the way executions.q and market_data.q
/ write theirs, so the normalizer shell holds it to the canonical table, column
/ for column and type for type. It selects what is eligible in ITS source,
/ names and signs what that source calls things, keeps the source's own times
/ and identifiers, and refuses what it cannot represent. It owns no queue, no
/ reference-price choice and no markout arithmetic: those are the horizon
/ kind's and src/etl/transforms/fx_markout.q's, and the same calculation scores
/ whatever an adapter produces.
/ .
/ WHY TWO, AND WHY THESE. Each is a generic analogue of a kind of source a site
/ has; neither is a port of any real one (see demo_deals.q for why that
/ distinction is kept). They are shaped to differ from the tables the stack
/ already normalizes, so that "a new source needs only an adapter" is exercised
/ rather than asserted:
/ .
/   deal tape      one row per deal EVENT, not per fill: an individual fill
/                  carries its own quantity (last_qty), while an order-status
/                  row carries the order's CUMULATIVE quantity (cum_qty).
/                  Summing both would count a fill twice, so only the fills are
/                  executions. Its identifier is a 19-digit integer, kept exact.
/   book levels    one row per LEVEL, not per snapshot, tagged with a liquidity
/                  category and a settlement code. Only the full-amount spot
/                  levels are tradable reference liquidity; the rest are not
/                  this contract's. Reshaped to one snapshot per (pair, source,
/                  time), best level first.
/ .
/ ELIGIBILITY IS NOT MALFORMATION. A row the source legitimately carries but the
/ contract is not about (a status update, a forward, an equity) is DROPPED. A row
/ that claims to be what the contract is about and cannot be (a fill with an
/ unknown side, a level with a negative price) is REFUSED, by name and count: a
/ vendor changing a code is a break to see, not rows to lose.
/ .
/ THE BOOK-LEVELS ADAPTER NEEDS EACH FEED DECLARED full_amount (#3581). Its
/ levels are full-amount quotes, so market_data readers that sweep depth must
/ not add them up as one ladder: superbook marks a level of a source declared
/ `full_amount in .qetl.venue.ladder_sources as `full and sweeps never mix
/ it with additive levels. A feed with no declaration, or one declared
/ additive, is refused by name - there is no default. The adapter is wired: the
/ plant's book_levels table is a market_data normalizer input (#3581).
/ .
/ Time stays the source's. deal_time and ts become source_time; the plant's
/ receipt `time` is not an input. So the clock is `venue: both adapters stamp
/ `clock` `venue (#1925), because the only timestamp either source delivers is
/ the source's own, and the plant's receipt time never reached them. An adapter
/ over a source that delivers ONLY receipt time must stamp `receipt instead.

\d .

/ ------------------------------------------------------------- THE SOURCES

/ The deal tape as its feed delivers it. exec_type is `fill (an individual
/ fill, last_qty is its size), `status (an order update, cum_qty is the order's
/ running total) or `cancel. side is `B or `S.
.qpipe.transform.fx_source_adapters.deal_tape:([] id:`long$(); order_id:`long$(); deal_time:`timestamp$(); security_code:`symbol$();
    venue_code:`symbol$(); exec_type:`symbol$(); side:`symbol$(); price:`float$();
    last_qty:`float$(); cum_qty:`float$())

/ The order book as a feed of levels, the plant's book_levels table (plant_tables.q). side is `bid or `ask, lvl 0 the best, a
/ null price (with a null or zero quantity) marks a side the feed has emptied. category
/ `FULL_AMOUNT is liquidity for the whole quoted size; settle `SP and `T2 are
/ spot.
.qpipe.transform.fx_source_adapters.book_levels:.qetl.plant.shape `book_levels

/ The deal tape's sides, and the one category and the settlement codes the book keeps.
.qpipe.transform.fx_source_adapters.tape_sides:`B`S
.qpipe.transform.fx_source_adapters.book_category:`FULL_AMOUNT
.qpipe.transform.fx_source_adapters.spot_codes:`SP`T2

/ The canonical outputs, from the tables that own them.
.qpipe.transform.fx_source_adapters.executions:.qetl.plant.published `executions
.qpipe.transform.fx_source_adapters.market_data:.qetl.plant.published `market_data

/ --------------------------------------------------------------- HELPERS

/ The canonical pair a source's instrument code names, or null when it names none:
/ separators and case are the source's spelling, not the pair's.
/ @param codes instrument codes, e.g. `$"EUR/USD"
/ @return canonical CURCUR symbols, null where the code is not a currency pair
/ @eg .qpipe.transform.fx_source_adapters.pairs_of[(`$"EUR/USD";`AAPL;`$"usd-jpy")]  ->  `EURUSD``USDJPY
.qpipe.transform.fx_source_adapters.pairs_of:{[codes]
    if[0=count codes; :`symbol$()];
    u:distinct codes;
    cleaned:{[c] upper (string c) except "/-_ "} each u;
    ok:.qf.px.is_ccy_pair each cleaned;
    (u!?[ok;`$cleaned;`]) codes}

/ Is each value a positive, finite number?
/ @param x floats
/ @return a boolean per value; a null is not
/ @eg .qpipe.transform.fx_source_adapters.positive[1.1 0 0n 0w -1]  ->  10000b
.qpipe.transform.fx_source_adapters.positive:{[x] (x>0f) & x<0w}

/ Refuse rows by name: how many, what is wrong, and the first offending value.
/ @param who the source
/ @param what what is wrong with the rows, e.g. "with no id"
/ @param shown the value to show for each row
/ @param bad a boolean per row, 1b where it is wrong
/ @throws error when any row is wrong
/ @private
.qpipe.transform.fx_source_adapters.refuse:{[who;what;shown;bad]
    if[any bad; '"fx_source_adapters: ",who," has ",string[sum bad]," fill/level row(s) ",what," - first: ",.Q.s1 first shown where bad];
    }

/ ----------------------------------------------------------- THE DEAL TAPE

/ Individual fills of a deal tape as canonical executions.
/ .
/ Only `fill rows are executions. `status rows carry cum_qty, a running total of
/ the order, and `cancel rows undo nothing this contract models: both are dropped,
/ so the sizes of an order's fills sum to its final cum_qty. Instruments that are
/ not a currency pair are dropped. A fill with an unknown side, a price or a
/ last_qty that is not positive and finite, or no id, is refused. The id is the
/ deal id's decimal digits, from the integer: a float would round 19 digits.
/ @param batch a deal_tape batch
/ @return canonical executions, one per eligible fill, venue the feed's own code
/ @throws error naming a fill that cannot be represented
/ @eg count .qpipe.transform.fx_source_adapters.from_deal_tape[.qpipe.transform.fx_source_adapters.deal_tape]  ->  0
.qpipe.transform.fx_source_adapters.from_deal_tape:{[batch]
    pair:.qpipe.transform.fx_source_adapters.pairs_of[batch`security_code];
    taken:select from (update pair:pair from batch) where exec_type=`fill, not null pair;
    .qpipe.transform.fx_source_adapters.refuse["deal_tape";"with a side other than B or S";taken`side;not taken[`side] in .qpipe.transform.fx_source_adapters.tape_sides];
    .qpipe.transform.fx_source_adapters.refuse["deal_tape";"with a price that is not positive and finite";taken`price;not .qpipe.transform.fx_source_adapters.positive[taken`price]];
    .qpipe.transform.fx_source_adapters.refuse["deal_tape";"with a last_qty that is not positive and finite";taken`last_qty;not .qpipe.transform.fx_source_adapters.positive[taken`last_qty]];
    .qpipe.transform.fx_source_adapters.refuse["deal_tape";"with no id";taken`order_id;null taken`id];
    if[0=count taken; :0#.qpipe.transform.fx_source_adapters.executions];
    select source_time:deal_time, sym:pair, venue:venue_code, side:?[side=`B;1;-1], size:last_qty, price,
        fee:0f, fee_ccy:`, fill_id:string id, book:`, product:`, clock:`venue from taken}

/ ---------------------------------------------------------- THE BOOK LEVELS

/ One side of every snapshot: the live levels of a side, best first, as aligned
/ price and quantity ladders. One sort and one grouped select over the whole
/ batch, then each snapshot is looked up by its key; a snapshot with no level on
/ the side gets an empty ladder. (A select per snapshot is quadratic in the batch.)
/ One level per price: a repeated price is a redelivery, the last row wins, never
/ summed or listed twice - book_liquidity's levels adapter's rule (#3199).
/ @private
.qpipe.transform.fx_source_adapters.ladders:{[levels;snaps;want]
    rows:select sym:pair, venue, source_time:ts, px, qty from levels where side=want;
    rows:0!select last qty by sym, venue, source_time, px from rows;
    / a level whose last row is a withdrawal (zero quantity) is no level: the redelivery decides, then the zeros go
    rows:select from rows where not qty=0f;
    rows:$[want=`bid; `px xdesc rows; `px xasc rows];
    g:0!select px, qty by sym, venue, source_time from rows;
    at:(`sym`venue`source_time#g)?`sym`venue`source_time#snaps;
    none:enlist `float$();
    `px`qty!(((g`px),none) at;((g`qty),none) at)}

/ The levels of a batch the adapter is about: full-amount, spot, of a currency pair, with the canonical `pair`.
/ @private
.qpipe.transform.fx_source_adapters.eligible_levels:{[batch]
    pair:.qpipe.transform.fx_source_adapters.pairs_of[batch`instrument];
    wanted:.qpipe.transform.fx_source_adapters.book_category;
    spot:.qpipe.transform.fx_source_adapters.spot_codes;
    select from (update pair:pair from batch) where category=wanted, settle in spot, not null pair}

/ Which eligible levels cannot be represented, whatever their feed declares.
/ @private
.qpipe.transform.fx_source_adapters.bad_levels:{[kept]
    marker:null[kept`px] & (null[kept`qty] | 0f>=kept`qty);
    (not kept[`side] in `bid`ask) | ((not null kept`qty) & kept[`qty]<0f) | (kept[`qty]=0w) | ((not null kept`px) & null kept`qty) |
        (not marker) & not .qpipe.transform.fx_source_adapters.positive[kept`px]}

/ The feeds of a batch that declare no ladder kind at all and sent a book that would be published if they did. The live job leaves their books
/ out and logs them; a rebuild asks first, since a date rebuilt without them would be covered. A feed declared additive is not among them:
/ its books are left out on purpose.
/ @param batch book_levels rows
/ @return the feeds, ascending
/ @eg .qpipe.transform.fx_source_adapters.undeclared_feeds 0#.qpipe.transform.fx_source_adapters.book_levels  ->  `symbol$()
.qpipe.transform.fx_source_adapters.undeclared_feeds:{[batch]
    kept:.qpipe.transform.fx_source_adapters.eligible_levels batch;
    kept:select from kept where not null venue, not null ts, null .qetl.venue.ladder_sources venue;
    if[0=count kept; :`symbol$()];
    k:`pair`venue`ts`time#kept;
    asc distinct (kept`venue) where not k in k where .qpipe.transform.fx_source_adapters.bad_levels kept}

/ Private: the levels of the snapshots from_book_levels can represent, when the batch holds any. One LP's bad
/ level costs only its own snapshot, logged: the batch's other snapshots are published, as market_data's check
/ withholds one venue's bad book and not the others'. A batch with no good snapshot is returned whole, and
/ from_book_levels refuses it by name, as it always did.
/ @param kept the spot levels of the batch, with `pair`
/ @return kept, less the snapshots holding a level from_book_levels refuses
/ @private
.qpipe.transform.fx_source_adapters.good_snapshots:{[kept]
    if[0=count kept; :kept];
    bad:(not `full_amount=.qetl.venue.ladder_sources kept`venue) | .qpipe.transform.fx_source_adapters.bad_levels kept;
    if[not any bad; :kept];
    k:flip `pair`venue`ts!kept`pair`venue`ts;
    out:k in k where bad;
    if[all out; :kept];
    .qetl.log.ch.warn[`transform;"book_levels snapshots refused - a level that cannot be represented costs its own snapshot";`venues`snapshots`levels!(distinct kept[`venue] where bad;count distinct k where out;"j"$sum bad)];
    kept where not out}

/ Full-amount spot levels of an order book feed as canonical market_data snapshots.
/ .
/ One snapshot per (pair, feed, ts), ladders best level first: bids by falling
/ price, asks by rising. A side with no level - an emptied side, or one the
/ snapshot does not list - is an EMPTY ladder, the withdrawal market_data
/ documents, never a price. Levels of another category or settlement, and
/ instruments that are not a currency pair, are dropped; a snapshot all of whose
/ levels were dropped is not published. A priced level of zero quantity is a
/ withdrawn one and is dropped, never the best level. A price listed twice on a side is one level,
/ the last row's quantity (a redelivery, #3199). A level with a price that is not positive
/ and finite (a null price with a null or zero quantity is the emptied-side marker),
/ a price with no quantity, a negative or infinite quantity or an unknown side is refused: the snapshot
/ holding it is dropped and logged when the batch holds a good one, and the batch refused when it does not.
/ @param batch a book_levels batch, whole snapshots
/ @return canonical market_data, market `fx
/ @throws error naming a level that cannot be represented, or a feed not declared full_amount
/ @eg count .qpipe.transform.fx_source_adapters.from_book_levels[.qpipe.transform.fx_source_adapters.book_levels]  ->  0
.qpipe.transform.fx_source_adapters.from_book_levels:{[batch]
    kept:.qpipe.transform.fx_source_adapters.good_snapshots .qpipe.transform.fx_source_adapters.eligible_levels batch;
    feeds:distinct kept`venue;
    declared:.qetl.venue.ladder_sources feeds;
    if[count bad:feeds where not `full_amount=declared;
        '"book_levels: venue ",(", " sv string bad)," is not declared full_amount in .qetl.venue.ladder_sources - its levels are quotes for the whole size and must not be summed as depth"];
    .qpipe.transform.fx_source_adapters.refuse["book_levels";"with a side other than bid or ask";kept`side;not kept[`side] in `bid`ask];
    .qpipe.transform.fx_source_adapters.refuse["book_levels";"with a negative quantity";kept`qty;(not null kept`qty) & kept[`qty]<0f];
    marker:null[kept`px] & (null[kept`qty] | 0f>=kept`qty);
    .qpipe.transform.fx_source_adapters.refuse["book_levels";"with an infinite quantity";kept`qty;kept[`qty]=0w];
    .qpipe.transform.fx_source_adapters.refuse["book_levels";"with a price but no quantity";kept`px;(not null kept`px) & null kept`qty];
    .qpipe.transform.fx_source_adapters.refuse["book_levels";"with a price that is not positive and finite";kept`px;(not marker) & not .qpipe.transform.fx_source_adapters.positive[kept`px]];
    / a zero-quantity level is a withdrawn one (book_levels): priced or not, it is no liquidity and no top of book
    levels:select from kept where not marker;
    if[0=count kept; :0#.qpipe.transform.fx_source_adapters.market_data];
    snaps:0!select by sym:pair, venue, source_time:ts from kept;
    n:count snaps;
    bids:.qpipe.transform.fx_source_adapters.ladders[levels;snaps;`bid];
    asks:.qpipe.transform.fx_source_adapters.ladders[levels;snaps;`ask];
    .qetl.plant.with_flat ([] sym:snaps`sym; venue:snaps`venue; market:n#`fx; source_time:snaps`source_time;
        bid_prices:bids`px; bid_sizes:bids`qty; ask_prices:asks`px; ask_sizes:asks`qty; clock:n#`venue)}

\d .

/ ------------------------------------------------------------ THE TRANSFORMS

/ The deal tape's mapping, declared. Worked by hand: two fills of order 7 whose
/ ids differ only in the last digit (kept apart), a fill on a JPY pair, and the
/ rows that are not executions - the order's cumulative status row, a cancel and
/ an equity fill - which are dropped.
.qetl.transform.define[`executions_from_deal_tape;`inputs`output`fn`examples!(
    (enlist `deal_tape)!enlist .qpipe.transform.fx_source_adapters.deal_tape;
    .qpipe.transform.fx_source_adapters.executions;
    .qpipe.transform.fx_source_adapters.from_deal_tape;
    enlist `inputs`expected!(
        (enlist `deal_tape)!enlist ([] id:1234567890123456789 1234567890123456790 1005 3 4 2j;
            order_id:7 7 7 8 9 10j;
            deal_time:2026.09.17D10:00:00 2026.09.17D10:00:01 2026.09.17D10:00:01 2026.09.17D10:00:02 2026.09.17D10:00:02 2026.09.17D10:00:03;
            security_code:(`$"EUR/USD";`$"eur-usd";`$"EUR/USD";`$"EUR/USD";`AAPL;`$"USD/JPY");
            venue_code:6#`fx; exec_type:`fill`fill`status`cancel`fill`fill; side:`B`B`B`S`B`S;
            price:1.1001 1.1002 1.1002 1.1003 190.0 150.01;
            last_qty:6e5 4e5 0n 1e5 10.0 1e5; cum_qty:6e5 1e6 1e6 1e5 10.0 1e5);
        ([] source_time:2026.09.17D10:00:00 2026.09.17D10:00:01 2026.09.17D10:00:03;
            sym:`EURUSD`EURUSD`USDJPY; venue:3#`fx; side:1 1 -1; size:6e5 4e5 1e5;
            price:1.1001 1.1002 150.01; fee:3#0f; fee_ccy:3#`; fill_id:("1234567890123456789";"1234567890123456790";enlist "2");
            book:3#`; product:3#`; clock:3#`venue)))];

/ The book levels' mapping, declared. Worked by hand: LPA's snapshot arrives with
/ its levels out of order and comes out best first; its partial-amount bid and
/ forward ask are dropped; LPB emptied its bid (a marker row) and keeps an ask;
/ an equity level is dropped.
.qetl.transform.define[`market_data_from_book_levels;`inputs`output`fn`examples!(
    (enlist `book_levels)!enlist .qpipe.transform.fx_source_adapters.book_levels;
    .qpipe.transform.fx_source_adapters.market_data;
    .qpipe.transform.fx_source_adapters.from_book_levels;
    enlist `inputs`expected!(
        (enlist `book_levels)!enlist ([] time:9#2026.09.17D10:00:01; ts:9#2026.09.17D10:00:00;
            instrument:(8#`$"EUR/USD"),`AAPL; venue:`LPA`LPA`LPA`LPA`LPA`LPA`LPB`LPB`LPA;
            category:`FULL_AMOUNT`FULL_AMOUNT`FULL_AMOUNT`FULL_AMOUNT`PARTIAL`FULL_AMOUNT`FULL_AMOUNT`FULL_AMOUNT`FULL_AMOUNT;
            settle:`SP`SP`SP`SP`SP`1W`T2`T2`SP;
            side:`bid`ask`bid`ask`bid`ask`bid`ask`bid; lvl:1 1 0 0 0 0 0 0 0;
            px:1.0998 1.1002 1.0999 1.1001 1.05 1.09 0n 1.1005 190.0;
            qty:2e6 2e6 1e6 1e6 9e6 9e6 0.0 1e6 1.0);
        ([] sym:2#`EURUSD; venue:`LPA`LPB; market:2#`fx; source_time:2#2026.09.17D10:00:00;
            bid_prices:(1.0999 1.0998;`float$()); bid_sizes:(1e6 2e6;`float$());
            ask_prices:(1.1001 1.1002;enlist 1.1005); ask_sizes:(1e6 2e6;enlist 1e6); clock:2#`venue;
            bid:1.0999 0n; ask:1.1001 1.1005; rid:2#0N; two_sided_rid:2#0N)))];
