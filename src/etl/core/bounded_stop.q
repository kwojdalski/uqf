/ bounded_stop.q - a clean stop for a bounded run: a stop file, checked between windows (.qetl.job.bounded.stop, #2679, #2677), and an optional time limit checked at the same boundary (.qetl.job.bounded.deadline, #3601).
/ .
/ A run cannot be stopped by a signal. KDB-X acts on SIGTERM only at q's idle loop, which a window
/ loop never reaches; before that it fails whatever system call is in flight with 'os, and SIGINT
/ raises 'stop inside whatever is being evaluated. Either lands in the middle of a window - a
/ failed window, or a lock half taken. So a stop is a REQUEST the run reads at the one place it
/ is safe to stop: the boundary between two windows.
/ .
/ The request is a file. Its path is derived from the run in one place, `path` below, and
/ python/uqs reads the rule from the facts generated from here (STOP_FILE_SUFFIX, and the
/ name `<worker>.<pid>` that `path` builds) - so the launcher and the lifecycle cannot
/ disagree about where it is:
/ .
/   <status_dir>/<worker>.<pid>.stop
/ .
/ beside the worker's own lock (`<worker>.lock`) and status file. It names the process, not just the
/ worker. A pid is reused, though - in a restarted container the next run often has the same one -
/ so a request must not outlive its run: the run removes its own file on EVERY exit, whether it
/ stopped, completed or failed (`cleanup`, #2930), and the attached launchers remove one a
/ dead process of that pid left before they hand the new pid to anyone. Anyone may create it -
/ `touch` - for a run they can see the pid of (the owner record, the lock, `uqs job backfill`'s
/ own line).
/ .
/ What a stop does. Before each window the run looks for its file. If it is there, the run does
/ NOT start that window: every window it did start has finished or failed exactly as it would
/ have, so no window is recorded complete that did not complete, and the ledger holds exactly the
/ completed ones. The run then finishes its store as any run does (the HDB writer's sort and
/ attribute, the readers' reload), advances to the `stopped phase - the status file, the beat and
/ the run ledger all say `stopped - and exits with `code`. Its locks and its stop file are released
/ by `run`, as on every exit. A re-run plans what is not covered and does the rest.
/ .
/ Its own file because bounded_worker.q is held to its line budget (q-module-size).

\d .

/ The suffix of a stop file.
.qetl.job.bounded.stop.suffix:".stop"

/ The exit code of a run that stopped on request. Not 0 - the range is not done - and not 1, which
/ is a failure: a scheduler must be able to tell "an operator stopped it" from "it broke", and
/ the CLI keeps 2 for a usage error and 3 for rows written but not yet queryable.
.qetl.job.bounded.stop.code:4i

/ Where a run's stop file is: in the status directory, named for the worker and the process.
/ @param worker the worker's name
/ @param pid the process id of the run
/ @return the path, a string
/ @eg .qetl.job.bounded.stop.path[`demo_deals_backfill;1234i] like "*/demo_deals_backfill.1234.stop"  ->  1b
.qetl.job.bounded.stop.path:{[worker;pid] (.qetl.status.status_dir[]),"/",string[worker],".",string[pid],.qetl.job.bounded.stop.suffix}

/ Whether a stop has been asked of THIS process's run of a worker.
/ @param worker the worker's name
/ @return 1b when its stop file exists
/ @eg .qetl.job.bounded.stop.requested`no_such_worker  ->  0b
.qetl.job.bounded.stop.requested:{[worker] not ()~key hsym `$.qetl.job.bounded.stop.path[worker;.z.i]}

/ Remove this process's stop file for a worker; nothing to remove is not an error.
/ @param worker the worker's name
/ @return the worker
/ @eg .qetl.job.bounded.stop.clear`no_such_worker  ->  `no_such_worker
.qetl.job.bounded.stop.clear:{[worker]
    @[hdel;hsym `$.qetl.job.bounded.stop.path[worker;.z.i];{[e] (::)}];
    worker}

/ Why a run stopped, for the status file's error field and the run's log.
/ @param progress the run's progress counters (windows_completed, windows_failed)
/ @param planned how many windows the run planned
/ @return a sentence
/ @eg .qetl.job.bounded.stop.why[`windows_completed`windows_failed!2 0;5]  ->  "stopped on request after 2 of 5 window(s) - the rest are uncovered, so a re-run completes the range"
.qetl.job.bounded.stop.why:{[progress;planned]
    done:progress[`windows_completed]+progress`windows_failed;
    "stopped on request after ",string[done]," of ",string[planned]," window(s) - the rest are uncovered, so a re-run completes the range"}

/ Run a bounded worker's windows in order, looking for a stop request before each.
/ .
/ Only BETWEEN windows - never inside one - so a window is untouched by a stop: it completes or
/ fails as it would anyway. A stop found before the first window stops the run before it does
/ anything. The windows not reached are not planned again, not covered and not checkpointed.
/ @param worker the worker's name
/ @param windows the planned windows, each a row with range_from and range_to
/ A run past its max_duration is looked for here too, at the same boundary (bounded_stop.q, #3601).
/ @param worker the worker's name
/ @param windows the planned windows, each a row with range_from and range_to
/ @return `stopped when the run stopped on request, `max_duration when it went past its limit before the last window, else `
/ @private
.qetl.job.bounded.run_windows:{[worker;windows]
    i:0;
    while[i<count windows;
        if[.qetl.job.bounded.stop.requested[worker];
            .qetl.log.ch.info[`lifecycle;"stop requested - not starting the next window";
                (enlist[`worker]!enlist worker),`stop_file`windows_done`windows_left!(`$.qetl.job.bounded.stop.path[worker;.z.i];i;count[windows]-i)];
            :`stopped];
        if[.qetl.job.bounded.deadline.passed worker;
            .qetl.log.ch.warn[`lifecycle;"max_duration passed - not starting the next window";
                (enlist[`worker]!enlist worker),`windows_done`windows_left!(i;count[windows]-i)];
            if[`complete~(.qetl.job.bounded.def worker)`on_max_duration; .qetl.job.bounded.deadline.clip[worker;windows;i]];
            :`max_duration];
        .qetl.job.bounded.do_window[worker] windows i;
        i+:1;
        if[.qetl.job.bounded.days.halt[worker;.qetl.job.bounded.read_state[worker;`progress]]; :`]]; / named days: a failure stops the run (bounded_days.q)
    `}

\d .

/ ---------------------------------------------------------------- A RUN THAT STOPPED UNSEEN

/ Private: record a run an earlier process never finished as failed - in its status file and, for a run of this
/ host whose process is gone, in its etl_runs row (#3239 COREC-5), which otherwise read `running for good. Moved
/ here from bounded_worker.q, at its line cap: a stop nobody asked for is this file's other half.
/ @param worker the worker's name
/ @private
.qetl.job.bounded.record_orphan:{[worker]
    id:.qetl.job.bounded.instance worker;
    if[not (.qetl.status.previous_state id) in `starting`running`unreadable; :(::)];
    / stamped when the dead run was last heard of, not now: with this run's spec and now's stamp it read as
    / THIS run's failure to a sensor or `--wait` polling before `starting (hunt1220 airflow #2)
    seen:@[{"P"$(.j.k first read0 x)`updated_at};hsym `$.qetl.status.file_path id;{[e] 0Np}];
    p:.qetl.job.bounded.progress_now worker; if[not null seen; p[`updated_at]:seen];
    .qetl.status.write_status[worker;id;`failed;.qetl.job.bounded.spec worker;p;
        "the previous run never recorded an outcome - it was killed or crashed"];
    if[.qetl.job.bounded.runtime.allows`record_run; .qetl.run.close_orphans worker];}

/ ---------------------------------------------------------------- A RUN THAT PASSES ITS max_duration (#3601)
/ .
/ Beside the stop request, because it is read at the same place: the boundary between two windows.
/ .
/ A run has no time limit of its own, so one that overruns, or a window that hangs, is noticed only when someone looks. A
/ worker may declare `max_duration` (a timespan; none by default) and `on_max_duration`, and `uqs job backfill
/ --max-duration` overrides the first for one run (UQF_MAX_DURATION_MS in config, in milliseconds).
/ .
/ WHERE IT IS CHECKED. At the boundary between two windows, beside the stop file (run_windows, above): a window
/ is never cut part way, so the ledger holds only finished windows, whichever way the run then ends. There is no
/ in-process timer: q is single threaded, so a timer would not fire while a window runs.
/ .
/ WHAT HAPPENS WHEN IT IS PASSED, by `on_max_duration`:
/ .
/   fail      (the default) the run ends `failed, the error naming the limit, the windows done and where coverage stands.
/   complete  for a time-boxed job: the run ends `completed with clipped_to set to where it stopped, so [clipped_to; range_to)
/             reads as not covered (#3317) and the next run plans the rest. Refused for a newest_first run, whose
/             unfinished windows lie BELOW what it did, a shape clipped_to cannot say.
/ .
/ There is no `stopped outcome for it: `stopped means an operator asked, and an orchestrator does not flag it.
/ .
/ A WINDOW THAT HANGS never reaches a boundary. The status file's `deadline` (the run's start plus the limit) lets what
/ polls it say "past deadline" for a run still `running after it; nothing kills the process, because a kill mid-window can
/ leave a lock half taken.

\d .

/ The kinds of end for a run past its limit.
.qetl.job.bounded.deadline.outcomes:`fail`complete

/ The instant now, a function so a test can step it.
/ @return the current UTC timestamp
/ @eg .qetl.job.bounded.deadline.now[] > 2020.01.01D00:00:00.000000000  ->  1b
.qetl.job.bounded.deadline.now:{[] .z.p}

/ A limit as the text gives it: a positive q timespan in its own spelling.
/ @param who what a refusal names, e.g. "backfill: -max_duration"
/ @param text the limit, e.g. "0D00:15"
/ @return the limit
/ @throws error when the text is not a timespan, or not positive
/ @eg .qetl.job.bounded.deadline.parse["backfill: -max_duration";"0D01:00"]  ->  0D01:00:00.000000000
.qetl.job.bounded.deadline.parse:{[who;text]
    t:.qetl.coerce.to_timespan text;
    if[(null t) or t<=0D;
        'who," must be a positive q timespan such as 0D00:15 or 0D01:00, got ",$[count text; text; "nothing"]];
    t}

/ A declaration's max_duration and on_max_duration, checked and defaulted for storage.
/ @param who what a refusal names, e.g. "define: demo"
/ @param decl the declaration
/ @return decl with max_duration (a positive timespan, 0Nn for no limit) and on_max_duration (`fail or `complete)
/ @throws error when max_duration is not a positive timespan, or on_max_duration is not `fail or `complete
/ @eg .qetl.job.bounded.deadline.declared["define: demo";`on_max_duration`max_duration!(`complete;0D00:15)]`max_duration  ->  0D00:15:00.000000000
.qetl.job.bounded.deadline.declared:{[who;decl]
    m:$[`max_duration in key decl; decl`max_duration; 0Nn];
    if[not -16h=type m; 'who,"'s max_duration must be a timespan, e.g. 0D00:15"];
    if[(not null m) and m<=0D; 'who,"'s max_duration must be positive"];
    o:$[`on_max_duration in key decl; decl`on_max_duration; `fail];
    if[not $[-11h=type o; o in .qetl.job.bounded.deadline.outcomes; 0b];
        'who,"'s on_max_duration must be one of ",", " sv string .qetl.job.bounded.deadline.outcomes];
    decl,`max_duration`on_max_duration!(m;o)}

/ The limit one run of a worker is under: -max_duration (UQF_MAX_DURATION_MS in config, in milliseconds) when given, else the declaration's.
/ @param worker the worker's name
/ @return a positive timespan, 0Nn for no limit
/ @throws error when the config value is not a positive timespan, or so large that its nanoseconds overflow
/ @eg .qetl.job.bounded.deadline.limit `demo_deals_backfill  ->  0Nn
.qetl.job.bounded.deadline.limit:{[worker]
    v:.qetl.cfg.raw `max_duration_ms;
    if[0=count v; :(.qetl.job.bounded.def worker)`max_duration];
    ms:$[all v in .Q.n; "J"$v; 0N];
    if[(null ms) or ms<=0; '"max_duration_ms (UQF_MAX_DURATION_MS) must be a positive whole number of milliseconds, got ",v];
    / only a count whose nanoseconds overflow a long wraps (to a 1759 deadline); a larger limit that fits is
    / handled by deadline.start, which never lets it pass
    if[ms>0Wj div 1000000; '"max_duration_ms (UQF_MAX_DURATION_MS) is too large: its nanoseconds overflow a long, got ",v];
    `timespan$1000000*ms}

/ Apply -max_duration, when given, as this run's limit: the max_duration config override .qetl.job.bounded.deadline.limit
/ reads ahead of the declaration. Checked here, so a bad value fails before anything is opened.
/ @param who the launcher's name, for a refusal
/ @param opts the parsed command line, as .Q.opt returns it
/ @return the limit in force, 0Nn for none
/ @throws error for a value that is no positive timespan, none or several words, or one an environment variable outranks
/ @eg .qetl.job.bounded.deadline.use["backfill";()!()]  ->  0Nn
.qetl.job.bounded.deadline.use:{[who;opts]
    if[not `max_duration in key opts; :0Nn];
    v:.qetl.job.bounded.one_word[who;opts;`max_duration];
    t:.qetl.job.bounded.deadline.parse[who,": -max_duration";v];
    if[0=ms:`long$t%1000000; 'who,": -max_duration must be at least one millisecond, got ",v];
    .qetl.job.bounded.runtime.flag_vs_env[who;`max_duration_ms;string ms];
    .qetl.cfg.set_override[`max_duration_ms;string ms];
    t}

/ Begin a run's clock: the instant its limit passes, kept in the worker's `deadline` for the status file.
/ @param worker the worker's name
/ @return the deadline, 0Np when the run has no limit
/ @throws error for a `complete run that goes newest first, whose clipped_to could not say what it left
.qetl.job.bounded.deadline.start:{[worker]
    m:.qetl.job.bounded.deadline.limit worker;
    d:$[null m; 0Np; m>0Wp-n:.qetl.job.bounded.deadline.now[]; 0Wp; n+m];  / a limit past q's last instant never passes, rather than wrapping to 1716
    if[(not null d) and (`complete~(.qetl.job.bounded.def worker)`on_max_duration) and .qetl.window_order.is_newest_first[];
        '"max_duration: ",string[worker]," completes on max_duration but runs newest first - the windows it leaves lie below the ones it did, which clipped_to cannot say; use on_max_duration fail or oldest_first"];
    .qetl.job.bounded.write_state[worker;`deadline;d];
    d}

/ Has the run's limit passed? Asked before each window.
/ @param worker the worker's name
/ @return 1b when a deadline is set and now is at or past it; the clock is not read for a run with none
/ @eg .qetl.job.bounded.deadline.passed `demo_deals_backfill  ->  0b
.qetl.job.bounded.deadline.passed:{[worker]
    d:.qetl.job.bounded.read_state[worker;`deadline];
    $[null d; 0b; .qetl.job.bounded.deadline.now[]>=d]}

/ Why a run ended at its limit, for the status file's error field and the run's log.
/ @param limit the run's limit
/ @param progress the run's progress counters (windows_completed, windows_failed, cursor)
/ @param planned how many windows the run planned
/ @return a sentence
/ @eg .qetl.job.bounded.deadline.why[0D00:15;`windows_completed`windows_failed`cursor!(2;0;2026.12.03D00:00:00.000000000);5]  ->  "max_duration 0D00:15:00.000000000 exceeded after 2 of 5 windows; covered through 2026.12.03D00:00:00.000000000"
.qetl.job.bounded.deadline.why:{[limit;progress;planned]
    done:progress[`windows_completed]+progress`windows_failed;
    "max_duration ",string[limit]," exceeded after ",string[done]," of ",string[planned]," windows; covered through ",
        $[null c:progress`cursor; "nothing"; string c]}

/ Record where a `complete run stopped: the start of the first window it did not begin, as clipped_to.
/ @param worker the worker's name
/ @param windows the planned windows, in the order the run did them
/ @param done how many of them the run began
/ @return the instant, which is clipped_to now
.qetl.job.bounded.deadline.clip:{[worker;windows;done]
    c:(windows done)`range_from;
    .qetl.job.bounded.write_state[worker;`clipped_to;c];
    c}

/ ------------------------------------------------------------ ENDED SHORT

/ Why a success left the end of its range uncovered, "" when it did not. The rule `uqs.status_rules.uncovered` applies to
/ the status file (--wait, the frontend, the Airflow sensor), here for the process's own exit, so every path gives one verdict
/ (#3317): a plan cut before range_to is short, except at the LIVE EDGE - the clip within a day of range_to, in a run that
/ ended within a day (and an hour) of it: the source is never complete for the day it is writing. A max_duration stop or a
/ --once run is mid-range, never the live edge. python/uqs/tests/test_status_rules.py puts one table of cases to both.
/ @param clipped where the plan was cut, 0Np when it was not
/ @param range_to the end the run was asked for
/ @param ended when the run ended
/ @param why the run's status error: a max_duration or --once cut leads it
/ @return a sentence, or ""
/ @eg .qetl.job.bounded.stop.short[0Np;2026.12.11D00:00;2026.12.12D00:00;""]  ->  ""
/ @eg 0<count .qetl.job.bounded.stop.short[2026.12.09D00:00;2026.12.11D00:00;2026.12.11D01:00;""]  ->  1b
.qetl.job.bounded.stop.short:{[clipped;range_to;ended;why]
    if[$[null clipped; 1b; clipped>=range_to]; :""];
    / these say it in their own words: a --once run, and a day end of day never wrote (.qetl.io.missed_why)
    if[any why like/: ("once: *";"missed: *"); :first "; " vs why];
    ran:ended-clipped;
    live:((range_to-clipped)<=1D) and (ran>=0D) and ran<1D01:00;
    if[live and not why like "max_duration *"; :""];
    "its plan stopped at ",string[clipped],", short of range_to ",string[range_to],": the source is not complete after it, ",
        "or the run reached its max_duration, so the rest of the range is not covered - re-run it"}

/ Private: a run's result, with `uncovered` saying why when it ended a success and short of its range.
/ @private
.qetl.job.bounded.stop.with_short:{[worker;result;why]
    if[not result[`state] in `completed`idle; :result];
    s:.qetl.job.bounded.stop.short[.qetl.job.bounded.read_state[worker;`clipped_to];(.qetl.job.bounded.spec worker)`range_to;.z.p;why];
    $[count s; result,enlist[`uncovered]!enlist s; result]}

/ The HDB root the launcher files this process's rows in (torq_backfill.q, run_backfill.q -hdb), whose lost dates the run then
/ reports; ` leaves them to the launcher (attached_backfill.q has an outcome for them) or, with no HDB, has none to report.
.qetl.job.bounded.lost.root:`

/ Why the rows a run's coverage vouches for are not all in the HDB: the dates of its range whose table is gone
/ (.qetl.io.lost_dates), and the ways out. The range is covered, so the run planned nothing for them.
/ @param root the HDB root, a file symbol
/ @param worker the worker that ran
/ @return a sentence, or "" when none is lost
.qetl.job.bounded.lost.why:{[root;worker]
    decl:.qetl.job.bounded.def worker; s:.qetl.job.bounded.spec worker;
    d:.qetl.io.lost_dates[root;decl`dataset;(decl`dataset;decl`partition;s`source_version);s`range_from;s`range_to];
    / a run over named days answers for those alone
    if[.qetl.job.bounded.days.given worker; d:d inter first .qetl.job.bounded.days.chosen worker];
    / a day end of day never wrote is the replay's to write (.qetl.io.missed_why says so, with the command): the ways out here are refused for it
    d:d except .qetl.io.left_over[root;d];
    if[0=count d; :""];
    string[decl`dataset]," is covered but holds no row in the HDB for ",string[count d]," date(s): ",(", " sv string 5 sublist d),$[5<count d; ", ..."; ""],
        ". They were removed under their coverage: restore them, fill them again with another --source-version, or leave them out of the run (--from, --to, --date)"}

/ Private: `why` for the process's own HDB, as a list of notes: empty for a dry run and for a worker that writes elsewhere.
/ @private
.qetl.job.bounded.lost.notes:{[worker]
    if[(null .qetl.job.bounded.lost.root) or not .qetl.job.bounded.runtime.allows`finish_store; :()];
    cfg:.qetl.job.bounded.def worker;
    if[`io in key cfg; if[not (::)~cfg`io; :()]];
    w:.qetl.job.bounded.lost.why[.qetl.job.bounded.lost.root;worker];
    $[count w; enlist w; ()]}

/ The exit code of a finished run's process: its state's (.qetl.job.bounded.exit_code), but 1 for a success that left the end
/ of its range uncovered, as `uqs job backfill --wait` exits for the same run (#3317).
/ @param result what the worker's run returned
/ @return 0i, 1i, or the stop code
/ @eg .qetl.job.bounded.stop.result_code `state`uncovered!(`idle;"its plan stopped")  ->  1i
.qetl.job.bounded.stop.result_code:{[result]
    code:.qetl.job.bounded.exit_code result`state;
    $[(0i=code) and `uncovered in key result; 1i; code]}

\d .
