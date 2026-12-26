/ test_reference_price.q - the reference_price streaming job (.qt.qpipe.job.reference_price, #3009).
/ .
/ The job holds the books of each defined reference price in a buffer and, on its timer, produces what is final - the instants up to
/ `lateness` ago - through the same core the backfill runs (.qetl.refprice, held in tests/q/test_refprice.q). Held here: what the timer
/ publishes and what it holds back, that a restart's state is the job's own, and the table it publishes onto.

/ The clock the job reads, stood in for.
.qt.qpipe.job.reference_price.clock:2026.09.19D10:00:00.000000000

.qt.qpipe.job.reference_price.at:{[sec] 2026.09.19D10:00:00+"n"$1000000000*sec}

/ market_data rows for BTC: (venue; seconds from 10:00:00; bid; ask) a row, in the plant's shape.
.qt.qpipe.job.reference_price.books:{[rows]
    n:count rows;
    t:.qt.qpipe.job.reference_price.at each rows[;1];
    ([] time:t; sym:n#`BTC; venue:rows[;0]; market:n#`crypto; source_time:t;
        bid_prices:enlist each rows[;2]; bid_sizes:n#enlist 1f; ask_prices:enlist each rows[;3]; ask_sizes:n#enlist 1f;
        clock:n#`venue; bid:rows[;2]; ask:rows[;3]; rid:til n; two_sided_rid:til n)}

/ Take the definitions this suite made out of the registries, and give the job its own start and clock back.
.qt.qpipe.job.reference_price.forget:{[]
    names:key .qetl.refprice.defs;
    `.qetl.refprice.defs set (`symbol$())!();
    `.qetl.reference.policies set (key[.qetl.reference.policies] except `$"refprice.",/:string names)#.qetl.reference.policies;
    gone:key[.qetl.reference.variants] where string[key .qetl.reference.variants] like "refprice.*";
    `.qetl.reference.variants set (key[.qetl.reference.variants] except gone)#.qetl.reference.variants;}

.qt.qpipe.job.reference_price.setUp_fresh:{[]
    .qt.qpipe.job.reference_price.forget[];
    .qetl.job.stream.reset `reference_price;
    `.qpipe.job.reference_price.refused set (`symbol$())!();
    .qt.qetl.job.stream.reset[];
    `.qt.qpipe.job.reference_price.clock set .qt.qpipe.job.reference_price.at 0;
    `.qpipe.job.reference_price.now set {[] .qt.qpipe.job.reference_price.clock};
    }

.qt.qpipe.job.reference_price.tearDown_fresh:{[] .qt.qpipe.job.reference_price.forget[]; `.qpipe.job.reference_price.now set {[] .z.p};}

/ A definition of BTC: every book change of every venue is a row, from a book no older than ten seconds.
.qt.qpipe.job.reference_price.define:{[]
    .qetl.refprice.define[`live_ref;`sym`rules!(`BTC;([] days:enlist `all; from:enlist 00:00; to:enlist 24:00; venues:enlist `all;
        method:enlist `best_top; window:enlist 0D; every:enlist 0D; stale:enlist 0D00:00:10))]}

.qt.qpipe.job.reference_price.published:{[]
    / each publication is one cell, read by position: a column of ONE table reads back as something that looks like the table itself
    r:select rows from .qt.qetl.job.stream.published where tbl=`reference_price;
    t:.qetl.refprice.empty_rows[];
    k:0;
    while[k<count r; t,:first (r`rows) k; k+:1];
    t}

.qt.qpipe.job.reference_price.test_the_timer_publishes_what_is_final_and_holds_back_the_rest:{[t]
    .qt.qpipe.job.reference_price.define[];
    .qpipe.job.reference_price.on_batch[`market_data;.qt.qpipe.job.reference_price.books ((`x;1;100f;102f);(`y;3;101f;103f);(`x;12;99f;101f))];
    / 250ms after 10:00:10: the books through 10:00:10 are complete; the one at :12 is not final
    `.qt.qpipe.job.reference_price.clock set .qt.qpipe.job.reference_price.at 10.25;
    .qpipe.job.reference_price.on_timer[];
    p:.qt.qpipe.job.reference_price.published[];
    .qunit.assertEquals[p`source_time;.qt.qpipe.job.reference_price.at 1 3;"the two instants before 10:00:10"];
    .qunit.assertEquals[p`mid;101 101.5;"x alone at :01; at :03 the best bid across the venues (101) and the lowest ask (102)"];
    .qunit.assertEquals[(first p`definition;first p`rule);(`live_ref;`r1);"the definition and the rule that priced them"];
    .qunit.assertFalse[`time in cols p;"`time is the plant's: the job publishes none"];
    / a timer that finds nothing new publishes nothing
    n:count .qt.qetl.job.stream.published;
    .qpipe.job.reference_price.on_timer[];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;n;"and the instants are not produced twice"];
    `.qt.qpipe.job.reference_price.clock set .qt.qpipe.job.reference_price.at 20.25;
    .qpipe.job.reference_price.on_timer[];
    .qunit.assertEquals[(last .qt.qpipe.job.reference_price.published[])`source_time;.qt.qpipe.job.reference_price.at 12;"later, the book at :12 is final"]};

/ The first book a definition sees arrives a few milliseconds after the instant it is for; the job was running then, so that instant is its own.
/ A definition that refuses does not stop the ones after it: each is produced, and every refusal is named - once, until it changes.
.qt.qpipe.job.reference_price.test_one_definitions_refusal_does_not_stop_the_others:{[t]
    rule:([] days:enlist `all; from:enlist 00:00; to:enlist 24:00; venues:enlist `all; method:enlist `best_top; window:enlist 0D; every:enlist 0D; stale:enlist 0D00:00:10);
    .qetl.refprice.define[`bad_ref;`sym`rules!(`BTC;rule)];
    .qetl.refprice.define[`good_ref;`sym`clock`rules!(`BTC;`receipt;rule)];
    .qetl.refprice.define[`bad2_ref;`sym`rules!(`BTC;rule)];
    .qpipe.job.reference_price.on_batch[`market_data;update clock:`receipt from .qt.qpipe.job.reference_price.books ((`x;1;100f;102f);(`y;3;101f;103f))];
    `.qt.qpipe.job.reference_price.clock set .qt.qpipe.job.reference_price.at 10.25;
    failed:{[] 0^.qetl.stream_health.of[`reference_price]`failed}; n:failed[];
    .qpipe.job.reference_price.on_timer[];
    p:.qt.qpipe.job.reference_price.published[];
    .qunit.assertEquals[(distinct p`definition;p`source_time);(enlist `good_ref;.qt.qpipe.job.reference_price.at 1 3);"the definition between them is produced"];
    r:.qpipe.job.reference_price.refused;
    .qunit.assertEquals[asc key r;`bad2_ref`bad_ref;"every refused definition is named"];
    .qunit.assertTrue[all {0<count ss[x;"r1 found books of BTC on another clock"]} each value r;"with its refusal"];
    .qpipe.job.reference_price.on_timer[];
    .qunit.assertEquals[.qpipe.job.reference_price.refused;r;"and the same refusal is not new on the next tick"];
    .qunit.assertEquals[failed[]-n;2;"but each tick with one is a failure of the job's health"]};

/ A venue on the clock that goes quiet while another clock ticks is no refusal in a live definition: the clock has been seen.
.qt.qpipe.job.reference_price.test_a_quiet_clock_after_a_book_on_it_is_not_refused_live:{[t]
    .qt.qpipe.job.reference_price.define[];
    .qpipe.job.reference_price.on_batch[`market_data;.qt.qpipe.job.reference_price.books enlist (`x;1;100f;102f)];
    `.qt.qpipe.job.reference_price.clock set .qt.qpipe.job.reference_price.at 10.25;
    .qpipe.job.reference_price.on_timer[];
    .qpipe.job.reference_price.on_batch[`market_data;update clock:`receipt from .qt.qpipe.job.reference_price.books enlist (`y;30;101f;103f)];
    `.qt.qpipe.job.reference_price.clock set .qt.qpipe.job.reference_price.at 40.25;
    .qpipe.job.reference_price.on_timer[];
    .qunit.assertEquals[(.qt.qpipe.job.reference_price.published[])`source_time;enlist .qt.qpipe.job.reference_price.at 1;"the quiet clock gives no price and no refusal"]};

.qt.qpipe.job.reference_price.test_the_first_book_is_priced_though_it_arrives_after_its_instant:{[t]
    .qt.qpipe.job.reference_price.define[];
    `.qt.qpipe.job.reference_price.clock set .qt.qpipe.job.reference_price.at[0]+0D00:00:00.010;
    .qpipe.job.reference_price.on_batch[`market_data;.qt.qpipe.job.reference_price.books enlist (`x;0;100f;101f)];
    `.qt.qpipe.job.reference_price.clock set .qt.qpipe.job.reference_price.at 5;
    .qpipe.job.reference_price.on_timer[];
    p:.qt.qpipe.job.reference_price.published[];
    .qunit.assertEquals[(p`source_time;p`mid);(enlist .qt.qpipe.job.reference_price.at 0;enlist 100.5);"the first book's own instant, not nothing until the next book"]};

.qt.qpipe.job.reference_price.test_a_book_of_another_instrument_or_table_is_not_held:{[t]
    .qt.qpipe.job.reference_price.define[];
    other:update sym:`ETH from .qt.qpipe.job.reference_price.books enlist (`x;1;100f;102f);
    .qpipe.job.reference_price.on_batch[`market_data;other];
    .qpipe.job.reference_price.on_batch[`quote;.qt.qpipe.job.reference_price.books enlist (`x;1;100f;102f)];
    .qunit.assertEquals[count .qpipe.job.reference_price.live;0;"no state was started for either"];
    `.qt.qpipe.job.reference_price.clock set .qt.qpipe.job.reference_price.at 30;
    .qpipe.job.reference_price.on_timer[];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;0;"and nothing is published"]};

.qt.qpipe.job.reference_price.test_the_state_is_the_jobs_own_and_reset_restores_it:{[t]
    .qt.qpipe.job.reference_price.define[];
    .qpipe.job.reference_price.on_batch[`market_data;.qt.qpipe.job.reference_price.books enlist (`x;1;100f;102f)];
    .qunit.assertEquals[key .qpipe.job.reference_price.live;enlist `live_ref;"a definition's state started with its first book"];
    .qetl.job.stream.reset `reference_price;
    .qunit.assertEquals[count .qpipe.job.reference_price.live;0;"reset forgets it, as a restart does"]};

.qt.qpipe.job.reference_price.test_the_job_is_declared_to_publish_the_table_and_without_its_time:{[t]
    d:.qetl.job.stream.def `reference_price;
    .qunit.assertEquals[d`outputs;enlist `reference_price;"its table"];
    .qunit.assertEquals[first cols .qetl.plant.shape `reference_price;`time;"time first, the plant's"];
    .qunit.assertEquals[cols .qetl.plant.published `reference_price;`source_time`sym`definition`bid`ask`mid`rule`config_id;"what it publishes is the table without time"]};

/ What test_job_output_contracts.q drives reference_price with, so every table it publishes is held to its plant table by name, order and type.
.qt.qpipe.job.reference_price.contract_driver:{[]
    .qetl.job.stream.reset `reference_price;
    .qt.qpipe.job.reference_price.forget[];
    .qt.qpipe.job.reference_price.define[];
    `.qpipe.job.reference_price.now set {[] .qt.qpipe.job.reference_price.clock};
    `.qt.qpipe.job.reference_price.clock set .qt.qpipe.job.reference_price.at 0;
    .qpipe.job.reference_price.on_batch[`market_data;.qt.qpipe.job.reference_price.books ((`x;1;100f;102f);(`y;3;101f;103f))];
    `.qt.qpipe.job.reference_price.clock set .qt.qpipe.job.reference_price.at 10.25;
    .qpipe.job.reference_price.on_timer[];
    .qt.qpipe.job.reference_price.forget[];
    `.qpipe.job.reference_price.now set {[] .z.p}}
