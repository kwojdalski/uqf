// test_seed.q - pins the determinism guarantee the question bank asks about.
//
// What makes tests/q deterministic - no clock, no network, no
// randomness, seeded - and is that enforced or aspirational? The answer,
// now: seeded, and enforced by these tests rather than by a comment.
//
// Load tests/lib/qunit.q and tests/lib/support.q before this file.


/ The vector `5?1000` yields in a fresh process under \S 20260916, captured
/ once and pinned. If q's generator ever changes, this fails loudly and the
/ constant gets updated deliberately - which is the point.
.qt.harness.seed.known:288 779 332 92 370

/ The mechanism: reseeding gives the same draw. Reseed INSIDE the test,
/ because by the time this suite runs, earlier suites have consumed random
/ numbers and the generator is far from its start - so "5?1000 equals the
/ known vector" would only hold if this file ran first, and a test whose
/ pass depends on suite order is not a test.
.qt.harness.seed.test_reseeding_reproduces_a_known_draw:{[t]
    system"S 20260916";
    .qunit.assertEquals[5?1000;.qt.harness.seed.known;"a fixed seed yields a fixed draw, so a random-input test failure can be re-run"]};

.qt.harness.seed.test_the_same_seed_gives_the_same_draw_twice:{[t]
    system"S 20260916"; a:5?1000;
    system"S 20260916"; b:5?1000;
    .qunit.assertEquals[a;b;"reseeding resets the generator, not merely perturbs it"]};

.qt.harness.seed.test_a_different_seed_gives_a_different_draw:{[t]
    system"S 20260916"; a:5?1000;
    system"S 1"; b:5?1000;
    system"S 20260916";
    .qunit.assertEquals[a~b;0b;"the seed actually governs the draw, so the pin above is not vacuous"]};

/ The runner sets the seed. Checked by reading the runner as TEXT, so that
/ deleting the `\S` line from run_tests.q fails this suite rather than
/ silently making the whole run nondeterministic again.
.qt.harness.seed.test_the_runner_seeds_before_loading_any_suite:{[t]
    src:read0 `:tests/run_tests.q;
    / "\\S" in a q string literal is ONE backslash followed by S - a doubled
    / escape here would search for a literal backslash-backslash and match
    / nothing, failing the test against a runner that is correctly seeded.
    seed_line:first where src like "\\S *";
    / The runner asks tests/lib/support.q for its suites rather than listing them, so
    / there is no `\l tests/q/test_*` line left to find - the load happens at
    / the .qt.support.load_suites call. The property under test is unchanged:
    / seeding happens before any suite is loaded.
    first_load:first where src like "*.qt.support.load_suites*";
    .qunit.assertTrue[(not null seed_line) and seed_line<first_load;"run_tests.q seeds the generator before the first test suite loads"]};

/ The seed the harness holds is the runner's own, the pinned one (#3270). The text check
/ above passes against a runner seeded with any value, and the draws pinned above reseed
/ inside the test, so neither would notice a runner seeded with something else.
.qt.harness.seed.test_the_runner_seed_is_the_pinned_seed:{[t]
    .qunit.assertEquals[.qt.support.seed;20260916i;"the seed the runner set before loading the harness"];
    .qunit.assertEquals[sum (read0 `:tests/run_tests.q) like "\\S 20260916";1i;"set once, by run_tests.q's own line"]};

/ Every suite starts from that seed (#3270): a suite drew different numbers in a -files
/ run than in the whole run, so a failure in one could not be repeated in the other.
.qt.harness.seed.define_drawing_suite:{[]
    if[`drawing in key `.qt.fixture; ![`.qt.fixture;();0b;enlist `drawing]];
    `.qt.fixture.drawing.seen set ();
    `.qt.fixture.drawing.suite.test_draws set {[t] `.qt.fixture.drawing.seen set 5?1000; .qunit.assertTrue[1b;"ran"]};
    }

.qt.harness.seed.test_every_suite_starts_from_the_runner_seed:{[t]
    system"S ",string .qt.support.seed;
    want:5?1000;
    / move the generator on, as the suites before this one do
    1000?1000;
    .qt.harness.seed.define_drawing_suite[];
    r:.qunit.runNsTests `.qt.fixture.drawing.suite;
    .qunit.assertEquals[(r`status;.qt.fixture.drawing.seen);(enlist `pass;want);"the suite's first draw is the seed's first draw"]};

/ A test that changes the seed, the display precision or the console size leaves none of
/ them to the next (#3270). Not named test*: run only through runTest below.
.qt.harness.seed.leaky_settings:{[t]
    system"S 1";
    system"P 3";
    system"c 10 20";
    .qunit.assertTrue[1b;"ran"]}

.qt.harness.seed.test_a_tests_seed_precision_and_console_do_not_outlive_it:{[t]
    before:(system"S";system"P";system"c");
    r:.qunit.runTest `.qt.harness.seed.leaky_settings;
    .qunit.assertEquals[(r`status;system"S";system"P";system"c");(`pass),before;"each is put back"]};

/ --- the reset helpers quote the status directory (#3270) -------------------
/ Unquoted, `rm -rf <dir>/etl_config_snapshots*` under a status directory with a space
/ in its name removed the directory beside it whose name is the part before the space.

/ Run f under a status directory "<tmp>/status dir" beside a "<tmp>/status" holding a
/ file, and say whether that file survived. The temporary tree is removed after.
/ @param f the reset to run, a niladic function
/ @return 1b when the neighbor's file is still there
.qt.harness.seed.neighbor_survives:{[f]
    root:first system "mktemp -d";
    spaced:root,"/status dir";
    neighbor:root,"/status";
    system "mkdir -p ",.qetl.job.bounded.state.shell_word[spaced]," ",.qetl.job.bounded.state.shell_word neighbor;
    (hsym `$neighbor,"/keep") 0: enlist "kept";
    setenv[`UQF_STATUS_DIR;spaced];
    r:@[{[f] f[]; `ran};f;{[e] `$"threw: ",e}];
    kept:not ()~key hsym `$neighbor,"/keep";
    system "rm -rf ",.qetl.job.bounded.state.shell_word root;
    (r;kept)}

.qt.harness.seed.test_the_reset_helpers_leave_a_neighboring_directory_alone:{[t]
    .qunit.assertEquals[.qt.harness.seed.neighbor_survives .qt.support.reset_snapshots;(`ran;1b);"reset_snapshots removes only its own files"];
    .qunit.assertEquals[.qt.harness.seed.neighbor_survives .qt.support.reset_coverage_ledger;(`ran;1b);"and so does reset_coverage_ledger"]};

/ --- isolation (#834) -------------------------------------------------------
/ Every suite shares one process, so the harness restores what a test changed
/ (.qt.support.isolated_run_test). These hold it to that.

/ A test that leaks: it sets a variable the tree reads and starts a timer, and
/ cleans up neither. Not named test*, so the runner never runs it on its own.
.qt.harness.seed.leaky:{[t]
    setenv[`UQF_LIVE_SOURCES_REQUIRED;enlist "1"];
    system"t 3600000";
    `seedtest_leaked set ([] a:1 2);
    .qunit.assertTrue[1b;"ran"]}

.qt.harness.seed.test_what_a_test_changes_does_not_outlive_it:{[t]
    / First: the nested run resets the runner's assertion state, so nothing
    / of this test's may be recorded before it.
    before:(getenv `UQF_LIVE_SOURCES_REQUIRED;system"t");
    r:.qunit.runTest `.qt.harness.seed.leaky;
    .qunit.assertEquals[(r`status;getenv `UQF_LIVE_SOURCES_REQUIRED;system"t";`seedtest_leaked in tables `.);
        (`pass),before,0b;
        "the leaky test passed, and its variable, timer and root table were put back"]};

/ #3156: a test that changes the framework's registries and throws before its
/ own hand-written restore. Not named test*: run only through runTest below.
.qt.harness.seed.leaky_qetl:{[t]
    .qetl.job.bounded.state.locks_lifted:1b;
    .qetl.run.current_run:first 1?0Ng;
    .qetl.source.zone_names:`seedtest_zone;
    .qetl.job.stream.jobs[`seedtest_job]:enlist ()!();
    .qetl.seedtest_added:1;
    .qetl.source.require_zone_table:{[z] `replaced};
    '"seedtest: thrown before the restore"}

.qt.harness.seed.qetl_state:{[]
    (.qetl.job.bounded.state.locks_lifted;.qetl.run.current_run;.qetl.source.zone_names;
        `seedtest_job in key .qetl.job.stream.jobs;`seedtest_added in key `.qetl;.qetl.source.require_zone_table)}

.qt.harness.seed.test_a_throwing_test_leaves_the_qetl_registries_as_found:{[t]
    before:.qt.harness.seed.qetl_state[];
    r:.qunit.runTest `.qt.harness.seed.leaky_qetl;
    .qunit.assertEquals[r`status;`error;"the leaky test threw"];
    .qunit.assertEquals[.qt.harness.seed.qetl_state[];before;
        "locks_lifted, the open run, a zone, a stream job, a name it added and a function it replaced are all put back"]};

.qt.harness.seed.test_every_test_runs_isolated:{[t]
    .qunit.assertEquals[.qunit.runTest;.qt.support.isolated_run_test;
        "the runner's per-test entry point is the isolating one"]};

.qt.harness.seed.test_the_isolated_variables_include_those_read_and_those_set:{[t]
    .qunit.assertTrue[all `UQF_LIVE_SOURCES_REQUIRED`UQF_STATUS_DIR in .qt.support.env_names;
        "one the tree reads (the contract surface) and one only tests set"]};

/ --- suite isolation (#1818) -------------------------------------------------
/ A suite's beforeNamespace/afterNamespace hooks run outside any test, so the
/ per-test restore above never saw them: a variable a suite set there leaked
/ into every suite after it (#1814). runNsTests now restores the environment
/ and the cwd round each suite.

/ Two fixture suites: the first sets UQF_STATUS_DIR and moves the cwd in its
/ beforeNamespace and leaves both; the second records what it then sees.
.qt.harness.seed.define_leaky_suites:{[]
    / a fresh pair each time: a hook one test adds must not reach the next
    if[`suite_env in key `.qt.fixture; ![`.qt.fixture;();0b;enlist `suite_env]];
    `.qt.fixture.suite_env.leaky.beforeNamespace_leak set {setenv[`UQF_STATUS_DIR;"/nonexistent/leaked_by_a_suite"]; system"cd tests"};
    `.qt.fixture.suite_env.leaky.test_runs set {[t] .qunit.assertTrue[1b;"ran"]};
    `.qt.fixture.suite_env.later.seen set ();
    `.qt.fixture.suite_env.later.test_records set {[t] `.qt.fixture.suite_env.later.seen set (getenv `UQF_STATUS_DIR;raze system"cd"); .qunit.assertTrue[1b;"ran"]};
    }

.qt.harness.seed.test_what_a_suite_sets_in_beforeNamespace_does_not_reach_a_later_suite:{[t]
    before:(getenv `UQF_STATUS_DIR;raze system"cd");
    .qt.harness.seed.define_leaky_suites[];
    r:raze .qunit.runNsTests each `.qt.fixture.suite_env.leaky`.qt.fixture.suite_env.later;
    .qunit.assertEquals[(r`status;.qt.fixture.suite_env.later.seen;(getenv `UQF_STATUS_DIR;raze system"cd"));
        (`pass`pass;before;before);
        "the later suite saw the variable and cwd as they were before the leaky suite, and so does this test"]};

.qt.harness.seed.test_a_suite_whose_hook_throws_is_still_restored:{[t]
    before:(getenv `UQF_STATUS_DIR;raze system"cd");
    .qt.harness.seed.define_leaky_suites[];
    `.qt.fixture.suite_env.leaky.afterNamespace_throw set {'"suite hook failed"};
    / trapped rather than assertThrows: the nested run resets the runner's
    / assertion state, so every assertion here comes after it
    err:@[{.qunit.runNsTests x; "no error"};`.qt.fixture.suite_env.leaky;{[e] e}];
    .qunit.assertEquals[err;"setUpErrorsuite hook failed";"the runner still reports the failed hook"];
    .qunit.assertEquals[(getenv `UQF_STATUS_DIR;raze system"cd");before;
        "the variable and cwd its beforeNamespace changed are put back all the same"]};

/ Through .qunit.runTests, which calls runNsTests by name, so what is proved
/ is that the runner's own path isolates. Checked by what a later suite sees,
/ not by comparing .qunit.runNsTests with .qt.support.isolated_run_ns_tests:
/ a coverage run that writes the map (-map, as master_coverage.py's does)
/ wraps the isolating runner in .qt.support.track_suites' recorder, so there
/ the entry point is a projection over it and never equal to it by value.
.qt.harness.seed.test_every_suite_runs_isolated:{[t]
    before:(getenv `UQF_STATUS_DIR;raze system"cd");
    .qt.harness.seed.define_leaky_suites[];
    r:.qunit.runTests `.qt.fixture.suite_env.leaky`.qt.fixture.suite_env.later;
    .qunit.assertEquals[(r`status;.qt.fixture.suite_env.later.seen;(getenv `UQF_STATUS_DIR;raze system"cd"));
        (`pass`pass;before;before);
        "the runner's per-suite entry point is the isolating one: a suite run through .qunit.runTests leaves no variable or cwd to the next"]};

/ --- a suite's hooks cannot leave .qetl behind (#3193) ----------------------
/ The per-test restore puts each test back to what the suite's beforeNamespace
/ left, so a fixture a hook registered under .qetl used to outlive the suite.

/ Two fixture suites: the first registers a name under .qetl in its
/ beforeNamespace and leaves it; the second records whether it sees it.
.qt.harness.seed.define_qetl_suites:{[]
    if[`suite_qetl in key `.qt.fixture; ![`.qt.fixture;();0b;enlist `suite_qetl]];
    `.qt.fixture.suite_qetl.leaky.beforeNamespace_register set {[] .qetl.seedtest_suite_added:1};
    `.qt.fixture.suite_qetl.leaky.test_sees_its_hook set {[t] .qunit.assertTrue[`seedtest_suite_added in key `.qetl;"its own test sees what its hook registered"]};
    `.qt.fixture.suite_qetl.later.seen set 0b;
    `.qt.fixture.suite_qetl.later.test_records set {[t] `.qt.fixture.suite_qetl.later.seen set `seedtest_suite_added in key `.qetl; .qunit.assertTrue[1b;"ran"]};
    }

.qt.harness.seed.test_what_a_suite_hook_registers_under_qetl_does_not_reach_a_later_suite:{[t]
    .qt.harness.seed.define_qetl_suites[];
    r:raze .qunit.runNsTests each `.qt.fixture.suite_qetl.leaky`.qt.fixture.suite_qetl.later;
    .qunit.assertEquals[(r`status;.qt.fixture.suite_qetl.later.seen;`seedtest_suite_added in key `.qetl);
        (`pass`pass;0b;0b);
        "the leaky suite's test saw its fixture, the later suite did not, and neither does this test"]};

/ --- a test that asserts nothing fails (#3193) ------------------------------
/ An assertion given too few arguments is a projection: it is built and never
/ run. A test whose every assertion was one passed while checking nothing.

.qt.harness.seed.define_quiet_suite:{[]
    if[`quiet in key `.qt.fixture; ![`.qt.fixture;();0b;enlist `quiet]];
    `.qt.fixture.quiet.suite.test_asserts set {[t] .qunit.assertTrue[1b;"ran"]};
    `.qt.fixture.quiet.suite.test_asserts_nothing set {[t] 1};
    `.qt.fixture.quiet.suite.test_under_applied set {[t] .qunit.assertEquals . (1;2)};
    }

/ #3270: an assertion in setUp is not one the test made.
.qt.harness.seed.define_setup_suite:{[]
    if[`setup_asserts in key `.qt.fixture; ![`.qt.fixture;();0b;enlist `setup_asserts]];
    `.qt.fixture.setup_asserts.suite.setUp_check set {[] .qunit.assertTrue[1b;"fixture built"]};
    `.qt.fixture.setup_asserts.suite.test_asserts set {[t] .qunit.assertTrue[1b;"ran"]};
    `.qt.fixture.setup_asserts.suite.test_asserts_nothing set {[t] 1};
    }

.qt.harness.seed.test_an_assertion_in_setup_does_not_count_for_the_test:{[t]
    / the default order for the nested run, whatever the outer run's UQF_TEST_ORDER (#3270)
    setenv[`UQF_TEST_ORDER;""];
    .qt.harness.seed.define_setup_suite[];
    r:.qunit.runNsTests `.qt.fixture.setup_asserts.suite;
    .qunit.assertEquals[r`status;`pass`fail;"the test that asserts passes; the one whose only assertion was its setUp's fails"];
    .qunit.assertTrue[(last r`msg) like "*made no assertion*";"and says why"]};

.qt.harness.seed.test_a_test_that_makes_no_assertion_fails:{[t]
    / the default order for the nested run, whatever the outer run's UQF_TEST_ORDER (#3270)
    setenv[`UQF_TEST_ORDER;""];
    .qt.harness.seed.define_quiet_suite[];
    r:.qunit.runNsTests `.qt.fixture.quiet.suite;
    .qunit.assertEquals[r`status;`pass`fail`fail;"a test that asserts passes; one that asserts nothing, or only under-applied, fails"];
    .qunit.assertTrue[all (1_r`msg) like\: "*made no assertion*";"and says why"]};

/ --- guarded switches (#3031) ------------------------------------------------
/ A suite that leaves TRACE, DEBUG or query logging switched on changes what
/ every later suite's log looks like. The runner does not hide that: it puts
/ the switch back and fails the suite, by name.

/ Three fixture suites: one test turns TRACE on and leaves it, one suite's
/ beforeNamespace hook does, and one test turns it on and puts it back.
.qt.harness.seed.define_switch_suites:{[]
    / a fresh set each time: a test one case adds must not reach the next
    if[`switch_leak in key `.qt.fixture; ![`.qt.fixture;();0b;enlist `switch_leak]];
    `.qt.fixture.switch_leak.leaky.test_turns_trace_on set {[t] .qetl.log.trace 1b; .qunit.assertTrue[1b;"ran"]};
    `.qt.fixture.switch_leak.hook.beforeNamespace_trace_on set {[] .qetl.log.trace 1b};
    `.qt.fixture.switch_leak.hook.test_runs set {[t] .qunit.assertTrue[1b;"ran"]};
    `.qt.fixture.switch_leak.tidy.test_turns_trace_on_and_back set {[t]
        was:.qetl.log.trace_enabled; .qetl.log.trace 1b; .qetl.log.trace was; .qunit.assertTrue[1b;"ran"]};
    }

/ Runs one fixture suite with TRACE off, and puts TRACE back as it was.
/ @return (the suite's results; the switches after it)
.qt.harness.seed.run_with_trace_off:{[ns]
    was:.qetl.log.trace_enabled;
    .qetl.log.trace 0b;
    .qt.harness.seed.define_switch_suites[];
    r:.qunit.runNsTests ns;
    after:.qt.support.switches[];
    ![`.qt.fixture;();0b;enlist `switch_leak];
    .qetl.log.trace was;
    (r;after)}

.qt.harness.seed.test_a_test_that_leaves_trace_on_fails_by_name:{[t]
    before:@[.qt.support.switches[];`.qetl.log.trace_enabled;:;0b];
    / the nested run resets the runner's assertion state, so every assertion
    / here comes after it
    ra:.qt.harness.seed.run_with_trace_off `.qt.fixture.switch_leak.leaky;
    bad:select from ra[0] where status<>`pass;
    .qunit.assertEquals[exec name from bad;enlist `.qt.fixture.switch_leak.leaky.test_turns_trace_on;
        "one failing row, the test that left it (#3156), and no suite row after it"];
    .qunit.assertTrue[(first bad`msg) like "*.qetl.log.trace_enabled 1b (found 0b)*";
        "it names the switch, what it was left as and what it was found as"];
    .qunit.assertEquals[ra 1;before;"and the switch is put back for the tests after it"]};

.qt.harness.seed.test_a_suite_hook_that_leaves_trace_on_fails_by_name:{[t]
    before:@[.qt.support.switches[];`.qetl.log.trace_enabled;:;0b];
    ra:.qt.harness.seed.run_with_trace_off `.qt.fixture.switch_leak.hook;
    bad:select from ra[0] where status<>`pass;
    .qunit.assertEquals[exec name from bad;enlist `.qt.fixture.switch_leak.hook.leaves_switches_as_found;
        "one failing row, named after the suite"];
    .qunit.assertTrue[(first bad`msg) like "*.qetl.log.trace_enabled 1b (found 0b)*";
        "it names the switch, what it was left as and what it was found as"];
    .qunit.assertEquals[ra 1;before;"and the switch is put back for the suites after it"]};

.qt.harness.seed.test_a_suite_that_restores_trace_is_not_reported:{[t]
    ra:.qt.harness.seed.run_with_trace_off `.qt.fixture.switch_leak.tidy;
    .qunit.assertEquals[exec status from ra 0;enlist `pass;"only its own test, passing"]};

.qt.harness.seed.test_the_guarded_switches_are_the_log_switches:{[t]
    .qunit.assertEquals[key .qt.support.guarded_switches;
        `.qetl.log.trace_enabled`.qetl.log.debug_enabled`.qetl.log.queries_enabled;
        "TRACE, DEBUG and query logging are each guarded"]};
