/ test_docstring_examples.q - execute the @eg assertions in the qDoc blocks
/ (.qt.man.examples).
/ .
/ The other half of the executable-examples work. There are 116 `@eg`
/ lines under src/ carrying a `->`
/ expected value, and until this file NOTHING RAN ANY OF THEM. They are an
/ assertion suite with no runner: 116 claims about what this library returns,
/ every one of which goes stale the moment a formula or a return shape
/ changes, with a green test suite the whole way.
/ .
/ The first run found 21 wrong, in four distinct kinds - and the kinds matter
/ more than the count, because three of them were invisible to a reader:
/ .
/   1. ELEVEN in microstructure.q documented an atom where the function
/      returns a ONE-ELEMENT VECTOR. Each is vectorised over rows and the
/      example passes one row. The shape is part of the contract - a caller
/      doing `first` or arithmetic on it needs to know - so these now
/      document q's own display, `,1.1001`.
/   2. THREE overstated precision: implied_foreign_rate returns 0.01999995,
/      not 0.02, and bisect_vol 0.09999999, not 0.1. The residuals are
/      properties of the inputs' rounding and of the bisection's stop, which is
/      worth knowing rather than rounding away.
/   3. FIVE were notation or TYPE errors - `(`EURJPY;165;165.052)` documents
/      a long where the function returns a float.
/   4. ONE was genuinely unverifiable: .qetl.cfg.explain[`backfill_from] claimed
/      (`env;"2026.09.01"), but nothing sets UQF_BACKFILL_FROM and an example
/      whose value depends on the caller's environment cannot be checked at
/      all. It now documents `dry_run`, the key production actually reads.
/ .
/ WHAT THIS ASSERTS. Two invariants, of which the second is newer:
/ .
/   ZERO MISMATCHES - no documented value may be wrong.
/   ZERO ERRORS     - no documented expression may fail to run.
/ .
/ The second used to be tolerated. Sixteen examples needed a `tape`, `quotes`,
/ `requests` or `b` that only a caller's session had, and the objection to
/ binding them was real: inventing a fixture for each would be a second,
/ unreviewed copy of the data the real tests use. That is answered by not
/ inventing any - every fixture below is a builder another suite already owns.
/ .
/ Running the sixteen found what tolerating them had hidden: signed_trade_flow
/ documented -1000000f where the registered tape gives -500000f;
/ unrealized_pnl documented 6000 where it returns 6000f; `b` named three
/ different books in one file; `requests` named two different shapes in
/ another; and one example priced a currency pair no fixture in this tree
/ carries. Of 116 assertions, 105 were then executed and compared.
/ .
/ The examples stating NO value are run too now, by tests/q/run_examples.q in
/ a separate process - see that file for why it cannot be a test here.
/ .
/ The remaining 11 state PROSE rather than a value ("one overall count-mode
/ ratio"). They are counted as prose rather than quietly passed, so a value
/ that stops parsing cannot hide among them.


/ --- fixtures for the examples that need one -----------------------------

/ The status directory the examples read, emptied by bind_fixtures. This
/ process's own, so a q-unit run and a run_examples.q run side by side never
/ empty each other's.
.qt.man.examples.status_dir:first system"mktemp -d"

/ Twelve @eg lines reference a `tape`, `quotes`, `requests` or `b` that only
/ exists in a caller's session. They were reported as `error` and tolerated,
/ because - as this file used to say - inventing a fixture for each would be
/ "a second, unreviewed copy of the data the real tests use".
/ .
/ That objection is answered by not inventing any. Every binding below
/ REUSES a builder that already exists in another suite, so there is exactly
/ one definition of each shape and it is the one the real tests exercise. The
/ test files load before this one (see tests/run_tests.q), so their
/ namespaces are already in scope.
/ .
/ Bound as ROOT globals because that is where `value` resolves a bare name
/ from - the @eg text says `tape`, not `.qt.qpipe.event_tape.tape`, and it has to keep
/ saying that, since an @eg a reader cannot paste is worse documentation
/ than one that goes unchecked.
.qt.man.examples.bind_fixtures:{[]
    / An EMPTY status directory, as a fresh process has. Examples such as
    / .qetl.run.migration_plan[] document what they return before any run has
    / been recorded, and they read wherever UQF_STATUS_DIR points. Other
    / suites point it at build/test-status in their beforeNamespace hooks,
    / which run outside the harness's per-test restore, and leave an etl_runs
    / ledger there. Inherited, that made these tests pass only when this suite
    / ran first, and fail in reverse order (#1814). The harness puts the
    / variable back after each test, so this setting does not leak out either.
    setenv[`UQF_STATUS_DIR;.qt.man.examples.status_dir];
    system"rm -rf ",.qt.man.examples.status_dir;
    system"mkdir -p ",.qt.man.examples.status_dir;
    / Two shapes, two names. The hit family needs a `hit` column and the
    / reject family a `reject` one; each already has a builder, and the docs
    / now name whichever they require rather than calling both `requests`.
    `requests set .qt.qf.exec.execution.mk_hit_ratio_requests[::];
    `reject_requests set .qt.qf.exec.execution.mk_requests[];
    / Wide enough to contain both builders' timestamps. A window that
    / excluded one would make its examples report on an empty selection -
    / which is not an error, and so would be tolerated rather than seen.
    `range_from set 2026.01.01D00:00:00.000000000;
    `range_to set 2026.12.31D00:00:00.000000000;
    / The REGISTERED demo_events fixture, not a tape invented here. The
    / microstructure @eg values were written against this one - binding
    / anything else would make the gate report the fixture's disagreement
    / with the docs as though the docs were wrong.
    `tape set .qpipe.source.demo_events.fixture[];
    `quotes set .qt.qf.px.forwards.mk_ts_quotes_table[::];
    `trade_time set exec first time from `quotes;
    / `b` appeared in five positions.q examples meaning THREE different
    / books, each defined only in a parenthetical gloss. The three that
    / assert a value now build their own book inline, so this binding serves
    / only the two that assert nothing - a book with one open position.
    `b set .qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;600000;1.1000;1];

    / Every binding below serves an @eg with no `->` - one that claims no
    / value, and so was never run by anything until tests/q/run_examples.q.
    / Same rule as above: each comes from a builder the owning suite already
    / uses, or from the source's own declaration. None is invented here.
    `markout_trades set .qt.qf.exec.execution.mk_markout_trades[];
    `mid_quotes set .qt.qf.exec.execution.mk_mid_quotes[];
    `fill_orders set .qt.qf.exec.execution.mk_fill_orders[];
    `trades set .qt.qf.port.positions.mk_trades[];
    / `value `trades`, not `trades`: inside the old `\d` block of this suite a bare name resolved
    / to .qt.man.examples.trades, which does not exist. Every read of a root binding
    / below goes through `value` for the same reason.
    `broker_book set .qf.port.apply_fills[.qf.port.empty_book[];value `trades];
    books:.qt.qf.px.forwards.mk_books[];
    `eurusd_book set books`eurusd;
    `usdjpy_book set books`usdjpy;
    `jpychf_book set books`jpychf;
    `t0 set min exec time from `quotes;
    `t1 set max exec time from `quotes;
    `tbl set .qt.qf.mkt.book.wide_book_table[::];
    `prefix_targets set .qt.qf.mkt.book.level_prefix_targets;
    .qt.qf.util.metatables.setUp[::];
    `trade set .qt.qf.util.metatables.source;
    `spec set .qf.util.definition[`trade;`date;enlist `sym;()!()];
    `stored set .qf.util.collect[value `spec;2026.09.01 2026.09.02];
    `bound}

/ Private: files to scan. `find` rather than a hardcoded list - a new module
/ is covered the day it is added, not the day someone remembers.
/ .
/ scripts/ as well as src/. Its examples document the pipeline helpers every
/ TorQ process uses, and scanning src/ alone left thirteen of them unseen -
/ including four, added this same month, that named functions which did not
/ exist.
.qt.man.examples.sources:{[] system"find src scripts -name '*.q' | sort"}

/ Private: is this line an @eg TAG, rather than prose that mentions one?
/ .
/ The first version matched "*@eg*" anywhere, and so read a sentence in
/ data.q - "...while their own @eg named `pqModule`." - as an example whose
/ code was "named `pqModule`.", which of course threw.
.qt.man.examples.is_tag:{[l] (trim l) like "/ @eg *"}

/ Private: does this line continue the example above it?
/ .
/ A continuation is a comment indented by two or more spaces. Examples run
/ across lines - a status write with a spec and a progress dictionary, a log
/ call with its fields - and reading the tag line alone cut each of them off
/ mid-bracket, so they failed to parse and were reported as broken examples
/ when they were only half-read ones.
.qt.man.examples.is_continuation:{[l]
    t:trim l;
    $[3>count t; 0b; ("/"=t 0) and ("  "~t 1 2) and 0<count trim 1_t]}

/ Private: (file;line;expr;expected) for every @eg. `expected` is "" when the
/ example states no value.
.qt.man.examples.extract:{[f]
    ls:read0 hsym `$f;
    {[f;ls;i]
        n:count ls; j:i+1; parts:enlist 5_trim ls i;
        while[(j<n) and .qt.man.examples.is_continuation ls j; parts,:enlist trim 1_trim ls j; j+:1];
        txt:trim " " sv parts;
        p:first ss[txt;"->"];
        (f;i+1;trim $[null p; txt; p#txt];$[null p; ""; trim (p+2)_txt])
      }[f;ls] each where .qt.man.examples.is_tag each ls}

/ Every documented example, whether or not it states a value.
.qt.man.examples.examples:{[] raze .qt.man.examples.extract each .qt.man.examples.sources[]}

/ The examples that state a value, which this suite compares.
.qt.man.examples.assertions:{[] e:.qt.man.examples.examples[]; e where 0<count each e[;3]}

/ Examples that cannot run in a test process, and why.
/ .
/ A short list on purpose, and every entry is policed from both sides by
/ tests/q/run_examples.q: an entry whose example has gone is stale, and an
/ entry whose example now RUNS no longer needs its excuse. So nothing lands
/ here to make a failure go away - only something that needs a live
/ tickerplant, a TorQ process, a licensed driver or downloaded market data,
/ none of which a test process has.
.qt.man.examples.needs_live:([] expr:(
        ".qtorq.publish[h;`crypto_markout;out]";
        ".qtorq.publish[h;`trades;`sym`side`price`size`pip_factor!(`EURUSD;1;1.085;1e6;10000)]";
        ".qtorq.publish[h;`trades;(enlist `EURUSD;enlist 1;enlist 1.085;enlist 1e6;enlist 10000)]";
        ".qtorq.safe_timer[`crypto_markout;0D00:00:01.000;`.qproc.stream.tick;\"Run the markout streaming job\"]";
        ".qtorq.reload_hdb[]";
        ".qtorq.reload_hdb_held `:/tmp/uqf_eg_claims/hdb";
        ".qtorq.compress.plan[`:/data/hdb;`:/data/config/compressionconfig.csv;365]";
        ".qtorq.compress.apply[`:/data/hdb;`:/data/config/compressionconfig.csv;365]";
        ".qtorq.compress.run[`:/data/hdb;`:/data/config/compressionconfig.csv;365]";
        ".qtorq.compress.files `:/data/hdb";
        ".qtorq.compress.report[`:/data/hdb;.sort.params;10]";
        ".qtorq.compress.apply_plan select from .qtorq.compress.plan[`:/data/hdb;`:/data/config/compressionconfig.csv;0W] where partition=2026.11.02";
        ".qetl.io.odbc.window_query[h;`deals;`deal_time;`deal_id`rate;from_ts;to_ts]";
        ".qdata.getBySymbolDate[`AAPL;2026.02.25]";
        ".qpipe.job.alert_sink.post[`$\":http://localhost:9/hook\";\"{}\"]";
        ".qetl.webhook.post[\"http://localhost:9/hook\";\"{}\"]";
        ".qetl.webhook.exchange[\"http://localhost:9/hook\";\"{}\"]";
        ".qetl.verify.require_isolated[]";
        ".qetl.verify.in_sandbox[{[x] x+1};enlist 1]";
        ".qetl.verify.check_cursor[`demo_deals_feed]`status";
        ".qetl.verify.check_publish_recovery[`demo_deals_feed]`status";
        ".qetl.verify.check_retries[`demo_deals_backfill;2026.09.11D00:00:00.000000000;2026.09.12D00:00:00.000000000]`status";
        ".qetl.verify.check_conflict[`demo_deals_backfill;.qpipe.source.demo_deals.fixture[];2026.09.11D00:00:00.000000000;2026.09.16D00:00:00.000000000]`status";
        ".qetl.verify.check_coverage[`demo_deals_backfill;2026.09.11D00:00:00.000000000;2026.09.14D00:00:00.000000000;3]`status";
        ".qetl.mapped.newest[`order`market!(`sym`venue`source_time;`crypto)]";
        ".qetl.mapped.newest_stamp[`executions;`source_time]";
        ".odbc.bind[]";
        ".odbc.open \"DRIVER=DuckDB;Database=:memory:\"";
        ".odbc.close h";
        ".odbc.eval[h; \"select 1 as a\"]";
        ".odbc.tables h";
        "count .qetl.mapped.last_tops[`order`before`read_from!(`sym`venue`source_time;2026.09.17D00:00:00;2026.09.10D00:00:00)]");
    reason:(
        "sends .u.upd over a tickerplant handle";
        "sends .u.upd over a tickerplant handle";
        "sends .u.upd over a tickerplant handle";
        "registers a TorQ timer, which needs .timer and .proc from a TorQ process";
        "finds the HDB through TorQ discovery, which needs .servers from a TorQ process";
        "finds the HDB through TorQ discovery, which needs .servers from a TorQ process";
        "runs TorQ's .cmp (showcomp), which a test process loads only inside the .qtorq.compress suite";
        "runs TorQ's .cmp (compressmaxage) over a real HDB, which a test process loads only inside the .qtorq.compress suite";
        "runs TorQ's .cmp over a real HDB, then asks the running hdbs to reload through .servers";
        "walks a real HDB with TorQ's .cmp.hdbstructure, which a test process loads only inside the .qtorq.compress suite";
        "reads a real HDB through TorQ's .cmp and .sort.params (sort.csv, as .sort.getsortcsv loads it), which a test process does not load";
        "runs TorQ's .cmp (compressfromtable) over a real HDB's plan rows, which a test process loads only inside the .qtorq.compress suite";
        "opens an ODBC connection, which needs a licensed driver this tree does not require";
        "opens a Databento parquet file, which exists only where that data has been downloaded";
        "POSTs to a webhook, which needs an HTTP endpoint listening (#947)";
        "POSTs to a webhook, which needs an HTTP endpoint listening (#987)";
        "POSTs to a webhook, which needs an HTTP endpoint listening (#987, #3103)";
        "refuses outside a throwaway q, and this runner holds a coverage ledger; `uqs job check` runs it in its own q (#1851)";
        "refuses outside a throwaway q, and this runner holds a coverage ledger; `uqs job check` runs it in its own q (#1851)";
        "refuses outside a throwaway q, and this runner holds a coverage ledger; `uqs job check` runs it in its own q (#1851)";
        "refuses outside a throwaway q, and this runner holds a coverage ledger; `uqs job check` runs it in its own q (#1851)";
        "refuses outside a throwaway q, and this runner holds a coverage ledger; `uqs job check` runs it in its own q (#1851)";
        "refuses outside a throwaway q, and this runner holds a coverage ledger; `uqs job check` runs it in its own q (#1851)";
        "refuses outside a throwaway q, and this runner holds a coverage ledger; `uqs job check` runs it in its own q (#1851)";
        "reads the newest partition of the global market_data, which exists only in a process that has loaded an HDB (#2288)";
        "reads the partitions of the global executions table, which exists only in a process that has loaded an HDB (#3102)";
        "binds KX's odbc.so, which exists only where the ODBC client is installed (#2508)";
        "opens an ODBC connection, which needs odbc.so and a driver this tree does not require";
        "closes a handle that .odbc.open returned, which needs odbc.so and a driver";
        "runs SQL on a handle that .odbc.open returned, which needs odbc.so and a driver";
        "lists tables on a handle that .odbc.open returned, which needs odbc.so and a driver";
        "reads the partitions of the global market_data, which exists only in a process that has loaded an HDB (#2460)"))

/ Private: drop a trailing prose gloss - "1.016667 (2024 is a leap year)".
/ Both forms are tried by classify below rather than only the stripped one,
/ because a legitimate value can itself end in a parenthesis and stripping
/ it turned ccy_legs' documented table into a truncated fragment.
.qt.man.examples.strip_gloss:{[s] i:ss[s;" ("]; $[(0<count i) and ")"=last s; trim (first i)#s; s]}

/ Private: does this expected text describe what the expression returns?
/ .
/ DISPLAY comparison first, because the docs were written from what q shows
/ you: a float's documented digits are q's 7-significant-figure rendering,
/ so comparing parsed doubles with ~ calls 1.016667 wrong against the very
/ value it was copied from. Value comparison second, so `-0.00005` still
/ matches -5e-05 and a general-list spelling of a vector still matches.
.qt.man.examples.matches:{[actual;txt]
    shown:-3! actual;
    if[shown~txt; :1b];
    ev:.qt.man.examples.parse txt;
    $[ev 0; actual~ev 1; 0b]}

/ Private: (1b;value) for expected text that is a q value, else (0b;error).
/ A leading comma is how q DISPLAYS a one-item list - `,2026.10.09D10:00:00` -
/ and is not something `value` parses, so such an expectation was scored as
/ prose and never checked: a wrong date there passed (#3193). It is the item,
/ enlisted.
.qt.man.examples.parse:{[txt]
    ev:@[{(1b;value x)};txt;{(0b;x)}];
    if[(not ev 0) and (1<count txt) and ","=first txt; ev:@[{(1b;enlist value x)};1_txt;{(0b;x)}]];
    ev}

/ Private: "" when `expr` refuses as `-> throws` documents, else why not. An
/ error that is a name the example itself calls and that does not resolve - a
/ misspelled or renamed function - proves no refusal (the assertError trap).
/ Only a name in the example's own parse tree counts: 'length, 'type or a
/ one-word custom refusal is not a name the example references.
.qt.man.examples.refusal:{[expr]
    ran:@[{value x; (1b;"")};expr;{(0b;x)}];
    if[ran 0; :"documented to throw, but ran without error"];
    e:ran 1;
    names:{$[0h=type x; raze .z.s each x; -11h=type x; enlist x; ()]} @[parse;expr;()];
    undefined:((`$e) in names) and not @[{value x; 1b};`$e;0b];
    $[undefined; "documented to throw, but only named something undefined: ",e; ""]}

/ Private: `pass, `mismatch, `prose or `error for one assertion.
.qt.man.examples.classify:{[r]
    / `-> throws` documents a refusal, which passes only by refusing. Without
    / this the text "throws" was scored as prose, so an example documenting
    / a guard went on passing after the guard itself was deleted.
    if[(r 3) like "throws*"; :$[count .qt.man.examples.refusal r 2; `mismatch; `pass]];
    ev:@[{(1b;value x)};r 2;{(0b;x)}];
    if[not ev 0; :`error];
    forms:distinct (r 3; .qt.man.examples.strip_gloss[r 3]);
    if[any .qt.man.examples.matches[ev 1] each forms; :`pass];
    / Not a value at all: neither form parses, so this is prose after the
    / arrow rather than a claim that can be checked.
    parses:{[t] first .qt.man.examples.parse t} each forms;
    $[any parses; `mismatch; `prose]}

.qt.man.examples.results:{[] .qt.man.examples.bind_fixtures[]; .qt.man.examples.classify each .qt.man.examples.assertions[]}

/ --- the gate -----------------------------------------------------------

.qt.man.examples.test_no_documented_example_is_wrong:{[t]
    .qt.man.examples.bind_fixtures[];
    rows:.qt.man.examples.assertions[];
    st:.qt.man.examples.classify each rows;
    bad:rows where st=`mismatch;
    .qunit.assertEquals[count bad;0;
        "every @eg that states a value states the value the code returns"]};

.qt.man.examples.test_a_one_item_list_as_q_displays_it_is_checked_not_prose:{[t]
    e:"(.qetl.job.stream.bars.assign[0D00:01;`t;([] t:enlist 2026.10.09D10:00:59)])`bar_start";
    .qunit.assertEquals[.qt.man.examples.classify ("f";1;e;",2026.10.09D10:00:00");`pass;"the documented value, as q shows a one-item list"];
    .qunit.assertEquals[.qt.man.examples.classify ("f";1;e;",1999.01.01D00:00:00");`mismatch;"a wrong one is a mismatch, not prose (#3193)"]};

.qt.man.examples.test_the_wrong_ones_are_named_not_merely_counted:{[t]
    / If this ever fails, the message has to say WHICH example - a count
    / leaves the reader grepping 113 lines across sixteen files.
    .qt.man.examples.bind_fixtures[];
    rows:.qt.man.examples.assertions[];
    st:.qt.man.examples.classify each rows;
    bad:rows where st=`mismatch;
    .qunit.assertEquals[{x[0],":",string x[1]} each bad;();
        "a failing example is reported by file and line"]};

.qt.man.examples.test_every_documented_example_can_actually_be_run:{[t]
    / The gap this closes. Sixteen examples were reported as `error and
    / TOLERATED, because each needed a `tape`, `quotes`, `requests` or `b`
    / that only a caller's session had - a sixth of the documented assertions
    / free to drift with nothing watching. Every one of those fixtures now
    / comes from a builder another suite already owns, so an example that
    / still throws is a defect in the EXAMPLE: it names a fixture nothing
    / provides, a currency pair the fixtures do not carry, or a column its
    / own @throws says it requires. Each was one of those three.
    .qt.man.examples.bind_fixtures[];
    rows:.qt.man.examples.assertions[];
    st:.qt.man.examples.classify each rows;
    bad:rows where st=`error;
    .qunit.assertEquals[{x[0],":",string x[1]} each bad;();
        "every @eg expression runs - a reader can paste it and get an answer"]};

.qt.man.examples.test_most_examples_are_actually_evaluated:{[t]
    / A floor, not an exact count: adding an example must not require editing
    / this test, but a change that made evaluation collapse wholesale - a
    / renamed namespace, a loader dropped from run_tests.q - would otherwise
    / leave this suite passing while checking almost nothing. The floor sits
    / well below the 105 that pass today.
    st:.qt.man.examples.results[];
    .qunit.assertTrue[95<=sum st=`pass;
        "the bulk of the documented examples are executed, not skipped"]};

.qt.man.examples.test_every_assertion_is_classified:{[t]
    / No silent fifth category.
    st:.qt.man.examples.results[];
    .qunit.assertEquals[count st where not st in `pass`mismatch`prose`error;0;
        "every @eg lands in exactly one of pass/mismatch/prose/error"]};

.qt.man.examples.test_assertions_are_found_at_all:{[t]
    / The mirror of the discovered-list trap: if `find` or the @eg convention
    / changed, every test above would pass over an empty list.
    .qunit.assertTrue[100<=count .qt.man.examples.assertions[];
        "the scan finds the documented examples rather than silently nothing"]};

/ --- the scanner itself --------------------------------------------------

/ The first version matched "*@eg*" anywhere on a line, so this sentence in
/ data.q - "...while their own @eg named `pqModule`." - became an example
/ whose code was "named `pqModule`.".
.qt.man.examples.test_prose_mentioning_eg_is_not_an_example:{[t]
    .qunit.assertEquals[.qt.man.examples.is_tag["/ while their own @eg named `pqModule`."];0b;"prose is not a tag"];
    .qunit.assertEquals[.qt.man.examples.is_tag["/ @eg .qf.px.fwd_cont[1.1;0.02;0.01;0.5]"];1b;"the tag is"]};

/ Reading the tag line alone cut multi-line examples off mid-bracket, so
/ they failed to parse and were reported as broken rather than half-read.
.qt.man.examples.test_a_multi_line_example_is_read_whole:{[t]
    f:"build/test-status/eg_probe.q";
    system"mkdir -p build/test-status";
    (hsym `$f) 0: ("/ @eg .qetl.log.info[`w;\"msg\";";"/        `a`b!(1;2)]";"/ @return nothing";"f:{[] 1}");
    r:first .qt.man.examples.extract f;
    .qunit.assertEquals[r 2;".qetl.log.info[`w;\"msg\"; `a`b!(1;2)]";"both lines, joined, and nothing after"]};

.qt.man.examples.test_a_tag_line_is_not_a_continuation:{[t]
    .qunit.assertEquals[.qt.man.examples.is_continuation["/ @return the total"];0b;"a following tag ends the example"];
    .qunit.assertEquals[.qt.man.examples.is_continuation["/ ."];0b;"a paragraph break ends it"];
    .qunit.assertEquals[.qt.man.examples.is_continuation["/   ready:x where mask;"];1b;"an indented comment continues it"]};

/ `-> throws` documents a refusal. It was scored as prose, so an example
/ documenting a guard went on passing after the guard was deleted.
.qt.man.examples.test_a_documented_throw_passes_only_by_throwing:{[t]
    .qunit.assertEquals[.qt.man.examples.classify[("f";1;"'\"boom\"";"throws")];`pass;"it threw, as documented"];
    .qunit.assertEquals[.qt.man.examples.classify[("f";1;"1+1";"throws")];`mismatch;"it did not, which is now a failure"]};

/ hunt1220: a misspelled function throws too - its undefined name - and passed.
.qt.man.examples.test_a_documented_throw_of_an_undefined_name_is_a_mismatch:{[t]
    .qunit.assertEquals[.qt.man.examples.classify[("f";1;".qetl.status.require_transition[`completed;`running]";"throws")];`pass;"the guard refuses"];
    .qunit.assertEquals[.qt.man.examples.classify[("f";1;".qetl.status.require_transitoin[`completed;`running]";"throws")];`mismatch;"a misspelled function is no refusal"];
    .qunit.assertEquals[.qt.man.examples.classify[("f";1;"{x+y}[1 2;1 2 3]";"throws")];`pass;"a primitive's 'length is a refusal"];
    .qunit.assertEquals[.qt.man.examples.classify[("f";1;"'`refused";"throws")];`pass;"a one-word custom refusal"];
    .qunit.assertEquals[.qt.man.examples.classify[("f";1;"{'`bad_input}[]";"throws")];`pass;"one signalled by a function"];
    .qunit.assertEquals[.qt.man.examples.classify[("f";1;"select a from ([] b:1)";"throws")];`pass;"a query's own error"]};

/ Every allowance has to name an example that exists - the full two-sided
/ check (listed but runs) needs a separate process, in run_examples.q.
.qt.man.examples.test_every_needs_live_entry_names_a_real_example:{[t]
    ex:.qt.man.examples.examples[][;2];
    .qunit.assertEquals[(.qt.man.examples.needs_live`expr) where not (.qt.man.examples.needs_live`expr) in ex;();
        "no allowance outlives the example it excused"]};

.qt.man.examples.test_the_checker_rejects_a_wrong_value:{[t]
    / A checker nobody has seen say no might be saying yes to everything.
    .qunit.assertEquals[.qt.man.examples.matches[42;"43"];0b;
        "a documented value that differs from the actual is not a match"]};

.qt.man.examples.test_the_checker_accepts_q_display_rounding:{[t]
    / The case that makes display comparison necessary: the full double is
    / not equal to its own 7-figure rendering, which is what the doc holds.
    .qunit.assertEquals[.qt.man.examples.matches[1%3;"0.3333333"];1b;
        "a float documented as q renders it is a match, not a rounding failure"]};

.qt.man.examples.test_the_checker_accepts_an_equivalent_spelling:{[t]
    .qunit.assertEquals[.qt.man.examples.matches[-5e-05;"-0.00005"];1b;
        "the same number written differently is still a match"]};
