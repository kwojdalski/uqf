/ test_io_hdb_scoped.q - the HDB writer for a native stack's HDB (.qetl.io.hdb_scoped, #1454).
/ .
/ Every case builds an HDB the way a native stack leaves one - dates, a table under test and an
/ unrelated one, a sym file - writes through the scoped manager, and reads the directory
/ back: "preserved" means the same bytes on disk, not the same count.


system "l scripts/jobs/attached_lib.q";

.qt.qetl.hdb_scoped.bounds:{[] `max_date`deadline`destination!(2026.01.31;2099.01.01D00:00:00.000000000;`dest_test)}

/ The window the keyed tests replace, and the strategy.
.qt.qetl.hdb_scoped.opts:{[s] `on_conflict`row_key`time_column`range_from`range_to!(s;`sym`time;`time;2026.01.02D09:00:00.000000000;2026.01.02D11:00:00.000000000)}

/ A date partition of a table, written by the repo's own HDB writer (PeachQ has no .Q.dpft) and
/ left unfinished: nothing here calls finish, so no .Q.chk runs over the fixture.
.qt.qetl.hdb_scoped.put:{[root;name;tbl]
    .qetl.io.write[.qetl.io.hdb[root;`time];name;tbl];
    `.qetl.io.touched set 0#.qetl.io.touched}

/ The native HDB: 2026.01.01 holds only `other`; 2026.01.02 holds iodeals and other; 2026.01.03 iodeals.
.qt.qetl.hdb_scoped.native:{[]
    root:`$":",first system"mktemp -d";
    rows:{[t;s;v] ([] time:t; sym:s; notional:v)};
    .qt.qetl.hdb_scoped.put[root;`other;([] time:enlist 2026.01.01D07:00:00.000000000; sym:enlist `EURUSD; qty:enlist 5)];
    .qt.qetl.hdb_scoped.put[root;`iodeals;rows[2026.01.02D08:00:00.000000000 2026.01.02D10:00:00.000000000 2026.01.02D10:30:00.000000000;`EURUSD`EURUSD`GBPUSD;1e6 2e6 3e6]];
    .qt.qetl.hdb_scoped.put[root;`other;([] time:enlist 2026.01.02D07:00:00.000000000; sym:enlist `EURUSD; qty:enlist 7)];
    .qt.qetl.hdb_scoped.put[root;`iodeals;rows[enlist 2026.01.03D09:00:00.000000000;enlist `USDJPY;enlist 4e6]];
    root}

/ A partition read back by a FRESH q process, as a dictionary of column to its -3! text: a fresh
/ reader is what a native HDB process is.
.qt.qetl.hdb_scoped.part:{[root;d;t]
    script:(first system"mktemp -d"),"/read.q";
    path:(1_string .Q.par[root;d;t]),"/";
    (hsym `$script) 0: enlist "b:\"",path,"\"; c:get hsym `$b,\".d\"; {-1 (string x),\"|\",-3!get hsym `$y,string x}[;b] each c; exit 0";
    / no -q: under KDB-X it suppresses the child's -1 output; the banner is skipped by the | in a line
    child:"QHOME=",getenv[`QHOME]," ",.qt.support.q_interpreter[]," ",script," < /dev/null 2>/dev/null";
    out:system child;
    out:out where out like "*|*";
    (`$(out?\:"|")#'out)!(1+out?\:"|")_'out}

.qt.qetl.hdb_scoped.fingerprint:{[root]
    p:1_string root;
    files:system"find ",p," -type f | sort";
    sizes:{[f] first system"wc -c < ",f} each files;
    (files;sizes;get hsym `$p,"/sym")}

.qt.qetl.hdb_scoped.batch:{[] ([] time:enlist 2026.01.02D10:00:00.000000000; sym:enlist `EURUSD; notional:enlist 9e6)}

.qt.qetl.hdb_scoped.setUp_reset:{[] `.qetl.io.touched set 0#.qetl.io.touched; `.qetl.io.scoped_roots set `symbol$()}

/ --- the destination is explicit ------------------------------------------

.qt.qetl.hdb_scoped.test_a_root_that_does_not_exist_is_refused_and_not_created:{[t]
    gone:`$":/tmp/uqf_no_such_native_hdb_1454";
    .qunit.assertThrows[{[g;ignored] .qetl.io.hdb_scoped[g;`time;.qt.qetl.hdb_scoped.bounds[]]}[gone];::;
        "hdb_scoped: :/tmp/uqf_no_such_native_hdb_1454 does not exist - nothing creates a destination";"refused"];
    .qunit.assertEquals[key gone;();"and nothing was created"]};

.qt.qetl.hdb_scoped.test_bounds_must_be_complete:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    .qunit.assertThrows[{[r;ignored] .qetl.io.hdb_scoped[r;`time;enlist[`max_date]!enlist 2026.01.31]}[root];::;
        "hdb_scoped: bounds needs max_date, deadline and destination";"a missing bound is a refusal, not a default"]};

/ --- the fence --------------------------------------------------------------

.qt.qetl.hdb_scoped.test_a_write_past_max_date_is_refused_before_it_touches_anything:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    m:.qetl.io.hdb_scoped[root;`time;.qt.qetl.hdb_scoped.bounds[]];
    before:.qt.qetl.hdb_scoped.fingerprint[root];
    b:update time:2026.02.01D10:00:00.000000000 from .qt.qetl.hdb_scoped.batch[];
    .qunit.assertThrows[{[m;b;ignored] .qetl.io.write[m;`iodeals;b]}[m;b];::;
        "hdb_scoped: iodeals would write 2026.02.01 into dest_test, whose completed history ends 2026.01.31*";
        "the date after the last completed one is the native writers'"];
    .qunit.assertEquals[.qt.qetl.hdb_scoped.fingerprint[root];before;"every file and the sym domain are as they were"]};

.qt.qetl.hdb_scoped.test_a_replace_whose_window_reaches_past_max_date_is_refused_even_with_old_rows:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    m:.qetl.io.hdb_scoped[root;`time;`max_date`deadline`destination!(2026.01.02;2099.01.01D00:00:00.000000000;`dest_test)];
    o:.qt.qetl.hdb_scoped.opts[`replace],enlist[`range_to]!enlist 2026.01.04D00:00:00.000000000;
    before:.qt.qetl.hdb_scoped.fingerprint[root];
    .qunit.assertThrows[{[m;o;ignored] .qetl.io.write_keyed[m;`iodeals;.qt.qetl.hdb_scoped.batch[];o]}[m;o];::;
        "hdb_scoped: iodeals would write 2026.01.03 into dest_test*";"a replace clears its whole window, so the window is what is checked"];
    .qunit.assertEquals[.qt.qetl.hdb_scoped.fingerprint[root];before;"nothing was touched"]};

.qt.qetl.hdb_scoped.test_no_write_after_the_deadline:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    m:.qetl.io.hdb_scoped[root;`time;`max_date`deadline`destination!(2026.01.31;2000.01.01D00:00:00.000000000;`dest_test)];
    before:.qt.qetl.hdb_scoped.fingerprint[root];
    .qunit.assertThrows[{[m;ignored] .qetl.io.write[m;`iodeals;.qt.qetl.hdb_scoped.batch[]]}[m];::;
        "hdb_scoped: iodeals - the end-of-day fence began at 2000.01.01D00:00:00.000000000 for dest_test; no further writes";
        "the fence is where end of day starts to touch the whole database"];
    .qunit.assertEquals[.qt.qetl.hdb_scoped.fingerprint[root];before;"and nothing was written"]};

/ The stream (a rebuild's one date written a sym at a time) is fenced as a write is: the deadline and the date bound at open.
.qt.qetl.hdb_scoped.test_a_stream_is_fenced_as_a_write_is:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    before:.qt.qetl.hdb_scoped.fingerprint[root];
    late:.qetl.io.hdb_scoped[root;`time;`max_date`deadline`destination!(2026.01.31;2000.01.01D00:00:00.000000000;`dest_test)];
    .qunit.assertThrows[{[m;d] (m[`stream;`open])[`market_data;d]}[late];2026.01.02;
        "hdb_scoped: market_data - the end-of-day fence began at 2000.01.01D00:00:00.000000000 for dest_test; no further writes";"past the deadline"];
    open:.qetl.io.hdb_scoped[root;`time;.qt.qetl.hdb_scoped.bounds[]];
    .qunit.assertThrows[{[m;d] (m[`stream;`open])[`market_data;d]}[open];2026.02.02;
        "hdb_scoped: market_data would write 2026.02.02 into dest_test*";"past the destination's completed history"];
    .qunit.assertEquals[count .qetl.io.streams;0;"no stream was opened"];
    .qunit.assertEquals[.qt.qetl.hdb_scoped.fingerprint[root];before;"and nothing was written"];
    id:(open[`stream;`open])[`market_data;2026.01.02];
    .qunit.assertEquals[count .qetl.io.streams;1;"inside the bounds it opens"];
    (open[`stream;`abort]) id};

/ #2331: the deadline was checked only before the write waited for the root's lock, so a write
/ that got the lock after the fence began still wrote. The wait is injected: taking the lock
/ first sleeps past the deadline. Both entries, the plain write and the keyed one.
.qt.qetl.hdb_scoped.test_a_write_that_gets_the_lock_after_the_deadline_is_refused:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    before:.qt.qetl.hdb_scoped.fingerprint[root];
    take:.qetl.job.bounded.state.take_lock_file;
    `.qetl.job.bounded.state.take_lock_file set {[take;path;wait;pid] system"sleep 0.3"; take[path;wait;pid]}[take];
    try:{[root;f]
        m:.qetl.io.hdb_scoped[root;`time;`max_date`deadline`destination!(2026.01.31;.z.p+0D00:00:00.100;`dest_test)];
        @[f;m;{x}]}[root];
    r:try each ({[m] .qetl.io.write[m;`iodeals;.qt.qetl.hdb_scoped.batch[]]};
        {[m] .qetl.io.write_keyed[m;`iodeals;.qt.qetl.hdb_scoped.batch[];.qt.qetl.hdb_scoped.opts`upsert]});
    `.qetl.job.bounded.state.take_lock_file set take;
    .qunit.assertEquals[{$[10h=type x; x like "hdb_scoped: iodeals - the end-of-day fence began at *"; 0b]} each r;11b;
        "both refused under the lock: the fence had begun by the time they held it"];
    .qunit.assertEquals[.qt.qetl.hdb_scoped.fingerprint[root];before;"and nothing was written"]};

/ The scoped writer claims its own table, as the unscoped one does (#3106), not the whole root.
.qt.qetl.hdb_scoped.test_a_write_claims_its_table_and_is_held_off_only_by_a_claim_on_it:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    other:"J"$first system"ps -o ppid= -p ",string .z.i;
    m:.qetl.io.hdb_scoped[root;`time;.qt.qetl.hdb_scoped.bounds[]];
    / a compression of another table, mid-partition, and a backfill of a third: neither holds the write off
    a:.qetl.io.claim_take[root;`$("other/2026.01.02";"quote/*");0D;other];
    .qetl.io.write[m;`iodeals;.qt.qetl.hdb_scoped.batch[]];
    .qetl.io.claim_give a;
    .qunit.assertEquals[count get ` sv .Q.par[root;2026.01.02;`iodeals],`sym;4;"the write went ahead beside claims on other tables"];
    / a claim on its own table does
    b:.qetl.io.claim_take[root;`$"iodeals/2026.01.02";0D;other];
    saved:.qetl.io.hdb_lock_wait;
    .qetl.io.hdb_lock_wait:0D00:00:00.2;
    got:@[{.qetl.io.write[x;`iodeals;.qt.qetl.hdb_scoped.batch[]]};m;{x}];
    .qetl.io.hdb_lock_wait:saved;
    .qetl.io.claim_give b;
    .qunit.assertTrue[(10h=type got) and got like "hdb claim: could not claim iodeals/*";"a claim on the table's partition holds it off, refused naming the table"]};

/ A waived end-of-day fence (#1828): the launcher passes -deadline 0Wp, which no .z.p passes. The
/ write the deadline above refuses goes through; max_date still refuses, because completed history
/ is never waived.
.qt.qetl.hdb_scoped.test_an_infinite_deadline_never_fences_but_max_date_still_does:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    m:.qetl.io.hdb_scoped[root;`time;`max_date`deadline`destination!(2026.01.31;0Wp;`dest_test)];
    n:.qetl.io.write_keyed[m;`iodeals;.qt.qetl.hdb_scoped.batch[];.qt.qetl.hdb_scoped.opts`replace];
    .qunit.assertEquals[n;1;"written: with the fence waived no instant is past the deadline"];
    before:.qt.qetl.hdb_scoped.fingerprint[root];
    b:update time:2026.02.01D10:00:00.000000000 from .qt.qetl.hdb_scoped.batch[];
    .qunit.assertThrows[{[m;b;ignored] .qetl.io.write[m;`iodeals;b]}[m;b];::;
        "hdb_scoped: iodeals would write 2026.02.01 into dest_test, whose completed history ends 2026.01.31*";
        "waiving the end-of-day fence leaves the completed-history bound"];
    .qunit.assertEquals[.qt.qetl.hdb_scoped.fingerprint[root];before;"and the refused write touched nothing"]};

/ --- the destination's own files are not rewritten ---------------------------

.qt.qetl.hdb_scoped.test_finish_does_not_fill_other_dates_or_tables:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    m:.qetl.io.hdb_scoped[root;`time;.qt.qetl.hdb_scoped.bounds[]];
    .qetl.io.write_keyed[m;`iodeals;.qt.qetl.hdb_scoped.batch[];.qt.qetl.hdb_scoped.opts`upsert];
    .qetl.io.finish m;
    .qunit.assertFalse[`iodeals in key hsym `$(string root),"/2026.01.01";
        "2026.01.01 lacks iodeals and still does: .Q.chk would have filled it"];
    .qunit.assertEquals[(key hsym `$(string root),"/2026.01.03/iodeals") except `.d;`notional`sym`time;"an untouched date keeps its own table"]};

.qt.qetl.hdb_scoped.test_the_unscoped_writer_does_fill_them_which_is_why_the_scoped_one_must_not:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    m:.qetl.io.hdb[root;`time];
    .qetl.io.write_keyed[m;`iodeals;.qt.qetl.hdb_scoped.batch[];.qt.qetl.hdb_scoped.opts`upsert];
    .qetl.io.finish m;
    .qunit.assertTrue[`iodeals in key hsym `$(string root),"/2026.01.01";"the control: .Q.chk adds the table to a date nobody asked about"]};

.qt.qetl.hdb_scoped.test_the_staging_area_is_beside_the_root_never_inside_it:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    m:.qetl.io.hdb_scoped[root;`time;.qt.qetl.hdb_scoped.bounds[]];
    .qetl.io.write_keyed[m;`iodeals;.qt.qetl.hdb_scoped.batch[];.qt.qetl.hdb_scoped.opts`upsert];
    .qetl.io.finish m;
    .qunit.assertEquals[asc key root;asc `2026.01.01`2026.01.02`2026.01.03`sym;
        "the root holds the dates and sym, no staging, no lock directory: a reader maps every directory in it"];
    .qunit.assertTrue[not ()~key hsym `$.qetl.io.staging root;"the staging area exists, beside the root"]};

/ --- no date the stack has no partition for (#3315) --------------------------
/ The native fixture holds 2026.01.01-03, with `other` in 01 and 02 and only iodeals in 03. A partitioned
/ database needs every table in every partition: a new date holding only iodeals breaks `other`.

.qt.qetl.hdb_scoped.test_a_date_between_native_partitions_is_refused_and_nothing_is_written:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    .qt.qetl.hdb_scoped.put[root;`other;([] time:enlist 2026.01.05D07:00:00.000000000; sym:enlist `EURUSD; qty:enlist 9)];
    m:.qetl.io.hdb_scoped[root;`time;.qt.qetl.hdb_scoped.bounds[]];
    before:.qt.qetl.hdb_scoped.fingerprint[root];
    b:update time:2026.01.04D10:00:00.000000000 from .qt.qetl.hdb_scoped.batch[];
    .qunit.assertThrows[{[m;b;ignored] .qetl.io.write[m;`iodeals;b]}[m;b];::;
        "hdb_scoped: iodeals would create 2026.01.04 in dest_test, which the stack has no partition for: other would be missing there and fail every query spanning it - backfill only dates the stack holds";
        "the date and the native table it would break are named"];
    .qunit.assertEquals[.qt.qetl.hdb_scoped.fingerprint[root];before;"every file and the sym domain are as they were"];
    .qunit.assertTrue[()~key hsym `$(string root),"/2026.01.04";"and no partition was created"]};

.qt.qetl.hdb_scoped.test_a_date_past_the_latest_partition_is_refused_by_keyed_writes_too:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    .qt.qetl.hdb_scoped.put[root;`other;([] time:enlist 2026.01.03D07:00:00.000000000; sym:enlist `EURUSD; qty:enlist 9)];
    m:.qetl.io.hdb_scoped[root;`time;.qt.qetl.hdb_scoped.bounds[]];
    b:update time:2026.01.06D10:00:00.000000000 from .qt.qetl.hdb_scoped.batch[];
    o:@[.qt.qetl.hdb_scoped.opts`replace;`range_from`range_to;:;2026.01.06D00:00:00.000000000 2026.01.07D00:00:00.000000000];
    .qunit.assertThrows[{[m;b;o;ignored] .qetl.io.write_keyed[m;`iodeals;b;o]}[m;b;o];::;
        "hdb_scoped: iodeals would create 2026.01.06 in dest_test, which the stack has no partition for: other would be missing there*";
        "past the latest partition the database would list only iodeals: refused"];
    .qunit.assertTrue[()~key hsym `$(string root),"/2026.01.06";"no partition was created"]};

/ The run's own tables are not native: a worker writing two tables into a fresh root creates dates for both.
.qt.qetl.hdb_scoped.test_an_hdb_holding_only_the_table_may_gain_dates:{[t]
    root:`$":",first system"mktemp -d";
    .qt.qetl.hdb_scoped.put[root;`iodeals;.qt.qetl.hdb_scoped.batch[]];
    m:.qetl.io.hdb_scoped[root;`time;.qt.qetl.hdb_scoped.bounds[]];
    n:.qetl.io.write[m;`iodeals;update time:2026.01.05D10:00:00.000000000 from .qt.qetl.hdb_scoped.batch[]];
    .qunit.assertEquals[n;1;"no native table exists for the new date to break"];
    .qunit.assertTrue[not ()~key hsym `$(string root),"/2026.01.05/iodeals";"and the date was written"]};

.qt.qetl.hdb_scoped.test_the_partition_check_names_only_q:{[t]
    / the -force path evaluates it on the writer, which loaded none of uqf's code
    .qunit.assertEquals[.qetl.io.scoped_native `:/no/such/root_3315;`symbol$();"an empty root has no native table"];
    .qunit.assertEquals[count each ss[;".qetl"] each string (.qetl.io.scoped_native;.qetl.io.scoped_require_partitions);0 0;"no uqf name is referenced"]};

/ --- replace keeps everything outside its window ------------------------------

.qt.qetl.hdb_scoped.test_replace_keeps_rows_outside_the_window_and_every_other_date_and_table:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    other_dates:(.qt.qetl.hdb_scoped.part[root;2026.01.03;`iodeals];.qt.qetl.hdb_scoped.part[root;2026.01.02;`other];.qt.qetl.hdb_scoped.part[root;2026.01.01;`other]);
    sym_before:get hsym `$(string root),"/sym";
    m:.qetl.io.hdb_scoped[root;`time;.qt.qetl.hdb_scoped.bounds[]];
    n:.qetl.io.write_keyed[m;`iodeals;.qt.qetl.hdb_scoped.batch[];.qt.qetl.hdb_scoped.opts`replace];
    p:.qt.qetl.hdb_scoped.part[root;2026.01.02;`iodeals];
    .qunit.assertEquals[n;1;"one row written"];
    .qunit.assertEquals[(p`time;p`notional);(-3!2026.01.02D08:00:00.000000000 2026.01.02D10:00:00.000000000;-3!1e6 9e6);
        "08:00 is outside the window and stays; 10:00 is restated; 10:30 was in the window and not in the batch, so it goes"];
    .qunit.assertEquals[(.qt.qetl.hdb_scoped.part[root;2026.01.03;`iodeals];.qt.qetl.hdb_scoped.part[root;2026.01.02;`other];.qt.qetl.hdb_scoped.part[root;2026.01.01;`other]);other_dates;
        "the other date, the other table and the date that never held the table are the same data"];
    .qunit.assertEquals[(count sym_before)#get hsym `$(string root),"/sym";sym_before;
        "the sym file only grew: every index a native partition holds still names its symbol"]};

.qt.qetl.hdb_scoped.test_a_second_identical_run_changes_nothing:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    m:.qetl.io.hdb_scoped[root;`time;.qt.qetl.hdb_scoped.bounds[]];
    .qetl.io.write_keyed[m;`iodeals;.qt.qetl.hdb_scoped.batch[];.qt.qetl.hdb_scoped.opts`replace];
    .qetl.io.finish m;
    once:.qt.qetl.hdb_scoped.fingerprint[root];
    .qetl.io.write_keyed[m;`iodeals;.qt.qetl.hdb_scoped.batch[];.qt.qetl.hdb_scoped.opts`replace];
    .qetl.io.finish m;
    .qunit.assertEquals[.qt.qetl.hdb_scoped.fingerprint[root];once;"a retry of a window writes the same bytes: no duplicate rows, no new symbols"]};

/ --- failure injection --------------------------------------------------------

/ Run f with .Q.en replaced by one that throws, restoring it whatever happens.
.qt.qetl.hdb_scoped.with_broken_sym:{[f]
    orig:.Q.en;
    `.Q.en set {[d;t] '"injected: the sym file cannot be updated"};
    r:@[f;::;{[e] (`err;e)}];
    `.Q.en set orig;
    r}

.qt.qetl.hdb_scoped.test_a_failed_symbol_update_leaves_the_destination_exactly_as_it_was:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    m:.qetl.io.hdb_scoped[root;`time;.qt.qetl.hdb_scoped.bounds[]];
    before:.qt.qetl.hdb_scoped.fingerprint[root];
    r:.qt.qetl.hdb_scoped.with_broken_sym[{[m;ignored] .qetl.io.write_keyed[m;`iodeals;.qt.qetl.hdb_scoped.batch[];.qt.qetl.hdb_scoped.opts`replace]}[m]];
    .qunit.assertEquals[r;(`err;"injected: the sym file cannot be updated");"the failure is reported, not swallowed"];
    .qunit.assertEquals[.qt.qetl.hdb_scoped.fingerprint[root];before;"no partition changed and no symbol was added"]};

/ Run f with the swap replaced by one that stops after the live table is retired - the state a
/ kill between the two renames leaves.
.qt.qetl.hdb_scoped.with_torn_swap:{[f]
    orig:.qetl.io.swap;
    `.qetl.io.swap set {[root;d;t;was]
        live:.qetl.io.part_path[root;d;t];
        old:.qetl.io.staged[root;`old;d;t];
        system"mkdir -p ",(.qetl.io.staging[root]),"/old/",string d;
        system"mv ",live," ",old;
        '"injected: killed between the two renames"};
    r:@[f;::;{[e] (`err;e)}];
    `.qetl.io.swap set orig;
    r}

.qt.qetl.hdb_scoped.test_a_partition_commit_killed_between_its_renames_is_put_back_by_recovery:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    m:.qetl.io.hdb_scoped[root;`time;.qt.qetl.hdb_scoped.bounds[]];
    before:.qt.qetl.hdb_scoped.part[root;2026.01.02;`iodeals];
    r:.qt.qetl.hdb_scoped.with_torn_swap[{[m;ignored] .qetl.io.write_keyed[m;`iodeals;.qt.qetl.hdb_scoped.batch[];.qt.qetl.hdb_scoped.opts`replace]}[m]];
    .qunit.assertEquals[r;(`err;"injected: killed between the two renames");"reported"];
    .qunit.assertTrue[()~key hsym `$(string root),"/2026.01.02/iodeals";"the live table is absent: the instant a kill would leave"];
    .qetl.io.recover[m;`iodeals;2026.01.02D00:00:00.000000000;2026.01.03D00:00:00.000000000];
    .qunit.assertEquals[.qt.qetl.hdb_scoped.part[root;2026.01.02;`iodeals];before;"recovery restored the partition as it was"];
    .qunit.assertTrue[()~key hsym `$(.qetl.io.staging root),"/old/2026.01.02/iodeals";"and nothing is left in staging"]};

.qt.qetl.hdb_scoped.test_a_recovery_that_cannot_complete_says_so_and_keeps_what_it_could_not_restore:{[t]
    root:.qt.qetl.hdb_scoped.native[];
    m:.qetl.io.hdb_scoped[root;`time;.qt.qetl.hdb_scoped.bounds[]];
    .qt.qetl.hdb_scoped.with_torn_swap[{[m;ignored] .qetl.io.write_keyed[m;`iodeals;.qt.qetl.hdb_scoped.batch[];.qt.qetl.hdb_scoped.opts`replace]}[m]];
    / the date directory is replaced by a FILE: the old table cannot be moved back
    d:(1_string root),"/2026.01.02";
    system"rm -rf ",d;
    system"touch ",d;
    r:@[{[m] .qetl.io.recover[m;`iodeals;2026.01.02D00:00:00.000000000;2026.01.03D00:00:00.000000000]};m;{[e] (`err;e)}];
    .qunit.assertEquals[first r;`err;"recovery fails loudly rather than reporting a restored partition"];
    .qunit.assertTrue[not ()~key hsym `$(.qetl.io.staging root),"/old/2026.01.02/iodeals";
        "the retired copy is still in staging: the recovery information survives a failed recovery"]};

/ --- the lifecycle over a scoped writer: coverage is claimed only after the write -----

.qt.qetl.hdb_scoped.spec:{[] `source_version`range_from`range_to!(`v1;2026.09.11D00:00:00.000000000;2026.09.14D00:00:00.000000000)}

.qt.qetl.hdb_scoped.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

/ A fresh ledger, run and checkpoint for the demo worker, and no fixture/credential left over.
.qt.qetl.hdb_scoped.lifecycle_reset:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_DEMO_DEALS;""];
    .qetl.job.bounded.state.release_lock `demo_deals_backfill;
    .qetl.job.bounded.state.clear_checkpoint `demo_deals_backfill;
    .qetl.run.release[];
    `.qetl.io.touched set 0#.qetl.io.touched;
    }

/ Run the demo worker over the spec into a scoped manager at `root`; the result of run.
.qt.qetl.hdb_scoped.lifecycle_run:{[root]
    saved:.qetl.io.default;
    .qetl.io.default:.qetl.io.hdb_scoped[root;`deal_time;`max_date`deadline`destination!(2026.09.30;2099.01.01D00:00:00.000000000;`dest_test)];
    .qpipe.job.demo_deals_backfill.init[.qt.qetl.hdb_scoped.spec[]];
    r:@[.qpipe.job.demo_deals_backfill.run;::;{[e] `state`error!(`failed;e)}];
    .qpipe.job.demo_deals_backfill.cleanup[];
    .qetl.io.default:saved;
    r}

.qt.qetl.hdb_scoped.rows_on:{[root;d] $[()~key hsym `$(string .Q.par[root;d;`demo_deals]),"/.d"; ""; .qt.qetl.hdb_scoped.part[root;d;`demo_deals]`time]}

.qt.qetl.hdb_scoped.covered:{[] .qetl.coverage.is_covered[`demo_deals;`;`$"v1~fixture";.z.p;2026.09.11D00:00:00.000000000;2026.09.14D00:00:00.000000000]}

/ Run f with the ledger writer (.qetl.coverage.stage_written, which stage_completion and finish_window both reach)
/ replaced by a throw, restoring it whatever happens.
.qt.qetl.hdb_scoped.with_broken_ledger:{[f]
    orig:.qetl.coverage.stage_written;
    `.qetl.coverage.stage_written set {[a;b;c;d;e;g;h] '"injected: the coverage ledger cannot be written"};
    r:@[f;::;{[e] (`err;e)}];
    `.qetl.coverage.stage_written set orig;
    r}

.qt.qetl.hdb_scoped.test_a_coverage_failure_leaves_rows_written_but_unclaimed_and_a_retry_does_not_duplicate:{[t]
    .qt.qetl.hdb_scoped.lifecycle_reset[];
    root:`$":",first system"mktemp -d";
    r1:.qt.qetl.hdb_scoped.with_broken_ledger[{[r;ignored] .qt.qetl.hdb_scoped.lifecycle_run[r]}[root]];
    written:.qt.qetl.hdb_scoped.rows_on[root;] each 2026.09.11 2026.09.12 2026.09.13;
    .qunit.assertTrue[all 0<count each written;"the rows are on disk: publication came first"];
    .qunit.assertFalse[.qt.qetl.hdb_scoped.covered[];"and nothing claims them: the ledger write failed after the rows were published"];
    .qunit.assertFalse[`completed~r1`state;"the run does not report success"];
    .qt.qetl.hdb_scoped.lifecycle_reset[];
    r2:.qt.qetl.hdb_scoped.lifecycle_run[root];
    .qunit.assertEquals[r2`state;`completed;"a retry completes"];
    .qunit.assertEquals[.qt.qetl.hdb_scoped.rows_on[root;] each 2026.09.11 2026.09.12 2026.09.13;written;"and writes the same rows, not a second copy"];
    .qunit.assertTrue[.qt.qetl.hdb_scoped.covered[];"and only now are the windows claimed"]};

.qt.qetl.hdb_scoped.test_the_run_never_writes_outside_the_range_or_into_the_bound:{[t]
    .qt.qetl.hdb_scoped.lifecycle_reset[];
    root:`$":",first system"mktemp -d";
    saved:.qetl.io.default;
    .qetl.io.default:.qetl.io.hdb_scoped[root;`deal_time;`max_date`deadline`destination!(2026.09.12;2099.01.01D00:00:00.000000000;`dest_test)];
    .qpipe.job.demo_deals_backfill.init[.qt.qetl.hdb_scoped.spec[]];
    r:@[.qpipe.job.demo_deals_backfill.run;::;{[e] `state`error!(`failed;e)}];
    .qpipe.job.demo_deals_backfill.cleanup[];
    .qetl.io.default:saved;
    .qunit.assertFalse[`completed~r`state;"the window past the bound fails the run"];
    .qunit.assertEquals[0<count each .qt.qetl.hdb_scoped.rows_on[root;] each 2026.09.11 2026.09.12 2026.09.13;110b;
        "the dates up to the bound were written; the one past it was not touched"];
    .qunit.assertTrue[()~key hsym `$(string root),"/2026.09.13";"no partition exists for it"]};

/ --- the stack's own calendar (#2193) --------------------------------------
/ TorQ's real eodtime.q, configured to roll at 17:00 UTC with the partition named for the next day
/ (rolltimeoffset -07:00): a row at 17:30 belongs to the NEXT native partition.

.qt.qetl.hdb_scoped.roll17:"off=-25200000000000,adj=0"

/ No calendar again, and TorQ's own settings beneath it as eodtime.q has them: the gateway's tests read those.
.qt.qetl.hdb_scoped.back_to_utc:{[]
    .qetl.io.use_calendar "";
    if[`eodtime in key `; `.eodtime.rolltimeoffset`.eodtime.rolltimezone`.eodtime.datatimezone set' (0D;`GMT;`GMT)];}

/ Run f[x] under the 17:00 calendar and put UTC back whatever happens, so no other test sees it.
.qt.qetl.hdb_scoped.under_roll17:{[f;x]
    .qetl.io.use_calendar .qt.qetl.hdb_scoped.roll17;
    r:@[{(1b;.[x 0;x 1])};(f;x);{(0b;x)}];
    .qt.qetl.hdb_scoped.back_to_utc[];
    if[not first r; 'last r];
    last r}

.qt.qetl.hdb_scoped.test_rows_are_partitioned_by_the_stacks_getday_not_the_utc_date:{[t]
    ts:2026.11.05D16:59:59.000000000 2026.11.05D17:00:00.000000000 2026.11.05D17:30:00.000000000 2026.11.05D18:30:00.000000000;
    b:([] time:ts; sym:4#`EURUSD; qty:1 2 3 4f);
    got:.qt.qetl.hdb_scoped.under_roll17[{[b] (.qetl.io.scoped_days[`time;b]; .eodtime.getday each b`time)};enlist b];
    .qunit.assertEquals[first got;2026.11.05 2026.11.06 2026.11.06 2026.11.06;"the scoped writer files the rows where the roll puts them"];
    .qunit.assertEquals[first got;last got;"and that is TorQ's own getday, row by row"];
    .qunit.assertEquals[.qetl.io.scoped_days[`time;b];4#2026.11.05;"with no calendar the UTC date is kept"]};

/ #3249: a New York stack rolling at 17:00 filed July under July's adjustment (-4h) and January under
/ January's (-5h). A backfill names the zone and each instant is looked up in it: adopting the -5h that
/ writer_state reports in December put July's 17:30 EDT row (21:30 UTC) in that day's partition, an hour
/ before the roll, where the live stack had filed it in the next.
.qt.qetl.hdb_scoped.ny17:"off=",string[`long$neg 0D07:00],",adj=",string[`long$neg 0D05:00],",zone=America/New_York"

.qt.qetl.hdb_scoped.test_a_named_roll_zone_files_each_date_by_its_own_dst_offset:{[t]
    ts:2026.07.15D21:30:00.000000000 2026.07.15D20:30:00.000000000 2026.01.15D22:30:00.000000000 2026.01.15D21:30:00.000000000;
    got:@[{.qetl.io.use_calendar x; (1b;.qetl.io.scoped_day_of y)}[.qt.qetl.hdb_scoped.ny17];ts;{[e] (0b;e)}];
    .qt.qetl.hdb_scoped.back_to_utc[];
    .qunit.assertEquals[got;(1b;2026.07.16 2026.07.15 2026.01.16 2026.01.15);
        "17:30 local is after the roll in July (EDT) and in January (EST) alike; 16:30 is before it"]};

/ #3373 TIME3-2: a TorQ 5 STP computes each roll at the roll before, with the offset in force then, and
/ advances its date by one per roll. The New York stack rolled at 22:00Z on 2026-03-08 (EST's 17:00),
/ so 21:30Z went in 03-08 where getday at the instant says 03-09; on 2026-11-01 it rolled at 21:00Z
/ and again at 22:00Z, and the hour between is the next date's. No roll= field means TorQ 5.
.qt.qetl.hdb_scoped.dst_days:{[text]
    ts:2026.03.08D20:59:00 2026.03.08D21:30:00 2026.03.08D22:30:00 2026.03.09D20:30:00 2026.11.01D20:30:00 2026.11.01D21:30:00 2026.11.01D22:30:00 2026.11.02D21:30:00;
    got:@[{.qetl.io.use_calendar x; (1b;.qetl.io.scoped_day_of y;.qetl.io.scoped_day_of first y)}[text];`timestamp$ts;{[e] (0b;e;e)}];
    .qt.qetl.hdb_scoped.back_to_utc[];
    got}

.qt.qetl.hdb_scoped.test_a_dst_day_is_filed_by_the_roll_the_stack_made_not_by_getday:{[t]
    got:.qt.qetl.hdb_scoped.dst_days .qt.qetl.hdb_scoped.ny17;
    .qunit.assertEquals[got 1;2026.03.08 2026.03.08 2026.03.09 2026.03.09 2026.11.01 2026.11.02 2026.11.02 2026.11.02;
        "each row goes in the partition the STP's own rolls put it in"];
    .qunit.assertEquals[got 2;2026.03.08;"one instant is filed as the list files it"]};

/ #3551: a TorQ 6 STP rolls in the zone's local time: 21:00Z on 2026-03-08 (EDT), one roll a day on 11-01.
.qt.qetl.hdb_scoped.test_a_torq_6_stack_is_filed_by_its_local_time_rolls:{[t]
    got:.qt.qetl.hdb_scoped.dst_days .qt.qetl.hdb_scoped.ny17,",roll=6";
    .qunit.assertEquals[got 1;2026.03.08 2026.03.09 2026.03.09 2026.03.09 2026.11.01 2026.11.01 2026.11.02 2026.11.02;
        "each row goes where a stack rolling in local time puts it"];
    .qunit.assertEquals[got 2;2026.03.08;"one instant is filed as the list files it"]};

.qt.qetl.hdb_scoped.test_an_explicit_roll_5_is_a_calendar_without_the_field:{[t]
    a:.qt.qetl.hdb_scoped.dst_days .qt.qetl.hdb_scoped.ny17,",roll=5";
    b:.qt.qetl.hdb_scoped.dst_days .qt.qetl.hdb_scoped.ny17;
    .qunit.assertEquals[a;b;"roll=5 is what a calendar with no roll field means"]};

.qt.qetl.hdb_scoped.test_a_roll_model_other_than_5_or_6_is_refused:{[t]
    f:{[x] r:@[.qetl.io.use_calendar;x;{[e] .qt.qetl.hdb_scoped.back_to_utc[]; 'e}]; .qt.qetl.hdb_scoped.back_to_utc[]; r};
    .qunit.assertThrows[f;.qt.qetl.hdb_scoped.ny17,",roll=7";"*only roll=5 and roll=6 exist*";"an unknown model is refused by name"];
    .qunit.assertThrows[f;.qt.qetl.hdb_scoped.ny17,",roll=6,roll=5";"calendar: expected*";"a field twice is refused"];
    .qunit.assertThrows[f;.qt.qetl.hdb_scoped.ny17,",model=6";"calendar: expected*";"an unknown field is refused"]};

.qt.qetl.hdb_scoped.test_a_zone_daylight_saving_moves_is_a_calendar_even_at_zero_today:{[t]
    r:.qetl.io.use_calendar "off=0,adj=0,zone=Europe/London";
    d:.qetl.io.scoped_day_of 2026.07.15D23:30:00.000000000 2026.01.15D23:30:00.000000000;
    .qt.qetl.hdb_scoped.back_to_utc[];
    .qunit.assertEquals[r;"off=0,adj=0,zone=Europe/London";"adopted, not read as UTC midnight"];
    .qunit.assertEquals[d;2026.07.16 2026.01.15;"23:30 UTC is 00:30 BST in July, 23:30 GMT in January"]};

.qt.qetl.hdb_scoped.test_a_roll_zone_torq_does_not_list_is_refused:{[t]
    f:{[x] r:@[.qetl.io.use_calendar;x;{[e] .qt.qetl.hdb_scoped.back_to_utc[]; 'e}]; .qt.qetl.hdb_scoped.back_to_utc[]; r};
    .qunit.assertThrows[f;"off=0,adj=0,zone=Nowhere/Atlantis";"calendar: roll zone Nowhere/Atlantis is not in lib/torq/config/tzinfo";
        "an unknown zone is refused by name, never read as UTC"]};

.qt.qetl.hdb_scoped.test_the_completed_history_bound_is_in_native_days:{[t]
    b:([] time:enlist 2026.11.05D17:30:00.000000000; sym:enlist `EURUSD; qty:enlist 1f);
    bounds:`max_date`destination!(2026.11.05;`dest_test);
    .qunit.assertEquals[.qetl.io.scoped_check_date[bounds;`time;`t;b;0Np];2026.11.05;"UTC midnight: the row is completed history"];
    r:.qt.qetl.hdb_scoped.under_roll17[{[bounds;b] .[.qetl.io.scoped_check_date;(bounds;`time;`t;b;0Np);{[e] e}]};(bounds;b)];
    .qunit.assertEquals[r;"hdb_scoped: t would write 2026.11.06 into dest_test, whose completed history ends 2026.11.05 - later dates belong to the native writers and end of day";
        "under the 17:00 roll it belongs to the partition the wdb is filling, and is refused"]};

.qt.qetl.hdb_scoped.test_a_write_lands_in_the_native_partition:{[t]
    / Dates well in the past: hdb_rows refuses today and later, and this test must not age into that.
    root:`$":",first system"mktemp -d";
    bounds:`max_date`deadline`destination`calendar!(2026.03.11;2099.01.01D00:00:00.000000000;`dest_test;.qt.qetl.hdb_scoped.roll17);
    m:.qetl.io.hdb_scoped[root;`time;bounds];
    n:.[{[m;b] m[`write][`iodeals;b]};(m;([] time:2026.03.10D16:00:00.000000000 2026.03.10D17:30:00.000000000; sym:`EURUSD`EURUSD; notional:1 2f));{[e] .qt.qetl.hdb_scoped.back_to_utc[]; 'e}];
    .qt.qetl.hdb_scoped.back_to_utc[];
    .qunit.assertEquals[n;2;"both rows written"];
    .qunit.assertEquals[0<count each key each hsym each `$(string root),/:("/2026.03.10/iodeals";"/2026.03.11/iodeals");11b;"one row in each native partition"];
    .qunit.assertEquals[count get hsym `$(string root),"/2026.03.11/iodeals/time";1;"and the 17:30 row is in the later one"]};

/ #2197: the issue's repro - one balance per account per day, keyed by account (time not in the key).
/ Re-backfilling the 1st through the scoped manager must leave the 2nd's rows byte-identical.
.qt.qetl.hdb_scoped.test_replace_by_a_key_without_time_leaves_the_next_day_byte_identical:{[t]
    root:`$":",first system"mktemp -d";
    rows:{[d;v] ([] time:2#`timestamp$d+0D17; sym:`ACC1`ACC2; account:`A1`A2; bal:v)};
    .qt.qetl.hdb_scoped.put[root;`balances;rows[2026.01.01;100 200f]];
    .qt.qetl.hdb_scoped.put[root;`balances;rows[2026.01.02;110 210f]];
    m:.qetl.io.hdb_scoped[root;`time;`max_date`deadline`destination!(2026.01.31;2099.01.01D00:00:00.000000000;`dest_test)];
    o:`on_conflict`row_key`time_column`range_from`range_to!(`replace;`account;`time;2026.01.01D00:00:00.000000000;2026.01.02D00:00:00.000000000);
    before:.qt.qetl.hdb_scoped.part[root;2026.01.02;`balances];
    .qetl.io.write_keyed[m;`balances;1#rows[2026.01.01;101 0f];o];
    .qetl.io.finish[m];
    .qunit.assertEquals[.qt.qetl.hdb_scoped.part[root;2026.01.02;`balances];before;"the 2nd is byte-identical"];
    .qunit.assertEquals[(.qt.qetl.hdb_scoped.part[root;2026.01.02;`balances])`account;before`account;"and still holds A1"];
    .qunit.assertEquals[.qt.qetl.hdb_scoped.part[root;2026.01.01;`balances]`bal;-3!enlist 101f;"the window holds the replacement"]};

/ The same case through uqf's own HDB writer.
.qt.qetl.hdb_scoped.test_replace_by_a_key_without_time_leaves_uqfs_own_next_day_byte_identical:{[t]
    root:`$":",first system"mktemp -d";
    rows:{[d;v] ([] time:2#`timestamp$d+0D17; sym:`ACC1`ACC2; account:`A1`A2; bal:v)};
    m:.qetl.io.hdb[root;`time];
    .qetl.io.write[m;`balances;rows[2026.01.01;100 200f]];
    .qetl.io.write[m;`balances;rows[2026.01.02;110 210f]];
    o:`on_conflict`row_key`time_column`range_from`range_to!(`replace;`account;`time;2026.01.01D00:00:00.000000000;2026.01.02D00:00:00.000000000);
    before:.qt.qetl.hdb_scoped.part[root;2026.01.02;`balances];
    .qetl.io.write_keyed[m;`balances;1#rows[2026.01.01;101 0f];o];
    .qetl.io.finish[m];
    .qunit.assertEquals[`time`account`bal#.qt.qetl.hdb_scoped.part[root;2026.01.02;`balances];`time`account`bal#before;"the 2nd keeps both accounts: the rewrite of a partition may add the sym attribute, so the data columns are compared"];
    .qunit.assertEquals[.qt.qetl.hdb_scoped.part[root;2026.01.01;`balances]`bal;-3!enlist 101f;"the window holds the replacement"]};

/ --- the plant's today, and where its days begin (#3516 N06, H02) -----------

/ A calendar whose plant date is NOT the UTC date at this moment, whatever the hour: a stack that rolls 12 hours off UTC
/ midnight is on the next date for half the day and on the previous one for the other half.
.qt.qetl.hdb_scoped.off_now:{[]
    ns:`long$12*0D01:00;
    $[12>`hh$.z.p; "off=",string[ns],",adj=0"; "off=",string[neg ns],",adj=0"]}

.qt.qetl.hdb_scoped.test_a_scoped_root_is_judged_by_the_plants_date_not_the_utc_one:{[t]
    root:`$":",first system"mktemp -d";
    saved:.qetl.io.scoped_roots;
    .qetl.io.hdb_scoped[root;`time;`max_date`deadline`destination!(2099.01.01;2099.01.01D00:00:00.000000000;`dest_test)];
    .qetl.io.use_calendar .qt.qetl.hdb_scoped.off_now[];
    plant:.qetl.io.plant_today root;
    utc:.qetl.io.plant_today `:/no/such/hdb;
    before:@[.qetl.io.require_handed_over[root;`t];plant-1;{[e] e}];
    refused:@[.qetl.io.require_handed_over[root;`t];plant;{[e] e}];
    .qt.qetl.hdb_scoped.back_to_utc[];
    .qetl.io.scoped_roots:saved;
    .qunit.assertEquals[utc;.z.d;"a root that is not scoped is on the UTC date"];
    .qunit.assertTrue[plant<>.z.d;"the calendar puts the plant on another date than UTC"];
    .qunit.assertEquals[before;1b;"the day before the plant's today is the HDB's"];
    .qunit.assertTrue[0<count ss[refused;"today and later belong to the tickerplant"];"the plant's own date is not, whatever UTC says"];
    .qunit.assertTrue[0<count ss[refused;"Backfill a range ending on or before ",string plant-1];"and the way out names the plant's last day"]};

.qt.qetl.hdb_scoped.test_a_plant_day_begins_at_the_roll_the_calendar_names:{[t]
    ny:@[{.qetl.io.use_calendar x; (1b;.qetl.io.plant_day_start y;.qetl.io.plant_day_start 2026.07.16)}[.qt.qetl.hdb_scoped.ny17];2026.11.06;{[e] (0b;e;e)}];
    .qt.qetl.hdb_scoped.back_to_utc[];
    .qunit.assertEquals[ny;(1b;2026.11.05D22:00:00.000000000;2026.07.15D21:00:00.000000000);"17:00 New York is 22:00 UTC in winter and 21:00 in summer, the evening before the date"];
    .qunit.assertEquals[.qetl.io.plant_day_start 2026.11.06;2026.11.06D00:00:00.000000000;"with no calendar a day begins at UTC midnight"]};

/ A calendar whose day starts more than a day from UTC midnight: the search for the start spans two days each side.
.qt.qetl.hdb_scoped.test_a_plant_day_far_from_utc_midnight_begins_at_its_roll:{[t]
    at:{[cal;d] r:@[{[c;d] .qetl.io.use_calendar c; .qetl.io.plant_day_start d}[cal];d;{[e] e}]; .qt.qetl.hdb_scoped.back_to_utc[]; r};
    la:at["off=",string[`long$0D17:00],",adj=0,zone=America/Los_Angeles";2026.01.14];
    tk:at["off=",string[`long$neg 0D16:00],",adj=0,zone=Asia/Tokyo";2026.01.14];
    .qunit.assertEquals[la;2026.01.15D01:00:00.000000000;"17:00 Los Angeles plus 17 hours starts 01.14 at 01:00 UTC the day after"];
    .qunit.assertEquals[tk;2026.01.12D23:00:00.000000000;"Tokyo less 16 hours starts 01.14 at 23:00 UTC two days before"]};
