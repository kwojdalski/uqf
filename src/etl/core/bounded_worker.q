/ bounded_worker.q - the generic bounded-worker shell (.qetl.job.bounded).
/ .
/ Issue #124. demo_deals_backfill.q was 238 lines of which FOUR were
/ worker-specific - worker_name, source_name, dataset, width - and the other
/ 234 were the same glue any bounded worker needs, because that is exactly
/ what .qetl.job.bounded.state / .qetl.job.bounded.runtime / .qetl.coverage / .qetl.source already define. A second worker
/ would have duplicated those 234 lines to change four, and then needed
/ keeping in step by hand: the framework moved four times in one day while
/ #46 was being built, and a duplicate would have fallen behind on two of
/ them.
/ .
/ So the glue lives here once, parameterised, and a worker is a declaration.
/ .
/ WHY STATE STILL LIVES IN THE WORKER'S OWN NAMESPACE
/ .
/ The obvious design is for this file to hold the state. It does not:
/ source_version/range_from/range_to are names in the WORKER's namespace, so
/ a worker's run is inspectable where its own code is, and one process can
/ hold several workers without their state sharing a name. (A contract
/ check, require_contract, once read them there at init; it could not fail
/ for a worker built through define and was removed, #2719 and #3432.)
/ .
/ So the shell reads and writes through the worker's namespace
/ (read_state/write_state below), and the names live there. The cost is two
/ indirection helpers; the benefit is one place per worker to look for its
/ run.
/ .
/ HOW A WORKER INHERITS THEM (#227)
/ .
/ define STAMPS them. Until #227 every worker file carried the same twenty
/ lines by hand - six globals and eight one-line delegators - which was #124's
/ duplication again at a smaller scale: a fourth worker pasted the block a
/ fourth time, and the delegator list was a second copy of
/ .qetl.job.bounded.state.bounded_worker_methods that nothing kept in step. Now define
/ writes every inherited name the worker has not defined itself into the
/ worker's namespace, from the shell's own signatures (see inherit), and a
/ worker file is its transform, its optional check and facts, and one define.
/ .
/ WHAT A WORKER MAY STILL OVERRIDE
/ .
/ Everything, and the override is honoured. A name the worker defines BEFORE
/ its define call is left alone, and run and do_window reach plan, fetch and
/ publish through the worker's namespace (see `own`) rather than calling the
/ shell's directly - which is what the first version of this file promised
/ and did not do: its run loop called .qetl.job.bounded.fetch whatever the worker had
/ defined, so an override was reachable from the prompt and from nowhere
/ else. A worker with a genuinely different publish path defines its own,
/ and the shell is a default rather than a framework that owns the worker.

\d .


/ ------------------------------------------------------- WORKER STATE

/ Private: read and write a global in the WORKER's namespace. See the header
/ for why the state cannot live here.
/ .
/ Named read_state/write_state, not get/put: `get` is a q BUILTIN (the
/ counterpart of `set`), so defining it in a namespace throws `assign at
/ load time and aborts the rest of the file - leaving .qetl.job.bounded half-populated
/ while the enclosing script carries on. Seventh reserved-name collision in
/ this repository, after desc, tables, sv, load, var and save.
/ @private
.qetl.job.bounded.read_state:{[worker;nm] value ` sv ((.qetl.job.bounded.def worker)`ns),nm}
.qetl.job.bounded.write_state:{[worker;nm;v] (` sv ((.qetl.job.bounded.def worker)`ns),nm) set v}

/ Private: one of the worker's own methods - the inherited delegate, or the
/ worker's override. run and do_window go through here rather than calling
/ the shell's plan, fetch and publish directly; that is what makes an
/ override take effect, and the delegate calls back into the shell's
/ function by its full name, so there is no loop.
/ @private
.qetl.job.bounded.own:{[worker;nm] .qetl.job.bounded.read_state[worker;nm]}

/ The worker's current run specification.
.qetl.job.bounded.spec:{[worker] `source_version`range_from`range_to!.qetl.job.bounded.read_state[worker] each `source_version`range_from`range_to}

/ ------------------------------------------------------------------ INIT

/ Resolve everything that can fail BEFORE any work happens.
/ .
/ Order is deliberate. The lock comes first, before anything writes the
/ status file or the heartbeat a live holder owns (#2319); then, cheapest
/ and most-likely-misconfigured first: configuration, then the contract,
/ then the source and its fixture, then the coverage ledger's shape, then
/ the connection. A worker that connects and then fails the contract has
/ burned a connection for nothing.
/ .
/ A GUARD, with the work in init_body below (#492).
/ .
/ init TAKES the instance lock and then keeps going - credential lookup,
/ connect, the source contract - so anything that throws after that line
/ leaves the lock behind. #490 put this same guard on `run` and missed this
/ path entirely, because a failed init means `run` is never called: an
/ unreachable source leaked a lock on every attempt.
/ .
/ RELEASES ON THE FAILURE BRANCH ONLY, which is where this differs from
/ `run`. A successful init must KEEP the lock - holding it across the run is
/ the whole reason it was taken - so only the throw path cleans up.
/ @param worker the worker's name
/ @param run_spec the run specification - source_version, range_from, range_to
/ @return whatever init_body returns
.qetl.job.bounded.init:{[worker;run_spec]
    / First of all (#1865, #2654): a live source whose transport this process cannot reach, and a
    / malformed setting, are refused before the process is claimed or anything is locked.
    .qetl.source.preflight (.qetl.job.bounded.def worker)`source;
    .qetl.job.bounded.runtime.require_valid_config[];
    / Before the guard below, not inside it: a refusal must write nothing,
    / and the guard's failure path writes the status file - the file this
    / refusal exists to keep the first worker's. The lock's refusal too: in
    / the guard, its cleanup deleted the LIVE holder's lock (#2319).
    .qetl.job.bounded.claim_process[.qetl.run.proc_name[];worker];
    .qetl.job.bounded.state.acquire_lock worker;
    / Each init begins the lifecycle afresh, so its first transition checks the
    / status file for a run an earlier process left unfinished.
    .qetl.job.bounded.write_state[worker;`phase;`];
    r:.[{[w;s] (1b; .qetl.job.bounded.init_body[w;s])};(worker;run_spec);{[e] (0b;e)}];
    if[not first r; .qetl.job.bounded.fail_run[worker;last r]; .qetl.job.bounded.cleanup worker; 'last r];
    last r}

/ The bounded worker this TorQ process belongs to, ` until one initialises.
.qetl.job.bounded.process_worker:`

/ Private: refuse a second bounded worker in one TorQ process (#608).
/ .
/ Two pieces of a worker's state are really the PROCESS's under TorQ: the
/ status file is named for the procname, not the worker, and the backfill
/ process sets the process-wide .qetl.io.default to an HDB writer
/ partitioned by ITS worker's time column. A second worker would have its
/ transitions validated against the first's file, or overwrite it, and
/ would partition by the first worker's column - silently. One worker per
/ process was the convention (torq_backfill.q takes one -worker); this
/ makes it the rule.
/ .
/ The same worker initialising again is allowed - a rerun at a new
/ source_version is exactly that. Plain q, with no procname, is unaffected:
/ there the status file is the worker's own, and the tests run many
/ workers in one process.
/ @param procname the process's TorQ name, ` in plain q
/ @param worker the worker's name
/ @return the worker's name
/ @throws error naming both workers when the process already belongs to
/   another one
/ @private
.qetl.job.bounded.claim_process:{[procname;worker]
    if[null procname; :worker];
    held:.qetl.job.bounded.process_worker;
    if[(not null held) and not worker~held;
        '"init: ",string[worker]," refused - process ",string[procname]," already runs ",
         string[held],". One bounded worker per process: they would share its status file and HDB writer"];
    .qetl.job.bounded.process_worker:worker;
    worker}

/ ---------------------------------------------------------------- STATUS
/ .
/ What an orchestrator reads: .qetl.status's file for this process -
/ starting, running, then idle, completed or failed. Airflow's sensor
/ (python/uqf_airflow_provider) polls it and nothing else, so a run that
/ never writes it leaves the sensor waiting until its timeout. Until this
/ section the only writer was a shell helper (state.fail, removed in #3432)
/ that nothing on the live path called.
/ .
/ Written in every mode that runs windows, dry_run included: the file says
/ how the PROCESS ended, which an orchestrator running a rehearsal needs as
/ much as a real run. It records no data.

/ Private: the instance this run reports as - TorQ's procname under a stack,
/ the worker's own name in plain q.
/ @param worker the worker's name
/ @return the instance id naming the status file
/ @private
.qetl.job.bounded.instance:{[worker] p:.qetl.run.proc_name[]; $[null p; worker; p]}

/ Private: the progress fields the status file carries, zero before the run has made any.
/ @param worker the worker's name
/ @return dict of cursor, rows_published, rows_fetched, windows_completed, reactions_owed, clipped_to (#3317) and deadline (#3601)
/ @private
.qetl.job.bounded.progress_now:{[worker]
    d:`cursor`rows_published`rows_fetched`windows_completed`reactions_owed!(0Np;0;0;0;0);
    p:@[.qetl.job.bounded.read_state[worker;];`progress;{[e] ()!()}];
    c:@[.qetl.job.bounded.read_state[worker;];`clipped_to;{[e] 0Np}]; t:@[.qetl.job.bounded.read_state[worker;];`deadline;{[e] 0Np}];
    $[99h=type p; d,(key[d] inter key p)#p; d],`clipped_to`deadline!($[-12h=type c; c; 0Np];$[-12h=type t; t; 0Np])}

/ ------------------------------------------------------------ RUN PHASE
/ .
/ One run is recorded in three places an outsider reads: the heartbeat, the
/ status file Airflow polls, and the run ledger (etl_runs). Each used to be
/ written by its own call at each step, in its own vocabulary, and run_body
/ decided what to write next by reading the status file back off disk - so a
/ lifecycle edge one record missed was found only at runtime (#600, #610).
/ .
/ Now the worker holds one phase in memory, advance_phase is the only thing
/ that moves it, and the three records are derived from the move by this
/ table. The status file has no `partial, so a partial run reads `failed
/ there - one row here, not a conditional at a call site. .qetl.status still
/ refuses an illegal transition in the file: that is the guard across
/ processes, where memory does not reach.
/ .
/ The checkpoint, coverage and reaction ledgers are per window, not per run,
/ and each already has one writer (finish_window, notify_published), so they
/ are not derived from the phase.
.qetl.job.bounded.phases:([phase:`ready`running`idle`completed`partial`failed`stopped]
    beat:`starting`running`idle`completed`partial`failed`stopped;
    status:`starting`running`idle`completed`failed`failed`stopped;
    run_ledger:`none`begin`finish`finish`finish`finish`finish)

/ Private: where each phase may go next. ` is a worker before init. Any phase
/ may fail; a finished run may only begin again, through `ready.
/ @private
.qetl.job.bounded.phase_edges:(!). flip (
    (`;          `ready`failed);
    (`ready;     `running`failed);
    (`running;   `idle`completed`partial`failed`stopped);
    (`idle;      `ready`failed);
    (`completed; `ready`failed);
    (`partial;   `ready`failed);
    (`failed;    `ready`failed); (`stopped;   `ready`failed))

/ Private: move a worker's run to its next phase, and write every record the
/ move implies.
/ .
/ In a fixed order: the ledger row opens before the status file is written,
/ so the file names the run it describes, and closes after it, because
/ closing clears the current run. Every write on the way to `failed is
/ protected - that path runs while an error is being reported, and a write
/ that fails there must not replace it. The run ledger is closed only for a
/ run that opened a row, which an init failing never did.
/ .
/ The status file is read once per init, on the first move: a run an
/ earlier process left `starting or `running died without an outcome, and
/ .qetl.status rightly refuses either going straight to `starting. So the
/ death is written down first, then the start.
/ @param worker the worker's name
/ @param to the next phase, a key of phases
/ @param err the error, "" unless `to` is `partial or `failed
/ @return the new phase
/ @throws error naming both phases when the move is not in phase_edges
/ @private
.qetl.job.bounded.advance_phase:{[worker;to;err]
    was:.qetl.job.bounded.read_state[worker;`phase];
    if[not to in .qetl.job.bounded.phase_edges was;
        '"advance_phase: ",string[worker]," cannot go from ",$[null was; "before init"; string was]," to ",string to];
    row:.qetl.job.bounded.phases to;
    call:$[`failed~to;
        {[worker;f;a] .[f;a;{[worker;e] .qetl.log.ch.err[`lifecycle;"could not record the failure";(enlist[`worker]!enlist worker),enlist[`error]!enlist e]}[worker]]}[worker];
        {[f;a] f . a}];
    if[(null was) and `ready~to; call[.qetl.job.bounded.record_orphan;enlist worker]];
    if[`begin~row`run_ledger; call[.qetl.job.bounded.begin_run;enlist worker]];
    call[.qetl.hb.beat;(worker;row`beat)];
    / The ledger closes BEFORE the file says how the run ended: a poke between the two read a `completed
    / the close then failed (hunt1220 airflow #3). The file still names the run the close just released.
    run:.qetl.run.current[];
    closed:$[(`finish~row`run_ledger) and `running~was; call[.qetl.job.bounded.end_run;(worker;to;.qetl.job.bounded.run_totals worker)]; (1b;"")];
    if[(first closed) or `failed~to;
        call[.qetl.status.write_status;(worker;.qetl.job.bounded.instance worker;row`status;.qetl.job.bounded.spec worker;
            .qetl.job.bounded.progress_now[worker],enlist[`run_id]!enlist run;err)]];
    .qetl.job.bounded.write_state[worker;`phase;to];
    / A run whose ledger row could not be closed did not end the way the file
    / just said (#675): Airflow would pass it, the process exit 0, and its
    / etl_runs row read `running forever. So it fails - the file then names
    / the open row's run_id and why. Already failing, it is only logged.
    if[not first closed;
        .[{.qetl.log.ch.err[`coverage;y;(enlist[`worker]!enlist x),z]};(worker;"the run ledger could not record this run's outcome";
            `outcome`error!(to;last closed));::];
        if[not `failed~to;
            to:.qetl.job.bounded.advance_phase[worker;`failed;
                "the run ledger could not record this run's ",string[to]," outcome (",(last closed),
                ") - its etl_runs row stays open"]];
        / Release the run in memory, after the file has named it: the row
        / stays open on disk, but this process must not refuse every later
        / run as "already in flight".
        .qetl.run.release[]];
    to}

/ Private: fail the worker's run, never throwing - it runs on the error path.
/ @param worker the worker's name
/ @param e the error, as caught
/ @private
.qetl.job.bounded.fail_run:{[worker;e]
    msg:$[10h=type e; e; -11h=type e; string e; .Q.s1 e];
    @[{[a] .qetl.job.bounded.advance_phase . a};(worker;`failed;$[count msg; msg; "failed"]);
      {[worker;e2] .qetl.log.ch.err[`lifecycle;"could not record the failure";(enlist[`worker]!enlist worker),enlist[`error]!enlist e2]}[worker]]}

/ Private: every check that needs neither a ledger nor the source - the
/ run's spec, the worker's contract, the source's fixture, the conflict
/ strategy. Shared by init and by the validate and plan modes, so the three
/ cannot disagree about what a valid run is.
/ @param worker the worker's name
/ @param run_spec dict of source_version, range_from, range_to
/ @return the run specification, as stored
/ @private
.qetl.job.bounded.check_static:{[worker;run_spec]
    cfg:.qetl.job.bounded.def worker;
    .qetl.job.bounded.write_state[worker;`source_version;.qetl.job.bounded.runtime.run_version[cfg;run_spec`source_version]];
    .qetl.job.bounded.write_state[worker;`range_from;run_spec`range_from];
    .qetl.job.bounded.write_state[worker;`range_to;run_spec`range_to];

    if[null run_spec`source_version;
        '"init: source_version must be set - coverage under one source release says nothing about another"];
    .qetl.coverage.require_interval[run_spec`range_from;run_spec`range_to]; .qetl.job.bounded.runtime.require_aligned[worker;cfg;run_spec`range_from;run_spec`range_to]; .qetl.job.bounded.require_read_span[worker;cfg;run_spec];

    .qetl.job.bounded.state.register[worker;cfg`ns];

    .qetl.source.validate_fixture cfg`source;
    .qetl.log.ch.dbg[`config;"init: source fixture satisfies the contract";(enlist[`worker]!enlist worker),enlist[`source]!enlist cfg`source];
    .qetl.job.bounded.require_replaceable worker; .qetl.job.bounded.require_orderable worker;
    / a fill policy from config is checked before the first window, not at its publish
    if[`fill=.qetl.job.bounded.on_conflict worker; .qetl.job.bounded.conflict.fill_of cfg];
    .qetl.job.bounded.spec worker}

/ The validate mode: is this a run that could start? Checks the declaration,
/ the contract, the fixture, the range and the conflict strategy, and reports
/ whether a credential is configured - without using it, though a sources.csv
/ row must resolve. Reads no ledger,
/ takes no lock, opens no source and writes nothing, so it is safe anywhere,
/ CI included.
/ @param worker the worker's name
/ @param run_spec dict of source_version, range_from, range_to
/ @return dict describing the run that would start
/ @throws whatever check_static throws - the first thing wrong with the run -
/   or resolve_setting, for a source configured by a broken row
.qetl.job.bounded.validate:{[worker;run_spec]
    cfg:.qetl.job.bounded.def worker;
    / the config checks init and the run make, so a config the run refuses is refused here too
    .qetl.job.bounded.runtime.require_valid_config[]; .qetl.job.bounded.deadline.limit worker; .qetl.job.bounded.runtime.dry_run_flag[];
    s:.qetl.job.bounded.check_static[worker;run_spec];
    / A configured row is checked here too - a stub, a transport mismatch or
    / an unset secret variable - so validate catches what init would. Its
    / result may hold a secret, so it is dropped.
    if[(.qetl.source.credential_origin cfg`source) in `settings`shared_settings; .qetl.source.resolve_setting cfg`source];
    / the windows of the named days only, when the run was given days
    p:.qetl.job.bounded.days.remaining[worker;{[l;h] ([] range_from:enlist l; range_to:enlist h)};.qetl.io.plant_day_start;s`range_from;s`range_to];
    s,`state`worker`source`dataset`width`windows`on_conflict`live!
        (`validated;worker;cfg`source;cfg`dataset;cfg`width;
         sum count each .qetl.job.bounded.runtime.windows[;;cfg`width]'[p`range_from;p`range_to];
         .qetl.job.bounded.on_conflict worker;.qetl.source.has_credentials cfg`source)}

/ The plan mode: what would a run fetch? Validates, then reads the coverage
/ ledger and the checkpoint - read-only - and returns the windows a run would
/ fetch now. Takes no lock and fetches no rows, so it cannot say how many
/ rows those windows hold; a dry run can.
/ .
/ A source configured live is opened for the length of the call, only so its
/ complete_through can clip the plan exactly as a run would (#1201): a plan
/ that listed windows the run then clips away would be wrong on precisely the
/ growing-source case, and uqs job backfill --mode plan and anything polling it
/ (Airflow, a gaps report) would believe it. An unreachable live source
/ therefore fails the plan, as it fails the run. The fixture is never clipped.
/ @param worker the worker's name
/ @param run_spec dict of source_version, range_from, range_to
/ @return validate's report, with the planned windows, how many there are,
/   and the checkpoint the run would resume from
.qetl.job.bounded.plan_only:{[worker;run_spec]
    v:.qetl.job.bounded.validate[worker;run_spec];
    .qetl.coverage.attach[];
    cursor:.qetl.job.bounded.state.checkpoint_hint[worker;.qetl.window_order.stamped .qetl.job.bounded.spec worker];
    live:.qetl.source.has_credentials (.qetl.job.bounded.def worker)`source;
    had:.qetl.job.bounded.read_state[worker;`handle];
    was_live:.qetl.job.bounded.read_state[worker;`live];
    opened:live and null had;
    .qetl.job.bounded.write_state[worker;`live;live];
    if[opened; .qetl.job.bounded.write_state[worker;`handle;.qetl.job.bounded.connect worker]];
    r:@[{[w] .qetl.job.bounded.own[w;`plan][]};worker;{[e] (`failed;e)}];
    if[opened;
        ((.qetl.source.for_source (.qetl.job.bounded.def worker)`source)`close) .qetl.job.bounded.read_state[worker;`handle];
        .qetl.job.bounded.write_state[worker;`handle;0Ni]];
    .qetl.job.bounded.write_state[worker;`live;was_live];
    if[not 98h=type r; 'last r];
    ws:r;
    v,`state`planned`cursor`plan`waiting_for_eod!(`planned;count ws;cursor;ws;.qetl.io.eod_waiting_for[.qetl.job.bounded.def worker;v`range_from;v`range_to])}

/ The initialisation itself. Never call this directly - `init` is what
/ takes the lock, and releases it when this throws.
/ @param worker the worker's name
/ @param run_spec the run specification - source_version, range_from, range_to
/ @return the worker's name
.qetl.job.bounded.init_body:{[worker;run_spec]
    cfg:.qetl.job.bounded.def worker;
    .qetl.job.bounded.check_static[worker;run_spec];

    / Validate the ledger's shape before trusting a read of it (#60). Only
    / bites when the ledger already existed, i.e. when another process
    / created it - which is exactly when its shape is evidence rather than
    / our own assumption.
    .qetl.coverage.attach[];

    / Same reasoning one table over: create it and verify its shape
    / here, in a live path, rather than leaving a checker that never fires.
    .qetl.hb.attach[];
    .qetl.job.bounded.advance_phase[worker;`ready;""];

    / A deployment's --live (#800): no credential is refused here, before a
    / row is read, rather than run on the fixture below.
    if[not .qetl.source.has_credentials cfg`source; .qetl.job.bounded.runtime.refuse_fixture["init";cfg`source]];

    / Live only when a credential is configured. An absent credential is an
    / explicit statement that this is a demo, NOT a fallback for a failed
    / connection - falling back on failure would turn an outage into
    / silently synthetic data that coverage then records as complete.
    / A WARNING that says how to fix it, not just that it happened: the variable
    / to set, what its value looks like for this source's transport (an ODBC
    / connection string, or host:port for kdb+ IPC), an example, and where it
    / has to be exported - the shell `uqs job backfill` runs in, whose environment
    / the process inherits. Not an error: no credential is the declared way
    / to run on the fixture, and a demo stack runs like that on purpose.
    / .
    / The example comes from .qetl.source.credential_example, which asks the
    / SOURCE first. It used to be a two-way branch on transport alone, and
    / that was wrong in a way that wasted an operator's time: every ODBC
    / source in this tree is a DuckDB file, and all three were shown a
    / SingleStore string asking for a SERVER, PORT, UID and PWD that DuckDB
    / has no concept of - for a database no source here connects to.
    / .
    / The wording says "a path or a password" rather than "the secret" for
    / the same reason. A DuckDB credential holds nothing secret; it is a file
    / path, kept in the environment because an absolute local path is
    / machine-specific and this repository is public. Calling that a secret
    / teaches an operator that the rule is theatre.
    / `transport`, not `var`: var is a q builtin (variance).
    live:.qetl.source.has_credentials cfg`source;
    if[not live;
        tr:.qetl.source.for_source cfg`source;
        .qetl.log.ch.warn[`source;"no credential - running on the source's fixture, not live data. To go live: give the source a row in sources.csv (`uqs config sources` shows which file is read), or export the variable below in the shell you run `uqs job backfill` from, then run it again. A secret is only ever read from the environment - a row names its variable - so a password stays out of this repository and off the command line";
            (enlist[`worker]!enlist worker),`variable`settings_row`expects`example!(
                .qetl.source.credential_var cfg`source;
                "," sv (string cfg`source;string .qetl.source.transport_of cfg`source;.qetl.source.credential_example cfg`source;"");
                tr`expects;
                .qetl.source.credential_example cfg`source)]];
    .qetl.job.bounded.write_state[worker;`handle;$[live; .qetl.job.bounded.connect worker; 0Ni]];
    .qetl.job.bounded.write_state[worker;`live;live];

    .qetl.log.register[];
    .qetl.log.ch.info[`lifecycle;"initialised";
        `worker`source_version`range_from`range_to`live!
        (worker;.qetl.job.bounded.read_state[worker;`source_version];run_spec`range_from;run_spec`range_to;
         not null .qetl.job.bounded.read_state[worker;`handle])];

    .qetl.job.bounded.spec worker}

/ ------------------------------------------------------------------ PLAN

.qetl.job.bounded.empty_windows:{[] ([] range_from:`timestamp$(); range_to:`timestamp$())}

/ The windows still to do.
/ .
/ ONE narrowing: coverage. Every gap in the range is planned, at this
/ source_version - the body below explains what went wrong when the
/ checkpointed cursor was a hard lower bound. The plan takes no cursor at all
/ (#1648): coverage alone decides, so a cursor argument could only mislead.
/ @param worker the worker's name
/ @return the windows still to do, in the run's order (window_order.q): table range_from, range_to
.qetl.job.bounded.plan:{[worker]
    cfg:.qetl.job.bounded.def worker;
    s:.qetl.job.bounded.spec worker;
    / The range ends where the source can vouch for its data (#1187), rounded down to an `align` worker's
    / bar edge so a bar is never built from part of its fills (#1477, as #1303 refuses at the edges). Where it was cut is kept: a run left nothing by the cut is not "covered" (#2929). -0Wp (nothing complete) is kept as range_from: JSON null reads as "not clipped" (#3543).
    to:{[g;t] $[(not null g) and t>-0Wp; g xbar t; t]}[cfg`align] .qetl.source.clip_to_complete[worker;cfg`source;.qetl.job.bounded.read_state[worker;`handle];.qetl.job.bounded.read_state[worker;`live];.qetl.io.clip_to_eod[worker;cfg;s`range_from;s`range_to]];
    .qetl.job.bounded.write_state[worker;`clipped_to;$[to<s`range_to;$[to=-0Wp;s`range_from;to];0Np]]; if[to<=s`range_from; :.qetl.job.bounded.empty_windows[]];
    / ONE as_of for the whole plan, captured once: a ledger superseded midway
    / would report a range both covered and uncovered in one pass.
    as_of:.qetl.coverage.plan_as_of[]; / a claim another host's clock stamped a little ahead counts
    / COVERAGE DECIDES WHAT IS LEFT, and the checkpoint has no say.
    / .
    / This used to plan from the cursor as a hard lower bound, and the
    / cursor of a finished run is range_to. So after a restatement withdrew
    / a window's coverage, a re-run with the same spec found its
    / cursor at the end, consulted coverage for nothing, and reported idle
    / over a range the ledger itself said was missing - supersede worked and
    / nothing would ever refill what it withdrew. advanced_to's own comment
    / had even described the shape ("they simply never get filled while
    / that checkpoint stands") and accepted it. Found by
    / tests/q/run_two_instances.q, the first place a supersede was followed
    / by a same-spec re-run.
    / .
    / Now every gap in the whole range is planned. The ordinary resume after
    / an interruption needs no cursor: the range already done is covered, so
    / the gaps all lie after it and the plan starts there. A gap behind it is
    / planned too, because a gap is a fact about the data and a cursor is a
    / note about a previous run.
    todo:.qetl.job.bounded.days.remaining[worker;.qetl.job.bounded.runtime.remaining[cfg`dataset;cfg`partition;s`source_version;as_of];.qetl.io.plant_day_start;s`range_from;to]; / the named days only, when the run was given days (bounded_days.q)
    if[0=count todo; :.qetl.job.bounded.empty_windows[]];
    / one set of windows per uncovered sub-range, then flattened - a gap in
    / the middle must not be bridged by a window spanning it.
    ws:raze {[width;w] .qetl.job.bounded.runtime.windows[w`range_from;w`range_to;width]}[cfg`width] each todo;
    .qetl.log.ch.dbg[`lifecycle;"planned";(enlist[`worker]!enlist worker),`gaps`windows`width!(count todo;count ws;cfg`width)];
    .qetl.window_order.arrange ws}

/ ------------------------------------------------------- FETCH / PUBLISH

/ Fetch one window under the retry policy.
/ .
/ Transport failures retry; data failures do not, because retrying a schema
/ mismatch produces the same mismatch more slowly. with_retry returns a dict
/ rather than throwing, so the caller decides what a terminal failure means -
/ here, the window fails and the run moves on.
/ .
/ Every fetched window is validated against the source contract.
/ Not belt-and-braces: a source that dropped a column returns rows where the
/ missing column reads as a NULL in most q code, so without this the worker
/ publishes nulls and records the window as covered. A refusal fails THAT
/ window, not the run, so the windows after it are still attempted (#2847).
.qetl.job.bounded.fetch:{[worker;range_from;range_to]
    cfg:.qetl.job.bounded.def worker;
    h:.qetl.job.bounded.read_state[worker;`handle];
    / The fifth, unused parameter is what makes this a projection. With four
    / it was a full application: the query ran HERE, before with_retry, so a
    / failing query skipped the retries and the failed-window path and threw
    / out of the run, and a working one handed with_retry a table that `t[]`
    / happened to return unchanged.
    / The source joins the window's log context for the fetch and its retries.
    r:.qetl.log.with_context[enlist[`source]!enlist cfg`source;
        .qetl.job.bounded.runtime.with_retry;
        (.qetl.job.bounded.runtime.policy[];
         {[worker;h;range_from;range_to;unused] last .qetl.job.bounded.batching.fetch_window[worker;h;range_from;range_to]}[worker;h;range_from;range_to])];
    .qetl.log.ch.dbg[`lifecycle;"fetch attempted";
        (enlist[`worker]!enlist worker),`range_from`range_to`state`attempts`rows!(range_from;range_to;r`state;r`attempts;
            $[`ok~r`state; count .qetl.source.primary[cfg`source;r`result]; 0N])];
    if[`failed~r`state; :r];
    $[count e:@[{[src;rows] .qetl.source.validate[src;rows]; ""}[cfg`source];r`result;{x}]; `state`kind`attempts`result`error!(`failed;`data;r`attempts;::;e); r]}

/ Publish a window's rows into the worker's dataset.
/ .
/ The dataset, not the source's `target` (#769): coverage, reactions, the run
/ ledger and the job graph are all keyed on the dataset, so the rows must land
/ there too. A source's target is only the dataset its first worker is named
/ after - every shipped worker fills it - and a second worker over the same
/ source with a dataset of its own fills that, not the first one's table.
/ .
/ Returns the row count, which finish_window records as rows_published. Zero
/ is legal and meaningful: an empty window is positive evidence the
/ range was examined and held nothing.
.qetl.job.bounded.publish:{[worker;batch]
    cfg:.qetl.job.bounded.def worker; w:.qetl.job.bounded.read_state[worker;`last_window];
    strategy:.qetl.job.bounded.runtime.write_strategy[worker;w]; .qetl.job.bounded.runtime.require_inside_partition[worker;batch];
    if[`replace=strategy; .qetl.job.bounded.runtime.require_inside_window[worker;batch;w]];
    opts:.qetl.job.bounded.runtime.write_opts[worker;strategy;w];
    n:.qetl.io.write_keyed[.qetl.io.for_cfg cfg;cfg`dataset;batch;opts];
    .qetl.job.bounded.write_state[worker;`last_batch;.qetl.io.kept[.qetl.io.for_cfg cfg;strategy;batch;opts`row_key]]; n}

/ The conflict strategy this run writes under: the operator's override when
/ one is set - on_conflict in config, UQF_ON_CONFLICT, or `uqs job backfill
/ --on-conflict` - else what the worker declared.
/ .
/ An override exists for the one-off: a worker that upserts by default, run
/ once with `replace to clear rows its source has since withdrawn.
/ @param worker the worker's name
/ @return the strategy, a symbol
.qetl.job.bounded.on_conflict:{[worker]
    v:.qetl.cfg.raw `on_conflict;
    cfg:.qetl.job.bounded.def worker;
    .qetl.io.require_strategy $[count v; `$v;
        `on_conflict in key cfg; cfg`on_conflict; .qetl.io.default_strategy]}

/ Save the cursor. Present because the contract requires it; the
/ write goes through .qetl.job.bounded.state so the checkpoint's spec-binding is not
/ re-implemented.
.qetl.job.bounded.checkpoint:{[worker;cursor] .qetl.job.bounded.state.save_checkpoint[worker;.qetl.window_order.stamped .qetl.job.bounded.spec worker;cursor]}

/ ------------------------------------------------------------------- RUN

/ Private: the run's progress as its metrics publish takes it, with the deadline and phase the worker's state keeps beside
/ it: read from the progress alone, the deadline was never published.
/ @private
.qetl.job.bounded.metrics_progress:{[worker] @[{[w] .qetl.job.bounded.read_state[w;`progress],`deadline`phase!.qetl.job.bounded.read_state[w;] each `deadline`phase};worker;{[e] ()!()}]}

/ Run one bounded pass to completion.
/ .
/ a window that exhausts its retries is TERMINAL for that window and
/ the run continues: failing the whole pass would throw away the windows that
/ did succeed, and their coverage is what makes the retry cheap. Failed
/ windows stay uncovered, so the next run plans them again.
/ .
/ A GUARD, with the work in run_body below. init takes the instance lock and
/ only cleanup releases it, so until #490 every way out of run_body that was
/ not `return` leaked it: a window that threw past the retry policy, a
/ contract error, an operator's ctrl-c. The run then logged `failed` and the
/ next one refused to start, naming a pid that had already exited.
/ .
/ The idiom is with_file_lock's, one file over in backfill_state.q: capture
/ (ok; value), release, then re-raise what was caught. An error path that
/ skips the release is how one failed run wedges every later one.
/ @param worker the worker's name
/ @return the run's result dictionary
.qetl.job.bounded.run:{[worker]
    r:@[{[w] (1b; .qetl.job.bounded.run_body w)};worker;{[e] (0b;e)}];
    if[not first r; .qetl.job.bounded.fail_run[worker;last r]];
    .qetl.job.bounded.metrics.publish[worker;.qetl.job.bounded.metrics_progress worker;1b]; .qetl.job.bounded.cleanup worker; / the run-end flush (#3602), then the release
    if[not first r; 'last r];
    last r}

/ Private: queue what an earlier, interrupted run of this worker wrote and
/ never finished, over this run's range.
/ .
/ A run killed after recording a window's coverage and before finishing its
/ HDB partition leaves that partition unsorted, without p#sym - correct rows
/ that as-of joins read wrongly. Coverage now calls the window done, so a
/ re-run plans nothing for it and finishes nothing, forever. Read off the
/ files (the killed run's to-do list died with it), for the dataset AND its
/ reactions' outputs, which the same manager finishes (#2494), over the window plus its output_reach (#3537). Not on a dry run.
/ @return how many partitions were queued
/ @private
.qetl.job.bounded.recover_unfinished:{[worker]
    if[not .qetl.job.bounded.runtime.allows`finish_store; :0];
    s:.qetl.job.bounded.spec worker; ds:(.qetl.job.bounded.def worker)`dataset;
    n:sum {[w;s;t] cfg:.qetl.job.bounded.def w; .qetl.io.recover[.qetl.io.for_cfg cfg;t;s`range_from;s[`range_to]+.qetl.io.output_reach cfg]}[worker;s] each distinct ds,.qetl.reaction.written_by ds;
    if[n>0;
        .qetl.log.ch.warn[`storage;"found partitions an earlier run wrote and never finished - finishing them with this run";
            (enlist[`worker]!enlist worker),enlist[`partitions]!enlist n]];
    n}

/ Private: the io manager's end-of-run step, behind the dry-run gate. A dry
/ run wrote nothing, so a store has nothing to finish - and an HDB writer's
/ finish asks the HDB to reload, which a rehearsal must not.
/ @param worker the worker's name
/ @private
.qetl.job.bounded.finish_store:{[worker]
    if[.qetl.job.bounded.runtime.allows`finish_store; .qetl.io.finish .qetl.io.for_cfg .qetl.job.bounded.def worker]}

/ The run itself. Never call this directly - `run` is what releases the lock.
/ @param worker the worker's name
/ @return the run's result dictionary
.qetl.job.bounded.run_body:{[worker]
    / Every run declares its own start. A second run in the same process - a
    / rerun that finds nothing to do, or an operator calling run[] again -
    / begins from the last run's outcome, and .qetl.status rightly refuses
    / going from there to `idle or `running without a new `starting.
    .qetl.job.bounded.write_state[worker;`clipped_to;0Np]; / the last run's clip is not this one's: cleared before `starting is written (#3317)
    if[not `ready~.qetl.job.bounded.read_state[worker;`phase]; .qetl.job.bounded.advance_phase[worker;`ready;""]];
    / The run's OWN cursor starts null, not at the loaded checkpoint. The
    / checkpoint's job is to inform the plan; from there the cursor tracks
    / what THIS run has published, in the order it publishes it. Seeding it
    / from the checkpoint broke restatement: a finished run's checkpoint is
    / range_to, so the first refilled window ended at or before it and
    / advanced_to refused a cursor that "stood still" - the strict-forward
    / rule, correct within a run, applied across two. The run then died after
    / doing the work but before recording it.
    .qetl.job.bounded.write_state[worker;`progress;.qetl.job.bounded.no_progress];
    / `running from here, not from the first window: recovering what an
    / interrupted run left and replaying failed reactions both write. Opens
    / the run's ledger row too, so every window this run materialises is
    / attributable to it, and an execution that dies mid-flight leaves a row
    / reading `running rather than no trace - see .qetl.run's header.
    .qetl.job.bounded.deadline.start worker; / the run's clock, before `running is written so the status file carries its deadline (bounded_stop.q)
    .qetl.job.bounded.advance_phase[worker;`running;""]; .qetl.job.bounded.pin_config worker; / pinned before anything is planned or fetched (bounded_pin.q)
    recovered:.qetl.job.bounded.recover_unfinished worker;
    replayed:.qetl.job.bounded.replay_reactions worker;
    cursor:.qetl.job.bounded.state.checkpoint_hint[worker;.qetl.window_order.stamped .qetl.job.bounded.spec worker];
    .qetl.job.bounded.withdraw_future worker;
    one:worker~.qetl.job.bounded.once.target;
    windows:.qetl.job.bounded.once.limit[worker;.qetl.job.bounded.own[worker;`plan][]]; / --once: the first planned window only (bounded_once.q)
    .qetl.job.bounded.write_state[worker;`progress;@[.qetl.job.bounded.read_state[worker;`progress];`windows_planned;:;count windows]];
    if[0=count windows;
        / "ran, found no work" is a SUCCESS, not a failure. An
        / orchestrator that cannot tell them apart retries a successful
        / no-op forever.
        / INFO, not DEBUG: "the run did nothing" is the question this answers.
        s:.qetl.job.bounded.spec worker; c:.qetl.job.bounded.read_state[worker;`clipped_to];
        .qetl.log.ch.info[`lifecycle;$[null c;"idle - every window in the range is already covered at this source_version";"idle - nothing left to plan before clipped_to, and the range after it is not complete yet: it stays uncovered for the next run"];
            (enlist[`worker]!enlist worker),`source_version`range_from`range_to`clipped_to!(s`source_version;s`range_from;s`range_to;c)];
        / Finish what recover_unfinished found, which is the only thing an
        / idle run has to do - and only then, so an idle run with nothing to
        / repair does not ask the HDB to reload for nothing.
        if[(recovered>0) or replayed>0; .qetl.job.bounded.finish_store worker];
        / Where coverage already stands, and what it still owes, for the
        / status file. An idle run that could not replay an owed reaction
        / is not idle: a derived dataset is stale (#632).
        owed:.qetl.job.bounded.owed_reactions worker;
        .qetl.job.bounded.write_state[worker;`progress;@[.qetl.job.bounded.read_state[worker;`progress];`cursor`reactions_owed;:;(cursor;count owed)]];
        / The phase REACHED, which is `failed if the run ledger refused it.
        / Nor is one whose covered days the HDB has lost: nothing was planned for them, and `idle` said they were there. `missed leads, as
        / the status readers take it: with nothing else amiss it is an idle run cut short, whose exit code with_short gives.
        missed:.qetl.io.missed_why worker;
        bad:.qetl.job.bounded.lost.notes[worker],$[count owed; enlist .qetl.job.bounded.owed_error owed; ()];
        note:$[count missed,bad; "; " sv missed,bad; .qetl.job.bounded.days.idle_note worker];
        ended:.qetl.job.bounded.advance_phase[worker;$[count bad; `partial; `idle];note];
        :.qetl.job.bounded.stop.with_short[worker;;note] (`state`windows_completed`windows_failed`rows_published`rows_fetched`cursor`reactions_owed!
            (ended;0;0;0;0;cursor;count owed)),$[count bad; enlist[`error]!enlist note; ()!()]];
    halt:.qetl.job.bounded.run_windows[worker;windows]; stopped:halt~`stopped; late:halt~`max_duration; / stops BETWEEN windows when asked, or past max_duration (bounded_stop.q)
    / The io manager's end-of-run step, after the LAST window and whatever
    / its outcome: a window that failed wrote nothing, but the ones that
    / succeeded may have left a store that is not finished data until this
    / runs (the HDB writer sorts and attributes its partitions here). A
    / manager with no finish - memory, discard - makes this a no-op, and a
    / dry run, which wrote nothing, gives it nothing to do.
    .qetl.job.bounded.finish_store worker;
    / A run whose windows all landed but whose reactions did not is
    / `partial, not `completed (#632): the worker's own data is complete, a
    / dataset derived from it is stale, and green would say otherwise to
    / Airflow and the browser. The coverage stays recorded either way, and
    / the next run re-fires what is owed before anything else.
    owed:.qetl.job.bounded.owed_reactions worker;
    .qetl.job.bounded.write_state[worker;`progress;@[.qetl.job.bounded.read_state[worker;`progress];`reactions_owed;:;count owed]];
    p:.qetl.job.bounded.read_state[worker;`progress]; lost:.qetl.job.bounded.lost.notes worker;
    / --once was asked for one window: written, it did its job, and a lost day is said without failing it
    if[(count lost) and one and 0=p`windows_failed; .qetl.log.ch.warn[`lifecycle;first lost;enlist[`worker]!enlist worker]; lost:()];
    result:`state`windows_completed`windows_failed`rows_published`rows_fetched`cursor`reactions_owed!
        ($[stopped;`stopped;late and `fail~(.qetl.job.bounded.def worker)`on_max_duration;`failed;$[(p[`windows_failed]>0) or 0<count[owed]+count lost;`partial;`completed]];
         p`windows_completed;p`windows_failed;p`rows_published;p`rows_fetched;p`cursor;count owed);
    / one summary line per run at INFO - the aggregate a fleet view wants,
    / without the per-window noise that stays at DEBUG.
    .qetl.log.ch.info[`lifecycle;"run finished";(enlist[`worker]!enlist worker),result];
    / The terminal move, so a finished worker does not read as wedged. The
    / per-window beat inside do_window is the one that catches a worker
    / stuck mid-window, which is the case a status file cannot show - it
    / says `running` and keeps saying it.
    why:.qetl.job.bounded.once.why[worker],.qetl.io.missed_why[worker],$[stopped; enlist .qetl.job.bounded.stop.why[p;count windows]; late; enlist .qetl.job.bounded.deadline.why[.qetl.job.bounded.deadline.limit worker;p;count windows]; ()];
    if[p[`windows_failed]>0;
        why,:enlist string[p`windows_failed]," of ",string[count windows]," window(s) failed - they stay uncovered, so a re-run retries them"];
    why,:lost,.qetl.job.bounded.days.why[worker;windows;p],.qetl.job.bounded.empty.why[worker;p;.qetl.job.bounded.runtime.mode[]],$[count owed; enlist .qetl.job.bounded.owed_error owed; ()];
    / Report the phase reached, not asked for: a run whose ledger close failed ends `failed (#675), as its result and exit code say.
    if[(count why) and not `completed~result`state; result[`error]:"; " sv why]; / why it fell short, for a --once outcome file too (#3259)
    result[`state]:.qetl.job.bounded.advance_phase[worker;result`state;$[count why; "; " sv why; ""]];
    result:.qetl.job.bounded.stop.with_short[worker;result;$[count why; "; " sv why; ""]]; / a success short of its range is one no exit code may hide
    / No cleanup here: `run` above releases on EVERY exit, this one included.
    / .
    / The release used to live on this line, which made it the happy path's
    / privilege - a run that threw never reached it. Before that it was on
    / the failure branch only, so a run that FAILED unlocked and a run that
    / SUCCEEDED did not. Moving it into the guard is what finally covers
    / both, and the operator's instinctive fix - `rm <worker>.lock` - never
    / worked anyway, because acquire_lock uses mkdir and the lock is a
    / directory.
    / .
    / In `run` rather than in the process script, because torq_backfill.q is
    / not the only caller: a test, or an operator at a q prompt, runs init
    / and run directly and leaked one just as readily. A bounded run has no
    / state to carry past its terminal state, so the run ending IS the
    / session ending. cleanup is idempotent, so a caller that also cleans up
    / (every test teardown does) is unaffected.
    result}

/ The exit code an orchestrator should see for a terminal run state.
/ .
/ HERE, not in scripts/processes/torq_backfill.q, because the states are this
/ file's vocabulary and this file already states what they mean - see `ran,
/ found no work is a SUCCESS` in run. Keeping the mapping next to the process
/ that exits let the two drift, and they did: torq_backfill.q read
/ `$[`completed~state; 0; 1]`, reasoning carefully about `partial` not being
/ success and never considering `idle` at all. So a run that correctly found
/ every window already covered exited 1, and Airflow - which reads the code -
/ marked it failed and retried it. A no-op retried forever is the exact
/ failure run's own comment warns about.
/ .
/ `partial` IS a failure, and deliberately: some windows failed, coverage
/ never claimed them, and a retry should pick them up.
/ @param state a run's terminal state
/ @return 0i when an orchestrator should read success, 1i for a failure, and for `stopped its own code (bounded_stop.q)
/ @eg .qetl.job.bounded.exit_code `completed  ->  0i
/ @eg .qetl.job.bounded.exit_code `idle  ->  0i
/ @eg .qetl.job.bounded.exit_code `partial  ->  1i
/ @eg .qetl.job.bounded.exit_code `failed  ->  1i
/ @eg .qetl.job.bounded.exit_code `planned  ->  0i
.qetl.job.bounded.exit_code:{[state] $[state in `completed`idle`validated`planned; 0i; state~`stopped; .qetl.job.bounded.stop.code; 1i]}


/ Release everything the worker holds, its stop file too whatever the end (#2930). release_lock
/ removes only this process's own lock (#3106), so a worker that never took it leaves another's in place (#2319).
.qetl.job.bounded.cleanup:{[worker]
    h:.qetl.job.bounded.read_state[worker;`handle];
    / The transport's `close`: hclose, the ODBC close, or for a local source's
    / directory nothing at all.
    closer:(.qetl.source.for_source (.qetl.job.bounded.def worker)`source)`close;
    if[not null h; closer h; .qetl.job.bounded.write_state[worker;`handle;0Ni]];
    .qetl.job.bounded.stop.clear worker; .qetl.job.bounded.state.release_lock worker}

\d .
