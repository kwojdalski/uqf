/ materialisation_versions.q - a window one source_version overwrote is no
/ longer another version's (.qetl.coverage, #2846). Part of the ledger in
/ materialisation.q, loaded after it; it is split out only for that file's
/ line budget.
/ .
/ The ledger keeps claims per source_version, but a destination written under
/ upsert or replace holds ONE copy of a window: the rows of the last version
/ written. When v2 overwrote a window v1 had claimed, v1's claim stayed
/ current and said the destination held v1's rows, which it no longer did: a
/ re-run at v1 - rolling back a bad release - was idle and left v2's rows,
/ and require_covered at v1 admitted a consumer that then read v2's. The
/ header's rule 2, coverage under one release says nothing about another, is
/ what that broke: v1's claim was answering for v2's data.
/ .
/ So such a publish withdraws every OTHER version's current claim that
/ overlaps its window, before it records its own. A claim reaching past the
/ window is CUT, not withdrawn whole: the days the publish never touched still
/ hold that version's rows, so its claim over them is re-recorded beside the
/ withdrawal, in the same ledger write (#3150). Withdrawing it whole made a
/ 1-day v2 publish erase a week of v1's coverage - and retention and
/ retire_fixture_claims already cut, so this was the one withdrawer that did
/ not. Withdrawn first and recorded second, so an interruption between the
/ two leaves an under-claim, never an over-claim. append, ignore and fail
/ leave what other versions wrote in place, so their claims stand.
/ .
/ A remainder keeps its parent's recorded_at and run_id - it was believed
/ from then, so every earlier as-of reads as it did and the key's readiness
/ watermark still admits it - with rows_published NULL (0N), as retention's
/ remainders, since how many of the parent's rows it holds is not known: a 0 is a window
/ that really published nothing, and the two must not read alike. A remainder an older
/ process wrote carries 0 and a superseded parent of the same recorded_at and run_id. A
/ reaction that succeeded over the parent is not carried over: a run at that
/ version re-fires it over the remainder, more work but no wrong claim.

\d .

/ Withdraw the current claims other source_versions hold over [from_ts;to_ts)
/ for one dataset and partition: what a publish that overwrote the window
/ does before it records its own claim.
/ @param ds the dataset
/ @param part the partition, or ` for an unpartitioned dataset
/ @param version the version that overwrote the window, whose claims stay
/ @param from_ts inclusive lower bound
/ @param to_ts exclusive upper bound
/ @return the number of claims withdrawn
/ @throws error when version is null, or the interval is not a proper half-open range
/ @eg .qetl.coverage.withdraw_other_versions[`no_such_dataset;`;`v2;2026.09.12D00:00;2026.09.13D00:00]  ->  0
.qetl.coverage.withdraw_other_versions:{[ds;part;version;from_ts;to_ts]
    .qetl.coverage.withdraw_versions[ds;part;enlist version;from_ts;to_ts]}

/ withdraw_other_versions, keeping the claims of more than one version: the first of `keep` is the one overwriting.
/ @param ds the dataset
/ @param part the partition, or ` for an unpartitioned dataset
/ @param keep the versions whose claims stay, the overwriting one first
/ @param from_ts inclusive lower bound
/ @param to_ts exclusive upper bound
/ @return the number of claims withdrawn
/ @throws error when a kept version is null, or the interval is not a proper half-open range
/ @eg .qetl.coverage.withdraw_versions[`no_such_dataset;`;`v2`v3;2026.09.12D00:00;2026.09.13D00:00]  ->  0
.qetl.coverage.withdraw_versions:{[ds;part;keep;from_ts;to_ts]
    if[any null keep;
        '"stage_completion: source_version must be set - coverage under one source release says nothing about another"];
    .qetl.coverage.require_interval[from_ts;to_ts];
    .qetl.coverage.init_ledger[];
    n:.qetl.coverage.with_lock[{[ds;part;keep;from_ts;to_ts]
        .qetl.coverage.reload[];
        / a local copy of still_current: see supersede_locked
        cur:.qetl.coverage.still_current;
        hit:select from .qetl.coverage.ledger[]
            where dataset=ds, partition=part, not source_version in keep,
                  superseded_at=cur, range_from<to_ts, from_ts<range_to;
        rest:raze .qetl.coverage.remainders[from_ts;to_ts] each hit;
        n:sum "j"$.qetl.coverage.supersede_locked[ds;part;;from_ts;to_ts] each distinct hit`source_version;
        if[count rest; `etl_coverage upsert rest];
        if[n>0; .qetl.coverage.persist[]];
        n};
        (ds;part;keep;from_ts;to_ts)];
    if[n>0;
        .[{.qetl.log.ch.info[x;y;z]};(`coverage;"withdrew other source versions' claims over a window this one overwrote";
            `dataset`partition`source_version`range_from`range_to`withdrawn!(ds;part;first keep;from_ts;to_ts;n));::]];
    n}

/ Private: what is left of claim `c` outside [from_ts;to_ts) - none, one or
/ two claims - each current, with no rows counted and only the touched dates
/ inside it.
/ @private
.qetl.coverage.remainders:{[from_ts;to_ts;c]
    w:$[c[`range_from]<from_ts; enlist (c`range_from;from_ts); ()],$[to_ts<c`range_to; enlist (to_ts;c`range_to); ()];
    / touched dates are plant days (#2549): the remainder keeps those its window lies in, cut at the plant's day, not UTC midnight
    {[c;w] d:`date$c`touched; in_w:(.qetl.io.scoped_day_of w 0)<=d;
        c,`range_from`range_to`rows_published`touched!(w 0;w 1;0Nj;d where in_w and d<=.qetl.io.scoped_day_of w[1]-1)}[c] each w}

/ stage_written for a window whose publish OVERWROTE it (upsert, replace):
/ the other versions' claims over it are withdrawn first.
/ @param dataset the dataset completed
/ @param partition the slice of the dataset, or `
/ @param source_version the immutable source-release label
/ @param range_from window start
/ @param range_to window end, exclusive
/ @param rows_published how many rows the window published
/ @param touched the dates the publish wrote; empty when none were reported
/ @return the number of rows now in the ledger
/ @throws as stage_written
/ @eg .qetl.coverage.stage_overwriting[`markouts;`;`v2;2026.09.13D00:00;2026.09.14D00:00;9;enlist 2026.09.13]
.qetl.coverage.stage_overwriting:{[dataset;partition;source_version;range_from;range_to;rows_published;touched]
    .qetl.coverage.withdraw_other_versions[dataset;partition;source_version;range_from;range_to];
    .qetl.coverage.stage_written[dataset;partition;source_version;range_from;range_to;rows_published;touched]}

/ Private: reconcile one date against the current coverage claims.
/ A claim that reported the dates its publish wrote (touched, #2549) counts
/ towards a date when it wrote that date alone - its rows can lie past its
/ window (output_reach) or in a plant day off UTC midnight. One that reported
/ none counts when its window lies wholly inside the UTC day. A claim that
/ wrote several dates, or whose window crosses midnight, cannot be split, so
/ its rows cannot be attributed; nor can a remainder's (what is left of
/ a claim an overwrite or retention cut), whose share of its parent's rows is
/ not known. A real write of no rows is a known zero, and counts.
/ @private
.qetl.coverage.reconcile_date:{[claims;observed;day]
    / the plant's day, which a stack off UTC midnight starts elsewhere
    start:.qetl.io.plant_day_start day;
    end:.qetl.io.plant_day_start day+1;
    t:{`date$x} each claims`touched;
    told:0<count each t;
    window:(claims[`range_from]>=start) and claims[`range_to]<=end;
    meets:(claims[`range_from]<end) and claims[`range_to]>start;
    mine:(told and all each t=day) or (not told) and window;
    crossing:(told and (day in) each t) or (not told) and meets;
    unknown:mine and claims`remainder;
    inside:`range_from xasc claims where mine;
    overlapping:any (1_inside`range_from)<-1_maxs inside`range_to;
    published:`long$sum inside`rows_published;
    seen:0^observed day;
    status:$[(any crossing>mine) or (any unknown) or overlapping;`ambiguous;
        0=count inside;`unrecorded;
        seen=published;`match;
        `mismatch];
    `date`observed`published`windows`fully_covered`status!
        (day;seen;published;count inside;
         0=count .qetl.coverage.gaps[start;end;select range_from,range_to from claims];
         status)};

/ Compare observed row counts with the rows the ETL coverage ledger says it published.
/ Read-only: neither the metatable nor the ledger is changed. Only current
/ claims count; superseded ones are ignored. Meaningful only when bounded
/ workers are the dataset's sole writer: rows that arrive another way (a live
/ feed, a manual load) show up as a mismatch, which is the point.
/ Status per date:
/   match       observed rows equal the rows the date's windows published
/   mismatch    they differ - rows lost, duplicated, or written outside the ledger
/   unrecorded  no window claims this date; there is nothing to compare against
/   ambiguous   a window crosses midnight or wrote several dates, a remainder's
/               share of its parent's rows is not known, or two current windows
/               overlap, so the published total for the date cannot be stated
/ A claim that reported the dates it wrote is filed under them, not under its window.
/ fully_covered says whether the claims cover the whole day; a mismatch on a
/ partly covered day may only mean the rest of the day came from elsewhere.
/ @param metatable unkeyed collect result with date and rows columns, already
/   restricted to the slice that the coverage partition describes
/ @param dates explicit nonempty date vector; a date with no rows in the
/   metatable counts as zero observed rows, as a grouped empty slice does
/ @param ds coverage dataset name
/ @param part coverage partition, or ` for an unpartitioned dataset
/ @param version source release the claims were recorded under
/ @return table of date, observed, published, windows, fully_covered, status
/ @throws malformed metatable or dates
/ @eg .qetl.coverage.reconcile[stored;2026.09.01 2026.09.02;`trade;`;`v1]
.qetl.coverage.reconcile:{[metatable;dates;ds;part;version]
    if[not 98h=type metatable;'"reconcile: metatable must be an unkeyed table"];
    if[not all `date`rows in cols metatable;
        '"reconcile: reconcile needs a date-partitioned metatable with a rows count"];
    if[not 7h=type metatable`rows;'"reconcile: rows must be a long count"];
    if[not 14h=type dates;'"reconcile: reconcile dates must be a date vector"];
    if[0=count dates;'"reconcile: explicit nonempty dates required"];
    if[any null dates;'"reconcile: null dates are not allowed"];
    h:.qetl.coverage.history[ds;part;version];
    / a remainder keeps its parent's recorded_at and run_id (remainders), and the parent is superseded: that marks a cut
    gone:select recorded_at,run_id from h where superseded_at<>.qetl.coverage.still_current;
    c:select from h where superseded_at=.qetl.coverage.still_current;
    claims:select range_from,range_to,rows_published,touched,remainder:(null rows_published) or (0=rows_published) and ((`recorded_at`run_id#c) in gone) from c;
    observed:exec sum rows by date from metatable;
    .qetl.coverage.reconcile_date[claims;observed;]each distinct dates};

/ How far ahead of this clock another writer's may run and its claims still count: two hosts sharing a ledger are never quite in
/ step, and a claim read as "not made yet" had its window planned, and under append its rows written, a second time.
.qetl.coverage.clock_margin:0D00:05

/ The as-of a plan reads the ledger at: now, and as much later as another host's clock may be ahead.
/ @return the instant
/ @eg .z.p<.qetl.coverage.plan_as_of[]  ->  1b
.qetl.coverage.plan_as_of:{[] .z.p+.qetl.coverage.clock_margin}

/ Withdraw claims of this key recorded further ahead than the margin: a run made them while its clock was wrong. The plan does
/ not count them, but a read hides a claim only until its recorded_at, and then believes it. Two moments, one rule:
/ .
/   unhappened 1b  before a plan: only the claims over windows that END further ahead too. They cannot have been complete, came
/                  out empty, and no window this run plans will ever replace them - so the day was skipped for good.
/   unhappened 0b  as one window is about to be published: its claims, cut to the window, since the publish's own replaces them.
/                  Not before that: a run that stops first leaves good claims, whose windows count again in time.
/ .
/ Stamped withdrawn now, before their own recorded_at, they count at no as-of; no row leaves the ledger. The key's readiness
/ watermark goes no further than now either, or a claim this run records would read as queryable at once.
/ shortcut: a clock set BACK makes good claims look like these, and their windows are fetched again. Which clock was right cannot
/ be told from the ledger, and a window fetched twice costs less than one never fetched.
/ @param ds the dataset
/ @param part the partition, or `
/ @param version the source version
/ @param from_ts the range's start
/ @param to_ts its exclusive end
/ @param unhappened which of the two
/ @return the number of claims withdrawn
/ @eg .qetl.coverage.withdraw_future[`no_such_dataset;`;`v1;2026.09.12D00:00;2026.09.13D00:00;1b]  ->  0
.qetl.coverage.withdraw_future:{[ds;part;version;from_ts;to_ts;unhappened]
    hit:{[ds;part;version;from_ts;to_ts;unhappened;at]
        cur:.qetl.coverage.still_current;
        exec i from .qetl.coverage.ledger[] where dataset=ds, partition=part, source_version=version, superseded_at=cur,
            recorded_at>at, range_from<to_ts, from_ts<range_to, (not unhappened) or range_to>at}[ds;part;version;from_ts;to_ts;unhappened];
    .qetl.coverage.reload[];
    / looked at without the lock first: nearly every run has none, and then nothing is written
    if[0=count hit .qetl.coverage.plan_as_of[]; :0];
    n:.qetl.coverage.with_lock[{[hit;from_ts;to_ts;unhappened]
        .qetl.coverage.reload[];
        idx:hit .qetl.coverage.plan_as_of[]; now:.z.p;
        rest:$[unhappened; (); raze .qetl.coverage.remainders[from_ts;to_ts] each .qetl.coverage.ledger[] idx];
        `etl_coverage set update superseded_at:now from .qetl.coverage.ledger[] where i in idx;
        if[count rest; `etl_coverage upsert rest];
        .qetl.coverage.persist[];
        count idx};(hit;from_ts;to_ts;unhappened)];
    .qetl.job.bounded.state.with_file_lock[`etl_ready;{[k]
        t:.qetl.coverage.ready_table[]; now:.z.p;
        if[now<t[k]`ready_at; .qetl.job.bounded.state.durable_set[.qetl.coverage.ready_path[];t upsert k,enlist[`ready_at]!enlist now]]};
        enlist `dataset`partition`source_version!(ds;part;version)];
    .[{.qetl.log.ch.warn[x;y;z]};(`coverage;"withdrew coverage recorded later than now: a run made it while a clock was ahead";
        `dataset`partition`source_version`range_from`range_to`claims!(ds;part;version;from_ts;to_ts;n));::];
    n}
