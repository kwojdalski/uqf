/ io_hdb_date.q - what the HDB writer does to one date of a table: its first write, an append beside another process's, the
/ attribute that comes off before it, and the sort that finishes it.
/ .
/ io_hdb.q decides what a write puts in each date; io_hdb_staging.q how a date's directory is replaced (A WRITER THAT TAKES
/ NO CLAIM, there). Split out of both at their line budget. A tool that only stages and swaps (scripts/hdb) loads neither
/ this file nor what it calls. Every name is called at run time, so where it is loaded after io_hdb.q is free.

\d .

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

/ Private: which of the places our rows can be read at in each column they are at, null where that cannot be told. Values
/ repeat - a sym, a side - so a column may offer several. Any will do when the other rows come out the same; else the
/ columns before and after decide, when they agree: both writers go through the columns in one order.
/ @param colvals the columns
/ @param ats the places each offers
/ @param n how many rows are ours
/ @return one place per column
/ @private
.qetl.io.placed:{[colvals;ats;n]
    at:{[n;v;ks] $[0=count ks; 0N; 1=count distinct {[n;v;k] v (til count v) except k+til n}[n;v] each ks; first ks; 0N]}[n]'[colvals;ats];
    known:where not null at;
    {[at;known;ats;i]
        if[not null at i; :at i];
        near:at (last known where known<i;first known where known>i);
        $[(not any null near) and (near[0]=near 1) and near[0] in ats i; near 0; 0N]}[at;known;ats] each til count at}

/ Private: put an append of ours that crossed another process's right: our rows are where they were meant to be - after the
/ `pre` rows the date held - in every column, or they are taken out of each and put last, in a rewrite. Each column keeps
/ the other process's rows in the order it wrote them, so they line up again once ours are out of the way.
/ @param pre the rows the date held before our append
/ @param rows ours, as they were appended
/ .
/ It throws nothing: the rows are in, and a caller told otherwise would append them again. What cannot be put right -
/ the other process never pauses, or a crossed nested column, which cannot be untangled - is an ERROR naming the date.
/ @return 1b when there was something to put right
/ @private
.qetl.io.realign:{[root;d;t;pre;rows]
    base:.qetl.io.part_path[root;d;t];
    same:{[at;v;w] w~{x til count x} v at+til count w};
    if[all {[same;base;pre;rows;c] same[pre;get hsym `$base,"/",string c;rows c]}[same;base;pre;rows] each cols rows; :0b];
    done:@[{[a] `swapped~.qetl.io.undisturbed . a};(root;d;t;{[same;pre;rows;root;d;t]
        base:.qetl.io.stage_copy[root;d;t];
        fs:hsym `$(base,"/"),/:string cols rows;
        / where each column can be read as holding ours
        have:{x til count x} each get each fs;
        ats:{[same;pre;v;w] k where same[;v;w] each k:pre+til 1+0|(count[v]-count w)-pre}[same;pre]'[have;value flip rows];
        at:.qetl.io.placed[have;ats;count rows];
        if[any null at; '"cannot be put right"];
        {[f;v;at;w] f set (v (til count v) except at+til count w),w}'[fs;have;at;value flip rows];
        1b}[same;pre;rows]);{[e] 0b}];
    $[done; .qetl.log.ch.warn[`storage;"another process appended to a partition during our append: the rows were lined up again";`table`date`rows!(t;d;count rows)];
      .qetl.log.ch.err[`storage;"another process appended to a partition during our append, and the columns of its rows and ours are CROSSED: every value is there, but some rows mix the two - stop that process and rewrite the date";`table`date`rows`from_row!(t;d;count rows;pre)]];
    1b}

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
        r:.qetl.io.swap_step ("over";w,"/",string c;live;was);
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

\d .
