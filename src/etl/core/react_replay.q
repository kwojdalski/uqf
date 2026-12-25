/ react_replay.q - a bounded worker re-fires the reactions an earlier run never
/ completed (.qetl.job.bounded). Split from react.q (#1100) to keep that file
/ under the module line budget; loaded straight after it.
/ .

/ A bounded worker's re-firing of reactions an earlier run never completed,
/ moved here from bounded_worker.q (#618) unchanged and in the same
/ namespace: it is reaction logic, and .qetl.reaction.pending and
/ notify_published, which it drives, are in react.q. It stays in
/ .qetl.job.bounded because it reads a worker through that namespace's own
/ def, spec, own and transform_batch, so run_body calls it as it always has.

\d .

/ Private: fire again the reactions an earlier run never completed.
/ .
/ A reaction runs after its window's coverage is recorded, so a run killed in
/ between - or a reaction that threw - left a covered window with no derived
/ output, and every later run found the window covered and did nothing about
/ it. .qetl.reaction.pending finds those windows over this run's range, and
/ each is fetched and transformed again and its publication announced again.
/ Every reaction for the dataset runs, not only the one owed: a reaction
/ replaces its own output per window (.qetl.reaction.write), so running one
/ that already succeeded rewrites the same rows.
/ .
/ Before this run's own windows, which are not covered yet and notify as
/ they publish. Not on a dry run, which fires no reaction at all.
/ @param worker the worker's name
/ @return how many windows were announced again
/ @private
.qetl.job.bounded.replay_reactions:{[worker]
    owed:.qetl.job.bounded.owed_reactions[worker];
    ws:distinct select range_from, range_to from owed;
    if[0=count ws; :0];
    .qetl.log.ch.warn[`coverage;"re-firing reactions for windows covered without a successful reaction";
        (enlist[`worker]!enlist worker),`windows`reactions!(count ws;distinct owed`name)];
    sum .qetl.job.bounded.replay_window[worker] each ws}

/ The reactions this run's range still owes: (name; range_from; range_to) for
/ every covered window whose reaction has no successful outcome since it was
/ covered - .qetl.reaction.pending over the run's dataset, partition, version
/ and range. Shared by replay_reactions, which re-fires them at the start of
/ a run, and run_body, which ends a run `partial while any remain (#632).
/ None on a dry run, which fires no reaction at all.
/ .
/ When the ledgers cannot be read, this THROWS rather than answering "none
/ owed". It used to trap every error into the empty table - so an unreadable
/ etl_reactions replayed nothing and ended the run `idle, the stale derived
/ dataset #632 exists to report, now reported as success (#808). Not knowing
/ what is owed is not knowing that nothing is: the run fails, naming the
/ ledger, and the lock is released by `run` as on any other failure.
/ @param worker the worker's name
/ @return a table of name, range_from, range_to; empty when nothing is owed
/ @throws error naming the worker and why the reaction ledgers could not be read
.qetl.job.bounded.owed_reactions:{[worker]
    none:([] name:`symbol$(); range_from:`timestamp$(); range_to:`timestamp$());
    if[not .qetl.job.bounded.runtime.allows`notify_reactions; :none];
    cfg:.qetl.job.bounded.def worker;
    s:.qetl.job.bounded.spec worker;
    r:@[{[a] (1b;.qetl.reaction.pending . a)};
        (cfg`dataset;cfg`partition;s`source_version;s`range_from;s`range_to);
        {[e] (0b;e)}];
    if[first r; :last r];
    .qetl.log.ch.err[`coverage;"cannot tell which reactions are owed - the reaction or coverage ledger is unreadable";
        (enlist[`worker]!enlist worker),`dataset`error!(cfg`dataset;last r)];
    '"owed_reactions: cannot tell which reactions ",string[worker]," owes - ",last r}

/ Private: the error a run that leaves reactions owed ends `partial with.
/ @param owed owed_reactions' table, not empty
/ @return the message, naming the reactions and how many windows they owe
/ @private
.qetl.job.bounded.owed_error:{[owed]
    string[count owed]," reaction(s) owed over ",string[count distinct select range_from, range_to from owed],
    " window(s) (",(", " sv string distinct owed`name),
    ") - a dataset derived from this one is stale; the next run re-fires them first"}

/ Private: what a reaction to this window is handed: the rows the dataset holds for it (.qetl.io.handed), read now - when the reaction
/ runs, after the write's claim is released and the coverage recorded, and the same way for the first announcement and a replay, so the
/ two agree. A dataset no reaction is registered for reads nothing: the batch as the write folded it goes along, unused.
/ @param worker the worker's name
/ @param w the window
/ @param batch the batch as the write folded it (.qetl.io.kept)
/ @return the rows
/ @throws error when the target cannot be read
/ @private
.qetl.job.bounded.reaction_rows:{[worker;w;batch]
    cfg:.qetl.job.bounded.def worker;
    if[0=count .qetl.reaction.for_dataset cfg`dataset; :batch];
    .qetl.io.handed[.qetl.io.for_cfg cfg;cfg`dataset;.qetl.job.bounded.runtime.write_strategy[worker;w];batch;
        `row_key`time_column`range_from`range_to`partition_column`partition`reach!(cfg`target_key;cfg`window_column;w`range_from;w`range_to;cfg`partition_column;cfg`partition;.qetl.io.output_reach cfg)]}

/ Private: announce a window's publication to the dataset's reactions, with what the target holds for it. A failed read is logged and
/ leaves the reaction owed - no outcome, so the next run's replay does the same - and the window as published as it was.
/ @param worker the worker's name
/ @param w the window
/ @param batch the batch as the write folded it
/ @return ()
/ @private
.qetl.job.bounded.announce:{[worker;w;batch]
    cfg:.qetl.job.bounded.def worker;
    @[{[worker;cfg;w;batch;unused] .qetl.reaction.notify_published_for[cfg`dataset;cfg`partition;(.qetl.job.bounded.spec worker)`source_version;w`range_from;w`range_to;
          .qetl.job.bounded.reaction_rows[worker;w;batch];.qetl.io.for_cfg cfg]}[worker;cfg;w;batch];::;
      {[worker;w;e] .qetl.log.ch.err[`lifecycle;"reactions to this window not queued";(enlist[`worker]!enlist worker),`range_from`range_to`error!(w`range_from;w`range_to;e)]}[worker;w]];
    ()}

/ Private: announce one covered window's publication again, from a fresh
/ fetch. The rows are read again, so they pass the gates a published window
/ passes - every stage before publish: fetch, readiness, transform and the
/ quality check (#2399). A window that fails any of them is logged and left
/ owed, for the next run: a reaction must not rebuild its output from rows a
/ run would refuse to publish.
/ @return 1 when announced, else 0
/ @private
.qetl.job.bounded.replay_window:{[worker;w]
    cfg:.qetl.job.bounded.def worker;
    s:.qetl.job.bounded.stages_before_publish[worker;cfg;w];
    if[`failed in key s;
        f:s`failed;
        .qetl.log.ch.err[`coverage;"could not re-run a window's stages to re-fire its reactions - ",f`message;
            (enlist[`worker]!enlist worker),(`range_from`range_to!(w`range_from;w`range_to)),f`fields];
        :0];
    / the rows the write kept, as the first announcement carried them (#2879), not the transform's unfolded output: a corrected
    / key would count twice (#3537 ETL-3); what the target holds is read in announce
    .qetl.job.bounded.announce[worker;w;.qetl.io.kept[.qetl.io.for_cfg cfg;.qetl.job.bounded.runtime.write_strategy[worker;w];s`batch;cfg`target_key]];
    1}

\d .
