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

/ ------------------------------------------------------------ A WRITER THAT TAKES NO CLAIM
/ .
/ Our claims keep uqf's writers apart, not a native one: a rewrite reads the live partition, works on a copy, and what a
/ native writer appended meanwhile was dropped with the old directory. So a rewrite notes how the partition stood before
/ it read it (stands), and the swap gives up when that has changed: the staged copy is dropped, the live partition keeps
/ every row, and the rewrite is made again (undisturbed), a few times; a finish that never gets through leaves the date
/ unsorted and says so, a write throws.
/ .
/ The comparison and the rename are one perl process, and the directory is compared again under its new name, where no
/ writer opens it by path: an append that got in between is seen then, and the directory put back. What is left is an
/ append that spans the renames: the columns it had still to write are made afresh at the live path, or all of them when
/ it begins between the two. The replacement is not moved over that; the partition is put back and those rows are added
/ to it (rejoin). Rows we cannot match up - a writer killed or refused half way - are kept in the staging area's
/ quarantine, and named. An append of ours IN PLACE renames nothing and loses nothing, but each writer adds its rows a
/ column at a time, so the two can lie in another order in one column than in the next: realign looks, and puts it right.

/ Private: the swap's file work, as perl: `stand DIR` prints how a directory stands - every file's name, size, inode and
/ modification time, digested (a wide table's list is longer than an argument may be) - or `absent; `out LIVE OLD WAS`
/ retires a partition that still stands as WAS (`any` for whatever is there); `in NEW LIVE` moves a table to a place
/ where there is none; `standfile FILE` and `over NEW FILE WAS` are the same for one column file. A rename across
/ filesystems (error 18) is mv's, a copy: its files are not compared again.
/ @private
.qetl.io.swap_script:"use integer;eval{require Time::HiRes};my $s=Time::HiRes->can(\"stat\")||sub{stat(shift)};",
    "sub st{my $d=shift;opendir(my $h,$d) or return \"absent\";my $x=5381;for my $n(sort grep{!/^\\.\\.?$/}readdir $h){my @a=$s->(\"$d/$n\");",
    "$x=($x^$_)*1099511628211 for unpack(\"C*\",sprintf(\"%s %s %s %.6f;\",$n,@a[1,7,9]))}\"h$x\"}",
    "my $far=0;sub mv{my($f,$t)=@_;return 1 if rename $f,$t;return 0 if $!+0!=18;$far=1;system(\"mv\",$f,$t)==0}",
    "my($do,@p)=@ARGV;",
    "sub sf{my @a=$s->(shift);sprintf(\"%s %s %.6f\",@a[1,7,9])}",
    "if($do eq \"stand\"){print st($p[0])}elsif($do eq \"standfile\"){print sf($p[0])}",
    "elsif($do eq \"over\"){print sf($p[1])ne$p[2]?\"changed\":mv($p[0],$p[1])?\"ok\":\"failed: $!\"}",
    "elsif($do eq \"in\"){print -e $p[1]?\"split\":mv(@p)?\"ok\":-e $p[1]?\"split\":\"failed: $!\"}",
    "else{my($l,$o,$w)=@p;my $any=$w eq \"any\";",
    "if(!$any&&st($l)ne$w){print \"changed\"}elsif(!-e $l){print \"ok\"}elsif(!mv($l,$o)){print \"failed: $!\"}",
    "elsif($any||$far||st($o)eq$w){print \"ok\"}elsif(!-e $l&&rename($o,$l)){print \"changed\"}else{print \"split\"}}"

/ Private: run it; its one word, "" when the call itself failed.
/ @private
.qetl.io.swap_step:{[args] $[count r:.qetl.io.sh["perl -e '",.qetl.io.swap_script,"'";args]; first r; ""]}

/ Private: how a date's table stands now, for a swap to compare with: taken BEFORE the partition is read.
/ @private
.qetl.io.stands:{[root;d;t] .qetl.io.swap_step ("stand";.qetl.io.part_path[root;d;t])}

/ Private: what a swap throws when the live partition is not as it was read; undisturbed knows it by this.
/ @private
.qetl.io.changed_text:" changed while it was being rewritten - another process writes to it without a claim"

/ Private: rename a staged table into its partition, retiring the old one.
/ @param was how the partition stood when it was read (stands), or "any" where what is there is meant to go whatever it holds
/ @throws error, the partition as it was and nothing staged, when it no longer stands so
/ @private
.qetl.io.swap:{[root;d;t;was]
    .qetl.io.refuse_compressing[root;d;t];
    live:.qetl.io.part_path[root;d;t];
    old:.qetl.io.staged[root;`old;d;t];
    new:.qetl.io.staged[root;`new;d;t];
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
    out:.qetl.io.swap_step ("out";live;old;was);
    / nothing of ours may reach the live path from here on
    if[not out~"ok"; .qetl.io.sh["rm -rf";new]];
    if[out~"split"; .qetl.io.rejoin[root;d;t]];
    if[any out~/:("changed";"split"); '"hdb: ",string[t]," on ",string[d],.qetl.io.changed_text];
    if[not out~"ok"; '"hdb: cannot retire ",live," (",out,")"];
    .qetl.io.step`live_retired;
    moved:.qetl.io.swap_step ("in";new;live);
    if[moved~"split"; .qetl.io.sh["rm -rf";new]; .qetl.io.rejoin[root;d;t]; '"hdb: ",string[t]," on ",string[d],.qetl.io.changed_text];
    if[not moved~"ok"; '"hdb: cannot move ",new," into place (",moved,")"];
    .qetl.io.step`swapped_in;
    .qetl.io.append_end[root;d;t];
    .qetl.io.sh["rm -rf";old];
    }

/ Private: the column lengths of a table directory, null for a column that is not there.
/ @private
.qetl.io.lengths_of:{[base;c] {[base;c] f:hsym `$base,"/",string c; $[()~key f; 0N; @[{count get x};f;{[e] 0N}]]}[base] each c}

/ Private: put a retired partition back when an append found the live path empty and began a table of its own there.
/ .
/ What it began is moved aside, and its columns added to the retired copy, which nobody else opens, before that goes back.
/ An append caught half way leaves uneven columns: its next one begins another table at the empty path, so pieces are
/ gathered, in order, until every column comes to one length. A writer that died half way never gets there: after five
/ seconds the partition goes back as it was, and the pieces stay in quarantine, named.
/ @throws error naming the pieces that could not be matched up
/ @private
.qetl.io.rejoin:{[root;d;t]
    live:.qetl.io.part_path[root;d;t];
    old:.qetl.io.staged[root;`old;d;t];
    qd:(.qetl.io.staging[root]),"/quarantine/",string d;
    .qetl.io.sh["mkdir -p";qd];
    c:get hsym `$old,"/.d";
    kept:(); until:.z.p+0D00:00:05;
    while[1b;
        if[not ()~key hsym `$live; .qetl.io.sh["mv";(live;q:qd,"/",string[t],".native.",string[.z.i],".",string "j"$.z.p)]; kept,:enlist q];
        have:.qetl.io.lengths_of[old;c];
        even:$[any null have; 0b; 1=count distinct $[count kept; have+sum each flip 0^.qetl.io.lengths_of[;c] each kept; have]];
        if[even; .qetl.io.join_pieces[root;old;kept;c]; kept:()];
        / not back over a table begun meanwhile: that is the next piece
        if[even or .z.p>until; if["ok"~.qetl.io.swap_step ("in";old;live);
            if[count kept;
                .qetl.log.ch.err[`storage;"another process appended to a partition while it was being swapped, and its rows cannot be matched up: they are kept beside the HDB";
                    `table`date`partition_rows`kept_rows`kept!(t;d;c!have;{[c;n] c!n}[c] each .qetl.io.lengths_of[;c] each kept;`$kept)];
                '"hdb: ",string[t]," on ",string[d]," - rows another process appended while it was being swapped are in ",(", " sv kept),"; the details are in the ERROR log line just before this"];
            :1b]];
        if[.z.p>until+0D00:00:30; '"hdb: ",string[t]," on ",string[d]," is in ",old,", and cannot be put back: another process keeps writing at ",live];
        if[not even; @[system;"sleep 0.05";::]]]}

/ Private: add each piece's columns to a retired copy's, and remove the piece.
/ @private
.qetl.io.join_pieces:{[root;old;kept;c]
    if[0=count kept; :(::)];
    .qetl.io.with_domains[root;enlist hsym `$old,"/";{[old;kept;c]
        {[old;kept;c] f:hsym `$old,"/",string c;
            {[f;g] if[not ()~key g; .[f;();,;{x til count x} get g]]}[f] each hsym `$kept,\:"/",string c}[old;kept] each c};(old;kept;c)];
    .qetl.io.sh["rm -rf";] each kept;}

/ How often a rewrite is made again when the partition changed under it, and the pause before the next, in seconds.
.qetl.io.rewrite_pauses:0.05 0.2 0.5

/ Private: rewrite a date's table while nothing else writes to it: `prepare` stages the replacement from the live
/ partition, which is then swapped in - from the start again when the partition changed meanwhile.
/ @param prepare a function of (root;d;t) that stages it; 0b from it means there is nothing to do any more
/ @return `swapped, `nothing, or `disturbed: it changed every time, and is as its other writer left it
/ @private
.qetl.io.undisturbed:{[root;d;t;prepare]
    i:0;
    while[1b;
        was:.qetl.io.stands[root;d;t];
        made:.[{[f;a] (1b;f . a)};(prepare;(root;d;t));{[e] (0b;e)}];
        if[made~(1b;0b); :`nothing];
        $[first made;
            [r:.[{.qetl.io.swap . x; 1b};enlist (root;d;t;was);{[e] e}];
             if[1b~r; :`swapped];
             if[not r like "*",.qetl.io.changed_text; 'r]];
            / a partition read while an append is under way can fail in any step - with uneven columns, say; any other error is its own
            if[was~.qetl.io.stands[root;d;t]; 'last made]];
        .qetl.io.sh["rm -rf";.qetl.io.staged[root;`new;d;t]];
        if[i=count .qetl.io.rewrite_pauses; :`disturbed];
        @[system;"sleep ",string .qetl.io.rewrite_pauses i;::];
        i+:1]}

/ Private: undisturbed, for a write: one that never gets through is an error, with nothing of it in the partition.
/ @return `swapped or `nothing
/ @private
.qetl.io.rewrite:{[root;d;t;prepare]
    r:.qetl.io.undisturbed[root;d;t;prepare];
    if[r=`disturbed; '"hdb: ",string[t]," on ",string[d],.qetl.io.changed_text];
    r}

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
        / what the date holds is meant to go, whoever wrote it
        .qetl.io.swap[root;d;t;"any"];
        :1b];
    / every table removed is checked BEFORE the first is: an empty one dropped first and the refusal on the target after it left the date half removed
    .qetl.io.refuse_compressing[root;d;] each others;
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
/ and only its removal was lost - unless its `new` is still staged: then the
/ replacement never landed, the live table is one another process began in the
/ gap, and the two are joined (rejoin). A `new` table is a write that never
/ reached its swap, and goes.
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
    staged:{[s;target;ds] ds where {[s;target;d] not ()~key hsym `$s,"/new/",string[d],"/",string target}[s;target] each ds}[s;target] under "new";
    {[s;target;d] .qetl.io.sh["rm -rf";s,"/new/",string[d],"/",string target]}[s;target] each under "new";
    dates:under "old";
    pairs:{[target;d] (d;target)}[target] each dates where
        {[s;target;d] not ()~key hsym `$s,"/old/",string[d],"/",string target}[s;target] each dates;
    restored:{[root;staged;pr]
        d:"D"$string pr 0;
        live:.qetl.io.part_path[root;d;pr 1];
        old:.qetl.io.staged[root;`old;d;pr 1];
        $[()~key hsym `$live;
            [.qetl.io.sh["mkdir -p";(neg 1+count string pr 1)_live]; .qetl.io.sh["mv";(old;live)]; 1];
          (pr 0) in staged; [.qetl.io.rejoin[root;d;pr 1]; 1];
            [.qetl.io.sh["rm -rf";old]; 0]]}[root;staged] each pairs;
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

/ Private: is this date's table only in the staging area's `old` - a swap between its two renames, live or killed?
/ @private
.qetl.io.parked:{[root;d;t] $[()~key hsym `$.qetl.io.part_path[root;d;t]; not ()~key hsym `$.qetl.io.staged[root;`old;d;t]; 0b]}

/ Private: holds_hdb, once no swap of the table is under way: a date missing from the live path may be parked in
/ staging, and a resent batch judged gone was then appended to the partition the write restored first.
/ .
/ A date found missing is judged again under the table's claim. A live writer's swap has ended by then, so what is
/ still parked is a dead writer's: it is put back. Only a uqf swap or retire parks a table, so nothing a native
/ writer has in place is touched. It is queued for the next finish only when its replacement was staged beside it -
/ the dead writer was rewriting the partition, and its finish was owed - and it reads as unfinished.
/ A date whose replacement landed is not parked, and keeps it. A date all of whose rows are live takes no claim.
/ @return holds_hdb's booleans
/ @private
.qetl.io.holds_restored:{[root;partition_column;target;batch]
    h:.qetl.io.holds_hdb[root;partition_column;target;batch];
    / an open stream of this process owns the table's staging, and put its own date right when it opened
    if[(all h) or .qetl.io.stream_covers[root;`$string[target],"/*"]; :h];
    .qetl.io.claimed[root;`$string[target],"/*";{[root;partition_column;target;batch]
        tc:$[.qetl.plant.time_column in cols batch; .qetl.plant.time_column; partition_column];
        ds:distinct .qetl.io.days_of[root;batch tc];
        {[root;target;d]
            rewriting:not ()~key hsym `$.qetl.io.staged[root;`new;d;target];
            .qetl.io.restore_retired_day[root;target;d];
            if[rewriting and not .qetl.io.is_finished[root;d;target]; `.qetl.io.touched upsert (root;d;target)]}[root;target] each ds where .qetl.io.parked[root;;target] each ds;
        .qetl.io.holds_hdb[root;partition_column;target;batch]};(root;partition_column;target;batch)]}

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
    .qetl.job.bounded.state.durable_lines[m;enlist (" " sv string `long$(pre;n;.z.p))," ",string g]; m}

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
    if[4<>count w; :()];
    v:"J"$3#w;
    $[(any null v) or any v<0; (); v,enlist "G"$w 3]}

/ Private: does the append marker `ai` (from append_intent) prove that the rows past its `pre` are an unacknowledged append's? It was
/ written before now (a future time is garbage), and what would show the append finished - its OWN claim - is absent. The append's
/ claim is recorded at or after the marker's time by the run the marker names, and keeps that run id when another version's overwrite
/ supersedes it: so a claim of that run over the date, in any state, recorded at or after the marker voids it (a worker's later windows
/ are of that run too, but they come after a finished append). Another run's claim never does, whatever its hours: a sibling worker
/ that found no rows there would refuse every retry for good. A marker with no run (a writer outside a run) is voided by any claim over
/ the date recorded since: nothing says which is its own.
/ @private
.qetl.io.marker_proves:{[t;d;ai]
    if[4<>count ai; :0b];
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
    n:.qetl.io.still_lengths[root;d;t;base;c];
    / a column that cannot be mapped (PeachQ reads a nested column whose data is short as corrupt) cannot be cut from its first rows either
    ai:.qetl.io.append_intent[root;d;t];
    if[any null n; .qetl.io.refuse_unreadable[t;d;base;c;n;count ai]];
    proven:$[2<count ai; (min[n]>=ai 0) and (max[n]<=ai[0]+ai 1) and .qetl.io.marker_proves[t;d;ai]; 0b];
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

/ Private: the columns' lengths, once nobody is appending: a native writer's append leaves them uneven while it runs, and
/ a trim then cut the rows it had written so far. Uneven lengths with no marker of ours are read again until a second passes
/ with no change to any file.
/ @throws error when they are uneven and still changing after half a minute
/ @private
.qetl.io.still_lengths:{[root;d;t;base;c]
    now:{[base;c;ignored] {[base;c] @[{count get x};hsym `$base,"/",string c;{[e] 0N}]}[base] each c}[base;c];
    n:now[]; until:.z.p+0D00:00:30;
    if[(1=count distinct n) or 0<count .qetl.io.append_intent[root;d;t]; :n];
    was:.qetl.io.stands[root;d;t];
    while[1b;
        @[system;"sleep 1";::];
        n:now[];
        is:.qetl.io.stands[root;d;t];
        if[(1=count distinct n) or is~was; :n];
        if[.z.p>until; '"hdb: ",string[t]," on ",string[d]," is being written to by another process, and its columns are uneven meanwhile"];
        was:is]}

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
