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

/ worker -> its configuration. `source` is the worker's registered .qetl.source
/ source, `dataset` the name coverage is recorded under (derived from `outputs`), `width` its window
/ size, `transform` the registered .qetl.transform transform its rows go through
/ between fetch and publish, and `ns` its namespace - DERIVED by define,
/ never supplied: see worker_root.
/ .
/ Named `worker_cfg`, not `cfg`: `cfg` is the LOCAL in define, init, plan,
/ fetch and publish, and a q local shadows a namespace global of the same
/ name - so `cfg[worker]:...` inside define would have written to the
/ parameter and left this registry silently empty. Not `cfgs` either, which
/ it was: a pluralised contraction is not a word.
/ .
/ A KEYED TABLE declared with its columns (#512), not a dictionary of
/ dictionaries: that collapses into a table on the first entry, depends on
/ every config having one key set, and on PeachQ throws on the second row.
/ Every config still has one key set - normalized gives each optional key its
/ default - but now the table is declared rather than emergent. The typed
/ columns hold what define validates to one type; the general ones hold a
/ function, a dictionary, a vector or (::). A row is .qetl.job.bounded.def;
/ the names are .qetl.job.bounded.defined.
.qetl.job.bounded.worker_cfg:([name:`symbol$()] source:`symbol$(); dataset:`symbol$(); width:`timespan$();
    transform:`symbol$(); ns:`symbol$(); partition:`symbol$(); procname:`symbol$(); note:();
    on_conflict:`symbol$(); source_version:`symbol$(); target_key:(); check:(); io:(); facts:(); window_column:`symbol$(); partition_column:`symbol$(); spare_by:`symbol$(); revision:`long$(); align:`timespan$(); output_reach:(); batching:(); pin:(); twin_of:`symbol$(); twin_calculation:`symbol$(); q:(); reads:(); settings:(); fill_columns:(); fill_when:`symbol$())

/ Every defined worker's name.
/ @return a symbol vector, empty when no worker has been defined
/ @eg .qetl.job.bounded.defined[]
.qetl.job.bounded.defined:{[] (key .qetl.job.bounded.worker_cfg)`name}

/ `transform` is REQUIRED, not optional like `check`. A check is a guard a
/ worker may honestly have no use for; a transform is the job itself. A
/ worker that publishes what it fetched says so by declaring a pass-through
/ transform, with examples - which makes "this job changes nothing" a tested
/ claim rather than an absence nobody decided.
.qetl.job.bounded.required_cfg:`source`outputs`width`transform

/ Every worker instance lives under this one namespace, as
/ .qpipe.job.<worker>: .qpipe.job.demo_deals_backfill, .qpipe.job.upstream_trades_backfill.
/ .
/ The library's own modules are flat by convention (one file, one
/ `\d .q<abbrev>`), and workers used to follow suit - .qddbf, .qevbf,
/ .qupbf, .qdbnbf - which put four instances of one shape beside .qetl.job.bounded,
/ .qetl.coverage and .qetl.source as if they were four more frameworks, and made each
/ instance's namespace a second name to invent, spell and keep in step with
/ the worker's registered name. Nesting them under one root separates
/ "the framework" from "what runs on it", lets `key `.qpipe.job` list every
/ loaded worker, and means a worker has exactly ONE name: define derives
/ the namespace from it, so there is nothing to keep in step.
.qetl.job.bounded.worker_root:`.qpipe.job

/ The namespace a worker's implementation lives in. The single spelling of
/ the `.qpipe.job.<worker>` rule; every caller that needs the namespace goes
/ through here or through the `ns` key define stores from it.
/ @param worker the worker's name
/ @return the namespace symbol, e.g. `.qpipe.job.demo_deals_backfill
/ @eg .qetl.job.bounded.namespace `demo_deals_backfill  ->  `.qpipe.job.demo_deals_backfill
.qetl.job.bounded.namespace:{[worker] ` sv .qetl.job.bounded.worker_root,worker}

/ ------------------------------------------------------- INHERITANCE

/ Private: a run's progress before it has made any.
/ @private
.qetl.job.bounded.no_progress:`windows_planned`windows_completed`windows_failed`rows_published`rows_fetched`cursor`reactions_owed!(0;0;0;0;0;0Np;0)

/ The globals every worker starts with. The first three are the contract's
/ contract; `handle` is the live connection or 0Ni on the fixture; `progress`
/ and `last_batch` are the run accumulators, one set PER WORKER because a q
/ lambda does not close over an enclosing local, so `each` over windows needs
/ a named place for the running totals - and two workers in one process must
/ not share it. `phase` is where the worker's run lifecycle stands - see
/ advance_phase. `live` says whether the run reads the real source (1b) or the
/ fixture (0b); it is stated rather than inferred from a null `handle`, which
/ also means "not opened yet" (#1201). `clipped_to` is where the plan cut the range short, 0Np when it did not (#2929).
.qetl.job.bounded.initial_state:`source_version`range_from`range_to`handle`live`progress`last_batch`last_window`phase`clipped_to!
    (`;0Np;0Np;0Ni;0b;.qetl.job.bounded.no_progress;();`range_from`range_to!0N 0Np;`;0Np)

/ The methods every worker gets: the contract's five, taken from the
/ contract itself so the two cannot drift, plus the three the launcher and
/ the tests call through the worker's namespace.
.qetl.job.bounded.inherited_methods:.qetl.job.bounded.state.bounded_worker_methods,`spec`run`cleanup

/ Private: the delegating lambda for one method, built from the shell
/ function's own parameter list so its signature is the shell's minus
/ `worker`. For `fetch it is
/   {[range_from;range_to] .qetl.job.bounded.fetch[`demo_deals_backfill;range_from;range_to]}
/ which is what the hand-written one used to say, and what `.qpipe.job.x.fetch`
/ at the prompt still shows. A real lambda rather than a projection for
/ that readability, and because the niladic ones - run[], cleanup[] - have
/ no projection form: a projection with every argument supplied is a call.
/ @private
.qetl.job.bounded.delegate:{[worker;nm]
    / value of the NAME is the function; value of the function is its
    / parse tree, whose second element is the parameter list.
    args:1_(value value ` sv `.qetl.job.bounded,nm)[1];
    value "{[",(";" sv string args),"] .qetl.job.bounded.",string[nm],"[",.Q.s1[worker],
        $[count args; ";",";" sv string args; ""],"]}"}

/ Private: give a worker namespace every inherited name it has not defined.
/ .
/ Only the ABSENT names, which is the whole override mechanism: a worker
/ that defined its own `publish` before calling define keeps it. It is also
/ what makes a reload safe - a worker file re-runs its own define, and the
/ state its previous run left behind is not reset under it.
/ @private
.qetl.job.bounded.inherit:{[worker;ns]
    have:.qetl.job.bounded.state.ns_names ns;
    globals:(key .qetl.job.bounded.initial_state) except have;
    {[ns;nm;v] (` sv ns,nm) set v}[ns;;]'[globals;.qetl.job.bounded.initial_state globals];
    methods:.qetl.job.bounded.inherited_methods except have;
    {[ns;worker;nm] (` sv ns,nm) set .qetl.job.bounded.delegate[worker;nm]}[ns;worker;] each methods;
    }

/ The partition every worker fills when it does not declare one.
/ .
/ ` is .qetl.coverage's "this dataset has no partition dimension" sentinel, so an
/ existing worker that names no partition keeps recording and reading exactly
/ the rows it always did. Declaring `partition` is what opts a dataset into
/ being filled by several workers at once (#185); not declaring it leaves the
/ old one-worker-per-dataset behaviour in place, refusal and all.
.qetl.job.bounded.unpartitioned:`

/ The keys a worker MAY declare. Absent ones are filled with (::) at
/ registration, which is not tidiness - it is load-bearing.
/ .
/ `config` is a dictionary of dictionaries, and q coerces same-keyed dicts
/ into a TABLE. That coercion was happening by accident: with two workers
/ declaring different keys, `value config` became a table anyway and every
/ worker silently acquired every other worker's keys - demo_events_backfill
/ reported a `check` it had never declared. Worse, a worker declaring a key
/ no earlier worker had made registration fail outright with 'mismatch,
/ because a table cannot gain a column that way.
/ .
/ Normalising every config to the same key set makes the table shape
/ INTENDED rather than emergent: registration order stops mattering, a new
/ optional key is one entry here, and no worker is handed a key it did not
/ ask for with a value it did not choose.
/ `facts` is the worker's hook into materialisation metadata: a
/ monadic function from the fetched batch to a dict of symbol labels, whose
/ result is attached to the window's materialisation. The framework records
/ what it can know without a schema - rows, source_version, dry_run - and
/ this is where anything needing domain knowledge goes: the min and max of
/ the time column, a null fraction on the column that matters, a checksum.
/ Optional, for the same reason `check` is: metadata written to satisfy a
/ requirement rather than to be read is worse than none. `pin` is the configuration-snapshot hook (bounded_pin.q, #1999).
.qetl.job.bounded.optional_cfg:`check`io`facts`partition`batching`pin`reads`settings

/ Declare a worker's configuration.
/ .
/ Validated here rather than at first use, because a declaration is one
/ literal with nothing to defer - the same reasoning .qetl.source.define follows
/ and the opposite of .qetl.job.bounded.state.register, whose methods appear as a file
/ loads.
/ @param worker the worker's name
/ @param decl dict of source, outputs (exactly one dataset), width, transform, and optionally
/   check, facts, partition, io, procname (default `<worker>1, unique across both shells), note,
/   on_conflict (default `upsert - see .qetl.io's CONFLICTS), target_key
/   (default the source's row_key - see require_target_key),
/   window_column (the OUTPUT column that carries the window's time - see
/   require_window_column), partition_column (the output column holding the partition, #1476), spare_by (a rebuild worker's replace of a whole date spares the rows of every partition another worker fills, by this output column - #3566; used by the rebuild workers only) and
/   source_version (the default release a run records coverage under; none
/   by default, so a run must name one), revision (the output logic's, #1097), align (bar width; an unaligned run is refused, #1303), output_reach (a timespan, or a niladic lambda read when the plan is cut: how far past its window a row's time can run, so the plan stops short of a day the rows would land in, #3516) and
/   batching (compute batching inside a window, off unless declared - bounded_batching.q, #1921) pin (a niladic function recording the configuration snapshot its rows name - bounded_pin.q), and `twin_of with `twin_calculation (the streaming job it repairs, held to its output, contract and calculation whenever both load - twin.q, #2103), and q (the q interpreters it runs on, e.g. "kdbx>=4.1 peachq" - declared.q, #2747), and reads (the tables it reads from the HDB, a symbol list: a runtime that holds all of them has this worker, #3032), and settings (process settings for its runs, a dict of symbol key to value - .qetl.settings; `--set` outranks them, #3480), and fill_columns with fill_when (the gaps an on_conflict `fill patches - bounded_conflict.q, #3486)
/ @throws error naming every missing or malformed field at once
.qetl.job.bounded.define:{[worker;decl]
    .qetl.declared.require_form["";worker;decl];
    / Both execution modes share .qpipe.job, so a name cannot belong to both.
    if[worker in key .qetl.job.stream.jobs;
        '"define: ",string[worker]," is already a streaming job - job names must be unique across execution modes"];
    / `dataset` is retired, and require_outputs says so with a migration message of
    / its own: it is left out of the unknown-key check so that message is the one raised.
    .qetl.declared.refuse_unknown["define: ",string worker;"a worker";`dataset _ decl;
        `outputs,(cols value .qetl.job.bounded.worker_cfg) except `dataset];
    decl:.qetl.twin.require_declared[worker;.qetl.job.bounded.require_outputs[worker;decl]];
    missing:.qetl.job.bounded.required_cfg where not .qetl.job.bounded.required_cfg in key decl;
    if[count missing;
        '"define: ",string[worker]," is missing ",", " sv string missing];
    / The namespace is not configurable, and a supplied one is refused rather
    / than overwritten: a worker declared with `ns`.qddbf would be looked for
    / under .qpipe.job.demo_deals_backfill regardless, and the author would learn
    / that from a contract failure at init, not from define naming the key.
    if[`ns in key decl;
        '"define: ",string[worker],"'s namespace is derived - .qpipe.job.",string[worker]," - not configured; drop the ns key"];
    / A key no column holds would have nowhere to go: refused by name (above, first), where
    / the collapsed dictionary this was refused it with a bare 'mismatch.
    decl[`ns]:.qetl.job.bounded.namespace worker;
    if[not -16h=type decl`width;
        '"define: ",string[worker],"'s width must be a timespan, e.g. 1D"];
    if[not (decl`width)>0D00:00;
        '"define: ",string[worker],"'s width must be positive - a zero width plans infinitely many empty windows"];
    / Validate the io manager HERE, not at first write. A worker with a
    / malformed manager should fail at declaration, not halfway through a
    / backfill having already fetched a window it is now unable to store.
    .qetl.io.for_cfg decl;
    .qetl.source.def .qetl.declared.require_symbol["define: ",string worker;`source;decl`source;"the name of a registered source"];
    .qetl.job.bounded.require_transform[worker;decl]; .qetl.twin.check_worker[worker;decl];
    / Refuse two workers filling one dataset AND PARTITION (#60, #185).
    / .
    / This used to refuse on the dataset alone, because coverage had no
    / partition dimension: stage_completion recorded (dataset; version;
    / range; rows), so two workers writing one dataset produced rows nothing
    / could tell apart. That refusal was correct given the schema and it was
    / also the ceiling on parallelism - one worker per dataset, however large
    / the range.
    / .
    / Coverage now carries `partition`, so the pair is what has to be unique.
    / Two workers on one dataset filling `EURUSD and `USDJPY record rows that
    / no read composes, because every read filters partition= with equality.
    / Two workers on the SAME pair are still refused, and for the unchanged
    / reason: their coverage would compose and a gap-ridden range would read
    / as complete.
    / .
    / The unpartitioned sentinel is a partition like any other here, so two
    / workers that both decline to declare one still clash - which keeps every
    / existing worker's guarantee exactly as it was.
    part:$[`partition in key decl; decl`partition; .qetl.job.bounded.unpartitioned];
    if[not -11h=type part;
        '"define: ",string[worker],"'s partition must be a symbol, or ` for a dataset with no partition dimension"];
    / Resolved before storage, so `worker_cfg` never holds (::) here and the clash
    / comparison below is symbol against symbol. Every other optional key can
    / be absent because nothing compares them; this one is compared.
    decl[`partition]:part;
    / The process that runs this worker, and a line on why it is deployed the
    / way it is. Both feed the uqs process registry, which is DERIVED
    / from these declarations rather than kept as a second list. Resolved
    / before storage for the reason partition is: worker_cfg's rows share one
    / shape, and a column that is a symbol on one row and (::) on the next
    / stops the next assignment fitting.
    decl[`procname]:.qetl.job.claim_procname["define: ",string worker;worker;decl;worker];
    note:$[`note in key decl; decl`note; ""];
    if[not 10h=type note;
        '"define: ",string[worker],"'s note must be a string"];
    decl[`note]:note; decl[`q]:.qetl.declared.stored_q["define: ",string worker;decl]; decl[`reads]:.qetl.declared.stored_symbols["define: ",string worker;`reads;decl;"the HDB tables it reads"]; decl[`settings]:.qetl.settings.require_declared["define: ",string worker;decl];
    / What a write does with a row whose row_key is already there. Resolved
    / before storage for the reason partition is, and checked here so a typo
    / fails the declaration rather than the first window.
    oc:$[`on_conflict in key decl; decl`on_conflict; .qetl.io.default_strategy];
    if[not -11h=type oc;
        '"define: ",string[worker],"'s on_conflict must be a symbol, e.g. `upsert"];
    decl[`on_conflict]:@[.qetl.io.require_strategy;oc;{[w;e] '"define: ",string[w],"'s ",e}[worker]];
    / The source_version a run uses when it names none, for a source never
    / restated. ` declares none, so a run must: for a source that CAN be, a
    / default would file a restatement under the old version, as covered.
    dv:$[`source_version in key decl; decl`source_version; `];
    if[not -11h=type dv;
        '"define: ",string[worker],"'s source_version must be a symbol, e.g. `v1 - the release a run records coverage under when it names none"];
    decl[`source_version]:$[null dv; dv; .qetl.job.bounded.require_version[string[worker],"'s source_version";dv]];
    decl[`target_key]:.qetl.job.bounded.require_target_key[worker;decl];
    decl[`window_column]:.qetl.job.bounded.require_window_column[worker;decl]; decl:.qetl.job.bounded.conflict.declared["define: ",string worker;decl;cols (.qetl.transform.require["define: ",string worker;decl`transform])`output];
    / Batching is validated and normalized HERE, only when declared: a stored declaration
    / read back with .qetl.job.bounded.def carries (::) for it, and that is "off", not a malformed dictionary.
    if[$[`batching in key decl; not (::)~decl`batching; 0b]; decl[`batching]:.qetl.job.bounded.batching.require[worker;decl]];
    decl[`revision]:.qetl.job.bounded.runtime.require_revision[worker;decl]; decl[`align]:.qetl.job.bounded.runtime.require_align[worker;decl]; decl[`output_reach]:.qetl.io.require_output_reach[worker;decl]; decl[`partition_column]:.qetl.job.bounded.runtime.require_partition_column[worker;decl]; decl[`spare_by]:.qetl.job.bounded.runtime.require_spare_by[worker;decl]; decl[`pin]:.qetl.job.bounded.require_hooks[worker;decl];
    / Mask over the WHOLE registry first, then drop this worker - filtering the key
    / list before applying the mask pairs a shortened list with a full-length
    / boolean, which q indexes without complaint and which reports the wrong
    / worker as the claimant.
    ds:decl`dataset;
    clash:exec name from .qetl.job.bounded.worker_cfg where dataset=ds, partition=part;
    clash:clash except worker;
    if[count clash;
        '"define: ",string[worker]," declares dataset ",string[decl`dataset],
         / PARENTHESISED. q evaluates right to left, so
         / `", " sv string clash, " - two workers..."` makes `sv` join the
         / EXPLANATION character by character - the message came out as
         / "fx_rates_eurusd,  , -,  , t, w, o,  , w, o, r, k, e, r, s". The
         / test only checked that the claimant's name appeared, which it
         / did, immediately before the wreckage.
         "[",string[part],"], already claimed by ",(", " sv string clash),
         " - two workers on one dataset and partition produce coverage rows nothing can tell apart"];
    / Normalise to the full key set before storing - see optional_cfg.
    stored:.qetl.job.bounded.normalized decl; .qetl.declared.refuse_redeclared["define: ",string worker;"worker";.qetl.job.bounded.worker_cfg;worker;stored];
    `.qetl.job.bounded.worker_cfg upsert (worker,stored cols value .qetl.job.bounded.worker_cfg);
    / Last, so a refused declaration leaves no half-stamped namespace behind.
    .qetl.job.bounded.inherit[worker;decl`ns];
    worker}

/ Private: the declared transform exists and reads exactly this worker's
/ source.
/ .
/ A source with one input: the transform reads one input, and its schema must
/ be the source contract's fields and types. A source with supporting inputs
/ (#617): the transform reads exactly the source's inputs, by name, and each
/ input's schema must be that input's contract. Checked at declaration so a
/ transform written against a different shape than the source delivers fails
/ when the worker is defined, not on the first window of a backfill. A
/ transform taking as_of is refused: a window has no single instant it is
/ "as of", and choosing one here would be guessing at what the transform
/ means by it.
/ @private
.qetl.job.bounded.require_transform:{[worker;cfg]
    who:"define: ",string[worker];
    if[not -11h=type cfg`transform;
        'who,"'s transform must be the name of a .qetl.transform transform"];
    d:.qetl.transform.require[who;cfg`transform];
    src:.qetl.source.def cfg`source;
    several:0<count src`supporting;
    if[(not several) and not 1=count d`inputs;
        'who,"'s transform ",string[cfg`transform]," must read exactly one input, the fetched batch"];
    if[d`as_of;
        'who,"'s transform ",string[cfg`transform]," takes as_of, which a bounded window cannot supply"];
    contract:flip (src`columns)!{[c] $[(c=" ") or c within "AZ"; (); c$()]} each src`types;
    if[not several;
        p:.qetl.transform.problems[contract;first value d`inputs;0b];
        if[count p;
            'who,"'s transform ",string[cfg`transform]," does not read source ",string[cfg`source],"'s contract: ","; " sv p];
        :(::)];
    contracts:((enlist src`table_name)!enlist contract),src`supporting;
    if[not (asc key d`inputs)~asc key contracts;
        'who,"'s transform ",string[cfg`transform]," must read source ",string[cfg`source],"'s inputs ",
         (", " sv string key contracts)," - it reads ",", " sv string key d`inputs];
    p:raze {[ins;contracts;nm]
        (string[nm],": "),/:.qetl.transform.problems[contracts nm;ins nm;0b]
      }[d`inputs;contracts] each key contracts;
    if[count p;
        'who,"'s transform ",string[cfg`transform]," does not read source ",string[cfg`source],"'s contracts: ","; " sv p];
    }

/ Private: the columns on_conflict matches rows by, in the TARGET's names.
/ .
/ The source's row_key names source columns - the contract requires it - but
/ publish matches the transformed batch, and a transform may rename the very
/ columns the key is made of (databento's symbol/ts_event become sym/time,
/ upstream_trades' ex becomes venue). So the key the writer uses is the
/ worker's to declare, defaulting to the source row_key for a transform that
/ keeps its names. Either way it must be among the transform's declared
/ output columns: checked here, so a key the transform drops fails the
/ declaration rather than every window with an error that only names a column.
/ @return the target key as a symbol vector
/ @private
.qetl.job.bounded.require_target_key:{[worker;decl]
    k:$[`target_key in key decl; decl`target_key; .qetl.source.row_key decl`source];
    if[not 11h=abs type k;
        '"define: ",string[worker],"'s target_key must be a symbol or symbol vector naming output columns"];
    k:(),k;
    out:cols (.qetl.transform.require["define: ",string worker;decl`transform])`output;
    absent:k where not k in out;
    if[count absent;
        '"define: ",string[worker],"'s ",$[`target_key in key decl;"target_key";"source row_key"],
         " names ",(", " sv string absent)," which transform ",string[decl`transform],
         " does not output (",(", " sv string out),")",
         $[`target_key in key decl;"";" - declare target_key in the output's column names"]];
    k}

/ Private: the output column that carries the window's time, ` when none does.
/ .
/ `replace clears the window's rows by this column, so it must be the column the
/ window was CUT on, as the output holds it. Declared with window_column when
/ the transform moves it: hdb_fx_markouts_backfill's `time` is trade_time+horizon,
/ the fill's time plus the markout horizon, so clearing by `time` deletes
/ markouts a neighbouring window wrote (#972). Undeclared, it is the source's
/ time_column when the output keeps it, else `time (a transform that renamed it),
/ else none - and a worker with none cannot `replace; see require_replaceable.
/ @return the column, a symbol
/ @throws error when a declared window_column is not a symbol naming an output column
/ @private
.qetl.job.bounded.require_window_column:{[worker;decl]
    out:cols (.qetl.transform.require["define: ",string worker;decl`transform])`output;
    if[`window_column in key decl;
        c:decl`window_column;
        if[not -11h=type c;
            '"define: ",string[worker],"'s window_column must be a symbol naming an output column"];
        if[not c in out;
            '"define: ",string[worker],"'s window_column ",string[c]," is not among transform ",
             string[decl`transform],"'s output columns (",(", " sv string out),")"];
        :c];
    st:(.qetl.source.def decl`source)`time_column;
    $[st in out; st; `time in out; `time; `]}

/ Private: refuse `replace for a worker whose output has no column the window
/ was cut on.
/ @param worker the worker's name
/ @return the window column
/ @throws error when the strategy in force is `replace and there is no such column
/ @private
.qetl.job.bounded.require_replaceable:{[worker]
    c:(.qetl.job.bounded.def worker)`window_column;
    if[(`replace=.qetl.job.bounded.on_conflict worker) and null c;
        '"on_conflict replace: ",string[worker],"'s output has neither its source's time column ",
         string[(.qetl.source.def (.qetl.job.bounded.def worker)`source)`time_column]," nor time, so it cannot tell which rows ",
         "the window wrote - declare window_column, or use upsert"];
    c}

/ The source_version a run of `worker` uses when it names none, or ` when the
/ worker declares no default and a run must name one.
/ @param worker the worker's name
/ @return a symbol
/ @eg .qetl.job.bounded.default_version `demo_deals_backfill  ->  `
.qetl.job.bounded.default_version:{[worker] (.qetl.job.bounded.def worker)`source_version}

/ Private: a config carrying every optional key, absent ones as (::).
/ @private
.qetl.job.bounded.normalized:{[cfg]
    missing:.qetl.job.bounded.optional_cfg where not .qetl.job.bounded.optional_cfg in key cfg;
    if[0=count missing; :cfg];
    cfg,missing!count[missing]#enlist (::)}

/ One worker's configuration, or a refusal naming it.
/ .
/ Throws rather than returning a null for the same reason .qetl.source.def
/ does: a caller handed an empty dict fails later and somewhere else.
/ @param worker the defined worker's name, as a symbol
/ @return the config dict (source, dataset, width, transform, partition,
/   and the derived ns)
/ @throws error naming the worker when define was never called for it
/ @eg .qetl.job.bounded.def `demo_deals_backfill
.qetl.job.bounded.def:{[worker]
    .qetl.declared.require_defined["bounded worker";worker;.qetl.job.bounded.defined[]];
    .qetl.job.bounded.worker_cfg worker}

/ One worker's partition, resolved.
/ .
/ Exists so no call site repeats `$[`partition in key cfg;...;`]`. define
/ stores the resolved value, so this is a plain lookup - but going through a
/ named function means a worker's partition has exactly one spelling wherever
/ it is needed, which is what the coverage reads depend on.
/ @param worker the defined worker's name
/ @return its partition symbol, ` when it declared none
/ @eg .qetl.job.bounded.partition_of `demo_deals_backfill
.qetl.job.bounded.partition_of:{[worker] (.qetl.job.bounded.def worker)`partition}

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
/ @return dict of cursor, rows_published, rows_fetched, windows_completed, reactions_owed and clipped_to (#3317)
/ @private
.qetl.job.bounded.progress_now:{[worker]
    d:`cursor`rows_published`rows_fetched`windows_completed`reactions_owed!(0Np;0;0;0;0);
    p:@[.qetl.job.bounded.read_state[worker;];`progress;{[e] ()!()}];
    c:@[.qetl.job.bounded.read_state[worker;];`clipped_to;{[e] 0Np}]; $[99h=type p; d,(key[d] inter key p)#p; d],enlist[`clipped_to]!enlist $[-12h=type c; c; 0Np]}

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
    call[.qetl.status.write_status;(worker;.qetl.job.bounded.instance worker;row`status;.qetl.job.bounded.spec worker;.qetl.job.bounded.progress_now worker;err)];
    closed:$[(`finish~row`run_ledger) and `running~was; call[.qetl.job.bounded.end_run;(worker;to;.qetl.job.bounded.run_totals worker)]; (1b;"")];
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
    s:.qetl.job.bounded.check_static[worker;run_spec];
    / A configured row is checked here too - a stub, a transport mismatch or
    / an unset secret variable - so validate catches what init would. Its
    / result may hold a secret, so it is dropped.
    if[(.qetl.source.credential_origin cfg`source) in `settings`shared_settings; .qetl.source.resolve_setting cfg`source];
    s,`state`worker`source`dataset`width`windows`on_conflict`live!
        (`validated;worker;cfg`source;cfg`dataset;cfg`width;
         count .qetl.job.bounded.runtime.windows[s`range_from;s`range_to;cfg`width];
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
    as_of:.z.p;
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
    todo:.qetl.job.bounded.days.remaining[worker;.qetl.job.bounded.runtime.remaining[cfg`dataset;cfg`partition;s`source_version;as_of];s`range_from;to]; / the named days only, when the run was given days (bounded_days.q)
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
    .qetl.job.bounded.write_state[worker;`last_batch;.qetl.io.kept[strategy;batch;opts`row_key]]; n}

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
    .qetl.job.bounded.metrics.publish[worker;@[.qetl.job.bounded.read_state[worker;];`progress;{[e] ()!()}];1b]; .qetl.job.bounded.cleanup worker; / the run-end flush (#3602), then the release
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
    .qetl.job.bounded.advance_phase[worker;`running;""]; .qetl.job.bounded.pin_config worker; / pinned before anything is planned or fetched (bounded_pin.q)
    recovered:.qetl.job.bounded.recover_unfinished worker;
    replayed:.qetl.job.bounded.replay_reactions worker;
    cursor:.qetl.job.bounded.state.checkpoint_hint[worker;.qetl.window_order.stamped .qetl.job.bounded.spec worker];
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
        ended:.qetl.job.bounded.advance_phase[worker;$[count owed; `partial; `idle];$[count owed; .qetl.job.bounded.owed_error owed; .qetl.job.bounded.days.idle_note worker]];
        :`state`windows_completed`windows_failed`rows_published`rows_fetched`cursor`reactions_owed!
            (ended;0;0;0;0;cursor;count owed)];
    stopped:.qetl.job.bounded.run_windows[worker;windows]; / stops BETWEEN windows when asked (bounded_stop.q)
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
    p:.qetl.job.bounded.read_state[worker;`progress];
    result:`state`windows_completed`windows_failed`rows_published`rows_fetched`cursor`reactions_owed!
        ($[stopped;`stopped;$[(p[`windows_failed]>0) or 0<count owed;`partial;`completed]];
         p`windows_completed;p`windows_failed;p`rows_published;p`rows_fetched;p`cursor;count owed);
    / one summary line per run at INFO - the aggregate a fleet view wants,
    / without the per-window noise that stays at DEBUG.
    .qetl.log.ch.info[`lifecycle;"run finished";(enlist[`worker]!enlist worker),result];
    / The terminal move, so a finished worker does not read as wedged. The
    / per-window beat inside do_window is the one that catches a worker
    / stuck mid-window, which is the case a status file cannot show - it
    / says `running` and keeps saying it.
    why:$[stopped; enlist .qetl.job.bounded.stop.why[p;count windows]; ()];
    if[p[`windows_failed]>0;
        why,:enlist string[p`windows_failed]," of ",string[count windows]," window(s) failed - they stay uncovered, so a re-run retries them"];
    why,:.qetl.job.bounded.days.why[worker;windows;p],.qetl.job.bounded.empty.why[worker;p;.qetl.job.bounded.runtime.mode[]],$[count owed; enlist .qetl.job.bounded.owed_error owed; ()];
    / Report the phase reached, not asked for: a run whose ledger close failed ends `failed (#675), as its result and exit code say.
    if[(count why) and not `completed~result`state; result[`error]:"; " sv why]; / why it fell short, for a --once outcome file too (#3259)
    result[`state]:.qetl.job.bounded.advance_phase[worker;result`state;$[count why; "; " sv why; ""]];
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

/ Private: open this execution's run, tolerating an absent .qetl.run.
/ .
/ Wrapped for the same reason .qetl.coverage.current_run is: run.q is not a load-time
/ dependency of this file, and a worker loaded by one of the minimal test
/ loaders should still run. Attribution is an addition to what a run records,
/ never a precondition for running one.
/ .
/ It records what the run was asked to do - dataset, source_version, range
/ and window width - the same columns for every worker, so etl_runs reads as
/ one table of every backfill.
/ @private
.qetl.job.bounded.begin_run:{[worker]
    / Not on a dry run: a rehearsal's row in etl_runs reads as a run.
    if[not .qetl.job.bounded.runtime.allows`record_run; :(::)];
    / Attached HERE, as init attaches the coverage ledger: a runner that did not
    / (scripts/jobs/run_backfill.q, or any script driving a worker) got a begin
    / that failed silently, then an end that could not record, and a run that
    / did all its work reported `failed and exited 1.
    @[{[w] cfg:.qetl.job.bounded.def w; s:.qetl.job.bounded.spec w;
        .qetl.run.attach[];
        .qetl.run.begin[w;`dataset`source_version`range_from`range_to`width!
            (cfg`dataset;s`source_version;s`range_from;s`range_to;cfg`width)]; if[count f:.qetl.window_order.run_facts[],.qetl.settings.run_facts[],.qetl.job.bounded.conflict.run_facts[.qetl.job.bounded.on_conflict w],(.qetl.job.bounded.days.run_facts w),.qetl.source.skew_facts[]; .qetl.run.record[cfg`dataset;s`range_from;s`range_to;f]]};
      worker;{[w;e] .qetl.log.ch.warn[`coverage;"could not open a run in the run ledger";(enlist[`worker]!enlist w),enlist[`error]!enlist e];}[worker]]}

/ Private: close this execution's run with its outcome.
/ .
/ The run's state is the worker's own result state - `completed, `partial or
/ `idle - rather than a separate vocabulary, so a reader of etl_runs and a
/ reader of the worker's log see the same word for the same outcome.
/ .
/ With the run's counts: windows planned, completed and failed, and rows
/ published.
/ Never throws - it runs after the status file already says how the run
/ ended - but no longer swallows: (1b;"") when the row is closed or none was
/ opened (begin_run warned, #3338), (0b;error) when the close failed, for advance_phase to act
/ on (#675). A close that failed silently left the file `completed and the
/ row `running for good.
/ @private
.qetl.job.bounded.end_run:{[worker;state;counts]
    if[(not .qetl.job.bounded.runtime.allows`record_run) or not .qetl.run.is_running[]; :(1b;"")];
    .[{.qetl.run.finish_for[x;y;z]; (1b;"")};(worker;state;counts);{[e] (0b;$[10h=type e; e; .Q.s1 e])}]}

/ Private: the counts the worker's progress holds, as end_run records them.
/ @private
.qetl.job.bounded.run_totals:{[worker]
    p:.qetl.job.bounded.read_state[worker;`progress];
    .qetl.job.bounded.run_counts[p`windows_planned;p`windows_completed;p`windows_failed;p`rows_published]}

/ Private: a run's counts, as end_run records them.
/ @private
.qetl.job.bounded.run_counts:{[planned;completed;failed;rows]
    `windows_planned`windows_completed`windows_failed`rows_published!(planned;completed;failed;rows)}

/ Private: one window, end to end. Accumulates into the worker's own
/ `progress` rather than returning, because a q lambda does not close over an
/ enclosing local and `each` over windows needs somewhere to put the totals.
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
    .qetl.job.bounded.metrics.after[worker;@[.qetl.job.bounded.read_state[worker;];`progress;{[e] ()!()}];.qetl.log.with_context[ctx;.qetl.job.bounded.window_body;(worker;w)]]}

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
        / The rows written - last_batch, which publish folds as the write did
        / (#2879) - and the IO manager go with it: a reaction reads what was
        / published, and writes its own output where this worker wrote - no
        / root table to read back under .qetl.io.hdb (#541).
        @[{[a] .qetl.reaction.notify_published_for . a};
          (cfg`dataset;cfg`partition;(.qetl.job.bounded.spec worker)`source_version;w`range_from;w`range_to;.qetl.job.bounded.read_state[worker;`last_batch];.qetl.io.for_cfg cfg);
          {[worker;w;e] .qetl.log.ch.err[`lifecycle;"reactions to this window not queued";(enlist[`worker]!enlist worker),`range_from`range_to`error!(w`range_from;w`range_to;e)]}[worker;w]]];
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

/ Private: FETCH the window from the source, through the worker's own fetch so
/ an override still applies. A fetch that gave up carries its classified kind
/ and the attempts it made.
/ @private
.qetl.job.bounded.stage_fetch:{[worker;s]
    w:s`window;
    f:.qetl.job.bounded.own[worker;`fetch][w`range_from;w`range_to];
    if[`failed~f`state;
        :.qetl.job.bounded.failed_with[s;"window failed";`kind`attempts`error!(f`kind;f`attempts;f`error)]];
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
/ out of the order the plan gave - a bug worth refusing loudly. .qetl.job.continuous.advance
/ holds the continuous cursor to the same rule.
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

/ Release everything the worker holds, its stop file too whatever the end (#2930). release_lock
/ removes the lock whoever holds it, so call this only from a worker that took it (#2319).
.qetl.job.bounded.cleanup:{[worker]
    h:.qetl.job.bounded.read_state[worker;`handle];
    / The transport's `close`: hclose, the ODBC close, or for a local source's
    / directory nothing at all.
    closer:(.qetl.source.for_source (.qetl.job.bounded.def worker)`source)`close;
    if[not null h; closer h; .qetl.job.bounded.write_state[worker;`handle;0Ni]];
    .qetl.job.bounded.stop.clear worker; .qetl.job.bounded.state.release_lock worker}

\d .
