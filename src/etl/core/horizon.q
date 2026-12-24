/ horizon.q - the job kind that evaluates each event once its horizon has
/ passed (.qetl.job.stream.horizons, #945).
/ .
/ WHY A KIND. A markout scores a fill against the market some time AFTER it:
/ the fill arrives now, and the price it is judged by arrives later. So the
/ job queues the fill, keeps the reference rows that will price it, and on a
/ timer scores whatever has waited long enough. The first two markout
/ jobs each built that by hand - a pending queue, a reference
/ history, score_ready, evict - line for line the same, and the copies had
/ already drifted: one bounded its history, the other let it grow for as
/ long as the process ran. A third would have been a third copy.
/ .
/ What an instance declares is what differs between them: which table
/ carries the events, which the reference, the transform that scores them,
/ how long an event must wait, and how far back a reference row is still of
/ use. The shell owns the rest.
/ .
/ THE TRANSFORM IS THE CONTRACT. It is a declared .qetl.transform with two
/ inputs: the FIRST is the events, the SECOND the reference. The buffers are
/ those inputs' own schemas, and each batch is projected onto them, so the
/ queue cannot drift from what the transform reads - and the same transform
/ serves the job's backfill twin.
/ .
/ WHAT A REFERENCE ROW IS STILL GOOD FOR decides eviction, and it is one of
/ two things, declared rather than guessed:
/ .
/   max_age given    a reference row older than max_age at the horizon is
/                    never used (crypto_markout: a venue that went quiet must
/                    not set the price). Every row older than the oldest
/                    pending event minus max_age is dropped.
/   max_age absent   the latest reference row is used however old - an
/   (or 0Wn)         as-of join (fx_markout). 0Wn, how a spec says
/                    "however old", is the same declaration (#1480). Rows
/                    older than the oldest pending event are dropped, EXCEPT
/                    the latest such row per `by` key: it is still the as-of
/                    answer for any horizon before that key's next row.
/ .
/ Under ready_on `reference (or `both) the latest pre-cutoff row per series is
/ kept with max_age too: readiness needs an anchor at or before event_time -
/ lookback, and a tick that ran before the reference caught up must not delete
/ it (#959). A SERIES is a `by` key, or with retain_by (#1395) the `by` key and
/ whatever else makes rows independent - a source: a reference quoted by
/ several sources has an as-of answer per source, and keeping only the latest
/ row per key would evict a quiet source's book when another one ticks.
/ .
/ With max_age too, the newest row of every series is kept, however old (#3680): a source's last book is all the buffer
/ knows of it until its next one arrives, and readiness waits for it until the grace, event_time + horizon + lateness,
/ as the untrimmed history would. A source that stopped quoting costs that one row, and holds no event past the grace.
/ .
/ Either way the history is bounded by the events still waiting plus one row per series, and the
/ answer for every pending event is the one the full history would give.
/ .
/ LATE EVENTS (#958). The bound above reads "no future event is older than the
/ oldest pending one", which holds only when event_time is receipt time. With
/ event_time:`source_time an event can arrive after later reference rows, so
/ eviction also subtracts lateness: how much older than its arrival an
/ event's event_time can be. Default 0D when event_time is `time; REQUIRED
/ when it is a source stamp (the one rule of every event-time kind, see
/ .qetl.job.stream.with_lateness, #2116). A bound, not a guess about the
/ data: an event later than it may find its reference evicted.
/ .
/ READINESS IS PER SOURCE, AND BOUNDED (#1523, #1524). With retain_by, `hi` alone
/ (the best of the sources) would call an event ready once ONE source passed the
/ horizon, scoring it without a slower source's book that is still in flight.
/ So every series held must have advanced to it - however far behind it runs, as
/ its books stamped inside max_age of the horizon may still be in flight (#2455);
/ the lookback reach is waived likewise. Both wait only until
/ event_time + horizon + lateness on the plant clock, after which a book
/ stamped earlier cannot still arrive: a source that never delivers, or books
/ that start inside the lookback, then leave the affected horizons unavailable
/ as the backfill does, rather than hold the event until it expires.
/ .
/ EVICT AFTER PUBLISHING. The runner's safe timer swallows an error, so a
/ publish that throws must leave the events queued for the next tick rather
/ than lose them.
/ .
/ NO EVENT IS LOST WITHOUT A REASON, AND NONE HOLDS THE OTHERS BACK (#3149). A
/ publish seam withholds a batch by RETURNING, not throwing (a check, or the
/ plant's contract), so publish_scored reads .qetl.metrics.total_of[job;`withheld_batches] to see
/ it: a batch a check holds stays queued and is retried every tick, until
/ expire_after records it as withheld; rows the plant contract refuses cannot
/ pass on a later tick, so that event is expired at once. An event that makes
/ the transform throw while others score is expired at once too, with the
/ error logged; a transform that throws on every ready event is taken to be
/ down, and they all stay queued (expire_after bounds how long). Either way
/ the batch is scored one event at a time, so the event at fault is the only
/ one that fails. Every reason stored in `expired` is one of a fixed
/ set of texts - never a timestamp - so the ledger interns no symbol per
/ event, and it keeps only its newest expired_keep rows.
/ .
/ A CORRECTION AFTER SCORING IS NOT REPUBLISHED. With identity, a redelivery
/ that arrives while the event is pending replaces it - the last delivery
/ wins, as the bounded twin's last-delivery rule does. One that arrives after
/ the event was scored is dropped, and logged: the rows already published
/ cannot be withdrawn from an append-only plant, and a second set for one
/ identity would leave a reader two answers. The bounded twin, which sees
/ every delivery, scores the last one (#3149).
/ .
/ REGISTERED AS A STREAMING JOB: define performs .qetl.job.stream.define
/ itself, subscribing to the two tables and publishing the transform's
/ output, so an instance cannot declare its edges apart from its contract.

\d .

/ name -> its declaration, ENLISTED, for the reason .qetl.job.stream.jobs enlists.
.qetl.job.stream.horizons.registry:(`symbol$())!();

.qetl.job.stream.registries:distinct .qetl.job.stream.registries,`.qetl.job.stream.horizons.registry;

/ What every horizon job declares.
.qetl.job.stream.horizons.required_keys:`events`reference`transform`outputs`horizon`lateness`period

/ What it may declare besides. The first five are the kind as #945 shipped
/ it; the rest (#952) are each OFF unless declared, so a declaration that
/ names none of them behaves exactly as before.
.qetl.job.stream.horizons.optional_keys:`procname`max_age`by`keep`ephemeral,.qetl.job.stream.passthrough_keys,
    `event_time`reference_time`lookback`ready_on`legs`any_of`closes`identity`remember`expire_after`retain_by`shared_reference

/ What define installs in .qpipe.job.<name>. They are the shell's, documented
/ here and in define, as a bounded worker's inherited methods are
/ .qetl.job.bounded's: pending and history (the buffers), publish (the seam),
/ now (the clock, .z.p), on_batch and score_ready[now], on_timer, and the
/ ledgers completed (identities scored, while remembered) and expired
/ (events given up on, each with the reason).
.qetl.job.stream.horizons.installed:`pending`history`publish`now`on_batch`score_ready`on_timer`completed`expired

/ The readiness rules: `wall`, an event is ready once horizon has elapsed
/ since its event_time; `reference`, once every reference key it needs has an
/ as-of anchor at or before event_time - lookback and has advanced to
/ event_time + horizon; `both` (#1395), only when both hold - the horizon has
/ elapsed on the plant clock AND the reference covers it. `reference` alone can
/ be satisfied by a reference row stamped far ahead of the plant's clock, and
/ `wall` alone by an hour of silence; a job that must not score before either
/ has happened declares both.
.qetl.job.stream.horizons.ready_rules:`wall`reference`both

/ Private: does this readiness rule read the reference's coverage (anchor and
/ advance), and so need an as-of anchor kept and a legs/by it can resolve?
/ @private
.qetl.job.stream.horizons.reads_reference:{[rule] rule in `reference`both}

/ Private: the declaration with every default filled in, `by` and identity
/ normalised to lists - or a refusal naming what is wrong. Apart from define
/ for size alone: one function holding every check exceeds what q, and the
/ coverage instrumenter, allow a lambda.
/ @private
.qetl.job.stream.horizons.normalize:{[who;decl;ins]
    ev_cols:cols first value ins; ref_cols:cols last value ins;
    / key_cols, not `by`: by is a qSQL keyword, which q reserves
    if[`by in key decl; .qetl.declared.require_symbols[who;`by;decl`by;"the grouping columns"]];
    key_cols:$[`by in key decl; (),decl`by; enlist `sym];
    absent:key_cols where not key_cols in ref_cols;
    if[count absent;
        'who,"'s by names ",(", " sv string absent),", which the reference input does not carry"];
    / the defaults, then what was declared, then `by` normalised to a list
    defaults:`event_time`reference_time`lookback`ready_on`remember!(`time;`time;0D;`wall;0D01);
    d:defaults,decl,enlist[`by]!enlist key_cols;
    if[not -11h=type d`event_time; 'who,"'s event_time must be one column name, a symbol"];
    if[not -11h=type d`reference_time; 'who,"'s reference_time must be one column name, a symbol"];
    if[not (d`event_time) in ev_cols;
        'who,"'s events input carries no ",string[d`event_time]," - the horizon is measured from it"];
    if[not (d`reference_time) in ref_cols;
        'who,"'s reference input carries no ",string[d`reference_time]];
    / the horizon is measured on them: a float event_time scored every event on arrival (#2855)
    .qetl.job.stream.require_timestamp[who;`event_time;d`event_time;first value ins;"the events input"];
    .qetl.job.stream.require_timestamp[who;`reference_time;d`reference_time;last value ins;"the reference input"];
    if[not $[-16h=type d`lookback; 0D<=d`lookback; 0b];
        'who,"'s lookback must be a timespan, how far before an event its window reaches"];
    if[not $[-16h=type d`lateness; 0D<=d`lateness; 0b];
        'who,"'s lateness must be a timespan, how much older than its arrival an event's event_time can be"];
    if[not $[-16h=type d`period; 0D<d`period; 0b];
        'who,"'s period must be a positive timespan"];
    if[not (d`ready_on) in .qetl.job.stream.horizons.ready_rules;
        'who,"'s ready_on must be one of ",", " sv string .qetl.job.stream.horizons.ready_rules];
    if[`legs in key d; .qetl.declared.require_callable[who;`legs;d`legs;"a function of the pending events"]];
    if[(`legs in key d) and not .qetl.job.stream.horizons.reads_reference[d`ready_on];
        'who," declares legs, which only ready_on `reference reads (or `both)"];
    if[`any_of in key d; .qetl.declared.require_callable[who;`any_of;d`any_of;"a function of the pending events"]];
    if[`closes in key d; .qetl.declared.require_callable[who;`closes;d`closes;"a function of the pending events"]];
    if[(`any_of in key d) and not `legs in key d;
        'who," declares any_of, which is alternatives to its legs - declare legs too (empty for none)"];
    if[.qetl.job.stream.horizons.reads_reference[d`ready_on];
        if[1<>count key_cols; 'who,"'s ready_on `",string[d`ready_on]," needs a one-column by - the key its legs name"];
        if[(not `legs in key d) and not (first key_cols) in ev_cols;
            'who,"'s events carry no ",string[first key_cols],", so each event's reference key must come from legs"]];
    / retain_by (#1395): the columns that identify one as-of series in the
    / reference. `by` is the key an event WAITS on (a leg); a reference with
    / several independent sources per key needs the latest pre-cutoff row of
    / EACH source kept, so retention groups by `by` plus the source.
    rb:$[`retain_by in key decl; (),decl`retain_by; key_cols];
    if[not 11h=type rb; 'who,"'s retain_by must be reference column names, symbols"];
    if[count rb except ref_cols;
        'who,"'s retain_by names ",(", " sv string rb except ref_cols),", which the reference input does not carry"];
    if[count key_cols except rb;
        'who,"'s retain_by must include by (",(", " sv string key_cols),") - a series is a source's rows for one key"];
    d[`retain_by]:rb;
    if[`identity in key d;
        idc:(),d`identity;
        if[not 11h=type idc; 'who,"'s identity must be event column names, symbols"];
        if[count idc except ev_cols;
            'who,"'s identity names ",(", " sv string idc except ev_cols),", which the events input does not carry"];
        d[`identity]:idc];
    if[(`remember in key decl) and not `identity in key d; 'who," declares remember without identity - nothing would be remembered"];
    if[not $[-16h=type d`remember; 0D<d`remember; 0b]; 'who,"'s remember must be a positive timespan"];
    if[(`shared_reference in key d) and not -1h=type d`shared_reference;
        'who,"'s shared_reference must be a boolean: 1b to keep one reference buffer with the other jobs of the process that read the same table"];
    / one reference-ready event that never gets its books would pin the reference history for ever (#3614)
    if[.qetl.job.stream.horizons.reads_reference[d`ready_on] and not `expire_after in key d;
        'who," reads the reference to be ready (ready_on ",string[d`ready_on],") and declares no expire_after - an event whose books never arrive would keep the reference history for ever"];
    if[`expire_after in key d;
        if[not $[-16h=type d`expire_after; d[`expire_after]>d`horizon; 0b];
            'who,"'s expire_after must be a timespan longer than the horizon - an event cannot be late before it is due"];
        / a reference-ready event waits for books in flight until event_time + horizon + lateness (see the header):
        / giving up on it sooner expires events whose books can still arrive (#3261)
        if[.qetl.job.stream.horizons.reads_reference[d`ready_on] and d[`expire_after]<=d[`horizon]+d`lateness;
            'who,"'s expire_after must be longer than horizon + lateness (",string[d[`horizon]+d`lateness],") - its books may still be in flight until then"]];
    d}

/ Private: `ids` with the unique attribute, or as they are where the interpreter refuses
/ it (PeachQ has no `u# on guids). The attribute only speeds the completed ledger's
/ membership test (#3102); the answer is the same without it.
/ @private
.qetl.job.stream.horizons.unique:{[ids] @[{`u#x};ids;{[ids;e] ids}[ids]]}

/ Declare a job that evaluates each event once its horizon has passed.
/ .
/ Installs, in .qpipe.job.<name>: the buffers `pending` (events) and
/ `history` (reference), `on_batch`, `score_ready[now]`, `on_timer`, `now`,
/ the ledgers `completed` and `expired`, and the unwired `publish`, then
/ registers the streaming job.
/ @param name the job's name
/ @param decl dict of procname, events (the table carrying events), reference
/   (the table they are scored against), transform (two inputs, events first),
/   outputs (a one-table symbol list: the table it publishes), horizon (how long an event waits, a
/   timespan), period (the timer); lateness (a timespan, see the header; optional
/   only when event_time is `time); optionally max_age (a timespan, see the
/   header), procname (default `<name>1), by (the reference's key columns, default `sym), keep (a function
/   of a batch returning which rows to buffer), the passthrough options of .qetl.job.stream.define
/   (start_with_all, note, on_start, check with on_fail),
/   event_time and reference_time (the columns each table's clock is read
/   from, default `time - e.g. `source_time), lookback (how far BEFORE an
/   event its window reaches, default 0D), ready_on (`wall, the default;
/   `reference; or `both: the horizon has elapsed AND the reference covers it),
/   retain_by (reference columns naming one as-of series, default `by`; must
/   include it), legs (a function of the pending events giving each one's
/   reference keys, for ready_on `reference or `both; default its own `by` value),
/   closes (a function of the pending events giving each one's latest instant a horizon is read at, 0Wp for none - its
/   session's close, #3573: an event is ready by the close's grace, not the horizon's, and the reference needs no book
/   past the close; default none),
/   any_of (a function of the pending events giving each one's ALTERNATIVES: a list of key lists, and the event is ready
/   once its legs AND every key of any ONE alternative are covered - a quote group, any member of which prices it; needs
/   legs, which then holds what is needed whichever member answers; default none, and an event past expire_after is
/   scored on what is held as ever),
/   identity (event columns naming one event: a redelivery replaces the
/   pending one, and one already scored is dropped), remember (how long a
/   scored identity is remembered, default 0D01) and expire_after (how long
/   after its event_time an event that is still not ready is given up on: longer than the horizon, and under
/   ready_on `reference or `both longer than horizon + lateness)
/ @return the name
/ @throws error naming every problem it finds first
.qetl.job.stream.horizons.define:{[name;decl]
    .qetl.declared.require_form["horizon job";name;decl];
    who:"define: horizon job ",string[name];
    .qetl.job.stream.refuse_publishes[who;decl];
    decl:.qetl.job.stream.with_lateness[who;decl];
    .qetl.declared.refuse_unknown[who;"a horizon job";decl;.qetl.job.stream.horizons.required_keys,.qetl.job.stream.horizons.optional_keys];
    / before anything is written in the job's namespace: a refused re-declaration
    / of a live job must leave its buffers and wired publish as they were (#2858)
    .qetl.job.stream.refuse_taken[who;name;decl];
    missing:.qetl.job.stream.horizons.required_keys where not .qetl.job.stream.horizons.required_keys in key decl;
    if[count missing; 'who," is missing ",", " sv string missing];
    if[not all -11h=type each decl`events`reference`transform;
        'who,"'s events, reference, transform must each be one table or transform name, a symbol"];
    if[not $[11h=type decl`outputs; 1=count decl`outputs; 0b];
        'who,"'s outputs must be a symbol list of exactly one table - the table it publishes, e.g. enlist `my_table"];
    if[decl[`events]=decl`reference;
        'who," needs distinct events and reference tables"];
    / $[], not `and`: q's `and` evaluates both sides, so a mistyped value
    / would throw a bare 'type before the message naming it
    if[not $[-16h=type decl`horizon; 0D<decl`horizon; 0b];
        'who,"'s horizon must be a positive timespan - how long an event waits before it is scored"];
    if[$[`max_age in key decl; not $[-16h=type decl`max_age; 0D<=decl`max_age; 0b]; 0b];
        'who,"'s max_age must be a timespan, the oldest a reference row may be at a horizon and still count"];
    ins:.qetl.transform.require[who;decl`transform]`inputs;
    if[2<>count ins;
        'who,"'s transform ",string[decl`transform]," takes ",string[count ins]," inputs - it takes two: the events, then the reference"];
    d:.qetl.job.stream.horizons.normalize[who;decl;ins];
    if[`keep in key decl; .qetl.declared.require_callable[who;`keep;decl`keep;"a function of a batch"]];
    ns:.qetl.job.stream.namespace name;
    / the state and the surface every job has, in the one place a test, a
    / reader or the runner looks for them
    ev0:0#first value ins;
    (` sv ns,`pending) set ev0;
    (` sv ns,`history) set 0#last value ins;
    / only the shape is checked here: the job joins the buffer once nothing can refuse it
    / (#2425), or a refused one would stay a member every reference batch then looked up
    if[.qetl.job.stream.horizons.is_shared[d]; .qetl.job.stream.horizons.shared.check[d`reference;name;0#last value ins]];
    / Plain typed columns, built by update: a symbol id and a symbol reason
    / rather than joined tables and general columns, which PeachQ types
    / differently from KDB-X.
    / id is `u# where the interpreter allows it (#3102): a membership test is then a lookup
    (` sv ns,`completed) set ([] id:.qetl.job.stream.horizons.unique `guid$(); at:`timestamp$(); event_time:`timestamp$(); behind:`timestamp$());
    (` sv ns,`expired) set update expired_at:`timestamp$(), reason:`symbol$() from ev0;
    (` sv ns,`publish) set .qetl.job.stream.unwired name;
    / .z.p, not .proc.cp[]: .u.upd stamps every row with the plant's .z.p, so
    / the times compared against are UTC, and .proc.cp[] is local time under
    / TorQ's -localtime. A function, so a test can stand a fixed time in.
    (` sv ns,`now) set {[] .z.p};
    (` sv ns,`on_batch) set .qetl.job.stream.horizons.on_batch[name;;];
    (` sv ns,`score_ready) set .qetl.job.stream.horizons.score_ready[name;];
    / a projection with its tick argument still open: applied in full
    / here, `{[ns] ...}[ns]` would run once, now, rather than per tick
    (` sv ns,`on_timer) set {[ns;tick] (get ` sv ns,`score_ready) (get ` sv ns,`now)[]}[ns]; / noqa: QF016 on_timer callback signature
    / the buffers and ledgers, so `reset` empties exactly what define made (#967)
    extra:((.qetl.job.stream.passthrough decl),(enlist[`ephemeral] inter key decl)#decl),enlist[`state]!enlist `pending`history`completed`expired;
    .qetl.job.stream.define[name;(`procname`subscribe_to`outputs`on_batch`period`on_timer`transform!(
        .qetl.job.procname_of[name;decl];
        decl`events`reference;
        decl`outputs;
        get ` sv ns,`on_batch;
        decl`period;
        get ` sv ns,`on_timer;
        decl`transform)),extra];
    / registered only once the streaming job is: a refusal there (a procname
    / another job runs, say) must not leave a horizon job behind, nor a member
    / of a shared buffer
    if[.qetl.job.stream.horizons.is_shared[d]; .qetl.job.stream.horizons.shared.join[d`reference;name;0#last value ins]];
    .qetl.job.stream.horizons.registry[name]:enlist d;
    name}

/ Does this job share its reference buffer with the other jobs of the process that read the same table?
/ Declared with `shared_reference` (horizon_shared.q).
/ @param d the job's declaration
/ @return a boolean
/ @eg .qetl.job.stream.horizons.is_shared enlist[`shared_reference]!enlist 1b  ->  1b
.qetl.job.stream.horizons.is_shared:{[d] $[`shared_reference in key d; d`shared_reference; 0b]}

/ One horizon job's declaration, or a refusal naming it.
/ @param name the job
/ @return the declaration dict, with every default filled in
/ @throws error when nothing was defined under that name
/ @eg .qetl.job.stream.horizons.def[`crypto_markout]`horizon  ->  0D00:00:10
.qetl.job.stream.horizons.def:{[name]
    .qetl.declared.require_defined["horizon job";name;key .qetl.job.stream.horizons.registry];
    first .qetl.job.stream.horizons.registry name}

/ Every defined horizon job.
/ @return a symbol vector
/ @eg `crypto_markout in .qetl.job.stream.horizons.defined[]  ->  1b
.qetl.job.stream.horizons.defined:{[] key .qetl.job.stream.horizons.registry}

/ Private: buffer one batch - events into `pending`, reference rows into
/ `history` - projected onto the transform's input columns, after `keep`.
/ With identity, an event already scored (and still remembered) is dropped,
/ and a redelivery REPLACES the pending one - the last delivery wins, within
/ a batch too. A batch on any other table is dropped: the plant sends only
/ what was subscribed to, so that is a hand call or a test. An event with no
/ event_time has no horizon, so it is never buffered: it goes to `expired`
/ with reason `no_event_time, and is logged, as rolling drops one (#2424). An
/ event that arrived later than lateness after its event_time goes there too,
/ with reason `later_than_lateness (refuse_late).
/ @private
.qetl.job.stream.horizons.on_batch:{[name;t;x]
    d:.qetl.job.stream.horizons.def[name];
    which:$[t=d`events; `pending; t=d`reference; `history; `];
    if[null which; :()];
    if[which=`history; .qetl.job.stream.horizons.note_reordered[name;d;x]];
    / one buffer, appended once for every member that reads it (horizon_shared.q)
    if[(which=`history) and .qetl.job.stream.horizons.is_shared d; .qetl.job.stream.horizons.shared.add[name;x]; :()];
    if[`keep in key d; x:x where (d`keep) x];
    if[0=count x; :()];
    ns:.qetl.job.stream.namespace name;
    buffer:` sv ns,which;
    / the plant's receipt stamp, read before the batch is cut to the buffer's columns: it judges lateness
    arrived:$[`time in cols x; x`time; (count x)#0Np];
    x:(cols get buffer)#x;
    if[which=`pending;
        timed:not null x d`event_time;
        x:.qetl.job.stream.horizons.refuse_untimed[name;d;ns;x];
        x:.qetl.job.stream.horizons.refuse_late[name;d;ns;x;arrived where timed]];
    if[0=count x; :()];
    if[(which=`pending) and `identity in key d;
        ids:.qetl.job.stream.horizons.ids_of[d;x];
        scored:ids in (get ` sv ns,`completed)`id;
        if[any scored; .qetl.log.ch.warn[`transform;"redelivery of an event already scored dropped - live publishes an event once; the bounded twin scores the last delivery";(enlist[`transform]!enlist name),enlist[`rows]!enlist sum scored]];
        keep:(not scored) & .qetl.io.last_seen ids;
        x:x where keep;
        if[0=count x; :()];
        held:get buffer;
        / only a held row that matches the batch on every identity column can share an id, so only those are hashed (#3102)
        cand:.qetl.job.stream.horizons.candidates[d;held;x];
        gone:cand where .qetl.job.stream.horizons.ids_of[d;held cand] in ids where keep;
        if[count gone; buffer set held where not (til count held) in gone]];
    buffer insert x;
    }

/ Private: the rows of the held events that could share an identity with the batch's: those whose value in EVERY identity column
/ occurs in the batch. A superset of the redelivered ones (equal identities are equal in every column), found without hashing.
/ @private
.qetl.job.stream.horizons.candidates:{[d;held;x]
    m:(count held)#1b;
    cs:(),d`identity;
    i:0;
    while[i<count cs; m:m & (held cs i) in x cs i; i+:1];
    where m}

/ Private: the events of a batch that carry an event_time; the rest go to `expired`
/ with reason `no_event_time, logged once for the batch (#2424).
/ @private
.qetl.job.stream.horizons.refuse_untimed:{[name;d;ns;x]
    untimed:null x d`event_time;
    if[not any untimed; :x];
    gone:x where untimed;
    .qetl.job.stream.horizons.record_expired[ns;update expired_at:(get ` sv ns,`now)[], reason:`no_event_time from gone];
    .qetl.log.ch.warn[`transform;"event dropped - it has no event time, so no horizon";(enlist[`transform]!enlist name),enlist[`rows]!enlist count gone];
    x where not untimed}

/ Private: the events of a batch that arrived within lateness of their event_time; the rest go to `expired` with reason
/ `later_than_lateness, logged once for the batch (#3149). Lateness is what the history is kept for: an event later than
/ it may find the reference that prices it evicted, so it is given up on with its reason rather than published as
/ unavailable, as the declarations' docstrings promise; the bounded twin re-derives it from the HDB. Its arrival is the
/ plant's receipt stamp `time` (the log clock), so live and a replay judge it alike; a row without one - a hand call -
/ is not judged. A redelivery of an event still pending is not refused: the pending one holds its reference, and the
/ last delivery wins (#3337).
/ @private
.qetl.job.stream.horizons.refuse_late:{[name;d;ns;x;arrived]
    late:(not null arrived) & (arrived-x d`event_time)>d`lateness;
    if[not any late; :x];
    if[`identity in key d;
        held:get ` sv ns,`pending;
        late&:not .qetl.job.stream.horizons.ids_of[d;x] in .qetl.job.stream.horizons.ids_of[d;held .qetl.job.stream.horizons.candidates[d;held;x]];
        if[not any late; :x]];
    gone:x where late;
    .qetl.job.stream.horizons.record_expired[ns;update expired_at:(get ` sv ns,`now)[], reason:`later_than_lateness from gone];
    .qetl.log.ch.warn[`transform;"event dropped - it arrived later than the job's lateness, so its reference may be evicted";(enlist[`transform]!enlist name),`rows`lateness!(count gone;d`lateness)];
    x where not late}

/ How many rows a horizon job's `expired` ledger keeps: the newest, so a job whose events keep expiring holds a
/ bounded diagnosis rather than every one it ever gave up on (#3149). Each is also logged when it expires.
.qetl.job.stream.horizons.expired_keep:10000

/ Private: append rows to a job's `expired` ledger, keeping its newest expired_keep.
/ @private
.qetl.job.stream.horizons.record_expired:{[ns;rows]
    xq:` sv ns,`expired;
    xq insert rows;
    if[.qetl.job.stream.horizons.expired_keep<count get xq; xq set neg[.qetl.job.stream.horizons.expired_keep] sublist get xq];
    }

/ Private: one guid per event, from its identity columns - so membership
/ and last-delivery-wins are vector operations on a fixed-width atom.
/ Encode the typed tuple's serialisation: display strings can round numbers,
/ and delimiter-joining fields merges (`a|b;`c) with (`a;`b|c). It is the md5
/ of that serialisation, not a symbol of it: a symbol is interned and never
/ freed, so a live job would grow with every event it ever saw (#3016).
/ @private
.qetl.job.stream.horizons.ids_of:{[d;t]
    idc:d`identity;
    if[0=count t; :`guid$()];
    0x0 sv/: md5 each "c"$-8!/:value each idc#t}

/ Private: the transform's rows for these events on the reference held - (1b;rows) - or what it threw - (0b;message).
/ @private
.qetl.job.stream.horizons.try_score:{[name;d;ns;events]
    ins:key .qetl.transform.require["horizon job ",string name;d`transform]`inputs;
    hist:.qetl.job.stream.horizons.reference_for[d;get ` sv ns,`history;events];
    @[{[tr;ins;hist;ev] (1b;.qetl.transform.apply[tr;ins!(ev;hist)])}[d`transform;ins;hist];events;{[e] (0b;e)}]}

/ Private: publish one score and say what became of it. `published: sent - or only the rows a `drop check named were
/ withheld, the job's declared loss. `refused: the plant contract withheld it whole - the rows themselves are wrong, so
/ sending them again cannot help. `held: a check (or a table outside outputs) withheld it whole - it may pass on a later
/ tick. The seam withholds by returning, not throwing, so the withheld_batches count is what tells (#3149). A publisher that throws is
/ not caught: the events stay queued for the next tick.
/ @private
.qetl.job.stream.horizons.send:{[name;d;ns;out]
    if[0=count out; :`published];
    w0:.qetl.metrics.total_of[name;`withheld_batches];
    (get ` sv ns,`publish)[first d`outputs;out];
    if[w0=.qetl.metrics.total_of[name;`withheld_batches]; :`published];
    w:.qetl.job.stream.withheld_last;
    $[(w[`withheld]<w`rows) or w`named; `published; w[`reason] like "plant contract*"; `refused; `held]}

/ Private: log an event the transform threw on: it is expired, and the others go on.
/ @private
.qetl.job.stream.horizons.log_failed:{[name;e]
    .qetl.log.ch.warn[`transform;"an event's transform threw - it fails alone, the other events are scored";(enlist[`transform]!enlist name),enlist[`error]!enlist 300 sublist e]}

/ Private: each event scored and published on its own; what became of each (see publish_scored).
/ @private
.qetl.job.stream.horizons.one_by_one:{[name;d;ns;events]
    {[name;d;ns;events;i]
        r:.qetl.job.stream.horizons.try_score[name;d;ns;events enlist i];
        if[not first r; .qetl.job.stream.horizons.log_failed[name;last r]; :`failed];
        .qetl.job.stream.horizons.send[name;d;ns;last r]}[name;d;ns;events] each til count events}

/ Private: score the events on the reference held and publish the rows, saying per event what became of it:
/ `published, `failed (the transform threw on it), `refused or `held (see send). One event that makes the transform throw,
/ or whose rows the plant contract refuses, must not take the others with it (#3149): when the batch fails either way,
/ each event is scored and published on its own, so only the event at fault fails. A check's hold is not split: it
/ withholds the batch it judged. With `retry`, a transform that throws on EVERY event is taken for a transform that is
/ down rather than for bad events: its error is raised, and the events stay queued for the next tick (until
/ expire_after gives up on them). With identity, the published events are remembered as completed. Publishing comes
/ first, so a publish that throws leaves them queued and unremembered.
/ @private
.qetl.job.stream.horizons.publish_scored:{[name;d;ns;events;now;retry]
    r:.qetl.job.stream.horizons.try_score[name;d;ns;events];
    s:$[first r; .qetl.job.stream.horizons.send[name;d;ns;last r]; `failed];
    one:1=count events;
    if[retry and one and not first r; 'last r];
    if[one and not first r; .qetl.job.stream.horizons.log_failed[name;last r]];
    st:$[one or not s in `failed`refused; (count events)#s; .qetl.job.stream.horizons.one_by_one[name;d;ns;events]];
    if[retry and (s=`failed) and all st=`failed; 'last r];
    / only ids not yet held, so the ledger's `u# on id survives (an insert of a duplicate drops it)
    if[`identity in key d;
        pub:events where st=`published;
        ids:.qetl.job.stream.horizons.ids_of[d;pub];
        / the first delivery of each id not yet held, with its event_time for a reordered book to be matched against (LIVE-3)
        fi:(ids?distinct ids) where not (distinct ids) in (get ` sv ns,`completed)`id;
        (` sv ns,`completed) insert ([] id:ids fi; at:(count fi)#now; event_time:(pub d`event_time) fi; behind:(count fi)#0Np)];
    st}

/ Private: the reason an event's publish outcome gives it in `expired` - "" for one that was published.
/ @private
.qetl.job.stream.horizons.outcome:{[st]
    (`published`failed`refused`held!("";"transform threw";"plant contract refused its rows";"publish withheld by the job's check")) st}

/ Private: which pending events are past the job's expire_after - none without one.
/ @private
.qetl.job.stream.horizons.lapsed:{[d;pending;now]
    $[`expire_after in key d; (pending d`event_time)<=now-d`expire_after; (count pending)#0b]}

/ Private: give up on events: into `expired` with their reasons, one warning per distinct reason.
/ @private
.qetl.job.stream.horizons.expire:{[name;ns;gone;now;reasons]
    .qetl.job.stream.horizons.record_expired[ns;update expired_at:now, reason:`$reasons from gone];
    {[name;r] .qetl.log.ch.warn[`transform;"event expired unresolved";(enlist[`transform]!enlist name),enlist[`reason]!enlist r]}[name] each distinct reasons;
    }

/ Private: score the ready events (`mask` over `pending`), publish the rows and evict them; one the transform throws on
/ while others score, or whose rows the plant contract refuses, is expired at once, and a held one stays queued. A
/ transform that throws on every one raises, leaving them all queued.
/ @private
.qetl.job.stream.horizons.score_due:{[name;d;ns;pq;pending;mask;now]
    ready:pending where mask;
    st:.qetl.job.stream.horizons.publish_scored[name;d;ns;ready;now;1b];
    bad:st in `failed`refused;
    if[any bad; .qetl.job.stream.horizons.expire[name;ns;ready where bad;now;.qetl.job.stream.horizons.outcome st where bad]];
    / a held event stays queued: the check may pass on a later tick
    .qetl.job.stream.evict[pq;@[mask;where mask;:;not st=`held]];
    }

/ Private: score every event that is ready by `now`, publish the rows, then
/ evict them; give up on events past expire_after, with the reason; and,
/ every tick, drop the reference rows and remembered identities nothing
/ pending can still need. Scoring and publishing come BEFORE anything is
/ evicted or remembered, so a transform that throws on every ready event, or
/ a publish that throws, leaves them all queued for the next tick. An event
/ the transform throws on while others score, or whose rows the plant
/ contract refuses, is expired at once; one a check holds stays queued; and
/ expire_after gives up on any of them, with the reason (#3149).
/ @private
.qetl.job.stream.horizons.score_ready:{[name;now]
    d:.qetl.job.stream.horizons.def[name];
    ns:.qetl.job.stream.namespace name;
    pq:` sv ns,`pending; hq:` sv ns,`history; cq:` sv ns,`completed;
    pending:get pq;
    why:.qetl.job.stream.horizons.why_not_ready[d;get hq;pending;now];
    / an event past expire_after is left to the expiry below, which scores it once and gives up on it whatever happens
    mask:(0=count each why) & not .qetl.job.stream.horizons.lapsed[d;pending;now];
    / a transform that is down raises here, but only after the expiry and the trims below have run: a down transform
    / under continuous inflow must still give up on events past expire_after and bound the history (#3261)
    raised:$[any mask; .[.qetl.job.stream.horizons.score_due;(name;d;ns;pq;pending;mask;now);{[e] e}]; ::];
    if[`expire_after in key d;
        pending:get pq;
        lapsed:.qetl.job.stream.horizons.lapsed[d;pending;now];
        if[any lapsed;
            gone:pending where lapsed;
            reasons:.qetl.job.stream.horizons.why_not_ready[d;get hq;gone;now];
            / an event given up on is still scored on the reference held, as the backfill would: the horizons the books
            / answer are published and the rest are marked unavailable by the transform (#3102) - a key with no reference at
            / all included, as the backfill publishes it unavailable (#3149). One the transform throws on fails alone.
            st:.qetl.job.stream.horizons.publish_scored[name;d;ns;gone;now;0b];
            off:where not st=`published;
            reasons:@[reasons;off;:;.qetl.job.stream.horizons.outcome st off];
            / one that was ready, and is published now that its check passes, was not given up on
            told:0<count each reasons;
            if[any told; .qetl.job.stream.horizons.expire[name;ns;gone where told;now;reasons where told]];
            .qetl.job.stream.evict[pq;lapsed]]];
    / every tick, scoring or not: a job whose events stop arriving must not
    / keep every reference row it is sent
    left:(get pq) d`event_time;
    earliest:.qetl.job.stream.horizons.earliest_need[d;left;now];
    / a shared buffer is trimmed to what every member can still need (horizon_shared.q)
    $[.qetl.job.stream.horizons.is_shared d;
        .qetl.job.stream.horizons.shared.trim[name;now];
        hq set .qetl.job.stream.horizons.retain[d;get hq;earliest-d`lookback]];
    / the ledger is rebuilt only when something has aged out of it
    if[(`identity in key d) and any (get cq)[`at]<now-d`remember; cq set update id:.qetl.job.stream.horizons.unique id from ((get cq) where (get cq)[`at]>=now-d`remember)];
    if[10h=type raised; 'raised];
    }

\d .

/ Declare a streaming job that scores each event once its horizon has passed.
/ @param name the job name
/ @param decl events, reference, transform, outputs, horizon, period and the process declaration
/ @return the registered streaming job name
/ @throws error when the transform is not a two-input contract for the declared tables
.qetl.job.stream.at_horizons:{[name;decl] .qetl.job.stream.horizons.define[name;decl]}

\d .
