// test_transform.q - tests for src/etl/core/transform.q (.qetl.transform) and every
// transform registered with it, including the streaming jobs under src/etl/streaming/.
//
// The first test is the one that matters: it runs every registered
// transform's hand-written examples, so a job whose transform no longer
// produces its expected table fails the build. The rest pin the block's own
// refusals, each of which exists because the failure it prevents is silent.
//
// Load src/init.q, src/etl/init.q, tests/lib/qunit.q and tests/lib/testutil.q
// before this file.


.qt.qetl.transform.quotes_schema:([] sym:`symbol$(); bid:`float$(); ask:`float$())
.qt.qetl.transform.mid_schema:([] sym:`symbol$(); mid:`float$())
.qt.qetl.transform.two_quotes:([] sym:`EURUSD`GBPUSD; bid:1.1 1.3; ask:1.2 1.4)
.qt.qetl.transform.two_mids:([] sym:`EURUSD`GBPUSD; mid:1.15 1.35)

.qt.qetl.transform.decl:{[fn;examples]
    `inputs`output`fn`examples!(enlist[`quotes]!enlist .qt.qetl.transform.quotes_schema;.qt.qetl.transform.mid_schema;fn;examples)}

.qt.qetl.transform.mid_fn:{[q] select sym, mid:(bid+ask)%2 from q}

.qt.qetl.transform.good_example:{[] enlist `inputs`expected!(enlist[`quotes]!enlist .qt.qetl.transform.two_quotes;.qt.qetl.transform.two_mids)}

/ Test transforms are removed after each test, so the "every registered
/ transform passes" test sees only the shipped ones.
.qt.qetl.transform.shipped:`symbol$()

.qt.qetl.transform.beforeNamespace_remember:{[] `.qt.qetl.transform.shipped set .qetl.transform.defined[];}

.qt.qetl.transform.tearDown_forget:{[] .qt.support.drop_rows[`.qetl.transform.registry;.qetl.transform.defined[] except .qt.qetl.transform.shipped];}

/ #2953: a job applying a transform was checked against its inputs and output, so
/ replacing either leaves it registered against one it never saw.
.qt.qetl.transform.test_a_transform_a_job_applies_cannot_be_redefined_with_another_output:{[t]
    .qt.support.save_stream_jobs[`.qt.qetl.transform];
    .qetl.transform.define[`xf_applied;.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;.qt.qetl.transform.good_example[]]];
    .qetl.job.stream.define[`xf_job;`subscribe_to`outputs`on_batch`transform!(enlist `xf_in;enlist `xf_out;{[a;b] };`xf_applied)];
    other:.qt.qetl.transform.decl[{[q] select sym, bid:bid from q};enlist `inputs`expected!(enlist[`quotes]!enlist .qt.qetl.transform.two_quotes;select sym, bid from .qt.qetl.transform.two_quotes)];
    other[`output]:([] sym:`symbol$(); bid:`float$());
    r:@[.qetl.transform.define[`xf_applied];other;{x}];
    same:.qetl.transform.define[`xf_applied;.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;.qt.qetl.transform.good_example[]]];
    .qt.support.restore_stream_jobs[`.qt.qetl.transform];
    .qunit.assertEquals[r;"define: transform xf_applied is already defined with another input or output, and xf_job apply it - a job was checked against the first";"refused, naming the job"];
    .qunit.assertEquals[same;`xf_applied;"the same declaration again is accepted"]};

.qt.qetl.transform.test_a_transform_no_job_applies_can_still_be_redefined:{[t]
    .qetl.transform.define[`xf_free;.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;.qt.qetl.transform.good_example[]]];
    other:.qt.qetl.transform.decl[{[q] select sym, bid:bid from q};enlist `inputs`expected!(enlist[`quotes]!enlist .qt.qetl.transform.two_quotes;select sym, bid from .qt.qetl.transform.two_quotes)];
    other[`output]:([] sym:`symbol$(); bid:`float$());
    .qunit.assertEquals[.qetl.transform.define[`xf_free;other];`xf_free;"nothing was checked against it"];
    .qunit.assertEquals[.qetl.transform.def[`xf_free]`output;other`output;"the registry holds the replacement"]};

/ --- every registered transform -------------------------------------------

.qt.qetl.transform.test_every_registered_transform_passes_its_examples:{[t]
    r:select from .qetl.transform.verify_all[] where not passed;
    .qunit.assertEquals[count r;0;
        "every transform reproduces its expected tables, deterministically, and handles empty input: ",.Q.s1 r]};

/ `uqs deploy check` reads verify_all's result over IPC (python/uqs/src/uqs/deploy/verify.py's
/ ETL_EXPR): its boolean `passed`, one row per example of every transform. A
/ `passed` of another type, or a result missing it, is refused there as a
/ failed check - so a change to either is a change to that contract, and
/ fails here first. python/uqs/tests/test_deploy_verify_contract.py runs the
/ expression itself (#1784).
.qt.qetl.transform.test_an_unregistered_transform_is_refused_naming_the_caller:{[t]
    .qunit.assertThrows[.qetl.transform.require["define: bars job demo"];`no_such_transform;"define: bars job demo: transform no_such_transform is not registered*";
        "require keeps the caller's name"];
    .qunit.assertThrows[.qetl.transform.def;`no_such_transform;"def: no_such_transform is not a defined transform - defined: *";"def says the same as every registry's def"]};

.qt.qetl.transform.test_verify_all_answers_the_columns_deploy_check_reads:{[t]
    r:.qetl.transform.verify_all[];
    .qunit.assertEquals[exec c!t from meta r;`example`passed`detail`transform!"sbCs";
        "verify_all is a table of example, boolean passed, detail and transform"];
    .qunit.assertTrue[(count r)>count .qetl.transform.defined[];
        "one row per example and one empty case for every transform, so never fewer rows than transforms"]};

.qt.qetl.transform.test_a_failing_example_is_a_false_passed_in_verify_all:{[t]
    .qetl.transform.define[`xf_wrong_mid;.qt.qetl.transform.decl[{[q] select sym, mid:bid from q};.qt.qetl.transform.good_example[]]];
    r:select from .qetl.transform.verify_all[] where transform=`xf_wrong_mid;
    .qunit.assertEquals[r`passed;01b;"the example that disagrees is 0b; the empty case still passes"];
    .qunit.assertEquals[all exec passed from .qetl.transform.verify_all[];0b;"so the all deploy check takes is 0b"]};

.qt.qetl.transform.test_the_stream_jobs_and_backfill_workers_all_declare_a_transform:{[t]
    want:`crypto_markout_score`cross_quotes`position`mkt_orderbook`demo_deals_passthrough`demo_events_passthrough;
    .qunit.assertEquals[all want in .qetl.transform.defined[];1b;"each shipped job's transform is registered"]};

/ A stream transform's output is published positionally by .u.upd, so its
/ columns must be the tickerplant table's, in order, minus the `time` .u.upd
/ stamps. Checked against src/etl/plant_tables.q itself, read in a
/ scratch namespace so its root-level tables do not leak into other suites.
.qt.qetl.transform.test_stream_outputs_match_the_tickerplant_tables:{[t]
    stack:.qt.qetl.transform.stack_tables[];
    / transform name -> the plant table it publishes onto, where they differ
    plant_of:`crypto_markout_score`position`mkt_orderbook!`crypto_markout`position`mkt_orderbook;
    bad:{[stack;plant_of;nm]
        want:delete time from stack plant_of nm;
        got:.qetl.transform.output_schema nm;
        $[(cols want)~cols got; (); enlist nm]
      }[stack;plant_of] each key plant_of;
    .qunit.assertEquals[count raze bad;0;"each published transform output matches its table, column for column: ",.Q.s1 raze bad]};

.qt.qetl.transform.stack_tables:{[]
    ls:{$[x like ".qetl.plant.*"; 12_x; x]} each read0 `$":src/etl/plant_tables.q";
    nms:`crypto_markout`position`mkt_orderbook;
    nms!{[ls;nm] line:first ls where ls like string[nm],":*"; value (1+line?":") _ line}[ls] each nms}

/ --- declaring --------------------------------------------------------------

.qt.qetl.transform.test_a_well_formed_transform_registers:{[t]
    .qunit.assertEquals[.qetl.transform.define[`xf_mid;.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;.qt.qetl.transform.good_example[]]];`xf_mid;
        "a declaration with inputs, output, fn and a non-empty example registers"]};

.qt.qetl.transform.test_a_transform_without_examples_is_refused:{[t]
    .qunit.assertThrows[{.qetl.transform.define[`xf_noex;x]};.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;()];"*has no examples*";
        "a transform with no expected output asserts nothing"]};

.qt.qetl.transform.test_a_transform_whose_examples_are_all_empty_is_refused:{[t]
    ex:enlist `inputs`expected!(enlist[`quotes]!enlist .qt.qetl.transform.quotes_schema;.qt.qetl.transform.mid_schema);
    .qunit.assertError[{.qetl.transform.define[`xf_empty;x]};.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;ex];
        "an example with no rows proves only the empty case, which verify runs anyway"]};

.qt.qetl.transform.test_a_keyed_output_is_refused:{[t]
    d:.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;.qt.qetl.transform.good_example[]];
    d[`output]:1!.qt.qetl.transform.mid_schema;
    .qunit.assertThrows[{.qetl.transform.define[`xf_keyed;x]};d;"*output must be an unkeyed table*";"a keyed table cannot be published to a tickerplant"]};

.qt.qetl.transform.test_an_fn_of_the_wrong_arity_is_refused:{[t]
    .qunit.assertError[{.qetl.transform.define[`xf_arity;x]};.qt.qetl.transform.decl[{[a;b] a};.qt.qetl.transform.good_example[]];
        "fn takes one argument per declared input"]};

.qt.qetl.transform.test_an_example_of_the_wrong_shape_is_refused_at_declaration:{[t]
    ex:enlist `inputs`expected!(enlist[`quotes]!enlist .qt.qetl.transform.two_quotes;([] sym:`EURUSD`GBPUSD; mid:1 2));
    .qunit.assertError[{.qetl.transform.define[`xf_badex;x]};.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;ex];
        "an expected table of the wrong type is a broken example, caught before anything runs"]};

.qt.qetl.transform.test_an_as_of_transform_needs_an_instant_in_every_example:{[t]
    d:.qt.qetl.transform.decl[{[q;at] .qt.qetl.transform.mid_fn q};.qt.qetl.transform.good_example[]];
    d[`as_of]:1b;
    .qunit.assertThrows[{.qetl.transform.define[`xf_clock;x]};d;"*every example must say which instant*";
        "an example of a clocked transform must say which instant it was written for"]};

/ --- applying ---------------------------------------------------------------

.qt.qetl.transform.test_apply_returns_the_output:{[t]
    .qetl.transform.define[`xf_mid;.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;.qt.qetl.transform.good_example[]]];
    .qunit.assertEquals[.qetl.transform.apply[`xf_mid;enlist[`quotes]!enlist .qt.qetl.transform.two_quotes];.qt.qetl.transform.two_mids;
        "apply runs fn over the named inputs"]};

/ The fields run logs for one apply, captured by standing in for the debug
/ channel - restored whether or not the apply throws.
.qt.qetl.transform.logged:{[name;given]
    real:.qetl.log.ch.dbg;
    `.qt.qetl.transform.seen set ()!();
    `.qetl.log.ch.dbg set {[channel;text;fields] `.qt.qetl.transform.seen set fields};
    r:@[{[a] .qetl.transform.apply . a; ""};(name;given);{[e] e}];
    `.qetl.log.ch.dbg set real;
    if[count r; 'r];
    .qt.qetl.transform.seen}

.qt.qetl.transform.test_rows_in_logs_one_inputs_rows_as_a_scalar_long:{[t]
    .qetl.transform.define[`xf_mid;.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;.qt.qetl.transform.good_example[]]];
    f:.qt.qetl.transform.logged[`xf_mid;enlist[`quotes]!enlist .qt.qetl.transform.two_quotes];
    .qunit.assertEquals[f`rows_in;2;"the input's rows, not ,2 - one count per input (#2750)"];
    .qunit.assertEquals[type f`rows_in;-7h;"a scalar long"];
    .qunit.assertEquals[f`rows_out;2;"rows_out unchanged"]};

.qt.qetl.transform.test_rows_in_logs_the_total_of_every_input:{[t]
    q:.qt.qetl.transform.quotes_schema;
    two:.qt.qetl.transform.two_quotes;
    .qetl.transform.define[`xf_mid2;`inputs`output`fn`examples!(`a`b!(q;q);.qt.qetl.transform.mid_schema;
        {[a;b] .qt.qetl.transform.mid_fn a,b};
        enlist `inputs`expected!(`a`b!(two;two);.qt.qetl.transform.two_mids,.qt.qetl.transform.two_mids))];
    f:.qt.qetl.transform.logged[`xf_mid2;`a`b!(100#two;200#two)];
    .qunit.assertEquals[f`rows_in;300;"100 and 200 input rows are 300 (#2750)"];
    .qunit.assertEquals[type f`rows_in;-7h;"a scalar long"];
    .qunit.assertEquals[f`rows_out;300;"rows_out unchanged"]};

.qt.qetl.transform.test_the_logged_capture_restores_the_debug_channel:{[t]
    real:.qetl.log.ch.dbg;
    .qetl.transform.define[`xf_mid;.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;.qt.qetl.transform.good_example[]]];
    .qunit.assertThrows[.qt.qetl.transform.logged[`xf_mid;];enlist[`quotes]!enlist ([] x:1 2);"transform xf_mid input quotes*";
        "an apply that throws still throws"];
    .qunit.assertTrue[real~.qetl.log.ch.dbg;"and the real channel is back"]};

.qt.qetl.transform.test_apply_refuses_an_input_of_the_wrong_type:{[t]
    .qetl.transform.define[`xf_mid;.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;.qt.qetl.transform.good_example[]]];
    .qunit.assertError[{.qetl.transform.apply[`xf_mid;x]};enlist[`quotes]!enlist update bid:1 2 from .qt.qetl.transform.two_quotes;
        "a long bid where a float is declared is refused at the boundary, not deep in the arithmetic"]};

.qt.qetl.transform.test_apply_refuses_an_input_with_an_extra_column:{[t]
    .qetl.transform.define[`xf_mid;.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;.qt.qetl.transform.good_example[]]];
    .qunit.assertError[{.qetl.transform.apply[`xf_mid;x]};enlist[`quotes]!enlist update venue:`a`b from .qt.qetl.transform.two_quotes;
        "the inputs say exactly what a transform reads"]};

.qt.qetl.transform.test_apply_refuses_a_missing_input:{[t]
    .qetl.transform.define[`xf_mid;.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;.qt.qetl.transform.good_example[]]];
    .qunit.assertError[{.qetl.transform.apply[`xf_mid;x]};enlist[`other]!enlist .qt.qetl.transform.two_quotes;
        "inputs are named, so a wrongly-named one is refused rather than read positionally"]};

.qt.qetl.transform.test_apply_refuses_output_columns_out_of_order:{[t]
    .qetl.transform.define[`xf_mid;.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;.qt.qetl.transform.good_example[]]];
    .qt.support.set_field[`.qetl.transform.registry;`xf_mid;`fn;{[q] select mid:(bid+ask)%2, sym from q}];
    .qunit.assertError[{.qetl.transform.apply[`xf_mid;x]};enlist[`quotes]!enlist .qt.qetl.transform.two_quotes;
        ".u.upd publishes columns positionally, so order is part of the output schema"]};

.qt.qetl.transform.test_a_clocked_transform_must_be_applied_with_an_instant:{[t]
    d:.qt.qetl.transform.decl[{[q;at] .qt.qetl.transform.mid_fn q};enlist (first .qt.qetl.transform.good_example[]),(enlist `as_of)!enlist 2026.09.17D10:00];
    d[`as_of]:1b;
    .qetl.transform.define[`xf_clock;d];
    .qunit.assertThrows[{.qetl.transform.apply[`xf_clock;x]};enlist[`quotes]!enlist .qt.qetl.transform.two_quotes;"*takes as_of - use*";
        "a transform that needs an instant cannot silently be run without one"]};

/ --- verifying ----------------------------------------------------------------

/ #3261: examples with differing keys (one with a note) are a list of dicts, not a table, and verify's empty case read
/ the first instant with `first exs`as_of`, which threw 'type.
.qt.qetl.transform.test_verify_runs_as_of_examples_whose_keys_differ:{[t]
    e1:(first .qt.qetl.transform.good_example[]),(enlist `as_of)!enlist 2026.09.17D10:00;
    d:.qt.qetl.transform.decl[{[q;at] .qt.qetl.transform.mid_fn q};(e1;e1,enlist[`note]!enlist "a second example, with a note")];
    d[`as_of]:1b;
    .qetl.transform.define[`xf_clock_mixed;d];
    r:@[.qetl.transform.verify;`xf_clock_mixed;{[e] e}];
    .qunit.assertEquals[r`passed;111b;"both examples and the empty case run, and pass"]};

.qt.qetl.transform.test_verify_reports_a_wrong_expected_value_with_the_value:{[t]
    ex:enlist `inputs`expected!(enlist[`quotes]!enlist .qt.qetl.transform.two_quotes;update mid:1.15 1.36 from .qt.qetl.transform.two_mids);
    .qetl.transform.define[`xf_wrong;.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;ex]];
    r:.qetl.transform.verify `xf_wrong;
    / Three separate likes: on this KDB-X build a pattern with more than one
    / `*` other than "*x*" throws 'nyi.
    d:first r`detail;
    .qunit.assertTrue[(not first r`passed) and all d like/: ("*row 1 of mid*";"*expected 1.36*";"*got 1.35*");
        "a mismatch names the row, the column, and both values"]};

.qt.qetl.transform.test_verify_catches_a_clock_in_the_output:{[t]
    ex:enlist `inputs`expected!(enlist[`quotes]!enlist .qt.qetl.transform.two_quotes;([] sym:`EURUSD`GBPUSD; at:2#2026.09.17D10:00));
    d:`inputs`output`fn`examples!(enlist[`quotes]!enlist .qt.qetl.transform.quotes_schema;([] sym:`symbol$(); at:`timestamp$());{[q] select sym, at:.z.p from q};ex);
    .qetl.transform.define[`xf_now;d];
    .qunit.assertEquals[first (.qetl.transform.verify `xf_now)`passed;0b;
        "a transform stamping .z.p cannot reproduce an expected table"]};

/ The repeat check, isolated: the first call matches exactly and only the
/ second differs, which is what a hidden counter or random draw looks like.
.qt.qetl.transform.test_verify_catches_output_that_changes_between_calls:{[t]
    `.qt.qetl.transform.calls set 0;
    fn:{[q] `.qt.qetl.transform.calls set 1+.qt.qetl.transform.calls; update mid:mid+.qt.qetl.transform.calls-1 from .qt.qetl.transform.mid_fn q};
    .qetl.transform.define[`xf_drift;.qt.qetl.transform.decl[fn;.qt.qetl.transform.good_example[]]];
    r:first .qetl.transform.verify `xf_drift;
    .qunit.assertTrue[(not r`passed) and (r`detail) like "not deterministic*";
        "the same inputs must give the same table on a second call"]};

.qt.qetl.transform.test_verify_runs_the_empty_case_every_transform_gets:{[t]
    fn:{[q] if[0=count q; '"empty"]; .qt.qetl.transform.mid_fn q};
    .qetl.transform.define[`xf_noempty;.qt.qetl.transform.decl[fn;.qt.qetl.transform.good_example[]]];
    r:.qetl.transform.verify `xf_noempty;
    .qunit.assertEquals[exec passed from r where example=`empty;enlist 0b;
        "a transform that throws on a window with no rows fails verification without anyone writing that example"]};

.qt.qetl.transform.test_float_columns_compare_within_tolerance:{[t]
    ex:enlist `inputs`expected!(enlist[`quotes]!enlist .qt.qetl.transform.two_quotes;update mid:mid+1e-12 from .qt.qetl.transform.two_mids);
    .qetl.transform.define[`xf_close;.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;ex]];
    .qunit.assertEquals[all (.qetl.transform.verify `xf_close)`passed;1b;
        "a hand-typed decimal within 1e-9 of the computed float matches"]};

.qt.qetl.transform.test_float_columns_differing_beyond_tolerance_do_not_match:{[t]
    ex:enlist `inputs`expected!(enlist[`quotes]!enlist .qt.qetl.transform.two_quotes;update mid:mid+1e-6 from .qt.qetl.transform.two_mids);
    .qetl.transform.define[`xf_far;.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;ex]];
    .qunit.assertEquals[first (.qetl.transform.verify `xf_far)`passed;0b;
        "the tolerance absorbs rounding, not a real difference"]};

.qt.qetl.transform.test_require_verified_names_the_failing_example:{[t]
    ex:enlist `inputs`expected!(enlist[`quotes]!enlist .qt.qetl.transform.two_quotes;update mid:0 0f from .qt.qetl.transform.two_mids);
    .qetl.transform.define[`xf_req;.qt.qetl.transform.decl[.qt.qetl.transform.mid_fn;ex]];
    err:@[.qetl.transform.require_verified;`xf_req;{x}];
    .qunit.assertTrue[err like "transform xf_req failed example 0*";"the refusal names the transform and the example"]};

/ --- passthrough ------------------------------------------------------------

.qt.qetl.transform.test_a_passthrough_returns_its_input:{[t]
    .qetl.transform.passthrough[`xf_pass;`batch;.qt.qetl.transform.quotes_schema;.qt.qetl.transform.two_quotes];
    .qunit.assertEquals[.qetl.transform.apply[`xf_pass;enlist[`batch]!enlist .qt.qetl.transform.two_quotes];.qt.qetl.transform.two_quotes;
        "a pass-through is an explicit, tested identity"]};

/ --- the posbook1 book round trip ----------------------------------------------

/ posbook1 rebuilds its book from the transform's output rather than having
/ the transform mutate a global, so the rebuild has to agree with folding
/ the same fills through .qf.port directly.
.qt.qetl.transform.test_next_book_matches_folding_the_fills_through_qpos:{[t]
    ex:first (.qetl.transform.def[`position])`examples;
    i:ex`inputs;
    out:.qetl.transform.apply[`position;i];
    book:.qpipe.job.posbook.next_book[i`book;out];
    direct:0!.qf.port.apply_fills[1!i`book;i`batch];
    .qunit.assertEquals[`sym xasc book;`sym xasc direct;"the book rebuilt from positions is the book .qf.port folds to"]};

/ #3102 item 51: the matching-types fast path answers as the full check does.
.qt.qetl.transform.test_problems_fast_path_agrees_with_the_full_check:{[t]
    s:.qt.qetl.transform.quotes_schema;
    .qunit.assertEquals[.qetl.transform.problems[s;.qt.qetl.transform.two_quotes;1b];();"a matching table has no problems"];
    .qunit.assertEquals[.qetl.transform.problems[s;.qt.qetl.transform.two_quotes;0b];();"ordered or not"];
    .qunit.assertEquals[.qetl.transform.problems[s;([] sym:`a`b; ask:1 2f; bid:1 2f);1b];enlist "columns out of order: expected sym bid ask, got sym ask bid";"a reordered table is still refused when ordered"];
    .qunit.assertEquals[.qetl.transform.problems[s;([] sym:`a`b; ask:1 2f; bid:1 2f);0b];();"and accepted when not"];
    .qunit.assertEquals[count .qetl.transform.problems[s;([] sym:`a`b; bid:1 2; ask:1 2f);1b];1;"a wrong vector type is refused"];
    g:([] a:`symbol$(); v:());
    .qunit.assertEquals[.qetl.transform.problems[g;([] a:enlist `x; v:enlist 1 2);1b];();"a general column matches a general column"];
    .qunit.assertEquals[.qetl.transform.problems[g;([] a:`symbol$(); v:`long$());1b];();"an empty typed column satisfies a declared general one"]};

/ An absolute 1e-9 called variances four times apart the same, and one fill set's volumes summed in another order different.
.qt.qetl.transform.test_two_floats_are_the_same_value_by_their_size:{[t]
    same:.qetl.transform.same_floats;
    .qunit.assertEquals[same[2e-10 1e-13 4e-18 8.115e-6;8e-10 4e-13 1.6e-17 8.1158e-6];0000b;"small numbers apart by a factor, or a basis point"];
    .qunit.assertEquals[same[2e-10 8.115e-6;2.0000000001e-10 8.1150000001e-6];11b;"and the same to ten digits"];
    .qunit.assertEquals[same[0.3333333333 162.434844 1000;(1%3),(1.0842*149.82),1000.000001];110b;"a typed literal of an ordinary value, as before"];
    .qunit.assertEquals[same[22345679.1 1e12 60000.01;22345679.099999996 1000000000000.0002 60000.02];110b;"a large sum's last digits, not a tick"];
    .qunit.assertEquals[same[0 0 1e-13 1e-9 -1 0;1e-13 2e-10 -1e-13 -1e-9 1 4e-12];101001b;"zero or the other sign only where both are what a subtraction leaves"];
    .qunit.assertEquals[same[0 0 120000.5;1.16e-10 1e-3 120000.5];101b;"a flat position's P&L beside an ordinary one: noise at the column's size, a tenth of a cent not"];
    .qunit.assertEquals[same[2e-10 1e-10;0 0f];00b;"variances lost on one side, in a column of variances"];
    .qunit.assertEquals[same[0 5 0w;1e-10 5 0w];011b;"an infinity does not set the column's size"];
    .qunit.assertEquals[same[0n 0n 1 0w -0w 0w 0w;0n 1 0n 0w -0w -0w 5];1001100b;"a null, and an infinity, is the same as itself alone"];
    .qunit.assertEquals[same[`float$();`float$()];`boolean$();"none"]};

/ The row named is the one that differs, not one whose noise around 0 only its column's size excuses.
.qt.qetl.transform.test_the_first_row_that_differs_is_named_judged_beside_its_column:{[t]
    d:.qetl.transform.differences[([] pnl:0 5000 7f);([] pnl:1e-9 5000 8f)];
    .qunit.assertTrue[(first d) like "*first at row 2 of pnl: expected 7f, got 8f";first d]};
