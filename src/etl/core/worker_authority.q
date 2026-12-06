/ worker_authority.q - which layer owns a concern, q or Airflow (.qetl.job.bounded.runtime).
/ Split from worker_runtime.q to keep that file under its line cap; same namespace,
/ loaded straight after it. Data only: it calls nothing, so it is in no dependency cycle.

\d .

/ ------------------------------------------------------------- AUTHORITY

/ The authority split, written down as data so a diagnostic can cite it and a test
/ can assert nobody quietly moved a concern across the line.
.qetl.job.bounded.runtime.q_owned:`startup`source_reads`query_failures`checkpoints`run_counts`window_counts`coverage_events
.qetl.job.bounded.runtime.airflow_owned:`task_ordering`scheduling`retries`timeouts`concurrency`alert_routing

/ The split assigns RETRIES to Airflow, and this file retries transport
/ errors in-process. That reads like a contradiction and is not, so state the
/ resolution plainly rather than leaving the next reader to reconcile it:
/ .
/   - in-process retry is WITHIN one task attempt, for a transient blip on a
/     connection this process already holds. Airflow cannot help there; by
/     the time a task fails and is rescheduled the cheap fix is long gone.
/   - task-level retry - "run this task again" - is Airflow's, and nothing
/     here reschedules itself, re-enqueues work, or decides how many task
/     attempts there should be.
/ .
/ The line is therefore: bounded, in-attempt, transport-only here; everything
/ about whether and when the TASK runs again is Airflow's.
.qetl.job.bounded.runtime.retry_boundary:"in-attempt transport retry is q's; task-level retry is Airflow's"

/ Which layer owns a concern, for a diagnostic that would otherwise guess.
/ @throws error if the concern belongs to neither layer
/ @eg .qetl.job.bounded.runtime.owner[`scheduling]  ->  `airflow
.qetl.job.bounded.runtime.owner:{[concern]
    $[concern in .qetl.job.bounded.runtime.q_owned; `q;
      concern in .qetl.job.bounded.runtime.airflow_owned; `airflow;
      '"owner: ",string[concern]," is not an assigned concern - the authority split is a fixed list, so an unlisted concern means the split needs amending, not guessing"]}

\d .
