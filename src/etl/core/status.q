/ status.q - the process-status file a worker writes and an orchestrator
/ reads (.qetl.status).
/ .
/ One file per worker instance, airflow_status_<instance_id>.txt in
/ status_dir, one JSON object per file: the state, the run specification,
/ the progress counters and the error. Written by write_status, guarded by
/ the transition table below so an illegal state change is refused rather
/ than recorded.
/ .
/ THIS FORMAT IS A CROSS-REPOSITORY CONTRACT. Three other programs read these
/ files without going through q:
/ .
/   python/uqf_airflow_provider   status_reader.py, and the sensor built on
/                                 it - what Airflow polls to decide whether a
/                                 backfill task succeeded, idled or failed
/   python/uqf_frontend           status.py - the Control view's worker list
/   python/uqs                    stack/backfill_wait.py - `uqs job backfill --wait`
/ .
/ None of them can start q, so the state sets (status_states, terminal_states
/ and the ones .qetl.job.bounded.exit_code exits 0 for) and the file name
/ (file_prefix, file_suffix) reach them generated, by
/ scripts/generate/export_q_facts.q, into uqs.generated.q_facts and
/ uqf_airflow_provider.q_facts - which the q-facts hook regenerates and
/ checks (#1362). Renaming a key is still a change to every reader.
/ .
/ The status directory is also where bounded workers keep their locks and
/ checkpoints and continuous workers their cursors (.qetl.job.bounded.state.lock_dir, .qetl.job.continuous.cursor_path),
/ so status_dir is the one spelling of "this deployment's runtime state".
/ .
/ WHY THIS IS ITS OWN FILE (#229). These functions lived in
/ scripts/processes/torq_pipeline.q, the TorQ adapter, and they have nothing to do
/ with TorQ - env vars, .j.j, mkdir and mv. Worse, backfill_state.q in src/
/ called them, which put src/ downstream of scripts/ and is why lock_dir was
/ wrapped in a try-with-fallback: the author knew .qtorq might not be
/ loaded. Here, under src/etl/core/, the dependency points the right way and
/ the guard is gone. Same convention as materialisation.q, run.q and heartbeat.q:
/ one file per persisted artefact that something outside this process reads.

\d .

/ The lifecycle states a worker may report. Four of them are terminal, and
/ the distinction between the first two is the important one - "nothing
/ to do" must not look like "failed", or an orchestrator retries a
/ successful no-op forever.
/   starting  - initialising, not yet acquired work
/   running   - processing a window
/   idle      - ran, found no work, nothing wrong (terminal for this run)
/   completed - ran, did work, finished the window (terminal)
/   failed    - error set, see the error field (terminal)
/   stopped   - an operator asked for a stop (a stop file, bounded_stop.q) and the run
/               stopped between two windows: what it finished is kept, the rest is
/               for a re-run (terminal, and not success: it exits non-zero)
.qetl.status.status_states:`starting`running`idle`completed`failed`stopped

/ Which states may legally follow which.
/ .
/ What matters is "the legal status values AND which transitions are
/ forbidden". The values were already here and validated; the transitions
/ were not, so every illegal one wrote cleanly. The dangerous case is
/ specific and silent:
/ .
/   completed -> running, or failed -> completed
/ .
/ Either RESURRECTS a terminal run. A reader polling this file sees the new
/ state and nothing else - the previous one is gone, because the file is
/ overwritten per instance - so a failure that was correctly recorded
/ vanishes and the run reports as healthy. Nothing errors; the history is
/ simply no longer there to contradict it.
/ .
/ Two transitions out of a terminal state are legal, and the second was
/ missing from the first version of this rule - found by running it against
/ the real worker path rather than only in isolation:
/ .
/   -> starting  a worker beginning a genuinely new run.
/   -> failed    a failure, which must ALWAYS be recordable.
/ .
/ That second one matters more than it looks. A failed status is the shell's
/ error path, so refusing `failed -> failed` made a second consecutive
/ failure THROW INSIDE THE ERROR HANDLER - masking the original error with a
/ complaint about state transitions. A rule that exists to stop a failure
/ being hidden must not itself hide one.
/ .
/ It is also safe by the rule's own logic: replacing one terminal state with
/ `failed` is strictly LESS optimistic, so it cannot manufacture the false
/ health the rule guards against. What is forbidden is claiming progress
/ (`running`) or success (`completed`/`idle`) after finishing.
/ .
/ So the rule reads: you may always begin again, and you may always report a
/ failure; you may never claim progress or success without declaring a new
/ start.
/ .
/ running -> running is legal and normal: it is the next window.
.qetl.status.legal_transitions:(!). flip (
    (`starting;  `running`idle`completed`failed`stopped);
    (`running;   `running`idle`completed`failed`stopped);
    / terminal states: begin again, or report a failure
    (`idle;      `starting`failed);
    (`completed; `starting`failed);
    (`failed;    `starting`failed);
    (`stopped;   `starting`failed))

/ The states that end a run: those legal_transitions lets go only to
/ `starting (begin again) or `failed - `idle`completed`failed. A reader
/ waiting on a worker stops at one of these.
.qetl.status.terminal_states:.qetl.status.status_states where {all x in `starting`failed} each .qetl.status.legal_transitions .qetl.status.status_states

/ Validate a transition, or throw naming what it would have hidden.
/ .
/ `from` of `unreadable (a status file holding no state), or a state this
/ version does not know, permits only `starting and `failed, as those are
/ legal from any state.
/ `from` of `` ` `` (no previous status) permits any state: a first write has
/ nothing to contradict, and a worker whose init failed before it could write
/ `starting` should still be able to record `failed`. Being strict at entry
/ would trade a real diagnostic for a rule with nothing to protect.
/ @throws error when the transition is forbidden
/ @eg .qetl.status.require_transition[`completed;`running]  -> throws
/ `from_state`, not `from`: `from` is a qSQL keyword, and a lambda that takes
/ it cannot run `select ... from ...` in its own body - `{[from] select x from
/ t where x>from}` throws a bare 'type. Nothing here runs qSQL today, so this
/ was latent rather than broken; the linter's QF001 found it.
.qetl.status.require_transition:{[from_state;to]
    if[null from_state; :1b];
    / an unreadable file may hide any state, a failure among them: only the
    / moves legal from every state - begin again, report a failure - are safe
    / so may a state this version does not know (a newer release's, a hand edit): refusing
    / every write there left the worker unable to start or to record its failure (#3389)
    if[(`unreadable~from_state) or not from_state in key .qetl.status.legal_transitions;
        if[to in `starting`failed; :1b];
        '"require_transition: the previous status is ",$[`unreadable~from_state; "unreadable"; "unknown (",string[from_state],")"],
         ", so ",string[to]," could hide a recorded failure. Write `starting for a new run, or `failed"];
    allowed:.qetl.status.legal_transitions from_state;
    if[not to in allowed;
        '"require_transition: ",string[from_state]," -> ",string[to]," is forbidden",
         $[from_state in .qetl.status.terminal_states;
            / Consequence FIRST: q truncates a thrown string at 255 bytes,
            / so anything after that is silently lost - and what gets lost
            / is the part that explains the failure. This message was 254
            / bytes and "read as healthy" was cut off mid-phrase.
            " - a recorded failure would silently read as healthy. Write `starting for a new run, or `failed to report a failure";
            " - legal next states are ",", " sv string allowed]];
    1b}

/ The state recorded in an instance's existing status file, or ` if there is
/ none. Exists so write_status can validate a transition without the caller
/ having to remember what it last wrote - which it would get wrong precisely
/ when it matters, after a restart.
/ .
/ A file that is there but holds no readable state - torn, emptied, edited -
/ is `unreadable, never `: read as no previous state, a recorded failure
/ could be followed by `running (#3196).
/ @param instance_id the instance
/ @return its recorded state, ` when there is no file, `unreadable when the file holds none
/ @eg null .qetl.status.previous_state `no_such_instance_eg  ->  1b
.qetl.status.previous_state:{[instance_id]
    p:hsym `$.qetl.status.file_path[instance_id];
    if[()~key p; :`];
    raw:@[{first read0 x};p;{[e] ""}];
    saved:@[{.j.k x};raw;{[e] ()}];
    st:$[99h=type saved; $[`state in key saved; saved`state; ()]; ()];
    $[(10h=type st) and 0<count st; `$st; `unreadable]}

/ An instance's status file is <file_prefix><instance_id><file_suffix> in
/ status_dir. The instance id is in the name so two instances of one worker
/ do not overwrite each other.
.qetl.status.file_prefix:"airflow_status_"
.qetl.status.file_suffix:".txt"

/ The keys of every status file, in the order write_status writes them. Named
/ here rather than inside write_status so the readers take them from q: the
/ q-facts generator exports them as STATUS_FIELDS (#1795).
/ pid and host say WHICH process wrote it: a reader on the same host whose
/ pid is gone knows a `running file is abandoned rather than slow - the
/ heartbeat dies with the process, and nothing else would ever say so.
/ pid_space is the writer's boot id and pid namespace (.qetl.job.bounded.state.pid_space),
/ "" where there is no /proc: two containers sharing a hostname and this directory
/ number their pids apart, and a pid read in the wrong one proves nothing (#2986, #3194).
/ proc_start is which process the pid was (.qetl.job.bounded.state.proc_start): a pid given to another since
/ is told by it, never by the clock, which can be stepped.
/ run_id is the .qetl.run execution, "" before it opens and on a rehearsal.
/ mode is the run's .qetl.job.bounded.runtime.mode - `run` or `dry_run` - so a reader
/ waiting for a run does not take a rehearsal's `completed` for it; "" when the writer
/ has none to give (not a bounded run, or a mode config refuses) (#3194).
/ rows_fetched: the rows the source returned over the run's completed windows, before any transform -
/ with rows_published, what tells an empty run (0 fetched) from a deduplicating one (#3129).
/ reactions_owed: what a derived dataset is still waiting for - a run that
/ leaves any is `partial, so `failed here, and this says why (#632).
/ clipped_to: where the plan cut the range short because the source is not complete
/ after it (.qetl.job.bounded.plan), "" when it did not. A run that ends `idle or
/ `completed with it set left [clipped_to;range_to) uncovered, so a reader waiting
/ for the range must not take that outcome for the range's (#3317).
/ deadline: when the run's max_duration passes - its start plus the limit - "" when it has none
/ (bounded_stop.q, #3601). A reader that finds the state still `running after it reports the run past its
/ deadline: the run is stuck inside a window, where the limit is never looked at. Nothing kills it.
.qetl.status.fields:`worker`instance_id`state`source_version`range_from`range_to,
    `cursor`rows_published`rows_fetched`windows_completed`reactions_owed`error`updated_at,
    `pid`host`pid_space`proc_start`run_id`mode`clipped_to`deadline

/ The path of an instance's status file.
/ @param instance_id the process instance, e.g. `crypto_markout1
/ @return the path, as a string
/ @eg .qetl.status.file_path[`crypto_markout1] like "*/airflow_status_crypto_markout1.txt"  ->  1b
.qetl.status.file_path:{[instance_id] (.qetl.status.status_dir[]),"/",.qetl.status.file_prefix,string[instance_id],.qetl.status.file_suffix}

/ Where status files go. Overridden by UQF_STATUS_DIR so the demo and a real
/ deployment can differ without a code change; defaults under TORQDATA
/ alongside the other generated state. With neither set it refuses: the
/ old fallback was "/status", the filesystem root (#2653).
/ @return the directory, as a string
/ @throws "status_dir: set UQF_STATUS_DIR (or TORQDATA)..." when neither is set
/ @eg 0<count .qetl.status.status_dir[]  ->  1b
.qetl.status.status_dir:{[]
    d:getenv`UQF_STATUS_DIR;
    if[0<count d; :d];
    t:getenv`TORQDATA;
    if[0=count t; '"status_dir: set UQF_STATUS_DIR (or TORQDATA) - neither is set, and the status files would go to the filesystem root"];
    t,"/status"}

/ Publish one worker's status as a JSON object, for a reader outside q.
/ .
/ This is the q side of the frontend's backfill view. The format is defined
/ HERE rather than inferred, because this tree has no Airflow provider to be
/ compatible with - the pipeline layer is developed in this repository.
/ .
/ What belongs in this file is exactly what the authority split says q owns: process
/ startup, source reads, query failures, checkpoints, run and window counts,
/ and coverage events. It deliberately carries NO retry count, task ordering,
/ timeout or concurrency state - those are Airflow's facts, and a reader that
/ wants them must ask Airflow. Mixing the two is what the split forbids.
/ .
/ Written atomically: serialise, write to a temp path, then rename over the
/ target. A reader polling the directory (the frontend polls) would
/ otherwise be able to read a half-written file and see a truncated JSON
/ object as a parse error.
/ @param worker the worker's name, e.g. `markout_backfill
/ @param instance_id the process instance, e.g. `crypto_markout1 - names the file,
/   so two instances of one worker do not overwrite each other
/ @param state one of status_states
/ @param spec dict with `source_version`range_from`range_to - the run
/   specification. range is half-open [range_from;range_to), and
/   source_version is mandatory (coverage under one source release
/   says nothing about another)
/ @param progress dict with `cursor`rows_published`windows_completed, and
/   optionally `reactions_owed - 0 when absent, as on a failure path that
/   never got as far as counting them - and `clipped_to and `deadline, 0Np when absent; `run_id and
/   `updated_at when the record is not of this moment's run: a terminal state written after its ledger
/   row closed names that row, and a dead run's failure is stamped when it was last heard of
/ @param err an error string, or "" when there is none
/ @return the path written
/ @throws error if state is unknown, if the range is empty or reversed, if
/   source_version is missing, or if a failed state carries no error
/ @eg .qetl.status.write_status[`markout_backfill;`crypto_markout1;`completed;
/       `source_version`range_from`range_to!(`v1;2026.09.13D00:00;2026.09.14D00:00);
/       `cursor`rows_published`windows_completed!(2026.09.14D00:00;1234;1);
/       ""]
.qetl.status.write_status:{[worker;instance_id;state;spec;progress;err]
    if[not state in .qetl.status.status_states;
        '"write_status: unknown state ",string[state]," - expected one of ",", " sv string .qetl.status.status_states];
    req:`source_version`range_from`range_to;
    missing:req where not req in key spec;
    if[count missing; '"write_status: spec is missing ",", " sv string missing];
    if[null spec`source_version; '"write_status: source_version must be set"];
    / Half-open and forward-going. Rejecting here means a bad range
    / can never reach the file, rather than being caught by the reader.
    if[not spec[`range_to]>spec`range_from;
        '"write_status: range must be non-empty and forward-going, got [",
         string[spec`range_from],"; ",string[spec`range_to],")"];
    if[(state=`failed) and 0=count err;
        '"write_status: a failed state must carry an error string"];
    / Refuse a transition that would resurrect a terminal run. Checked
    / HERE rather than left to the caller, because the caller gets it wrong
    / exactly when it matters - after a restart, when it no longer remembers
    / what it last wrote.
    .qetl.status.require_transition[.qetl.status.previous_state[instance_id];state];
    dir:.qetl.status.status_dir[];
    .qetl.job.bounded.state.ensure_dir dir;
    / Kept on purpose (#3568): run.q holds the run ledger and loads after this file, so loading it here would
    / only pull the ledger into every status-only loader; no run is the honest answer there.
    run:$[`run_id in key progress; progress`run_id; @[{.qetl.run.current[]};::;{0Ng}]];
    / one value per .qetl.status.fields, in its order
    values_:(worker;instance_id;state;spec`source_version;
             spec`range_from;spec`range_to;
             progress`cursor;progress`rows_published;$[`rows_fetched in key progress; progress`rows_fetched; 0];progress`windows_completed;
             $[`reactions_owed in key progress; progress`reactions_owed; 0];
             err;$[`updated_at in key progress; progress`updated_at; .z.p];.z.i;string .z.h;.qetl.job.bounded.state.pid_space;.qetl.job.bounded.state.proc_start .z.i;$[null run; ""; string run];
             @[{string .qetl.job.bounded.runtime.mode[]};::;{[e] ""}];
             $[`clipped_to in key progress; progress`clipped_to; 0Np];$[`deadline in key progress; progress`deadline; 0Np]);
    target:.qetl.status.file_path[instance_id];
    tmp:target,".tmp";
    (hsym `$tmp) 0: enlist .j.j .qetl.status.fields!values_;
    / atomic on the same filesystem, so a polling reader sees the old file or
    / the new one, never a partial write
    system"mv ",.qetl.job.bounded.state.shell_word[tmp]," ",.qetl.job.bounded.state.shell_word target;
    target}

\d .
