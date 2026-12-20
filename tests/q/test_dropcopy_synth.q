/ test_dropcopy_synth.q - the synthetic crypto drop copy (.qt.qpipe.job.dropcopy_synth, #3091).
/ .
/ A fixture is only worth having if its answers are KNOWN. So these cases hold the source to what it
/ promises: every course a child can take is there and in the order the lifecycle expects, the
/ limits are the book's touch, the same book gives the same messages, and the fills are the ones
/ crypto_trades would hold for the same executions - same id, side, price, size and fee - so the two
/ reconcile.

.qt.qpipe.job.dropcopy_synth.afterNamespace_restore:{[] .qt.fixture.dropcopy.restore[];}

/ The reports of parent n at the 10:00 touch of 62000 / 62001.
.qt.qpipe.job.dropcopy_synth.parent:{[n] .qpipe.job.dropcopy_synth.parent[`xsim;`BTC;2026.10.09D10:00:00;62000f;62001f;n]}

/ An order's exec types, in order.
.qt.qpipe.job.dropcopy_synth.course:{[ev;oid] exec exec_type from ev where order_id~\:oid}

.qt.qpipe.job.dropcopy_synth.test_the_same_inputs_give_the_same_reports:{[t]
    .qunit.assertEquals[.qt.qpipe.job.dropcopy_synth.parent 3;.qt.qpipe.job.dropcopy_synth.parent 3;"no clock and no random number"];
    .qunit.assertEquals[.qt.fixture.dropcopy.messages 4;.qt.fixture.dropcopy.messages 4;"and so the same messages for the same book"]};

.qt.qpipe.job.dropcopy_synth.test_each_child_takes_one_of_the_five_courses:{[t]
    ev:.qt.qpipe.job.dropcopy_synth.parent 0;
    c:{[ev;j] .qt.qpipe.job.dropcopy_synth.course[ev;"V0-",string j]}[ev] each til 4;
    .qunit.assertEquals[c 0;`new`partial_fill`fill;"fill: new, part fill, fill"];
    .qunit.assertEquals[c 1;`new`partial_fill`canceled;"partial_cancel: new, part fill, cancel"];
    .qunit.assertEquals[c 2;`new`replaced`fill;"replace: new, replace, fill"];
    .qunit.assertEquals[c 3;enlist `rejected;"reject: the one report"];
    d:{[ev;j] .qt.qpipe.job.dropcopy_synth.course[ev;"V1-",string j]}[.qt.qpipe.job.dropcopy_synth.parent 1] each til 4;
    .qunit.assertEquals[d 3;`new`canceled;"cancel: new, cancel with nothing filled"]};

.qt.qpipe.job.dropcopy_synth.test_a_replace_names_the_order_it_replaces:{[t]
    ev:.qt.qpipe.job.dropcopy_synth.parent 0;
    r:select from ev where exec_type=`replaced;
    .qunit.assertEquals[(r`cl_ord_id;r`orig_cl_ord_id);(enlist "C0-2R";enlist "C0-2");"a new ClOrdID, the old one in OrigClOrdID"];
    .qunit.assertEquals[r`price;enlist 62001.5;"the limit moved one tick against the side"];
    f:select from ev where order_id~\:"V0-2", exec_type=`fill;
    .qunit.assertEquals[f`cl_ord_id;enlist "C0-2R";"the fill is under the new ClOrdID"]};

.qt.qpipe.job.dropcopy_synth.test_the_limits_are_the_books_touch:{[t]
    buy:.qt.qpipe.job.dropcopy_synth.parent 0;
    sell:.qt.qpipe.job.dropcopy_synth.parent 1;
    .qunit.assertEquals[(first buy`side;first buy`price);(1j;62001f);"a buy is limited at the ask"];
    .qunit.assertEquals[(first sell`side;first sell`price);(-1j;62000f);"a sell at the bid"]};

.qt.qpipe.job.dropcopy_synth.test_the_children_add_up_to_the_parent:{[t]
    ev:.qt.qpipe.job.dropcopy_synth.parent 1;
    firsts:0!select first order_qty by order_id from ev;
    .qunit.assertTrue[.qt.support.approx[1e-12;sum firsts`order_qty;0.5];"four children of a parent of 0.5"];
    .qunit.assertEquals[distinct ev`parent_id;enlist "P00000001";"all linked to their parent"]};

.qt.qpipe.job.dropcopy_synth.test_fills_are_what_crypto_trades_would_hold:{[t]
    ev:.qt.qpipe.job.dropcopy_synth.parent 0;
    f:.qpipe.job.dropcopy_synth.fills ev;
    shape:.qetl.plant.published `crypto_trades;
    .qunit.assertEquals[cols f;cols shape;"crypto_trades' columns, in its order"];
    typed:(cols shape) except `fill_id;
    .qunit.assertEquals[(exec c!t from meta f) typed;(exec c!t from meta shape) typed;"and its types (the id is a string, declared nested in the plant)"];
    done:select from ev where exec_type in `partial_fill`fill;
    .qunit.assertEquals[f`fill_id;done`exec_id;"the fill id is the ExecID"];
    .qunit.assertEquals[(f`price;f`size;f`side;f`fee_ccy);(done`last_px;done`last_qty;done`side;done`fee_ccy);"price, size, side and fee currency are the report's"];
    .qunit.assertEquals[count distinct f`fill_id;count f;"no fill id is used twice"]};

.qt.qpipe.job.dropcopy_synth.test_a_parent_opens_every_nth_update_of_a_venue_and_sym:{[t]
    .qt.fixture.dropcopy.ready `dropcopy_synth;
    .qpipe.job.dropcopy_synth.on_batch[`crypto_book;.qt.fixture.dropcopy.book 101];
    m:.qt.fixture.dropcopy.rows_of `kafka_message;
    .qunit.assertEquals[.qpipe.job.dropcopy_synth.parents;3;"updates 0, 50 and 100 of 101 open a parent each"];
    .qunit.assertEquals[count m;sum count each (.qt.qpipe.job.dropcopy_synth.parent each 0 1 2);"and each parent's reports are the messages"]};

.qt.qpipe.job.dropcopy_synth.test_the_messages_are_published_as_kafka_records:{[t]
    m:.qt.fixture.dropcopy.messages 2;
    .qunit.assertEquals[distinct m`topic;enlist `uqf.dropcopy.synthetic;"under the synthetic topic"];
    .qunit.assertEquals[m`offset;til count m;"a running offset from 0: a lost message is a gap"];
    .qunit.assertEquals[distinct m`partition;enlist 0j;"one partition"];
    .qunit.assertTrue[all {.qetl.fix.parse[x]; 1b} each m`payload;"each payload is a FIX message whose length and checksum hold"];
    .qunit.assertEquals[cols m;`topic`partition`offset`msg_key`broker_time`payload`time;"kafka_message's columns, `time` the plant's"]};

.qt.qpipe.job.dropcopy_synth.test_offsets_continue_across_batches_and_an_empty_batch_publishes_nothing:{[t]
    .qt.fixture.dropcopy.ready `dropcopy_synth;
    was:.qpipe.job.dropcopy_synth.every;
    .qpipe.job.dropcopy_synth.every:1;
    .qpipe.job.dropcopy_synth.on_batch[`crypto_book;.qt.fixture.dropcopy.book 1];
    .qpipe.job.dropcopy_synth.on_batch[`crypto_book;0#.qt.fixture.dropcopy.book 1];
    .qpipe.job.dropcopy_synth.on_batch[`crypto_book;.qt.fixture.dropcopy.book 1];
    .qpipe.job.dropcopy_synth.every:was;
    m:.qt.fixture.dropcopy.rows_of `kafka_message;
    .qunit.assertEquals[count .qt.fixture.dropcopy.published;2;"two batches published, the empty one none"];
    .qunit.assertEquals[m`offset;til count m;"one unbroken run of offsets"]};

.qt.qpipe.job.dropcopy_synth.test_an_update_with_no_touch_opens_no_parent:{[t]
    .qt.fixture.dropcopy.ready `dropcopy_synth;
    b:update bid_prices:enlist `float$(), ask_prices:enlist `float$() from 1#.qt.fixture.dropcopy.book 1;
    .qpipe.job.dropcopy_synth.on_batch[`crypto_book;b];
    .qunit.assertEquals[(.qpipe.job.dropcopy_synth.parents;count .qt.fixture.dropcopy.published);(0;0);"a book with no touch has nothing to price a limit off"]};

/ What tests/q/test_job_output_contracts.q drives: one book update, so a parent opens and its reports are published onto kafka_message, held to the plant's shape.
.qt.qpipe.job.dropcopy_synth.contract_driver:{[]
    .qetl.job.stream.reset `dropcopy_synth;
    .qpipe.job.dropcopy_synth.on_batch[`crypto_book;.qt.fixture.dropcopy.book 1];
    .qetl.job.stream.reset `dropcopy_synth}

/ Every book the crypto recorder writes has a null source_time. The reports must still carry a TransactTime (60) - the
/ book's receipt time - or the decoder refuses them all as missing_required, which is what a live stack did on real books.
.qt.qpipe.job.dropcopy_synth.test_books_without_a_venue_time_are_stamped_at_their_receipt:{[t]
    .qt.fixture.dropcopy.ready `dropcopy_synth;
    was:.qpipe.job.dropcopy_synth.every;
    .qpipe.job.dropcopy_synth.every:1;
    b:update source_time:0Np from .qt.fixture.dropcopy.book 3;
    r:@[{.qpipe.job.dropcopy_synth.on_batch[`crypto_book;x]; (1b;::)};b;{(0b;x)}];
    .qpipe.job.dropcopy_synth.every:was;
    .qunit.assertTrue[first r;"the batch is handled"];
    m:update time:broker_time+0D00:00:00.002 from .qt.fixture.dropcopy.rows_of `kafka_message;
    .qunit.assertTrue[0<count m;"reports are written"];
    d:.qt.fixture.dropcopy.decode m;
    .qunit.assertEquals[count d`dead;0;"none is refused by the decoder"];
    .qunit.assertEquals[count d`events;count m;"every report reaches order_events"];
    st:d[`events]`source_time;
    .qunit.assertFalse[any null st;"each carries a TransactTime"];
    .qunit.assertTrue[(max d[`events]`sending_time) in b`time;"the course ends at a book's receipt time"];
    .qunit.assertTrue[all m[`broker_time]<=max b`time;"and no report is sent after the book that published it (hunt 1220 streaming #4)"]};

/ A restart starts the counters again, so the run after it numbers its parents from 0 again (#3198). Its ids must still be
/ its own: the lifecycle reads a repeated ClOrdID as a report of an order that already ended, and would drop every order.
.qt.qpipe.job.dropcopy_synth.test_a_restarted_run_issues_ids_of_its_own:{[t]
    run:{[book]
        .qt.fixture.dropcopy.ready `dropcopy_synth;
        was:.qpipe.job.dropcopy_synth.every;
        .qpipe.job.dropcopy_synth.every:1;
        .qpipe.job.dropcopy_synth.on_batch[`crypto_book;book];
        .qpipe.job.dropcopy_synth.every:was;
        m:update time:broker_time+0D00:00:00.002 from .qt.fixture.dropcopy.rows_of `kafka_message;
        .qt.fixture.dropcopy.arrived (.qt.fixture.dropcopy.decode m)`events};
    before:run .qt.fixture.dropcopy.book 1;
    after:run update time:time+0D02, source_time:source_time+0D02 from .qt.fixture.dropcopy.book 1;
    .qunit.assertEquals[count (distinct before`cl_ord_id) inter distinct after`cl_ord_id;0;"no ClOrdID of the run before is issued again"];
    .qunit.assertEquals[count (distinct before`exec_id) inter distinct after`exec_id;0;"nor an ExecID"];
    r1:.qpipe.transform.order_lifecycle.apply[.qpipe.transform.order_lifecycle.fresh[];delete time from before];
    r2:.qpipe.transform.order_lifecycle.apply[r1`state;delete time from after];
    .qunit.assertEquals[(count r2`done;count r2`violations);(count r1`done;0);"the lifecycle ends the restarted run's orders as it ended the first run's"]};

/ #3401 ETLINST3-7: the fee is an amount of the quote currency, but fee_ccy was
/ USDT whatever the sym - a BTC-USDC fill's USDC and an ETH-BTC fill's BTC.
.qt.qpipe.job.dropcopy_synth.test_the_fee_currency_is_the_syms_quote_currency:{[t]
    ccy:{[s] exec distinct fee_ccy from .qpipe.job.dropcopy_synth.parent[`xsim;s;2026.10.09D10:00:00;62000f;62001f;3] where not null fee_ccy};
    .qunit.assertEquals[ccy `$"BTC-USDC";enlist `USDC;"USDC for BTC-USDC"];
    .qunit.assertEquals[ccy `$"ETH-BTC";enlist `BTC;"BTC for ETH-BTC"];
    .qunit.assertEquals[ccy `$"BTC-USDT";enlist `USDT;"and USDT for BTC-USDT"]};
