// test_torq_backfill.q - the per-run flag handling of scripts/processes/torq_backfill.q
// (.qt.qproc.backfill).
//
// torq_backfill.q starts a process and exits, so it cannot be loaded whole.
// Like test_torq_pipeline.q, this loads the definitions it tests from the
// file itself: flag_vs_env, use_on_conflict and use_mode, qualified instead
// of entered by a context switch; a flattened copy arrives qualified already.


.qt.qproc.backfill.load_flag_handling:{[]
    ls:read0 `:scripts/processes/torq_backfill.q;
    from_i:first where ls like "*flag_vs_env:{*";
    to_i:first where ls like "*use_fixture:{*";
    / back up over the comment block that documents use_fixture
    isc:"/"={first x} each ls til to_i;
    to_i:1+last where not isc;
    body:from_i _ to_i # ls;
    body:{$[(first x) in .Q.a; ".qproc.backfill.",x; x]} each body;
    / the bodies call flag_vs_env by its bare name (a flattened copy has done this already; [[] is a literal [ to like and ssr), which means nothing outside the context
    body:{$[(x like "*flag_vs_env[[]*") and not x like "*.flag_vs_env[[]*"; ssr[x;"flag_vs_env[[]";".qproc.backfill.flag_vs_env["]; x]} each body;
    f:hsym `$(first system "mktemp -d"),"/flag_handling.q";
    f 0: body;
    system "l ",1_string f}

/ Run g with UQF_MODE and UQF_ON_CONFLICT set as given ("" unsets), restoring
/ the config layers and the environment afterwards.
.qt.qproc.backfill.with_env:{[mode;oc;g]
    saved:(getenv `UQF_MODE;getenv `UQF_ON_CONFLICT);
    setenv[`UQF_MODE;mode];
    setenv[`UQF_ON_CONFLICT;oc];
    r:@[g;::;{[e] (`err;e)}];
    setenv[`UQF_MODE;saved 0];
    setenv[`UQF_ON_CONFLICT;saved 1];
    .qetl.cfg.set_override[`mode;""];
    .qetl.cfg.set_override[`on_conflict;""];
    r}

.qt.qproc.backfill.test_a_mode_flag_the_environment_would_outrank_is_refused:{[t]
    .qt.qproc.backfill.load_flag_handling[];
    r:.qt.qproc.backfill.with_env["run";"";{.qproc.backfill.use_mode enlist[`mode]!enlist enlist "plan"}];
    .qunit.assertEquals[r;
        (`err;"torq_backfill: -mode plan (uqs --mode plan) would be ignored - UQF_MODE=run outranks it; unset UQF_MODE and run this again");
        "plan asked, run in the environment: refused with the text"]}

.qt.qproc.backfill.test_an_on_conflict_flag_the_environment_would_outrank_is_refused:{[t]
    .qt.qproc.backfill.load_flag_handling[];
    r:.qt.qproc.backfill.with_env["";"upsert";{.qproc.backfill.use_on_conflict enlist[`on_conflict]!enlist enlist "replace"}];
    .qunit.assertEquals[r;
        (`err;"torq_backfill: -on_conflict replace (uqs --on-conflict replace) would be ignored - UQF_ON_CONFLICT=upsert outranks it; unset UQF_ON_CONFLICT and run this again");
        "replace asked, upsert in the environment: refused with the text"]}

.qt.qproc.backfill.test_a_flag_the_environment_agrees_with_is_accepted:{[t]
    .qt.qproc.backfill.load_flag_handling[];
    r:.qt.qproc.backfill.with_env["PLAN";"upsert";
        {(.qproc.backfill.use_mode enlist[`mode]!enlist enlist "plan";
          .qproc.backfill.use_on_conflict enlist[`on_conflict]!enlist enlist "upsert")}];
    .qunit.assertEquals[r;(`plan;`upsert);"the same value, in any case, is no conflict"]}

.qt.qproc.backfill.test_the_flags_alone_set_the_mode_and_report_the_strategy_in_force:{[t]
    .qt.qproc.backfill.load_flag_handling[];
    r:.qt.qproc.backfill.with_env["";"";
        {(.qproc.backfill.use_mode enlist[`mode]!enlist enlist "plan";
          .qproc.backfill.use_on_conflict enlist[`on_conflict]!enlist enlist "replace")}];
    .qunit.assertEquals[r;(`plan;`replace);"with a clean environment the flags are what runs"]}

/ --- the HDB manager's on_ready (#3614) ----------------------------------
/ A reload that threw (a timeout behind the EOD fence) was swallowed one level up with the debt already cleared by
/ .qetl.io.due, so the run reported hdb_unreloaded:0b over rows no HDB had reloaded.

.qt.qproc.backfill.load_on_hdb_ready:{[]
    ls:read0 `:scripts/processes/torq_backfill.q;
    from_i:first where ls like ".qproc.backfill.reload_interval:{*";
    to_i:first where ls like "    d`act}*";
    f:hsym `$(first system "mktemp -d"),"/on_hdb_ready.q";
    f 0: ls from_i + til 1+to_i-from_i;
    system "l ",1_string f}

/ Run g with a reload that fails its first `failures` calls (0W: always) and a release_ready that counts; the reload
/ interval is 0 so every mid-run call may act. Returns g's result with the call counts.
.qt.qproc.backfill.with_reload:{[failures;g]
    .qt.qproc.backfill.load_on_hdb_ready[];
    ns:`.qtorq.reload_hdb_held`.qetl.coverage.release_ready`.qproc.backfill.hdb_root;
    saved:ns!{@[get;x;(::)]} each ns;
    old:getenv `UQF_HDB_RELOAD_SECONDS;
    setenv[`UQF_HDB_RELOAD_SECONDS;enlist "0"];
    `.qt.qproc.backfill.calls set 0;
    `.qt.qproc.backfill.released set 0;
    `.qt.qproc.backfill.failures set failures;
    `.qproc.backfill.reload_state set `dirty`last!(0b;0Np);
    `.qproc.backfill.hdb_root set {[] `:/tmp/uqf_on_hdb_ready};
    `.qtorq.reload_hdb_held set {[root] `.qt.qproc.backfill.calls set 1+.qt.qproc.backfill.calls;
        if[.qt.qproc.backfill.calls<=.qt.qproc.backfill.failures; 'timeout]; `registered`opened`reloaded!1 1 1};
    `.qetl.coverage.release_ready set {[asked] `.qt.qproc.backfill.released set 1+.qt.qproc.backfill.released};
    r:@[g;::;{[e] (`err;e)}];
    setenv[`UQF_HDB_RELOAD_SECONDS;old];
    {x set y}'[key saved;value saved];
    r}

.qt.qproc.backfill.test_a_reload_that_throws_keeps_the_debt_and_the_next_flush_retries:{[t]
    r:.qt.qproc.backfill.with_reload[1;{
        a:.qproc.backfill.on_hdb_ready `finished`pending`final!(1;0;0b);
        d1:.qproc.backfill.reload_state`dirty;
        b:.qproc.backfill.on_hdb_ready `finished`pending`final!(0;0;0b);
        (a;d1;b;.qproc.backfill.reload_state`dirty;.qt.qproc.backfill.calls;.qt.qproc.backfill.released)}];
    .qunit.assertEquals[r;(1b;1b;1b;0b;2;1);"the first reload threw and the debt stayed; the next flush asked again, it went, and the claim was released once"]};

.qt.qproc.backfill.test_a_reload_that_never_succeeds_is_reported_unreloaded:{[t]
    r:.qt.qproc.backfill.with_reload[0W;{
        .qproc.backfill.on_hdb_ready `finished`pending`final!(1;0;0b);
        .qproc.backfill.on_hdb_ready `finished`pending`final!(0;0;1b);
        (.qproc.backfill.reload_state`dirty;.qt.qproc.backfill.calls;.qt.qproc.backfill.released)}];
    .qunit.assertEquals[r;(1b;2;0);"hdb_unreloaded stays 1b, each call asked, and nothing was released"]};

/ --- scripts/jobs/run_backfill.q (#1319) ---------------------------------
/ The dev launcher promises torq_backfill.q's flags unchanged, and read
/ neither -mode nor -on_conflict: -mode plan wrote rows into the -hdb root.
/ It starts a process and exits, so these run it as one, in a scratch root.

/ Run scripts/jobs/run_backfill.q for the demo worker with extra flags, with
/ no UQF_MODE / UQF_ON_CONFLICT in its environment unless given.
/ @param extra the flags after the range, as one string
/ @param envs "VAR=value " prefixes for the child's environment
/ @return (output lines; the scratch HDB root; the exit code)
.qt.qproc.backfill.run_dev:{[extra;envs] .qt.qproc.backfill.run_dev_for["demo_deals_backfill";"2026.09.13D00:00:00.000000000";extra;envs]}

/ run_dev for any worker and start of range (the end stays 2026.09.14D00:00).
/ @param wk the worker name
/ @param start the range start, as a timestamp literal
/ @param extra the flags after the range, as one string
/ @param envs "VAR=value " prefixes for the child's environment
/ @return (output lines; the scratch HDB root; the exit code)
.qt.qproc.backfill.run_dev_for:{[wk;start;extra;envs]
    root:first system "mktemp -d";
    cmd:"env -u UQF_MODE -u UQF_ON_CONFLICT ",envs,"UQF_STATUS_DIR=",root,"/st ",
        $[""~getenv `QCMD; "q"; getenv `QCMD],
        " scripts/jobs/run_backfill.q -worker ",wk," -version v2 -from ",start," -to 2026.09.14D00:00:00.000000000 -fixture ",
        extra," -hdb ",root,"/hdb < /dev/null > ",root,"/out.txt 2>&1; echo $?";
    code:"J"$first system cmd;
    / the child's own logging goes to the file: q's stdout capture misses it
    (read0 hsym `$root,"/out.txt";root,"/hdb";code)}

/ Whether the scratch HDB holds anything but the directory itself.
.qt.qproc.backfill.hdb_written:{[root] 0<count @[key;hsym `$root;()]}

.qt.qproc.backfill.test_a_dev_run_with_mode_plan_writes_nothing_to_the_hdb:{[t]
    r:.qt.qproc.backfill.run_dev["-mode plan";""];
    .qunit.assertEquals[r 2;0;"a plan is a clean exit"];
    .qunit.assertFalse[.qt.qproc.backfill.hdb_written r 1;"the -hdb root is untouched by a read-only plan"];
    / #3401 ETLSRC3-4: plan reads the ledger and may open a live source, so it no longer claims "nothing opened"
    .qunit.assertTrue[any (r 0) like\: "*plan - nothing written*";"and says what it did"];
    .qunit.assertFalse[any (r 0) like\: "*nothing opened*";"and does not claim to have opened nothing"]}

/ #3499 B13: the plan was answered before the HDB's manager was installed, so end of day's waiting days were
/ not clipped away from it and waiting_for_eod was always empty.
.qt.qproc.backfill.test_a_plan_over_today_names_the_days_end_of_day_has_not_handed_over:{[t]
    root:first system "mktemp -d";
    cmd:"env -u UQF_MODE -u UQF_ON_CONFLICT UQF_STATUS_DIR=",root,"/st ",$[""~getenv `QCMD; "q"; getenv `QCMD],
        " scripts/jobs/run_backfill.q -worker demo_events_backfill -version v3 -fixture -mode plan -from ",
        string[.z.d-1],"D00:00:00.000000000 -to ",string[.z.d+1],"D00:00:00.000000000 -hdb ",root,"/hdb < /dev/null > ",root,"/out.txt 2>&1; echo $?";
    code:"J"$first system cmd;
    out:read0 hsym `$root,"/out.txt";
    .qunit.assertEquals[code;0;"a plan is a clean exit"];
    line:first out where out like "*plan - nothing written*";
    .qunit.assertTrue[0<count ss[last "waiting_for_eod=" vs line;string .z.d];"today waits for end of day, and the plan says so"]};

.qt.qproc.backfill.test_a_dev_run_refuses_a_plan_over_an_unaligned_range_cleanly:{[t]
    r:.qt.qproc.backfill.run_dev_for["hdb_exec_bars_backfill";"2026.09.13D00:00:30.000000000";"-mode plan";""];
    .qunit.assertEquals[r 2;2;"a refusal exits 2, as the flag refusals do"];
    .qunit.assertTrue[any (r 0) like\: "run_backfill: init: *";"one refusal line, in the launcher's voice"];
    .qunit.assertTrue[any (r 0) like\: "*must be multiples of*";"naming the cause"];
    .qunit.assertFalse[any (r 0) like\: "*worker_runtime.q*";"and no backtrace"]}

.qt.qproc.backfill.test_a_dev_run_without_a_mode_still_writes_the_hdb:{[t]
    r:.qt.qproc.backfill.run_dev["";""];
    .qunit.assertEquals[r 2;0;"a plain run completes"];
    .qunit.assertTrue[.qt.qproc.backfill.hdb_written r 1;"and writes: the plan test above is not passing for want of a working run"]}

.qt.qproc.backfill.test_a_dev_run_refuses_an_unknown_mode_by_name:{[t]
    r:.qt.qproc.backfill.run_dev["-mode bogus";""];
    .qunit.assertEquals[r 2;2;"refused, not run"];
    .qunit.assertTrue[any (r 0) like\: "mode: bogus is not one of*";"the refusal names the mode"];
    .qunit.assertFalse[.qt.qproc.backfill.hdb_written r 1;"and wrote nothing"]}

.qt.qproc.backfill.test_a_dev_run_refuses_a_mode_the_environment_would_outrank:{[t]
    r:.qt.qproc.backfill.run_dev["-mode plan";"UQF_MODE=run "];
    .qunit.assertEquals[r 2;2;"refused, not run"];
    .qunit.assertTrue[any (r 0) like\: "run_backfill: -mode plan (uqs --mode plan) would be ignored - UQF_MODE=run outranks it*";
        "the refusal is the shared text with this launcher's name"];
    .qunit.assertFalse[.qt.qproc.backfill.hdb_written r 1;"nothing written"]}

.qt.qproc.backfill.test_a_dev_run_refuses_an_unknown_on_conflict:{[t]
    r:.qt.qproc.backfill.run_dev["-on_conflict nonsense";""];
    .qunit.assertEquals[r 2;2;"refused, not run"];
    .qunit.assertFalse[.qt.qproc.backfill.hdb_written r 1;"before anything is written"]}

.qt.qproc.backfill.test_the_shared_flag_helpers_set_the_config_and_name_their_launcher:{[t]
    r:.qt.qproc.backfill.with_env["";"";
        {oc:.qetl.job.bounded.runtime.use_on_conflict["run_backfill";enlist[`on_conflict]!enlist enlist "replace"];
         md:.qetl.job.bounded.runtime.use_mode["run_backfill";enlist[`mode]!enlist enlist "plan"];
         (md;oc;.qetl.cfg.raw `on_conflict)}];
    .qunit.assertEquals[r;(`plan;`replace;"replace");"-on_conflict reaches .qetl.cfg, -mode is the mode in force"];
    r2:.qt.qproc.backfill.with_env["run";"";
        {.qetl.job.bounded.runtime.use_mode["run_backfill";enlist[`mode]!enlist enlist "plan"]}];
    .qunit.assertEquals[r2;(`err;"run_backfill: -mode plan (uqs --mode plan) would be ignored - UQF_MODE=run outranks it; unset UQF_MODE and run this again");
        "the launcher is named in the refusal"]}

/ --- -once, on both launchers (#2798) -----------------------------------------------------
/ The dev launcher runs the same framework runner torq_backfill.q does, so a real process
/ shows the contract end to end: the first planned window, the outcome file, the exit code.

/ run_dev_for over a range of three days, in the scratch root `root`, so two runs share
/ a ledger. The status directory and the HDB are both under root.
/ @param root a scratch directory
/ @param extra the flags after the range
/ @return (output lines; the exit code)
.qt.qproc.backfill.run_dev_over:{[root;extra]
    cmd:"env -u UQF_MODE -u UQF_ON_CONFLICT UQF_STATUS_DIR=",root,"/st ",
        $[""~getenv `QCMD; "q"; getenv `QCMD],
        " scripts/jobs/run_backfill.q -worker demo_deals_backfill -version v2 -from 2026.09.11D00:00:00.000000000 -to 2026.09.14D00:00:00.000000000 -fixture ",
        extra," -hdb ",root,"/hdb < /dev/null > ",root,"/out.txt 2>&1; echo $?";
    code:"J"$first system cmd;
    (read0 hsym `$root,"/out.txt";code)}

/ The outcome file the process left, parsed.
.qt.qproc.backfill.outcome_in:{[root] .j.k raze read0 hsym `$root,"/st/once_demo_deals_backfill.json"}

.qt.qproc.backfill.test_a_once_run_does_one_window_and_exits_done:{[t]
    root:first system "mktemp -d";
    r:.qt.qproc.backfill.run_dev_over[root;"-once"];
    o:.qt.qproc.backfill.outcome_in root;
    .qunit.assertEquals[r 1;0;"done exits 0"];
    .qunit.assertEquals[(o`outcome;o`code;o`units;o`kind);("done";0f;1f;"bounded");"one window ran"];
    .qunit.assertTrue[any (r 0) like\: "*once: running the first planned window only*";"and the log says the others were left"]}

.qt.qproc.backfill.test_once_runs_walk_the_range_then_exit_with_the_no_work_code:{[t]
    root:first system "mktemp -d";
    codes:{[root;i] (.qt.qproc.backfill.run_dev_over[root;"-once"]) 1}[root] each til 4;
    .qunit.assertEquals[codes;0 0 0 6;"three windows, one run each, then nothing left: no_work is 6"];
    o:.qt.qproc.backfill.outcome_in root;
    .qunit.assertEquals[(o`outcome;o`reason);("no_work";"all_covered");"and it says why"]}

.qt.qproc.backfill.test_without_once_the_same_run_does_every_window_and_leaves_no_outcome_file:{[t]
    root:first system "mktemp -d";
    r:.qt.qproc.backfill.run_dev_over[root;""];
    .qunit.assertEquals[r 1;0;"a plain run completes"];
    .qunit.assertEquals[()~key hsym `$root,"/st/once_demo_deals_backfill.json";1b;"it writes no outcome file: nothing changes without --once"]}

/ GH2-9: -once with a read-only mode is refused, as torq_backfill.q refuses it - not run as a plain plan.
.qt.qproc.backfill.test_a_dev_run_refuses_once_with_a_read_only_mode:{[t]
    r:.qt.qproc.backfill.run_dev["-mode plan -once";""];
    .qunit.assertEquals[r 2;2;"refused, not run"];
    .qunit.assertTrue[any (r 0) like\: "run_backfill: -once runs one window, and -mode plan runs none";"named, in the launcher's voice"];
    .qunit.assertFalse[.qt.qproc.backfill.hdb_written r 1;"and wrote nothing"]}

/ GH2-16: a status directory with a space in its name is made as one directory.
.qt.qproc.backfill.test_a_dev_run_makes_a_status_directory_with_a_space_whole:{[t]
    root:first system "mktemp -d";
    cmd:"env -u UQF_MODE -u UQF_ON_CONFLICT 'UQF_STATUS_DIR=",root,"/st dir' ",
        $[""~getenv `QCMD; "q"; getenv `QCMD],
        " scripts/jobs/run_backfill.q -worker demo_deals_backfill -version v2 -from 2026.09.13D00:00:00.000000000 -to 2026.09.14D00:00:00.000000000 -fixture",
        " -mode plan -hdb ",root,"/hdb < /dev/null > ",root,"/out.txt 2>&1; echo $?";
    code:"J"$first system cmd;
    .qunit.assertEquals[code;0;"the plan runs"];
    .qunit.assertEquals[asc key hsym `$root;(`out.txt;`$"st dir");"one directory, named whole - not st and dir"]}

/ --- run_backfill.q's coverage belongs with its destination (#2844) -------------------------
/ A run with no -hdb keeps its rows in memory, gone at exit, yet recorded durable claims in
/ the shared ledger, so the real fill that followed planned nothing. And an -hdb run with no
/ UQF_STATUS_DIR defaulted to the default stack runtime's ledger, which another HDB's claims
/ then answered for.

/ Run run_backfill.q for the demo worker over three days, without -fixture's -hdb.
/ @param envs "VAR=value " prefixes for the child's environment, after UQF_STATUS_DIR is unset
/ @param extra the flags after the range
/ @param root a scratch directory: the child runs with UQF_STATUS_DIR=<root>/st unless envs unsets it
/ @return (output lines; the exit code)
.qt.qproc.backfill.run_dev_bare:{[root;envs;extra]
    cmd:"env -u UQF_MODE -u UQF_ON_CONFLICT ",envs,
        $[""~getenv `QCMD; "q"; getenv `QCMD],
        " scripts/jobs/run_backfill.q -worker demo_deals_backfill -version v2 -from 2026.09.11D00:00:00.000000000 -to 2026.09.14D00:00:00.000000000 -fixture ",
        extra," < /dev/null > ",root,"/out.txt 2>&1; echo $?";
    code:"J"$first system cmd;
    (read0 hsym `$root,"/out.txt";code)}

.qt.qproc.backfill.test_a_run_with_no_hdb_records_no_coverage_in_the_status_directory:{[t]
    root:first system "mktemp -d";
    r:.qt.qproc.backfill.run_dev_bare[root;"UQF_STATUS_DIR=",root,"/st ";""];
    .qunit.assertEquals[r 1;0;"the run completes"];
    .qunit.assertTrue[()~key hsym `$root,"/st/etl_coverage";"and leaves no claim in the ledger a real run reads"];
    .qunit.assertTrue[any (r 0) like\: "*private status directory*";"saying where its claims went"]}

.qt.qproc.backfill.test_an_hdb_run_with_no_status_directory_is_refused:{[t]
    root:first system "mktemp -d";
    r:.qt.qproc.backfill.run_dev_bare[root;"-u UQF_STATUS_DIR ";"-hdb ",root,"/hdb"];
    .qunit.assertEquals[r 1;2;"refused, not run"];
    .qunit.assertTrue[any (r 0) like\: "run_backfill: -hdb needs UQF_STATUS_DIR*";"naming what to set"];
    .qunit.assertFalse[.qt.qproc.backfill.hdb_written root,"/hdb";"and nothing written"]}

/ OPSSCR-11: a run with no -hdb made a private status directory with mktemp and left it
/ behind - a plan and a validate too, which write nothing else. It is removed at exit.
/ The directory is the one the run names in its log (mktemp ignores TMPDIR on macOS).
.qt.qproc.backfill.test_a_run_with_no_hdb_leaves_no_private_status_directory_behind:{[t]
    root:first system "mktemp -d";
    runs:{[root;extra] .qt.qproc.backfill.run_dev_bare[root;"-u UQF_STATUS_DIR ";extra]}[root] each ("-mode plan";"");
    .qunit.assertEquals[runs[;1];0 0;"the plan and the run complete"];
    dirs:{[out] line:first out where out like "*private status directory*"; (2+last ss[line;": "])_line} each runs[;0];
    .qunit.assertTrue[all 0<count each dirs;"each names its directory"];
    .qunit.assertEquals[{()~key hsym `$x} each dirs;11b;"and neither is left behind"]};

/ #3459: window_count, for the log's "range ... windows" line, counts as
/ .qetl.job.bounded.runtime.windows plans - integer div/mod, never a float
/ ceiling that drops a nanosecond tail past ~104 days.
.qt.qproc.backfill.test_the_logged_window_count_matches_the_planned_windows:{[t]
    ls:read0 `:scripts/processes/torq_backfill.q;
    from_i:first where ls like ".qproc.backfill.window_count:{*";
    to_i:1+from_i+first where (from_i _ ls) like "*}";
    value "\n" sv from_i _ to_i # ls;
    spec:`range_from`range_to!(2026.01.01D00:00;2026.07.20D00:00:00.000000001);
    planned:count .qetl.job.bounded.runtime.windows[spec`range_from;spec`range_to;1D];
    .qunit.assertEquals[(.qproc.backfill.window_count[spec;1D];planned);201 201j;"a one-nanosecond tail is a window of its own"]};

/ --- what the launchers call: each of these fails when its call is deleted ------------------------------

/ Run scripts/processes/torq_backfill.q itself, as a process, over stand-ins for what TorQ gives it - its process names,
/ discovery and the pipeline helpers (torq_pipeline.q); everything from the flags to the exit code is the file's own.
/ @param root a scratch directory: st the status directory, hdb the HDB
/ @param flags the command line after -worker, as one string
/ @return (output lines; the exit code)
.qt.qproc.backfill.run_torq:{[root;flags]
    (hsym `$root,"/torq.q") 0: (
        ".proc.procname:`backfill1; .proc.proctype:`backfill; .proc.getconfig:{[f;n] `symbol$()};";
        ".servers.startup:{[] ::}; .servers.SERVERS:(); .servers.gethandlebytype:{[t;x] 0Ni};";
        ".qtorq.elapsed_ms:{[t] 0}; .qtorq.tp_type:`segmentedtickerplant; .qtorq.load_source_settings:{[] ::}; .qtorq.connect_hdbs:{[] ::};";
        ".qtorq.credential_from:{[s;f] `source`userpass!(`own;`)}; .qtorq.reload_hdb_held:{[r] `registered`opened`reloaded!0 0 0};";
        "\\l scripts/processes/torq_backfill.q");
    cmd:"env -u UQF_MODE -u UQF_ON_CONFLICT -u KDBWDB ",$[()~key hsym `$root,"/wdb"; ""; "KDBWDB=",root,"/wdb KDBTPLOG=",root,"/tplogs "],"UQF_ROOT=$PWD KDBAPPCONFIG=",root," KDBHDB=",root,"/hdb UQF_STATUS_DIR=",root,"/st ",
        $[""~getenv `QCMD; "q"; getenv `QCMD]," ",root,"/torq.q -worker demo_deals_backfill -version v2 -fixture ",flags," < /dev/null > ",root,"/out.txt 2>&1; echo $?";
    code:"J"$last system cmd;
    (read0 hsym `$root,"/out.txt";code)}
.qt.qproc.backfill.run_dev_in:{[root;flags]
    cmd:"env -u UQF_MODE -u UQF_ON_CONFLICT UQF_STATUS_DIR=",root,"/st ",$[""~getenv `QCMD; "q"; getenv `QCMD],
        " scripts/jobs/run_backfill.q -worker demo_deals_backfill -version v2 -fixture -hdb ",root,"/hdb ",flags," < /dev/null > ",root,"/out.txt 2>&1; echo $?";
    code:"J"$last system cmd;
    (read0 hsym `$root,"/out.txt";code)}

/ An HDB whose volume went away, by both launchers and in every mode that opens one.
.qt.qproc.backfill.check_unmounted:{[run]
    root:first system "mktemp -d"; range:" -from 2026.09.11 -to 2026.09.13";
    first_:run[root;range];
    system "mv ",root,"/hdb ",root,"/away; mkdir ",root,"/hdb";
    / the next day's run, over days nobody has claimed yet, as well as the same one
    newer:" -from 2026.09.13 -to 2026.09.14";
    said:run[root;] each (range;newer),newer,/:(" -mode plan";" -mode dry_run";" -once");
    made:key hsym `$root,"/hdb";
    system "rmdir ",root,"/hdb; mv ",root,"/away ",root,"/hdb";
    again:run[root;newer];
    days:string key hsym `$root,"/hdb";
    (first_ 1;0<said[;1];{any x like\: "*hdb: the root holds no date*"} each said[;0];made;again 1;asc "D"$days where days like "2*")}
.qt.qproc.backfill.test_the_dev_launcher_refuses_an_unmounted_hdb:{[t]
    .qunit.assertEquals[.qt.qproc.backfill.check_unmounted .qt.qproc.backfill.run_dev_in;(0;11111b;11111b;`symbol$();0;2026.09.11+til 3);"refused over any range and in every mode, nothing made, and the next day lands beside the others once it is back"]};
.qt.qproc.backfill.test_torq_backfill_refuses_an_unmounted_hdb:{[t]
    .qunit.assertEquals[.qt.qproc.backfill.check_unmounted .qt.qproc.backfill.run_torq;(0;11111b;11111b;`symbol$();0;2026.09.11+til 3);"refused over any range and in every mode, nothing made, and the next day lands beside the others once it is back"]};

/ Yesterday's HDB put back beside today's ledger, by both launchers: every day is covered, so the run planned nothing, said idle and
/ exited 0, and the day was never refilled. It names the day and fails, by the status file too, which --wait, the frontend and
/ Airflow read; it refills nothing unasked, and leaves alone what a retention took off the front.
.qt.qproc.backfill.check_lost:{[run]
    root:first system "mktemp -d"; ask:{[run;root;x] last run[root;" -from 2026.09.11 -to 2026.09.14",x]}[run;root];
    wrote:ask ""; day:root,"/hdb/2026.09.12/demo_deals"; system "rm -rf ",day;
    again:ask ""; files:key hsym `$root,"/st"; f:first files where files like "airflow_status_*.txt";
    s:.j.k raze read0 hsym `$root,"/st/",string f;
    others:ask each (" -once";" -mode dry_run"); made:key hsym `$day;
    / named days answer for themselves, and --once for the window it wrote
    some:{[run;root;x] last run[root;x]}[run;root] each (" -dates 2026.09.11 2026.09.13";" -dates 2026.09.11 2026.09.12";" -from 2026.09.11 -to 2026.09.15 -once");
    system "rm -rf ",root,"/hdb/2026.09.11 ",root,"/hdb/2026.09.12";
    ok:s[`error] like "demo_deals is covered but holds no row in the HDB for 1 date(s): 2026.09.12. They were removed under their coverage: restore them, fill them again with another --source-version, or leave them out of the run (--from, --to, --date)";
    (wrote;again;s`state;ok;others;some;made;ask "")}
.qt.qproc.backfill.test_a_covered_day_the_hdb_has_lost_is_named_and_fails_the_run:{[t]
    want:(0;1;"failed";1b;1 0;0 1 0;();0);
    .qunit.assertEquals[.qt.qproc.backfill.check_lost .qt.qproc.backfill.run_dev_in;want;"run_backfill.q"];
    .qunit.assertEquals[.qt.qproc.backfill.check_lost .qt.qproc.backfill.run_torq;want;"torq_backfill.q"]};

/ The same for a day the tickerplant logged and no end of day wrote: only the replay may write it, so the ways out of a lost day are
/ refused there, and the run gives the one that works - in the status file's own words, by one exit code, and 6 for a --once run.
.qt.qproc.backfill.test_a_covered_day_no_end_of_day_wrote_names_the_replay_alone:{[t]
    root:first system "mktemp -d"; range:" -from 2026.09.11 -to 2026.09.14";
    .qunit.assertEquals[last .qt.qproc.backfill.run_torq[root;range];0;"three days written"];
    system "rm -rf ",root,"/hdb/2026.09.12; mkdir -p ",root,"/wdb/2026.09.14 ",root,"/tplogs/stp1_2026.09.12";
    (hsym `$root,"/tplogs/stp1_2026.09.12/stp1_demo_deals_1") 1: 50#0x00;
    said:{[root;unused_x] s:.j.k raze read0 hsym `$root,"/st/",first f where (f:string key hsym `$root,"/st") like "airflow_status_*"; (s`state;s`clipped_to;s`error)}[root];
    .qunit.assertEquals[last .qt.qproc.backfill.run_torq[root;range];1;"not a success"]; r:said[::];
    .qunit.assertEquals[(r 0;10#r 1);("idle";"2026-09-12");"cut short at the day"];
    .qunit.assertTrue[r[2] like "missed: end of day never wrote 2026.09.12, whose end the wdb did not see. `uqs data replay --date 2026-09-12 --apply` writes it*";"with the replay"];
    .qunit.assertFalse[r[2] like "*holds no row in the HDB*";"and no other way out"];
    .qunit.assertEquals[last .qt.qproc.backfill.run_torq[root;range," -once"];6;"--once: no window to run"];
    / another day lost beside it is its own message, and a failure
    system "rm -rf ",root,"/hdb/2026.09.13/demo_deals; mkdir -p ",root,"/hdb/2026.09.13";
    .qunit.assertEquals[last .qt.qproc.backfill.run_torq[root;range];1;"the lost day beside it"]; r:said[::];
    .qunit.assertTrue[(r[2] like "missed: end of day never wrote 2026.09.12,*") and 0<count r[2] ss "; demo_deals is covered but holds no row in the HDB for 1 date(s): 2026.09.13. ";"each day with its own way out"];
    .qunit.assertEquals[r 0;"failed";"and no success"]};

/ A range that ends in days the source cannot be complete for: both exit 1, as --wait does (#3317).
.qt.qproc.backfill.test_a_launcher_whose_run_ends_short_exits_1:{[t]
    d:.z.d; range:" -from ",string[d-2]," -to ",string d+3;
    codes:{[range;run] last run[first system "mktemp -d";range]}[range] each (.qt.qproc.backfill.run_dev_in;.qt.qproc.backfill.run_torq);
    .qunit.assertEquals[codes;1 1;"the end of the range is not covered"];
    .qunit.assertEquals[last .qt.qproc.backfill.run_torq[first system "mktemp -d";" -from ",string[d-2]," -to ",string d-1];0;"a range done to its end is 0"]};

/ Claims a run made with its clock two days ahead: the one over a day to come goes before the plan, the one over a day this run
/ publishes goes with that window, and neither counts later.
.qt.qproc.backfill.test_a_run_withdraws_the_claims_of_a_clock_that_was_ahead:{[t]
    root:first system "mktemp -d"; d:.z.d;
    .qt.qproc.backfill.run_dev_in[root;" -from ",string[d-2]," -to ",string d-1];
    f:hsym `$root,"/st/etl_coverage";
    ahead:{[led;from_ts] update range_from:from_ts, range_to:from_ts+1D, recorded_at:.z.p+2D from led}[get f];
    f set raze ahead each `timestamp$(d-3;d+1);
    .qt.qproc.backfill.run_dev_in[root;" -from ",string[d-3]," -to ",string d+3];
    led:get f;
    .qunit.assertEquals[exec superseded_at<0Wp from led where recorded_at>.z.p+0D01;11b;"both claims are withdrawn"];
    .qunit.assertEquals[exec `date$range_from from led where superseded_at=0Wp, recorded_at<.z.p+0D01;d-3 2 1;"and the days this run could do are its own"]};
