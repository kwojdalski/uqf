/ test_verify_schema.q - which producers fill a dataset, and whether each one's
/ output fits the destination (.qetl.verify, src/etl/core/verify_schema.q, #1851).
/ (.qt.qetl.verify.schema).
/ .
/ Reference values throughout: the demo_deals pair is the in-tree example, and a
/ finding's every part - producer, destination, column, expected, actual - is
/ asserted by value, because a finding that names the wrong column is worse than none.

.qt.qetl.verify.schema.deals:`demo_deals

/ The rows a producer returns, as the pair's own fixture gives them.
.qt.qetl.verify.schema.rows:{[] (cols .qetl.plant.published `demo_deals)#.qpipe.source.demo_deals.fixture[]}

/ A streaming job over demo_deals that declares a different row key, registered
/ for a test and forgotten after.
.qt.qetl.verify.schema.rival:`vs_rival

.qt.qetl.verify.schema.forget:{[]
    `.qetl.job.stream.jobs set (enlist .qt.qetl.verify.schema.rival) _ .qetl.job.stream.jobs;
    `.qetl.job.stream.procnames set (enlist `vs_rival1) _ .qetl.job.stream.procnames;}

.qt.qetl.verify.schema.tearDown_forget:{[] .qt.qetl.verify.schema.forget[];}

.qt.qetl.verify.schema.test_both_producers_of_the_demo_deals_dataset_are_found:{[t]
    p:.qetl.verify.producers .qt.qetl.verify.schema.deals;
    .qunit.assertEquals[(p`producer;p`mode);(`demo_deals_feed`demo_deals_backfill;`stream`bounded);
        "the job graph's producers: the polling feed and the worker whose dataset it is"];
    .qunit.assertEquals[2#(),/:p`key_cols;(enlist `deal_id;enlist `deal_id);
        "each takes its row key from the source it reads, neither declaring one of its own"]};

.qt.qetl.verify.schema.test_the_grouping_is_the_job_graphs_own:{[t]
    keep:.qetl.dag.jobs;
    .qetl.dag.adopt_all[];
    graph:.qetl.dag.producers `demo_deals;
    .qetl.dag.jobs::keep;
    .qunit.assertEquals[(.qetl.verify.producers `demo_deals)`producer;graph;"no second grouping: the graph's, in its order"];
    .qunit.assertEquals[.qetl.dag.jobs~keep;1b;"and asking leaves the registry as it was"]};

.qt.qetl.verify.schema.test_a_dataset_with_only_a_reaction_and_one_worker_is_still_listed:{[t]
    .qunit.assertEquals[(.qetl.verify.producers `deal_positions)`mode;enlist `reaction;"a derived dataset's producer is the reaction"]};

.qt.qetl.verify.schema.test_a_dataset_nobody_fills_has_no_producers:{[t]
    .qunit.assertEquals[count .qetl.verify.producers `no_such_dataset;0;"nothing publishes it and no worker fills it"]};

.qt.qetl.verify.schema.test_the_destination_generates_what_the_plant_stamps:{[t]
    d:.qetl.verify.destination .qt.qetl.verify.schema.deals;
    .qunit.assertEquals[d`generated;enlist `time;"time is the plant's own, derived from the schema"];
    .qunit.assertEquals[cols d`published;`deal_id`deal_time`sym`side`notional`rate;"what a producer publishes"];
    .qunit.assertTrue[(::)~.qetl.verify.destination `no_such_dataset;"no plant table, so no destination to hold a producer to"]};

.qt.qetl.verify.schema.test_the_declared_output_of_the_backfill_fits_the_destination:{[t]
    p:.qetl.verify.producers .qt.qetl.verify.schema.deals;
    f:.qetl.verify.schema_findings[`demo_deals_backfill;`demo_deals;last p`declared;`declared];
    .qunit.assertEquals[count f;0;"the transform's declared output is the plant's published shape"]};

.qt.qetl.verify.schema.test_rows_that_fit_pass:{[t]
    .qunit.assertEquals[count .qetl.verify.schema_findings[`p;`demo_deals;.qt.qetl.verify.schema.rows[];`sample];0;
        "the fixture's rows, in the plant's order"]};

.qt.qetl.verify.schema.test_a_retyped_column_names_producer_destination_column_and_both_types:{[t]
    r:update deal_id:`float$deal_id from .qt.qetl.verify.schema.rows[];
    f:.qetl.verify.schema_findings[`demo_deals_feed;`demo_deals;r;`sample];
    .qunit.assertEquals[count f;1;"one column is wrong"];
    .qunit.assertEquals[first flip value flip f;
        (`demo_deals_feed;`demo_deals;`deal_id;`type;"long (j)";"float (f)";`sample);
        "producer, destination, column, problem, expected and actual"]};

.qt.qetl.verify.schema.test_a_missing_and_an_extra_column_are_each_named:{[t]
    r:update surprise:1b from delete rate from .qt.qetl.verify.schema.rows[];
    f:.qetl.verify.schema_findings[`p;`demo_deals;r;`sample];
    .qunit.assertEquals[(f`column;f`problem;f`expected;f`actual);
        (`rate`surprise;`missing`extra;("float (f)";"column absent");("column absent";"boolean (b)"));
        "rate is absent and surprise is not the destination's"]};

.qt.qetl.verify.schema.test_columns_in_another_order_are_found_though_the_names_agree:{[t]
    r:`rate`deal_id`deal_time`sym`side`notional#.qt.qetl.verify.schema.rows[];
    f:.qetl.verify.schema_findings[`p;`demo_deals;r;`declared];
    .qunit.assertEquals[(f`problem;f`column);(6#`order;`deal_id`deal_time`sym`side`notional`rate);
        "a positional publish would land each value in its neighbour's column"];
    .qunit.assertEquals[f[0]`expected`actual;("position 0";"position 1");"the position wanted and the position held"]};

.qt.qetl.verify.schema.test_a_nested_column_holding_atoms_is_found_by_element_type:{[t]
    ok:([] sym:`a`b; bid_prices:(1 2f;3 4f); ask_prices:(1 2f;3 4f));
    bad:([] sym:`a`b; bid_prices:(1 2f;3 4f); ask_prices:1 2f);
    .qunit.assertEquals[count .qetl.verify.schema_findings[`p;`mkt_orderbook;ok;`sample];0;"float vectors are what it declares"];
    f:.qetl.verify.schema_findings[`p;`mkt_orderbook;bad;`sample];
    .qunit.assertEquals[(f`column;f`problem;f`expected;f`actual);
        (enlist `ask_prices;enlist `nested;enlist "every row a float (f) list";enlist "row 0 holds type -9h (and 1 more rows)");
        "the column, and what its rows hold instead"]};

.qt.qetl.verify.schema.test_producers_declaring_different_keys_are_a_finding:{[t]
    .qetl.job.stream.define[.qt.qetl.verify.schema.rival;`procname`subscribe_to`outputs`period`poll!(
        `vs_rival1;`symbol$();enlist `demo_deals;0D00:00:01;
        `fetch`normalize`next_cursor`row_key!({[c] ::};{[p] p};{[p] ::};`sym))];
    p:.qetl.verify.producers .qt.qetl.verify.schema.deals;
    f:.qetl.verify.key_findings[`demo_deals;p];
    .qunit.assertEquals[(count f;first f`problem;first f`expected);(1;`key;"one row key for the dataset");
        "the keys disagree, and the finding says so"];
    .qunit.assertTrue[(first f`actual) like "*vs_rival keys on sym*";"naming the producer and its key"]};

.qt.qetl.verify.schema.test_the_pair_agrees_on_its_key:{[t]
    .qunit.assertEquals[count .qetl.verify.key_findings[`demo_deals;.qetl.verify.producers `demo_deals];0;
        "both key on deal_id, a column the destination takes"]};

/ #2837: a bounded batch may carry the plant's `time` - the HDB writer partitions by
/ it - so `uqs job check` failed every scaffolded backfill, and hdb_transfer_backfill,
/ on the column the scaffold keeps.
.qt.qetl.verify.schema.capture:{[p] `producers`captures!(p;(p`producer)!count[p]#enlist ([] rows:enlist (); failures:enlist ()))}

.qt.qetl.verify.schema.test_a_bounded_producer_may_carry_the_time_the_destination_generates:{[t]
    p:.qetl.verify.producers `trades_copy;
    .qunit.assertEquals[(p`producer;p`mode);(enlist `hdb_transfer_backfill;enlist `bounded);"one worker fills it"];
    .qunit.assertEquals[`time in cols first p`declared;1b;"its transform keeps time, as the scaffold's does"];
    r:.qetl.verify.schema_result[`trades_copy;.qt.qetl.verify.schema.capture p];
    .qunit.assertEquals[first r;`PASS;"no time: extra finding - ",", " sv last r]};

.qt.qetl.verify.schema.test_a_bounded_producer_s_time_is_held_to_the_destination_s_type:{[t]
    r:update time:`date$time from .qetl.plant.shape `trades_copy;
    f:.qetl.verify.bounded_findings[`w;`trades_copy;r;`declared];
    .qunit.assertEquals[(f`column;f`problem;f`expected;f`actual);
        (enlist `time;enlist `type;enlist "timestamp (p)";enlist "date (d)");"carried, so typed as the plant's"]};

.qt.qetl.verify.schema.test_a_stream_producer_sending_time_is_still_extra:{[t]
    f:.qetl.verify.schema_findings[`s;`trades_copy;.qetl.plant.shape `trades_copy;`declared];
    .qunit.assertEquals[(f`column;f`problem);(enlist `time;enlist `extra);".u.upd stamps a stream's time"]};

.qt.qetl.verify.schema.test_a_bounded_producer_may_key_on_time:{[t]
    p:update key_cols:enlist `time`trade_id from .qetl.verify.producers `trades_copy;
    .qunit.assertEquals[count .qetl.verify.key_findings[`trades_copy;p];0;"time is in the rows it writes"];
    s:update mode:`stream from p;
    .qunit.assertEquals[(.qetl.verify.key_findings[`trades_copy;s])`column;enlist `time;"but not in a stream's"]};

/ A Kafka mapping returns message_index and the payload (the framework appends the provenance), a job's one declared transform
/ describes its first output only, and a transform shared with a bounded twin may carry the plant's own `time`: none of
/ them is a defect in what the job publishes. A column really missing or really extra still is.
.qt.qetl.verify.schema.test_a_decoders_declared_output_is_held_as_the_framework_publishes_it:{[t]
    d:first exec declared from .qetl.verify.producers[`order_events] where producer=`dropcopy_decoder;
    f:{[d] .qetl.verify.schema_findings[`p;`order_events;d;`declared]};
    .qunit.assertEquals[count f d;0;"payload plus appended provenance fits the destination"];
    .qunit.assertEquals[exec column from f ![d;();0b;enlist `price];enlist `price;"a missing payload column is found"];
    .qunit.assertEquals[exec column from f update bogus:1f from d;enlist `bogus;"an extra column is found"]};

/ The projection the helper once applied hid what a decoder's own declaration got wrong: an extra column was dropped, and a
/ payload column out of order was put back in the destination's.
.qt.qetl.verify.schema.test_a_decoders_own_extra_or_reordered_column_is_reported:{[t]
    sd:{[s] .qetl.verify.stream_declared[`order_events;enlist[`outputs]!enlist enlist `order_events;s]};
    f:{[d] .qetl.verify.schema_findings[`p;`order_events;d;`declared]};
    base:.qetl.transform.output_schema `dropcopy_fix_map;
    .qunit.assertEquals[count f sd base;0;"as declared, it fits"];
    .qunit.assertEquals[exec column from f sd update bogus:1f from base;enlist `bogus;"an extra column is reported"];
    swapped:(`message_index`sending_time`source_time,(cols base) except `message_index`source_time`sending_time)#base;
    .qunit.assertEquals[exec column from f sd swapped;`source_time`sending_time;"two payload columns out of order are reported"]};

.qt.qetl.verify.schema.test_a_jobs_declared_transform_describes_its_first_output_only:{[t]
    p:{[ds] first exec declared from .qetl.verify.producers[ds] where producer=`order_lifecycle} each `order_lifecycle`order_open;
    .qunit.assertEquals[(cols p 0) inter `time`final_status;enlist `final_status;"the stamped time is not declared of a stream"];
    .qunit.assertTrue[(::)~p 1;"the second output has no declared shape to compare"];
    .qunit.assertEquals[count .qetl.verify.schema_findings[`p;`order_lifecycle;p 0;`declared];0;"order_lifecycle fits"]};

.qt.qetl.verify.schema.test_workers_that_spare_each_others_partitions_may_key_differently:{[t]
    p:.qetl.verify.producers `executions;
    .qunit.assertEquals[exec spares from p where producer=`hdb_executions_rebuild_backfill;enlist 1b;"the rebuild declares spare_by"];
    .qunit.assertEquals[count .qetl.verify.key_findings[`executions;p];0;"its own key is not held to the others'"]};
