/ test_replay_pad.q - a replay that tolerates a log written one shape narrower than the table (.qt.qtorq.replay_pad),
/ scripts/processes/uqs_replay_pad.q. Live schema change, phases 0 and 1.
/ .
/ PHASE 0 starts a REAL TorQ segmented tickerplant (lib/torq/torq.q, one table, tabperiod logs, as the starter pack runs
/ it), publishes rows, adds a column at the end of the plant's table the way a live change would (the steps phase 2 makes
/ one function), rolls that table's log and publishes again. It shows each log segment carries the schema it was written
/ with, and that a plain `insert` replay of the old segment into the new table throws 'length - the failure the pad exists
/ to remove (that test stays true of `insert`; the pad is a different upd).
/ PHASE 1 replays the same two segments through .qtorq.replay.pad and compares with the table the rows add up to, and
/ pads every type family with its own typed null.
/ .
/ The plant is a child q started on a free port with the interpreter this suite runs on (.qt.support.spawn_q), and
/ stopped after; the two log segments are copied out of its directory first.

.qt.qtorq.replay_pad.beforeNamespace_load:{[]
    / the notice handler is defined only where the change is on
    setenv[`UQF_EXPERIMENTAL_LIVE_SCHEMA;enlist"1"];
    system"l scripts/processes/uqs_replay_pad.q";
    setenv[`UQF_EXPERIMENTAL_LIVE_SCHEMA;enlist"0"]};
.qt.qtorq.replay_pad.afterNamespace_restore:{[] delete replay from `.qtorq; ![`.;();0b;enlist `uqf_schema];};

/ The table both shapes grow into, as a replaying process holds it, and the rows the day adds up to.
.qt.qtorq.replay_pad.target:flip `time`sym`px`note!(`timestamp$();`symbol$();`float$();`symbol$())

/ Run f[dir;handle] against a plant with demo_events (time sym px), then stop it and clear its files.
/ The environment TorQ's loader reads is set for the child and put back.
.qt.qtorq.replay_pad.with_plant:{[f]
    root:first system"pwd";
    dir:first system"mktemp -d /tmp/replay_pad.XXXXXX";
    system"mkdir -p ",dir,"/tplogs ",dir,"/logs";
    (hsym `$dir,"/schema.q") 0: enlist "demo_events:([] time:`timestamp$(); sym:`symbol$(); px:`float$())";
    (hsym `$dir,"/process.csv") 0: ("host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd";"localhost,1,segmentedtickerplant,stp1,,1,0,,,,1,,q");
    names:`TORQHOME`TORQAPPHOME`TORQDATA`KDBLOG`KDBLIB`KDBCONFIG`KDBCODE`KDBAPPCONFIG`KDBAPPCODE`KDBHDB`KDBTPLOG`TORQPROCESSES;
    vals:(root,"/lib/torq";root,"/lib/torq-finance-starter-pack";dir;dir,"/logs";root,"/lib/torq/lib";root,"/lib/torq/config";
        root,"/lib/torq/code";root,"/lib/torq-finance-starter-pack/appconfig";root,"/lib/torq-finance-starter-pack/code";
        dir,"/hdb";dir,"/tplogs";dir,"/process.csv");
    old:getenv each names;
    {setenv[x;y]}'[names;vals];
    port:.qt.support.free_port[];
    script:"lib/torq/torq.q -stackid ",(string port)," -proctype segmentedtickerplant -procname stp1 -localtime 1 -g 0 -procfile ",dir,"/process.csv",
        " -load lib/torq/code/processes/segmentedtickerplant.q -schemafile ",dir,"/schema.q -tplogdir ",dir,"/tplogs -noredirect";
    pid:.qt.support.spawn_q[script;port;"";dir,"/stp.out"];
    {setenv[x;y]}'[names;old];
    r:$[.qt.support.wait_listening[port;100];
        .[{[f;dir;port] h:hopen `$":localhost:",string port; r:f[dir;h]; hclose h; (1b;r)};(f;dir;port);{(0b;x)}];
        (0b;"the plant did not start: ",last system"tail -5 ",dir,"/stp.out")];
    .qt.support.stop_pid pid;
    system"rm -rf ",dir;
    if[not first r; 'last r];
    last r}

/ The day: two rows in the old shape, the column added and the table's log rolled, three rows in the new shape.
/ TorQ's .stplg.rolllog reopens the log under the SAME name (it names it from the period, not from now) and appends: see
/ test_rolllog_alone_reopens_the_same_file. A change needs a file of its own, so the roll here names the new one from a later time.
/ The segments are copied to a directory of their own, which the caller removes.
/ @return `mt`segs`dir: the plant's meta rows for demo_events, the two log copies, the rows as they add up, the directory
.qt.qtorq.replay_pad.day:{[]
    .qt.qtorq.replay_pad.with_plant[{[dir;h]
        h(`.u.upd;`demo_events;(`a`b;1 2f));
        h".stpps.pubclear[enlist `demo_events]";
        h"demo_events:([] time:`timestamp$(); sym:`symbol$(); px:`float$(); note:`symbol$())";
        h".stpps.schemas[`demo_events]:0#demo_events; .stpps.schemasnoattributes[`demo_events]:0#demo_events; .stpps.tabcols[`demo_events]:cols demo_events";
        h".qt_roll:{[t;p] .stpm.updmeta[.stplg.multilog][`close;t;p]; .stplg.closelog each t; .stplg.msgcount[t]:0; .stplg.openlog[.stplg.multilog;.stplg.dldir;;p] each t; .stpm.updmeta[.stplg.multilog][`open;t;p]}";
        h".qt_roll[enlist `demo_events;.z.p+0D00:01]";
        h(`.u.upd;`demo_events;(`c`d`e;3 4 5f;`x`y`z));
        mt:h"select seq,logname,schema from .stpm.metatable where `demo_events in/: tbls";
        keep:first system"mktemp -d /tmp/replay_pad_segs.XXXXXX";
        segs:{[keep;i;l] p:keep,"/seg",string i; system"cp ",(1_string l)," ",p; hsym `$p}[keep]'[til count mt`logname;mt`logname];
        `mt`segs`dir!(mt;segs;keep)}]}

/ Run f[day] over the day's evidence - its assertions included - then remove the segment copies.
.qt.qtorq.replay_pad.with_day:{[f]
    d:.qt.qtorq.replay_pad.day[];
    r:@[f;d;{(`threw;x)}];
    system"rm -rf ",d`dir;
    if[(`threw)~first r; 'last r];
    r}

/ Replay a log segment into a fresh target through `upd`: `pad` pads each message before insert.
/ @param pad 1b to pad, 0b for TorQ's plain insert
.qt.qtorq.replay_pad.replay_into:{[segs;pad]
    `.qt.qtorq.replay_pad.got set .qt.qtorq.replay_pad.target;
    h:$[pad;
        {[t;x] insert[`.qt.qtorq.replay_pad.got;.qtorq.replay.pad[`.qt.qtorq.replay_pad.got;x]]};
        {[t;x] insert[`.qt.qtorq.replay_pad.got;x]}];
    {[h;p] .qetl.tick.replay[p;h]}[h] each segs;
    .qt.qtorq.replay_pad.got}

/ --- phase 0: what the plant leaves behind -------------------------------------

.qt.qtorq.replay_pad.test_each_segment_records_the_schema_it_was_written_with:{[t]
    .qt.qtorq.replay_pad.with_day[{[d]
        sch:{x`demo_events} each d[`mt]`schema;
        .qunit.assertEquals[count sch;2;"the roll made a second segment for the table"];
        .qunit.assertEquals[cols first sch;`time`sym`px;"the first segment records the shape it was opened with"];
        .qunit.assertEquals[cols last sch;`time`sym`px`note;"the second records the new column"]}]};

.qt.qtorq.replay_pad.test_plain_insert_replay_of_the_old_segment_fails_with_length:{[t]
    .qt.qtorq.replay_pad.with_day[{[d]
        .qunit.assertThrows[.qt.qtorq.replay_pad.replay_into[;0b];enlist first d`segs;"*length*";"TorQ's insert refuses a message one column short"];
        got:.qt.qtorq.replay_pad.replay_into[enlist last d`segs;0b];
        .qunit.assertEquals[count got;3;"the segment written in the new shape replays as it is"]}]};

/ TorQ's .stplg.rolllog names the new log from the PERIOD, not from now: the first roll in a period opens a file of its own
/ (the log was opened at start-up under another name), a second roll for the same table in the same period reopens that file and
/ appends to it. So a change cannot count on a fresh file per change: the in-band marker is what separates the shapes.
.qt.qtorq.replay_pad.test_rolllog_names_the_log_from_the_period_so_a_second_roll_appends:{[t]
    r:.qt.qtorq.replay_pad.with_plant[{[dir;h]
        q:"exec logname from .stpm.metatable where `demo_events in/: tbls";
        h(`.u.upd;`demo_events;(`a`b;1 2f));
        h".stplg.rolllog[.stplg.multilog;.stplg.dldir;enlist `demo_events;.z.p+0D00:01]";
        h".stplg.rolllog[.stplg.multilog;.stplg.dldir;enlist `demo_events;.z.p+0D00:02]";
        h q}];
    .qunit.assertEquals[count r;3;"three openings recorded in the meta table"];
    .qunit.assertEquals[count distinct r;2;"in two files"];
    .qunit.assertEquals[r 1;r 2;"the second roll reopened the first roll's file"]};

/ --- phase 1: the pad ----------------------------------------------------------

.qt.qtorq.replay_pad.test_the_old_segment_then_the_new_replays_to_the_rows_the_day_adds_up_to:{[t]
    .qt.qtorq.replay_pad.with_day[{[d]
        got:.qt.qtorq.replay_pad.replay_into[d`segs;1b];
        want:flip `time`sym`px`note!(got`time;`a`b`c`d`e;1 2 3 4 5f;``,`x`y`z);
        .qunit.assertEquals[got;want;"old rows carry a null symbol for the column that did not exist, new rows their value"];
        .qunit.assertEquals[.qtorq.replay.padded `.qt.qtorq.replay_pad.got;2j;"two old-shape rows were padded and counted"];
        .qunit.assertTrue[all not null got`time;"the plant's own time stamps survive the replay"]}]};

.qt.qtorq.replay_pad.test_a_message_as_wide_as_the_table_is_untouched:{[t]
    `.qt.qtorq.replay_pad.w set .qt.qtorq.replay_pad.target;
    x:(enlist 2026.11.06D10:00:00;enlist `a;enlist 1f;enlist `n);
    .qunit.assertEquals[.qtorq.replay.pad[`.qt.qtorq.replay_pad.w;x];x;"nothing to pad"]};

.qt.qtorq.replay_pad.test_columns_that_do_not_match_by_type_are_refused_not_padded:{[t]
    `.qt.qtorq.replay_pad.w set .qt.qtorq.replay_pad.target;
    .qunit.assertThrows[.qtorq.replay.pad[`.qt.qtorq.replay_pad.w];(enlist `a`b;1 2f);"qtorq.replay.pad: a message of 2 columns does not match*";"a reordered shape is not guessed"]};

/ #3680: a table keyed by a later column lists its keys first, so the logged message (the plant's order) is compared with it by the multiset of
/ types. The message comes out padded by value: its own columns untouched, typed nulls behind, in the plant's order.
.qt.qtorq.replay_pad.keyed_widened:{[kc]
    k:kc xkey flip `time`sym`px`note!(1#2026.11.06D10:00:00;1#`a;1#1f;1#`);
    `.qt.qtorq.replay_pad.kw set k;
    .qtorq.replay.pad[`.qt.qtorq.replay_pad.kw;(enlist 2026.11.06D11:00:00;enlist `b;enlist 2f)]}

.qt.qtorq.replay_pad.test_a_short_message_is_padded_for_a_table_keyed_by_a_later_column:{[t]
    want:(enlist 2026.11.06D11:00:00;enlist `b;enlist 2f;enlist `);
    .qunit.assertEquals[.qt.qtorq.replay_pad.keyed_widened enlist `sym;want;"a key that is the second column"];
    .qunit.assertEquals[.qt.qtorq.replay_pad.keyed_widened `time`sym;want;"a composite key in the plant's order"];
    .qunit.assertEquals[.qt.qtorq.replay_pad.keyed_widened `sym`time;want;"and out of it"]};

.qt.qtorq.replay_pad.test_a_wrong_type_is_still_refused_for_a_keyed_table:{[t]
    `.qt.qtorq.replay_pad.kw set `sym xkey flip `time`sym`px`note!(1#2026.11.06D10:00:00;1#`a;1#1f;1#`);
    .qunit.assertThrows[.qtorq.replay.pad[`.qt.qtorq.replay_pad.kw];(enlist 2026.11.06D11:00:00;enlist `b;enlist 2i);"qtorq.replay.pad: a message of 3 columns does not match*";"an int where the float is"]};

.qt.qtorq.replay_pad.test_wrap_pads_a_table_by_name_and_leaves_an_unknown_table_alone:{[t]
    `demo_pad_probe set .qt.qtorq.replay_pad.target;
    f:{[t;x] `.qt.qtorq.replay_pad.seen set (t;x); ::};
    .qtorq.replay.wrap[f;`demo_pad_probe;(enlist 2026.11.06D10:00:00;enlist `a;enlist 1f)];
    got:.qt.qtorq.replay_pad.seen;
    .qtorq.replay.wrap[f;`demo_pad_unknown;enlist 1 2];
    other:.qt.qtorq.replay_pad.seen;
    ![`.;();0b;enlist `demo_pad_probe];
    .qunit.assertEquals[last got;(enlist 2026.11.06D10:00:00;enlist `a;enlist 1f;enlist `);"the known table's message was padded"];
    .qunit.assertEquals[last other;enlist 1 2;"a table the process does not hold is passed on as it came"]};

/ Each type family: the first column is given, the rest are padded, and each is the null of its own type.
.qt.qtorq.replay_pad.family:{[types;nulls]
    nm:`$"c",/:string til 1+count types;
    `.qt.qtorq.replay_pad.fam set flip nm!("j",types)$\:();
    r:.qtorq.replay.pad[`.qt.qtorq.replay_pad.fam;enlist 1 2j];
    .qunit.assertEquals[count r;1+count types;"every trailing column is added"];
    .qunit.assertEquals[1_r;nulls;"each is two nulls of its own type"]}

.qt.qtorq.replay_pad.test_numeric_columns_pad_with_their_own_typed_null:{[t]
    .qt.qtorq.replay_pad.family["xhijef";(2#0x00;2#0Nh;2#0Ni;2#0Nj;2#0Ne;2#0Nf)]};

.qt.qtorq.replay_pad.test_temporal_columns_pad_with_their_own_typed_null:{[t]
    .qt.qtorq.replay_pad.family["pmdznuvt";(2#0Np;2#0Nm;2#0Nd;2#0Nz;2#0Nn;2#0Nu;2#0Nv;2#0Nt)]};

.qt.qtorq.replay_pad.test_boolean_char_and_guid_columns_pad_with_their_own_typed_null:{[t]
    .qt.qtorq.replay_pad.family["bcg";(2#0b;2#" ";2#0Ng)]};

.qt.qtorq.replay_pad.test_a_symbol_column_pads_with_the_null_symbol:{[t]
    .qt.qtorq.replay_pad.family["s";enlist 2#`]};

.qt.qtorq.replay_pad.test_a_string_column_pads_with_empty_strings_not_a_char_null:{[t]
    `.qt.qtorq.replay_pad.fam set flip `a`s!(`long$();());
    r:.qtorq.replay.pad[`.qt.qtorq.replay_pad.fam;enlist 1 2j];
    .qunit.assertEquals[last r;("";"");"two empty strings, a list of char per row"];
    .qunit.assertEquals[0h;type last r;"a mixed list, so insert accepts it into the string column"];
    insert[`.qt.qtorq.replay_pad.fam;r];
    .qunit.assertEquals[.qt.qtorq.replay_pad.fam`s;("";"");"and the table holds them"]};

/ --- phase 1: the marker ---------------------------------------------------------

/ A log written by hand: the messages as a plant's log holds them, `(`upd;t;cols)` and the marker call.
.qt.qtorq.replay_pad.write_log:{[msgs]
    p:hsym `$(first system"mktemp /tmp/replay_pad_log.XXXXXX");
    p set ();
    h:hopen p;
    {[h;m] h enlist m}[h] each msgs;
    hclose h;
    p}

/ Replay a log whose table is still one column short: the marker adds the column where it stands in the log.
.qt.qtorq.replay_pad.test_the_marker_adds_the_column_in_order_and_pads_nothing_after_it:{[t]
    `.qt.qtorq.replay_pad.m set flip `time`sym`px!(`timestamp$();`symbol$();`float$());
    tm:2026.11.06D10:00:00;
    p:.qt.qtorq.replay_pad.write_log (
        (`upd;`.qt.qtorq.replay_pad.m;(enlist tm;enlist `a;enlist 1f));
        (`uqf_schema;`.qt.qtorq.replay_pad.m;enlist `note;enlist "s");
        (`upd;`.qt.qtorq.replay_pad.m;(enlist tm;enlist `b;enlist 2f;enlist `x)));
    n:.qetl.tick.replay[p;{[t;x] insert[t;x]}];
    system"rm -f ",1_string p;
    .qunit.assertEquals[n;3;"three messages replayed"];
    .qunit.assertEquals[.qt.qtorq.replay_pad.m;flip `time`sym`px`note!(2#tm;`a`b;1 2f;`,`x);"old row null in the new column, new row its value"]};

.qt.qtorq.replay_pad.test_a_marker_for_a_column_already_there_is_a_no_op_and_a_clash_is_refused:{[t]
    `.qt.qtorq.replay_pad.m set flip `time`note!(`timestamp$();`symbol$());
    .qunit.assertEquals[uqf_schema[`.qt.qtorq.replay_pad.m;enlist `note;enlist "s"];`time`note;"already there: nothing changes"];
    r:@[{uqf_schema[x;enlist `note;enlist "f"]};`.qt.qtorq.replay_pad.m;{x}];
    .qunit.assertTrue[r like "uqf_schema: note is s but*";"another type is refused"];
    uqf_schema[`.qt.qtorq.replay_pad.m;`a`b;"fC"];
    .qunit.assertEquals[meta .qt.qtorq.replay_pad.m;meta flip `time`note`a`b!(`timestamp$();`symbol$();`float$();());"typed columns added, a string column included"]};

/ --- non-empty tables: a symbol or string list in a functional update is read as names or a call --------------------------------------

.qt.qtorq.replay_pad.test_widening_a_non_empty_table_pads_each_type_family_with_its_own_null:{[t]
    base:flip `time`sym`px!(2#2026.11.06D10:00:00;`a`b;1 2f);
    r:.qtorq.replay.widen[base;`s`c`f`j`ff;"sCFjF"];
    .qunit.assertEquals[r`s;2#`;"a symbol column, two rows: the null symbol (read as column names in a functional update)"];
    .qunit.assertEquals[r`c;("";"");"a string column: empty strings"];
    .qunit.assertEquals[r`f;(2#enlist 0#0f);"a nested float column: an empty float list per row, not \"\""];
    .qunit.assertEquals[r`j;2#0N;"a long column"];
    .qunit.assertEquals[type each r`f;9 9h;"each cell a float list"];
    .qunit.assertEquals[(exec t from meta r)3 4;"sC";"the meta letters of the new columns"]};

.qt.qtorq.replay_pad.test_the_marker_widens_a_table_holding_rows_and_keeps_its_attributes:{[t]
    `.qt.qtorq.replay_pad.g set update `g#sym from flip `time`sym`px!(3#2026.11.06D10:00:00;`a`b`c;1 2 3f);
    .qtorq.replay.marker[`.qt.qtorq.replay_pad.g;`venue`note;"sC"];
    r:.qt.qtorq.replay_pad.g;
    .qunit.assertEquals[(r`venue;r`note);(3#`;3#enlist "");"typed nulls on every row"];
    .qunit.assertEquals[(exec a from meta r) 1;`g;"the sym column's attribute is kept"]};

/ --- keyed tables held by a subscriber (#3672): the new columns are value columns, the keys stay --------------------------------------------

.qt.qtorq.replay_pad.test_the_marker_widens_a_keyed_table_in_its_value_part_and_an_upsert_then_fits:{[t]
    `.qt.qtorq.replay_pad.kt set 2!flip `time`sym`px!(2#2026.11.06D10:00:00;`a`b;1 2f);
    .qtorq.replay.marker[`.qt.qtorq.replay_pad.kt;enlist `venue;enlist "s"];
    r:.qt.qtorq.replay_pad.kt;
    .qunit.assertEquals[(cols key r;cols value r);(`time`sym;`px`venue);"the keys are untouched and the column is a value column"];
    .qunit.assertEquals[(0!r)`venue;2#`;"with nulls for the rows already held"];
    `.qt.qtorq.replay_pad.kt upsert flip `time`sym`px`venue!(enlist 2026.11.06D10:00:00;enlist `a;enlist 9f;enlist `v);
    .qunit.assertEquals[((0!.qt.qtorq.replay_pad.kt)`px;(0!.qt.qtorq.replay_pad.kt)`venue);(9 2f;`v`);"an upsert of a wider batch updates the row and keeps the other"]};

.qt.qtorq.replay_pad.test_a_short_message_pads_into_a_keyed_table:{[t]
    `.qt.qtorq.replay_pad.kt2 set 2!flip `time`sym`px`venue!(`timestamp$();`symbol$();`float$();`symbol$());
    x:.qtorq.replay.pad[`.qt.qtorq.replay_pad.kt2;(enlist 2026.11.06D10:00:00;enlist `a;enlist 1f)];
    .qunit.assertEquals[last x;enlist `;"the value part is padded with its typed null"]};

/ --- the wdb's saved pieces: a patch that fails is taken back ---------------------------------------------------------------------------

.qt.qtorq.replay_pad.test_a_failing_patch_of_a_saved_piece_leaves_the_piece_as_it_was:{[t]
    dir:first system"mktemp -d /tmp/pad_saved.XXXXXX";
    piece:hsym `$dir,"/2026.12.20/tt";
    (` sv piece,`time) set 2#2026.11.06D10:00:00;
    (` sv piece,`px) set 1 2f;
    (` sv piece,`.d) set `time`px;
    had:`wdb in key `.;
    `.wdb.savedir set hsym `$dir;
    `.wdb.hdbdir set hsym `$dir,"/hdb";
    / the first new column is fine, the second has a type letter q cannot make: the first must not stay
    r:.[.qtorq.replay.widen_saved;(`tt;`a`b;"J?");{x}];
    after:(get ` sv piece,`.d;any (`a;`$"a#";`$"a##") in key piece);
    ok:.qtorq.replay.widen_saved[`tt;enlist `c;enlist "j"];
    after2:get ` sv piece,`.d;
    if[not had; delete wdb from `.];
    system"rm -rf ",dir;
    .qunit.assertTrue[10h=type r;"the patch failed"];
    .qunit.assertEquals[after;(`time`px;0b);"and the piece is as it was: its columns, and no file of the column that had been written, a nested column's pointer files included"];
    .qunit.assertEquals[(ok;after2);(1;`time`px`c);"a good patch afterwards works"]};

/ --- findings of the live schema hunt (hunt 1223) ---------------------------------------------------------------------------------------

/ A restarted rdb holds the plant's widened table (a nested column is " " in meta, as an empty string column is), pads the log's old message with
/ "" before the marker is read, and the marker then says the column is nested: it must take that, and a repeat of the marker too.
.qt.qtorq.replay_pad.test_a_marker_for_a_nested_column_follows_a_pad_made_before_it_was_read:{[t]
    `.qt.qtorq.replay_pad.nz set .qtorq.replay.widen[flip `time`sym!(`timestamp$();`symbol$());enlist `lots;enlist "J"];
    .qunit.assertEquals[(exec t from meta .qt.qtorq.replay_pad.nz) 2;" ";"the plant's empty nested column shows as blank in meta"];
    insert[`.qt.qtorq.replay_pad.nz;.qtorq.replay.pad[`.qt.qtorq.replay_pad.nz;(enlist 2026.11.06D10:00:00;enlist `a)]];
    .qtorq.replay.marker[`.qt.qtorq.replay_pad.nz;enlist `lots;enlist "J"];
    .qunit.assertEquals[first (0!.qt.qtorq.replay_pad.nz)`lots;`long$();"the padded cell is an empty list of the marker's type"];
    insert[`.qt.qtorq.replay_pad.nz;(enlist 2026.11.06D10:00:01;enlist `b;enlist 1 2 3j)];
    .qunit.assertEquals[(.qt.qtorq.replay_pad.nz)`lots;(`long$();1 2 3j);"and the next message's list lands beside it"];
    .qunit.assertEquals[.qtorq.replay.marker[`.qt.qtorq.replay_pad.nz;enlist `lots;enlist "J"];`time`sym`lots;"a repeat of the marker is a no-op"];
    .qunit.assertThrows[.qtorq.replay.marker[`.qt.qtorq.replay_pad.nz;enlist `lots;];enlist "f";"*lots is J but the marker says f*";"another type is still refused"]};

/ After the marker the pad takes the nested column's type from it, not from meta.
.qt.qtorq.replay_pad.test_a_short_message_is_padded_with_the_nested_type_the_marker_gave:{[t]
    `.qt.qtorq.replay_pad.nk set .qtorq.replay.widen[flip `time`sym!(`timestamp$();`symbol$());enlist `lots;enlist "J"];
    .qtorq.replay.marker[`.qt.qtorq.replay_pad.nk;enlist `lots;enlist "J"];
    x:.qtorq.replay.pad[`.qt.qtorq.replay_pad.nk;(enlist 2026.11.06D10:00:00;enlist `a)];
    .qunit.assertEquals[last x;enlist `long$();"an empty long list, not an empty string"]};

/ A single-row publish logged in atom form: the time is a one-element vector and the rest are atoms.
.qt.qtorq.replay_pad.test_a_message_logged_as_atoms_is_padded_by_the_type_of_each_value:{[t]
    `.qt.qtorq.replay_pad.at set flip `time`sym`px`venue!(`timestamp$();`symbol$();`float$();`symbol$());
    x:.qtorq.replay.pad[`.qt.qtorq.replay_pad.at;(enlist 2026.11.06D10:00:00;`a;1f)];
    insert[`.qt.qtorq.replay_pad.at;x];
    .qunit.assertEquals[.qt.qtorq.replay_pad.at;flip `time`sym`px`venue!(enlist 2026.11.06D10:00:00;enlist `a;enlist 1f;enlist `);"one row, the new column null"]};

/ A table keyed by a column that is not its first: the batch lists the columns as declared, the table lists its keys first.
.qt.qtorq.replay_pad.test_a_wider_batch_widens_a_table_keyed_by_a_later_column:{[t]
    `.qt.qtorq.replay_pad.kl set `sym xkey flip `time`sym`px!(enlist 2026.11.06D10:00:00;enlist `a;enlist 1f);
    x:.qtorq.replay.fit[`.qt.qtorq.replay_pad.kl;flip `time`sym`px`venue!(enlist 2026.11.06D10:00:01;enlist `b;enlist 2f;enlist `v)];
    `.qt.qtorq.replay_pad.kl upsert x;
    .qunit.assertEquals[cols .qt.qtorq.replay_pad.kl;`sym`time`px`venue;"the table took the column"];
    .qunit.assertEquals[(0!.qt.qtorq.replay_pad.kl)`venue;`,`v;"and the row"]};

/ A wdb that is handed a wider batch before the notice widens the pieces it already saved too, or its next save fails 'mismatch.
.qt.qtorq.replay_pad.test_a_wider_batch_in_a_wdb_widens_the_saved_pieces:{[t]
    dir:first system"mktemp -d /tmp/pad_wdb.XXXXXX";
    hdb:hsym `$dir,"/hdb"; sd:hsym `$dir,"/wdb";
    old:@[value;`.proc.proctype;`];
    `.proc.proctype set `wdb;
    `.wdb.savedir set sd; `.wdb.hdbdir set hdb;
    d:` sv sd,`2026.12.23,`wt,`;
    d set .Q.en[hdb;flip `time`sym!(2#.z.p;`a`b)];
    `wt set flip `time`sym!(`timestamp$();`symbol$());
    w:.qtorq.replay.wrap[insert];
    w[`wt;flip `time`sym`venue!(1#.z.p;enlist `c;enlist `v)];
    r:@[{.[x;();,;.Q.en[y;z]];"saved"}[d;hdb];wt;{x}];
    cols0:get ` sv d,`.d;
    `.proc.proctype set old;
    delete wt from `.;
    system"rm -rf ",dir;
    .qunit.assertEquals[r;"saved";"the next save appends to the widened piece"];
    .qunit.assertEquals[cols0;`time`sym`venue;"the piece has the column"]};

/ TorQ's filter for a subscriber of some syms flips a logged message by the table's CURRENT columns: a message logged before a change is one short there.
.qt.qtorq.replay_pad.test_a_sym_filtered_replay_pads_a_message_logged_before_the_change:{[t]
    / the real .sub.replayupd, as it is defined in lib/torq/code/common/subscriptions.q
    `.sub.replayupd set {[f;tabs;syms;t;x]
        if[not (t in tabs) or tabs ~ `;:()];
        if[(syms ~ `)or 99=type syms; f[t;x];:()];
        c:cols[`. t];
        x:select from $[type[x] in 98 99h; x; 0>type first x;enlist c!x;flip c!x] where sym in syms;
        f[t;x]};
    `demo_filtered set flip `time`sym`px`venue!(`timestamp$();`symbol$();`float$();`symbol$());
    setenv[`UQF_EXPERIMENTAL_LIVE_SCHEMA;enlist"1"];
    old:@[value;`.proc.proctype;`];
    `.proc.proctype set `rdb;
    .qtorq.replay.hook_sub[];
    f:.sub.replayupd[.qtorq.replay.wrap[insert];enlist `demo_filtered;enlist `a];
    r:@[f[`demo_filtered];(2#.z.p;`a`b;1 2f);{x}];
    `.proc.proctype set old;
    setenv[`UQF_EXPERIMENTAL_LIVE_SCHEMA;enlist"0"];
    out:demo_filtered;
    delete demo_filtered from `.;
    delete replayupd from `.sub;
    delete sub_hooked from `.qtorq.replay;
    .qunit.assertTrue[not 10h=type r;"the replay did not throw"];
    .qunit.assertEquals[(count out;out`sym);(1;enlist `a);"the message was padded, then filtered to the subscribed sym: one row"]};

/ A wdb that cannot patch its saved pieces drops a wider live batch: it says which table and why, not nothing.
.qt.qtorq.replay_pad.test_a_wider_batch_a_wdb_cannot_take_is_named_in_a_warning:{[t]
    old:@[value;`.proc.proctype;`];
    `.proc.proctype set `wdb;
    `.wdb.savedir set hsym `$first system"mktemp -d /tmp/pad_warn.XXXXXX";
    d:` sv .wdb.savedir,`2026.12.23,`wn,`;
    d set .Q.en[.wdb.savedir;flip `time`sym!(enlist .z.p;enlist `a)];
    `.wdb.writedownmode set `partbyenum;
    `wn set flip `time`sym!(`timestamp$();`symbol$());
    `.qt.qtorq.replay_pad.said set ();
    was:.qtorq.replay.warn;
    `.qtorq.replay.warn set {[m] `.qt.qtorq.replay_pad.said set .qt.qtorq.replay_pad.said,enlist m; ::};
    r:.[.qtorq.replay.wrap[insert];(`wn;flip `time`sym`venue!(enlist .z.p;enlist `c;enlist `v));{x}];
    `.qtorq.replay.warn set was;
    `.proc.proctype set old;
    system"rm -rf ",1_string .wdb.savedir;
    delete wn from `.;
    delete writedownmode from `.wdb;
    .qunit.assertTrue[10h=type r;"the batch is refused"];
    .qunit.assertTrue[any .qt.qtorq.replay_pad.said like "*wn was dropped*";"and the warning names the table and the reason"]};
