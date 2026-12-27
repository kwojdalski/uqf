/ uqs_hdb_fence.q - TorQ's own writes to the HDB, inside uqf's coordinator (#3076, step 3).
/ .
/ uqf's writers coordinate on an HDB root through src/etl/core/io_hdb_claims.q: exclusive holds, scoped
/ claims, and the sym file's mutex. TorQ's WDB took none of them, and lib/torq is never edited, so it is
/ fenced here by wrapping two vendored functions, as uqs_row_ids.q wraps .sort.sorttab:
/ .
/   .wdb.savetables    every savedown - intraday, and the end-of-day save - enumerates against the HDB's
/                      sym file (.Q.en on hdbsettings`hdbdir) even when it writes into the WDB's own
/                      directory. It runs holding the sym mutex, the one a uqf writer holds around its
/                      own .Q.en and an exclusive holder takes after every claim has ended. A leaf: it
/                      takes nothing else, so it cannot deadlock.
/   .wdb.endofdaysort  the end-of-day sort, merge, move into the HDB and reload, in whichever process runs
/                      it (the WDB, or the sort process it informs). It runs holding the root EXCLUSIVELY:
/                      after every backfill write and compression in flight has ended, with none started
/                      until it is done - so the reload never maps a partition a writer is part-way
/                      through, and its merge's .Q.en has the sym file to itself.
/   .wdb.inittable    the empty table a day's partition starts with, written with .Q.en against the HDB's sym
/                      file (start up, and the idbreload that follows end of day): the sym mutex, as a savedown.
/   .wdb.idbreload    the end-of-day tail that tells the WDB (sync, from the sort process) to initialise the next
/                      day's tables and the IDBs to roll over. It is NOT run inside the hold: the WDB may be
/                      blocked in a savedown waiting on the sym mutex, in a wait that serves no IPC, so a sync call
/                      to it from inside the hold is a deadlock that lasts the whole fence wait. The wrapper
/                      records its call while end of day is held and runs it once the hold is given up.
/   .wdb.doreload     the reloads it asks of the HDBs and the RDBs, async. q sends those when the process is back in its main loop, so a
/                      process busy for longer than .wdb.eodwaittime after them (the next day's empty tables on a slow disk) told
/                      the gateway `reloadend first: it read the HDB's dates before the day was there, and no query over both
/                      tiers saw yesterday until the next end of day. They are flushed at once.
/   .wdb.handler      a tier's answer that it has reloaded. TorQ waits .wdb.eodwaittime for them, then tells the gateway whatever
/                      happened: one that answers later has the gateway told again.
/ .
/ END OF DAY DOES NOT FAIL FOR WAITING. Both wait up to .qtorq.fence.wait (six hours) - and end of day
/ (.wdb.endofdaysave, endofdaysort) for a stopped sym compaction's journal too (after_compaction), which an
/ intraday savedown is refused on at once, as uqf's own writers are - reporting the wait as
/ every lock wait is reported (lock_wait.q), where a uqf writer gives up after .qetl.io.hdb_lock_wait and is
/ retried. A backfill that waits behind end of day for longer than its own wait fails its window, which the
/ next run writes again.
/ .
/ Loaded after ${KDBCODE}/processes/wdb.q into wdb1 and sort1 (VENDORED_LOAD_OVERLAY in
/ python/uqs/src/uqs/stack/procs.py), with the coordinator's files before it. The sort workers run inside
/ sort1's hold and take nothing.

if[not all `locked_within`sym_locked_within in key `.qetl.io;
    '"uqs_hdb_fence: load src/etl/core/backfill_state.q, lock_wait.q, io_hdb.q and io_hdb_claims.q before this file"];

/ `uqs start wdb1 --no-lock` (#3484): -no_lock lifts this process's locks, so its savedowns and end of day take
/ no sym mutex and no exclusive hold (locked_within and sym_locked_within skip them). Never saved: the next
/ start is locked again.
.qetl.io.use_no_lock .Q.opt .z.x;

/ How long end of day, and a savedown, wait for uqf's maintenance before they fail, loudly. Long: a
/ failed end of day is a day not saved.
.qtorq.fence.wait:0D06:00

/ The vendored functions, kept; the wrappers below run them inside the coordinator.
if[not `uqs_savetables in key `.wdb; .wdb.uqs_savetables:.wdb.savetables];
if[not `uqs_endofdaysort in key `.wdb; .wdb.uqs_endofdaysort:.wdb.endofdaysort];
if[not `uqs_inittable in key `.wdb; .wdb.uqs_inittable:.wdb.inittable];
if[not `uqs_idbreload in key `.wdb; .wdb.uqs_idbreload:.wdb.idbreload];
if[not `uqs_endofdaysave in key `.wdb; .wdb.uqs_endofdaysave:.wdb.endofdaysave];
if[not `uqs_doreload in key `.wdb; .wdb.uqs_doreload:.wdb.doreload];
if[not `uqs_handler in key `.wdb; .wdb.uqs_handler:.wdb.handler];

/ Whether end of day is inside its hold, and the idbreload partitions it asked for meanwhile.
.qtorq.fence.defer:0b
.qtorq.fence.deferred:()

/ The HDB root this process saves into, as a file symbol.
/ @return the root
.qtorq.fence.root:{[] .wdb.hdbsettings`hdbdir}

/ The day the WDB saves into is enumerated against the HDB's sym file as the partitions are, so a savedown judges the file against
/ both. A day left over from before is not its business: it never stops today's save (uqs_sym_check.q names it).
.qetl.io.domain_also:{[] $[all `savedir`currentpartition in key `.wdb; enlist ` sv hsym[.wdb.savedir],`$string .wdb.currentpartition; `symbol$()]}
/ and the start's own enumeration, made before this file was loaded, goes into the record: an enumeration of nothing, under the mutex
if[$[`sym_check in key `.qtorq; -11h=type .qtorq.sym_check.root; 0b];
    @[{[root] .qetl.io.sym_locked_within[root;0D00:00:10;{[x] x};enlist ()]};.qtorq.sym_check.root;::]];

/ Wait, up to the fence's wait, while a stopped sym compaction's journal stands on a root. The coordinator
/ refuses such a root at once, and a refused end of day keeps TorQ's partition on its day: the next day's rows
/ are then saved under it and filed with it, so that day never reaches the HDB. The wait is what the refusal
/ promises ("every write waits for it"); a journal still there once it is over is refused, loudly.
/ @param root the HDB root
/ @return what is left of the wait, for the lock taken next
/ @throws the coordinator's refusal, when the journal outlasts the wait
.qtorq.fence.after_compaction:{[root]
    if[.qetl.io.locks_lifted[] or (`$.qetl.io.hdb_lock root) in .qetl.io.holding; :.qtorq.fence.wait];
    end:.z.p+.qtorq.fence.wait;
    said:0b;
    while[count why:.qetl.io.compaction_refusal root;
        if[.z.p>end; 'why];
        if[not said; .qetl.job.bounded.state.lock_say[why," - waiting for it, up to ",string .qtorq.fence.wait;()!()]; said:1b];
        system"sleep 0.1"];
    0D00:00:00.001|end-.z.p}

/ TorQ's .wdb.savetables for one table, holding the HDB's sym mutex - only when it will write: its timer calls
/ it for every table every tick, and the vendored body writes nothing (0b) under its own row-count rule, which
/ is read here first, so a tick with nothing to save neither takes the mutex nor waits behind its holder.
/ @param dir the directory saved into
/ @param pt the partition
/ @param forcesave whether to save whatever the row count
/ @param tablename the table
/ @return whether it saved, as TorQ's
.wdb.savetables:{[dir;pt;forcesave;tablename]
    if[not forcesave; if[.wdb.maxrows[tablename]>=count value tablename; :0b]];
    .qetl.io.sym_locked_within[.qtorq.fence.root[];.qtorq.fence.wait;.wdb.uqs_savetables;(dir;pt;forcesave;tablename)]}

/ TorQ's .wdb.inittable, holding the HDB's sym mutex: its .Q.en enumerates against the sym file.
/ @param t the table
/ @param pt the partition
.wdb.inittable:{[t;pt]
    .qetl.io.sym_locked_within[.qtorq.fence.root[];.qtorq.fence.wait;.wdb.uqs_inittable;(t;pt)]}

/ TorQ's .wdb.endofdaysave, after a stopped compaction's journal has gone (after_compaction). Its savedowns
/ would be refused at once, and end of day with them; an intraday savedown is refused at once and the timer
/ tries again, rather than block the WDB's updates and queries for the whole wait.
/ @param dir the WDB's directory
/ @param pt the partition
.wdb.endofdaysave:{[dir;pt]
    .qtorq.fence.after_compaction .qtorq.fence.root[];
    .wdb.uqs_endofdaysave[dir;pt]}

/ TorQ's .wdb.idbreload: run at once outside end of day's hold, recorded for after it inside.
/ @param pt the partition to initialise
.wdb.idbreload:{[pt]
    $[.qtorq.fence.defer; .qtorq.fence.deferred,:enlist pt; .wdb.uqs_idbreload pt];}

/ The registered tiers this process has no connection to: (process name; type), of those a reload is for.
/ @private
.qtorq.fence.unreached:{[] exec procname from .servers.SERVERS where proctype in raze (.wdb.hdbtypes;.wdb.rdbtypes;.wdb.gatewaytypes), null w}

/ TorQ's .wdb.doreload, its messages sent before anything else is done. A tier it has no connection to - one started after this process
/ is connected within five minutes - was not asked, and served yesterday to nobody until its next end of day: it is tried once more
/ first, and when it is reached later that day, asked then.
/ @param pt the partition
.wdb.doreload:{[pt]
    if[count .qtorq.fence.unreached[]; @[.servers.retry;::;{[e] ::}]];
    .wdb.uqs_doreload pt;
    {[h] @[neg h;(::);{[e] ::}]} each raze {[ty] exec w from .servers.getservers[`proctype;ty;()!();1b;0b]} each .wdb.reloadorder;
    if[count n:.qtorq.fence.unreached[]; if[`one in key `.timer; .qtorq.fence.again_in[pt;n;1D]]];}

/ Look again in a minute, for as long as `left` says.
/ @private
.qtorq.fence.again_in:{[pt;names;left] .timer.one[.proc.cp[]+0D00:01;(`.qtorq.fence.again;pt;names;left-0D00:01);"reload the tiers not reached at end of day";0b];}

/ Send the reload once more when one of `names` is reached by now.
/ @private
.qtorq.fence.again:{[pt;names;left]
    if[not all names in .qtorq.fence.unreached[];
        .lg.w[`uqs_hdb_fence;(", " sv string names except .qtorq.fence.unreached[])," could not be reached when ",(string pt)," was saved: telling the tiers now"];
        :.wdb.doreload pt];
    if[left>0D; .qtorq.fence.again_in[pt;names;left]];}

/ TorQ's .wdb.handler; the gateway is told again of a tier that reloaded after the wait for it was over.
/ @param x the answer: (process; whether it reloaded; what it said)
.wdb.handler:{[x]
    late:@[get;`.wdb.reloadcomplete;0b];
    .wdb.uqs_handler x;
    if[late; .wdb.informgateway (`reloadend;`)];}

/ What a WDB or sort process owes that died between moving a day into the HDB and telling the tiers of it: the RDB kept the day
/ beside the next one, which fails every query of it; or, once the RDB had reloaded, the gateway still waited for the end of the reload
/ and answered no query of both tiers. A new one asks the RDBs once which days they hold - one, unless that happened - and tells
/ the gateway. A day still in the WDB's directory is not in the HDB, and is not touched. While another process does the
/ sorting, the gateway is that one's to tell.
/ @return the days the tiers were told of
.qtorq.fence.reload_owed:{[]
    hs:raze {[ty] exec w from .servers.getservers[`proctype;ty;()!();1b;0b]} each (),.wdb.rdbtypes;
    held:distinct raze {[h] (),@[h;"@[value;`.rdb.rdbpartition;()]";{[e] `date$()}]} each hs;
    days:{[dir] $[11h=type k:@[key;dir;()]; "D"$string k; `date$()]};
    owed:asc held where (held<max held) and (held in days .qtorq.fence.root[]) and not held in days .wdb.savedir;
    if[count owed; .lg.w[`uqs_hdb_fence;"the HDB holds ",(", " sv string owed),", which the RDB was never told: telling the tiers now"]; .wdb.doreload each owed; :owed];
    connected:{[ty] 0<count .servers.getservers[`proctype;ty;()!();1b;0b]};
    if[connected[.wdb.gatewaytypes] and (`sort~.proc.proctype) or not connected .wdb.sorttypes; .wdb.informgateway (`reloadend;`)];
    owed}

/ Open the day's partition in the WDB's directory once nothing earlier waits there. After its own sort TorQ's WDB does; after a sort
/ process's it does not, and until a table outgrew its limit nothing in the directory said that the day before was over, which
/ is what a backfill's fence reads there.
/ @private
.qtorq.fence.open_day:{[] if[not any (string (),key .wdb.savedir) like "[0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9]"; .wdb.initmissingtables .wdb.currentpartition];}

if[$[`proctype in key `.proc; .proc.proctype in `wdb`sort; 0b];
    .timer.one[.proc.cp[]+0D00:00:10;(`.qtorq.fence.reload_owed;`);"tell the tiers of a day whose save was cut short";0b];
    if[`wdb~.proc.proctype; .timer.repeat[.proc.cp[]+0D00:00:20;0Wp;0D00:00:10;(`.qtorq.fence.open_day;`);"open the day's partition after a sort process has moved the last"]]];

/ TorQ's .wdb.endofdaysort, holding the HDB root exclusively; its idbreload runs after the hold is given up.
/ @param dir the WDB's directory
/ @param pt the partition
/ @param tablist the tables
/ @param writedownmode as TorQ's
/ @param mergelimits as TorQ's
/ @param hdbsettings as TorQ's; its hdbdir is the root held
/ @param mergemethod as TorQ's
.wdb.endofdaysort:{[dir;pt;tablist;writedownmode;mergelimits;hdbsettings;mergemethod]
    .qtorq.fence.deferred:();
    .qtorq.fence.defer:1b;
    r:@[{(1b;.qetl.io.locked_within[x 0;.qtorq.fence.after_compaction x 0;.wdb.uqs_endofdaysort;x 1])};
        (hdbsettings`hdbdir;(dir;pt;tablist;writedownmode;mergelimits;hdbsettings;mergemethod));{(0b;x)}];
    .qtorq.fence.defer:0b;
    d:.qtorq.fence.deferred;
    .qtorq.fence.deferred:();
    if[not first r; 'last r];
    if[`mounted in key `.qtorq; @[.qtorq.mounted.no_longer_new;hdbsettings`hdbdir;::]];
    .wdb.uqs_idbreload each d;
    last r}
