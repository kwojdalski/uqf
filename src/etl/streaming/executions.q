/ executions.q - the `executions` normalizer: every fill table the stack
/ carries, published as one (.qpipe.job.executions).
/ .
/ Named `executions` and not `fills` because `fills` is a q builtin - the
/ forward-fill verb - and a table by that name on the plant would shadow it
/ in every process that holds the table, the RDB and the HDB included.
/ .
/ Three tables carry the same fact in three shapes. `trades` is the FX fill -
/ time, sym, side, price, size, pip_factor - `crypto_trades` is
/ cryptorust's - the same five plus venue, fee, fee_ccy and
/ fill_id - and `orders` is the desk's order flow, whose FILLED rows
/ are fills with a book and a product. A position book does not care which
/ market a fill came from, and until this file existed it had to: posbook
/ subscribed to one and crypto_posbook to the other, running one transform
/ two ways, and fxpositions1 read `orders` on its own (#885).
/ .
/ THE CANONICAL EXECUTION. The columns every fill has, and the columns a market
/ may have that the others get as nulls:
/ .
/   source_time  when the source stamped it. NOT `time`: the plant stamps
/                that on the way out, so a normalized fill has two
/                timestamps - when it happened, and when it was normalized
/                - and conflating them would make every FX fill look like
/                it printed the instant it was reshaped.
/   sym          the instrument, as its own market spells it
/   venue        `fx for the FX feed, the exchange for crypto
/   side         +1 buy / -1 sell, the convention every fill table here has
/   size         base units
/   price        the fill price, in quote units
/   fee          what the venue charged, in fee_ccy. Zero for FX, whose
/                feed prices the spread into the fill instead.
/   fee_ccy      null where there is no fee
/   fill_id      the venue's own id (a string, #3010) where there is one, empty otherwise; an
/                order's id for a filled order
/   book         the desk book a fill is booked to, null where the source
/                has none - only `orders` carries it
/   product      likewise: spot, forward, ... for a desk fill
/   clock        whose clock source_time is (#1925): `venue or `receipt. The FX
/                trades and the orders stamp `receipt: neither feed carries a
/                venue timestamp, so source_time is the plant's own `time` on
/                arrival. crypto_trades stamps `venue when the recorder sent
/                the venue's fill time (#1936) and `receipt, from `time`, when
/                that is null. A source that carries one (a vendor's deal
/                tape, fx_source_adapters.q) stamps `venue. The core refuses
/                to score a fill against a reference on the other clock.
/ .
/ Nothing is DROPPED that a downstream job reads: pip_factor is not here
/ because nothing downstream of a fill reads it - .qf.exec's markout family
/ takes it off `trades` directly, and stays subscribed there.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.

\d .

/ Where rows go. A stub until .qetl.job.stream.wire points it at a tickerplant
/ (the runner) or at a recorder (a test).
.qpipe.job.executions.publish:.qetl.job.stream.unwired `executions;

/ The canonical output. No `time`: the plant stamps it.
.qpipe.job.executions.executions:.qetl.plant.published `executions

/ What each mapping reads - the source table as the plant delivers it.
.qpipe.job.executions.trades:.qetl.plant.shape `trades
.qpipe.job.executions.crypto_trades:.qetl.plant.shape `crypto_trades
.qpipe.job.executions.orders:.qetl.plant.shape `orders

/ The status that makes an order a fill. One value, named once: an order
/ cancelled or rejected never traded, and netting one into a position is
/ wrong in a way that looks like nothing until someone reconciles.
.qpipe.job.executions.filled_status:`filled

/ The venue an FX fill is attributed to. The demo's FX feed is one venue,
/ and naming it is what lets a downstream group by venue without a null
/ standing in for "the FX one".
.qpipe.job.executions.fx_venue:`fx

/ An FX fill as a canonical execution: the venue is fixed, there is no fee;
/ the id is the feed's own (#1080), null for a fill from before the column.
/ trades has only the plant's `time`, so the clock is `receipt.
/ @param batch a trades batch
/ @return canonical executions
.qpipe.job.executions.from_trades:{[batch]
    select source_time:time, sym, venue:.qpipe.job.executions.fx_venue, side, size, price,
        fee:0f, fee_ccy:`, fill_id, book:`, product:`, clock:`receipt from batch}

/ A crypto fill as a canonical execution: a rename, because the recorder's shape
/ is already the canonical one with different spellings, and a clock choice per
/ row (#1936).
/ .
/ A fill that carries the VENUE's own time (the recorder sends it as source_time)
/ keeps it, on the `venue clock: it is then comparable with crypto_book's venue
/ stamps, and the markout contract (#1923) will score it against them. A fill
/ whose source_time is null - a row from before the column existed or from a
/ recorder that predates it, or a venue that gave no time - falls back to the
/ plant's `time` on the `receipt clock: the feed is polled, so that is when the
/ stack received the fill, and it may trail the trade by the poll interval. The
/ markout core refuses to score a receipt-clock fill against venue-clock books
/ rather than guess; the clock column is what makes the refusal possible.
/ @param batch a crypto_trades batch
/ @return canonical executions
/ @eg count .qpipe.job.executions.from_crypto_trades[0#.qpipe.job.executions.crypto_trades]  ->  0
.qpipe.job.executions.from_crypto_trades:{[batch]
    / fill and index rather than ?[b;x;y], which gives () on an empty batch on PeachQ
    select source_time:time^source_time, sym, venue, side, size, price,
        fee, fee_ccy, fill_id, book:`, product:`,
        clock:(`venue`receipt) "j"$null source_time from batch}

/ A filled order as a canonical execution, booked to its book and product.
/ The orders feed is the FX desk's, so its venue is the FX one; the order's
/ id is the fill's. Every other status is dropped: it never traded. orders has
/ only the plant's `time`, so the clock is `receipt.
/ @param batch an orders batch, any statuses
/ @return canonical executions, filled orders only
.qpipe.job.executions.from_orders:{[batch]
    fs:.qpipe.job.executions.filled_status;
    select source_time:time, sym, venue:.qpipe.job.executions.fx_venue, side, size, price,
        fee:0f, fee_ccy:`, fill_id:.qetl.coerce.id_text each order_id, book, product, clock:`receipt from batch where order_status=fs}

/ The rows executions is about to publish, held to the clock rule (#1925):
/ every row says whose clock its source_time is. A row that does not is a
/ mapping that forgot to stamp it, and throwing withholds the whole batch
/ (.qetl.job.stream.checked) rather than publishing a fill the core could
/ score against the wrong clock.
/ .
/ And a fill with a null sym or venue fails by row (`malformed_fill, #3388):
/ published, posbook and fx_positions booked a position and P&L under sym `,
/ which market_data's own check refuses for a book. So does a fill whose price or
/ size is not positive and finite or whose side is not +1 or -1: the deal tape's
/ adapter (fx_source_adapters.from_deal_tape) refuses exactly these. Under on_fail
/ `drop only that row is withheld, so the batch's good fills still reach the books.
/ @param rows executions rows
/ @return failures: check, status, detail, and `row`, the index in rows
/ @throws error when any row's clock is null or neither
/ @eg count .qpipe.job.executions.check[0#.qpipe.job.executions.executions]  ->  0
.qpipe.job.executions.check:{[rows]
    .qetl.plant.require_clock[`executions;rows];
    if[0=count rows; :.qetl.job.bounded.no_failures[]];
    ok:{[x] (x>0) & x<0w};
    wrong:(null rows`sym;null rows`venue;not ok rows`price;not ok rows`size;not 1=abs rows`side);
    says:("the sym is null";"the venue is null";"the price is not positive and finite";"the size is not positive and finite";"the side is not +1 or -1");
    bad:where any wrong;
    ([] check:count[bad]#`malformed_fill; status:count[bad]#`malformed; detail:{[says;b] "; " sv says where b}[says] each flip wrong[;bad]; row:bad)}

\d .

.qetl.transform.define[`executions_from_trades;`inputs`output`fn`examples!(
    (enlist `trades)!enlist .qpipe.job.executions.trades;
    .qpipe.job.executions.executions;
    .qpipe.job.executions.from_trades;
    enlist `inputs`expected!(
        (enlist `trades)!enlist ([] time:2026.09.17D10:00:00 2026.09.17D10:00:01;
            sym:`EURUSD`USDJPY; side:1 -1; price:1.085 149.5; size:1e6 5e5;
            pip_factor:.qf.px.pip_factor `EURUSD`USDJPY; fill_id:("fx1";"fx2"));
        ([] source_time:2026.09.17D10:00:00 2026.09.17D10:00:01; sym:`EURUSD`USDJPY;
            venue:`fx`fx; side:1 -1; size:1e6 5e5; price:1.085 149.5; fee:0 0f;
            fee_ccy:``; fill_id:("fx1";"fx2"); book:``; product:``; clock:`receipt`receipt)))];

.qetl.transform.define[`executions_from_crypto_trades;`inputs`output`fn`examples!(
    (enlist `crypto_trades)!enlist .qpipe.job.executions.crypto_trades;
    .qpipe.job.executions.executions;
    .qpipe.job.executions.from_crypto_trades;
    enlist `inputs`expected!(
        (enlist `crypto_trades)!enlist ([] time:2026.09.17D10:00:02 2026.09.17D10:00:03;
            source_time:2026.09.17D10:00:01.500 0Np;
            sym:2#`$"BTC-USDT"; venue:2#`binance_spot; side:-1 1;
            price:62000 62001f; size:0.25 0.5; fee:15.5 31f;
            fee_ccy:2#`USDT; fill_id:("binance_spot-1";"binance_spot-2"));
        ([] source_time:2026.09.17D10:00:01.500 2026.09.17D10:00:03; sym:2#`$"BTC-USDT";
            venue:2#`binance_spot; side:-1 1; size:0.25 0.5;
            price:62000 62001f; fee:15.5 31f; fee_ccy:2#`USDT;
            fill_id:("binance_spot-1";"binance_spot-2"); book:2#`; product:2#`;
            clock:`venue`receipt)))];

/ A cancelled order is dropped; the filled ones keep their book and product.
.qetl.transform.define[`executions_from_orders;`inputs`output`fn`examples!(
    (enlist `orders)!enlist .qpipe.job.executions.orders;
    .qpipe.job.executions.executions;
    .qpipe.job.executions.from_orders;
    enlist `inputs`expected!(
        (enlist `orders)!enlist ([] time:2026.09.17D10:00:00 2026.09.17D10:00:01 2026.09.17D10:00:02;
            order_id:1 2 3; sym:`EURUSD`EURUSD`USDJPY; book:`london`london`newyork;
            product:`spot`spot`fwd; side:1 -1 1; size:1e6 4e5 5e5; price:1.085 1.086 149.5;
            order_status:`filled`cancelled`filled);
        ([] source_time:2026.09.17D10:00:00 2026.09.17D10:00:02; sym:`EURUSD`USDJPY;
            venue:`fx`fx; side:1 1; size:1e6 5e5; price:1.085 149.5; fee:0 0f;
            fee_ccy:``; fill_id:(enlist "1";enlist "3"); book:`london`newyork; product:`spot`fwd; clock:`receipt`receipt)))];

/ on_fail `drop: a fill with a null sym or venue is withheld by row, the rest
/ published (#3388); a row with no clock still throws, which withholds the
/ whole batch under either choice.
.qetl.job.stream.normalize[`executions;`procname`output`input`start_with_all`note`check`on_fail!(
    `executions1;
    .qpipe.job.executions.executions;
    `trades`crypto_trades`orders!`executions_from_trades`executions_from_crypto_trades`executions_from_orders;
    1b;
    "every fill as one tape: trades, crypto_trades and filled orders -> executions";
    .qpipe.job.executions.check;
    `drop)];
