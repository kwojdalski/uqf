/ test_q_benchmark.q - the q_benchmark source, its worker and the comparison (.qt.qpipe.job.q_benchmark).
/ Every run here is tiny (a few hundred rows, two timed repetitions): it proves what is recorded and
/ how it is compared, never how fast anything is.

.qt.qpipe.job.q_benchmark.size:200

/ The interpreter running this suite, as a declared row.
.qt.qpipe.job.q_benchmark.current:{[]
    found:.qpipe.source.q_benchmark.discover[];
    p:`$first .z.X;
    ([] name:enlist `current; path:enlist p; kind:enlist $[p in exec path from found where kind=`peachq; `peachq; `kdbx]; version:enlist `)}

/ The interpreters this machine has: the running one, then KDB-X and one PeachQ build when they are installed.
.qt.qpipe.job.q_benchmark.present:{[]
    found:select from .qpipe.source.q_benchmark.discover[] where .qpipe.source.q_benchmark.present each path;
    extra:select from found where not path in .qt.qpipe.job.q_benchmark.current[]`path;
    extra:distinct raze (select [1] from extra where kind=`kdbx;select [1] from extra where kind=`peachq);
    .qt.qpipe.job.q_benchmark.current[],extra}

/ A matrix spec over some interpreters, tiny and over every group.
.qt.qpipe.job.q_benchmark.spec:{[ips;groups]
    `interpreters`sizes`groups`reps`warmup!(ips;enlist .qt.qpipe.job.q_benchmark.size;groups;2;0)}

/ One run over every interpreter present, shared by the tests that read it.
.qt.qpipe.job.q_benchmark.run:{[]
    if[not `qt_q_benchmark_run in key `.;
        `qt_q_benchmark_run set .qpipe.source.q_benchmark.run_matrix[.qt.qpipe.job.q_benchmark.spec[.qt.qpipe.job.q_benchmark.present[];.qpipe.source.q_benchmark.groups];2026.12.01D00:00:00.000000000;"G"$"00000000-0000-0000-0000-0000000000aa"]];
    qt_q_benchmark_run}

.qt.qpipe.job.q_benchmark.test_discover_reads_the_xdg_cache_and_names_each_build:{[t]
    home:getenv `HOME; xdg:getenv `XDG_CACHE_HOME;
    dir:"build/test-q-benchmark-xdg";
    system "rm -rf ",dir;
    {[d;e] system "mkdir -p ",d,"/uqf/peachq/",e; (hsym `$d,"/uqf/peachq/",e,"/q") 0: enlist ""}[dir] each ("abcdef1234567890-Darwin-arm64-111111111111";"abcdef1234567890-Darwin-arm64-222222222222");
    `XDG_CACHE_HOME setenv dir;
    found:@[.qpipe.source.q_benchmark.discover;::;{x}];
    `XDG_CACHE_HOME setenv xdg;
    system "rm -rf ",dir;
    .qunit.assertEquals[2_found`name;`peachq_abcdef12_111111111111`peachq_abcdef12_222222222222;"the XDG cache is read, and two builds of one commit are two names"];
    .qunit.assertEquals[2_found`version;2#`abcdef1234567890;"each still reports its commit"]};

.qt.qpipe.job.q_benchmark.test_every_case_is_recorded_or_marked_unsupported:{[t]
    r:.qt.qpipe.job.q_benchmark.run[];
    cases:exec name from .qpipe.source.q_benchmark.child.reg;
    ips:.qt.qpipe.job.q_benchmark.present[]`name;
    per:select n:count i, distinct_cases:count distinct case_name by interpreter from r;
    .qunit.assertEquals[asc key[per]`interpreter;asc ips;"every interpreter present has rows"];
    .qunit.assertTrue[all (value per)[`n]=count cases;"one row per case on each"];
    .qunit.assertEquals[asc distinct r`case_name;asc cases;"and they are the registered cases"];
    .qunit.assertTrue[all r[`status] in `ok`unsupported;"each is measured or unsupported - never crashed or dropped"];
    bad:select from r where status=`unsupported, 0=count each error;
    .qunit.assertEquals[count bad;0;"an unsupported case says why"];
    ok:select from r where status=`ok;
    .qunit.assertTrue[all 32=count each ok`result_hash;"an answer is hashed as 32 hex characters"];
    .qunit.assertTrue[all (ok[`reps]=2) and (ok[`min_ns]<=ok[`median_ns]) and ok[`median_ns]<=ok`p90_ns;"two repetitions, min <= median <= p90"];
    .qunit.assertTrue[all ok[`p10_ns]<=ok`median_ns;"p10 <= median"]};

.qt.qpipe.job.q_benchmark.test_the_cases_cover_the_four_groups:{[t]
    r:.qt.qpipe.job.q_benchmark.run[];
    .qunit.assertEquals[asc distinct r`case_group;asc .qpipe.source.q_benchmark.groups;"core, storage, ipc and framework"]};

.qt.qpipe.job.q_benchmark.test_answers_agree_across_interpreters:{[t]
    r:.qt.qpipe.job.q_benchmark.run[];
    .qunit.assertEquals[.qpipe.job.q_benchmark_backfill.mismatches r;0#.qpipe.job.q_benchmark_backfill.mismatches r;"no case answered differently on two interpreters"]};

.qt.qpipe.job.q_benchmark.test_a_hash_is_the_same_for_the_same_answer_and_not_for_another:{[t]
    h:.qpipe.source.q_benchmark.child.hash;
    .qunit.assertEquals[h 1 2 3.0000001;h 1 2 3.0000002;"floats are compared to 1e-6"];
    .qunit.assertTrue[not (h 1 2 3.0)~h 1 2 4.0;"another answer, another hash"];
    .qunit.assertEquals[h ([] a:1 2);h ([] a:1 2);"a table hashes by value"]};

.qt.qpipe.job.q_benchmark.rows:{[interp;ver;case;median;hash]
    n:count case;
    ([] time:n#2026.12.01D; run_id:n#"G"$"00000000-0000-0000-0000-000000000001"; interpreter:interp; kind:n#`kdbx; version:ver;
        case_name:case; case_group:n#`core; size:n#100j; reps:n#2j; median_ns:median; p10_ns:median; p90_ns:median; min_ns:median;
        rows_per_sec:n#0f; mem_bytes:n#0j; result_hash:hash; status:n#`ok; error:n#enlist "")}

.qt.qpipe.job.q_benchmark.test_a_planted_disagreement_is_flagged:{[t]
    ok:.qt.qpipe.job.q_benchmark.rows[`kdbx`pq`kdbx`pq;`a`b`a`b;`sort`sort`aj`aj;100 200 300 400j;("h1";"h1";"h2";"h3")];
    m:.qpipe.job.q_benchmark_backfill.mismatches ok;
    .qunit.assertEquals[(exec case_name from m;exec hashes from m);(enlist `aj;enlist 2);"aj answered two ways, sort did not"];
    .qunit.assertEquals[first exec interpreters from m;`kdbx`pq;"and both interpreters are named"]};

.qt.qpipe.job.q_benchmark.test_the_ratio_is_against_the_baseline:{[t]
    ok:.qt.qpipe.job.q_benchmark.rows[`kdbx`pq`kdbx`pq;`a`b`a`b;`sort`sort`aj`aj;100 250 400 200j;4#enlist "h"];
    r:`case_name xasc .qpipe.job.q_benchmark_backfill.ratios[ok;`kdbx];
    .qunit.assertEquals[(exec interpreter from r;exec case_name from r;exec ratio from r);(`pq`pq;`aj`sort;0.5 2.5);"a ratio above 1 is slower than the baseline"];
    .qunit.assertEquals[count .qpipe.job.q_benchmark_backfill.ratios[ok;`pq];2;"another baseline divides the other way"]};

.qt.qpipe.job.q_benchmark.test_an_unsupported_case_has_no_ratio_and_is_reported:{[t]
    ok:.qt.qpipe.job.q_benchmark.rows[`kdbx`pq;`a`b;`sort`sort;100 0j;2#enlist "h"];
    ok:update status:`unsupported, error:enlist "nyi" from ok where interpreter=`pq;
    .qunit.assertEquals[count .qpipe.job.q_benchmark_backfill.ratios[ok;`kdbx];0;"nothing to divide"];
    rep:.qpipe.job.q_benchmark_backfill.report[ok;`kdbx;5];
    .qunit.assertTrue[any rep like "pq  sort  unsupported: nyi";"the report names it and says why"]};

.qt.qpipe.job.q_benchmark.test_a_missing_interpreter_is_skipped_and_reported:{[t]
    ips:.qt.qpipe.job.q_benchmark.current[],([] name:enlist `ghost; path:enlist `$"/no/such/q"; kind:enlist `peachq; version:enlist `c0ffee);
    r:.qpipe.source.q_benchmark.run_matrix[.qt.qpipe.job.q_benchmark.spec[ips;enlist `core];2026.12.01D;0Ng];
    g:select from r where interpreter=`ghost;
    .qunit.assertEquals[(count g;first g`status;first g`case_name;first g`version);(1;`skipped;`all;`c0ffee);"one skipped row, with its declared version"];
    .qunit.assertTrue[(first g`error) like "binary not found: /no/such/q";"saying which binary"];
    .qunit.assertTrue[0<count select from r where interpreter=`current, status=`ok;"the interpreter that is there is still measured"];
    .qunit.assertTrue[any .qpipe.job.q_benchmark_backfill.report[r;`current;3] like "ghost: binary not found*";"and the report lists it"]};

.qt.qpipe.job.q_benchmark.test_a_child_that_dies_leaves_crashed_rows_not_gaps:{[t]
    / /usr/bin/false starts, prints nothing and exits non-zero.
    ips:([] name:enlist `dead; path:enlist `$"/usr/bin/false"; kind:enlist `kdbx; version:enlist `);
    r:.qpipe.source.q_benchmark.run_matrix[.qt.qpipe.job.q_benchmark.spec[ips;enlist `core];2026.12.01D;0Ng];
    n:count select from .qpipe.source.q_benchmark.child.reg where grp=`core;
    .qunit.assertEquals[(count r;distinct r`status);(n;enlist `crashed);"every case of the group is a crashed row"]};

.qt.qpipe.job.q_benchmark.test_sizes_are_bounded:{[t]
    s:.qt.qpipe.job.q_benchmark.spec[.qt.qpipe.job.q_benchmark.current[];enlist `core];
    .qunit.assertThrows[{[s] .qpipe.source.q_benchmark.run_matrix[s,enlist[`sizes]!enlist enlist 20000000;2026.12.01D;0Ng]};s;"run_matrix: a size above the cap of 10000000 rows - raise bench_max_size to allow it";"over the cap"];
    .qunit.assertThrows[{[s] .qpipe.source.q_benchmark.run_matrix[s,enlist[`sizes]!enlist enlist 5;2026.12.01D;0Ng]};s;"run_matrix: a size below 100 rows";"too small to time"]};

.qt.qpipe.job.q_benchmark.test_the_ipc_cases_stay_off_the_reserved_ports:{[t]
    s:.qpipe.source.q_benchmark.child.serve[first .z.X;.qpipe.source.q_benchmark.reserved_ports];
    @[s`h;"exit 0";::];
    .qunit.assertTrue[not (s`p) in 15108 15601 17771;"never a port another process of the tree uses"];
    .qunit.assertTrue[(s`p)>=45000;"an ephemeral-range port"];
    .qunit.assertThrows[{[x] .qpipe.source.q_benchmark.child.serve[first .z.X;45000+til 15000]};::;"ipc: no free port answered";"every port banned: refused, nothing started"]};

.qt.qpipe.job.q_benchmark.test_scratch_is_only_removed_when_it_is_ours:{[t]
    .qunit.assertThrows[.qpipe.source.q_benchmark.remove_scratch;"/tmp/important";"remove_scratch: not a scratch directory: /tmp/important";"a path that is not a qbench_ directory"]};

.qt.qpipe.job.q_benchmark.test_interpreters_are_read_from_a_csv:{[t]
    d:(first system "mktemp -d \"${TMPDIR:-/tmp}/qbench_XXXXXX\"");
    f:d,"/ips.csv";
    hsym[`$f] 0: ("name,path,kind,version";"a,/x/q,kdbx,5.0";"b,/y/q,peachq,abc");
    t1:.qpipe.source.q_benchmark.interpreters f;
    hsym[`$f] 0: ("name,path,kind,version";"a,/x/q,java,5.0");
    r:@[.qpipe.source.q_benchmark.interpreters;f;{x}];
    .qpipe.source.q_benchmark.remove_scratch d;
    .qunit.assertEquals[(exec name from t1;exec kind from t1;exec version from t1);(`a`b;`kdbx`peachq;`$("5.0";"abc"));"declared as data"];
    .qunit.assertEquals[r;"bench_interpreters: kind is kdbx or peachq, not java";"a kind that is neither is refused"]};

.qt.qpipe.job.q_benchmark.test_the_fixture_is_windowed_and_declared:{[t]
    f:.qpipe.source.q_benchmark.fixture[];
    .qunit.assertEquals[cols f;.qpipe.source.q_benchmark.columns;"the declared columns"];
    .qunit.assertEquals[.qpipe.job.q_benchmark_backfill.facts f;`rows`interpreters`unsupported`skipped`mismatches!(3;2;1;0;0);"what a run saw"]};

/ ---- the bounded worker

.qt.qpipe.job.q_benchmark.setUp_worker:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system "mkdir -p build/test-status";
    .qt.support.reset_coverage_ledger[];
    .qetl.job.bounded.state.release_lock `q_benchmark_backfill;
    .qetl.job.bounded.state.clear_checkpoint `q_benchmark_backfill;
    `q_benchmark set 0#.qpipe.source.q_benchmark.fixture[];
    }

.qt.qpipe.job.q_benchmark.run_worker:{[version;range_from;range_to]
    .qpipe.job.q_benchmark_backfill.init[`source_version`range_from`range_to!(version;range_from;range_to)];
    r:.qpipe.job.q_benchmark_backfill.run[];
    .qpipe.job.q_benchmark_backfill.cleanup[];
    r}

.qt.qpipe.job.q_benchmark.test_without_a_credential_the_worker_records_the_fixture_once:{[t]
    .qt.qpipe.job.q_benchmark.setUp_worker[];
    r1:.qt.qpipe.job.q_benchmark.run_worker[`v1;2026.01.01D;2026.01.04D];
    n:count value `q_benchmark;
    r2:.qt.qpipe.job.q_benchmark.run_worker[`v1;2026.01.01D;2026.01.04D];
    .qunit.assertEquals[(r1`windows_completed;n);(3;3);"three windows recorded, the fixture's rows published once"];
    .qunit.assertEquals[(r2`rows_published;count value `q_benchmark);(0;3);"the same version again is covered: nothing is fetched or published"]};

/ The environment of a live worker run: the size as the credential, one interpreter, one group, two repetitions.
.qt.qpipe.job.q_benchmark.live_env:{[dir]
    hsym[`$dir,"/ips.csv"] 0: ("name,path,kind,version";"current,",(first .z.X),",kdbx,");
    setenv[`UQF_SOURCE_CRED_Q_BENCHMARK;string .qt.qpipe.job.q_benchmark.size];
    setenv[`UQF_BENCH_INTERPRETERS;dir,"/ips.csv"];
    setenv[`UQF_BENCH_GROUPS;"core"];
    setenv[`UQF_BENCH_REPS;enlist "2"];
    setenv[`UQF_BENCH_WARMUP;enlist "0"]}

.qt.qpipe.job.q_benchmark.clear_env:{[]
    {setenv[x;""]} each `UQF_SOURCE_CRED_Q_BENCHMARK`UQF_BENCH_INTERPRETERS`UQF_BENCH_GROUPS`UQF_BENCH_REPS`UQF_BENCH_WARMUP}

.qt.qpipe.job.q_benchmark.test_a_run_is_recorded_once_per_window_and_version_and_each_window_adds:{[t]
    .qt.qpipe.job.q_benchmark.setUp_worker[];
    d:{2026.09.01D+x*1D};
    f:(first system "mktemp -d \"${TMPDIR:-/tmp}/qbench_XXXXXX\"");
    .qt.qpipe.job.q_benchmark.live_env f;
    out:.[{[d]
        r1:.qt.qpipe.job.q_benchmark.run_worker[`v1;d 0;d 1];
        n1:count value `q_benchmark;
        r2:.qt.qpipe.job.q_benchmark.run_worker[`v1;d 0;d 1];
        n2:count value `q_benchmark;
        r3:.qt.qpipe.job.q_benchmark.run_worker[`v2;d 0;d 1];
        r4:.qt.qpipe.job.q_benchmark.run_worker[`v1;d 1;d 2];
        (r1;n1;r2;n2;r3;r4;value `q_benchmark)};enlist d;{[e] e}];
    .qt.qpipe.job.q_benchmark.clear_env[];
    .qpipe.source.q_benchmark.remove_scratch f;
    if[10h=type out; 'out];
    r1:out 0; n1:out 1; r2:out 2; n2:out 3; r3:out 4; r4:out 5; t4:out 6;
    cases:count select from .qpipe.source.q_benchmark.child.reg where grp=`core;
    .qunit.assertEquals[(r1`windows_completed;n1);(1;cases);"one run: a row per core case"];
    .qunit.assertEquals[(r2`rows_published;n2);(0;n1);"the same window and version is not run again"];
    .qunit.assertEquals[r3`rows_published;cases;"another source_version runs the window again"];
    .qunit.assertEquals[r4`rows_published;cases;"a new window runs and publishes its rows"];
    .qunit.assertTrue[(2<=count distinct t4`run_id) and not any null t4`run_id;"each run is under the framework's own identity, never null"];
    .qunit.assertTrue[(count select from t4 where time=2026.09.02D00:00:00.000000000)=cases;"the next window's rows are all there"]};

.qt.qpipe.job.q_benchmark.test_two_large_float_answers_do_not_hash_alike:{[t]
    h:.qpipe.source.q_benchmark.child.hash;
    .qunit.assertTrue[not (h 1e13)~h 2e13;"1e6*x saturated a long for both, so they hashed alike (#3543)"];
    .qunit.assertTrue[not (h 1e13 1f)~h 2e13 1f;"and in a list"];
    .qunit.assertEquals[h 1.0000001e0;h 1.0000002e0;"floats equal to 1e-6 still hash alike"]};

.qt.qpipe.job.q_benchmark.test_a_repeated_size_runs_once:{[t]
    setenv[`UQF_BENCH_SIZES;"100,100,200"];
    r:@[.qpipe.source.q_benchmark.settings;1000;{[e] setenv[`UQF_BENCH_SIZES;""]; 'e}];
    setenv[`UQF_BENCH_SIZES;""];
    .qunit.assertEquals[r`sizes;100 200j;"a size listed twice is run once, so row_key stays unique"]};
