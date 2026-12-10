/ test_io_fill.q - on_conflict `fill: patch the rows that were incomplete, keep the complete ones (#3087).
/ .
/ The fixture is a markout-shaped table: id is the key, status says whether the row was scored,
/ v is the value an unavailable row lacks, and time is stamped when a row is computed. The batch
/ is the same window recomputed once the missing data landed.

.qt.qetl.io.fill.t0:2026.01.02D01:00:00.000000000

/ id 1 complete, 2 a gap, 3 complete, 4 a gap the batch cannot fill; time is the first computation's.
.qt.qetl.io.fill.held:{[]
    ([] id:1 2 3 4j; status:`ok`unavailable`ok`unavailable; v:10 0N 30 0N; time:.qt.qetl.io.fill.t0+1D*0 1 2 3)}

/ id 2 now computable, 3 recomputed to a different value, 4 still a gap, 5 new. time differs for every row.
.qt.qetl.io.fill.incoming:{[]
    ([] id:2 3 4 5j; status:`ok`ok`unavailable`ok; v:21 31 0N 50; time:.qt.qetl.io.fill.t0+1D*10 11 12 13)}

.qt.qetl.io.fill.opts:{[] `row_key`target!(`id;`t)}

.qt.qetl.io.fill.sorted:{[r] `id xasc r}

.qt.qetl.io.fill.test_fill_is_a_strategy_and_never_the_default:{[t]
    .qunit.assertTrue[`fill in .qetl.io.strategies;"fill is declared"];
    .qunit.assertEquals[.qetl.io.require_strategy `fill;`fill;"and accepted"];
    .qunit.assertEquals[.qetl.io.default_strategy;`upsert;"upsert is still what a worker gets by default"]};

.qt.qetl.io.fill.test_an_absent_key_is_appended_a_gap_row_patched_whole_and_a_complete_row_kept:{[t]
    r:.qt.qetl.io.fill.sorted .qetl.io.resolve[`fill;.qt.qetl.io.fill.held[];.qt.qetl.io.fill.incoming[];.qt.qetl.io.fill.opts[]];
    h:.qt.qetl.io.fill.held[];
    b:.qt.qetl.io.fill.incoming[];
    .qunit.assertEquals[r`id;1 2 3 4 5j;"nothing deleted, id 5 appended"];
    .qunit.assertEquals[r`status;`ok`ok`ok`unavailable`ok;"the gap row's status flipped with its value"];
    .qunit.assertEquals[r`v;10 21 30 0N 50;"id 3 kept at 30, not the recomputed 31; id 4 had nothing to be filled with"];
    .qunit.assertEquals[r 1;b 0;"the patched row is the batch's row whole, time included"];
    .qunit.assertEquals[r 0;h 0;"an untouched row is exactly as stored"];
    .qunit.assertEquals[r 2;h 2;"a complete row is exactly as stored, time included"];
    .qunit.assertEquals[r 3;h 3;"a gap the batch cannot fill is exactly as stored"]};

.qt.qetl.io.fill.test_time_alone_never_triggers_a_patch:{[t]
    h:([] id:1 2j; v:1 2j; time:2#.qt.qetl.io.fill.t0);
    b:([] id:1 2j; v:1 2j; time:2#.qt.qetl.io.fill.t0+1D);
    .qunit.assertEquals[.qetl.io.resolve[`fill;h;b;.qt.qetl.io.fill.opts[]];h;"a later time on the same values is no gap"];
    h2:update time:0Np from h;
    .qunit.assertEquals[.qetl.io.resolve[`fill;h2;b;.qt.qetl.io.fill.opts[]];h2;"even a stored null time is not a value to supply"]};

.qt.qetl.io.fill.test_a_null_in_the_batch_never_overwrites_a_value:{[t]
    h:([] id:1 2j; a:5 5j; b:0N 6j; time:2#.qt.qetl.io.fill.t0);
    / row 1: b is a gap the batch fills but it would lose a = 5; row 2: the batch is null where a value is held
    b:([] id:1 2j; a:0N 0N; b:7 0N; time:2#.qt.qetl.io.fill.t0+1D);
    .qunit.assertEquals[.qetl.io.resolve[`fill;h;b;.qt.qetl.io.fill.opts[]];h;"a whole-row replace would carry the null in, so the row is kept"]};

.qt.qetl.io.fill.test_a_null_cell_is_an_empty_list_in_a_general_or_nested_column:{[t]
    h:([] id:1 2 3j; s:("abc";"";"x"); legs:(1 2j;`long$();3 4j); sy:`a``c; time:3#.qt.qetl.io.fill.t0);
    b:([] id:1 2 3j; s:("abc";"fresh";""); legs:(1 2j;5 6j;`long$()); sy:`a`b`c; time:3#.qt.qetl.io.fill.t0+1D);
    r:`id xasc .qetl.io.resolve[`fill;h;b;.qt.qetl.io.fill.opts[]];
    .qunit.assertEquals[r 1;b 1;"an empty string, an empty list and a null symbol are gaps, so id 2 is replaced whole"];
    .qunit.assertEquals[r 0;h 0;"id 1 is complete"];
    .qunit.assertEquals[r 2;h 2;"id 3's batch row is the emptier one, so nothing is overwritten"]};

.qt.qetl.io.fill.test_a_key_a_batch_repeats_folds_to_the_last_row:{[t]
    h:([] id:1 2j; v:0N 20j; time:2#.qt.qetl.io.fill.t0);
    b:([] id:1 1 7 7j; v:5 6 8 0Nj; time:.qt.qetl.io.fill.t0+1D*1 2 3 4);
    r:`id xasc .qetl.io.resolve[`fill;h;b;.qt.qetl.io.fill.opts[]];
    .qunit.assertEquals[(r`id;r`v);(1 2 7j;6 20 0Nj);"the last row of each key decides: id 1 is filled with 6, id 7 is appended as its last row"]};

.qt.qetl.io.fill.test_the_counts_are_appended_patched_kept_and_kept_but_different:{[t]
    c:.qetl.io.fill_counts[.qt.qetl.io.fill.held[];.qt.qetl.io.fill.incoming[];.qt.qetl.io.fill.opts[]];
    .qunit.assertEquals[c;`appended`patched`kept`kept_different!1 1 2 1;
        "id 5 appended, id 2 patched, ids 3 and 4 kept, id 3 kept with a different value"];
    .qunit.assertEquals[.qetl.io.fill_counts[0#.qt.qetl.io.fill.held[];.qt.qetl.io.fill.incoming[];.qt.qetl.io.fill.opts[]];`appended`patched`kept`kept_different!4 0 0 0;
        "an empty target appends everything"]};

.qt.qetl.io.fill.test_a_fill_is_written_once_and_a_second_run_changes_nothing:{[t]
    o:`on_conflict`row_key!(`fill;`id);
    if[`iofill in tables `.; delete iofill from `.];
    .qunit.assertEquals[.qetl.io.write_keyed[.qetl.io.memory;`iofill;.qt.qetl.io.fill.held[];o];4;"four appended into nothing"];
    .qunit.assertEquals[.qetl.io.write_keyed[.qetl.io.memory;`iofill;.qt.qetl.io.fill.incoming[];o];2;"one appended, one patched"];
    pass_one:`id xasc value `iofill;
    .qunit.assertEquals[.qetl.io.write_keyed[.qetl.io.memory;`iofill;.qt.qetl.io.fill.incoming[];o];0;"the same batch again writes nothing"];
    .qunit.assertEquals[`id xasc value `iofill;pass_one;"and the table is the same"];
    delete iofill from `.};

/ --- the HDB keyed write -------------------------------------------------------------------------

.qt.qetl.io.fill.hdb_dir:{[] `$":",first system"mktemp -d"}

.qt.qetl.io.fill.part:{[root;d] get hsym `$(string .Q.par[root;d;`iofillh]),"/"}

.qt.qetl.io.fill.hopts:{[] `on_conflict`row_key`time_column`range_from`range_to!(`fill;`sym`k;`time;2026.01.02D00:00:00.000000000;2026.01.05D00:00:00.000000000)}

/ Rows on the 2nd and 3rd; every third row is a gap in v.
.qt.qetl.io.fill.first_run:{[]
    n:12;
    tm:2026.01.02D00:00:00.000000000+1D*(til n) mod 2;
    ([] time:tm+1000000000*til n; sym:`$"s",/:string (til n) mod 3; k:til n; v:?[0=(til n) mod 3;0Nf;100f+til n]; status:?[0=(til n) mod 3;`unavailable;`ok])}

.qt.qetl.io.fill.repaired:{[]
    r:.qt.qetl.io.fill.first_run[];
    update v:7000f+i, status:`ok, time:time+0D01 from r where status=`unavailable}

.qt.qetl.io.fill.test_hdb_fill_patches_the_gaps_across_partitions_and_deletes_nothing:{[t]
    root:.qt.qetl.io.fill.hdb_dir[];
    m:.qetl.io.hdb[root;`time];
    run1:.qt.qetl.io.fill.first_run[];
    .qetl.io.write_keyed[m;`iofillh;run1;.qt.qetl.io.fill.hopts[]];
    m[`finish][::];
    before:raze {[root;d] select time,sym:`$string sym,k,v,status from .qt.qetl.io.fill.part[root;d]}[root] each 2026.01.02 2026.01.03;
    second:.qt.qetl.io.fill.repaired[];
    / the batch also holds a key neither partition has
    new:([] time:enlist 2026.01.03D12:00:00.000000000; sym:enlist `s9; k:enlist 99j; v:enlist 1f; status:enlist `ok);
    n:.qetl.io.write_keyed[m;`iofillh;second,new;.qt.qetl.io.fill.hopts[]];
    m[`finish][::];
    after:raze {[root;d] select time,sym:`$string sym,k,v,status from .qt.qetl.io.fill.part[root;d]}[root] each 2026.01.02 2026.01.03;
    gap:exec k from run1 where status=`unavailable;
    .qunit.assertEquals[n;(count gap)+1;"rows written: the patched ones and the one appended"];
    .qunit.assertEquals[asc exec k from after;asc (exec k from before),99;"nothing deleted, the new key added"];
    .qunit.assertTrue[all `ok=(select from after where k in gap)`status;"every gap row is patched"];
    .qunit.assertEquals[asc (select from after where k in gap)`v;asc 7000f+exec i from second where status=`ok,k in gap;"with the batch's values"];
    .qunit.assertEquals[`k xasc select from after where not k in gap,k<99;`k xasc select from before where not k in gap;"every complete row is exactly as stored, time included"];
    p:.qt.qetl.io.fill.part[root;2026.01.02];
    .qunit.assertEquals[attr get hsym `$(string .Q.par[root;2026.01.02;`iofillh]),"/sym";`p;"p# on sym after the finish"];
    rows:flip (`$string p`sym;p`time);
    .qunit.assertEquals[rows~asc rows;1b;"the partition is sorted by sym then time, as finish leaves any partition"]};

.qt.qetl.io.fill.test_hdb_fill_without_a_clash_appends_and_with_one_only_patches:{[t]
    root:.qt.qetl.io.fill.hdb_dir[];
    m:.qetl.io.hdb[root;`time];
    / no clash: every key is new, a fresh HDB takes the append path
    .qunit.assertEquals[.qetl.io.write_keyed[m;`iofillh;.qt.qetl.io.fill.first_run[];.qt.qetl.io.fill.hopts[]];12;"all twelve appended"];
    m[`finish][::];
    / a clash on the 3rd only: the 2nd's keys do not recur, so nothing there is rewritten
    one:([] time:enlist 2026.01.03D00:00:00.000000000+1000000000; sym:enlist `s1; k:enlist 1j; v:enlist 5f; status:enlist `ok);
    stored:select from .qt.qetl.io.fill.part[root;2026.01.03] where k=1;
    .qunit.assertEquals[.qetl.io.write_keyed[m;`iofillh;one;.qt.qetl.io.fill.hopts[]];0;"k 1 is complete: kept, nothing written"];
    m[`finish][::];
    .qunit.assertEquals[select time,k,v,status from .qt.qetl.io.fill.part[root;2026.01.03] where k=1;select time,k,v,status from stored;"as stored"];
    .qunit.assertEquals[count .qt.qetl.io.fill.part[root;2026.01.02];6;"the 2nd untouched"];
    .qunit.assertEquals[count .qt.qetl.io.fill.part[root;2026.01.03];6;"the 3rd holds its six"]};

.qt.qetl.io.fill.test_fill_never_clears_a_window_so_it_needs_no_eod:{[t]
    root:.qt.qetl.io.fill.hdb_dir[];
    m:.qetl.io.hdb[root;`time];
    .qetl.io.write_keyed[m;`iofillh;.qt.qetl.io.fill.first_run[];.qt.qetl.io.fill.hopts[]];
    m[`finish][::];
    / a window of days the batch has no rows in: replace would visit and clear them, fill visits only its dates
    o:@[.qt.qetl.io.fill.hopts[];`range_to;:;2026.02.01D00:00:00.000000000];
    .qunit.assertEquals[.qetl.io.write_keyed[m;`iofillh;0#.qt.qetl.io.fill.first_run[];o];0;"an empty batch writes nothing"];
    .qunit.assertEquals[(count .qt.qetl.io.fill.part[root;2026.01.02];count .qt.qetl.io.fill.part[root;2026.01.03]);6 6;"and removes nothing"]};

/ --- which gaps count: fill_columns and fill_when (#3486) -----------------------------------------

/ A quote-shaped row: id the key, bid and ask the prices, venue a label. Each stored row has a different gap.
.qt.qetl.io.fill.quotes:{[]
    ([] id:1 2 3 4 5j; bid:1 0n 0n 4 5f; ask:1 2 0n 0n 5f; venue:``a`b`c`d; time:5#.qt.qetl.io.fill.t0)}

/ Every row complete, recomputed later.
.qt.qetl.io.fill.quotes_again:{[]
    ([] id:1 2 3 4 5j; bid:9 9 9 9 9f; ask:9 9 9 9 9f; venue:`z`z`z`z`z; time:5#.qt.qetl.io.fill.t0+1D)}

.qt.qetl.io.fill.patched:{[o]
    h:.qt.qetl.io.fill.quotes[];
    r:`id xasc .qetl.io.resolve[`fill;h;.qt.qetl.io.fill.quotes_again[];.qt.qetl.io.fill.opts[],o];
    exec id from r where not time=.qt.qetl.io.fill.t0}

.qt.qetl.io.fill.test_by_default_a_gap_in_any_column_patches_the_row:{[t]
    .qunit.assertEquals[.qt.qetl.io.fill.patched ()!();1 2 3 4j;"id 1's venue, 2's bid, 3's both prices, 4's ask; id 5 is complete"];
    .qunit.assertEquals[.qt.qetl.io.fill.patched `fill_when`fill_columns!(`any;`symbol$());1 2 3 4j;"any and no columns are the defaults, spelled out"]};

.qt.qetl.io.fill.test_fill_columns_counts_only_the_gaps_in_the_columns_named:{[t]
    .qunit.assertEquals[.qt.qetl.io.fill.patched enlist[`fill_columns]!enlist `bid`ask;2 3 4j;"id 1's venue gap no longer counts"];
    .qunit.assertEquals[.qt.qetl.io.fill.patched enlist[`fill_columns]!enlist `bid;2 3j;"only a missing bid"];
    .qunit.assertEquals[.qt.qetl.io.fill.patched enlist[`fill_columns]!enlist `venue;enlist 1j;"a symbol column, named alone (an atom)"]};

.qt.qetl.io.fill.test_fill_when_all_patches_only_a_row_null_in_every_column_checked:{[t]
    .qunit.assertEquals[.qt.qetl.io.fill.patched `fill_when`fill_columns!(`all;`bid`ask);enlist 3j;"only id 3 lacks both prices"];
    .qunit.assertEquals[.qt.qetl.io.fill.patched enlist[`fill_when]!enlist `all;`long$();"no row is null in every column"];
    .qunit.assertEquals[.qt.qetl.io.fill.patched `fill_when`fill_columns!(`all;enlist `ask);3 4j;"all of one column is any of it"]};

.qt.qetl.io.fill.test_a_patch_still_replaces_the_row_whole_and_never_trades_a_value_for_a_null:{[t]
    h:.qt.qetl.io.fill.quotes[];
    r:`id xasc .qetl.io.resolve[`fill;h;.qt.qetl.io.fill.quotes_again[];.qt.qetl.io.fill.opts[],enlist[`fill_columns]!enlist `bid];
    .qunit.assertEquals[r 1;(.qt.qetl.io.fill.quotes_again[]) 1;"id 2 is the batch's row whole: its stored ask of 2 is replaced too"];
    / the batch would fill id 2's bid, but it lacks the venue the stored row holds - a column fill_columns does not name
    b:update venue:` from .qt.qetl.io.fill.quotes_again[] where id=2;
    r:`id xasc .qetl.io.resolve[`fill;h;b;.qt.qetl.io.fill.opts[],enlist[`fill_columns]!enlist `bid];
    .qunit.assertEquals[r 1;h 1;"a null outside the columns named would still erase a value, so id 2 is kept"]};

.qt.qetl.io.fill.test_the_counts_follow_the_policy:{[t]
    c:.qetl.io.fill_counts[.qt.qetl.io.fill.quotes[];.qt.qetl.io.fill.quotes_again[];.qt.qetl.io.fill.opts[],`fill_when`fill_columns!(`all;`bid`ask)];
    .qunit.assertEquals[c;`appended`patched`kept`kept_different!0 1 4 4;"id 3 patched; the four kept each differ where both hold a value"]};

.qt.qetl.io.fill.test_a_policy_naming_what_fill_never_compares_is_refused:{[t]
    h:.qt.qetl.io.fill.quotes[]; b:.qt.qetl.io.fill.quotes_again[]; o:.qt.qetl.io.fill.opts[];
    .qunit.assertThrows[.qetl.io.resolve[`fill;h;b;];o,enlist[`fill_columns]!enlist `mid;"on_conflict fill: fill_columns mid - not a column of the target";"an absent column"];
    .qunit.assertThrows[.qetl.io.resolve[`fill;h;b;];o,enlist[`fill_columns]!enlist `id;"on_conflict fill: fill_columns id - not the key or time, which fill never compares";"the key"];
    .qunit.assertThrows[.qetl.io.resolve[`fill;h;b;];o,enlist[`fill_columns]!enlist `time;"on_conflict fill: fill_columns time - not the key or time, which fill never compares";"time"];
    .qunit.assertThrows[.qetl.io.resolve[`fill;h;b;];o,enlist[`fill_when]!enlist `most;"on_conflict fill: fill_when must be one of any, all - not most";"a quantifier that is not one"]};

.qt.qetl.io.fill.test_hdb_fill_honours_the_policy:{[t]
    root:.qt.qetl.io.fill.hdb_dir[];
    m:.qetl.io.hdb[root;`time];
    o:.qt.qetl.io.fill.hopts[];
    / the first run's gap rows lack v; also blank the status of every row, a gap fill_columns will not name
    run1:update status:` from .qt.qetl.io.fill.first_run[];
    .qetl.io.write_keyed[m;`iofillh;run1;o];
    m[`finish][::];
    n:.qetl.io.write_keyed[m;`iofillh;update status:`ok from .qt.qetl.io.fill.repaired[];o,enlist[`fill_columns]!enlist `v];
    m[`finish][::];
    .qunit.assertEquals[n;count select from run1 where null v;"only the rows lacking v are written, not every row lacking a status"]};
