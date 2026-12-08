/ react.q - recompute a dataset when the one it reads is published (.qetl.reaction).
/ .
/ "When this table updates, that one should update too." The streaming half of
/ this tree has always worked that way - a tickerplant pushes and a subscriber
/ recomputes - while the bounded half had no equivalent: a worker published its
/ window and nothing downstream heard about it.
/ .
/ WHY NOT A TIMER, WHICH IS THE OBVIOUS ANSWER
/ .
/ A timer polling the coverage ledger would work, and it is the wrong shape.
/ It asks "has anything changed?" on a clock and mostly hears no; it learns
/ that something changed but not WHAT, so it has to diff the ledger to find
/ the range; and it is late by up to one interval, always.
/ .
/ The writer already knows all of it. There is exactly one place rows enter a
/ dataset on this path - .qetl.job.bounded.do_window, after finish_window has recorded the
/ materialisation - so that is where a publication announces itself, with the
/ range it covered in hand. Nothing polls and nothing can be missed.
/ .
/ A timer is still right for the OTHER question, which is not this one:
/ crypto_markout1 recomputes when enough TIME has passed rather than when data
/ arrived, and no publication event can tell it that.
/ .
/ WHAT A REACTION IS, AND WHAT IT DELIBERATELY IS NOT
/ .
/ A reaction is (dataset; name; handler): when `dataset` gains rows over a
/ range, call handler[dataset; range_from; range_to].
/ .
/ It is NOT "the framework runs the downstream worker for you". .qetl.dag knows
/ which jobs read a dataset, and that is a genuine dependency - but running a
/ bounded worker needs a source_version, which is a DECISION about which
/ release of the upstream data this run claims, and no framework can
/ invent one. So the graph says who is interested and the handler says what to
/ do, and the thing that cannot be derived is written down by the person who
/ knows it. `.qetl.reaction.dag_consumers` is here to make that wiring obvious.
/ .
/ THREE PROPERTIES THIS FILE EXISTS TO HOLD
/ .
/   QUEUED, NEVER RECURSIVE. A handler that publishes will notify again, from
/   inside the first notify. Running that immediately would nest a whole
/   downstream run inside one upstream window and, on a cycle, recurse until
/   the stack gave out. Notifications are appended to a queue and drained by
/   whichever call is already draining, so a cascade is a LOOP at one level.
/ .
/   A FAILING REACTION NEVER FAILS THE PUBLICATION. The rows are already
/   written and the coverage already staged when a reaction runs. Throwing
/   here would turn a successful materialisation into a failed one over a
/   downstream bug - exactly backwards, and the same reasoning record_facts
/   already follows. Failures are recorded in `history` and logged. The RUN
/   is another matter: one that leaves a reaction owed ends `partial
/   (.qetl.job.bounded.owed_reactions, #632), so the stale derived dataset
/   is red to Airflow and the browser, and the next run repays it.
/ .
/   HANDLERS RUN AT LEAST ONCE, so they must be idempotent. "Nothing can be
/   missed" is bought with repetition: a process killed between a handler's
/   writes and its `ok` record fires it again on the next run, and a replay
/   fires every reaction for the dataset, not only the owed one. A handler
/   writes its window's output so that writing it twice leaves what writing
/   it once did - .qetl.reaction.write replaces a window for exactly this.
/   A replay also RE-FETCHES the window from the source, so a source that
/   changed since shows the handler its rows now, not the first attempt's.
/ .
/   A CASCADE TERMINATES. The same publication - (dataset; partition;
/   source_version; range) - is not dispatched twice within one drain, and `max_depth` bounds how far a chain may travel. A
/   cycle in the graph therefore stops rather than spinning - .qetl.dag.check_acyclic
/   refuses a cycle among DECLARED outputs when src/etl/init.q finishes loading
/   (not at `register`), but a handler can always publish anywhere.

\d .

/ ------------------------------------------------------------ REGISTRY

/ dataset -> table of (name; handler).
.qetl.reaction.reactions:(`symbol$())!();

/ Private: the empty reaction table, so every path has one shape.
/ .
/ `outputs` is what this reaction writes and `derived` says where that claim
/ came from - see `on` and `on_worker`.
/ @private
.qetl.reaction.no_reactions:{[] ([] name:`symbol$(); handler:(); outputs:(); derived:`boolean$(); revision:`symbol$())}

/ How far a chain of reactions may travel before it is refused.
/ .
/ A publication that triggers a job that publishes is depth 1, its own
/ downstream depth 2. Eight is far past any graph this tree has (the longest
/ real chain is two) and short enough that a runaway stops promptly.
.qetl.reaction.max_depth:8

/ Register a reaction: when `dataset` gains rows, call `handler`.
/ .
/ Re-registering the same (dataset; name) REPLACES its handler rather than
/ adding a second, so reloading a file during development is not a failure -
/ the posture .qetl.dag.register and .qetl.job.bounded.define already take.
/ .
/ WHAT THIS REACTION WRITES IS ASSERTED, NOT DERIVED, and the registry records
/ that. dag.q's rule is "derive, never re-declare", and it holds because a
/ worker's inputs and outputs come from the source declaration and therefore
/ cannot disagree with what it does. A handler is an arbitrary lambda that
/ could write anywhere, so `outputs` here is a CLAIM about it - which is worth
/ having (it puts the reaction in the graph, where a cycle is refused when the
/ declarations finish loading - .qetl.dag.check_acyclic, not `register` -
/ rather than surviving until max_depth stops it at runtime) but
/ is not the same kind of fact. `derived` is 0b for these, so a reader of the
/ graph can tell which edges were checked and which were promised. Use
/ `on_worker` where the answer IS derivable.
/ @param dataset the dataset whose publication fires this, as a symbol
/ @param nm a name for this reaction, unique per dataset
/ @param handler a function taking (dataset; range_from; range_to)
/ @return the reaction's name
/ @throws error when the handler is not a 3-argument function, or when no
/   bounded worker fills `dataset` (see `fillable`)
/ @eg .qetl.reaction.on[`demo_deals;`rebuild_positions;{[ds;f;t] .qf.port.rebuild[f;t]}]
/ `nm`, not `name`: inside the where-clause below BOTH sides of a comparison
/ written `name~/:name` resolve to the COLUMN, so the filter matched nothing
/ and re-registering appended a second handler instead of replacing the
/ first - measured, not theorised. A parameter that shares a column's name
/ is the trap microstructure.q's quotes_for_sym names around.
.qetl.reaction.on:{[dataset;nm;handler]
    .qetl.reaction.require_handler[dataset;nm;handler];
    .qetl.reaction.register[dataset;nm;handler;`$();0b]}

/ Private: what every reaction's arguments must satisfy, wherever registered.
/ .
/ Arity is checked HERE, not at the first publication: a reaction registered
/ with the wrong shape would otherwise fail only when the upstream job next
/ ran, which may be hours later and is attributed to that job rather than to
/ this wiring.
/ @private
.qetl.reaction.require_handler:{[dataset;nm;handler]
    if[not -11h=type dataset; '"on: dataset must be a symbol"];
    if[not -11h=type nm; '"on: name must be a symbol"];
    if[not .qetl.declared.callable handler;
        '"on: ",string[nm]," must be a function taking (dataset;range_from;range_to)"];
    if[(.qetl.declared.lambda handler) and not 3=count (value handler) 1;
        '"on: ",string[nm]," must take exactly 3 arguments (dataset;range_from;range_to)"];
    1b}

/ Register a reaction that writes a dataset it declares.
/ .
/ The same as `on`, plus what the handler writes, so the reaction becomes a
/ node in the job graph rather than a terminal one. Asserted rather than
/ derived - see `on`.
/ @param outputs the dataset(s) this handler writes, as a symbol or vector
/ @throws error when outputs is not a symbol or symbol vector, or when no
/   bounded worker fills `dataset`
/ @eg .qetl.reaction.on_writing[`demo_deals;`rebuild_positions;`positions;{[ds;f;t] count select from demo_deals where deal_time>=f, deal_time<t}]
.qetl.reaction.on_writing:{[dataset;nm;outputs;handler]
    .qetl.reaction.require_handler[dataset;nm;handler];
    if[not 11h=abs type outputs;
        '"on_writing: ",string[nm],"'s outputs must be a symbol or symbol vector naming what it writes"];
    .qetl.reaction.register[dataset;nm;handler;(),outputs;0b]}

/ Register a reaction that runs a REGISTERED WORKER over the published range.
/ .
/ The case where the graph edge is derivable. The worker runs IN THIS PROCESS,
/ so it has limits `on` does not (#973):
/ .
/   - Plain q only. Under TorQ one process belongs to one bounded worker
/     (.qetl.job.bounded.claim_process), and a reaction fires inside the
/     publishing worker's own process, so it could never be admitted.
/     Registration refuses there; run the downstream worker as its own
/     process instead.
/   - It runs as its OWN run, inside the publisher's window. The publisher's
/     run and reaction drain are set aside for the duration and put back (even when the worker
/     throws), so the worker gets its own etl_runs row, run id and coverage
/     attribution and the publisher's row records the publisher's outcome.
/     The run ledger refuses to close a row for a worker that did not open it
/     (.qetl.run.finish_for) as a second line of defence.
/ .
/ A bounded worker already declares its target through its source, so what
/ this reaction writes is read from .qetl.job.bounded rather than asserted: the entry in
/ the graph cannot disagree with what the worker does, and `derived` is 1b.
/ .
/ `spec_fn` supplies the one thing that genuinely cannot be derived - the
/ run specification, whose `source_version` is a DECISION about which release
/ of the upstream data this run claims. It is called with the
/ published range and must return the dict .qetl.job.bounded.init takes.
/ @param dataset the upstream dataset whose publication fires this
/ @param worker a worker registered with .qetl.job.bounded.define
/ @param spec_fn a function (range_from;range_to) -> the run specification
/ @return the reaction's name, which is the worker's name
/ @throws error when the worker is not registered, spec_fn is not binary,
/   no bounded worker fills `dataset`, or this is a TorQ process
/ @eg .qetl.reaction.on_worker[`imported_trades;`demo_deals_backfill;{[f;t] `source_version`range_from`range_to!(`v1;f;t)}]
.qetl.reaction.on_worker:{[dataset;worker;spec_fn]
    cfg:.qetl.job.bounded.def worker;
    if[not null .qetl.run.proc_name[];
        '"on_worker: ",string[worker]," cannot run as a reaction inside TorQ process ",
         string[.qetl.run.proc_name[]],": one bounded worker per process, and the reaction would run in the publisher's"];
    if[not .qetl.declared.callable spec_fn;
        '"on_worker: ",string[worker],"'s spec_fn must be a function taking (range_from;range_to)"];
    if[(.qetl.declared.lambda spec_fn) and not 2=count (value spec_fn) 1;
        '"on_worker: ",string[worker],"'s spec_fn must take exactly 2 arguments (range_from;range_to)"];
    ns:.qetl.job.bounded.namespace worker;
    h:{[worker;ns;spec_fn;ds;range_from;range_to] / noqa: QF016 reaction handler signature
        / The publisher's run AND its drain are set aside, not shared: begin
        / refuses a second run in flight, finish would close the wrong row,
        / and the reacting worker's own reactions would otherwise queue
        / behind this one and leave it ending `partial with them owed.
        saved:.qetl.reaction.isolate[];
        / run returns its summary rather than throwing when windows fail, so
        / the state is checked: a `partial run recorded as ok would leave
        / .qetl.reaction.pending and never be re-fired (#1141). Cleanup runs
        / first so the worker's lock is released on the failure path too.
        r:.[{[worker;ns;spec_fn;range_from;range_to]
            (` sv ns,`init)[spec_fn[range_from;range_to]];
            res:(` sv ns,`run)[];
            (` sv ns,`cleanup)[];
            if[not 0i~.qetl.job.bounded.exit_code res`state;
                '"on_worker: ",string[worker]," ended ",string[res`state]," (",
                 string[res`windows_failed]," windows failed), so the reaction is still owed"];
            1b}[worker;ns;spec_fn];(range_from;range_to);{[e] e}];
        .qetl.reaction.restore[saved];
        if[not 1b~r; 'r];
        1b}[worker;ns;spec_fn];
    .qetl.reaction.register[dataset;worker;h;(),cfg`dataset;1b]}

/ Private: set the publisher's run and drain aside, so a worker run inside a
/ reaction starts from a clean process-local state (#973).
/ @return what `restore` needs to put it all back
/ @private
.qetl.reaction.isolate:{[]
    saved:(.qetl.run.release[];.qetl.reaction.queue;.qetl.reaction.draining;.qetl.reaction.depth_now;.qetl.reaction.rows_now;.qetl.reaction.io_now;.qetl.reaction.window_now;.qetl.reaction.depth_base);
    / the worker's publications are one hop below the reaction that runs it, not a fresh chain at depth 0: else a
    / cascade through on_worker reactions recursed for ever and max_depth never bit (#3261)
    `.qetl.reaction.depth_base set $[.qetl.reaction.draining; .qetl.reaction.depth_now+1; .qetl.reaction.depth_base];
    `.qetl.reaction.queue set .qetl.reaction.empty_queue[];
    `.qetl.reaction.draining set 0b;
    `.qetl.reaction.depth_now set 0;
    saved}

/ Private: put back what `isolate` set aside.
/ @private
.qetl.reaction.restore:{[saved]
    `.qetl.run.current_run set saved 0;
    `.qetl.reaction.queue set saved 1;
    `.qetl.reaction.draining set saved 2;
    `.qetl.reaction.depth_now set saved 3;
    `.qetl.reaction.rows_now set saved 4;
    `.qetl.reaction.io_now set saved 5;
    `.qetl.reaction.window_now set saved 6;
    `.qetl.reaction.depth_base set saved 7;
    saved 0}

/ The datasets a reaction may watch: those a registered bounded worker fills.
/ .
/ Only .qetl.job.bounded.do_window announces a publication, so a reaction on
/ anything else - a table only streaming jobs write, or a typo - would load,
/ register, and never run: the silent failure this tree exists to prevent.
/ Read from the worker registry when asked rather than stored. init.q loads
/ workers before reactions, but a process loads only its own closure
/ (src/etl/generated/load_plan.q, #902), so the registry holds the workers
/ THAT process loaded, not every worker: the load plan pulls a reaction only
/ into the closure of a bounded worker filling what it watches (#3324), and a
/ streaming process, which fires none, never loads one.
/ @return the datasets, empty when .qetl.job.bounded is not loaded
/ @eg `demo_deals in .qetl.reaction.fillable[]  ->  1b
.qetl.reaction.fillable:{[]
    if[not `worker_cfg in key `.qetl.job.bounded; :`$()];
    exec distinct dataset from .qetl.job.bounded.worker_cfg}

/ Private: refuse a dataset no bounded worker fills. Here, beneath all three
/ ways to register, and not only in `uqs job new --triggered-by`: a reaction
/ written or edited by hand must be refused just the same (#531).
/ @private
.qetl.reaction.require_fillable:{[dataset;nm]
    if[not dataset in .qetl.reaction.fillable[];
        '"on: ",string[nm]," watches ",string[dataset],
            ", which no bounded worker fills - only a bounded worker's published window",
            " (.qetl.job.bounded.do_window) fires a reaction, so it would never run"];
    }

/ Private: store one reaction, replacing any of the same name.
/ @private
.qetl.reaction.register:{[dataset;nm;handler;outputs;derived]
    .qetl.reaction.require_fillable[dataset;nm];
    existing:$[dataset in key .qetl.reaction.reactions; .qetl.reaction.reactions dataset; .qetl.reaction.no_reactions[]];
    existing:select from existing where not name=nm;
    .qetl.reaction.reactions[dataset]:existing upsert
        ([] name:enlist nm; handler:enlist handler; outputs:enlist outputs; derived:enlist derived; revision:enlist `);
    nm}

/ Declare which revision of a reaction's handler is registered (#1100).
/ .
/ A durable `ok` outcome proves the handler ran, not that THIS handler did:
/ edit the handler, restart, and `pending` would still find the old `ok` and
/ owe nothing, so the derived table stays built by the old logic. The
/ revision is the author's statement that the handler changed - bump it and
/ every window is owed again, because `pending` matches an outcome only when
/ it was recorded under the same revision. It is a DECLARATION, not derived
/ from the lambda's text, which is not stable across a reload. Null (the
/ default, and what re-registering resets to) matches only outcomes recorded
/ under a null revision.
/ .
/ Separate from `on`/`on_writing`/`on_worker` so their signatures do not
/ change; call it straight after them.
/ @param dataset the dataset the reaction watches
/ @param nm the reaction's name, already registered
/ @param rev a symbol naming this version of the handler (not `revision`: a
/   parameter sharing a column's name resolves to the column in a where-clause)
/ @return the reaction's name
/ @throws error when rev is not a symbol, or no such reaction is registered
/ @eg .qetl.reaction.revise[`demo_deals;`rebuild_positions;`v2]
.qetl.reaction.revise:{[dataset;nm;rev]
    if[not -11h=type rev; '"revise: revision must be a symbol"];
    if[not nm in exec name from .qetl.reaction.for_dataset dataset;
        '"revise: ",string[nm]," is not a reaction on ",string dataset];
    .qetl.reaction.reactions[dataset]:update revision:rev from .qetl.reaction.reactions[dataset] where name=nm;
    nm}

/ Stop reacting. Unknown names are ignored: removing a reaction that is not
/ there is the state the caller wanted either way.
/ @return the reactions still registered for that dataset
.qetl.reaction.off:{[dataset;nm]
    if[not dataset in key .qetl.reaction.reactions; :.qetl.reaction.no_reactions[]];
    .qetl.reaction.reactions[dataset]:select from .qetl.reaction.reactions dataset where not name=nm;
    .qetl.reaction.reactions dataset}

/ Every reaction registered for a dataset.
.qetl.reaction.for_dataset:{[dataset] $[dataset in key .qetl.reaction.reactions; .qetl.reaction.reactions dataset; .qetl.reaction.no_reactions[]]}

/ Private: what the `on_writing` reactions on a dataset write - through the
/ publishing worker's own IO manager, so its recovery must sweep them too
/ (#2494). An `on_worker` reaction (derived) runs a worker that recovers its own.
/ @private
.qetl.reaction.written_by:{[dataset] distinct raze exec outputs from .qetl.reaction.for_dataset[dataset] where not derived}

/ Forget every reaction, the queue and the history. For tests, and for
/ rebuilding the wiring after the registries change.
.qetl.reaction.reset:{[] .qetl.reaction.reactions::(`symbol$())!(); `.qetl.reaction.depth_base set 0; `.qetl.reaction.queue set .qetl.reaction.empty_queue[]; `.qetl.reaction.history set .qetl.reaction.empty_history[]; ()}

/ Forget every durable outcome - for tests, which must not inherit another
/ test's ledger.
/ @eg .qetl.reaction.reset_outcomes[]
.qetl.reaction.reset_outcomes:{[] @[{system"rm -f ",.qetl.job.bounded.state.shell_word[x],"*"};.qetl.reaction.outcomes_path[];{[e] (::)}]; ()}  / quoted: a path with a space split into two words (#3261)

/ ------------------------------------------------------- THE DAG WIRING

/ Which jobs does .qetl.dag say read this dataset?
/ .
/ The answer to "who should react", derived rather than restated - but NOT
/ dispatched automatically, see the header. Wiring a reaction is then:
/ .
/   .qetl.reaction.dag_consumers[`demo_deals]  ->  `positions_backfill
/   .qetl.reaction.on[`demo_deals;`positions_backfill;{[ds;f;t] ...}]
/ .
/ @param dataset the published dataset
/ @return the job names that declared it as an input, empty when nothing reads it
/ @eg .qetl.reaction.dag_consumers `demo_deals
.qetl.reaction.dag_consumers:{[dataset]
    .qetl.dag.consumers dataset}

/ Which registered reactions have no job in the graph behind them, and which
/ graph edges have no reaction wired?
/ .
/ Neither is an error - a reaction may legitimately do something no job
/ declares, and an edge may be filled by an orchestrator rather than here -
/ but an edge nobody reacts to is the shape of "we thought that was
/ automatic", so it is worth being able to ask.
/ `asserted` is the third answer, and the one to read before trusting a
/ drawing: reactions whose output was CLAIMED by the caller rather than read
/ from a worker's declaration. Those edges are in the graph and cannot be
/ checked against anything - see `on`.
/ @return dict of `unwired (dataset -> consumer jobs with no reaction),
/   `undeclared (datasets with a reaction that no job reads) and `asserted
/   (dataset~reaction names whose output is a claim)
.qetl.reaction.audit:{[]
    reacting:key .qetl.reaction.reactions;
    datasets:distinct reacting,raze {(.qetl.dag.def x)`outputs} each .qetl.dag.defined[];
    / Empty in the healthy case - every dataset has a reaction - where
    / (!). flip () is a 'type; so the empty dict is built, not derived.
    pairs:{[d] (d;.qetl.reaction.dag_consumers[d])} each datasets where 0=count each .qetl.reaction.for_dataset each datasets;
    unwired:$[count pairs; (!). flip pairs; (`symbol$())!()];
    undeclared:reacting where 0=count each .qetl.reaction.dag_consumers each reacting;
    / `count each value unwired` on an EMPTY dict throws 'type - value of an
    / empty dict is a general empty list, not a list of lists - so the filter
    / is written against the keys instead, where the empty case is a plain
    / empty symbol vector.
    wired_keys:(key unwired) where 0<count each .qetl.reaction.dag_consumers each key unwired;
    asserted:raze {[ds]
        rs:.qetl.reaction.for_dataset[ds];
        bad:select from rs where not derived, 0<count each outputs;
        {[ds;nm] `$(string ds),"~",string nm}[ds] each bad`name
      } each reacting;
    `unwired`undeclared`asserted!(wired_keys#unwired;undeclared;asserted)}

/ ---------------------------------------------------------- THE QUEUE

/ `rows` is what was published, when the notifier had it in hand - see
/ `published`. A general column: each item's rows are a whole table, or ()
/ when a notification carried none. `io` is the IO manager the publisher
/ wrote through, which `write` writes a reaction's output through too, or
/ (::) when the notifier named none.
.qetl.reaction.empty_queue:{[] ([] dataset:`symbol$(); partition:`symbol$(); source_version:`symbol$();
    range_from:`timestamp$(); range_to:`timestamp$(); depth:`long$(); rows:(); io:())}

.qetl.reaction.queue:.qetl.reaction.empty_queue[]

/ Whether a drain is already running. The reentrancy guard: a handler that
/ publishes notifies from inside the first notify, and that notification must
/ join the queue rather than start a second, nested drain.
.qetl.reaction.draining:0b

.qetl.reaction.empty_history:{[]
    ([] at:`timestamp$(); dataset:`symbol$(); name:`symbol$(); depth:`long$();
        range_from:`timestamp$(); range_to:`timestamp$(); outcome:`symbol$(); detail:())}

.qetl.reaction.history:.qetl.reaction.empty_history[]

/ How many history rows to keep - the most RECENT ones. Bounded because a
/ long-running process would otherwise grow it without limit, and the recent
/ end is the useful one: a positive sublist kept the first 1000 instead, so
/ every outcome after them was silently dropped.
.qetl.reaction.history_limit:1000

/ Private: the revision a reaction is registered under, null when unrevised
/ or no longer registered.
/ @private
.qetl.reaction.revision_of:{[dataset;nm] exec first revision from .qetl.reaction.for_dataset[dataset] where name=nm}

/ Private: record one reaction's outcome - in `history`, and durably.
/ @private
.qetl.reaction.record:{[item;name;outcome;detail]
    `.qetl.reaction.history set neg[.qetl.reaction.history_limit] sublist .qetl.reaction.history,
        ([] at:enlist .z.p; dataset:enlist item`dataset; name:enlist name; depth:enlist item`depth;
            range_from:enlist item`range_from; range_to:enlist item`range_to;
            outcome:enlist outcome; detail:enlist detail);
    / Never fails the reaction it records: a ledger that cannot be written is
    / logged, and the next run's `pending` simply sees the window as not done.
    @[.qetl.reaction.persist_outcome;(item`dataset;item`partition;item`source_version;name;item`range_from;item`range_to;outcome;.z.p;.qetl.reaction.revision_of[item`dataset;name]);
      {[e] @[{.qetl.log.ch.err[`coverage;"could not record a reaction outcome";enlist[`error]!enlist x]};e;{[e2] (::)}]}];
    }

/ ------------------------------------------------------ DURABLE OUTCOMES
/ .
/ `history` dies with the process, and a reaction runs AFTER its window's coverage is recorded: a process killed
/ between the two, or a reaction that threw, left a covered window and a derived table nobody rebuilt, and a re-run
/ reported idle. So every outcome is also written to `etl_reactions` beside the coverage ledger, and `pending`
/ answers "which covered windows have a reaction that has not succeeded since the window was last covered"; a
/ bounded run fires those again (.qetl.job.bounded.replay_reactions) - a backstop to the notification.
/ .
/ BOUNDED (#3159 ETLCORE-2): an `ok replaces its window's earlier rows, which it makes moot to `pending`; one row per
/ window and reaction stays, plus failures since. Still rewritten whole per outcome: an append log is what remains.

/ The ledger's shape. An outcome carries the partition and source_version
/ of the coverage it answers (#1099): `pending` matches coverage on both, so
/ an outcome for another partition or release cannot stand in for this
/ one's. Null when the notifier did not say - a plain notify, or a cascade.
.qetl.reaction.empty_outcomes:{[] ([] dataset:`symbol$(); partition:`symbol$(); source_version:`symbol$();
    name:`symbol$(); range_from:`timestamp$(); range_to:`timestamp$(); outcome:`symbol$(); at:`timestamp$();
    revision:`symbol$())}

/ Where it lives: the status dir, beside etl_coverage and etl_runs.
/ @return the file path
.qetl.reaction.outcomes_path:{[] (.qetl.job.bounded.state.lock_dir[]),"/etl_reactions"}

/ Every outcome recorded so far, by any process.
/ @return the ledger, or an empty one when none has been written
/ @eg .qetl.reaction.outcomes[]
.qetl.reaction.outcomes:{[]
    p:.qetl.reaction.outcomes_path[];
    t:$[()~key hsym `$p; .qetl.reaction.empty_outcomes[]; .qetl.job.bounded.state.durable_get p];
    / A ledger written before #1099 has no partition or source_version: its
    / outcomes prove nothing for a specific one, so they read as null and
    / their windows are owed once more - conservative, and self-healing.
    if[not `partition in cols t; t:update partition:`, source_version:` from t];
    / Likewise a ledger written before #1100 has no revision: null, which
    / matches only an unrevised reaction.
    if[not `revision in cols t; t:update revision:` from t];
    cols[.qetl.reaction.empty_outcomes[]]#t}

/ Private: the ledger `t` without the rows an `ok outcome `r` makes moot: those of its dataset, partition,
/ source_version, reaction, window and revision recorded at or before it. Any other outcome removes nothing.
/ @private
.qetl.reaction.superseded_out:{[t;r]
    k:`dataset`partition`source_version`name`range_from`range_to`revision;
    $[`ok=r`outcome; t where not (all (t k)=r k) and t[`at]<=r`at; t]}

/ Private: append one outcome, read-modify-write under its own mutex - the same pattern as the coverage and run ledgers.
/ @private
.qetl.reaction.persist_outcome:{[row]
    .qetl.job.bounded.state.with_file_lock[`etl_reactions;
        {[r] .qetl.job.bounded.state.durable_set[.qetl.reaction.outcomes_path[];.qetl.reaction.superseded_out[.qetl.reaction.outcomes[];r],enlist r]};
        enlist cols[.qetl.reaction.empty_outcomes[]]!row]}

/ The (reaction; window) pairs still owed: covered windows of `ds` in
/ [from_ts;to_ts) with a reaction that has no `ok outcome recorded at or
/ after the window was covered. A window re-covered by a restatement is owed
/ again, because its derived output describes the old release. An outcome
/ counts only under the reaction's current `revision` (#1100), so a changed
/ handler owes every window again.
/ @param ds the dataset
/ @param part its partition, or ` when it has none
/ @param version the source_version whose coverage counts
/ @param from_ts inclusive lower bound
/ @param to_ts exclusive upper bound
/ @return a table of name, range_from, range_to
/ @eg .qetl.reaction.pending[`demo_deals;`;`v1;2026.09.11D00:00;2026.09.13D00:00]
.qetl.reaction.pending:{[ds;part;version;from_ts;to_ts]
    none:([] name:`symbol$(); range_from:`timestamp$(); range_to:`timestamp$());
    rs:.qetl.reaction.for_dataset[ds];
    if[0=count rs; :none];
    .qetl.coverage.init_ledger[];
    now:.z.p;
    covered:select range_from, range_to, recorded_at from .qetl.coverage.ledger[]
        where dataset=ds, partition=part, source_version=version,
              recorded_at<=now, now<superseded_at, range_from<to_ts, range_to>from_ts;
    if[0=count covered; :none];
    done:select name, range_from, range_to, at, revision from .qetl.reaction.outcomes[]
        where dataset=ds, partition=part, source_version=version, outcome=`ok;
    pairs:raze {[covered;nm;rev] update name:nm, revision:rev from covered}[covered]'[rs`name;rs`revision];
    ok:{[done;p] any (done[`name]=p`name) and (done[`revision]=p`revision) and (done[`range_from]=p`range_from) and
        (done[`range_to]=p`range_to) and done[`at]>=p`recorded_at}[done] each pairs;
    `name`range_from`range_to#pairs where not ok}

/ ------------------------------------------------------------- NOTIFY

/ Announce that `dataset` gained rows over [range_from;range_to).
/ .
/ Called from the write seam - .qetl.job.bounded.do_window, after the window is recorded -
/ and safe to call from anywhere else that publishes.
/ .
/ Returns the number of reactions that RAN, which is zero when nothing is
/ registered for this dataset and zero again when a drain is already in
/ progress (the work is queued and the outer drain will do it). A caller that
/ treats the return as "did my downstream finish" would be wrong in the
/ cascade case, which is why the header calls the queue the point rather than
/ an implementation detail.
/ @param dataset the dataset just published
/ @param range_from inclusive lower bound of what was published
/ @param range_to exclusive upper bound
/ @return the number of reactions run by this call
/ @eg .qetl.reaction.notify[`demo_deals;2026.09.11D00:00;2026.09.12D00:00]
.qetl.reaction.notify:{[dataset;range_from;range_to] .qetl.reaction.enqueue[dataset;`;`;range_from;range_to;0;();(::)]}

/ Private: queue one notification and, unless a drain is already running,
/ drain the queue.
/ @private
.qetl.reaction.enqueue:{[dataset;part;version;range_from;range_to;depth;rows;io]
    .qetl.reaction.queue,:([] dataset:enlist dataset; partition:enlist part; source_version:enlist version; range_from:enlist range_from;
              range_to:enlist range_to; depth:enlist depth; rows:enlist rows; io:enlist io);
    $[.qetl.reaction.draining; 0; .qetl.reaction.drain[]]}

/ Private: run queued notifications until none are left.
/ .
/ The `draining` flag is set for the whole loop, so a handler that publishes
/ adds to `queue` and returns rather than starting a nested drain - which is
/ what turns a cascade into a loop at one level.
/ .
/ `done` is the cycle guard: the same (dataset; range) is dispatched at most
/ once per drain, so A -> B -> A settles instead of spinning. It is per-drain
/ rather than global on purpose - the same range published again later is a
/ new event and must fire again.
/ .
/ Keyed by partition and source_version too (#2332): EURUSD's and USDJPY's
/ publications of one window are two events, and keyed on the window alone
/ the second was dropped before its handler ran, recording no outcome. A
/ cycle still repeats its key - a handler's own publication carries the same
/ (partition; source_version) each time round - and max_depth bounds the rest.
/ @private
.qetl.reaction.drain:{[]
    `.qetl.reaction.draining set 1b;
    done:();
    ran:0;
    while[count .qetl.reaction.queue;
        item:first .qetl.reaction.queue;
        `.qetl.reaction.queue set 1_.qetl.reaction.queue;
        k:(item`dataset;item`partition;item`source_version;item`range_from;item`range_to);
        / `not any done~\:k`, not `not k in done`: `in` tests ATOM
        / membership, and k is a list - it throws 'type rather than
        / answering false, so the guard would have failed on the first
        / cascade rather than on a repeat.
        if[not any done~\:k;
            done,:enlist k;
            ran+:.qetl.reaction.dispatch[item]]];
    `.qetl.reaction.draining set 0b;
    ran}

/ Private: run every reaction registered for one queued item.
/ @private
.qetl.reaction.dispatch:{[item]
    rs:.qetl.reaction.for_dataset[item`dataset];
    if[0=count rs; :0];
    if[item[`depth]>=.qetl.reaction.max_depth;
        {[item;nm] .qetl.reaction.record[item;nm;`refused;
            "cascade deeper than .qetl.reaction.max_depth (",string[.qetl.reaction.max_depth],") - refusing rather than continuing"]
          }[item] each rs`name;
        :0];
    count {[item;nm;h] .qetl.reaction.run_one[item;nm;h]}[item] .' flip (rs`name;rs`handler)}

/ Private: run one handler, trapped.
/ .
/ The trap is the point. The rows are already published and the coverage
/ already staged when this runs, so a throw here would turn a successful
/ materialisation into a failed one over a downstream bug.
/ .
/ The handler runs at the item's depth; anything IT publishes notifies at
/ depth+1, which is how max_depth bounds a chain. `depth_now` is a global
/ rather than an argument because a handler calls .qetl.job.bounded / .qetl.reaction.notify
/ through the ordinary path and cannot be asked to thread a depth through.
/ @private
.qetl.reaction.depth_now:0

/ The depth a publication made outside a drain is announced at: 0, except while an on_worker reaction runs its worker
/ (isolate), whose publications are one hop below the reaction (#3261).
/ @private
.qetl.reaction.depth_base:0

/ What the publication being reacted to published, while its reactions run.
/ A global for the reason depth_now is: a handler's signature stays
/ (dataset;range_from;range_to), and this is how it reaches the rows.
.qetl.reaction.rows_now:()

/ The IO manager the publication being reacted to was written through, for
/ `write`. (::) when the notifier named none.
.qetl.reaction.io_now:(::)

/ The window being reacted to, as range_from range_to, for `write`: what it
/ replaces is this window's output and nothing else.
.qetl.reaction.window_now:0#0Np

/ The dataset and partition being reacted to, for `write`: a partition's
/ reaction replaces that partition's output and no other's (#2328).
.qetl.reaction.from_now:`dataset`partition!(`;`)

.qetl.reaction.run_one:{[item;nm;h]
    `.qetl.reaction.depth_now set item`depth;
    `.qetl.reaction.rows_now set item`rows;
    `.qetl.reaction.io_now set item`io;
    `.qetl.reaction.window_now set (item`range_from;item`range_to);
    `.qetl.reaction.from_now set `dataset`partition!(item`dataset;item`partition);
    r:@[{[h;item] h[item`dataset;item`range_from;item`range_to]; `ok}[h];item;{[e] (`failed;e)}];
    `.qetl.reaction.depth_now set 0;
    `.qetl.reaction.rows_now set ();
    `.qetl.reaction.io_now set (::);
    `.qetl.reaction.window_now set 0#0Np;
    `.qetl.reaction.from_now set `dataset`partition!(`;`);
    $[`ok~r;
        .qetl.reaction.record[item;nm;`ok;""];
        [.qetl.reaction.record[item;nm;`failed;last r];
         .qetl.reaction.log_failure[item;nm;last r]]];
    1b}

/ Private: log a failed reaction, tolerating an absent .qetl.log.
/ .
/ Protected for the same reason .qetl.job.bounded.begin_run is: several minimal loaders
/ pull in part of the tree, and a reaction must degrade to an unlogged
/ failure rather than an error inside an error handler.
/ @private
.qetl.reaction.log_failure:{[item;nm;e]
    @[{.qetl.log.ch.err[`lifecycle;"reaction failed";
        `dataset`reaction`range_from`range_to`error!
        (x`dataset;y;x`range_from;x`range_to;z)]}[item;nm];e;{[e] (::)}]}

/ ------------------------------------------------------ RE-ENTRY POINT

/ Announce a publication made BY a reaction, one level deeper.
/ .
/ .qetl.job.bounded.do_window calls this rather than `notify` directly, so a chain
/ triggered by a reaction is counted: at depth 0 the two are identical, and
/ inside a handler this is what makes max_depth bite.
.qetl.reaction.notify_from_here:{[dataset;range_from;range_to] .qetl.reaction.notify_rows[dataset;range_from;range_to;()]}

/ Announce a publication together with the rows it published.
/ .
/ .qetl.job.bounded.do_window calls this with the batch it has just written,
/ so a reaction reads WHAT WAS PUBLISHED through `published` rather than
/ through wherever it was written. That is the point (#541): under
/ `uqs job backfill` a worker writes HDB partitions (.qetl.io.hdb), not the root
/ table the in-memory manager makes, so a handler that read the dataset back
/ by name found nothing and failed on every window - silently, since a
/ reaction never fails the publication. The rows are in hand here whatever
/ the IO manager is, and a reaction only ever runs in the publishing process.
/ @param rows the published rows, as a table
/ @eg .qetl.reaction.notify_rows[`demo_deals;2026.09.11D00:00;2026.09.12D00:00;.qpipe.source.demo_deals.fixture[]]
.qetl.reaction.notify_rows:{[dataset;range_from;range_to;rows] .qetl.reaction.notify_published[dataset;range_from;range_to;rows;::]}

/ Announce a publication with its rows AND the IO manager it was written
/ through - what .qetl.job.bounded.do_window calls. The manager is what
/ `write` sends a reaction's output through, so a reaction under
/ `uqs job backfill` writes the HDB exactly as its worker did (#541).
/ @param io the IO manager the rows were written with, or (::)
/ @eg .qetl.reaction.notify_published[`demo_deals;2026.09.11D00:00;2026.09.12D00:00;1#.qpipe.source.demo_deals.fixture[];.qetl.io.memory]
.qetl.reaction.notify_published:{[dataset;range_from;range_to;rows;io]
    .qetl.reaction.notify_published_for[dataset;`;`;range_from;range_to;rows;io]}

/ notify_published, naming the partition and source_version whose coverage
/ the publication is (#1099) - what a bounded worker calls, so the outcomes
/ it leaves answer `pending` for that partition and release only.
/ @param part the partition, or ` for a dataset with none
/ @param version the source_version
/ @eg .qetl.reaction.notify_published_for[`demo_deals;`;`v1;2026.09.11D00:00;2026.09.12D00:00;1#.qpipe.source.demo_deals.fixture[];.qetl.io.memory]
.qetl.reaction.notify_published_for:{[dataset;part;version;range_from;range_to;rows;io]
    .qetl.reaction.enqueue[dataset;part;version;range_from;range_to;$[.qetl.reaction.draining; .qetl.reaction.depth_now+1; .qetl.reaction.depth_base];rows;io]}

/ The rows the publication being reacted to published - call it from a
/ handler.
/ .
/ The way to read a publication that does not depend on where it was
/ written: memory, the HDB, or a manager not yet written. Refuses, naming
/ why, outside a reaction, and for a notification that carried no rows (a
/ bare `notify`, made by hand) - never an empty table that would read as
/ "nothing was published".
/ @return the published rows, as a table
/ @throws error outside a reaction, or when the notification carried no rows
/ @eg .qetl.reaction.on[`demo_deals;`count_deals;{[ds;f;t] count .qetl.reaction.published[]}]
.qetl.reaction.published:{[]
    if[not .qetl.reaction.draining; '"published: only a reaction's handler can ask what was published"];
    if[not 98h=type .qetl.reaction.rows_now;
        '"published: this notification carried no rows - it was made with notify, not notify_rows"];
    .qetl.reaction.rows_now}

/ Write a reaction's output through the IO manager its publication was
/ written with - call it from a handler.
/ .
/ The output half of #541. A reaction runs inside the publishing process,
/ and under `uqs job backfill` that is a process that exits when its range is
/ done: output kept in a table there is gone with it. Written through the
/ worker's own manager, it lands where the worker's rows did - HDB
/ partitions under `uqs job backfill`, a root table under .qetl.io.memory - and
/ the worker's end-of-run `finish` sorts and attributes those partitions
/ with its own. When the notification named no manager (a bare notify),
/ .qetl.io.default is used: where this process writes.
/ .
/ REPLACES this window's output, under on_conflict `replace keyed by
/ `row_key`: what the target held for [range_from;range_to) goes, and `rows`
/ take its place. So re-publishing a window - a restatement at a new
/ source_version, or a re-run - leaves one answer per window rather than
/ stacking a second, as the worker's own upsert does for its dataset. A key
/ the corrected window no longer has is removed too, which an upsert would
/ leave behind.
/ .
/ The rows need a `time` column (the HDB writer partitions by it), and every
/ one must lie inside the window being reacted to: the window is what gets
/ cleared, so a row timed outside it would be written beside output this
/ call never cleared. That is refused rather than written.
/ .
/ A PARTITION'S reaction replaces that partition's output only (#2328): see
/ write_scope, which refuses a write it cannot confine.
/ @param target the table to write, as a symbol
/ @param row_key the column(s) identifying one output row, e.g. `sym`window
/ @param rows the rows, as a table
/ @return the number of rows written
/ @throws error outside a reaction, without a `time` column, with a row
/   outside the window, or when the clear cannot be confined to the partition
/ @eg .qetl.reaction.on[`demo_deals;`copy_out;{[ds;f;t] .qetl.reaction.write[`demo_copy;`deal_id;.qetl.reaction.published[]]}]
.qetl.reaction.write:{[target;row_key;rows]
    if[not .qetl.reaction.draining; '"write: only a reaction's handler writes a reaction's output"];
    if[not `time in cols rows;
        '"write: ",string[target],"'s rows need a time column - the window is cleared by it"];
    w:.qetl.reaction.window_now;
    / the window is [w 0; w 1): a row AT w 1 belongs to the next window, and
    / "w 1 minus one tick" would make the bound depend on the column's precision
    if[count outside:select from rows where not (time>=w 0) and time<w 1;
        '"write: ",string[count outside]," row(s) of ",string[target],
         " lie outside the window being reacted to, ",string[w 0]," to ",string w 1];
    scope:.qetl.reaction.write_scope[target;rows];
    mgr:$[99h=type .qetl.reaction.io_now; .qetl.reaction.io_now; .qetl.io.default];
    .qetl.io.write_keyed[mgr;target;rows;
        (`on_conflict`row_key`time_column`range_from`range_to!(`replace;row_key;`time;w 0;w 1)),scope]}

/ Private: the partition a reaction's replace is confined to, as the
/ partition_column and partition .qetl.io.resolve scopes a clear by.
/ .
/ Partitions of one dataset publish the same window, and each one's reaction
/ writes the same target: unscoped, USDJPY's replace deleted EURUSD's output
/ with both outcomes `ok (#2328). So the clear takes only the rows whose
/ partition_column - the one the publishing worker declares (#1476) - holds
/ this partition, and every row written must hold it, as every one must lie
/ in the window. Where no scope can be named - no loaded worker declares the
/ partition's column, the rows lack it, or an unpartitioned publication has
/ a partitioned sibling (#1518) - the write is refused rather than clearing
/ rows that are not this reaction's.
/ @param target the table being written, for messages
/ @param rows the rows being written
/ @return a dict to join to the write's opts, empty for an unpartitioned dataset
/ @throws error when the clear cannot be confined to the partition
/ @private
.qetl.reaction.write_scope:{[target;rows]
    ds:.qetl.reaction.from_now`dataset; part:.qetl.reaction.from_now`partition;
    wc:$[`worker_cfg in key `.qetl.job.bounded; 0!.qetl.job.bounded.worker_cfg; ([] dataset:`symbol$(); partition:`symbol$(); partition_column:`symbol$())];
    if[null part;
        others:distinct ((exec partition from wc where dataset=ds),.qetl.coverage.partitions_of ds) except `;
        if[count others;
            '"write: ",string[ds]," is also filled as partition ",(", " sv string others),
             ", whose output an unpartitioned clear of ",string[target]," would delete - publish ",string[ds]," by partition"];
        :()!()];
    c:first exec partition_column from wc where dataset=ds, partition=part;
    if[null c;
        '"write: no loaded worker names the column holding partition ",string[part]," of ",string[ds],
         ", so ",string[target],"'s clear cannot be confined to it"];
    if[not c in cols rows;
        '"write: ",string[target],"'s rows need a ",string[c]," column - partition ",string[part],"'s output is cleared by it"];
    if[n:sum not part=rows c;
        '"write: ",string[n]," row(s) of ",string[target]," are not partition ",string[part]," in ",string[c],
         " - the partition being reacted to"];
    `partition_column`partition!(c;part)}

\d .
