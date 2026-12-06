/ config_audit.q - an audit trail of runtime configuration changes
/ (.qetl.cfg.audit).
/ .
/ WHAT THIS CANNOT BE, and why the shape follows from it: q has no hook on
/ global assignment. There is no .z callback for
/ `.qpipe.job.cross_arbitrage.notional:5000000`, and a view (x::expr) recomputes
/ lazily when READ rather than firing when its inputs change. So nothing
/ can observe a change as it happens. The only thing that cannot be
/ bypassed is to look, periodically, and compare - which is what this does.
/ .
/ A setter (.qcfg.set, logging as it writes) would be airtight for anything
/ that used it and useless for a plain assignment - and this stack is
/ operated by ad-hoc IPC, where a plain assignment is the common case. So a
/ setter would audit exactly the changes made by people who did not need
/ auditing.
/ .
/ THE OTHER HALF IS ALREADY ON DISK. TorQ's logusage.q records every
/ incoming IPC command per process with .z.u, .z.a, the handle and the
/ command text. That is the ACTOR. This is the VALUE. Joining a
/ config_change row to the usage log at the same timestamp is how "who
/ changed the notional" gets answered; neither half can answer it alone.
/ .
/ WATCHED, NOT SCANNED. Not everything in a namespace is configuration -
/ .qpipe.job.cross_arbitrage.books is state, and large - and a snapshot of a
/ whole namespace every tick would be both wrong and expensive. Naming the
/ variables makes "what counts as configuration here" a fact in the tree
/ rather than a judgement each reader makes again.

\d .

/ owner -> the fully-qualified globals watched on its behalf. Keyed by
/ OWNER, not flat, because one process can hold jobs it does not run: a
/ process loads its own jobs' closure from src/etl/generated/load_plan.q
/ (#902) - peer jobs whose helpers they call among them - and a plain-q test
/ or tool loads the whole tree. A flat registry would make each process poll -
/ and report on - the config of jobs it is not running.
.qetl.cfg.audit.watched:(`symbol$())!()

/ fully-qualified name -> its last observed VALUE. The whole memory of this
/ module: a change is a disagreement with this.
/ .
/ The value, not its rendering: renderings are cut (at the console width,
/ then at max_render), so two values differing only past the cut compared
/ equal, and an edit to a watched list or dictionary went unrecorded (#604).
/ The null-symbol entry keeps the values a generic list - without it, the
/ first atom stored would type them, and a later list would throw 'type.
.qetl.cfg.audit.seen:(enlist `)!enlist (::)

/ A row per observed change, as its consumers see it. `old` is empty on the
/ FIRST observation of a name, which is deliberate - that row says what the
/ process started with, and a log that only records later edits cannot tell
/ you what they were edits from.
.qetl.cfg.audit.config_change:([] owner:`symbol$(); name:`symbol$(); old:(); new:(); as_of:`timestamp$())

/ The globals watched for one owner, empty when it declares none.
/ @param owner the job
/ @return the fully-qualified names
/ @eg .qetl.cfg.audit.watching[`nothing_declares_this] -> `symbol$()
.qetl.cfg.audit.watching:{[owner] $[owner in key .qetl.cfg.audit.watched; .qetl.cfg.audit.watched owner; `symbol$()]}

/ Declare the configuration an owner wants audited.
/ .
/ Called at load time from the file that owns the variables, beside their
/ definitions, so the declaration cannot drift away from the thing it
/ describes.
/ @param owner the job (or other unit) these belong to
/ @param names fully-qualified globals, e.g. `.qpipe.job.cross_arbitrage.notional
/ @return the names registered for that owner
/ @throws error if a name is not fully qualified, which would resolve
/   against whatever namespace happened to be current at poll time
/ @eg .qetl.cfg.audit.watch[`demo;`.qetl.cfg.audit.max_render] -> enlist `.qetl.cfg.audit.max_render
.qetl.cfg.audit.watch:{[owner;names]
    names:(),names;
    bare:names where not (string names) like ".*";
    if[count bare;
        '"qetl.cfg.audit.watch: ",(", " sv string bare)," must be fully qualified ",
            "(`.qpipe.job.x.notional, not `notional) - a bare name resolves against ",
            "whatever namespace is current when the poll runs"];
    / Fully qualified on the LEFT. `watched[owner]:x` inside a lambda amends
    / a LOCAL named watched, silently, and the registry outside stays empty -
    / which would make every poll return nothing and look like "no changes".
    / `already`, not `prior`: `prior` is a q keyword, and assigning to one
    / inside a lambda fails at LOAD time - the same trap torq_pipeline.q
    / documents for `desc` and `tables`.
    already:.qetl.cfg.audit.watching[owner];
    .qetl.cfg.audit.watched[owner]:distinct already,names;
    .qetl.cfg.audit.watched owner}

/ How a value is recorded: its -3! rendering, truncated.
/ .
/ A STRING, not the value. One column has to hold a timespan, a float, a
/ symbol list and a dictionary, and -3! renders all of them unambiguously
/ and reversibly enough to read. Truncated because a watched name that
/ turns out to be a large table should make the log ugly, not enormous.
/ @param name a fully-qualified global
/ @return its rendering, or a marker when nothing is defined at that name
/ @eg .qetl.cfg.audit.render[`.qetl.cfg.audit.nothing.is.here] -> "(undefined)"
.qetl.cfg.audit.render:{[name] .qetl.cfg.audit.shown @[get;name;{.qetl.cfg.audit.UNDEF}]}

/ Private: what an undefined name reads as. Not the symbol `undefined, which
/ a watched global may legitimately hold - a change to that value was not
/ recorded, and a defined `undefined showed as "(undefined)".
/ @private
.qetl.cfg.audit.UNDEF:(enlist `.qetl.cfg.audit.UNDEF)!enlist (::)

/ Private: a value as the old/new columns show it - in full up to the widest
/ console (.qetl.log.value1, not -3!, which stops at 80 columns), then cut at
/ max_render. Display only: changes are detected on the values.
/ @param v a value, or UNDEF
/ @return its rendering
/ @private
.qetl.cfg.audit.shown:{[v] $[v~.qetl.cfg.audit.UNDEF; "(undefined)"; .qetl.cfg.audit.max_render sublist .qetl.log.value1 v]}

/ The longest rendering recorded. A watched name is meant to be a scalar or
/ a short list; this bounds the damage when one is not.
.qetl.cfg.audit.max_render:200

/ Compare an owner's watched globals against what was last seen, and record
/ the differences.
/ .
/ STATEFUL BY DESIGN: it updates `seen` as it goes, so a change is reported
/ exactly once. Calling it twice in a row returns rows the first time and
/ nothing the second, which is the property that makes it safe on a timer.
/ @param owner the job whose config to check
/ @param as_of the observation timestamp
/ @return the change rows, empty when nothing moved
/ @eg count .qetl.cfg.audit.poll[`nothing_declares_this;2026.09.19D12:00:00.0] -> 0
.qetl.cfg.audit.poll:{[owner;as_of]
    names:.qetl.cfg.audit.watching[owner];
    if[0=count names; :0#.qetl.cfg.audit.config_change];
    rows:0#.qetl.cfg.audit.config_change;
    i:0;
    while[i<count names;
        name:names i;
        now:@[get;name;{.qetl.cfg.audit.UNDEF}];
        fresh:not name in key .qetl.cfg.audit.seen;
        if[fresh or not now~.qetl.cfg.audit.seen name;
            rows:rows upsert (owner;name;$[fresh; ""; .qetl.cfg.audit.shown[.qetl.cfg.audit.seen name]];.qetl.cfg.audit.shown[now];as_of);
            / fully qualified, for watch's reason
            .qetl.cfg.audit.seen[name]:now];
        i+:1];
    rows}

/ How often a watching process re-reads its configuration. A change made
/ over IPC shows up within this; a change made and reverted inside it does
/ not show up at all, which is the cost of having no assignment hook.
.qetl.cfg.audit.period:0D00:00:05.000

/ The job whose configuration THIS process audits, set by the runner.
/ .
/ A global rather than a value closed over by the timer function, for two
/ reasons that both bite. A q lambda does not close over its definer's
/ locals, so a captured `job` would not be visible at call time; and
/ `{[job] ...}[job]` is not a projection but a CALL - supplying every
/ argument runs the lambda and yields its result, which is how the first
/ version of this ran the poll exactly once, at wiring time, and left the
/ timer pointing at `()` (#295). One process runs one job, so a global is
/ also simply the truth.
.qetl.cfg.audit.owner_here:`

/ Poll this process's own job and publish whatever moved.
/ .
/ NILADIC, because that is what .qtorq.safe_timer's `@[f;::;handler]`
/ wrapper expects - see invariant 4 in scripts/processes/torq_pipeline.q.
/ .
/ It resolves the job's publish seam at CALL time rather than at wiring
/ time: the runner wires that seam after the job registers, so looking it
/ up any earlier captures the unwired stub.
/ @return nothing
/ @eg .qetl.cfg.audit.poll_and_publish[]
.qetl.cfg.audit.poll_and_publish:{[]
    if[null .qetl.cfg.audit.owner_here; :()];
    before:.qetl.cfg.audit.seen;
    rows:.qetl.cfg.audit.poll[.qetl.cfg.audit.owner_here;.z.p];
    if[0=count rows; :()];
    / poll marked these seen; a send that throws puts that back and rethrows,
    / or the next poll would find nothing new and the change is lost (#2322)
    .[get ` sv (.qetl.job.stream.def[.qetl.cfg.audit.owner_here]`ns),`publish;(`config_change;rows);
        {[before;e] `.qetl.cfg.audit.seen set before; 'e}[before]];
    }

/ Forget every observation, so the next poll reports each watched name as
/ new again. For tests and for a deliberate re-baseline; nothing in a
/ running process calls it.
/ @return nothing
/ @eg .qetl.cfg.audit.forget[]
.qetl.cfg.audit.forget:{[] .qetl.cfg.audit.seen::(enlist `)!enlist (::); }

\d .
