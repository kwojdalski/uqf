/ backfill_checkpoint.q - a bounded worker's private checkpoint (.qetl.job.bounded.state): how far one run has got, kept in a
/ durable state file of backfill_state.q's, beside which it is loaded.

\d .

/ -------------------------------------------------------- CHECKPOINT

/ Where a worker's private state file lives. PRIVATE is the operative word
/: one worker's checkpoint is never evidence that a dataset is
/ complete, and no other worker may read it. Cross-process completeness has
/ exactly one channel, the append-only etl_coverage ledger, and
/ conflating the two is how a dataset gets declared complete because some
/ unrelated worker happened to get far enough.
.qetl.job.bounded.state.checkpoint_path:{[worker] (.qetl.job.bounded.state.lock_dir[]),"/",string[worker],".checkpoint"}

/ Save a cursor together with the FULL run specification that produced it
/.
/ .
/ The specification is stored, not just the cursor, because a cursor is only
/ meaningful relative to the run that produced it. A cursor from a [Sep 1;
/ Sep 5) run at source_version v1 says nothing about a [Sep 1; Sep 30) run
/ at v2, and resuming from it would skip most of the second run's range
/ while reporting progress.
/ The cursor never loses ground within one run (#3197): a window refilled behind
/ it - a gap coverage planned - does not make the run less far on. A run stamped
/ newest_first (window_order.q, #3456) goes back, so its furthest is its earliest.
/ @param worker the worker's name
/ @param spec the run specification - source_version, range_from, range_to, and window_order when stamped
/ @param cursor how far the run has got: the EXCLUSIVE END of the furthest completed
/   window, range_to of [from;to) - not the last event seen (#2055). A row timed
/   exactly at the cursor is the next window's. Newest first, that window's range_from
/ @return the path written
.qetl.job.bounded.state.save_checkpoint:{[worker;spec;cursor]
    .qetl.job.bounded.state.ensure_dir .qetl.job.bounded.state.lock_dir[];
    path:.qetl.job.bounded.state.checkpoint_path[worker];
    saved:$[()~key hsym `$path; ()!(); @[.qetl.job.bounded.state.read_json_dict;path;{[e] ()!()}]];
    if[$[0=count saved; 0b; .qetl.job.bounded.state.same_run[saved;spec]]; cursor:{[back;a;b] $[back; a&b; a|b]}[`window_order in key spec;cursor;cursor^"P"$saved`cursor]];
    payload:`source_version`range_from`range_to`cursor`saved_at!
            (spec`source_version;spec`range_from;spec`range_to;cursor;.z.p);
    if[`window_order in key spec; payload,:enlist[`window_order]!enlist spec`window_order];
    .qetl.job.bounded.state.durable_lines[path;enlist .j.j payload];
    .[{.qetl.log.ch.dbg[`coverage;y;(enlist[`worker]!enlist x),z]};(worker;"checkpoint saved";enlist[`cursor]!enlist cursor);::];
    path}

/ Load a cursor, but only if it belongs to THIS run specification.
/ .
/ Returns the saved cursor when the specification matches, and a null
/ timestamp when there is no checkpoint or the specification differs -
/ "discard saved state when the current specification differs", which is the
/ requirement's own wording. Discarding is the safe direction: re-running a
/ window that was already done is idempotent under the retry-safe
/ publication, whereas resuming from a foreign cursor silently skips data.
/ @param worker the worker's name
/ @param spec the CURRENT run specification
/ @return the cursor the run has reached, or 0Np when there is none for this run
.qetl.job.bounded.state.load_checkpoint:{[worker;spec]
    path:.qetl.job.bounded.state.checkpoint_path[worker];
    if[()~key hsym `$path;
        .[{.qetl.log.ch.dbg[`coverage;y;(enlist[`worker]!enlist x),z]};(worker;"no checkpoint - no progress to report yet";enlist[`path]!enlist path);::];
        :0Np];
    / An unreadable checkpoint is NOT "no checkpoint". It falls back to the
    / previous generation - an earlier cursor of the same run, so a window is
    / redone rather than skipped - and is refused when that fails too, naming
    / how to start over, rather than quietly restarting from the beginning.
    saved:@[.qetl.job.bounded.state.durable_read["load_checkpoint";path;];.qetl.job.bounded.state.read_json_dict;
        / the remedy first: a refusal over 254 bytes is cut, and both paths come before it (#3404)
        {[w;e] .qetl.job.bounded.state.refuse "load_checkpoint: `uqs job checkpoint remove ",string[w],"` starts the run over - ",$[e like "load_checkpoint: *"; 17_e; e]}[worker]];
    / At INFO, saying only what is true (#3197): the plan never reads the checkpoint
    / (coverage decides, #1648), so the cursor is progress reported, not a start.
    if[not .qetl.job.bounded.state.same_run[saved;spec];
        .[{.qetl.log.ch.info[`coverage;y;(enlist[`worker]!enlist x),z]};(worker;"checkpoint is for another run - its cursor is not reported, and coverage plans the windows";
            `saved_version`saved_from`saved_to!(saved`source_version;saved`range_from;saved`range_to));::];
        :0Np];
    cursor:"P"$saved`cursor;
    .[{.qetl.log.ch.info[`coverage;y;(enlist[`worker]!enlist x),z]};(worker;"checkpoint found - progress reported from its cursor, and coverage plans the windows";enlist[`cursor]!enlist cursor);::];
    cursor}

/ The cursor a run REPORTS, for a caller that never plans from it - a run and
/ its plan, where coverage decides the windows (#1648, #3197). load_checkpoint
/ refuses an unreadable checkpoint; that refusal aborted the whole run and the
/ plan over a progress hint (#3389), so here it is a warning and a null cursor.
/ @param worker the worker's name
/ @param spec the CURRENT run specification
/ @return load_checkpoint's cursor, or 0Np when it has none or cannot read one
/ @eg .qetl.job.bounded.state.checkpoint_hint[`nonexistent_eg;`source_version`range_from`range_to!(`v1;0Np;0Np)]  ->  0Np
.qetl.job.bounded.state.checkpoint_hint:{[worker;spec]
    @[.qetl.job.bounded.state.load_checkpoint[worker;];spec;{[w;e]
        .[{.qetl.log.ch.warn[`coverage;y;(enlist[`worker]!enlist x),z]};(w;"checkpoint unreadable - no progress reported, and coverage plans the windows";
            enlist[`error]!enlist e);::];
        0Np}[worker]]}

/ Private: is a parsed checkpoint for this run - version and both ends equal, compared PARSED (.j.j writes ISO
/ timestamps, so strings never match), since a narrowed or widened range is another run? So is one in the other order.
/ @private
.qetl.job.bounded.state.same_run:{[saved;spec] ((`window_order in key saved)=`window_order in key spec) and all ((`$saved`source_version;"P"$saved`range_from;"P"$saved`range_to)~'spec`source_version`range_from`range_to)}

/ Remove a worker's checkpoint, for a deliberate restart from the beginning.
.qetl.job.bounded.state.clear_checkpoint:{[worker] .qetl.job.bounded.state.durable_remove .qetl.job.bounded.state.checkpoint_path worker}

/ Clear a worker's checkpoint from outside it - under the worker's own lock.
/ .
/ A run that starts between "nobody holds the lock" and the delete would load
/ the old cursor and rewrite it, so the clear would silently not have happened.
/ Taking the lock the run takes closes that: either this call holds it, and a
/ run that starts meanwhile is refused, or a run holds it and this call refuses.
/ A stale lock is broken and retaken by acquire_lock exactly as a run's start
/ would. With `dry`, nothing is acquired or deleted: the same answer, and a
/ live lock is only looked at.
/ @param worker the worker's name
/ @param dry 1b to report what would happen and change nothing
/ @return a dictionary: status (`cleared`, `none` when there was nothing to clear,
/         `would_clear`, or `held` when a live lock refused it), path (the
/         checkpoint), lock (the lock directory) and holder (a phrase naming
/         who holds a live lock, empty otherwise)
/ @throws the clear's own error, after the lock has been released
/ @eg .qetl.job.bounded.state.clear_checkpoint_locked[`demo_deals_backfill;0b]
.qetl.job.bounded.state.clear_checkpoint_locked:{[worker;dry]
    path:.qetl.job.bounded.state.checkpoint_path worker;
    lock:.qetl.job.bounded.state.lock_path worker;
    has:not ()~key hsym `$path;
    mk:{[st;path;lock;holder] `status`path`lock`holder!(st;`$path;`$lock;`$holder)};
    if[dry;
        live:.qetl.job.bounded.state.lock_held[worker] & not .qetl.job.bounded.state.lock_is_stale lock;
        if[live; :mk[`held;path;lock;.qetl.job.bounded.state.owner_desc lock]];
        :mk[$[has;`would_clear;`none];path;lock;""]];
    got:@[{.qetl.job.bounded.state.acquire_lock x; ""};worker;{[e] $[count e; e; "failed"]}];
    if[count got; $[got like "acquire_lock: *"; :mk[`held;path;lock;.qetl.job.bounded.state.owner_desc lock]; 'got]];
    err:@[{.qetl.job.bounded.state.clear_checkpoint x; ""};worker;{[e] e}];
    .qetl.job.bounded.state.release_lock worker;
    if[count err; 'err];
    mk[$[has;`cleared;`none];path;lock;""]}

\d .
