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
.qetl.job.stream.carry_end_of_day:{[dt;j]
    if[j in key .qetl.stream_health.gapped; .qetl.log.ch.warn[`eod;"no carry snapshot and no end-of-day marker: the job missed an end of day and must be restarted";`job`date!(j;dt)]; :0b];
    ok:@[{.qetl.job.stream.snapshot x; 1b};j;{[dt;j;e] .qetl.log.ch.err[`eod;"carry snapshot failed";(enlist[`job]!enlist j),`date`error!(dt;e)]; 0b}[dt;j]];
    if[not ok; :0b];
    / A one-row table, not a bare date: PeachQ cannot read a `set atom back.
    @[{[dt;j] .qetl.job.bounded.state.durable_set[.qetl.job.stream.carry_marker_path[j];([] last_end_of_day:enlist dt)]; 1b}[dt];j;
        {[j;e] .qetl.log.ch.warn[`eod;"could not record the end of day it carried";(enlist[`job]!enlist j),enlist[`error]!enlist e]; 0b}[j]]}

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
    if[null last_eod; :0];
    / a plant that cannot say its day: no guess, which once replayed today twice (#3153)
    if[null today; .qetl.job.stream.caught_up[job]:0b; :.qetl.job.stream.no_plant_day[job;"so the state it carried may lack them"]];
    / a job's `memory` days of log are replayed even when no end of day was missed, to rebuild what it dedups against:
    / counted back from the first day it catches up, so a fill redelivered on that day is still known
    from_day:((last_eod+1)&today)-.qetl.job.stream.memory_days job;
    if[(from_day>=today) or not `earlier_days in key tr; :0];
    / only what the carried state folds, and its snapshot: a missed day's other
    / tables (a book's market data) would be read into memory for nothing (#3153)
    tbls:distinct .qetl.job.stream.carry_inputs[job;tbls],(.qetl.job.stream.def[job]`carry)`table;
    lost:"none is replayed, and the state it carried lacks them";
    / a log that cannot be read loses its day, and says so: never caught up (#3153)
    pre:$[from_day<=last_eod&today-1; .qetl.job.stream.read_earlier[job;tr;tbls;from_day;last_eod&today-1;lost]; (1b;())];
    if[not first pre; .qetl.job.stream.caught_up[job]:0b; :0];
    / one read per missed day: the end of each is applied to the state between them, as the running job's roll does
    r:{[job;tr;tbls;lost;d] .qetl.job.stream.read_earlier[job;tr;tbls;d;d;lost]}[job;tr;tbls;lost] each missed:(last_eod+1)+til 0|today-1+last_eod;
    if[not all first each r; .qetl.job.stream.caught_up[job]:0b; :0];
    if[(`has_log in key tr) and today>last_eod+1;
        days:(last_eod+1)+til today-1+last_eod;
        missing:days where not tr[`has_log] each days;
        .qetl.job.stream.caught_up[job]:0=count missing;
        if[count missing;
            .qetl.log.ch.err[`eod;"no log for some of the days it was down across - the state it carried lacks their fills";
                (enlist[`job]!enlist job),`last_end_of_day`through`missing!(last_eod;today-1;missing)]]];
    / the days up to the marker's are memory only: what they fold is emptied, as the state stood at the start of the day
    / after it - a snapshot in that day's log replaces it, and with none (a first start, a flat book) it was empty
    {[h;m] h . m}[h] each last pre; if[from_day<=last_eod&today-1; .qetl.job.stream.empty_carry job];
    n:count[last pre]+.qetl.job.stream.replay_days[job;h;missed;last each r];
    .qetl.log.ch.info[`eod;"replayed the logs of the days it was down across, to rebuild the state it carried";
        (enlist[`job]!enlist job),`last_end_of_day`through`messages!(last_eod;today-1;n)];
    n}

/ Private: replay each missed day's messages through the handler, then end that day for the state.
/ @return how many messages
/ @private
.qetl.job.stream.replay_days:{[job;h;days;msgs]
    {[job;h;d;m] {[h;m] h . m}[h] each m; .qetl.job.stream.replayed_day_end[job;d]}[job;h]'[days;msgs];
    count raze msgs}

/ Private: what the running job's end of day does to its state, for a day catch_up replayed: its on_endofday (an
/ order book drops the orders that ended). A job down across the roll never ran it, so the next day's log was
/ applied to the previous day's ended orders, and a ClOrdID it reused was refused as already terminal. Its publishing
/ is muted for the replay. A failure is logged, as the live end of day logs it, and the job is not caught up.
/ @private
.qetl.job.stream.replayed_day_end:{[job;d]
    if[not `on_endofday in key .qetl.job.stream.def job; :()];
    .[{[f;d] f d; ::};(.qetl.job.stream.def[job]`on_endofday;d);{[job;d;e] .qetl.log.ch.err[`eod;"on_endofday failed while replaying a day the job was down across";(enlist[`job]!enlist job),`date`error!(d;e)]; .qetl.job.stream.caught_up[job]:0b}[job;d]]}

/ Private: a carrying job's state, emptied as it stands at the start of a day no snapshot opened, and nothing recorded
/ for one to re-apply. What it dedups against is other state, and kept.
/ @private
.qetl.job.stream.empty_carry:{[job]
    v:` sv (.qetl.job.stream.def[job]`ns),(.qetl.job.stream.def[job][`carry])`state;
    v set 0#get v;
    .qetl.job.stream.carry_log[job]:(`recording;0;();0Np);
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
/ @param job the job's name
/ @param today the date the replayed log is for (the plant's, see plant_today)
/ @return 1b when an end of day was missed, after logging it as an ERROR
/ @eg .qetl.job.stream.missed_end_of_day[`fx_positions;.z.D]
.qetl.job.stream.missed_end_of_day:{[job;today]
    / a snapshot that arrived and could not be restored is missing state whatever the marker says (#2893)
    if[job in key .qetl.job.stream.unrestored;
        .qetl.log.ch.err[`eod;"a carried snapshot was replayed but could not be restored - the state carried from before today is missing, and the next end of day would carry the loss forward";
            (enlist[`job]!enlist job),`error`today`table!(string .qetl.job.stream.unrestored job;today;.qetl.job.stream.def[job][`carry]`table)];
        :1b];
    if[(first $[job in key .qetl.job.stream.carry_log; .qetl.job.stream.carry_log job; enlist `none]) in `restored`restored_full; :0b];
    if[job in key .qetl.job.stream.caught_up; if[.qetl.job.stream.caught_up job; :0b]];
    if[null today;
        .qetl.log.ch.err[`eod;"replayed with no carried snapshot, and the plant cannot say which day it is on - whether an end of day was missed cannot be told, so the state carried from before today may be missing";
            (enlist[`job]!enlist job),enlist[`table]!enlist .qetl.job.stream.def[job][`carry]`table];
        :1b];
    r:@[{(1b;.qetl.job.stream.last_end_seen[x])};job;{(0b;x)}];
    if[not first r;
        .qetl.log.ch.err[`eod;"replayed with no carried snapshot, and the marker of the last end of day this job saw cannot be read - whether it missed one cannot be told, so the state carried from before today may be missing";
            (enlist[`job]!enlist job),`error`today`table!(last r;today;.qetl.job.stream.def[job][`carry]`table)];
        :1b];
    last_eod:last r;
    if[(null last_eod) or last_eod>=today-1; :0b];
    .qetl.log.ch.err[`eod;"replayed with no carried snapshot, and the last end of day this job saw was before yesterday - it was down at an end of day, so the state carried from before today is missing, and no earlier log held it";
        (enlist[`job]!enlist job),`last_end_of_day`today`table!(last_eod;today;.qetl.job.stream.def[job][`carry]`table)];
    1b}

/ The replay of a job's log is over: forget what its carry recorded and
/ whether it caught up.
/ @param job the job's name
/ @return the job's name
/ @eg .qetl.job.stream.replayed[`fx_positions]  ->  `fx_positions
.qetl.job.stream.replayed:{[job]
    .qetl.job.stream.carry_log::(enlist job) _ .qetl.job.stream.carry_log;
    .qetl.job.stream.caught_up::(enlist job) _ .qetl.job.stream.caught_up;
    .qetl.job.stream.unrestored::(enlist job) _ .qetl.job.stream.unrestored;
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
    last_day:last r;
    if[null last_day; :0];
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
