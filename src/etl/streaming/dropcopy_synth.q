/ dropcopy_synth.q - a synthetic crypto drop copy, priced off crypto_book (.qpipe.job.dropcopy_synth, #3091).
/ .
/ A FIXTURE AND DEMO SOURCE. It stands in for a venue's drop-copy session so the rest of the
/ pipeline - the decoder, order_events, the child-order lifecycle - runs end to end with no
/ venue and no secrets, and so a test has orders whose every event it knows in advance. Nothing
/ here is a model of execution: a limit is the touch, a fill happens at it, a fee is a flat rate.
/ .
/ WHAT IT DOES. Every `every`-th book update of a (venue, sym) opens a PARENT order (the sides
/ alternate, the quantity cycles 0.4 to 0.7). The parent is sliced into four CHILD orders, sent
/ 250 ms apart at the touch of that update (a buy at the ask, a sell at the bid). Each child
/ takes one of five courses, by (parent number + child number) modulo five:
/ .
/   fill            new, partial fill (40%), fill (the rest)
/   partial_cancel  new, partial fill (50%), cancel
/   replace         new, replace (a new ClOrdID, the limit moved one tick), fill under the new id
/   reject          one rejected report, with the venue's reason
/   cancel          new, cancel with nothing filled
/ .
/ so every state the lifecycle table has to handle appears in a run of five children.
/ .
/ EVERY REPORT IS A FIX MESSAGE, written by the same dialect the decoder reads (.qetl.fix.encode),
/ and published onto kafka_message under the topic uqf.dropcopy.synthetic: the offset counts
/ messages, the broker time is the report's SendingTime. The decoder (dropcopy_decoder1) then reads
/ it exactly as it reads a venue's. Nothing is published to order_events from here: a fixture that
/ skipped the parser would test nothing.
/ .
/ THE FILLS RECONCILE WITH crypto_trades. A fill's ExecID is what the recorder's
/ `crypto_trades.fill_id` would hold for it, and `fills` writes them in that table's shape
/ (same side, price, size, fee), so a reconciliation joins the two on that id. Nothing here publishes
/ crypto_trades: the recorder owns that table, and a second writer would double every fill.
/ .
/ DETERMINISTIC. The same book rows give the same messages: no clock, no random number. A restart
/ starts its counters again, so a restarted process repeats offsets; the decoder reads that as
/ a restarted partition (the broker time is newer), as it would a recreated topic. It would repeat
/ the parents' numbers too, and with them every ClOrdID and ExecID - which the lifecycle reads as
/ reports of orders that already ended, dropping every order after a restart. So the ids of a run
/ carry its SESSION: the instant of the run's first parent, in milliseconds, which a run started
/ later cannot share and a run fed the same book rows again repeats.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.
/ `time` is not published - .u.upd stamps its own (invariant 1).

\d .

/ Where rows go. A stub until .qetl.job.stream.wire points it at the tickerplant (the runner) or a recorder (a test).
.qpipe.job.dropcopy_synth.publish:.qetl.job.stream.unwired `dropcopy_synth;

/ The topic the messages are published under: one of the decoder's.
.qpipe.job.dropcopy_synth.topic:`uqf.dropcopy.synthetic

/ Book updates of one (venue, sym) between two parents.
.qpipe.job.dropcopy_synth.every:50

/ Child orders a parent is sliced into.
.qpipe.job.dropcopy_synth.children:4

/ The price step a replace moves a limit by.
.qpipe.job.dropcopy_synth.tick_size:0.5

/ A fee as a fraction of a fill's notional, paid in the fee currency.
.qpipe.job.dropcopy_synth.fee_rate:0.001

/ The courses a child can take, in the order the cycle visits them.
.qpipe.job.dropcopy_synth.kinds:`fill`partial_cancel`replace`reject`cancel

/ Book updates seen so far, by venue and sym; parents opened; messages published; the run's session ("" until its
/ first parent). Reset by a restart.
.qpipe.job.dropcopy_synth.ticks:(`symbol$())!`long$()
.qpipe.job.dropcopy_synth.parents:0
.qpipe.job.dropcopy_synth.offset:0
.qpipe.job.dropcopy_synth.session:""

/ The session a run whose first parent is sent at `t` gives its ids: S, the instant in milliseconds, and a dot.
/ @param t the instant of the run's first parent
/ @return a string
/ @eg .qpipe.job.dropcopy_synth.session_of 2026.10.09D10:00:00  ->  "S844855200000."
.qpipe.job.dropcopy_synth.session_of:{[t] "S",string[(`long$t) div 1000000],"."}

/ Reports with their ids in a session: the session before every order id, ClOrdID, OrigClOrdID, ExecID and parent id.
/ @param session a session, as session_of gives it
/ @param ev reports, as parent gives them
/ @return ev, the ids prefixed
/ @eg first (.qpipe.job.dropcopy_synth.in_session["S1.";.qpipe.job.dropcopy_synth.parent[`xsim;`BTC;2026.10.01D10:00:00;62000f;62001f;0]])`cl_ord_id  ->  "S1.C0-0"
.qpipe.job.dropcopy_synth.in_session:{[session;ev]
    pre:{[s;x] $[count x; s,x; x]}[session] each;
    update order_id:pre order_id, cl_ord_id:pre cl_ord_id, orig_cl_ord_id:pre orig_cl_ord_id, exec_id:pre exec_id, parent_id:pre parent_id from ev}

/ Private: a number as text, zero padded.
/ @private
.qpipe.job.dropcopy_synth.pad:{[w;n] (neg w)#(w#"0"),string n}

/ Private: one report of a child, from its context and a script step.
/ @param c the child's context: t, venue, sym, side, qty, order_id, parent_id
/ @param s the step: ms offset, exec number, exec type, ord status, ClOrdID, OrigClOrdID, last qty, cum qty, limit, leaves, text
/ @return a dict of order_events' payload columns
/ @private
.qpipe.job.dropcopy_synth.event:{[c;s]
    t:c[`t]+`timespan$(1000000*s 0);
    lastq:s 6;
    px:s 8;
    filled:lastq>0;
    / the fee is lastq*px*rate, an amount of the quote currency: fee_ccy is the sym's quote (USDC for BTC-USDC, BTC
    / for ETH-BTC), as crypto_mock charges it - it was USDT whatever the sym (#3401)
    `source_time`sending_time`venue`sym`order_id`cl_ord_id`orig_cl_ord_id`parent_id`exec_id`exec_type`ord_status`side`order_qty`price`last_qty`last_px`cum_qty`leaves_qty`avg_px`fee`fee_ccy`text!(
        t;t+0D00:00:00.001;c`venue;c`sym;c`order_id;s 4;s 5;c`parent_id;
        c[`order_id],"-",string s 1;s 2;s 3;c`side;c`qty;px;
        lastq;$[filled; px; 0n];s 7;s 9;$[0<s 7; px; 0f];
        $[filled; lastq*px*.qpipe.job.dropcopy_synth.fee_rate; 0n];$[filled; `$last "-" vs string c`sym; `];s 10)}

/ Private: the steps of one child's course.
/ @param c the child's context
/ @param kind one of .qpipe.job.dropcopy_synth.kinds
/ @return a list of steps
/ @private
.qpipe.job.dropcopy_synth.script:{[c;kind]
    q:c`qty;
    p:c`px;
    cl:c`cl_ord_id;
    r:cl,"R";
    moved:p+(c[`side]*.qpipe.job.dropcopy_synth.tick_size);
    new:(0;1;`new;`new;cl;"";0n;0f;p;q;"");
    if[kind=`fill; :(new;(50;2;`partial_fill;`partially_filled;cl;"";0.4*q;0.4*q;p;0.6*q;"");(120;3;`fill;`filled;cl;"";0.6*q;q;p;0f;""))];
    if[kind=`partial_cancel; :(new;(50;2;`partial_fill;`partially_filled;cl;"";0.5*q;0.5*q;p;0.5*q;"");(200;3;`canceled;`canceled;cl;"";0n;0.5*q;p;0f;""))];
    if[kind=`replace; :(new;(30;2;`replaced;`replaced;r;cl;0n;0f;moved;q;"");(90;3;`fill;`filled;r;"";q;q;moved;0f;""))];
    if[kind=`reject; :enlist (0;1;`rejected;`rejected;cl;"";0n;0f;p;0f;"price outside the band")];
    (new;(80;2;`canceled;`canceled;cl;"";0n;0f;p;0f;""))}

/ One parent order's reports: the parent sliced into children, each on its course.
/ .
/ Pure and deterministic: the same arguments give the same reports.
/ @param venue the venue
/ @param sym the instrument
/ @param t the instant the course ends: its last report's SendingTime. The reports are published at once, so a course
/ STARTING at t would carry its children's later reports, and their SendingTime (the envelope's broker_time), up to a
/ second in the future of their publication, and order_latency would count most of the demo's latencies negative
/ @param bid the best bid
/ @param ask the best ask
/ @param n the parent's number, from 0; it picks the side, the quantity and where each child's course starts
/ @return a table of order_events' payload columns, in the order the venue sent them
/ @eg count .qpipe.job.dropcopy_synth.parent[`xsim;`BTC;2026.10.01D10:00:00;62000f;62001f;0]  ->  10
.qpipe.job.dropcopy_synth.parent:{[venue;sym;t;bid;ask;n]
    side:$[0=n mod 2; 1j; -1j];
    k:.qpipe.job.dropcopy_synth.children;
    qty:(0.4+(0.1*n mod 4))%k;
    pid:"P",.qpipe.job.dropcopy_synth.pad[8;n];
    base:`venue`sym`t`side`qty`px`parent_id`n!(venue;sym;t;side;qty;$[side>0; ask; bid];pid;n);
    one:{[base;j]
        c:`t`venue`sym`side`qty`px`parent_id`order_id`cl_ord_id!(base[`t]+`timespan$(250000000*j);base`venue;base`sym;base`side;base`qty;base`px;base`parent_id;
            "V",string[base`n],"-",string j;"C",string[base`n],"-",string j);
        kind:.qpipe.job.dropcopy_synth.kinds (base[`n]+j) mod count .qpipe.job.dropcopy_synth.kinds;
        (,/) enlist each .qpipe.job.dropcopy_synth.event[c] each .qpipe.job.dropcopy_synth.script[c;kind]}[base];
    ev:(,/) one each til k;
    late:(max ev`sending_time)-t;
    `source_time xasc update source_time:source_time-late, sending_time:sending_time-late from ev}

/ The reports as FIX messages, one per row.
/ @param ev reports, as parent gives them
/ @return a list of strings
/ @eg first .qpipe.job.dropcopy_synth.messages .qpipe.job.dropcopy_synth.parent[`xsim;`BTC;2026.10.01D10:00:00;62000f;62001f;0]
.qpipe.job.dropcopy_synth.messages:{[ev]
    {[r] .qetl.fix.encode[`fix;"|";r]} each ev}

/ The reports' fills in crypto_trades' shape: what the recorder would hold for the same executions.
/ @param ev reports, as parent gives them
/ @return crypto_trades' columns, less the plant's `time`; one row per fill, its fill_id the report's ExecID
/ @eg count .qpipe.job.dropcopy_synth.fills .qpipe.job.dropcopy_synth.parent[`xsim;`BTC;2026.10.01D10:00:00;62000f;62001f;0]  ->  4
.qpipe.job.dropcopy_synth.fills:{[ev]
    select source_time, sym, venue, side, price:last_px, size:last_qty, fee, fee_ccy, fill_id:exec_id
        from ev where exec_type in `partial_fill`fill`trade}

/ The kafka_message rows for reports: the topic, a running offset, the SendingTime as the broker's, the message.
/ @param ev reports, as parent gives them
/ @param first_offset the offset of the first report
/ @return rows of kafka_message, less `time`
/ @eg count .qpipe.job.dropcopy_synth.envelope[.qpipe.job.dropcopy_synth.parent[`xsim;`BTC;2026.10.01D10:00:00;62000f;62001f;0];0]  ->  10
.qpipe.job.dropcopy_synth.envelope:{[ev;first_offset]
    n:count ev;
    ([] topic:n#.qpipe.job.dropcopy_synth.topic; partition:n#0j; offset:first_offset+til n; msg_key:n#enlist "";
        broker_time:ev`sending_time; payload:.qpipe.job.dropcopy_synth.messages ev)}

/ Private: one book update. Opens a parent when this (venue, sym) is due one, and counts the update.
/ The orders are stamped at the book's venue time, or - for a book with none, which is every book the
/ crypto recorder writes - at its receipt time: a report with no TransactTime (60) is refused by the
/ decoder as `missing_required`, so a synthetic one must always carry one. The course is published at
/ once, so parent stamps it to END at that instant.
/ @param r a book row: venue, sym, source_time, bid_prices, ask_prices, and time
/ @return the reports it opened, or an empty table
/ @private
.qpipe.job.dropcopy_synth.step:{[r]
    slot:`$string[r`venue],"|",string r`sym;
    seen:0^.qpipe.job.dropcopy_synth.ticks slot;
    .qpipe.job.dropcopy_synth.ticks[slot]:seen+1;
    due:(0=seen mod .qpipe.job.dropcopy_synth.every) and (0<count r`bid_prices) and 0<count r`ask_prices;
    if[not due; :()];
    n:.qpipe.job.dropcopy_synth.parents;
    .qpipe.job.dropcopy_synth.parents:n+1;
    at:$[not null r`source_time; r`source_time; `time in key r; r`time; r`source_time];
    if[0=count .qpipe.job.dropcopy_synth.session; .qpipe.job.dropcopy_synth.session:.qpipe.job.dropcopy_synth.session_of at];
    .qpipe.job.dropcopy_synth.in_session[.qpipe.job.dropcopy_synth.session;.qpipe.job.dropcopy_synth.parent[r`venue;r`sym;at;first r`bid_prices;first r`ask_prices;n]]}

/ Handle a batch of book updates: open the parents due, publish their reports as kafka_message.
/ @param t the table the batch arrived on (crypto_book)
/ @param x the book rows
/ @return nothing
.qpipe.job.dropcopy_synth.on_batch:{[t;x]
    if[(0=count x) or not t=`crypto_book; :()];
    got:.qpipe.job.dropcopy_synth.step each x;
    ev:(,/) got where 0<count each got;
    if[0=count ev; :()];
    env:.qpipe.job.dropcopy_synth.envelope[ev;.qpipe.job.dropcopy_synth.offset];
    .qpipe.job.dropcopy_synth.publish[`kafka_message;env];
    .qpipe.job.dropcopy_synth.offset:.qpipe.job.dropcopy_synth.offset+count env;
    }

\d .

/ The process registry is read from this declaration: `procname` is the
/ process that runs it, and `start_with_all` whether `uqs start all` starts it
/ (absent: on demand, until the connection budget has room).
.qetl.job.stream.define[`dropcopy_synth;`procname`subscribe_to`outputs`on_batch`note`state`ephemeral!(
    `dropcopy_synth1;
    enlist `crypto_book;
    enlist `kafka_message;
    .qpipe.job.dropcopy_synth.on_batch;
    "a synthetic crypto drop copy: parent orders sliced into children, priced off crypto_book, each child filled, part-filled and canceled, replaced or rejected, written as FIX ExecutionReports onto kafka_message (topic uqf.dropcopy.synthetic) for dropcopy_decoder1. A fixture and demo source; not started with the stack, as it needs the book and the decoder beside it";
    `ticks`parents`offset`session;
    "the counters only number a demo's parents and messages; a restart starts them again, and the decoder reads the repeated offsets as a restarted partition; the session it starts with keeps its ids apart from the run before")];
