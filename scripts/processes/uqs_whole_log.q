/ uqs_whole_log.q - stp1's logs keep no half message after a disk that was full for a moment.
/ .
/ TorQ appends each batch to its table's log and goes on after an append that failed. A full disk leaves the first part of
/ that batch in the file; once there is space again every later batch lands after it, is accepted, and is read by no replay:
/ an rdb1, wdb1 or job restarted later in the day comes back without them. So an append that fails has its log cut back to
/ its whole messages, and the error goes to the publisher as it did. A log that cannot be cut takes no batch until it can.
/ .
/ A plant that batches (`defaultbatch) puts the rows in the table before it logs them, so rows it then could not log are still
/ published. A publisher told of the refusal sends them again and had them there twice: from it they are taken back out. One
/ that is not told, as TorQ swallows the error of a plain .u.upd, never sends them again: they stay, and reach the RDB and the
/ HDB though no replay has them, which the plant's log says.
/ .
/ stp1 loads this, and src/etl/core/log_tail.q before it, after TorQ's own segmented tickerplant code and BEFORE
/ segmentedtickerplant.q, which reads .stplg.upd as it starts (VENDORED_LOAD_OVERLAY in python/uqs/src/uqs/stack/procs.py).

/ log -> where its whole messages end, from an append that failed until the next that did not. While it is empty, as it is on
/ any day without a failure, a batch costs the look at it.
.qtorq.wholelog.ends:(`symbol$())!`long$()

/ The errors of a batch's own values: no log was written to.
.qtorq.wholelog.of_values:("type";"length";"rank";"domain";"cast";"mismatch")

/ Whether the sender of the batch in hand hears of its refusal: accept_fn (torq_pipeline.q) and its Kafka copy set it for the
/ length of their call. Kept when this file is loaded again.
.qtorq.wholelog.told:@[value;`.qtorq.wholelog.told;0b]

/ table -> its rows that were published and are in no log; how many of them a log line has said, and when.
.qtorq.wholelog.unlogged:(`symbol$())!`long$()
.qtorq.wholelog.said:(`symbol$())!`long$()
.qtorq.wholelog.said_at:(`symbol$())!`timestamp$()

/ The log a table, or the error log's name, is written to now; null for none.
/ @private
.qtorq.wholelog.log_of:{[nm] (`..currlog nm)`logname}

/ Cut the log of `nm` back to where its whole messages end, when a failed append left more there, and open it again.
/ @param nm the log's name in currlog
/ @return nothing
/ @throws error when it cannot be cut: a batch accepted after the half message would be in the log and in no replay
/ @private
.qtorq.wholelog.mend:{[nm]
    lname:.qtorq.wholelog.log_of nm;
    if[not lname in key .qtorq.wholelog.ends; :(::)];
    n:.qtorq.wholelog.ends lname;
    if[n=@[hcount;lname;n]; :(::)];
    .[.qetl.logtail.cut;(lname;n);{[lname;e] '"no batch is accepted: the log ends in half a message and cannot be cut back (",(100 sublist e),") - make it writable, or restart stp1. ",1_string lname}[lname]];
    / the old handle's place is past the new end (KDB-X writes there; PeachQ appends)
    was:exec distinct handle from `..currlog where logname=lname, not null handle;
    h:hopen lname;
    update handle:h from `..currlog where logname=lname, not null handle;
    `..restoreloghandles[];
    {[h] @[hclose;h;::]} each was;}

/ An append to the log of `nm` failed: find where the log's whole messages end, once per failure and not per batch refused
/ after it, and cut it back.
/ @param nm the log's name in currlog
/ @param msg what was being appended
/ @param err the error
/ @throws err
/ @private
.qtorq.wholelog.failed:{[nm;msg;err]
    lname:.qtorq.wholelog.log_of nm;
    if[not (null lname) or lname in key .qtorq.wholelog.ends;
        n:.[.qetl.logtail.ended;(lname;msg);{[e] 0N}];
        if[not null n;
            .qtorq.wholelog.ends[lname]:n;
            .lg.e[`uqs_whole_log;"a batch could not be logged and was refused (",err,"). Every batch is, until one can be: ",(string lname)," is kept at its whole messages, ",(string n)," bytes"]]];
    @[.qtorq.wholelog.mend;nm;{[e] .lg.e[`uqs_whole_log;e]}];
    'err}

/ An append to these logs went through: nothing is known of them any more.
/ @private
.qtorq.wholelog.passed:{[nms] .qtorq.wholelog.ends:(distinct .qtorq.wholelog.log_of each (),nms) _ .qtorq.wholelog.ends;}

/ Say which rows are in no log, at most once a minute for a table. From the plant's timer, so that the last count is said too.
/ @private
.qtorq.wholelog.say:{[now]
    due:where .qtorq.wholelog.unlogged>0^.qtorq.wholelog.said key .qtorq.wholelog.unlogged;
    due:due where now>=.qtorq.wholelog.said_at[due]+0D00:01;
    {[now;t] .qtorq.wholelog.said_at[t]:now; .qtorq.wholelog.said[t]:.qtorq.wholelog.unlogged t;
        .lg.e[`uqs_whole_log;(string .qtorq.wholelog.unlogged t)," rows of ",(string t)," were published since this plant started and could not be logged: they are in no log, and an rdb1 or wdb1 restarted on the same day comes back without them"]}[now] each due;}

/ A batch update that threw: when its sender is told, its rows leave the table again; its log is cut when it was the append that failed.
/ @param batches whether the mode puts the rows in the table before it logs them
/ @param n the rows the table held before
/ @throws err
/ @private
.qtorq.wholelog.refused:{[batches;t;n;x;now;err]
    held:n<count value t;
    if[held; $[.qtorq.wholelog.told; t set n#value t; .qtorq.wholelog.unlogged[t]:((count value t)-n)+0^.qtorq.wholelog.unlogged t]];
    if[not $[batches; held; not err in .qtorq.wholelog.of_values]; 'err];
    .qtorq.wholelog.failed[t;(`upd;t;.stplg.updtab[t] . (x;now));err]}

/ Every batch goes through this: about half a microsecond, of the five or more one row costs the plant.
/ @private
.qtorq.wholelog.upd:{[batches;f;t;x;now]
    if[count .qtorq.wholelog.ends; :.qtorq.wholelog.retry[batches;f;t;x;now]];
    .[f;(t;x;now);.qtorq.wholelog.refused[batches;t;count value t;x;now]];}

/ The log cannot be cut, so the batch is not written to it: from a sender that is not told, the rows are published all the same.
/ @throws err
/ @private
.qtorq.wholelog.unmended:{[batches;t;x;now;err]
    if[batches and not .qtorq.wholelog.told;
        n:count value t;
        t insert .stplg.updtab[t] . (x;now);
        .qtorq.wholelog.unlogged[t]:((count value t)-n)+0^.qtorq.wholelog.unlogged t];
    'err}

/ The same after an append that failed.
/ @private
.qtorq.wholelog.retry:{[batches;f;t;x;now]
    @[.qtorq.wholelog.mend;t;.qtorq.wholelog.unmended[batches;t;x;now]];
    .[f;(t;x;now);.qtorq.wholelog.refused[batches;t;count value t;x;now]];
    .qtorq.wholelog.passed t;}

/ `memorybatch logs from its timer, a table at a time, and clears each once it is logged: the first that still holds rows is the
/ one that failed. Its rows stay for the next tick.
/ @private
.qtorq.wholelog.timer:{[f;now]
    if[count .qtorq.wholelog.ends; .qtorq.wholelog.mend each .stpps.t];
    @[f;now;{[err] t:first .stpps.t where 0<{count value x} each .stpps.t; if[null t; 'err]; .qtorq.wholelog.failed[t;(`upd;t;value flip value t);err]}];
    if[count .qtorq.wholelog.ends; .qtorq.wholelog.passed .stpps.t];}

/ @private
.qtorq.wholelog.badmsg:{[f;e;t;x]
    if[count .qtorq.wholelog.ends; .qtorq.wholelog.mend .stplg.errorlogname];
    .[f;(e;t;x);.qtorq.wholelog.failed[.stplg.errorlogname;(`upderr;t;x)]];
    if[count .qtorq.wholelog.ends; .qtorq.wholelog.passed .stplg.errorlogname];}

/ @private
.qtorq.wholelog.install:{[]
    .stplg.upd[`defaultbatch]:.qtorq.wholelog.upd[1b;.stplg.upd`defaultbatch];
    .stplg.upd[`immediate]:.qtorq.wholelog.upd[0b;.stplg.upd`immediate];
    .stplg.zts[`memorybatch]:.qtorq.wholelog.timer[.stplg.zts`memorybatch];
    .stplg.zts[`defaultbatch]:{[f;now] f now; if[count .qtorq.wholelog.unlogged; .qtorq.wholelog.say now];}[.stplg.zts`defaultbatch];
    .stplg.badmsg:.qtorq.wholelog.badmsg[.stplg.badmsg];
    / PeachQ does not refresh the loghandles view for an update of `..currlog. TorQ's rolls work there because the new logs get
    / the numbers of the handles just closed, which ends with the first log opened again: so the view is made anew with each.
    .stplg.openlog:{[f;multilog;dir;tab;p] f[multilog;dir;tab;p]; `..restoreloghandles[];}[.stplg.openlog];}

if[`badmsg in key `.stplg; if[not 104h=type .stplg.badmsg; .qtorq.wholelog.install[]]];
