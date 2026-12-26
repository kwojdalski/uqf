// test_hdb_alter.q - scripts/hdb/alter.q, the standalone script behind
// `uqs data alter` and `uqs data check --table` (.qt.qproc.hdbalter, #1755).
//
// The script exits when it has run, so each test runs it as a child q over a
// temporary HDB built here: five date partitions, the table `pb` on the last
// three only (a backfilled table), and `other` on all five, both enumerated
// against one shared sym file. Assertions read the bytes back: a change that
// "worked" is told from one that left the database unreadable only on disk.
//
// The script drives KX's dbmaint, which needs the kx.os module: the suite runs where it loads (PeachQ,
// KDB-X 5 with kx.os) and is skipped, with that reason, where it does not.


.qt.qproc.hdbalter.skip_reason:.qt.support.no_kx_os

/ A scratch directory, as a string: resolved, as the script resolves the HDB
/ (macOS's temporary directory is behind the /var -> /private/var link).
/ "(" first, so q's system does not take the leading `cd` as its own \cd.
.qt.qproc.hdbalter.scratch:{[] first system "(cd \"$(mktemp -d)\" && pwd -P)"}

/ The partitions the fixture writes, and the three that hold `pb`.
.qt.qproc.hdbalter.parts:2026.01.01+til 5
.qt.qproc.hdbalter.pb_parts:2026.01.03+til 3

/ A fixture HDB: `other` on every date, `pb` on the last three.
/ @return the HDB root, as a string
.qt.qproc.hdbalter.build:{[]
    root:.qt.qproc.hdbalter.scratch[],"/hdb";
    r:hsym `$root;
    {[r;d] (` sv r,(`$string d),`other`) set .Q.en[r] ([] time:3#d+0D; sym:`a`b`c; v:1 2 3f)}[r] each .qt.qproc.hdbalter.parts;
    {[r;d] (` sv r,(`$string d),`pb`) set .Q.en[r] ([] time:d+0D 0D01; sym:`x`a; amt:1.5 2.5; n:3 4i)}[r] each .qt.qproc.hdbalter.pb_parts;
    root}

/ Every regular file under a directory, with its bytes.
/ @param root a directory, as a string
/ @return file path -> bytes
.qt.qproc.hdbalter.snapshot:{[root]
    fs:system "find ",root," -type f | sort";
    fs!read1 each hsym each `$fs}

/ Run the script as a child q.
/ @param args its command line after the script, as a string
/ @return (output lines; exit code)
.qt.qproc.hdbalter.run:{[args]
    out:.qt.qproc.hdbalter.scratch[],"/out.txt";
    / `env` first: q's `system` reads a command starting with a q command letter as its own
    cmd:"env ",.qt.support.q_interpreter[]," scripts/hdb/alter.q ",args,
        " -q < /dev/null > ",out," 2>&1; echo $?";
    code:"J"$first system cmd;
    (read0 hsym `$out;code)}

/ Run it over `pb` in the fixture HDB `root`.
.qt.qproc.hdbalter.on:{[root;args] .qt.qproc.hdbalter.run["-hdb ",root," -table pb ",args]}

/ The journals beside an HDB, newest last.
.qt.qproc.hdbalter.journals:{[root]
    d:hsym `$root,".uqf-alter";
    $[()~key d; `symbol$(); ` sv/:d,/:asc (key d) where (key d) like "*.json"]}

/ The newest journal, as a path string.
.qt.qproc.hdbalter.journal:{[root] 1_string last .qt.qproc.hdbalter.journals[root]}

/ A journal's status.
.qt.qproc.hdbalter.status:{[root] (.j.k raze read0 last .qt.qproc.hdbalter.journals[root])`status}

/ A table's .d in one partition.
.qt.qproc.hdbalter.dcols:{[root;d;t] get ` sv (hsym `$root),(`$string d),t,`.d}

/ Rows of a cross-date select over the HDB, run in a child q: (exit code; output).
.qt.qproc.hdbalter.select:{[root;query]
    f:.qt.qproc.hdbalter.scratch[],"/select.q";
    (hsym `$f) 0: ("system \"l ",root,"\";";"-1 .j.j ",query,";";"exit 0");
    out:.qt.qproc.hdbalter.scratch[],"/select.out";
    code:"J"$first system "env ",.qt.support.q_interpreter[]," ",f," -q < /dev/null > ",out," 2>&1; echo $?";
    (code;read0 hsym `$out)}

/ Whether some line of the output holds a text, as it is: `ss`, not `like`,
/ whose patterns KDB-X refuses ('nyi) past a couple of wildcards.
.qt.qproc.hdbalter.says:{[r;text] any {[line;text] 0<count line ss text}[;text] each r 0}

/ --- a dry run ---------------------------------------------------------------

.qt.qproc.hdbalter.test_a_dry_run_writes_nothing_and_creates_no_journal:{[t]
    root:.qt.qproc.hdbalter.build[];
    before:.qt.qproc.hdbalter.snapshot[root];
    ops:("-reorder n,amt,sym,time";"-rename amt=amount";"-attr sym:g";"-cast n:long";"-fill");
    codes:{[root;op] last .qt.qproc.hdbalter.on[root;op]}[root] each ops;
    .qunit.assertEquals[codes;5#0;"each plan is valid, so each dry run exits 0"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"every file's bytes are unchanged"];
    .qunit.assertEquals[key hsym `$root,".uqf-alter";();"and no journal directory exists"]};

.qt.qproc.hdbalter.test_the_plan_names_the_journal_the_touched_and_the_skipped_partitions:{[t]
    root:.qt.qproc.hdbalter.build[];
    r:.qt.qproc.hdbalter.on[root;"-cast n:long -json"];
    .qunit.assertEquals[r 1;0;"a valid plan exits 0"];
    p:.j.k last r 0;
    .qunit.assertEquals[p`partitions_touched;string .qt.qproc.hdbalter.pb_parts;"the partitions holding pb are touched"];
    .qunit.assertEquals[p`partitions_lacking;string 2026.01.01 2026.01.02;"and the others reported, not touched"];
    .qunit.assertTrue[(0<count (p`journal) ss ".uqf-alter/") and (p`journal) like "*-pb.json";"the journal is named"];
    .qunit.assertEquals[(count root)#p`journal;root;"beside the HDB"];
    .qunit.assertTrue[0<p`bytes_rewritten;"a cast says how many bytes it rewrites"];
    .qunit.assertEquals[p`status;"planned";"and nothing more"]};

/ --- data check --table: the fill -----------------------------------------------

.qt.qproc.hdbalter.test_fill_adds_the_empty_table_only_where_missing:{[t]
    root:.qt.qproc.hdbalter.build[];
    before:.qt.qproc.hdbalter.snapshot[root];
    r:.qt.qproc.hdbalter.on[root;"-fill -apply"];
    .qunit.assertEquals[r 1;0;"the fill exits clean"];
    after:.qt.qproc.hdbalter.snapshot[root];
    .qunit.assertEquals[after key before;value before;"every file that existed - pb's rows, other, sym - is byte-identical"];
    added:(key after) except key before;
    .qunit.assertTrue[all added like root,"/2026.01.0[12]/pb/*";"only the two partitions lacking pb gained files"];
    got:{[root;d] .qt.qproc.hdbalter.dcols[root;d;`pb]}[root] each 2026.01.01 2026.01.02;
    .qunit.assertEquals[got;2#enlist `time`sym`amt`n;"in the template's column order"];
    q:.qt.qproc.hdbalter.select[root;"exec (count i;type n;type amt) from select from pb"];
    .qunit.assertEquals[q 0;0;"a cross-date select now runs"];
    .qunit.assertEquals[.j.k last q 1;6 6 9f;"six rows; n still int, amt float - the template's types"]};

.qt.qproc.hdbalter.test_a_fill_names_the_partitions_it_touches:{[t]
    / a fill noted no partitions_touched, so its summary said "applied in 0
    / partition(s)" and its override record listed none (#3246)
    root:.qt.qproc.hdbalter.build[];
    p:.j.k last first .qt.qproc.hdbalter.on[root;"-fill -json"];
    .qunit.assertEquals[p`partitions_touched;string 2026.01.01 2026.01.02;"the plan names the partitions lacking pb"];
    a:.j.k last first .qt.qproc.hdbalter.on[root;"-fill -apply -json"];
    .qunit.assertEquals[a`partitions_touched;string 2026.01.01 2026.01.02;"and so does the applied run"]};

.qt.qproc.hdbalter.test_fill_takes_its_schema_from_a_declaration_when_one_is_given:{[t]
    root:.qt.qproc.hdbalter.build[];
    decl:.qt.qproc.hdbalter.scratch[],"/decl.q";
    (hsym `$decl) 0: enlist "nt:([] time:`timestamp$(); sym:`symbol$(); note:())";
    sym_before:read1 hsym `$root,"/sym";
    r:.qt.qproc.hdbalter.run["-hdb ",root," -table nt -fill -schema ",decl," -apply"];
    .qunit.assertEquals[r 1;0;"a table no partition holds is written from its declaration"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[r;"declared in"];"and the plan says where its schema came from"];
    .qunit.assertEquals[{[root;d] .qt.qproc.hdbalter.dcols[root;d;`nt]}[root] each .qt.qproc.hdbalter.parts;5#enlist `time`sym`note;
        "every partition holds it"];
    .qunit.assertEquals[read1 hsym `$root,"/sym";sym_before;"and the shared sym file gained nothing"]};

/ The empty table a fill writes keeps the `g# the declaration gives a symbol column, as fill.q's does (#3539).
.qt.qproc.hdbalter.test_fill_from_a_declaration_keeps_a_declared_attribute_on_a_symbol_column:{[t]
    root:.qt.qproc.hdbalter.build[];
    decl:.qt.qproc.hdbalter.scratch[],"/decl.q";
    (hsym `$decl) 0: enlist "nt:([] time:`timestamp$(); sym:`g#`symbol$(); note:())";
    r:.qt.qproc.hdbalter.run["-hdb ",root," -table nt -fill -schema ",decl," -apply"];
    .qunit.assertEquals[r 1;0;"applied"];
    .qunit.assertEquals[attr get hsym `$root,"/2026.01.01/nt/sym";`g;"the attribute is on disk"]};

.qt.qproc.hdbalter.test_fill_refuses_a_declaration_the_partitions_disagree_with:{[t]
    root:.qt.qproc.hdbalter.build[];
    decl:.qt.qproc.hdbalter.scratch[],"/decl.q";
    (hsym `$decl) 0: enlist "pb:([] time:`timestamp$(); sym:`symbol$(); amt:`float$(); n:`long$())";
    before:.qt.qproc.hdbalter.snapshot[root];
    r:.qt.qproc.hdbalter.on[root;"-fill -schema ",decl," -apply"];
    .qunit.assertEquals[r 1;1;"refused"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[r;"differ from the template"] and .qt.qproc.hdbalter.says[r;"n:j"];"naming the declared shape"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[r;"n:i"] and .qt.qproc.hdbalter.says[r;"2026.01.03"];"and the shape the partitions hold"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"before any write"]};

/ --- reorder, rename, attr, cast -----------------------------------------------

.qt.qproc.hdbalter.test_a_rename_to_a_partition_column_name_is_refused_before_any_write:{[t]
    / TWINS-8: `-rename amt=date` passed dbmaint's validcolname, and the stored
    / column was then shadowed by the partition column in every query
    root:.qt.qproc.hdbalter.build[];
    before:.qt.qproc.hdbalter.snapshot[root];
    r:.qt.qproc.hdbalter.on[root;"-rename amt=date -apply"];
    .qunit.assertEquals[r 1;1;"refused"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[r;"date is the HDB's partition column"];"naming why"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"before any write"]};

/ #3305: the column-name rule a scaffold and an attachment apply
/ (uqs.model.qnames.column_name_reason) and this script's -rename are held to one
/ case table, which python/uqs/tests/test_twin_cases.py reads too. A dry run each:
/ a name the table allows plans (exit 0), one it does not is refused (exit 1).
.qt.qproc.hdbalter.test_rename_answers_the_shared_column_name_cases:{[t]
    c:.qt.support.cases "column_name_cases.tsv";
    root:.qt.qproc.hdbalter.build[];
    codes:{[root;nm] last .qt.qproc.hdbalter.on[root;"-rename amt=",nm]}[root] each c`name;
    .qunit.assertEquals[c[`name]!codes;c[`name]!`long$not "1"=first each c`allowed;"each name, as the table says"]};

.qt.qproc.hdbalter.test_reorder_changes_only_the_d_of_partitions_holding_the_table:{[t]
    root:.qt.qproc.hdbalter.build[];
    before:.qt.qproc.hdbalter.snapshot[root];
    r:.qt.qproc.hdbalter.on[root;"-reorder n,amt,sym,time -apply"];
    .qunit.assertEquals[r 1;0;"a table missing from two partitions is reordered"];
    after:.qt.qproc.hdbalter.snapshot[root];
    changed:(key before) where not (value before)~'after key before;
    .qunit.assertEquals[asc changed;asc {[root;d] root,"/",string[d],"/pb/.d"}[root] each .qt.qproc.hdbalter.pb_parts;
        "exactly the three .d files changed"];
    .qunit.assertEmpty[(key after) except key before;"nothing was added to the HDB: the journal is beside it"];
    q:.qt.qproc.hdbalter.select[root;"cols select from pb where date within 2026.01.03 2026.01.05"];
    .qunit.assertEquals[q 0;0;"a cross-date select over the partitions holding it runs"];
    .qunit.assertEquals[`$.j.k last q 1;`date`n`amt`sym`time;"in the new order"];
    .qunit.assertEquals[.qt.qproc.hdbalter.status[root];"completed";"and the journal records a completed run"]};

/ Apply `op`, then undo it from its journal: (before; after apply; after undo; outputs).
.qt.qproc.hdbalter.round_trip:{[op]
    root:.qt.qproc.hdbalter.build[];
    before:.qt.qproc.hdbalter.snapshot[root];
    a:.qt.qproc.hdbalter.on[root;op," -apply"];
    mid:.qt.qproc.hdbalter.snapshot[root];
    u:.qt.qproc.hdbalter.run["-hdb ",root," -undo ",.qt.qproc.hdbalter.journal[root]," -apply"];
    (before;mid;.qt.qproc.hdbalter.snapshot[root];a;u;.qt.qproc.hdbalter.status[root])}

/ The common assertions of a round trip.
.qt.qproc.hdbalter.assert_round_trip:{[res;what]
    .qunit.assertEquals[(res[3] 1;res[4] 1);0 0;what," and its undo both exit clean"];
    .qunit.assertTrue[not res[0]~res 1;what," changed the HDB"];
    .qunit.assertEquals[res 2;res 0;"its undo restores every file's bytes"];
    .qunit.assertEquals[res 5;"undone";"and the journal says so"]}

.qt.qproc.hdbalter.test_rename_round_trips:{[t]
    res:.qt.qproc.hdbalter.round_trip["-rename amt=amount"];
    .qt.qproc.hdbalter.assert_round_trip[res;"-rename"];
    .qunit.assertTrue[any (key res 1) like "*/2026.01.05/pb/amount";"the column file was renamed"]};

.qt.qproc.hdbalter.test_attr_round_trips:{[t]
    res:.qt.qproc.hdbalter.round_trip["-attr sym:g"];
    .qt.qproc.hdbalter.assert_round_trip[res;"-attr"]};

.qt.qproc.hdbalter.test_cast_round_trips_and_keeps_no_original_once_clean:{[t]
    res:.qt.qproc.hdbalter.round_trip["-cast n:long"];
    .qt.qproc.hdbalter.assert_round_trip[res;"-cast"];
    .qunit.assertFalse[any (key res 1) like "*.uqf-*";"a clean cast leaves no .uqf-new or .uqf-orig behind"]};

.qt.qproc.hdbalter.test_an_attribute_the_data_breaks_is_refused_before_any_write:{[t]
    root:.qt.qproc.hdbalter.build[];
    before:.qt.qproc.hdbalter.snapshot[root];
    r:.qt.qproc.hdbalter.on[root;"-attr sym:s -apply"];
    .qunit.assertEquals[r 1;1;"`x`a is not sorted"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[r;"does not satisfy `s#"];"the refusal says why"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"and nothing was written"]};

/ --- interruption ----------------------------------------------------------------

.qt.qproc.hdbalter.test_an_interrupted_run_is_undone_or_completed:{[t]
    {[op]
        root:.qt.qproc.hdbalter.build[];
        before:.qt.qproc.hdbalter.snapshot[root];
        k:.qt.qproc.hdbalter.on[root;op," -apply -test_interrupt_after 2"];
        .qunit.assertEquals[k 1;3;op," was stopped after two of three partitions"];
        .qunit.assertEquals[.qt.qproc.hdbalter.status[root];"started";"leaving a journal of a started run"];
        o:.qt.qproc.hdbalter.on[root;"-reorder time,sym,n,amt"];
        .qunit.assertTrue[(1=o 1) and .qt.qproc.hdbalter.says[o;"interrupted run"];"another operation is refused meanwhile"];
        u:.qt.qproc.hdbalter.run["-hdb ",root," -undo ",.qt.qproc.hdbalter.journal[root]," -apply"];
        .qunit.assertTrue[(0=u 1) and .qt.qproc.hdbalter.says[u;"final check clean"];"-undo ends with a clean final check"];
        .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"and restores every file"];
        .qt.qproc.hdbalter.on[root;op," -apply -test_interrupt_after 1"];
        a:.qt.qproc.hdbalter.on[root;op," -apply"];
        .qunit.assertTrue[(0=a 1) and .qt.qproc.hdbalter.says[a;"final check clean"];"running it again completes it, cleanly"];
        .qunit.assertTrue[.qt.qproc.hdbalter.says[a;"already done: 2026.01.03"];"skipping the partition already changed"];
        .qunit.assertEquals[.qt.qproc.hdbalter.status[root];"completed";"and the journal it resumed is completed"]
        } each ("-reorder n,amt,sym,time";"-rename amt=amount";"-cast n:long";"-attr sym:g")};

/ A run (or undo) killed after its LAST partition, before it closed the journal, has nothing left to change - and a journal left open
/ refuses every other operation. The rerun closes it, instead of saying "nothing to do".
.qt.qproc.hdbalter.test_a_run_killed_after_its_last_partition_is_closed_by_the_rerun:{[t]
    root:.qt.qproc.hdbalter.build[];
    .qunit.assertEquals[(.qt.qproc.hdbalter.on[root;"-addcol qty:f -apply -test_interrupt_after 3"]) 1;3;"stopped after the last partition"];
    .qunit.assertEquals[.qt.qproc.hdbalter.status[root];"started";"its journal is open"];
    a:.qt.qproc.hdbalter.on[root;"-addcol qty:f -apply"];
    .qunit.assertTrue[(0=a 1) and .qt.qproc.hdbalter.says[a;"final check clean"];"the rerun checks and finishes"];
    .qunit.assertEquals[.qt.qproc.hdbalter.status[root];"completed";"and closes the journal"];
    o:.qt.qproc.hdbalter.on[root;"-rename amt=amount -apply"];
    .qunit.assertEquals[o 1;0;"so another operation on the table is no longer refused"];
    / the same for an undo killed after its last partition
    root2:.qt.qproc.hdbalter.build[];
    .qt.qproc.hdbalter.on[root2;"-addcol qty:f -apply"];
    j:.qt.qproc.hdbalter.journal root2;
    .qt.qproc.hdbalter.run["-hdb ",root2," -undo ",j," -apply -test_interrupt_after 3"];
    .qunit.assertEquals[.qt.qproc.hdbalter.status[root2];"undoing";"the undo's journal is open"];
    u:.qt.qproc.hdbalter.run["-hdb ",root2," -undo ",j," -apply"];
    .qunit.assertTrue[(0=u 1) and .qt.qproc.hdbalter.says[u;"final check clean"];"the undo's rerun finishes"];
    .qunit.assertEquals[.qt.qproc.hdbalter.status[root2];"undone";"and closes it"]};

/ dbmaint renames a column by hard-linking the old file to the new name and only then rewriting .d: killed between the two, the new
/ name sits beside the old in a partition whose .d still lists the old. The undo removes the link, and so does the resume; so does a file
/ under the new name that is no link of the old column (a compaction or a write gave it another inode): .d lists the old.
.qt.qproc.hdbalter.test_a_rename_killed_between_dbmaints_link_and_its_dot_d_write_is_undone_and_resumed:{[t]
    {[resume]
        root:.qt.qproc.hdbalter.build[];
        .qunit.assertEquals[(.qt.qproc.hdbalter.on[root;"-rename amt=amount -apply -test_interrupt_after 1"]) 1;3;"stopped after one partition"];
        link:root,"/2026.01.04/pb/amount";
        system "ln ",root,"/2026.01.04/pb/amt ",link;
        $[resume;
            [r:.qt.qproc.hdbalter.on[root;"-rename amt=amount -apply"];
             .qunit.assertEquals[r 1;0;"the resume clears the link and finishes"]];
            [r:.qt.qproc.hdbalter.undo root;
             .qunit.assertEquals[r 1;0;"the undo succeeds"];
             .qunit.assertEquals[key hsym `$link;();"and no file under the new name is left"];
             r:.qt.qproc.hdbalter.on[root;"-rename amt=amount -apply"];
             .qunit.assertEquals[r 1;0;"so the rename can be run again"]]];
        .qunit.assertEquals[.qt.qproc.hdbalter.dcols[root;2026.01.04;`pb];`time`sym`amount`n;"every partition ends renamed"]} each 01b;
    root:.qt.qproc.hdbalter.build[];
    .qt.qproc.hdbalter.on[root;"-rename amt=amount -apply -test_interrupt_after 1"];
    (hsym `$root,"/2026.01.04/pb/amount") set 9 9f;
    r:.qt.qproc.hdbalter.undo root;
    .qunit.assertEquals[(r 1;()~key hsym `$root,"/2026.01.04/pb/amount");(0;1b);"a file under the new name in a partition the journal names is the run's, whatever it links to: .d decides"]};

/ An unfinished offline compression of the table refuses an alter of it - its recovery would put the old columns back over the change.
.qt.qproc.hdbalter.test_an_alter_is_refused_while_an_offline_compression_is_unfinished:{[t]
    root:.qt.qproc.hdbalter.build[];
    j:.qt.qproc.hdbalter.scratch[],"/journal/pb.json"; system "mkdir -p ","/" sv -1_"/" vs j; (hsym `$j) 0: enlist "{\"state\":\"installing\"}";
    mk:root,".staging/compress/2026.01.04.pb"; system "mkdir -p ","/" sv -1_"/" vs mk; (hsym `$mk) 0: enlist j;
    before:.qt.qproc.hdbalter.snapshot[root];
    o:.qt.qproc.hdbalter.on[root;"-addcol qty:f -apply"];
    .qunit.assertTrue[(1=o 1) and .qt.qproc.hdbalter.says[o;"offline compression of pb is unfinished in 2026.01.04"];"refused, naming the date"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"and nothing is written"]};

/ A column cut short while the run was stopped: the rerun refuses before it writes, and the journal is not closed.
.qt.qproc.hdbalter.test_a_column_cut_short_while_the_run_was_stopped_is_refused_and_the_journal_stays_open:{[t]
    root:.qt.qproc.hdbalter.build[];
    .qt.qproc.hdbalter.on[root;"-addcol qty:f -apply -test_interrupt_after 1"];
    f:hsym `$root,"/2026.01.05/pb/n"; f set 1#get f;
    a:.qt.qproc.hdbalter.on[root;"-addcol qty:f -apply"];
    .qunit.assertTrue[(1=a 1) and .qt.qproc.hdbalter.says[a;"differ in length in 2026.01.05"];"the resume names the ragged date before it writes"];
    .qunit.assertEquals[.qt.qproc.hdbalter.status[root];"started";"and the journal is not called completed"]};

/ An ordinary backfill adds rows to a journalled date while the journal is open or after it closed: the undo and the resume still run, and
/ the final check holds only that every column of a partition is as long as the first.
.qt.qproc.hdbalter.test_a_backfill_that_added_rows_does_not_break_the_undo_or_the_resume:{[t]
    grow:{[root] d:hsym `$root,"/2026.01.04/pb/"; {[d;c] f:` sv d,c; .[f;();,;enlist last get f]}[d] each get ` sv d,`.d};
    root:.qt.qproc.hdbalter.build[];
    .qt.qproc.hdbalter.on[root;"-addcol qty:f -apply"];
    grow root;
    u:.qt.qproc.hdbalter.undo root;
    .qunit.assertTrue[(0=u 1) and .qt.qproc.hdbalter.says[u;"final check clean"];"the undo is clean after a backfill grew a date"];
    root2:.qt.qproc.hdbalter.build[];
    .qt.qproc.hdbalter.on[root2;"-addcol qty:f -apply -test_interrupt_after 1"];
    grow root2;
    a:.qt.qproc.hdbalter.on[root2;"-addcol qty:f -apply"];
    .qunit.assertTrue[(0=a 1) and .qt.qproc.hdbalter.says[a;"final check clean"];"and so is the resume"]};

/ A date whose columns already differ in length - a torn append nobody repaired - is refused before the first write, naming it: the run
/ would otherwise change every date and end `failed` on the final check.
.qt.qproc.hdbalter.test_an_alter_over_a_ragged_date_is_refused_before_any_write:{[t]
    root:.qt.qproc.hdbalter.build[];
    f:hsym `$root,"/2026.01.04/pb/n"; f set 1#get f;
    before:.qt.qproc.hdbalter.snapshot[root];
    o:.qt.qproc.hdbalter.on[root;"-addcol qty:f -apply"];
    .qunit.assertTrue[(1=o 1) and .qt.qproc.hdbalter.says[o;"differ in length in 2026.01.04"];"refused, naming the date"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"and nothing was written"]};

/ --- plan, resume and undo agree with the write (#3190) ------------------------------

/ Undo the newest journal of `root`, applied: (output lines; exit code).
.qt.qproc.hdbalter.undo:{[root] .qt.qproc.hdbalter.run["-hdb ",root," -undo ",.qt.qproc.hdbalter.journal[root]," -apply"]}

.qt.qproc.hdbalter.test_an_undo_is_refused_on_an_hdb_its_journal_does_not_name:{[t]
    root:.qt.qproc.hdbalter.build[];
    .qt.qproc.hdbalter.on[root;"-reorder n,amt,sym,time -apply"];
    jpath:.qt.qproc.hdbalter.journal[root];
    / a copy of the changed HDB, as a restore or a test copy would be
    copy:.qt.qproc.hdbalter.scratch[],"/copy";
    system "command cp -R ",root," ",copy;
    before:.qt.qproc.hdbalter.snapshot[copy];
    r:.qt.qproc.hdbalter.run["-hdb ",copy," -undo ",jpath," -apply"];
    .qunit.assertEquals[r 1;1;"refused"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[r;"is of the HDB ",root];"naming the HDB the journal is of"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[copy];before;"the copy is not touched"];
    .qunit.assertEquals[.qt.qproc.hdbalter.status[root];"completed";"and the real run can still be undone"]};

.qt.qproc.hdbalter.test_a_resumed_run_journals_a_partition_written_since_so_undo_reverses_it:{[t]
    root:.qt.qproc.hdbalter.build[];
    k:.qt.qproc.hdbalter.on[root;"-reorder n,amt,sym,time -apply -test_interrupt_after 2"];
    .qunit.assertEquals[k 1;3;"stopped part way"];
    / a partition of pb in the source shape, written after the interrupted run
    r:hsym `$root;
    (` sv r,`2026.01.06`pb`) set .Q.en[r] ([] time:2026.01.06D0 2026.01.06D01; sym:`x`a; amt:1.5 2.5; n:3 4i);
    a:.qt.qproc.hdbalter.on[root;"-reorder n,amt,sym,time -apply"];
    .qunit.assertEquals[a 1;0;"the resumed run completes"];
    .qunit.assertEquals[.qt.qproc.hdbalter.dcols[root;2026.01.06;`pb];`n`amt`sym`time;"changing the new partition too"];
    u:.qt.qproc.hdbalter.undo[root];
    .qunit.assertTrue[(0=u 1) and .qt.qproc.hdbalter.says[u;"final check clean"];"so its undo ends clean"];
    .qunit.assertEquals[.qt.qproc.hdbalter.dcols[root;2026.01.06;`pb];`time`sym`amt`n;"and puts the new partition back"]};

.qt.qproc.hdbalter.test_a_resumed_cast_drops_the_originals_of_partitions_done_before_the_stop:{[t]
    root:.qt.qproc.hdbalter.build[];
    .qt.qproc.hdbalter.on[root;"-cast n:long -apply -test_interrupt_after 1"];
    a:.qt.qproc.hdbalter.on[root;"-cast n:long -apply"];
    .qunit.assertEquals[a 1;0;"the resumed cast completes"];
    .qunit.assertFalse[any (key .qt.qproc.hdbalter.snapshot root) like "*.uqf-*";"no partition keeps an n.uqf-orig"]};

.qt.qproc.hdbalter.test_a_cast_the_attribute_cannot_survive_is_refused_before_any_write:{[t]
    root:.qt.qproc.hdbalter.build[];
    / the last partition's amt is sorted, but not once cast to boolean: -1 0 1 -> 101b.
    / s# set by @[dir;col;`s#], which PeachQ keeps on disk as KDB-X does
    d:hsym `$root,"/2026.01.05/pb";
    (` sv d,`) set .Q.en[hsym `$root] ([] time:2026.01.05D0+0D01*til 3; sym:`x`a`b; amt:-1 0 1f; n:3 4 5i);
    @[d;`amt;`s#];
    before:.qt.qproc.hdbalter.snapshot[root];
    r:.qt.qproc.hdbalter.on[root;"-cast amt:boolean -apply"];
    .qunit.assertEquals[r 1;1;"refused"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[r;"no longer satisfies its attribute in 2026.01.05 (`s#)"];"naming the partition and the attribute"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"before any partition is written"]};

.qt.qproc.hdbalter.test_a_fill_is_refused_in_its_plan_over_a_table_directory_without_d:{[t]
    root:.qt.qproc.hdbalter.build[];
    (hsym `$root,"/2026.01.01/pb/stray") set 1 2 3;
    before:.qt.qproc.hdbalter.snapshot[root];
    d:.qt.qproc.hdbalter.on[root;"-fill"];
    .qunit.assertEquals[d 1;1;"the dry run is refused, as the write would fail"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[d;"2026.01.01 holding pb"] and .qt.qproc.hdbalter.says[d;"no .d"];"saying which partition and why"];
    a:.qt.qproc.hdbalter.on[root;"-fill -apply"];
    .qunit.assertEquals[a 1;1;"so is the write"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"and nothing is written"]};

.qt.qproc.hdbalter.test_a_fill_is_journalled_and_undone:{[t]
    root:.qt.qproc.hdbalter.build[];
    before:.qt.qproc.hdbalter.snapshot[root];
    a:.qt.qproc.hdbalter.on[root;"-fill -apply"];
    .qunit.assertEquals[a 1;0;"the fill exits clean"];
    .qunit.assertEquals[.qt.qproc.hdbalter.status[root];"completed";"and leaves a completed journal"];
    u:.qt.qproc.hdbalter.undo[root];
    .qunit.assertTrue[(0=u 1) and .qt.qproc.hdbalter.says[u;"final check clean"];"its undo ends clean"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"removing exactly the tables it wrote"];
    .qunit.assertEquals[.qt.qproc.hdbalter.status[root];"undone";"and the journal says so"]};

/ a fill is written beside the HDB and renamed in: a stage a killed run left is replaced, and no table
/ directory ever holds a part of a table
.qt.qproc.hdbalter.test_a_fill_stages_each_table_and_clears_a_stage_a_killed_run_left:{[t]
    root:.qt.qproc.hdbalter.build[];
    junk:hsym `$root,".uqf-alter/stage-pb/2026.01.01/pb/amt";
    junk 0: enlist "half a column";
    a:.qt.qproc.hdbalter.on[root;"-fill -apply"];
    .qunit.assertEquals[a 1;0;"the fill exits clean over the stale stage"];
    .qunit.assertEquals[key hsym `$root,".uqf-alter/stage-pb";();"the stage is gone"];
    d:{[root;d] get hsym `$root,"/",string[d],"/pb/.d"}[root] each 2026.01.01 2026.01.02;
    .qunit.assertEquals[d;2#enlist `time`sym`amt`n;"both tables are whole, with their .d"]};

.qt.qproc.hdbalter.test_a_fills_undo_never_removes_a_table_that_gained_rows:{[t]
    root:.qt.qproc.hdbalter.build[];
    .qt.qproc.hdbalter.on[root;"-fill -apply"];
    r:hsym `$root;
    (` sv r,`2026.01.01`pb`) set .Q.en[r] ([] time:1#2026.01.01D0; sym:1#`x; amt:1#1.5; n:1#3i);
    before:.qt.qproc.hdbalter.snapshot[root];
    u:.qt.qproc.hdbalter.undo[root];
    .qunit.assertEquals[u 1;1;"refused"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[u;"no longer the empty"];"saying the table is no longer the fill's"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"and nothing is removed"]};

.qt.qproc.hdbalter.test_a_cast_keeps_a_compressed_column_compressed:{[t]
    root:.qt.qproc.hdbalter.build[];
    files:{[root;d] hsym `$root,"/",string[d],"/pb/n"}[root] each .qt.qproc.hdbalter.pb_parts;
    {[f] v:get f; hdel f; (f;17;2;6) set v} each files;
    a:.qt.qproc.hdbalter.on[root;"-cast n:long -apply"];
    .qunit.assertEquals[a 1;0;"the cast exits clean"];
    .qunit.assertEquals[{[f] (-21!f)`algorithm} each files;3#2i;"every cast column is still gzip-compressed"];
    .qunit.assertEquals[{[f] type get f} each files;3#7h;"and long"];
    u:.qt.qproc.hdbalter.undo[root];
    .qunit.assertEquals[u 1;0;"the undo exits clean"];
    .qunit.assertEquals[{[f] (-21!f)`algorithm} each files;3#2i;"and the restored columns are compressed too"]};

.qt.qproc.hdbalter.test_refusals_name_the_operation_not_a_single_dash_flag:{[t]
    root:.qt.qproc.hdbalter.build[];
    cases:(("-cast n:decimal";"cannot cast to decimal: not a type");
           ("-cast n";"a cast takes COLUMN:VALUE");
           ("-attr sym:z";"an attribute is p, s, g, u or none");
           ("-rename amt";"a rename takes COLUMN:VALUE"));
    got:{[root;c] r:.qt.qproc.hdbalter.on[root;c 0];
        refusal:raze r[0] where 0<count each r[0] ss\:"refused:";
        (r 1;0<count refusal ss c 1;any 0<count each refusal ss/:("-cast";"-attr";"-rename";"symbol changes"))}[root] each cases;
    .qunit.assertEquals[got;(count cases)#enlist (1;1b;0b);"each is refused for what it is, naming no q flag"]};

/ --- the write lock (#2740) ------------------------------------------------------

/ Take or give up an HDB root's write lock for a holder pid, through
/ hdb/lock.q, as `uqs data migrate` does.
/ @return the exit code
.qt.qproc.hdbalter.lock:{[action;root;pid]
    "J"$first system "env ",.qt.support.q_interpreter[]," scripts/hdb/lock.q ",action," ",root," ",string[pid],
        " -q < /dev/null > /dev/null 2>&1; echo $?"}

/ The lock beside a fixture HDB.
.qt.qproc.hdbalter.lock_path:{[root] hsym `$root,".write.lock"}

.qt.qproc.hdbalter.test_a_run_is_refused_while_a_live_writer_holds_the_lock:{[t]
    root:.qt.qproc.hdbalter.build[];
    before:.qt.qproc.hdbalter.snapshot[root];
    .qunit.assertEquals[.qt.qproc.hdbalter.lock["acquire";root;.z.i];0;"this process holds the lock"];
    r:.qt.qproc.hdbalter.on[root;"-reorder n,amt,sym,time -apply"];
    .qt.qproc.hdbalter.lock["release";root;.z.i];
    .qunit.assertEquals[r 1;1;"the run is refused"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[r;"write lock is held"];"saying the lock is held"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[r;string .z.i];"and by which process"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"and nothing was written"];
    .qunit.assertEquals[.qt.qproc.hdbalter.journals[root];`symbol$();"not even a journal"]};

.qt.qproc.hdbalter.test_a_dead_holders_lock_is_broken_and_an_applied_run_gives_it_up:{[t]
    root:.qt.qproc.hdbalter.build[];
    dead:"J"$first system "sh -c 'echo $$'";
    .qunit.assertEquals[.qt.qproc.hdbalter.lock["acquire";root;dead];0;"a lock left by a process that is gone"];
    r:.qt.qproc.hdbalter.on[root;"-reorder n,amt,sym,time -apply"];
    .qunit.assertTrue[(0=r 1) and .qt.qproc.hdbalter.says[r;"final check clean"];"the run breaks it and completes"];
    .qunit.assertTrue[()~key .qt.qproc.hdbalter.lock_path root;"and gives the lock up when it ends"]};

.qt.qproc.hdbalter.test_a_refused_run_gives_the_lock_up:{[t]
    root:.qt.qproc.hdbalter.build[];
    r:.qt.qproc.hdbalter.on[root;"-attr sym:s -apply"];
    .qunit.assertEquals[r 1;1;"refused after it took the lock"];
    .qunit.assertTrue[()~key .qt.qproc.hdbalter.lock_path root;"and the lock is not left behind"]};

.qt.qproc.hdbalter.test_a_dry_run_takes_no_lock:{[t]
    root:.qt.qproc.hdbalter.build[];
    .qunit.assertEquals[.qt.qproc.hdbalter.lock["acquire";root;.z.i];0;"this process holds the lock"];
    r:.qt.qproc.hdbalter.on[root;"-reorder n,amt,sym,time"];
    .qt.qproc.hdbalter.lock["release";root;.z.i];
    .qunit.assertEquals[r 1;0;"a plan is read under a held lock"]};

/ --- refusals ----------------------------------------------------------------------

.qt.qproc.hdbalter.test_partitions_that_disagree_are_refused_before_any_write_naming_each_shape:{[t]
    root:.qt.qproc.hdbalter.build[];
    / one partition holds pb with its columns in another order
    @[hsym `$root,"/2026.01.04/pb";`.d;:;`time`sym`n`amt];
    before:.qt.qproc.hdbalter.snapshot[root];
    r:.qt.qproc.hdbalter.on[root;"-cast n:long -apply"];
    .qunit.assertEquals[r 1;1;"refused"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[r;"disagree"];"saying the partitions disagree"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[r;"time:p, sym:s, amt:f, n:i  <- 2026.01.03, 2026.01.05"];"naming one shape and its partitions"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[r;"time:p, sym:s, n:i, amt:f  <- 2026.01.04"];"and the other"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"before any write"]};

.qt.qproc.hdbalter.test_the_operations_own_mistakes_are_refused:{[t]
    root:.qt.qproc.hdbalter.build[];
    cases:(("-reorder n,amt";"exactly the columns");
           ("-cast sym:long";"a symbol column");
           ("-cast n:symbol";"cannot cast to symbol");
           ("-rename amt=sym";"already a column");
           ("-rename nope=x";"no column nope");
           ("-reorder time -rename a=b";"one operation per run"));
    got:{[root;c] r:.qt.qproc.hdbalter.on[root;c 0]; (r 1;.qt.qproc.hdbalter.says[r;c 1])}[root] each cases;
    .qunit.assertEquals[got;(count cases)#enlist (1;1b);"each is refused, saying why"]};

/ --- a segmented database ---------------------------------------------------------

.qt.qproc.hdbalter.test_a_segmented_database_is_followed_through_par_txt:{[t]
    base:.qt.qproc.hdbalter.scratch[];
    root:base,"/hdb";
    segs:base,/:("/seg1";"/seg2");
    system "mkdir -p ",root," "," " sv segs;
    (hsym `$root,"/par.txt") 0: segs;
    r:hsym `$root;
    {[r;s;d] (` sv (hsym `$s),(`$string d),`pb`) set .Q.en[r] ([] time:2#d+0D; sym:`x`y; n:1 2i)}[r]'[segs;2026.01.01 2026.01.02];
    res:.qt.qproc.hdbalter.on[root;"-reorder n,sym,time -apply"];
    .qunit.assertEquals[res 1;0;"the reorder exits clean"];
    got:{[s;d] get ` sv (hsym `$s),(`$string d),`pb`.d}'[segs;2026.01.01 2026.01.02];
    .qunit.assertEquals[got;2#enlist `n`sym`time;"both segments' partitions were reordered"]};

/ --- #3269: refusals by name, and paths whatever they hold --------------------------

/ ERRMSG-4: -1# of no partition is a null, not none - the fill took it for a template and
/ died on q's bare 'rank, where it should say there is no schema to fill from.
.qt.qproc.hdbalter.test_a_fill_of_a_table_no_partition_holds_and_no_schema_declares_is_refused_by_name:{[t]
    root:.qt.qproc.hdbalter.build[];
    before:.qt.qproc.hdbalter.snapshot[root];
    r:.qt.qproc.hdbalter.run["-hdb ",root," -table nosuch -fill"];
    .qunit.assertEquals[r 1;1;"refused"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[r;"refused: no partition holds nosuch and no schema declares it"];"naming what is missing"];
    .qunit.assertFalse[.qt.qproc.hdbalter.says[r;"rank"];"not q's bare error"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"and nothing written"]};

/ ERRMSG-7: a refusal tells a person what to run - `uqs data alter --undo` - not the script's own -undo.
.qt.qproc.hdbalter.test_an_interrupted_runs_refusal_names_the_uqs_undo_not_a_q_flag:{[t]
    root:.qt.qproc.hdbalter.build[];
    .qt.qproc.hdbalter.on[root;"-reorder n,amt,sym,time -apply -test_interrupt_after 2"];
    o:.qt.qproc.hdbalter.on[root;"-rename amt=amount"];
    refusal:raze o[0] where 0<count each o[0] ss\:"refused:";
    .qunit.assertEquals[o 1;1;"another operation is refused"];
    .qunit.assertTrue[0<count refusal ss "uqs data alter --undo JOURNAL";"naming the command"];
    .qunit.assertTrue[0<count refusal ss .qt.qproc.hdbalter.journal[root];"and the journal"];
    .qunit.assertFalse[0<count refusal ss " -undo";"never the script's single-dash flag"]};

/ OPSSCR-3 and OPSSCR-10: an HDB and a declaration under a directory whose name holds a space
/ and a quote. `\l` refused the space ('nyi on KDB-X), and the quote ended the shell's quoting.
.qt.qproc.hdbalter.test_a_fill_runs_over_an_hdb_and_schema_under_a_path_with_a_space_and_a_quote:{[t]
    base:.qt.qproc.hdbalter.scratch[],"/it's a dir";
    root:base,"/hdb";
    r:hsym `$root;
    {[r;d] (` sv r,(`$string d),`other`) set .Q.en[r] ([] time:3#d+0D; sym:`a`b`c; v:1 2 3f)}[r] each 2026.01.01 2026.01.02;
    sf:base,"/database.q";
    (hsym `$sf) 0: enlist "pb:([] time:`timestamp$(); sym:`symbol$(); amt:`float$())";
    word:{[s] "'",ssr[s;"'";"'\\''"],"'"};
    res:.qt.qproc.hdbalter.run["-hdb ",word[root]," -table pb -fill -schema ",word[sf]," -apply"];
    .qunit.assertEquals[res 1;0;"the fill exits clean"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[res;"final check clean"];"and its final check is clean"];
    .qunit.assertEquals[{[r;d] get ` sv r,(`$string d),`pb`.d}[r] each 2026.01.01 2026.01.02;2#enlist `time`sym`amt;
        "both partitions hold the declared table"];
    .qunit.assertEquals[count .qt.qproc.hdbalter.journals root;1;"its journal is beside the HDB, named whole"]};

/ --- #3347: a rename stopped part way, undone over a newer partition, and old journals ---

/ A fixture HDB whose `nt` holds a nested column, note, on three dates: a column of
/ three files - note, note# - which a rename moves one at a time.
/ @return the HDB root, as a string
.qt.qproc.hdbalter.build_nested:{[]
    root:.qt.qproc.hdbalter.scratch[],"/hdb";
    r:hsym `$root;
    {[r;d] (` sv r,(`$string d),`nt`) set .Q.en[r] ([] sym:`a`b`c; px:1 2 3f; note:("xx";"yy";"zzz"))}[r] each 2026.01.05+til 3;
    root}

/ A rename killed between dbmaint's steps leaves the new name hard-linked beside the old one in a partition, .d still the
/ old: the database stays loadable and readable, and the next run stops on dbmaint's EEXIST, naming the file.
.qt.qproc.hdbalter.test_a_rename_stopped_between_dbmaints_steps_leaves_a_loadable_database_and_is_named:{[t]
    root:.qt.qproc.hdbalter.build_nested[];
    p:root,"/2026.01.06/nt/";
    system "ln ",p,"note ",p,"memo; ln ",p,"note# ",p,"memo#";
    a:.qt.qproc.hdbalter.run["-hdb ",root," -table nt -rename note=memo -apply"];
    .qunit.assertEquals[a 1;1;"the run stops"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[a;"EEXIST"];"on dbmaint's refusal"];
    q:.qt.qproc.hdbalter.select[root;"exec note from select from nt"];
    .qunit.assertEquals[q 0;0;"a cross-date select still reads the old name"];
    .qunit.assertEquals[.j.k last q 1;9#("xx";"yy";"zzz");"every row as written"]};

.qt.qproc.hdbalter.test_an_undo_is_refused_in_its_plan_over_a_partition_written_since_in_the_new_shape:{[t]
    / OPSSCR3-7: the undo reversed only its journal's partitions and planned as valid,
    / then failed its final check with the HDB's partitions disagreeing
    root:.qt.qproc.hdbalter.build_nested[];
    a:.qt.qproc.hdbalter.run["-hdb ",root," -table nt -rename note=memo -apply"];
    .qunit.assertEquals[a 1;0;"the rename completes"];
    r:hsym `$root;
    (` sv r,`2026.01.08`nt`) set .Q.en[r] ([] sym:`a`b; px:5 6f; memo:("pp";"qq"));
    before:.qt.qproc.hdbalter.snapshot[root];
    p:.qt.qproc.hdbalter.run["-hdb ",root," -undo ",.qt.qproc.hdbalter.journal[root]];
    .qunit.assertEquals[p 1;1;"the plan is refused"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[p;"written since the run, which its journal does not name"];"saying why"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[p;"2026.01.08 (sym:s, px:f, memo:"];"naming the partition and its shape"];
    u:.qt.qproc.hdbalter.undo[root];
    .qunit.assertEquals[u 1;1;"and so is the applied undo"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"before any write"];
    .qunit.assertEquals[.qt.qproc.hdbalter.status[root];"completed";"the run stays done"]};

/ A journal an earlier alter.q wrote: the rename amt=amount stopped after 2026.01.03, its name
/ then rewritten to amt=AmtX, which #3311's lower_snake_case rule refuses for a new rename.
.qt.qproc.hdbalter.old_camel_rename:{[root]
    k:.qt.qproc.hdbalter.on[root;"-rename amt=amount -apply -test_interrupt_after 1"];
    .qunit.assertEquals[k 1;3;"stopped after one partition"];
    p:root,"/2026.01.03/pb/";
    system "mv ",p,"amount ",p,"AmtX";
    @[hsym `$p;`.d;:;`time`sym`AmtX`n];
    j:.qt.qproc.hdbalter.journal[root];
    (hsym `$j) 0: enlist ssr[raze read0 hsym `$j;"amount";"AmtX"];
    j}

.qt.qproc.hdbalter.test_a_journalled_rename_to_a_name_since_refused_still_resumes:{[t]
    / ARCHFIX-1: the name rules ran again on a resume and an undo, so a rename an
    / earlier alter.q journalled could be neither finished nor undone
    root:.qt.qproc.hdbalter.build[];
    .qt.qproc.hdbalter.old_camel_rename[root];
    a:.qt.qproc.hdbalter.on[root;"-rename amt=AmtX -apply"];
    .qunit.assertEquals[a 1;0;"the resume completes"];
    .qunit.assertEquals[{[root;d] .qt.qproc.hdbalter.dcols[root;d;`pb]}[root] each .qt.qproc.hdbalter.pb_parts;3#enlist `time`sym`AmtX`n;
        "every partition holds the journalled name"];
    n:.qt.qproc.hdbalter.on[root;"-rename n=Count"];
    .qunit.assertTrue[(1=n 1) and .qt.qproc.hdbalter.says[n;"is not lower_snake_case"];"a new rename is still held to the rule"]};

.qt.qproc.hdbalter.test_a_journalled_rename_to_a_name_since_refused_is_still_undone:{[t]
    root:.qt.qproc.hdbalter.build[];
    before:.qt.qproc.hdbalter.snapshot[root];
    .qt.qproc.hdbalter.old_camel_rename[root];
    u:.qt.qproc.hdbalter.undo[root];
    .qunit.assertTrue[(0=u 1) and .qt.qproc.hdbalter.says[u;"final check clean"];"-undo ends with a clean final check"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"and restores every file"]};

.qt.qproc.hdbalter.test_a_relative_par_txt_segment_is_read_against_the_root:{[t]
    / OPSSCR3-2: allpaths read a relative segment against the working directory, so
    / run from anywhere but the root the fill found no partition at all
    base:.qt.qproc.hdbalter.scratch[];
    root:base,"/hdb";
    r:hsym `$root;
    system "mkdir -p ",root,"/seg1";
    (` sv r,`par.txt) 0: enlist "seg1";
    (` sv r,`seg1`2026.01.05`pb`) set .Q.en[r] ([] time:2#2026.01.05D0; sym:`x`y; n:1 2i);
    (` sv r,`seg1`2026.01.05`other`) set .Q.en[r] ([] v:1 2f);
    res:.qt.qproc.hdbalter.run["-hdb ",root," -table other -fill -json"];
    .qunit.assertEquals[res 1;0;"the plan is valid"];
    .qunit.assertEquals[(.j.k last res 0)`partitions_holding;enlist "2026.01.05";"the segment's partition is found"]};

/ --- #3239 (DOCS-4): a rename journalled as old=new resumes and undoes as old:new ---

.qt.qproc.hdbalter.test_a_rename_journalled_old_equals_new_resumes_as_old_colon_new:{[t]
    / `uqs data alter` passed -rename old=new before #3239 and passes old:new since:
    / a run interrupted under the old spelling must resume under the new one
    root:.qt.qproc.hdbalter.build_nested[];
    k:.qt.qproc.hdbalter.run["-hdb ",root," -table nt -rename note=memo -apply -test_interrupt_after 1"];
    .qunit.assertEquals[k 1;3;"stopped after one partition"];
    a:.qt.qproc.hdbalter.run["-hdb ",root," -table nt -rename note:memo -apply -json"];
    .qunit.assertEquals[a 1;0;"the old journal's run resumes under the new spelling"];
    .qunit.assertEquals[(.j.k last a 0)`status;"applied";"and completes"]};

.qt.qproc.hdbalter.test_a_new_rename_is_journalled_as_typed:{[t]
    root:.qt.qproc.hdbalter.build_nested[];
    before:.qt.qproc.hdbalter.snapshot[root];
    a:.qt.qproc.hdbalter.run["-hdb ",root," -table nt -rename note:memo -apply -json"];
    .qunit.assertEquals[(.j.k last a 0)`argument;"note:memo";"the plan prints the rename as OLD:NEW"];
    u:.qt.qproc.hdbalter.undo[root];
    .qunit.assertEquals[u 1;0;"its journal undoes"];
    .qunit.assertEquals[.qt.qproc.hdbalter.snapshot[root];before;"every file restored"]};

/ --- -map over a null symbol (hunt 1218 H1) -------------------------------------

.qt.qproc.hdbalter.test_a_map_names_a_null_symbol_with_an_empty_from:{[t]
    root:.qt.qproc.hdbalter.scratch[],"/hdb";
    r:hsym `$root;
    (` sv r,`2026.01.01`tr`) set .Q.en[r] ([] time:3#2026.01.01D; side:`buy``sell);
    a:"-hdb ",root," -table tr -map side:buy=1,sell=-1 ";
    f:.qt.qproc.hdbalter.run[a,"-apply"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[f;"side holds (null) in 2026.01.01"];"the refusal names the null, not an empty string"];
    .qunit.assertEquals[f 1;1;"refused"];
    g:.qt.qproc.hdbalter.run["-hdb ",root," -table tr -map side:buy=1,sell=-1,=0 -apply"];
    .qunit.assertEquals[g 1;0;"applied with the null named"];
    .qunit.assertEquals[get ` sv r,`2026.01.01`tr`side;1 0 -1j;"the null became 0"]};

.qt.qproc.hdbalter.test_a_map_undo_restores_the_null_symbol_as_the_enum_null:{[t]
    root:.qt.qproc.hdbalter.scratch[],"/hdb";
    r:hsym `$root;
    (` sv r,`2026.01.01`tr`) set .Q.en[r] ([] time:3#2026.01.01D; side:`buy``sell);
    before:get ` sv r,`sym;
    .qunit.assertEquals[(.qt.qproc.hdbalter.run["-hdb ",root," -table tr -map side:buy=1,sell=-1,=0 -apply"]) 1;0;"applied"];
    .qunit.assertEquals[(.qt.qproc.hdbalter.undo[root]) 1;0;"undone"];
    c:get ` sv r,`2026.01.01`tr`side;
    .qunit.assertEquals[(`long$c;get ` sv r,`sym);(0 0N 1;before);"the null is the enum null again and the domain gained no empty symbol"]};

/ --- -map over a column enumerated against another domain ---------------------------

/ the column is decoded, and its undo re-encoded, through the domain it is enumerated against, not `sym
.qt.qproc.hdbalter.test_a_map_reads_and_restores_a_column_through_its_own_domain:{[t]
    root:.qt.qproc.hdbalter.scratch[],"/hdb";
    r:hsym `$root;
    sym::`buy`sell`x;
    dom2::`sell`buy;
    (` sv r,`dom2) set dom2;
    (` sv r,`sym) set sym;
    {[r;d] (` sv r,d,`tr`) set ([] time:2#"D"$string d; side:`dom2$`sell`buy)}[r] each `2026.01.01`2026.01.02;
    a:"-hdb ",root," -table tr -map side:buy=1,sell=-1 ";
    f:.qt.qproc.hdbalter.run[a,"-apply"];
    .qunit.assertEquals[f 1;0;"applied"];
    .qunit.assertEquals[get ` sv r,`2026.01.01`tr`side;-1 1j;"sell is -1 and buy 1, through dom2"];
    u:.qt.qproc.hdbalter.undo[root];
    .qunit.assertEquals[u 1;0;"undone"];
    c:get ` sv r,`2026.01.01`tr`side;
    .qunit.assertEquals[(key c;value c);(`dom2;`sell`buy);"enumerated against dom2 again, as it was"];
    delete sym from `.; delete dom2 from `.};

/ a `sym compact` between the map and its undo drops the symbols the longs replaced; the undo puts them back in the domain
.qt.qproc.hdbalter.test_a_map_undo_restores_symbols_a_compact_dropped_from_the_domain:{[t]
    root:.qt.qproc.hdbalter.scratch[],"/hdb";
    r:hsym `$root;
    sym::`buy`sell`x;
    (` sv r,`sym) set sym;
    (` sv r,`2026.01.01`tr`) set ([] time:2#2026.01.01D; side:`sym$`sell`buy);
    a:"-hdb ",root," -table tr -map side:buy=1,sell=-1 ";
    .qunit.assertEquals[(.qt.qproc.hdbalter.run[a,"-apply"]) 1;0;"applied"];
    (` sv r,`sym) set enlist `x;
    u:.qt.qproc.hdbalter.undo[root];
    .qunit.assertEquals[u 1;0;"undone, though the domain no longer holds buy or sell"];
    sym::get ` sv r,`sym;
    c:get ` sv r,`2026.01.01`tr`side;
    .qunit.assertEquals[(key c;value c);(`sym;`sell`buy);"the symbols are back"];
    delete sym from `.};

/ --- -attr undo over a partition holding a third attribute -----------------------

/ a partition left with neither the journalled attribute nor the target (what a run that fails its final check leaves,
/ as -attr g does on PeachQ) is still restored by the undo
.qt.qproc.hdbalter.test_an_attr_undo_restores_a_partition_holding_a_third_attribute:{[t]
    root:.qt.qproc.hdbalter.build[];
    .qunit.assertEquals[(.qt.qproc.hdbalter.on[root;"-attr n:s -apply"]) 1;0;"s# applied"];
    / this run's exit is not asserted: where g# is not kept it fails its check and leaves the column plain
    .qt.qproc.hdbalter.on[root;"-attr n:g -apply"];
    u:.qt.qproc.hdbalter.undo[root];
    .qunit.assertEquals[u 1;0;"the undo exits clean"];
    .qunit.assertEquals[{attr get hsym `$x,"/",string[y],"/pb/n"}[root] each .qt.qproc.hdbalter.pb_parts;3#`s;"each partition has the journalled s# back"]};

/ --- -addcol: a column appended to every partition holding the table (live schema change) ---

.qt.qproc.hdbalter.test_addcol_appends_a_null_column_to_each_holding_partition_only:{[t]
    root:.qt.qproc.hdbalter.build[];
    r:.qt.qproc.hdbalter.on[root;"-addcol venue:s -apply"];
    .qunit.assertEquals[r 1;0;"the run exits clean"];
    got:{[root;d] .qt.qproc.hdbalter.dcols[root;d;`pb]}[root] each .qt.qproc.hdbalter.pb_parts;
    .qunit.assertEquals[got;3#enlist `time`sym`amt`n`venue;"the column is last, in each partition holding pb"];
    .qunit.assertEquals[key hsym `$root,"/2026.01.01";enlist `other;"a partition without pb gained nothing"];
    q:.qt.qproc.hdbalter.select[root;"exec (count i;count where null venue) from select from pb where date>=2026.01.03"];
    .qunit.assertEquals[q 0;0;"a cross-date select naming it runs"];
    .qunit.assertEquals[.j.k last q 1;6 6f;"six rows, every value of the new column null"]};

.qt.qproc.hdbalter.test_addcol_writes_a_column_compressed_as_the_partition_is:{[t]
    root:.qt.qproc.hdbalter.build[];
    files:raze {[root;d] {[root;d;c] hsym `$root,"/",string[d],"/pb/",string c}[root;d] each `time`sym`amt`n}[root] each .qt.qproc.hdbalter.pb_parts;
    {[f] v:get f; hdel f; (f;17;2;6) set v} each files;
    .qunit.assertEquals[(.qt.qproc.hdbalter.on[root;"-addcol qty:f -apply"]) 1;0;"applied"];
    added:{[root;d] hsym `$root,"/",string[d],"/pb/qty"}[root] each .qt.qproc.hdbalter.pb_parts;
    .qunit.assertEquals[{[f] (-21!f)`algorithm} each added;3#2i;"the new column is gzip-compressed like its neighbors"]};

/ an HDB with no sym file: the null symbol is the enum null, and the domain it names exists
.qt.qproc.hdbalter.test_a_symbol_addcol_over_an_hdb_with_no_sym_file_is_all_null:{[t]
    root:.qt.qproc.hdbalter.scratch[],"/hdb";
    {[r;d] (` sv (hsym `$r),(`$string d),`nt`) set ([] a:1 2f)}[root] each 2026.01.05 2026.01.06;
    .qunit.assertEquals[(.qt.qproc.hdbalter.run["-hdb ",root," -table nt -addcol v:s -apply"]) 1;0;"applied"];
    q:.qt.qproc.hdbalter.select[root;"exec count where null v from nt"];
    .qunit.assertEquals[(q 0;.j.k last q 1);(0;4f);"all four rows are null: the column's domain is a file that exists"]};

/ a run stopped between dbmaint's two writes leaves a column file .d does not list
.qt.qproc.hdbalter.interrupted_addcol:{[]
    root:.qt.qproc.hdbalter.build[];
    .qunit.assertEquals[(.qt.qproc.hdbalter.on[root;"-addcol qty:f -apply -test_interrupt_after 1"]) 1;3;"stopped after one partition"];
    stray:hsym `$root,"/2026.01.05/pb/qty";
    stray set 0n 0n;
    (root;stray)}

.qt.qproc.hdbalter.test_an_interrupted_addcol_with_an_unlisted_column_file_resumes:{[t]
    ic:.qt.qproc.hdbalter.interrupted_addcol[];
    r:.qt.qproc.hdbalter.on[ic 0;"-addcol qty:f -apply"];
    .qunit.assertEquals[r 1;0;"the resume clears the file and finishes"];
    got:{[root;d] .qt.qproc.hdbalter.dcols[root;d;`pb]}[ic 0] each .qt.qproc.hdbalter.pb_parts;
    .qunit.assertEquals[got;3#enlist `time`sym`amt`n`qty;"every partition lists the column"]};

.qt.qproc.hdbalter.test_the_undo_of_an_interrupted_addcol_removes_an_unlisted_column_file:{[t]
    ic:.qt.qproc.hdbalter.interrupted_addcol[];
    u:.qt.qproc.hdbalter.undo[ic 0];
    .qunit.assertEquals[u 1;0;"undone"];
    .qunit.assertEquals[key ic 1;();"the file .d never listed is gone"];
    .qunit.assertEquals[(.qt.qproc.hdbalter.on[ic 0;"-addcol qty:f -apply"]) 1;0;"and the column can be added again"]};

.qt.qproc.hdbalter.test_a_numeric_addcol_creates_no_sym_file_and_a_symbol_one_removes_what_it_made:{[t]
    root:.qt.qproc.hdbalter.scratch[],"/hdb";
    {[r;d] (` sv (hsym `$r),(`$string d),`nt`) set ([] a:1 2f)}[root] each 2026.01.05 2026.01.06;
    .qt.qproc.hdbalter.run["-hdb ",root," -table nt -addcol q:f -apply"];
    .qunit.assertEquals[key hsym `$root,"/sym";();"a float column needs no domain"];
    .qt.qproc.hdbalter.run["-hdb ",root," -table nt -addcol v:s -apply"];
    .qunit.assertTrue[not ()~key hsym `$root,"/sym";"a symbol column creates its empty domain"];
    u:.qt.qproc.hdbalter.undo[root];
    .qunit.assertEquals[(u 1;key hsym `$root,"/sym");(0;());"the undo removes the file the run created"]};

.qt.qproc.hdbalter.test_a_symbol_addcol_over_several_domains_is_refused_unless_one_is_named:{[t]
    root:.qt.qproc.hdbalter.scratch[],"/hdb";
    r:hsym `$root;
    sym::`a`b; dom2::`x`y;
    (` sv r,`sym) set sym; (` sv r,`dom2) set dom2;
    (` sv r,`2026.01.05`nt`) set ([] s:`sym$`a`b; t:`dom2$`x`y);
    f:.qt.qproc.hdbalter.run["-hdb ",root," -table nt -addcol v:s -apply"];
    .qunit.assertEquals[f 1;1;"refused"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[f;"several sym files"];"naming why"];
    g:.qt.qproc.hdbalter.run["-hdb ",root," -table nt -addcol v:s -domain dom2 -apply"];
    .qunit.assertEquals[g 1;0;"applied once a domain is named"];
    delete sym from `.; delete dom2 from `.};

.qt.qproc.hdbalter.test_a_resume_leaves_an_unlisted_file_in_a_partition_its_journal_never_named:{[t]
    ic:.qt.qproc.hdbalter.interrupted_addcol[];
    r0:hsym `$ic 0;
    / a partition written since the interrupted run, holding a file of that name .d does not list
    (` sv r0,`2026.01.06`pb`) set .Q.en[r0] ([] time:2026.01.06D+0D 0D01; sym:`x`a; amt:1.5 2.5; n:3 4i);
    (` sv r0,`2026.01.06`pb`qty) set 0n 0n;
    r:.qt.qproc.hdbalter.on[ic 0;"-addcol qty:f -apply"];
    .qunit.assertEquals[r 1;1;"dbmaint still refuses a file that is not the run's"]};

.qt.qproc.hdbalter.test_an_addcol_dry_run_writes_nothing_and_its_undo_deletes_the_column:{[t]
    root:.qt.qproc.hdbalter.build[];
    before:.qt.qproc.hdbalter.snapshot[root];
    r:.qt.qproc.hdbalter.on[root;"-addcol qty:j"];
    .qunit.assertEquals[(r 1;.qt.qproc.hdbalter.snapshot[root]~before);(0;1b);"a plan changes nothing"];
    .qunit.assertEquals[(.qt.qproc.hdbalter.on[root;"-addcol qty:j -apply"]) 1;0;"applied"];
    u:.qt.qproc.hdbalter.undo[root];
    .qunit.assertEquals[u 1;0;"undone"];
    got:{[root;d] .qt.qproc.hdbalter.dcols[root;d;`pb]}[root] each .qt.qproc.hdbalter.pb_parts;
    .qunit.assertEquals[got;3#enlist `time`sym`amt`n;"the column is gone again"]};

.qt.qproc.hdbalter.test_addcol_refuses_a_nested_type_an_existing_column_and_a_bad_name:{[t]
    root:.qt.qproc.hdbalter.build[];
    cases:(("-addcol note:C";"simple type letter");
           ("-addcol amt:f";"already a column");
           ("-addcol Venue:s";"lower_snake_case");
           ("-addcol venue";"takes COLUMN:VALUE"));
    res:{[root;c] r:.qt.qproc.hdbalter.on[root;c 0]; (r 1;.qt.qproc.hdbalter.says[r;c 1])}[root] each cases;
    .qunit.assertEquals[res;4#enlist (1;1b);"each is refused, naming why"]};

/ --- a kill leaves what dbmaint had not yet cleaned up ----------------------------------------------------

/ dbmaint's rename writes .d and only then deletes the old column: killed between the two, the partition reads as the target and
/ the old file(s) remain, links of the new. The resume clears them, and so does the undo - simple and nested columns alike.
.qt.qproc.hdbalter.test_a_rename_killed_after_dot_d_and_before_the_old_file_goes_is_resumed_and_undone:{[t]
    {[rn] resume:rn 0; nested:rn 1; copy:rn 2;
        root:$[nested; .qt.qproc.hdbalter.build_nested[]; .qt.qproc.hdbalter.build[]];
        tbl:$[nested; "nt"; "pb"]; old:$[nested; "note"; "amt"]; new:$[nested; "memo"; "amount"]; d:$[nested; "2026.01.05"; "2026.01.03"];
        args:"-hdb ",root," -table ",tbl," -rename ",old,"=",new," -apply";
        .qunit.assertEquals[(.qt.qproc.hdbalter.run[args," -test_interrupt_after 1"]) 1;3;"stopped after one partition"];
        p:root,"/",d,"/",tbl,"/";
        / a link, or - after a sym compaction or a write gave the files other inodes - a copy
        cmd:$[copy; "cp "; "ln "];
        system cmd,p,new," ",p,old;
        if[nested; system cmd,p,new,"# ",p,old,"#"];
        $[resume;
            [r:.qt.qproc.hdbalter.run[args];
             .qunit.assertEquals[r 1;0;"the resume finishes"]];
            [r:.qt.qproc.hdbalter.undo root;
             .qunit.assertEquals[r 1;0;"the undo succeeds"];
             .qunit.assertEquals[key hsym `$p,new;();"and the new name is gone"];
             r:.qt.qproc.hdbalter.run[args];
             .qunit.assertEquals[r 1;0;"so the rename can be run again"]]];
        .qunit.assertEquals[.qt.qproc.hdbalter.dcols[root;"D"$d;`$tbl];$[nested; `sym`px`memo; `time`sym`amount`n];"every partition ends renamed"];
        .qunit.assertEquals[key hsym `$p,old;();"and the old file is not left behind"];
        if[resume; r:.qt.qproc.hdbalter.undo root; .qunit.assertEquals[r 1;0;"a finished run is undone after it"]]
        } each ((0b;0b;1b);(0b;1b;1b);(1b;0b;1b);(1b;1b;0b))}

/ dbmaint writes a rewritten column under <root>/dbmaint.staging$/<run>: killed there, it stays and `uqs data sym compact` refuses the
/ HDB. A resume and an undo remove what this run left - runs named at or after its journal - and not an older directory.
.qt.qproc.hdbalter.test_a_cast_killed_while_its_column_is_rewritten_leaves_no_staging_after_a_resume_or_an_undo:{[t]
    {[resume]
        root:.qt.qproc.hdbalter.build[];
        .qunit.assertEquals[(.qt.qproc.hdbalter.on[root;"-cast n:long -apply -test_interrupt_after 1"]) 1;3;"stopped after one partition"];
        mine:(string .z.p) except ".:";
        area:root,"/dbmaint.staging$/";
        system "mkdir -p '",area,mine,"/2026.01.04/pb' '",area,mine,"/2026.01.04/other' '",area,"20200101D000000000000000/2026.01.04/pb'";
        $[resume; r:.qt.qproc.hdbalter.on[root;"-cast n:long -apply"]; r:.qt.qproc.hdbalter.undo root];
        .qunit.assertEquals[r 1;0;"the run finishes"];
        .qunit.assertEquals[asc key hsym `$area;asc `20200101D000000000000000,`$mine;"a run's directory stays while another table's is in it"];
        .qunit.assertEquals[key hsym `$area,mine,"/2026.01.04";enlist `other;"and only this run's table directory went"]} each 01b}

/ The leftover is only deleted while the column .d lists is the sound copy: where it holds fewer rows than the others, which file holds
/ the rows is not settled - the run is refused, and nothing is deleted.
.qt.qproc.hdbalter.test_a_rename_leftover_is_not_deleted_while_the_listed_column_is_short:{[t]
    root:.qt.qproc.hdbalter.build[];
    args:"-hdb ",root," -table pb -rename amt=amount -apply";
    .qt.qproc.hdbalter.run[args," -test_interrupt_after 1"];
    p:root,"/2026.01.03/pb/";
    system "cp ",p,"amount ",p,"amt";
    (hsym `$p,"amount") set enlist 9f;
    r:.qt.qproc.hdbalter.undo root;
    .qunit.assertEquals[r 1;1;"the undo is refused"];
    .qunit.assertTrue[.qt.qproc.hdbalter.says[r;"which file holds the rows is not settled"];"saying why"];
    .qunit.assertEquals[(get hsym `$p,"amt";get hsym `$p,"amount");(1.5 2.5;enlist 9f);"and neither file was touched"]};
