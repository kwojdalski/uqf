/ run.q - run identity and materialisation metadata (.qetl.run).
/ .
/ WHAT WAS MISSING, AND WHY IT MATTERED
/ .
/ A coverage row recorded dataset, source_version, range, rows_published,
/ recorded_at and superseded_at. Every one of those describes the WINDOW.
/ Nothing described the EXECUTION that produced it, so three questions had no
/ answer:
/ .
/   - which materialisations came from one execution?
/   - what else did that execution produce, or fail to produce?
/   - are these two datasets consistent because they were built together?
/ .
/ The third is the one that bites. Two datasets each covered for the same
/ window look mutually consistent, and they are not if one was built from a
/ source snapshot taken an hour after the other. source_version catches that
/ only when the versions differ; two runs against the same version, hours
/ apart, are indistinguishable without a run identity.
/ .
/ And rows_published was the only fact recorded about a materialisation. A
/ row count says a window produced output; it says nothing about whether the
/ output is the output expected. Dagster attaches arbitrary metadata to a
/ materialisation - min/max of the partition column, null fractions, a
/ checksum, the query that produced it - and that metadata is what makes a
/ materialisation AUDITABLE rather than merely RECORDED.
/ .
/ WHY run_id IS AMBIENT AND NOT A PARAMETER
/ .
/ source_version is a required parameter, because an
/ optional filter is one a caller forgets. run_id looks similar and is not.
/ source_version is a CHOICE the caller makes - which release am I recording
/ against - and a wrong choice is silent corruption. run_id is a FACT about
/ the executing process, like recorded_at's .z.p, and there is exactly one
/ right answer at any instant. Threading it through five signatures would
/ give every caller the chance to pass the wrong one, which is a failure mode
/ that does not otherwise exist.
/ .
/ So `current[]` is the single source, and .qetl.coverage.stage_completion reads it.
/ Outside a run it returns the null guid, and that is recorded honestly: a
/ materialisation not attributable to any run is a real state (a direct call
/ from a test, or a repair by hand) and saying so is better than inventing an
/ identity for it.
/ .
/ THE TABLES ARE APPEND-ONLY, EXCEPT ONE ROW'S OUTCOME
/ .
/ `finish` updates the row `begin` wrote - ended_at, status and the run's
/ counts - because a run's outcome is not known when it starts, and appending
/ a second row would make "how many runs were there" ambiguous. That, and the
/ one-off `migrate`, are the only mutations here. Nothing ever deletes.

\d .

/ ---------------------------------------------------------------- SCHEMA

/ The run ledger's columns, in order. One constant in one place: changing the
/ shape is an edit here plus the writer's column list plus require_run_schema,
/ not a hunt through the file. Same discipline as .qetl.coverage.schema.
.qetl.run.run_schema:`run_id`worker`process`host`pid`started_at`ended_at`status,
    `dataset`source_version`range_from`range_to`width,
    `windows_planned`windows_completed`windows_failed`rows_published

/ WHAT A RUN WAS ASKED TO DO, AND WHAT IT DID. The second and third lines
/ above, the same for every bounded worker so one table answers "every
/ backfill, its range, its window width, how it went" without reading each
/ worker's own log. The request - dataset, source_version, the range and the
/ window width - is written by `begin`, so an interrupted run still says what
/ it was doing. The counts are written by `finish`: windows planned,
/ completed and failed, and rows published. A run that never finished keeps
/ nulls there, next to `running`.

/ The shape before those columns. Kept only so require_run_schema can tell an
/ old ledger from a foreign one and name the command that upgrades it.
.qetl.run.previous_schema:`run_id`worker`process`host`pid`started_at`ended_at`status

/ The metadata table's columns, in order.
/ .
/ Long form - one row per fact - rather than one column per kind of fact. The
/ whole point of materialisation metadata is that the metadata a pipeline wants
/ to attach is NOT known in advance: a row count, a min/max, a null fraction,
/ a checksum, the query text. A wide table would need a schema migration per
/ new kind of fact, which is precisely what stops anyone recording one.
/ .
/ The columns are `label` and `text`, not `key` and `value`, because `key`
/ and `value` are q builtins - a column named `value` reads fine in qSQL and
/ then bites the first person who writes a lambda over the table.
/ .
/ `text` is a string rather than a general value, because these facts are
/ heterogeneous by nature and this table's job is to preserve them for a
/ READER, not to compute on them. A general column would let two rows with
/ the same label disagree about that label's type, which is worse for a
/ reader than everything being text.
.qetl.run.meta_schema:`run_id`dataset`range_from`range_to`label`text`recorded_at

/ A run in flight has not ended. Same sentinel discipline as .qetl.coverage's
/ still_current: an ended_at far in the future satisfies every "ended before
/ x" comparison by arithmetic, so no read needs a null branch.
.qetl.run.not_ended:0Wp

/ The status of a run that has begun and not reported an outcome.
/ .
/ A run that dies without calling `finish` keeps this status forever, and
/ that is the intended reading: `running` on a run whose process is gone
/ means "this execution was interrupted", which is exactly what a reader
/ needs to find. Inventing a `crashed` status would require someone to detect
/ the crash, and nothing here can.
.qetl.run.in_flight:`running

/ ---------------------------------------------------------------- TABLES

/ Create the run ledger if absent.
/ @return the ledger table name
/ @eg .qetl.run.init_runs[]
.qetl.run.init_runs:{[]
    if[not `etl_runs in tables `.; `etl_runs set .qetl.run.empty_runs[]];
    `etl_runs}

/ The run ledger's shape, typed and empty: what init_runs creates and what a
/ ledger read from disk is held to, types included (#1101).
/ @return the empty ledger
/ @eg cols .qetl.run.empty_runs[]
.qetl.run.empty_runs:{[] ([] run_id:0#0Ng; worker:`symbol$(); process:`symbol$();
    host:`symbol$(); pid:`int$(); started_at:`timestamp$();
    ended_at:`timestamp$(); status:`symbol$();
    dataset:`symbol$(); source_version:`symbol$(); range_from:`timestamp$();
    range_to:`timestamp$(); width:`timespan$(); windows_planned:`long$();
    windows_completed:`long$(); windows_failed:`long$(); rows_published:`long$())}

/ Create the materialisation metadata table if absent.
/ @return the metadata table name
/ @eg .qetl.run.init_meta[]
.qetl.run.init_meta:{[]
    if[not `etl_run_meta in tables `.; `etl_run_meta set .qetl.run.empty_meta[]];
    `etl_run_meta}

/ The metadata table's shape, typed and empty (#1101).
/ @return the empty table
/ @eg cols .qetl.run.empty_meta[]
.qetl.run.empty_meta:{[] ([] run_id:0#0Ng; dataset:`symbol$();
    range_from:`timestamp$(); range_to:`timestamp$();
    label:`symbol$(); text:(); recorded_at:`timestamp$())}

/ The root run table. Exists so no read below names `etl_runs` bare - inside
/ \d .qetl.run a bare name resolves to .qetl.run.etl_runs, which does not exist, and
/ the read would fail at the point of use rather than here. Same reason
/ .qetl.coverage.ledger exists.
.qetl.run.runs:{[] value `etl_runs}

/ The root metadata table, for the same reason.
/ .
/ NOT named `meta`: that is a q builtin, and shadowing it inside this
/ namespace would break every use of `meta` on a table in this file.
.qetl.run.meta_table:{[] value `etl_run_meta}

/ ------------------------------------------------------------- VALIDATION

/ Check a run ledger this process did not create against the shape above.
/ .
/ Same asymmetry .qetl.coverage.attach draws: a table we just built matches by
/ construction and checking it would only ever confirm itself; a table
/ someone else built is EVIDENCE, and must be validated before a read is
/ trusted.
/ @return 1b when the live shape matches
/ @throws error naming the difference
/ @eg .qetl.run.require_run_schema[]
.qetl.run.require_run_schema:{[]
    live:exec c from 0!meta value `etl_runs;
    absent:.qetl.run.run_schema where not .qetl.run.run_schema in live;
    extra:live where not live in .qetl.run.run_schema;
    if[(asc live)~asc .qetl.run.previous_schema;
        '"require_run_schema: etl_runs predates the run's range and counts - run `uqs job runs upgrade` once"];
    if[count absent;
        '"require_run_schema: etl_runs is missing ",(", " sv string absent),
         " - built to a different shape, and reads here would return nulls"];
    if[count extra;
        '"require_run_schema: etl_runs has unexpected ",(", " sv string extra)];
    .qetl.job.bounded.state.require_types[`etl_runs;value `etl_runs;.qetl.run.empty_runs[]];
    1b}

/ Attach to both tables, validating a shape this process did not create.
/ .
/ The same create-if-absent-and-verify contract .qetl.coverage.attach offers, and the
/ function a worker's init should call. The asymmetry is the point: a table
/ we just built matches by construction, so checking it would only ever
/ confirm itself; a table another process built is evidence, and is validated
/ before a read is trusted.
/ .
/ Niladic and idempotent deliberately - scripts/generate/export_contract_surface.q
/ discovers this tree's tables by calling every niladic `attach` in an owned
/ namespace, so a table reachable only through init_runs/init_meta would be
/ missing from the contract surface and a reconciliation would not compare it.
/ .
/ Both tables are persisted and reloaded here, so `history` and `unfinished`
/ describe every process that has written to this directory rather than only
/ the calling one.
/ @return the two table names
/ @eg .qetl.run.attach[]
.qetl.run.attach:{[]
    existed:`etl_runs in tables `.;
    .qetl.run.init_runs[];
    if[existed; .qetl.run.require_run_schema[]];
    .qetl.run.init_meta[];
    / Pick up what earlier processes recorded. Without this, run_id in the
    / coverage ledger is a key into a table that does not survive the
    / process that wrote it, and unfinished[] cannot see the interrupted
    / runs it exists to find.
    .qetl.run.reload[];
    `etl_runs`etl_run_meta}

/ --------------------------------------------------------- PERSISTENCE

/ Where each table lives between processes - beside the checkpoints and the
/ coverage ledger, for the same reason: save_checkpoint already requires
/ that directory, so persisting here adds no dependency a worker did not
/ already have.
/ @param name `etl_runs or `etl_run_meta
/ @return that table's file path
/ @eg .qetl.run.table_path `etl_runs
.qetl.run.table_path:{[name] (.qetl.job.bounded.state.lock_dir[]),"/",string name}

/ Write both tables to disk. Call only under the lock.
/ .
/ q binary via `set`, like .qetl.coverage.persist: the run ledger carries a guid, an
/ int pid and three timestamps including the 0Wp not_ended sentinel, and a
/ sentinel that came back as a null would make every unfinished[] read wrong.
/ .
/ Both tables are made first if absent. `begin` in a fresh process had made
/ only etl_runs, so etl_runs was written with the new running row and then
/ etl_run_meta threw - leaving a row on disk no `finish` could close, as the
/ run was never made current (#3150).
/ @return the two paths written
.qetl.run.persist:{[]
    .qetl.run.init_runs[];
    .qetl.run.init_meta[];
    .qetl.job.bounded.state.durable_set[.qetl.run.table_path[`etl_runs];.qetl.run.runs[]];
    (.qetl.run.table_path[`etl_runs]; .qetl.run.table_path[`etl_run_meta])}

/ The metadata's tail: the facts recorded since the metadata file was last written, one record per `record`
/ (.qetl.alog, #3567). etl_run_meta only ever gained rows, so it is appended, not rewritten with every run change.
/ @return the tail's path
/ @eg .qetl.run.meta_tail_path[]
.qetl.run.meta_tail_path:{[] .qetl.run.table_path[`etl_run_meta],".tail"}

/ Write the whole metadata table to its file and clear its tail. Call only under the lock: the fold of the tail, and the
/ rewrite after a deletion (retention).
/ @return the metadata file's path
/ @eg .qetl.run.persist_meta[]
.qetl.run.persist_meta:{[]
    .qetl.run.init_meta[];
    .qetl.job.bounded.state.durable_set[.qetl.run.table_path[`etl_run_meta];.qetl.run.meta_table[]];
    .qetl.alog.clear .qetl.run.meta_tail_path[];
    .qetl.run.table_path[`etl_run_meta]}

/ Replace both in-memory tables with what is on disk, if anything is.
/ .
/ Validated on the way in, so a file written by an older version of this
/ tree is refused by name rather than read and silently misinterpreted. No
/ file is not an error: a first run has nothing to reload. An unreadable one
/ is refused, never replaced by its .bak: that lacks the newest `begin` row,
/ which the next persist would then lose for good (#3338, as #3196).
/ @return the two table names
/ @eg .qetl.run.reload[]
.qetl.run.reload:{[]
    / the tail BEFORE the files (see .qetl.reaction.outcomes): a fold writes the metadata file, then clears the tail
    s:.qetl.alog.scan .qetl.run.meta_tail_path[];
    pr:hsym `$.qetl.run.table_path[`etl_runs];
    if[not ()~key pr; `etl_runs set .qetl.job.bounded.state.durable_get_exact["etl_runs";.qetl.run.table_path `etl_runs]; .qetl.run.require_run_schema[]];
    pm:hsym `$.qetl.run.table_path[`etl_run_meta];
    / the metadata table was reloaded unchecked (#1101): names and types now
    if[not ()~key pm;
        `etl_run_meta set .qetl.job.bounded.state.durable_get_exact["etl_run_meta";.qetl.run.table_path `etl_run_meta];
        if[not (asc cols value `etl_run_meta)~asc cols .qetl.run.empty_meta[];
            '"reload: etl_run_meta has columns ",(" " sv string cols value `etl_run_meta)," - expected ",(" " sv string cols .qetl.run.empty_meta[])];
        .qetl.job.bounded.state.require_types[`etl_run_meta;value `etl_run_meta;.qetl.run.empty_meta[]]];
    if[0<count d:.qetl.alog.damage s; .qetl.log.ch.warn[`coverage;"the run metadata's tail is damaged (",d,"): the rest is read, and the next append keeps what it cannot read beside the tail as <tail>.damaged.<k>";enlist[`path]!enlist `$.qetl.run.meta_tail_path[]]];
    if[count s`records;
        .qetl.run.init_meta[];
        / a record already in the file is a fold that stopped before it cleared the tail: read once
        `etl_run_meta insert .qetl.alog.new_rows[.qetl.run.meta_table[];raze s`records]];
    `etl_runs`etl_run_meta}

/ Private: read-modify-write under the run ledger's own mutex.
/ .
/ Its OWN mutex, not .qetl.coverage's: these are different tables, and guarding one
/ with another's lock would serialise writes that never contend while
/ leaving the pair that do unprotected the moment someone changed either.
/ @private
.qetl.run.under_lock:{[f;args] .qetl.job.bounded.state.with_file_lock[`etl_runs;f;args]}

/ ---------------------------------------------------------------- IDENTITY

/ The run currently in flight in THIS process, or the null guid.
/ .
/ Process-local by construction. A run identifies one execution, an execution
/ happens in one process, so a second process reading this would be asking
/ the wrong question - it should read `etl_runs`, which is shared.
.qetl.run.current_run:0Ng

/ The in-flight run's id, or the null guid outside a run.
/ .
/ Callers recording a fact should use this and record what it returns,
/ INCLUDING the null. See this file's header on why a null run_id is an
/ honest answer rather than a missing one.
/ @return the current run id, or 0Ng
/ @eg .qetl.run.current[]
.qetl.run.current:{[] .qetl.run.current_run}

/ Is a run in flight?
/ @return 1b when current[] would return a real id
/ @eg .qetl.run.is_running[]
.qetl.run.is_running:{[] not null .qetl.run.current_run}

/ The current run id, refusing to answer outside a run.
/ .
/ For a caller whose work is meaningless without a run to attribute it to -
/ `record` below. Deliberately distinct from `current`, which answers with a
/ null because coverage genuinely can be staged outside a run.
/ @return the current run id
/ @throws error when no run is in flight
/ @eg .qetl.run.begin[`demo_deals_backfill;()!()]; id:.qetl.run.require_current[]; .qetl.run.release[]; id
.qetl.run.require_current:{[]
    if[not .qetl.run.is_running[];
        '"require_current: no run in flight - begin[] one before recording against it"];
    .qetl.run.current_run}

/ ---------------------------------------------------------------- LIFECYCLE

/ Mint a run id.
/ .
/ NOT `first 1?0Ng`, which is the obvious way to write this and is wrong
/ here. q seeds its random state identically at every process start, so
/ `1?0Ng` yields the SAME guid in every fresh process - measured, not
/ assumed: three separate interpreters each returned
/ 8c6b8b64-6815-6084-0a3e-178401251b68 as their first.
/ .
/ For a process-local id that would be harmless. `etl_coverage` and
/ `etl_runs` are both persisted to disk and reloaded by every worker's
/ attach, so they ARE shared across processes - two backfill processes would
/ stamp different executions with one identity, and `materialisations_of`
/ would merge them.
/ That is worse than the gap it closes: absent attribution is visibly absent,
/ while wrong attribution reads as correct.
/ .
/ Derived from host, pid, wall clock and nanosecond counter instead, so
/ uniqueness comes from things that actually differ between processes rather
/ than from a generator that does not.
/ @return a fresh run id
/ @eg .qetl.run.mint[]
.qetl.run.mint:{[]
    hex:raze string md5 raze string (.z.h;.z.i;.z.p;.z.n);
    "G"$ "-" sv (0 8 12 16 20) _ hex}

/ This process's TorQ name: .qetl.run.proc_name, in process_name.q (#3166 ARCH-2).

/ Private: d's value at k, or `fallback` when d has no k. Presence by `in key`
/ rather than by indexing, because what a dictionary returns for an absent key
/ depends on its value list's prototype.
/ @private
.qetl.run.given:{[d;k;fallback] $[k in key d; d k; fallback]}

/ What `migrate` would do to the run ledger on disk, and why - writing nothing.
/ .
/ THE ONE DECISION about whether etl_runs is absent, current, the previous shape
/ or neither (#1782). `migrate` acts on it and `uqs job runs upgrade --dry-run`
/ prints it; Python used to carry its own copy of the test, which a change to
/ one shape list could leave disagreeing with the other.
/ .
/ Read-only by construction: it takes no lock and creates no directory, so a
/ preview touches no file. A refusal is RETURNED (action `refuse, with its
/ reason) rather than thrown, so a caller can show it; an unreadable file
/ still throws, and that must stay a failure, never "nothing to migrate".
/ @return a dictionary: state (`absent, `current, `previous or `unsupported),
/   needed (1b only when rows would be rewritten), action (`none, `upgrade or
/   `refuse), rows (how many rows `upgrade rewrites, else 0) and refusal (the
/   reason as a string, empty unless action is `refuse)
/ @throws error when the ledger file exists but cannot be read
/ @eg .qetl.run.migration_plan[]  ->  `state`needed`action`rows`refusal!(`absent;0b;`none;0;"")
.qetl.run.migration_plan:{[]
    path:hsym `$.qetl.run.table_path[`etl_runs];
    if[()~key path; :`state`needed`action`rows`refusal!(`absent;0b;`none;0;"")];
    / read as reload reads it: an unreadable file is refused naming the restore, not a bare 'parse
    t:.qetl.job.bounded.state.durable_get_exact["migrate";1_string path];
    c:asc cols t;
    if[c~asc .qetl.run.run_schema; :`state`needed`action`rows`refusal!(`current;0b;`none;0;"")];
    if[c~asc .qetl.run.previous_schema; :`state`needed`action`rows`refusal!(`previous;1b;`upgrade;count t;"")];
    `state`needed`action`rows`refusal!(`unsupported;0b;`refuse;0;
        "migrate: etl_runs is neither the old shape nor the current one - not ours to rewrite")}

/ Upgrade a run ledger written before the range and counts columns.
/ .
/ The one-off a refusing require_run_schema names, as `uqs job runs upgrade`. Old
/ rows get nulls in the new columns - what they were asked to do was never
/ recorded, and inventing it would be worse than saying so. Run once: a
/ ledger already at the current shape is left alone.
/ .
/ The decision is `migration_plan`'s, taken AGAIN inside the lock: a preview
/ shown earlier is never trusted, because another process may have upgraded
/ (or replaced) the ledger since.
/ @return how many rows were upgraded, 0 when there was nothing to do
/ @throws error when the ledger is neither the old shape nor the current one
/ @eg .qetl.run.migrate[]
.qetl.run.migrate:{[]
    path:hsym `$.qetl.run.table_path[`etl_runs];
    if[()~key path; :0];
    .qetl.run.under_lock[{[path]
        plan:.qetl.run.migration_plan[];
        if[`refuse~plan`action; 'plan`refusal];
        if[not plan`needed; :0];
        t:.qetl.job.bounded.state.durable_get_exact["migrate";1_string path];
        t:update dataset:`, source_version:`, range_from:0Np, range_to:0Np, width:0Nn,
            windows_planned:0N, windows_completed:0N, windows_failed:0N, rows_published:0N from t;
        / durably, as every other ledger writer: a plain `set` killed mid-write left a torn
        / file that the upgrade, its preview and every worker then refused (#3389)
        .qetl.job.bounded.state.durable_set[1_string path;.qetl.run.run_schema xcols t];
        count t};
        enlist path]}

/ Begin a run, and make it current.
/ .
/ The row is written at once rather than at `finish`, so a run that dies
/ mid-flight still leaves one. A ledger that recorded only runs that finished
/ would be blind to exactly the executions a reader most wants to find.
/ @param worker the worker this run executes, e.g. `demo_deals_backfill
/ @param spec what it was asked to do: any of dataset, source_version,
/   range_from, range_to and width. Absent keys are recorded as nulls, so a
/   run that is not a windowed backfill still gets a row.
/ @return the new run id
/ @throws error when a run is already in flight in this process
/ @eg .qetl.run.begin[`demo_deals_backfill;`dataset`range_from`range_to`width!(`demo_deals;2026.09.13D00:00;2026.09.15D00:00;1D)]
.qetl.run.begin:{[worker;spec]
    if[.qetl.run.is_running[];
        '"begin: a run is already in flight in this process - finish or release it first"];
    .qetl.run.init_runs[];
    id:.qetl.run.mint[];
    / Written to disk before this call returns, which is the whole point: a
    / run that dies mid-flight has to leave a row behind, and a row that
    / only ever existed in the dead process's memory leaves nothing.
    .qetl.run.under_lock[{[row]
        .qetl.run.reload[];
        `etl_runs insert row;
        .qetl.run.persist[]};
        enlist (id;worker;.qetl.run.proc_name[];.z.h;.z.i;.z.p;.qetl.run.not_ended;.qetl.run.in_flight;
            `symbol$.qetl.run.given[spec;`dataset;`];`symbol$.qetl.run.given[spec;`source_version;`];
            `timestamp$.qetl.run.given[spec;`range_from;0Np];`timestamp$.qetl.run.given[spec;`range_to;0Np];
            `timespan$.qetl.run.given[spec;`width;0Nn];0N;0N;0N;0N)];
    .qetl.run.current_run::id;
    id}

/ Close the current run with an outcome.
/ .
/ Updates the row `begin` wrote rather than appending a second one, so "how
/ many runs were there" has one answer. This is the only mutation in the file.
/ @param status the outcome, e.g. `completed or `failed
/ @param counts what it did: any of windows_planned, windows_completed,
/   windows_failed and rows_published. Absent keys are recorded as nulls.
/ @return the run id that was closed
/ @throws error when no run is in flight, or its row is not in etl_runs
/ @eg .qetl.run.finish[`completed;`windows_planned`windows_completed`windows_failed`rows_published!3 3 0 42]
.qetl.run.finish:{[status;counts]
    id:.qetl.run.require_current[];
    .qetl.run.init_runs[];
    / The inner lambda's parameters are named `target` and `outcome` rather
    / than `id` and `status`: a bare `id` in the where clause would resolve
    / to the run_id column and a bare `status` to the status column, each
    / comparing a column to itself and matching every row. Same trap
    / .qetl.coverage.valid_at documents.
    n:{[counts;k] "j"$.qetl.run.given[counts;k;0N]}[counts] each `windows_planned`windows_completed`windows_failed`rows_published;
    .qetl.run.under_lock[{[target;outcome;n]
        .qetl.run.reload[];
        / closing a row the ledger no longer holds closes nothing (#3338)
        if[not target in exec run_id from .qetl.run.runs[];
            '"finish: run ",string[target]," is not in etl_runs - nothing to close"];
        `etl_runs set update ended_at:.z.p, status:outcome, windows_planned:n 0,
            windows_completed:n 1, windows_failed:n 2, rows_published:n 3
            from .qetl.run.runs[] where run_id=target;
        .qetl.run.persist[]};
        (id;status;n)];
    .qetl.run.current_run::0Ng;
    id}

/ Close the current run, on behalf of the worker that says it owns it.
/ .
/ `finish` closes whatever run is in flight, which is right for a caller that
/ began it and wrong for one that did not: a worker run nested inside another's
/ window (a reaction, #973) finished the OUTER worker's row with its own
/ outcome and counts. This checks the in-flight row names `worker` first and
/ refuses otherwise, closing nothing.
/ @param worker the worker claiming the run
/ @param status the outcome, as for `finish`
/ @param counts the counts, as for `finish`
/ @return the run id that was closed
/ @throws error when no run is in flight, or the run in flight belongs to another worker
/ @eg .qetl.run.begin[`demo_deals_backfill;()!()]; .qetl.run.finish_for[`demo_deals_backfill;`completed;()!()]
.qetl.run.finish_for:{[worker;status;counts]
    id:.qetl.run.require_current[];
    owner:exec first worker from .qetl.run.runs[] where run_id=id;
    if[not worker~owner;
        '"finish_for: run in flight belongs to ",string[owner]," not ",string[worker]," - refusing to close it"];
    .qetl.run.finish[status;counts]}

/ Close, as `failed, the in-flight rows of `worker` whose process is gone: a run of this host, not this
/ process's, whose pid no longer runs - or runs a process that started after the run did (a recycled pid, as the lock layer judges it). Its process died without finishing, and the row would otherwise read
/ `running for good (#3239 COREC-5). The worker's next start calls it, from .qetl.job.bounded.record_orphan.
/ A row of another host is left alone: its pid cannot be checked from here. A row of this process's pid that is not its current run is an orphan too.
/ @param worker the worker
/ @return the run ids closed
/ @eg .qetl.run.close_orphans `demo_deals_backfill
.qetl.run.close_orphans:{[worker]
    .qetl.run.under_lock[{[w;cur]
        .qetl.run.init_runs[];
        .qetl.run.reload[];
        / this process's own pid is alive, but a row of it that is not its current run is a dead process's whose pid came round again (#3537 ETL-9)
        r:select run_id, pid, started_at from .qetl.run.runs[] where worker=w, status=.qetl.run.in_flight, host=.z.h, not run_id=cur;
        / the lock layer's own rule (#2692): a live pid that started after the run began is a newcomer's, not the run's
        gone:{[p;s] $[.qetl.job.bounded.state.pid_alive p; .qetl.job.bounded.state.held_by_newcomer `pid`started!(p;string s); 1b]};
        ids:exec run_id from r where (pid=.z.i) or gone'[pid;started_at];
        if[count ids;
            `etl_runs set update ended_at:.z.p, status:`failed from .qetl.run.runs[] where run_id in ids;
            .qetl.run.persist[]];
        ids};
        (worker;.qetl.run.current[])]}

/ Abandon the current run without recording an outcome.
/ .
/ For a caller that must clear process-local state - a test's teardown -
/ without claiming the run ended. The row keeps `running`, which is the
/ truth: nothing observed it finish.
/ @return the run id that was released, or 0Ng when none was in flight
/ @eg .qetl.run.release[]
.qetl.run.release:{[]
    id:.qetl.run.current_run;
    .qetl.run.current_run::0Ng;
    id}

/ ---------------------------------------------------------------- METADATA

/ Private: one metadata value as text.
/ .
/ -3! rather than `string`, because string on a list or dict produces a
/ nested result that does not fit one cell, while -3! always yields a single
/ readable string. Two types bypass it: a string passes through unchanged so
/ it does not acquire a layer of quotes on every round trip - a char atom too,
/ as the one-character string it is (#2598) - and a symbol
/ atom is stringified plainly, because -3! would render `v1 as "`v1" and the
/ backtick is noise to every reader of this column.
/ .qf.util.full, not -3!: run facts are PERSISTED, and -3! cut them at the
/ console width (#605).
/ @private
.qetl.run.as_text:{[v] $[10h=abs type v; (),v; -11h=type v; string v; .qf.util.full v]}

/ Attach metadata to one materialisation.
/ .
/ Keyed by the run AND the window, because the same window materialised by
/ two runs has two sets of facts about it, and a reader comparing them is
/ doing exactly what run identity exists to allow.
/ .
/ Values are stringified here rather than at each call site, so a caller
/ passes the natural q value (a long, a timestamp, a float) and the table
/ stays uniform.
/ @param dataset the dataset materialised
/ @param range_from window start
/ @param range_to window end, exclusive
/ @param facts a dict of symbol labels to values
/ @return the number of facts recorded
/ @throws error when no run is in flight, facts is not a symbol-keyed dict,
/   or the interval is empty/reversed
/ @eg .qetl.run.begin[`demo_deals_backfill;()!()]; .qetl.run.record[`demo_deals;2026.09.13D00:00;2026.09.14D00:00;(enlist `rows)!enlist 42]; .qetl.run.release[]
.qetl.run.record:{[dataset;range_from;range_to;facts]
    id:.qetl.run.require_current[];
    if[not 99h=type facts;
        '"record: facts must be a dictionary of symbol labels to values"];
    ks:key facts;
    if[not 11h=abs type ks;
        '"record: facts labels must be symbols"];
    .qetl.coverage.require_interval[range_from;range_to];
    .qetl.run.init_meta[];
    n:count ks;
    .qetl.run.under_lock[{[rows]
        .qetl.run.reload[];
        t:flip `run_id`dataset`range_from`range_to`label`text`recorded_at!rows;
        .qetl.run.persist[];
        .qetl.alog.append[.qetl.run.meta_tail_path[];t];
        `etl_run_meta insert rows;
        if[.qetl.alog.max_tail<=(.qetl.alog.scan .qetl.run.meta_tail_path[])`n; .qetl.run.persist_meta[]]};
        enlist (n#id;n#dataset;n#range_from;n#range_to;
                ks;.qetl.run.as_text each value facts;n#.z.p)];
    n}

/ ------------------------------------------------------------------- READ

/ Every run recorded, newest first.
/ @return the run ledger, newest first
/ @eg .qetl.run.history[]
.qetl.run.history:{[]
    .qetl.run.init_runs[];
    `started_at xdesc .qetl.run.runs[]}

/ One run's row.
/ @param id the run id
/ @return that run's row, or an empty table when the id is unknown
/ @eg .qetl.run.of_run[.qetl.run.current[]]
.qetl.run.of_run:{[id]
    .qetl.run.init_runs[];
    target:id;
    select from .qetl.run.runs[] where run_id=target}

/ The runs that did not finish what they were asked: every one but those that
/ ended completed or idle.
/ .
/ Those still in flight, which on a shared ledger includes runs whose process
/ has since died - an interrupted execution is one a reader needs to find, and
/ nothing else records it - and those that ended with work left: stopped,
/ partial or failed (#2950). A stopped run's "the same command again does the
/ rest" is advice to find the run first, and only `running` was listed.
/ @return the unfinished runs, newest first as history lists them
/ @eg .qetl.run.unfinished[]
.qetl.run.unfinished:{[]
    .qetl.run.init_runs[];
    finished:`completed`idle;
    `started_at xdesc select from .qetl.run.runs[] where not status in finished}

/ Every fact recorded against one run.
/ @param id the run id
/ @return the metadata rows for that run
/ @eg .qetl.run.facts_of[.qetl.run.current[]]
.qetl.run.facts_of:{[id]
    .qetl.run.init_meta[];
    target:id;
    select from .qetl.run.meta_table[] where run_id=target}

/ Every fact recorded about one materialisation, across all runs.
/ .
/ The cross-run view: one window materialised twice, with both sets of facts
/ side by side. That comparison is the question run identity was added to
/ make askable.
/ @param dataset the dataset
/ @param range_from window start
/ @param range_to window end, exclusive
/ @return the metadata rows for that window, from any run
/ @eg .qetl.run.facts_about[`demo_deals;2026.09.13D00:00;2026.09.14D00:00]
.qetl.run.facts_about:{[dataset;range_from;range_to]
    .qetl.run.init_meta[];
    ds:dataset; rf:range_from; rt:range_to;
    select from .qetl.run.meta_table[] where dataset=ds, range_from=rf, range_to=rt}

\d .
