/ io_hdb_eod.q - the end-of-day fence on a backfill's HDB writes (#2186).
/ .
/ THE HAZARD. TorQ's end of day for D sorts D in the wdb's save directory and
/ then moves it into hdb/D with .wdb.movetohdb. If hdb/D already exists and ANY
/ table is in both places, movetohdb aborts the whole move: the HDB serves D
/ as empty tables and the real day stays stranded in the wdb. A backfill that
/ writes D before that move creates hdb/D, and its finish's .Q.chk fills it
/ with an empty copy of every table - so every table the wdb holds clashes.
/ "Before UTC today" (io_hdb.q's hdb_rows) is not the handover: yesterday is
/ writable from 00:00:00, while end of day is still sorting it.
/ .
/ THE SIGNAL is TorQ's own, the wdb's save directory ($KDBWDB, the wdb's
/ `savedir`). The wdb keeps D there until movetohdb has moved it out, and
/ opens the NEXT partition (idbreload[pt+1] -> initmissingtables) only after
/ the move. So a date d is handed over when the directory holds no d and does
/ hold a later partition; it is WAITING when d is still there, or when nothing
/ later has opened yet (end of day has not run). No clock rule: a wdb that is
/ late, slow or down keeps its dates waiting for exactly as long as it takes.
/ .
/ Registered per HDB root (watch_eod), by whatever knows the stack
/ (scripts/processes/torq_backfill.q). A root with no wdb registered, or whose
/ directory holds no partition at all (a fresh stack with nothing live to
/ move), has nothing to wait for. WHAT WOULD OVERTURN THAT: a wdb that only
/ writes at end of day, with no intraday save, leaves its directory empty
/ until the move - the fence would admit D then. TorQ's default saves
/ intraday, so the directory is populated; if a deployment turns that off, ask
/ the wdb (a readiness hook) rather than its directory.

\d .

/ HDB root (as a string) -> the wdb save directory (as a string) whose end of day feeds it.
.qetl.io.eod_wdb:(`symbol$())!()

/ Tell the writer which wdb directory hands partitions to this HDB root.
/ @param root the HDB root, a file symbol
/ @param wdb_dir the wdb's save directory, a file symbol
/ @return the registry
/ @eg .qetl.io.watch_eod[`:/no/such/hdb;`:/no/such/wdbhdb]
.qetl.io.watch_eod:{[root;wdb_dir]
    .qetl.io.eod_wdb[root]:enlist string wdb_dir;
    .qetl.io.eod_wdb}

/ HDB root (as a string) -> the log root (as a string) of the tickerplant whose days that wdb saves.
.qetl.io.eod_logs:(`symbol$())!()

/ Tell the writer where the tickerplant behind a watched root logs, so that a day it logged rows on and no end of day wrote is told
/ from one that never was.
/ @param root the HDB root, a file symbol
/ @param logs the log root, a file symbol
/ @return the registry
/ @eg .qetl.io.watch_logs[`:/no/such/hdb;`:/no/such/tplogs]
.qetl.io.watch_logs:{[root;logs]
    .qetl.io.eod_logs[root]:enlist string logs;
    .qetl.io.eod_logs}

/ Private: which of these dates the tickerplant logged rows on and the HDB has no partition of, though it holds an earlier day: the
/ wdb was not there to save them, or a sort process was not there to move them. They leave nothing in the wdb's directory. A
/ day before the HDB's first was removed by its retention.
/ @private
.qetl.io.logged_only:{[root;dates]
    if[not root in key .qetl.io.eod_logs; :`date$()];
    stored:.qetl.io.part_dates root;
    if[0=count first_day:stored except .qetl.io.sample_days; :`date$()];
    dates:dates where (dates>min first_day) and not dates in stored;
    dates where .qetl.io.day_logged[hsym `$first .qetl.io.eod_logs root;;.qetl.io.replayed_plant] each dates}

/ The days of the starter pack's sample, which a new HDB is seeded with: not this HDB's first (lib/torq-finance-starter-pack/hdb).
/ @private
.qetl.io.sample_days:2015.01.07 2015.01.08

/ The tickerplant whose log `uqs data replay` replays; another's beside it says nothing of this stack's days.
/ @private
.qetl.io.replayed_plant:"stp1"

/ Private: why end of day will never hand over a day, with the way out; "" when it may still. A replay is named only when there is
/ a log to replay.
/ @private
.qetl.io.missed_day:{[root;day]
    if[not day in .qetl.io.left_over[root;day]; :""];
    why:"end of day never wrote ",string[day],", whose end the wdb did not see. ";
    logs:$[root in key .qetl.io.eod_logs; hsym `$first .qetl.io.eod_logs root; `];
    if[not null logs; if[not any .qetl.io.log_dirs[logs]~\:.qetl.io.replayed_plant,"_",string day;
        :why,"Its log is gone, so no replay can: move what wdb1 saved of it, wdbhdb/",string[day],", away, then run this again"]];
    why,ssr["`uqs data replay --date DAY --apply` writes it from the tickerplant's log, then run this again";"DAY";ssr[string day;".";"-"]]}

/ worker -> why the last plan cut for it stopped at a day end of day never wrote, until missed_why reads it.
.qetl.io.missed_by:(`symbol$())!()

/ Why a worker's plan stopped at such a day, leading its status error with "missed: ", which the status readers take in its own
/ words (.qetl.job.bounded.stop.short, uqs.status_rules). Consumes the entry.
/ @param worker the worker's name
/ @return a list of one string, or an empty list
/ @eg .qetl.io.missed_why`no_such_worker  ->  ()
.qetl.io.missed_why:{[worker]
    if[not worker in key .qetl.io.missed_by; :()];
    m:first .qetl.io.missed_by worker; .qetl.io.missed_by:worker _ .qetl.io.missed_by;
    enlist "missed: ",m}

/ Private: the dates of the partitions under a directory, as a date list.
/ @private
.qetl.io.part_dates:{[dir]
    k:key dir;
    $[(11h=type k); d:"D"$string k; d:`date$()];
    asc d where not null d}

/ The plant's date now, in the calendar this root's rows are filed by: the stack's own (.qetl.io.scoped_day_of, #2193) for
/ a scoped root, whose partitions TorQ names by its roll, and the UTC date otherwise, whose rows are filed by it. A stack that
/ rolls at 22:00 UTC is on the NEXT date from 22:00, so the day that just ended is the HDB's from then, not from UTC midnight.
/ @param root the HDB root, a file symbol
/ @return a date
/ @eg .qetl.io.plant_today `:/no/such/hdb  ->  .z.d
.qetl.io.plant_today:{[root] $[.qetl.io.is_scoped root; .qetl.io.scoped_day_of .z.p; .z.d]}

/ Which of these dates has end of day not yet handed over to the HDB?
/ @param root the HDB root, a file symbol
/ @param dates a list of dates
/ @return those dates (before today) still waiting for end of day, or missed by it, ascending
/ @eg .qetl.io.eod_waiting[`:/no/such/hdb;2026.01.01 2026.01.02]  ->  `date$()
.qetl.io.eod_waiting:{[root;dates]
    dates:asc distinct d where (d:(),dates)<.qetl.io.plant_today root;
    if[not root in key .qetl.io.eod_wdb; :`date$()];
    p:.qetl.io.part_dates hsym `$first .qetl.io.eod_wdb root;
    if[0=count p; :`date$()];
    asc distinct (dates where (dates in p) or not dates<max p),.qetl.io.logged_only[root;dates]}

/ Private: which of these dates no end of day will move into the HDB any more: in the wdb's directory, or in the log alone
/ (logged_only), when the wdb has opened a later one, as it does after the move, or a later one is in the HDB (a sort process
/ moves a day and the wdb opens none). Always before the plant's day: a partition dated later than it says nothing. The
/ stack was stopped in the evening, or the wdb died in its save. They wait for ever, and a write into them is refused like any other; `uqs data replay` writes them from the tickerplant's log, and asks this.
/ @private
.qetl.io.left_over:{[root;dates]
    if[not root in key .qetl.io.eod_wdb; :`date$()];
    p:.qetl.io.part_dates hsym `$first .qetl.io.eod_wdb root;
    dates:asc distinct dates where (dates:(),dates)<(.qetl.io.plant_today root)&max p,.qetl.io.part_dates root;
    asc distinct (dates where dates in p),.qetl.io.logged_only[root;dates]}

/ Refuse a write into a date end of day has not yet handed over.
/ @param root the HDB root, a file symbol
/ @param target the table, for the message
/ @param dates the dates the write would touch
/ @throws error naming the dates and the way out
/ @eg .qetl.io.require_eod_done[`:/no/such/hdb;`t;2026.01.01]
.qetl.io.require_eod_done:{[root;target;dates]
    w:.qetl.io.eod_waiting[root;dates];
    if[count l:.qetl.io.left_over[root;w]; '"hdb: ",string[target],": ",.qetl.io.missed_day[root;first l]];
    if[count w;
        '"hdb: ",string[target]," would write ",string[first w],
         " into the HDB before TorQ's end of day has moved that date there:",
         " its movetohdb would abort and the live day never reach the HDB.",
         " Backfill up to ",string[first[w]-1],", or run again once end of day has finished"];
    1b}

/ Refuse a write into any day that is not the HDB's yet: today and later
/ belong to the tickerplant, and yesterday and earlier are the HDB's only once
/ TorQ's end of day has moved them (require_eod_done). The one rule every HDB
/ writer shares: hdb_rows (backfills) and `uqs data replay` both call it.
/ @param root the HDB root, a file symbol
/ @param target the table (or other writer name), for the message
/ @param days the dates the write would touch
/ @return 1b when every day is handed over
/ @throws error naming the dates and the way out
/ @eg .qetl.io.require_handed_over[`:/no/such/hdb;`t;2026.01.01]
.qetl.io.require_handed_over:{[root;target;days]
    / Names the REMEDY, not only the refusal. The rule is a boundary - today
    / is the plant's, yesterday and earlier are the backfill's, and
    / end-of-day is the handover - but an operator meeting it for the first
    / time meets it as a wall, after the fetch and the quality gate have both
    / passed, which is a confusing place to learn a policy.
    days:(),days;
    / An infinite time has no partition: -0Wp filed rows under <root>/-0W, which
    / no HDB loads, and 0Wp was told it was "today and later" (#3260 TIME-7).
    if[any days in 0W -0Wd;
        '"hdb: ",string[target]," has rows with an infinite time (0Wp or -0Wp) - no date partition can hold them;",
         " give those rows a real time, or drop them, before the write"];
    today:.qetl.io.plant_today root;
    if[any days>=today;
        '"hdb: ",string[target]," has rows dated ",string[max days],
         " - today and later belong to the tickerplant and end-of-day, not a backfill.",
         " Backfill a range ending on or before ",string[today-1],
         ", or let today's rows arrive through the live path"];
    .qetl.io.require_eod_done[root;target;distinct days]}

/ Which of these dates are the HDB's to write: before today, and end of day
/ has handed them over.
/ @param root the HDB root, a file symbol
/ @param dates a list of dates
/ @return those dates, ascending
/ @eg .qetl.io.handed_over[`:/no/such/hdb;2026.01.01 2026.01.02]  ->  2026.01.01 2026.01.02
.qetl.io.handed_over:{[root;dates]
    dates:asc distinct d where (d:(),dates)<.qetl.io.plant_today root;
    dates except .qetl.io.eod_waiting[root;dates]}

/ The days of a range that TorQ's end of day has not yet handed over to the
/ HDB a worker writes into (#2186) - and, for every HDB, today and later,
/ which no end of day has handed over yet (#3151). The writer refuses a
/ window with rows dated today, but an empty one went through and was
/ covered, so rows arriving later that day were never fetched; clipped at the
/ plan, today stays uncovered until it is history. None when the io manager
/ does not know (memory, discard).
/ @param cfg the worker's configuration dictionary
/ @param range_from the inclusive start
/ @param range_to the exclusive end
/ @return the dates waiting for end of day, ascending
/ @eg .qetl.io.eod_waiting_for[()!();2026.09.10D00:00;2026.09.11D00:00]  ->  `date$()
.qetl.io.eod_waiting_for:{[cfg;range_from;range_to]
    m:.qetl.io.for_cfg cfg;
    if[not `eod_waiting in key m; :`date$()];
    / The manager's own day calendar when it has one (a scoped root's, #2193).
    f:$[`days_of in key m; m`days_of; {`date$x}];
    d:f range_from;
    ds:d+til 0|1+(f range_to-1)-d;
    asc distinct (m[`eod_waiting] ds),ds where ds>=f .z.p}

/ Private: the first instant in [lo; hi) that the day calendar f names `day`
/ or later, or hi when none does. f must never decrease; a bisection, because
/ a native calendar is a function of an instant with no inverse to ask.
/ @private
.qetl.io.first_instant_of:{[f;lo;hi;day]
    if[day<=f lo; :lo];
    / f lo < day throughout, and f hi >= day or hi is the bound
    while[1<"j"$hi-lo;
        mid:lo+(hi-lo) div 2;
        $[day<=f mid; hi:mid; lo:mid]];
    hi}

/ How far past its window a worker's output rows can lie, or 0Nn for none (#3516).
/ A row is filed under the date of its `time`, and a bar's time is its END, a
/ markout's its source time plus the furthest horizon: so the rows of the day's
/ last window can be dated the next day, which a backfill may not write until
/ that day is history. Declared, a row's time lies below range_to + output_reach
/ and the plan stops short of any window whose rows would reach a day the HDB
/ cannot take yet (.qetl.io.clip_to_eod); undeclared, a row's time lies within
/ the window, as before.
/ .
/ A timespan, or a niladic lambda returning one that is read when the plan is
/ cut (as a source's read_margin is): a markout's furthest horizon is its spec's,
/ and a declaration must not freeze it at load.
/ @param worker the worker's name
/ @param decl its declaration
/ @return the declaration as stored: a function giving the reach, or (::) for none
/ @throws error when it is neither a timespan of zero or more nor a niladic function
/ @eg .qetl.io.output_reach enlist[`output_reach]!enlist .qetl.io.require_output_reach[`w;enlist[`output_reach]!enlist 0D00:01]  ->  0D00:01:00.000000000
.qetl.io.require_output_reach:{[worker;decl]
    if[not `output_reach in key decl; :(::)];
    r:decl`output_reach;
    if[(::)~r; :(::)];
    if[-16h=type r; if[null r; :(::)]];
    if[.qetl.declared.callable r;
        params:$[.qetl.declared.lambda r; (value r) 1; ()];
        if[not (0=count params) or (1=count params) and null first params;
            '"define: ",string[worker],"'s output_reach must take no arguments"];
        :r];
    / Type first, alone: q evaluates both sides of `and`.
    if[not -16h=type r; '"define: ",string[worker],"'s output_reach must be a timespan, e.g. 0D00:01, or a niladic function returning one - how far past its window a row's time can run"];
    if[r<0D00:00; '"define: ",string[worker],"'s output_reach must not be negative"];
    / stored as a function: a column that held only timespans would become a typed list, and the first lambda would then fail to join it
    {[r;u] r}[r]}

/ A worker's output reach as of now: its declared timespan, or what its niladic function returns.
/ @param cfg the worker's configuration dictionary
/ @return a timespan of zero or more, 0D for none
/ @throws error when the function fails or does not return a finite timespan of zero or more
/ @eg .qetl.io.output_reach enlist[`output_reach]!enlist {[] 0D00:05}  ->  0D00:05:00.000000000
.qetl.io.output_reach:{[cfg]
    r:$[`output_reach in key cfg; cfg`output_reach; ::];
    if[(::)~r; :0D];
    if[.qetl.declared.callable r; r:@[r;::;{[e] '"output_reach: the worker's output_reach failed: ",e}]];
    if[not -16h=type r; '"output_reach: the worker's output_reach must return a finite timespan of zero or more, not type ",string type r];
    if[not (r>=0D) and r<0Wn;
        '"output_reach: the worker's output_reach must return a finite timespan of zero or more, not ",string r];
    r}

/ The UTC instant the plant's day `day` begins, in the calendar in force: the stack's own where one is adopted (a roll at
/ 17:00 New York starts a day at 21:00 or 22:00 UTC), UTC midnight with none. Every place that cuts a day on the plant's
/ time asks this, never `timestamp$day, which is the roll of a plant that rolls at UTC midnight and no other.
/ @param day the plant's date
/ @return a timestamp
/ A roll offset of up to a day plus a zone of up to 14 hours puts a day's start up to two days from its UTC midnight, so
/ the search spans the four days around it.
/ @eg .qetl.io.plant_day_start 2026.10.09  ->  2026.10.09D00:00:00.000000000
.qetl.io.plant_day_start:{[day]
    .qetl.io.first_instant_of[.qetl.io.scoped_day_of;`timestamp$day-2;`timestamp$day+2;day]}

/ Clip a plan's end to the first day end of day has not handed over, as
/ complete_through clips it to what the source can vouch for: the rest stays
/ uncovered, the next run plans it, and the clip is logged at WARN naming the
/ dates, so a plan never silently drops a day.
/ .
/ The day starts where the manager's own calendar says it does (#2397): a
/ native stack that rolls at 17:00 UTC starts day D at D-1 17:00, and a clip at
/ D's UTC midnight would leave the plan holding rows of D that the write then
/ refuses, failing the whole window. A partition boundary lies within two days
/ of its UTC midnight (a roll offset of up to a day plus the zone's), so the
/ search spans the four days around it.
/ .
/ A worker's declared output_reach (how far past its window its rows' time can run,
/ #3516) moves the clip back by that much, so the last window before a waiting day
/ ends where its rows still land before it.
/ @param worker the worker's name, for the log
/ @param cfg the worker's configuration dictionary
/ @param range_from the inclusive start
/ @param range_to the exclusive end
/ @return range_to, or the first instant of the first waiting day less the reach when that is earlier
/ @eg .qetl.io.clip_to_eod[`w;()!();2026.09.10D00:00;2026.09.11D00:00]  ->  2026.09.11D00:00:00.000000000
.qetl.io.clip_to_eod:{[worker;cfg;range_from;range_to]
    / A worker whose rows' time runs past its window (output_reach, #3516) is clipped by where its rows land,
    / not where its window ends: the plan stops short by the reach, then the window is whole.
    .qetl.io.missed_by:worker _ .qetl.io.missed_by; / of a plan that threw
    reach:.qetl.io.output_reach cfg;
    w:.qetl.io.eod_waiting_for[cfg;range_from;range_to+reach];
    if[0=count w; :range_to];
    m:.qetl.io.for_cfg cfg;
    f:$[`days_of in key m; m`days_of; {`date$x}];
    / today's own clip is every live plan's, not news: a WARN only for a day end of day is late with
    msg:"range clipped to the last day end of day has handed over - the rest stays uncovered for the next run";
    fs:`worker`waiting_for_eod`requested_to!(worker;w;range_to);
    / a day nobody will hand over is no reason to run this again tomorrow: the run ends short, saying so
    why:$[`missed in key m; m[`missed] first w; ""];
    if[count why; .qetl.io.missed_by[worker]:enlist why; msg:"range clipped: ",why];
    $[(f .z.p)>first w; .qetl.log.ch.warn[`eod;msg;fs]; .qetl.log.ch.info[`eod;msg;fs]];
    day:first w;
    lo:range_from|`timestamp$day-2;
    hi:(range_to+reach)&`timestamp$day+2;
    range_to&(.qetl.io.first_instant_of[f;lo;hi;day])-reach}

/ Private: warn of the window's rows a worker sparing by subject left on the day the window ends on (spill), once the write is done.
/ @private
.qetl.io.log_next_day:{[root;target;data;opts;dates]
    if[not `subject in key opts; :()];
    d:.qetl.io.days_of[root;opts`range_to];
    part:hsym `$(string .Q.par[root;d;target]),"/";
    if[(d in dates) or (d>=.qetl.io.plant_today root) or ()~key part; :()];
    tbl:get part;
    if[count i:where first .qetl.io.window_rows[tbl;opts]; .qetl.io.log_spared[target;tbl i;data;opts;d]];}
