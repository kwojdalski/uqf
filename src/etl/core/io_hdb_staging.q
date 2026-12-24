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
    / emptied, its symbols re-enumerated against root: the mapped enumeration's domain is not loaded here
    if[(count others) and not .qetl.io.all_empty[root;d;others];
        .qetl.io.stage[root;d;t;.Q.en[root;] .qetl.io.plain flip {$[(type x) within 20 76h; `symbol$(); 0#x]} each flip select from get hsym `$live,"/"];
        .qetl.io.swap[root;d;t];
        :1b];
    .qetl.io.drop_table[root;d] each others,t;
    if[0=count key hsym `$datedir; .qetl.io.sh["rmdir";datedir]];
    1b}

/ Private: are these entries of a date all tables holding no rows? A stray
/ entry that is not a splayed table is not known to be empty.
/ @private
.qetl.io.all_empty:{[root;d;ts]
    all {[root;d;x] (not ()~key hsym `$.qetl.io.part_path[root;d;x],"/.d") and 0=.qetl.io.part_rows[root;d;x]}[root;d] each ts}

/ Private: take one date's table out of the HDB: renamed into `old`, then deleted.
/ @private
.qetl.io.drop_table:{[root;d;t]
    .qetl.io.refuse_compressing[root;d;t];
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
/ coverage ledger calls covered held its rows once (day_claims: the plant's day, not UTC midnight).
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
    if[(0<count .qetl.io.day_claims[t;d]) and not empty;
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
    $[()~key hsym `$j; [.qetl.io.sh["rm -f";m]; ""]; j]}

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

/ Private: the current claims of dataset `t` whose rows may lie in the plant day `d`, with their rows_published and whether
/ each is a REMAINDER (what a withdrawal or retention left of a cut claim: rows_published 0 though it holds rows).
/ A claim that recorded the dates it wrote (touched) counts when it names `d`; one that recorded none, when its window
/ meets the day, cut where the stack's roll calendar cuts it (plant_day_start) - never at UTC midnight, which is only the
/ roll of a stack rolling there. The partition `d` of a stack rolling at 17:00 UTC holds the previous evening.
/ @private
.qetl.io.day_claims:{[t;d]
    none:([] rows_published:0#0j; remainder:0#0b);
    led:.qetl.io.read_ledger[];
    if[0b~led; :none];
    gone:select recorded_at, run_id from led where dataset=t, not superseded_at=.qetl.coverage.still_current;
    c:select from led where dataset=t, superseded_at=.qetl.coverage.still_current;
    if[0=count c; :none];
    s:.qetl.io.plant_day_start d; e:.qetl.io.plant_day_start d+1;
    ds:{`date$x} each c`touched;
    told:0<count each ds;
    mine:(told and (d in) each ds) or (not told) and (c[`range_from]<e) and c[`range_to]>s;
    c:update remainder:(0=rows_published) and (`recorded_at`run_id#c) in gone from c;
    select rows_published, remainder from c where mine}

/ Private: do the claims over plant day `d` provably fit in the first `m` rows of the partition? None may be a remainder (its rows
/ are not counted) and their rows_published must not exceed `m`. Then every row the ledger vouches for is among those
/ m, and the rows past them are no claim's: the torn tail of a killed append.
/ @private
.qetl.io.claims_fit_below:{[t;d;m]
    c:.qetl.io.day_claims[t;d];
    (not any c`remainder) and m>=sum c`rows_published}

/ Private: does the persisted ledger hold a current claim of dataset `t` (dataset and table share a name) that overlaps [lo;hi]?
/ Counting only the claims LIKE the rows in question: a claim of the unpartitioned sentinel, or one whose
/ partition is among `parts`. Another partition's claim over the same hours covers other rows. `all counts every claim. A process
/ with no status directory has no ledger to read.
/ @private
.qetl.io.covered_range_of:{[t;lo;hi;parts]
    led:.qetl.io.read_ledger[];
    if[0b~led; :0b];
    led:select from led where dataset=t, superseded_at=.qetl.coverage.still_current, range_from<=hi, range_to>lo;
    $[`all~parts; 0<count led; 0<count select from led where (null partition) or partition in parts]}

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

/ Private: the distinct symbols of rows `from` on of one column file, when it holds symbols - plain, or enumerated against a
/ domain file of the root; none for any other column.
/ @private
.qetl.io.tail_syms:{[root;file;from]
    v:from _ get file;
    $[11h=type v; distinct v; (type v) within 20 76h; distinct (get .Q.dd[root;key v]) `long$v; `symbol$()]}

/ Private: cut every column of the partition back to the shortest one. A kill part way through an append leaves them
/ ragged, and an append onto that misaligns every row it adds against its columns. The lengths are the files' own: a
/ mapped read of a column file counts its rows from the header, compressed or not (0.5 ms for a 20M-row compressed column
/ on KDB-X, 1 ms on PeachQ), so the check reads no data. A killed append writes its columns in .d order, so the lengths
/ never rise along .d; one that does (a column shorter than a LATER one) is a truncated file, not a killed append. A row past
/ the shortest column lacks a column, so it was never published unless a column was truncated since; the ledger tells:
/ the cut is REFUSED when the lengths rise along .d and the table has any claim over the plant's day, or when a claim LIKE the
/ tail rows - the unpartitioned sentinel, or a partition among the symbols of ANY symbol column of the tail (a table may be
/ partitioned by feed or venue, not sym) - covers their `time` range and the claims over the day do not provably fit in
/ the rows kept (claims_fit_below: their rows_published sum to no more than the shortest column holds, and none is a
/ remainder). No `time` among the long columns means no row has one,
/ and nothing to compare. What is cut - only the cut rows of the long columns - is kept in
/ <staging>/quarantine/<date>/<table>.torn (a partial copy is deleted if the saving fails), and logged with the short columns
/ and the counts.
/ @param root the HDB root
/ @param d the date
/ @param t the table
/ @return 1b when it trimmed something
/ @throws error when the rows to cut may be covered by a claim
/ @private
.qetl.io.trim_ragged:{[root;d;t]
    base:.qetl.io.part_path[root;d;t];
    c:get hsym `$base,"/.d";
    n:{[base;c] count get hsym `$base,"/",string c}[base] each c;
    if[1=count distinct n; :0b];
    m:min n;
    longc:c where n>m;
    tt:$[`time in longc; m _ get hsym `$base,"/time"; `timestamp$()];
    ps:distinct raze {[root;base;m;c] .qetl.io.tail_syms[root;hsym `$base,"/",string c;m]}[root;base;m] each longc;
    rises:not all (-1_n)>=1_n;
    / the tail is repaired when the claims over the day provably fit in the m rows kept (claims_fit_below): an empty
    / window's claim, or one of an older release, over the same hours does not make a killed append's tail covered
    held:$[rises; 0<count .qetl.io.day_claims[t;d];
        count tt; .qetl.io.covered_range_of[t;min tt;max tt;ps] and not .qetl.io.claims_fit_below[t;d;m]; 0b];
    if[held;
        .qetl.log.ch.err[`storage;"columns of different lengths, and the ledger covers the rows past the shortest",$[rises;" (a column is shorter than a later one: a truncated file, not a killed append)";""],": nothing was cut. To repair it, either restore the short columns (",(", " sv string c where n=m),") from a backup, or - if the extra rows of ",(", " sv string longc)," are garbage - cut each of those to ",string[m]," rows (in q: f set ",string[m],"#get f) under the table's claim, then rerun\n";
            `table`date`rows!(t;d;c!n)];
        '"refused: ",base," has columns of different lengths (",(", " sv {string[x]," ",string y}'[c;n]),") and the ledger covers the rows past ",string[m],"; the steps to repair it are in the ERROR log line just before this"];
    q:(.qetl.io.staging[root]),"/quarantine/",string[d],"/",string[t],".torn";
    .qetl.io.sh["rm -rf";q];
    .qetl.io.sh["mkdir -p";q];
    .[{[base;m;q;longc] {[base;m;q;c] (hsym `$q,"/",string c) set m _ get hsym `$base,"/",string c}[base;m;q] each longc};
        (base;m;q;longc);{[q;e] .qetl.io.sh["rm -rf";q]; 'e}[q]];
    {[base;m;c] f:hsym `$base,"/",string c; f set m#get f}[base;m] each longc;
    @[{.qetl.log.ch.warn[`storage;"trimmed the ragged columns a killed append left";x]};
        `table`date`short`rows`kept`copy!(t;d;c where n=m;c!n;m;`$q);{[e] (::)}];
    1b}

\d .
