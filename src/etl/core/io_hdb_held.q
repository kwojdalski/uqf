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

/ Private: the dates a root has a directory for, ascending.
/ @private
.qetl.io.root_dates:{[root] n:string (),key root; asc "D"$n where n like "[0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9]"}

/ Refuse a run into an HDB root that holds no date at all while the ledger claims, WITH ROWS, windows of the very run: its volume
/ is not mounted, and the run would make a new HDB in the empty mount point and claim more days - gone, claims and all, from
/ every later plan once the volume is back. `uqs clean`, a replay and retention withdraw claims with their rows.
/ .
/ By the run's own dataset, partition, release and range only: one status directory may keep the ledger of several HDBs, which
/ does not say whose a claim is, and a new HDB there has none of the others' days. Claims of the same key over OTHER ranges are
/ warned of, not refused, for the same reason.
/ shortcut: a run over days never claimed, its volume away, is only warned; the HDB's root in each claim would tell.
/ .
/ A root with any date in it is taken as mounted: a site's own cleanup may have removed every claimed day of a stack.
/ @param root the HDB root, a file symbol
/ @param claimed the dataset, partition and source_version, a list
/ @param range_from the run's start
/ @param range_to its exclusive end
/ @return the root
/ @throws error, writing nothing, naming both ways out
/ @eg .qetl.io.require_mounted[`:/tmp;(`no_such;`;`v1);2026.09.11D;2026.09.12D]  ->  `:/tmp
.qetl.io.require_mounted:{[root;claimed;range_from;range_to]
    if[count .qetl.io.root_dates root; :root];
    c:.qetl.coverage.claims_recorded . claimed,.qetl.coverage.plan_as_of[];
    c:c where c[`rows_published]>0;
    if[0=count c; :root];
    what:string[first claimed]," (",string[last claimed],")";
    n:sum (c[`range_from]<range_to) and c[`range_to]>range_from;
    if[0=n;
        .[{.qetl.log.ch.warn[x;y;z]};(`storage;"the HDB holds no date and will be made anew, while the ledger claims rows of this dataset over other ranges - if its volume is not mounted, stop the run";
            `root`dataset`claims`status_dir!(root;`$what;count c;.qetl.status.status_dir[]));::];
        :root];
    .qetl.job.bounded.state.refuse "hdb: the root holds no date, but the ledger claims ",string[n]," window(s) of ",what," with rows in this range. Volume not mounted? Mount it. ",
        "A new or emptied HDB? Give it a status directory of its own (UQF_STATUS_DIR) or another -version: ",(1_string root),", ledger in ",.qetl.status.status_dir[]}

/ The dates of a range whose rows its claims stand for and the HDB no longer has the table on: removed by a restore, by hand or
/ by a site's own cleanup, under claims nobody withdrew. A run over the range plans nothing for them.
/ .
/ Only dates inside the range, of those the claims wrote. An EMPTY table is not a removed one: a `replace leaves it on a day its
/ source has emptied - logged, since `uqs data check --apply` writes the same into a day that was lost. Nor is a date before the
/ HDB's first: retention took it, on purpose - logged too.
/ @param root the HDB root, a file symbol
/ @param target the table
/ @param claimed the dataset, partition and source_version, a list
/ @param range_from the range's start
/ @param range_to its exclusive end
/ @return the dates, ascending; empty when none is lost
.qetl.io.lost_dates:{[root;target;claimed;range_from;range_to]
    c:.qetl.coverage.claims_recorded . claimed,.z.p;
    days:asc distinct `date$raze c[`touched] where (c[`rows_published]>0) and (c[`range_from]<range_to) and c[`range_to]>range_from;
    days:days where days within .qetl.io.days_of[root;(range_from;range_to-1)];
    say:{[target;msg;days] if[count days; .[{.qetl.log.ch.warn[x;y;z]};(`storage;msg;`table`dates`first_date!(target;count days;first days));::]]}[target];
    old:days where days<first .qetl.io.root_dates root;
    say["covered dates are older than the HDB's first and hold no row: taken as removed by its retention - a later --from leaves them out";old];
    days:days except old;
    there:{[root;t;d] not ()~key hsym `$.qetl.io.part_path[root;d;t],"/.d"}[root;target] each days;
    say["covered dates hold an empty table: their source was emptied, or the table was filled in after its rows were lost";
        (days where there) where 0={[root;t;d] .qetl.io.part_rows[root;d;t]}[root;target] each days where there];
    days where not there}

\d .
