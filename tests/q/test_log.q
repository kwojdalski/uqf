// test_log.q - tests for src/etl/core/log.q (.qetl.log), the logging
// contract. Runs WITHOUT TorQ loaded, which is deliberate: the ETL core is
// unit-tested standalone, and the layer must behave identically in both
// transports or a test would pass here and the worker would behave
// differently in production.
//
// Output is captured by redirecting the fallback transport into a global,
// so a test can assert on what WAS and WAS NOT emitted - the second being
// the property that matters for a debug level.
//
// Load src/etl/core/log.q, tests/lib/qunit.q and tests/lib/support.q
// before this file.


.qt.qetl.log.captured:()

/ The real transport and renderer, saved before any setUp replaces them, so
/ the tests that swap one out can put it back.
.qt.qetl.log.real_emit:.qetl.log.emit
.qt.qetl.log.real_render:.qetl.log.render

/ Replace the transport's stdout write with a capture. `emit` calls -1 on
/ the fallback path; we shadow it by swapping `emit` itself for a version
/ that appends to `captured` under the same gating, so the gating logic is
/ what is tested, not bypassed.
.qt.qetl.log.setUp_capture:{[]
    `.qt.qetl.log.captured set ();
    .qetl.log.debug[0b];
    .qetl.log.trace[0b];
    `.qetl.log.emit set {[level;id;msg]
        $[not .qetl.log.switched level; ::;
          `.qt.qetl.log.captured set .qt.qetl.log.captured,enlist (level;id;msg)]};
    }

.qt.qetl.log.tearDown_restore:{[] .qetl.log.debug[0b]; .qetl.log.trace[0b]; .qetl.log.queries[0b];}

.qt.qetl.log.last_msg:{[] last .qt.qetl.log.captured[;2]}

/ --- structure: fields render k=v, in order ------------------------------

.qt.qetl.log.test_fields_render_as_key_value_pairs:{[t]
    .qetl.log.ch.info[`lifecycle;"window published";`rows`worker!(1234;`demo)];
    .qunit.assertEquals[.qt.qetl.log.last_msg[];"window published rows=1234 worker=`demo";"values are rendered unambiguously and in declared order"]};

.qt.qetl.log.test_a_timestamp_field_renders_readably:{[t]
    .qetl.log.ch.info[`lifecycle;"at";(enlist `ts)!enlist 2026.09.11D00:00:00.000000000];
    .qunit.assertEquals[.qt.qetl.log.last_msg[] like "*ts=2026.09.11D00:00:00.000000000*";1b;"a timestamp is not abbreviated or reformatted"]};

.qt.qetl.log.test_no_fields_gives_the_bare_text:{[t]
    .qetl.log.ch.info[`lifecycle;"started";()!()];
    .qunit.assertEquals[.qt.qetl.log.last_msg[];"started";"an empty dict adds nothing, not a trailing space"]};

/ Field order is preserved so a worker that always logs (worker;window;rows)
/ produces columns a human can scan down. A sorted or hashed order would
/ interleave them differently per line.
.qt.qetl.log.test_field_order_is_preserved:{[t]
    .qetl.log.ch.info[`lifecycle;"x";`zebra`apple`mid!(1;2;3)];
    .qunit.assertEquals[.qt.qetl.log.last_msg[];"x zebra=1 apple=2 mid=3";"declared order, not alphabetical"]};

/ --- levels: the id becomes TorQ's id column ----------------------------

.qt.qetl.log.test_the_level_is_carried:{[t]
    .qetl.log.ch.warn[`lifecycle;"careful";()!()];
    .qunit.assertEquals[first last .qt.qetl.log.captured;`WARNING;"warn emits at WARNING"]};

/ err records and RETURNS. TorQ's .lg.e throws or exits depending on .proc
/ state, which is right for init and wrong for a worker noting one failed
/ window and moving on.
.qt.qetl.log.test_err_does_not_throw:{[t]
    / (enlist `err)!enlist "boom", not `err!enlist "boom": a symbol ATOM
    / keying a list is a type error in q, and the first draft of this test
    / threw on that line - making it look as if err itself threw, which is
    / the opposite of what it was checking. The atom-vs-vector trap, again.
    / Assert the ABSENCE of a throw, which is the property, rather than a
    / particular return value - the transport's return (-1 from a stdout
    / write, () from .lg.l) is incidental and differs between them.
    threw:@[{.qetl.log.ch.err[`lifecycle;"window failed";(enlist `err)!enlist "boom"]; 0b};::;{[e] 1b}];
    .qunit.assertEquals[threw;0b;"err records the failure and returns, leaving the caller to decide whether to abort"]};

/ --- debug: off by default, on per process ------------------------------

/ The property that matters. A DEBUG line must NOT appear unless asked for,
/ or a million-row backfill floods its log with per-window detail.
.qt.qetl.log.test_debug_is_suppressed_by_default:{[t]
    .qetl.log.ch.dbg[`lifecycle;"per-window detail";()!()];
    .qunit.assertEquals[count .qt.qetl.log.captured;0;"nothing emitted: debug is opt-in"]};

.qt.qetl.log.test_debug_appears_once_enabled:{[t]
    .qetl.log.debug[1b];
    .qetl.log.ch.dbg[`lifecycle;"per-window detail";()!()];
    .qunit.assertEquals[(count .qt.qetl.log.captured;first last .qt.qetl.log.captured);(1;`DEBUG);"after debug[1b] the same call emits"]};

.qt.qetl.log.test_debug_can_be_switched_off_again:{[t]
    .qetl.log.debug[1b];
    .qetl.log.debug[0b];
    .qetl.log.ch.dbg[`lifecycle;"x";()!()];
    .qunit.assertEquals[count .qt.qetl.log.captured;0;"debug[0b] restores suppression"]};

/ Suppression is DEBUG-specific: enabling or disabling debug must not affect
/ the other three levels, or turning debug off would silence errors.
.qt.qetl.log.test_other_levels_are_unaffected_by_debug:{[t]
    .qetl.log.debug[0b];
    .qetl.log.ch.info[`lifecycle;"a";()!()]; .qetl.log.ch.warn[`lifecycle;"b";()!()]; .qetl.log.ch.err[`lifecycle;"c";()!()];
    .qunit.assertEquals[.qt.qetl.log.captured[;0];`INFO`WARNING`ERROR;"INFO, WARNING and ERROR emit regardless of the debug switch"]};

/ --- trace: below debug, with its own switch ----------------------------
/ .
/ TRACE carries every query a source is sent - one long line per window - so
/ it must stay off unless asked for, and switching debug on to follow a run
/ must not switch it on too.

.qt.qetl.log.test_trace_is_suppressed_by_default:{[t]
    .qetl.log.ch.trc[`source;"sql sent";enlist[`statement]!enlist "SELECT 1"];
    .qunit.assertEquals[count .qt.qetl.log.captured;0;"nothing emitted: trace is opt-in"]};

.qt.qetl.log.test_trace_appears_once_enabled:{[t]
    .qetl.log.trace[1b];
    .qetl.log.ch.trc[`source;"sql sent";enlist[`statement]!enlist "SELECT 1"];
    .qunit.assertEquals[(.qt.qetl.log.captured[;0];.qt.qetl.log.last_msg[]);(enlist `TRACE;"sql sent statement=\"SELECT 1\"");
        "after trace[1b] the statement is emitted, at TRACE"]};

.qt.qetl.log.test_debug_does_not_switch_trace_on:{[t]
    .qetl.log.debug[1b];
    .qetl.log.ch.trc[`source;"sql sent";()!()];
    .qetl.log.ch.dbg[`lifecycle;"window start";()!()];
    .qunit.assertEquals[.qt.qetl.log.captured[;0];enlist `DEBUG;"debug alone shows DEBUG, not every query"]};

.qt.qetl.log.test_trace_does_not_switch_debug_on:{[t]
    .qetl.log.trace[1b];
    .qetl.log.ch.trc[`source;"sql sent";()!()];
    .qetl.log.ch.dbg[`lifecycle;"window start";()!()];
    .qunit.assertEquals[.qt.qetl.log.captured[;0];enlist `TRACE;"trace alone shows queries, not DEBUG detail"]};

.qt.qetl.log.test_enabled_reports_the_trace_gate:{[t]
    off:.qetl.log.enabled `TRACE;
    .qetl.log.trace[1b];
    .qunit.assertEquals[(off;.qetl.log.enabled `TRACE);01b;"enabled follows the trace switch"]};

/ --- the -verbose / -trace start-line flags -----------------------------

/ The (debug;trace) switches after apply_flags over a parsed command line,
/ starting from both off (tearDown puts them off again).
/ @param opts a parsed command line, as .Q.opt returns it
/ @return (debug_enabled;trace_enabled; what apply_flags returned)
.qt.qetl.log.flags_after:{[opts]
    r:.qetl.log.apply_flags opts;
    (.qetl.log.debug_enabled;.qetl.log.trace_enabled;r)};

.qt.qetl.log.test_apply_flags_verbose_is_debug_alone:{[t]
    .qunit.assertEquals[.qt.qetl.log.flags_after (enlist`verbose)!enlist ();(1b;0b;10b);
        "-verbose switches DEBUG on and leaves TRACE off"]};

.qt.qetl.log.test_apply_flags_trace_brings_debug:{[t]
    .qunit.assertEquals[.qt.qetl.log.flags_after (enlist`trace)!enlist ();(1b;1b;11b);
        "-trace switches TRACE on, and DEBUG with it"]};

.qt.qetl.log.test_apply_flags_trace_switches_query_logging_on_and_verbose_does_not:{[t]
    .qetl.log.apply_flags (enlist`verbose)!enlist ();
    .qunit.assertEquals[.qetl.log.queries_enabled;0b;"-verbose leaves query logging off"];
    .qetl.log.apply_flags (enlist`trace)!enlist ();
    .qunit.assertEquals[.qetl.log.queries_enabled;1b;"-trace shows every query, so it switches the queries switch on"]};

.qt.qetl.log.test_apply_flags_without_either_changes_nothing:{[t]
    .qunit.assertEquals[.qt.qetl.log.flags_after (enlist`job)!enlist enlist"x";(0b;0b;00b);
        "no flag: both stay off"];
    .qetl.log.debug 1b; .qetl.log.trace 1b;
    .qetl.log.apply_flags (`symbol$())!();
    .qunit.assertEquals[(.qetl.log.debug_enabled;.qetl.log.trace_enabled);11b;
        "no flag never switches a level off either"]};

.qt.qetl.log.test_apply_flags_on_an_empty_command_line:{[t]
    .qunit.assertEquals[.qt.qetl.log.flags_after .Q.opt ();(0b;0b;00b);
        ".Q.opt of no arguments is no flag"]};

/ --- scoped context ----------------------------------------------------
/ .
/ What a line is about (run, worker, source, window, attempt), added to every
/ line inside the scope, and gone when the scope ends - however it ends.

.qt.qetl.log.test_a_line_inside_a_context_carries_it:{[t]
    .qetl.log.with_context[`worker`source!(`w;`s);{.qetl.log.ch.info[`lifecycle;"fetched";enlist[`rows]!enlist 3]};enlist(::)];
    .qunit.assertEquals[.qt.qetl.log.last_msg[];"fetched rows=3 worker=`w source=`s";"own fields first, then the context"]};

.qt.qetl.log.test_a_lines_own_field_wins_over_the_context:{[t]
    .qetl.log.with_context[enlist[`range_from]!enlist 1;{.qetl.log.ch.info[`lifecycle;"m";enlist[`range_from]!enlist 2]};enlist(::)];
    .qunit.assertEquals[.qt.qetl.log.last_msg[];"m range_from=2";"a line's own value, not the context's"]};

.qt.qetl.log.test_contexts_nest_and_unwind:{[t]
    .qetl.log.with_context[enlist[`worker]!enlist `w;
        {.qetl.log.with_context[enlist[`attempt]!enlist 2;{.qetl.log.ch.info[`lifecycle;"in";()!()]};enlist(::)];
         .qetl.log.ch.info[`lifecycle;"out";()!()]};enlist(::)];
    .qunit.assertEquals[.qt.qetl.log.captured[;2];("in worker=`w attempt=2";"out worker=`w");
        "the inner scope adds its field, and leaving it takes only that field away"]};

.qt.qetl.log.test_the_context_is_restored_when_the_work_throws:{[t]
    r:@[.qetl.log.with_context[enlist[`worker]!enlist `w;;enlist(::)];{'"boom"};{x}];
    .qunit.assertEquals[(r;.qetl.log.context);("boom";()!());
        "the error reaches the caller, and the context cannot leak into the next worker"]};

.qt.qetl.log.test_a_unary_primitive_argument_is_passed_not_mistaken_for_no_arguments:{[t]
    / neg is 101h, like ::; only :: itself means "call f with no arguments".
    .qunit.assertEquals[.qetl.log.with_context[enlist[`worker]!enlist `w;{x 5};enlist neg];-5;
        "f is applied to neg"]};

.qt.qetl.log.test_with_context_returns_what_the_work_returns:{[t]
    .qunit.assertEquals[.qetl.log.with_context[enlist[`worker]!enlist `w;{x+1};enlist 1];2;"a pass-through"]};

/ --- values render IN FULL ---------------------------------------------
/ .
/ .Q.s1 stops at the console width on KDB-X - 79 characters and "..". A
/ traced query is exactly the long field that was meant to be read whole.

.qt.qetl.log.test_a_long_string_field_is_not_cut_at_the_console_width:{[t]
    s:500#"select x from t where s=1 ";
    r:.qetl.log.render[enlist[`statement]!enlist s];
    .qunit.assertEquals[(count r;r like "*..");(count["statement="]+502;0b);
        "all 500 characters, quoted, and no trailing .."]};

.qt.qetl.log.test_a_long_list_field_gets_the_widest_console:{[t]
    .qunit.assertTrue[1000<count .qetl.log.value1 til 1000;"a 3,889-character list is not cut at 80"]};

/ #3196: past q's widest console, 2000 columns, .Q.s1 still cut the field and
/ ended it "..", which is not IN FULL. Each of these reads back as itself.
.qt.qetl.log.test_a_field_past_2000_columns_is_rendered_whole:{[t]
    samples:(`$"S",/:string til 600;til 3000;`a`b!(til 1000;"x");("short";til 900);700#2026.01.01D10:00:00.123456789);
    r:.qetl.log.value1 each samples;
    .qunit.assertTrue[all 2000<count each r;"each is past the console's width"];
    .qunit.assertEquals[value each r;samples;"and nothing of it is cut"]};

/ #3262: a one-item list, a one-key dictionary, a one-row table and a long symbol were still cut at 2000.
.qt.qetl.log.test_a_one_item_shape_past_2000_columns_is_rendered_whole:{[t]
    samples:(enlist 3000#"a";`$3000#"a";(`a;enlist 3000#"b");([] a:enlist 3000#"b");(enlist `k)!enlist 3000#"c";enlist til 1000);
    r:.qetl.log.value1 each samples;
    .qunit.assertTrue[all 2000<count each r;"each is past the console's width"];
    .qunit.assertEquals[value each r;samples;"and nothing of it is cut"];
    .qunit.assertEquals[r;.qf.util.full each samples;"and the library renders it the same"]};

.qt.qetl.log.test_rendering_puts_the_console_width_back:{[t]
    c:system"c";
    .qetl.log.render[`a`b!(til 1000;"x")];
    .qunit.assertEquals[system"c";c;"the widened console is restored after rendering"]};

/ --- lazy rendering -----------------------------------------

/ The suppression check must precede rendering, because DEBUG is off by
/ default and is the level a worker emits per WINDOW - a million-row
/ backfill with debug off would otherwise render and discard one message
/ per window.
/ .
/ Proved by a field value whose RENDERING throws: if the message were built
/ before the gate, the throw would escape.
.qt.qetl.log.test_a_suppressed_message_is_not_rendered:{[t]
    `.qt.qetl.log.rendered set 0b;
    `.qetl.log.render set {[fields] `.qt.qetl.log.rendered set 1b; "x"};
    .qetl.log.ch.dbg[`lifecycle;"expensive";(enlist `k)!enlist 1];
    r:.qt.qetl.log.rendered;
    `.qetl.log.render set .qt.qetl.log.real_render;
    .qunit.assertEquals[r;0b;"debug off means the fields are never rendered, not rendered and discarded"]};

.qt.qetl.log.test_an_emitted_message_is_rendered:{[t]
    `.qt.qetl.log.rendered set 0b;
    `.qetl.log.render set {[fields] `.qt.qetl.log.rendered set 1b; "x"};
    .qetl.log.ch.info[`lifecycle;"wanted";(enlist `k)!enlist 1];
    r:.qt.qetl.log.rendered;
    `.qetl.log.render set .qt.qetl.log.real_render;
    .qunit.assertEquals[r;1b;"an INFO message is rendered, or the gate is refusing everything"]};

.qt.qetl.log.test_enabled_reports_the_gate:{[t]
    .qetl.log.debug[0b];
    off:.qetl.log.enabled `DEBUG;
    .qetl.log.debug[1b];
    on:.qetl.log.enabled `DEBUG;
    .qetl.log.debug[0b];
    .qunit.assertEquals[(off;on;.qetl.log.enabled `ERROR);(0b;1b;1b);"exported so a caller can skip building an expensive field value itself"]};

/ --- transport detection: the bug that made every process use the fallback --

/ `l in key `.lg, NOT `lg in key `.: key `. lists the root namespace's own
/ names and namespaces are not among them, so the latter is ALWAYS false.
/ The first draft used it, and this layer took the stdout fallback in every
/ process - including ones with TorQ fully loaded - with correct level
/ gating, the wrong transport, and nothing to say so. This pins the correct
/ check by building a minimal .lg and requiring it to be detected, then
/ removing it and requiring it not to be.
.qt.qetl.log.test_torq_is_detected_when_its_logging_namespace_exists:{[t]
    `.lg.l set {[a;b;c;d;e;f] `.qt.qetl.log.torq_got set (a;d;e)};
    `.lg.outmap set `ERR`INFO`WARN!2 1 1;
    `.lg.pubmap set `ERR`INFO`WARN!1 0 1;
    detected:.qetl.log.torq_loaded[];
    ![`.lg;();0b;`l`outmap`pubmap];
    .qunit.assertEquals[detected;1b;"a populated .lg is detected, so TorQ's transport is used rather than the fallback"]};

.qt.qetl.log.test_torq_is_not_detected_when_absent:{[t]
    .qunit.assertEquals[.qetl.log.torq_loaded[];0b;"no .lg.l means the fallback, and no error"]};

/ With TorQ present the message must reach .lg.l - the whole point of the
/ layer being thin. Uses the real emit (not the capture stub), so this is
/ the transport being exercised, not the gating.
.qt.qetl.log.test_a_message_reaches_torqs_lg_when_present:{[t]
    `.qetl.log.emit set .qt.qetl.log.real_emit;
    `.lg.l set {[level;proctype;proc;id;message;dict] `.qt.qetl.log.torq_got set (level;id;message)};
    `.lg.outmap set `ERR`INFO`WARN!2 1 1;
    `.lg.pubmap set `ERR`INFO`WARN!1 0 1;
    `.qt.qetl.log.torq_got set ();
    .qetl.log.ch.info[`lifecycle;"routed";(enlist `k)!enlist 1];
    got:.qt.qetl.log.torq_got;
    ![`.lg;();0b;`l`outmap`pubmap];
    .qunit.assertEquals[got;(`INFO;`lifecycle;"routed k=1");"level, id and rendered message arrive at .lg.l"]};

.qt.qetl.log.test_register_adds_this_files_levels_to_torqs_routing_tables_when_present:{[t]
    `.lg.l set {[a;b;c;d;e;f] ::};
    `.lg.outmap set `ERR`INFO`WARN!2 1 1;
    `.lg.pubmap set `ERR`INFO`WARN!1 0 1;
    r:.qetl.log.register[];
    outm:.lg.outmap;
    pubm:.lg.pubmap;
    ![`.lg;();0b;`l`outmap`pubmap];
    .qunit.assertEquals[(r;outm`DEBUG`TRACE);(1b;0 0);"DEBUG and TRACE are registered, and OFF by default so nothing changes for an existing process"];
    .qunit.assertEquals[(outm`INFO`WARNING`ERROR;pubm`INFO`WARNING`ERROR);(1 1 2;0 1 1);
        "INFO, WARNING and ERROR route as TorQ routes INF, WARN and ERR - unregistered, INFO would print nothing"]};

/ The bug the registration exists for: TorQ's outmap knows INF, not INFO,
/ and a level it does not hold is never printed. The first line logged must
/ register the names, with no init call anyone could forget.
.qt.qetl.log.test_the_first_line_logged_under_torq_is_printed:{[t]
    `.qetl.log.emit set .qt.qetl.log.real_emit;
    `.lg.l set {[level;proctype;proc;id;message;dict] `.qt.qetl.log.torq_got set (level;id;message)};
    `.lg.outmap set `ERR`INFO`WARN!2 1 1;
    `.lg.pubmap set `ERR`INFO`WARN!1 0 1;
    `.qt.qetl.log.torq_got set ();
    .qetl.log.ch.warn[`lifecycle;"first";()!()];
    got:.qt.qetl.log.torq_got;
    ![`.lg;();0b;`l`outmap`pubmap];
    .qunit.assertEquals[got;(`WARNING;`lifecycle;"first");"a WARNING reaches TorQ's logger before anything registered it"]};

/ --- without TorQ, register is a harmless no-op -------------------------

.qt.qetl.log.test_register_without_torq_is_a_no_op:{[t]
    .qunit.assertEquals[.qetl.log.register[];0b;"no .lg to register with, and no error either - the core loads standalone"]};

.qt.qetl.log.test_the_level_set_matches_torqs_plus_trace_and_debug:{[t]
    .qunit.assertEquals[.qetl.log.levels;`TRACE`DEBUG`INFO`WARNING`ERROR;"the five full names, and nothing else"]};




/ --- channels and process identity (#2274) -----------------------------
/ A record's `proc` is the process that wrote it and its `id` the channel.
/ Before, the worker or component name was in both, so a record from a source
/ named the source as its process and nothing a reader could select on.

.qt.qetl.log.test_a_channel_call_carries_the_channel_as_the_id:{[t]
    .qetl.log.ch.info[`storage;"swapped";enlist[`rows]!enlist 3];
    .qunit.assertEquals[.qt.qetl.log.captured;enlist (`INFO;`storage;"swapped rows=3");
        "level, channel and rendered message - the worker is a field, not an argument"]};

.qt.qetl.log.test_every_level_has_a_channel_call:{[t]
    .qetl.log.debug[1b]; .qetl.log.trace[1b];
    .qetl.log.ch.trc[`ipc;"a";()!()]; .qetl.log.ch.dbg[`ipc;"b";()!()]; .qetl.log.ch.info[`ipc;"c";()!()];
    .qetl.log.ch.warn[`ipc;"d";()!()]; .qetl.log.ch.err[`ipc;"e";()!()];
    .qunit.assertEquals[.qt.qetl.log.captured[;0];.qetl.log.levels;"TRACE to ERROR, each through the channel call"];
    .qunit.assertEquals[distinct .qt.qetl.log.captured[;1];enlist `ipc;"all on the one channel"]};

.qt.qetl.log.test_the_declared_channels_are_the_eight_in_the_issue:{[t]
    .qunit.assertEquals[.qetl.log.channels;`lifecycle`ipc`source`transform`storage`coverage`eod`config;
        "the one declared list - uqs's --channel and the docs table are held to it"]};

.qt.qetl.log.test_an_undeclared_channel_is_refused_at_the_call:{[t]
    .qunit.assertThrows[{.qetl.log.ch.info[`sourse;"typo";()!()]};::;"unknown log channel `sourse: one of lifecycle, ipc*";
        "a misspelt channel is refused where the line is written, naming the declared list"];
    .qunit.assertEquals[.qt.qetl.log.captured;();"and nothing was emitted"]};

.qt.qetl.log.test_every_declared_channel_is_accepted:{[t]
    {.qetl.log.ch.info[x;"ok";()!()]} each .qetl.log.channels;
    .qunit.assertEquals[.qt.qetl.log.captured[;1];.qetl.log.channels;"each declared channel is carried as written"]};

.qt.qetl.log.torq_stub:{[] `.qt.qetl.log.torq_got set ();
    `.qetl.log.emit set .qt.qetl.log.real_emit;
    `.lg.l set {[level;proctype;proc;id;message;dict] `.qt.qetl.log.torq_got set (proctype;proc;id)};
    `.lg.outmap set `ERR`INFO`WARN!2 1 1;
    `.lg.pubmap set `ERR`INFO`WARN!1 0 1;}

.qt.qetl.log.test_under_torq_proc_is_the_process_and_id_the_channel:{[t]
    .qt.qetl.log.torq_stub[];
    `.proc.procname set `rdb1;
    .qetl.log.ch.info[`source;"fetched";enlist[`source]!enlist `demo_deals];
    got:.qt.qetl.log.torq_got;
    ![`.lg;();0b;`l`outmap`pubmap]; ![`.proc;();0b;enlist `procname];
    .qunit.assertEquals[got;(`etl;`rdb1;`source);
        "proc is TorQ's procname, never the source; the source rides in the message"]};

.qt.qetl.log.test_standalone_the_runner_names_the_process:{[t]
    .qt.qetl.log.torq_stub[];
    keep:.qetl.log.standalone_name;
    .qetl.log.set_process`attached_backfill;
    .qetl.log.ch.info[`lifecycle;"started";()!()];
    got:.qt.qetl.log.torq_got;
    .qetl.log.set_process keep;
    ![`.lg;();0b;`l`outmap`pubmap];
    .qunit.assertEquals[got;(`etl;`attached_backfill;`lifecycle);"outside TorQ the runner's own name, set once"]};

/ A child q that loads log.q alone, as housekeeping and the replay scripts do: process_name.q comes with it, so the
/ process is named without run.q and nothing is trapped (#2808, #3568).
.qt.qetl.log.test_a_process_without_run_q_falls_back_to_the_runner_name:{[t]
    dir:first system "mktemp -d";
    f:dir,"/child.q";
    (hsym `$f) 0: ("\\l src/etl/core/log.q";".qetl.log.set_process`housekeeping_like;";
        "-1 string .qetl.log.process[];";"-1 raze string key `.qetl.run;";"exit 0");
    out:system "(",(first .z.X)," ",f," -q </dev/null 2>&1)";
    system "rm -rf ",dir;
    .qunit.assertEquals[out;("housekeeping_like";"proc_name");
        "log.q alone names the process through process_name.q, no run.q and no throw"]};

.qt.qetl.log.test_a_worker_name_is_never_the_process:{[t]
    .qt.qetl.log.torq_stub[];
    keep:.qetl.log.standalone_name; .qetl.log.set_process`;
    .qetl.log.ch.info[`lifecycle;"x";enlist[`worker]!enlist `demo_deals_backfill];
    got:.qt.qetl.log.torq_got;
    .qetl.log.set_process keep;
    ![`.lg;();0b;`l`outmap`pubmap];
    .qunit.assertTrue[not got[1]=`demo_deals_backfill;"a worker name is a field, never the process"]};

.qt.qetl.log.test_the_id_first_helpers_are_gone:{[t]
    .qunit.assertEquals[(`trc`dbg`info`warn`err) inter key `.qetl.log;`symbol$();
        "only .qetl.log.ch carries the five levels - no id-first form to pass a worker as the category"]};

/ --- the channel survives TorQ's own formatting and publication --------
/ TorQ's .lg.format and .lg.publish, taken from lib/torq/torq.q itself rather
/ than copied here, so a TorQ update that changes how `id` is written fails
/ this test instead of the reader. Loaded as a script (the only way to define
/ into .lg without a context switch), once with -jsonlogs and once without.

.qt.qetl.log.torq_text:{[json]
    src:read0`:lib/torq/torq.q;
    a:first where (9#'src)~\:"format:$[";
    b:first where src like "*.ps.publish*";
    f:hsym`$"build/test-torq-lg-",string[.z.i],".q";
    f 0: enlist["\\d .lg"],src a+til 1+b-a;
    f 0: (read0 f),enlist "\\d .";
    `.proc.params set $[json;enlist[`jsonlogs]!enlist enlist "true";()!()];
    `.proc.cp set {.z.p};
    `.lg.outmap set `ERR`INFO`WARN!2 1 1;
    `.lg.pubmap set `ERR`INFO`WARN!1 0 1;
    `.ps.initialised set 1b;
    `.ps.publish set {[t;rows] `.qt.qetl.log.published set (t;rows)};
    system "l ",1_string f;
    hdel f;}

.qt.qetl.log.torq_text_cleanup:{[] ![`.lg;();0b;`format`publish`outmap`pubmap]; ![`.proc;();0b;`params`cp]; ![`.ps;();0b;`initialised`publish];}

.qt.qetl.log.through_torq:{[json]
    .qt.qetl.log.torq_text json;
    `.qetl.log.emit set .qt.qetl.log.real_emit;
    `.lg.l set {[level;proctype;proc;id;message;dict]
        `.qt.qetl.log.text set .lg.format[level;proctype;proc;id;message]; .lg.publish[level;proctype;proc;id;message]};
    .qetl.log.ch.warn[`coverage;"gap found";enlist[`dataset]!enlist `markouts];
    out:(.qt.qetl.log.text;.qt.qetl.log.published);
    ![`.lg;();0b;enlist `l];
    .qt.qetl.log.torq_text_cleanup[];
    out}

.qt.qetl.log.test_the_channel_survives_torqs_text_log:{[t]
    out:.qt.qetl.log.through_torq 0b;
    fields:"|" vs first out;
    .qunit.assertEquals[(fields 4;fields 5;fields 6);("WARNING";"coverage";"gap found dataset=`markouts");"id is the sixth field, as the reader parses it"];
    .qunit.assertEquals[fields 3;string .qetl.log.process[];"and the fourth is the process"]};

.qt.qetl.log.test_the_channel_survives_torqs_json_log:{[t]
    out:.qt.qetl.log.through_torq 1b;
    j:.j.k first out;
    .qunit.assertEquals[(j`id;j`proc;j`loglevel);("coverage";string .qetl.log.process[];"WARNING");"the JSON line carries the channel under id"]};

.qt.qetl.log.test_the_channel_survives_torqs_published_log:{[t]
    out:.qt.qetl.log.through_torq 0b;
    row:first (last out) 1;
    .qunit.assertEquals[(row`id;row`sym;row`loglevel);(`coverage;.qetl.log.process[];`WARNING);
        "the logmsg row has the channel as id and the process as sym - sym used to be the worker"]};

/ TorQ's monitor counts a published logmsg row as an error only when it reads `ERR
/ (lib/torq/code/processes/monitor.q lmchart): the fleet-wide level rename
/ (scripts/torqconfig/settings/default.q) renames the written line, never the published row.
.qt.qetl.log.test_a_published_row_keeps_torqs_level_names_for_its_monitor:{[t]
    .qt.qetl.log.torq_text 0b;
    `.lg.pubmap set `ERROR`ERR`INF`WARN!1 1 0 1;
    system "l scripts/torqconfig/settings/default.q";
    lv:{[l] .lg.publish[l;`rdb;`rdb1;`eod;"end of day failed"]; (last .qt.qetl.log.published)[0;`loglevel]} each `ERR`ERROR`WARN`WARNING;
    text:.lg.format[`ERR;`rdb;`rdb1;`eod;"end of day failed"];
    ![`.lg;();0b;`uqf_names`uqf_level`torq_level`uqf_utf8];
    ![`.sub;();0b;enlist `AUTORECONNECT];
    .qt.qetl.log.torq_text_cleanup[];
    .qunit.assertEquals[lv;`ERR`ERR`WARN`WARN;"TorQ's own and .qetl.log's levels are published by TorQ's names"];
    .qunit.assertTrue[text like "*|ERROR|*";"the written line still reads the fleet's name"]};

/ #3389 CORED3-11: .Q.s1 writes a symbol raw, so a symbol from source data
/ holding a space, = or a newline forged k=v fields or split the line.
.qt.qetl.log.test_a_symbol_that_could_forge_a_field_is_escaped:{[t]
    r:.qt.qetl.log.real_render `a`b!(`$"x y=1";`$"p\nq");
    .qunit.assertEquals[r;"a=`$\"x y=1\" b=`$\"p\\nq\"";"each is one field, on one line"];
    .qunit.assertEquals[value each ("`$\"x y=1\"";.qetl.log.value1 `$("a b";"c"));(`$"x y=1";`$("a b";"c"));"and reads back as itself"];
    .qunit.assertEquals[.qetl.log.value1 `demo_deals.v1;"`demo_deals.v1";"an ordinary symbol is written as before"]};

/ #r9c: kola, the client of `uqs logs --subscribe`, aborts the process on a byte that is not UTF-8, so the
/ published row carries U+FFFD for it; a valid message is published as it was.
.qt.qetl.log.test_a_published_message_with_a_bad_byte_is_valid_utf8:{[t]
    .qt.qetl.log.torq_text 0b;
    `.lg.pubmap set `ERROR`ERR`INF`WARN!1 1 0 1;
    system "l scripts/torqconfig/settings/default.q";
    m:{[s] .lg.publish[`WARN;`rdb;`rdb1;`eod;s]; (last .qt.qetl.log.published)[0;`message]} each ("latin caf\351";"unicode \303\251";"plain";"\377");
    ![`.lg;();0b;`uqf_names`uqf_level`torq_level`uqf_utf8];
    ![`.sub;();0b;enlist `AUTORECONNECT];
    .qt.qetl.log.torq_text_cleanup[];
    .qunit.assertEquals[m;("latin caf\357\277\275";"unicode \303\251";"plain";"\357\277\275");"a bad byte, a lone one too, is U+FFFD; valid UTF-8 and ASCII are kept"]};
