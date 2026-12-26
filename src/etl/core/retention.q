/ retention.q - declared, dry-runnable removal of old data (.qetl.retention, #948).
/ .
/ Until this file, nothing in the tree deleted anything (pipeline-philosophy.md
/ section 7), and removing a partition was an operator's rm. That is fine at
/ this scale and wrong the day it is not: an rm leaves no record, and it
/ leaves etl_coverage claiming data that is gone, so a later backfill SKIPS
/ the window on the strength of a claim nothing backs.
/ .
/ A retention is DECLARED, one per dataset, with an explicit horizon:
/ .
/   .qetl.retention.define[`old_deals;`kind`root`table`dataset`horizon!
/       (`hdb_partitions;`:/data/hdb;`demo_deals;`demo_deals;90D)]
/ .
/ NOTHING IS PRUNED BY DEFAULT. There is no default horizon and no built-in
/ declaration: a dataset is touched only when some declaration names it. The
/ record of what was removed (etl_retention) is not a kind, so no declaration
/ can prune it.
/ .
/ THE RULES, each one a decision rather than a convenience:
/ .
/   1. DRY RUN IS THE DEFAULT. run only removes with opts`apply set; without
/      it, it returns exactly the table an applied run would act on.
/   2. NOTHING COVERAGE STILL CLAIMS IS REMOVED, unless the same run also
/      supersedes the claim (opts`supersede). The check is over the whole
/      plan BEFORE the first removal, so a refusal removes nothing - and
/      again per HDB item as it is reached, since a claim recorded while the
/      run is going counts as much as one the plan saw (#2440). Supersede
/      withdraws the DECLARED DATASET's claims only: claims under the table's own
/      name (another dataset declared) are never withdrawn - the ledger does not
/      say which root they belong to - so with supersede the item is removed, they
/      stay, and a warning names them; without it the run is refused.
/   3. SUPERSEDE FIRST, REMOVE SECOND, per item. An interruption between the
/      two leaves data that nothing claims - an under-claim, which only costs
/      a redundant refill. The other order would leave a claim over nothing,
/      and a backfill would skip the window for good.
/   4. THE RECORD IS WRITTEN AFTER THE REMOVAL, per item. A kill in between
/      loses the record of one item but never claims a removal that did not
/      happen. Coverage was superseded first, and that is itself on the ledger.
/   5. HDB PARTITIONS GO THROUGH THE WRITER'S STAGING (.qetl.io.retire), not a
/      raw delete, so a killed removal is put right by the same recovery that
/      puts right a killed write.
/ .
/ WHAT EACH KIND REMOVES
/ .
/   hdb_partitions  a date's partition of one table, once the whole day lies
/                   before the horizon. Never today or later (the tickerplant's).
/                   The coverage claims over that day are looked up by the
/                   declaration's `dataset`, which is not necessarily the
/                   table's name. A plain HDB only: a segmented root (par.txt)
/                   is refused, because enumerating its dates is not done here.
/   ledger_rows     rows of etl_coverage (only WITHDRAWN ones: a current claim
/                   is never a candidate, whatever its age) or etl_runs
/                   (only runs that have ended) or etl_reactions (only outcomes
/                   whose window has no current claim), older than the horizon. A
/                   pruned run's etl_run_meta rows are removed with it.
/   uptime_sessions sessions of etl_stream_uptime whose last_seen is older than
/                   the horizon, except those this process still beats. After
/                   pruning, .qetl.uptime.gaps reports the pruned span as a
/                   gap, as it would for a job that was never up; ask it only
/                   within the horizon.
/ .
/ A declaration is a call, loaded by whoever deploys it. The tree ships none.

\d .

/ The kinds a declaration may name.
.qetl.retention.kinds:`hdb_partitions`ledger_rows`uptime_sessions

/ The ledgers a ledger_rows declaration may name, and the timestamp column each
/ is aged by. etl_retention is deliberately absent: the record is never pruned.
.qetl.retention.ledger_age:`etl_coverage`etl_runs`etl_reactions!`superseded_at`ended_at`at

/ The record's columns, in order. One constant in one place, like
/ .qetl.coverage.schema.
/ .
/ WHY NO COLUMN FOR A SEGMENT OR A ROOT: one deployment prunes one root. What
/ would overturn that is two HDB roots declared at once; the `target` would
/ then have to carry the root as well.
.qetl.retention.record_schema:`retention_id`name`kind`target`item`range_from`range_to`rows,
    `claims_superseded`removed_at`run_id

/ The declarations, by name, each ENLISTED (#1028): a dictionary of
/ dictionaries collapses into a keyed table on the first insert, after which a
/ declaration with other keys - another kind, or the same keys in another
/ order - is refused with a bare 'mismatch. Read one back with decl_of.
.qetl.retention.decls:(`symbol$())!()

/ The columns of a plan, and of what run returns.
.qetl.retention.plan_cols:`name`kind`target`item`range_from`range_to`rows`claims

/ Private: an empty plan.
/ @private
.qetl.retention.no_plan:{[] ([] name:`symbol$(); kind:`symbol$(); target:`symbol$(); item:`symbol$();
    range_from:`timestamp$(); range_to:`timestamp$(); rows:`long$(); claims:`long$())}

/ ------------------------------------------------------------ DECLARATION

/ Declare a retention.
/ @param name the retention's name; unique
/ @param decl a dict. Always `kind` (one of kinds) and `horizon` (a timespan
/   greater than zero - required, there is no default). By kind: hdb_partitions
/   takes `root` (the HDB, a file symbol), `table` and `dataset` (the name its
/   coverage is recorded under; claims under the table's own name count too), and
/   optionally `no_coverage` (1b: the table has none, so a dataset no worker, plant
/   table or claim names is not a misspelling - otherwise an applied run refuses
/   one, and define only warns); ledger_rows takes `table` (etl_coverage,
/   etl_runs or etl_reactions); uptime_sessions takes nothing more
/ @return the name
/ @throws error naming what is missing, unknown, or a second, different declaration under the name
/ @eg .qetl.retention.define[`old_sessions;`kind`horizon!(`uptime_sessions;30D)]
.qetl.retention.define:{[name;decl]
    if[not -11h=type name; '"retention: a retention's name must be a symbol"];
    if[not 99h=type decl; '"retention: ",string[name]," needs a declaration dict"];
    / The one rule (declared.q): the same declaration again - a reload re-runs its file - passes; another is refused.
    if[name in key .qetl.retention.decls;
        if[decl~first .qetl.retention.decls name; :name];
        '"retention: ",string[name]," is already declared with a different declaration - a name is declared once"];
    .qetl.declared.refuse_unknown["retention: ",string name;"a retention";decl;`kind`horizon`root`table`dataset`no_coverage];
    if[not (`kind in key decl) and `horizon in key decl;
        '"retention: ",string[name]," must name its `kind and its `horizon - there is no default horizon"];
    if[not decl[`kind] in .qetl.retention.kinds;
        '"retention: ",string[name],": kind must be one of ",", " sv string .qetl.retention.kinds];
    h:decl`horizon;
    if[not $[-16h=type h; h>0D; 0b];
        '"retention: ",string[name],": horizon must be a timespan greater than zero"];
    need:`uptime_sessions`ledger_rows`hdb_partitions!(`symbol$();enlist `table;`root`table`dataset);
    if[count miss:need[decl`kind] where not need[decl`kind] in key decl;
        '"retention: ",string[name]," is missing ",", " sv string miss];
    / Nested, not `and`: q evaluates both sides, and a key this kind does not
    / take reads as the null of the declaration's FIRST value - 0Nn when that
    / is the horizon - so `in` a symbol list threw 'type by key order (#1028).
    if[decl[`kind]=`ledger_rows;
        if[not decl[`table] in key .qetl.retention.ledger_age;
            '"retention: ",string[name],": table must be one of ",(", " sv string key .qetl.retention.ledger_age),
             " - the retention record itself is never pruned"]];
    if[decl[`kind]=`hdb_partitions;
        if[not $[-11h=type decl`root; ":"=first string decl`root; 0b];
            '"retention: ",string[name],": root must be a file symbol, e.g. `:/data/hdb"]];
    / only a warning: a retention may be declared before its worker loads, or for a table that has no coverage by design
    if[(decl[`kind]=`hdb_partitions) and not .qetl.retention.covered_name decl;
        .[{.qetl.log.ch.warn[x;y;z]};(`storage;"retention: no worker, plant table or coverage claim is called the dataset - is its name right? An applied run refuses it unless `no_coverage is set";
            `name`dataset!(name;decl`dataset));::]];
    `.qetl.retention.decls set .qetl.retention.decls,enlist[name]!enlist enlist decl;
    name}

/ Private: whether a declaration's dataset can be told from a misspelling of one: it is the table's own name, the
/ declaration says it has no coverage (`no_coverage), or known_dataset.
/ @private
.qetl.retention.covered_name:{[decl]
    $[decl[`dataset]=decl`table; 1b; 1b~$[`no_coverage in key decl; decl`no_coverage; 0b]; 1b; .qetl.retention.known_dataset decl`dataset]}

/ Private: whether a dataset can be told from a misspelling of one: a loaded bounded worker fills it, a plant table
/ is named so, or the persisted ledger holds a claim under it. A misspelt one plans no claims, and an applied
/ run would remove partitions the real dataset still claims.
/ @private
.qetl.retention.known_dataset:{[ds]
    if[not -11h=type ds; :0b];
    if[ds in .qetl.reaction.fillable[]; :1b];
    if[ds in .qetl.plant.names[]; :1b];
    .qetl.coverage.init_ledger[];
    ds in exec dataset from $[()~key hsym `$.qetl.coverage.ledger_path[]; .qetl.coverage.ledger[]; .qetl.coverage.read_disk[]]}

/ The declared retentions' names.
/ @return a symbol list
/ @eg .qetl.retention.declared[]
.qetl.retention.declared:{[] key .qetl.retention.decls}

/ Private: a declaration, or a refusal naming the ones there are.
/ @private
.qetl.retention.decl_of:{[name]
    if[not name in key .qetl.retention.decls;
        '"retention: no retention named ",string[name]," is declared"];
    first .qetl.retention.decls name}

/ ------------------------------------------------------------------ PLAN

/ Private: one plan row.
/ @private
.qetl.retention.candidate:{[name;kind;target;item;from_ts;to_ts;rows;claims]
    enlist `name`kind`target`item`range_from`range_to`rows`claims!
        (name;kind;target;item;from_ts;to_ts;"j"$rows;"j"$claims)}

/ Private: the current coverage claims over [from_ts;to_ts) for a dataset, with
/ the whole range each claims - a claim may reach past [from_ts;to_ts).
/ .
/ Read from the persisted ledger, as claims_recorded reads it, not from this process's
/ copy: a backfill in another process records its claim on disk only, and the
/ in-memory ledger missed it, so its day was retired under a claim left current
/ (#2596). durable_set renames a whole file into place, so no lock is needed.
/ @private
.qetl.retention.claims_over:{[ds;from_ts;to_ts]
    .qetl.coverage.init_ledger[];
    t:$[()~key hsym `$.qetl.coverage.ledger_path[]; .qetl.coverage.ledger[];
        .qetl.coverage.read_disk[]];
    cur:.qetl.coverage.still_current;
    select partition, source_version, range_from, range_to from t
        where dataset=ds, superseded_at=cur, range_from<to_ts, from_ts<range_to}

/ Private: the rows in one partition's table, without mapping the table.
/ @private
.qetl.retention.part_rows:{[root;d;t]
    base:.qetl.io.part_path[root;d;t];
    c:get hsym `$base,"/.d";
    $[count c; count get hsym `$base,"/",string first c; 0]}

/ Private: warn when no date partition of the root holds the table - a misspelt
/ table plans nothing, and an applied run removes nothing, with no word (#3404).
/ @private
.qetl.retention.warn_unheld:{[name;root;tbl;dts]
    if[(count dts) and not any {[root;tbl;d] not ()~key hsym `$.qetl.io.part_path[root;d;tbl]}[root;tbl] each dts;
        .[{.qetl.log.ch.warn[x;y;z]};(`storage;"retention: no partition of the root holds the table - is its name right?";
            `name`root`table!(name;root;tbl));::]];}

/ Private: the instant a partition date begins in the calendar the root is filed by: the stack's own for a scoped root,
/ UTC midnight otherwise (as plant_today decides).
/ @private
.qetl.retention.day_start:{[root;d] $[.qetl.io.is_scoped root; .qetl.io.plant_day_start d; `timestamp$d]}

/ Private: the HDB partitions older than the cutoff.
/ @private
.qetl.retention.plan_hdb:{[name;decl;cutoff]
    .qetl.coverage.attach[];
    root:decl`root;
    tbl:decl`table;
    if[not ()~key hsym `$(1_string root),"/par.txt";
        '"retention: ",string[name],": a segmented HDB (par.txt) is not supported"];
    dirs:key root;
    / a misspelt root planned nothing and an applied run removed nothing, forever, with no word (#3404)
    if[not 11h=type dirs;
        '"retention: ",string[name],": the root ",(1_string root)," is not a directory - check hdb_partitions' root"];
    dts:"D"$string each dirs;
    dts:asc dts where not null dts;
    .qetl.retention.warn_unheld[name;root;tbl;dts];
    / a partition's span is its day in the stack's roll calendar, not its UTC day: the claims over its rows are read over that
    / span, so a roll off UTC midnight cannot remove a partition under a claim the plan never saw (#3537 ETL-1)
    dts:dts where (.qetl.retention.day_start[root] each dts+1)<=cutoff;
    dts:dts where dts<.qetl.io.plant_today root;
    / an empty table beside others is what retire leaves (#2871): nothing to prune -
    / unless every table of the date is empty, which retire now removes whole and
    / an earlier one left behind for good (#3260 COREB-9)
    dts:dts where {[root;tbl;d] p:.qetl.io.part_path[root;d;tbl];
        dd:hsym `$(neg 1+count string tbl)_p;
        $[()~key hsym `$p; 0b; (0<.qetl.retention.part_rows[root;d;tbl]) or (1=count key dd) or .qetl.io.all_empty[root;d;key dd]]}[root;tbl] each dts;
    if[0=count dts; :.qetl.retention.no_plan[]];
    raze {[name;decl;root;tbl;d]
        f:.qetl.retention.day_start[root;d];
        t:.qetl.retention.day_start[root;d+1];
        .qetl.retention.candidate[name;`hdb_partitions;tbl;`$string d;f;t;.qetl.retention.part_rows[root;d;tbl];
            sum count each .qetl.retention.claims_over[;f;t] each .qetl.retention.names_of decl]}[name;decl;root;tbl] each dts}

/ Private: say that claims under the table's own name were left standing over removed days.
/ @private
.qetl.retention.warn_kept_claims:{[name;decl;o]
    .[{.qetl.log.ch.warn[x;y;z]};(`storage;"retention: removed days of the table that etl_coverage still claims under the table's own name - if those claims describe this very root, withdraw them, or a backfill will not refill these days";
        `name`table`days`claims!(name;decl`table;o`item;sum {[t;r] count .qetl.retention.claims_over[t;r`range_from;r`range_to]}[decl`table] each o));::];}

/ Private: the plan items that coverage claims under the table's own name where the declared dataset is another.
/ @private
.qetl.retention.other_claims:{[decl;p]
    if[(decl[`kind]<>`hdb_partitions) or decl[`table]=decl`dataset; :()];
    p where {[t;r] 0<count .qetl.retention.claims_over[t;r`range_from;r`range_to]}[decl`table] each p}

/ Private: the names coverage may hold a declaration's data under: its dataset, and the table's own name - a wrong
/ but real dataset must not hide the table's claims.
/ @private
.qetl.retention.names_of:{[decl] distinct decl[`dataset],decl`table}

/ Private: the ledger rows older than the cutoff, as one plan row.
/ @private
.qetl.retention.plan_ledger:{[name;decl;cutoff]
    tbl:decl`table;
    $[tbl=`etl_coverage;
        [.qetl.coverage.attach[];
         cur:.qetl.coverage.still_current;
         old:select recorded_at from .qetl.coverage.ledger[] where superseded_at<cutoff, superseded_at<cur];
        tbl=`etl_reactions;
        old:select recorded_at:at from .qetl.reaction.unclaimed cutoff;
        [.qetl.run.attach[];
         old:select recorded_at:started_at from .qetl.run.runs[] where ended_at<cutoff]];
    $[0=count old; .qetl.retention.no_plan[]; .qetl.retention.candidate[name;`ledger_rows;tbl;`;min old`recorded_at;cutoff;count old;0]]}

/ Private: the uptime sessions older than the cutoff, as one plan row.
/ @private
.qetl.retention.plan_uptime:{[name;cutoff]
    .qetl.uptime.attach[];
    keep:.qetl.uptime.mine;
    old:select started_at from .qetl.uptime.sessions[] where last_seen<cutoff, not session in keep;
    $[0=count old; .qetl.retention.no_plan[];
        .qetl.retention.candidate[name;`uptime_sessions;`etl_stream_uptime;`;min old`started_at;cutoff;count old;0]]}

/ What a retention would remove as of an instant, and removes nothing.
/ @param name a declared retention
/ @param as_of the instant the horizon is measured back from
/ @return a table of name, kind, target, item, range_from, range_to, rows and
/   claims - how many current coverage claims still overlap the item
/ @throws error when name is not declared, or its HDB cannot be enumerated
/ @eg .qetl.retention.plan[`old_sessions;.z.p]
.qetl.retention.plan:{[name;as_of]
    decl:.qetl.retention.decl_of[name];
    cutoff:as_of-decl`horizon;
    k:decl`kind;
    $[k=`hdb_partitions; .qetl.retention.plan_hdb[name;decl;cutoff];
      k=`ledger_rows; .qetl.retention.plan_ledger[name;decl;cutoff];
      .qetl.retention.plan_uptime[name;cutoff]]}

/ ------------------------------------------------------------------- RUN

/ Private: an option, false when absent.
/ @private
.qetl.retention.flag:{[opts;k] $[k in key opts; opts k; 0b]}

/ Run a retention. A dry run unless opts`apply is true.
/ @param name a declared retention
/ @param as_of the instant the horizon is measured back from
/ @param opts a dict, any keys optional: `apply (remove, rather than report)
/   and `supersede (withdraw the coverage claims over what is removed, rather
/   than refuse; claims under the table's own name, when the declared dataset is
/   another, are NOT withdrawn - the item is removed, they stay, and a warning
/   names them). Both default to false
/ @return the plan - the same table whether it was applied or not
/ @throws error, before removing anything, when an applied run would remove
/   data coverage still claims and opts`supersede is not set
/ @eg .qetl.retention.run[`old_sessions;.z.p;()!()]
.qetl.retention.run:{[name;as_of;opts]
    p:.qetl.retention.plan[name;as_of];
    if[not .qetl.retention.flag[opts;`apply]; :p];
    decl:.qetl.retention.decl_of[name];
    / an applied run that cannot tell its dataset from a misspelling removes nothing (the declaration may predate the worker or the ledger)
    if[(decl[`kind]=`hdb_partitions) and not .qetl.retention.covered_name decl;
        '"retention: ",string[name],": dataset ",string[decl`dataset]," is no dataset this process knows - refusing to remove partitions its claims cannot be checked for; set `no_coverage in the declaration if the table has none"];
    / claims under the table's OWN name, when the declared dataset is another, are never withdrawn: the ledger does not say
    / which root they belong to, and another root's table of that name must not lose them. Refused without supersede;
    / with it the item goes, those claims stay, and the warning says so (supersede withdraws the dataset's claims only)
    if[count o:.qetl.retention.other_claims[decl;p];
        if[not .qetl.retention.flag[opts;`supersede];
            '"retention: ",string[name]," would remove ",string[count o]," item(s) of ",string[decl`table],
             " that etl_coverage claims under the table's own name ",string[decl`table],", not the declared dataset ",
             string[decl`dataset]," - pass `supersede to remove them anyway, leaving those claims as they are"];
        .qetl.retention.warn_kept_claims[name;decl;o]];
    if[(not .qetl.retention.flag[opts;`supersede]) and any p[`claims]>0;
        '"retention: ",string[name]," would remove ",string[sum 0<p`claims],
         " item(s) of ",string[decl`table]," that etl_coverage still claims for ",
         string[decl`dataset],", and the ledger must not claim data that is gone -",
         " pass `supersede to withdraw the claims in the same run"];
    id:.qetl.run.mint[];
    cutoff:as_of-decl`horizon;
    $[decl[`kind]=`hdb_partitions; .qetl.retention.apply_hdb[id;decl;p;.qetl.retention.flag[opts;`supersede]];
      decl[`kind]=`ledger_rows; .qetl.retention.apply_ledger[id;decl;cutoff;p];
      .qetl.retention.apply_uptime[id;cutoff;p]];
    p}

/ Private: the reactions of ds whose ok outcome stands for claim c, as
/ .qetl.reaction.pending judges it: registered, and not owed over c's window.
/ @private
.qetl.retention.reacted:{[ds;c]
    rs:.qetl.reaction.for_dataset[ds];
    if[0=count rs; :`symbol$()];
    owed:.qetl.reaction.pending[ds;c`partition;c`source_version;c`range_from;c`range_to];
    (rs`name) except exec name from owed where range_from=c`range_from, range_to=c`range_to}

/ Private: withdraw the current claims cl over one removed item r, returning how
/ many were superseded.
/ @private
.qetl.retention.withdraw:{[decl;r;cl]
    / which reactions are done over each claim, read before its remainders exist
    done:.qetl.retention.reacted[decl`dataset;] each cl;
    rc:cl where {[ds;c] not .qetl.coverage.outstanding[ds;c`partition;c`source_version]}[decl`dataset] each cl;
    ready:distinct ([] dataset:(count rc)#decl`dataset; partition:rc`partition; source_version:rc`source_version);
    / a claim reaching past the removed day is cut, not dropped: its
    / remainders over days still on disk are staged BEFORE the supersede,
    / so a kill between them over-claims (harmless) rather than reports
    / kept data as a gap (#1544, as retire_fixture_claims does)
    {[ds;r;c]
        if[c[`range_from]<r`range_from; .qetl.coverage.stage_completion[ds;c`partition;c`source_version;c`range_from;r`range_from;0N]];
        if[(r`range_to)<c`range_to; .qetl.coverage.stage_completion[ds;c`partition;c`source_version;r`range_to;c`range_to;0N]]}[decl`dataset;r] each cl;
    n:sum {[ds;r;c] .qetl.coverage.supersede[ds;c`partition;c`source_version;r`range_from;r`range_to]}[decl`dataset;r] each cl;
    / the remainders are recorded now, after their key's readiness watermark, so
    / the days kept would stop being queryable until some worker wrote the key
    / again (#1660). Re-advance the watermark - but only for a key with nothing
    / unreleased before the cut, or this would release data the deployment has not
    / yet made visible.
    if[count ready; .qetl.coverage.mark_ready[ready;.z.p]];
    / a remainder is a new claim no outcome matches, so a reaction that succeeded
    / over its parent read as owed over it, and the next run re-fetched and re-fired
    / it over rows retention never touched (#2437). Its ok outcome is carried over,
    / recorded after the remainder, as readiness is re-advanced above.
    {[ds;r;c;nms]
        rest:$[c[`range_from]<r`range_from; enlist (c`range_from;r`range_from); ()],
            $[(r`range_to)<c`range_to; enlist (r`range_to;c`range_to); ()];
        {[ds;c;nms;w]
            item:`dataset`partition`source_version`range_from`range_to`depth!(ds;c`partition;c`source_version;w 0;w 1;0);
            .qetl.reaction.record[item;;`ok;"retention: carried over from the window it was cut from"] each nms}[ds;c;nms] each rest}[decl`dataset;r]'[cl;done];
    n}

/ The current claims whose rows may lie in one date partition: those whose publish reported writing it (touched, #2549), and those
/ that reported nothing and whose window could be of that day in some stack's calendar - a day begins less than one day before its
/ UTC midnight and ends less than two after. What a writer that replaces the partition whole (`uqs data replay`) must withdraw, or
/ the ledger goes on claiming rows that are gone and no backfill puts them back. A claim of the same key that overlaps one of them
/ is among them: left standing, it would still cover the other's rows.
/ .
/ No calendar is asked for. The reader may not have the one the rows were filed by - an attached stack's roll, or this one's on a day
/ its clock changed - and `touched` is the answer that calendar gave when they were written.
/ @param ds the datasets, which are the tables' names
/ @param d the partition date, or several that go together
/ @return table dataset, partition, source_version, range_from, range_to, run_id, touched (empty: the publish reported no dates)
/ @eg count .qetl.retention.claims_on[enlist `no_such_dataset;2026.09.12]  ->  0
.qetl.retention.claims_on:{[ds;d]
    cur:.qetl.coverage.still_current;
    led:select from .qetl.coverage.read_disk[] where dataset in ds;
    c:select from led where superseded_at=cur;
    hit:.qetl.retention.holding[c;select recorded_at,run_id from led where superseded_at<>cur;d];
    .qetl.retention.claim_cols#select from c where hit}

/ Private: what identifies a claim, and the partitions it says it wrote.
/ @private
.qetl.retention.claim_cols:`dataset`partition`source_version`range_from`range_to`run_id`touched

/ Private: whether each of the claims c may hold a row of one of the partitions d (claims_on says when). One pass over the claims
/ however many there are: a ledger of a few years by the hour holds tens of thousands.
/ @param c rows of the ledger
/ @param gone recorded_at and run_id of the withdrawn rows a remainder may have been cut from
/ @private
.qetl.retention.holding:{[c;gone;d]
    if[0=count c; :`boolean$()];
    d:asc distinct (),d;
    / a window that published nothing lost nothing: known only of a claim no cut has made (reconcile's rule for a remainder)
    empty:(0=c`rows_published) and not (`recorded_at`run_id#c) in gone;
    told:empty or 0<count each c`touched;
    wrote:{[d;w] any (`date$w) in d}[d] each c`touched;
    / some day d has range_from<d+2 and range_to>d-1
    near:(((`timestamp$d)-1D) binr c`range_to)>1+((`timestamp$d)+2D) bin c`range_from;
    hit:wrote or near and not told;
    / and every claim that overlaps one of them, directly or through another: a run of overlapping windows goes together
    i:iasc `dataset`partition`source_version`range_from#c;
    s:c i;
    k:sums differ `dataset`partition`source_version#s;
    m:exec m from update m:prev maxs range_to by k from ([] k; range_to:s`range_to);
    g:sums (null m) or s[`range_from]>=m;
    out:(count c)#0b;
    out[i]:g in distinct g where hit i;
    out}

/ Withdraw claims_on's claims, each whole: which of its rows were in the partition is not known, and one withdrawn too much only
/ costs a repeated refill. All of them under one lock and in one write, at one instant, which tells them later from what others
/ withdraw (withdrawn_on, put_back).
/ @param ds the datasets, which are the tables' names
/ @param d the partition date, or several
/ @param at the instant to withdraw them at: now, and no other withdrawal's
/ @return the number of claims withdrawn
/ @eg .qetl.retention.withdraw_on[enlist `no_such_dataset;2026.09.12;.z.p]  ->  0
.qetl.retention.withdraw_on:{[ds;d;at]
    .qetl.coverage.attach[];
    .qetl.coverage.with_lock[{[ds;d;at]
        .qetl.coverage.reload[];
        led:.qetl.coverage.ledger[]; cur:.qetl.coverage.still_current;
        idx:exec i from led where superseded_at=cur, dataset in ds;
        idx:idx where .qetl.retention.holding[led idx;select recorded_at,run_id from led where dataset in ds, superseded_at<>cur;d];
        if[count idx;
            `etl_coverage set update superseded_at:at from led where i in idx;
            .qetl.coverage.persist[]];
        count idx};(ds;d;at)]}

/ The claims withdraw_on withdrew at an instant that may hold a row of one of some partitions.
/ @param ds the datasets
/ @param d the partition date, or several, or none
/ @param at the instant it was given
/ @return a table as claims_on's
/ @eg count .qetl.retention.withdrawn_on[enlist `no_such_dataset;2026.09.12;.z.p]  ->  0
.qetl.retention.withdrawn_on:{[ds;d;at]
    led:select from .qetl.coverage.read_disk[] where dataset in ds;
    c:select from led where superseded_at=at;
    hit:.qetl.retention.holding[c;select recorded_at,run_id from led where not superseded_at in (at;.qetl.coverage.still_current);d];
    .qetl.retention.claim_cols#select from c where hit}

/ Claim again what withdraw_on withdrew, but for the partitions that did go.
/ .
/ Those claims alone: a run files and withdraws coverage under the ledger's lock, not the HDB root's, so others may have been
/ withdrawn meanwhile. And not one whose window another claim was filed over since: that run may have overwritten the rows, and
/ would have withdrawn this claim had it been current. Left withdrawn it under-claims, the safe direction.
/ @param ds the datasets, whose rows of the partitions d are gone
/ @param d the partition date, or several, or none: `date$()
/ @param at the instant withdraw_on was given
/ @return those that stay withdrawn, as claims_on's table, with `went`: whether for d, not for a claim filed since
/ @eg count .qetl.retention.put_back[enlist `no_such_dataset;`date$();.z.p]  ->  0
.qetl.retention.put_back:{[ds;d;at]
    .qetl.coverage.attach[];
    .qetl.coverage.with_lock[{[ds;d;at]
        .qetl.coverage.reload[];
        led:.qetl.coverage.ledger[]; cur:.qetl.coverage.still_current;
        idx:exec i from led where superseded_at=at, dataset in ds;
        c:led idx;
        gone:.qetl.retention.holding[c;select recorded_at,run_id from led where dataset in ds, not superseded_at in (at;cur);d];
        since:select from led where superseded_at=cur, recorded_at>=at, dataset in ds;
        filed:(count c)#0b;
        if[count since;
            filed:any {[c;n] (c[`dataset]=n`dataset) and (c[`partition]=n`partition) and (c[`range_from]<n`range_to) and c[`range_to]>n`range_from}[c] each since];
        stay:gone or filed;
        if[count back:idx where not stay;
            `etl_coverage set update superseded_at:cur from led where i in back;
            .qetl.coverage.persist[]];
        c:update went:gone from .qetl.retention.claim_cols#c;
        select from c where stay};(ds;d;at)]}

/ Private: remove the HDB partitions, one at a time: supersede, remove, record.
/ .
/ The claims over each item are read again when it is reached, not taken from
/ the plan: a refill recorded since the plan was read is claimed now, and
/ removing under it would leave a claim over nothing (#2440). Without sup such
/ a claim stops the run before that item. One recorded between that re-read
/ and the retire is withdrawn after it - an under-claim, the safe direction;
/ holding the coverage lock across a multi-second retire would time writers out.
/ @private
.qetl.retention.apply_hdb:{[id;decl;p;sup]
    {[id;decl;sup;r]
        cl:.qetl.retention.claims_over[decl`dataset;r`range_from;r`range_to];
        / a claim under the table's own name that appeared since the plan was read: never withdrawn here (run says why)
        if[(not sup) and count .qetl.retention.other_claims[decl;enlist r];
            '"retention: ",string[r`name]," stopped before removing ",string[r`item]," of ",string[decl`table],
             ": etl_coverage has claimed it under the table's own name since the plan was read"];
        if[(0<count cl) and not sup;
            '"retention: ",string[r`name]," stopped before removing ",string[r`item]," of ",string[decl`table],
             ": etl_coverage has claimed it for ",string[decl`dataset]," since the plan was read -",
             " pass `supersede to withdraw the claims in the same run"];
        n:$[count cl; .qetl.retention.withdraw[decl;r;cl]; 0];
        / under the root's write lock, as every writer is (#1083, #2302): unlocked, this could
        / remove a partition mid-write and share a writer's staging path for the swap
        .qetl.io.locked[decl`root;.qetl.io.retire;(decl`root;"D"$string r`item;r`target)];
        late:.qetl.retention.claims_over[decl`dataset;r`range_from;r`range_to];
        if[count late; n+:.qetl.retention.withdraw[decl;r;late]];
        .qetl.retention.record[id;enlist r;n]}[id;decl;sup] each p;
    }

/ Private: remove the old ledger rows under that ledger's own lock.
/ @private
.qetl.retention.apply_ledger:{[id;decl;cutoff;p]
    if[0=count p; :()];
    n:$[decl[`table]=`etl_coverage;
        .qetl.coverage.with_lock[{[cutoff]
            .qetl.coverage.reload[];
            cur:.qetl.coverage.still_current;
            before:count .qetl.coverage.ledger[];
            `etl_coverage set delete from .qetl.coverage.ledger[] where superseded_at<cutoff, superseded_at<cur;
            .qetl.coverage.persist[];
            before-count .qetl.coverage.ledger[]};enlist cutoff];
        decl[`table]=`etl_reactions; .qetl.reaction.prune_outcomes cutoff;
        .qetl.run.under_lock[{[cutoff]
            .qetl.run.reload[];
            before:count .qetl.run.runs[];
            gone:exec run_id from .qetl.run.runs[] where ended_at<cutoff;
            `etl_runs set delete from .qetl.run.runs[] where ended_at<cutoff;
            / a pruned run's facts go with it: etl_run_meta is keyed by run_id
            / and had no retention of its own, so it grew without bound (#3150)
            .qetl.run.init_meta[];
            `etl_run_meta set delete from .qetl.run.meta_table[] where run_id in gone;
            / the facts first: `gone` is read from etl_runs, so a stop after the runs were written
            / and before their facts left those facts with no run to prune them by, forever
            .qetl.run.persist_meta[];
            .qetl.run.persist[];
            before-count .qetl.run.runs[]};enlist cutoff]];
    .qetl.retention.record[id;update rows:n from p;0]}

/ Private: remove the old uptime sessions under their lock.
/ @private
.qetl.retention.apply_uptime:{[id;cutoff;p]
    if[0=count p; :()];
    n:.qetl.uptime.update_shared[{[cutoff;keep]
        before:count .qetl.uptime.sessions[];
        `etl_stream_uptime set delete from .qetl.uptime.sessions[] where last_seen<cutoff, not session in keep;
        before-count .qetl.uptime.sessions[]};(cutoff;.qetl.uptime.mine)];
    .qetl.retention.record[id;update rows:n from p;0]}

/ ---------------------------------------------------------------- RECORD

/ Private: where the record lives, beside the other ledgers.
/ @private
.qetl.retention.record_path:{[] (.qetl.job.bounded.state.lock_dir[]),"/etl_retention"}

/ Private: create the record if absent.
/ @private
.qetl.retention.init_record:{[]
    if[not `etl_retention in tables `.;
        `etl_retention set ([] retention_id:0#0Ng; name:`symbol$(); kind:`symbol$();
            target:`symbol$(); item:`symbol$(); range_from:`timestamp$();
            range_to:`timestamp$(); rows:`long$(); claims_superseded:`long$();
            removed_at:`timestamp$(); run_id:0#0Ng)];
    `etl_retention}

/ Private: append plan rows to the record, durably, under the record's lock.
/ @private
.qetl.retention.record:{[id;p;superseded]
    .qetl.retention.init_record[];
    now:.z.p;
    run:.qetl.coverage.current_run[];
    rows:update retention_id:id, claims_superseded:"j"$superseded, removed_at:now, run_id:run from p;
    .qetl.job.bounded.state.with_file_lock[`etl_retention;
        {[rows]
            if[not ()~key hsym `$.qetl.retention.record_path[]; `etl_retention set .qetl.job.bounded.state.durable_get .qetl.retention.record_path[]];
            `etl_retention insert .qetl.retention.record_schema#rows;
            .qetl.job.bounded.state.durable_set[.qetl.retention.record_path[];value `etl_retention]};enlist rows];
    count rows}

/ Everything retention has removed, from every process that has written to
/ this status directory. Never pruned by any declaration.
/ @return the record, in the order it was written
/ @eg .qetl.retention.history[]
.qetl.retention.history:{[]
    .qetl.retention.init_record[];
    if[not ()~key hsym `$.qetl.retention.record_path[]; `etl_retention set .qetl.job.bounded.state.durable_get .qetl.retention.record_path[]];
    value `etl_retention}

\d .
