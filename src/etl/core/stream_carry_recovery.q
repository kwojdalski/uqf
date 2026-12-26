/ stream_carry_recovery.q - a carrying job that was down across an end of day
/ (#1072): the marker of the last end of day it saw, the catch-up that replays
/ the logs of the days it missed, and the error for what no log could restore.
/ .
/ The same namespace as stream_job.q, which runs these from `start` (and
/ writes the marker from `end_of_day`); loaded straight after it.
/ .
/ A job that rebuilds from its own output instead (restore_from: a bars or
/ rolling job) has the same hole without a carry (#2854): its open windows of
/ the day that ended are in that day's log, and a restart replays only the
/ new day's. It keeps a marker of its own - the last plant day it ran on -
/ and catch_up_restore replays the logs from that day to yesterday first.
/ .
/ A JOB KNOWN TO BE SHORT IS GAPPED (.qetl.stream_health.gap). A missed day whose
/ log is gone, unreadable or cut off, an unreadable marker, a snapshot that
/ would not restore: the state lacks rows, so the job reads as failing in `uqs
/ status`, naming the day, and it publishes no snapshot and moves no marker - a
/ snapshot of a short book opens the next day's log as the truth, and the loss
/ is permanent. The marker staying put is also the cure: once the log is back, a
/ restart replays the same days and is whole. When it never will be, an operator
/ takes the state as it is with .qetl.job.stream.accept_carry.

\d .

/ Where a carrying job records the last day it saw end (#1072): beside the
/ ledgers, in the status directory, so it outlives the process.
/ @param job the job's name
/ @return the file path
/ @eg .qetl.job.stream.carry_marker_path `fx_positions
.qetl.job.stream.carry_marker_path:{[job] (.qetl.job.bounded.state.lock_dir[]),"/carry_",string job}

/ How many days of earlier log a job replays at every start (declared `memory`, 0 when none): what it dedups against
/ outlives the day it was seen on, and a replay of today's log alone forgets it (a fill redelivered after midnight, a
/ Kafka offset published before it).
/ @param job the job's name
/ @return days, a long
/ @eg .qetl.job.stream.memory_days `fx_positions  ->  1
.qetl.job.stream.memory_days:{[job] $[job in key .qetl.job.stream.jobs; $[`memory in key d:.qetl.job.stream.def job; d`memory; 0]; 0]}

/ The last end of day a carrying job recorded, 0Nd when none (a first start).
/ A marker that is there but unreadable, .bak and all, is not a first start:
/ it throws, rather than answer the 0Nd that would skip catch-up quietly (#2310).
/ @param job the job's name
/ @return a date, or 0Nd
/ @throws error when the marker and its .bak are both unreadable
/ @eg .qetl.job.stream.last_end_seen `fx_positions
.qetl.job.stream.last_end_seen:{[job]
    p:.qetl.job.stream.carry_marker_path[job];
    if[()~key hsym `$p; :0Nd];
    first (.qetl.job.bounded.state.durable_get p)`last_end_of_day}

/ How many batches the publish seam has withheld (a check or the plant's contract) is the counter
/ withheld_batches in .qetl.metrics, and how many rows they held back withheld_rows (#3537 ETL-11, #3597): `withhold`
/ returns :: like a publisher that sent nothing, so `snapshot` reads the first to tell a withheld snapshot from a
/ published one, and a caller reports the rows sent by subtracting the second.

/ The last batch of each job the publish seam withheld whole, by gate: `held, a check's (or a table outside outputs),
/ which a later tick may clear; `refused, the plant contract's, whose rows are wrong however often they are sent (#3149).
/ `batch` is the job's withheld_batches once it was counted. The rows a `drop check named leave no mark: they are the
/ job's declared loss, even when it named them all (#3388).
.qetl.job.stream.withheld_marks:([job:`symbol$(); gate:`symbol$()] batch:`long$(); reason:())

/ Which batches the job's publishes withheld whole since withheld_batches stood at `w0`: a publish seam withholds by
/ returning, so a caller that publishes reads this. EVERY withhold since then counts, not the last one: a second
/ table's named row hid a first table withheld whole.
/ @param jb the job that published
/ @param w0 .qetl.metrics.total_of[jb;`withheld_batches] before the publish
/ @return dict gate -> reason, of the gates (`held, `refused) that withheld one, the earlier first; empty when none did
/ @eg count .qetl.job.stream.withheld_since[`eg_job;.qetl.metrics.total_of[`eg_job;`withheld_batches]]  ->  0
.qetl.job.stream.withheld_since:{[jb;w0]
    now:.qetl.metrics.total_of[jb;`withheld_batches];
    m:`batch xasc select gate, batch, reason from 0!.qetl.job.stream.withheld_marks where job=jb, batch>w0, batch<=now;
    (m`gate)!m`reason}

/ Did the publishes since withheld_batches stood at `w0` withhold a batch whole, for a reason a later tick can clear? A job
/ that closes or advances on publishing reads this to keep what was held for the next tick (#3261).
/ @param job the job that published
/ @param w0 .qetl.metrics.total_of[job;`withheld_batches] before the publish
/ @return a boolean
/ @eg .qetl.job.stream.withheld_whole[`eg_job;.qetl.metrics.total_of[`eg_job;`withheld_batches]]  ->  0b
.qetl.job.stream.withheld_whole:{[job;w0] `held in key .qetl.job.stream.withheld_since[job;w0]}

/ At the end of a day, record that a carrying job carried across it (#1072) -
/ but only once its snapshot was published (#1307). A failed or withheld
/ snapshot leaves the marker where it was, so a restart catches up from the
/ earlier log, or says what is missing.
/ @param dt the date that ended
/ @param j the job's name
/ @return 1b when the marker was recorded
/ @eg .qetl.job.stream.carry_end_of_day[2026.10.09;`no_such_job]  / 0b: the snapshot failed, so no marker
.qetl.job.stream.carry_end_of_day:{[dt;j] .qetl.job.stream.carry_across[dt;j;0b]}

/ Private: carry_end_of_day, or accept_carry's: with `blank` 1b an empty state is published as one (snapshot_as).
/ @private
.qetl.job.stream.carry_across:{[dt;j;blank]
    if[j in key .qetl.stream_health.gapped; .qetl.log.ch.warn[`eod;"no carry snapshot and no end-of-day marker: the state is known to be incomplete";`job`date`why!(j;dt;first .qetl.stream_health.gapped j)]; :0b];
    ok:@[{[blank;j] .qetl.job.stream.snapshot_as[j;blank]; 1b}[blank];j;{[dt;j;e] .qetl.log.ch.err[`eod;"carry snapshot failed";(enlist[`job]!enlist j),`date`error!(dt;e)]; 0b}[dt;j]];
    if[not ok; :0b];
    / A one-row table, not a bare date: PeachQ cannot read a `set atom back.
    @[{[dt;j] .qetl.job.bounded.state.durable_set[.qetl.job.stream.carry_marker_path[j];([] last_end_of_day:enlist dt)]; 1b}[dt];j;
        {[j;e] .qetl.log.ch.warn[`eod;"could not record the end of day it carried";(enlist[`job]!enlist j),enlist[`error]!enlist e]; 0b}[j]]}

/ What a catch-up could not replay: the job, the plant's day, and why. Filled by catch_up, read by missed_end_of_day, and
/ forgotten for the days before a snapshot that restores (healed): it holds the whole state its day opened with.
.qetl.job.stream.shortfalls:([] job:`symbol$(); day:`date$(); why:())

/ The earlier plant day being replayed, 0Nd while today's log is.
.qetl.job.stream.catching_day:0Nd

/ Private: record that a day a job was down across is missing from its carried state, in whole or in part.
/ @private
.qetl.job.stream.fall_short:{[jb;day;why]
    `.qetl.job.stream.shortfalls set .qetl.job.stream.shortfalls,([] job:enlist jb; day:enlist day; why:enlist why);
    day}

/ Private: a snapshot was restored, so what was missing from the days before the one it opens no longer is - nor is an
/ earlier snapshot that would not restore. A loss of its own day stands: the snapshot opened that day, the loss came after.
/ @private
.qetl.job.stream.healed:{[jb]
    opened:0Wd^.qetl.job.stream.catching_day;
    delete from `.qetl.job.stream.shortfalls where job=jb, day<opened;
    .qetl.job.stream.unrestored::(enlist jb) _ .qetl.job.stream.unrestored;
    jb}

/ Private: what a catch-up could not replay for a job, as one text; "" for nothing.
/ @private
.qetl.job.stream.shortfall_text:{[jb]
    s:select day, why from .qetl.job.stream.shortfalls where job=jb;
    "; " sv {string[x],": ",y}'[s`day;s`why]}

/ Private: say that a replayed snapshot could not be restored, and gap the job for it.
/ @return 1b
/ @private
.qetl.job.stream.snapshot_lost:{[job;today;tbl;days]
    why:string .qetl.job.stream.unrestored job;
    .qetl.log.ch.err[`eod;"a carried snapshot was replayed but could not be restored - the state carried from before today is missing";
        (enlist[`job]!enlist job),`error`today`table!(why;today;tbl)];
    .qetl.job.stream.gap_short[job;"the snapshot on ",string[tbl]," could not be restored (",why,")",$[count days; "; ",days; ""]]}

/ Private: mark a job whose carried state is known to be short as gapped, with what an operator can do about it.
/ @return 1b
/ @private
.qetl.job.stream.gap_short:{[jb;why]
    why:"its carried state is incomplete: ",why,". Put back what is missing and restart the job, and it catches up; or take the state as it is, on ",
        string[.qetl.job.stream.def[jb]`procname],": .qetl.job.stream.accept_carry`",string[jb],". Until then it publishes no carry snapshot and moves no end-of-day marker";
    .qetl.log.ch.warn[`eod;"gapped - ",why;enlist[`job]!enlist jb];
    .qetl.stream_health.gap[jb;why];
    1b}

/ Take a gapped carrying job's state as it is: publish it as a snapshot into today's log, record yesterday as the last end
/ of day it saw, and let it carry on as healthy. FOR AN OPERATOR, in the job's own process, when what is missing will not
/ come back: `uqs status` and the job's log say which days that is. What is missing stays missing - book it as adjustments
/ - but nothing after it is lost, and a restart restores this snapshot rather than look for those days again. An empty
/ state is published too, as one blank row: today's log may still open with the snapshot that would not restore.
/ @param job the job's name
/ @return the reason the job was gapped, a string: what was accepted
/ @throws error when the job is not running here, carries nothing, is not gapped, is in the middle of a batch, or its state could not be published (it then stays gapped)
/ @eg .qetl.job.stream.accept_carry `no_such_job  ->  throws
.qetl.job.stream.accept_carry:{[job]
    if[not job in .qetl.job.stream.running; '"accept_carry: ",string[job]," is not running in this process"];
    if[not `carry in key .qetl.job.stream.def job; '"accept_carry: ",string[job]," carries no state - there is nothing to accept"];
    if[not job in key .qetl.stream_health.gapped; '"accept_carry: ",string[job]," is not gapped - its carried state is not known to be incomplete"];
    if[job in .qetl.job.stream.serial.busy; '"accept_carry: ",string[job]," is in the middle of a batch - call this again"];
    was:first .qetl.stream_health.gapped job;
    .qetl.stream_health.gapped::(enlist job) _ .qetl.stream_health.gapped;
    / the day before the plant's: the host's own where the plant could not say
    ok:.qetl.job.stream.serial.run[job;.qetl.job.stream.carry_across;(-1+.z.D^.qetl.job.stream.plant_day job;job;1b)];
    if[not 1b~ok;
        .qetl.stream_health.gapped[job]:enlist was;
        '"accept_carry: the state of ",string[job]," could not be published or its marker written, so it stays gapped - its log says why"];
    .qetl.log.ch.warn[`eod;"the carried state was accepted as it is by an operator";`job`accepted!(job;was)];
    was}

/ The keys of a transport that can recover a carrying job across an end of day.
.qetl.job.stream.recovery_keys:`earlier_days`plant_day`has_log

/ Judge a transport's recovery keys against a job (#1220). Only a job with
/ carry and replay needs them.
/ @param job the job's name
/ @param tr the transport, after connect
/ @return the job name
/ @throws error naming the recovery keys the transport lacks, when it has some but not all
/ @eg .qetl.job.stream.require_recovery[`fx_positions;.qetl.job.stream.recovery_keys!3#enlist {[x]}]  / `fx_positions
.qetl.job.stream.require_recovery:{[job;tr]
    d:.qetl.job.stream.def[job];
    if[not (`carry in key d) and d`replay; :job];
    present:.qetl.job.stream.recovery_keys inter key tr;
    if[count[present]=count .qetl.job.stream.recovery_keys; :job];
    if[count present;
        '"start: the transport for ",string[job]," has some recovery keys but not all - missing ",
            ", " sv string .qetl.job.stream.recovery_keys except present];
    / $[], not `and`: q evaluates both sides, and tr`recovery of a transport without it is a null
    if[$[`recovery in key tr; not tr`recovery; 0b]; :job];
    .qetl.log.ch.err[`eod;"this transport has none of earlier_days, plant_day and has_log, so a restart across an end of day will lose the state this job carries - give the transport all three, or state recovery:0b if it cannot recover";
        (enlist[`job]!enlist job),enlist[`transport_keys]!enlist key tr];
    job}

/ The day the plant's log is on - the log `subscribe` is about to replay (#1190).
/ The plant owns that fact; the job's own clock can disagree with it (another
/ host or zone, or a restart after midnight but before the plant's timer rolls
/ the log), and the logs replayed before and by `subscribe` must not overlap.
/ A transport with no `plant_day` falls back to the job's clock. A plant_day
/ that cannot say gives 0Nd, and the catch-ups then replay nothing and say so
/ (#3153): a guess at the plant's day replayed today's log twice.
/ @param tr the transport
/ @return a date
/ @eg .qetl.job.stream.plant_today ()!()  / no plant_day: the job's own clock
.qetl.job.stream.plant_today:{[tr] $[`plant_day in key tr; tr[`plant_day][]; .z.D]}

/ Private: a catch-up whose plant cannot say which day it is on replays nothing
/ (#3153): a guess at it (the host's .z.D) once replayed today's log twice.
/ @param job the job's name
/ @param lost what is lost, for the message
/ @return 0, the messages replayed
/ @private
.qetl.job.stream.no_plant_day:{[job;lost]
    .qetl.log.ch.err[`eod;"the plant cannot say which day it is on - the logs of the days this job was down across are not replayed, ",lost;enlist[`job]!enlist job];
    0}

/ Private: the transport's earlier_days, trapped (#3153). A log that cannot be
/ read is an ERROR naming the days and what is lost, never an empty replay: the
/ catch-ups then say the days are gone rather than call the job caught up.
/ @param job the job's name
/ @param tr the transport
/ @param tbls the tables to read
/ @param a the first day
/ @param b the last day
/ @param lost what is lost, for the message
/ @return (1b;messages), or (0b;error) after logging it
/ @private
.qetl.job.stream.read_earlier:{[job;tr;tbls;a;b;lost]
    r:.[{[tr;tbls;a;b] (1b;tr[`earlier_days][tbls;a;b])};(tr;tbls;a;b);{[e] (0b;e)}];
    if[not first r;
        .qetl.log.ch.err[`eod;"the logs of the days it was down across could not be read - ",lost;
            (enlist[`job]!enlist job),`first_day`through`error!(a;b;last r)]];
    r}

/ A carrying job's first start: record that it began on the plant's day `today`, as if it had seen the end of the day
/ before (#3506). The marker says "the state was complete as of this day's start", and a job starting for the first
/ time is - there was nothing to carry, so a book flat then plus the day's fills is the whole state. Without it a job
/ that ran its first day, then was down across the first end of day, restarted with NO marker: read as a first start
/ again, so neither catch_up nor missed_end_of_day said anything and the day it had run was gone. Written only when
/ there is no marker file at all - an unreadable one is not a first start (last_end_seen) - and never by a --once
/ run, which does not carry anything to the next.
/ @param job the job's name
/ @param today the plant's day (plant_today), null when the plant cannot say
/ @return 1b when the marker was written
/ @eg .qetl.job.stream.mark_first_start[`no_such_job;0Nd]  / 0b
.qetl.job.stream.mark_first_start:{[job;today]
    if[null today; :0b];
    if[.qetl.job.stream.once.active; :0b];
    / under the trap: a marker that cannot be written costs the marker, not the start
    @[{[day;j] p:.qetl.job.stream.carry_marker_path j;
        if[not ()~key hsym `$p; :0b];
        .qetl.job.bounded.state.durable_set[p;([] last_end_of_day:enlist day-1)]; 1b}[today];job;
        {[j;e] $[e like "status_dir:*"; ::; .qetl.log.ch.warn[`eod;"could not record the day this job first started on";(enlist[`job]!enlist j),enlist[`error]!enlist e]]; 0b}[job]]}  / no status directory: no state is kept at all, said nowhere

/ Before a carrying job replays today's log, rebuild what an end of day it
/ was down for left out (#1072). The snapshot is written by a job RUNNING at
/ the roll, so one down across it restarts into a log with none. The state
/ is the snapshot that opens the log of the day after the last end of day the
/ job saw, plus every fill since: so the logs from then to yesterday are
/ replayed first, in order, through the same handler (and with the same
/ `replaying` and muted publish) as today's. Correct however many days were
/ missed, because each log continues the one before it. Needs the transport's
/ optional `earlier_days`[tables; first day; last day], to the day BEFORE the
/ plant's own (`plant_day`), so the days replayed here and the log `subscribe`
/ replays never overlap (#1190). When the log of every missed day was
/ replayed (`has_log`), the job is marked `caught_up`: with no snapshot
/ anywhere, that state is a book that was flat at the marker plus every later
/ fill, and is complete (#1189). A missed day with no log is logged as an
/ ERROR naming it - earlier_days skips it, and a snapshot restored from the
/ first day's log would keep missed_end_of_day quiet (#2323). One without
/ earlier_days leaves missed_end_of_day to say what is lost.
/ .
/ Each missed day that is not wholly replayed is recorded (fall_short), and
/ missed_end_of_day gaps the job for it. A log cut off part way (the
/ transport's optional `log_fault`[day], a text, "" for none) is one: its whole
/ messages are replayed, and what followed them is gone. A missing log is none
/ when the plant was not running that day (plant_idle).
/ @param job the job's name
/ @param tr the transport
/ @param tbls the tables subscribed to
/ @param h the handler to replay through
/ @return how many messages were replayed
/ @eg .qetl.job.stream.catch_up[`fx_positions;()!();`executions`fx_position_open;{[t;x]}]  / a transport with no earlier_days: nothing to replay
.qetl.job.stream.catch_up:{[job;tr;tbls;h]
    / an unreadable marker leaves nothing to replay from: missed_end_of_day reports it (#2310)
    last_eod:@[.qetl.job.stream.last_end_seen;job;{[e] 0Nd}];
    today:.qetl.job.stream.plant_today[tr];
    .qetl.job.stream.plant_day[job]:today;
    if[null last_eod; :0];
    / a plant that cannot say its day: no guess, which once replayed today twice (#3153)
    if[null today; .qetl.job.stream.caught_up[job]:0b; :.qetl.job.stream.no_plant_day[job;"so the state it carried may lack them"]];
    .qetl.job.stream.catch_days[job;tr;tbls;h;last_eod;today;.qetl.job.stream.memory_days job]}

/ Private: catch_up from the day after `last_eod` to the one before `today`, with `memory` days before those for what the
/ job dedups against.
/ @return how many messages were replayed
/ @private
.qetl.job.stream.catch_days:{[job;tr;tbls;h;last_eod;today;memory]
    / a job's `memory` days of log are replayed even when no end of day was missed, to rebuild what it dedups against:
    / counted back from the first day it catches up, so a fill redelivered on that day is still known
    from_day:((last_eod+1)&today)-memory;
    if[(from_day>=today) or not `earlier_days in key tr; :0];
    / only what the carried state folds, and its snapshot: a missed day's other
    / tables (a book's market data) would be read into memory for nothing (#3153)
    tbls:distinct .qetl.job.stream.carry_inputs[job;tbls],(.qetl.job.stream.def[job]`carry)`table;
    lost:"none is replayed, and the state it carried lacks them";
    missed:(last_eod+1)+til 0|today-1+last_eod;
    / a log that cannot be read loses its day, and says so: never caught up (#3153)
    pre:$[from_day<=last_eod&today-1; .qetl.job.stream.read_earlier[job;tr;tbls;from_day;last_eod&today-1;lost]; (1b;())];
    if[not first pre; .qetl.job.stream.caught_up[job]:0b;
        .qetl.job.stream.fall_short[job;;"not replayed, as an earlier day's log could not be read (",last[pre],")"] each missed; :0];
    / one read per missed day: the end of each is applied to the state between them, as the running job's roll does
    r:{[job;tr;tbls;lost;d] .qetl.job.stream.read_earlier[job;tr;tbls;d;d;lost]}[job;tr;tbls;lost] each missed;
    if[not all first each r; .qetl.job.stream.caught_up[job]:0b;
        {[jb;d;r] .qetl.job.stream.fall_short[jb;d;$[first r; "not replayed, as another day's log could not be read"; "its log could not be read (",last[r],")"]]}[job]'[missed;r]; :0];
    .qetl.job.stream.judge_logs[job;tr;last_eod;today;missed];
    / the days up to the marker's are memory only: what they fold is emptied, as the state stood at the start of the day
    / after it - a snapshot in that day's log replaces it, and with none (a first start, a flat book) it was empty
    .qetl.job.stream.catching_day:from_day;
    {[h;m] h . m}[h] each last pre; if[from_day<=last_eod&today-1; .qetl.job.stream.empty_carry job];
    n:count[last pre]+.qetl.job.stream.replay_days[job;h;missed;last each r];
    .qetl.log.ch.info[`eod;"replayed the logs of the days it was down across, to rebuild the state it carried";
        (enlist[`job]!enlist job),`last_end_of_day`through`messages!(last_eod;today-1;n)];
    n}

/ Catch a job up to the day the plant is on NOW: what it was down across, and then, as long as the plant has rolled
/ meanwhile, the day that ended. A catch-up of several days takes a while, and the subscription that follows replays the
/ log of the plant's new day: the one between was replayed by neither, and nothing said so. The day reached is
/ .qetl.job.stream.plant_day[job], which rolled_in_start holds the subscription's log to.
/ @param job the job's name
/ @param tr the transport
/ @param tbls the tables subscribed to
/ @param h the handler to replay through
/ @return the plant's day the job is caught up to, 0Nd when the plant cannot say
/ @eg .qetl.job.stream.catch_up_to_plant[`fx_positions;()!();`executions`fx_position_open;{[t;x]}]  / today, with a transport that has no plant_day
.qetl.job.stream.catch_up_to_plant:{[job;tr;tbls;h]
    carries:.qetl.job.stream.carries job; restores:.qetl.job.stream.restores job;
    if[carries; .qetl.job.stream.catch_up[job;tr;tbls;h]];
    if[restores; .qetl.job.stream.catch_up_restore[job;tr;tbls;h]];
    / a carry whose marker says nothing has no day to go on from: missed_end_of_day, or rolled_in_start, says so
    known:$[carries; not null @[.qetl.job.stream.last_end_seen;job;{[e] 0Nd}]; restores];
    if[not known and `earlier_days in key tr; :.qetl.job.stream.plant_day job];
    / a null on either side (a plant that cannot say) ends it
    while[$[null day:.qetl.job.stream.plant_day job; 0b; day<now:.qetl.job.stream.plant_today tr];
        .qetl.log.ch.info[`eod;"the plant rolled while the job was catching up - replaying the day that ended too";`job`day`plant_day!(job;day;now)];
        $[carries; .qetl.job.stream.catch_days[job;tr;tbls;h;day-1;now;0];
            .qetl.job.stream.replay_day[job;tr;h] each .qetl.job.stream.catch_up_plan[job;tbls;now;day+til now-day]];
        .qetl.job.stream.plant_day[job]:now];
    .qetl.job.stream.plant_day job}

/ Does this job carry state (`carry`), with a replay to read its snapshot back?
/ @param job the job's name
/ @return a boolean
/ @eg .qetl.job.stream.carries `fx_positions  ->  1b
.qetl.job.stream.carries:{[job] d:.qetl.job.stream.def job; (d`replay) and `carry in key d}

/ After a job subscribed: did the log it replayed belong to a later day than the one it caught up to? Then the plant rolled
/ in between, and the day that ended is in neither. The new day's rows are applied by now, so it cannot be put in where it
/ belongs: the job is gapped, and a restart replays it. The day of that log is what `subscribe` returned, for a transport
/ that knows (torq_stream.q, run_stream.q's remote plant); else what it recorded, or the plant's day now.
/ @param job the job's name
/ @param tr the transport
/ @param day the day caught up to (catch_up_to_plant)
/ @param got what the transport's `subscribe` returned
/ @return 1b when the job was gapped
/ @eg .qetl.job.stream.rolled_in_start[`exec_bars;()!();0Nd;::]  ->  0b
.qetl.job.stream.rolled_in_start:{[job;tr;day;got]
    sub:$[-14h=type got; got; 0Nd];
    if[null sub; sub:.qetl.job.stream.plant_day job];
    if[null sub; sub:.qetl.job.stream.plant_today tr];
    .qetl.job.stream.plant_day[job]:$[null sub; day; sub];
    if[not (.qetl.job.stream.carries job) or .qetl.job.stream.restores job; :0b];
    if[(null day) or not day<sub; :0b];
    why:"the plant's day ",(" " sv string day+til sub-day)," ended while it was starting, after it had read the earlier days and before it subscribed, so the rows of it are not applied. ",
        .qetl.job.stream.gap_advice[job],". Until then it publishes no carry snapshot and moves no end-of-day marker";
    .qetl.log.ch.err[`eod;"the plant rolled during the start - ",why;`job`caught_up_to`subscribed_on!(job;day;sub)];
    had:$[job in key .qetl.stream_health.gapped; (first .qetl.stream_health.gapped job),"; also "; ""];
    .qetl.job.stream.gap_rolled[job;had,why];
    1b}

/ Mark a job that missed an end of day as gapped, and hold back what it would publish wrong for it: a bars job's windows
/ of the missed day, in the day they close in rather than the day they belong to; a rolling job's that reach across the
/ missed rows, understated.
/ @param job the job's name
/ @param why the reason, a string
/ @return the job's name
/ @eg .qetl.job.stream.gap_rolled[`eg_rolled_job;"missed a roll"]  ->  `eg_rolled_job
.qetl.job.stream.gap_rolled:{[job;why]
    .qetl.stream_health.gap[job;why];
    if[job in key .qetl.job.stream.bars.registry; .qetl.job.stream.bars.withhold_rolled job];
    if[job in key .qetl.job.stream.rolling.registry; .qetl.job.stream.rolling.withhold_rolled job];
    job}

/ Private: say, and record (fall_short), which of the days a catch-up replays had no log or only part of one, and whether the
/ job is caught up: every missed day had a log, or the plant did not run on it.
/ @private
.qetl.job.stream.judge_logs:{[job;tr;last_eod;today;missed]
    if[(`has_log in key tr) and count missed;
        missing:missed where not tr[`has_log] each missed;
        idle:.qetl.job.stream.plant_idle[job;tr;last_eod;today;missing];
        if[count idle; .qetl.log.ch.info[`eod;"no log for some of the days it was down across, and no job of this stack was up on them - the plant did not run";`job`days!(job;idle)]];
        missing:missing except idle;
        .qetl.job.stream.caught_up[job]:0=count missing;
        if[count missing;
            .qetl.log.ch.err[`eod;"no log for some of the days it was down across - the state it carried lacks their fills";
                (enlist[`job]!enlist job),`last_end_of_day`through`missing!(last_eod;today-1;missing)];
            .qetl.job.stream.fall_short[job;;"no log"] each missing]];
    if[(`log_fault in key tr) and count missed;
        faults:@[tr`log_fault;;{[e] "its log could not be checked (",e,")"}] each missed;
        if[count torn:where 0<count each faults;
            .qetl.log.ch.err[`eod;"the log of a day it was down across is cut off - only the messages before the cut are replayed, and the state it carried lacks the rest";
                (enlist[`job]!enlist job),`days`faults!(missed torn;faults torn)];
            .qetl.job.stream.fall_short[job]'[missed torn;faults torn]]];
    }

/ Private: replay each missed day's messages through the handler, then end that day for the state.
/ @return how many messages
/ @private
.qetl.job.stream.replay_days:{[job;h;days;msgs]
    {[job;h;d;m] .qetl.job.stream.catching_day:d; {[h;m] h . m}[h] each m; .qetl.job.stream.replayed_day_end[job;d]}[job;h]'[days;msgs];
    .qetl.job.stream.catching_day:0Nd;
    count raze msgs}

/ Private: which of the days with no log are days the plant did not run on, so nothing is missing for them. Told only
/ on evidence, for a log that was deleted looks the same: the uptime records of this stack's streaming jobs
/ (.qetl.uptime) reach back before the day and none was up on it, and a log older than the day is still there, so it is
/ not one an age limit cleared. A session of this job's own that runs past the end of the day proves the opposite: up and
/ subscribed when the plant ended a day, it would have seen that end and moved its marker. The plant ended none - the
/ host was suspended, say.
/ @param jb the job
/ @param tr the transport
/ @param last_eod the last end of day the job saw
/ @param today the plant's day
/ @param days the days with no log
/ @return those of days the plant did not run on
/ @private
.qetl.job.stream.plant_idle:{[jb;tr;last_eod;today;days]
    if[0=count days; :days];
    s:@[{[unused] .qetl.uptime.attach[]; .qetl.uptime.sessions[]};::;{[e] ()}];
    if[0=count s; :0#days];
    / where the plant's days begin: a roll at 17:00 New York is not midnight here
    start:$[`plant_roll in key tr; @[{x[]};tr`plant_roll;{[e] 0Np}]; 0Np];
    if[null start; start:`timestamp$today];
    days where {[jb;s;tr;start;today;last_eod;d]
        back:1D*(today-d); lo:start-back;
        / an hour in from each end: the roll moves by that when the clocks change
        up:any ((s`started_at)<lo+0D23) and ((s`last_seen)>lo+0D01) and not (jb=s`job) and (s`last_seen)>lo+0D25;
        (not up) and (lo>min s`started_at) and any tr[`has_log] each last_eod+til d-last_eod}[jb;s;tr;start;today;last_eod] each days}

/ What is wrong with a plant log a catch-up reads: "" for a whole one or none at all, else that it is cut off, and after
/ how many messages. .qetl.tick.replay reads the messages before the cut and says so in a WARN, which no caller sees.
/ @param path the log file, as an hsym
/ @return a string
/ @eg .qetl.job.stream.log_fault `:/nonexistent/log  ->  ""
.qetl.job.stream.log_fault:{[path]
    if[()~key path; :""];
    n:-11!(-2;path);
    $[-7h=type n; ""; "its log ",(1_string path)," is cut off after ",string[first n]," whole message(s)"]}

/ Private: what the running job's end of day does to its state, for a day catch_up replayed: its on_endofday (an
/ order book drops the orders that ended). A job down across the roll never ran it, so the next day's log was
/ applied to the previous day's ended orders, and a ClOrdID it reused was refused as already terminal. Its publishing
/ is muted for the replay. A failure is logged, as the live end of day logs it, and the job is not caught up.
/ @private
.qetl.job.stream.replayed_day_end:{[job;d]
    if[not `on_endofday in key .qetl.job.stream.def job; :()];
    .[{[f;d] f d; ::};(.qetl.job.stream.def[job]`on_endofday;d);{[job;d;e] .qetl.log.ch.err[`eod;"on_endofday failed while replaying a day the job was down across";(enlist[`job]!enlist job),`date`error!(d;e)]; .qetl.job.stream.caught_up[job]:0b; .qetl.job.stream.fall_short[job;d;"its end of day failed (",e,")"]}[job;d]]}

/ Private: a carrying job's state, emptied as it stands at the start of a day no snapshot opened, and nothing recorded
/ for one to re-apply. What it dedups against is other state, and kept.
/ @private
.qetl.job.stream.empty_carry:{[job]
    v:` sv (.qetl.job.stream.def[job]`ns),(.qetl.job.stream.def[job][`carry])`state;
    v set 0#get v;
    .qetl.job.stream.carry_log[job]:(`recording;0;();0Np);
    / nor does a snapshot of those days that would not restore
    .qetl.job.stream.unrestored::(enlist job) _ .qetl.job.stream.unrestored;
    }

/ After a carrying job's replay, say whether it found no snapshot because
/ it missed an end of day (#1072). The snapshot is written by a job RUNNING
/ at the roll; one down across it leaves the new day's log without one, and
/ the restart rebuilds from that day's fills alone - every position carried
/ from before is missing. A first start (no marker) and a flat book at the
/ last end of day (marker for yesterday, nothing to snapshot) are not that,
/ and pass quietly. After catch_up has replayed the earlier days a snapshot
/ is found and this is quiet; so is a catch_up that read every log from the day
/ after the marker, snapshot or not (#1189: the book was flat at the marker).
/ It speaks when that log could not be read (a transport without earlier_days
/ or has_log, or logs since cleared), when the marker itself cannot be
/ (#2310), and when a snapshot was replayed but could not be restored (#2893).
/ A job it speaks for is GAPPED (gap_short): so is one whose first missed day opened
/ with a snapshot but a later one was not wholly replayed, which catch_up has logged.
/ @param job the job's name
/ @param today the date the replayed log is for (the plant's, see plant_today)
/ @return 1b when the carried state is missing rows, after logging it as an ERROR
/ @eg .qetl.job.stream.missed_end_of_day[`fx_positions;.z.D]
.qetl.job.stream.missed_end_of_day:{[job;today]
    tbl:.qetl.job.stream.def[job][`carry]`table; days:.qetl.job.stream.shortfall_text job;
    / a snapshot that arrived and could not be restored is missing state whatever the marker says (#2893)
    if[job in key .qetl.job.stream.unrestored; :.qetl.job.stream.snapshot_lost[job;today;tbl;days]];
    / whole but for a day after the snapshot restored, or one whose end of day failed: catch_up has logged it
    found:(first $[job in key .qetl.job.stream.carry_log; .qetl.job.stream.carry_log job; enlist `none]) in `restored`restored_full;
    if[found or $[job in key .qetl.job.stream.caught_up; .qetl.job.stream.caught_up job; 0b]; :$[count days; .qetl.job.stream.gap_short[job;days]; 0b]];
    r:@[{(1b;.qetl.job.stream.last_end_seen[x])};job;{(0b;x)}];
    / no marker, or no status directory to keep one in: as far as can be told a first start, with nothing it is known to have carried
    fresh:$[first r; null last r; (last r) like "status_dir:*"];
    if[null today; .qetl.log.ch.err[`eod;"replayed with no carried snapshot, and the plant cannot say which day it is on - whether an end of day was missed cannot be told, so the state carried from before today may be missing";
            (enlist[`job]!enlist job),enlist[`table]!enlist tbl];
        :$[fresh; 1b; .qetl.job.stream.gap_short[job;"the plant cannot say which day it is on, so whether an end of day was missed cannot be told"]]];
    if[not first r; .qetl.log.ch.err[`eod;"replayed with no carried snapshot, and the marker of the last end of day this job saw cannot be read - whether it missed one cannot be told, so the state carried from before today may be missing";
            (enlist[`job]!enlist job),`error`today`table!(last r;today;tbl)];
        :$[fresh; 1b; .qetl.job.stream.gap_short[job;"the marker of the last end of day it saw cannot be read (",last[r],"), so the days it was down across cannot be told"]]];
    last_eod:last r; if[(null last_eod) or last_eod>=today-1; :0b];
    .qetl.log.ch.err[`eod;"replayed with no carried snapshot, and the last end of day this job saw was before yesterday - it was down at an end of day, so the state carried from before today is missing, and no earlier log held it";
        (enlist[`job]!enlist job),`last_end_of_day`today`table!(last_eod;today;tbl)];
    .qetl.job.stream.gap_short[job;$[count days; days; "the last end of day it saw was ",string[last_eod],", and the days since were not replayed"]]}

/ The replay of a job's log is over: forget what its carry recorded and
/ whether it caught up.
/ @param job the job's name
/ @return the job's name
/ @eg .qetl.job.stream.replayed[`fx_positions]  ->  `fx_positions
.qetl.job.stream.replayed:{[job]
    .qetl.job.stream.carry_log::(enlist job) _ .qetl.job.stream.carry_log;
    .qetl.job.stream.caught_up::(enlist job) _ .qetl.job.stream.caught_up;
    .qetl.job.stream.unrestored::(enlist job) _ .qetl.job.stream.unrestored;
    jb:job; delete from `.qetl.job.stream.shortfalls where job=jb;
    .qetl.job.stream.catching_day:0Nd;
    job}

/ ------------------------------------------------------ RESTORE_FROM JOBS

/ Where a job that restores from its output records the last plant day it ran
/ on (#2854), beside the carry marker.
/ @param job the job's name
/ @return the file path
/ @eg .qetl.job.stream.day_marker_path `exec_bars
.qetl.job.stream.day_marker_path:{[job] (.qetl.job.bounded.state.lock_dir[]),"/ran_",string job}

/ The last plant day a job that restores from its output ran on, 0Nd when
/ none was recorded (a first start).
/ @param job the job's name
/ @return a date, or 0Nd
/ @throws error when the marker and its .bak are both unreadable
/ @eg .qetl.job.stream.last_day_ran `nothing_ran_as_this
.qetl.job.stream.last_day_ran:{[job]
    p:.qetl.job.stream.day_marker_path[job];
    if[()~key hsym `$p; :0Nd];
    first (.qetl.job.bounded.state.durable_get p)`day}

/ Record the plant day a job that restores from its output is running on: at
/ start, once its replay is done, and at each end of day it closed, the day
/ after. Never stops the job: a marker that cannot be written is a warning.
/ @param job the job's name
/ @param day the plant's day
/ @return 1b when it was written
/ @eg .qetl.job.stream.mark_day_ran[`eg_job;0Nd]  ->  0b
.qetl.job.stream.mark_day_ran:{[job;day]
    if[(null day) or job in key .qetl.stream_health.gapped; :0b];
    / a one-row table, not a bare date: PeachQ cannot read a `set atom back
    @[{[day;j] .qetl.job.bounded.state.durable_set[.qetl.job.stream.day_marker_path[j];([] day:enlist day)]; 1b}[day];job;
        {[j;e] .qetl.log.ch.warn[`eod;"could not record the day it ran on";(enlist[`job]!enlist j),enlist[`error]!enlist e]; 0b}[job]]}

/ Does this job rebuild from its own output (restore_from), without a carry,
/ and so keep the day marker?
/ @param job the job's name
/ @return a boolean
/ @eg .qetl.job.stream.restores `exec_bars  ->  1b
.qetl.job.stream.restores:{[job] d:.qetl.job.stream.def job; (d`replay) and (0<count d`restore_from) and not `carry in key d}

/ Before a job that restores from its output replays today's log, replay the
/ logs of the days since the last one it ran on (#2854): from that day itself,
/ whose windows it may have held open when it stopped, to yesterday, through
/ the same handler and with publish muted, as today's. A bars job then holds
/ the open windows of the day that ended - its replayed bars evict the closed
/ ones - and its first tick publishes them. A transport without earlier_days
/ cannot, and that is logged as an ERROR naming the days; so is a missed day
/ with no log, and a day whose log cannot be read (the others are replayed).
/ .
/ ONE DAY AT A TIME (#3372): each day is read, replayed and let go before the
/ next, so a job down for days never holds more than one day's log - the
/ order is the same, since each transport returns a span day by day. A
/ rolling job reads its input only on the days a point it still catches up
/ can reach (rolling.catch_up_days); on the earlier ones it reads only its own
/ output, to learn what it last published.
/ @param job the job's name
/ @param tr the transport
/ @param tbls the tables subscribed to
/ @param h the handler to replay through
/ @return how many messages were replayed
/ @eg .qetl.job.stream.catch_up_restore[`eg_job;()!();`executions`exec_bars;{[t;x]}]  ->  0
.qetl.job.stream.catch_up_restore:{[job;tr;tbls;h]
    r:@[{(1b;.qetl.job.stream.last_day_ran x)};job;{(0b;x)}];
    today:.qetl.job.stream.plant_today[tr];
    if[not first r;
        .qetl.log.ch.err[`eod;"the marker of the last day this job ran on cannot be read - whether it was down across an end of day cannot be told, so windows of an earlier day may never be published";
            (enlist[`job]!enlist job),`error`today!(last r;today)];
        :0];
    .qetl.job.stream.plant_day[job]:today;
    if[null last_day:last r; :0];
    if[null today; :.qetl.job.stream.no_plant_day[job;"so windows of an earlier day may never be published"]];
    from_day:last_day&today-.qetl.job.stream.memory_days job;
    if[from_day>=today; :0];
    if[not `earlier_days in key tr;
        if[last_day<today; .qetl.log.ch.err[`eod;"down across an end of day, and this transport cannot replay earlier days - what the job held open of those days is never published";
            (enlist[`job]!enlist job),`last_day_ran`today!(last_day;today)]];
        :0];
    days:from_day+til today-from_day;
    if[`has_log in key tr;
        if[count missing:days where (days>=last_day) and not tr[`has_log] each days;
            .qetl.log.ch.err[`eod;"no log for some of the days it was down across - what it held open of them is never published";
                (enlist[`job]!enlist job),`last_day_ran`through`missing!(last_day;today-1;missing)]]];
    plan:.qetl.job.stream.catch_up_plan[job;tbls;today;days];
    n:sum .qetl.job.stream.replay_day[job;tr;h] each plan;
    .qetl.log.ch.info[`eod;"replayed the logs of the days it was down across, to rebuild what it held open";
        (enlist[`job]!enlist job),`last_day_ran`through`messages`input_from!(last_day;today-1;n;first (plan[;0] where 0<count each plan[;1]),0Nd)];
    n}

/ Private: what catch_up_restore reads on each day (#3372) - every table, but for a rolling job only its own output
/ on the days before those whose input a point it still catches up can reach (rolling.catch_up_days).
/ @param job the job's name
/ @param tbls the tables subscribed to
/ @param today the plant's day
/ @param days the days to catch up, oldest first
/ @return a list of (day; tables to read on it)
/ @private
.qetl.job.stream.catch_up_plan:{[job;tbls;today;days]
    if[not job in .qetl.job.stream.rolling.defined[]; :{[tbls;dt] (dt;tbls)}[tbls] each days];
    own:tbls inter (.qetl.job.stream.def job)`restore_from;
    near:today-.qetl.job.stream.rolling.catch_up_days job;
    {[tbls;own;near;dt] (dt;$[dt<near; own; tbls])}[tbls;own;near] each days}

/ Private: read one earlier day's log of the tables wanted and replay it through the handler, then let it go
/ (#3372). A day that cannot be read is logged by read_earlier, and replays nothing.
/ @param job the job's name
/ @param tr the transport
/ @param h the handler
/ @param day_want (the day; the tables to read on it)
/ @return how many messages were replayed
/ @private
.qetl.job.stream.replay_day:{[job;tr;h;day_want]
    dt:first day_want; want:last day_want;
    if[0=count want; :0];
    r:.qetl.job.stream.read_earlier[job;tr;want;dt;dt;"what it held open of that day is never published"];
    if[not first r; :0];
    {[h;m] h . m}[h] each msgs:last r;
    count msgs}

\d .
