/ bounded_define.q - declaring a bounded worker: the worker_cfg registry, define and what it validates (.qetl.job.bounded).
/ .
/ Split from bounded_worker.q, held to its line budget (q-module-size, #3575): a pure move, so
/ the header there still says why a worker's state lives in its own namespace and how define
/ stamps the inherited names (inherit, below). Loaded just BEFORE bounded_worker.q.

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
    on_conflict:`symbol$(); source_version:`symbol$(); target_key:(); check:(); io:(); facts:(); window_column:`symbol$(); partition_column:`symbol$(); spare_by:`symbol$(); spare_unread:(); settled:(); revision:`long$(); align:`timespan$(); output_reach:(); batching:(); pin:(); twin_of:`symbol$(); twin_calculation:`symbol$(); q:(); reads:(); settings:(); fill_columns:(); fill_when:`symbol$(); max_duration:`timespan$(); on_max_duration:`symbol$())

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

/ Private: what a window's fetch read, before one has: the primary's rows and the options a sparing replace takes for it (bounded_window.q).
/ @private
.qetl.job.bounded.nothing_read:`rows`opts!(0N;()!())

/ The globals every worker starts with. The first three are the contract's
/ contract; `handle` is the live connection or 0Ni on the fixture; `progress`
/ and `last_batch` are the run accumulators, one set PER WORKER because a q
/ lambda does not close over an enclosing local, so `each` over windows needs
/ a named place for the running totals - and two workers in one process must
/ not share it. `phase` is where the worker's run lifecycle stands - see
/ advance_phase. `live` says whether the run reads the real source (1b) or the
/ fixture (0b); it is stated rather than inferred from a null `handle`, which
/ also means "not opened yet" (#1201). `clipped_to` is where the plan cut the range short, 0Np when it did not (#2929). `deadline` is when the run's max_duration passes, 0Np for no limit (bounded_stop.q, #3601).
.qetl.job.bounded.initial_state:`source_version`range_from`range_to`handle`live`progress`last_batch`last_window`phase`clipped_to`deadline`source_read!
    (`;0Np;0Np;0Ni;0b;.qetl.job.bounded.no_progress;();`range_from`range_to!0N 0Np;`;0Np;0Np;.qetl.job.bounded.nothing_read)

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
    args:1_(value value `$".qetl.job.bounded.",string nm)[1];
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
/   require_window_column), partition_column (the output column holding the partition, #1476), spare_by (a rebuild worker's replace of a whole date spares the rows of every partition another worker fills, by this output column - #3566; used by the rebuild workers only), spare_unread (what a replace leaves in place because the run read nothing to make it again from, and settled, the subjects it saw end - bounded_conflict.q) and
/   source_version (the default release a run records coverage under; none
/   by default, so a run must name one), revision (the output logic's, #1097), align (bar width; an unaligned run is refused, #1303), output_reach (a timespan, or a niladic lambda read when the plan is cut: how far past its window a row's time can run, so the plan stops short of a day the rows would land in, #3516) and
/   metrics (a dict of series name to kind, unit and about: the worker's own counters, #3603), and batching (compute batching inside a window, off unless declared - bounded_batching.q, #1921) pin (a niladic function recording the configuration snapshot its rows name - bounded_pin.q), and `twin_of with `twin_calculation (the streaming job it repairs, held to its output, contract and calculation whenever both load - twin.q, #2103), and q (the q interpreters it runs on, e.g. "kdbx>=4.1 peachq" - declared.q, #2747), and reads (the tables it reads from the HDB, a symbol list: a runtime that holds all of them has this worker, #3032), and settings (process settings for its runs, a dict of symbol key to value - .qetl.settings; `--set` outranks them, #3480), and fill_columns with fill_when (the gaps an on_conflict `fill patches - bounded_conflict.q, #3486), and max_duration (a timespan: the run ends at the first window boundary past it, none by default - bounded_stop.q, #3601) with on_max_duration (`fail, the default, or `complete: clipped_to says where it stopped)
/ @throws error naming every missing or malformed field at once
.qetl.job.bounded.define:{[worker;decl]
    .qetl.declared.require_form["";worker;decl];
    / Both execution modes share .qpipe.job, so a name cannot belong to both.
    if[worker in key .qetl.job.stream.jobs;
        '"define: ",string[worker]," is already a streaming job - job names must be unique across execution modes"];
    / `dataset` is retired, and require_outputs says so with a migration message of
    / its own: it is left out of the unknown-key check so that message is the one raised.
    .qetl.declared.refuse_unknown["define: ",string worker;"a worker";`dataset _ decl;
        `outputs`metrics,(cols value .qetl.job.bounded.worker_cfg) except `dataset];
    if[`metrics in key decl; .qetl.metrics.check_job[worker;decl`metrics]];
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
    / A plain worker filling a plant table is held to its contract here, as a stream (stream_job.q) and a twin
    / (twin.q) are: an HDB partition of another shape makes every select of the table fail.
    if[$[`twin_of in key decl; null decl`twin_of; 1b] and (decl`dataset) in .qetl.plant.names[];
        if[count p:.qetl.twin.contract_problems[decl`dataset;decl`transform];
            '"define: ",string[worker]," writes plant table ",string[decl`dataset]," but its transform's output does not fit it: ",("; " sv p)," - fix the transform, or the table in src/etl/plant_tables.q"]];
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
    decl[`window_column]:.qetl.job.bounded.require_window_column[worker;decl]; decl:.qetl.job.bounded.deadline.declared["define: ",string worker;decl]; decl:.qetl.job.bounded.conflict.declared["define: ",string worker;decl;cols (.qetl.transform.require["define: ",string worker;decl`transform])`output];
    / Batching is validated and normalized HERE, only when declared: a stored declaration
    / read back with .qetl.job.bounded.def carries (::) for it, and that is "off", not a malformed dictionary.
    if[$[`batching in key decl; not (::)~decl`batching; 0b]; decl[`batching]:.qetl.job.bounded.batching.require[worker;decl]];
    decl[`revision]:.qetl.job.bounded.runtime.require_revision[worker;decl]; decl[`align]:.qetl.job.bounded.runtime.require_align[worker;decl]; decl[`output_reach]:.qetl.io.require_output_reach[worker;decl]; decl[`partition_column]:.qetl.job.bounded.runtime.require_partition_column[worker;decl]; decl[`spare_by]:.qetl.job.bounded.runtime.require_spare_by[worker;decl]; decl[`spare_unread]:.qetl.job.bounded.runtime.require_spare_unread[worker;decl]; decl[`settled]:.qetl.job.bounded.runtime.require_settled[worker;decl]; decl[`pin]:.qetl.job.bounded.require_hooks[worker;decl];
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
    / A worker's own counters (#3603): registered, not stored - the registry is where they are read.
    if[`metrics in key decl; .qetl.metrics.define_job[worker;decl`metrics]; decl:`metrics _ decl];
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
    / an empty key identifies nothing: a keyed write (any on_conflict but append) dies on it with a bare 'rank
    if[(0=count k) and not `append~$[`on_conflict in key decl; decl`on_conflict; .qetl.io.default_strategy];
        '"define: ",string[worker],"'s ",$[`target_key in key decl;"target_key";"source row_key"],
         " is empty - name at least one output column, or declare on_conflict `append, which uses no key"];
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

\d .
