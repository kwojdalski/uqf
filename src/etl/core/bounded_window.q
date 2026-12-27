/ bounded_window.q - one window of a bounded run, fetch to publish (.qetl.job.bounded).
/ .
/ Split from bounded_worker.q, held to its line budget (q-module-size, #3575): a pure move. The
/ stages that can fail a window, in order (window_stages), the failure path, the facts a
/ published window records and the cursor check. Loaded AFTER bounded_worker.q and after
/ bounded_ready.q, whose stage_ready window_stages holds the value of.

\d .
/ Private: run a worker's declared data-quality check over one batch.
/ .
/ Returns the FAILURES, so an empty result means the batch passed - the same
/ convention .qf.mkt.summarize_checks already uses, and reusing it means a
/ worker can hand that function's output straight back with no adapter.
/ .
/ A worker that declares no check returns no failures. That is deliberate:
/ the framework does not force a check, because a check written to satisfy a
/ requirement rather than to catch something is worse than none - it reads as
/ protection while asserting nothing. What the framework does guarantee is
/ that a check, once declared, is unskippable.
/ .
/ The check runs in DRY RUN too. It reads the batch and publishes nothing, so
/ suppressing it would only hide the one signal a dry run could give about
/ the data - and "would this have published garbage" is exactly what a dry
/ run is for.
/ @param worker the worker's name
/ @param batch the fetched rows, before publication
/ @return a table of failures, empty when the batch is acceptable
/ @throws error when a declared check is not callable, or returns a
/   non-table, naming the worker
/ @private
.qetl.job.bounded.run_check:{[worker;batch]
    cfg:.qetl.job.bounded.def worker;
    if[not `check in key cfg; :.qetl.job.bounded.no_failures[]];
    c:cfg`check;
    if[(::)~c; :.qetl.job.bounded.no_failures[]];
    if[not .qetl.declared.callable c;
        '"run_check: ",string[worker],"'s check must be a function taking the batch"];
    r:c batch;
    / A check that returns something other than a table is refused rather
    / than truthiness-tested: `if[count r]` on a stray atom would pass or
    / fail on the value's LENGTH, which is a plausible wrong answer.
    if[not .Q.qt r;
        '"run_check: ",string[worker],"'s check must return a table of failures - an empty one means the batch passed"];
    r}

/ The empty failure table, so every path returns one shape - and what a
/ worker's quality check returns when a batch passes (docs/guides/new-pipeline.md).
/ @return an empty table of check, status and detail
.qetl.job.bounded.no_failures:{[] ([] check:`symbol$(); status:`symbol$(); detail:())}

/ Private: one window, end to end - fetch, transform, check, publish, record.
/ .
/ Accumulates into the worker's own `progress` rather than returning, because
/ a q lambda does not close over an enclosing local and `each` over windows
/ needs somewhere to put the totals.
/ @param worker the worker's name
/ @param w a row carrying range_from and range_to
/ @return 1b when the window completed, 0b when it failed and the run
/   should continue with the next one
/ @private
.qetl.job.bounded.do_window:{[worker;w]
    / Everything logged while this window runs - the fetch, its requests,
    / the transform, a sidecar's own stages, the write - carries the run,
    / worker and window, and the scope ends with the window, thrown or not.
    run:.qetl.run.current[];
    ctx:(`worker`range_from`range_to!(worker;w`range_from;w`range_to)),
        $[null run; ()!(); enlist[`run]!enlist run];
    .qetl.job.bounded.metrics.after[worker;.qetl.job.bounded.metrics_progress worker;.qetl.log.with_context[ctx;.qetl.job.bounded.window_body;(worker;w)]]}

/ Private: one window, fetch to publish - do_window's body, inside its log
/ context.
/ .
/ The stages that can fail a window run in order from window_stages, each
/ taking and returning the window's state. The first to fail stops the rest,
/ and window_failed is the one place a failure is logged and counted - so a
/ new stage is a new row there, not a fifth copy of the failure path. What a
/ published window does next stays inline below: it is a sequence, not a
/ list of gates.
/ @param worker the worker's name
/ @param w the window, a dict of range_from and range_to
/ @return 1b when the window was published, 0b when it failed
/ @private
.qetl.job.bounded.window_body:{[worker;w]
    cfg:.qetl.job.bounded.def worker;
    .qetl.log.ch.dbg[`lifecycle;"window start";(enlist[`worker]!enlist worker),`range_from`range_to!(w`range_from;w`range_to)];
    / The null key keeps the state a general dictionary whatever is added.
    s:{[worker;s;stage] $[`failed in key s; s; stage[worker;s]]}[worker]/[
        (``cfg`window)!(::;cfg;w);
        value .qetl.job.bounded.window_stages];
    if[`failed in key s; :.qetl.job.bounded.window_failed[worker;w;s`failed]];
    out:s`batch;
    r:s`result;
    .qetl.log.ch.dbg[`lifecycle;"window published";
        (enlist[`worker]!enlist worker),`range_from`range_to`rows`dry_run!(w`range_from;w`range_to;r`rows_published;r`dry_run)];
    / Materialisation metadata, recorded HERE rather than in
    / finish_window because this is the only place the batch itself is in
    / hand - finish_window receives a niladic publisher, not rows.
    .qetl.job.bounded.record_facts[worker;cfg;w;out;r,enlist[`fetched]!enlist s`fetched];
    / THE PUBLICATION EVENT (.qetl.reaction). One place rows enter a dataset on this
    / path, so this is where downstream work hears about it - with the range
    / in hand, rather than a timer discovering it later by diffing coverage.
    / .
    / After record_facts, so a reaction reading the materialisation sees it.
    / Suppressed on a dry run, which published nothing: firing there would
    / make a rehearsal trigger real downstream work.
    / .
    / A refusal to queue is logged, not thrown (it was swallowed whole, #3166 ARCH-7): the rows are written, and
    / failing the window now would re-run a published one. react.q always loads with this file (src/etl/init.q).
    if[.qetl.job.bounded.runtime.allows`notify_reactions;
        / What the target holds for the window - read by announce, from last_batch (the write's fold, #2879)
        / - and the IO manager go with it: a reaction reads what was published, and writes its own output
        / where this worker wrote - no root table to read back under .qetl.io.hdb (#541).
        .qetl.job.bounded.announce[worker;w;.qetl.job.bounded.read_state[worker;`last_batch]]];
    .qetl.job.bounded.write_state[worker;`progress;
        @[@[@[@[.qetl.job.bounded.read_state[worker;`progress];`windows_completed;+;1];`rows_published;+;r`rows_published];`rows_fetched;+;s`fetched];
          `cursor;.qetl.job.bounded.advanced_to[worker];.qetl.window_order.cursor[w`range_from;w`range_to]]];
    / FINISH WHAT IS BEHIND THIS WINDOW. Windows run in order, so a store can
    / finish whatever lies wholly before this one's end now rather than at
    / the run's end - the HDB writer sorts those partitions, and its on_ready
    / lets the deployment make them queryable while the run goes on. After
    / the cursor and coverage, so nothing is shown that the run has not
    / recorded. A no-op for a manager without flush, and on a dry run, which
    / wrote nothing. Newest first, everything written is finished (window_order.q).
    if[.qetl.job.bounded.runtime.allows`finish_store; .qetl.io.flush[.qetl.io.for_cfg cfg;.qetl.window_order.flush_upto w`range_to]];
    .qetl.hb.beat_window[worker];
    1b}

/ Private: a stage's failure - the message window_failed logs, and the fields
/ it logs after the window's range.
/ @private
.qetl.job.bounded.failed_with:{[s;message;fields] @[s;`failed;:;`message`fields!(message;fields)]}

/ Private: the one failure path for a window.
/ .
/ ERROR, not a throw: a failed window is terminal for that window and the run
/ continues. Nothing is published, no coverage is staged, and the next run
/ plans the window again because coverage never claimed it. Recording it with
/ the window and the stage's own fields is what makes "which windows failed
/ and why" answerable from the log rather than from a debugger.
/ @return 0b, do_window's answer for a failed window
/ @private
.qetl.job.bounded.window_failed:{[worker;w;f]
    .qetl.log.ch.err[`lifecycle;f`message;(enlist[`worker]!enlist worker),(`range_from`range_to!(w`range_from;w`range_to)),f`fields];
    .qetl.job.bounded.write_state[worker;`progress;@[.qetl.job.bounded.read_state[worker;`progress];`windows_failed;+;1]];
    0b}

/ Private: note what a window's fetch read, for a worker that spares by it (spare_unread, bounded_conflict.q): how many primary rows, and the
/ options its write takes. For rows spared by their life, the days read are judged by the plant's `time` where the source carries it: a row
/ stamped before midnight and filed after it is no sign that the day before was read.
/ @private
.qetl.job.bounded.runtime.note_read:{[worker;w;fetched]
    cfg:.qetl.job.bounded.def worker;
    if[0=count c:cfg`spare_unread; :(::)];
    src:.qetl.source.def cfg`source;
    filed:{[tc;t] $[`time in cols t; t`time; tc in cols t; t tc; `timestamp$()]}[src`time_column];
    opts:$[.qetl.job.bounded.runtime.spares_by_life cfg;
        `life_columns`read_spans!(c;.qetl.job.bounded.runtime.spans_of[raze filed each $[98h=type fetched; enlist fetched; value fetched];w[`range_from]-.qetl.source.read_margin cfg`source]);
        `subject`names`in_place!(c;c inter src`columns;0=count src`supporting)];
    .qetl.job.bounded.write_state[worker;`source_read;`rows`opts!(count .qetl.source.primary[cfg`source;fetched];opts)];}

/ Private: the spans of the plant days some instants fall on, from where the read began.
/ @private
.qetl.job.bounded.runtime.spans_of:{[times;read_from]
    days:asc distinct .qetl.io.scoped_day_of times where not null times;
    starts:`timestamp$.qetl.io.plant_day_start each days;
    ([] range_from:starts|read_from; range_to:`timestamp$.qetl.io.plant_day_start each 1+days)}

/ Private: the strategy a window is written under once what it read is known: `upsert in place of the worker's own `replace when
/ the source had no primary row in it (spare_unread).
/ @private
.qetl.job.bounded.runtime.unread_strategy:{[worker;strategy]
    if[(not `replace=strategy) or not .qetl.job.bounded.runtime.sparing worker; :strategy];
    $[0=(.qetl.job.bounded.read_state[worker;`source_read])`rows; `upsert; strategy]}

/ Private: does a worker's `replace spare what it cannot make again? Not under an operator's own on_conflict.
/ @private
.qetl.job.bounded.runtime.sparing:{[worker] (0<count (.qetl.job.bounded.def worker)`spare_unread) and 0=count .qetl.cfg.raw `on_conflict}

/ Private: the options a sparing `replace takes, none otherwise. A window a fixture run wrote is cleared whole.
/ @private
.qetl.job.bounded.runtime.unread_opts:{[worker;strategy;w]
    if[(not `replace=strategy) or not .qetl.job.bounded.runtime.sparing worker; :()!()];
    if[.qetl.job.bounded.runtime.fixture_claimed[worker;w]; :()!()];
    / the subjects the transform saw end are known only now, and are read once it has run
    / shortcut: every ended order of the days read goes with each chunk (66 MB for 8 days of 200,000 orders); send it once when such a venue is written to a remote receiver
    done:(.qetl.job.bounded.def worker)`settled;
    ((.qetl.job.bounded.read_state[worker;`source_read])`opts),$[(::)~done; ()!(); enlist[`settled]!enlist done[]]}

/ Private: FETCH the window from the source, through the worker's own fetch so
/ an override still applies. A fetch that gave up carries its classified kind
/ and the attempts it made.
/ @private
.qetl.job.bounded.stage_fetch:{[worker;s]
    w:s`window;
    f:.qetl.job.bounded.own[worker;`fetch][w`range_from;w`range_to];
    if[`failed~f`state;
        :.qetl.job.bounded.failed_with[s;"window failed";`kind`attempts`error!(f`kind;f`attempts;f`error)]];
    .qetl.job.bounded.runtime.note_read[worker;w;f`result];
    @[s;`batch`fetched;:;(f`result;count .qetl.source.primary[(s`cfg)`source;f`result])]}

/ Private: TRANSFORM, between fetch and the quality gate, so the gate judges
/ the rows that will actually be published. A throwing transform fails the
/ window like a failed fetch.
/ @private
.qetl.job.bounded.stage_transform:{[worker;s]
    out:@[.qetl.job.bounded.transform_window[worker;s`window;];s`batch;{[e] (`transform_failed;e)}];
    if[(0h=type out) and `transform_failed~first out;
        :.qetl.job.bounded.failed_with[s;"window failed transform";`transform`error!((s`cfg)`transform;last out)]];
    @[s;`batch;:;out]}

/ Private: the DATA QUALITY GATE, between transform and publish.
/ .
/ Before this existed the sequence was fetch, publish, record coverage as
/ complete - so a window of nulls, or one with every price at zero, was
/ recorded as covered and read as published forever. The ledger could record
/ a lie, and nothing anywhere would say so.
/ .
/ A failed check fails the window like a failed fetch. That is the behaviour
/ that makes a check safe to add to an existing worker - the worst case is
/ work redone, never data lost and never a gap silently marked complete. A
/ check that is not a function, or returns no table, still throws: that is
/ the worker's bug, not the window's data.
/ @private
.qetl.job.bounded.stage_check:{[worker;s]
    bad:.qetl.job.bounded.run_check[worker;s`batch];
    if[count bad;
        :.qetl.job.bounded.failed_with[s;"window failed data quality";`failures`detail!(count bad;.qf.util.full bad)]];
    s}

/ Private: PUBLISH the batch through finish_window, which owns the dry-run
/ gate and stages coverage.
/ .
/ The publish function is NILADIC by finish_window's contract, and a
/ fully-applied projection in q is a CALL rather than a deferred one - so the
/ batch goes through the worker's own `last_batch` global and the niladic
/ reads it. Building the argument any other way would publish before the
/ dry-run gate could suppress it. `last_window` is the window publish writes
/ into, for a strategy that acts on a range (`replace clears what the target
/ held inside it).
/ .
/ A publish that throws - an on_conflict `fail, a row the store refuses -
/ fails THIS window and the run goes on. It used to end the run. A write that
/ got partway is safe to repeat under the default `upsert, which is what
/ makes failing just the window sound.
/ @private
.qetl.job.bounded.stage_publish:{[worker;s]
    cfg:s`cfg; w:s`window;
    .qetl.job.bounded.write_state[worker;`last_batch;s`batch];
    .qetl.job.bounded.write_state[worker;`last_window;`range_from`range_to!(w`range_from;w`range_to)];
    r:@[{[a] (1b;.qetl.job.bounded.runtime.finish_window . a)};
        (worker;cfg`dataset;cfg`partition;.qetl.job.bounded.spec worker;w`range_from;w`range_to;.qetl.job.bounded.publish_pending[worker]);
        {[e] (0b;e)}];
    if[not first r; :.qetl.job.bounded.failed_with[s;"window failed to publish";enlist[`error]!enlist last r]];
    @[s;`result;:;last r]}

/ Private: the stages that can fail a window, in the order they run. Each is
/ {[worker;s]} over the window's state - `cfg, `window, and what the stages
/ before it added - and returns that state with its own result added, or
/ failed_with's failure. Defined after them, because it holds their values.
/ @private
.qetl.job.bounded.window_stages:`fetch`ready`transform`check`publish!(.qetl.job.bounded.stage_fetch;.qetl.job.bounded.stage_ready;.qetl.job.bounded.stage_transform;.qetl.job.bounded.stage_check;.qetl.job.bounded.stage_publish)

/ Private: attach this window's metadata to the materialisation.
/ .
/ Two sources, deliberately separated:
/ .
/   framework facts   rows, source_version, dry_run, fetched (the primary input's
/                     rows read, HDB-6) - true of every materialisation, knowable
/                     without reading a column, so no worker must remember them.
/   declared facts    whatever the worker's optional `facts` function
/                     returns for this batch. Anything needing to know what
/                     a column MEANS lives here, because the framework
/                     cannot know it.
/ .
/ A failure in a worker's own facts function must not fail the window. The
/ rows are already published and the coverage already staged at this point,
/ so throwing here would turn a successful materialisation into a failed one
/ over a metadata bug - exactly backwards. The failure is logged instead, so
/ it is visible without being fatal.
/ .
/ The whole call is protected for the same reason begin_run is: run.q may not
/ be loaded under a minimal loader, and metadata is an addition rather than a
/ precondition.
/ @private
.qetl.job.bounded.record_facts:{[worker;cfg;w;batch;r]
    framework:`rows`source_version`dry_run`fetched!  / a dry run's rows: those it would publish (#2951)
        ($[r`dry_run; count batch; r`rows_published];(.qetl.job.bounded.spec worker)`source_version;r`dry_run;$[`fetched in key r; `long$r`fetched; 0Nj]);
    declared:$[(::)~cfg`facts;
        ()!();
        @[{[f;b] f b}[cfg`facts;];batch;
          {[worker;w;e]
            .qetl.log.ch.err[`lifecycle;"facts function failed";
                (enlist[`worker]!enlist worker),`range_from`range_to`error!(w`range_from;w`range_to;e)];
            ()!()}[worker;w]]];
    / keyed by anything but symbols, record refuses it, and took the framework's facts with it (#2597)
    if[not $[99h=type declared; (0=count declared) or 11h=abs type key declared; 0b];
        .qetl.log.ch.err[`lifecycle;"facts function returned a non-dictionary or one not keyed by symbols";(enlist[`worker]!enlist worker),`range_from`range_to!(w`range_from;w`range_to)];
        declared:()!()];
    / A dry run computes the facts - "what would this window have recorded"
    / is worth seeing - and records none of them.
    if[not .qetl.job.bounded.runtime.allows`record_facts;
        :.qetl.log.ch.info[`lifecycle;"dry run - facts not recorded";
            (enlist[`worker]!enlist worker),`range_from`range_to`facts!(w`range_from;w`range_to;framework,declared)]];
    @[{[a] .qetl.run.record . a};
      (cfg`dataset;w`range_from;w`range_to;framework,declared);
      {[worker;w;e] .qetl.log.ch.err[`lifecycle;"run facts not recorded";(enlist[`worker]!enlist worker),`range_from`range_to`error!(w`range_from;w`range_to;e)]}[worker;w]]}

/ Private: the new cursor, refusing any move that is not strictly the way the run goes -
/ forward, or back for a newest-first run (window_order.q, #3456).
/ .
/ The order no longer decides what gets filled: coverage plans every gap (#1648), where
/ plan[] once took this cursor as a lower bound and a window done out of order hid those
/ behind it for good. The check stays because such a cursor still means a window was done
/ out of the order the plan gave - a bug worth refusing loudly.
/ @throws error when the cursor would stand still or move against the run's order
/ @private
.qetl.job.bounded.advanced_to:{[worker;current;next_cursor]
    if[not .qetl.window_order.advances[current;next_cursor];
        '"cursor for ",string[worker]," would move from ",string[current]," to ",string[next_cursor],
         " in a run that goes ",string[.qetl.window_order.current[]]," - a window was done out of the planned order"];
    next_cursor}

/ Private: a NILADIC publisher for one worker's pending batch. A projection
/ with its last argument still missing, so finish_window's dry-run gate can
/ choose not to call it at all.
/ `unused`, not `_`: an underscore parameter makes the application throw
/ `'match`, because `_` is q's DROP/CUT operator rather than an ordinary
/ name. It parses and even projects without complaint, then fails only when
/ applied - so the first draft of this file loaded cleanly, planned windows
/ correctly, and failed on the first publish with a bare `'match` naming
/ nothing. Eighth reserved-name class here, and the first that is
/ punctuation rather than a word.
/ @private
.qetl.job.bounded.publish_pending:{[worker] .qetl.job.bounded.publish_last_batch[worker;]}

.qetl.job.bounded.publish_last_batch:{[worker;unused] .qetl.job.bounded.runtime.retire_fixture_claims[worker;.qetl.job.bounded.own[worker;`publish] .qetl.job.bounded.read_state[worker;`last_batch]]}

\d .
