/ bounded_empty.q - an empty run is a success that says so (.qetl.job.bounded.empty, #3129).
/ .
/ A run whose every completed window fetched 0 rows reported `completed` and nothing else, so a range
/ the source holds nothing for - a wrong version, a wrong range, a source not yet loaded - looked
/ the same as work done, and its windows were recorded covered. A zero-row window stays LEGITIMATE
/ (it is positive evidence the range was examined), so this warns and never fails: the run's state
/ is untouched, and the reason goes to the log and into the status file's `error`, which
/ `uqs job backfill --wait` prints.
/ .
/ Its own file because bounded_worker.q is held to its line budget (q-module-size).

\d .

/ The reason a run is empty, or nothing: logs a WARN naming it when every completed window fetched
/ no rows. A run that completed no window is not empty (it is idle or failed), and one that fetched
/ anything is not either. Only a run in mode `run records coverage, so only it says so: a dry run
/ said "coverage is recorded" too, as though a real run would now skip the range (ERRMSG3-15).
/ @param worker the worker's name
/ @param p the run's progress: windows_completed and rows_fetched
/ @param mode the run's mode, as .qetl.job.bounded.runtime.mode returns it
/ @return a list of one string - the reason - or the empty list
/ @eg .qetl.job.bounded.empty.why[`demo_deals_backfill;`windows_completed`rows_fetched!(2;0);`run]  ->  enlist "all 2 completed window(s) fetched 0 rows - the source held nothing for this range at this source_version; coverage is recorded, so check the range and the source before trusting it"
/ @eg .qetl.job.bounded.empty.why[`demo_deals_backfill;`windows_completed`rows_fetched!(2;0);`dry_run]  ->  enlist "all 2 completed window(s) fetched 0 rows - the source held nothing for this range at this source_version; nothing was recorded (mode dry_run), so check the range and the source before a real run"
/ @eg .qetl.job.bounded.empty.why[`demo_deals_backfill;`windows_completed`rows_fetched!(2;5);`run]  ->  ()
.qetl.job.bounded.empty.why:{[worker;p;mode]
    if[not (p[`windows_completed]>0) and p[`rows_fetched]=0; :()];
    msg:"all ",string[p`windows_completed]," completed window(s) fetched 0 rows - the source held nothing for this range at this source_version; ",
        $[`run~mode; "coverage is recorded, so check the range and the source before trusting it";
          "nothing was recorded (mode ",string[mode],"), so check the range and the source before a real run"];
    .qetl.log.ch.warn[`lifecycle;msg;`worker`mode!(worker;mode)];
    enlist msg}

\d .
