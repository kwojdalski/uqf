/ bounded_days.q - a bounded run over specific days, not a range (.qetl.job.bounded.days, #3481).
/ .
/ `-dates D1 D2 ...` (`uqs job backfill --date D1 --date D2`) runs [D,D+1) for each day D given, in ONE process
/ under ONE worker lock - and plans no day between them. The run's range is still a range, the one the days
/ span: from the first day's midnight to the last day's end, so the lock, the checkpoint, the run ledger and the
/ status file see what they always saw. What differs is the plan: coverage is asked day by day
/ (`remaining`), never across the whole span, so a day nobody named is never a gap.
/ .
/ COVERAGE IS UNCHANGED. A day already covered at this source_version plans nothing and is NAMED (the log, and
/ the status error of a run that planned nothing): to redo one, pass a new source_version. Days run in the
/ run's window order (window_order.q), across days as within one, because the plan is the same windows arranged.
/ .
/ A FAILURE STOPS THE RUN. Unlike a range, where a failed window is counted and the run goes on, a run over
/ named days halts after the first failed window (`halt`) and says which days are done and which are not
/ (`why`): the days after it were not attempted, so they stay uncovered, and the same command finishes them.
/ .
/ Pure helpers, and one per-process register (`chosen`, set by `use`): nothing here reads a worker or a source,
/ so the worker is passed in and this sits beside bounded_flags.q, which calls it.

\d .

/ worker -> the days its run was given (dates, ascending, each once). Absent: the run is a plain range.
.qetl.job.bounded.days.chosen:(`symbol$())!()

/ worker -> what its last plan found: the days it planned and the days already covered, ascending.
.qetl.job.bounded.days.seen:(`symbol$())!()

/ The days `-dates` names: each a year-first date alone, each counted once, ascending.
/ @param opts the parsed command line, as .Q.opt returns it
/ @return the dates, ascending and distinct
/ @throws error for -dates with no value, with -from, -to or both, or a word that is not a date alone
/ @eg .qetl.job.bounded.days.parse .Q.opt ("-dates";"2026.11.04";"2026.10.19";"2026.11.04")  ->  2026.10.19 2026.11.04
.qetl.job.bounded.days.parse:{[opts]
    if[any `from`to in key opts; '"backfill: -dates names the days to run - it cannot be given with -from or -to"];
    w:opts`dates;
    if[0=count w; '"backfill: -dates is given with no value - name the days, e.g. -dates 2026.10.19 2026.11.04"];
    m:.qetl.coerce.to_date_as_midnight each w;
    if[count bad:w where null m; '"backfill: -dates takes dates alone (2026.10.19 or 2026-10-19), not: ",(" " sv bad)];
    asc distinct `date$m}

/ The options with -from and -to filled in from -dates: the range the days span, [first day; last day + 1).
/ Options without -dates come back unchanged, so the one parser (spec_from_flags) serves both kinds of run.
/ @param opts the parsed command line, as .Q.opt returns it
/ @param start_of a function from a date to the instant the plant's day begins (.qetl.io.plant_day_start); passed in so this module reads no IO
/ @return opts, with from and to as q timestamp text when -dates was given
/ @throws error as parse does
/ @eg (.qetl.job.bounded.days.with_range[.Q.opt ("-dates";"2026.10.19";"2026.10.21");{`timestamp$x}])`to  ->  enlist "2026.10.22D00:00:00.000000000"
.qetl.job.bounded.days.with_range:{[opts;start_of]
    if[not `dates in key opts; :opts];
    d:.qetl.job.bounded.days.parse opts;
    opts,`from`to!(enlist string start_of first d;enlist string start_of 1+last d)}

/ Register the days a run was given, for this worker; clear them when it was given none, so a run after one
/ in the same process is a plain range again.
/ @param worker the worker's name
/ @param opts the parsed command line, as .Q.opt returns it
/ @return the days, or an empty list for a plain range
/ @throws error as parse does
/ @eg .qetl.job.bounded.days.use[`demo_deals_backfill;()!()]  ->  `date$()
.qetl.job.bounded.days.use:{[worker;opts]
    d:$[`dates in key opts; .qetl.job.bounded.days.parse opts; `date$()];
    `.qetl.job.bounded.days.seen set worker _ .qetl.job.bounded.days.seen;
    `.qetl.job.bounded.days.chosen set worker _ .qetl.job.bounded.days.chosen;
    if[count d; @[`.qetl.job.bounded.days.chosen;worker;:;enlist d]];
    d}

/ Was this worker's run given days?
/ @param worker the worker's name
/ @return 1b when it was
/ @eg .qetl.job.bounded.days.given `demo_deals_backfill  ->  0b
.qetl.job.bounded.days.given:{[worker] worker in key .qetl.job.bounded.days.chosen}

/ The days as a sentence's words: 2026.10.19 2026.11.04.
/ @private
.qetl.job.bounded.days.words:{[days] " " sv string days}

/ The gaps in the days a run was given, in place of the gaps in its whole range: coverage asked day by day, each
/ day cut to the range (the run's `to` may be earlier than the last day's end, where its source is not complete).
/ A worker given no days gets gaps_of over the whole range, unchanged.
/ @param worker the worker's name
/ @param gaps_of the gaps in a range: a function of range_from and range_to, the plan's own (runtime.remaining with the dataset, partition, version and as_of already given). Passed in so this module reads no worker and no ledger
/ @param start_of a function from a date to the instant the plant's day begins, as with_range takes
/ @param from_ts the run's range start
/ @param to_ts the end of what may be planned, exclusive
/ @return a table of range_from and range_to: the uncovered pieces of the named days
/ @eg .qetl.job.bounded.days.remaining[`no_such_worker;{[l;h] ([] range_from:enlist l; range_to:enlist h)};{`timestamp$x};2026.09.13D00:00;2026.09.14D00:00]  ->  one gap
.qetl.job.bounded.days.remaining:{[worker;gaps_of;start_of;from_ts;to_ts]
    if[not .qetl.job.bounded.days.given worker; :gaps_of[from_ts;to_ts]];
    days:first .qetl.job.bounded.days.chosen worker;
    lo:from_ts|start_of each days;
    hi:to_ts&start_of each 1+days;
    live:where lo<hi;
    gaps:gaps_of'[lo live;hi live];
    covered:days[live] where 0=count each gaps;
    @[`.qetl.job.bounded.days.seen;worker;:;enlist `planned`covered`days`starts!(days except covered;covered;days live;lo live)];
    if[count covered; .qetl.log.ch.info[`coverage;"days already covered at this source_version - skipped";
        (enlist[`worker]!enlist worker),enlist[`days]!enlist .qetl.job.bounded.days.words covered]];
    $[count live; raze gaps; ([] range_from:`timestamp$(); range_to:`timestamp$())]}

/ Should a run over named days stop now? Yes when a window has failed: the days after it are not attempted.
/ @param worker the worker's name
/ @param progress the run's progress counters
/ @return 1b to stop after the window just done
/ @eg .qetl.job.bounded.days.halt[`no_such_worker;(enlist `windows_failed)!enlist 1]  ->  0b
.qetl.job.bounded.days.halt:{[worker;progress]
    h:(.qetl.job.bounded.days.given worker) and 0<progress`windows_failed;
    if[h; .qetl.log.ch.err[`lifecycle;"a day failed - the run stops here, and the days after it are not attempted";
        (enlist[`worker]!enlist worker),enlist[`windows_failed]!enlist progress`windows_failed]];
    h}

/ What a run over named days says about each day, for the run's status error: which days it completed, which it
/ did not, and which were already covered. Empty for a plain range.
/ Windows run in order and a failure stops the run, so the first `windows_completed` windows are the done ones.
/ @param worker the worker's name
/ @param windows the planned windows, in the order the run did them
/ @param progress the run's progress counters
/ @return a list of strings, empty when the run was a plain range
/ @eg .qetl.job.bounded.days.why[`no_such_worker;0#([] range_from:`timestamp$(); range_to:`timestamp$());(enlist `windows_completed)!enlist 0]  ->  ()
.qetl.job.bounded.days.why:{[worker;windows;progress]
    if[not .qetl.job.bounded.days.given worker; :()];
    s:$[worker in key .qetl.job.bounded.days.seen; first .qetl.job.bounded.days.seen worker; `planned`covered`days!(`date$();`date$();`date$())];
    / each window's day: the last planned day that began at or before it
    d:$[count s`days; s[`days] (s`starts) bin windows`range_from; `date$windows`range_from];
    n:progress`windows_completed;
    done:(d where (til count d)<n) except d where (til count d)>=n;
    out:enlist "days completed: ",$[count done; .qetl.job.bounded.days.words done; "none"];
    left:s[`planned] except done;
    if[count left; out,:enlist "days not completed: ",.qetl.job.bounded.days.words[left]," - the same command finishes them"];
    if[count s`covered; out,:enlist "days already covered: ",.qetl.job.bounded.days.words s`covered];
    out}

/ The status note of a run over named days that planned nothing: the days already covered, and any the plan's end clipped away.
/ @param worker the worker's name
/ @return the sentences, or "" for a plain range
/ @eg .qetl.job.bounded.days.idle_note `no_such_worker  ->  ""
.qetl.job.bounded.days.idle_note:{[worker]
    if[not .qetl.job.bounded.days.given worker; :""];
    s:$[worker in key .qetl.job.bounded.days.seen; first .qetl.job.bounded.days.seen worker; `planned`covered!(first .qetl.job.bounded.days.chosen worker;`date$())];
    out:();
    if[count s`covered; out,:enlist "days already covered: ",.qetl.job.bounded.days.words s`covered];
    if[count s`planned; out,:enlist "days not completed: ",.qetl.job.bounded.days.words[s`planned]," - the same command finishes them"];
    "; " sv out}

/ The run fact naming the days a run was given, for etl_run_meta: what a re-run command replays as --date.
/ @param worker the worker's name
/ @return dict of dates to the days' text, empty for a plain range
/ @eg .qetl.job.bounded.days.run_facts `no_such_worker  ->  ()!()
.qetl.job.bounded.days.run_facts:{[worker]
    $[.qetl.job.bounded.days.given worker; enlist[`dates]!enlist .qetl.job.bounded.days.words first .qetl.job.bounded.days.chosen worker; ()!()]}
