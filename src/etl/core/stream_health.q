/ stream_health.q - what each streaming job's batches did (.qetl.stream_health, #832).
/ .
/ A batch handler that throws is trapped by the transport - TorQ's upd
/ trap - so the process stays up, its heartbeat stays green, and it silently
/ drops every batch. The shell's guard (.qetl.job.stream.guarded) logs the
/ error and re-raises it, which put the failure in the process's own err log
/ and nowhere an operator looks. This keeps it as STATE instead:
/ .
/   in memory   per job, the batches handled, the batches that threw, and the
/               last failure - counted by guarded on every batch
/   uptime      .qetl.uptime.beat ends a session at the last beat before a
/               failed batch, so the span a job dropped becomes a gap that
/               `uqs job gaps` reports, with the twin that refills it
/   on disk     stream_health_<job>.txt in the status directory, one JSON
/               object written on each beat - what `uqs status`'s Batches
/               column reads, with no q - and, for a polling feed, the
/               pages it republished as possibly duplicated (#1651)
/ .
/ THE FILE IS READ OUTSIDE q, by python/uqs/src/uqs/stack/stream_health.py,
/ which carries its name and keys as literals: a renamed key is a change to
/ both. It is written beside the airflow_status files, by the same
/ write-then-rename, so a reader sees the old object or the new, never half.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.

\d .

/ Per job, in this process. last_error is a string, never a symbol: a
/ message carries counts and names that differ batch to batch, and every
/ symbol is interned for the life of the process (#3197).
.qetl.stream_health.batches:([job:`symbol$()] ok:`long$(); failed:`long$(); last_error:(); last_failure_at:`timestamp$())

/ What `job`'s batches have done in this process.
/ @param job the streaming job's name
/ @return dict ok, failed, last_error, last_failure_at - zeros for a job that has handled none
/ @eg .qetl.stream_health.of[`nothing_streams_this]`failed  ->  0
.qetl.stream_health.of:{[job]
    $[job in exec job from .qetl.stream_health.batches;
      .qetl.stream_health.batches job;
      `ok`failed`last_error`last_failure_at!(0;0;"";0Np)]}

/ job -> why it is GAPPED: it resubscribed after its plant rolled and so missed an end of day (torq_pipeline.q, sub_check_roll). In
/ this process only: a restart replays the missed days (catch_up) and clears it. While it stands the job's stream_health file says
/ failing, with this reason, whatever its batches do, and it publishes no carry snapshot and moves no end-of-day marker.
.qetl.stream_health.gapped:(`symbol$())!()

/ Mark a job gapped: counted as one failed batch, so its uptime session ends and `uqs job gaps` reports the span, and failing in
/ its file until the process restarts.
/ @param job the streaming job's name
/ @param reason why, a string
/ @return the job's counts
/ @eg .qetl.stream_health.gap[`eg_gap_job;"missed a roll"]`failed  ->  1
.qetl.stream_health.gap:{[job;reason]
    .qetl.stream_health.gapped[job]:enlist reason;
    / on disk too: a restart that replays nothing for this job (no carry, no restore_from) must not wipe the only standing sign of the loss
    .[{(hsym `$.qetl.stream_health.gap_path x) 0: enlist y};(job;reason);{[e] ()}];
    .qetl.stream_health.record[job;0b;reason]}

/ Where a job's gap is kept across a restart.
/ @param job the streaming job's name
/ @return the file's path, a string
/ @eg .qetl.stream_health.gap_path `eg_gap_job
.qetl.stream_health.gap_path:{[job] .qetl.status.status_dir[],"/stream_gap_",string[job],".txt"}

/ A job starts: one whose restart REPLAYS what it missed (a carry or a restore_from) is whole again, so its gap is dropped; one
/ whose restart replays nothing stays gapped, with the reason it had, until the missed days are refilled and the gap is cleared.
/ @param job the streaming job's name
/ @param recovers 1b when the restart replays the days the job missed
/ @return 1b when the job is still gapped
/ @eg .qetl.stream_health.resume_gap[`eg_gap_job;1b]
.qetl.stream_health.resume_gap:{[job;recovers]
    p:@[.qetl.stream_health.gap_path;job;{[e] ""}];
    if[(0=count p) or ()~key hsym `$p; :0b];
    if[recovers; .qetl.stream_health.clear_gap job; :0b];
    why:"still gapped - a restart replays nothing for this job: ",first read0 hsym `$p;
    .qetl.stream_health.gapped[job]:enlist why;
    .qetl.log.ch.warn[`ipc;why;enlist[`job]!enlist job];
    .qetl.stream_health.record[job;0b;why];
    1b}

/ Clear a job's gap, in memory and on disk: once the days it missed are refilled.
/ @param job the streaming job's name
/ @return the job's name
/ @eg .qetl.stream_health.clear_gap `eg_gap_job
.qetl.stream_health.clear_gap:{[job]
    .qetl.stream_health.gapped:job _ .qetl.stream_health.gapped;
    @[{hdel hsym `$.qetl.stream_health.gap_path x};job;{[e] ()}];
    job}

/ Per job, the polling pages fetched while the previous page was in doubt
/ (#1651, stream_delivery.q): republished whole as possibly duplicated, or
/ resolved by row key, and the rows each left out or sent again. last_range is a string, as last_error is: every
/ page's range differs, and a symbol would be interned per page for the life of the process (#3261).
.qetl.stream_health.doubts:([job:`symbol$()] duplicated:`long$(); duplicated_rows:`long$(); resolved:`long$(); resolved_rows:`long$(); last_range:())

/ What `job`'s in-doubt pages have come to in this process.
/ @param job the streaming job's name
/ @return dict duplicated (pages republished whole), duplicated_rows,
/   resolved (pages settled by row key), resolved_rows (rows found already
/   published and left out) and last_range (the last in-doubt page's from
/   and to cursors, as text)
/ @eg .qetl.stream_health.doubts_of[`nothing_streams_this]`duplicated  ->  0
.qetl.stream_health.doubts_of:{[job]
    $[job in exec job from .qetl.stream_health.doubts;
      .qetl.stream_health.doubts job;
      `duplicated`duplicated_rows`resolved`resolved_rows`last_range!(0;0;0;0;"")]}

/ Count one in-doubt page of `job`'s.
/ @param job the streaming job's name
/ @param resolved 1b when a row key settled it, 0b when it was republished whole
/ @param n rows left out as already published (resolved), else rows sent again
/ @param m the page's in-flight marker, carrying from and to
/ @return the job's counts after this page
.qetl.stream_health.record_doubt:{[job;resolved;n;m]
    h:.qetl.stream_health.doubts_of[job];
    f:$[resolved; `resolved`resolved_rows; `duplicated`duplicated_rows];
    h[f]+:1,n;
    h[`last_range]:(-3!m`from)," -> ",-3!m`to;
    `.qetl.stream_health.doubts upsert (enlist[`job]!enlist job),h;
    h}

/ Count one batch of `job`'s: handled, or failed with `err`.
/ @param job the streaming job's name
/ @param ok 1b when on_batch returned, 0b when it threw
/ @param err the error, a string; ignored when ok
/ @return the job's counts after this batch
.qetl.stream_health.record:{[job;ok;err]
    h:.qetl.stream_health.of[job];
    h:$[ok; @[h;`ok;+;1]; h,`failed`last_error`last_failure_at!(1+h`failed;(),err;.z.p)];
    `.qetl.stream_health.batches upsert (enlist[`job]!enlist job),h;
    h}

/ Write `job`'s file: its counts and whether a batch failed since the last
/ beat (`failing`). Called by .qetl.uptime.beat, which knows the second.
/ @param job the streaming job's name
/ @param failing 1b when a batch of the job's failed since the previous beat
/ @return the file's path
.qetl.stream_health.write:{[job;failing]
    h:.qetl.stream_health.of[job];
    g:job in key .qetl.stream_health.gapped;
    if[g; h[`failed]:1|h`failed; h[`last_error]:first .qetl.stream_health.gapped job];
    failing:failing or g;
    dup:.qetl.stream_health.doubts_of[job];
    dir:.qetl.status.status_dir[];
    .qetl.job.bounded.state.ensure_dir dir;
    payload:`job`process`pid`host`at`ok`failed`failing`last_error`last_failure_at!(
        job;.qetl.run.proc_name[];.z.i;string .z.h;.z.p;h`ok;h`failed;failing;
        h`last_error;$[null h`last_failure_at; ""; string h`last_failure_at]);
    payload,:`possibly_duplicated_pages`possibly_duplicated_rows!dup`duplicated`duplicated_rows;
    target:dir,"/stream_health_",string[job],".txt";
    tmp:target,".tmp";
    (hsym `$tmp) 0: enlist .j.j payload;
    system"mv ",.qetl.job.bounded.state.shell_word[tmp]," ",.qetl.job.bounded.state.shell_word target;
    target}

\d .
