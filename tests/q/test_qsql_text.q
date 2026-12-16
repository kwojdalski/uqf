// test_qsql_text.q - tests for src/etl/core/qsql_text.q (.qetl.qsql), the TRACE
// rendering of a source's query as qSQL on the vendored patmok/unparse
// (lib/unparse), and for the hook that logs it in source_fetch.q.
//
// Run on KDB-X: the vendored unparse is the renderer under test.

.qt.qetl.qsql.w:(2026.10.09D10:00:00.000000000;2026.10.09D11:00:00.000000000)

/ A table of n symbol names, for the widths the console cannot show.
.qt.qetl.qsql.names:{[n] `$"c",/:string til n}

/ The tree of "select <n columns> from t", built without a parse of a long string.
.qt.qetl.qsql.wide_select:{[n]
    cn:.qt.qetl.qsql.names n;
    (?;`t;();0b;cn!cn)}

/ Every `add` in the upstream test file as its query text, read from the vendored
/ file itself: the file defines a root table `t` and a `.unparse.tests`, so it is
/ never loaded here - each `add` line is run against a collector of our own.
.qt.qetl.qsql.upstream_cases:{[]
    ls:read0 `:lib/unparse/testcases.q;
    ls:ls where (ls like "add*") and not ls like "add:*";
    `.qt.qetl.qsql.acc set ();
    {value ".qt.qetl.qsql.collect",3_x} each ls;
    .qt.qetl.qsql.acc}

.qt.qetl.qsql.collect:{`.qt.qetl.qsql.acc set .qt.qetl.qsql.acc,enlist(),x}

.qt.qetl.qsql.test_unparse_is_vendored_and_loaded:{[t]
    .qunit.assertTrue[.qetl.qsql.available[];"the tree carries lib/unparse and the module loaded it"];
    .qunit.assertEquals[.unparse.unparse parse"1+/:1 2 3*5";"+/:[1;1 2 3*5]";"upstream's own README example"]};

/ qsql_text.q reads nothing from the working directory (#2653): loaded by a q
/ whose cwd holds a lib/unparse/unparse.q of its own, it must not run it - the
/ load plan (src/etl/init.q) names that file from the repository root, and a
/ declaration that did it itself loaded whatever the cwd held.
.qt.qetl.qsql.test_loading_the_module_does_not_read_the_working_directory:{[t]
    dir:first system "mktemp -d";
    system "mkdir -p ",dir,"/lib/unparse";
    (hsym `$dir,"/lib/unparse/unparse.q") 0: enlist ".unparse.planted:1b";
    root:first system "pwd";
    (hsym `$dir,"/child.q") 0: (
        "\\l ",root,"/src/etl/core/declared.q";
        "\\l ",root,"/src/etl/core/qsql_text.q";
        "-1 \"planted=\",string `planted in key `.unparse;";
        "-1 \"available=\",string .qetl.qsql.available[];";
        "exit 0");
    out:system "sh -c 'cd ",dir," && ",.qt.support.q_interpreter[]," child.q < /dev/null 2>&1'";
    system "rm -rf ",dir;
    .qunit.assertTrue["planted=0" in out;"the cwd's own lib/unparse was not loaded: ",-3!out];
    .qunit.assertTrue["available=0" in out;"so unparse is reported absent, not found by a path guess"]};

.qt.qetl.qsql.test_upstream_cases_pass_but_one_which_this_q_cannot_parse:{[t]
    cases:.qt.qetl.qsql.upstream_cases[];
    ok:{@[{p~parse .unparse.unparse p:parse x};x;0b]} each cases;
    .qunit.assertEquals[(count cases;`int$sum ok);(121;120i);"120 of upstream's 121 cases round-trip on KDB-X"];
    .qunit.assertEquals[cases where not ok;enlist "select x,y,z+1 by z+i,x from t";
        "the one that does not: KDB-X itself refuses to parse it"];
    .qunit.assertThrows[parse;"select x,y,z+1 by z+i,x from t";"*dup names*";
        "'dup names for cols/groups x' - a duplicate x in the by and select lists, from parse and not from unparse"]};

.qt.qetl.qsql.test_every_supported_upstream_case_comes_back_as_qsql_that_parses_to_the_same_tree:{[t]
    cases:.qt.qetl.qsql.upstream_cases[];
    cases:cases except enlist "select x,y,z+1 by z+i,x from t";
    r:.qetl.qsql.render each parse each cases;
    .qunit.assertEquals[distinct r[;0] except `call;enlist `qsql;"each is rendered, as qSQL or as the ?[...] call unparse spells for a few"];
    .qunit.assertEquals[all (.qetl.qsql.quote each parse each cases)~'parse each r[;1];1b;
        "and each text parses to the tree it came from (a ?[...] call, to the quoted tree its qSQL stands for)"];
    .qunit.assertEquals[sum r[;0]=`call;4i;"four are written as the call: their arguments name variables (t, c) that cannot be evaluated here"]};

.qt.qetl.qsql.test_a_functional_form_reads_as_qsql_and_round_trips:{[t]
    / The trees qSQL parses to, as the sources' own select/exec/update/delete are.
    sql:("select from t where sym=`EURUSD";"select m:max px by s:sym from t where px>1.5";
        "exec m:max px from t where px>1.5";"update px:px*2 from t where px<2f";"delete px from t where sym=`GBPUSD");
    r:.qetl.qsql.render each parse each sql;
    .qunit.assertEquals[r[;0];5#`qsql;"select, exec, update and delete are all rendered"];
    .qunit.assertEquals[r[;1];("select from t where sym=`EURUSD";"select m:max[px] by s:sym from t where px>1.5";
        "exec m:max[px] from t where px>1.5";"update px:px*2 from t where px<2f";"delete px from t where sym=`GBPUSD");
        "max[px] in prefix form as unparse spells it; a select-by unparse spells as exec-by is written select, the same tree (#3140)"];
    .qunit.assertEquals[(parse each sql)~'parse each r[;1];11111b;"and parse of the text is the tree, form by form"]};

.qt.qetl.qsql.test_a_functional_call_is_quoted_and_then_read_as_qsql:{[t]
    / ?[t;c;b;a] with its arguments as expressions - the shape fetch_window's fixture uses.
    calls:("?[t;enlist(=;`sym;enlist`EURUSD);0b;()]";"?[t;enlist(>;`px;1.5);0b;(enlist`m)!enlist(max;`px)]";
        "![t;enlist(<;`px;2f);0b;(enlist`px)!enlist(*;`px;2)]";"![t;enlist(=;`sym;enlist`GBPUSD);0b;enlist`px]");
    r:.qetl.qsql.render each parse each calls;
    .qunit.assertEquals[r;((`qsql;"select from t where sym=`EURUSD");(`qsql;"select m:max[px] from t where px>1.5");
        (`qsql;"update px:px*2 from t where px<2f");(`qsql;"delete px from t where sym=`GBPUSD"));
        "the call reads as the qSQL it is the functional form of"]};

.qt.qetl.qsql.test_nested_expressions_render_and_round_trip:{[t]
    qs:("select from bt where a in(exec aa from bt2 where i<5,i in til 5)";
        "select x,y+5 by z from t lj y where date=last .z.d";
        "(a+b)*c";"a+b*c";"update c:sum x by z from select from t where 1b";
        "select from t where x in (select y from u where z>(count v)+1)");
    r:.qetl.qsql.render each parse each qs;
    .qunit.assertEquals[distinct r[;0];enlist `qsql;"nested selects and arithmetic are rendered, not dumped"];
    .qunit.assertEquals[(parse each qs)~'parse each r[;1];111111b;"each nested form parses back to itself"]};

.qt.qetl.qsql.test_a_long_target_table_is_not_cut_at_the_console_width:{[t]
    tbl:`$"very_long_table_name_",200#"x";
    tree:parse "select from ",string[tbl]," where px>1.5";
    r:.qetl.qsql.render tree;
    .qunit.assertEquals[r 0;`qsql;"rendered as qSQL"];
    .qunit.assertEquals[r 1;"select from ",string[tbl]," where px>1.5";"the whole 221-character name, not 79 and \"..\""];
    .qunit.assertEquals[tree~parse r 1;1b;"and it parses back to the same tree"]};

.qt.qetl.qsql.test_a_query_wider_than_2000_columns_is_complete_as_qsql:{[t]
    tree:.qt.qetl.qsql.wide_select 3000;
    r:.qetl.qsql.render tree;
    .qunit.assertEquals[r 0;`qsql;"3000 columns are still qSQL"];
    .qunit.assertEquals[(2000<count r 1;"c2999 from t"~-12#r 1;0<count ss[r 1;".."]);(1b;1b;0b);
        "far past the console's 2000 columns, ending at the last column and the table, with no cut marker"];
    .qunit.assertEquals[tree~parse r 1;1b;"and it parses back to the same tree"]};

.qt.qetl.qsql.test_a_form_unparse_cannot_spell_comes_back_as_the_whole_tree_untruncated:{[t]
    / One symbol vector of 3000 names is a single leaf wider than any console, so
    / unparse's .Q.s1 cuts it - the round trip catches that and the tree is returned.
    syms:.qt.qetl.qsql.names 3000;
    tree:(?;`t;enlist(in;`sym;enlist syms);0b;());
    r:.qetl.qsql.render tree;
    .qunit.assertEquals[r 0;`tree;"not claimed as qSQL"];
    .qunit.assertEquals[(2000<count r 1;r[1] like "*c2999*";r[1] like "*c0*");(1b;1b;1b);
        "the tree is whole: it holds the first and the last name, and runs well past 2000 characters"];
    .qunit.assertEquals[0<count ss[r 1;".."];0b;"no cut marker anywhere in it"]};

.qt.qetl.qsql.test_full_splits_a_vector_wider_than_the_console_into_pieces:{[t]
    v:til 3000;
    s:.qetl.qsql.full v;
    .qunit.assertEquals[(2000<count s;s like "*2999)*");(1b;1b);"all 3000 longs, past the console's cap"];
    .qunit.assertEquals[(.qetl.qsql.full (+;1;2));"(+;1;2)";"a short tree reads as -3! does"]};

.qt.qetl.qsql.test_the_console_width_is_put_back:{[t]
    c:system "c";
    .qetl.qsql.render parse "select from t";
    .qetl.qsql.full til 5000;
    .qunit.assertEquals[system "c";c;"the console is as the caller left it"];
    r:@[.qetl.qsql.wide[{'"boom"}];1;{[e] e}];
    .qunit.assertEquals[(r;system "c");("boom";c);"even when the rendering throws"]};

.qt.qetl.qsql.test_arguments_are_resolved_into_the_query:{[t]
    f:{[syms;from_ts;to_ts] select from trade where sym in syms, time>=from_ts, time<to_ts};
    r:.qetl.qsql.of_call[f[`EURUSD`GBPUSD];.qt.qetl.qsql.w];
    .qunit.assertEquals[r;(`qsql;"select from trade where sym in `EURUSD`GBPUSD,time>=2026.10.09D10:00:00.000000000,time<2026.10.09D11:00:00.000000000");
        "the projection's pairs and the call's timestamps appear as values"];
    .qunit.assertEquals[0<count ss[r 1;"syms"],ss[r 1;"from_ts"],ss[r 1;"to_ts"];0b;"and none of the lambda's parameter names"];
    r1:.qetl.qsql.of_call[f[enlist`EURUSD];.qt.qetl.qsql.w];
    .qunit.assertEquals[(r1 0;0<count ss[r1 1;"in enlist"]);(`qsql;1b);"a one-element vector keeps being a vector"];
    r2:.qetl.qsql.of_call[f[`EURUSD];.qt.qetl.qsql.w];
    .qunit.assertEquals[(r2 0;0<count ss[r2 1;"in `EURUSD,"]);(`qsql;1b);"a symbol atom stays an atom"]};

.qt.qetl.qsql.test_a_lambda_with_every_argument_given_at_the_call:{[t]
    r:.qetl.qsql.of_call[{[a;b] select from t where x>a, y<b};1 2];
    .qunit.assertEquals[r;(`qsql;"select from t where x>1,y<2");"no projection: the call's arguments fill the parameters"];
    r:.qetl.qsql.of_call[{[a;b] select from t where x>a};enlist 5];
    .qunit.assertEquals[r 0;`lambda;"an argument count that does not match the parameters is reported, not guessed"]};

/ No symbol in a tree that names one of `f`'s parameters: what a pasted text
/ would leave unbound.
.qt.qetl.qsql.free_params:{[f;tree]
    walk:{[x] $[-11h=type x; enlist x; 0h=type x; raze .z.s each x; 99h=type x; .z.s value x; `symbol$()]};
    ((value f) 1) inter walk tree}

.qt.qetl.qsql.test_a_multi_statement_body_renders_its_queries_not_the_program:{[t]
    f:{[lo] t:select from trades where x>lo; select from t where y<1};
    r:.qetl.qsql.of_call[f;enlist 5];
    .qunit.assertEquals[r 0;`lambda_partial;"two statements are not one query to paste (#3029), and the second reads a local the far side holds"];
    .qunit.assertEquals[r 1;"select from trades where x>5; select from t where y<1";"so its queries, the argument in, the local kept as written - never the \";\"[..] call unparse spells a statement list as (#3140)"];
    g:{[a] b:a+1; b*2};
    .qunit.assertEquals[2#.qetl.qsql.of_call[g;enlist 5];(`lambda;.qetl.qsql.full (g;enlist 5));"a body with no query is the lambda's text and its arguments, in full"]};

.qt.qetl.qsql.test_a_returned_expression_is_rendered_as_that_expression:{[t]
    r:.qetl.qsql.of_call[{[lo] :select from trades where x>lo};enlist 5];
    .qunit.assertEquals[r;(`qsql;"select from trades where x>5");"a one-statement `:x` body reads as x, not as \":\"[..]"]};

.qt.qetl.qsql.test_an_argument_with_no_literal_is_the_whole_tree_never_its_name:{[t]
    f:{[s] select from trades where sym in s};
    cases:(`symbol$();`long$();(1;`a);([] x:1 2));
    r:{[f;v] .qetl.qsql.of_call[f;enlist v]}[f] each cases;
    .qunit.assertEquals[r[;0];4#`tree;"an empty vector, a general list and a table are not claimed as qSQL (#3029)"];
    want:{[f;v] .qetl.qsql.full .qetl.qsql.subst[(enlist `s)!enlist v;parse "select from trades where sym in s"]}[f] each cases;
    .qunit.assertEquals[r[;1];want;"each is the whole tree, the value standing where s did"];
    .qunit.assertEquals[r[0;1];"(?;`trades;,,(in;`sym;`symbol$());0b;())";"so the empty vector reads as itself"];
    .qunit.assertEquals[r[1;1] like "*`long$()*";1b;"whatever its type"]};

.qt.qetl.qsql.test_a_tree_or_lambda_carries_a_replay_that_values_back_to_the_arguments:{[t]
    tbl:([] sym:`a`b; px:1.5 2.5);
    r:.qetl.qsql.of_call[{[t;lo] select from t where px>lo};(tbl;2f)];
    .qunit.assertEquals[r 0;`tree;"a table argument has no literal, so the whole tree"];
    .qunit.assertEquals[count r;3;"and a replay beside the form and the text"];
    .qunit.assertEquals[value r 2;(tbl;2f);"value of the replay is the arguments, the table included"];
    .qunit.assertEquals[(r 2) like "-9!0x*";1b;"spelt as the serialized bytes"];
    f:{[lo] x:select from trades where x>lo; select from x where y<1};
    lam:.qetl.qsql.of_call[f;enlist 5];
    .qunit.assertEquals[(lam 0;value lam 2);(`lambda_partial;enlist 5);"a lambda's queries are replayable too"];
    g:.qetl.qsql.of_call[{[s] select from trades where sym in s};enlist `symbol$()];
    .qunit.assertEquals[value g 2;enlist `symbol$();"an empty typed vector keeps its type"];
    .qunit.assertEquals[count .qetl.qsql.of_call[{[a;b] select from t where x>a, y<b};1 2];2;"qSQL needs no replay: its text is the query"]};

.qt.qetl.qsql.test_a_literal_that_does_not_parse_back_is_the_whole_tree:{[t]
    r:.qetl.qsql.of_call[{[g] select from trades where id=g};enlist 0Ng];
    .qunit.assertEquals[r 0;`tree;"a guid's text is no literal q reads back, so the parse-back check refuses it"]};

.qt.qetl.qsql.test_an_unused_argument_with_no_literal_costs_nothing:{[t]
    r:.qetl.qsql.of_call[{[lo;unused_x] select from trades where x>lo};(5;())];
    .qunit.assertEquals[r;(`qsql;"select from trades where x>5");"a parameter the body never names does not cost the rendering"]};

.qt.qetl.qsql.test_qsql_text_parses_back_with_no_free_parameter:{[t]
    fs:({[s;lo] select from trades where sym in s, x>lo};{[s;lo] select from trades where sym in s, x>lo};
        {[s;lo] select from trades where sym in s, x>lo};{[lo] :select from trades where x>lo});
    as:((`EURUSD`GBPUSD;5);(enlist `EURUSD;5);(`EURUSD;2026.10.09D10:00:00.000000000);enlist 5);
    r:.qetl.qsql.of_call'[fs;as];
    .qunit.assertEquals[r[;0];4#`qsql;"each is qSQL"];
    trees:{[f;a] b:.qetl.qsql.body f; tr:parse b 1; tr:$[.qetl.qsql.returns tr; last tr; tr];
        .qetl.qsql.quote .qetl.qsql.subst[(b 0)!.qetl.qsql.embed each a;tr]}'[fs;as];
    .qunit.assertEquals[(parse each r[;1])~'trees;1111b;"and each text parses back to the tree the call ran"];
    .qunit.assertEquals[raze .qt.qetl.qsql.free_params'[fs;parse each r[;1]];`symbol$();"naming none of its lambda's parameters"]};

.qt.qetl.qsql.test_without_unparse_the_query_is_the_whole_tree:{[t]
    keep:.qetl.qsql.available;
    .qetl.qsql.available:{[] 0b};
    r:@[.qetl.qsql.render;parse "select from t where x>1";{[e] e}];
    .qetl.qsql.available:keep;
    .qunit.assertEquals[r 0;`tree;"a release without lib/ degrades to the tree"];
    .qunit.assertEquals[r 1;.qetl.qsql.full parse "select from t where x>1";"complete, not cut"]};

/ --- the TRACE hook in source_fetch.q ---------------------------------

.qt.qetl.qsql.logged:.qt.support.captured_log[1b]
.qt.qetl.qsql.silent:.qt.support.captured_log[0b]

.qt.qetl.qsql.fake_handle:{value x}

.qt.qetl.qsql.query:{[]
    .qetl.source.ipc[.qt.qetl.qsql.fake_handle;{[syms;a;b] ([] sym:syms)}[`EURUSD`GBPUSD];.qt.qetl.qsql.w 0;.qt.qetl.qsql.w 1]}

.qt.qetl.qsql.test_trace_shows_the_query_with_its_values:{[t]
    lines:.qt.qetl.qsql.logged {.qt.qetl.qsql.query[]};
    sent:(first lines)[3];
    .qunit.assertEquals[(sent`qsql_form;sent`qsql);(`qsql;"([]sym:`EURUSD`GBPUSD)");
        "the traced query carries the currency pairs as values"];
    .qunit.assertEquals[0<count ss[sent`call;"syms"];1b;"the lambda text stays as it was"]};

.qt.qetl.qsql.test_trace_off_emits_nothing_and_renders_nothing:{[t]
    keep:.qetl.qsql.of_call;
    `.qt.qetl.qsql.hits set 0;
    .qetl.qsql.of_call:{[f;a] .qt.qetl.qsql.hits+:1; (`qsql;"")};
    lines:.qt.qetl.qsql.silent {.qt.qetl.qsql.query[]};
    .qetl.qsql.of_call:keep;
    .qunit.assertEquals[(count lines;.qt.qetl.qsql.hits);(0;0);"no line, and the query is never even rendered"]};

.qt.qetl.qsql.test_no_credential_reaches_the_log:{[t]
    canary:"alice:s3cr3tpw";
    setenv[`UQF_SOURCE_CRED_DEMO_DEALS;"db.internal.example:5010:",canary];
    / The far side: the fixture's rows in the window it was sent, so the fetch succeeds.
    `.qt.qetl.qsql.h set {[msg] select deal_id, deal_time, sym, side:(`sell`buy) "j"$side>0, notional, rate from .qpipe.source.demo_deals.fixture[] where deal_time>=msg 1, deal_time<msg 2};
    lines:@[.qt.qetl.qsql.logged;{
        `.qt.qetl.qsql.cred set .qetl.source.require_credentials `demo_deals;
        `.qt.qetl.qsql.r set .qetl.source.fetch_window[`demo_deals;.qt.qetl.qsql.h;2026.09.11D00:00;2026.09.12D00:00]};
        {[e] setenv[`UQF_SOURCE_CRED_DEMO_DEALS;""]; 'e}];
    setenv[`UQF_SOURCE_CRED_DEMO_DEALS;""];
    .qunit.assertEquals[(.qt.qetl.qsql.cred;.qt.qetl.qsql.r 0;count .qt.qetl.qsql.r 1);("db.internal.example:5010:",canary;`live;1);
        "the credential was set and read, and the fetch ran live and returned the window's deal"];
    all_text:raze {.qetl.log.value1 x} each lines;
    .qunit.assertTrue[0<count lines;"something was traced"];
    .qunit.assertEquals[(0<count ss[all_text;"s3cr3tpw"];0<count ss[all_text;"alice"];0<count ss[all_text;"db.internal"]);(0b;0b;0b);
        "neither password, user nor host appears in any line"];
    sent:first lines where lines[;2]~\:"query sent";
    .qunit.assertTrue[`qsql in key sent 3;"the query itself is traced beside them"]};

.qt.qetl.qsql.test_a_rendering_that_throws_does_not_cost_the_query:{[t]
    keep:.qetl.qsql.of_call;
    .qetl.qsql.of_call:{[f;a] '"render broke"};
    lines:.qt.qetl.qsql.logged {`.qt.qetl.qsql.r set .qt.qetl.qsql.query[]};
    .qetl.qsql.of_call:keep;
    .qunit.assertEquals[.qt.qetl.qsql.r;([] sym:`EURUSD`GBPUSD);"the rows still come back"];
    .qunit.assertEquals[((first lines)[3])`qsql_form;`error;"and the trace says its rendering failed"]};

/ ---------------------------------------------------------------- #3140: a lambda's queries, folded and tidied

/ The shape most sources send: a read assigned to a local, then post-processing.
.qt.qetl.qsql.source_read:{[from_ts;to_ts]
    r:`time xasc select time, venue, sym, bid_prices, ask_prices from `crypto_book
        where date within `date$(from_ts;to_ts-1), time>=from_ts, time<to_ts;
    flip {[c] $[(abs type c) within 20 76h; value c; c]} each flip r}

.qt.qetl.qsql.test_a_source_read_in_several_statements_renders_its_select_with_the_window_in:{[t]
    r:.qetl.qsql.of_call[.qt.qetl.qsql.source_read;(2026.09.22D10:00;2026.09.22D11:01)];
    .qunit.assertEquals[r 0;`lambda_qsql;"the query of a multi-statement body, every name resolved"];
    .qunit.assertEquals[r 1;"select time,venue,sym,bid_prices,ask_prices from `crypto_book where date within 2026.09.22 2026.09.22,time>=2026.09.22D10:00:00.000000000,time<2026.09.22D11:01:00.000000000";
        "the cast folded to the dates it means, the bounds as values, the comparison infix, the columns once"];
    .qunit.assertEquals[0<count ss[r 1;"from_ts"],ss[r 1;"to_ts"];0b;"no parameter name in the text"];
    .qunit.assertEquals[value r 2;(2026.09.22D10:00;2026.09.22D11:01);"and a replay, since the text is a part of the program"]};

.qt.qetl.qsql.test_folding_evaluates_only_literals_and_pure_primitives:{[t]
    .qunit.assertEquals[.qetl.qsql.fold parse "x within `date$(2026.09.22D10:00;2026.09.22D11:00-1)";(within;`x;2026.09.22 2026.09.22);"a cast of literals is its value"];
    .qunit.assertEquals[.qetl.qsql.fold parse "x>y+1";parse "x>y+1";"a column is a name, so nothing around it folds"];
    .qunit.assertEquals[.qetl.qsql.fold parse "x>count t";parse "x>count t";"count is not a pure primitive here: it could read a table"];
    p:parse "exec a from t";
    .qunit.assertEquals[.qetl.qsql.fold p;p;"a column list stays a list of names, not a quoted symbol"]};

.qt.qetl.qsql.test_rendering_a_query_never_calls_the_handle:{[t]
    `.qt.qetl.qsql.calls set 0;
    h:{[msg] `.qt.qetl.qsql.calls set 1+.qt.qetl.qsql.calls; ()};
    was:.qetl.log.queries_enabled;
    `.qetl.log.queries_enabled set 1b;
    r:@[{[h] (1b;.qetl.source.ipc[h;.qt.qetl.qsql.source_read;2026.09.22D10:00;2026.09.22D11:01])};h;{[e] (0b;e)}];
    `.qetl.log.queries_enabled set was;
    .qunit.assertEquals[first r;1b;"the query was sent and logged"];
    .qunit.assertEquals[.qt.qetl.qsql.calls;1;"the handle was called once - to send the query; rendering it for the log never touches it"]};

.qt.qetl.qsql.test_exec_is_spelt_exec_inside_an_expression:{[t]
    r:.qetl.qsql.of_call[{[x] first exec t from select t:max time from `crypto_book};enlist (::)];
    .qunit.assertEquals[r;(`qsql;"first[exec t from select t:max[time] from `crypto_book]");"exec, not ?[...] - its column list is no longer narrowed to a quoted symbol"]};

.qt.qetl.qsql.test_a_tidy_spelling_is_kept_only_when_it_parses_back:{[t]
    q:parse "select from t where (a+b)>=c";
    .qunit.assertEquals[.qetl.qsql.tidy[q;.unparse.unparse q];.unparse.unparse q;"a+b>=c would read a+(b>=c), so >=[a+b;c] stays a call"];
    .qunit.assertEquals[.qetl.qsql.infix "f[x;>=[a;b];<>[c;d]]";"f[x;a>=b;c<>d]";"every simple comparison call is written infix"]};

/ Every ipc source's real query, captured by a handle that records what would be sent and runs nothing, then rendered.
.qt.qetl.qsql.captured:()

.qt.qetl.qsql.capture_queries:{[]
    `.qt.qetl.qsql.captured set ();
    h:{[msg] `.qt.qetl.qsql.captured set .qt.qetl.qsql.captured,enlist msg; '"captured, not run"};
    ipc:exec name from (0!.qetl.source.sources) where transport=`ipc;
    {[h;n] @[{[q;h] q[h;2026.09.22D10:00;2026.09.22D11:00]}[(.qetl.source.sources n)`query];h;{[e] ()}]}[h] each ipc;
    .qt.qetl.qsql.captured}

.qt.qetl.qsql.test_every_ipc_sources_query_renders_with_its_window_in:{[t]
    cap:.qt.qetl.qsql.capture_queries[];
    .qunit.assertTrue[20<count cap;"the tree's ipc sources each sent a query to the recording handle"];
    / a query that calls a function on the far side ({[a] .qetl.mapped.win.market_events a}) holds no qSQL to render: only those that do count
    cap:cap where {[m] b:.qetl.qsql.bind[first m;1_m]; 0<count .qetl.qsql.queries @[parse;last .qetl.qsql.body first b;{[e] ()}]} each cap;
    .qunit.assertTrue[20<count cap;"most of them select, exec, update or delete"];
    r:{[m] .qetl.qsql.of_call[first m;1_m]} each cap;
    .qunit.assertTrue[all r[;0] in `qsql`call`lambda_qsql`lambda_partial;"none is left as the lambda's text and its arguments, or a bare tree"];
    params:{[m] b:.qetl.qsql.bind[first m;1_m]; (value first b) 1} each cap;
    / the names in the parsed text, not substrings of it: a parameter `ven` is not in `venue`
    named:{[ps;txt] ps inter @[{.qetl.qsql.names parse x};txt;{[e] `symbol$()}]}'[params;r[;1]];
    .qunit.assertEquals[distinct raze named;`symbol$();"no text names a parameter of its lambda: every one ran on a value, and the value is in the text"];
    .qunit.assertTrue[all {[x] @[{parse x;1b};x;{[e] 0b}]} each r[;1] where r[;0] in `qsql`lambda_qsql;"and every fully resolved text parses"]};

/ #3260 COREB-12: a projection with a gap BEFORE a fixed argument. The gap is q's elided value, which
/ handed to a function of two makes a projection: the arguments came back as a list of them.
.qt.qetl.qsql.test_a_projection_with_a_leading_gap_binds_in_q_order:{[t]
    p:{[a;b;c] (a;b;c)}[;1.5;];
    .qunit.assertEquals[last .qetl.qsql.bind[p;(0.5;`EURUSD)];(0.5;1.5;`EURUSD);"the gaps filled in order, as q applies it"];
    .qunit.assertEquals[last .qetl.qsql.bind[{[a;b;c] (a;b;c)}[;1.5];(0.5;`EURUSD)];(0.5;1.5;`EURUSD);"and a call past the last gap appends"];
    r:.qetl.qsql.of_call[{[a;b;c] select from trade where px within (a;b), sym=c}[;1.5];(0.5;`EURUSD)];
    .qunit.assertEquals[r;(`qsql;"select from trade where px within 0.5 1.5,sym=`EURUSD");"rendered as the query that runs"]};

/ A fixed unary primitive is no gap, though it is of the same type.
.qt.qetl.qsql.test_a_fixed_primitive_argument_is_not_taken_for_a_gap:{[t]
    .qunit.assertEquals[last .qetl.qsql.bind[{[a;f;c] (a;f;c)}[;neg;];(1;2)];(1;neg;2);"neg stays where it was fixed"]};
