/ uqs_day_passed.q - rdb1 and wdb1 begin the new day when their tickerplant came back on a later one than they hold.
/ .
/ A tickerplant that was down across its daily roll never told them the day was over. TorQ subscribes them again once it is back
/ (.sub.autoreconnect), without a replay: the new day's rows then went in with the old one's. wdb1 filed them under the old
/ day, and at the next end of day saved both days' rows as one. So on such a reconnection the process does what a restart of
/ it does: it gives up what it holds of the old day and subscribes with a replay of the new one.
/ .
/ NOTHING IS LOST BY IT. What wdb1 has in memory is saved into its directory first, where the old day stays; its whole is in the
/ plant's log. That day reaches the HDB by `uqs data replay`, and `uqs status`, `uqs start` and `uqs data check` say so
/ (python/uqs/src/uqs/stack/left_over.py), as for a day whose end the WDB did not see for any other reason.
/ .
/ A reconnection on the same day stays TorQ's. Loaded after rdb.q and wdb.q (VENDORED_LOAD_OVERLAY in
/ python/uqs/src/uqs/stack/procs.py); it runs on a reconnection only.

/ The day this process holds, 0Nd when it holds none.
.qtorq.dayroll.held:{[] $[`currentpartition in key `.wdb; .wdb.currentpartition; `rdbpartition in key `.rdb; last .rdb.rdbpartition; 0Nd]}

/ wdb1: save what is in memory with the old day, then load as wdb.q does (.wdb.startup), on the day given.
/ @private
.qtorq.dayroll.wdb:{[day]
    / the rows are in the plant's log whether or not this save goes well
    .[.wdb.endofdaysave;(.wdb.savedir;.wdb.currentpartition);{[e] .lg.e[`uqs_day_passed;"what was in memory could not be saved with the day: ",e]}];
    {[t] @[`.;t;0#]} each .wdb.tablelist[];
    @[`.wdb;`tabsizes;0#]; if[`partsizes in key `.merge; @[`.merge;`partsizes;0#]];
    .wdb.currentpartition:day;
    .wdb.clearwdbdata[];
    @[`.;`upd;:;.wdb.replayupd];
    .wdb.subscribe[]; .wdb.initmissingtables day;
    @[`.;`upd;:;.wdb.upd];}

/ rdb1: likewise, as rdb.q does.
/ @private
.qtorq.dayroll.rdb:{[day]
    {[t] @[`.;t;0#]} each (tables[`.]) except .rdb.ignorelist;
    .rdb.rdbpartition:enlist day;
    .rdb.subscribe[]; .rdb.setpartition[];}

/ TorQ's .sub.autoreconnect.
/ @param f TorQ's function
/ @param rows the servers that are back: procname, proctype and w
/ @private
.qtorq.dayroll.reconnected:{[f;rows]
    lost:select from .sub.SUBSCRIPTIONS where not active, ([] procname; proctype) in select procname, proctype from rows;
    if[0=count lost; :f rows];
    day:@[first exec w from rows where procname=first lost`procname;"@[value;`.eodtime.d;0Nd]";{[e] 0Nd}];
    had:.qtorq.dayroll.held[];
    if[(null day) or (null had) or not day>had; :f rows];
    .lg.e[`uqs_day_passed;"the tickerplant is back on ",(string day),", and this process holds ",(string had),", whose end it was never told of: it begins ",(string day),
        " from the log. ",(string had)," does not reach the HDB by itself - ",
        ssr["`uqs data replay --date DAY --apply` writes it from the tickerplant's log";"DAY";ssr[string had;".";"-"]]];
    delete from `.sub.SUBSCRIPTIONS where not active;
    @[$[`currentpartition in key `.wdb; .qtorq.dayroll.wdb; .qtorq.dayroll.rdb];day;
        {[e] .lg.e[`uqs_day_passed;"the day could not be begun (",e,"): restart this process, which reads it again from the log"]}];}

if[`autoreconnect in key `.sub; if[not 104h=type .sub.autoreconnect; .sub.autoreconnect:.qtorq.dayroll.reconnected[.sub.autoreconnect]]];
