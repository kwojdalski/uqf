// test_config_audit.q - the runtime configuration audit trail (.qt.qetl.cfg.audit).
//
// The thing under test is a DIFFERENCE ENGINE, so most of these assert
// state across two calls rather than the result of one: the property that
// matters is "reports a change exactly once", and a single call cannot
// show it.


/ #604: a change past the rendering's cut was invisible, because renderings
/ were compared. Values are compared now.
.qt.qetl.cfg.audit.test_a_change_to_a_long_dictionary_is_recorded:{[t]
    `.qt.qetl.cfg.audit.limits set `EURUSD`GBPUSD`USDJPY`AUDUSD`USDCAD`USDCHF`NZDUSD!7#1e6;
    .qetl.cfg.audit.watch[`cfgatest;`.qt.qetl.cfg.audit.limits];
    .qetl.cfg.audit.poll[`cfgatest;2026.09.19D12:00:00.0];
    .qt.qetl.cfg.audit.limits[`NZDUSD]:5e7;
    r:.qetl.cfg.audit.poll[`cfgatest;2026.09.19D12:01:00.0];
    .qunit.assertEquals[count r;1;"the NZDUSD edit is recorded"];
    .qunit.assertTrue[(first r`new) like "*50000000*";"and the new value shows it"]};

.qt.qetl.cfg.audit.test_an_atom_then_a_list_does_not_break_the_memory:{[t]
    / seen keeps generic values: an atom first must not type it.
    `.qt.qetl.cfg.audit.knob set 1f;
    .qetl.cfg.audit.watch[`cfgatest;`.qt.qetl.cfg.audit.knob];
    .qetl.cfg.audit.poll[`cfgatest;2026.09.19D12:00:00.0];
    `.qt.qetl.cfg.audit.knob set 1 2 3f;
    .qunit.assertEquals[count .qetl.cfg.audit.poll[`cfgatest;2026.09.19D12:01:00.0];1;"an atom changed to a list is recorded"]};


/ Two globals of this namespace's own to watch, so no test depends on a
/ real job's tunables staying the values they are today.
.qt.qetl.cfg.audit.a_number:42
.qt.qetl.cfg.audit.a_span:0D00:00:02

.qt.qetl.cfg.audit.beforeNamespace_load:{[]
    `.qt.qetl.cfg.audit.saved_watched set .qetl.cfg.audit.watched;
    `.qt.qetl.cfg.audit.saved_seen set .qetl.cfg.audit.seen;
    }

.qt.qetl.cfg.audit.afterNamespace_restore:{[]
    `.qetl.cfg.audit.watched set .qt.qetl.cfg.audit.saved_watched;
    `.qetl.cfg.audit.seen set .qt.qetl.cfg.audit.saved_seen;
    }

.qt.qetl.cfg.audit.reset:{[]
    `.qetl.cfg.audit.watched set (`symbol$())!();
    .qetl.cfg.audit.forget[];
    `.qt.qetl.cfg.audit.a_number set 42;
    `.qt.qetl.cfg.audit.a_span set 0D00:00:02;
    / unset, not re-set: one test asserts what happens when a watched name
    / APPEARS, which it cannot do twice if the previous run left it behind.
    if[`appears_later in key `.qt.qetl.cfg.audit; ![`.qt.qetl.cfg.audit;();0b;enlist `appears_later]];
    }

.qt.qetl.cfg.audit.t0:2026.09.19D12:00:00.000000000

/ --- registration ---------------------------------------------------------

.qt.qetl.cfg.audit.test_a_bare_name_is_refused:{[t]
    .qt.qetl.cfg.audit.reset[];
    / `notional` on its own resolves against whatever namespace is current
    / when the timer fires, which is not the one the author meant.
    .qunit.assertThrows[{.qetl.cfg.audit.watch[`j;x]};`a_number;
        "*fully qualified*";
        "an unqualified name would silently audit the wrong variable"]};

.qt.qetl.cfg.audit.test_registering_twice_does_not_duplicate:{[t]
    .qt.qetl.cfg.audit.reset[];
    .qetl.cfg.audit.watch[`j;`.qt.qetl.cfg.audit.a_number];
    .qetl.cfg.audit.watch[`j;`.qt.qetl.cfg.audit.a_number`.qt.qetl.cfg.audit.a_span];
    .qunit.assertEquals[asc .qetl.cfg.audit.watching[`j];
        asc `.qt.qetl.cfg.audit.a_number`.qt.qetl.cfg.audit.a_span;
        "re-registering adds the new name and keeps one copy of the old"]};

.qt.qetl.cfg.audit.test_an_owner_that_declares_nothing_watches_nothing:{[t]
    .qt.qetl.cfg.audit.reset[];
    .qunit.assertEquals[count .qetl.cfg.audit.watching[`never_registered];0;
        "and is not an error - most jobs have no tunables"]};

/ --- the difference engine ------------------------------------------------

.qt.qetl.cfg.audit.test_the_first_poll_records_the_starting_value:{[t]
    .qt.qetl.cfg.audit.reset[];
    .qetl.cfg.audit.watch[`j;`.qt.qetl.cfg.audit.a_number];
    r:first .qetl.cfg.audit.poll[`j;.qt.qetl.cfg.audit.t0];
    .qunit.assertEquals[r`new;"42";"the value the process started with"];
    .qunit.assertEquals[r`old;"";
        "with no previous value - a log that only records later edits cannot say what they were edits from"]};

.qt.qetl.cfg.audit.test_an_unchanged_value_is_not_reported_again:{[t]
    .qt.qetl.cfg.audit.reset[];
    .qetl.cfg.audit.watch[`j;`.qt.qetl.cfg.audit.a_number];
    .qetl.cfg.audit.poll[`j;.qt.qetl.cfg.audit.t0];
    .qunit.assertEquals[count .qetl.cfg.audit.poll[`j;.qt.qetl.cfg.audit.t0+0D00:00:05];0;
        "a timer that republished every tick would be a sampler, not an audit log"]};

.qt.qetl.cfg.audit.test_a_change_is_reported_once_with_both_values:{[t]
    .qt.qetl.cfg.audit.reset[];
    .qetl.cfg.audit.watch[`j;`.qt.qetl.cfg.audit.a_number];
    .qetl.cfg.audit.poll[`j;.qt.qetl.cfg.audit.t0];
    `.qt.qetl.cfg.audit.a_number set 99;
    r:first .qetl.cfg.audit.poll[`j;.qt.qetl.cfg.audit.t0+0D00:00:05];
    .qunit.assertEquals[r`old;"42";"what it was"];
    .qunit.assertEquals[r`new;"99";"and what it became"];
    .qunit.assertEquals[count .qetl.cfg.audit.poll[`j;.qt.qetl.cfg.audit.t0+0D00:00:10];0;
        "and not again on the next tick"]};

.qt.qetl.cfg.audit.test_a_non_float_type_survives_the_round_trip:{[t]
    .qt.qetl.cfg.audit.reset[];
    .qetl.cfg.audit.watch[`j;`.qt.qetl.cfg.audit.a_span];
    r:first .qetl.cfg.audit.poll[`j;.qt.qetl.cfg.audit.t0];
    .qunit.assertEquals[r`new;"0D00:00:02.000000000";
        "one column holds every config type, so values are rendered rather than cast"]};

.qt.qetl.cfg.audit.test_only_the_named_owner_is_polled:{[t]
    .qt.qetl.cfg.audit.reset[];
    .qetl.cfg.audit.watch[`mine;`.qt.qetl.cfg.audit.a_number];
    .qetl.cfg.audit.watch[`theirs;`.qt.qetl.cfg.audit.a_span];
    r:.qetl.cfg.audit.poll[`mine;.qt.qetl.cfg.audit.t0];
    .qunit.assertEquals[count r;1;"one owner's poll reports one owner's config"];
    .qunit.assertEquals[(first r)`name;`.qt.qetl.cfg.audit.a_number;
        "every job is loaded into every process, so polling all owners would report fourteen jobs this process is not running"]};

/ --- a name that is not there ---------------------------------------------

.qt.qetl.cfg.audit.test_an_undefined_name_is_recorded_rather_than_thrown:{[t]
    .qt.qetl.cfg.audit.reset[];
    .qetl.cfg.audit.watch[`j;`.qt.qetl.cfg.audit.nothing.is.here];
    r:first .qetl.cfg.audit.poll[`j;.qt.qetl.cfg.audit.t0];
    .qunit.assertEquals[r`new;"(undefined)";
        "a typo in a watch declaration must not take down the timer that carries it"]};

.qt.qetl.cfg.audit.test_a_name_that_appears_later_is_reported_as_a_change:{[t]
    .qt.qetl.cfg.audit.reset[];
    .qetl.cfg.audit.watch[`j;`.qt.qetl.cfg.audit.appears_later];
    .qetl.cfg.audit.poll[`j;.qt.qetl.cfg.audit.t0];
    `.qt.qetl.cfg.audit.appears_later set 7;
    r:first .qetl.cfg.audit.poll[`j;.qt.qetl.cfg.audit.t0+0D00:00:05];
    .qunit.assertEquals[r`old;"(undefined)";"it was not there"];
    / `enlist "7"`, not `"7"`: a single character is an ATOM in q and a
    / two-character one is a list, so the obvious literal here compares a
    / char against the one-element string render actually returns.
    .qunit.assertEquals[r`new;enlist "7";"and then it was"]};

.qt.qetl.cfg.audit.test_a_value_spelled_like_the_undefined_marker_is_still_a_change:{[t]
    / The marker was the symbol `undefined, so a name going from undefined to
    / `undefined recorded nothing, and a defined `undefined rendered as absent.
    .qt.qetl.cfg.audit.reset[];
    .qetl.cfg.audit.watch[`j;`.qt.qetl.cfg.audit.spelled_undefined];
    .qetl.cfg.audit.poll[`j;.qt.qetl.cfg.audit.t0];
    `.qt.qetl.cfg.audit.spelled_undefined set `undefined;
    r:.qetl.cfg.audit.poll[`j;.qt.qetl.cfg.audit.t0+0D00:00:05];
    .qunit.assertEquals[(count r;(first r)`old;(first r)`new);(1;"(undefined)";"`undefined");
        "absent, then holding the symbol - one change, told apart"]};

/ --- the publisher seam ---------------------------------------------------

/ WHY THIS ASSERTS A TYPE. The first version of the timer target was
/ `{[job] ...}[job]`, which supplies every argument and so CALLS the
/ lambda rather than projecting it. The poll therefore ran once, at wiring
/ time, and the timer was left pointing at `()` - which it then "called"
/ every five seconds without error and without effect. Both tests here
/ passed anyway, because the publish they asserted had already happened
/ during the setup line. Asserting the value is a function is what
/ separates "the work happened" from "the work happens when called".
.qt.qetl.cfg.audit.test_the_timer_target_is_a_function_not_the_result_of_calling_one:{[t]
    .qt.qetl.cfg.audit.reset[];
    .qunit.assertTrue[100h=type .qetl.cfg.audit.poll_and_publish;
        "a timer target that is not a lambda runs once at wiring time and never again"]};

.qt.qetl.cfg.audit.test_the_timer_target_is_niladic:{[t]
    / .qtorq.safe_timer wraps it as `@[f;::;handler]`, the idiom invariant 4
    / documents for niladic functions.
    .qt.qetl.cfg.audit.reset[];
    / q reports a niladic lambda's parameters as `,`` ` ``` - one empty
    / symbol - not as an empty list, so that is what "takes no argument"
    / looks like under introspection.
    .qunit.assertEquals[(value .qetl.cfg.audit.poll_and_publish)1;enlist `;
        "safe_timer calls it with no arguments"]};

.qt.qetl.cfg.audit.test_nothing_is_published_before_the_runner_names_this_processs_job:{[t]
    .qt.qetl.cfg.audit.reset[];
    `.qetl.cfg.audit.owner_here set `;
    .qunit.assertEquals[.qetl.cfg.audit.poll_and_publish[];();
        "a process whose job declares no config must not publish, or reach for a seam that was never wired"]};

.qt.qetl.cfg.audit.test_the_publisher_sends_through_the_jobs_own_seam_when_called:{[t]
    .qt.qetl.cfg.audit.reset[];
    `.qt.qetl.cfg.audit.sent set ();
    .qetl.cfg.audit.watch[`cross_arbitrage;`.qt.qetl.cfg.audit.a_number];
    `.qetl.cfg.audit.owner_here set `cross_arbitrage;
    .qetl.job.stream.wire[`cross_arbitrage;{[t;x] `.qt.qetl.cfg.audit.sent set (t;x)}];
    / nothing yet - the work must happen on the CALL, not on the wiring
    .qunit.assertEquals[.qt.qetl.cfg.audit.sent;();"wiring alone publishes nothing"];
    .qetl.cfg.audit.poll_and_publish[];
    .qunit.assertEquals[first .qt.qetl.cfg.audit.sent;`config_change;
        "onto the table the job declares, through the publisher the runner wired"];
    .qunit.assertEquals[count last .qt.qetl.cfg.audit.sent;1;"carrying the one change"]};

.qt.qetl.cfg.audit.test_a_second_call_publishes_nothing_when_nothing_moved:{[t]
    .qt.qetl.cfg.audit.reset[];
    .qetl.cfg.audit.watch[`cross_arbitrage;`.qt.qetl.cfg.audit.a_number];
    `.qetl.cfg.audit.owner_here set `cross_arbitrage;
    .qetl.job.stream.wire[`cross_arbitrage;{[t;x] `.qt.qetl.cfg.audit.sent set (t;x)}];
    .qetl.cfg.audit.poll_and_publish[];
    `.qt.qetl.cfg.audit.sent set ();
    .qetl.cfg.audit.poll_and_publish[];
    .qunit.assertEquals[.qt.qetl.cfg.audit.sent;();"a timer that republished every tick would be a sampler"]};

.qt.qetl.cfg.audit.test_a_change_between_two_calls_is_published_by_the_second:{[t]
    / The end-to-end property the live stack needed and did not have: the
    / value changes AFTER wiring, and the next timer call must carry it.
    .qt.qetl.cfg.audit.reset[];
    .qetl.cfg.audit.watch[`cross_arbitrage;`.qt.qetl.cfg.audit.a_number];
    `.qetl.cfg.audit.owner_here set `cross_arbitrage;
    .qetl.job.stream.wire[`cross_arbitrage;{[t;x] `.qt.qetl.cfg.audit.sent set (t;x)}];
    .qetl.cfg.audit.poll_and_publish[];
    `.qt.qetl.cfg.audit.a_number set 99;
    `.qt.qetl.cfg.audit.sent set ();
    .qetl.cfg.audit.poll_and_publish[];
    .qunit.assertEquals[first .qt.qetl.cfg.audit.sent;`config_change;"the change is published"];
    .qunit.assertEquals[(first last .qt.qetl.cfg.audit.sent)`new;"99";"with the new value"]};

/ #2322: poll marks a change seen as it builds the row, so a send that threw
/ used to lose the row for good - the next poll found nothing new.
.qt.qetl.cfg.audit.test_a_change_whose_send_threw_is_published_by_the_next_call:{[t]
    .qt.qetl.cfg.audit.reset[];
    .qetl.cfg.audit.watch[`cross_arbitrage;`.qt.qetl.cfg.audit.a_number];
    `.qetl.cfg.audit.owner_here set `cross_arbitrage;
    .qetl.job.stream.wire[`cross_arbitrage;{[t;x] '"tickerplant down"}];
    .qunit.assertThrows[.qetl.cfg.audit.poll_and_publish;::;"tickerplant down";
        "the failed send still reaches the timer's handler"];
    `.qt.qetl.cfg.audit.sent set ();
    .qetl.job.stream.wire[`cross_arbitrage;{[t;x] `.qt.qetl.cfg.audit.sent set (t;x)}];
    .qetl.cfg.audit.poll_and_publish[];
    .qunit.assertEquals[first .qt.qetl.cfg.audit.sent;`config_change;"the next call publishes it"];
    .qunit.assertEquals[(last .qt.qetl.cfg.audit.sent)`name;enlist `.qt.qetl.cfg.audit.a_number;
        "the observation the failed send lost"]};

/ --- what the jobs actually declare ---------------------------------------

.qt.qetl.cfg.audit.test_the_watched_names_exist:{[t]
    / A watch declaration that names nothing is not an error at runtime -
    / it records "(undefined)" forever - so it has to be caught here.
    .qt.qetl.cfg.audit.reset[];
    `.qetl.cfg.audit.watched set .qt.qetl.cfg.audit.saved_watched;
    declared:raze value .qetl.cfg.audit.watched;
    missing:declared where {[n] `undefined~@[get;n;`undefined]} each declared;
    .qunit.assertEquals[count missing;0;
        "every name a job declares as configuration resolves to something"]};

.qt.qetl.cfg.audit.test_every_watching_job_declares_config_change_as_an_output:{[t]
    / The timer publishes onto config_change through the job's own seam, so
    / a job that watches config and does not declare the table would be
    / publishing something its own registration denies - and
    / verify_pipeline_edges reads that registration.
    .qt.qetl.cfg.audit.reset[];
    `.qetl.cfg.audit.watched set .qt.qetl.cfg.audit.saved_watched;
    owners:key .qetl.cfg.audit.watched;
    owners:owners where owners in .qetl.job.stream.defined[];
    bad:owners where not {[j] `config_change in (.qetl.job.stream.def j)`outputs} each owners;
    .qunit.assertEquals[count bad;0;
        "a job that audits its config must declare config_change among its publishes"]};
