/ test_plant_tables.q - every plant table's schema, written once
/ (src/etl/plant_tables.q, .qetl.plant) (.qt.qetl.plant).
/ .
/ A table is written by one job and read by others, so its shape belongs to
/ the table: jobs take it from .qetl.plant rather than declaring a copy.


.qt.qetl.plant.test_this_trees_tables_and_the_vendored_ones_are_both_there:{[t]
    n:.qetl.plant.names[];
    .qunit.assertTrue[all `orders`executions`client_flow in n;"this tree's own tables"];
    .qunit.assertEquals[asc .qetl.plant.vendored;`packets`quote`trade;"and the vendored three, read from database.q"];
    .qunit.assertTrue[not any .qetl.plant.vendored in .qetl.plant.own[];"own excludes the vendored ones"]};

.qt.qetl.plant.test_a_schema_is_the_empty_table_time_first:{[t]
    s:.qetl.plant.schema `executions;
    .qunit.assertEquals[(type s;count s;first cols s);(98h;0;`time);"an empty table, time leading"]};

/ What kafka_flow's hand-written buffer got wrong: trade_id is a long.
.qt.qetl.plant.test_a_schema_carries_the_plants_types:{[t]
    .qunit.assertEquals[exec t from meta .qetl.plant.schema `client_flow where c=`trade_id;enlist "j";
        "trade_id is a long on the plant, whatever a job might have typed"]};

.qt.qetl.plant.test_the_vendored_quote_comes_from_database_q:{[t]
    .qunit.assertEquals[6#cols .qetl.plant.schema `quote;`time`sym`bid`ask`bsize`asize;"the starter pack's quote"]};

.qt.qetl.plant.test_published_is_the_schema_without_time:{[t]
    .qunit.assertEquals[cols .qetl.plant.published `executions;1_cols .qetl.plant.schema `executions;
        "the tickerplant stamps time, so a job publishes the rest"]};

.qt.qetl.plant.test_an_unknown_table_is_refused_by_name:{[t]
    .qunit.assertThrows[.qetl.plant.schema;`no_such_table;"plant: no table no_such_table*";
        "named, and pointed at the one file where schemas are written"]};

/ Loading defines no root tables: a process that loads src/ must not get
/ empty tables of these names shadowing live ones.
.qt.qetl.plant.test_loading_defines_no_root_tables:{[t]
    .qunit.assertTrue[not `packets in tables `.;"packets is only ever in .qetl.plant"]};

.qt.qetl.plant.test_materialise_defines_root_tables_from_their_schemas:{[t]
    .qetl.plant.materialise enlist `economic_calendar;
    r:(value `economic_calendar)~.qetl.plant.schema `economic_calendar;
    ![`.;();0b;enlist `economic_calendar];
    .qunit.assertTrue[r;"a root table, exactly the schema"]};

.qt.qetl.plant.test_adopt_vendored_registers_each_definition_line:{[t]
    f:"build/test-status/plant_vendored_fixture.q";
    system"mkdir -p build/test-status";
    (hsym `$f) 0: ("/ a comment";"plantprobe:([]time:`timestamp$(); px:`float$())";"x:1");
    r:.qetl.plant.adopt_vendored f;
    s:.qetl.plant.schema `plantprobe;
    ![`.qetl.plant;();0b;enlist `plantprobe];
    .qunit.assertEquals[(r;cols s);(enlist `plantprobe;`time`px);"only the table definition, registered by name"]};

.qt.qetl.plant.test_adopt_vendored_without_the_file_registers_nothing:{[t]
    .qunit.assertEquals[.qetl.plant.adopt_vendored "build/test-status/no_such_database.q";`symbol$();
        "a tree copied without the vendored pack"]};

/ An attached stack's database.q (#2801): the pack's own line, a block an attachment
/ persisted for a table this tree defines (demo_deals), and one for a table only
/ another stack has. persist.py writes the blocks.
.qt.qetl.plant.attached_fixture:{[]
    f:"build/test-status/plant_attached_fixture.q";
    system"mkdir -p build/test-status";
    (hsym `$f) 0: (
        "plantpack:([]time:`timestamp$(); px:`float$())";
        "/ BEGIN uqs-attach example-stack tok123";
        "demo_deals:([]time:`timestamp$(); sym:`symbol$())";
        ".uqfattach.owned[`demo_deals]:\"{}\";";
        "/ END uqs-attach example-stack";
        "/ BEGIN uqs-attach other-stack tok456";
        "plantforeign:([]time:`timestamp$(); qty:`long$())";
        "/ END uqs-attach other-stack");
    f}

.qt.qetl.plant.test_a_block_is_not_the_packs:{[t]
    r:.qetl.plant.adopt_vendored .qt.qetl.plant.attached_fixture[];
    ![`.qetl.plant;();0b;enlist `plantpack];
    .qunit.assertEquals[r;enlist `plantpack;"only the lines outside every uqs-attach block"]};

.qt.qetl.plant.test_a_table_the_tree_defines_stays_its_own_under_a_block:{[t]
    before:.qetl.plant.vendored;
    mine:.qetl.plant.demo_deals;
    r:.qetl.plant.adopt_attached .qt.qetl.plant.attached_fixture[];
    own:.qetl.plant.own[];
    kept:mine~.qetl.plant.demo_deals;
    vendored:.qetl.plant.vendored;
    .qetl.plant.vendored:before;
    ![`.qetl.plant;();0b;enlist `plantforeign];
    .qunit.assertEquals[r;enlist `plantforeign;"only the table the tree does not define"];
    .qunit.assertTrue[`demo_deals in own;"the tree's table is still its own"];
    .qunit.assertTrue[kept;"and keeps the tree's definition"];
    .qunit.assertTrue[`plantforeign in vendored;"another stack's table is not the tree's"];
    .qunit.assertTrue[not `plantforeign in own;"so own[] leaves it out"]};

.qt.qetl.plant.test_a_block_without_its_end_runs_to_the_end_of_the_file:{[t]
    .qunit.assertEquals[.qetl.plant.attach_block_lines ("a:1";"/ BEGIN uqs-attach s1 tok";"b:2");011b;
        "as attach/block_text.py reads a half block"]};

/ What stage 2 removed, kept removed: no job file writes a plant table's
/ schema by hand. 22 such copies existed, in 12 files; any of them could
/ disagree with the plant, and one hand-written buffer did. A job takes a
/ plant table's shape from .qetl.plant (shape, published, columns).
.qt.qetl.plant.test_no_job_file_declares_a_plant_table_by_hand:{[t]
    dirs:("src/etl/streaming";"src/etl/transforms";"src/etl/workers";"src/etl/sources";"src/etl/reactions");
    files:raze {[d] f:key hsym `$d; (d,"/"),/:string f where f like "*.q"} each dirs;
    bad:raze {[f]
        ls:read0 hsym `$f;
        defs:ls where {[l] (0<count l) and "([]"~3#(1+l?":")_l} each ls;
        names:`${(x?":")#x} each defs;
        (f,": "),/:string names where names in .qetl.plant.names[]} each files;
    .qunit.assertEquals[bad;();"every plant table's shape comes from src/etl/plant_tables.q"]};

/ --- nested columns: element types, declared once ------------------------

/ The gate. An undeclared nested column has no contract - checked exactly it
/ refused every valid ladder, as a wildcard it took atoms where vectors belong.
.qt.qetl.plant.test_every_nested_column_of_this_trees_tables_is_declared:{[t]
    .qunit.assertEquals[.qetl.plant.undeclared[];`symbol$();
        "declare it with .qetl.plant.nested beside the table in src/etl/plant_tables.q"]};

/ A mkt_orderbook page in its published shape - sym, bid_prices, ask_prices.
.qt.qetl.plant.book:{[bids;asks] ([] sym:(count bids)#`EURUSD; bid_prices:bids; ask_prices:asks)}

.qt.qetl.plant.test_populated_float_ladders_fit_their_declared_type:{[t]
    page:.qt.qetl.plant.book[(1.1 1.09;1.2 1.19);(1.11 1.12;1.21 1.22)];
    .qunit.assertEquals[.qetl.plant.problems[`mkt_orderbook;page];();
        "float vectors where the plant declares \"F\": the case exact meta equality refused"]};

.qt.qetl.plant.test_an_atom_where_a_ladder_belongs_is_refused:{[t]
    page:.qt.qetl.plant.book[(1.1 1.09;1.2);(1.11 1.12;1.21 1.22)];
    .qunit.assertThrows[{'"; " sv .qetl.plant.problems[`mkt_orderbook;x]};page;"mkt_orderbook.bid_prices row 1 holds a value of type -9h*";
        "a wildcard would have passed it; meta, reading only row 0, would too"]};

.qt.qetl.plant.test_a_vector_of_the_wrong_type_is_refused:{[t]
    page:.qt.qetl.plant.book[(1.1 1.09;1 2);(1.11 1.12;1.21 1.22)];
    .qunit.assertThrows[{'"; " sv .qetl.plant.problems[`mkt_orderbook;x]};page;"*row 1 holds a value of type 7h - each row must be a \"F\" list*";
        "longs where the plant takes floats"]};

.qt.qetl.plant.test_string_columns_fit_a_declared_c:{[t]
    `.qetl.plant.ptest_strings set ([] time:`timestamp$(); id:(); v:`float$());
    .qetl.plant.nested[`ptest_strings;(enlist `id)!enlist "C"];
    page:([] id:("deal-1";"deal-22"); v:1 2f);
    r:.qetl.plant.problems[`ptest_strings;page];
    delete ptest_strings from `.qetl.plant;
    delete from `.qetl.plant.elements where table=`ptest_strings;
    .qunit.assertEquals[r;();"string identifiers where the plant declares \"C\""]};

.qt.qetl.plant.test_an_empty_page_checks_columns_not_elements:{[t]
    .qunit.assertEquals[.qetl.plant.problems[`mkt_orderbook;.qetl.plant.published `mkt_orderbook];();
        "no rows, so no element can be wrong - an empty () has no type to compare"];
    p:.qetl.plant.published `mkt_orderbook;
    .qunit.assertThrows[{'"; " sv .qetl.plant.problems[`mkt_orderbook;x]};(reverse cols p)#p;
        "mkt_orderbook has columns*";"its column order still is"]};

.qt.qetl.plant.test_missing_extra_or_reordered_columns_are_refused:{[t]
    p:.qetl.plant.published `mkt_orderbook;
    .qunit.assertThrows[{'"; " sv .qetl.plant.problems[`mkt_orderbook;x]};(1_cols p)#p;"mkt_orderbook has columns*";"one missing"];
    .qunit.assertThrows[{'"; " sv .qetl.plant.problems[`mkt_orderbook;x]};update extra:`float$() from p;"mkt_orderbook has columns*";"one extra"]};

.qt.qetl.plant.test_a_scalar_column_of_the_wrong_type_is_refused:{[t]
    p:.qetl.plant.published `arbitrage;
    .qunit.assertThrows[{'"; " sv .qetl.plant.problems[`arbitrage;x]};update size:`long$() from p;"arbitrage.size is typed \"j\" - the plant takes \"f\"";
        "scalar columns are compared exactly, as the plant stores them"]};

.qt.qetl.plant.test_a_column_declared_to_hold_anything_takes_anything:{[t]
    page:([] owner:`a`b; name:`x`y; old:(1;"s"); new:(`v;2.5); as_of:2#.z.p);
    .qunit.assertEquals[.qetl.plant.problems[`config_change;page];();
        "config_change's old and new are declared \" \" on purpose: they hold any value"]};

.qt.qetl.plant.test_nested_refuses_a_column_that_is_not_nested:{[t]
    .qunit.assertThrows[.qetl.plant.nested[`mkt_orderbook;];(enlist `sym)!enlist "F";
        "nested: mkt_orderbook has no nested column sym*";"a scalar column's type is the schema's own"]};

.qt.qetl.plant.test_nested_refuses_a_character_that_is_not_a_type:{[t]
    .qunit.assertThrows[.qetl.plant.nested[`mkt_orderbook;];(enlist `bid_prices)!enlist "?";
        "nested: mkt_orderbook's bid_prices must be a meta type character*";"only meta's own characters, or \" \""]};

.qt.qetl.plant.test_nested_refuses_a_symbol_without_looking_it_up:{[t]
    .qunit.assertThrows[.qetl.plant.nested[`mkt_orderbook;];`bid_prices;
        "nested: mkt_orderbook's element types must be a dictionary*";"refused before `value` could read a variable"]};

/ --- sort rules: a table's storage layout, declared (#1517) ---------------

.qt.qetl.plant.test_sorting_records_the_columns_in_order_with_their_attributes:{[t]
    r:.qetl.plant.sorting[`arbitrage;`sym`time!`p`];
    got:select column,att from .qetl.plant.sort_rules where table=`arbitrage;
    delete from `.qetl.plant.sort_rules where table=`arbitrage;
    .qunit.assertEquals[(r;got);(`arbitrage;([] column:`sym`time; att:`p`));
        "sorted by sym then time, p# on sym - what attach writes to sort.csv"]};

.qt.qetl.plant.test_sort_rules_are_not_a_plant_table:{[t]
    .qunit.assertTrue[not `sort_rules in .qetl.plant.names[];"a keyed lookup, not a table the plant carries"]};

.qt.qetl.plant.test_sorting_refuses_a_column_the_table_lacks:{[t]
    .qunit.assertThrows[.qetl.plant.sorting[`arbitrage;];(enlist `securityId)!enlist `p;
        "sorting: arbitrage has no column securityId";"never inferred, never invented"]};

.qt.qetl.plant.test_sorting_refuses_a_nested_column:{[t]
    .qunit.assertThrows[.qetl.plant.sorting[`mkt_orderbook;];(enlist `bid_prices)!enlist `;
        "sorting: mkt_orderbook's bid_prices hold a list per row*";"a sort needs a scalar column"]};

.qt.qetl.plant.test_sorting_refuses_p_off_the_first_column:{[t]
    .qunit.assertThrows[.qetl.plant.sorting[`arbitrage;];`time`sym!``p;
        "sorting: arbitrage: p and s hold only on the first sort column, time";"p# needs the runs the first sort column leaves"]};

.qt.qetl.plant.test_sorting_refuses_an_attribute_torq_does_not_take:{[t]
    .qunit.assertThrows[.qetl.plant.sorting[`arbitrage;];(enlist `sym)!enlist `x;
        "sorting: arbitrage: attribute x is not one TorQ's sort.csv takes*";".sort.getsortcsv takes ` p s g u"]};

.qt.qetl.plant.test_sorting_refuses_a_symbol_without_looking_it_up:{[t]
    .qunit.assertThrows[.qetl.plant.sorting[`arbitrage;];`sym;
        "sorting: arbitrage's rule must be a dictionary*";"refused before anything reads it"]};

.qt.qetl.plant.test_sorting_refuses_a_table_declared_twice:{[t]
    .qetl.plant.sorting[`arbitrage;(enlist `time)!enlist `];
    r:@[.qetl.plant.sorting[`arbitrage;];(enlist `sym)!enlist `p;{x}];
    delete from `.qetl.plant.sort_rules where table=`arbitrage;
    .qunit.assertEquals[r;"sorting: arbitrage already has a sort rule";"one layout per table"]};

/ --- transform inputs are the plant's tables (#817) -----------------------
/ .
/ The output side is held to the plant by test_job_output_contracts.q, which
/ drives every publishing job. This is the input side: a transform input
/ NAMED after a plant table must be some of that table's columns, with its
/ types. A job that copied a plant table's schema into its own file (cross.q
/ did) passed every test while its copy and the plant agreed, and refused
/ every live batch once the plant gained a column - trapped by TorQ, so the
/ process looked healthy and published nothing.

/ (transform; input) pairs whose input is named after a plant table, with
/ what disagrees: columns the plant table lacks, and columns whose type
/ differs. A nested column declared " " accepts any list, as the transform's
/ own check does.
/ @private
.qt.qetl.plant.input_disagreements:{[]
    plant:.qetl.plant.names[];
    raze {[plant;tr]
        ins:(.qetl.transform.def[tr])`inputs;
        named:(key ins) where (key ins) in plant;
        {[tr;ins;n]
            dm:exec c!t from meta ins n;
            pm:exec c!t from meta .qetl.plant.shape n;
            extra:(key dm) except key pm;
            shared:(key dm) inter key pm;
            typed:shared where not (" "=dm shared) or (dm shared)=pm shared;
            $[count[extra]+count typed;
              enlist `transform`input`not_in_plant`wrong_type!(tr;n;extra;typed);
              ()]}[tr;ins] each named}[plant] each .qetl.transform.defined[]}

.qt.qetl.plant.test_every_transform_input_named_after_a_plant_table_is_that_table:{[t]
    bad:raze .qt.qetl.plant.input_disagreements[];
    .qunit.assertEquals[count bad;0;
        "every transform input named after a plant table carries only its columns, with its types: ",.Q.s1 bad]};

.qt.qetl.plant.test_the_input_scan_found_inputs_to_check:{[t]
    / Without this the test above passes the day transforms stop being named
    / after plant tables, having checked nothing.
    plant:.qetl.plant.names[];
    named:raze {[plant;tr] k where (k:key (.qetl.transform.def[tr])`inputs) in plant}[plant] each .qetl.transform.defined[];
    .qunit.assertTrue[`fx_orderbook in named;"cross_quotes' fx_orderbook input is among those checked"]};

/ Inputs whose columns are exactly a plant table's, under another name: a hand
/ copy the check above never sees, since it finds inputs by name (#833).
.qt.qetl.plant.misnamed_inputs:{[]
    shapes:{cols .qetl.plant.shape x} each plant!plant:.qetl.plant.names[];
    raze {[shapes;tr]
        ins:(.qetl.transform.def[tr])`inputs;
        raze {[shapes;tr;ins;n]
            same:where shapes~\:cols ins n;
            $[count[same] and not n in same;
              enlist `transform`input`is`plant!(tr;n;cols ins n;first same);
              ()]}[shapes;tr;ins] each key ins}[shapes] each .qetl.transform.defined[]}

.qt.qetl.plant.test_an_input_with_a_plant_tables_columns_is_named_after_it:{[t]
    bad:.qt.qetl.plant.misnamed_inputs[];
    .qunit.assertEquals[count bad;0;
        "an input carrying a plant table's columns is named after that table, so the check above sees it: ",.Q.s1 bad]};

.qt.qetl.plant.test_a_misnamed_copy_of_a_plant_table_is_caught:{[t]
    .qetl.transform.define[`planttest_misnamed;`inputs`output`fn`examples!(
        (enlist `book)!enlist .qetl.plant.shape `fx_orderbook;
        ([] sym:`symbol$());
        {[b] select sym from b};
        enlist `inputs`expected!(
            (enlist `book)!enlist ([] time:enlist 2026.10.08D10:00:00; sym:enlist `EURUSD;
                bid_prices:enlist enlist 1.1; bid_sizes:enlist enlist 1f;
                ask_prices:enlist enlist 1.2; ask_sizes:enlist enlist 1f);
            ([] sym:enlist `EURUSD)))];
    found:.qt.qetl.plant.misnamed_inputs[];
    .qt.support.drop_rows[`.qetl.transform.registry;`planttest_misnamed];
    hit:found where `planttest_misnamed=found@\:`transform;
    .qunit.assertEquals[(first hit)`plant;`fx_orderbook;"the plant table it copies is named"]};

.qt.qetl.plant.test_an_input_that_disagrees_with_its_plant_table_is_caught:{[t]
    .qetl.transform.define[`planttest_stale_copy;`inputs`output`fn`examples!(
        (enlist `fx_orderbook)!enlist ([] time:`timestamp$(); sym:`symbol$(); bid_prices:(); venue:`symbol$());
        ([] sym:`symbol$());
        {[b] select sym from b};
        enlist `inputs`expected!(
            (enlist `fx_orderbook)!enlist ([] time:enlist 2026.10.07D10:00:00; sym:enlist `EURUSD;
                bid_prices:enlist enlist 1.1; venue:enlist `EBS);
            ([] sym:enlist `EURUSD)))];
    found:raze .qt.qetl.plant.input_disagreements[];
    .qt.support.drop_rows[`.qetl.transform.registry;`planttest_stale_copy];
    hit:found where `planttest_stale_copy=found@\:`transform;
    .qunit.assertEquals[(first hit)`not_in_plant;enlist `venue;"a column the plant table does not carry is named"]};

/ #3102 item 51: names is memoized on the namespace's keys; it must still see a table added or dropped.
.qt.qetl.plant.test_names_sees_a_table_added_and_dropped_after_it_was_cached:{[t]
    before:.qetl.plant.names[];
    `.qetl.plant.zz_names_probe set ([] a:enlist 1);
    added:.qetl.plant.names[];
    delete zz_names_probe from `.qetl.plant;
    after:.qetl.plant.names[];
    .qunit.assertEquals[added;before,`zz_names_probe;"a new table is listed"];
    .qunit.assertEquals[after;before;"and a dropped one is not"]};

/ TorQ's end-of-day sort falls back to its `default` rule (sym with p#, then time) for a table sort.csv does not name, and that rule fails on a
/ table with no sym column: every plant table without one declares a sorting of its own (#3264 ETLSRC-14).
.qt.qetl.plant.test_every_table_without_a_sym_declares_its_sorting:{[t]
    / the tables plant_tables.q itself declares, read from the file: the whole suite loads every suite file, and a suite may register a
    / scratch table of its own that no sort.csv will ever hold
    / and outside an installed sidecar bundle's block (/ BEGIN bundle ... / END bundle ...): a bundle's tables are its own, and CI's
    / PeachQ lane installs every bundle before the suite
    ls:read0 `:src/etl/plant_tables.q;
    b:ls like "/ BEGIN bundle *";
    e:ls like "/ END bundle *";
    ls:ls where not e or 0<sums b-e;
    ls:ls where (ls like ".qetl.plant.*") and 0<count each ls ss\: ":(";
    pt:(`$12_/:{(x?":")#x} each ls) inter .qetl.plant.names[];
    nos:pt where not `sym in/: cols each .qetl.plant.shape each pt;
    .qunit.assertTrue[0<count nos;"there are such tables"];
    missing:nos except exec distinct table from .qetl.plant.sort_rules;
    .qunit.assertEquals[missing;`symbol$();"each declares a sorting; missing: ",-3!missing]};
