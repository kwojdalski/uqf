// test_gateway_runs.q - .uqf.worker_runs, the run ledger's rows the frontend's
// backfill coverage chart reads from the gateway (#3516). The ledger is written
// the way a worker persists it (src/etl/core/run.q), read by the gateway's file.

\l src/init.q
\l src/etl/core/backfill_state.q
\l src/etl/core/status.q
\l src/etl/core/append_log.q
\l src/etl/core/run.q
\l src/etl/core/intervals.q
\l src/etl/core/materialisation.q
\l scripts/torqcode/gateway/runs.q

.qt.qtorq.runs.dir:{[] system "mkdir -p build/test-gateway-runs"; (first system "pwd"),"/build/test-gateway-runs"}

.qt.qtorq.runs.ledger:{[]
    ([] run_id:3?0Ng; worker:`demo_a`demo_a`demo_b; process:`p1`p1`p2; host:3#`h; pid:1 2 3i;
        started_at:2026.12.01D01:00 2026.01.01D01:00 2026.06.01D01:00;
        ended_at:2026.12.01D02:00 2026.01.01D02:00 2026.06.01D02:00;
        status:`completed`failed`completed; dataset:3#`ds; source_version:3#`v1;
        range_from:2026.12.01D00:00 2026.01.01D00:00 2026.06.01D00:00;
        range_to:2026.12.03D00:00 2026.01.20D00:00 2026.06.02D00:00; width:3#1D;
        windows_planned:2 20 1; windows_completed:2 0 1; windows_failed:0 20 0; rows_published:5 0 1)}

.qt.qtorq.runs.test_every_run_of_a_worker_is_served_not_only_the_last:{[]
    d:.qt.qtorq.runs.dir[];
    (hsym `$d,"/etl_runs") set .qt.qtorq.runs.ledger[];
    old:getenv`UQF_STATUS_DIR; setenv[`UQF_STATUS_DIR;d];
    r:.uqf.worker_runs`demo_a;
    all_:.uqf.worker_runs`;
    setenv[`UQF_STATUS_DIR;old];
    .qunit.assertEquals[r`status;`failed`completed;"both runs of demo_a, oldest first"];
    .qunit.assertEquals[count all_;3;"the null symbol is every worker"];
    .qunit.assertEquals[cols r;.uqf.worker_runs_cols,`covered`dates`clipped_to;"the columns the chart reads"]}

/ The facts a chart needs to draw a run over only what it covered: its named days and its clip, from the metadata file
/ and its tail.
.qt.qtorq.runs.test_a_runs_dates_and_clip_are_served_from_its_facts:{[]
    d:.qt.qtorq.runs.dir[];
    l:.qt.qtorq.runs.ledger[];
    (hsym `$d,"/etl_runs") set l;
    m:([] run_id:l[`run_id] 0 2; dataset:2#`ds; range_from:l[`range_from] 0 2; range_to:l[`range_to] 0 2; label:`dates`clipped_to;
        text:("2026.12.01 2026.12.02";"2026.06.01D12:00:00.000000000"); recorded_at:2#.z.p);
    (hsym `$d,"/etl_run_meta") set 1#m;
    system "rm -f ",d,"/etl_run_meta.tail";
    .qetl.alog.append[d,"/etl_run_meta.tail";1_m];
    old:getenv`UQF_STATUS_DIR; setenv[`UQF_STATUS_DIR;d];
    r:`started_at xasc .uqf.worker_runs`;
    setenv[`UQF_STATUS_DIR;old];
    system "rm -f ",d,"/etl_run_meta ",d,"/etl_run_meta.tail";
    .qunit.assertEquals[r`dates;("";"";"2026.12.01 2026.12.02");"the dated run's days, from the file; \"\" for a range"];
    .qunit.assertEquals[r`clipped_to;0N 2026.06.01D12:00:00.000000000 0Np;"the clipped run's clip, from the tail; null for none"]}

.qt.qtorq.runs.test_no_ledger_is_no_runs:{[]
    old:getenv`UQF_STATUS_DIR; setenv[`UQF_STATUS_DIR;.qt.qtorq.runs.dir[],"/none"];
    r:.uqf.worker_runs`demo_a;
    setenv[`UQF_STATUS_DIR;old];
    .qunit.assertEquals[(count r;cols r);(0;.uqf.worker_runs_cols,`covered`dates`clipped_to);"typed and empty"]}

.qt.qtorq.runs.test_a_worker_that_is_not_a_symbol_is_refused:{[]
    .qunit.assertThrows[.uqf.worker_runs;"demo_a";"*the worker is a symbol*";"a string"]}

.qt.qtorq.runs.test_a_ledger_before_the_runs_range_says_what_to_run:{[]
    d:.qt.qtorq.runs.dir[];
    (hsym `$d,"/etl_runs") set `run_id`worker`status#.qt.qtorq.runs.ledger[];
    old:getenv`UQF_STATUS_DIR; setenv[`UQF_STATUS_DIR;d];
    e:@[.uqf.worker_runs;`;{x}];
    setenv[`UQF_STATUS_DIR;old];
    .qunit.assertTrue[(e like "*missing range_from*") and e like "*runs upgrade*";"names what is missing and the upgrade"]}

/ An unreadable metadata file leaves the facts out, not the runs: the chart still draws every run.
.qt.qtorq.runs.test_an_unreadable_metadata_file_still_serves_the_runs:{[]
    d:.qt.qtorq.runs.dir[];
    (hsym `$d,"/etl_runs") set .qt.qtorq.runs.ledger[];
    (hsym `$d,"/etl_run_meta") 1: 0x0102;
    old:getenv`UQF_STATUS_DIR; setenv[`UQF_STATUS_DIR;d];
    r:@[.uqf.worker_runs;`;{x}];
    setenv[`UQF_STATUS_DIR;old];
    system "rm -f ",d,"/etl_run_meta";
    .qunit.assertEquals[(count r;r`dates;null r`clipped_to);(3;3#enlist "";111b);"every run, with no facts"]}

/ The facts are grouped once, not searched per run: 20000 runs with six facts each are joined well inside a second.
.qt.qtorq.runs.test_the_facts_join_in_linear_time:{[]
    n:20000; ids:n?0Ng;
    m:([] run_id:raze 6#'ids; label:(6*n)#`dates`clipped_to`a`b`c`e; text:(6*n)#("2026.09.13";"2026.09.13D00:00:00.000000000";"x";"y";"z";"w"));
    d:.qt.qtorq.runs.dir[];
    (hsym `$d,"/etl_run_meta") set m;
    system "rm -f ",d,"/etl_run_meta.tail";
    s:.z.p; r:.uqf.worker_runs_facts[d;([] run_id:ids)]; e:.z.p-s;
    system "rm -f ",d,"/etl_run_meta";
    .qunit.assertEquals[(count r;distinct r`dates;distinct r`clipped_to);(n;enlist "2026.09.13";enlist 2026.09.13D00:00);"each run's facts"];
    .qunit.assertTrue[e<0D00:00:01;"linear: it was 7.7 s quadratic"]}

/ An interval as `covered` writes one: nanoseconds since 1970.
.qt.qtorq.runs.span:{[a;b] "/" sv string `long$(a;b)-1970.01.01D00:00}

/ A run whose claims were withdrawn since - a clean, a replay, a seed - was served with nothing to tell it from one whose rows
/ are there. Slices are kept apart; a run that found everything covered (idle) has no claims of its own.
.qt.qtorq.runs.test_a_run_is_covered_where_a_claim_of_its_slice_stands:{[]
    d:.qt.qtorq.runs.dir[];
    l:.qt.qtorq.runs.ledger[];
    (hsym `$d,"/etl_runs") set l;
    cur:.qetl.coverage.still_current;
    c:{[r;p;f;t;s] (`ds;p;`v1;f;t;1;f;s;r;`date$())};
    / demo_a of December: its first day withdrawn as `eu, while `us has that day; demo_b's one day stands in two halves
    (hsym `$d,"/etl_coverage") set .qetl.coverage.empty_ledger[] upsert (
        c[l[`run_id] 0;`eu;2026.12.01D00:00;2026.12.02D00:00;2026.12.05D00:00];
        c[l[`run_id] 0;`eu;2026.12.02D00:00;2026.12.09D00:00;cur];
        c[l[`run_id] 1;`us;2026.12.01D00:00;2026.12.02D00:00;cur];
        c[l[`run_id] 2;`eu;2026.06.01D00:00;2026.06.01D12:00;cur];
        c[l[`run_id] 2;`eu;2026.06.01D12:00;2026.06.02D00:00;cur]);
    old:getenv`UQF_STATUS_DIR; setenv[`UQF_STATUS_DIR;d];
    r:.uqf.worker_runs`;
    (hsym `$d,"/etl_runs") set update run_id:0Ng from l where i=0;
    idle:last .uqf.worker_runs`demo_a;
    (hsym `$d,"/etl_coverage") 1: 0x0102;
    unread:.uqf.worker_runs`;
    system "rm -f ",d,"/etl_coverage";
    gone:.uqf.worker_runs`;
    setenv[`UQF_STATUS_DIR;old];
    w:.qt.qtorq.runs.span;
    .qunit.assertEquals[r`covered;("";w[2026.06.01D00:00;2026.06.02D00:00];w[2026.12.02D00:00;2026.12.03D00:00]);
        "nothing of the failed run; the halves as one; and of the last only the day its own slice still has, to its range's end"];
    .qunit.assertEquals[idle`covered;w[2026.12.01D00:00;2026.12.03D00:00];"a run with no claims of its own counts every slice's"];
    .qunit.assertEquals[(unread`covered;gone`covered);(3#enlist enlist "?";3#enlist "");"a ledger that cannot be read is not one that claims nothing"]}

/ A ledger of a few years by the hour, and as many runs.
.qt.qtorq.runs.test_what_is_covered_is_read_in_linear_time:{[]
    n:20000; ids:n?0Ng; f:2024.01.01D00:00+0D01*til n;
    d:.qt.qtorq.runs.dir[];
    (hsym `$d,"/etl_coverage") set .qetl.coverage.empty_ledger[] upsert flip `dataset`partition`source_version`range_from`range_to`rows_published`recorded_at`superseded_at`run_id`touched!(
        n#`ds;n#`;n#`v1;f;f+0D01;n#1;f;n#.qetl.coverage.still_current;ids;n#enlist `date$());
    old:getenv`UQF_STATUS_DIR; setenv[`UQF_STATUS_DIR;d];
    s:.z.p; r:.uqf.worker_runs_covered ([] run_id:ids; dataset:n#`ds; source_version:n#`v1; range_from:f; range_to:f+0D01); e:.z.p-s;
    setenv[`UQF_STATUS_DIR;old]; system "rm -f ",d,"/etl_coverage";
    .qunit.assertEquals[r[`covered] n-1;.qt.qtorq.runs.span[last f;0D01+last f];"each run's own hour"];
    .qunit.assertTrue[e<0D00:00:02;"20000 runs over as many claims"]}
