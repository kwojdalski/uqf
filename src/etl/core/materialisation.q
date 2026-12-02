/ materialisation.q - the append-only completeness ledger (.qetl.coverage).
/ Its interval arithmetic is in intervals.q, loaded before this file.
/ .
/ ON THE NAME, because three things here are called different versions of
/ one idea and that is deliberate rather than sloppy.
/ .
/ The namespace is named for what this module RECORDS: a materialisation,
/ Dagster's word for "this asset was produced, for this partition, at this
/ time". That is what stage_completion writes and what the ledger holds.
/ .
/ The TABLE stays `etl_coverage`, because it names what callers ASK: "is
/ this range covered?". Three things outside this file already agree on that
/ word - the persisted table, the frontend's /coverage endpoint and its
/ Coverage view - and renaming a persisted table to match
/ a namespace is the tail wagging the dog. A namespace and the table it
/ writes need not share a name; .qf.port manages `position` and .qf.exec writes
/ the execution-quality tables on the same principle.
/ .
/ It was `.qcov` until the maintainer pointed out that `scripts/dev/
/ coverage.q` is a completely different module - CODE coverage, `.cov`,
/ KX's own API - and that two 580-line files called coverage.q in
/ namespaces one character apart is a trap rather than a coincidence. The
/ file was renamed with the namespace so the collision is gone at both
/ ends.
/ .
/ The two things most easily got wrong here, both counter-intuitive:
/ .
/   1. Coverage is RECORDED, not derived. It is not computed from the
/      target data; a completion event is staged for every completed bounded
/      window, INCLUDING AN EMPTY ONE. The empty-window rule is what makes
/      "we ran and there was nothing" distinguishable from "we never ran" -
/      and a derived ledger cannot express that difference at all.
/ .
/   2. source_version is not optional and not advisory.
/      Coverage recorded under one source release says nothing about
/      another, so every read filters on it and intervals from different
/      versions are NEVER merged to satisfy a dependency.

\d .

/ ---------------------------------------------------------------- SCHEMA

/ DECIDED, and this tree is the authority (issue #60, closed 2026-09-16). The shape
/ below IS the schema - canonical froze, so there is no other to verify against - and
/ `.qetl.coverage.require_schema[]` confirms the code and the table agree.
/ .
/ ON THE PARTITION KEY, WHICH IS THE PART WORTH READING
/ .
/ This column used to be absent, and the block here argued for its absence:
/ nothing backfilled one partition at a time, so a partition column would
/ hold one value per dataset and widen every signature for nothing. The
/ argument named the condition that would overturn it - "a worker that
/ backfills per partition, per sym, per venue, per region" - and that is the
/ condition issue #185 raised. A backfill could not be PARALLELISED, because
/ .qetl.job.bounded.define had to refuse two workers on one dataset, because their
/ coverage would wrongly compose. For a framework whose principal job is
/ backfill, that was the ceiling worth lifting.
/ .
/ So `partition` is now the fourth dimension of the coverage key, and it is a
/ REQUIRED parameter on write AND on read, for the reason source_version is
/: an optional filter is one a caller forgets, and forgetting THIS
/ one reports a gap-ridden range as complete. It is required by ARITY - every
/ signature below takes it positionally - so omitting it is an arity error at
/ the call site, never a silent default.
/ .
/ NO READ UNIONS ACROSS PARTITIONS. Every read filters `partition=part` with
/ equality, so coverage of `EURUSD says nothing about `USDJPY and cannot be
/ composed into it. That is not a convention to remember; it is what equality
/ does, and it is the whole reason the column exists rather than being
/ recovered from the dataset name by string surgery.
/ .
/ THE UNPARTITIONED SENTINEL is the null symbol, `. A dataset with no partition
/ dimension records ` and reads `; because the filter is equality, the two populations
/ cannot bleed into one another. It is deliberately NOT refused the way a null
/ source_version is: there a null means "the caller forgot", here it is a legitimate
/ value, and the protection against forgetting is arity, not a null check.
/ .
/ ON run_id, WHICH IS THE COLUMN THAT DID GET ADDED
/ .
/ Every column above describes the WINDOW; none described the EXECUTION, so "which
/ materialisations came from one run" had no answer. run_id is that column. It does
/ NOT partition the data, so no read filters on it and it cannot make a gap-ridden
/ range report as complete. It is written from .qetl.run.current[] rather than passed
/ in - see that file's header for why an ambient fact is not source_version's choice.
/ .
/ A LEDGER WRITTEN BEFORE THIS COLUMN EXISTED fails require_schema, naming run_id.
/ .
/ ON touched (#2549)
/ .
/ A claim's endpoints say which window it covers, not which date partitions its rows
/ landed in: a markout twin's `time` is source_time plus its furthest horizon, so a
/ window ending at midnight writes the NEXT day. `touched` holds the dates the window's
/ publish reported writing (.qetl.io.touched); release_dates names those, and maps the
/ endpoints only for a claim that recorded none (a store with no date partitions, a dry
/ run). Always adding D+1 was refused: reload_all would check a partition that may not
/ exist. A ledger without the column fails require_schema, with the migration.
/ .
/ Deliberately one constant in one place: changing it should be an edit here
/ plus the writer's column list, not a hunt through the file.
.qetl.coverage.schema:`dataset`partition`source_version`range_from`range_to`rows_published`recorded_at`superseded_at`run_id`touched

/ Create the ledger if absent.
/ .
/ Append-only in the strict sense: no row is ever deleted, and no fact
/ about a window is edited once written. `supersede` is the one writer that
/ updates, and it only ever stamps `superseded_at` on a row whose claim has
/ been withdrawn - the claim itself stays readable at any earlier as-of.
/ .
/ The table lives at the ROOT, not in .qetl.coverage, because it is a published
/ database table like fx_orderbook/trades/position - it flows through the
/ tickerplant to rdb/hdb and is read by processes that know nothing about
/ this namespace.
/ .
/ That has a consequence worth stating, because it is a silent-wrong-answer
/ trap: inside `\d .qetl.coverage` a bare `etl_coverage` resolves to
/ `.qetl.coverage.etl_coverage`, NOT the root table. Backtick forms
/ (`etl_coverage set / insert) are absolute and hit the root; bare reads are
/ not. Every read below therefore goes through ledger[] rather than naming
/ the table directly.
/ Sentinel for "this claim has not been superseded". 0Wp, not 0Np.
/ .
/ A null would make the validity test need a special case - `as_of<0Np` is
/ false in q, so every current row would drop out of an as-of read and the
/ ledger would report a fully published range as empty. Infinity makes
/ `as_of<0Wp` true by arithmetic, so the current rows need no branch at all.
/ That is the classic bitemporal encoding and it is chosen here specifically
/ because this repository keeps being bitten by null comparisons that return
/ a plausible answer instead of erroring.
.qetl.coverage.still_current:0Wp

/ Create the root ledger table if it is absent, and return its name.
/ .
/ Inside \d .qetl.coverage a bare `etl_coverage` resolves to `.qetl.coverage.etl_coverage`, NOT
/ the root table. Backtick forms (`etl_coverage set / insert) are absolute and
/ hit the root; bare reads are not. Every read below therefore goes through
/ ledger[] rather than naming the table directly.
/ @return the ledger table name
/ @eg .qetl.coverage.init_ledger[]
.qetl.coverage.init_ledger:{[]
    if[not `etl_coverage in tables `.; `etl_coverage set .qetl.coverage.empty_ledger[]];
    `etl_coverage}

/ The ledger's shape, typed and empty: what init_ledger creates and what
/ require_schema holds a ledger read from disk to, column TYPES included
/ (#1101).
/ @return the empty ledger
/ @eg cols .qetl.coverage.empty_ledger[]
.qetl.coverage.empty_ledger:{[] ([] dataset:`symbol$(); partition:`symbol$();
    source_version:`symbol$();
    range_from:`timestamp$(); range_to:`timestamp$();
    rows_published:`long$(); recorded_at:`timestamp$();
    superseded_at:`timestamp$(); run_id:0#0Ng; touched:())}

/ The root ledger table. Exists so no read below names `etl_coverage` bare -
/ see init_ledger's note on namespace resolution.
.qetl.coverage.ledger:{[] value `etl_coverage}

/ Attach to the ledger, validating its shape only if it already existed.
/ .
/ This is the function a worker's init should call, and it exists because
/ `require_schema` alone was the wrong shape for a caller: a worker cannot
/ tell whether it is the process that created the table, so it either
/ validated a table it had just built (trivially true, and therefore
/ pointless) or skipped the check entirely. Making that distinction here
/ rather than at every call site means no worker has to get it right.
/ .
/ The asymmetry is the whole point:
/ .
/   ledger absent   -> we create it, so it matches by construction. Nothing
/                      to check, and checking would only ever confirm
/                      itself.
/   ledger present  -> someone else created it, so its shape is EVIDENCE
/                      rather than assumption, and it must be validated
/                      before a single read is trusted.
/ .
/ That second case is why this exists. A ledger another process created may
/ have a shape this file does not expect - a SECOND partitioning dimension,
/ say - and then
/ every read here aggregates across whatever that column distinguishes, so a
/ range covered for one value of it reports as COMPLETE for all of them,
/ with no error, because every row found is valid.
/ @return the ledger table name
/ @throws error, via require_schema, when an existing ledger has a
/   different shape
/ @eg .qetl.coverage.attach[]
.qetl.coverage.attach:{[]
    existed:`etl_coverage in tables `.;
    .qetl.coverage.init_ledger[];
    if[existed; .qetl.coverage.require_schema[]];
    / Pick up what earlier processes recorded. THIS is what makes the ledger's
    / "durable cross-process completeness" true rather than aspirational: the
    / ledger used to be an in-memory table that died with the worker, so a
    / bounded worker - which runs a range and exits - took its own coverage
    / with it and skip-what-is-covered could never fire across runs.
    / reload validates the shape it finds, so an older file is refused by
    / name rather than read.
    .qetl.coverage.reload[];
    `etl_coverage}

/ Refuse to trust a ledger whose shape is not the one this file declares.
/ .
/ Converts a SILENT wrong answer into a loud refusal. A ledger carrying an
/ extra column that distinguishes rows - a venue, a region, a tier this tree
/ does not know about - makes every read here aggregate across it, so a range
/ covered for one value reports as COMPLETE for all of them, and nothing
/ errors because every row found is valid. A consumer then reads a gap-ridden
/ range believing it whole. `partition` is the one such column this tree DOES
/ know about, which is exactly why it is declared and filtered on rather than
/ tolerated.
/ .
/ With #60 closed this is no longer a guard against an unknown canonical
/ shape; it is a drift guard. The shape is decided (see the header), and this
/ catches a ledger some other process built to a different one.
/ .
/ Call it from a worker's init when attaching to a ledger this process did
/ not create - .qetl.job.bounded.init does, via attach. NOT called from init_ledger: a
/ table this file just built trivially matches, so checking there would only
/ ever confirm itself.
/ @return 1b when the live shape matches
/ @throws error naming the difference, and what it would silently do
.qetl.coverage.require_schema:{[]
    live:exec c from 0!meta .qetl.coverage.ledger[];
    missing:.qetl.coverage.schema where not .qetl.coverage.schema in live;
    extra:live where not live in .qetl.coverage.schema;
    / short: q truncates a thrown string at 255 bytes
    if[(`touched~first missing) and 1=count missing;
        '"require_schema: etl_coverage is missing touched - it predates #2549; migrate: update touched:(count i)#enlist `date$() on the ledger file, or move it aside"];
    if[count missing;
        '"require_schema: etl_coverage is missing ",(", " sv string missing),
         " - this ledger was built to a different shape, and reads here would fail or return nulls"];
    if[count extra;
        / Kept short deliberately: q truncates a thrown string at 255 bytes,
        / and the consequence is the part worth keeping. The long form lives
        / in this function's own comment above.
        '"require_schema: etl_coverage has unexpected column(s) ",
         (", " sv string extra),
         " - an extra column that distinguishes rows makes reads aggregate across it and report a gap-ridden range as complete"];
    / The same names with another type pass a names check and fail later, in
    / a timestamp comparison or a guid match far from here (#1101).
    .qetl.job.bounded.state.require_types[`etl_coverage;.qetl.coverage.ledger[];.qetl.coverage.empty_ledger[]];
    1b}

/ -------------------------------------------------------------- INTERVALS
/ .
/ require_interval, compose and gaps live in intervals.q, in this same
/ namespace, because the gateway needs them without the ledger: the frontend
/ asks gateway1 for a range's gaps rather than redoing the arithmetic.

/ ---------------------------------------------------------------- RECORD

/ --------------------------------------------------------- PERSISTENCE

/ Where the ledger lives between processes.
/ .
/ Beside the checkpoints, in .qetl.job.bounded.state.lock_dir[], and that is the whole
/ argument for this location: save_checkpoint ALREADY requires that directory
/ to exist and be writable, so persisting here adds no environmental
/ dependency a worker did not already have. A process that can checkpoint can
/ persist; a process that cannot fails the same way it already failed.
/ @return the ledger file path
/ @eg .qetl.coverage.ledger_path[]
.qetl.coverage.ledger_path:{[] (.qetl.job.bounded.state.lock_dir[]),"/etl_coverage"}

/ Private: this ledger's mutex path. Distinct from .qetl.job.bounded.state's per-worker
/ INSTANCE lock, which guards something else entirely (one instance of one
/ worker) and deliberately REFUSES rather than waits. A ledger write is a
/ short critical section several workers legitimately contend for, so that
/ one waits - see .qetl.job.bounded.state.with_file_lock.
/ @private
.qetl.coverage.lock_path:{[] .qetl.job.bounded.state.file_lock_path `etl_coverage}

/ Run `f . args` holding this ledger's mutex.
/ .
/ A thin delegation: the mutex itself lives in .qetl.job.bounded.state, which already owns
/ the lock directory and the mkdir primitive, so .qetl.run can guard its own
/ tables with the same implementation rather than a second copy of it.
/ @param f the function to run under the lock
/ @param args its arguments, as a list
/ @return whatever f returns
/ @eg .qetl.coverage.with_lock[{[n] n};enlist 1]
.qetl.coverage.with_lock:{[f;args] .qetl.job.bounded.state.with_file_lock[`etl_coverage;f;args]}

/ Write the in-memory ledger to disk.
/ .
/ q binary via `set`, not CSV: the ledger carries a guid, a long, four
/ timestamps and the 0Wp sentinel, and a text format would have to re-parse
/ every one of them on the way back. Round-tripping through `set`/`get`
/ preserves types exactly, which matters most for still_current - a
/ sentinel that came back as a null would silently make every superseded
/ read wrong.
/ .
/ Call only under with_lock.
/ @return the path written
.qetl.coverage.persist:{[] .qetl.job.bounded.state.durable_set[.qetl.coverage.ledger_path[];.qetl.coverage.ledger[]]}

/ Replace the in-memory ledger with the one on disk, if there is one.
/ .
/ Validated on the way in. A file written by an older version of this tree
/ has an older shape, and require_schema is exactly the guard for that - so a
/ ledger missing run_id is refused by name here rather than read and silently
/ aggregated across a column it does not have.
/ .
/ No file is not an error: a first run has nothing to reload.
/ @return the ledger table name
/ @eg .qetl.coverage.reload[]
.qetl.coverage.reload:{[]
    p:hsym `$.qetl.coverage.ledger_path[];
    if[()~key p; :.qetl.coverage.init_ledger[]];
    `etl_coverage set .qetl.job.bounded.state.durable_get .qetl.coverage.ledger_path[];
    .qetl.coverage.require_schema[];
    `etl_coverage}

/ The claims one dataset, partition and release holds at `as_of`, read from
/ the ledger the workers persist - for a reader that is not a worker (#1081).
/ .
/ The ledger lives in one file, beside the checkpoints (ledger_path). It is
/ not in any RDB or HDB: nothing replicates it there, and the frontend's
/ /coverage, which used to select etl_coverage on both tiers, could not see
/ a backfill every worker skipped as covered. gateway1 loads this file to
/ answer it, as `uqs job gaps` reads the same file. Read without the ledger's
/ lock: durable_set renames a whole file into place, so a read sees the old
/ ledger or the new one, never half of either.
/ .
/ The empty string's partition, the q null symbol, is the "no partition
/ dimension" sentinel and matches only rows recorded under it.
/ @param ds the dataset
/ @param part the partition, or ` for a dataset with none
/ @param version the source version
/ @param as_of the as-of: claims recorded by then and not yet superseded
/ @return table range_from, range_to - for compose and gaps
/ @eg count .qetl.coverage.claims[`no_such_dataset;`;`v1;.z.p]  ->  0
.qetl.coverage.claims:{[ds;part;version;as_of]
    p:hsym `$.qetl.coverage.ledger_path[];
    t:$[()~key p; 0#([] dataset:`symbol$(); partition:`symbol$(); source_version:`symbol$();
          range_from:`timestamp$(); range_to:`timestamp$(); rows_published:`long$(); recorded_at:`timestamp$(); superseded_at:`timestamp$());
        .qetl.job.bounded.state.durable_get .qetl.coverage.ledger_path[]];
    select range_from, range_to from t
        where dataset=ds, partition=part, source_version=version,
              recorded_at<=as_of, as_of<superseded_at, range_to>range_from}

/ The named partitions a dataset has ever been claimed under, in this
/ process's ledger or the persisted one: what a worker that loads only itself
/ can still see of its siblings (#1518). Superseded claims count - a
/ restatement withdraws coverage, not the rows. The unpartitioned sentinel
/ is not a partition and is left out.
/ @param ds the dataset
/ @return a sorted symbol list, empty when only the unpartitioned dataset was claimed
/ @eg .qetl.coverage.partitions_of `no_such_dataset  ->  `symbol$()
.qetl.coverage.partitions_of:{[ds]
    p:hsym `$.qetl.coverage.ledger_path[];
    disk:$[()~key p; `symbol$(); exec partition from .qetl.job.bounded.state.durable_get .qetl.coverage.ledger_path[] where dataset=ds];
    mem:$[`etl_coverage in tables `.; exec partition from .qetl.coverage.ledger[] where dataset=ds; `symbol$()];
    asc distinct (disk,mem) except `}

/ Private: the run this process is executing, or the null guid.
/ .
/ Protected rather than a bare .qetl.run.current[] call, because run.q is not a
/ load-time dependency of this file and several minimal loaders
/ (tests/q/read_checkpoint.q and friends) pull in materialisation.q alone. Without
/ the wrapper, staging a completion in one of those would fail on a missing
/ namespace rather than record a run-less materialisation, which is the
/ honest outcome there.
/ .
/ @[f;::;e] rather than .[f;();e]: applying a niladic through the dot form
/ passes no argument list q can match, and the error handler swallows the
/ resulting rank error instead of the failure it was written for.
/ @private
.qetl.coverage.current_run:{[] @[{.qetl.run.current[]};::;0Ng]}

/ Stage a completion event for one completed bounded window.
/ .
/ Called for EVERY completed window, including one that published no rows.
/ That is not an oversight to optimise away: an empty window is positive
/ evidence that the range was examined and held nothing, and without it a
/ reader cannot distinguish that from a range never attempted. Recording
/ rows_published=0 is the whole point.
/ .
/ Only ever called AFTER the underlying work is complete, which is
/ the same publish-before-acknowledge ordering cursors follow.
/ @param dataset the dataset completed, e.g. `markouts
/ @param partition the slice of that dataset this window covers - `EURUSD, a
/   venue, a region - or ` when the dataset has no partition dimension.
/   Required, and required positionally: see the header on why arity rather
/   than a null check is what stops a caller forgetting it
/ @param source_version the immutable source-release label
/ @param range_from window start
/ @param range_to window end, exclusive
/ @param rows_published how many rows the window published; 0 is legal and
/   meaningful
/ @return the number of rows now in the ledger
/ @throws error if source_version is null, or the interval is empty/reversed
/ @eg .qetl.coverage.stage_completion[`markouts;`EURUSD;`v1;2026.09.13D00:00;2026.09.14D00:00;1234]
.qetl.coverage.stage_completion:{[dataset;partition;source_version;range_from;range_to;rows_published]
    .qetl.coverage.stage_written[dataset;partition;source_version;range_from;range_to;rows_published;`date$()]}

/ stage_completion, recording the dates the publish wrote; release_dates names these (#2549).
/ @param dataset the dataset completed
/ @param partition the slice of the dataset, or `
/ @param source_version the immutable source-release label
/ @param range_from window start
/ @param range_to window end, exclusive
/ @param rows_published how many rows the window published
/ @param touched the dates the publish wrote; empty when none were reported
/ @return the number of rows now in the ledger
/ @throws error if source_version is null, or the interval is empty/reversed
/ @eg .qetl.coverage.stage_written[`markouts;`;`v1;2026.09.13D00:00;2026.09.14D00:00;9;2026.09.13 2026.09.14]
.qetl.coverage.stage_written:{[dataset;partition;source_version;range_from;range_to;rows_published;touched]
    if[null source_version;
        '"stage_completion: source_version must be set - coverage under one source release says nothing about another"];
    .qetl.coverage.require_interval[range_from;range_to];
    .qetl.coverage.init_ledger[];
    / Reload, insert, persist - all three under the lock, so a second process
    / staging concurrently cannot lose this row by writing a copy of the
    / ledger it read before this insert existed.
    .qetl.coverage.with_lock[{[row]
        .qetl.coverage.reload[];
        `etl_coverage insert row;
        .qetl.coverage.persist[]};
        enlist (dataset;partition;source_version;range_from;range_to;
                "j"$rows_published;.z.p;.qetl.coverage.still_current;.qetl.coverage.current_run[];asc distinct `date$touched)];
    .[{.qetl.log.ch.dbg[x;y;z]};(`coverage;"coverage recorded";
        `dataset`partition`source_version`range_from`range_to`rows!
            (dataset;partition;source_version;range_from;range_to;"j"$rows_published));::];
    count .qetl.coverage.ledger[]}

/ ------------------------------------------------------------------ READ

/ Private: the coverage claims that were true AT `as_of`.
/ .
/ A row is valid from when it was recorded until it was superseded, so the
/ test is `recorded_at<=as_of<superseded_at`. Current rows carry
/ `still_current` (0Wp) rather than a null, so they satisfy the upper bound
/ by arithmetic and need no branch - see that constant's note.
/ .
/ Composing AFTER the as-of filter is what makes intervals from different
/ revisions safe to merge: every row reaching `compose` was true at the same
/ instant, so adjacency means what it meant before supersession existed.
/ Filtering after composing would merge a live interval with one that had
/ already been withdrawn.
/ .
/ `partition=part` is equality, never `in` and never omitted, so a read for
/ one partition can see no other partition's rows and a read for the
/ unpartitioned sentinel ` sees only unpartitioned rows. That is what makes
/ "no read unions across partitions" a property of the code rather than a
/ rule someone has to keep.
/ @private
.qetl.coverage.valid_at:{[ds;part;version;as_of]
    .qetl.coverage.init_ledger[];
    select range_from, range_to from .qetl.coverage.ledger[]
        where dataset=ds, partition=part, source_version=version,
              recorded_at<=as_of, as_of<superseded_at}

/ The composed intervals covered for a dataset and source_version, as
/ understood at `as_of`.
/ .
/ source_version is a required parameter rather than an optional filter,
/ because consumers must filter on it and an optional filter is
/ one a caller forgets. Intervals from other versions are not returned, so
/ they cannot be merged into this answer.
/ @param ds the dataset to report on
/ @param part the slice to report on, or ` for an unpartitioned dataset
/ @param version the source release to report for
/ @param as_of the instant to answer as of; .z.p for "now"
/ @return a table of composed intervals
/ Parameters are ds/version, not dataset/source_version: those are column
/ names, and `where dataset=dataset` compares the column to itself and
/ matches every row. Same trap as gaps above.
/ @eg .qetl.coverage.intervals[`demo_deals;`;`v1;.z.p]
.qetl.coverage.intervals:{[ds;part;version;as_of]
    .qetl.coverage.compose .qetl.coverage.valid_at[ds;part;version;as_of]}

/ Is [range_from;range_to) fully covered for this dataset, partition and
/ release?
/ .
/ ONE PARTITION'S ANSWER, never several composed. A range covered for
/ `EURUSD is not covered for `USDJPY, and asking this question without
/ naming a partition would rebuild exactly the bug the column exists to
/ prevent - which is why there is no such overload.
/ @return 1b when there are no gaps
.qetl.coverage.is_covered:{[ds;part;version;as_of;from_ts;to_ts]
    0=count .qetl.coverage.gaps[from_ts;to_ts;.qetl.coverage.intervals[ds;part;version;as_of]]}

/ The uncovered sub-ranges of a requested range, for a caller that wants to
/ narrow its request rather than be refused outright.
.qetl.coverage.missing:{[ds;part;version;as_of;from_ts;to_ts]
    .qetl.coverage.gaps[from_ts;to_ts;.qetl.coverage.intervals[ds;part;version;as_of]]}

/ Admission check: refuse the caller unless the range is fully covered.
/ .
/ Local historical reads, INCLUDING this check, must go
/ through a gateway addressing both `rdb and `hdb. That matters because
/ completion data moves after EOD: a check bound to an rdb-only handle
/ starts returning false gaps the morning after, for data that is present
/ and simply no longer in memory. Callers must therefore route this read,
/ not run it against a single tier.
/ @throws error naming the missing ranges when not fully covered
.qetl.coverage.require_covered:{[ds;part;version;as_of;from_ts;to_ts]
    m:.qetl.coverage.missing[ds;part;version;as_of;from_ts;to_ts];
    .[{.qetl.log.ch.dbg[x;y;z]};(`coverage;"upstream coverage check";
        `dataset`partition`source_version`range_from`range_to`gaps!(ds;part;version;from_ts;to_ts;count m));::];
    if[count m;
        '"require_covered: ",string[ds],"[",string[part],"] at source_version ",
         string[version]," is not fully published for [",
         string[from_ts],"; ",string[to_ts],") - missing: ",
         ", " sv {"[",string[x`range_from],"; ",string[x`range_to],")"} each m];
    1b}


/ ------------------------------------------------------- SUPERSESSION

/ Every materialisation one execution produced.
/ .
/ The question run_id was added to answer. A run that published three
/ datasets has three rows here, and a reader comparing two datasets can tell
/ whether they are consistent BECAUSE they were built together, rather than
/ inferring it from two timestamps that happen to be close.
/ .
/ Includes superseded rows deliberately: what a run produced does not change
/ when a later run supersedes it, and hiding the withdrawn rows would make a
/ run that was entirely restated look like a run that did nothing.
/ @param id the run id
/ @return the coverage rows that run staged
/ @eg .qetl.coverage.materialisations_of[.qetl.run.current[]]
.qetl.coverage.materialisations_of:{[id]
    .qetl.coverage.init_ledger[];
    target:id;
    select from .qetl.coverage.ledger[] where run_id=target}

/ Which runs contributed to a dataset's coverage at one release.
/ .
/ The reverse lookup: not "what did this run build" but "what built this".
/ Distinct run ids on one dataset and version mean the coverage was assembled
/ across several executions, which is normal for a backfill run in slices and
/ is worth being able to see.
/ .
/ Partitioned, like every other read here: "which runs built EURUSD" and
/ "which runs built this dataset" are different questions once a dataset is
/ filled by several workers in parallel, and the second one is the sum of
/ the first over every partition rather than a query of its own.
/ @param ds the dataset
/ @param part the partition, or ` for an unpartitioned dataset
/ @param version the source release
/ @return the distinct run ids, in first-recorded order
/ @eg .qetl.coverage.contributing_runs[`demo_deals;`;`v1]
.qetl.coverage.contributing_runs:{[ds;part;version]
    .qetl.coverage.init_ledger[];
    distinct exec run_id from `recorded_at xasc .qetl.coverage.ledger[]
        where dataset=ds, partition=part, source_version=version}

/ Withdraw the coverage claims overlapping [from_ts;to_ts), as of now.
/ .
/ Option A: a restatement does not DELETE the old claim, it closes it.
/ The row stays in the ledger with `superseded_at` set, so a read at an
/ earlier as_of still sees it - which is the whole point of recording a
/ restatement rather than overwriting one. "What did we believe on the 12th"
/ remains answerable after the 13th says otherwise.
/ .
/ Append-only is preserved in the sense that matters: no row is removed and
/ no historical answer changes. What changes is the answer to questions asked
/ from now on, which is exactly what a restatement means.
/ .
/ OVERLAP, not containment: a claim covering [09-01;09-10) is withdrawn by a
/ restatement of [09-05;09-06), because after that restatement the original
/ claim is no longer wholly true and leaving it standing would report the
/ restated days as still covered by the old belief. The caller republishes
/ whatever is still correct; this only withdraws.
/ .
/ WITHDRAWS ONE PARTITION'S CLAIMS, not the dataset's. Restating EURUSD must
/ not withdraw USDJPY's coverage, which is what an unpartitioned supersede
/ would do the moment a dataset is filled by more than one worker - and it
/ would do it silently, leaving the other partitions reading as uncovered
/ until someone republished them.
/ .
/ STILL OPEN, deliberately: whether restatements arrive as a feed or as an
/ operator action, and whether there is a bound on how far back one may
/ reach (unbounded means every historical answer is provisional forever).
/ This is a function either could call, and nothing here assumes either.
/ @param ds the dataset
/ @param part the partition being restated, or ` for an unpartitioned dataset
/ @param version the source_version whose claims are being withdrawn
/ @param from_ts inclusive lower bound of the restated range
/ @param to_ts exclusive upper bound
/ @return the number of claims withdrawn
/ @throws error when the interval is not a proper half-open range
/ @eg .qetl.coverage.supersede[`demo_deals;`;`v1;2026.09.12D00:00;2026.09.13D00:00]
.qetl.coverage.supersede:{[ds;part;version;from_ts;to_ts]
    .qetl.coverage.require_interval[from_ts;to_ts];
    .qetl.coverage.init_ledger[];
    / Read-modify-write under the lock, like stage_completion. A supersession
    / applied to a stale copy of the ledger would be lost by the next writer,
    / and a withdrawn claim silently coming back is the worst failure this
    / file has.
    .qetl.coverage.with_lock[{[ds;part;version;from_ts;to_ts]
        .qetl.coverage.reload[];
        n:.qetl.coverage.supersede_locked[ds;part;version;from_ts;to_ts];
        .qetl.coverage.persist[];
        n};
        (ds;part;version;from_ts;to_ts)]}

/ Private: the supersession itself, with the lock already held and the ledger
/ already reloaded. Split out so the locked wrapper above reads as what it is
/ rather than burying the interval algebra inside a lambda.
/ @private
.qetl.coverage.supersede_locked:{[ds;part;version;from_ts;to_ts]
    now:.z.p;
    / `cur` is a LOCAL copy of still_current, not the namespace global.
    / Inside \d .qetl.coverage a bare name in a qSQL where-clause does not resolve to
    / the namespace's own global - the same trap this file documents at
    / length for `etl_coverage`, and it throws 'still_current rather than
    / silently matching nothing, which is the better of the two failures.
    cur:.qetl.coverage.still_current;
    / Half-open overlap: two intervals overlap when each starts before the
    / other ends. Both bounds are strict for that reason - [1;2) and [2;3)
    / share an endpoint and do NOT overlap.
    idx:exec i from .qetl.coverage.ledger[]
        where dataset=ds, partition=part, source_version=version,
              superseded_at=cur,
              range_from<to_ts, from_ts<range_to;
    if[0=count idx; :0];
    `etl_coverage set update superseded_at:now from .qetl.coverage.ledger[] where i in idx;
    count idx}

/ Every claim ever made for a dataset and source_version, withdrawn or not.
/ .
/ The audit view. `intervals` answers "what is true", this answers "what was
/ ever said", which is the question a restatement makes worth asking.
/ @param ds the dataset
/ @param part the partition, or ` for an unpartitioned dataset
/ @param version the source release
/ @return the ledger rows for this dataset/partition/version, in record order
/ @eg .qetl.coverage.history[`demo_deals;`;`v1]
.qetl.coverage.history:{[ds;part;version]
    .qetl.coverage.init_ledger[];
    select from .qetl.coverage.ledger[]
        where dataset=ds, partition=part, source_version=version}

/ ------------------------------------------------------- QUERY READINESS
/ .
/ Coverage means WRITTEN (#1094), which is what retry-safety needs: a window
/ is staged right after its rows are appended. It is not the same as
/ QUERYABLE. The HDB writer finishes a date - sorts it, sets p#sym - only once
/ the run has moved past it, and a running HDB sees it only after it reloads;
/ in between, coverage is true and a query returns a short result. The
/ frontend's /query with require_coverage was reading coverage as exactly
/ that guarantee.
/ .
/ So readiness is its own record: a watermark per (dataset, partition,
/ source_version) - every coverage claim recorded at or before `ready_at` is
/ queryable. A watermark, not a row per window, because one worker owns its
/ (dataset, partition) under a single-instance lock, and because a reload
/ maps everything on disk: a later acknowledged reload makes an earlier
/ run's unreleased windows queryable too, with nothing to reconcile.
/ .
/ WHO MOVES IT. A store whose writes are visible at once (memory, anything
/ without an on_ready) advances it as each window is written. A deployment
/ that defers visibility gives its io manager an on_ready (.qetl.io.defers_ready)
/ and calls release_ready once its readers have caught up - torq_backfill, after every running HDB has
/ acknowledged a reload with no partition open.

/ Where the readiness watermarks are kept, beside the coverage ledger.
/ @return the path, as a string
.qetl.coverage.ready_path:{[] (.qetl.job.bounded.state.lock_dir[]),"/etl_ready"}

/ Private: the watermarks as stored, or none.
/ @private
.qetl.coverage.ready_table:{[]
    if[()~key hsym `$.qetl.coverage.ready_path[]; :.qetl.coverage.empty_ready[]];
    t:.qetl.job.bounded.state.durable_get .qetl.coverage.ready_path[];
    / held to its typed shape like the coverage ledger (#1101)
    .qetl.job.bounded.state.require_types[`etl_ready;0!t;0!.qetl.coverage.empty_ready[]];
    t}

/ The readiness watermarks' shape, typed and empty.
/ @return the empty keyed table
/ @eg cols .qetl.coverage.empty_ready[]
.qetl.coverage.empty_ready:{[] ([dataset:`symbol$(); partition:`symbol$(); source_version:`symbol$()] ready_at:`timestamp$())}

/ The (dataset, partition, source_version) written since the last release,
/ while readiness is deferred.
.qetl.coverage.unready:([] dataset:`symbol$(); partition:`symbol$(); source_version:`symbol$())

/ Advance the watermarks of `keys` to `at`. Never moves one back.
/ @param ks table dataset, partition, source_version
/ @param at the time up to which their claims are queryable
/ @return the number of keys advanced
.qetl.coverage.mark_ready:{[ks;at]
    if[0=count ks; :0];
    .qetl.job.bounded.state.with_file_lock[`etl_ready;{[ks;at]
        t:.qetl.coverage.ready_table[];
        new:update ready_at:ready_at|at from distinct[ks] lj t;
        .qetl.job.bounded.state.durable_set[.qetl.coverage.ready_path[];t upsert `dataset`partition`source_version xkey new];
        count new};(ks;at)]}

/ A window's coverage was just staged: queryable now, or once the deployment
/ releases it. Called by finish_window, which derives `deferred` from the worker's
/ resolved io manager (.qetl.io.defers_ready) - there is no separate switch to pair (#2658).
/ @param ds the dataset
/ @param part the partition, or `
/ @param version the release the claim is under
/ @param deferred 1b when the store's writes become visible only on release_ready
/ @return nothing
.qetl.coverage.note_written:{[ds;part;version;deferred]
    k:([] dataset:enlist ds; partition:enlist part; source_version:enlist version);
    $[deferred; `.qetl.coverage.unready set distinct .qetl.coverage.unready,k; .qetl.coverage.mark_ready[k;.z.p]];
    }

/ The deployment's readers have caught up with everything written before
/ `at`: release what this process wrote. Keeps nothing on failure to write -
/ an unreleased window is reported not queryable, which is the safe side.
/ @param at the time the readers' view was taken (before a reload was asked)
/ @return the number of keys released
.qetl.coverage.release_ready:{[at]
    n:.qetl.coverage.mark_ready[.qetl.coverage.unready;at];
    `.qetl.coverage.unready set 0#.qetl.coverage.unready;
    n}

/ Has this key coverage its readers may not yet see - a claim recorded after
/ its watermark? A run starting on such a key makes its deployment catch up
/ even when it writes nothing, or an idle re-run would leave it unready.
/ @param ds the dataset
/ @param part the partition, or `
/ @param version the release
/ @return 1b when some current claim is newer than the watermark
.qetl.coverage.outstanding:{[ds;part;version]
    w:(.qetl.coverage.ready_table[])[`dataset`partition`source_version!(ds;part;version)]`ready_at;
    c:.qetl.coverage.claims_recorded[ds;part;version;.z.p];
    $[0=count c; 0b; null w; 1b; any w<c`recorded_at]}

/ The dates a release would make queryable, per key (#1773). release_ready moves a
/ watermark, and a watermark releases EVERY current claim recorded before it - an earlier
/ run's claims whose reload never succeeded as well as this run's - so a deployment that
/ checks its readers serve the data must check the dates of all of them, not only the
/ windows it wrote itself.
/ .
/ A claim spans [range_from; range_to): its dates run from the partition range_from files
/ under to that of the last instant it covers, range_to less one nanosecond, so a window
/ ending at midnight does not claim the next day. A claim that published no rows is skipped: it
/ asserts a window was looked at, and leaves no partition behind to check. What would
/ bring them back: a writer that creates an empty partition for an empty window.
/ @param ks table dataset, partition, source_version - the keys being released
/ @param at the instant the release is for: claims recorded after it are not released
/ @return table dataset, partition, source_version, date - distinct, sorted by key then date
/ @eg .qetl.coverage.release_dates[([] dataset:enlist `no_such; partition:enlist `; source_version:enlist `v1);.z.p]  ->  an empty table
.qetl.coverage.release_dates:{[ks;at]
    out:([] dataset:`symbol$(); partition:`symbol$(); source_version:`symbol$(); date:`date$());
    if[0=count ks; :out];
    / by the stack's roll calendar, as the writer files rows (#2549), not UTC midnight; a loader without io_hdb_scoped has none
    day:$[`scoped_day_of in key `.qetl.io; .qetl.io.scoped_day_of; {[t] `date$t}];
    per:{[at;day;k]
        w:(.qetl.coverage.ready_table[])[k]`ready_at;
        c:.qetl.coverage.claims_recorded[k`dataset;k`partition;k`source_version;at];
        c:select from c where rows_published>0;
        if[not null w; c:select from c where recorded_at>w];
        / a claim that recorded the partitions it wrote names those (#2549); one that recorded none, its endpoints' days
        ds:distinct raze {[day;f;t;w] $[count w; w; [d0:day f; d0+til 1+(day t-1)-d0]]}[day]'[c`range_from;c`range_to;c`touched];
        ([] dataset:count[ds]#k`dataset; partition:count[ds]#k`partition; source_version:count[ds]#k`source_version; date:asc ds)}[at;day];
    raze per each 0!distinct ks}

/ The days a dataset is still being written to: every date a current claim with rows
/ covers that its readers have not been released to see - release_dates over every key
/ the ledger holds. A run writes, and its deployment releases once the HDB has reloaded
/ what it wrote (release_ready), so a date here is one a writer is still busy with, and
/ that HDB maintenance (`uqs data compress`, #2147) leaves alone. A key with no watermark
/ at all counts as unreleased, as `outstanding` and `ready_claims` read it.
/ @param at the as-of: claims recorded after it are not counted
/ @return table dataset, date - distinct, sorted; empty when there is no ledger
/ @eg .qetl.coverage.unreleased[.z.p]
.qetl.coverage.unreleased:{[at]
    out:([] dataset:`symbol$(); date:`date$());
    if[()~key hsym `$.qetl.coverage.ledger_path[]; :out];
    t:.qetl.job.bounded.state.durable_get .qetl.coverage.ledger_path[];
    ks:distinct select dataset, partition, source_version from t;
    `dataset`date xasc distinct select dataset, date from .qetl.coverage.release_dates[ks;at]}

/ The coverage claims a reader can query now: claims as `claims` returns
/ them, recorded at or before the key's readiness watermark. What /query's
/ require_coverage composes (#1094), read on the gateway like `claims`.
/ @param ds the dataset
/ @param part the partition, or `
/ @param version the source version
/ @param as_of the as-of
/ @return table range_from, range_to - for compose and gaps
/ @eg count .qetl.coverage.ready_claims[`no_such_dataset;`;`v1;.z.p]  ->  0
.qetl.coverage.ready_claims:{[ds;part;version;as_of]
    w:(.qetl.coverage.ready_table[])[`dataset`partition`source_version!(ds;part;version)]`ready_at;
    w:as_of&0Np^w;
    select range_from, range_to from .qetl.coverage.claims_recorded[ds;part;version;as_of] where recorded_at<=w}

/ Private: the current claims with their recorded_at and touched - what claims reads, before it drops them. Named for what it adds, not "_at": that suffix is an as-of instant (valid_at) or a path (take_lock_at), and this takes an as_of like claims does.
/ @private
.qetl.coverage.claims_recorded:{[ds;part;version;as_of]
    p:hsym `$.qetl.coverage.ledger_path[];
    t:$[()~key p; 0#([] dataset:`symbol$(); partition:`symbol$(); source_version:`symbol$();
          range_from:`timestamp$(); range_to:`timestamp$(); rows_published:`long$(); recorded_at:`timestamp$(); superseded_at:`timestamp$(); touched:());
        .qetl.job.bounded.state.durable_get .qetl.coverage.ledger_path[]];
    select range_from, range_to, rows_published, recorded_at, touched from t
        where dataset=ds, partition=part, source_version=version,
              recorded_at<=as_of, as_of<superseded_at, range_to>range_from}

\d .
