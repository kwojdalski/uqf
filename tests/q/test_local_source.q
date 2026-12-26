/ test_local_source.q - the `local transport: a source read from an HDB
/ directory's files (.qetl.source.local, local_read, local_root).
/ .
/ Every HDB here is a temporary one written by the test, under build/, with a
/ sym file that DIFFERS from this process's own `sym` - the case a plain
/ `get` gets silently wrong, and the reason local_read decodes against the
/ HDB's own file. No real HDB is read.


/ A two-day HDB: `trades on 2026.09.17 and 2026.09.18, its sym file in the
/ opposite order to the symbols' first use, so position 0 is USDJPY.
.qt.qetl.source.local.dir:{[] "build/test-local-hdb"}
.qt.qetl.source.local.build:{[]
    d:.qt.qetl.source.local.dir[];
    system"rm -rf ",d; system"mkdir -p ",d;
    (hsym `$d,"/sym") set `USDJPY`EURUSD;
    / enumerated by POSITION against that file, as a writer of that HDB would
    / leave them: 1 is EURUSD, 0 is USDJPY. `sym!ix enumerates against this
    / PROCESS's `sym, so it is set to one of its own for the write and put
    / back (#1694): a q that re-enumerates on a splayed set (PeachQ) otherwise
    / wrote whatever symbols an earlier suite had left at those positions, and
    / a test passed or failed on which suites ran first.
    keep:@[get;`sym;{`symbol$()}];
    `sym set `PROCA`PROCB;
    {[d;dt;ix;px] (hsym `$d,"/",string[dt],"/trades/") set
        ([] time:dt+0D10:00 0D11:00; sym:`sym!ix; px:px)}[d]'[
        2026.09.17 2026.09.18;(1 0;0 1);(1.1 150.;151. 1.2)];
    `sym set keep;
    hsym `$d}

.qt.qetl.source.local.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

/ A source and worker over the local HDB, defined once.
.qt.qetl.source.local.beforeNamespace_define:{[]
    .qetl.source.define[`loctest_src;
        `source`table_name`time_column`row_key`columns`types`query`fixture`tz`transport!
        (`loctest_src;`trades;`time;`time`sym;`time`sym`px;"psf";
         {[h;range_from;range_to]
            .qetl.source.local[h;{[read;from_ts;to_ts]
                select time, sym, px from read[`trades;from_ts;to_ts]
                    where time>=from_ts, time<to_ts
              };range_from;range_to]};
         {[] ([] time:enlist 2026.09.17D10:00; sym:enlist `FIXTURE; px:enlist 0f)};
         `UTC;`local)];
    .qetl.transform.define[`loctest_passthrough;`inputs`output`fn`examples!(
        enlist[`batch]!enlist ([] time:`timestamp$(); sym:`symbol$(); px:`float$());
        ([] time:`timestamp$(); sym:`symbol$(); px:`float$());
        {[batch] batch};
        enlist `inputs`expected!(
            enlist[`batch]!enlist ([] time:enlist 2026.09.17D10:00; sym:enlist `EURUSD; px:enlist 1.1);
            ([] time:enlist 2026.09.17D10:00; sym:enlist `EURUSD; px:enlist 1.1)))];
    .qetl.job.bounded.define[`loctest_backfill;
        `source`outputs`width`transform!(`loctest_src;enlist `loctest_out;1D;`loctest_passthrough)];
    }

.qt.qetl.source.local.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    .qetl.job.bounded.state.release_lock `loctest_backfill;
    .qetl.job.bounded.state.clear_checkpoint `loctest_backfill;
    `loctest_out set ([] time:`timestamp$(); sym:`symbol$(); px:`float$());
    .qt.qetl.source.local.root:.qt.qetl.source.local.build[];
    }

.qt.qetl.source.local.tearDown_release:{[] .qpipe.job.loctest_backfill.cleanup[]; setenv[`UQF_SOURCE_CRED_LOCTEST_SRC;""];}

.qt.qetl.source.local.spec:{[] `source_version`range_from`range_to!(`v1;2026.09.17D00:00;2026.09.19D00:00)}

/ --- reading ----------------------------------------------------------------

.qt.qetl.source.local.test_symbols_are_decoded_against_the_hdbs_own_sym_file:{[t]
    r:.qetl.source.local_read[.qt.qetl.source.local.root;`trades;2026.09.17D00:00;2026.09.18D00:00];
    .qunit.assertEquals[exec sym from r;`EURUSD`USDJPY;
        "the HDB's own sym file, whatever this process has loaded as `sym"]};

.qt.qetl.source.local.test_a_read_spans_every_partition_the_window_touches:{[t]
    r:.qetl.source.local_read[.qt.qetl.source.local.root;`trades;2026.09.17D12:00;2026.09.18D01:00];
    .qunit.assertEquals[(count r;distinct r`date);(4;2026.09.17 2026.09.18);
        "whole partitions, with their date - the query filters the rows"]};

.qt.qetl.source.local.test_a_window_with_no_partition_is_empty_in_the_tables_shape:{[t]
    r:.qetl.source.local_read[.qt.qetl.source.local.root;`trades;2026.10.01D00:00;2026.10.02D00:00];
    .qunit.assertEquals[(count r;cols r);(0;`date`time`sym`px);"empty, but a table a select can run on"]};

.qt.qetl.source.local.test_a_table_no_partition_holds_is_refused_by_name:{[t]
    .qunit.assertThrows[{.qetl.source.local_read[.qt.qetl.source.local.root;`nope;x 0;x 1]};
        (2026.09.17D00:00;2026.09.18D00:00);"local: no partition of nope under *";
        "named, not an empty result that hides a typo"]};

.qt.qetl.source.local.test_a_column_enumerated_against_another_domain_uses_that_domain:{[t]
    / `venue, not `sym: decoding by sym's positions returned `b`a`b for `Y`X`Y.
    d:"build/test-local-venue"; system"rm -rf ",d; system"mkdir -p ",d;
    (hsym `$d,"/sym") set `a`b;
    (hsym `$d,"/venue") set `X`Y;
    `venue set `X`Y;
    (hsym `$d,"/2026.09.17/t/") set ([] time:2026.09.17D10:00 2026.09.17D10:01 2026.09.17D10:02; v:`venue$`Y`X`Y);
    delete venue from `.;
    r:.qetl.source.local_read[hsym `$d;`t;2026.09.17D00:00;2026.09.18D00:00];
    .qunit.assertEquals[exec v from r;`Y`X`Y;"each column against its own domain's file"]};

.qt.qetl.source.local.test_a_missing_domain_file_is_refused_not_decoded_to_blanks:{[t]
    d:"build/test-local-nosym"; system"rm -rf ",d; system"mkdir -p ",d;
    / Enumerated against a `sym set only for this write; the process's own
    / `sym - which the HDB writers in other suites rely on - is put back.
    keep:@[get;`sym;{[e] `symbol$()}];
    `sym set `a`b;
    (hsym `$d,"/2026.09.17/t/") set ([] time:2026.09.17D10:00 2026.09.17D10:01; s:`sym$`a`b);
    `sym set keep;
    .qunit.assertThrows[{.qetl.source.local_read[hsym `$x;`t;2026.09.17D00:00;2026.09.18D00:00]};d;
        "local: column s is enumerated against `sym, but * does not exist";
        "no sym file, no blank symbols"]};

.qt.qetl.source.local.test_a_domain_file_too_short_for_the_column_is_refused:{[t]
    d:"build/test-local-short"; system"rm -rf ",d; system"mkdir -p ",d;
    keep:@[get;`sym;{[e] `symbol$()}];
    `sym set `a`b`c;
    (hsym `$d,"/2026.09.17/t/") set ([] time:2026.09.17D10:00 2026.09.17D10:01; s:`sym$`a`c);
    `sym set keep;
    (hsym `$d,"/sym") set enlist `a;
    .qunit.assertThrows[{.qetl.source.local_read[hsym `$x;`t;2026.09.17D00:00;2026.09.18D00:00]};d;
        "local: column s needs 3 entries of `sym*";"positions past the file's end are refused"]};

.qt.qetl.source.local.test_partitions_with_different_columns_are_refused_by_date:{[t]
    d:"build/test-local-drift"; system"rm -rf ",d; system"mkdir -p ",d;
    (hsym `$d,"/sym") set `a;
    (hsym `$d,"/2026.09.17/t/") set ([] time:enlist 2026.09.17D10:00; px:enlist 1f);
    (hsym `$d,"/2026.09.18/t/") set ([] time:enlist 2026.09.18D10:00; px:enlist 1f; qty:enlist 2);
    .qunit.assertThrows[{.qetl.source.local_read[hsym `$x;`t;2026.09.17D00:00;2026.09.19D00:00]};d;
        "local: t's columns differ between partitions 2026.09.18*";
        "named, not a list of dicts that fails in the query"]};

.qt.qetl.source.local.test_a_nested_symbol_list_column_is_decoded_row_by_row:{[t]
    / A list of symbols per row is stored as 77h - outside 20-76h, so it came
    / back as raw enum positions.
    d:"build/test-local-nested"; system"rm -rf ",d; system"mkdir -p ",d;
    keep:@[get;`sym;{[e] `symbol$()}];
    `sym set `x`y`z;
    (hsym `$d,"/sym") set `x`y`z;
    (hsym `$d,"/2026.09.17/t/") set ([] time:2026.09.17D10:00 2026.09.17D10:01; tags:(`sym$`x`y;`sym$enlist `z));
    `sym set keep;
    r:.qetl.source.local_read[hsym `$d;`t;2026.09.17D00:00;2026.09.18D00:00];
    .qunit.assertEquals[r`tags;(`x`y;enlist `z);"each row's symbols, decoded"]};

.qt.qetl.source.local.test_a_nested_enumerated_column_reads_its_domain_once:{[t]
    / #3390: decoded row by row, it read the whole domain file once per row.
    d:"build/test-local-nested-once"; system"rm -rf ",d; system"mkdir -p ",d;
    keep:@[get;`sym;{[e] `symbol$()}];
    `sym set `x`y`z;
    (hsym `$d,"/sym") set `x`y`z;
    (hsym `$d,"/2026.09.17/t/") set ([] time:2026.09.17D10:00+til 3; tags:(`sym$`x`y;`sym$`symbol$();`sym$`z`z`x));
    `sym set keep;
    real:.qetl.source.local_decode;
    .qt.qetl.source.local.decoded:0;
    .qetl.source.local_decode:{[real;root;c;v] .qt.qetl.source.local.decoded+:1; real[root;c;v]}[real];
    r:@[.qetl.source.local_read[hsym `$d;`t;2026.09.17D00:00];2026.09.18D00:00;{[e] e}];
    .qetl.source.local_decode:real;
    .qunit.assertEquals[r`tags;(`x`y;`symbol$();`z`z`x);"each row's symbols, the empty row kept"];
    .qunit.assertEquals[.qt.qetl.source.local.decoded;1;"one decode for the whole column"]};

/ #3432 GROWTH3-7: every enumerated column of every partition read the whole
/ domain file again, so a window cost what the source's sym file weighed. Read
/ once while its size holds: a planted copy of the same size is what decodes.
.qt.qetl.source.local.test_a_domain_file_is_read_once_while_its_size_holds:{[t]
    d:"build/test-local-domain-once"; system"rm -rf ",d; system"mkdir -p ",d;
    f:hsym `$d,"/sym";
    f set `x`y`z;
    keep:@[get;`sym;{[e] `symbol$()}];
    `sym set `x`y`z;
    v:`sym$`x`z;
    `sym set keep;
    .qunit.assertEquals[.qetl.source.local_decode[hsym `$d;`s;v];`x`z;"the first decode reads the file"];
    .qetl.source.local_domains[f]:(hcount f;`p`q`r);
    .qunit.assertEquals[.qetl.source.local_decode[hsym `$d;`s;v];`p`r;"the next one reuses what it read"];
    f set `x`y`z`w;
    .qunit.assertEquals[.qetl.source.local_decode[hsym `$d;`s;v];`x`z;"a file that grew is read again"];
    .qetl.source.local_domains[f]:(hcount f;`p`q`r`s);
    / no partition holds `t, so the read throws - after it has started afresh
    @[{.qetl.source.local_read[hsym `$x;`t;2026.09.17D00:00;2026.09.18D00:00]};d;{[e] e}];
    .qunit.assertEquals[.qetl.source.local_domains;(`symbol$())!();"and each read starts afresh"]};

.qt.qetl.source.local.test_a_domain_file_that_is_not_symbols_is_refused:{[t]
    d:"build/test-local-baddomain"; system"rm -rf ",d; system"mkdir -p ",d;
    keep:@[get;`sym;{[e] `symbol$()}];
    `sym set `a`b;
    (hsym `$d,"/2026.09.17/t/") set ([] time:2026.09.17D10:00 2026.09.17D10:01; s:`sym$`a`b);
    `sym set keep;
    (hsym `$d,"/sym") set 1 2 3;
    .qunit.assertThrows[{.qetl.source.local_read[hsym `$x;`t;2026.09.17D00:00;2026.09.18D00:00]};d;
        "local: * is not a symbol list - not a domain file";"longs are not symbols"]};

/ --- the credential is a path, checked when the worker connects -------------

.qt.qetl.source.local.test_a_path_that_does_not_exist_is_refused:{[t]
    .qunit.assertThrows[.qetl.source.local_root;"/no/such/hdb";"local: /no/such/hdb does not exist";
        "a wrong path fails"]};

.qt.qetl.source.local.test_a_file_is_not_an_hdb:{[t]
    .qunit.assertThrows[.qetl.source.local_root;.qt.qetl.source.local.dir[],"/sym";"local: *is a file, not an HDB directory";
        "the sym file itself is refused"]};

.qt.qetl.source.local.test_a_directory_with_no_sym_or_partition_is_not_an_hdb:{[t]
    system"mkdir -p build/test-local-empty";
    .qunit.assertThrows[.qetl.source.local_root;"build/test-local-empty";"local: *is it an HDB root?";
        "an empty directory is refused"]};

/ --- a worker over a local source -----------------------------------------

.qt.qetl.source.local.test_a_configured_path_reads_the_hdb:{[t]
    setenv[`UQF_SOURCE_CRED_LOCTEST_SRC;.qt.qetl.source.local.dir[]];
    .qpipe.job.loctest_backfill.init[.qt.qetl.source.local.spec[]];
    r:.qpipe.job.loctest_backfill.run[];
    rows:get `loctest_out;
    .qunit.assertEquals[(r`state;count rows;asc distinct rows`sym);(`completed;4;`EURUSD`USDJPY);
        "all four HDB rows, symbols decoded - not the fixture's one"]};

.qt.qetl.source.local.test_a_wrong_configured_path_fails_and_never_reads_the_fixture:{[t]
    setenv[`UQF_SOURCE_CRED_LOCTEST_SRC;"/no/such/hdb"];
    e:@[.qpipe.job.loctest_backfill.init;.qt.qetl.source.local.spec[];{x}];
    .qunit.assertTrue[(10h=type e) and e like "*/no/such/hdb does not exist*";
        "init fails, naming the path"];
    .qunit.assertEquals[count get `loctest_out;0;"and nothing - fixture or otherwise - was written"]};

.qt.qetl.source.local.test_an_unset_path_runs_on_the_fixture:{[t]
    setenv[`UQF_SOURCE_CRED_LOCTEST_SRC;""];
    .qpipe.job.loctest_backfill.init[.qt.qetl.source.local.spec[]];
    .qpipe.job.loctest_backfill.run[];
    .qunit.assertEquals[exec sym from get `loctest_out;enlist `FIXTURE;"the explicit fixture path, as before"]};

/ --- a fixture's windows are not the source's (#1082) -----------------------

/ The bug: a run with no credential recorded its fixture windows as covered
/ under v1, so the live run that followed once a credential was set found
/ the range done, fetched nothing, and left the synthetic row standing.
.qt.qetl.source.local.test_a_live_run_replaces_what_a_fixture_run_wrote:{[t]
    setenv[`UQF_SOURCE_CRED_LOCTEST_SRC;""];
    .qpipe.job.loctest_backfill.init[.qt.qetl.source.local.spec[]];
    .qpipe.job.loctest_backfill.run[];
    .qpipe.job.loctest_backfill.cleanup[];
    fv:`$"v1~fixture";
    fixture_covered:.qetl.coverage.is_covered[`loctest_out;`;fv;.z.p;2026.09.17D00:00;2026.09.19D00:00];
    setenv[`UQF_SOURCE_CRED_LOCTEST_SRC;.qt.qetl.source.local.dir[]];
    .qpipe.job.loctest_backfill.init[.qt.qetl.source.local.spec[]];
    r:.qpipe.job.loctest_backfill.run[];
    rows:get `loctest_out;
    .qunit.assertEquals[(fixture_covered;r`state;r`windows_completed);(1b;`completed;2);
        "the fixture covered its own release, and the live run still fetched both days"];
    .qunit.assertEquals[asc distinct rows`sym;`EURUSD`USDJPY;"the live rows, and the fixture's row is gone"];
    .qunit.assertEquals[.qetl.coverage.is_covered[`loctest_out;`;`v1;.z.p;2026.09.17D00:00;2026.09.19D00:00];1b;
        "v1 is covered by the live run"];
    .qunit.assertEquals[count .qetl.coverage.intervals[`loctest_out;`;fv;.z.p];0;
        "and the fixture's claims on those windows are withdrawn"]};

/ #1140: a fixture claim wider than the live window was withdrawn whole, so the
/ next live window saw no fixture claim, upserted, and left fixture rows
/ standing under a live claim.
.qt.qetl.source.local.test_a_fixture_claim_wider_than_the_live_window_keeps_its_remainders:{[t]
    setenv[`UQF_SOURCE_CRED_LOCTEST_SRC;.qt.qetl.source.local.dir[]];
    .qpipe.job.loctest_backfill.init[.qt.qetl.source.local.spec[]];
    fv:`$"v1~fixture";
    .qetl.coverage.stage_completion[`loctest_out;`;fv;2026.09.16D12:00;2026.09.18D12:00;1];
    w:`range_from`range_to!(2026.09.17D00:00;2026.09.18D00:00);
    .qetl.job.bounded.write_state[`loctest_backfill;`last_window;w];
    .qetl.job.bounded.runtime.retire_fixture_claims[`loctest_backfill;::];
    iv:.qetl.coverage.intervals[`loctest_out;`;fv;.z.p];
    .qunit.assertEquals[(iv`range_from;iv`range_to);
        (2026.09.16D12:00 2026.09.18D00:00;2026.09.17D00:00 2026.09.18D12:00);
        "the fixture keeps [c.from;w.from) and [w.to;c.to), and nothing inside the window"];
    later:`range_from`range_to!(2026.09.18D00:00;2026.09.19D00:00);
    .qunit.assertEquals[.qetl.job.bounded.runtime.fixture_claimed[`loctest_backfill;later];1b;
        "so the next live window still sees a fixture claim, and replaces rather than upserts"]};

/ A neighbor fixture claim the window does not touch is left as it is: read through the composed intervals, it was
/ merged with the window's claim and restaged as a duplicate remainder.
.qt.qetl.source.local.test_retiring_a_window_leaves_neighbor_fixture_claims_alone:{[t]
    setenv[`UQF_SOURCE_CRED_LOCTEST_SRC;.qt.qetl.source.local.dir[]];
    .qpipe.job.loctest_backfill.init[.qt.qetl.source.local.spec[]];
    fv:`$"v1~fixture";
    {[fv;d] .qetl.coverage.stage_completion[`loctest_out;`;fv;d;d+1D;1]}[fv] each 2026.09.16D00:00 2026.09.17D00:00 2026.09.18D00:00;
    .qetl.job.bounded.write_state[`loctest_backfill;`last_window;`range_from`range_to!(2026.09.17D00:00;2026.09.18D00:00)];
    .qetl.job.bounded.runtime.retire_fixture_claims[`loctest_backfill;::];
    c:select range_from,rows_published from .qetl.coverage.history[`loctest_out;`;fv] where superseded_at=.qetl.coverage.still_current;
    .qunit.assertEquals[(c`range_from;c`rows_published);(2026.09.16D00:00 2026.09.18D00:00;1 1j);"the two neighbors, once each, as they were"]};

.qt.qetl.source.local.test_a_fixture_run_must_be_asked_for:{[t]
    setenv[`UQF_SOURCE_CRED_LOCTEST_SRC;""];
    setenv[`UQF_FIXTURE_WRITES;""];
    .qunit.assertThrows[.qpipe.job.loctest_backfill.init;.qt.qetl.source.local.spec[];
        "init: loctest_src has no credential - refusing to write its fixture. Set UQF_SOURCE_CRED_LOCTEST_SRC, or UQF_FIXTURE_WRITES=1*";
        "a run with no credential is refused, naming both ways out"];
    .qunit.assertEquals[(count get `loctest_out;count .qetl.coverage.ledger[]);0 0;"and nothing was written"]};

.qt.qetl.source.local.test_a_dry_run_may_read_the_fixture_unasked:{[t]
    setenv[`UQF_SOURCE_CRED_LOCTEST_SRC;""];
    setenv[`UQF_FIXTURE_WRITES;""];
    setenv[`UQF_DRY_RUN;"true"];
    s:.qpipe.job.loctest_backfill.init[.qt.qetl.source.local.spec[]];
    .qunit.assertEquals[s`source_version;`$"v1~fixture";"a rehearsal writes nothing, so it is not refused"]};

.qt.qetl.source.local.test_cleanup_does_not_try_to_close_a_directory:{[t]
    setenv[`UQF_SOURCE_CRED_LOCTEST_SRC;.qt.qetl.source.local.dir[]];
    .qpipe.job.loctest_backfill.init[.qt.qetl.source.local.spec[]];
    h:.qetl.job.bounded.read_state[`loctest_backfill;`handle];
    .qpipe.job.loctest_backfill.cleanup[];
    .qunit.assertEquals[(type h;.qetl.job.bounded.read_state[`loctest_backfill;`handle]);(-11h;0Ni);
        "the handle was the directory, and cleanup forgets it without an hclose"]};

/ --- tracing -----------------------------------------------------------------

/ Every line `f` logs, context merged; TRACE on for the call.
.qt.qetl.source.local.logged:.qt.support.captured_log[1b]

.qt.qetl.source.local.test_a_local_query_is_traced_like_a_remote_one:{[t]
    lines:.qt.qetl.source.local.logged {.qetl.source.local[.qt.qetl.source.local.root;{[read;a;b] read[`trades;a;b]};2026.09.17D00:00;2026.09.18D00:00]};
    .qunit.assertEquals[lines[;1 2];((`source;"query sent");(`source;"query returned"));"sent, then returned"];
    .qunit.assertEquals[(lines[0;3]`transport;(lines[0;3]`request)~lines[1;3]`request;lines[1;3]`rows);(`local;1b;2);
        "transport local, one request number, the rows read"]};

.qt.qetl.source.local.test_a_traced_query_carries_its_whole_lambda_at_any_console_width:{[t]
    / -3! cut the call at the console width before log.q's full-width
    / rendering saw it - 79 characters at the default 80 columns.
    c:system"c"; system"c 25 80";
    f:{[read;from_ts;to_ts] select time, sym, px from read[`trades;from_ts;to_ts] where time>=from_ts, time<to_ts};
    / Through a global: `logged {..}[f]` would run the query before logged
    / installs its recorder.
    `.qt.qetl.source.local.f set f;
    lines:.qt.qetl.source.local.logged {.qetl.source.local[.qt.qetl.source.local.root;.qt.qetl.source.local.f;2026.09.17D00:00;2026.09.18D00:00]};
    system"c ",(" " sv string c);
    .qunit.assertEquals[lines[0;3]`call;string f;"the lambda's full text, not 79 characters and .."]};

.qt.qetl.source.local.test_a_failing_local_query_is_traced_and_rethrown:{[t]
    lines:.qt.qetl.source.local.logged {@[.qetl.source.local[.qt.qetl.source.local.root;{[read;a;b] '"bad query"};2026.09.17D00:00];
        2026.09.18D00:00;{`.qt.qetl.source.local.err set x}]};
    .qunit.assertEquals[(lines[;2];.qt.qetl.source.local.err);(("query sent";"query failed");"bad query");
        "the failure is traced under its request, and the caller still gets the error"]};


/ --- layouts, columns and metadata (#621) ------------------------------------

/ A segmented HDB: the sym file at the root, par.txt naming two segments
/ relative to it, 2026.09.17 in seg1 and 2026.09.18 in seg2.
.qt.qetl.source.local.segdir:{[] "build/test-local-seg"}
.qt.qetl.source.local.build_segmented:{[]
    d:.qt.qetl.source.local.segdir[];
    system"rm -rf ",d; system"mkdir -p ",d,"/seg1 ",d,"/seg2";
    (hsym `$d,"/sym") set `USDJPY`EURUSD;
    (hsym `$d,"/par.txt") 0: ("seg1";"seg2");
    {[d;seg;dt;ix;px] (hsym `$d,"/",seg,"/",string[dt],"/trades/") set
        ([] time:dt+0D10:00 0D11:00; sym:`sym!ix; px:px)}[d]'[
        ("seg1";"seg2");2026.09.17 2026.09.18;(1 0;0 1);(1.1 150.;151. 1.2)];
    hsym `$d}

.qt.qetl.source.local.test_a_segmented_hdb_is_read_across_its_segments:{[t]
    .qt.qetl.source.local.build_segmented[];
    root:.qetl.source.local_root .qt.qetl.source.local.segdir[];
    r:.qetl.source.local_read[root;`trades;2026.09.17D00:00;2026.09.19D00:00];
    .qunit.assertEquals[(.qetl.source.local_dates[root;-0Wd;0Wd];exec sym from r);
        (2026.09.17 2026.09.18;`EURUSD`USDJPY`USDJPY`EURUSD);
        "both segments' partitions, decoded against the root's own sym file"]};

.qt.qetl.source.local.test_a_missing_segment_is_refused_by_name:{[t]
    .qt.qetl.source.local.build_segmented[];
    (hsym `$.qt.qetl.source.local.segdir[],"/par.txt") 0: ("seg1";"seg2";"seg3");
    .qunit.assertThrows[.qetl.source.local_root;.qt.qetl.source.local.segdir[];"*does not exist or cannot be read*";
        "a segment par.txt names but the disk does not have fails at connect, not as no data"]};

.qt.qetl.source.local.test_a_month_partitioned_hdb_is_refused_by_name:{[t]
    d:"build/test-local-month";
    system"rm -rf ",d; system"mkdir -p ",d;
    (hsym `$d,"/sym") set enlist `EURUSD;
    (hsym `$d,"/2026.09/trades/") set ([] time:enlist 2026.09.17D10:00; px:enlist 1.1);
    .qunit.assertThrows[.qetl.source.local_root;d;"*partitioned by month*";
        "month partitions were skipped in silence; now the real cause is named"]};

.qt.qetl.source.local.test_an_int_partitioned_hdb_is_refused_by_name:{[t]
    d:"build/test-local-int";
    system"rm -rf ",d; system"mkdir -p ",d;
    (hsym `$d,"/sym") set enlist `EURUSD;
    (hsym `$d,"/7/trades/") set ([] time:enlist 2026.09.17D10:00; px:enlist 1.1);
    .qunit.assertThrows[.qetl.source.local_root;d;"*year or int*";"an int partition is refused too"]};

.qt.qetl.source.local.test_a_read_of_named_columns_reads_only_their_files:{[t]
    / px's file is gone from one partition: a whole read fails on it, a read
    / that does not ask for px never opens it.
    hdel hsym `$.qt.qetl.source.local.dir[],"/2026.09.17/trades/px";
    r:.qetl.source.local_read[.qt.qetl.source.local.root;(`trades;`time`sym);2026.09.17D00:00;2026.09.18D00:00];
    .qunit.assertEquals[(cols r;exec sym from r);(`date`time`sym;`EURUSD`USDJPY);
        "the requested columns, decoded, and the partition's date"]};

.qt.qetl.source.local.test_a_requested_column_the_table_lacks_is_refused:{[t]
    .qunit.assertThrows[{.qetl.source.local_read[.qt.qetl.source.local.root;(`trades;`time`qty);x;x+1D]};2026.09.17D00:00;
        "*has no column(s) qty*";"a missing column is named, not read as nulls"]};

/ `date is virtual, so a date-only read has no column file of its own to
/ count rows by (#2318).
.qt.qetl.source.local.test_a_date_only_read_returns_one_date_per_row:{[t]
    r:.qetl.source.local_read[.qt.qetl.source.local.root;(`trades;enlist `date);2026.09.17D00:00;2026.09.19D00:00];
    .qunit.assertEquals[r;([] date:2026.09.17 2026.09.17 2026.09.18 2026.09.18);
        "one date per row of each partition, and no other column"]};

.qt.qetl.source.local.test_a_date_only_read_of_no_partition_stays_empty:{[t]
    r:.qetl.source.local_read[.qt.qetl.source.local.root;(`trades;enlist `date);2026.10.01D00:00;2026.10.02D00:00];
    .qunit.assertEquals[(count r;meta r);(0;([c:enlist `date] t:enlist "d"; f:enlist `; a:enlist `));
        "empty, still a typed date column"]};

.qt.qetl.source.local.test_metadata_decodes_one_row_not_the_partition:{[t]
    / The sym file now holds one entry: enough for the first row of the newest
    / partition (position 0), too few to decode all of it (positions 0 1).
    (hsym `$.qt.qetl.source.local.dir[],"/sym") set enlist `USDJPY;
    .qunit.assertThrows[{.qetl.source.local_latest[x;`trades]};.qt.qetl.source.local.root;"*needs 2 entries*";
        "a whole-partition read decodes every row"];
    .qunit.assertEquals[.qetl.source.local_meta[.qt.qetl.source.local.root;`trades];
        ([] c:`date`time`sym`px; t:"dpsf");
        "the columns and types come from the .d file and one decoded row"]};

/ a finish killed between its two renames: read as a date with no table, its rows left the window with no word
.qt.qetl.source.local.test_a_date_parked_in_staging_is_refused_not_read_as_empty:{[t]
    r:.qt.qetl.source.local.root; s:.qetl.io.staging r;
    system "rm -rf ",s; system "mkdir -p ",s,"/old/2026.09.17";
    system "mv ",.qt.qetl.source.local.dir[],"/2026.09.17/trades ",s,"/old/2026.09.17/trades";
    whole:.[.qetl.source.local_read;(r;`trades;2026.09.17D00:00;2026.09.19D00:00);{[e] e}];
    other:count .qetl.source.local_read[r;`trades;2026.09.18D00:00;2026.09.19D00:00];
    has:@[.qetl.source.local_has[r;`quotes;];`date`dir!(2026.09.18;` sv r,`2026.09.18);{[e] e}];
    system "rm -rf ",s;
    .qunit.assertEquals[whole like "local: trades on 2026.09.17 is only in *";1b;"the window is refused, naming where the date is"];
    .qunit.assertEquals[other;2;"another date's window reads"];
    .qunit.assertEquals[has;0b;"a table nobody parked is simply absent"]};

/ --- mapped and claimed reads (#3488) -------------------------------------------------------------------

.qt.qetl.source.local.day:2026.09.17D00:00

.qt.qetl.source.local.test_a_read_naming_its_window_column_returns_only_the_windows_rows:{[t]
    r:.qetl.source.local_read[.qt.qetl.source.local.root;`table`time!(`trades;`time);2026.09.17D10:00;2026.09.18D10:00];
    .qunit.assertEquals[exec time from r;2026.09.17D10:00 2026.09.17D11:00;"half-open: 10:00 on the 17th in, 10:00 on the 18th out"];
    .qunit.assertEquals[exec sym from r;`EURUSD`USDJPY;"decoded against the HDB's own sym file"]};

.qt.qetl.source.local.test_a_sorted_window_column_is_searched_and_gives_the_rows_a_scan_does:{[t]
    d:.qt.qetl.source.local.dir[];
    / the 18th's time column, s# on disk
    f:hsym `$d,"/2026.09.18/trades/time";
    f set `s#get f;
    .qunit.assertEquals[attr get f;`s;"sorted on disk"];
    w:{[a;b] exec time from .qetl.source.local_read[.qt.qetl.source.local.root;`table`time!(`trades;`time);a;b]};
    .qunit.assertEquals[w[2026.09.18D10:30;2026.09.18D11:00:00.000000001];enlist 2026.09.18D11:00;"searched"];
    .qunit.assertEquals[w[2026.09.18D00:00;2026.09.18D10:00];`timestamp$();"an empty window is empty"];
    .qunit.assertEquals[.qetl.source.local_within[2026.09.18D10:00 2026.09.18D11:00;2026.09.18D10:30;2026.09.18D11:00:00.000000001];enlist 1;
        "and an unsorted column is scanned to the same rows"]};

.qt.qetl.source.local.test_a_read_naming_the_null_symbol_keeps_its_rows:{[t]
    d:"build/test-local-hdb-nullsym";
    system"rm -rf ",d; system"mkdir -p ",d;
    (hsym `$d,"/sym") set `a`b;
    / the null symbol is no entry of the file: .Q.en stores it as the enum null
    keep:@[get;`sym;{`symbol$()}];
    `sym set `a`b;
    (hsym `$d,"/2026.09.17/trades/") set ([] time:2026.09.17D10:00+0D01*til 4; sym:`sym!0 0N 1 0; px:1 2 3 4f);
    `sym set keep;
    k:{[d;syms] exec px from .qetl.source.local_read[hsym `$d;`table`time`syms!(`trades;`time;syms);2026.09.17D00:00;2026.09.18D00:00]}[d];
    got:(k enlist `;k `b,`);
    system"rm -rf ",d;
    .qunit.assertEquals[got;(enlist 2f;2 3f);"a null in syms matches the rows that hold it, as a select where sym in does"]};

.qt.qetl.source.local.test_a_null_in_syms_matches_both_forms_of_the_null:{[t]
    d:"build/test-local-hdb-nullsym2";
    system"rm -rf ",d; system"mkdir -p ",d;
    / a sym file that holds the null as an entry (PeachQ's writers do), and rows that store the enum null instead
    (hsym `$d,"/sym") set `a`,`b;
    keep:@[get;`sym;{`symbol$()}];
    `sym set `a`,`b;
    (hsym `$d,"/2026.09.17/trades/") set ([] time:2026.09.17D10:00+0D01*til 4; sym:`sym!0 1 0N 2; px:1 2 3 4f);
    `sym set keep;
    got:exec px from .qetl.source.local_read[hsym `$d;`table`time`syms!(`trades;`time;enlist `);2026.09.17D00:00;2026.09.18D00:00];
    system"rm -rf ",d;
    .qunit.assertEquals[got;2 3f;"the entry's rows and the enum nulls both"]};

.qt.qetl.source.local.test_a_read_naming_symbols_keeps_only_their_rows:{[t]
    r:.qt.qetl.source.local.root;
    k:{[r;syms] exec sym from .qetl.source.local_read[r;`table`time`syms!(`trades;`time;syms);2026.09.17D00:00;2026.09.19D00:00]}[r];
    .qunit.assertEquals[k enlist `USDJPY;`USDJPY`USDJPY;"compared by their positions in the HDB's sym file"];
    .qunit.assertEquals[k `EURUSD`USDJPY;`EURUSD`USDJPY`USDJPY`EURUSD;"several"];
    .qunit.assertEquals[k enlist `GBPUSD;`symbol$();"a symbol the HDB never saw keeps nothing"];
    / this process's own `sym holds other symbols at the same positions: the read never consults it
    keep:@[get;`sym;{`symbol$()}]; `sym set `USDJPY`GBPUSD`EURUSD;
    got:k enlist `EURUSD;
    `sym set keep;
    .qunit.assertEquals[got;`EURUSD`EURUSD;"whatever this process's own sym holds"]};

.qt.qetl.source.local.test_a_read_spec_that_is_not_one_is_refused_by_name:{[t]
    r:.qt.qetl.source.local.root;
    .qunit.assertThrows[.qetl.source.local_read[r;;.qt.qetl.source.local.day;.qt.qetl.source.local.day+1D];`table`window!(`trades;`time);
        "local: read takes table, columns, time, syms, sym_column, finished, date_skew - not window";"an unknown key"];
    .qunit.assertThrows[.qetl.source.local_read[r;;.qt.qetl.source.local.day;.qt.qetl.source.local.day+1D];`table`time!(`trades;`stamp);
        "*has no column(s) stamp*";"a window column the table lacks"]};

/ A partition big enough that copying it shows: a million rows, a window of a thousand.
.qt.qetl.source.local.big:{[]
    d:"build/test-local-big";
    system"rm -rf ",d; system"mkdir -p ",d;
    (hsym `$d,"/sym") set `AAA`BBB;
    keep:@[get;`sym;{`symbol$()}]; `sym set `AAA`BBB;
    n:1000000;
    (hsym `$d,"/2026.09.17/trades/") set ([] time:2026.09.17D00:00+1000000*til n; sym:`sym!n#0 1; px:n?100f);
    `sym set keep;
    hsym `$d}

.qt.qetl.source.local.test_a_windowed_read_copies_the_windows_rows_not_the_partition:{[t]
    r:.qt.qetl.source.local.big[];
    / time is 1ms apart: [0;1s) is a thousand rows of a million
    a:2026.09.17D00:00; b:a+0D00:00:01;
    .Q.gc[]; before:.Q.w[]`used;
    got:.qetl.source.local_read[r;`table`time!(`trades;`time);a;b];
    grew:(.Q.w[]`used)-before;
    .qunit.assertEquals[count got;1000;"the window's thousand rows"];
    / the partition's px and sym alone are 12 MB; a thousand rows of four columns are a few KB
    .qunit.assertTrue[grew<1000000;"the heap grew by the window's rows, not the partition's: ",string grew];
    .qunit.assertEquals[exec distinct sym from got;`AAA`BBB;"decoded after the rows were cut"]};

.qt.qetl.source.local.test_what_a_read_returns_stays_as_it_was_when_the_files_change:{[t]
    r:.qt.qetl.source.local.root;
    got:.qetl.source.local_read[r;`table`time!(`trades;`time);2026.09.17D00:00;2026.09.18D00:00];
    f:hsym `$.qt.qetl.source.local.dir[],"/2026.09.17/trades/px";
    / a writer's rename over the column file, as a compression or a keyed write leaves it
    (hsym `$(1_string f),".new") set 99 99f;
    system"mv ",(1_string f),".new ",1_string f;
    .qunit.assertEquals[exec px from got;1.1 150.;"the rows read are their own, not views of the file"]};

/ --- the claim ---

.qt.qetl.source.local.other:{[] "J"$first system"ps -o ppid= -p ",string .z.i}

.qt.qetl.source.local.unclaim:{[] r:.qt.qetl.source.local.root; system"rm -rf ",.qetl.io.hdb_claims[r]," ",.qetl.io.hdb_lock r}

.qt.qetl.source.local.test_a_read_waits_for_a_writer_of_its_partition_and_names_it:{[t]
    .qt.qetl.source.local.unclaim[];
    r:.qt.qetl.source.local.root;
    other:.qt.qetl.source.local.other[];
    w:.qetl.io.claim_take[r;`$"trades/2026.09.18";0D;other];
    .qetl.cfg.set_override[`hdb_lock_wait_seconds;"1"];
    got:@[.qetl.source.local_read[r;;2026.09.17D00:00;2026.09.19D00:00];`table`time!(`trades;`time);{x}];
    .qetl.cfg.reset[];
    .qunit.assertTrue[0<count got ss "could not claim trades/2026.09.17, trades/2026.09.18 to read";"refused after its wait, both dates in one claim"];
    .qunit.assertTrue[0<count got ss "held by pid ",string other;"naming the writer"];
    .qetl.io.claim_give w;
    .qunit.assertEquals[count .qetl.source.local_read[r;`table`time!(`trades;`time);2026.09.17D00:00;2026.09.19D00:00];4;"the writer gone, it reads"];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;0;"and gives its claim back"]};

.qt.qetl.source.local.test_a_read_shares_its_partition_with_another_reader:{[t]
    .qt.qetl.source.local.unclaim[];
    r:.qt.qetl.source.local.root;
    rd:.qetl.io.claim_take_as[r;`$"trades/2026.09.17";`read;0D;.qt.qetl.source.local.other[]];
    .qunit.assertEquals[count .qetl.source.local_read[r;`table`time!(`trades;`time);2026.09.17D00:00;2026.09.18D00:00];2;"read beside the other reader"];
    .qetl.io.claim_give rd};

.qt.qetl.source.local.test_a_read_holds_its_claim_while_it_takes_the_rows_out:{[t]
    .qt.qetl.source.local.unclaim[];
    r:.qt.qetl.source.local.root;
    held:.qetl.source.local_claimed[r;`trades;enlist 2026.09.17;{[r] .qetl.io.claim_mode each .qetl.io.claim_entries .qetl.io.hdb_claims r};enlist r];
    .qunit.assertEquals[held;enlist `read;"one read claim while inside"];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;0;"none after"]};

.qt.qetl.source.local.test_with_locks_lifted_a_read_claims_nothing:{[t]
    .qt.qetl.source.local.unclaim[];
    r:.qt.qetl.source.local.root;
    w:.qetl.io.claim_take[r;`$"trades/*";0D;.qt.qetl.source.local.other[]];
    .qetl.io.lift_locks "test";
    got:@[.qetl.source.local_read[r;;2026.09.17D00:00;2026.09.18D00:00];`table`time!(`trades;`time);{x}];
    .qetl.io.restore_locks[];
    .qetl.io.claim_give w;
    .qunit.assertEquals[count got;2;"read past the writer, as -no_lock asks"]};

.qt.qetl.source.local.test_an_hdb_whose_claims_cannot_be_recorded_is_refused_by_name:{[t]
    d:"build/test-local-ro";
    system"chmod -R u+w ",d," 2>/dev/null; rm -rf ",d; system"mkdir -p ",d,"/hdb";
    (hsym `$d,"/hdb/sym") set enlist `EURUSD;
    (hsym `$d,"/hdb/2026.09.17/trades/") set ([] time:enlist 2026.09.17D10:00; px:enlist 1.1);
    system"chmod a-w ",d;
    got:@[.qetl.source.local_read[hsym `$d,"/hdb";;2026.09.17D00:00;2026.09.18D00:00];`table`time!(`trades;`time);{x}];
    system"chmod u+w ",d;
    .qunit.assertTrue[got like "local: cannot claim the partitions of *";"refused, naming the root"];
    .qunit.assertTrue[0<count got ss "--no-lock";"and the way to read it anyway"]};

/ --- finished partitions ---

.qt.qetl.source.local.test_a_read_asking_for_finished_partitions_refuses_one_a_writer_left_unsorted:{[t]
    r:.qt.qetl.source.local.root;
    s:`table`time`finished!(`trades;`time;1b);
    / the fixture's partitions have no p# on sym: as a backfill leaves them between windows
    .qunit.assertThrows[.qetl.source.local_read[r;s;;2026.09.18D00:00];2026.09.17D00:00;
        "local: trades on 2026.09.17 is written but not finished*";"refused, naming the partition"];
    .qunit.assertEquals[count .qetl.source.local_read[r;@[s;`finished;:;0b];2026.09.17D00:00;2026.09.18D00:00];2;"read without asking"];
    / finished, as finish leaves it: p# on sym
    f:hsym `$.qt.qetl.source.local.dir[],"/2026.09.17/trades/sym";
    v:get f; f set `p#v asc v;
    .qunit.assertEquals[count .qetl.source.local_read[r;s;2026.09.17D00:00;2026.09.18D00:00];2;"a finished partition is read"]};

/ An empty partition (.Q.chk's fill, what retention leaves) has no p# on sym and nothing to sort: finished. One whose
/ first column is empty while another holds rows is half written, and is not.
.qt.qetl.source.local.test_an_empty_partition_is_finished_and_a_half_written_one_is_not:{[t]
    d:.qt.qetl.source.local.dir[];
    mk:{[d;day;px]
        b:d,"/",day,"/trades/"; system "mkdir -p ",b;
        (hsym `$b,".d") set `time`sym`px;
        (hsym `$b,"time") set `timestamp$();
        (hsym `$b,"sym") set `sym$`symbol$();
        (hsym `$b,"px") set px;
        d,"/",day,"/trades"}[d];
    empty:mk["2026.09.19";`float$()];
    half:mk["2026.09.20";1.1 2.2];
    r:.qt.qetl.source.local.root;
    .qunit.assertTrue[.qetl.io.is_finished_in[r;empty];"no rows in any column"];
    .qunit.assertTrue[not .qetl.io.is_finished_in[r;half];"a later column holds rows the first lacks"];
    s:`table`time`finished!(`trades;`time;1b);
    .qunit.assertEquals[count .qetl.source.local_read[r;s;2026.09.19D00:00;2026.09.20D00:00];0;"a finished read of the empty day returns no rows"]};

/ A partition with rows is settled by its first column: a later column nobody asked about is not opened.
.qt.qetl.source.local.test_a_partition_with_rows_is_not_read_beyond_its_first_column:{[t]
    d:.qt.qetl.source.local.dir[];
    b:d,"/2026.09.21/trades/"; system "mkdir -p ",b;
    (hsym `$b,".d") set `time`sym`px;
    (hsym `$b,"time") set enlist 2026.09.21D10:00;
    (hsym `$b,"sym") set `p#`sym!enlist 0;
    (hsym `$b,"px") 1: 0x0102;
    .qunit.assertTrue[.qetl.io.is_finished_in[.qt.qetl.source.local.root;d,"/2026.09.21/trades"];"judged by its sym p#, the damaged px never opened"]};

/ #3499 B15: finished is judged on the partition the read found, not the one .Q.par computes from the root:
/ in a segmented HDB the two differ for one date in two, and with relative segments .Q.par found nothing.
.qt.qetl.source.local.test_finished_is_judged_in_a_segmented_hdb_whichever_segment_holds_the_date:{[t]
    .qt.qetl.source.local.build_segmented[];
    root:.qetl.source.local_root .qt.qetl.source.local.segdir[];
    s:`table`time`finished!(`trades;`time;1b);
    .qunit.assertThrows[.qetl.source.local_read[root;s;;2026.09.18D00:00];2026.09.17D00:00;
        "local: trades on 2026.09.17 is written but not finished*";"the first segment's date"];
    .qunit.assertThrows[.qetl.source.local_read[root;s;;2026.09.19D00:00];2026.09.18D00:00;
        "local: trades on 2026.09.18 is written but not finished*";"the second segment's date"]};

/ #3499 B16: a window with no partition takes only the table's SHAPE from the newest one, and an unfinished
/ newest partition is not in the window to be refused.
.qt.qetl.source.local.test_an_empty_window_is_not_refused_for_the_newest_partition_being_unfinished:{[t]
    r:.qt.qetl.source.local.root;
    s:`table`time`finished!(`trades;`time;1b);
    got:.qetl.source.local_read[r;s;2026.09.25D00:00;2026.09.26D00:00];
    .qunit.assertEquals[(count got;cols got);(0;`date`time`sym`px);"no rows, in the table's shape"]};

/ #3499 B24: (name;columns) with one column is two symbols, a symbol vector, and was refused.
.qt.qetl.source.local.test_a_name_and_one_column_is_a_read:{[t]
    d:.qetl.source.read_spec (`trades;`px);
    .qunit.assertEquals[(d`table;d`columns);(`trades;enlist `px);"the second symbol is the column"];
    d:.qetl.source.read_spec (`trades;`px`sym);
    .qunit.assertEquals[d`columns;`px`sym;"as it was for two"]};

/ What a killed append leaves: columns of different lengths. Read as whole, the window column decided the rows and the shorter ones
/ gave nulls, or it was the short one and rows were lost, and the window was claimed.
.qt.qetl.source.local.cut:{[c;n] f:hsym `$.qt.qetl.source.local.dir[],"/2026.09.18/trades/",string c; v:get f; v:(neg n)_v til count v; hdel f; f set v}
.qt.qetl.source.local.test_a_partition_with_columns_of_different_lengths_is_refused:{[t]
    read:{[s] .qetl.source.local_read[.qt.qetl.source.local.root;s;2026.09.17D00:00;2026.09.19D00:00]};
    / a column in the middle that the read does not name changes none of its rows, and is not opened
    .qt.qetl.source.local.cut[`sym;1];
    .qunit.assertEquals[count read `table`columns`time!(`trades;`time`px;`time);4;"the read's own columns, the first and the last are whole"];
    .qt.qetl.source.local.build[];
    .qt.qetl.source.local.cut[`px;1];
    .qunit.assertThrows[read;`table`columns`time!(`trades;`time`px;`time);
        "local: trades on 2026.09.18 has columns of different lengths (time 2, px 1)*";"the value column is short"];
    .qunit.assertThrows[read;`table`columns`time!(`trades;`time`sym;`time);
        "local: trades on 2026.09.18 has columns of different lengths (time 2, px 1)*";"a column not asked for counts: the partition is torn"];
    .qunit.assertThrows[read;`trades;"local: trades on 2026.09.18 has columns of different lengths*";"a whole read"];
    .qunit.assertEquals[.qetl.source.local_meta[.qt.qetl.source.local.root;`trades]`c;`date`time`sym`px;"its shape is still what the table's is"];
    .qt.qetl.source.local.build[];
    .qt.qetl.source.local.cut[`time;1];
    .qunit.assertThrows[read;`table`columns`time!(`trades;`time`px;`time);
        "local: trades on 2026.09.18 has columns of different lengths (time 1, *";"the window column is short"];
    .qt.qetl.source.local.build[];
    .qunit.assertEquals[count read `trades;4;"whole again, read again"]};

/ A table directory without its .d read as a day without the table: no rows, and the day was claimed.
.qt.qetl.source.local.test_a_table_directory_without_its_d_is_refused:{[t]
    hdel hsym `$.qt.qetl.source.local.dir[],"/2026.09.18/trades/.d";
    .qunit.assertThrows[{.qetl.source.local_read[.qt.qetl.source.local.root;x;2026.09.18D00:00;2026.09.19D00:00]};`trades;
        "local: trades on 2026.09.18 is a directory with no .d*";"refused by name"];
    .qt.qetl.source.local.build[]};
