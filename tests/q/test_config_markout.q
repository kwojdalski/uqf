/ test_config_markout.q - a markout's configuration snapshot and the lineage from a result
/ row to it (src/etl/transforms/config_markout.q, .qpipe.transform.config_markout, #1999).
/ .
/ What is held here, against the issue's acceptance list:
/ .
/   every result resolves to its configuration   the calculation stamps config_id, pure; the
/                                                enriched read resolves it from the snapshot
/   runs pin before they calculate               tests/q/test_hdb_*_backfill.q and
/                                                test_fx_markout.q hold the jobs to it; this
/                                                file holds the pin and the publish guard
/   partial backfills keep lineage               a window re-scored under another configuration
/                                                replaces its own rows only; every row still
/                                                resolves to the snapshot that produced it
/   no latest-configuration substitution         a newer snapshot never answers for an older row
/   missing and conflicting ids fail explicitly  exact text
/   the pure calculation stays pure              it stamps an id and touches no store

.qt.qpipe.transform.config_markout.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status-config-markout"];
    system"mkdir -p build/test-status-config-markout";
    }

.qt.qpipe.transform.config_markout.setUp_fresh:{[] .qt.support.reset_snapshots[];}

.qt.qpipe.transform.config_markout.dom:{[] .qpipe.transform.fx_domain.domain}

/ The shipped FX job spec, and the same with one thing changed.
.qt.qpipe.transform.config_markout.spec:{[changes] .qpipe.transform.fx_markout_outputs.job_spec,changes}

/ A EURUSD buy and the books around it, `dt` later than the sample's, as fill `id`.
/ @return executions and market_data
.qt.qpipe.transform.config_markout.inputs:{[dt;id]
    e:.qpipe.transform.fx_markout_outputs.sample_executions[];
    m:.qpipe.transform.fx_markout_outputs.sample_books[];
    (update source_time:source_time+dt, fill_id:(count i)#enlist string id from e;update source_time:source_time+dt from m)}

/ --- the calculation is pure ----------------------------------------------------------

.qt.qpipe.transform.config_markout.test_the_calculation_stamps_the_id_it_computes_and_touches_no_store:{[t]
    spec:.qt.qpipe.transform.config_markout.spec[()!()];
    in_:.qt.qpipe.transform.config_markout.inputs[0D;`x1];
    r:.qpipe.transform.fx_markout.calc[spec;in_ 0;in_ 1];
    d:.qt.qpipe.transform.config_markout.dom[];
    id:.qpipe.transform.config_markout.id[d;.qpipe.transform.markout_core.validate[d;spec]];
    .qunit.assertEquals[distinct r`config_id;enlist id;"every row names the one configuration"];
    .qunit.assertEquals[count .qetl.snapshot.list[`];0;"and nothing was recorded by calculating"];
    lines:read0 `:src/etl/transforms/markout_core.q;
    code:" " sv lines where not (first each lines)="/";
    pats:("snapshot.record";"snapshot.require";"snapshot.audit";"snapshot.reload";"snapshot.attach";"snapshot.list";"snapshot.show";"snapshot.store";"etl_config_snapshots";"config_markout.pin");
    found:pats where {[c;p] 0<count ss[c;p]}[code] each pats;
    .qunit.assertEquals[found;();"markout_core.q never reaches a store: it asks only for the id, a function of the spec"]};

.qt.qpipe.transform.config_markout.test_the_shipped_specs_ids_are_those_of_their_validated_specs:{[t]
    f:{[d;s] .qpipe.transform.config_markout.id[d;.qpipe.transform.markout_core.validate[d;s]]};
    .qunit.assertEquals[.qpipe.transform.fx_markout_outputs.config_id;f[.qpipe.transform.fx_domain.domain;.qpipe.transform.fx_markout_outputs.job_spec];"fx job spec"];
    .qunit.assertEquals[.qpipe.transform.fx_markout.config_id;f[.qpipe.transform.fx_domain.domain;.qpipe.transform.fx_markout.default_spec];"fx default spec"];
    .qunit.assertEquals[.qpipe.transform.crypto_markout_outputs.config_id;f[.qpipe.transform.crypto_markout.domain;.qpipe.transform.crypto_markout_outputs.job_spec];"crypto job spec"];
    .qunit.assertEquals[.qpipe.transform.eq_markout_outputs.config_id;f[.qpipe.transform.eq_domain.domain;.qpipe.transform.eq_markout_outputs.job_spec];"equity job spec"]};

.qt.qpipe.transform.config_markout.test_a_spec_that_states_a_default_is_the_spec_that_leaves_it_out:{[t]
    d:.qt.qpipe.transform.config_markout.dom[];
    full:.qt.qpipe.transform.config_markout.spec[()!()];
    bare:(`max_age`tolerance) _ full;
    .qunit.assertEquals[.qpipe.transform.config_markout.content[d;bare];.qpipe.transform.config_markout.content[d;full];"the completed spec is what is recorded"]};

.qt.qpipe.transform.config_markout.test_each_parameter_the_snapshot_records_makes_another_configuration:{[t]
    d:.qt.qpipe.transform.config_markout.dom[];
    s:.qt.qpipe.transform.config_markout.spec;
    id:{[d;sp] .qpipe.transform.config_markout.id[d;.qpipe.transform.markout_core.validate[d;sp]]}[d;];
    base:id s[()!()];
    others:(id s[enlist[`horizons]!enlist 0D00:00:01 0D00:00:20];
            id s[enlist[`max_age]!enlist 0D00:00:09];
            id s[enlist[`report_ccy]!enlist `EUR];
            id s[enlist[`rate_timing]!enlist `horizon];
            id s[enlist[`rates]!enlist enlist[`PLN]!enlist 0.25];
            id s[enlist[`tolerance]!enlist 1e-3];
            id[s[()!()]] ;
            .qpipe.transform.config_markout.id[@[d;`revision;:;`fx_r2];.qpipe.transform.markout_core.validate[d;s[()!()]]]);
    .qunit.assertEquals[others 6;base;"the same spec is the same configuration"];
    .qunit.assertEquals[count distinct base,others;8;"horizons, max_age, report_ccy, rate_timing, a declared rate, the FX tolerance and the domain's rules revision each make another"]};

.qt.qpipe.transform.config_markout.test_the_snapshot_records_the_code_contract_and_domain_revisions:{[t]
    c:.qpipe.transform.config_markout.content[.qt.qpipe.transform.config_markout.dom[];.qt.qpipe.transform.config_markout.spec[()!()]];
    .qunit.assertEquals[(c`contract_version;c`code_revision;c`domain;c`domain_revision);(4;1;`fx;`fx_r1);"contract, code, domain and its rules"];
    .qunit.assertEquals[c`datasets;`fx_markout`fx_markout_wide;"the datasets the spec produces"];
    .qunit.assertEquals[(c`report_ccy;c`rate_timing;c`horizons);(`USD;`execution;-0D00:00:01 0D00:00:00 0D00:00:01 0D00:00:10);"the validated parameters, horizons ascending"];
    .qunit.assertTrue[`convention in key c`domain_spec;"and the domain's own spec keys"]};

/ --- pinning and the publish guard ----------------------------------------------------

.qt.qpipe.transform.config_markout.test_pinning_records_the_snapshot_once_and_reports_why:{[t]
    d:.qt.qpipe.transform.config_markout.dom[];
    sp:.qt.qpipe.transform.config_markout.spec[()!()];
    a:.qpipe.transform.config_markout.pin[d;sp;"first pin"];
    b:.qpipe.transform.config_markout.pin[d;sp;"second pin"];
    .qunit.assertEquals[(a;count .qetl.snapshot.list[`]);(b;1);"pinning twice is one snapshot"];
    snap:first .qetl.snapshot.list[`markout];
    .qunit.assertEquals[(snap`snapshot_id;snap`reason;snap`datasets;snap`digest_ok);(.qpipe.transform.fx_markout_outputs.config_id;"first pin";`fx_markout`fx_markout_wide;1b);"the id the rows will carry, the first reason, the datasets, a good digest"];
    .qunit.assertThrows[.qpipe.transform.config_markout.pin[d;;"bad"];enlist[`rate_timing]!enlist `never;"*spec is missing*";"a spec the core refuses is not recorded"];
    .qunit.assertEquals[count .qetl.snapshot.list[`];1;"and nothing was recorded for it"]};

.qt.qpipe.transform.config_markout.test_the_publish_guard_holds_rows_naming_an_unpinned_configuration:{[t]
    in_:.qt.qpipe.transform.config_markout.inputs[0D;`x1];
    rows:.qpipe.transform.fx_markout.calc[.qt.qpipe.transform.config_markout.spec[()!()];in_ 0;in_ 1];
    f:.qpipe.transform.config_markout.check_pinned rows;
    .qunit.assertEquals[(f`check;f`status);(enlist `config_unpinned;enlist `fail);"calculated, not pinned: the batch is refused"];
    d:first f`detail;
    .qunit.assertTrue[(d like "snapshot: markout_*") and d like "*is not recorded*";"naming the snapshot"];
    .qpipe.transform.fx_markout_outputs.pin[];
    .qunit.assertEquals[count .qpipe.transform.config_markout.check_pinned rows;0;"pinned, it passes"];
    nameless:update config_id:` from rows;
    .qunit.assertEquals[(.qpipe.transform.config_markout.check_pinned nameless)`detail;enlist "snapshot: a result row names no configuration (null config_id)";"a row naming none cannot be explained"];
    .qunit.assertEquals[count .qpipe.transform.config_markout.check_pinned 0#rows;0;"an empty batch has nothing to explain"]};

.qt.qpipe.transform.config_markout.test_strict_mode_fails_a_batch_with_a_markout_that_found_no_reference:{[t]
    rows:([] fill_id:("f1";"f2";"f3";"f4"); horizon:4#0D00:00:10; kind:4#`total; status:`ok`unavailable`clock_mismatch`no_rate);
    setenv[`UQF_MARKOUT_REQUIRE_REFERENCE;""];
    off:.qpipe.transform.config_markout.check_reference rows;
    setenv[`UQF_MARKOUT_REQUIRE_REFERENCE;enlist "1"];
    f:.qpipe.transform.config_markout.check_reference rows;
    g:.qpipe.transform.config_markout.check_reference select from rows where status in `ok`no_rate;
    setenv[`UQF_MARKOUT_REQUIRE_REFERENCE;""];
    .qunit.assertEquals[count off;0;"off by default: no failures"];
    .qunit.assertEquals[f`detail;enlist "strict mode: 2 markout(s) found no reference (clock_mismatch 1, unavailable 1); first: f2 at 0D00:00:10.000000000 (unavailable), f3 at 0D00:00:10.000000000 (clock_mismatch)";"names the count by status and the first fills"];
    .qunit.assertEquals[(f`check;f`status);(enlist `reference_found;enlist `fail);"a failed check"];
    .qunit.assertEquals[count g;0;"ok and no_rate rows (a known move) pass strict mode"]};

.qt.qpipe.transform.config_markout.test_a_snapshot_pinned_before_a_failed_publication_survives_with_no_results:{[t]
    / the interruption point between "pinned" and "published": the pin is on disk, no row exists
    id:first .qpipe.transform.fx_markout_outputs.pin[];
    ![`.;();0b;enlist `etl_config_snapshots];
    `.qetl.snapshot.verified set `symbol$();
    .qetl.snapshot.attach[];
    .qunit.assertEquals[.qetl.snapshot.list[`][`snapshot_id];enlist id;"after a restart the snapshot is there"];
    .qunit.assertEquals[first (.qetl.snapshot.require id)`kind;`markout;"and readable"];
    / re-running pins the same one: no second snapshot for the retry
    .qunit.assertEquals[(first .qpipe.transform.fx_markout_outputs.pin[];count .qetl.snapshot.list[`]);(id;1);"a retry reuses it"]};

/ --- reading a result's configuration ---------------------------------------------------

.qt.qpipe.transform.config_markout.test_the_enriched_read_shows_the_configuration_beside_the_results:{[t]
    in_:.qt.qpipe.transform.config_markout.inputs[0D;`x1];
    rows:.qpipe.transform.fx_markout.calc[.qt.qpipe.transform.config_markout.spec[()!()];in_ 0;in_ 1];
    .qpipe.transform.fx_markout_outputs.pin[];
    e:.qpipe.transform.config_markout.enrich rows;
    .qunit.assertEquals[count e;count rows;"one row in, one row out"];
    .qunit.assertEquals[(cols e) except cols rows;`contract_version`code_revision`domain`domain_revision`report_ccy`rate_timing`max_age`legacy`digest;"the configuration's fields are added"];
    .qunit.assertEquals[distinct select contract_version, report_ccy, rate_timing from e;([] contract_version:enlist 4; report_ccy:enlist `USD; rate_timing:enlist `execution);"read from the producing snapshot"];
    .qunit.assertEquals[distinct e`domain_revision;enlist `fx_r1;"with the rules' revision"]};

.qt.qpipe.transform.config_markout.test_a_row_whose_snapshot_is_missing_fails_and_is_never_given_another:{[t]
    in_:.qt.qpipe.transform.config_markout.inputs[0D;`x1];
    rows:.qpipe.transform.fx_markout.calc[.qt.qpipe.transform.config_markout.spec[()!()];in_ 0;in_ 1];
    / a different configuration IS pinned, and is the latest - it must not answer for these rows
    .qpipe.transform.config_markout.pin[.qt.qpipe.transform.config_markout.dom[];.qt.qpipe.transform.config_markout.spec[enlist[`report_ccy]!enlist `EUR];"the newer one"];
    id:first distinct rows`config_id;
    msg:"snapshot: ",string[id]," is not recorded - a result must name the configuration that produced it; there is no default to fall back to";
    .qunit.assertThrows[.qpipe.transform.config_markout.enrich;rows;msg;"enrich"];
    .qunit.assertThrows[.qpipe.transform.config_markout.params;rows;msg;"params"];
    .qunit.assertThrows[.qpipe.transform.config_markout.require_version[;3];rows;msg;"a consumer pinned to a version"]};

.qt.qpipe.transform.config_markout.test_a_consumer_pinned_to_a_version_refuses_another:{[t]
    in_:.qt.qpipe.transform.config_markout.inputs[0D;`x1];
    rows:.qpipe.transform.fx_markout.calc[.qt.qpipe.transform.config_markout.spec[()!()];in_ 0;in_ 1];
    .qpipe.transform.fx_markout_outputs.pin[];
    .qunit.assertEquals[count .qpipe.transform.config_markout.require_version[rows;4];count rows;"the pinned version passes"];
    .qunit.assertThrows[.qpipe.transform.config_markout.require_version[;5];rows;"config_markout: contract version 4 is not the pinned 5";"another version"]};

/ --- partial backfills keep lineage ------------------------------------------------------

.qt.qpipe.transform.config_markout.test_a_partial_backfill_replaces_its_window_and_every_row_still_resolves_to_its_producer:{[t]
    d:.qt.qpipe.transform.config_markout.dom[];
    specA:.qt.qpipe.transform.config_markout.spec[()!()];
    specB:.qt.qpipe.transform.config_markout.spec[enlist[`max_age]!enlist 0D00:00:09];
    idA:.qpipe.transform.config_markout.pin[d;specA;"the first backfill"];
    / two windows an hour apart, both scored under A
    w1:.qt.qpipe.transform.config_markout.inputs[0D;`x1];
    w2:.qt.qpipe.transform.config_markout.inputs[0D01:00;`x2];
    score:{[spec;in_] .qpipe.transform.fx_markout_outputs.stamped_with[spec;`long;in_ 0;in_ 1]};
    existing:(score[specA;w1]),score[specA;w2];
    / a later partial backfill re-scores ONLY the first window, under B, replacing it
    idB:.qpipe.transform.config_markout.pin[d;specB;"a corrected reference age"];
    batch:score[specB;w1];
    opts:`row_key`target`time_column`range_from`range_to`partition_column`partition!(`venue`fill_id`horizon`kind`step;`fx_markout;`source_time;2026.09.17D10:00:00;2026.09.17D11:00:00;`;`);
    after:.qetl.io.resolve[`replace;existing;batch;opts];
    .qunit.assertTrue[idA<>idB;"the changed reference age is another configuration"];
    .qunit.assertEquals[(count after;count existing);(count existing;count existing);"as many rows: the window was replaced, not added to"];
    first_window:select from after where source_time<2026.09.17D11:00:00;
    second_window:select from after where source_time>=2026.09.17D11:00:00;
    .qunit.assertEquals[(distinct first_window`config_id;distinct second_window`config_id);(enlist idB;enlist idA);"the replaced rows name B, the untouched rows still name A"];
    p:.qpipe.transform.config_markout.params after;
    pa:first select from p where config_id=idA;
    pb:first select from p where config_id=idB;
    .qunit.assertEquals[(pa`max_age;pb`max_age);(0D00:00:05;0D00:00:09);"each resolves to the max_age its own snapshot recorded"];
    .qunit.assertEquals[(count .qetl.snapshot.list[`markout];.qetl.snapshot.require[idA]`snapshot_id);(2;enlist idA);"the superseded configuration is still recorded: nothing replaced a snapshot"]};

.qt.qpipe.transform.config_markout.test_status_counts_sum_to_the_rows_by_status:{[t]
    r:([] status:`ok`unavailable`ok`no_rate`unavailable`ok);
    .qunit.assertEquals[.qpipe.transform.config_markout.status_counts r;`ok`unavailable`no_rate!3 2 1;"each status once, in order of first appearance, with its rows"];
    .qunit.assertEquals[sum .qpipe.transform.config_markout.status_counts r;count r;"and the counts decompose the rows"];
    .qunit.assertEquals[.qpipe.transform.config_markout.status_counts 0#r;(`symbol$())!`long$();"an empty batch counts nothing"];
    .qunit.assertThrows[.qpipe.transform.config_markout.status_counts;([] x:1 2);"*status*";"a batch without status is refused by name"]};

/ #3152: the dry-run test is not trapped - a mode that cannot be read fails the check, never defaults to a write.
.qt.qpipe.transform.config_markout.test_the_guard_fails_on_a_mode_it_cannot_read:{[t]
    in_:.qt.qpipe.transform.config_markout.inputs[0D;`x1];
    rows:.qpipe.transform.fx_markout.calc[.qt.qpipe.transform.config_markout.spec[()!()];in_ 0;in_ 1];
    setenv[`UQF_MODE;"plna"];
    .qunit.assertThrows[.qpipe.transform.config_markout.check_pinned;rows;"mode: plna is not one of validate, plan, dry_run, run";"a typo for plan is not a run"]};

.qt.qpipe.transform.config_markout.test_executions_with_is_not_captured_by_a_column_named_wanted:{[t]
    b:([] venue:`a`a`a; fill_id:("x";"x";"y"); status:`unavailable`unavailable`ok);
    .qunit.assertEquals[.qpipe.transform.config_markout.executions_with[update wanted:`zz from b;`unavailable];1;"one unavailable execution"]};
