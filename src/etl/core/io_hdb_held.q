/ io_hdb_held.q - what an HDB still holds of what was written to it (.qetl.io): asked by a remote receiver before it answers
/ a re-sent batch `duplicate, and by a run before it trusts its ledger's claims.

\d .

/ Private: how much of `batch` its destination holds, on each date its rows fall on: `all, `part or `none of the rows there.
/ What a remote receiver asks before it answers a re-sent batch `duplicate (#2845). Told by the batch's OWN rows, never by the
/ partition being there: a day that was removed and refilled window by window exists again from its first window on, and every
/ later window was then answered `duplicate and never written.
/ .
/ A row is there when its key is (opts`row_key), whatever its other columns say: a later batch may have corrected them. A
/ batch written without a key is told by its times. An EMPTY table holds none (#3260 COREB-2): retire leaves one behind on a
/ date that holds other tables, and .Q.chk fills one in.
/ shortcut: a keyless batch whose times another batch also has reads as there; a row count per batch would tell.
/ @return one symbol per distinct date of the batch
/ @private
.qetl.io.holds_hdb:{[root;partition_column;target;batch;opts]
    tc:$[.qetl.plant.time_column in cols batch; .qetl.plant.time_column; partition_column];
    k:$[`row_key in key opts; (),opts`row_key; `symbol$()];
    k:$[(count k) and all (not null k) and k in cols batch; k; enlist tc];
    / stored under `time, whatever column the batch was partitioned by
    want:$[k~enlist tc; flip (enlist .qetl.plant.time_column)!enlist batch tc; k#batch];
    days:.qetl.io.days_of[root;batch tc];
    {[root;target;want;days;d]
        if[0=.qetl.io.part_rows[root;d;target]; :`none];
        part:hsym `$.qetl.io.part_path[root;d;target],"/";
        .qetl.io.with_domains[root;enlist part;.qetl.io.held_of;(.qetl.io.part_path[root;d;target];distinct want where days=d)]
        }[root;target;want;days] each distinct days}

/ Private: holds_hdb for one date's table: the first column read whole, each other only at the rows that match so far, so a
/ large day costs one column.
/ @private
.qetl.io.held_of:{[base;want]
    k:cols want;
    if[not all k in get hsym `$base,"/.d"; :`none];
    col:{[base;c] get hsym `$base,"/",string c}[base];
    i:{[col;want;i;c] x:col c; $[(::)~i; where x in want c; i where x[i] in want c]}[col;want]/[(::);k];
    have:flip k!{[col;i;c] x:col[c] i; $[(abs type x) within 20 76h; value x; x]}[col;i] each k;
    n:sum want in have;
    $[n=count want; `all; n=0; `none; `part]}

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
/ @return holds_hdb's answers
/ @private
.qetl.io.holds_restored:{[root;partition_column;target;batch;opts]
    h:.qetl.io.holds_hdb[root;partition_column;target;batch;opts];
    / an open stream of this process owns the table's staging, and put its own date right when it opened
    if[(all h=`all) or .qetl.io.stream_covers[root;`$string[target],"/*"]; :h];
    .qetl.io.claimed[root;`$string[target],"/*";{[root;partition_column;target;batch;opts]
        tc:$[.qetl.plant.time_column in cols batch; .qetl.plant.time_column; partition_column];
        ds:distinct .qetl.io.days_of[root;batch tc];
        {[root;target;d]
            rewriting:not ()~key hsym `$.qetl.io.staged[root;`new;d;target];
            .qetl.io.restore_retired_day[root;target;d];
            if[rewriting and not .qetl.io.is_finished[root;d;target]; `.qetl.io.touched upsert (root;d;target)]}[root;target] each ds where .qetl.io.parked[root;;target] each ds;
        .qetl.io.holds_hdb[root;partition_column;target;batch;opts]};(root;partition_column;target;batch;opts)]}

/ Refuse a run into an HDB root that holds no date at all while its own ledger says rows were written there: its volume is not
/ mounted, and the run would make a new HDB in the empty mount point and claim its days - gone, claims and all, from every
/ later plan once the volume is back. The ledger is the status directory's, which belongs to one destination (#2844). Only
/ claims that name the dates they wrote count: a store with no date partitions names none. Claims are withdrawn with the rows
/ by `uqs clean`, a replay and retention, so none of those leaves a root this refuses.
/ .
/ A root with any date in it is taken as mounted: a site's own cleanup may have removed every claimed day of a stack.
/ @param root the HDB root, a file symbol
/ @return the root
/ @throws error, writing nothing, naming both ways out
/ @eg .qetl.io.require_mounted `:/tmp  ->  `:/tmp
.qetl.io.require_mounted:{[root]
    if[any (string (),key root) like "[0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9]"; :root];
    led:.qetl.io.read_ledger[];
    if[0b~led; :root];
    days:asc distinct raze exec touched from led where superseded_at=.qetl.coverage.still_current, rows_published>0;
    if[0=count days; :root];
    .qetl.job.bounded.state.refuse "hdb: the root holds no date, but its ledger claims rows in ",string[count days],". Volume not mounted? Mount it. Emptied on purpose?",
        " Move etl_coverage* out of the status directory (`uqs clean` does it itself): ",(1_string root),", ",string[first days]," to ",string[last days],", ledger in ",.qetl.status.status_dir[]}

/ The dates whose rows a range's claims stand for that the HDB no longer holds a row of: removed by a restore, by hand or by a
/ site's own cleanup, under claims nobody withdrew. A run over the range plans nothing for them.
/ @param root the HDB root, a file symbol
/ @param target the table
/ @param claimed the dataset, partition and source_version, a list
/ @param range_from the range's start
/ @param range_to its exclusive end
/ @return the dates, ascending; empty when every claimed date holds rows
.qetl.io.lost_dates:{[root;target;claimed;range_from;range_to]
    c:.qetl.coverage.claims_recorded . claimed,.z.p;
    days:asc distinct `date$raze c[`touched] where (c[`rows_published]>0) and (c[`range_from]<range_to) and c[`range_to]>range_from;
    days where 0={[root;t;d] .qetl.io.part_rows[root;d;t]}[root;target] each days}

\d .
