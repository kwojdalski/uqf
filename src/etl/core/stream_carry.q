/ stream_carry.q - state a streaming job carries across days and restarts
/ (#963): its declaration check, the handler that routes the carry table's
/ batches, the recording a replay keeps and the snapshot end of day publishes.
/ .
/ The same namespace as stream_job.q, which calls these from `define`,
/ `start` and `end_of_day`; loaded straight after it. Split out of it for
/ size alone (q-module-size); what is recovered when a carrying job was down
/ across an end of day is stream_carry_recovery.q.

\d .

/ ------------------------------------------------------------ CARRY
/ .
/ State a job carries across days and restarts (#963): a position book, say.
/ The job declares it - carry:`state`table!(`book;`position_open) - and the
/ shell does the rest, so no job hand-builds recovery again (#960 was two
/ jobs getting that wrong together):
/ .
/   at end of day   end_of_day publishes the state onto `table`, after the
/                   plant has rolled its log: it opens the new day's log.
/                   Each row carries `carried_to`, the plant `time` of the
/                   last batch the state had applied (#1015).
/   on replay       batches are applied as they come, and also recorded
/                   until the snapshot arrives. The state is then SET from
/                   it and the recorded rows later than its `carried_to`
/                   applied again: the plant tells the job its day ended
/                   asynchronously, so a batch can be logged ahead of the
/                   snapshot that live it was applied after. Exact for any
/                   state, lot order included, however late the snapshot.
/   live            the snapshot is this job's own echo, and is ignored.
/ .
/   down at the   a job that was down across an end of day restarts into a log
/   roll          with no snapshot; catch_up (stream_carry_recovery.q) first
/                 replays the logs since the last end of day it saw (#1072).
/ .
/ A carry may declare `keep`, a function of the state's rows (unkeyed) returning the
/ rows a snapshot carries: the snapshot publishes only those, and a restore keeps only
/ those of what it reads, so a snapshot published before the job declared it is read
/ the same way (#3429: order_lifecycle drops its ended orders at end of day, after the
/ snapshot, and a restart restored them).
/ .
/ A carry may declare `seen`, the job's keyed table of what it already applied (its dedup
/ ledger): a restore then judges each recorded batch against the entries the job held when
/ the batch arrived. Without it a repeat the live job dropped is applied again once the
/ ledger has forgotten it. A job that keeps such a ledger must declare it.
/ .
/ What a recording holds is capped (`cap` rows, default 100000), because a
/ log with no snapshot - an empty book yesterday - is recorded to its end.
/ Only the batches of the tables the state folds are recorded - the carry's
/ `inputs`, every subscribed table when it names none (#3153): a book's market
/ data marks its fills but never changes it, and recorded it filled the cap.
/ A snapshot that arrives after the cap was hit is logged as an error: the
/ rows dropped are missing from the restored state, and that is never silent.

/ Every carry's recording during a replay: job -> (status; rows held;
/ batches), status `recording, `full once the cap was hit, `restored.
.qetl.job.stream.carry_log:(`symbol$())!()

/ job -> 1b once catch_up replayed the log of the day after the job's last end
/ of day (#1189): the state is then complete even though no log held a snapshot.
.qetl.job.stream.caught_up:(`symbol$())!`boolean$()

/ job -> the plant `time` of the last batch its carried state applied.
.qetl.job.stream.carried_to:(`symbol$())!`timestamp$()

/ job -> why its carried snapshot, replayed, could not be (wholly) restored (#2893):
/ what missed_end_of_day reports once the replay is over. Cleared with the
/ replay's other records (`replayed`).
.qetl.job.stream.unrestored:(`symbol$())!`symbol$()

/ Private: refuse a malformed carry, naming it.
/ @private
.qetl.job.stream.check_carry:{[job;decl;replays]
    c:decl`carry;
    who:"define: ",string[job],"'s carry";
    if[not 99h=type c; 'who," must be a dict of state and table"];
    if[count `state`table except key c; 'who," needs state (the variable it carries) and table (where its snapshot goes)"];
    if[not -11h=type c`state; 'who,"'s state must be the name of a variable in the job's namespace"];
    if[not (c`table) in (),decl`outputs; 'who,"'s table ",string[c`table]," must be one the job publishes"];
    if[not replays; 'who," needs replay 1b - the snapshot is read back by a replay"];
    .qetl.declared.refuse_unknown[who;"a carry";c;`state`table`cap`inputs`keep`seen];
    if[$[`keep in key c; not .qetl.declared.callable c`keep; 0b]; 'who,"'s keep must be a function of the state's rows, returning the rows a snapshot carries"];
    if[`inputs in key c;
        if[not $[11h=abs type c`inputs; 0<count c`inputs; 0b]; 'who,"'s inputs must be a symbol list: the tables whose batches change ",string[c`state]];
        if[count stray:((),c`inputs) except (),decl`subscribe_to;
            'who,"'s inputs names ",(", " sv string stray),", which the job does not subscribe to"]];
    / the ledger a restore must judge each re-applied batch against: a keyed table in the job's namespace whose key columns are columns of the inputs' batches
    if[`seen in key c;
        if[not -11h=type c`seen; 'who,"'s seen must be the name of a keyed table in the job's namespace"];
        if[not (c`seen) in key decl`ns; 'who,"'s seen names ",string[c`seen],", which ",string[decl`ns]," does not define"];
        if[not 99h=type get ` sv decl[`ns],c`seen; 'who,"'s seen ",string[c`seen]," must be a keyed table"]];
    if[$[`cap in key c; not (-7h=type c`cap) and 0<c`cap; 0b]; 'who,"'s cap must be a positive long, the rows a replay may hold"];
    / as `state` is checked: a name that is not there fails every end of day's snapshot (#2859)
    if[not (c`state) in key decl`ns; 'who,"'s state names ",string[c`state],", which ",string[decl`ns]," does not define"];
    }

/ The handler a job's batches go through: its guarded on_batch, behind its
/ carry when it declares one. What start subscribes with, and what a test
/ replays through.
/ @param job the job's name
/ @return a function of (table;rows)
/ @eg .qetl.job.stream.handler[`fx_positions]
.qetl.job.stream.handler:{[job]
    h:.qetl.job.stream.guarded[job;.qetl.job.stream.def[job]`on_batch];
    $[`carry in key .qetl.job.stream.def job; .qetl.job.stream.carried[job;h;;]; h]}

/ Private: route one batch for a job that carries state.
/ @private
.qetl.job.stream.carried:{[job;h;t;x]
    c:.qetl.job.stream.def[job]`carry;
    if[t=c`table;
        / counted and logged as guarded counts an on_batch, then re-raised for the
        / replay to quarantine: the batch that holds the whole carried state must
        / not be the one failure nothing counts (#2893)
        if[.qetl.job.stream.replaying;
            .[.qetl.job.stream.restore;(job;h;x);{[job;t;e]
                .qetl.job.stream.unrestored[job]:`$e;
                .[.qetl.stream_health.record;(job;0b;e);::];
                .[{.qetl.log.ch.err[`eod;y;(enlist[`job]!enlist x),z]};(job;"carried snapshot could not be restored";`table`error!(t;e));::];
                'e}[job;t]]];
        :()];
    pre:$[.qetl.job.stream.replaying and t in .qetl.job.stream.carry_inputs[job;t]; .qetl.job.stream.seen_before[job;x]; ()];
    h[t;x];
    if[(`time in cols x) and count x; .qetl.job.stream.carried_to[job]:max (.qetl.job.stream.carried_to job;max x`time)];
    / only a table the carried state folds: another one's rows are already applied, and
    / recorded they spent the cap the state's own batches need (#3153)
    if[.qetl.job.stream.replaying and t in .qetl.job.stream.carry_inputs[job;t]; .qetl.job.stream.record[job;t;x;pre]];
    }

/ Private: the entries of a carry's `seen` ledger that a batch's identities already hold, before the batch is applied:
/ what the job knew of these rows when it judged them, which a restore cannot rebuild - the ledger forgets by the newest row's
/ time, so by restore time a repeat the live job dropped may be pruned. Only the identities already seen are kept, so a
/ recording holds one entry per redelivery, not a copy of the ledger. () when there is none, or the carry declares no `seen`.
/ @private
.qetl.job.stream.seen_before:{[job;x]
    c:.qetl.job.stream.def[job]`carry;
    if[not `seen in key c; :()];
    s:get ` sv (.qetl.job.stream.def[job]`ns),c`seen;
    / a batch of another table (a carry with no `inputs` also records its job's own replayed output) has none of the ledger's key columns
    if[not all (keys s) in cols x; :()];
    ids:(keys s)#0!x;
    r:ids,'s ids;
    $[count r:select from r where not null time; (keys s) xkey r; ()]}

/ The tables whose batches change a job's carried state (#3153): its carry's
/ `inputs`, or when it declares none every table but the snapshot's. A replay
/ records only their batches for the snapshot to re-apply, and a catch-up reads
/ only their logs (and the snapshot's) of the days the job missed.
/ @param job the job's name
/ @param tbls the tables in question
/ @return those of tbls the carried state folds
/ @eg .qetl.job.stream.carry_inputs[`posbook;`executions`market_data]  ->  ,`executions
.qetl.job.stream.carry_inputs:{[job;tbls]
    c:.qetl.job.stream.def[job]`carry;
    $[`inputs in key c; ((),tbls) inter (),c`inputs; ((),tbls) except c`table]}

/ Private: the rows of a job's state its snapshot carries - all of them, or those its carry's `keep` returns (#3429).
/ @private
.qetl.job.stream.carry_keep:{[job;rows] c:.qetl.job.stream.def[job]`carry; $[`keep in key c; (c`keep) rows; rows]}

/ Private: how many rows a job's carry may hold during a replay.
/ @private
.qetl.job.stream.carry_cap:{[job] $[`cap in key .qetl.job.stream.def[job]`carry; .qetl.job.stream.def[job][`carry]`cap; 100000]}

/ Private: keep a replayed batch until the snapshot arrives, up to the cap; past it,
/ note the latest `time` dropped (#1372; none counts as latest, #1384).
/ @private
.qetl.job.stream.record:{[job;t;x;pre]
    if[not job in key .qetl.job.stream.carry_log; .qetl.job.stream.carry_log[job]:(`recording;0;();0Np)];
    / the scalar slots only (0 1 3): holding the whole entry would keep a second reference
    / to the recorded list, and the append below would copy it (#3102 item 53)
    m:.qetl.job.stream.carry_log[job;0 1 3];
    d:$[0=count x; 0Np; `time in cols x; max x`time; 0Wp];
    if[(m 0) in `full`restored_full; .qetl.job.stream.carry_log[job]:(m 0;m 1;();max (m 2;d)); :()];
    if[.qetl.job.stream.carry_cap[job]<n:m[1]+count x; .qetl.job.stream.carry_log[job]:($[`restored=m 0; `restored_full; `full];n;();max (m 2;d)); :()];
    / appended in place: rebuilding the entry copied the whole list per batch
    .[`.qetl.job.stream.carry_log;(job;2);,;enlist (t;x;pre)];
    .[`.qetl.job.stream.carry_log;(job;1);:;n];
    }

/ Private: set the carried state from its snapshot, then apply again the
/ recorded rows the snapshot does not hold - those later than its
/ `carried_to`. A recording that hit its cap and dropped rows later than that
/ has lost rows the state needs: logged as an error, never silent (#1015, #1372).
/ @private
.qetl.job.stream.restore:{[job;h;x]
    c:.qetl.job.stream.def[job]`carry;
    r:$[job in key .qetl.job.stream.carry_log; .qetl.job.stream.carry_log job; (`recording;0;();0Np)];
    hwm:$[(`carried_to in cols x) and count x; max x`carried_to; 0Np];
    capped:((r 0) in `full`restored_full) and (null hwm) or hwm<r 3;
    if[capped;
        .qetl.log.ch.err[`eod;"carry snapshot arrived after its recording hit the cap - batches logged before it are not re-applied, so the restored state is missing them";
            (enlist[`job]!enlist job),`table`held`cap!(c`table;r 1;.qetl.job.stream.carry_cap[job])]];
    v:` sv (.qetl.job.stream.def[job]`ns),c`state;
    cur:get v;
    if[count lacks:(cols 0!cur) except cols x;
        '"carry snapshot on ",string[c`table]," lacks ",(", " sv string lacks),", which ",string[c`state]," now has - the state changed shape since it was published"];
    rows:.qetl.job.stream.carry_keep[job;.qetl.job.stream.without_blank[0!cur;(cols 0!cur)#x]];
    v set $[99h=type cur; (keys cur) xkey rows; rows];
    / The state now holds what the snapshot applied, so the next snapshot says
    / so too (#2337). Neither null nor -0Wp (max over nulls) is a boundary.
    if[hwm>-0Wp; .qetl.job.stream.carried_to[job]:max (.qetl.job.stream.carried_to job;hwm)];
    / the recording is KEPT: a second snapshot later in the same replay is older than the state, and re-applies from it the
    / rows logged before both - emptied here, a fill logged ahead of the two was lost
    .qetl.job.stream.carry_log[job]:($[(r 0) in `full`restored_full; `restored_full; `restored];r 1;r 2;r 3);
    / each batch is judged against the ledger the live job held when it arrived (b 2), then the ledger is put back as the live
    / job left it: the verdicts a repeat got must not depend on how far the ledger has been pruned since
    led:$[`seen in key c; ` sv (.qetl.job.stream.def[job]`ns),c`seen; `];
    final:$[null led; (); get led];
    / the ledger goes back as the live job left it even when a re-applied batch throws
    e:@[{[h;hwm;led;final;bs] {[h;hwm;led;final;b] rs:b 1; if[(not null hwm) and `time in cols rs; rs:select from rs where time>hwm]; if[count rs; if[not null led; led set $[count b 2; b 2; 0#final]]; h[b 0;rs]]}[h;hwm;led;final] each bs; ::}[h;hwm;led;final];r 2;{x}];
    if[not null led; led set final];
    if[10h=type e; 'e];
    / whole again from here, whatever an earlier day lacked - unless its own recording did (#1015)
    if[count x; .qetl.job.stream.healed job];
    if[capped; .qetl.job.stream.unrestored[job]:`$"it arrived after its recording hit the cap of ",string[.qetl.job.stream.carry_cap job]," rows, so batches logged before it are not re-applied"];
    }

/ Publish a job's carried state onto its snapshot table - what end_of_day
/ does for each running job that carries one - each row stamped with the
/ plant `time` of the last batch the state applied, so a replay re-applies
/ exactly what the snapshot lacks. Nothing when the state is empty: a
/ restart with no snapshot starts flat, which is the same thing.
/ @param job the job's name
/ @return how many rows were published
/ @eg .qetl.job.stream.snapshot[`fx_positions]
.qetl.job.stream.snapshot:{[job] .qetl.job.stream.snapshot_as[job;0b]}

/ Private: one row of nulls in a state's columns: an empty state, in a snapshot. No state holds one, a null key naming nothing.
/ @private
.qetl.job.stream.blank_row:{[state] flip (cols state)!{$[0h=type x; enlist ""; 1#0#x]} each value flip state}

/ Private: a snapshot's rows, none when they are the blank one: the state is empty as of its `carried_to`.
/ @private
.qetl.job.stream.without_blank:{[state;rows]
    $[1=count rows; $[(first rows)~first .qetl.job.stream.blank_row state; 0#rows; rows]; rows]}

/ Private: `snapshot`, where with `blank` 1b an empty state is published as its blank row. End of day publishes nothing for
/ one - a log with no snapshot means the same - but one accepted in the middle of a day must undo what the log holds already.
/ @private
.qetl.job.stream.snapshot_as:{[job;blank]
    c:.qetl.job.stream.def[job]`carry;
    rows:.qetl.job.stream.carry_keep[job;0!get ` sv (.qetl.job.stream.def[job]`ns),c`state];
    if[blank and 0=count rows; rows:.qetl.job.stream.blank_row 0!get ` sv (.qetl.job.stream.def[job]`ns),c`state];
    if[count rows;
        hwm:$[job in key .qetl.job.stream.carried_to; .qetl.job.stream.carried_to job; 0Np];
        rows:update carried_to:hwm from rows;
        n0:.qetl.metrics.total_of[job;`withheld_batches];
        (get ` sv (.qetl.job.stream.def[job]`ns),`publish)[c`table;rows];
        / a publish check that withheld the batch returns :: and no error (#1307)
        if[n0<>.qetl.metrics.total_of[job;`withheld_batches]; '"carry snapshot withheld by the publish check"]];
    count rows}

\d .
