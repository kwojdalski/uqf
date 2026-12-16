/ test_query_log.q - the query switch and its one road (.qetl.log.queries,
/ .qetl.query.run): a wired site logs one line whose text parses back to the
/ query that ran; with the switch off nothing is rendered; no credential
/ reaches a line.

/ Every line `f` logs with the queries switch on and TRACE off, context merged.
/ The switch goes off however `f` ends; an error in it is rethrown, as
/ captured_log rethrows it.
.qt.qetl.query.logged:{[f]
    .qetl.log.queries 1b;
    r:@[{(1b;.qt.support.captured_log[0b;x])};f;{[e] (0b;e)}];
    .qetl.log.queries 0b;
    if[not first r; 'last r];
    last r}

.qt.qetl.query.fake_handle:{value x}

.qt.qetl.query.tbl:([] x:1 2 3 4)

.qt.qetl.query.test_a_local_query_logs_one_line_that_parses_back_to_it:{[t]
    / The table by its name, as a partition is read by its path: a name is a literal.
    lines:.qt.qetl.query.logged {`.qt.qetl.query.r set .qetl.query.local[`storage;{[t;lo] select from t where x>lo};(`.qt.qetl.query.tbl;2)]};
    f:(first lines)[3];
    .qunit.assertEquals[(count lines;(first lines)[1];(first lines)[2]);(1;`storage;"query");"one INFO line on the storage channel"];
    .qunit.assertEquals[(f`qsql_form;f`qsql;f`target;f`rows);(`qsql;"select from `.qt.qetl.query.tbl where x>2";`local;2);
        "the query as qSQL with its arguments as values, where it ran, and the rows"];
    .qunit.assertEquals[parse f`qsql;parse "select from `.qt.qetl.query.tbl where x>2";"the text parses back to the query that ran"];
    .qunit.assertEquals[(value f`qsql;.qt.qetl.query.r);2#enlist select from .qt.qetl.query.tbl where x>2;
        "and pasted, it returns what the query returned"]};

.qt.qetl.query.test_a_query_on_a_table_value_logs_the_whole_tree_not_a_name:{[t]
    / The table itself has no literal: the line is the whole tree, never "select from t" (#3029).
    lines:.qt.qetl.query.logged {.qetl.query.local[`storage;{[t;lo] select from t where x>lo};(.qt.qetl.query.tbl;2)]};
    f:(first lines)[3];
    .qunit.assertEquals[(f`qsql_form;f`rows);(`tree;2);"form tree, and the rows it returned"];
    .qunit.assertEquals[f`qsql;.qetl.qsql.full (?;.qt.qetl.query.tbl;enlist enlist (>;`x;2);0b;());
        "the tree with the table and the bound standing where t and lo did"]};

.qt.qetl.query.test_a_remote_query_names_the_process_not_the_handle:{[t]
    lines:.qt.qetl.query.logged {.qetl.source.ipc[.qt.qetl.query.fake_handle;{[a;b] ([] x:a,b)};1;2]};
    f:(first lines)[3];
    .qunit.assertEquals[(count lines;f`transport;f`target;f`rows);(1;`ipc;`remote;2);
        "the switch alone logs one line, after the query, with no TRACE pair"];
    .qunit.assertEquals[parse f`qsql;parse "([] x:1,2)";"the rendering parses back to the lambda's body with its arguments"]};

.qt.qetl.query.test_a_failing_query_is_logged_and_rethrown:{[t]
    lines:.qt.qetl.query.logged {@[.qetl.source.ipc[{'"source down"};{[a;b] a};1;];2;{`.qt.qetl.query.err set x}]};
    .qunit.assertEquals[(((first lines)[0 2]);(first lines)[3]`error;.qt.qetl.query.err);((`WARNING;"query failed");"source down";"source down");
        "a WARNING with the error, and the caller still gets it"]};

.qt.qetl.query.test_a_gateway_request_is_described_not_rendered_as_qsql:{[t]
    / A stand-in gateway handle: like a real one it takes ONE message, here
    / (`.dataaccess.getdata;request), records the request and answers a table.
    `.qt.qetl.query.gw set {[msg] `.qt.qetl.query.gw_req set msg 1; ([] deal_id:1 2 3j)};
    `.qt.qetl.query.reader set .qetl.verify.getdata_reader[.qt.qetl.query.gw;0D01];
    lines:.qt.qetl.query.logged {`.qt.qetl.query.r set .qt.qetl.query.reader[`demo_deals;2026.09.10D00:00;2026.09.11D00:00]};
    f:(first lines)[3];
    req:`tablename`starttime`endtime!(`demo_deals;2026.09.10D00:00;2026.09.11D01:00);
    .qunit.assertEquals[.qt.qetl.query.gw_req;req;"the gateway was asked for the table, the window padded by an hour"];
    .qunit.assertEquals[(count lines;(first lines)[0 2];f`qsql_form;f`transport;f`rows;.qt.qetl.query.r);
        (1;(`INFO;"query");`getdata;`gateway;3;([] deal_id:1 2 3j));
        "the read through the gateway is one logged query, with the rows it really returned"];
    .qunit.assertEquals[f`qsql;".dataaccess.getdata ",.qetl.log.value1 req;"described as the request it sent, which names the table"]};

.qt.qetl.query.test_with_the_switch_off_nothing_is_rendered_or_logged:{[t]
    keep:.qetl.qsql.of_call;
    `.qt.qetl.query.hits set 0;
    .qetl.qsql.of_call:{[f;a] .qt.qetl.query.hits+:1; (`qsql;"")};
    before:.qetl.log.request_seq;
    lines:.qt.support.captured_log[0b;{`.qt.qetl.query.r set .qetl.query.local[`storage;{[t;lo] select from t where x>lo};(.qt.qetl.query.tbl;2)]}];
    .qetl.qsql.of_call:keep;
    .qunit.assertEquals[(count lines;.qt.qetl.query.hits;.qetl.log.request_seq;count .qt.qetl.query.r);(0;0;before;2);
        "no line, the renderer never called, nothing numbered, and the rows come back"]};

/ A stand-in for demo_deals' far side: the fixture's rows in the window the
/ query was sent, (lambda;from_ts;to_ts) - so a live fetch really returns rows.
.qt.qetl.query.deals_handle:{[msg] select deal_id, deal_time, sym, side:(`sell`buy) "j"$side>0, notional, rate from .qpipe.source.demo_deals.fixture[] where deal_time>=msg 1, deal_time<msg 2}

.qt.qetl.query.test_no_credential_reaches_a_line:{[t]
    canary:"alice:s3cr3tpw";
    cred:"db.internal.example:5010:",canary;
    setenv[`UQF_SOURCE_CRED_DEMO_DEALS;cred];
    / DEBUG on too, so the credential lookup's own line is among those searched.
    lines:@[.qt.qetl.query.logged;{
        .qetl.log.debug[1b];
        `.qt.qetl.query.cred set .qetl.source.require_credentials `demo_deals;
        `.qt.qetl.query.r set .qetl.source.fetch_window[`demo_deals;.qt.qetl.query.deals_handle;2026.09.11D00:00;2026.09.12D00:00];
        .qetl.log.debug[0b]};{[e] .qetl.log.debug[0b]; setenv[`UQF_SOURCE_CRED_DEMO_DEALS;""]; 'e}];
    setenv[`UQF_SOURCE_CRED_DEMO_DEALS;""];
    .qunit.assertEquals[.qt.qetl.query.cred;cred;"the source's credential was set and read"];
    .qunit.assertEquals[(.qt.qetl.query.r 0;count .qt.qetl.query.r 1);(`live;1);"and the fetch ran live, returning the window's one deal"];
    ql:lines where lines[;2]~\:"query";
    .qunit.assertEquals[(count ql;ql[0;3]`rows);(1;1);"one query line, counting that row"];
    / qsql, or lambda under the whole-suite coverage run: its instrumented copy of the source's query has the
    / probes' extra statements, which #3029 rightly labels lambda; what this test holds is that nothing leaks
    .qunit.assertTrue[(ql[0;3]`qsql_form) in `qsql`lambda;"rendered as the query that ran"];
    .qunit.assertTrue[any lines[;2]~\:"credential lookup";"the credential lookup itself was logged"];
    all_text:raze {.qetl.log.value1 x} each lines;
    .qunit.assertEquals[(0<count ss[all_text;"s3cr3tpw"];0<count ss[all_text;"alice"];0<count ss[all_text;"db.internal"]);(0b;0b;0b);
        "neither password, user nor host appears in any line"]};

.qt.qetl.query.test_the_target_is_a_name_never_a_handle:{[t]
    .qunit.assertEquals[.qetl.query.target_of 7i;`remote;"a handle the server table does not know is `remote, not its number"]};

/ The as-of search and its date-only reads are on the road (#3000, #3001): each partition read is a logged query, and the search is one more
/ that DESCRIBES itself - the table, the keys, the as-of column, the match, the probes - with the books it matched as the line's rows.
.qt.qetl.query.test_the_as_of_search_logs_its_description_and_the_partition_reads_beneath_it:{[t]
    rows:([] sym:3#`BTC; source:`x`x`y; source_time:2026.09.17D10:00:00 2026.09.17D10:00:05 2026.09.17D10:00:01; bid:100 101 99f; ask:102 103 101f; clock:3#`venue);
    had:$[`market_data in key `.; (1b;get `market_data); (0b;::)];
    `market_data set .qt.support.stand_in_market_data rows;
    `.qt.qetl.query.arg set `order`probes`read_from`skew`venues!(`sym`source`source_time;([] sym:2#`BTC; time:2026.09.17D10:00:03 2026.09.17D10:00:06);2026.09.17D00:00:00;1;`all);
    lines:.qt.qetl.query.logged {`.qt.qetl.query.books set .qetl.mapped.tob_at .qt.qetl.query.arg};
    $[first had; `market_data set last had; ![`.;();0b;enlist `market_data]];
    mine:lines where {x[3][`qsql_form]=`asof} each lines;
    .qunit.assertEquals[count mine;1;"one description line for the search"];
    f:(first mine)[3];
    .qunit.assertEquals[f`qsql;"as-of search of market_data: keys sym, source; as-of column source_time; match none; probes 2";"it says what was asked"];
    .qunit.assertEquals[f`rows;count .qt.qetl.query.books;"and the books it matched are its rows"];
    .qunit.assertTrue[(count lines)>1;"the date-only partition read beneath it is a logged query of its own"]}

/ #3404 COREB3-5: a source with supporting inputs returns a dictionary of tables; its rows are theirs.
.qt.qetl.query.test_a_dictionary_of_tables_logs_the_rows_of_its_tables:{[t]
    lines:.qt.qetl.query.logged {.qetl.query.local[`storage;{[a] `trades`quotes!(([] px:1000#1f);([] bid:500#1f))};enlist 0]};
    .qunit.assertEquals[(first lines)[3]`rows;1500;"1000 + 500 rows, not the 2 inputs"];
    .qunit.assertEquals[.qetl.query.rows ([k:1 2] v:3 4);2;"a keyed table counts its rows"]};

/ #3404 COREB3-14: a local source's line names the HDB and the query, not the reader projection's body.
.qt.qetl.query.test_a_local_source_line_names_the_hdb_not_the_reader_body:{[t]
    lines:.qt.qetl.query.logged {.qetl.source.local[`:/no/such/hdb;{[read;a;b] ([] x:a,b)};1;2]};
    f:(first lines)[3];
    .qunit.assertEquals[(f`qsql_form;f`qsql);(`local;"hdb [1; 2) through {[read;a;b] ([] x:a,b)}");"the HDB's name, the bounds and the query's text"];
    .qunit.assertFalse[f[`qsql] like "*local_read*";"no reader body"]};
