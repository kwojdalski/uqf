/ react_outcomes.q - the durable ledger of reaction outcomes (.qetl.reaction), split from react.q to keep it under the
/ module line budget (#3567); loaded straight after it.
/ .

\d .

/ ------------------------------------------------------ DURABLE OUTCOMES
/ .
/ `history` dies with the process, and a reaction runs AFTER its window's coverage is recorded: a process killed
/ between the two, or a reaction that threw, left a covered window and a derived table nobody rebuilt, and a re-run
/ reported idle. So every outcome is also written to `etl_reactions` beside the coverage ledger, and `pending`
/ answers "which covered windows have a reaction that has not succeeded since the window was last covered"; a
/ bounded run fires those again (.qetl.job.bounded.replay_reactions) - a backstop to the notification.
/ .
/ BOUNDED (#3159 ETLCORE-2): an `ok replaces its window's earlier rows, which it makes moot to `pending`; one row per
/ window and reaction stays, plus failures since. APPENDED (#3567): an outcome is one record on a tail file beside the
/ ledger (.qetl.alog), read as the ledger with each record applied in order; the tail is folded into the ledger file
/ every .qetl.alog.max_tail outcomes. A record cut short by a crash is dropped on read with a warning - its window is
/ simply owed again, an under-claim.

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
    / the tail BEFORE the file: a fold writes the file, then clears the tail, so a reader that took the file
    / first and the tail after the fold missed everything the fold moved (up to .qetl.alog.max_tail). Tail
    / first, a record the fold has moved is read from both, and new_rows below keeps it once. No lock: a writer waits for nobody.
    s:.qetl.alog.scan .qetl.reaction.outcomes_tail_path[];
    t:$[()~key hsym `$p; .qetl.reaction.empty_outcomes[]; .qetl.job.bounded.state.durable_get p];
    / A ledger written before #1099 has no partition or source_version: its
    / outcomes prove nothing for a specific one, so they read as null and
    / their windows are owed once more - conservative, and self-healing.
    if[not `partition in cols t; t:update partition:`, source_version:` from t];
    / Likewise a ledger written before #1100 has no revision: null, which
    / matches only an unrevised reaction.
    if[not `revision in cols t; t:update revision:` from t];
    t:cols[.qetl.reaction.empty_outcomes[]]#t;
    if[0<count d:.qetl.alog.damage s; .qetl.log.ch.warn[`coverage;"the reactions ledger's tail is damaged (",d,"): the rest is read, and the next append keeps what it cannot read beside the tail as <tail>.damaged.<k>";enlist[`path]!enlist `$.qetl.reaction.outcomes_tail_path[]]];
    / a record already in the ledger is a fold that stopped before it cleared the tail: it is read once, and an
    / ok's supersession applies again, or a failure the fold had removed came back as "not yet folded"
    {[t;r] t:.qetl.reaction.superseded_out[t;first r]; t,.qetl.alog.new_rows[t;r]}/[t;s`records]}

/ Where the outcomes not yet folded into the ledger file are: its tail.
/ @return the file path
/ @eg .qetl.reaction.outcomes_tail_path[]
.qetl.reaction.outcomes_tail_path:{[] .qetl.reaction.outcomes_path[],".tail"}

/ Private: the ledger `t` without the rows an `ok outcome `r` makes moot: those of its dataset, partition,
/ source_version, reaction, window and revision recorded at or before it. Any other outcome removes nothing.
/ @private
.qetl.reaction.superseded_out:{[t;r]
    k:`dataset`partition`source_version`name`range_from`range_to`revision;
    $[`ok=r`outcome; t where not (all (t k)=r k) and t[`at]<=r`at; t]}

/ Private: append one outcome as one record, under its own mutex - the same pattern as the coverage and run ledgers - and
/ fold the tail into the ledger file once it holds .qetl.alog.max_tail records.
/ @private
.qetl.reaction.persist_outcome:{[row]
    .qetl.job.bounded.state.with_file_lock[`etl_reactions;
        {[r]
            tp:.qetl.reaction.outcomes_tail_path[];
            .qetl.alog.append[tp;enlist r];
            if[.qetl.alog.max_tail<=(.qetl.alog.scan tp)`n;
                .qetl.job.bounded.state.durable_set[.qetl.reaction.outcomes_path[];.qetl.reaction.outcomes[]];
                .qetl.alog.clear tp]};
        enlist cols[.qetl.reaction.empty_outcomes[]]!row]}

/ The outcomes older than a cutoff whose coverage claim is gone: no CURRENT claim of the same dataset, partition,
/ source_version and window. `pending` only reads an outcome against a current claim, so these answer nothing and
/ retention (#3614) may prune them. A failure under a current claim stays, however old; so does an ok.
/ @param cutoff outcomes recorded before this are candidates
/ @return the rows of the outcomes ledger, tail included
/ @eg .qetl.reaction.unclaimed 2026.01.01D00:00:00.000000000
.qetl.reaction.unclaimed:{[cutoff]
    .qetl.coverage.attach[];
    k:`dataset`partition`source_version`range_from`range_to;
    cur:k#select from .qetl.coverage.ledger[] where superseded_at=.qetl.coverage.still_current;
    o:.qetl.reaction.outcomes[];
    o where (o[`at]<cutoff) and not (k#o) in cur}

/ Remove the outcomes `unclaimed` names: the ledger is read with its tail applied, written back whole and the tail
/ cleared - the fold persist_outcome does, under the same mutex, so no append is lost between the read and the clear.
/ @param cutoff as for unclaimed
/ @return how many outcomes were removed
/ @eg .qetl.reaction.prune_outcomes 2026.01.01D00:00:00.000000000
.qetl.reaction.prune_outcomes:{[cutoff]
    .qetl.job.bounded.state.with_file_lock[`etl_reactions;
        {[cutoff]
            o:.qetl.reaction.outcomes[];
            gone:.qetl.reaction.unclaimed cutoff;
            keep:o except gone;
            .qetl.job.bounded.state.durable_set[.qetl.reaction.outcomes_path[];keep];
            .qetl.alog.clear .qetl.reaction.outcomes_tail_path[];
            count[o]-count keep};
        enlist cutoff]}

\d .
