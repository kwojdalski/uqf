/ test_io_hdb_writes.q - what the HDB writer puts in a partition, at its edges (.qt.qetl.io.writes, #3260).
/ .
/ A late-filed twin of a partitioned worker or of an upsert, an empty table a retire or .Q.chk left,
/ an infinite time, a segmented root, and a date whose tables are all empty. Every root is a fresh
/ temporary directory; every date is long past, so no tickerplant day is reached.

.qt.qetl.io.writes.root:{[] `$":",first system"mktemp -d"}

/ A partition read back as a table, symbols decoded.
.qt.qetl.io.writes.part:{[root;d;t]
    base:.qetl.io.part_path[root;d;t];
    c:get hsym `$base,"/.d";
    flip c!{[base;x] v:get hsym `$base,"/",string x; $[type[v] within 20 76h; value v; v]}[base] each c}

/ --- a late-filed twin (#884) ------------------------------------------------------------

/ COREB-1: the US worker's row filed into 01-03 by receipt, its event on 01-02. The EU worker replacing
/ its own window [01-02, 01-03) shares the key (account omits region) but not the partition.
.qt.qetl.io.writes.test_a_partitioned_replace_leaves_a_siblings_late_filed_row:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    .qetl.io.write[m;`acct;([] time:2026.01.03D00:05:00 2026.01.03D09:00:00; event_time:2026.01.02D23:59:00 2026.01.03D09:00:00;
        region:`US`US; account:`X`Y; v:1 5f)];
    .qetl.io.finish m;
    o:`on_conflict`row_key`time_column`range_from`range_to`partition_column`partition!(`replace;`account;`event_time;2026.01.02D;2026.01.03D;`region;`EU);
    .qetl.io.write_keyed[m;`acct;([] time:enlist 2026.01.02D12:00:00; event_time:enlist 2026.01.02D12:00:00; region:enlist `EU; account:enlist `X; v:enlist 2f);o];
    .qunit.assertEquals[select region, account from .qt.qetl.io.writes.part[root;2026.01.03;`acct];([] region:`US`US; account:`X`Y);
        "the US row of account X filed on 01-03 is not the EU worker's to withdraw"];
    .qunit.assertEquals[exec region from .qt.qetl.io.writes.part[root;2026.01.02;`acct];enlist `EU;"the EU row is written on 01-02"]};

/ The same worker's own late-filed twin still goes: the partition matches.
.qt.qetl.io.writes.test_a_partitioned_replace_still_withdraws_its_own_late_filed_row:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    .qetl.io.write[m;`acct;([] time:enlist 2026.01.03D00:05:00; event_time:enlist 2026.01.02D23:59:00; region:enlist `EU; account:enlist `X; v:enlist 1f)];
    .qetl.io.finish m;
    o:`on_conflict`row_key`time_column`range_from`range_to`partition_column`partition!(`replace;`account;`event_time;2026.01.02D;2026.01.03D;`region;`EU);
    .qetl.io.write_keyed[m;`acct;([] time:enlist 2026.01.02D23:59:00; event_time:enlist 2026.01.02D23:59:00; region:enlist `EU; account:enlist `X; v:enlist 2f);o];
    .qunit.assertEquals[count .qt.qetl.io.writes.part[root;2026.01.03;`acct];0;"its own twin is withdrawn from 01-03"]};

/ ETLSRC-3: a decoder's row, keyed by its broker time, stamped by the plant just after midnight. The
/ backfill twin cut on `time` files it just before: under upsert one key is one row.
.qt.qetl.io.writes.event_row:{[tm] ([] time:enlist tm; topic:enlist `drops; offset:enlist 7; broker_time:enlist 2026.01.02D23:59:59.998; px:enlist 1f)}

.qt.qetl.io.writes.test_an_upsert_takes_its_late_filed_twin_out_of_the_next_day:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    .qetl.io.write[m;`events;.qt.qetl.io.writes.event_row 2026.01.03D00:00:00.001];
    .qetl.io.finish m;
    o:`on_conflict`row_key`time_column`range_from`range_to!(`upsert;`topic`offset`broker_time;`time;2026.01.02D;2026.01.03D);
    .qetl.io.write_keyed[m;`events;.qt.qetl.io.writes.event_row 2026.01.02D23:59:59.999;o];
    .qunit.assertEquals[(count .qt.qetl.io.writes.part[root;2026.01.02;`events];count .qt.qetl.io.writes.part[root;2026.01.03;`events]);1 0;
        "the row is on 01-02 once, and not on 01-03 as well"]};

/ A key with no event time recurs day after day: an upsert of 01-02 leaves 01-03's own row (#2197).
.qt.qetl.io.writes.test_an_upsert_keyed_without_an_event_time_leaves_the_next_day_alone:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    .qetl.io.write[m;`bal;([] time:enlist 2026.01.03D17:00:00; account:enlist `A1; bal:enlist 200f)];
    .qetl.io.finish m;
    o:`on_conflict`row_key`time_column`range_from`range_to!(`upsert;`account;`time;2026.01.02D;2026.01.03D);
    .qetl.io.write_keyed[m;`bal;([] time:enlist 2026.01.02D17:00:00; account:enlist `A1; bal:enlist 100f);o];
    .qunit.assertEquals[exec bal from .qt.qetl.io.writes.part[root;2026.01.03;`bal];enlist 200f;"01-03's balance is its own row"]};

/ An order that ended just before midnight, whose live row the plant stamped after it: the twin of 01-02 takes it out of 01-03 by
/ the columns saying when its subject began and ended, and leaves the open row another order has there.
.qt.qetl.io.writes.test_a_replace_takes_an_ended_subjects_late_filed_row_out_of_the_next_day:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    row:{[tm;id;st;done] ([] time:enlist tm; id:enlist id; st:enlist st; born:enlist 2026.01.02D09:00:00; done:enlist done)};
    .qetl.io.write[m;`life;row[2026.01.03D00:00:00.001;`A;`filled;2026.01.02D23:59:59.999],row[2026.01.03D00:00:00.001;`B;`open;0Np]];
    .qetl.io.finish m;
    o:`on_conflict`row_key`time_column`range_from`range_to`life_columns`read_spans`settled!(`replace;`id`st;`time;2026.01.02D;2026.01.03D;`born`done;([] range_from:enlist 2026.01.02D; range_to:enlist 2026.01.03D);([] id:`A`B));
    .qetl.io.write_keyed[m;`life;row[2026.01.02D23:59:59.999;`A;`filled;2026.01.02D23:59:59.999],row[2026.01.02D00:00:00;`B;`open;0Np];o];
    held:{[root;d] exec id from .qt.qetl.io.writes.part[root;d;`life]}[root] each 2026.01.02 2026.01.03;
    .qunit.assertEquals[(asc held 0;held 1);(`A`B;enlist `B);"A is on 01-02 alone; B's open row of 01-03 is 01-03's"]};

/ A bar is stamped with its end, so the last bar of 01-02 is filed on 01-03. Rebuilt without that bar's fills, 01-02's replace holds no row
/ of 01-03 and used to leave it; the bars of 01-03 itself, and another partition's, are not the window's.
.qt.qetl.io.writes.test_a_replace_clears_its_rows_stamped_past_midnight:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    bar:{[st;rg] ([] time:st+0D00:01; bar_start:st; region:rg; v:1f)};
    o:`on_conflict`row_key`time_column`range_from`range_to`partition_column`partition!(`replace;`region`bar_start;`bar_start;2026.01.02D;2026.01.03D;`region;`EU);
    .qetl.io.write[m;`bar;bar[2026.01.02D12:00 2026.01.02D23:59 2026.01.02D23:59 2026.01.03D09:00;`EU`EU`US`EU]];
    .qetl.io.finish m;
    .qetl.io.write_keyed[m;`bar;bar[enlist 2026.01.02D12:00;enlist `EU];o];
    held:{[root;d] asc exec flip (region;bar_start) from .qt.qetl.io.writes.part[root;d;`bar]}[root];
    .qunit.assertEquals[held 2026.01.03;asc ((`US;2026.01.02D23:59);(`EU;2026.01.03D09:00));"the withdrawn 23:59 bar is gone from 01-03, and nothing else"];
    .qunit.assertEquals[count .qt.qetl.io.writes.part[root;2026.01.02;`bar];1;"01-02 holds its one bar"]};

/ A window ending at midnight reads the next day for its late-filed rows more than once; what it left there is said once, with its date.
.qt.qetl.io.writes.warned:()
.qt.qetl.io.writes.test_what_a_replace_left_is_warned_of_once_a_date:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    row:{[tm;st;v] ([] time:enlist tm; sym:enlist `X; venue:enlist v; as_of:enlist st; val:enlist 1f)};
    late:2026.01.02D23:59:30;
    .qetl.io.write[m;`roll;row[2026.01.03D00:00:00.5;late;`A],row[2026.01.03D00:00:00.5;late;`B],row[2026.01.02D23:10;2026.01.02D23:10;`B]];
    .qetl.io.finish m;
    o:`on_conflict`row_key`time_column`range_from`range_to`subject`names`in_place!(`replace;`sym`venue`as_of;`as_of;2026.01.02D23:00;2026.01.03D;`sym`venue;`sym`venue;0b);
    was:.qetl.log.ch.warn;
    `.qt.qetl.io.writes.warned set ();
    `.qetl.log.ch.warn set {[c;m;f] if[m like "replace: *"; .qt.qetl.io.writes.warned,:enlist f]};
    r:@[{[a] .qetl.io.write_keyed . a};(m;`roll;row[late;late;`A];o);{[e] e}];
    `.qetl.log.ch.warn set was;
    .qunit.assertEquals[r;1;"written"];
    .qunit.assertEquals[.qt.qetl.io.writes.warned@\:`date;2026.01.02 2026.01.03;"one line for each date that keeps a row"];
    .qunit.assertEquals[.qt.qetl.io.writes.warned@\:`rows;1 1;"B's, on each"];
    .qunit.assertEquals[exec venue from .qt.qetl.io.writes.part[root;2026.01.03;`roll];enlist `B;"A's late-filed row went"]};

/ --- empty tables ------------------------------------------------------------------------

.qt.qetl.io.writes.notes:{[] ([] time:2026.01.02D10:00:00 2026.01.02D11:00:00; sym:`a`b; note:("first";"second"))}

/ COREB-3: retire leaves an empty table beside the date's others, its string column an untyped ().
.qt.qetl.io.writes.test_a_retired_table_with_a_string_column_takes_the_next_write:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    .qetl.io.write[m;`tnote;.qt.qetl.io.writes.notes[]];
    .qetl.io.write[m;`other;([] time:enlist 2026.01.02D10:00:00; sym:enlist `z; px:enlist 1f)];
    .qetl.io.finish m;
    .qetl.io.locked[root;.qetl.io.retire;(root;2026.01.02;`tnote)];
    .qetl.io.write[m;`tnote;.qt.qetl.io.writes.notes[]];
    p:.qt.qetl.io.writes.part[root;2026.01.02;`tnote];
    .qunit.assertEquals[(exec t from meta p;p`note);("psC";("first";"second"));"the empty table is replaced by the write, typed as the batch"]};

/ ...and the empty table .Q.chk fills into a date the table had no rows on.
.qt.qetl.io.writes.test_a_table_filled_in_by_chk_takes_the_next_write:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    .qetl.io.write[m;`tnote;.qt.qetl.io.writes.notes[]];
    .qetl.io.write[m;`other;([] time:enlist 2026.01.03D10:00:00; sym:enlist `z; px:enlist 1f)];
    .qetl.io.finish m;
    n:.qetl.io.write[m;`tnote;([] time:enlist 2026.01.03D11:00:00; sym:enlist `b; note:enlist "late")];
    .qunit.assertEquals[(n;.qt.qetl.io.writes.part[root;2026.01.03;`tnote]`note);(1;enlist "late");"01-03's filled-in table takes the row"]};

/ COREB-2: a receiver asks holds before it answers a re-sent batch `duplicate; an emptied table holds none of it.
.qt.qetl.io.writes.test_an_emptied_table_does_not_hold_a_batch:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    b:([] time:enlist 2026.01.02D10:00:00; id:enlist 1; px:enlist 1f);
    .qetl.io.write[m;`deals;b];
    .qetl.io.write[m;`other;([] time:enlist 2026.01.02D10:00:00; sym:enlist `z)];
    .qetl.io.finish m;
    before:m[`holds][`deals;b;()!()];
    .qetl.io.locked[root;.qetl.io.retire;(root;2026.01.02;`deals)];
    .qunit.assertEquals[(before;m[`holds][`deals;b;()!()]);(enlist `all;enlist `none);"held while it has rows, not once retire empties it"]};

/ COREB-9: when every table of a date is empty, retire removes the date, so retention does not find it forever.
.qt.qetl.io.writes.test_retiring_the_last_table_with_rows_removes_the_date:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    .qetl.io.write[m;`ta;([] time:enlist 2026.01.02D10:00:00; sym:enlist `a; px:enlist 1f)];
    .qetl.io.write[m;`tb;([] time:enlist 2026.01.02D10:00:00; sym:enlist `b; px:enlist 2f)];
    .qetl.io.finish m;
    .qetl.io.locked[root;.qetl.io.retire;(root;2026.01.02;`ta)];
    kept:asc key hsym `$1_string[root],"/2026.01.02";
    .qetl.io.locked[root;.qetl.io.retire;(root;2026.01.02;`tb)];
    .qunit.assertEquals[(kept;()~key hsym `$1_string[root],"/2026.01.02");(`ta`tb;1b);
        "ta is left empty beside tb, and once tb goes too the date goes"]};

/ --- refusals ----------------------------------------------------------------------------

/ TIME-7: -0Wp was filed under <root>/-0W, which no HDB loads; 0Wp was called "today and later".
.qt.qetl.io.writes.test_an_infinite_time_is_refused_and_nothing_is_written:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    .qunit.assertThrows[{[m;x] .qetl.io.write[m;`tinf;([] time:-0Wp,2026.01.05D10:00:00; sym:`a`b; x:1 2)]}[m];::;
        "hdb: tinf has rows with an infinite time (0Wp or -0Wp) - no date partition can hold them*";"-0Wp"];
    .qunit.assertThrows[{[m;x] .qetl.io.write[m;`tinf;([] time:enlist 0Wp; sym:enlist `c; x:enlist 3)]}[m];::;
        "hdb: tinf has rows with an infinite time*";"0Wp is not today and later"];
    .qunit.assertEquals[count key root;0;"no partition was made"]};

/ #3339: a column named date was written, and a query read it in place of the virtual partition date -
/ on KDB-X `where date=2026.01.03` returned rows showing 01-02. A column named i shadows the row index.
.qt.qetl.io.writes.test_a_column_named_after_a_virtual_one_is_refused_and_nothing_is_written:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    .qunit.assertThrows[{[m;x] .qetl.io.write[m;`settle;([] time:enlist 2026.01.03D01:00:00; date:enlist 2026.01.02; amt:enlist 1f)]}[m];::;
        "hdb: settle's batch has a column named date - a date-partitioned table already has that column virtually*";"date"];
    o:`on_conflict`row_key`time_column`range_from`range_to!(`upsert;`time;`time;2026.01.03D;2026.01.04D);
    .qunit.assertThrows[{[m;o;x] .qetl.io.write_keyed[m;`settle;([] time:enlist 2026.01.03D01:00:00; i:enlist 7; amt:enlist 1f);o]}[m;o];::;
        "hdb: settle's batch has a column named i - *";"i, through the keyed path"];
    .qunit.assertEquals[count key root;0;"no partition was made"]};

/ #3318: a null time has no date, so no partition. Without the refusal the write went ahead and left a
/ splayed table at the HDB root, beside the date directories, which corrupts the partitioned database.
.qt.qetl.io.writes.test_a_null_time_is_refused_and_nothing_is_written:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    .qunit.assertThrows[{[m;x] .qetl.io.write[m;`tnull;([] time:2026.01.02D10:00:00 0Np; sym:`a`b; x:1 2)]}[m];::;
        "hdb: tnull has rows with a null time - no partition to put them in";"one null time among real ones"];
    .qunit.assertEquals[count key root;0;"no partition and nothing at the root was made"]};

/ COREB-4: the staging area is beside the root, so a swap into a segment on another filesystem is unsafe.
.qt.qetl.io.writes.test_a_segmented_root_is_refused:{[t]
    root:.qt.qetl.io.writes.root[];
    (hsym `$1_string[root],"/par.txt") 0: enlist "/elsewhere/seg1";
    .qunit.assertThrows[{[r;x] .qetl.io.hdb[r;`time]}[root];::;"*is a segmented HDB (par.txt)*";"refused when the manager is made"]};

/ #3404 COREB3-16: a batch column the partition lacks is refused by name, not by a bare 'mismatch.
.qt.qetl.io.writes.test_an_extra_batch_column_is_refused_by_name:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    .qetl.io.write[m;`xc;([] time:2026.01.02D10:00 2026.01.02D11:00; sym:`a`b; px:1 2f)];
    .qunit.assertThrows[.qetl.io.write[m;`xc;];([] time:enlist 2026.01.02D13:00; sym:enlist `d; px:enlist 4f; qty:enlist 9);
        "hdb: the batch does not match the partition * - nothing was written; qty: batch only";"the extra column named"];
    .qunit.assertEquals[count .qt.qetl.io.writes.part[root;2026.01.02;`xc];2;"the partition is untouched"]};

/ #3404 COREB3-12: a refused keyed batch adds nothing to the sym file - the types are checked before .Q.en.
.qt.qetl.io.writes.test_a_refused_keyed_batch_leaves_the_sym_file_alone:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    o:`on_conflict`row_key!(`upsert;`sym`time);
    .qetl.io.write_keyed[m;`ks;([] time:2026.01.02D09:00 2026.01.02D09:30; sym:`a`b; px:1 2f);o];
    .qunit.assertThrows[.qetl.io.write_keyed[m;`ks;;o];([] time:enlist 2026.01.02D09:00; sym:enlist `JUNK1; px:enlist 5);
        "hdb: the batch does not match the partition *";"a long px is refused"];
    .qunit.assertEquals[get hsym `$(1_string root),"/sym";`a`b;"JUNK1 never reached the sym file"]};

/ --- a null guid row key (#3388 PEACHQ3-4) ------------------------------------------------

/ PeachQ's `?` and `in` never find a null guid, so a stored 0Ng key was judged new and `ignore appended
/ its twin where KDB-X ignored it. A null guid identifies no row: it is refused at write on every q.
.qt.qetl.io.writes.test_a_null_guid_row_key_is_refused:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    o:`on_conflict`row_key`time_column`range_from`range_to!(`ignore;`id;`time;2026.01.02D;2026.01.03D);
    b:([] time:2026.01.02D10:00:00 2026.01.02D10:00:01; id:0Ng,"G"$"00000000-0000-0000-0000-000000000002"; v:1 2f);
    .qunit.assertThrows[.qetl.io.write_keyed[m;`gk;;o];b;
        "on_conflict: gk's row_key id holds a null guid in 1 row(s) - a null guid identifies no row, so it cannot be a key";
        "refused by name, the same on KDB-X and PeachQ"];
    .qunit.assertEquals[.qetl.io.write_keyed[m;`gk;1_b;o];1;"a batch of real guids is written"]};

/ --- the process's own sym is never what a partition is read or sorted by (#3499) -----------

/ A table's sym column as the symbols the ROOT'S sym file gives, whatever this process has loaded.
.qt.qetl.io.writes.syms:{[root;d;t]
    (get .Q.dd[root;`sym]) `int$get hsym `$.qetl.io.part_path[root;d;t],"/sym"}

.qt.qetl.io.writes.sym_rows:{[s] ([] time:2026.01.02D10:00:00+1000000000*til count s; sym:s; v:1.0*1+til count s)}

/ B11: the first window with rows meets an existing partition in a process nothing loaded sym in: meta threw ..sym.
.qt.qetl.io.writes.test_a_write_into_a_held_partition_needs_no_sym_in_the_process:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    .qetl.io.write[m;`quotes;.qt.qetl.io.writes.sym_rows `ZZZ`MMM];
    .qetl.io.finish m;
    ![`.;();0b;enlist `sym];
    .qetl.io.write[m;`quotes;update time:time+1000000000 from .qt.qetl.io.writes.sym_rows enlist `AAA];
    .qetl.io.finish m;
    .qunit.assertEquals[count .qt.qetl.io.writes.part[root;2026.01.02;`quotes];3;"the day holds both writes"]};

/ The keyed strategies resolve against the held partition before .Q.en has loaded its sym: a new process's first window did not.
.qt.qetl.io.writes.test_every_keyed_write_into_a_held_partition_needs_no_sym_in_the_process:{[t]
    got:{[strategy]
        root:.qt.qetl.io.writes.root[];
        m:.qetl.io.hdb[root;`time];
        .qetl.io.write[m;`quotes;.qt.qetl.io.writes.sym_rows `ZZZ`MMM];
        .qetl.io.finish m;
        ![`.;();0b;enlist `sym];
        o:`on_conflict`row_key`time_column`range_from`range_to!(strategy;`time`sym;`time;2026.01.02D00:00;2026.01.03D00:00);
        rows:update time:time+1000000000 from .qt.qetl.io.writes.sym_rows enlist `AAA;
        @[{[m;rows;o] (m`write_keyed)[`quotes;rows;o]; `wrote}[m;rows];o;{[e] `$e}]} each `upsert`replace`ignore`fail;
    .qunit.assertEquals[got;4#`wrote;"no strategy needs a sym the process never loaded"]};

/ B12: finish sorts by the HDB's symbols, not this process's copy of them: a stale sym made other workers' symbols nulls.
.qt.qetl.io.writes.test_finish_sorts_by_the_roots_sym_whatever_the_process_had:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    .qetl.io.write[m;`quotes;.qt.qetl.io.writes.sym_rows `ZZZ`MMM`AAA];
    own:enlist `ZZZ;
    `sym set own;
    .qetl.io.finish m;
    got:.qt.qetl.io.writes.syms[root;2026.01.02;`quotes];
    .qunit.assertEquals[got;`AAA`MMM`ZZZ;"sorted by the symbols themselves"];
    .qunit.assertEquals[sym;own;"the process's own sym is put back, not the root's"];
    .qetl.io.write[m;`quotes;update time:time+1D from .qt.qetl.io.writes.sym_rows `CCC`BBB];
    ![`.;();0b;enlist `sym];
    .qetl.io.finish m;
    .qunit.assertEquals[.qt.qetl.io.writes.syms[root;2026.01.03;`quotes];`BBB`CCC;"and with no sym loaded at all"];
    .qunit.assertEquals[`sym in key `.;0b;"a process that had none has none after"]};

/ --- an append to a date a finish has sorted, with a string column ----------------------------------------------

/ PeachQ's xasc rewrites a nested column it sorts (87h -> 77h) and its splayed upsert onto that is 'nyi: a write into a finished
/ date of a table with a string column rewrites the date instead there
.qt.qetl.io.writes.test_an_append_to_a_finished_date_with_a_string_column:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    .qetl.io.write[m;`strtab;([] time:2026.01.02D10:00:00 2026.01.02D11:00:00; id:2 1; note:("ab";"c"))];
    .qetl.io.finish m;
    .qetl.io.write[m;`strtab;([] time:enlist 2026.01.02D12:00:00; id:enlist 4; note:enlist "xy")];
    .qunit.assertEquals[(.qt.qetl.io.writes.part[root;2026.01.02;`strtab])`id;2 1 4;"the appended row is there, beside the sorted ones"];
    .qunit.assertEquals[raze (.qt.qetl.io.writes.part[root;2026.01.02;`strtab])`note;"abcxy";"with its string"]};

/ the finish's sort leaves a compressed partition as it was compressed: its columns are not decompressed
.qt.qetl.io.writes.test_a_finish_keeps_a_compressed_partition_compressed:{[t]
    root:.qt.qetl.io.writes.root[];
    m:.qetl.io.hdb[root;`time];
    .qetl.io.write[m;`cmptab;([] time:2026.01.02D11:00:00 2026.01.02D10:00:00; px:2 1f)];
    base:.qetl.io.part_path[root;2026.01.02;`cmptab];
    {[f] v:get f; hdel f; (f;17;2;6) set v} each hsym each `$base,/:("/time";"/px");
    .qetl.io.finish m;
    .qunit.assertEquals[{0<count -21!hsym `$x} each base,/:("/time";"/px");11b;"both columns are still compressed after the sort"]};
