/ exec_bars.q - the time-bar aggregation of fills, shared by the live job and its backfill twin (#946).
/ .
/ exec_bars (streaming, a bars job) and hdb_exec_bars_backfill (bounded) both
/ write exec_bar under one key, (sym;bar_start), and a backfill REPLACES the
/ live job's rows. So they aggregate with this one function, and cut windows
/ with the one `width`, here.

\d .

/ The bar width. The live job declares it and the twin cuts by it; a backfill
/ window should start on a multiple of it, or its first and last bars are partial.
.qpipe.transform.exec_bars.width:0D00:01:00

/ How long after a window's end a fill may arrive and still amend its bar.
.qpipe.transform.exec_bars.lateness:0D00:00:05

/ One bar per sym per window: open and close are the first and last fill by
/ source_time (not arrival order), vwap is size-weighted, volume the summed size.
/ Fills tied on source_time are ordered by price, then size - an arbitrary but
/ fixed rule, so open and close do not depend on delivery order (#3199).
/ A window with no fills has no row.
/ .
/ A fill with a price or size that is null, not positive or infinite is not a
/ trade a bar can be built from (#2880, #3199; the rule is .qf.mkt.level_ok): a
/ negative size weighted the vwap outside the bar's range, a null size still set
/ its high, zero-size fills alone made a zero-volume bar the twin's check
/ refuses, and an infinite or negative price made a bar no market traded at.
/ fx_positions and posbook drop the null and negative ones too (#2565); a
/ zero-size fill moves no position. Such a fill is dropped here, in the one
/ aggregation the live job and its twin share, and said out loud.
/ .
/ A REDELIVERED fill counts once (#3199): where the rows carry venue and
/ fill_id, a row repeating the (venue; sym; fill_id) of an earlier row is the
/ same fill delivered again (.qf.port.fill_identity, the identity posbook and
/ fx_positions count a fill by) and is dropped. Another symbol's fill with the
/ same id is a fill of its own: a venue numbers its fills per symbol (#3312). A redelivery carries its fill's
/ source_time, so it falls in the same window. A fill with an empty fill_id
/ has no identity and is never a repeat.
/ @param x fills carrying source_time, sym, size, price and bar_start, and venue and fill_id where the fills have them
/ @return the bars, in exec_bar's columns without time
/ @eg count .qpipe.transform.exec_bars.bars ([] source_time:2#2026.10.09D10:00:05; sym:2#`EURUSD; size:1 2f; price:1.1 1.2; bar_start:2#2026.10.09D10:00:00)  ->  1
/ @eg count .qpipe.transform.exec_bars.bars ([] source_time:2#2026.10.09D10:00:05; sym:2#`EURUSD; size:0 -1f; price:1.1 1.2; bar_start:2#2026.10.09D10:00:00)  ->  0
/ @eg exec trades from .qpipe.transform.exec_bars.bars ([] source_time:2#2026.10.09D10:00:05; sym:2#`EURUSD; venue:2#`fx; fill_id:2#enlist "7"; size:1 1f; price:1.1 1.1; bar_start:2#2026.10.09D10:00:00)  ->  enlist 1
.qpipe.transform.exec_bars.bars:{[x]
    shape:.qetl.plant.published `exec_bar;
    bad:not .qf.mkt.level_ok[x`price;x`size];
    if[any bad;
        .qetl.log.ch.warn[`transform;"dropped fills with a price or size that is null, not positive or infinite - they cannot be barred";
            (enlist[`transform]!enlist `exec_bars),enlist[`fills]!enlist `long$sum bad];
        x:x where not bad];
    x:.qpipe.transform.exec_bars.first_deliveries x;
    if[0=count x; :shape];
    x:`source_time`price`size xasc x;
    b:0!select open:first price, high:max price, low:min price, close:last price,
        volume:sum `float$size, vwap:size wavg price, trades:count i by sym, bar_start from x;
    (cols shape) xcols b}

/ Private: the fills that are not a redelivery of an earlier row's (venue;
/ sym; fill_id), said out loud; rows without venue and fill_id, or with an
/ empty fill_id, are all kept.
/ @private
.qpipe.transform.exec_bars.first_deliveries:{[x]
    if[not all .qf.port.fill_identity in cols x; :x];
    repeat:.qf.port.redelivered[x;.qf.port.fill_identity];
    if[any repeat;
        .qetl.log.ch.warn[`transform;"dropped redelivered fills - a (venue; sym; fill_id) already in the batch counts once";
            (enlist[`transform]!enlist `exec_bars),enlist[`fills]!enlist `long$sum repeat]];
    x where not repeat}

\d .
