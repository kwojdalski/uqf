// test_attached_forced.q - the --any-writer path keeps the completed-history fence (#1866):
// scripts/jobs/attached_forced.q. Load qunit.q and support.q first.
//
// The writer is a local function that evaluates each message the way the remote q process would,
// into a directory of its own, so what was and was not sent is read back from disk.

system "l scripts/jobs/attached_forced.q";
system "l scripts/jobs/attached_lib.q";

.qt.qetl.attached_forced.root:`:build/test_attached_forced

/ The message the manager sends, evaluated here; every call is recorded.
.qt.qetl.attached_forced.calls:()
.qt.qetl.attached_forced.call:{[m] `.qt.qetl.attached_forced.calls set .qt.qetl.attached_forced.calls,enlist first m; value m}

.qt.qetl.attached_forced.bounds:{[] `max_date`destination!(2026.09.12;`dest_forced)}

.qt.qetl.attached_forced.manager:{[]
    system "rm -rf build/test_attached_forced; mkdir -p build/test_attached_forced";
    `.qt.qetl.attached_forced.calls set ();
    `.qdev.attached.forced_dates set `date$();
    .qdev.attached.forced_manager[.qt.qetl.attached_forced.call;.qt.qetl.attached_forced.root;`deal_time;.qt.qetl.attached_forced.bounds[]]}

.qt.qetl.attached_forced.rows:{[ts] ([] deal_time:ts; sym:count[ts]#`EURUSD; px:count[ts]#1.5)}

.qt.qetl.attached_forced.test_a_row_on_the_max_date_is_written:{[t]
    m:.qt.qetl.attached_forced.manager[];
    n:m[`write][`deals;.qt.qetl.attached_forced.rows enlist 2026.09.12D23:59:59.000000000];
    .qunit.assertEquals[n;1;"the last completed date is writable"];
    .qunit.assertTrue[not ()~key .Q.par[.qt.qetl.attached_forced.root;2026.09.12;`deals];"and its partition is on disk"]};

.qt.qetl.attached_forced.test_completed_history_rows_are_written_across_dates:{[t]
    m:.qt.qetl.attached_forced.manager[];
    n:m[`write][`deals;.qt.qetl.attached_forced.rows 2026.09.10D08:00:00.000000000 2026.09.11D08:00:00.000000000 2026.09.11D09:00:00.000000000];
    .qunit.assertEquals[n;3;"every row of completed history is appended"];
    .qunit.assertEquals[count .qt.qetl.attached_forced.calls;2;"one call per date"]};

.qt.qetl.attached_forced.test_a_row_after_the_max_date_is_refused_with_the_scoped_message:{[t]
    m:.qt.qetl.attached_forced.manager[];
    batch:.qt.qetl.attached_forced.rows 2026.09.11D08:00:00.000000000 2026.09.13D00:00:00.000000000;
    .qunit.assertThrows[{x[0][`write][`deals;x 1]};(m;batch);"hdb_scoped: deals would write 2026.09.13 into dest_forced, whose completed history ends 2026.09.12 - later dates belong to the native writers and end of day";
        "the message is the scoped writer's"];
    .qunit.assertEquals[count .qt.qetl.attached_forced.calls;0;"refused before anything was sent, the completed-history row included"]};

.qt.qetl.attached_forced.test_the_check_is_the_scoped_writers:{[t]
    / the forced path and the scoped writer give one message from one function
    b:`max_date`deadline`destination!(2026.09.12;2099.01.01D00:00:00.000000000;`dest_forced);
    batch:.qt.qetl.attached_forced.rows enlist 2026.09.13D00:00:00.000000000;
    forced:.[{.qetl.io.scoped_check_date[x;`deal_time;`deals;y;0Np]};(b;batch);{[e] e}];
    scoped:.[{.qetl.io.scoped_check[x;`deal_time;`deals;y;0Np]};(b;batch);{[e] e}];
    .qunit.assertEquals[forced;scoped;"scoped_check applies the same date check"]};

/ --- the end-of-run sort, and the -max_date bound (#1891) --------------------

.qt.qetl.attached_forced.test_finish_sorts_each_written_date_by_sym_then_time:{[t]
    m:.qt.qetl.attached_forced.manager[];
    had:`dataset in key `.qdev.attached;
    was:@[value;`.qdev.attached.dataset;`];
    `.qdev.attached.dataset set `deals;
    rows:([] deal_time:2026.09.11D09:00:00.000000000 2026.09.11D08:00:00.000000000 2026.09.11D07:00:00.000000000 2026.09.10D08:00:00.000000000;
        sym:`GBPUSD`EURUSD`GBPUSD`EURUSD; px:1.1 1.2 1.3 1.4);
    m[`write][`deals;rows];
    r:@[{(1b;x[`finish][])};m;{[e] (0b;e)}];
    $[had; `.qdev.attached.dataset set was; ![`.qdev.attached;();0b;enlist `dataset]];
    if[not first r; 'last r];
    p:get ` sv .Q.par[.qt.qetl.attached_forced.root;2026.09.11;`deals],`;
    .qunit.assertEquals[last r;2;"both dates written are sorted, and counted"];
    .qunit.assertEquals[(value p`sym;`#p`time);(`EURUSD`GBPUSD`GBPUSD;2026.09.11D08:00:00.000000000 2026.09.11D07:00:00.000000000 2026.09.11D09:00:00.000000000);
        "by sym, then time within a sym - a finished partition's order"];
    .qunit.assertEquals[.qdev.attached.forced_dates;`date$();"the dates sent are forgotten once sorted"];
    .qunit.assertEquals[attr p`sym;`p;"p# is back on sym"]};

.qt.qetl.attached_forced.test_max_date_is_the_date_the_command_line_gave:{[t]
    .qunit.assertEquals[.qdev.attached.forced_max_date .Q.opt ("-max_date";"2026.09.12");2026.09.12;"read as a date, from the parsed command line"]};

.qt.qetl.attached_forced.test_a_max_date_that_is_not_a_date_is_refused:{[t]
    / a null bound would refuse nothing: every row would pass the fence
    .qunit.assertThrows[.qdev.attached.forced_max_date;.Q.opt ("-max_date";"yesterday");
        "attached_backfill: -max_date yesterday is not a date";"named, not taken as null"]};

/ --- a batch that does not match the native table writes nothing (#2194) -----

/ Does text contain the fragment? (like is 'nyi on KDB-X for several wildcards)
.qt.qetl.attached_forced.has:{[text;frag] 0<count ss[text;frag]}

/ Every file under the root with its size and bytes, and the sym file: "unchanged" means the same bytes.
.qt.qetl.attached_forced.fingerprint:{[root]
    p:1_string root;
    files:system"find ",p," -type f | sort";
    files!{read1 hsym `$x} each files}

.qt.qetl.attached_forced.native:{[]
    system "rm -rf build/test_attached_forced; mkdir -p build/test_attached_forced";
    db:.qt.qetl.attached_forced.root;
    native:([] sym:`EURUSD`GBPUSD; time:2026.09.01D10:00:00.000000000 2026.09.01D11:00:00.000000000; px:1.1 1.3; qty:100 200);
    (` sv .Q.par[db;2026.09.01;`fx],`) set .Q.en[db;native];
    db}

.qt.qetl.attached_forced.test_a_long_against_float_batch_is_refused_and_the_partition_is_untouched:{[t]
    db:.qt.qetl.attached_forced.native[];
    before:.qt.qetl.attached_forced.fingerprint db;
    rows:([] sym:enlist `USDJPY; time:enlist 2026.09.01D12:00:00.000000000; px:enlist 150.1; qty:enlist 5f);
    err:.[.qdev.attached.forced_append;(db;2026.09.01;`fx;rows);{[e] e}];
    .qunit.assertTrue[10h=type err;"it throws"];
    .qunit.assertTrue[.qt.qetl.attached_forced.has[err;"attached_forced: the batch does not match the native table"] and .qt.qetl.attached_forced.has[err;"nothing was written"];"with the named error"];
    .qunit.assertTrue[.qt.qetl.attached_forced.has[err;"qty: native j, batch f"];"which lists the column with its native and its batch type"];
    .qunit.assertEquals[.qt.qetl.attached_forced.fingerprint db;before;"every byte of the native HDB is as it was, the sym file included"]};

.qt.qetl.attached_forced.test_a_batch_that_matches_is_still_appended:{[t]
    db:.qt.qetl.attached_forced.native[];
    rows:([] sym:enlist `USDJPY; time:enlist 2026.09.01D12:00:00.000000000; px:enlist 150.1; qty:enlist 5);
    .qunit.assertEquals[.qdev.attached.forced_append[db;2026.09.01;`fx;rows];1;"one row appended"];
    .qunit.assertEquals[count get ` sv .Q.par[db;2026.09.01;`fx],`qty;3;"qty holds all three rows"];
    .qunit.assertEquals[type get ` sv .Q.par[db;2026.09.01;`fx],`qty;7h;"and is still a long vector"]};

/ The writer runs none of our code, so the refusal travels with the call: a date whose offline compression is unfinished takes no -force
/ append (its recovery would put the old rows back over the new ones); once the entry is gone, or says installed, it does.
.qt.qetl.attached_forced.test_a_forced_append_is_refused_while_an_offline_compression_is_unfinished:{[t]
    db:.qt.qetl.attached_forced.native[];
    j:(first system"mktemp -d"),"/journal/fx.json"; system"mkdir -p ","/" sv -1_"/" vs j; (hsym `$j) 0: enlist "{\"state\":\"installing\"}";
    mk:.qetl.io.compress_marker[db;2026.09.01;`fx]; system"mkdir -p ","/" sv -1_"/" vs mk; (hsym `$mk) 0: enlist j;
    before:.qt.qetl.attached_forced.fingerprint db;
    rows:([] sym:enlist `USDJPY; time:enlist 2026.09.01D12:00:00.000000000; px:enlist 150.1; qty:enlist 5);
    err:.[.qdev.attached.forced_append;(db;2026.09.01;`fx;rows);{[e] e}];
    .qunit.assertTrue[(10h=type err) and .qt.qetl.attached_forced.has[err;"offline compression"];"refused, naming the compression"];
    .qunit.assertEquals[.qt.qetl.attached_forced.fingerprint db;before;"and nothing was written"];
    (hsym `$j) 0: enlist "{\"state\":\"installed\"}";
    r:.qdev.attached.forced_append[db;2026.09.01;`fx;rows];
    system "rm -f ",mk," ",j;
    .qunit.assertEquals[r;1;"an entry that says installed no longer refuses"]};

/ A uqf finish killed at each step of its swap, then a forced append, then a uqf write: every row acknowledged is there.
/ Between the renames the date's only copy is in staging: written as new, it was deleted by the write after it.
.qt.qetl.attached_forced.test_a_forced_append_after_a_killed_swap_loses_no_row:{[t]
    out:{[name]
        root:hsym `$first system"mktemp -d"; d:2026.09.01; mgr:.qetl.io.hdb[root;`time];
        b:([] time:d+0D01*1+til 5; sym:5#`A; px:5#1f);
        mgr[`write][`fxq;b];
        `.qetl.io.step set {[name;s] if[s=name; '"killed"]}[name];
        killed:"killed"~@[mgr`finish;::;{[e] e}];
        `.qetl.io.step set {[name] (::)};
        `.qetl.io.touched set 0#.qetl.io.touched;
        r:.[.qdev.attached.forced_append;(root;d;`fxq;update time:time+0D10 from 2#b);{[e] e}];
        mgr[`write][`fxq;update time:time+0D12 from 1#b];
        n:count get hsym `$.qetl.io.part_path[root;d;`fxq],"/time";
        system "rm -rf ",(1_string root),"*";
        (killed;$[10h=type r; r like "refused: fxq on 2026.09.01 is only in staging*"; r];n)} each `staged`sorted`live_retired`swapped_in;
    .qunit.assertEquals[out[;0];1111b;"each step is a kill"];
    .qunit.assertEquals[out[;1];(2;2;1b;2);"refused, naming the copy, between the renames alone"];
    .qunit.assertEquals[out[;2];8 8 6 8;"and no row is lost: the parked five are back"]};

.qt.qetl.attached_forced.test_a_parked_copy_beside_a_partition_that_landed_refuses_nothing:{[t]
    root:hsym `$first system"mktemp -d"; old:.qdev.attached.forced_staging[root],"/old/2026.09.01/fxq";
    none:.qdev.attached.forced_parked[root;2026.09.01;`fxq];
    system "mkdir -p ",old;
    parked:.qdev.attached.forced_parked[root;2026.09.01;`fxq];
    system "mkdir -p ",(1_string root),"/2026.09.01/fxq"; (hsym `$(1_string root),"/2026.09.01/fxq/.d") set enlist `a;
    landed:.qdev.attached.forced_parked[root;2026.09.01;`fxq];
    same:.qdev.attached.forced_staging[root]~.qetl.io.staging root;
    system "rm -rf ",(1_string root),"*";
    .qunit.assertEquals[(none;parked;landed);("";old;"");"only a date with no table of its own is parked"];
    .qunit.assertEquals[same;1b;"in the staging area the uqf writers use"]};

.qt.qetl.attached_forced.test_the_refusal_lists_every_mismatched_column:{[t]
    db:.qt.qetl.attached_forced.native[];
    rows:([] sym:enlist `USDJPY; time:enlist 2026.09.01D12:00:00.000000000; px:enlist 150; qty:enlist 5f);
    err:.[.qdev.attached.forced_append;(db;2026.09.01;`fx;rows);{[e] e}];
    .qunit.assertTrue[.qt.qetl.attached_forced.has[err;"px: native f, batch j"];"px is listed"];
    .qunit.assertTrue[.qt.qetl.attached_forced.has[err;"qty: native j, batch f"];"and so is qty"]};

/ #3189: a string id (#3010) is a nested column on disk, which q maps on read (77h on KDB-X, 87h on
/ PeachQ); the batch holds it as a general list (0h). Both are the same general list, and are accepted.
.qt.qetl.attached_forced.test_a_string_id_column_is_accepted_against_its_mapped_partition:{[t]
    system "rm -rf build/test_attached_forced; mkdir -p build/test_attached_forced";
    db:.qt.qetl.attached_forced.root;
    native:([] sym:`EURUSD`GBPUSD; fill_id:("f1";"f2"); px:1.1 1.3);
    (` sv .Q.par[db;2026.09.01;`ledger],`) set .Q.en[db;native];
    rows:([] sym:enlist `USDJPY; fill_id:enlist "f3"; px:enlist 150.1);
    .qunit.assertEquals[.qdev.attached.forced_require_types[.Q.par[db;2026.09.01;`ledger];rows];1b;
        "a string column on disk agrees with a string column in the batch"];
    bad:([] sym:enlist `USDJPY; fill_id:enlist `f3; px:enlist 150.1);
    .qunit.assertThrows[.qdev.attached.forced_require_types[.Q.par[db;2026.09.01;`ledger];];bad;
        "attached_forced: the batch does not match the native table*";
        "a symbol id against the stored strings is still refused"]};

/ OPSSCR-7: a refusal names only the columns that differ, so a wide table's agreeing ones do not bury them.
.qt.qetl.attached_forced.test_the_refusal_names_only_the_columns_that_differ:{[t]
    db:.qt.qetl.attached_forced.native[];
    rows:([] sym:enlist `USDJPY; time:enlist 2026.09.01D12:00:00.000000000; px:enlist 150.1; qty:enlist 5f);
    err:.[.qdev.attached.forced_append;(db;2026.09.01;`fx;rows);{[e] e}];
    .qunit.assertEquals[err;"attached_forced: the batch does not match the native table - nothing was written; qty: native j, batch f (table ",
        (1_string .Q.par[db;2026.09.01;`fx]),")";"qty alone is named, before the path; sym, time and px agree"]};

.qt.qetl.attached_forced.test_a_column_order_difference_is_named:{[t]
    db:.qt.qetl.attached_forced.native[];
    rows:([] time:enlist 2026.09.01D12:00:00.000000000; sym:enlist `USDJPY; px:enlist 150.1; qty:enlist 5);
    .qunit.assertThrows[.qdev.attached.forced_require_types[.Q.par[db;2026.09.01;`fx];];rows;
        "attached_forced: the batch does not match the native table - nothing was written; the column order differs: native sym time px qty, batch time sym px qty*";
        "every type agrees, so the order is what is named - never an empty list"]};

/ GH2-11: the writer is a wdb that loaded none of our code. The message the manager sends must run there,
/ so it is evaluated in a fresh q started from this tree's root with nothing of uqf loaded.
.qt.qetl.attached_forced.test_the_shipped_append_runs_in_a_q_with_no_uqf_code:{[t]
    db:.qt.qetl.attached_forced.native[];
    keep:{[m] `.qt.qetl.attached_forced.calls set .qt.qetl.attached_forced.calls,enlist m; 1};
    `.qt.qetl.attached_forced.calls set ();
    `.qdev.attached.forced_dates set `date$();
    m:.qdev.attached.forced_manager[keep;db;`time;`max_date`destination!(2026.09.12;`dest_forced)];
    m[`write][`fx;([] sym:enlist `USDJPY; time:enlist 2026.09.01D12:00:00.000000000; px:enlist 150.1; qty:enlist 5)];
    .qunit.assertEquals[count .qt.qetl.attached_forced.calls;1;"one message was sent"];
    `:build/test_attached_forced/msg 1: -8!first .qt.qetl.attached_forced.calls;
    `:build/test_attached_forced/writer.q 0: (
        "m:-9!read1 `:build/test_attached_forced/msg;";
        "r:@[value;m;{[e] \"error: \",e}];";
        "`:build/test_attached_forced/result set r;";
        "exit 0");
    system "env ",.qt.support.q_interpreter[]," build/test_attached_forced/writer.q -q < /dev/null > build/test_attached_forced/writer.out 2>&1; true";
    r:@[get;`:build/test_attached_forced/result;{[e] "no result: ",e}];
    .qunit.assertEquals[r;1;"the fresh q appended the row, with no name of ours to look up"];
    .qunit.assertEquals[count get ` sv .Q.par[db;2026.09.01;`fx],`qty;3;"and it is on disk"]};

/ #3315: a date the writer's HDB has no partition for would hold only this table, and every native table
/ spanning it would fail. The writer refuses it before anything is written.
.qt.qetl.attached_forced.test_a_date_the_native_hdb_lacks_is_refused_on_the_writer:{[t]
    db:.qt.qetl.attached_forced.native[];
    before:.qt.qetl.attached_forced.fingerprint db;
    rows:([] sym:enlist `USDJPY; time:enlist 2026.09.02D12:00:00.000000000; px:enlist 150.1);
    .qunit.assertThrows[{[db;rows] .qdev.attached.forced_append[db;2026.09.02;`deals;rows]}[db];rows;
        "hdb_scoped: deals would create 2026.09.02 in ",(1_string db),", which the stack has no partition for: fx would be missing there*";
        "the native table it would break is named"];
    .qunit.assertEquals[.qt.qetl.attached_forced.fingerprint db;before;"nothing was written"]};

/ --- the stack's calendar (#2193) --------------------------------------------

.qt.qetl.attached_forced.test_rows_go_to_the_partition_the_stack_files_them_in:{[t]
    system "rm -rf build/test_attached_forced; mkdir -p build/test_attached_forced";
    `.qt.qetl.attached_forced.calls set ();
    `.qdev.attached.forced_dates set `date$();
    b:`max_date`destination`calendar!(2026.11.06;`dest_forced;"off=-25200000000000,adj=0");
    m:.qdev.attached.forced_manager[.qt.qetl.attached_forced.call;.qt.qetl.attached_forced.root;`deal_time;b];
    r:.[m`write;(`deals;.qt.qetl.attached_forced.rows 2026.11.05D16:00:00.000000000 2026.11.05D17:30:00.000000000);{[e] (`err;e)}];
    .qetl.io.use_calendar "";
    .qunit.assertEquals[r;2;"both rows written"];
    .qunit.assertEquals[0<count each key each .Q.par[.qt.qetl.attached_forced.root;;`deals] each 2026.11.05 2026.11.06;11b;"one partition each: the 17:30 row is the next native day's"]};

/ A forced window's claim records the dates it wrote: with none, every claim within a day of a replayed partition was withdrawn, and
/ the forced writer only appends, so refilling the others stored their rows twice.
.qt.qetl.attached_forced.test_a_write_reports_the_dates_it_wrote:{[t]
    seen:count .qetl.io.touched;
    m:.qt.qetl.attached_forced.manager[];
    m[`write][`deals;.qt.qetl.attached_forced.rows 2026.09.11D08:00:00.000000000 2026.09.10D08:00:00.000000000 2026.09.11D09:00:00.000000000];
    .qunit.assertEquals[.qetl.io.touched_since seen;2026.09.10 2026.09.11;"each date once"];
    .qunit.assertEquals[exec distinct hdb_root from seen _ .qetl.io.touched;enlist `;"under no root this process would finish"]};

/ --- null and infinite times (hunt 1218 P1) ------------------------------------

.qt.qetl.attached_forced.test_a_null_or_infinite_time_is_refused_before_anything_is_written:{[t]
    m:.qt.qetl.attached_forced.manager[];
    w:m[`write] `deals;
    .qunit.assertThrows[w;.qt.qetl.attached_forced.rows enlist 0Np;"*null time*";"a null time"];
    .qunit.assertThrows[w;.qt.qetl.attached_forced.rows 2026.09.10D08:00:00.000000000,-0Wp;"*infinite time*";"a -0Wp time"];
    .qunit.assertEquals[.qt.qetl.attached_forced.calls;();"the writer was never called"];
    .qunit.assertEquals[key .qt.qetl.attached_forced.root;`symbol$();"and the HDB root holds nothing"]};

/ --- the declared sort order, and market_data (hunt 1218 P5) -----------------------

.qt.qetl.attached_forced.test_finish_sorts_by_the_declared_order_not_sym_then_time:{[t]
    m:.qt.qetl.attached_forced.manager[];
    had:`dataset in key `.qdev.attached;
    was:@[value;`.qdev.attached.dataset;`];
    `.qdev.attached.dataset set `deals;
    `.qetl.plant.sort_rules upsert ([] table:2#`deals; column:`time`sym; att:2#`);
    m[`write][`deals;([] deal_time:2026.09.11D09:00:00.000000000 2026.09.11D08:00:00.000000000; sym:`A`B; px:1 2f)];
    r:@[{(1b;x[`finish][])};m;{[e] (0b;e)}];
    delete from `.qetl.plant.sort_rules where table=`deals;
    / attached_lib.q defines dataset as a null symbol: put it back, not delete it, or a later suite reading it fails
    $[had; `.qdev.attached.dataset set was; ![`.qdev.attached;();0b;enlist `dataset]];
    if[not first r; 'last r];
    .qunit.assertEquals[value (get ` sv .Q.par[.qt.qetl.attached_forced.root;2026.09.11;`deals],`)`sym;`B`A;"time first, as declared: not sym then time"]};

.qt.qetl.attached_forced.test_market_data_is_refused_before_anything_is_sent:{[t]
    m:.qt.qetl.attached_forced.manager[];
    .qunit.assertThrows[{x[0][`write][`market_data;x 1]};(m;.qt.qetl.attached_forced.rows enlist 2026.09.11D09:00:00.000000000);"*cannot write market_data*";"rid would be left out of step"];
    .qunit.assertEquals[count .qt.qetl.attached_forced.calls;0;"nothing was sent"]};

/ Called by name, not as the value the message carries: the journal entry of an unfinished compression, "" for none, a finished or a vanished one.
.qt.qetl.attached_forced.test_forced_pending_names_the_journal_entry_of_an_unfinished_compression:{[t]
    d:first system"mktemp -d"; root:hsym `$d,"/x/../hdb"; m:d,"/hdb.staging/compress/2026.09.11.deals"; j:d,"/entry.json";
    none:.qdev.attached.forced_pending[root;2026.09.11;`deals];
    system"mkdir -p ",d,"/hdb.staging/compress"; (hsym `$m) 0: enlist j;
    gone:.qdev.attached.forced_pending[root;2026.09.11;`deals];
    (hsym `$j) 0: enlist "{\"state\":\"installing\"}"; open:.qdev.attached.forced_pending[root;2026.09.11;`deals];
    (hsym `$j) 0: enlist "{\"state\":\"installed\"}"; done:.qdev.attached.forced_pending[root;2026.09.11;`deals];
    system"rm -rf ",d;
    .qunit.assertEquals[(none;gone;open;done);("";"";j;"");"only an installation still under way is pending"]};
