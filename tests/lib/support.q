// support.q - the shared helpers of the test suites (.qt.support), on top of
// the vendored qUnit framework (tests/lib/qunit.q).
// Load qunit.q before this file. Every definition is a fully qualified .qt.support
// name from the root context, never inside a `\d` block - see discovery.q for why,
// and for how a suite is told from a helper, a container and a fixture.
// This file loads discovery.q last, so a runner loads one file for both.


// True if actual and expected are within tol of each other. Reduced with
// `all` so it also works when actual/expected are equal-length vectors
// (assertThat needs a single boolean, not a vector of them).
// Null positions must match: q orders a null difference below any tolerance.
// The SHAPES must match too (#3193): `all` over an empty list is 1b, and an
// atom broadcasts against a vector, so an empty result was "approximately 5"
// and three values were "approximately" one. An atom matches only an atom, a
// list only a list of the same length, a dictionary only one with the same keys.
.qt.support.approx:{[tol;a;b]
    if[a~b; :1b];
    if[not (0>type a)=0>type b; :0b];
    if[not (count a)=count b; :0b];
    / Containers recurse (#3542 GEN-8): a nested list, table or keyed table is compared by its parts.
    if[99h=type a; $[99h=type b; :$[(key a)~key b; .qt.support.approx[tol;value a;value b]; 0b]; :0b]];
    if[98h=type a; $[98h=type b; :$[(cols a)~cols b; all .qt.support.approx[tol]'[value flip a;value flip b]; 0b]; :0b]];
    if[(99h=type b) or 98h=type b; :0b];
    if[(0h=type a) or 0h=type b; :all .qt.support.approx[tol]'[a;b]];
    numeric:{any (abs type x)=1 4 5 6 7 8 9 12 13 14 15 16 17 18 19};
    if[not numeric[a] and numeric b; :0b];
    missing_a:null a;
    missing_b:null b;
    matched_nulls:missing_a & missing_b;
    both:(not missing_a) & not missing_b;
    / The difference in float, never a-b: integers wrap (0Wj-(-1) is null, 0Wj-(-0Wj) is -2) and passed any tolerance (#3542 GEN-3).
    / shortcut: float cannot tell two longs above 2e15 apart; tol 0 on them is decided by a=b alone.
    all matched_nulls | both & (a=b) | (tol>0) & tol>=abs (`float$a)-`float$b};

// assertThat wrapper for approximate numeric equality.
.qt.support.assertApprox:{[actual;expected;tol;msg] .qunit.assertThat[actual;.qt.support.approx[tol];expected;msg]};

// ---------------------------------------------------------------------------
// STRICTER ASSERTIONS (#3193). qunit.q is vendored (LICENSING.md), so these
// replace its functions at load, as runTest and runNsTests are replaced below.
// ---------------------------------------------------------------------------
// The vendored functions, kept once: loading this file twice must not wrap a wrapper.
// Each is its own definition, read by its own name - not guarded by `key` of the whole
// namespace, which scripts/dev/q_test_impact.py reads as a use of every .qt.support name,
// so every suite calling an assertion looked as if it depended on the whole library. The
// handler is a projection: a bare function there would be applied to the error text.
.qt.support.assert_that_vendored:@[get;`.qt.support.assert_that_vendored;{[v;e] v}[.qunit.assertThat]];
.qt.support.assert_throws_vendored:@[get;`.qt.support.assert_throws_vendored;{[v;e] v}[.qunit.assertThrows]];

// How many assertions the running test has made. Every vendored assertion ends
// in assertThat or assertThrows - assertTrue, assertFalse, assertEmpty,
// assertNotEmpty and assertApprox call assertThat; assertError calls
// assertThrows - and they call them by name, so counting in these two counts
// them all. A test that passes having made none is failed (isolated_run_test).
.qt.support.assertions:0

// Private: set the count. The one function that writes it, so the assertions calling it
// and the runner resetting it do not each look like its definer to the dependency graph
// scripts/dev/q_test_impact.py reads.
// @private
// @param n the count
.qt.support.set_assertions:{[n] .qt.support.assertions:n;}

// Private: the vendored assertThat, counted.
// @private
.qt.support.counted_assert_that:{[actual;relation;expected;msg]
    .qt.support.set_assertions 1+.qt.support.assertions;
    .qt.support.assert_that_vendored[actual;relation;expected;msg]}

// Private: the vendored assertThrows, counted.
// @private
.qt.support.counted_assert_throws:{[func;arg;exceptionLike;msg]
    .qt.support.set_assertions 1+.qt.support.assertions;
    .qt.support.assert_throws_vendored[func;arg;exceptionLike;msg]}

// assertEquals is match, `~`, for every value. The vendored one compared two
// tables loosely - the same column NAMES in any order and `all/[a=e]` - so a
// long column equalled a float one, a boolean a long one, and columns in
// another order passed (DEVSCR-5). `~` holds the types, the column order and
// the nulls; a test that means "these columns, whatever their order" says so.
.qt.support.strict_assert_equals:{[actual;expected;msg] .qunit.assertThat[actual;~;expected;msg]}

.qunit.assertThat:.qt.support.counted_assert_that;
.qunit.assertThrows:.qt.support.counted_assert_throws;
.qunit.assertEquals:.qt.support.strict_assert_equals;

// The top of book of some market_data rows (#2288), in the shape the markout core takes:
// sym, source, source_time, bid, ask and clock, arranged - sorted by sym, source, source_time with
// p# on sym. The ladders are folded to their level 0 by the plant's own rule (.qetl.plant.with_flat),
// so a fixture written as ladders prices exactly as the normalizers' flat columns would.
// A table that already carries bid and ask is only arranged.
// @param rows market_data rows with source_time, sym, source, the four ladders (or bid and ask) and clock
// @return the arranged top of book
.qt.support.flat_books:{[rows]
    flat:$[`bid in cols rows; rows; .qetl.plant.with_flat rows];
    .qetl.mapped.arrange[`market_data] select source_time, sym, venue, bid, ask, clock from flat}

// market_data rows as an HDB holds them (#2288), for a stand-in that runs queries in this process:
// sorted by sym, source, source_time, a `date` column in place of the partition, and `rid`, each row's
// position in its date's partition, and, when the rows carry bid and ask, `two_sided_rid`, the pointer of the
// condition two_sided as the partition writer stores it (a position in the date's partition). Tests that stand a
// table in for the mapped HDB build it with this.
// @param rows market_data rows with source_time, sym, source, bid, ask and clock
// @return the rows in the order and with the columns a partition has
.qt.support.stand_in_market_data:{[rows]
    t:`sym`venue`source_time xasc update date:`date$source_time from rows;
    t:update rid:til count i by date from t;
    if[not all `bid`ask in cols t; :t];
    / no rows (every book left out): the partition's shape still, not the empty list a raze of no dates gives
    if[0=count t; :.qetl.mapped.with_pointers[`market_data;t;enlist `two_sided]];
    `sym`venue`source_time xasc raze {[t;d] .qetl.mapped.with_pointers[`market_data;select from t where date=d;enlist `two_sided]}[t] each distinct t`date}

// A genuinely empty etl_coverage ledger, whatever shape it currently has.
//
// The DELETE is the point. `.qetl.coverage.init_ledger` creates the table only when
// absent, which is the right contract - but it means a test that replaced the
// ledger with a differently-shaped one cannot restore it by calling
// init_ledger again: the wrong-shaped table exists, so init_ledger leaves it,
// and the bad shape leaks into every suite that runs afterwards. That is
// exactly what happened when the #60 schema-guard tests were added, and it
// broke 21 tests in two other namespaces.
//
// Also note `value`: init_ledger returns the SYMBOL `etl_coverage, so
// `0#init_ledger[]` is an empty symbol VECTOR rather than an empty table.
// Every suite healed itself on first use, because an empty vector is not in
// `tables` and init_ledger then re-created the table - silent, and invisible
// until something called `meta` directly.
// An empty coverage ledger built column by column, independently of
// .qetl.coverage.init_ledger - so a test asserting "a foreign ledger of the right
// shape is accepted" asserts something, rather than comparing init_ledger's
// output against itself.
//
// It exists as ONE fixture because it was three hardcoded column lists, and
// every addition to .qetl.coverage.schema broke all three at once in a way that read
// like a bug in require_schema. superseded_at did it; run_id did it
// again. test_coverage's test_the_foreign_fixture_tracks_the_declared_schema
// now fails FIRST, and by name, so the next one is a one-line fix here.
.qt.support.foreign_coverage_ledger:{[]
    ([] dataset:`symbol$(); partition:`symbol$(); source_version:`symbol$();
        range_from:`timestamp$();
        range_to:`timestamp$(); rows_published:`long$(); recorded_at:`timestamp$();
        superseded_at:`timestamp$(); run_id:0#0Ng; touched:())};

// Start a suite with no configuration snapshots, in the status directory it has set:
// the table, the file and what this process remembers having verified (#1999). Like the
// coverage ledger the store is persisted, so emptying the table alone is not a reset.
.qt.support.reset_snapshots:{[]
    @[{![`.;();0b;enlist `etl_config_snapshots]};::;{[e] (::)}];
    // quoted, the glob outside the quotes: a status dir with a space deleted its sibling (#3270)
    @[{system"rm -rf ",.qetl.job.bounded.state.shell_word[x],"*"};.qetl.snapshot.path[];{[e] (::)}];
    `.qetl.snapshot.verified set `symbol$();
    .qetl.snapshot.attach[]};

.qt.support.reset_coverage_ledger:{[]
    // The ledger's mutex is shared by every process using this status directory,
    // and each wait on it is bounded by file_lock_wait (5 seconds in production:
    // a hung live holder should fail loudly). On a machine loaded by concurrent
    // suites a holder's write takes longer than that, and a test that only
    // wanted to write the ledger failed with "could not take the lock" (#2683).
    // No test here asserts the production wait, so a suite that touches the
    // ledger waits for the lock like a patient process, not a production one.
    .qetl.job.bounded.state.file_lock_wait:0D00:10;
    ![`.;();0b;enlist `etl_coverage];
    // The ledger is persisted now, so deleting the in-memory table is no
    // longer a reset: the next attach or stage_completion reloads whatever
    // the last suite left on disk. Remove the file too, or tests leak rows
    // into each other in run order - which is the same silent cross-test
    // dependency this helper was written to prevent.
    @[{system"rm -f ",.qetl.job.bounded.state.shell_word x};.qetl.coverage.ledger_path[];{[e] (::)}];
    // and its readiness (#1094): the watermarks, and this process's state
    @[{system"rm -f ",.qetl.job.bounded.state.shell_word x};.qetl.coverage.ready_path[];{[e] (::)}];
    `.qetl.coverage.unready set 0#.qetl.coverage.unready;
    .qetl.coverage.init_ledger[];
    value `etl_coverage};

// ---------------------------------------------------------------------------
// What the suite IS: its files. Its namespaces are discovered (discovery.q).
// ---------------------------------------------------------------------------
// Three scripts need the file list and all three used to get it by reading
// tests/run_tests.q as TEXT. The definition lives here, as a function, and the
// runner is one caller among three rather than the source everyone parses.
// The namespaces are not listed anywhere: a suite is found by what it holds.

// Every test suite file under tests/q/, alphabetically.
//
// test_*.q ONLY: tests/q/ also holds scripts RUN as child processes -
// run_examples.q, run_coverage.q, upstream_instance.q,
// smoke_databento_odbc.q - and loading those here would execute them.
//
// Two clauses rather than like "test_*.q": an interior wildcard is unreliable
// in q's like (QB002), which the repository's trap gate refuses.
.qt.support.suite_files:{[]
    f:key `:tests/q;
    f:f where f like "*.q";
    f:asc f where f like "test_*";
    if[0=count f; '"support.suite_files: no tests/q/test_*.q found - wrong directory?"];
    f}

// --- running a subset: -files (#1690, #1694) ------------------------------
// `q tests/run_tests.q -files a.q,b.q` RUNS only the suites those files
// define - comma-separated names, bare or as tests/q/ paths. Every file is
// still LOADED: a suite may lean on what another file defines (the contract
// drivers test_job_output_contracts runs, the builders the documentation
// examples reuse, the scripts a TorQ suite \l's), and loading is cheap
// next to running. What scripts/dev/q_test_impact.py selects for a change, and
// what a shard of the suite runs.
//
// An empty list and a name that is no suite file are refused, not skipped:
// a subset that silently lost a file would pass without running it. A
// command-line option rather than an environment variable, so the child
// processes a suite starts - which load the suites themselves - do not
// inherit it.

// The `-files` option among command-line arguments. Given more than once, every
// occurrence counts: .Q.opt keeps each under the same key, and reading the key
// returned the first alone, so `-files a.q -files b.q` silently ran a.q only.
// @param args strings, as .z.x
// @return the option's value as one string, or :: when it was not given
.qt.support.files_option:{[args]
    v:.qt.support.option_values[args;`files];
    $[v~(::); (::); "," sv {$[10h=type x; x; "," sv x]} each v]}

// Every occurrence of a command-line option, each as one string (#3542 GEN-4):
// .Q.opt keeps a repeated flag under one key, and `o`key` read the first value alone.
// @param args strings, as .z.x
// @param k the option's name, a symbol
// @return the values .Q.opt holds, one per occurrence (a string, or strings for several words), or :: when it was not given
.qt.support.option_values:{[args;k]
    o:.Q.opt args;
    if[not k in key o; :(::)];
    (value o) where (key o)=k}

// The suite files a selection names, in suite order.
// @param files symbols, every suite file (`test_a.q`test_b.q...)
// @param sel :: for no selection, else a string of comma-separated file names
// @return symbols, the selected files - every one when sel is ::
// @throws error when sel names no file, or names one that is not a suite file
.qt.support.select_files:{[files;sel]
    if[sel~(::); :files];
    names:{x where 0<count each x} trim each "," vs sel;
    if[0=count names; '"support.select_files: -files names no file - give tests/q/test_*.q names, comma-separated"];
    want:`${$["tests/q/"~8#x; 8_x; x]} each names;
    if[count bad:want except files;
        '"support.select_files: -files names no suite file: ",", " sv string bad];
    files where files in want}

// The suites among `suites` that the files at `paths` declare a test in -
// read from the files, by the rule the layout check holds every file to
// (.qt.support.declared_tests), so it is the same answer the load gave.
// @param suites namespace symbols, as .qt.support.suites returns them
// @param paths file paths, as strings
// @return the suites those files define, in the order given
.qt.support.suites_of:{[suites;paths]
    tests:raze {.qt.support.declared_tests read0 hsym `$x} each paths;
    suites where suites in distinct {` sv -1_` vs x} each tests}

// The suites this run runs: those of the files -files names, or all of them.
// @param suites namespace symbols, every suite discovered
// @param args strings, as .z.x
// @return symbols
// @throws as select_files does
.qt.support.selected_suites:{[suites;args]
    sel:.qt.support.files_option args;
    if[sel~(::); :suites];
    files:.qt.support.select_files[.qt.support.suite_files[];sel];
    .qt.support.suites_of[suites;"tests/q/",/:string files]}

// --- coverage of a subset: -modules (#1719) --------------------------------
// `q tests/q/run_coverage.q -files a.q,b.q -modules src/x.q,src/y.q` runs the
// suites those files define and instruments and judges only the functions
// the named production files define - what scripts/dev/q_test_impact.py's
// coverage_for picks for a change. A subset that finds a function newly
// uncovered exits 3 and tests/qrun/test_q_coverage.py hands the verdict to a run
// of the whole suite; one that finds a baseline entry now entered fails, as
// the whole suite would (it runs these suites and more).

// The `-modules` option among command-line arguments.
// @param args strings, as .z.x
// @return the paths, as strings, or :: when it was not given
// @throws error when it is given and names nothing
.qt.support.modules_option:{[args]
    v:.qt.support.option_values[args;`modules];
    if[v~(::); :(::)];
    m:{x where 0<count each x} trim each "," vs "," sv {$[10h=type x; x; "," sv x]} each v;
    if[0=count m; '"support.modules_option: -modules names no file - give .q paths, comma-separated"];
    m}

// The file a function was defined in, relative to the working directory
// (the repository root, where every runner starts) - "" when it has none,
// as for one built from a string at run time.
// @param nm a function's name, fully qualified
// @return a string
.qt.support.source_file:{[nm]
    f:@[{first -3#value value x};nm;{[e] ""}];
    if[not 10h=type f; :""];
    cwd:raze[system "cd"],"/";
    $[cwd~(count cwd)#f; (count cwd)_f; f]}

// The functions among `names` that the files `modules` define.
// @param names function names
// @param modules repository-relative paths as strings, or :: for every file
// @return the names defined there, in the order given
.qt.support.defined_in:{[names;modules]
    if[modules~(::); :names];
    / As symbols: `in` over strings compares characters, not paths.
    names where (`$.qt.support.source_file each names) in `$modules}

// What a coverage run is judged on: the functions nothing entered against
// the baseline, both ways, among the functions it judges.
// A baseline entry outside `judged` is not this run's to judge - unless the
// tree defines no such function at all (`known`), when it is stale wherever
// the run looked.
// @param cold symbols, the judged functions nothing entered
// @param baseline symbols, tests/q/coverage_baseline.txt's names
// @param judged symbols, the functions this run judged
// @param known symbols, every function the run could have instrumented
// @return a dictionary new_gaps (cold, not in the baseline) and closed
//   (in the baseline, not cold)
.qt.support.coverage_gate:{[cold;baseline;judged;known]
    base:baseline where (baseline in judged) or not baseline in known;
    cold:cold where cold in judged;
    `new_gaps`closed!(asc cold except base;asc base except cold)}

// --- which test files enter each function: the coverage map (#1719) --------
// tests/q/coverage_map.txt says, for every function a whole run enters, the
// suite files whose suites enter it. scripts/dev/q_test_impact.py's
// coverage_for adds to a subset a file that enters each function it judges,
// so a function covered only by a suite outside q-tests' selection is not
// reported as never entered. `q tests/q/run_coverage.q -map PATH` writes it
// from a whole run (scripts/dev/master_coverage.py --write-map).

// The `-map` option among command-line arguments.
// @param args strings, as .z.x
// @return the path as a string, or :: when it was not given
// @throws error when it is given without a path
.qt.support.map_option:{[args]
    occ:.qt.support.option_values[args;`map];
    if[occ~(::); :(::)];
    occ:trim each {$[10h=type x; x; " " sv x]} each occ;
    v:first occ;
    if[1<count distinct occ; '"support.map_option: -map is given twice with different paths"];
    if[0=count v; '"support.map_option: -map names no file - give the path to write"];
    v}

// While a coverage run runs, each suite's probes it raised: .qunit.runNsTests
// is wrapped, and its before/after hooks count as the suite's. A dictionary
// suite -> indices into .cov.lineHits.
.qt.support.suite_hits:(`symbol$())!();

// Wrap .qunit.runNsTests to record into .qt.support.suite_hits; returns the
// original, for .qt.support.untrack_suites. .qunit.runTests calls it by name,
// so the wrapper is what runs. Only the probes that existed before the suite
// ran are compared: a nested .cov.run in a suite grows the vector.
// @return the original .qunit.runNsTests
.qt.support.track_suites:{[]
    orig:.qunit.runNsTests;
    .qt.support.suite_hits:(`symbol$())!();
    .qunit.runNsTests:{[orig;ns]
        before:.cov.lineHits;
        r:orig ns;
        now:(count before)#.cov.lineHits;
        .qt.support.suite_hits[ns]:where now>before;
        r}[orig];
    orig}

// Put back what .qt.support.track_suites replaced.
// @param orig its return value
.qt.support.untrack_suites:{[orig] .qunit.runNsTests:orig;}

// The coverage map from a whole run.
// @param results .cov.run's table, in probe order
// @param first0 .cov.nextLine before the run: the first probe it allocated
// @param hits suite -> probe indices raised, as .qt.support.suite_hits
// @param files suite file -> the suites it declares, as symbols
// @return a table module/function/files (files a sorted symbol list), one row
//   per function some suite entered, sorted by module then function
.qt.support.coverage_map:{[results;first0;hits;files]
    n:count each results`lines;
    start:first0+0^prev sums n;
    / A function is entered when its first statement's probe ran - the same
    / test as run_coverage.q's `iterations=0`, which reads that probe.
    entered:{[n;start;names;h] names where (n>0) and start in h}[n;start;results`name] each hits;
    pairs:raze {[s;fs] ([] function:fs; suite:(count fs)#s)}'[key entered;value entered];
    if[0=count pairs; :([] module:`symbol$(); function:`symbol$(); files:())];
    / function -> the suites entering it -> the files declaring those suites
    fsuites:exec suite by function from pairs;
    filesOf:{[files;s] `#asc where {[s;x] any x in s}[s] each files}[files];
    t:([] function:key fsuites; files:filesOf each value fsuites);
    t:update module:`$.qt.support.source_file each function from t;
    `module`function xasc `module`function`files xcols select from t where not null module}

// The map as tests/q/coverage_map.txt's lines.
// @param m a table as .qt.support.coverage_map returns
// @return strings
.qt.support.map_lines:{[m]
    head:("# Which suite files enter each function, written by a whole coverage run";
        "# (q tests/q/run_coverage.q -map tests/q/coverage_map.txt, #1719). A subset";
        "# coverage run adds a file that enters each function it judges, so a";
        "# function only a suite outside q-tests' selection enters is not reported";
        "# as never entered. Stale is slow, never wrong: a subset that finds a";
        "# function never entered hands its verdict to a whole run.";
        enlist "#";
        "# module<TAB>function<TAB>suite files, comma-separated");
    head,{"\t" sv (string x`module;string x`function;"," sv string x`files)} each m}

// Load every suite file. Globbed, so a new suite runs the day it is written.
.qt.support.load_suites:{[] {system "l tests/q/",string x} each .qt.support.suite_files[];}

// A run's outcomes as data, for whoever holds the run to something - one
// writer, so tests/run_tests.q and tests/q/run_coverage.q cannot drift into
// two formats. `res` is what .qunit.runTests returns.
//   UQF_TEST_RESULTS   every test that ran: suite and name, tab-separated,
//                      in run order. What a rename or a move must not change
//                      is the SET of these, comparable by diff, not by total.
//   UQF_TEST_FAILURES  every test that did not pass: name, status and why,
//                      tab-separated; one empty line when all passed. Read by
//                      scripts/peachq/full_suite.py (PeachQ) and by
//                      scripts/dev/master_coverage.py, which takes master's
//                      q-unit verdict from the coverage run (#1704).
// Each is written only when its variable names a file.
.qt.support.write_outcomes:{[res]
    if[count getenv `UQF_TEST_RESULTS;
        (hsym `$getenv `UQF_TEST_RESULTS) 0: {(string x`namespace),"\t",string x`name} each 0!select namespace,name from res];
    if[count getenv `UQF_TEST_FAILURES;
        bad:select name,status,detail:{$[x=`error; y; z]}'[status;result;msg] from res where status<>`pass;
        flat:{ssr[ssr[ssr[x;"\n";" "];"\r";" "];"\t";" "]};
        lines:{[flat;r] "\t" sv (string r`name;string r`status;flat $[10h=type d:r`detail; d; -3!d])}[flat] each bad;
        (hsym `$getenv `UQF_TEST_FAILURES) 0: $[count lines; lines; enlist ""]];
    }

// ---------------------------------------------------------------------------
// What the TREE declares, as opposed to what a test registered
// ---------------------------------------------------------------------------
// Several suites check a live registry against the namespaces it should have
// produced - every registered source has a `.qpipe.source.<name>`, every registered
// worker a `.qpipe.job.<name>`. Those registries also hold entries the TESTS put
// there: `.qetl.job.bounded` fixture workers named `reference`, `partial` and `fixture_*`,
// and sources registered by `etl_test_doubles.q`. None has a declaration
// file, so none has a namespace, and a test that reads the registry alone
// fails or passes on whether the suite that registered them ran first.
//
// So: the files are the tree's declarations, and a suite intersects the
// registry with these to ask about the tree rather than about the process.

// The declaration stems in one of the ETL directories: `foo.q -> `foo.
.qt.support.etl_declaration_names:{[dir]
    n:key hsym `$dir;
    n:n where n like "*.q";
    asc `$-2_/:string n}

// The q command a runner starts its child processes with: $QCMD if set,
// otherwise `q`, resolved by the shell on PATH. TorQ's rule (torq.sh), and
// uqs.interpreter.q_command's (#414); the pytest runner passes QCMD on to every script
// it runs, so the children run the binary the runner itself was started with.
// Start the command with "env " (or "exec env "): a system command whose text
// begins with q is q's own \q, not a shell command - KDB-X starts that child
// itself, returns before it ends and ignores the redirections (#3171).
.qt.support.q_interpreter:{[] $[""~getenv `QCMD; "q"; getenv `QCMD]}

// A suite's skip_reason (tests/lib/discovery.q) when this engine has no kx.os, the module
// dbmaint (lib/kx-dbmaint) needs: PeachQ has it, KDB-X 5 only when installed with it.
// @return "" when kx.os loads, else why the suite is skipped
.qt.support.no_kx_os:{[] $[@[{use`kx.os; 1b};::;{0b}]; ""; "kx.os is not installed, so dbmaint cannot load: run under PeachQ, or KDB-X 5 or later with kx.os"]}

// A twin pair's shared case table, tests/lib/<name> (#3305): a rule written in both
// q and Python is held to one table that each side's test reads, and tests/lib/twins.tsv
// lists the pairs. Tab-separated with a header; every field is text, with \t, \n and \r
// standing for a tab, a newline and a carriage return. python/uqs/tests/twin_cases.py
// reads the same tables the same way.
// @param name the table's file name under tests/lib, as a string
// @return a table of strings, one column per header field
// @throws error naming the line whose field count is not the header's
.qt.support.cases:{[name]
    rows:{x where 0<count each x} read0 hsym `$"tests/lib/",name;
    hdr:`$"\t" vs first rows;
    fields:"\t" vs/: 1_rows;
    if[count bad:where not (count hdr)=count each fields;
        '"",name,": line ",(string 2+first bad)," has ",(string count fields first bad)," fields, the header ",string count hdr];
    unesc:{ssr[ssr[ssr[x;"\\t";"\t"];"\\n";"\n"];"\\r";"\r"]};
    flip hdr!flip unesc each/: fields}

/ Run `f` with no receipt skew (.qetl.mapped.receipt_skew 0), put back after, whatever `f` does. Since #3342 an HDB's newest stamp is
/ capped at the midnight before its newest partition's day; a test of the logic beside that cap (a newest book less a horizon, a newest
/ execution) runs without it, so its stand-in day still shows the stamps it is about. The cap itself is test_mapped_books.q's.
/ @param f a niladic function
/ @return what f returns; its error is rethrown
.qt.support.without_receipt_skew:{[f]
    had:.qetl.mapped.receipt_skew;
    .qetl.mapped.receipt_skew:0;
    r:@[{[f] (1b;f[])};f;{[e] (0b;e)}];
    .qetl.mapped.receipt_skew:had;
    if[not first r; 'last r];
    last r}

/ The complete_through answer of each named HDB source, run in a child q against a real partitioned HDB whose newest
/ partition is empty (tests/q/run_complete_through_hdb.q): a dictionary of source name to the text it printed. A hook
/ test that stubs the handle never runs the query the hook ships; this one does (#3102).
/ @param names the HDB sources, as a symbol vector of their .qpipe.source names
.qt.support.complete_through_on_hdb:{[names]
    dir:first system "mktemp -d";
    out:system "env ",.qt.support.q_interpreter[]," tests/q/run_complete_through_hdb.q ",dir," ",(" " sv string (),names)," -q < /dev/null 2>&1";
    system "rm -rf ",dir;
    r:"|" vs/: out where out like "RESULT|*";
    if[0=count r; '"run_complete_through_hdb: no result - ",last out];
    (`$r[;1])!r[;2]}

// The bounded workers a process defines when it names `name` and loads only that name's closure, as torq_backfill.q's -worker
/ does - run in a child q (tests/q/run_selected_load.q), because this process has loaded the whole tree (#3314).
/ @param name a job or process name, as a symbol
/ @return the defined workers, as a symbol vector; the load's error is thrown
.qt.support.selected_load:{[name]
    out:system "env ",.qt.support.q_interpreter[]," tests/q/run_selected_load.q ",string[name]," -q < /dev/null 2>&1";
    r:out where out like "RESULT|*";
    if[0=count r; '"run_selected_load: no result - ",last out];
    r:"|" vs last r;
    if[not "ok"~r 1; '"run_selected_load ",string[name],": ",r 2];
    `$" " vs r 2}

/ A port nothing answers on, for a child q this process starts (#2259).
//
// The OS picks it: listening on 0W takes an ephemeral port, clear of the
// fixed ranges TorQ stacks use, so a busy machine never hands out a taken one
// the way a random draw from 5010+ did. One that answers anyway - something
// took it in between, or one of the next seven - is skipped rather than tested as the child, and a
// taken port never fails the caller: only fifty in a row do. The caller's own
// listening port, if any, is restored.
.qt.support.free_port:{[]
    own:system"p";
    answers:{not null @[{hclose h:hopen (`$":localhost:",string x;200); h};x;{0Ni}]};
    / A stale /tmp/kx.<port> socket file (left by a KDB-X process that was killed) does not stop a listen, but a q CONNECTING to
    / localhost:<port> goes through that unix socket when it exists - to a dead end: a PeachQ sctp1 then never reaches stp1 and loops in TorQ's
    / startupdepnamecycles. So a port with a socket file in p..p+7 (a fleet's children take the next few) is not free. Two hundred draws, not
    / fifty: on a busy machine a sixth or so of the ephemeral ports sit near a stale socket.
    stale:{[p] any not ()~/:key each hsym each `$"/tmp/kx.",/:string p+til 8};
    tries:0; port:0Ni;
    while[(null port) and tries<200;
        / listening on 0W can itself fail on the pinned PeachQ ('cannot listen on uds /tmp/kx.<port>: Address already in use') when the port it drew has the
        / socket of a dead process beside it, which is not ours to remove: draw again
        p:@[{system"p 0W"; system"p"};::;{0Ni}];
        system"p 0";
        / the pinned PeachQ leaves the unix socket of a port it stopped listening on: it is OURS (this probe just made it), and a child handed the port
        / would refuse to listen beside it ('Address already in use')
        if[not null p; @[system;"rm -f /tmp/kx.",string p;::]];
        / the fleet's children take the next few ports (a chained plant listens on p+1): a TCP listener of anything on one of them stops it listening
        if[(not null p) and ((p+7)<65536) and (not any answers each p+til 8) and not stale p; port:p];
        tries+:1];
    system"p ",string own;
    if[null port; '"free_port: 200 ports in a row already answered or had a stale /tmp/kx.<port> socket in the next 8"];
    port}

// Start `script` in a child q listening on `port`, in the background; its pid.
//
// `flags` follow `-p <port>` on its command line (a leading space, or ""), and
// its stdout and stderr go to the file `out`. stdin is /dev/null, so the child never
// waits on the terminal, and QHOME is passed on so it finds its licence.
.qt.support.spawn_q:{[script;port;flags;out]
    child:"QHOME=",getenv[`QHOME]," ",.qt.support.q_interpreter[]," ",script," -p ",string[port],flags,
          " < /dev/null > ",out," 2>&1 & echo $!";
    pid:"J"$first system child;
    `.qt.support.child_port set @[.qt.support.child_port;pid;:;`long$port];
    pid}

// The listening port of each child spawn_q started, by pid: so that stopping one removes the unix-socket file PeachQ leaves at /tmp/kx.<port> when
// a child is killed, and only that one's - a socket of anyone else's live process, or a neighbouring port, is never touched ('timeout ... no reply
// in time' on the next process handed the port, #145).
.qt.support.child_port:(`long$())!`long$()

// Does something answer on `port` within `tries` polls, 0.2s apart?
//
// Poll rather than sleep a fixed time: a child takes as long as it takes to
// load, and a fixed wait is either too short on a slow disk or wasted on a
// fast one. The probe handle is closed again.
.qt.support.wait_listening:{[port;tries]
    ready:0b; n:0;
    while[(not ready) and n<tries;
        h:@[{hopen (`$":localhost:",string x;200)};port;{0Ni}];
        if[not null h; [ready:1b; hclose h]];
        if[not ready; [system"sleep 0.2"; n+:1]]];
    ready}

// Wait until the process on `port` really SERVES: a handshake completes and a synchronous call is answered. A listener accepts a connection while the
// process is still loading (a q process listens from its first line, and TorQ's startup may sleep in a loop of its own for ten seconds at a time before
// it serves), so "something answers on the port" is not "ready". Fails the test, with the tail of the child's output, after `secs` seconds - never
// waits for ever.
// @param port the child's port
// @param secs the longest to wait
// @param label what it is, for the message
// @param out the file its output goes to
.qt.support.await_serving:{[port;secs;label;out]
    t0:.z.p; ok:0b;
    while[(not ok) and (.z.p-t0)<secs*1000000000;
        ok:@[{h:hopen (`$":localhost:",string x;3000); r:h"1+1"; hclose h; r=2};port;{0b}];
        if[not ok; system"sleep 0.5"]];
    if[not ok; '"await_serving: ",label," on port ",(string port)," did not serve within ",(string secs),"s; its output ends: ",last @[system;"tail -3 ",out," 2>&1";{enlist x}]];
    1b}

// A watchdog for the children a test starts: after `secs` seconds it kills, by pid, every pid listed in <dir>/pids (see note_pid), so a child that
// hangs - and the synchronous call the test is blocked in on it - ends in an error, never in a test that does not return. Cancel it with stop_pid.
// @return the watchdog's pid
.qt.support.watchdog:{[dir;secs]
    "J"$first system"(sh -c 'sleep ",(string secs),"; for p in $(cat ",dir,"/pids 2>/dev/null); do kill -9 $p 2>/dev/null; done' </dev/null >/dev/null 2>&1 & echo $!)"}

// The pids each watchdog directory lists, so a child stopped early leaves its list and a reused pid is never killed.
.qt.support.watched:(`symbol$())!()

// Write a watchdog directory's list from q: `system` adds its own stdout redirect after the command, so an `echo ... >> file` there
// writes nothing.
.qt.support.write_pids:{[dir] (hsym `$dir,"/pids") 0: string `long$.qt.support.watched `$dir;}

// Put a child's pid on the list its watchdog kills.
.qt.support.note_pid:{[dir;pid]
    k:`$dir;
    have:$[k in key .qt.support.watched; .qt.support.watched k; `long$()];
    .qt.support.watched[k]:distinct have,`long$pid;
    .qt.support.write_pids dir;
    pid}

// Stop a child started by spawn_q: SIGTERM, and no error if it has gone.
.qt.support.stop_pid:{[pid]
    @[{system"kill ",string x};pid;{[e] (::)}];
    / a stopped child leaves every watchdog list, so a later timeout cannot kill a reused pid
    if[count d:where (`long$pid) in/: .qt.support.watched;
        .qt.support.watched[d]:.qt.support.watched[d] except\: `long$pid;
        .qt.support.write_pids each string d];
    if[pid in key .qt.support.child_port;
        system"sleep 0.3";
        @[system;"rm -f /tmp/kx.",string .qt.support.child_port pid;{[e] ::}];
        `.qt.support.child_port set (enlist pid) _ .qt.support.child_port];}

// A real TorQ process (lib/torq/torq.q) in a throwaway directory, on a free port, with the environment its loader reads set for
// the child only. `opts` has: proctype, procname, port (from free_port), dir (a directory the caller made), load (extra files,
// a space-separated string, loaded after the process script), extras (more command-line switches, a string) and env (a
// dictionary of further variables). The directory holds its own process.csv (a one-row file naming just this process) unless
// opts has `csv`, a list of lines. The starter pack's appconfig supplies the settings, so a plant logs `tabperiod` as in the stack.
// @return the child's pid
.qt.support.spawn_torq:{[opts]
    root:first system"pwd";
    dir:opts`dir;
    names:`TORQHOME`TORQAPPHOME`TORQDATA`KDBLOG`KDBLIB`KDBCONFIG`KDBCODE`KDBAPPCONFIG`KDBAPPCODE`KDBHDB`KDBTPLOG`TORQPROCESSES`KDBBASEPORT`UQF_SCRIPTS`UQF_ROOT;
    vals:(root,"/lib/torq";root,"/lib/torq-finance-starter-pack";dir;dir,"/logs";root,"/lib/torq/lib";root,"/lib/torq/config";
        root,"/lib/torq/code";root,"/lib/torq-finance-starter-pack/appconfig";root,"/lib/torq-finance-starter-pack/code";
        dir,"/hdb";dir,"/tplogs";dir,"/process.csv";string opts`port;root,"/scripts";root);
    names,:key e:$[`env in key opts;opts`env;()!()]; vals,:value e;
    system"mkdir -p ",dir,"/tplogs ",dir,"/logs";
    old:getenv each names;
    {setenv[x;y]}'[names;vals];
    script:"lib/torq/torq.q -stackid ",(string opts`port)," -proctype ",(string opts`proctype)," -procname ",(string opts`procname),
        " -localtime 1 -g 0 -procfile ",dir,"/process.csv -load ",(opts`load)," -tplogdir ",dir,"/tplogs -noredirect ",opts`extras;
    pid:.qt.support.spawn_q[script;opts`port;"";dir,"/",(string opts`procname),".out"];
    {setenv[x;y]}'[names;old];
    pid}

// Every .q file under a directory, recursively.
//
// `key` on a directory returns a symbol LIST (11h) and on a file an atom
// (-11h), which is how a subdirectory is told from a file without shelling
// out.
.qt.support.q_files:{[dir]
    paths:(dir,"/"),/:string key hsym `$dir;
    isdir:{11h=type key hsym `$x} each paths;
    (paths where (not isdir) and paths like "*.q"),
        raze .qt.support.q_files each paths where isdir}

// The namespaces this tree's own source DECLARES, from the files.
//
// The alternative - a live scan filtered by a hand-kept deny-list of test
// scaffolding - cannot hold, because suites create whole namespaces at run
// time: `.qcompletetest` and `.qmethodsonly` are fixture workers built
// inside assertions, and `.qpipe.job.nt_k`/`.qpipe.job.nt_l` are streaming jobs
// registered by a test. Each new one would have to be remembered, and until
// it was, whichever suite ran first decided the answer.
//
// Worker instances are appended because no file declares them: `.qetl.job.bounded.define`
// stamps `.qpipe.job.<name>` from the registered name (#227).
.qt.support.tree_namespaces:{[]
    decls:raze {[f]
        src:read0 hsym `$f;
        3_/:src where src like "\\d .*"} each .qt.support.q_files["src"];
    ns:`$decls where 1<count each decls;
    ns:ns,`$".qpipe.job.",/:string .qt.support.etl_declaration_names["src/etl/workers"];
    asc distinct ns}


/ Every log line `f` writes, as (level;id;text;fields) with the scoped context
/ merged in as the real .qetl.log.line merges it - with TRACE switched on for
/ the call when `trace` is 1b. The real line function and the trace switch
/ are put back however `f` ends, thrown or not: a recorder left installed
/ swallows every log line of every suite after it. An error `f` throws is
/ rethrown once they are back, never swallowed: a test that meant to drive a
/ call must not pass on the lines logged before that call broke (#3028). A
/ test that expects the error catches it inside `f`.
/ @param trace 1b to switch TRACE on for the call
/ @param f a niladic function
/ @return the lines, in order
.qt.support.captured_log:{[trace;f]
    keep:.qetl.log.line; was:.qetl.log.trace_enabled;
    if[trace; .qetl.log.trace 1b];
    `.qt.support.lines set ();
    .qetl.log.line:{[level;id;text;fields] .qt.support.lines,:enlist (level;id;text;.qetl.log.with_scope fields)};
    r:@[{[g;unused_u] g[::]; (1b;::)}[f];::;{[e] (0b;e)}];
    .qetl.log.line:keep; .qetl.log.trace was;
    if[not first r; 'last r];
    .qt.support.lines}

/ ------------------------------------------------- KEYED-TABLE REGISTRIES
/ .
/ .qetl.transform.registry, .qetl.source.sources, .qetl.job.bounded.worker_cfg
/ and .qetl.dag.jobs are keyed tables keyed on `name` (#512), as
/ .qf.exec.methods is. A test that swaps a row in or out cannot use the
/ dictionary idioms it once did - `k _ reg`, `reg[k]:row`, `reg[k;col]:v` all
/ throw on a keyed table - so it goes through these, which keep the registry
/ declared rather than rebuilding it.

/ Drop rows from a registry by name; a name it does not hold is ignored.
/ @param reg the registry's global name, e.g. `.qetl.source.sources
/ @param names the names to drop
.qt.support.drop_rows:{[reg;names] ![reg;enlist (in;`name;enlist (),names);0b;`symbol$()];}

/ Store `row` under `name`, replacing any row already there.
/ @param reg the registry's global name
/ @param name the key
/ @param row the row, as the registry's def returns it
.qt.support.put_row:{[reg;name;row] reg upsert (enlist[`name]!enlist name),row;}

/ Set one field of one row, leaving the rest of the row as it was.
/ @param reg the registry's global name
/ @param name the key of a row the registry holds
/ @param col the column
/ @param v the value
.qt.support.set_field:{[reg;name;col;v] .qt.support.put_row[reg;name;@[(get reg) name;col;:;v]]}

/ ------------------------------------------------------ TorQ PROCESS NAME
/ .
/ Run f as if hosted by a TorQ process named p - or, with p null, as plain q
/ with no TorQ name at all - then put .proc back as it was, absent included.
/ .qetl.run.proc_name is src/'s one read of it (#619), so this is how a test
/ shows a behaviour in both hosts.
/ @param p the process name, or ` for no TorQ
/ @param f a niladic function
/ @return f's result, or (`threw;error)
.qt.support.with_procname:{[p;f]
    had:@[{`procname in key x};`.proc;0b];
    old:$[had; .proc.procname; `];
    $[null p; if[had; ![`.proc;();0b;enlist `procname]]; `.proc.procname set p];
    r:@[f;::;{(`threw;x)}];
    $[had; `.proc.procname set old; @[{![`.proc;();0b;enlist `procname]};::;::]];
    r}

// ------------------------------------------------- STREAM JOB REGISTRY
//
// A suite that defines streaming jobs (.qetl.job.stream.define and the
// horizon, rolling, bars and normalizer kinds built on it) writes the
// process-global registries, and .qt.qpipe.job_output_contracts and .qt.qetl.dag scan those live, so
// whichever suite ran first decided what they saw (#1375). The per-test
// isolation below deliberately leaves them alone - several suites define a job
// once and reuse it across cases - so a suite brackets its WHOLE namespace:
//   beforeNamespace_save_jobs:{[] .qt.support.save_stream_jobs[`.mytest]}
//   afterNamespace_restore_jobs:{[] .qt.support.restore_stream_jobs[`.mytest]}

// Every registry a stream job's definition writes is .qetl.job.stream.registries
// (src/etl/core/stream_registries.q): each job kind names its own where it
// declares it, so a new kind is bracketed without editing this file (#1386).

// Remember the stream registries, for the suite in namespace ns.
// @param ns the suite's namespace, e.g. `.qt.qetl.job.stream.horizons
// @return the registries saved
.qt.support.save_stream_jobs:{[ns]
    r:.qetl.job.stream.registries where {@[{get x; 1b};x;{[e] 0b}]} each .qetl.job.stream.registries;
    / each value enlisted: dicts that share keys would otherwise collapse into a table
    (` sv ns,`saved_stream_registries) set r!{enlist get x} each r;
    r}

// Put back the stream registries save_stream_jobs took: a job the suite
// defined is gone, and one it removed is back.
// @param ns the suite's namespace, as given to save_stream_jobs
// @return the registries restored
.qt.support.restore_stream_jobs:{[ns]
    s:get ` sv ns,`saved_stream_registries;
    {x set first y}'[key s;value s];
    key s}

// ------------------------------------------------------------ ISOLATION
//
// Every suite runs in ONE q process, so whatever a test changes outlives it
// unless something puts it back (#834). #801's test set
// UQF_LIVE_SOURCES_REQUIRED=1 and never cleared it, and every suite after it
// ran with live sources required. Each test restoring its own state by hand
// is a convention, and a convention is broken by the next test written.
//
// So the harness does it: .qunit.runTest - the vendored runner's per-test
// entry point, which runNsTests calls by name - is wrapped below to take a
// snapshot before each test and put it back after, whatever the test did and
// whether or not it threw. setUp/tearDown run inside the wrapper, so state a
// suite's setUp establishes is gone after each test as well.
//
// WHAT IS RESTORED:
//   environment   every variable the tree reads - the contract surface's env
//                 scan (docs/reference/surfaces/current/variables.csv) - and
//                 every one a test or the source sets with setenv. q cannot
//                 unset a variable, so one that was unset comes back as "",
//                 which getenv cannot tell apart.
//   the timer     \t, so a test that starts a timer cannot leave it firing
//                 into later suites.
//   root tables   one a test creates is dropped after it, so the next test
//                 meets the tree's own tables, not a fixture left behind.
//                 One that existed before the test is left alone: a test
//                 that changes a shared table restores it itself.
//   .qetl         the whole framework namespace: every registry (the stream
//                 jobs, the dag, the sources, the bounded workers' config and
//                 state), every switch, every function a test replaced, and
//                 no name a test added (#3156). Tests used to put these back
//                 by hand - `saved:x; ...; x:saved` - and a test that threw
//                 between the two never reached the second line, so the
//                 change leaked into every later suite. Taken whole, by
//                 reference: q copies a dictionary only when it is written
//                 while shared, so the snapshot costs microseconds, and the
//                 restore writes only when the namespace differs.
//   guarded       the GUARDED SWITCHES below, which are under .qetl but are
//                 not put back quietly: a test that leaves one changed is
//                 failed by name, and the switch is put back through its
//                 setter (which keeps TorQ's .lg.outmap in step).

// Private: the names in `files`' `setenv[`NAME;...]` calls.
// @private
.qt.support.setenv_names:{[files]
    lines:raze {read0 hsym `$x} each files;
    / `[[]`: a bare `[` opens a character class in ss's pattern, as in like's
    at:ss[;"setenv[[]`"] each lines;
    names:raze {[l;i] {`$(x?";")#x} each 8_/:i _\: l}'[lines;at];
    names where {all x in .Q.an} each string names}

// The environment variables a test may change, read once at load.
.qt.support.env_names:{[]
    / untrapped: a harness that could not read it would isolate less, silently
    surface:exec name from (enlist "S";enlist ",") 0: `:docs/reference/surfaces/current/variables.csv;
    asc distinct surface,.qt.support.setenv_names .qt.support.q_files["tests/q"],.qt.support.q_files["src"]}[]

// The namespaces put back whole after each test - see ISOLATION above. Only
// the framework's: the quant modules hold no state a test changes.
.qt.support.isolated_namespaces:enlist `.qetl

// The seed the runner set before loading this file (`\S` in run_tests.q), read once: every
// suite starts from it (isolated_run_ns_tests), so a suite draws the same numbers in a
// `-files` run as in the whole run, whichever suites ran before it (#3270).
.qt.support.seed:@[get;`.qt.support.seed;{[e] system"S"}];

// What the harness restores after each test: the environment, the timer,
// which root tables exist, the isolated namespaces, the guarded switches, and
// the seed, display precision and console size a test may set (#3270).
.qt.support.snapshot:{[]
    `env`timer`tables`namespaces`switches`seed`precision`console!(.qt.support.env_names!getenv each .qt.support.env_names;
        system"t";tables `.;
        / behind (::): namespaces share keys, so a list of them alone collapses into a table
        (::),get each .qt.support.isolated_namespaces;
        .qt.support.switches[];system"S";system"P";system"c")}

// Put back the variables `env` held: only what changed is written.
// @param env a dictionary of variable names to values, as snapshot takes it
.qt.support.restore_env:{[env]
    now:getenv each key env;
    changed:where not env~'now;
    if[count changed; setenv'[changed;env changed]];
    }

// Put back what `snapshot` took: only what changed is written.
// @param s a snapshot
.qt.support.restore:{[s]
    .qt.support.restore_env s`env;
    if[not (s`timer)=system"t"; system"t ",string s`timer];
    made:(tables `.) except s`tables;
    if[count made; ![`.;();0b;made]];
    {[n;v] if[not v~get n; n set v]}'[.qt.support.isolated_namespaces;1_s`namespaces];
    if[not (s`seed)~system"S"; system"S ",string s`seed];
    if[not (s`precision)~system"P"; system"P ",string s`precision];
    if[not (s`console)~system"c"; system"c "," " sv string s`console];
    }

// The runner's own runTest, kept once: loading this file twice must not wrap
// the wrapper, which would then call itself.
if[not `run_test_unisolated in key `.qt.support; .qt.support.run_test_unisolated:.qunit.runTest];

// Private: one test, isolated - see ISOLATION above.
// @private
// A test that leaves a guarded switch changed fails by name, after its own
// assertions: the switch is put back either way. A test that passes having
// made no assertion fails too (#3193): an assertion given too few arguments is
// a projection that never runs, so a test whose every assertion was
// under-applied passed while checking nothing. The count is the outer test's
// again afterwards, so a test that runs a suite inside itself keeps its own.
.qt.support.isolated_run_test:{[fn]
    s:.qt.support.snapshot[];
    outer:.qt.support.assertions;
    .qt.support.set_assertions 0;
    r:@[.qt.support.run_test_unisolated;fn;{[s;outer;e] .qt.support.set_assertions outer; .qt.support.switches_left s`switches; .qt.support.restore s; 'e}[s;outer]];
    made:.qt.support.assertions;
    .qt.support.set_assertions outer;
    left:.qt.support.switches_left s`switches;
    .qt.support.restore s;
    if[count left; r:.qt.support.switches_test_failure[r;left]];
    if[(99h=type r) and (0=made) and `pass~r`status; r:.qt.support.no_assertion_failure r];
    r}

// Private: a passing test's result, failed because it made no assertion.
// @private
// @param r the result .qunit.runTest returned
// @return r, failed, its message saying why
.qt.support.no_assertion_failure:{[r]
    r[`status]:`fail;
    r[`msg]:"the test made no assertion, so it proves nothing - an assertion given too few arguments is a projection that never runs (#3193)";
    r}

.qunit.runTest:.qt.support.isolated_run_test;

// The runner's own hook runner, kept once, as runTest is.
.qt.support.run_hook_vendored:@[get;`.qt.support.run_hook_vendored;{[v;e] v}[.qunit.run]];

// Private: run one hook - setUp*, tearDown*, beforeNamespace* - its assertions not
// counted: a test whose setUp asserted and whose body asserted nothing passed the
// no-assertion gate (#3270). A hook's failing assertion still fails the test.
// @private
// @param f the hook's name
.qt.support.uncounted_run:{[f]
    n:.qt.support.assertions;
    r:@[.qt.support.run_hook_vendored;f;{[n;e] .qt.support.set_assertions n; 'e}[n]];
    .qt.support.set_assertions n;
    r}

.qunit.run:.qt.support.uncounted_run;

// ------------------------------------------------------ SUITE ISOLATION
//
// The per-test wrapper above does not reach a suite's beforeNamespace_* and
// afterNamespace_* hooks: the runner calls them from runNsTests, outside any
// runTest. A variable a suite set there - UQF_STATUS_DIR, most often -
// stayed set for every suite after it, and a suite could pass or fail on
// which ran before it (#1814, #1818). So runNsTests is wrapped as runTest is
// (discovery.q installs it, after defining the runNsTests it wraps): the
// environment (the same variables) and the working directory are taken
// before the suite's first hook and put back after its last, whether it
// passed, failed or threw. Tables and the timer are left to the per-test
// restore: what a suite's beforeNamespace builds for its tests is its own to
// tear down.
// .
// The isolated namespaces (.qetl) are put back after the suite as well
// (#3193). The per-test restore puts each test back to what the hooks left,
// which is right for the suite's own tests - but a fixture worker or source a
// beforeNamespace hook registered then outlived the suite, and every suite
// after it saw that registry.

// What the harness restores after each suite: the environment, the cwd and
// the isolated namespaces.
.qt.support.suite_snapshot:{[]
    `env`cwd`namespaces!(.qt.support.env_names!getenv each .qt.support.env_names;raze system"cd";
        (::),get each .qt.support.isolated_namespaces)}

// Put back what `suite_snapshot` took.
// @param s a suite snapshot
.qt.support.suite_restore:{[s]
    .qt.support.restore_env s`env;
    if[not (s`cwd)~raze system"cd"; system"cd ",s`cwd];
    {[n;v] if[not v~get n; n set v]}'[.qt.support.isolated_namespaces;1_s`namespaces];
    }

// ------------------------------------------------------- GUARDED SWITCHES
//
// Process-wide switches a suite must leave as it found them. Unlike the
// environment above, these are not quietly put back: a test that turns TRACE
// on and forgets it is a bug in that test, and restoring it silently would
// hide it. So each suite's switches are taken before its first hook and
// compared after its last; one that changed is put back through its setter
// AND the suite gets a failing row, by name, saying which switch it left and
// how (#3031). With TRACE on, a query logs a sent/returned pair instead of
// one line, so a leaked switch fails some LATER suite, in the whole-suite run
// only, and points at the wrong one. #3031 suspected exactly that and had no
// way to tell; this answers it in the run itself. Each TEST is held to the
// same rule by the per-test wrapper (#3156), so a test that leaves a switch
// changed fails under its own name; the suite check is left for its hooks.
// .
// The list is short on purpose: a global belongs here when leaving it changed
// changes what LATER suites observe. Global name -> its setter, which also
// keeps TorQ's .lg.outmap in step when it is loaded.
.qt.support.guarded_switches:`.qetl.log.trace_enabled`.qetl.log.debug_enabled`.qetl.log.queries_enabled!`.qetl.log.trace`.qetl.log.debug`.qetl.log.queries

// The guarded switches' values now; one not defined in this process is (::).
.qt.support.switches:{[] k!{@[get;x;{[e] (::)}]} each k:key .qt.support.guarded_switches}

// Private: which guarded switches differ from `was`, each put back through
// its setter. One that was not defined before is not judged.
// @private
// @param was what .qt.support.switches returned before the suite
// @return a table: switch, found (before), left (after)
.qt.support.switches_left:{[was]
    now:.qt.support.switches[];
    k:key was;
    k:k where (not (was k)~'now k) and not (::)~/:was k;
    {[was;nm] (get .qt.support.guarded_switches nm) was nm}[was] each k;
    ([] switch:k; found:was k; left:now k)}

// Private: the failing row a suite that left switches changed is reported by.
// @private
// @param ns the suite
// @param left what .qt.support.switches_left returned, not empty
// @return a one-row results table, as runNsTests returns
.qt.support.switches_failure:{[ns;left]
    what:"; " sv {[s;f;n] string[s]," ",(-3!n)," (found ",(-3!f),")"}'[left`switch;left`found;left`left];
    ([] status:enlist `fail; name:enlist `$string[ns],".leaves_switches_as_found";
        msg:enlist "suite ",string[ns]," left ",what,": a test or hook in it changed the switch and did not put it back - save it and restore it (#3031)";
        namespace:enlist ns)}

// Private: a test's result, failed for the switches it left changed.
// @private
// @param r the result .qunit.runTest returned
// @param left what .qt.support.switches_left returned, not empty
// @return r, failed, its message naming each switch
.qt.support.switches_test_failure:{[r;left]
    what:"; " sv {[s;f;n] string[s]," ",(-3!n)," (found ",(-3!f),")"}'[left`switch;left`found;left`left];
    m:"left ",what,": the test changed the switch and did not put it back - save it and restore it (#3031)";
    if[`pass~r`status; r[`status]:`fail];
    r[`msg]:$[10h=type r`msg; m,$[count r`msg; "; ",r`msg; ""]; m];
    r}

// Private: one suite, isolated - see SUITE ISOLATION and GUARDED SWITCHES above.
// @private
.qt.support.isolated_run_ns_tests:{[ns]
    system"S ",string .qt.support.seed;
    s:.qt.support.suite_snapshot[];
    w:.qt.support.switches[];
    / switches judged first: the suite restore puts .qetl back whole, the switches with it
    r:@[.qt.support.run_ns_tests;ns;{[s;w;e] .qt.support.switches_left w; .qt.support.suite_restore s; 'e}[s;w]];
    left:.qt.support.switches_left w;
    .qt.support.suite_restore s;
    if[not count left; :r];
    f:.qt.support.switches_failure[ns;left];
    $[98h=type r; r uj f; f]}

// The run spec a worker with no credential stores once `init` has it: the
// same, under the release tagged as the fixture's (#1082).
// @param s a run spec - source_version, range_from, range_to
// @return s, its source_version tagged
.qt.support.fixture_spec:{[s] @[s;`source_version;.qetl.source.fixture_version]}

// The suites run bounded workers on their sources' fixtures, which a run must
// now ask for (#1082). Set once, before any test, so it is the baseline every
// test is restored to; a test of the refusal clears it for itself.
setenv[`UQF_FIXTURE_WRITES;enlist "1"];

// Which namespaces are suites, and the layout rules that keep a renamed suite
// from silently ceasing to run.
system "l tests/lib/discovery.q";

// A defined bounded worker's configuration, shaped as the declaration that
// would define it again: the dataset it fills is `outputs`, a list of one
// (#2102). The stored configuration keeps the dataset as `dataset`, derived;
// a test that re-defines a worker from it with one field changed starts here.
.qt.support.declaration:{[worker]
    cfg:.qetl.job.bounded.def worker;
    (enlist[`outputs]!enlist enlist cfg`dataset),`dataset _ cfg};
