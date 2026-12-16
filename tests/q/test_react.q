// test_react.q - tests for src/etl/core/react.q (.qetl.reaction), the publication
// event that recomputes a dataset when the one it reads is published.
//
// The tests that matter are the three the header names as properties, because
// each is a way this could be quietly wrong rather than visibly broken:
//
//   a cascade is a LOOP, not recursion - so a chain cannot blow the stack
//   a failing reaction does not fail the publication that already happened
//   a cycle terminates rather than spinning
//
// Plus the one that makes it useful at all: a real worker run fires the event
// with the window it actually published.
//
// Load src/init.q, src/etl/init.q, tests/lib/qunit.q and tests/lib/support.q
// before this file.


.qt.qetl.reaction.d:{[n] 2026.09.10D00:00:00.000000000+(n*1D)}

/ Every reaction here records into this, rather than each test inventing its
/ own global: a handler cannot close over a local (q lambdas do not capture),
/ so the record has to be a global somewhere.
.qt.qetl.reaction.fired:()

/ The datasets these tests react to (`a, `b, `upstream, ...) are invented,
/ and .qetl.reaction.register refuses one no bounded worker fills (#531). So
/ `fillable` is stubbed per test to add them to the real list, and restored
/ after - a stub here rather than a test-mode switch in react.q, which would
/ be a way to turn the refusal off in production.
.qt.qetl.reaction.real_fillable:.qetl.reaction.fillable
.qt.qetl.reaction.invented:`a`b`c`upstream`invented_dataset
.qt.qetl.reaction.setUp_fillable:{[] .qetl.reaction.fillable:{[] .qt.qetl.reaction.real_fillable[],.qt.qetl.reaction.invented};}
.qt.qetl.reaction.tearDown_fillable:{[] .qetl.reaction.fillable:.qt.qetl.reaction.real_fillable;}

.qt.qetl.reaction.setUp_fresh:{[]
    .qetl.reaction.reset[];
    `.qt.qetl.reaction.fired set ();
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

/ A handler that records it ran. Built by name so several reactions can be
/ told apart in `fired`.
.qt.qetl.reaction.recorder:{[nm] {[nm;ds;f;t] `.qt.qetl.reaction.fired set .qt.qetl.reaction.fired,enlist (nm;ds;f;t)}[nm]}

/ --- registering ----------------------------------------------------------

.qt.qetl.reaction.test_a_reaction_registers_and_is_listed:{[t]
    .qetl.reaction.on[`a;`r1;.qt.qetl.reaction.recorder`r1];
    .qunit.assertEquals[exec name from .qetl.reaction.for_dataset `a;enlist `r1;
        "a registered reaction is listed for its dataset"]};

/ Re-registering REPLACES. The first version of `on` compared the parameter
/ to the column of the same name - inside a where-clause both sides resolve
/ to the COLUMN, so the filter matched nothing and appended a second handler.
/ Measured, not theorised: the smoke run showed r1 twice.
.qt.qetl.reaction.test_reregistering_replaces_rather_than_adding:{[t]
    .qetl.reaction.on[`a;`r1;.qt.qetl.reaction.recorder`first];
    .qetl.reaction.on[`a;`r1;.qt.qetl.reaction.recorder`second];
    .qetl.reaction.notify[`a;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]];
    .qunit.assertEquals[(count .qetl.reaction.for_dataset `a;.qt.qetl.reaction.fired[;0]);(1;enlist `second);
        "the second registration replaces the first, and only it runs"]};

.qt.qetl.reaction.test_a_handler_of_the_wrong_arity_is_refused_at_registration:{[t]
    / Not at the first publication, which may be hours later and would be
    / attributed to the upstream job rather than to this wiring.
    .qunit.assertError[{.qetl.reaction.on[`a;`bad;x]};{[ds;f] ds};
        "a handler must take (dataset;range_from;range_to)"]};

/ #531: a dataset no bounded worker fills would register and never fire -
/ refused at registration, by every way to register, not only by the scaffold.
.qt.qetl.reaction.test_a_dataset_no_bounded_worker_fills_is_refused_by_on:{[t]
    .qunit.assertThrows[{.qetl.reaction.on[`quote;`r1;x]};.qt.qetl.reaction.recorder`r1;
        "on: r1 watches quote, which no bounded worker fills*";
        "quote is published by streaming jobs only, so a reaction on it would never run"]};

.qt.qetl.reaction.test_a_dataset_no_bounded_worker_fills_is_refused_by_on_writing:{[t]
    .qunit.assertThrows[{.qetl.reaction.on_writing[`nosuchdataset;`r1;`out;x]};.qt.qetl.reaction.recorder`r1;
        "*no bounded worker fills*";"on_writing is held to the same rule as on"]};

.qt.qetl.reaction.test_a_dataset_no_bounded_worker_fills_is_refused_by_on_worker:{[t]
    .qunit.assertThrows[
        {.qetl.reaction.on_worker[`quote;`demo_deals_backfill;x]};
        {[f;tt] `source_version`range_from`range_to!(`v1;f;tt)};
        "*no bounded worker fills*";"on_worker is held to the same rule as on"]};

.qt.qetl.reaction.test_a_refused_reaction_is_not_registered:{[t]
    @[{.qetl.reaction.on[`quote;`r1;x]};.qt.qetl.reaction.recorder`r1;{[e] ::}];
    .qunit.assertEquals[count .qetl.reaction.for_dataset `quote;0;"the refusal stores nothing"]};

.qt.qetl.reaction.test_fillable_is_what_the_bounded_workers_fill:{[t]
    real:.qt.qetl.reaction.real_fillable[];
    .qunit.assertEquals[(`demo_deals in real;`quote in real);(1b;0b);
        "demo_deals_backfill fills demo_deals; no worker fills quote"]};

/ #541: a reaction reads what was published through `published`, not the
/ dataset by name, because under .qetl.io.hdb there is no table to name.
.qt.qetl.reaction.test_published_hands_a_handler_the_rows_of_its_notification:{[t]
    `.qt.qetl.reaction.seen set ();
    .qetl.reaction.on[`a;`reader;{[ds;f;tt] `.qt.qetl.reaction.seen set .qetl.reaction.published[]}];
    rows:([] x:1 2 3);
    .qetl.reaction.notify_rows[`a;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2];rows];
    .qunit.assertEquals[.qt.qetl.reaction.seen;rows;"the handler read exactly the rows the notification carried"]};

.qt.qetl.reaction.test_published_refuses_outside_a_reaction:{[t]
    .qunit.assertThrows[{.qetl.reaction.published[]};::;
        "published: only a reaction's handler*";"there is no publication to read outside a dispatch"]};

.qt.qetl.reaction.test_published_refuses_a_notification_that_carried_no_rows:{[t]
    / A bare notify has no rows; the handler's refusal is recorded, not an empty table.
    .qetl.reaction.on[`a;`reader;{[ds;f;tt] .qetl.reaction.published[]}];
    .qetl.reaction.notify[`a;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]];
    .qunit.assertTrue[(exec last detail from .qetl.reaction.history) like "published: this notification carried no rows*";
        "a handler asking for rows a bare notify never sent is refused, naming why"]};

.qt.qetl.reaction.test_each_cascaded_notification_keeps_its_own_rows:{[t]
    `.qt.qetl.reaction.seen set ();
    .qetl.reaction.on[`a;`to_b;{[ds;f;tt] .qetl.reaction.notify_rows[`b;f;tt;([] y:10 20)]}];
    .qetl.reaction.on[`b;`reader;{[ds;f;tt] `.qt.qetl.reaction.seen set .qetl.reaction.published[]}];
    .qetl.reaction.notify_rows[`a;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2];([] x:1 2 3)];
    .qunit.assertEquals[.qt.qetl.reaction.seen;([] y:10 20);"a downstream reaction reads its own publication, not the upstream one"]};

.qt.qetl.reaction.test_off_stops_one_reaction_and_leaves_the_others:{[t]
    .qetl.reaction.on[`a;`keep;.qt.qetl.reaction.recorder`keep];
    .qetl.reaction.on[`a;`drop;.qt.qetl.reaction.recorder`drop];
    .qetl.reaction.off[`a;`drop];
    .qetl.reaction.notify[`a;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]];
    .qunit.assertEquals[.qt.qetl.reaction.fired[;0];enlist `keep;"only the remaining reaction runs"]};

/ --- notifying ------------------------------------------------------------

.qt.qetl.reaction.test_a_notification_carries_the_range:{[t]
    / The whole reason this is an event rather than a poll: the handler is
    / told WHAT changed, so it can recompute that range instead of diffing a
    / ledger to find it.
    .qetl.reaction.on[`a;`r1;.qt.qetl.reaction.recorder`r1];
    .qetl.reaction.notify[`a;.qt.qetl.reaction.d[3];.qt.qetl.reaction.d[4]];
    .qunit.assertEquals[first .qt.qetl.reaction.fired;(`r1;`a;.qt.qetl.reaction.d[3];.qt.qetl.reaction.d[4]);
        "the handler receives the dataset and the published range"]};

.qt.qetl.reaction.test_a_dataset_with_no_reaction_is_a_no_op:{[t]
    .qunit.assertEquals[.qetl.reaction.notify[`nobody_cares;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]];0;
        "publishing a dataset nothing reads runs nothing and does not throw"]};

.qt.qetl.reaction.test_every_reaction_on_a_dataset_runs:{[t]
    .qetl.reaction.on[`a;`one;.qt.qetl.reaction.recorder`one];
    .qetl.reaction.on[`a;`two;.qt.qetl.reaction.recorder`two];
    .qetl.reaction.notify[`a;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]];
    .qunit.assertEquals[asc .qt.qetl.reaction.fired[;0];`one`two;"two consumers of one dataset both hear about it"]};

/ --- the three properties -------------------------------------------------

/ A -> B: the reaction on `a` publishes `b`, which has its own reaction.
/ Both must run, and the second must run from the DRAIN rather than nested
/ inside the first - which is what keeps a chain flat.
.qt.qetl.reaction.test_a_cascade_runs_the_whole_chain:{[t]
    .qetl.reaction.on[`a;`a_to_b;{[ds;f;t] .qetl.reaction.notify_from_here[`b;f;t]}];
    .qetl.reaction.on[`b;`b_done;.qt.qetl.reaction.recorder`b_done];
    .qetl.reaction.notify[`a;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]];
    .qunit.assertEquals[.qt.qetl.reaction.fired[;0];enlist `b_done;
        "publishing a triggers b's reaction, with a's range carried through"]};

.qt.qetl.reaction.test_a_cascade_does_not_nest:{[t]
    / The property, asserted on the QUEUE rather than on the result: while a
    / handler runs, `draining` is set, so its own notification is appended
    / and returns 0 instead of starting a second drain. Recursion would
    / return 1 here and grow the stack on a long chain.
    .qetl.reaction.on[`a;`a_to_b;{[ds;f;t]
        `.qt.qetl.reaction.fired set .qt.qetl.reaction.fired,enlist (`inner_return;.qetl.reaction.notify_from_here[`b;f;t];0N;0N)}];
    .qetl.reaction.on[`b;`b_done;.qt.qetl.reaction.recorder`b_done];
    .qetl.reaction.notify[`a;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]];
    .qunit.assertEquals[(first .qt.qetl.reaction.fired)1;0;
        "a notification raised inside a handler is queued, not run nested"]};

.qt.qetl.reaction.test_a_cycle_terminates:{[t]
    / a -> b -> a. .qetl.dag.topological refuses a cycle at registration, but a
    / handler can publish anywhere, so the runtime needs its own guard: the
    / same (dataset;range) is dispatched at most once per drain.
    .qetl.reaction.on[`a;`to_b;{[ds;f;t] .qetl.reaction.notify_from_here[`b;f;t]}];
    .qetl.reaction.on[`b;`to_a;{[ds;f;t] .qetl.reaction.notify_from_here[`a;f;t]}];
    .qetl.reaction.notify[`a;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]];
    .qunit.assertEquals[count select from .qetl.reaction.history where outcome=`ok;2;
        "a -> b -> a settles after each fires once rather than spinning"]};

/ #2332: the guard keys a publication, not only its window. Partitions of one
/ dataset - and two releases of one partition - publishing the same window in
/ one drain are distinct events and each reaches the handler once; the exact
/ same publication queued twice is still dispatched once.
.qt.qetl.reaction.test_same_window_publications_of_other_partitions_each_fire_once:{[t]
    .qetl.reaction.on[`a;`by_part;{[ds;f;t] `.qt.qetl.reaction.fired set .qt.qetl.reaction.fired,first .qetl.reaction.published[]`sym}];
    .qetl.reaction.on[`upstream;`fan_out;{[ds;f;t]
        {[f;t;p;v] .qetl.reaction.notify_published_for[`a;p;v;f;t;([] sym:enlist p);::]}[f;t] .' (`EURUSD`v1;`USDJPY`v1;`EURUSD`v2;`EURUSD`v1)}];
    .qetl.reaction.notify[`upstream;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]];
    .qunit.assertEquals[(.qt.qetl.reaction.fired;count select from .qetl.reaction.history where name=`by_part, outcome=`ok);
        (`EURUSD`USDJPY`EURUSD;3);
        "EURUSD, USDJPY and EURUSD's second release each fired once; the repeat of EURUSD v1 did not"]};

.qt.qetl.reaction.test_the_same_range_fires_again_on_a_later_publication:{[t]
    / The cycle guard is per-drain on purpose. Publishing the same range
    / again later is a NEW event - a restatement, say - and must fire.
    .qetl.reaction.on[`a;`r1;.qt.qetl.reaction.recorder`r1];
    .qetl.reaction.notify[`a;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]];
    .qetl.reaction.notify[`a;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]];
    .qunit.assertEquals[count .qt.qetl.reaction.fired;2;"the guard bounds one cascade, not the future"]};

.qt.qetl.reaction.test_a_runaway_chain_is_refused_at_max_depth:{[t]
    / Every publication is a new range, so the per-drain guard never bites:
    / depth is what stops this one.
    .qetl.reaction.on[`a;`deeper;{[ds;f;t] .qetl.reaction.notify_from_here[`a;f+1D;t+1D]}];
    .qetl.reaction.notify[`a;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]];
    .qunit.assertEquals[count select from .qetl.reaction.history where outcome=`refused;1;
        "the chain stops at max_depth and says so rather than running forever"]};

.qt.qetl.reaction.test_a_failing_reaction_is_recorded_not_thrown:{[t]
    .qetl.reaction.on[`a;`bad;{[ds;f;t] '"boom"}];
    r:@[{.qetl.reaction.notify[`a;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]]};::;{`threw}];
    .qunit.assertEquals[(r;exec first detail from .qetl.reaction.history where outcome=`failed);(1;"boom");
        "the failure is recorded and the notification returns normally"]};

.qt.qetl.reaction.test_a_failing_reaction_does_not_stop_the_others:{[t]
    .qetl.reaction.on[`a;`bad;{[ds;f;t] '"boom"}];
    .qetl.reaction.on[`a;`good;.qt.qetl.reaction.recorder`good];
    .qetl.reaction.notify[`a;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]];
    .qunit.assertEquals[.qt.qetl.reaction.fired[;0];enlist `good;
        "one broken consumer does not deprive the rest of the event"]};

/ --- the DAG wiring -------------------------------------------------------

.qt.qetl.reaction.test_dag_consumers_names_who_reads_a_dataset:{[t]
    .qetl.dag.adopt_all[];
    .qunit.assertEquals[.qetl.reaction.dag_consumers `nothing_reads_this;`$();
        "a dataset no job reads has no consumers, which is not an error"]};

.qt.qetl.reaction.test_the_audit_reports_a_reaction_no_job_declares:{[t]
    .qetl.dag.adopt_all[];
    .qetl.reaction.on[`invented_dataset;`r1;.qt.qetl.reaction.recorder`r1];
    .qunit.assertTrue[`invented_dataset in .qetl.reaction.audit[]`undeclared;
        "a reaction on a dataset the graph does not know is reported, not refused"]};

.qt.qetl.reaction.test_the_audit_runs_when_every_dataset_is_wired:{[t]
    / The healthy case threw 'type: (!). flip () over no unwired datasets.
    / An empty graph and one reaction is the smallest tree with nothing
    / unwired; tearDown_graph rebuilds the real graph after.
    .qetl.dag.reset[];
    .qetl.reaction.on[`demo_deals;`wired;.qt.qetl.reaction.recorder`wired];
    a:.qetl.reaction.audit[];
    .qunit.assertEquals[(count a`unwired;type key a`unwired);(0;11h);
        "nothing unwired is an empty symbol-keyed dict, not an error"]};

/ #1099: an outcome answers `pending` for the partition and release it was
/ recorded for, and no other - a success for one partition's window used to
/ satisfy every partition's.
.qt.qetl.reaction.test_an_outcome_answers_only_its_own_partition_and_release:{[t]
    .qetl.reaction.reset_outcomes[];
    .qetl.coverage.init_ledger[];
    item:{[part;version] `dataset`partition`source_version`range_from`range_to`depth!(`ds;part;version;2026.09.11D00:00;2026.09.12D00:00;0)};
    .qetl.reaction.record[item[`EURUSD;`v1];`r;`ok;""];
    o:.qetl.reaction.outcomes[];
    .qunit.assertEquals[exec (partition;source_version) from o where name=`r;(enlist `EURUSD;enlist `v1);
        "the outcome carries the partition and release it answers"];
    .qetl.reaction.reset_outcomes[]};

.qt.qetl.reaction.test_another_partitions_success_does_not_settle_this_ones_window:{[t]
    .qetl.reaction.reset_outcomes[];
    .qt.support.reset_coverage_ledger[];
    .qetl.reaction.on[`demo_deals;`r1099;{[ds;f;t] }];
    f:2026.09.11D00:00; to:2026.09.12D00:00;
    .qetl.coverage.stage_completion[`demo_deals;`EURUSD;`v1;f;to;1];
    item:{[part] `dataset`partition`source_version`range_from`range_to`depth!(`demo_deals;part;`v1;2026.09.11D00:00;2026.09.12D00:00;0)};
    / a lambda of the window, called with it - a fully applied projection
    / would run here, once
    owed:{[f;to] count select from .qetl.reaction.pending[`demo_deals;`EURUSD;`v1;f;to] where name=`r1099};
    .qetl.reaction.record[item `GBPUSD;`r1099;`ok;""];
    .qunit.assertEquals[owed[f;to];1;"GBPUSD's success is not EURUSD's"];
    .qetl.reaction.record[item `EURUSD;`r1099;`ok;""];
    .qunit.assertEquals[owed[f;to];0;"its own is"];
    .qetl.reaction.reset_outcomes[]};

/ #3318: four of pending's filters - the window bounds, the outcome's recency,
/ the partition of the claims and whether a claim is still current - were
/ unguarded, because every test above has one window, one partition and no
/ restatement. Each test below breaks one of those.

/ The owed windows' start dates, for the reaction named.
.qt.qetl.reaction.owed_days:{[part;nm;f;to] exec `date$range_from from .qetl.reaction.pending[`demo_deals;part;`v1;f;to] where name=nm}

.qt.qetl.reaction.test_an_ok_over_one_window_settles_only_that_window:{[t]
    .qetl.reaction.reset_outcomes[];
    .qt.support.reset_coverage_ledger[];
    d:.qt.qetl.reaction.d;
    .qetl.reaction.on[`demo_deals;`r3318;{[ds;f;t] }];
    .qetl.coverage.stage_completion[`demo_deals;`;`v1;d 1;d 2;10];
    .qetl.coverage.stage_completion[`demo_deals;`;`v1;d 2;d 3;10];
    .qunit.assertEquals[.qt.qetl.reaction.owed_days[`;`r3318;d 1;d 3];`date$d 1 2;"both windows are owed"];
    .qetl.reaction.record[`dataset`partition`source_version`range_from`range_to`depth!(`demo_deals;`;`v1;d 1;d 2;0);`r3318;`ok;""];
    .qunit.assertEquals[.qt.qetl.reaction.owed_days[`;`r3318;d 1;d 3];enlist `date$d 2;"day 1's success settles day 1, not day 2"];
    .qetl.reaction.reset_outcomes[]};

.qt.qetl.reaction.test_a_window_republished_after_its_ok_is_owed_again:{[t]
    .qetl.reaction.reset_outcomes[];
    .qt.support.reset_coverage_ledger[];
    d:.qt.qetl.reaction.d;
    .qetl.reaction.on[`demo_deals;`r3318;{[ds;f;t] }];
    .qetl.coverage.stage_completion[`demo_deals;`;`v1;d 1;d 2;10];
    .qetl.reaction.record[`dataset`partition`source_version`range_from`range_to`depth!(`demo_deals;`;`v1;d 1;d 2;0);`r3318;`ok;""];
    .qunit.assertEquals[count .qt.qetl.reaction.owed_days[`;`r3318;d 1;d 2];0;"the reaction ran over the window"];
    .qetl.coverage.supersede[`demo_deals;`;`v1;d 1;d 2];
    .qetl.coverage.stage_completion[`demo_deals;`;`v1;d 1;d 2;12];
    .qunit.assertEquals[.qt.qetl.reaction.owed_days[`;`r3318;d 1;d 2];enlist `date$d 1;
        "restated and republished: the ok describes the old release, so the window is owed again"];
    .qetl.reaction.reset_outcomes[]};

.qt.qetl.reaction.test_a_partition_never_published_owes_nothing:{[t]
    .qetl.reaction.reset_outcomes[];
    .qt.support.reset_coverage_ledger[];
    d:.qt.qetl.reaction.d;
    .qetl.reaction.on[`demo_deals;`r3318;{[ds;f;t] }];
    .qetl.coverage.stage_completion[`demo_deals;`EURUSD;`v1;d 1;d 2;10];
    .qunit.assertEquals[.qt.qetl.reaction.owed_days[`EURUSD;`r3318;d 1;d 2];enlist `date$d 1;"EURUSD was published, so it owes"];
    .qunit.assertEquals[count .qt.qetl.reaction.owed_days[`USDJPY;`r3318;d 1;d 2];0;"USDJPY was not, so it owes nothing"];
    .qetl.reaction.reset_outcomes[]};

.qt.qetl.reaction.test_a_withdrawn_window_owes_nothing:{[t]
    .qetl.reaction.reset_outcomes[];
    .qt.support.reset_coverage_ledger[];
    d:.qt.qetl.reaction.d;
    .qetl.reaction.on[`demo_deals;`r3318;{[ds;f;t] }];
    .qetl.coverage.stage_completion[`demo_deals;`;`v1;d 1;d 2;10];
    .qetl.coverage.supersede[`demo_deals;`;`v1;d 1;d 2];
    .qunit.assertEquals[count .qt.qetl.reaction.owed_days[`;`r3318;d 1;d 2];0;"a superseded claim is no data to react to"];
    .qetl.reaction.reset_outcomes[]};

.qt.qetl.reaction.test_an_outcome_ledger_from_before_1099_reads_as_unknown_identity:{[t]
    .qetl.reaction.reset_outcomes[];
    old:([] dataset:enlist `ds; name:enlist `r; range_from:enlist 2026.09.11D00:00; range_to:enlist 2026.09.12D00:00;
        outcome:enlist `ok; at:enlist .z.p);
    .qetl.job.bounded.state.durable_set[.qetl.reaction.outcomes_path[];old];
    o:.qetl.reaction.outcomes[];
    .qunit.assertEquals[cols o;cols .qetl.reaction.empty_outcomes[];"read in today's shape"];
    .qunit.assertEquals[exec (partition;source_version) from o;(enlist `;enlist `);"proving nothing for a specific partition or release"];
    .qetl.reaction.reset_outcomes[]};

/ #1100: a durable `ok` settles a window only for the handler revision that
/ produced it.
.qt.qetl.reaction.test_a_changed_handler_revision_owes_its_windows_again:{[t]
    .qetl.reaction.reset_outcomes[];
    .qt.support.reset_coverage_ledger[];
    .qetl.reaction.on[`demo_deals;`r1100;{[ds;f;t] }];
    .qetl.reaction.revise[`demo_deals;`r1100;`v1];
    f:2026.09.11D00:00; to:2026.09.12D00:00;
    .qetl.coverage.stage_completion[`demo_deals;`;`v1;f;to;1];
    item:`dataset`partition`source_version`range_from`range_to`depth!(`demo_deals;`;`v1;f;to;0);
    owed:{[f;to] count select from .qetl.reaction.pending[`demo_deals;`;`v1;f;to] where name=`r1100};
    .qetl.reaction.record[item;`r1100;`ok;""];
    .qunit.assertEquals[exec revision from .qetl.reaction.outcomes[] where name=`r1100;enlist `v1;
        "the outcome carries the revision it ran under"];
    .qunit.assertEquals[owed[f;to];0;"the same revision owes nothing"];
    .qetl.reaction.on[`demo_deals;`r1100;{[ds;f;t] }];
    .qetl.reaction.revise[`demo_deals;`r1100;`v1];
    .qunit.assertEquals[owed[f;to];0;"re-registering under the same revision owes nothing"];
    .qetl.reaction.revise[`demo_deals;`r1100;`v2];
    .qunit.assertEquals[owed[f;to];1;"a new revision owes the window again"];
    .qetl.reaction.record[item;`r1100;`ok;""];
    .qunit.assertEquals[owed[f;to];0;"and is settled by its own success"];
    .qetl.reaction.reset_outcomes[]};

.qt.qetl.reaction.test_revise_refuses_what_it_cannot_name:{[t]
    .qetl.reaction.on[`demo_deals;`r1100;{[ds;f;t] }];
    .qunit.assertThrows[{.qetl.reaction.revise[`demo_deals;`r1100;"v2"]};();"revise: revision must be a symbol";"a string is not a revision"];
    .qunit.assertThrows[{.qetl.reaction.revise[`demo_deals;`nope;`v2]};();"revise: nope is not a reaction on demo_deals";"an unregistered reaction"]};

.qt.qetl.reaction.test_an_outcome_ledger_from_before_1100_reads_as_an_unrevised_one:{[t]
    .qetl.reaction.reset_outcomes[];
    old:([] dataset:enlist `ds; partition:enlist `; source_version:enlist `; name:enlist `r;
        range_from:enlist 2026.09.11D00:00; range_to:enlist 2026.09.12D00:00; outcome:enlist `ok; at:enlist .z.p);
    .qetl.job.bounded.state.durable_set[.qetl.reaction.outcomes_path[];old];
    o:.qetl.reaction.outcomes[];
    .qunit.assertEquals[(cols o;exec revision from o);(cols .qetl.reaction.empty_outcomes[];enlist `);"null revision, today's shape"];
    .qetl.reaction.reset_outcomes[]};

.qt.qetl.reaction.test_history_keeps_the_most_recent_outcomes:{[t]
    keep:.qetl.reaction.history_limit;
    .qetl.reaction.history_limit:3;
    .qetl.reaction.history:.qetl.reaction.empty_history[];
    item:`dataset`partition`source_version`range_from`range_to`depth!(`ds;`;`v1;0Np;0Np;0);
    {[item;x] .qetl.reaction.record[item;`r;`ok;string x]}[item] each til 5;
    .qetl.reaction.history_limit:keep;
    .qunit.assertEquals[exec detail from .qetl.reaction.history;string 2 3 4;
        "the newest three survive - not the first three, with every later outcome dropped"]};

/ Rebuild the graph after tests that reset it, and clear the test reactions
/ they registered: the job graph is process-wide, so a namespace that left it
/ empty would take the next suite's ground out from under it.
.qt.qetl.reaction.tearDown_graph:{[] .qetl.reaction.reset[]; .qetl.dag.adopt_all[];}

/ Put the tree's own reactions back when the suite ends. Its tests reset the
/ registry and never restore what src/etl/reactions declares, so a suite that
/ runs after this one and drives a bounded worker fires no reaction: the
/ coverage lane saw rebuild_positions' handler never entered once suites ran in
/ name order (#1412) rather than in the old hand-kept one, which happened to
/ put the workers first. The registry is put back AS IT WAS, not rebuilt by
/ loading the declarations again - that would replace the handler the coverage
/ tool had instrumented with a copy it cannot see.
.qt.qetl.reaction.beforeNamespace_keep_reactions:{[] .qt.qetl.reaction.kept:.qetl.reaction.reactions;}
.qt.qetl.reaction.afterNamespace_restore_reactions:{[]
    .qetl.reaction.reactions:.qt.qetl.reaction.kept;
    .qetl.dag.adopt_all[];}

/ --- reactions in the job graph -------------------------------------------

.qt.qetl.reaction.test_a_plain_reaction_declares_no_output_and_is_a_terminal_node:{[t]
    / Not left OUT of the graph: a graph that omitted it would show the
    / dataset as a sink - "nothing consumes this" - which is a stronger and
    / wronger claim than "something consumes this and did not say what it
    / writes".
    .qetl.dag.reset[];
    .qetl.reaction.on[`a;`glance;{[ds;f;t] 1}];
    .qetl.dag.adopt_reactions[];
    d:.qetl.dag.def .qetl.dag.reaction_job[`a;`glance];
    .qunit.assertEquals[(d`kind;d`inputs;d`outputs);(`reaction;enlist `a;`$());
        "a plain reaction reads the dataset it watches and claims to write nothing"]};

.qt.qetl.reaction.test_a_declared_output_becomes_a_graph_edge:{[t]
    .qetl.dag.reset[];
    .qetl.reaction.on_writing[`a;`build_b;`b;{[ds;f;t] 1}];
    .qetl.dag.adopt_reactions[];
    .qunit.assertEquals[.qetl.dag.producers `b;enlist .qetl.dag.reaction_job[`a;`build_b];
        "what the reaction says it writes makes it a producer of that dataset"]};

.qt.qetl.reaction.test_two_reactions_of_one_name_on_different_datasets_are_two_nodes:{[t]
    / A reaction name is unique per DATASET, not globally, so the node's
    / identity has to carry both or two `rebuild`s collapse into one node
    / and the graph quietly loses an edge.
    .qetl.dag.reset[];
    .qetl.reaction.on_writing[`a;`rebuild;`out_a;{[ds;f;t] 1}];
    .qetl.reaction.on_writing[`b;`rebuild;`out_b;{[ds;f;t] 1}];
    .qetl.dag.adopt_reactions[];
    .qunit.assertEquals[asc exec job from .qetl.dag.registry[] where kind=`reaction;
        asc .qetl.dag.reaction_job'[`a`b;`rebuild`rebuild];
        "the dataset is part of a reaction node's identity"]};

/ THE POINT OF PUTTING REACTIONS IN THE GRAPH. Without this a reactive cycle
/ survives until max_depth stops it at RUNTIME, after it has half-run; with
/ it, the wiring is refused when the graph is built, and the message names
/ the reactions rather than leaving them to be traced by hand.
.qt.qetl.reaction.test_a_reactive_cycle_is_refused_by_the_graph:{[t]
    .qetl.dag.reset[];
    .qetl.reaction.on_writing[`a;`to_b;`b;{[ds;f;t] 1}];
    .qetl.reaction.on_writing[`b;`to_a;`a;{[ds;f;t] 1}];
    .qetl.dag.adopt_reactions[];
    err:@[{.qetl.dag.topological[]; ""};::;{x}];
    .qunit.assertTrue[(err like "*cycle*") and err like "*a~to_b*";  / two likes: >1 inner * throws 'nyi
        "the cycle is refused at graph time and names the reactions in it"]};

/ #1090: the load path runs this check, so a cyclic pair must make it throw,
/ and the registry must be left as it was whether or not it threw.
.qt.qetl.reaction.test_the_load_time_check_refuses_a_reactive_cycle:{[t]
    .qetl.reaction.on_writing[`a;`to_b;`b;{[ds;f;t] 1}];
    .qetl.reaction.on_writing[`b;`to_a;`a;{[ds;f;t] 1}];
    keep:.qetl.dag.jobs;
    .qunit.assertThrows[{.qetl.dag.check_acyclic[]};::;"*cycle among*";
        "a cyclic on_writing pair is refused by the check init.q runs after loading"];
    .qunit.assertEquals[.qetl.dag.jobs;keep;"a refused check leaves the graph registry untouched"]};

.qt.qetl.reaction.test_the_load_time_check_passes_an_acyclic_graph:{[t]
    .qetl.reaction.on_writing[`a;`to_b;`b;{[ds;f;t] 1}];
    keep:.qetl.dag.jobs;
    n:.qetl.dag.check_acyclic[];
    .qunit.assertEquals[(n>0;.qetl.dag.jobs);(1b;keep);
        "an acyclic graph returns its job count and is not left populated"]};

.qt.qetl.reaction.test_a_worker_reaction_derives_its_output_rather_than_claiming_it:{[t]
    / The case that keeps dag.q's "derive, never re-declare" rule: the output
    / is read from the worker's own declaration, so the graph entry cannot
    / disagree with what the worker does.
    .qetl.reaction.on_worker[`upstream;`demo_deals_backfill;{[f;tt] `source_version`range_from`range_to!(`v1;f;tt)}];
    r:first select outputs, derived from .qetl.reaction.for_dataset `upstream;
    .qunit.assertEquals[(r`outputs;r`derived);(enlist (.qetl.job.bounded.def `demo_deals_backfill)`dataset;1b);
        "on_worker reads the target from .qetl.job.bounded rather than being told it"]};

.qt.qetl.reaction.test_an_asserted_output_is_reported_as_such:{[t]
    .qetl.reaction.on_writing[`a;`claims;`b;{[ds;f;t] 1}];
    .qetl.reaction.on_worker[`upstream;`demo_deals_backfill;{[f;tt] `source_version`range_from`range_to!(`v1;f;tt)}];
    a:.qetl.reaction.audit[]`asserted;
    .qunit.assertEquals[(.qetl.dag.reaction_job[`a;`claims] in a;
                         .qetl.dag.reaction_job[`upstream;`demo_deals_backfill] in a);(1b;0b);
        "a claimed edge is listed and a derived one is not, so a drawing can tell them apart"]};

.qt.qetl.reaction.test_a_worker_reaction_refuses_an_unregistered_worker:{[t]
    .qunit.assertError[{.qetl.reaction.on_worker[`a;x;{[f;tt] 1}]};`never_defined;
        "the output cannot be derived from a worker that does not exist"]};

.qt.qetl.reaction.test_a_worker_reaction_refuses_a_spec_function_of_the_wrong_arity:{[t]
    .qunit.assertError[{.qetl.reaction.on_worker[`a;`demo_deals_backfill;x]};{[f] f};
        "spec_fn is called with the published range, so it takes exactly two arguments"]};

.qt.qetl.reaction.test_on_writing_refuses_a_non_symbol_output:{[t]
    .qunit.assertError[{.qetl.reaction.on_writing[`a;`bad;x;{[ds;f;t] 1}]};"positions";
        "a string output would name no dataset the graph could match"]};

/ A reaction registered through on_worker actually RUNS the worker - the
/ wiring is not merely a graph entry.
.qt.qetl.reaction.test_a_worker_reaction_runs_that_worker:{[t]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    .qt.support.reset_coverage_ledger[];
    .qetl.job.bounded.state.release_lock `demo_deals_backfill;
    .qetl.job.bounded.state.clear_checkpoint `demo_deals_backfill;
    `demo_deals set 0#.qpipe.source.demo_deals.fixture[];
    .qetl.reaction.on_worker[`upstream;`demo_deals_backfill;
        {[f;tt] `source_version`range_from`range_to!(`rx_worker;f;tt)}];
    .qetl.reaction.notify[`upstream;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[4]];
    .qunit.assertEquals[(count value `demo_deals;exec first outcome from .qetl.reaction.history);(3;`ok);
        "publishing upstream ran the downstream worker over the published range"]};

/ #3261: the worker an on_worker reaction runs published at depth 0 - isolate reset the depth - so a cascade through
/ on_worker reactions recursed for ever and max_depth never bit. Its publications are one hop below the reaction.
.qt.qetl.reaction.test_a_worker_reactions_publications_are_one_hop_deeper:{[t]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    .qt.support.reset_coverage_ledger[];
    .qetl.job.bounded.state.release_lock `demo_deals_backfill;
    .qetl.job.bounded.state.clear_checkpoint `demo_deals_backfill;
    `demo_deals set 0#.qpipe.source.demo_deals.fixture[];
    .qetl.reaction.on_worker[`upstream;`demo_deals_backfill;
        {[f;tt] `source_version`range_from`range_to!(`rx_worker;f;tt)}];
    .qetl.reaction.on[`demo_deals;`depth_probe;{[ds;f;tt] .qt.qetl.reaction.fired,:.qetl.reaction.depth_now}];
    .qetl.reaction.notify[`upstream;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[4]];
    .qunit.assertTrue[$[count .qt.qetl.reaction.fired; all 1=.qt.qetl.reaction.fired; 0b];"the reaction on the worker's dataset runs at depth 1"];
    .qunit.assertEquals[.qetl.reaction.depth_base;0;"and the base is put back once the worker is done"]};

/ #3261: reset_outcomes ran `rm -f <path>*` unquoted: under a status directory with a space it removed an unrelated
/ file named by the path's first word and left the ledger in place.
.qt.qetl.reaction.test_reset_outcomes_quotes_a_path_with_a_space:{[t]
    victim:"build/rx-3261-victim";
    dir:victim," space";
    system"rm -rf ",.qetl.job.bounded.state.shell_word dir;
    system"mkdir -p ",.qetl.job.bounded.state.shell_word dir;
    (hsym `$victim) 0: enlist "unrelated";
    setenv[`UQF_STATUS_DIR;dir];
    .qetl.job.bounded.state.durable_set[.qetl.reaction.outcomes_path[];.qetl.reaction.empty_outcomes[]];
    .qetl.reaction.reset_outcomes[];
    gone:()~key hsym `$.qetl.reaction.outcomes_path[];
    kept:not ()~key hsym `$victim;
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"rm -rf ",(.qetl.job.bounded.state.shell_word dir)," ",victim;
    .qunit.assertEquals[(gone;kept);11b;"the ledger is removed and nothing else"]};

/ A downstream worker whose run ends `partial (every window fails its check,
/ nothing throws) must leave the reaction owed, not record it ok (#1141).
.qt.qetl.reaction.test_a_partial_worker_reaction_is_recorded_failed_and_stays_owed:{[t]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    .qt.support.reset_coverage_ledger[];
    dfx:{[] ([] id:1 2j; time:.qt.qetl.reaction.d[1]+0D10:00 1D10:00; px:1 2f)};
    `rxp_tab set 0#dfx[];
    .qetl.source.define[`rxp_src;`source`table_name`time_column`row_key`columns`types`query`fixture`tz!
        (`rxp_src;`rxp_tab;`time;`id;`id`time`px;"jpf";{[h;f;t] .qetl.source.ipc[h;{[a;b] select from rxp_tab where time>=a, time<b};f;t]};dfx;`UTC)];
    .qetl.transform.passthrough[`rxp_pass;`batch;0#dfx[];dfx[]];
    .qetl.job.bounded.define[`rxp_worker;`source`outputs`width`transform`check!(`rxp_src;enlist `rxp_tab;1D;`rxp_pass;
        {[b] ([] check:count[b]#`always; status:count[b]#`breach; detail:count[b]#enlist "x")})];
    {.qetl.job.bounded.state.release_lock x; .qetl.job.bounded.state.clear_checkpoint x} `rxp_worker;
    .qetl.reaction.on_worker[`demo_deals;`rxp_worker;{[f;tt] `source_version`range_from`range_to!(`v1;f;tt)}];
    r:.[.qetl.reaction.for_dataset[`demo_deals][`handler] 0;(`demo_deals;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]);{[e] e}];
    .qunit.assertTrue[(10h=type r) and r like "*rxp_worker ended partial*";
        "a partial downstream run throws, naming the worker and its state"];
    .qunit.assertTrue[not .qetl.run.is_running[];"cleanup ran: no run is left in flight"]};

/ react's notion of a successful worker run is .qetl.job.bounded.exit_code's,
/ not a second copy of the list (#1154): over every terminal state, the
/ reaction throws exactly when the exit code is not 0i. The worker's init, run
/ and cleanup are stubbed, so only the verdict on the state is under test.
.qt.qetl.reaction.test_react_success_set_is_the_exit_code_over_every_state:{[t]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    dfx:{[] ([] id:1 2j; time:.qt.qetl.reaction.d[1]+0D10:00 1D10:00; px:1 2f)};
    `rxs_tab set 0#dfx[];
    .qetl.source.define[`rxs_src;`source`table_name`time_column`row_key`columns`types`query`fixture`tz!
        (`rxs_src;`rxs_tab;`time;`id;`id`time`px;"jpf";{[h;f;t] .qetl.source.ipc[h;{[a;b] select from rxs_tab where time>=a, time<b};f;t]};dfx;`UTC)];
    .qetl.transform.passthrough[`rxs_pass;`batch;0#dfx[];dfx[]];
    .qetl.job.bounded.define[`rxs_worker;`source`outputs`width`transform!(`rxs_src;enlist `rxs_tab;1D;`rxs_pass)];
    .qetl.reaction.on_worker[`demo_deals;`rxs_worker;{[f;tt] `source_version`range_from`range_to!(`v1;f;tt)}];
    ns:.qetl.job.bounded.namespace `rxs_worker;
    states:`completed`idle`partial`failed`validated`planned;
    verdicts:{[ns;st]
        (` sv ns,`init) set {[x] x};
        (` sv ns,`run) set {[st;u] `state`windows_failed!(st;1)}[st];
        (` sv ns,`cleanup) set {[u] ::};
        r:.[.qetl.reaction.for_dataset[`demo_deals][`handler] 0;(`demo_deals;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]);{[e] e}];
        not 10h=type r}[ns] each states;
    .qunit.assertEquals[verdicts;0i=.qetl.job.bounded.exit_code each states;
        "a reaction succeeds for exactly the states exit_code reads as success"]};

/ --- a worker reaction inside another worker's run (#973) ------------------

/ A fresh run ledger, in memory and on disk (see test_run.q's setUp_fresh).
.qt.qetl.reaction.reset_runs:{[]
    .qetl.run.release[];
    ![`.;();0b;`etl_runs`etl_run_meta];
    {@[{system"rm -f ",x};.qetl.run.table_path x;{[e] (::)}]} each `etl_runs`etl_run_meta;
    @[{system"rm -f ",x};.qetl.run.meta_tail_path[];{[e] (::)}];
    .qetl.run.init_runs[]; .qetl.run.init_meta[]; ()}

/ A publishes event_tape over two hours; B (demo_deals_backfill) reacts to each
/ window. Before the fix B's begin was refused, B's finish closed A's row, A
/ ended `failed and A's second window was staged with a null run_id.
.qt.qetl.reaction.test_a_worker_reaction_inside_a_run_leaves_both_runs_their_own_rows:{[t]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    .qt.support.reset_coverage_ledger[];
    .qt.qetl.reaction.reset_runs[];
    {.qetl.job.bounded.state.release_lock x; .qetl.job.bounded.state.clear_checkpoint x} each `demo_events_backfill`demo_deals_backfill;
    `demo_deals set 0#.qpipe.source.demo_deals.fixture[];
    `event_tape set 0#.qpipe.source.demo_events.fixture[];
    .qetl.reaction.on_worker[`event_tape;`demo_deals_backfill;
        {[f;tt] day:1D xbar f; `source_version`range_from`range_to!(`rx_nested;day;day+1D)}];
    .qpipe.job.demo_events_backfill.init[`source_version`range_from`range_to!(`rx_nested;.qt.qetl.reaction.d[1]+0D09:00:00;.qt.qetl.reaction.d[1]+0D11:00:00)];
    r:.qpipe.job.demo_events_backfill.run[];
    a:exec from .qetl.run.runs[] where worker=`demo_events_backfill;
    b:select from .qetl.run.runs[] where worker=`demo_deals_backfill;
    .qunit.assertEquals[(r`state;r`windows_completed;r`rows_published;a`status;a`windows_completed;a`rows_published);
        (`completed;2;10;`completed;2;10);"the publisher completes both windows and records its own outcome"];
    .qunit.assertTrue[(0<count b) and all (b`status) in `completed`idle;
        "the reacting worker has rows of its own, ended"];
    .qunit.assertTrue[not any null exec run_id from .qetl.coverage.ledger[];
        "no window was staged without a run id"];
    .qunit.assertTrue[not .qetl.run.is_running[];"no run is left in flight"]};

.qt.qetl.reaction.test_a_failing_nested_worker_reaction_restores_the_outer_run:{[t]
    .qt.qetl.reaction.reset_runs[];
    .qetl.run.begin[`outer_worker;()!()];
    id:.qetl.run.current[];
    .qetl.reaction.on_worker[`event_tape;`demo_deals_backfill;{[f;tt] '"spec_fn exploded"}];
    r:.[.qetl.reaction.for_dataset[`event_tape][`handler] 0;(`event_tape;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]);{[e] e}];
    cur:.qetl.run.current[];
    .qetl.run.release[];
    .qunit.assertEquals[(r;cur);("spec_fn exploded";id);
        "the error surfaces and the outer run is still the one in flight"]};

.qt.qetl.reaction.test_on_worker_is_refused_under_torq:{[t]
    r:.qt.support.with_procname[`events_backfill1;
        {.qetl.reaction.on_worker[`event_tape;`demo_deals_backfill;{[f;tt] 1}]}];
    .qunit.assertTrue[(`threw~first r) and (last r) like "*one bounded worker per process*";
        "a TorQ process cannot admit the reacting worker, so registration says so"]};

/ --- the real worker path -------------------------------------------------

/ THE POINT OF THE FILE. A real worker run fires the event, once per window,
/ with the window it actually published - not a timer noticing later.
.qt.qetl.reaction.test_a_worker_run_fires_the_event_for_every_window:{[t]
    .qt.support.reset_coverage_ledger[];
    .qetl.job.bounded.state.release_lock `demo_deals_backfill;
    .qetl.job.bounded.state.clear_checkpoint `demo_deals_backfill;
    `demo_deals set 0#.qpipe.source.demo_deals.fixture[];
    .qetl.reaction.on[`demo_deals;`watcher;.qt.qetl.reaction.recorder`watcher];
    .qpipe.job.demo_deals_backfill.init[`source_version`range_from`range_to!(`rx1;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[4])];
    .qpipe.job.demo_deals_backfill.run[];
    .qpipe.job.demo_deals_backfill.cleanup[];
    .qunit.assertEquals[(count .qt.qetl.reaction.fired;.qt.qetl.reaction.fired[0;2];.qt.qetl.reaction.fired[0;3]);
        (3;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[2]);
        "three windows published, three events, the first carrying the first window's own range"]};

.qt.qetl.reaction.test_a_dry_run_publishes_nothing_and_fires_nothing:{[t]
    / A rehearsal must not trigger real downstream work.
    .qt.support.reset_coverage_ledger[];
    .qetl.job.bounded.state.release_lock `demo_deals_backfill;
    .qetl.job.bounded.state.clear_checkpoint `demo_deals_backfill;
    .qetl.reaction.on[`demo_deals;`watcher;.qt.qetl.reaction.recorder`watcher];
    setenv[`UQF_DRY_RUN;"true"];
    .qpipe.job.demo_deals_backfill.init[`source_version`range_from`range_to!(`rx2;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[4])];
    .qpipe.job.demo_deals_backfill.run[];
    .qpipe.job.demo_deals_backfill.cleanup[];
    setenv[`UQF_DRY_RUN;""];
    .qunit.assertEquals[count .qt.qetl.reaction.fired;0;"a dry run publishes nothing, so it announces nothing"]};

/ A reaction that throws must not turn a successful materialisation into a
/ failed one: the rows are already written and the coverage already staged.
/ But the run is not `completed either (#632): a dataset derived from it is
/ stale, and green would tell Airflow and the browser otherwise. It ends
/ `partial, with the reactions it owes counted.
.qt.qetl.reaction.test_a_failing_reaction_leaves_the_window_published_and_covered:{[t]
    .qt.qetl.reaction.fresh_deals[];
    r:.qt.qetl.reaction.run_deals[`rx3;{[ds;f;t] '"downstream is broken"}];
    .qunit.assertEquals[(r`state;r`windows_failed;r`reactions_owed;.qetl.coverage.is_covered[`demo_deals;`;`$"rx3~fixture";.z.p;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[4]]);
        (`partial;0;3;1b);
        "the coverage stands, and the run is partial: three windows' reactions are owed"]};

/ One demo_deals_backfill run over d1..d4 (three 1D windows), with one
/ reaction, `bad`, registered as `handler` - re-registering replaces it.
.qt.qetl.reaction.run_deals:{[version;handler]
    .qetl.job.bounded.state.release_lock `demo_deals_backfill;
    .qetl.job.bounded.state.clear_checkpoint `demo_deals_backfill;
    .qetl.reaction.on[`demo_deals;`bad;handler];
    .qpipe.job.demo_deals_backfill.init[`source_version`range_from`range_to!(version;.qt.qetl.reaction.d[1];.qt.qetl.reaction.d[4])];
    r:.qpipe.job.demo_deals_backfill.run[];
    .qpipe.job.demo_deals_backfill.cleanup[];
    r}

.qt.qetl.reaction.fresh_deals:{[] .qt.support.reset_coverage_ledger[]; `demo_deals set 0#.qpipe.source.demo_deals.fixture[];}

/ What an orchestrator reads: the status file. `partial is `failed there,
/ and the count and the error say why.
.qt.qetl.reaction.test_owed_reactions_reach_the_status_file:{[t]
    .qt.qetl.reaction.fresh_deals[];
    .qt.qetl.reaction.run_deals[`rx5;{[ds;f;t] '"downstream is broken"}];
    w:`demo_deals_backfill;
    s:.j.k first read0 hsym `$(.qetl.status.status_dir[]),"/airflow_status_",string[.qetl.job.bounded.instance w],".txt";
    .qunit.assertEquals[(s`state;s`reactions_owed);("failed";3f);"the file reads failed, and says three reactions are owed"];
    .qunit.assertTrue[(s`error) like "3 reaction(s) owed over 3 window(s) (bad)*";"the error names the reaction and the windows"]};

/ Every run re-fires what is owed first, so the retry heals it: with the
/ handler fixed, the next run finds its windows covered, replays the owed
/ reactions, and ends idle with nothing owed.
.qt.qetl.reaction.test_the_next_run_repays_what_was_owed:{[t]
    .qt.qetl.reaction.fresh_deals[];
    .qt.qetl.reaction.run_deals[`rx6;{[ds;f;t] '"downstream is broken"}];
    r:.qt.qetl.reaction.run_deals[`rx6;.qt.qetl.reaction.recorder`bad];
    .qunit.assertEquals[(r`state;r`reactions_owed;count .qt.qetl.reaction.fired);(`idle;0;3);
        "three owed reactions re-fired and succeeded, so the rerun is idle and clean"]};

/ #3537 ETL-3: a replay handed the transform's unfolded output, so a corrected key was counted twice.
.qt.qetl.reaction.test_a_replay_hands_the_rows_the_write_kept:{[t]
    orig:(.qetl.source.def `demo_deals)`fixture;
    .qt.support.set_field[`.qetl.source.sources;`demo_deals;`fixture;{[]
        fx:.qpipe.source.demo_deals.fixture[];
        fx,(fx 0),update notional:500000f from fx 2}];
    .qt.qetl.reaction.fresh_deals[];
    .qt.qetl.reaction.run_deals[`rx3537;{[ds;f;t] '"downstream is broken"}];
    `.qt.qetl.reaction.rows set 0#0;
    r:.qt.qetl.reaction.run_deals[`rx3537;{[ds;f;t] `.qt.qetl.reaction.rows set .qt.qetl.reaction.rows,count .qetl.reaction.published[]}];
    .qt.support.set_field[`.qetl.source.sources;`demo_deals;`fixture;orig];
    .qunit.assertEquals[(r`state;.qt.qetl.reaction.rows;count demo_deals);(`idle;1 1 1;3);
        "each replayed window saw the one deal the table holds, not the two the transform produced"]};

/ An idle run is idle only when it owes nothing: one that still cannot
/ repay is partial, or a broken handler would read green from the second
/ run on.
.qt.qetl.reaction.test_an_idle_run_that_still_owes_is_partial:{[t]
    .qt.qetl.reaction.fresh_deals[];
    .qt.qetl.reaction.run_deals[`rx7;{[ds;f;t] '"downstream is broken"}];
    r:.qt.qetl.reaction.run_deals[`rx7;{[ds;f;t] '"still broken"}];
    .qunit.assertEquals[(r`state;r`windows_completed;r`reactions_owed);(`partial;0;3);
        "no window to run, three reactions still owed"]};

/ An unreadable reaction ledger is not "nothing owed" (#808): the guard used
/ to trap the read error into an empty table, so the second run below ended
/ `idle over a dataset nobody could say was current. Both generations are
/ damaged: durable_get falls back to `.bak`, so one bad file alone is read
/ from the other and is not this case.
.qt.qetl.reaction.test_an_unreadable_reaction_ledger_fails_the_run_rather_than_reading_idle:{[t]
    .qt.qetl.reaction.fresh_deals[];
    .qt.qetl.reaction.run_deals[`rx8;.qt.qetl.reaction.recorder`bad];
    path:.qetl.reaction.outcomes_path[];
    {(hsym `$x) 1: 0x00010203} each (path;path,".bak");
    r:@[.qt.qetl.reaction.run_deals[`rx8;];.qt.qetl.reaction.recorder`bad;{[e] `threw`error!(1b;e)}];
    .qetl.reaction.reset_outcomes[];
    @[hdel;hsym `$path,".bak";::];
    .qetl.job.bounded.state.release_lock `demo_deals_backfill;
    state:$[`state in key r; r`state; `threw];
    .qunit.assertFalse[state in `idle`completed;"the run does not read as a success"];
    w:`demo_deals_backfill;
    st:.j.k first read0 hsym `$(.qetl.status.status_dir[]),"/airflow_status_",string[.qetl.job.bounded.instance w],".txt";
    .qunit.assertEquals[st`state;"failed";"the status file reads failed"];
    .qunit.assertTrue[(st`error) like "*cannot tell which reactions demo_deals_backfill owes*";"and says the reaction ledger is why"]};

/ A replay reads the source again, so its rows pass the gates a published
/ window passes (#2399). It skipped readiness and the quality check: an owed
/ reaction was re-fired, and retired, over rows a run would refuse.
.qt.qetl.reaction.replay_under:{[version;gate]
    / gate takes one ignored argument: a projection that fills every argument is a call
    .qt.qetl.reaction.fresh_deals[];
    .qt.qetl.reaction.run_deals[version;{[ds;f;t] '"downstream is broken"}];
    w:`demo_deals_backfill;
    keep:(.qetl.source.sources[`demo_deals;`ready];.qetl.job.bounded.worker_cfg w);
    gate[::];
    r:@[.qt.qetl.reaction.run_deals[version;];.qt.qetl.reaction.recorder`bad;{[e] `threw`error!(1b;e)}];
    .qetl.source.sources[`demo_deals;`ready]:keep 0;
    .qetl.job.bounded.worker_cfg[w]:keep 1;
    (r`state;r`reactions_owed;count .qt.qetl.reaction.fired)}

.qt.qetl.reaction.test_a_replayed_window_that_is_not_ready_fires_nothing_and_stays_owed:{[t]
    r:.qt.qetl.reaction.replay_under[`rx2399a;{[x] .qetl.source.sources[`demo_deals;`ready]:{[b;f;t] enlist "reference data absent"};}];
    .qunit.assertEquals[r;(`partial;3;0);"no reaction ran over the unready windows, and all three are still owed"]};

.qt.qetl.reaction.test_a_replayed_window_that_fails_its_check_fires_nothing_and_stays_owed:{[t]
    bad:{[b] ([] check:enlist `bad_rate; status:enlist `fail; detail:enlist "rate")};
    r:.qt.qetl.reaction.replay_under[`rx2399b;{[bad;x] w:`demo_deals_backfill; .qetl.job.bounded.worker_cfg[w]:@[.qetl.job.bounded.worker_cfg w;`check;:;bad];}[bad]];
    .qunit.assertEquals[r;(`partial;3;0);"no reaction ran over rows the quality check refuses, and all three are still owed"]};

/ #3614: pending scanned every outcome for every covered window - quadratic. Seeded ledgers of n and 4n windows, all
/ settled but the last: the answers are exact, and 4x the windows costs well under the 16x a quadratic scan would.
.qt.qetl.reaction.seed_settled:{[n]
    .qetl.reaction.reset_outcomes[];
    .qt.support.reset_coverage_ledger[];
    .qetl.coverage.init_ledger[];
    f:2026.01.01D00:00:00.000000000+1D*til n;
    `etl_coverage insert (n#`demo_deals;n#`;n#`v1;f;f+1D;n#1j;n#2026.01.01D00:00:00.000000000;n#.qetl.coverage.still_current;n#first 1?0Ng;n#enlist `date$());
    m:n-1;
    .qetl.job.bounded.state.durable_set[.qetl.reaction.outcomes_path[];
        ([] dataset:m#`demo_deals; partition:m#`; source_version:m#`v1; name:m#`rq; range_from:m#f; range_to:m#f+1D;
            outcome:m#`ok; at:m#2026.01.02D00:00:00.000000000; revision:m#`)];
    f}

.qt.qetl.reaction.test_pending_answers_by_key_not_by_scanning_every_outcome:{[t]
    .qetl.reaction.on[`demo_deals;`rq;{[ds;f;t] }];
    run:{[n] f:.qt.qetl.reaction.seed_settled n;
        t0:.z.p; r:.qetl.reaction.pending[`demo_deals;`;`v1;first f;1D+last f]; t1:.z.p;
        (r;`long$(t1-t0)%1000000)};
    a:run 4000; b:run 16000;
    .qunit.assertEquals[(a 0)`range_from;enlist 2026.01.01D00:00:00.000000000+1D*3999;"only the unsettled window is owed (4000)"];
    .qunit.assertEquals[(b 0)`range_from;enlist 2026.01.01D00:00:00.000000000+1D*15999;"only the unsettled window is owed (16000)"];
    .qunit.assertTrue[(b 1)<8*5|a 1;"4x the windows took ",string[b 1]," ms against ",string[a 1]," ms: linear, not 16x"];
    .qetl.reaction.reset_outcomes[]};

/ #3159 ETLCORE-2: the reactions ledger grew a row per outcome for good. An `ok replaces its window's earlier rows -
/ which `pending` can no longer see past - and nothing else: another window, partition or reaction keeps its rows, and
/ a failure after the last `ok stays.
.qt.qetl.reaction.test_an_ok_replaces_the_earlier_rows_of_its_window_and_nothing_else:{[t]
    .qetl.reaction.reset_outcomes[];
    .qetl.coverage.init_ledger[];
    d:.qt.qetl.reaction.d;
    item:{[part;f;to] `dataset`partition`source_version`range_from`range_to`depth!(`ds;part;`v1;f;to;0)};
    .qetl.reaction.record[item[`EURUSD;d 1;d 2];`r;`failed;"boom"];
    .qetl.reaction.record[item[`EURUSD;d 1;d 2];`r;`ok;""];
    .qetl.reaction.record[item[`EURUSD;d 2;d 3];`r;`ok;""];
    .qetl.reaction.record[item[`GBPUSD;d 1;d 2];`r;`ok;""];
    .qetl.reaction.record[item[`EURUSD;d 1;d 2];`other;`failed;"no"];
    .qunit.assertEquals[count .qetl.reaction.outcomes[];4;"the failure the ok answered is gone; four windows' rows stay"];
    .qetl.reaction.record[item[`EURUSD;d 1;d 2];`r;`ok;""];
    .qetl.reaction.record[item[`EURUSD;d 1;d 2];`r;`failed;"later"];
    o:select outcome from .qetl.reaction.outcomes[] where name=`r, partition=`EURUSD, range_from=d 1;
    .qunit.assertEquals[o`outcome;`ok`failed;"a second ok replaces the first; a failure after it stays"];
    .qunit.assertEquals[count .qetl.reaction.outcomes[];5;"and nothing else moved"];
    .qetl.reaction.reset_outcomes[]};
