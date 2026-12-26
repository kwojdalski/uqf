/ test_bounded_conflict.q - which gaps a worker's `fill write patches: fill_columns and fill_when, declared, given
/ per run, carried to the write and recorded (src/etl/core/bounded_conflict.q, #3486).
/ .
/ demo_deals_backfill declares upsert and keys on deal_id; its output is deal_id deal_time sym side notional rate.

.qt.qetl.job.bounded.conflict.worker:`demo_deals_backfill

.qt.qetl.job.bounded.conflict.decl:{[extra]
    (`source`outputs`width`transform!(`demo_deals;enlist `demo_deals;1D;`demo_deals_passthrough)),extra}

.qt.qetl.job.bounded.conflict.out:`deal_id`deal_time`sym`side`notional`rate

/ a command line as uqs job backfill writes it, for demo_deals_backfill over three days
.qt.qetl.job.bounded.conflict.opts:{[words]
    .Q.opt ("-worker";"demo_deals_backfill";"-version";"v1";"-from";"2026.09.11D00:00";"-to";"2026.09.14D00:00"),words}

/ the flags applied as torq_backfill.q applies them: -on_conflict, then -fill_when and -fill_columns
.qt.qetl.job.bounded.conflict.use:{[words]
    o:.qt.qetl.job.bounded.conflict.opts words;
    .qetl.job.bounded.runtime.use_on_conflict["backfill";o];
    .qetl.job.bounded.use_fill["backfill";`demo_deals_backfill;o]}

.qt.qetl.job.bounded.conflict.run:{[words]
    o:.qt.qetl.job.bounded.conflict.opts words;
    s:.qetl.job.bounded.spec_from_flags o;
    .qt.qetl.job.bounded.conflict.use words;
    .qpipe.job.demo_deals_backfill.init s`spec;
    .qpipe.job.demo_deals_backfill.run[]}

.qt.qetl.job.bounded.conflict.unset:{[] {setenv[x;""]} each `UQF_ON_CONFLICT`UQF_FILL_WHEN`UQF_FILL_COLUMNS;}

.qt.qetl.job.bounded.conflict.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

.qt.qetl.job.bounded.conflict.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    .qt.qetl.job.bounded.conflict.unset[];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_DEMO_DEALS;""];
    .qetl.job.bounded.state.release_lock `demo_deals_backfill;
    .qetl.job.bounded.state.clear_checkpoint `demo_deals_backfill;
    `demo_deals set 0#.qpipe.source.demo_deals.fixture[];
    .qetl.run.release[];
    }

.qt.qetl.job.bounded.conflict.tearDown_release:{[]
    .qpipe.job.demo_deals_backfill.cleanup[];
    .qt.qetl.job.bounded.conflict.unset[];
    .qetl.cfg.reset[];
    }

/ --- what a replace leaves (spare_unread) ------------------------------------------

.qt.qetl.job.bounded.conflict.test_spare_unread_is_a_subject_or_two_timestamp_columns_of_a_replace:{[t]
    f:{[extra] .qetl.job.bounded.runtime.require_spare_unread[`w;.qt.qetl.job.bounded.conflict.decl extra]};
    .qunit.assertEquals[f ()!();`symbol$();"none declared"];
    .qunit.assertEquals[f `on_conflict`spare_unread!(`replace;`sym);enlist `sym;"what a row is about"];
    .qunit.assertEquals[f `on_conflict`spare_unread!(`replace;`deal_time`deal_time);`deal_time`deal_time;"two timestamp columns"];
    .qunit.assertThrows[f;enlist[`spare_unread]!enlist `sym;"define: w's spare_unread is a replace scope: declare on_conflict `replace";"an upsert clears nothing to spare"];
    .qunit.assertThrows[f;`on_conflict`spare_unread!(`replace;`deal_time`sym);"define: w's spare_unread must be the symbol columns*not deal_time, sym";"one of each"];
    .qunit.assertThrows[f;`on_conflict`spare_unread!(`replace;5);"define: w's spare_unread must name output columns, as symbols";"not a symbol"]};

.qt.qetl.job.bounded.conflict.test_settled_goes_with_two_timestamp_columns_and_only_with_them:{[t]
    f:{[life;extra] .qetl.job.bounded.runtime.require_settled[`w;.qt.qetl.job.bounded.conflict.decl (enlist[`spare_unread]!enlist $[life; `deal_time`deal_time; `symbol$()]),extra]};
    g:{[] ([] deal_time:`timestamp$())};
    .qunit.assertEquals[f[0b;()!()];(::);"none needed"];
    .qunit.assertEquals[f[1b;enlist[`settled]!enlist g];g;"the function itself"];
    .qunit.assertThrows[f[1b;];()!();"define: w's settled must be a niladic function*";"nothing to judge a row by"];
    .qunit.assertThrows[f[0b;];enlist[`settled]!enlist g;"define: w's settled is for a worker whose spare_unread is two timestamp columns";"nothing would read it"]};

/ --- the declaration ------------------------------------------------------------

.qt.qetl.job.bounded.conflict.test_an_undeclared_policy_is_every_column_and_any:{[t]
    cfg:.qetl.job.bounded.def .qt.qetl.job.bounded.conflict.worker;
    .qunit.assertEquals[cfg`fill_columns`fill_when;(`symbol$();`any);"what define stores for a worker that says nothing"]};

.qt.qetl.job.bounded.conflict.test_a_declared_policy_is_stored_checked:{[t]
    d:.qetl.job.bounded.conflict.declared["define: w";`target_key`fill_columns`fill_when!(enlist `deal_id;`notional;`all);.qt.qetl.job.bounded.conflict.out];
    .qunit.assertEquals[d`fill_columns`fill_when;(enlist `notional;`all);"an atom column is stored as a list"];
    d:.qetl.job.bounded.conflict.declared["define: w";`target_key`fill_columns!(enlist `deal_id;`rate`rate`sym);.qt.qetl.job.bounded.conflict.out];
    .qunit.assertEquals[d`fill_columns;`rate`sym;"each column once"]};

.qt.qetl.job.bounded.conflict.test_define_refuses_an_empty_target_key_unless_the_policy_is_append:{[t]
    .qunit.assertThrows[{.qetl.job.bounded.define[`conflict_refused_backfill;.qt.qetl.job.bounded.conflict.decl enlist[`target_key]!enlist `symbol$()]};::;
        "define: conflict_refused_backfill's target_key is empty - name at least one output column, or declare on_conflict `append, which uses no key";"an empty key matches no row"];
    .qunit.assertFalse[`conflict_refused_backfill in .qetl.job.bounded.defined[];"and nothing was defined"];
    .qunit.assertEquals[.qetl.job.bounded.require_target_key[`conflict_refused_backfill;.qt.qetl.job.bounded.conflict.decl `target_key`on_conflict!(`symbol$();`append)];`symbol$();"an append worker needs no key"]};

.qt.qetl.job.bounded.conflict.test_define_refuses_a_policy_fill_cannot_use:{[t]
    def:{[extra] .qetl.job.bounded.define[`conflict_refused_backfill;.qt.qetl.job.bounded.conflict.decl extra]};
    .qunit.assertThrows[def;enlist[`fill_columns]!enlist `mid;
        "define: conflict_refused_backfill's fill_columns names mid, not among the output columns (deal_id, deal_time, sym, side, notional, rate)";"a column the transform does not output"];
    .qunit.assertThrows[def;enlist[`fill_columns]!enlist `deal_id;
        "define: conflict_refused_backfill's fill_columns names deal_id: fill never compares the key or time";"the target key"];
    .qunit.assertThrows[def;enlist[`fill_columns]!enlist "sym";
        "define: conflict_refused_backfill's fill_columns must be a symbol or symbol vector naming output columns";"a string"];
    .qunit.assertThrows[def;enlist[`fill_when]!enlist `most;
        "define: conflict_refused_backfill's fill_when must be one of any, all - not most";"a quantifier that is not one"];
    .qunit.assertThrows[def;enlist[`fill_when]!enlist "all";
        "define: conflict_refused_backfill's fill_when must be a symbol, `any or `all";"a string quantifier"];
    .qunit.assertFalse[`conflict_refused_backfill in .qetl.job.bounded.defined[];"and nothing was defined"]};

/ --- the run's flags ------------------------------------------------------------

.qt.qetl.job.bounded.conflict.test_a_fill_flag_under_another_strategy_is_refused:{[t]
    .qunit.assertThrows[.qt.qetl.job.bounded.conflict.use;("-fill_when";"all");
        "backfill: -fill_when (uqs --fill-when) applies only under on_conflict fill, and this run writes under upsert - pass -on_conflict fill (uqs job backfill --on-conflict fill)";
        "the worker declares upsert, so the flag would change nothing"];
    .qunit.assertThrows[.qt.qetl.job.bounded.conflict.use;("-on_conflict";"replace";"-fill_columns";"sym");
        "backfill: -fill_columns (uqs --fill-columns) applies only under on_conflict fill, and this run writes under replace - pass -on_conflict fill (uqs job backfill --on-conflict fill)";
        "nor under a strategy the run itself names"]};

.qt.qetl.job.bounded.conflict.test_no_fill_flag_leaves_the_policy_to_the_declaration:{[t]
    .qunit.assertEquals[.qt.qetl.job.bounded.conflict.use ("-on_conflict";"fill");()!();"nothing applied"];
    .qunit.assertEquals[.qetl.job.bounded.conflict.fill_of .qetl.job.bounded.def `demo_deals_backfill;`fill_columns`fill_when!(`symbol$();`any);"the declared policy"]};

.qt.qetl.job.bounded.conflict.test_the_flags_set_the_policy_for_this_run:{[t]
    p:.qt.qetl.job.bounded.conflict.use ("-on_conflict";"fill";"-fill_when";"ALL";"-fill_columns";"notional,rate";"sym");
    .qunit.assertEquals[p;`fill_columns`fill_when!(`notional`rate`sym;`all);"words or commas, either case of quantifier"];
    .qunit.assertEquals[.qetl.cfg.raw each `fill_when`fill_columns;("all";"notional,rate,sym");"held as config, where a write reads them"]};

.qt.qetl.job.bounded.conflict.test_a_flag_naming_what_fill_cannot_use_is_refused:{[t]
    .qunit.assertThrows[.qt.qetl.job.bounded.conflict.use;("-on_conflict";"fill";"-fill_columns";"deal_id");
        "backfill: -fill_columns names deal_id: fill never compares the key or time";"the key"];
    .qunit.assertThrows[.qt.qetl.job.bounded.conflict.use;("-on_conflict";"fill";"-fill_columns";"bid");
        "backfill: -fill_columns names bid, not among the output columns (deal_id, deal_time, sym, side, notional, rate)";"an absent column"];
    .qunit.assertThrows[.qt.qetl.job.bounded.conflict.use;("-on_conflict";"fill";"-fill_when";"most");
        "backfill: -fill_when must be one of any, all - not most";"a quantifier that is not one"];
    .qunit.assertThrows[.qt.qetl.job.bounded.conflict.use;("-on_conflict";"fill";"-fill_when";"any";"all");
        "backfill: -fill_when takes one word, not 2 (any all) - the rest would be dropped; write it without spaces (a timestamp as 2026.09.13D06:00:00)";"two quantifiers"]};

.qt.qetl.job.bounded.conflict.test_an_exported_variable_that_disagrees_outranks_the_flag_and_is_refused:{[t]
    setenv[`UQF_FILL_WHEN;"any"];
    .qunit.assertThrows[.qt.qetl.job.bounded.conflict.use;("-on_conflict";"fill";"-fill_when";"all");
        "backfill: -fill_when all (uqs --fill-when all) would be ignored - UQF_FILL_WHEN=any outranks it; unset UQF_FILL_WHEN and run this again";"the flag would not decide"]};

.qt.qetl.job.bounded.conflict.test_an_exported_variable_alone_sets_the_policy:{[t]
    setenv[`UQF_FILL_COLUMNS;"sym rate"];
    .qunit.assertEquals[(.qetl.job.bounded.conflict.fill_of .qetl.job.bounded.def `demo_deals_backfill)`fill_columns;`sym`rate;"spaces split as commas do"];
    setenv[`UQF_FILL_WHEN;"some"];
    .qunit.assertThrows[.qetl.job.bounded.conflict.fill_of;.qetl.job.bounded.def `demo_deals_backfill;
        "UQF_FILL_WHEN (fill_when) must be one of any, all - not some";"a quantifier that is not one"]};

/ --- the write ------------------------------------------------------------------

.qt.qetl.job.bounded.conflict.test_a_fill_write_carries_the_policy_and_no_other_does:{[t]
    .qt.qetl.job.bounded.conflict.use ("-on_conflict";"fill";"-fill_when";"all";"-fill_columns";"rate");
    w:`range_from`range_to!(2026.09.11D00:00:00.000000000;2026.09.12D00:00:00.000000000);
    o:.qetl.job.bounded.runtime.write_opts[`demo_deals_backfill;`fill;w];
    .qunit.assertEquals[o`fill_columns`fill_when;(enlist `rate;`all);"the keys .qetl.io.resolve reads"];
    .qunit.assertTrue[all `fill_columns`fill_when in .qetl.io.remote.opt_keys;"and a remote receiver accepts"];
    o:.qetl.job.bounded.runtime.write_opts[`demo_deals_backfill;`upsert;w];
    .qunit.assertFalse[any `fill_columns`fill_when in key o;"an upsert has no fill policy to carry"]};

.qt.qetl.job.bounded.conflict.test_a_fill_run_patches_only_the_gaps_its_policy_names:{[t]
    `demo_deals set update notional:0n from .qpipe.source.demo_deals.fixture[] where deal_id in 1 2;
    `demo_deals set update side:0Nj from demo_deals where deal_id=3;
    .qt.qetl.job.bounded.conflict.unset[];
    / the source's fixture is complete, and this run re-fetches the windows under a new release
    .qt.qetl.job.bounded.conflict.run ("-on_conflict";"fill";"-fill_columns";"notional";"-version";"v2");
    after:`deal_id xasc select from demo_deals where deal_id in 1 2 3;
    .qunit.assertFalse[any null after`notional;"deals 1 and 2 lacked a notional: patched"];
    .qunit.assertEquals[(select from after where deal_id=3)`side;enlist 0Nj;"deal 3's gap is in side, which the run does not name: kept as stored"]};

/ --- the run's facts ------------------------------------------------------------

/ the facts the latest run recorded about its conflict policy, label -> text
.qt.qetl.job.bounded.conflict.facts:{[]
    m:.qetl.run.meta_table[];
    r:exec last run_id from .qetl.run.runs[] where started_at=max started_at;
    exec label!text from m where run_id=r, label in `on_conflict`fill_when`fill_columns}

.qt.qetl.job.bounded.conflict.test_a_fill_run_records_its_policy_as_facts:{[t]
    .qt.qetl.job.bounded.conflict.run ("-on_conflict";"fill";"-fill_when";"all";"-fill_columns";"notional,rate");
    f:.qt.qetl.job.bounded.conflict.facts[];
    .qunit.assertEquals[f`on_conflict`fill_when`fill_columns;("fill";"all";"notional,rate");"what a rerun command replays"]};

.qt.qetl.job.bounded.conflict.test_a_run_on_its_declaration_records_no_conflict_fact:{[t]
    .qt.qetl.job.bounded.conflict.run ();
    .qunit.assertEquals[count .qt.qetl.job.bounded.conflict.facts[];0;"a re-run takes the declaration anyway"]};

.qt.qetl.job.bounded.conflict.test_a_fill_policy_in_config_is_no_fact_of_a_run_that_does_not_fill:{[t]
    setenv[`UQF_FILL_WHEN;"all"];
    .qunit.assertEquals[.qetl.job.bounded.conflict.run_facts `upsert;()!();"it changed nothing the run wrote"];
    .qunit.assertEquals[.qetl.job.bounded.conflict.run_facts `fill;enlist[`fill_when]!enlist `all;"under fill it did"]};

/ B20: -date_skew is a fact of the run too, or the re-run line resumes it narrower and loses what the widening reached.
.qt.qetl.job.bounded.conflict.test_a_widened_run_records_its_date_skew:{[t]
    .qetl.source.skew_floor:3;
    .qt.qetl.job.bounded.conflict.run ();
    .qetl.source.skew_floor:0;
    m:.qetl.run.meta_table[];
    r:exec last run_id from .qetl.run.runs[] where started_at=max started_at;
    .qunit.assertEquals[exec text from m where run_id=r, label=`date_skew;enlist enlist "3";"the run says how far it read"]};

.qt.qetl.job.bounded.conflict.test_define_takes_a_metrics_key_and_refuses_a_malformed_one:{[t]
    def:{[extra] .qetl.job.bounded.define[`conflict_metrics_backfill;.qt.qetl.job.bounded.conflict.decl extra]};
    .qunit.assertThrows[def;enlist[`metrics]!enlist enlist[`m]!enlist `kind`unit!(`counter;`rows);
        "metrics: m needs a dict of kind, unit and about";"a key define knows, and checks the spec of"];
    .qunit.assertFalse[`conflict_metrics_backfill in first flip key .qetl.job.bounded.worker_cfg;"a refused declaration registers nothing"]};
