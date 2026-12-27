/ io_hdb_staging.q - the HDB writer's staging area: the stage-and-swap that puts a partition in whole or not at all, retire,
/ and the repairs a killed write needs (sweep, restore, quarantine, trim).
/ .
/ io_hdb.q decides WHAT a write puts in a partition, this file HOW a partition directory is replaced on disk without a reader
/ or a kill ever seeing it half-done (#3260). Every name here is called at run time, so the two load in either order.

\d .
/ ------------------------------------------------------------ STAGING
/ .
/ A sibling of the HDB root, so every rename is within one filesystem and so the HDB, which loads every directory under
/ its root, never sees a staged or retired table. `new/<date>/<table>` holds what is about to be swapped in,
/ `old/<date>/<table>` what was just swapped out. Both are empty between writes; whatever a killed run left there is put
/ right by sweep_staging.
/ .
/ The swap is two renames, not one: rename(2) cannot replace a non-empty directory, and the call that exchanges two
/ (renameat2) is Linux-only. So a reader can, for an instant, find the table absent from that date - never half-written -
/ and a kill between the two leaves the old copy in `old`, which the next recover, write, flush, finish or retire of that
/ table restores, whichever comes first (restore_retired, #2496).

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

/ Private: a path as one shell word (#2187): a root may hold a space, and an unquoted path made rm -rf delete a sibling.
/ @private
.qetl.io.sh:{[cmd;paths]
    paths:$[10h=type paths; enlist paths; paths];
    system cmd," "," " sv .qetl.job.bounded.state.shell_word each paths}

/ Private: the step marker of the stage-and-swap protocol. A no-op; the kill
/ tests replace it with a function that throws, which leaves the disk exactly
/ as a kill at that step would, because no cleanup follows a throw.
/ @param name the step just completed
/ @private
.qetl.io.no_step:{[name] (::)}
.qetl.io.step:.qetl.io.no_step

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

/ Private: stage a COPY of the live partition, for finish to sort and attribute there (#2184). The copy is of the files as
/ they are, so enumerations, attributes and compression carry over.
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
/ Our claims keep uqf's writers apart, not a native one: a rewrite reads the live partition and works on a copy, and what a
/ native writer appended meanwhile was dropped with the old directory. So a rewrite notes how the partition stood before it
/ read it (stands). The swap compares that just before it retires the partition and again just after, under the name nobody
/ opens; changed, the partition is put back, the staged copy goes last, and the rewrite is made again (undisturbed), a few
/ times. A finish that never gets through leaves the date unsorted and says so; a write throws.
/ .
/ A RETIRED COPY IS DELETED ONLY WHEN THE LIVE PARTITION IS KNOWN TO HOLD ITS ROWS. The swap records, before it renames
/ anything, how the retired partition stood and which directory replaces which (<staging>/swap/<date>.<table>). settle reads
/ that at the end of the swap, or, when it was killed, at the table's next write:
/ .
/   no live table                   the retired copy is put back
/   the live one is the replacement the retired copy goes - unless it changed after it was retired, by a writer that still
/                                   had a file of it open: then it is kept in quarantine, and named
/   the live one is still the       the swap never began: the retired copy is an unfinished one of it, and goes
/   retired partition
/   anything else                   another process began a table there, or replaced the date: nothing is touched, every
/                                   write to the date is refused, and both copies are named for a person to put together
/ .
/ What is left: an append that begins or ends in the microseconds between the renames may find no table, and then makes
/ one: the last case. An append IN PLACE of ours beside a native one (write_hdb) is not guarded: the two
/ can lie in another order in one column than in the next, or one overwrite the other in a column and leave it short.

/ Private: the swap's file work, one perl process so nothing of ours is between its steps. `stand DIR`: how a directory
/ stands - every file's name, size, inode and time, digested, for a wide table's list is longer than an argument may be -
/ or absent. `out LIVE NEW OLD REC WAS` retires a partition that stands as WAS ("any": whatever is there), `in` moves the
/ staged table where there is none, `swap` is both. `settle` is described above.
/ `standfile` and `over FILE NEW WAS` are the same for one column. A partition on another filesystem (a par.txt segment) is
/ copied to a hidden name beside it and renamed there, so it too appears whole or not at all. One that is a symbolic link is
/ swapped where the link points: a relative link leads nowhere once it is renamed.
/ @private
.qetl.io.swap_script:raze (
    "use integer;eval{require Time::HiRes};my $s=Time::HiRes->can(\"stat\")||sub{stat(shift)};my($do,$l,$n,$o,$r,$w)=@ARGV;";
    "if(-l $l){require Cwd;$l=Cwd::realpath($l)}";
    "sub line{my($p,$k)=@_;my @a=$s->($p);sprintf(\"%s %s %s %.6f;\",$k,@a[1,7,9])}";
    "sub st{my $d=shift;opendir(my $h,$d) or return \"absent\";my $x=5381;";
    "for my $k(sort grep{!/^\\.\\.?$/}readdir $h){$x=($x^$_)*1099511628211 for unpack(\"C*\",line(\"$d/$k\",$k))}\"h$x\"}";
    "sub ino{(stat shift)[1]}sub gone{system(\"rm\",\"-rf\",@_)}sub cpr{gone($_[1]);system(\"cp\",\"-Rp\",@_)==0}";
    "sub far{$!+0==18}(my $aside=$l)=~s{([^/]+)$}{.uqf-$1};";
    "sub rec{my $f;open($f,\">\",\"$r.t\")&&print($f \"@_\\n\")&&close($f)&&rename(\"$r.t\",$r)||die \"cannot write $r: $!\\n\"}";
    "sub back{-e $l||!rename($_[0],$l)?\"begun\":\"changed\"}";
    "sub out{my $is=st($l);return \"changed\" if $w ne \"any\"&&$is ne $w;return \"ok\" if !-e $l;rec($is,ino($n),ino($l));";
    "if(rename($l,$o)){return st($o)eq$is?\"ok\":back($o)}return \"failed: $!\" if !far;return \"failed: cannot copy $l\" if !cpr($l,$o);";
    "my $k=st($o);rec($k,ino($n),ino($l));rename($l,$aside)||return \"failed: $!\";if(st($aside)ne$is||st($o)ne$k){my $b=back($aside);gone($o) if $b eq \"changed\";return $b}gone($aside);\"ok\"}";
    "sub in{return \"begun\" if -e $l;return \"ok\" if rename($n,$l);return -e $l?\"begun\":\"failed: $!\" if !far;";
    "return \"failed: cannot copy $n\" if !cpr($n,$aside);if(open(my $f,\"<\",$r)){my @a=split / /,<$f>;rec($a[0],ino($aside),0)}rename($aside,$l)?\"ok\":\"begun\"}";
    "sub settle{return \"none\" if !-e $o;if(!-e $l){";
    "return rename($o,$l)||far&&cpr($o,$aside)&&rename($aside,$l)&&!gone($o)?do{unlink $r;\"restored\"}:\"failed: $!\"}";
    "my @a=(\"\",0,0);if(open(my $f,\"<\",$r)){@a=split / /,<$f>}";
    "my $i=ino($l);my $v=$a[1]==$i?(st($o)eq$a[0]?\"landed\":\"late\"):$a[2]==$i?\"landed\":\"undecided\";";
    "if($v eq \"landed\"){gone($n);rename($o,$n);gone($n,$r,$aside)}$v}";
    "sub over{return \"changed\" if line($l,\"\")ne$o;return \"ok\" if rename($n,$l);return \"failed: $!\" if !far;$aside=$l;$aside=~s{([^/]+)/[^/]+$}{.uqf-$1};";
    "return \"failed: cannot copy $n\" if !cpr($n,$aside);return \"changed\" if line($l,\"\")ne$o;rename($aside,$l)?\"ok\":\"failed: $!\"}";
    "print $do eq \"stand\"?st($l):$do eq \"standfile\"?line($l,\"\"):$do eq \"over\"?over():";
    "$do eq \"out\"?out():$do eq \"in\"?in():$do eq \"settle\"?settle():do{my $x=out();$x eq \"ok\"?in():$x}")

/ Private: run it; its one word, or line, and "" when the call itself failed.
/ @private
.qetl.io.swap_step:{[args] $[count r:.qetl.io.sh["perl -e '",.qetl.io.swap_script,"'";args]; first r; ""]}

/ Private: what the swap is told of a date's table: live, staged, retired, record.
/ @private
.qetl.io.swap_paths:{[root;d;t] (.qetl.io.part_path[root;d;t];.qetl.io.staged[root;`new;d;t];.qetl.io.staged[root;`old;d;t];.qetl.io.staging[root],"/swap/",string[d],".",string t)}

/ Private: how a date's table stands now, for a swap to compare with: taken BEFORE the partition is read.
/ @private
.qetl.io.stands:{[root;d;t] .qetl.io.swap_step ("stand";.qetl.io.part_path[root;d;t])}

/ Private: what a swap throws when the live partition is not as it was read; undisturbed knows it by this.
/ @private
.qetl.io.changed_text:" changed while it was being rewritten - another process writes to it without a claim"

/ Private: name copies kept aside, in the log - or on stderr in a tool that loads none (scripts/hdb/alter.q, fill.q, seed.q,
/ sym.q), where the missing logger's own error stopped the whole run.
/ @private
.qetl.io.log_kept:{[msg;kept] .[{.qetl.log.ch.err[`storage;x;y]};(msg;kept);{[msg;kept;e] -2 msg,raze {" ",string[x],"=",", " sv string (),y}'[key kept;value kept];}[msg;kept]];}

/ Private: what a date is refused with when its two copies cannot be told apart: the way out first, for q cuts an error short.
/ @private
.qetl.io.refuse_undecided:{[root;d;t]
    p:.qetl.io.swap_paths[root;d;t];
    msg:"hdb: ",string[t]," on ",string[d]," has two copies. If the live one has every row, delete the retired one; if not, move the live one aside, add the rows only it has to the retired one, and move that back. Retired: ",p 2;
    .qetl.io.log_kept["a date is in two copies and is not written until a person has put them together";`table`date`live`retired`staged!(t;d),`$p 0 2 1];
    'msg}

/ Private: deal with what an earlier swap of this date's table left retired (A RETIRED COPY, above). Called under the
/ table's claim, at the end of a write and before the next.
/ @return 1b when it put the table back
/ @throws error when the two copies cannot be told apart: nothing was touched
/ @private
.qetl.io.settle:{[root;d;t]
    p:.qetl.io.swap_paths[root;d;t];
    if[()~key hsym `$p 2; :0b];
    / the date was removed since: an emptied table goes with it, and rows go back into a date of their own - the next finish
    / fills in the tables it lacks
    if[()~key hsym `$dd:(neg 1+count string t)_p 0;
        if[@[.qetl.io.part_empty;p 2;{[e] 0b}]; .qetl.io.drop_retired p; :0b];
        .qetl.io.sh["mkdir -p";dd]];
    r:.qetl.io.swap_step (enlist "settle"),p;
    if[r~"undecided"; .qetl.io.refuse_undecided[root;d;t]];
    if[r~"late";
        q:(.qetl.io.staging[root]),"/quarantine/",string[d],"/",string[t],".late.",string "j"$.z.p;
        .qetl.io.sh["mkdir -p";(.qetl.io.staging[root]),"/quarantine/",string d];
        .qetl.io.sh["mv";(p 2;q)];
        .qetl.io.log_kept["another process wrote to a partition after it was replaced: the old copy, with those rows, is kept beside the HDB";`table`date`kept!(t;d;`$q)]];
    if[not any r~/:("restored";"landed";"late"); '"hdb: cannot settle ",(p 2)," (",r,")"];
    r~"restored"}

/ Private: swap a staged table into its partition, retire the old one, and delete that once it is known to be replaced.
/ @param was how the partition stood when it was read (stands), or "any" where what is there is meant to go whatever it holds
/ @throws error, the partition as it was and nothing staged, when it no longer stands so
/ @private
.qetl.io.swap:{[root;d;t;was]
    .qetl.io.refuse_compressing[root;d;t];
    .qetl.io.settle[root;d;t];
    p:.qetl.io.swap_paths[root;d;t];
    / The date directory, whatever its segment: the live path less its table.
    .qetl.io.sh["mkdir -p";(.qetl.io.staging[root],"/old/",string d;.qetl.io.staging[root],"/swap";(neg 1+count string t)_p 0)];
    / the kill tests look at the disk between the renames; otherwise nothing is
    whole:.qetl.io.step~.qetl.io.no_step;
    r:.qetl.io.swap_step (enlist $[whole;"swap";"out"]),p,enlist was;
    if[(r~"ok") and not whole; .qetl.io.step`live_retired; r:.qetl.io.swap_step (enlist "in"),p];
    if[r~"changed"; .qetl.io.sh["rm -rf";p 1]; '"hdb: ",string[t]," on ",string[d],.qetl.io.changed_text];
    if[r~"begun"; .qetl.io.refuse_undecided[root;d;t]];
    if[not r~"ok"; '"hdb: cannot swap in ",(p 1)," (",r,")"];
    .qetl.io.step`swapped_in;
    .qetl.io.append_end[root;d;t];
    .qetl.io.settle[root;d;t];
    .qetl.io.sh["rm -rf";p 1];}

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

/ Private: the FIRST write of a table into a date, staged and swapped in like a keyed one (#2185): a bare `set` writes .d
/ and then the column files one by one, so a kill left a partition the HDB could not read and recover threw on. Staged,
/ it appears whole or not at all. An EMPTY table - retire's, or the one .Q.chk fills in - is replaced the same way
/ (#3260 COREB-3): its general columns (a string's, emptied, is ()) refused every later append's typed one.
/ @return 1b when it wrote; 0b when the date holds rows - also when another process wrote them meanwhile: append to it
/ @private
.qetl.io.write_first:{[root;d;t;rows]
    empty:{[root;d;t] (()~key hsym `$.qetl.io.part_path[root;d;t]) or 0=.qetl.io.part_rows[root;d;t]};
    if[not empty[root;d;t]; :0b];
    `swapped=.qetl.io.rewrite[root;d;t;{[empty;rows;root;d;t] if[not empty[root;d;t]; :0b]; .qetl.io.stage[root;d;t;rows]; 1b}[empty;rows]]}

/ Private: take a column's attribute off, which rewrites its file: on a copy, moved over the live one if that has not
/ changed since - in place, what another process appended to the column meanwhile was dropped with the old file.
/ @private
.qetl.io.strip_attribute:{[root;d;t;c]
    live:.qetl.io.part_path[root;d;t],"/",string c;
    if[null attr get hsym `$live; :0b];
    w:.qetl.io.staged[root;`strip;d;t];
    i:0;
    while[1b;
        .qetl.io.sh["rm -rf";w]; .qetl.io.sh["mkdir -p";w];
        was:.qetl.io.swap_step ("standfile";live);
        .qetl.io.sh["cp";(live;w,"/",string c)];
        (hsym `$w,"/.d") set enlist c;
        @[hsym `$w,"/";c;`#];
        r:.qetl.io.swap_step ("over";live;w,"/",string c;was);
        .qetl.io.sh["rm -rf";w];
        if[r~"ok"; :1b];
        if[(not r~"changed") or i=count .qetl.io.rewrite_pauses; '"hdb: ",string[t]," on ",string[d],$[r~"changed"; .qetl.io.changed_text; " - cannot rewrite ",live," (",r,")"]];
        @[system;"sleep ",string .qetl.io.rewrite_pauses i;::];
        i+:1]}

/ Private: sort and attribute one written date, on a copy.
/ .
/ SORTED IN STAGING, NEVER IN PLACE (#2184). xasc rewrites a splayed table one column file at a time, so a kill part way
/ through left some columns permuted and the rest not - every column the same length, nothing to detect - and the next
/ finish then "finished" the scramble. The sort, the attributes and the compression run on a copy in staging; the swap
/ puts the finished copy in with two renames. A kill leaves the old partition or the new one, and sweep_staging restores
/ or discards.
/ @return 1b when it is finished, or gone since it was queued (quarantined by recover, or retired); 0b when another
/   process kept writing to it: its rows are all there, unsorted
/ @private
.qetl.io.finish_part:{[root;d;t]
    done:not `disturbed=.qetl.io.undisturbed[root;d;t;{[root;d;t]
        if[()~key hsym `$.qetl.io.part_path[root;d;t],"/.d"; :0b];
        .qetl.io.align_part[root;d;t]; / a date a live process's failed append tore is cut first, never sorted with nulls
        base:.qetl.io.stage_copy[root;d;t];
        c:get hsym `$base,"/.d";
        rule:.qetl.io.sort_rule[t;c];
        part:hsym `$base,"/";
        / WRITE-TIME COMPRESSION (#2151), when the table's policy says `write or
        / `both. The sort is the write that touches every column file, so it is
        / what runs under .z.zd - the way TorQ's own end-of-day sort does
        / (.wdb.setcompression) - and .z.zd is put back after, so nothing else
        / this process writes is compressed. A partition already compressed
        / gets no triple: it is not compressed again, and KDB-X's xasc leaves it as it is (PeachQ's rewrites it plain).
        zd:.qetl.io.write_triple[t;part];
        / the sort resolves the symbols: against the root's file, not this process's copy (#3499)
        .qetl.io.with_domains[root;enlist part;{[zd;a] .qetl.compression.with_zd[zd;.qetl.io.order_partition;a]}[zd];enlist (part;rule;t)];
        if[(count zd) and count rule; .qetl.compression.apply_columns[t;part]];
        .qetl.io.step`sorted;
        1b}];
    if[not done;
        .qetl.log.ch.err[`storage;"a partition is NOT sorted: another process kept writing to it while it was being sorted - every row is there, but an as-of join on it can be wrong; the next backfill that writes it sorts it";
            `table`date`root!(t;d;root)]];
    done}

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
    .qetl.io.settle[root;d;] each others,t;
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

/ Private: delete a retired copy (p: swap_paths), out of `old` first: half deleted there, it was put back as the partition.
/ @private
.qetl.io.drop_retired:{[p]
    .qetl.io.sh["rm -rf";p 1]; .qetl.io.sh["mkdir -p";"/" sv -1_"/" vs p 1];
    .qetl.io.sh["mv";p 2 1]; .qetl.io.sh["rm -rf";p 1];}

/ Private: take one date's table out of the HDB: renamed into `old`, then deleted.
/ @private
.qetl.io.drop_table:{[root;d;t]
    .qetl.io.refuse_compressing[root;d;t];
    .qetl.io.append_end[root;d;t];
    p:.qetl.io.swap_paths[root;d;t];
    .qetl.io.sh["mkdir -p";(.qetl.io.staging[root]),"/old/",string d];
    .qetl.io.sh["mv";p 0 2]; .qetl.io.drop_retired p;}

/ Private: put right what a run killed mid-write left in the staging area,
/ for one table.
/ .
/ An `old` table is settled (A RETIRED COPY, above): put back when its partition is missing, so the partition reads as it
/ did before the write began - the window was never covered, so the next run writes it again. A `new` table is a write that
/ never reached its swap, and goes.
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
    .qetl.io.name_kept[root;target];
    / the dates staging holds the table for
    under:{[s;target;day;kind]
        ds:$[()~key hsym `$s,"/",kind; `symbol$(); (),key hsym `$s,"/",kind]; / (): a file there is an atom
        if[not null day; ds:ds where ds=`$string day];
        ds where {[s;target;kind;d] not ()~key hsym `$s,"/",kind,"/",string[d],"/",string target}[s;target;kind] each ds}[s;target;day];
    / a date that cannot be decided keeps everything it has, and is refused when it is written (align_part); the others go on
    done:{[root;target;d] @[.qetl.io.settle[root;;target];"D"$string d;{[e] if[not e like "*has two copies*"; 'e]; 0b}]}[root;target] each under "old";
    / the staged copy goes last: until the retired one is settled it says a swap was under way
    clear:{[root;s;target;kind;d] .qetl.io.sh["rm -rf";(s,"/",kind,"/",string[d],"/",string target;.qetl.io.part_path[root;"D"$string d;`$".uqf-",string target])]}[root;s;target];
    clear["new"] each (under "new") except under "old";
    clear["strip"] each under "strip";
    sum "j"$done}

/ Private: name, at a table's next write, each copy of it kept in quarantine because another process wrote to it late: once a
/ process, or every write would say so.
/ @private
.qetl.io.named_kept:`symbol$()
.qetl.io.name_kept:{[root;target]
    q:.qetl.io.staging[root],"/quarantine";
    if[()~key hsym `$q; :(::)];
    kept:raze {[q;target;d] k:key hsym `$q,"/",string d; `$(q,"/",string[d],"/"),/:string k where string[k] like string[target],".late.*"}[q;target] each key hsym `$q;
    kept:kept except .qetl.io.named_kept;
    .qetl.io.named_kept,:kept;
    if[count kept; .qetl.io.log_kept["copies with rows another process wrote after their partition was replaced are waiting beside the HDB";`table`kept!(target;kept)]];}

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

/ Private: the journal entry of the unfinished install a compression's marker names, "" when it is finished or was put right. The
/ marker's lines: the entry's path, the root's, and the entry's from the root. In a copy of the HDB, or after a move, the entry is the
/ one that came along; without one the marker stands, for its column may be in a backup elsewhere. An older marker is the first line
/ alone and cannot tell a move: with its entry gone it stands while a column file is missing. Self-contained: a writer runs it.
/ @param marker the marker's path
/ @param root the HDB root, a string
/ @param table the partition's table directory
/ @private
.qetl.io.compress_entry:{[marker;root;table]
    if[()~key hsym `$marker; :""];
    ln:read0 hsym `$marker; j:first ln;
    / an entry that says installed is a finished install whose marker a kill left (the compressor journals installed, then drops it)
    open:{[j] $[()~key f:hsym `$j; 0b; 0=count ss[raze read0 f;"\"state\":\"installed\""]]};
    if[3>count ln;
        whole:all 1b,{[t;c] not ()~key hsym `$t,"/",string c}[table] each @[get;hsym `$table,"/.d";`symbol$()];
        :$[open j; j; whole or not ()~key hsym `$j; ""; j]];
    / the same directory by whatever link or letter case, asked of the shell: this runs where nothing of ours is loaded
    w:{[p] "'",ssr[p;"'";"'\\''"],"'"};
    if[count @[system;"(test ",w[ln 1]," -ef ",w[root]," && echo same)";()]; :$[open j; j; ""]];
    k:root,"/",ln 2;
    $[()~key hsym `$k; j; open k; k; ""]}

/ Private: compress_unfinished for a write: a marker whose entry is gone - a person put the backup back and deleted it - or
/ says installed is dropped.
/ @private
.qetl.io.compress_pending:{[root;d;t]
    j:.qetl.io.compress_unfinished[root;d;t];
    if[0=count j; if[not ()~key hsym `$m:.qetl.io.compress_marker[root;d;t]; .qetl.io.sh["rm -f";m]]];
    j}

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
/ The journal entry sits in <scratch>/journal, the backup in <scratch>/backup/<date>/<table>, and the scratch directory in the
/ --tmp-dir the compression was given. In a copy or after a move (`away`) the entry is this HDB's own when it came along or the old
/ place is gone; the original's own is copied from and left. An own one is retired with its backup, in the order a kill between two
/ commands leaves harmless: the originals moved back, so no backup can later cover newer rows; the marker; the entry. With a column
/ neither here nor in the backup no command is given to paste: without the marker the next write takes the partition for a torn one.
/ @private
.qetl.io.compress_recovery:{[root;d;t;j]
    sw:.qetl.job.bounded.state.shell_word; r:1_string root;
    scratch:"/" sv -2_"/" vs j;
    bdir:scratch,"/backup/",string[d],"/",string t;
    live:.qetl.io.part_path[root;d;t];
    fs:$[()~key hsym `$bdir; `symbol$(); key hsym `$bdir];
    ln:@[read0;hsym `$mk:.qetl.io.compress_marker[root;d;t];()];
    away:$[3>count ln; ()~key hsym `$j; not .qetl.job.bounded.state.same_dir[ln 1;r]];
    own:$[not away; 1b; ()~key hsym `$j; 0b; ()~key hsym `$ln 1; 1b; not .qetl.job.bounded.state.same_dir[scratch;"/" sv -2_"/" vs ln 0]];
    want:@[{f:(.j.k raze read0 hsym `$x)`files; $[10h=type f; "," vs f; ()]};j;()];
    lost:$[count want; want; string @[get;hsym `$live,"/.d";`symbol$()]] except string fs,key hsym `$live;
    mvs:{[cmd;sw;bdir;live;f] cmd,sw[bdir,"/",string f]," ",sw[live,"/",string f]}[$[own; "  mv "; "  cp -p "];sw;bdir;live] each fs;
    head:"refused: ",live," has an unfinished offline compression",$[away; ", begun ",$[3>count ln; "elsewhere"; "at ",ln 1],", so this HDB is a copy of that one or was moved"; ""];
    rms:"  rm -f ",/:sw each $[own; (mk;j); enlist mk];
    if[(count lost) or 0=count[want]+count fs;
        :head,", and its original columns are not in ",bdir,". ",
            $[count lost; "Missing here: ",", " sv lost; "Every column of .d has a file here, but whether each is whole (a nested one has a # file too) is not known"],
            ". Look for backup/",string[d],"/",string[t]," in the --tmp-dir it was compressed with, in the HDB's old place or in your own backup, put the files into ",live,", and then delete ",
            (" and " sv $[own; (mk;j); enlist mk]),". Only if a column cannot be recovered, delete it without: writes go on, and this day's table is then to be refilled\n"];
    head," - its original columns are in a backup. ",$[(3>count ln) and own; "(In a copy of the HDB run cp for mv, and leave the last file rm names.) "; ""],
        $[own; "Put them back, delete the marker and the journal entry and rerun it:\n"; "Copy them here, delete the marker and rerun it:\n"],
        $[count mvs; "\n" sv mvs; "  (the originals are back: nothing to move)"],"\n",("\n" sv rms),
        ssr/["\n  uqs data compress --offline --apply --quiesced --yes --hdb HDB_DIR --table TABLE --date DATE --tmp-dir TMP_DIR\n";
            ("TABLE";"DATE";"TMP_DIR";"HDB_DIR");(string t;string d;sw "/" sv -1_"/" vs scratch;sw r)]}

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
    .qetl.io.settle[root;d;t];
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

/ Private: the columns' lengths, once nobody is appending: a native writer's append leaves them uneven while it runs, and
/ a trim then cut the rows it had written so far. Uneven lengths with no marker of ours are read again until a second passes
/ with no change to any file. Only counted: reading a nested column under an append crashes KDB-X (SIGSEGV).
/ @throws error when they are uneven and still changing after ten seconds
/ @private
.qetl.io.still_lengths:{[root;d;t;base;c]
    now:{[base;c;ignored] {[base;c] @[{count get x};hsym `$base,"/",string c;{[e] 0N}]}[base] each c}[base;c];
    n:now[]; until:.z.p+0D00:00:10;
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
