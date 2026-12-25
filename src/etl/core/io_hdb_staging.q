/ io_hdb_staging.q - the HDB writer's staging area: the stage-and-swap that
/ puts a partition in whole or not at all, retire, and the repairs a killed
/ write needs (sweep, restore, quarantine, trim).
/ .
/ Split out of io_hdb.q (#3260), unchanged in namespace, when io_hdb.q reached
/ its line budget: io_hdb.q decides WHAT a write puts in a partition, this file
/ HOW a partition directory is replaced on disk without a reader or a kill ever
/ seeing it half-done. Loaded straight after io_hdb.q (src/etl/init.q); every
/ name here is called at run time, so the order between the two is free.

\d .
/ ------------------------------------------------------------ STAGING
/ .
/ A sibling of the HDB root, so every rename is within one filesystem and so
/ the HDB, which loads every directory under its root, never sees a staged or
/ retired table. `new/<date>/<table>` holds what is about to be swapped in,
/ `old/<date>/<table>` what was just swapped out. Both are empty between
/ writes; whatever a killed run left there is put right by sweep_staging.
/ .
/ The swap is two renames, not one: rename(2) cannot replace a non-empty
/ directory, and the call that exchanges two (renameat2) is Linux-only. So a
/ reader can, for an instant, find the table absent from that date - never
/ half-written - and a kill between the two renames leaves the old copy in
/ `old`, which the next recover restores, or the next write, flush, finish
/ or retire of that table, whichever comes first (restore_retired, #2496).

/ Private: the staging area for `root`, as a path string - beside its lock, so
/ there is one however the root is spelled (#3151).
/ @param root the HDB root, a file symbol
/ @private
.qetl.io.staging:{[root] (neg[count ".write.lock"]_.qetl.io.hdb_lock root),".staging"}

/ Private: one (date; table) under the staging area's `new or `old.
/ @private
.qetl.io.staged:{[root;kind;d;t] (.qetl.io.staging[root]),"/",string[kind],"/",string[d],"/",string t}

/ Private: a partition's table directory, as a path string - through .Q.par,
/ so a segmented HDB's par.txt is honoured.
/ @private
.qetl.io.part_path:{[root;d;t] 1_string .Q.par[root;d;t]}

/ Private: a path as one shell word (#2187). An HDB root may hold a space, and
/ an unquoted path split into several words made rm -rf delete a sibling.
/ @private
.qetl.io.sh:{[cmd;paths]
    paths:$[10h=type paths; enlist paths; paths];
    system cmd," "," " sv .qetl.job.bounded.state.shell_word each paths}

/ Private: the step marker of the stage-and-swap protocol. A no-op; the kill
/ tests replace it with a function that throws, which leaves the disk exactly
/ as a kill at that step would, because no cleanup follows a throw.
/ @param name the step just completed
/ @private
.qetl.io.step:{[name] (::)}

/ Private: write one date's resolved table into the staging area.
/ @return the staged path
/ @private
.qetl.io.stage:{[root;d;t;rows]
    p:.qetl.io.staged[root;`new;d;t];
    .qetl.io.sh["rm -rf";p];
    .qetl.io.sh["mkdir -p";p];
    .qetl.io.step`staged_dir;
    (hsym `$p,"/") set rows;
    .qetl.io.step`staged;
    p}

/ Private: stage a COPY of the live partition, for finish to sort and attribute
/ there (#2184). The copy is of the files as they are, so enumerations,
/ attributes and compression carry over.
/ @return the staged path
/ @private
.qetl.io.stage_copy:{[root;d;t]
    p:.qetl.io.staged[root;`new;d;t];
    .qetl.io.sh["rm -rf";p];
    .qetl.io.sh["mkdir -p";p];
    .qetl.io.sh["cp -R";(.qetl.io.part_path[root;d;t],"/.";p)];
    .qetl.io.step`staged;
    p}

/ Private: rename a staged table into its partition, retiring the old one.
/ @private
.qetl.io.swap:{[root;d;t]
    .qetl.io.refuse_compressing[root;d;t];
    live:.qetl.io.part_path[root;d;t];
    old:.qetl.io.staged[root;`old;d;t];
    / A retired copy whose live table is missing is the only copy of the
    / partition (#2496): a writer killed between the renames left it.
    / Refused, never deleted - restore_retired puts it back first.
    if[(()~key hsym `$live) and not ()~key hsym `$old;
        '"hdb: ",string[t]," on ",string[d]," is only in ",old," - a killed write left it there; ",
         "refusing to delete it (run recover)"];
    .qetl.io.sh["rm -rf";old];
    .qetl.io.sh["mkdir -p";(.qetl.io.staging[root]),"/old/",string d];
    / The date directory, whatever its segment: the live path less its table.
    .qetl.io.sh["mkdir -p";(neg 1+count string t)_live];
    if[not ()~key hsym `$live; .qetl.io.sh["mv";(live;old)]];
    .qetl.io.step`live_retired;
    .qetl.io.sh["mv";(.qetl.io.staged[root;`new;d;t];live)];
    .qetl.io.step`swapped_in;
    .qetl.io.append_end[root;d;t];
    .qetl.io.sh["rm -rf";old];
    }

/ Remove one date's table from the HDB, through the staging area.
/ .
/ The live directory is renamed into `old` and only then deleted, so a reader
/ sees the table whole or absent - never a half-removed one - and a kill
/ between the rename and the delete leaves it in `old`, which sweep_staging
/ puts back (the partition reads as it did, and retention, which supersedes
/ coverage BEFORE it removes, simply removes it again). A date directory left
/ with no table at all is removed too: the HDB loads every directory under its
/ root and an empty one fails a reload. For the same reason a date that still
/ holds OTHER tables keeps this one, emptied (#2871): an HDB needs every table
/ in every date, and a missing one throws on any query across dates. The
/ empty splay is staged and swapped in like any write, so it replaces the
/ rows in one rename. But when every other table of the date is empty too, the
/ date holds nothing and the whole directory goes (#3260 COREB-9): kept, each
/ table's retention saw an empty table beside others and never removed it.
/ .
/ Does not tell a running HDB to reload; that needs the stack (see on_ready).
/ @param root the HDB root, a file symbol
/ @param d the date
/ @param t the table
/ @return 1b when a table was removed, 0b when there was none
/ @eg .qetl.io.retire[`:/tmp/qio_eg_hdb;2026.01.02;`iodeals]
.qetl.io.retire:{[root;d;t]
    .qetl.io.restore_retired[root;t];
    live:.qetl.io.part_path[root;d;t];
    if[()~key hsym `$live; :0b];
    datedir:(neg 1+count string t)_live;
    others:(key hsym `$datedir) except t;
    .qetl.io.refuse_compressing[root;d;t];
    / emptied, its symbols re-enumerated against root: the mapped enumeration's domain is not loaded here
    if[(count others) and not .qetl.io.all_empty[root;d;others];
        .qetl.io.stage[root;d;t;.Q.en[root;] .qetl.io.plain flip {$[(type x) within 20 76h; `symbol$(); 0#x]} each flip select from get hsym `$live,"/"];
        .qetl.io.swap[root;d;t];
        :1b];
    / every table removed is checked BEFORE the first is: an empty one dropped first and the refusal on the target after it left the date half removed
    .qetl.io.refuse_compressing[root;d;] each others;
    .qetl.io.drop_table[root;d] each others,t;
    if[0=count key hsym `$datedir; .qetl.io.sh["rmdir";datedir]];
    1b}

/ Private: does the table directory at `base` hold no rows in ANY column? .Q.chk's fill and what retention leaves do,
/ and have no p# to judge by. A column file missing, or the first column empty beside a longer one, is a half-written
/ partition, not an empty one.
/ @param base the table's directory, a string without a trailing slash
/ @return 1b when every column is there and empty; 0b when it has none, or has a row
/ @eg .qetl.io.part_empty "/no/such/table"  ->  0b
/ @private
.qetl.io.part_empty:{[base]
    if[()~key hsym `$base,"/.d"; :0b];
    c:get hsym `$base,"/.d";
    / the first column alone settles a partition with rows: no other column is opened, or mapped, for it
    if[(0=count c) or 0<>{[base;x] $[()~key f:hsym `$base,"/",string x; -1; count get f]}[base] first c; :0b];
    all 0={[base;x] $[()~key f:hsym `$base,"/",string x; -1; count get f]}[base] each 1_c}

/ Private: are these entries of a date all tables holding no rows? A stray
/ entry that is not a splayed table is not known to be empty.
/ @private
.qetl.io.all_empty:{[root;d;ts]
    all {[root;d;x] (not ()~key hsym `$.qetl.io.part_path[root;d;x],"/.d") and 0=.qetl.io.part_rows[root;d;x]}[root;d] each ts}

/ Private: take one date's table out of the HDB: renamed into `old`, then deleted.
/ @private
.qetl.io.drop_table:{[root;d;t]
    .qetl.io.refuse_compressing[root;d;t];
    .qetl.io.append_end[root;d;t];
    old:.qetl.io.staged[root;`old;d;t];
    .qetl.io.sh["rm -rf";old];
    .qetl.io.sh["mkdir -p";(.qetl.io.staging[root]),"/old/",string d];
    .qetl.io.sh["mv";(.qetl.io.part_path[root;d;t];old)];
    .qetl.io.sh["rm -rf";old];}

/ Private: put right what a run killed mid-write left in the staging area,
/ for one table.
/ .
/ An `old` table whose partition is missing was swapped out and its
/ replacement never swapped in: it is put back, so the partition reads as it
/ did before the write began - the window was never covered, so the next run
/ writes it again. An `old` table whose partition is present was replaced
/ and only its removal was lost. A `new` table is a write that never reached
/ its swap, and goes.
/ .
/ ONE TABLE, because several backfills may write one HDB at once, each its
/ own table: sweeping another process's staging would restore or delete a
/ write it is in the middle of.
/ @param root the HDB root
/ @param target the table to sweep
/ @return how many tables were restored
/ @private
.qetl.io.sweep_staging:{[root;target] .qetl.io.sweep_staging_day[root;target;0Nd]}

/ Private: sweep_staging, for one date only when `day` is not null - what a stream's open sweeps, so the
/ staging of another date of the table, which another stream of this process may be filling, is left alone.
/ @private
.qetl.io.sweep_staging_day:{[root;target;day]
    s:.qetl.io.staging[root];
    if[()~key hsym `$s; :0];
    under:{[s;day;kind] n:$[()~key hsym `$s,"/",kind; `symbol$(); key hsym `$s,"/",kind]; $[null day; n; n where n=`$string day]}[s;day];
    {[s;target;d] .qetl.io.sh["rm -rf";s,"/new/",string[d],"/",string target]}[s;target] each under "new";
    dates:under "old";
    pairs:{[target;d] (d;target)}[target] each dates where
        {[s;target;d] not ()~key hsym `$s,"/old/",string[d],"/",string target}[s;target] each dates;
    restored:{[root;pr]
        d:"D"$string pr 0;
        live:.qetl.io.part_path[root;d;pr 1];
        old:.qetl.io.staged[root;`old;d;pr 1];
        $[()~key hsym `$live;
            [.qetl.io.sh["mkdir -p";(neg 1+count string pr 1)_live]; .qetl.io.sh["mv";(old;live)]; 1];
            [.qetl.io.sh["rm -rf";old]; 0]]}[root] each pairs;
    / "j"$ before sum: with nothing to restore, `each` over no pairs gives a
    / general empty list, `sum` leaves it `()`, and recover's `restored>0`
    / threw 'type - every recover of a table with no old staging failed.
    sum "j"$restored}

/ Private: sweep_staging for one table at the start of a write, flush, finish
/ or retire, not only at a run's start (#2496).
/ .
/ Every writer holds its table's claim (or the root exclusively) for the whole call, so anything in
/ staging for this table now was left by a writer that died. A kill between a swap's
/ two renames leaves the date without the table and every row of it in `old`.
/ A sibling worker already mid-run, whose own recover ran before the kill, read
/ that date as empty, staged only its window, and its swap deleted the `old`
/ copy: the rest of the partition was gone for good.
/ @return how many tables were restored
/ @private
.qetl.io.restore_retired:{[root;target] .qetl.io.restore_retired_day[root;target;0Nd]}

/ Private: restore_retired for one date of the table (null: all of them), as sweep_staging_day.
/ @private
.qetl.io.restore_retired_day:{[root;target;day]
    restored:.qetl.io.sweep_staging_day[root;target;day];
    if[restored>0;
        @[{.qetl.log.ch.warn[`storage;"restored a partition a killed write left in staging";x]};
          `table`restored!(target;restored);{[e] (::)}]];
    restored}

/ Private: restore_retired for every table under the staging area's `old`,
/ not only the caller's. Only under the root's lock, where anything left there
/ was left by a writer that died, and only before a .Q.chk (#2866).
/ @return how many tables were restored
/ @private
.qetl.io.restore_every_retired:{[root]
    s:(.qetl.io.staging root),"/old";
    if[()~key hsym `$s; :0];
    ts:distinct raze {[s;d] key hsym `$s,"/",string d}[s] each key hsym `$s;
    sum "j"$.qetl.io.restore_retired[root;] each ts}

/ Private: set aside a table whose .d lists a column that has no file (#2185).
/ .
/ That is a first write a kill cut short (before the first write was staged) or
/ a .Q.chk fill a kill cut short: the rows it held were never covered, so the
/ next run writes them again. The directory is MOVED to the staging area's
/ quarantine, not deleted - whatever else is in it stays inspectable - and the
/ date then reads as absent, which an HDB can load.
/ .
/ Two things make a missing column something else, and the partition is then NOT moved: an
/ offline compression killed between its backup and its install leaves the column in its backup
/ (refuse_compressing: refused first, whatever the columns look like), and a partition the
/ coverage ledger calls covered held its rows once (day_covered: the UTC day or the plant's).
/ Moving either away loses a finished partition; the write is refused instead. The ledger's
/ refusal does not hold when every column present has no rows.
/ @return 1b when it set a table aside
/ @throws error when the partition holds an unfinished compression or is covered
/ @private
.qetl.io.quarantine_incomplete:{[root;d;t]
    base:.qetl.io.part_path[root;d;t];
    .qetl.io.refuse_compressing[root;d;t];
    if[()~key hsym `$base,"/.d"; :0b];
    c:get hsym `$base,"/.d";
    have:c where {[base;c] not ()~key hsym `$base,"/",string c}[base] each c;
    if[count[have]=count c; :0b];
    / nothing to lose: every column present has no rows, or none is there (a table holding only its .d)
    empty:(0=count have) or all 0={[base;c] count get hsym `$base,"/",string c}[base] each have;
    if[(.qetl.io.day_covered[t;d]) and not empty;
        '"refused: ",base," lacks a column file but the coverage ledger calls ",string[d]," covered for ",string[t],"; it is not moved away - restore the column from a backup"];
    q:(.qetl.io.staging[root]),"/quarantine/",string[d],"/",string t;
    .qetl.io.sh["rm -rf";q];
    .qetl.io.sh["mkdir -p";(.qetl.io.staging[root]),"/quarantine/",string d];
    .qetl.io.sh["mv";(base;q)];
    1b}

/ Private: the journal entry of an unfinished offline compression of this table in this date, "" when none. The marker
/ is beside the staging area, never in the table directory: a stray file there made KDB-X refuse the directory ('parse).
/ A marker whose entry is gone - a person put the backup back and deleted it - is dropped.
/ @private
.qetl.io.compress_pending:{[root;d;t]
    m:.qetl.io.compress_marker[root;d;t];
    if[()~key hsym `$m; :""];
    j:first read0 hsym `$m;
    / an entry that says installed is a finished install whose marker a kill left (the compressor journals installed, then drops it)
    gone:$[()~key hsym `$j; 1b; 0<count ss[raze read0 hsym `$j;"\"state\":\"installed\""]];
    $[gone; [.qetl.io.sh["rm -f";m]; ""]; j]}

/ Private: refuse any write, swap, retire or repair of a table's date while an offline compression of it is unfinished. Its
/ recovery puts the ORIGINAL columns back over the partition, so rows written meanwhile would be replaced by the old ones.
/ Whatever the partition looks like, nothing may change it until a person has followed the recovery. The commands go to the
/ log, whole: a signalled message is cut at 255 characters, and they name long paths.
/ @throws error when the marker names a journal entry that still exists
/ @private
.qetl.io.refuse_compressing:{[root;d;t]
    j:.qetl.io.compress_pending[root;d;t];
    if[count j;
        .qetl.log.ch.err[`storage;.qetl.io.compress_recovery[root;d;t;j];`table`date!(t;d)];
        '"refused: ",.qetl.io.part_path[root;d;t]," has an unfinished offline compression - its original columns are in a backup; the commands that put them back and rerun it (mv, rm, uqs data compress) are in the ERROR log line just before this"];
    }

/ Private: the refusal for an unfinished compression: the exact commands that put the originals back and rerun it.
/ The journal entry sits in <scratch>/journal, the backup in <scratch>/backup/<date>/<table>, and the scratch directory
/ in the --tmp-dir the compression was given.
/ @private
.qetl.io.compress_recovery:{[root;d;t;j]
    sw:.qetl.job.bounded.state.shell_word;
    scratch:"/" sv -2_"/" vs j;
    bdir:scratch,"/backup/",string[d],"/",string t;
    live:.qetl.io.part_path[root;d;t];
    fs:$[()~key hsym `$bdir; `symbol$(); key hsym `$bdir];
    mvs:{[sw;bdir;live;f] "  mv ",sw[bdir,"/",string f]," ",sw[live,"/",string f]}[sw;bdir;live] each fs;
    "refused: ",live," has an unfinished offline compression - its original columns are in a backup. Put them back, delete the journal entry and rerun it:\n",
        $[count mvs; "\n" sv mvs; "  (no file is left in the backup: nothing to move back)"],
        "\n  rm -f ",sw[j],
        "\n  uqs data compress --offline --apply --quiesced"," --hdb ",sw[1_string root]," --table ",string[t]," --date ",string[d]," --tmp-dir ",sw["/" sv -1_"/" vs scratch],"\n"}

/ Private: the persisted ledger, 0b where there is none to read (no coverage module, or a process with no status directory).
/ @private
.qetl.io.read_ledger:{[]
    if[not `read_disk in key `.qetl.coverage; :0b];
    @[.qetl.coverage.read_disk;::;{[e] $[e like "status_dir:*"; 0b; 'e]}]}

/ Private: which rows of the ledger `led` (every state, superseded ones too) are claims of dataset `t` whose rows may lie in the date `d`?
/ A claim counts when it names `d` in its touched dates, or when its window meets `d` as UTC midnight cuts it OR as the stack's roll
/ calendar does (plant_day_start): the calendar in force may not be the one the claim was recorded under, and attributing by touched
/ only ever ADDS a claim - a claim whose window meets the UTC day still counts when it says it wrote elsewhere.
/ @return a boolean per row of led
/ @private
.qetl.io.day_rows:{[led;t;d]
    win:{[c;a;b] (c[`range_from]<b) and c[`range_to]>a};
    ds:{`date$x} each led`touched;
    mine:$[count led; ((d in) each ds) or win[led;`timestamp$d;`timestamp$d+1] or win[led;.qetl.io.plant_day_start d;.qetl.io.plant_day_start d+1]; `boolean$()];
    (led[`dataset]=t) and mine}

/ Private: does the ledger hold a current claim of dataset `t` whose rows may lie in the date `d`?
/ @private
.qetl.io.day_covered:{[t;d]
    led:.qetl.io.read_ledger[];
    $[0b~led; 0b; any .qetl.io.day_rows[led;t;d] and led[`superseded_at]=.qetl.coverage.still_current]}

/ Private: does the ledger hold a current claim of dataset `t` that overlaps [lo;hi], whatever its partition or version?
/ @private
.qetl.io.covered_between:{[t;lo;hi]
    led:.qetl.io.read_ledger[];
    $[0b~led; 0b; 0<count select from led where dataset=t, superseded_at=.qetl.coverage.still_current, range_from<=hi, range_to>lo]}

/ Private: the marker an append leaves while it writes column by column, in <staging>/append/<date>.<table>: the rows the date held
/ before it (pre), the rows it appends (n) and the time it began (ts, nanoseconds). A kill part way leaves it, and it PROVES what is
/ torn: every row past `pre` was written by that append, whose claim is staged only after the write returns, so none of them is
/ acknowledged (trim_ragged). Written and removed durably (the file, then its directory, where the platform syncs): a power loss
/ must neither lose the marker of a torn append nor bring back the marker of a finished one - and if one does come back, marker_proves
/ refuses it when the append's own claim was recorded since.
/ @private
.qetl.io.append_marker:{[root;d;t] (.qetl.io.staging root),"/append/",string[d],".",string t}

/ Private: record an append before it writes: the rows the date holds, the rows it adds, the time it began and the run it belongs
/ to: "pre n ts run".
/ @private
.qetl.io.append_begin:{[root;d;t;pre;n]
    m:.qetl.io.append_marker[root;d;t];
    .qetl.io.sh["mkdir -p";"/" sv -1_"/" vs m];
    run:`current_run in key `.qetl.coverage;
    g:$[run; .qetl.coverage.current_run[]; 0Ng];
    / the fifth field names the partition it speaks of (part_identity): a rebuilt date is another partition
    id:.qetl.io.part_identity .qetl.io.part_path[root;d;t];
    .qetl.job.bounded.state.durable_lines[m;enlist (" " sv string `long$(pre;n;.z.p))," ",string[g]," ",id]; m}

/ Private: the identity of the partition at `base`: the inode of its directory, and the inode and modification time of its .d. An append
/ writes the columns in place and touches neither, but a replay or a rebuild that deletes the date and writes it anew
/ gives both new ones. "-" when they cannot be read - which never equals a recorded identity, so a doubt keeps the rows.
/ @private
.qetl.io.part_identity:{[base]
    w:.qetl.job.bounded.state.shell_word each (base;base,"/.d");
    r:@[system;"((stat -c %i ",w[0]," && stat -c %i:%.9Y ",w[1],") || (stat -f %i ",w[0]," && stat -f %i:%Fm ",w[1],")) 2>/dev/null";{[e] ()}];
    $[2=count r; ":" sv r; "-"]}

/ Private: the append finished (or its partition was rewritten whole): drop its marker, durably.
/ @private
.qetl.io.append_end:{[root;d;t]
    m:.qetl.io.append_marker[root;d;t];
    if[()~key hsym `$m; :()];
    .qetl.job.bounded.state.durable_remove m;
    if[.qetl.job.bounded.state.fsyncs; @[system;"sync ",.qetl.job.bounded.state.shell_word "/" sv -1_"/" vs m;{[e] ()}]];}

/ Private: (pre;n;ts;run) of the append marker, () when there is none OR it is not a marker: an empty or garbled file, a null
/ or negative number, the wrong number of fields. Such a file proves nothing and is read as absent, never thrown on.
/ @private
.qetl.io.append_intent:{[root;d;t]
    m:.qetl.io.append_marker[root;d;t];
    if[()~key hsym `$m; :()];
    ln:@[read0;hsym `$m;{[e] ()}];
    if[(0=count ln) or not 10h=type first ln; :()];
    w:" " vs first ln;
    / four fields (an older marker, no identity) or five
    if[not count[w] in 4 5; :()];
    v:"J"$3#w;
    $[(any null v) or any v<0; (); (v,enlist "G"$w 3),$[5=count w; enlist w 4; ()]]}

/ Private: does the append marker `ai` (from append_intent) prove that the rows past its `pre` are an unacknowledged append's? It was
/ written before now (a future time is garbage), and what would show the append finished - its OWN claim - is absent. The append's
/ claim is recorded at or after the marker's time by the run the marker names, and keeps that run id when another version's overwrite
/ supersedes it: so a claim of that run over the date, in any state, recorded at or after the marker voids it (a worker's later windows
/ are of that run too, but they come after a finished append). Another run's claim never does, whatever its hours: a sibling worker
/ that found no rows there would refuse every retry for good. A marker with no run (a writer outside a run) is voided by any claim over
/ the date recorded since: nothing says which is its own.
/ @private
.qetl.io.marker_proves:{[t;d;ai;base]
    if[not count[ai] in 4 5; :0b];
    / the marker speaks of the partition it was written for: a date rebuilt since (a replay) is another, and its rows are kept
    if[(5=count ai) and not (ai 4)~.qetl.io.part_identity base;
        .[{.qetl.log.ch.warn[`storage;"an append marker belongs to a partition that has been replaced since: kept every row, dropped the marker";`table`date!(x;y)]};(t;d);::];
        :0b];
    ts:`timestamp$ai 2;
    if[ts>.z.p; :0b];
    led:.qetl.io.read_ledger[];
    if[0b~led; :1b];
    after:.qetl.io.day_rows[led;t;d] and led[`recorded_at]>=ts;
    not any $[null ai 3; after; after and led[`run_id]=ai 3]}

/ Private: trim a partition whose columns have different lengths back to the
/ shortest, the state a kill part way through an APPEND leaves (write_hdb
/ upserts column by column). Every column ends at the same row again, so the
/ partition can be read; the rows dropped belonged to a window that was
/ never covered, which the next run writes again. recover then queues it for
/ finishing. A table with a column file missing is set aside instead
/ (quarantine_incomplete), and is not "repaired": there is nothing left to finish.
/ @return 1b when it repaired something
/ @private
.qetl.io.repair_torn:{[root;d;t]
    base:.qetl.io.part_path[root;d;t];
    if[()~key hsym `$base,"/.d"; :0b];
    if[.qetl.io.quarantine_incomplete[root;d;t]; :0b];
    .qetl.io.trim_ragged[root;d;t]}

/ Private: the partition an append is about to extend has columns of one length, under the table's claim the
/ writer holds: a dead sibling's append (killed between two columns) is trimmed here, not appended onto (recover
/ repaired it only for the run that crashed). Run before the type check: PeachQ cannot read the meta of a
/ ragged partition. An unfinished compression refuses it (refuse_compressing); a stale marker is dropped on the way.
/ @private
.qetl.io.align_part:{[root;d;t]
    .qetl.io.refuse_compressing[root;d;t];
    if[()~key hsym `$.qetl.io.part_path[root;d;t],"/.d"; :0b];
    .qetl.io.trim_ragged[root;d;t]}

/ Private: save the rows a trim is about to cut - the cut rows of the long FLAT columns - in <staging>/quarantine/<date>/<table>.torn,
/ then .torn.2, ...: an earlier copy is never replaced. A partial copy is deleted if the saving fails. A nested column's tail is not
/ copied: a kill between its index and its data leaves an index that points past the data, and reading the tail crashes KDB-X
/ (SIGSEGV, on every retry). The cut rows are unacknowledged either way (the append's own, or ones no claim names).
/ @return the directory
/ @private
.qetl.io.keep_torn:{[root;d;t;base;m;longc]
    qd:(.qetl.io.staging[root]),"/quarantine/",string[d],"/",string[t],".torn";
    k:1; q:qd;
    while[not ()~key hsym `$q; k+:1; q:qd,".",string k];
    .qetl.io.sh["mkdir -p";(.qetl.io.staging[root]),"/quarantine/",string d];
    / copied into <q>.part and renamed in only when whole: a kill mid-copy leaves that one directory, which the retry reuses, not a copy per retry
    flat:longc where {[base;c] not (type get hsym `$base,"/",string c) within 77 97h}[base] each longc;
    .qetl.io.sh["rm -rf";q,".part"];
    .qetl.io.sh["mkdir -p";q,".part"];
    .[{[base;m;q;flat] {[base;m;q;c] (hsym `$q,"/",string c) set m _ get hsym `$base,"/",string c}[base;m;q] each flat};
        (base;m;q,".part";flat);{[q;e] .qetl.io.sh["rm -rf";q]; 'e}[q,".part"]];
    .qetl.io.sh["mv";(q,".part";q)];
    q}

/ Private: cut these columns of the partition to `m` rows, each from a read of ITS first m rows only - never of the tail, whose data a
/ torn nested column may not have. Written whole, so a nested column gets its index and its data afresh.
/ @private
.qetl.io.cut_to:{[base;m;cs] {[base;m;c] f:hsym `$base,"/",string c; f set m#get f}[base;m] each cs;}

/ Private: cut every column of the partition back to what a killed append left whole. A kill part way through an append leaves them
/ ragged, and an append onto that misaligns every row it adds against its columns.
/ .
/ WHEN IT MAY CUT. Lengths alone cannot tell a killed append from a column truncated since (disk trouble, a copy cut short): either
/ leaves the same ragged tail, and the rows past the shortest column may be rows the ledger covers or good rows no claim names. Only
/ one thing PROVES the tail is a killed append's: its own marker (append_begin) giving the rows the date held (pre) and the rows it
/ adds (n), when every column holds at least pre rows and none more than pre+n, and the append's own claim was not recorded since the
/ marker was written (marker_proves). Every row past `pre` is then the append's, never acknowledged, and EVERY column is cut to
/ `pre` rows - not to the shortest: a nested column's index can run ahead of its data, so even where all the lengths agree (the
/ append finished or its nested column is last and short) nothing past `pre` is trusted. That also resumes a kill inside this trim.
/ With no marker, or one that does not prove it, nothing is proven and the rule is the ledger's: the cut to the shortest column is
/ REFUSED when any claim is over the date (day_covered) or one overlaps the tail's hours (covered_between), whatever its partition;
/ equal lengths with no proof are left as they are, and a stale marker is dropped.
/ @param root the HDB root
/ @param d the date
/ @param t the table
/ @return 1b when it trimmed something
/ @throws error when the rows to cut may be covered by a claim
/ @private
.qetl.io.trim_ragged:{[root;d;t]
    base:.qetl.io.part_path[root;d;t];
    c:get hsym `$base,"/.d";
    n:{[base;c] @[{count get x};hsym `$base,"/",string c;{[e] 0N}]}[base] each c;
    / a column that cannot be mapped (PeachQ reads a nested column whose data is short as corrupt) cannot be cut from its first rows either
    ai:.qetl.io.append_intent[root;d;t];
    if[any null n; .qetl.io.refuse_unreadable[t;d;base;c;n;count ai]];
    proven:$[2<count ai; (min[n]>=ai 0) and (max[n]<=ai[0]+ai 1) and .qetl.io.marker_proves[t;d;ai;base]; 0b];
    if[proven;
        if[(max n)>ai 0; lc:c where n>ai 0; q:.qetl.io.keep_torn[root;d;t;base;ai 0;lc]; .qetl.io.cut_to[base;ai 0;lc]; .qetl.io.log_trim[t;d;c;n;ai 0;q]];
        .qetl.io.append_end[root;d;t];
        :(max n)>ai 0];
    if[1=count distinct n; if[count ai; .qetl.io.append_end[root;d;t]]; :0b];
    m:min n;
    longc:c where n>m;
    rises:not all (-1_n)>=1_n;
    tt:$[`time in longc; m _ get hsym `$base,"/time"; `timestamp$()];
    / nothing proves the tail: any claim over the date may cover a row past the shortest column (the covered rows need not come first in
    / the file, a worker may write past its window, and unclaimed rows are good data too) - refused, whatever the claim's partition or hours
    if[(.qetl.io.day_covered[t;d]) or (count tt) and .qetl.io.covered_between[t;min tt;max tt]; .qetl.io.refuse_ragged[t;d;base;c;n;m;longc;rises]];
    q:.qetl.io.keep_torn[root;d;t;base;m;longc];
    .qetl.io.cut_to[base;m;longc];
    .qetl.io.append_end[root;d;t];
    .qetl.io.log_trim[t;d;c;n;m;q];
    1b}

/ Private: refuse a ragged partition the ledger covers, logging the steps whole (a signalled message is cut at 255 characters).
/ @private
.qetl.io.refuse_ragged:{[t;d;base;c;n;m;longc;rises]
    .qetl.log.ch.err[`storage;"columns of different lengths, and the ledger covers the rows past the shortest",$[rises;" (a column is shorter than a later one: a truncated file, not a killed append)";""],": nothing was cut. To repair it, either restore the short columns (",(", " sv string c where n=m),") from a backup, or - if the extra rows of ",(", " sv string longc)," are garbage - cut each of those to ",string[m]," rows (in q: f set ",string[m],"#get f) under the table's claim, then rerun\n";
        `table`date`rows!(t;d;c!n)];
    '"refused: ",base," has columns of different lengths (",(", " sv {string[x]," ",string y}'[c;n]),") and the ledger covers the rows past ",string[m],"; the steps to repair it are in the ERROR log line just before this"}

/ Private: refuse a partition with a column that cannot be mapped: a nested column whose data is shorter than its index.
/ @private
.qetl.io.refuse_unreadable:{[t;d;base;c;n;marked]
    .qetl.log.ch.err[`storage;"a column cannot be read - a nested column whose data is shorter than its index: nothing was cut. ",$[marked; "The killed append's marker is present: running the recovery under KDB-X, which maps such a column, repairs it (cuts every column to the rows the date held). Otherwise restore "; "Restore "],(", " sv string c where null n)," (and ",(", " sv {string[x],"#"} each c where null n),") from a backup, or retire the date";`table`date!(t;d)];
    '"refused: ",base," has a column that cannot be read (",(", " sv string c where null n),"): a nested column whose data is short; the steps are in the ERROR log line just before this"}

/ Private: say what a trim cut.
/ @private
.qetl.io.log_trim:{[t;d;c;n;m;q]
    @[{.qetl.log.ch.warn[`storage;"trimmed the ragged columns a killed append left";x]};
        `table`date`short`rows`kept`copy!(t;d;c where n<=m;c!n;m;`$q);{[e] (::)}];}

\d .
