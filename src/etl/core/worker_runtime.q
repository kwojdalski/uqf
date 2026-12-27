/ worker_runtime.q - retry classification, dry-run, run modes and windows
/ (.qetl.job.bounded.runtime). The authority split - which layer owns a concern -
/ is worker_authority.q's, loaded straight after it.
/ .
/ Implements the retry decisions recorded on issues #71/#72.
/ .
/ The guarantee this file provides is deliberately WEAKER than the one people
/ assume, in as many words: do not assume exactly-once processing - the
/ framework establishes retry-safe publication and coverage skipping, which
/ is a weaker and more honest guarantee. So a window may be
/ fetched twice; what must not happen is that a window is published twice
/ without the ledger knowing, or skipped while reporting success.
/ .
/ Three things here are easy to get backwards, so each is enforced rather
/ than commented:
/ .
/   1. Data failures do NOT retry. Retrying a schema mismatch produces
/      the same mismatch more slowly and buries the real error under N
/      identical ones. Only transport failures retry.
/   2. Unclassifiable errors are treated as DATA, i.e. terminal. Defaulting
/      the other way means a genuine bug retries until the backoff cap and
/      then fails anyway, having hidden itself for the duration.
/   3. Dry-run must suppress THREE side effects, not one. Suppressing
/      only the row publication leaves coverage claiming the window is
/      complete - the exact lie the ledger exists to prevent.

\d .

/ ------------------------------------------------------ CLASSIFICATION

/ Transport failures: the connection, the host, the socket. Retryable,
/ because the next attempt genuinely may differ.
.qetl.job.bounded.runtime.transport_patterns:("*connection*";"*timeout*";"*timed out*";"*broken pipe*";
                    "*refused*";"*reset*";"*unreachable*";"*temporarily unavailable*";
                    "*no route*";"*handle*";"*closed*")

/ Transport failures no data failure is ever worded as, tested BEFORE the data
/ patterns: a lost ODBC link (SQLSTATE 08S01), a host name that does not
/ resolve, a TLS stream cut short. Each carried no transport word, or a data
/ one - "Connection timed out (invalid socket)", "server closed the connection
/ unexpectedly (null)" - and so read as data: terminal, never retried. A connect that never succeeded (SQLSTATE 08001, MySQL's "Can't connect" and "server has
/ gone away", libpq's "could not connect", an unknown server host) is just as
/ transient, and was classified data until #3338. "OS reports" is q's hopen
/ failure: its text leads with the host, which may hold a data word (forecast-hdb).
.qetl.job.bounded.runtime.transport_phrases:("*communication link*";"*08s01*";"*nodename nor servname*";
                    "*name resolution*";"*could not translate host*";"*eof detected*";"*invalid socket*";
                    "*closed the connection*";"*connection timed out*";"*08001*";"*can't connect*";
                    "*could not connect*";"*unable to connect*";"*gone away*";"*unknown mysql server host*";"*os reports*")

/ Data failures: the payload is wrong. Terminal, because the next attempt is
/ identical.
.qetl.job.bounded.runtime.data_patterns:("*schema*";"*type*";"*cast*";"*parse*";"*length*";
               "*mismatch*";"*null*";"*domain*";"*not covered*";"*invalid*")

/ Classify a caught error string as `transport or `data.
/ .
/ Data patterns are tested before the general transport words, because the
/ overlap is real and the safe direction is terminal: "schema mismatch on
/ connection to rdb" mentions a connection but retrying it is pointless.
/ Getting this order wrong turns one clear failure into max_attempts identical
/ ones. Only transport_phrases, which no data failure is worded as, come first.
/ .
/ An unrecognised error is `data, i.e. terminal - see the header's point 2.
/ @param err the caught error string
/ @return `transport or `data
/ @eg .qetl.job.bounded.runtime.classify["connection refused"]  ->  `transport
/ @eg .qetl.job.bounded.runtime.classify["08S01 Communication link failure"]  ->  `transport
.qetl.job.bounded.runtime.classify:{[err]
    e:lower err;
    $[any e like/: .qetl.job.bounded.runtime.transport_phrases;  `transport;
      any e like/: .qetl.job.bounded.runtime.data_patterns;      `data;
      any e like/: .qetl.job.bounded.runtime.transport_patterns; `transport;
      `data]}

/ Is this error worth another attempt in this process?
.qetl.job.bounded.runtime.retryable:{[err] `transport~.qetl.job.bounded.runtime.classify[err]}

/ ------------------------------------------------------------ RETRYING

/ Bounded backoff, config-driven. Defaults are deliberately small:
/ this is an in-attempt blip, not a scheduling policy - a worker sitting in
/ backoff for minutes is Airflow's job to time out, not this file's job to
/ wait through. The ceiling is the most configuration may ask for; beyond it is refused (#3152).
.qetl.job.bounded.runtime.default_policy:`max_attempts`base_delay_ms`max_delay_ms!(3j;250j;8000j)
.qetl.job.bounded.runtime.policy_ceiling:`max_attempts`max_delay_ms!(100j;600000j)

/ Resolve the policy from configuration, falling back to the defaults when a
/ setting is absent; a malformed one is noted in .qetl.cfg.errors (#2654).
/ .
/ Read through .qetl.cfg so the precedence is the settled one, rather than a
/ second ad-hoc lookup order that drifts from it.
.qetl.job.bounded.runtime.policy:{[]
    pol:`max_attempts`base_delay_ms`max_delay_ms!(
        .qetl.cfg.get_long[`retry_max_attempts;  .qetl.job.bounded.runtime.default_policy`max_attempts];
        .qetl.cfg.get_long[`retry_base_delay_ms; .qetl.job.bounded.runtime.default_policy`base_delay_ms];
        .qetl.cfg.get_long[`retry_max_delay_ms;  .qetl.job.bounded.runtime.default_policy`max_delay_ms]);
    / under one attempt no fetch ran, and every window read as a transport outage (#2599)
    if[pol[`max_attempts]<1; '"retry: ",.qetl.cfg.setting_name[`retry_max_attempts]," must be at least 1, not ",string pol`max_attempts];
    if[any 0>pol`base_delay_ms`max_delay_ms; '"retry: the retry delays must not be negative"];
    {[pol;c;k] if[pol[k]>c k; '"retry: ",.qetl.cfg.setting_name[`$"retry_",string k]," must be at most ",string[c k],", not ",string pol k]}[pol;
        .qetl.job.bounded.runtime.policy_ceiling] each `max_attempts`max_delay_ms;
    pol}

/ Refuse to start on a malformed setting (#2654): the typed getters note a bad value and return
/ the default, and this enforces the notes. Resets first so the verdict is this run's own.
/ @return 1b
/ @throws error listing every malformed setting, naming each key
/ @eg .qetl.job.bounded.runtime.require_valid_config[]  ->  1b
.qetl.job.bounded.runtime.require_valid_config:{[]
    .qetl.cfg.reset[]; .qetl.job.bounded.runtime.policy[];
    .qetl.cfg.require_valid[]}

/ Exponential backoff for attempt n (1-based), capped as a float before the cast: a late attempt's raw delay overflows a long.
/ @eg .qetl.job.bounded.runtime.backoff_ms[.qetl.job.bounded.runtime.default_policy;3]  ->  1000
.qetl.job.bounded.runtime.backoff_ms:{[pol;attempt] "j"$(pol`max_delay_ms)&(pol`base_delay_ms)*2 xexp (attempt-1)}

/ Private: wait, in milliseconds. Zero and negative waits do nothing, which
/ is what lets a test set base_delay_ms to 0 and run at full speed rather
/ than sleeping through its own retry assertions.
/ @private
.qetl.job.bounded.runtime.sleep_ms:{[ms] if[ms>0; system"sleep ",string ms%1000]; ms}

/ Run a niladic function under the retry policy.
/ .
/ Returns a dict rather than throwing, because the CALLER decides what a
/ terminal failure means: a worker's failed window is terminal and
/ the worker moves on, which is a decision about the run, not about this
/ function.
/ @param pol a policy dict as returned by `policy`
/ @param f a niladic function performing the attempt
/ @return dict of state (`ok or `failed), kind (`none/`transport/`data),
/   attempts, result (on success) and error (on failure)
/ @eg .qetl.job.bounded.runtime.with_retry[.qetl.job.bounded.runtime.default_policy;{42}]`result  ->  42
.qetl.job.bounded.runtime.with_retry:{[pol;f]
    / `cap`, not `max` - max is a q builtin, and shadowing it inside the
    / lambda breaks the & fallback below in a way that reports as `nyi at
    / call time. Third time this trap has bitten this repository.
    cap:pol`max_attempts;
    attempt:1;
    outcome:(`err;"with_retry: attempt function never ran");
    while[attempt<=cap;
        / The attempt joins the log context, so each retry's requests read
        / as attempt 2, 3... of the same window.
        outcome:.qetl.log.with_context[enlist[`attempt]!enlist attempt;
            {@[{(`ok;x[])};x;{(`err;x)}]};enlist f];
        if[`ok~first outcome;
            :`state`kind`attempts`result`error!(`ok;`none;attempt;last outcome;"")];
        kind:.qetl.job.bounded.runtime.classify[last outcome];
        .[{.qetl.log.ch.dbg[x;y;z]};(`ipc;"attempt failed";
            `attempt`of`kind`error!(attempt;cap;kind;last outcome));::];
        if[kind=`data;
            :`state`kind`attempts`result`error!(`failed;`data;attempt;::;last outcome)];
        if[attempt=cap;
            :`state`kind`attempts`result`error!(`failed;`transport;attempt;::;last outcome)];
        wait:.qetl.job.bounded.runtime.backoff_ms[pol;attempt];
        .[{.qetl.log.ch.warn[x;y;z]};(`ipc;"retrying after a transport error";
            `attempt`of`backoff_ms`error!(attempt;cap;wait;last outcome));::];
        .qetl.job.bounded.runtime.sleep_ms[wait];
        attempt+:1];
    `state`kind`attempts`result`error!(`failed;`transport;cap;::;last outcome)}

/ ------------------------------------------------- HOW A DATASET IS READ
/ .
/ The columns getdata reads a dataset a worker writes by (#1869), exported to
/ uqs as q_facts.BOUNDED_DATASET_TIME_COLUMNS and ..._INSTRUMENT_COLUMNS. A
/ dataset that is a plant table is read as the plant says
/ (.qetl.plant.read_time_column, src/etl/plant_registry.q): that definition is
/ the shape stored, whatever the worker's own output omits - duckdb_deals'
/ transform leaves `time` out, the HDB writer stamps it, and the plant table
/ is read by it. Any other dataset is stored as its transform's output with
/ `time` stamped by the same writer when the output has none.

/ The columns a dataset's worker output has.
/ @param d the dataset
/ @return the column names, from the first worker that writes it
.qetl.job.bounded.dataset_columns:{[d]
    cols .qetl.transform.output_schema first exec transform from .qetl.job.bounded.worker_cfg where dataset=d}

/ The time column a dataset is read by.
/ @param d the dataset
/ @return `time, as a plant table or the HDB writer's stamp gives it
/ @throws error when a dataset's output has neither it nor its source's time column to stamp it from
/ @eg .qetl.job.bounded.read_time_column `duckdb_deals  ->  `time
.qetl.job.bounded.read_time_column:{[d]
    if[d in .qetl.plant.names[]; :.qetl.plant.read_time_column d];
    c:.qetl.job.bounded.dataset_columns[d];
    stamp:(.qetl.source.def first exec source from .qetl.job.bounded.worker_cfg where dataset=d)`time_column;
    if[not (.qetl.plant.time_column in c) or stamp in c;
        '"read_time_column: ",string[d]," has neither ",string[.qetl.plant.time_column]," nor ",string[stamp]," to be read by"];
    .qetl.plant.time_column}

/ The instrument column a dataset is read by, or a null symbol.
/ @param d the dataset
/ @return a plant table's own, else `sym where the output has one
/ @eg .qetl.job.bounded.read_instrument_column `order_quality  ->  `book
.qetl.job.bounded.read_instrument_column:{[d]
    if[d in .qetl.plant.names[]; :.qetl.plant.read_instrument_column d];
    .qetl.plant.instrument_in[d;.qetl.job.bounded.dataset_columns[d]]}

/ ------------------------------------------------------------- RUN MODES
/ .
/ What a bounded run is asked to do, each mode defined by what it may TOUCH:
/ .
/   validate  configuration and code only: the declaration, the contract, the
/             fixture, the range. Reads no ledger, opens no source.
/   plan      validate, plus the local ledgers read-only: which windows a run
/             would fetch, which are already covered. Opens no source.
/   dry_run   plan, plus the source: fetch, transform, check, count. Writes
/             nothing durable.
/   run       all of it.
/ .
/ validate and plan never reach the window loop - .qetl.job.bounded.validate
/ and .qetl.job.bounded.plan_only are separate entry points - so the gate
/ below only has to hold the line between dry_run and run.
.qetl.job.bounded.runtime.modes:`validate`plan`dry_run`run

/ The modes that open no source, write nothing and leave no status file: the
/ two above that never reach the window loop. The one place the split is
/ written (#1867): the attached backfill refuses them, and uqs derives from
/ q_facts.READ_ONLY_RUN_MODES which of a run's modes start a runner, wait for an
/ outcome or need a capability. Every other mode in `modes` executes.
.qetl.job.bounded.runtime.read_only_modes:`validate`plan

/ EVERY durable effect a run makes, named once. A mode other than `run makes
/ none of them, and an effect not on this list cannot be gated at all - so a
/ new one must be added here, which is the point: dry runs used to leak
/ because this list held three effects and the run ledger, the facts, the
/ store's finish and the reactions simply never reached it.
/ .
/ Suppressing a SUBSET is the dangerous case: rows withheld while coverage is
/ still published leaves the ledger asserting a window is complete when
/ nothing was written.
.qetl.job.bounded.runtime.suppressed_in_dry_run:`publish_rows`publish_coverage`write_checkpoint`record_run`record_facts`finish_store`notify_reactions`pin_config

/ Private: the dry_run flag, failing CLOSED (#2303). A value that is neither a truthy nor a
/ falsy spelling - UQF_DRY_RUN=tru - is refused, not read as false: .qetl.cfg.get_flag notes it
/ and returns 0b, and nothing enforced the note, so a typo in the flag that asks for a
/ rehearsal published for real.
/ @return 1b for a dry run
/ @throws error naming the value and the accepted spellings
/ @private
.qetl.job.bounded.runtime.dry_run_flag:{[]
    v:lower .qetl.cfg.raw `dry_run;
    $[0=count v; 0b;
      any v ~/: .qetl.cfg.truthy; 1b;
      any v ~/: .qetl.cfg.falsy; 0b;
      '"mode: dry_run is ",v,", not a boolean - use one of ",", " sv .qetl.cfg.truthy,.qetl.cfg.falsy]}

/ This run's mode: `mode` (UQF_MODE, or `uqs job backfill --mode`) when set, else
/ `dry_run when the older dry_run flag is set, else `run.
/ .
/ An explicit `run with the dry_run flag also set is refused rather than
/ resolved: one of the two settings is a mistake, and guessing which means
/ either writing when someone asked not to or not writing when they asked to.
/ @return one of .qetl.job.bounded.runtime.modes
/ @throws a mode not in modes, or `run together with the dry_run flag
/ @eg .qetl.job.bounded.runtime.mode[]  ->  `run
.qetl.job.bounded.runtime.mode:{[]
    m:.qetl.cfg.raw `mode;
    dry:.qetl.job.bounded.runtime.dry_run_flag[];
    if[0=count m; :$[dry; `dry_run; `run]];
    m:`$lower m;
    if[not m in .qetl.job.bounded.runtime.modes;
        '"mode: ",string[m]," is not one of ",", " sv string .qetl.job.bounded.runtime.modes];
    if[dry and m~`run; '"mode: run, but dry_run is also set - unset one of them"];
    m}

/ Refuse a per-run flag that an environment variable would silently outrank
/ (#1304). The flag is stored as a config override, and the order is env >
/ overrides > yaml > default, so an exported UQF_MODE or UQF_ON_CONFLICT would
/ win over an explicit -mode plan: the run would write to the HDB when a
/ read-only plan was asked for. A variable that agrees with the flag is fine.
/ Shared by both launchers (torq_backfill.q and scripts/jobs/run_backfill.q),
/ which differ only in the name the refusal carries. The remedy is only ever to
/ unset the variable, never to drop the flag (#3345 ERRMSG3-2): without the flag
/ the variable decides, so a plan asked for becomes a run that writes the HDB.
/ It names the uqs option (--mode, --on-conflict) beside the q flag.
/ @param who the launcher's name, for the refusal text
/ @param k the config key, `mode or `on_conflict
/ @param v the flag's value, a string
/ @return the flag's value
/ @throws error when the environment holds a different value for k
/ @eg .qetl.job.bounded.runtime.flag_vs_env["demo";`mode;"plan"]  ->  "plan"
.qetl.job.bounded.runtime.flag_vs_env:{[who;k;v]
    n:.qetl.cfg.env_name k;
    e:getenv `$n;
    if[count[e] and not (lower e)~lower v;
        'who,": -",string[k]," ",v," (uqs --",ssr[string k;"_";"-"]," ",v,") would be ignored - ",
         n,"=",e," outranks it; unset ",n," and run this again"];
    v}

/ Apply -on_conflict, when given, as this run's strategy: the on_conflict
/ config override, which .qetl.job.bounded.on_conflict reads ahead of the
/ worker's declaration. Checked here, so a typo fails before the first fetch.
/ @param who the launcher's name, for a refusal
/ @param opts the parsed command line, as .Q.opt returns it
/ @return the strategy in force (what .qetl.cfg.raw answers, not the request),
/ or ` when none was given
/ @throws error for an unknown strategy, none or several words, or one an environment variable outranks
.qetl.job.bounded.runtime.use_on_conflict:{[who;opts]
    if[not `on_conflict in key opts; :`];
    v:.qetl.job.bounded.one_word[who;opts;`on_conflict];
    .qetl.io.require_strategy `$v;
    .qetl.job.bounded.runtime.flag_vs_env[who;`on_conflict;v];
    .qetl.cfg.set_override[`on_conflict;v];
    `$.qetl.cfg.raw `on_conflict}

/ Apply -mode, when given, as this run's mode: the mode config override that
/ mode[] reads. Resolved here, so a typo or a contradiction with dry_run
/ fails before anything is opened.
/ @param who the launcher's name, for a refusal
/ @param opts the parsed command line, as .Q.opt returns it
/ @return the mode this run is in
/ @throws error for an unknown mode, none or several words, or one an environment variable outranks
.qetl.job.bounded.runtime.use_mode:{[who;opts]
    if[`mode in key opts;
        v:.qetl.job.bounded.one_word[who;opts;`mode];
        .qetl.job.bounded.runtime.flag_vs_env[who;`mode;v];
        .qetl.cfg.set_override[`mode;v]];
    .qetl.job.bounded.runtime.mode[]}

/ Is this run diagnostic-only - any mode but `run?
/ .
/ Not protected: a mode that cannot be read throws here, and the effect it
/ was guarding fails with it. Defaulting a broken setting to "write" is how a
/ rehearsal turns into a run.
.qetl.job.bounded.runtime.is_dry_run:{[] not `run~.qetl.job.bounded.runtime.mode[]}

/ May this run make `effect`?
/ @param effect one of suppressed_in_dry_run
/ @return 1b only in mode `run
/ @throws an effect not on the list, so a new one cannot bypass the gate
/ @eg .qetl.job.bounded.runtime.allows `record_run  ->  1b
.qetl.job.bounded.runtime.allows:{[effect]
    if[not effect in .qetl.job.bounded.runtime.suppressed_in_dry_run;
        '"allows: ",string[effect]," is not one of the effects a dry run suppresses - add it to suppressed_in_dry_run"];
    not .qetl.job.bounded.runtime.is_dry_run[]}

/ Perform one named side effect, or record that dry-run withheld it.
/ .
/ One of the TWO ways an effect is gated, and both consult the same list,
/ suppressed_in_dry_run. This one serves finish_window's three effects, whose
/ order matters and whose outcomes are reported back. The other four are
/ guarded at their call sites in bounded_worker.q through `allows`, because
/ each is a single protected call with nothing to report. Neither is the
/ guarantee: tests/q/test_every_worker_runs.q compares everything durable
/ before and after a dry run of every worker, which catches an effect that
/ reaches neither.
/ Takes the action and its arguments SEPARATELY, applying them with `.` only
/ on the non-dry branch. That is the whole point: a fully-applied projection
/ like f[a;b;c] is not a deferred call in q, it is a CALL - so writing
/ commit[dry;`publish_rows;publish[a;b]] would perform the publication while
/ building the argument, and dry-run would suppress only the recording of an
/ effect that had already happened. The bug would be invisible in the return
/ value, which would correctly say `skipped.
/ @param dry whether this is a dry run
/ @param effect one of suppressed_in_dry_run
/ @param action the function performing the effect
/ @param args a list of arguments for it; () for a niladic action, which is
/   applied as `enlist(::)` because `f . ()` is a type error, not a call
/ @return (`skipped;effect) or (`done;effect;the action's result)
/ @throws error on an unrecognised effect name
.qetl.job.bounded.runtime.commit:{[dry;effect;action;args]
    if[not effect in .qetl.job.bounded.runtime.suppressed_in_dry_run;
        '"commit: ",string[effect]," is not one of the effects a dry run suppresses (",
         (", " sv string .qetl.job.bounded.runtime.suppressed_in_dry_run),") - add it there deliberately rather than bypassing the gate"];
    / `f . ()` is a TYPE error rather than a niladic call; the unary-null
    / argument list is what actually applies a niladic function.
    applied:$[0=count args; enlist(::); args];
    if[dry; .[{.qetl.log.ch.dbg[x;y;z]};(`lifecycle;"dry run - skipped";enlist[`effect]!enlist effect);::]];
    $[dry; (`skipped;effect); (`done;effect;action . applied)]}

/ ----------------------------------------------------------- WINDOWS

/ Split [from_ts;to_ts) into consecutive half-open windows of `width`.
/ .
/ "Window boundaries" is one of the six lifecycle decision points
/ where a wrong answer is silent, and this is where that answer lives. Two
/ properties make it right, and both are tested:
/ .
/   - the windows TILE the range: each one's range_to is the next one's
/     range_from, with no overlap and no gap. Overlap double-publishes;
/     a gap leaves data unfetched while coverage composes cleanly over the
/     whole range and reports it complete.
/   - the LAST window is clipped to to_ts, never extended past it. An
/     over-running final window records coverage for a range that was never
/     requested, which a later run then skips.
/ .
/ WHAT A "DAY" IS HERE (issue #80)
/ .
/ A 1D window is 24h of ELAPSED UTC TIME measured from from_ts. It is not a
/ calendar day, not a business date, and not aligned to any venue's session:
/ a range starting at 17:00 produces windows starting at 17:00, and a
/ five-day range over a weekend is five windows, not five trading days.
/ .
/ WHAT DEFINES A TRADING DAY FOR THE CANONICAL WORKERS IS NOT KNOWABLE FROM
/ THIS TREE - that answer lived with the bank's calendars, which being a
/ public repository keeps
/ out of a public repository. So the assumption is written down instead of
/ guessed at, and tests/q/test_time_zone.q pins it: whoever adds a venue
/ calendar has to change a failing test rather than a comment. Nothing else
/ here has a business-date notion either - .qetl.coverage composes half-open
/ intervals and .qf.px counts actual calendar days - and the only day roll
/ this tree knows about is TorQ's EOD reload, which is an operational state
/ rather than a business date.
/ .
/ Cutting in UTC is also what makes DST harmless: a daily window is
/ exactly 24h across a transition, never the 23h or 25h a local calendar day
/ becomes, so coverage keeps tiling exactly. The variable local span is
/ handled where it belongs, in .qetl.source's per-source zone conversion.
/ @param from_ts range start
/ @param to_ts range end, exclusive
/ @param width a timespan, e.g. 1D
/ @return a table of range_from/range_to
/ @eg .qetl.job.bounded.runtime.windows[2026.09.01D00:00;2026.09.04D00:00;1D]  -> 3 daily windows
.qetl.job.bounded.runtime.windows:{[from_ts;to_ts;width]
    .qetl.coverage.require_interval[from_ts;to_ts];
    if[not width>0D00:00;
        '"windows: width must be positive, got ",string width];
    / Integer arithmetic: the float divide loses a nanosecond tail once the
    / range passes ~104 days (2^53 ns), dropping the last window (#975).
    span:"j"$to_ts-from_ts;
    w:"j"$width;
    n:(span div w)+0<span mod w;
    starts:from_ts+(width*til n);
    / width&to_ts-starts, not to_ts&starts+width: a width near 0Wn overflows the sum
    / into a range_to before range_from (#3463)
    ([] range_from:starts; range_to:starts+width&to_ts-starts)}

/ ----------------------------------------------------- COVERAGE SKIPPING

/ Should this window be fetched, or is it already published?
/ .
/ Version-specific by construction: is_covered takes source_version as a
/ required parameter, so a window covered at v1 does NOT suppress a fetch at
/ v2. That is the never-merge-versions rule, in the direction that matters - the alternative
/ skips a re-extraction the version bump exists to force.
/ .
/ Partition-specific for the same reason and in the same direction: a window
/ covered for `EURUSD does not suppress the fetch for `USDJPY. That is what
/ lets one dataset be backfilled by several workers at once (#185) - without
/ it, the first partition to finish would tell every other partition its work
/ was already done.
/ @param part this worker's partition, or ` when its dataset has none
/ @return 1b when the window still needs fetching
.qetl.job.bounded.runtime.needs_fetch:{[ds;part;version;as_of;from_ts;to_ts]
    not .qetl.coverage.is_covered[ds;part;version;as_of;from_ts;to_ts]}

/ Narrow a requested range to the parts not yet published.
/ .
/ Returns the gaps rather than a yes/no, so a retry after a partial run
/ re-fetches only what is missing instead of the whole range. An empty result
/ means there is nothing to do - which is an `idle success, not a
/ failure.
.qetl.job.bounded.runtime.remaining:{[ds;part;version;as_of;from_ts;to_ts]
    m:.qetl.coverage.missing[ds;part;version;as_of;from_ts;to_ts];
    / The answer to "why did the run do nothing": every window already covered
    / at this version, so there is nothing left to fetch.
    .[{.qetl.log.ch.dbg[`coverage;y;(enlist[`dataset]!enlist x),z]};(ds;"coverage gaps";
        `partition`source_version`range_from`range_to`gaps!(part;version;from_ts;to_ts;count m));::];
    m}

/ Complete one window: publish rows, record coverage, save the checkpoint -
/ in that order, and all three behind the dry-run gate.
/ .
/ The ORDER is the requirement: coverage only after the publication it
/ describes, the checkpoint only after coverage, so any interruption leaves an
/ under-claim - a re-run redoes work rather than skipping work not done. A
/ checkpoint that then fails does not fail the window (#3150): it is covered,
/ and a re-run plans from coverage - the checkpoint is only a resume hint.
/ @param worker the worker's name
/ @param ds the dataset
/ @param part the partition this worker fills, or ` for none
/ @param spec the run specification (source_version, range_from, range_to)
/ @param from_ts window start
/ @param to_ts window end, exclusive
/ @param publish a niladic function publishing the window, returning a row count
/ @return dict of the three effects' outcomes, a checkpoint not written as (`failed;`write_checkpoint;error), and the row count
.qetl.job.bounded.runtime.finish_window:{[worker;ds;part;spec;from_ts;to_ts;publish]
    dry:.qetl.job.bounded.runtime.is_dry_run[];
    seen:count .qetl.io.touched;
    / a window the publish overwrote is no longer another source_version's (#2846)
    overwrote:$[worker in .qetl.job.bounded.defined[]; .qetl.job.bounded.on_conflict[worker] in `upsert`replace; 0b];
    / ...and its claims go BEFORE the publish writes, so one dying part way leaves an under-claim (#3499); a FIXTURE'S
    / stays for the publish to retire (#1082). With them any recorded while a clock was ahead; an append's go below, once it wrote, or its failure left rows unclaimed
    if[overwrote and not dry; .qetl.coverage.withdraw_future[ds;part;spec`source_version;from_ts;to_ts;0b]; .qetl.coverage.withdraw_versions[ds;part;distinct (v;.qetl.source.fixture_version v:spec`source_version);from_ts;to_ts]];
    published:.qetl.job.bounded.runtime.commit[dry;`publish_rows;publish;()];
    rows:$[`done~first published; last published; 0]; if[(`done~first published) and not overwrote; .qetl.coverage.withdraw_future[ds;part;spec`source_version;from_ts;to_ts;0b]];
    wrote:$[`done~first published; .qetl.io.touched_since seen; `date$()];
    covered:.qetl.job.bounded.runtime.commit[dry;`publish_coverage;$[overwrote; .qetl.coverage.stage_overwriting; .qetl.coverage.stage_written];
        (ds;part;spec`source_version;from_ts;to_ts;rows;wrote)];
    / written; queryable now, or when the deployment says so (#1094)
    if[`done~first covered; .qetl.coverage.note_written[ds;part;spec`source_version; .qetl.io.defers_ready .qetl.io.for_cfg $[worker in .qetl.job.bounded.defined[]; .qetl.job.bounded.def worker; ()!()]]];
    checkpointed:@[.qetl.job.bounded.runtime.commit[dry;`write_checkpoint;.qetl.job.bounded.state.save_checkpoint;];(worker;.qetl.window_order.stamped spec;.qetl.window_order.cursor[from_ts;to_ts]);
        {[w;c;e] .[{.qetl.log.ch.warn[x;y;z]};(`lifecycle;"checkpoint not saved - the window is covered, so a re-run still skips it";`worker`cursor`error!(w;c;e));::]; (`failed;`write_checkpoint;e)}[worker;to_ts]];
    .[{.qetl.log.ch.dbg[`lifecycle;y;(enlist[`worker]!enlist x),z]};(worker;"window finished";
        `range_from`range_to`rows`dry_run!(from_ts;to_ts;rows;dry));::];
    `dry_run`rows_published`published`covered`checkpointed!
        (dry;rows;published;covered;checkpointed)}

/ ------------------------------------------------- FIXTURE CLAIMS (#1082)
/ A run with no credential records its windows under the release tagged
/ ~fixture (.qetl.source.fixture_version), so they never satisfy a live
/ run's plan. The live run that follows still finds the fixture's ROWS in
/ the dataset, and these clear them and withdraw the fixture's claims.

/ What run_version puts between the release and the worker's output revision;
/ uqs strips it again from the ledger, reading it from the generated facts (#1368).
.qetl.job.bounded.runtime.revision_tag:"@r"

/ The release a run records coverage under: the one asked for, with the
/ worker's output revision when it declares one (#1097), and tagged when the
/ source has no credential (#1082) - so validate, plan, the run and its
/ ledgers all see one identity. A null is left for check_static to refuse.
/ @param cfg the worker's declaration, as .qetl.job.bounded.def returns it
/ @param v the release asked for
/ @return v, as `v@r<revision>` when revised, then `~fixture` when on the fixture
/ @eg .qetl.job.bounded.runtime.run_version[`source`revision!(`demo_deals;2);`v1]  ->  `$"v1@r2~fixture"
.qetl.job.bounded.runtime.run_version:{[cfg;v]
    if[null v; :v];
    if[not null r:$[`revision in key cfg; cfg`revision; 0N]; v:`$string[v],.qetl.job.bounded.runtime.revision_tag,string r];
    $[.qetl.source.has_credentials cfg`source; v; .qetl.source.fixture_version v]}

/ The grain a worker's output is aggregated to, or 0Nn for none (#1303).
/ A worker that builds bars keys its output on the bar's start, and a window
/ edge inside a bar builds that bar twice, each time from part of its fills,
/ the later write replacing the first. Declaring the grain lets a run that
/ would do that be refused (see require_aligned) rather than store the partial bar.
/ @param worker the worker's name
/ @param decl its declaration
/ @return the grain, a positive timespan that divides the width, or 0Nn
/ @throws error when it is not a positive timespan, or the width is not a multiple of it
/ @eg .qetl.job.bounded.runtime.require_align[`w;`width`align!(0D01:00;0D00:01)]  ->  0D00:01:00.000000000
.qetl.job.bounded.runtime.require_align:{[worker;decl]
    if[not `align in key decl; :0Nn];
    a:decl`align;
    if[(-16h=type a) and null a; :0Nn];
    / Type first, alone: q evaluates both sides of `and`.
    if[not -16h=type a; '"define: ",string[worker],"'s align must be a timespan, e.g. 0D00:01"];
    if[not a>0D00:00; '"define: ",string[worker],"'s align must be positive"];
    if[0<("j"$decl`width) mod "j"$a;
        '"define: ",string[worker],"'s width ",string[decl`width]," is not a multiple of its align ",string a];
    a}

/ Refuse a range whose edges fall inside a bar of the worker's grain (#1303).
/ @param worker the worker's name
/ @param cfg the worker's configuration (carries align)
/ @param range_from range start
/ @param range_to range end, exclusive
/ @return the range
/ @throws error naming the worker and the grain when either edge is not a multiple of it
/ @eg .qetl.job.bounded.runtime.require_aligned[`w;enlist[`align]!enlist 0D00:01;2026.10.09D10:00;2026.10.09D11:00]  ->  2026.10.09D10:00 2026.10.09D11:00
.qetl.job.bounded.runtime.require_aligned:{[worker;cfg;range_from;range_to]
    a:$[`align in key cfg; cfg`align; 0Nn];
    if[null a; :(range_from;range_to)];
    if[any 0<("j"$(range_from;range_to)) mod "j"$a;
        '"init: ",string[worker]," builds ",string[a]," bars - --from and --to must be multiples of it, or the bar on an edge is built twice from part of its fills"];
    (range_from;range_to)}

/ The output revision a worker declares (#1097), or 0N for none. Coverage
/ says which windows are done under a source release, and nothing about the
/ logic that made them: change a transform or a scoring rule under the same
/ release, and the old windows stay covered while new ones use the new
/ logic - one dataset, two definitions. Bump the revision with the logic and
/ every window is planned again, under `<release>@r<revision>`; old claims
/ stay in the ledger under their own identity and stop answering.
/ @param worker the worker's name
/ @param decl its declaration
/ @return the revision, a positive long, or 0N
/ @throws error when it is not a positive long
/ @eg .qetl.job.bounded.runtime.require_revision[`w;enlist[`revision]!enlist 2]  ->  2
.qetl.job.bounded.runtime.require_revision:{[worker;decl]
    if[not `revision in key decl; :0N];
    r:decl`revision;
    / 0N is "none": a declaration copied from .qetl.job.bounded.def carries it
    if[(-7h=type r) and null r; :0N];
    / Type first, alone: q evaluates both sides of `and`, and `r2>0 is a 'type.
    bad:"define: ",string[worker],"'s revision must be a positive long, e.g. 2 - bump it when the output logic changes";
    if[not -7h=type r; 'bad];
    if[r<1; 'bad];
    r}

/ Refuse a run on `source`'s fixture: always under a deployment's --live
/ (#800), and otherwise unless fixture writes were asked for - a dry run
/ writes nothing, so it may still read the fixture.
/ @param who the caller, leading the message
/ @param source the source that has no credential
/ @throws error naming the source, its variable and the way out
.qetl.job.bounded.runtime.refuse_fixture:{[who;source]
    .qetl.source.refuse_fixture[who;source];
    if[not .qetl.job.bounded.runtime.is_dry_run[]; .qetl.source.refuse_fixture_writes[who;source]]}

/ Did a run on the fixture claim any of this window? Only a live run asks -
/ a fixture run's own claims are under the tagged release.
/ @param worker the worker's name
/ @param w the window, a dict of range_from and range_to
/ @return 1b when a current fixture claim overlaps the window
.qetl.job.bounded.runtime.fixture_claimed:{[worker;w]
    cfg:.qetl.job.bounded.def worker;
    if[not .qetl.source.has_credentials cfg`source; :0b];
    v:.qetl.source.fixture_version .qetl.job.bounded.read_state[worker;`source_version];
    iv:.qetl.coverage.intervals[cfg`dataset;cfg`partition;v;.z.p];
    any (iv[`range_from]<w`range_to) and w[`range_from]<iv`range_to}

/ Private: the output column that holds this worker's partition, ` when none is declared.
/ .
/ `replace clears the window's rows, and a dataset several partitioned workers
/ fill holds their siblings' rows in that window too. Declaring the column
/ lets the clear take only the rows whose value is this worker's partition
/ (#1476). Undeclared there is no way to tell them apart, so a `replace
/ beside a sibling is refused when it is about to write; see
/ require_replace_scoped. Not inferred from `sym`: nothing says that
/ the column a source calls sym is what its workers were partitioned by.
/ @param worker the worker's name
/ @param decl its declaration, with partition already resolved
/ @return the column, a symbol
/ @throws error when it is not a symbol naming an output column of symbols - publish compares it with the partition, a symbol (#2918) - there is no partition, or a partition has no column
/ @private
.qetl.job.bounded.runtime.require_partition_column:{[worker;decl]
    c:$[`partition_column in key decl; decl`partition_column; `];
    if[not -11h=type c;
        '"define: ",string[worker],"'s partition_column must be a symbol naming an output column"];
    / no column, nothing to check published rows against (#1539): refused
    if[null c;
        if[not null decl`partition;
            '"define: ",string[worker],"'s partition needs a partition_column - the output column that holds ",
             string[decl`partition],", so publish can refuse another partition's rows"];
        :`];
    if[null decl`partition;
        '"define: ",string[worker],"'s partition_column needs a partition - with none declared there is no value for the column to hold"];
    out:cols shape:(.qetl.transform.require["define: ",string worker;decl`transform])`output;
    if[not c in out;
        '"define: ",string[worker],"'s partition_column ",string[c]," is not among transform ",
         string[decl`transform],"'s output columns (",(", " sv string out),")"];
    if[not "s"=held:(exec c!t from meta shape) c;
        '"define: ",string[worker],"'s partition_column ",string[c]," holds type \"",held,"\" in transform ",string[decl`transform],"'s output - a partition is a symbol, so its column must hold symbols"];
    c}

/ Private: the options a window's keyed write takes, refusing a `replace that
/ would delete a sibling's rows first.
/ @param worker the worker's name
/ @param strategy the strategy in force, from write_strategy
/ @param w the window, a dict of range_from and range_to
/ @return the dict .qetl.io.write_keyed takes
/ @private
.qetl.job.bounded.runtime.write_opts:{[worker;strategy;w]
    cfg:.qetl.job.bounded.def worker;
    if[`replace=strategy; .qetl.job.bounded.runtime.require_replace_scoped[worker]];
    / source_version: a restatement is a new window to a remote receiver (#1650)
    (`on_conflict`row_key`time_column`range_from`range_to`partition_column`partition`source_version!
        (strategy;cfg`target_key;cfg`window_column;w`range_from;w`range_to;cfg`partition_column;cfg`partition;.qetl.job.bounded.read_state[worker;`source_version])),
        $[`fill=strategy; .qetl.job.bounded.conflict.fill_of cfg; ()!()],
        / newest first, a later key already there stays (#3456) if THIS source_version did its window; an older version's is stale (#3537)
        $[(`upsert=strategy) and .qetl.window_order.is_newest_first[]; enlist[`keep_later]!enlist .qetl.coverage.intervals[cfg`dataset;cfg`partition;.qetl.job.bounded.read_state[worker;`source_version];.z.p]; ()!()],.qetl.job.bounded.runtime.unread_opts[worker;strategy;w]}

/ The other partitions of this worker's dataset that it can see: those of
/ loaded workers' declarations, and those the coverage ledger has recorded.
/ A worker process loads only itself (#1499), so the ledger is what a lone
/ worker has (#1518).
/ @param worker the worker's name
/ @return a sorted symbol list, excluding the worker's own partition
/ @private
.qetl.job.bounded.runtime.other_partitions:{[worker]
    cfg:.qetl.job.bounded.def worker;
    decl:exec partition from .qetl.job.bounded.worker_cfg where dataset=cfg`dataset, not name=worker;
    asc distinct (decl,.qetl.coverage.partitions_of cfg`dataset) except cfg[`partition],.qetl.job.bounded.unpartitioned}

/ Would a `replace by this worker clear rows it did not write? True when it
/ has no partition_column to tell its rows from other partitions' and either
/ is one partition of its dataset (#1476) or is unpartitioned while a named
/ partition of the dataset exists (#1518). Decided from the worker's own
/ declaration and the ledger: a real worker process loads only its own
/ worker, so looking among the loaded workers found none (#1499).
/ @param worker the worker's name
/ @return 1b when a replace cannot be confined to the worker's own rows
/ @private
.qetl.job.bounded.runtime.replace_unscoped:{[worker]
    cfg:.qetl.job.bounded.def worker;
    if[(not null cfg`partition_column) or not null cfg`spare_by; :0b];  / spare_by: a rebuild's commit carries the other partitions' rows over (#3566)
    if[not cfg[`partition]=.qetl.job.bounded.unpartitioned; :1b];
    0<count .qetl.job.bounded.runtime.other_partitions worker}

/ Refuse a `replace that would delete another partition's rows.
/ @param worker the worker's name
/ @throws error naming the partition(s) and the way out
/ @private
.qetl.job.bounded.runtime.require_replace_scoped:{[worker]
    if[not .qetl.job.bounded.runtime.replace_unscoped[worker]; :(::)];
    cfg:.qetl.job.bounded.def worker;
    if[cfg[`partition]=.qetl.job.bounded.unpartitioned;
        '"on_conflict replace: ",string[worker]," is unpartitioned but dataset ",string[cfg`dataset],
         " is also filled as partition ",(", " sv string .qetl.job.bounded.runtime.other_partitions worker),
         " - its window clear would delete their rows; use upsert, or give each worker a partition and partition_column"];
    '"on_conflict replace: ",string[worker]," is partition ",string[cfg`partition]," of dataset ",string[cfg`dataset],
     ", and its window may hold other partitions' rows too - declare partition_column, the output column that holds each worker's partition, or use upsert"}

/ The strategy a window is written under: the run's own, unless a fixture
/ run claimed the window. Its rows are then still there, and an upsert would
/ keep every one whose key the live data does not repeat - so `replace,
/ which clears the window first, when the worker has a window_column. One
/ without upserts, and says what may be left behind.
/ @param worker the worker's name
/ @param w the window, a dict of range_from and range_to
/ @return the strategy, a symbol
.qetl.job.bounded.runtime.write_strategy:{[worker;w]
    oc:.qetl.job.bounded.on_conflict worker;
    if[not .qetl.job.bounded.runtime.fixture_claimed[worker;w]; :.qetl.job.bounded.runtime.unread_strategy[worker;oc]];
    if[not null (.qetl.job.bounded.def worker)`window_column;
        / Switched to by the framework, not asked for, so it must not do what a
        / declared replace is refused for: delete a sibling's rows (#1476).
        if[.qetl.job.bounded.runtime.replace_unscoped[worker];
            .qetl.log.ch.warn[`storage;"a fixture run wrote this window, but its rows cannot be cleared without clearing another partition's - declare partition_column to clear them";
                (enlist[`worker]!enlist worker),`range_from`range_to`on_conflict!(w`range_from;w`range_to;oc)];
            :oc];
        :`replace];
    .qetl.log.ch.warn[`storage;"a fixture run wrote this window, and with no window_column its rows cannot be cleared - fixture rows the live data does not overwrite stay";
        (enlist[`worker]!enlist worker),`range_from`range_to`on_conflict!(w`range_from;w`range_to;oc)];
    oc}

/ Private: refuse a batch `replace would write on a window column that does
/ not lie inside the window.
/ .
/ `replace deletes the target's rows whose window column falls in
/ [range_from;range_to). Every row a window wrote was cut on that column, so
/ its values lie inside the window; a value outside means the column the
/ worker uses (inferred, when none is declared - see .qetl.job.bounded.require_window_column)
/ is one the transform recomputed, and the delete would remove a neighbouring
/ window's rows (#972, #1143). Checked here, where it can be: not under
/ upsert, which never clears by the column, so a transform may move it freely.
/ @param worker the worker's name
/ @param batch the rows about to be written
/ @param w the window, a dict of range_from and range_to
/ @return the batch
/ @throws error naming the column and the window when a value lies outside it
/ @private
.qetl.job.bounded.runtime.require_inside_window:{[worker;batch;w]
    c:.qetl.job.bounded.def[worker]`window_column;
    if[null c; :batch];
    t:`timestamp$batch c;
    out:(t<w`range_from) or t>=w`range_to;
    / kept under 255 bytes: a longer thrown string is silently cut
    if[any out;
        '"on_conflict replace: ",string[worker],"'s window column ",string[c]," has ",string[sum out],
         " value(s) outside [",string[w`range_from],"; ",string[w`range_to],
         "), so replace would delete another window's rows - declare window_column"];
    batch}

/ Private: refuse a batch holding a row of another partition, under any strategy.
/ require_inside_window holds the batch to the window, this to the partition:
/ else rows its coverage does not claim are written, and never cleared (#1539).
/ @param worker the worker's name
/ @param batch the rows about to be written
/ @return the batch
/ @throws error naming the partition and the count of rows outside it
/ @private
.qetl.job.bounded.runtime.require_inside_partition:{[worker;batch]
    cfg:.qetl.job.bounded.def worker;
    c:cfg`partition_column;
    if[null c; :batch];
    out:not (batch c)=cfg`partition;
    if[any out;
        '"publish: ",string[worker]," is partition ",string[cfg`partition]," but ",string[sum out],
         " row(s) have another value in partition_column ",string[c],
         " - its coverage would claim rows it does not own"];
    batch}

/ Withdraw the fixture's claims on the window just published - the window's
/ part of them only. A claim reaching past the window is cut, not dropped: its
/ remainders [c.from;w.from) and [w.to;c.to) are staged again under the
/ fixture release first, so a later live window over them still finds a
/ fixture claim and writes under `replace. Withdrawing the whole claim made
/ that window upsert, and fixture rows the live data did not repeat stayed
/ under a live claim (#1140).
/ .
/ After the write and before finish_window stages the live claim, and the
/ remainders BEFORE the supersede: an interruption between them leaves the
/ remainder claimed twice by the fixture (harmless, claims compose), and one
/ after the supersede leaves the window claimed by neither - an under-claim,
/ which a re-run repairs - never by both fixture and live.
/ @param worker the worker's name
/ @param rows what the publish returned, passed through
/ @return rows
.qetl.job.bounded.runtime.retire_fixture_claims:{[worker;rows]
    w:.qetl.job.bounded.read_state[worker;`last_window];
    if[not .qetl.job.bounded.runtime.fixture_claimed[worker;w]; :rows];
    cfg:.qetl.job.bounded.def worker;
    v:.qetl.source.fixture_version .qetl.job.bounded.read_state[worker;`source_version];
    iv:.qetl.coverage.valid_at[cfg`dataset;cfg`partition;v;.z.p]; / the claims, not composed intervals: those restaged a merged neighbor
    hit:select from iv where range_from<w`range_to, (w`range_from)<range_to;
    / each remainder is a claim of the fixture's own, over rows it did not
    / publish in this call, so no count (0N: unknown, not none) - the interval is what is claimed
    k:count hit;
    froms:(hit`range_from),k#w`range_to;
    tos:(k#w`range_from),hit`range_to;
    {[cfg;v;a;b] if[a<b; .qetl.coverage.stage_completion[cfg`dataset;cfg`partition;v;a;b;0N]]}[cfg;v]'[froms;tos];
    n:.qetl.coverage.supersede[cfg`dataset;cfg`partition;v;w`range_from;w`range_to];
    .qetl.log.ch.info[`storage;"live rows replace a fixture run's window";(enlist[`worker]!enlist worker),`range_from`range_to`claims!(w`range_from;w`range_to;n)];
    rows}

\d .
