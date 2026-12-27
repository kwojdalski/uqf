/ io_hdb.q - the HDB writer behind .qetl.io's manager contract: append each
/ window to its date's partition, then the atomic stage-and-swap that finishes
/ a partition, and the crash recovery that finishes what a killed run left.
/ .
/ Moved out of io_manager.q (#618) unchanged, in the same namespace. It is the
/ riskiest code the io layer has, and it sat beside the memory and discard
/ adapters, which are two lines each; on its own it is reviewed as what it is.
/ io_manager.q keeps the contract, the write strategies and the dispatch.
/ Loaded straight after io_manager.q (src/etl/init.q), so load order is as it was.
/ The staging area - stage, swap, retire and the repairs a killed write needs -
/ is io_hdb_staging.q (#3260), loaded straight after this file.

\d .

/ ---------------------------------------------------------------- HDB

/ Writes each window straight into the HDB partition for its rows' own date,
/ bypassing the tickerplant.
/ .
/ WHY NOT THE TICKERPLANT, for a backfill. The plant stamps `time` on
/ receipt, the RDB holds today, and end-of-day writes everything into
/ TODAY's partition - so a September deal published now lands in today's
/ date, where a query for its own day never finds it. And every subscriber
/ downstream would treat old rows as live ones. History belongs in the
/ partition of the day it happened, written directly.
/ .
/ WHAT write DOES, per window. Refuses rows dated today or later: that
/ partition belongs to the tickerplant and end-of-day, and two writers there
/ collide. Partitions by `time` when the batch has one - every stack table
/ leads with it (src/etl/plant_tables.q), and eq_orderbook's
/ transform already fills it with the event time - and otherwise adds `time`
/ as a copy of `partition_column` (demo_deals and duckdb_deals carry deal_time),
/ so the partition gets the plant's shape and a query on time finds the row
/ in its own date. Enumerates symbols against the HDB's sym file, then appends to
/ <root>/<date>/<target>/, creating it on first write.
/ .
/ WHAT finish DOES, once per run. Every partition this run wrote to is
/ sorted by sym then time and given `p#sym` - appending window by window
/ leaves neither - and .Q.chk fills in tables a partition lacks, so a query
/ across dates does not fail on one the backfill created with a single table
/ in it. .Q.chk takes its table list from the most recent partition, which
/ in a running stack is end-of-day's and holds every table; the full,
/ schema-driven repair (scripts/hdb/fill.q) runs on every
/ uqs command's bootstrap.
/ .
/ WHAT flush DOES, after every window. The same work as finish, for only the
/ partitions dated wholly before the window's end: windows run in order, so
/ nothing later in the run writes to them again, and finishing them now
/ rather than at the end is what lets a running HDB show a backfill day by
/ day. It reports how many partitions are still open, because a reload while
/ one is mid-append would map a half-written, unsorted partition. A run that
/ goes newest first passes 0Wp, and every partition written is finished after
/ every window (window_order.q, #3456).
/ .
/ Neither tells a running HDB to reload: that needs the stack, so the
/ manager's on_ready does it, set by scripts/processes/torq_backfill.q.
/ .
/ Every call goes through the root's coordinator (io_hdb_claims.q, #1083,
/ #3076), so writers never lose each other's rows or interleave appends to
/ its sym file. A stack uqs runs fences TorQ's own writes into it too
/ (scripts/processes/uqs_hdb_fence.q): the WDB's savedowns enumerate under
/ the sym mutex, and its end-of-day sort, merge and reload hold the root
/ exclusively. Backfills never write today's partition.
/ .
/ ON PEACHQ. Since v0.92 PeachQ upserts onto a splayed table, sorts one with
/ xasc, keeps on-disk attributes and has .Q.chk, so it writes and finishes
/ as KDB-X does, bar three differences: it has no -19!, so finish leaves a
/ table with a column override uncompressed (write_triple); its xasc rewrites
/ every column plain, so finish decompresses a compressed partition it sorts,
/ where KDB-X's xasc keeps each column as it was; and its xasc leaves a string
/ column as 77h, which its splayed upsert refuses ('nyi), so an append into a
/ finished date of such a table rewrites the date from a copy instead
/ (write_hdb).

/ Is this PeachQ? The one test this tree uses for it, as uqs's own
/ (python/uqs/src/uqs/interpreter.py): PeachQ defines .pq.load_natives.
.qetl.io.on_peachq:not -7h=type @[value;`.pq.load_natives;{0N}]

/ How long an HDB write waits for another writer on the same root (#1083).
/ A keyed write rewrites a whole date partition, so the holder may be busy
/ for well over the ledger's few seconds; a dead holder is broken at once.
.qetl.io.hdb_lock_wait:0D00:10

/ The wait in force: the hdb_lock_wait_seconds setting - whole seconds, e.g. UQF_HDB_LOCK_WAIT_SECONDS=1800 or
/ `uqs job backfill --set hdb_lock_wait_seconds=1800` (.qetl.settings, #3480) - else the constant above, which
/ is the default and stays assignable for a test. Every reader of the wait goes through here. A standalone
/ script (scripts/hdb/*.q) loads this file without worker_config.q: there the environment variable, the top
/ layer, is read directly.
/ @return a timespan
/ @throws error when the setting is not a whole number of seconds, 1 to 31536000
/ @eg .qetl.io.lock_wait[]  ->  0D00:10:00.000000000
.qetl.io.lock_wait:{[]
    v:$[`raw in key `.qetl.cfg; .qetl.cfg.raw `hdb_lock_wait_seconds; getenv `UQF_HDB_LOCK_WAIT_SECONDS];
    if[0=count v; :.qetl.io.hdb_lock_wait];
    n:$[(0<count v) and (19>count v) and all v in .Q.n; "J"$v; 0Nj];
    if[(null n) or n<1; '"hdb_lock_wait_seconds must be a whole number of seconds, 1 or more, got ",v];
    / .qetl.settings.rules' bound: past it, .z.p+wait wraps to the 1700s and the lock times out at once.
    if[n>31536000; '"hdb_lock_wait_seconds is at most 31536000 (a year), got ",v];
    `timespan$1000000000*n}

/ The lock every writer to one HDB root holds (#1083), beside the root as
/ its staging area is, so every process writing the root shares it whatever
/ its own status directory. By ROOT, not by worker, date or table: workers
/ partitioned over one dataset write the same date's table, a keyed write
/ reads a partition, resolves and swaps it back - so two at once lose
/ whichever swapped first - and every table in a root enumerates against
/ the one sym file. It is the root's EXCLUSIVE hold (io_hdb_claims.q, #3076):
/ flush, finish and recover take it for the one call, and a write claims
/ only its own table in the register beside it, and the sym mutex while it
/ enumerates, so writers of different tables no longer queue.
/ .
/ ONE PATH PER ROOT, HOWEVER IT IS SPELLED (#1168). A trailing slash put the
/ lock INSIDE the root (`:/data/hdb/ -> /data/hdb/.write.lock), and a relative
/ root left it relative; uqs data migrate takes this lock through q
/ (scripts/hdb/lock.q) with the root made absolute, so a writer given
/ either spelling held a different lock than the migration and neither
/ excluded the other. Nor did `.`, `..` or `//` inside it (#2311): `:/data/hdb/.
/ and `:./hdb each took a lock of their own. So the path is made absolute and
/ then normalised: empty and `.` parts dropped, each `..` taking off the part
/ before it. Lexical only: symlinks are not resolved, so a root reached
/ through two different links is still two locks.
/ @param root the HDB root, a file symbol
/ @return the lock directory's path, absolute
/ @eg .qetl.io.hdb_lock `:/data/hdb  ->  "/data/hdb.write.lock"
/ @eg .qetl.io.hdb_lock `:/data/hdb/  ->  "/data/hdb.write.lock"
/ @eg .qetl.io.hdb_lock `:/data/x/..//hdb/.  ->  "/data/hdb.write.lock"
.qetl.io.hdb_lock:{[root]
    p:1_string root;
    if[not "/"=first p; p:(system"cd"),"/",p];
    s:"/" vs p;
    s:s where not (s~\:"") or s~\:enlist ".";
    s:{[kept;part] $[part~".."; -1_kept; kept,enlist part]}/[();s];
    "/",("/" sv s),".write.lock"}

/ Private: the identity of the partition at `base`: the inode of its directory, and the inode and modification time of its .d. An append
/ writes the columns in place and touches neither, but a replay or a rebuild that deletes the date and writes it anew
/ gives both new ones. "-" when they cannot be read - which never equals a recorded identity, so a doubt keeps the rows.
/ @private
.qetl.io.part_identity:{[base]
    w:.qetl.job.bounded.state.shell_word each (base;base,"/.d");
    r:@[system;"((stat -c %i ",w[0]," && stat -c %i:%.9Y ",w[1],") || (stat -f %i ",w[0]," && stat -f %i:%Fm ",w[1],")) 2>/dev/null";{[e] ()}];
    $[2=count r; ":" sv r; "-"]}

/ Private: run f . args holding the root exclusively (io_hdb_claims.q) - at once when this process already
/ does.
/ @private
.qetl.io.locked:{[root;f;args] .qetl.io.locked_within[root;.qetl.io.lock_wait[];f;args]}

/ Partitions written and not yet finished: root, date, table.
.qetl.io.touched:([] hdb_root:`symbol$(); dt:`date$(); tbl:`symbol$())

/ The dates of the partitions written since `touched` held `n` rows - what one window's publish
/ added (#2549). A table that has shrunk meanwhile (a finish ran) gives all of it: more
/ partitions to check, never fewer.
/ @param n the row count taken before the publish
/ @return the sorted distinct dates
/ @eg .qetl.io.touched_since count .qetl.io.touched  ->  `date$()
.qetl.io.touched_since:{[n] asc distinct ((n*n<=count .qetl.io.touched)_.qetl.io.touched)`dt}

/ An HDB writer for one root and partition column.
/ @param root the HDB directory, as a file symbol, e.g. `:/data/hdb
/ @param partition_column the timestamp column that becomes `time`, and so picks
/   the partition, for a batch that has no `time` of its own, e.g. `deal_time
/ @return a manager carrying write and finish
/ @throws error when root is not a file symbol, partition_column not a symbol,
/   or root is a segmented HDB (par.txt)
/ @eg .qetl.io.hdb[`:/tmp/qio_eg_hdb;`deal_time]
.qetl.io.hdb:{[root;partition_column]
    if[not $[-11h=type root; ":"=first string root; 0b]; / nested: `and` evaluates both sides, a list for a string root (#3197)
        '"hdb: root must be a file symbol, e.g. `:/data/hdb"];
    if[not -11h=type partition_column;
        '"hdb: partition_column must be a symbol naming a timestamp column"];
    / A SEGMENTED root is refused (#3260 COREB-4), as retention and `uqs attach`
    / refuse one: the staging area is beside the root, so a swap into a segment
    / on another filesystem is a copy a kill can cut short, and the end-of-day
    / guard reads the root's own dates, of which a segmented root has none.
    if[not ()~key hsym `$(1_string root),"/par.txt";
        '"hdb: ",(1_string root)," is a segmented HDB (par.txt) - the writer stages beside the root and cannot swap",
         " into a segment safely; write to an unsegmented root"];
    / A write claims its table, every date, and takes the sym mutex to enumerate (io_hdb_claims.q, #3076);
    / flush, finish and recover take the root
    / exclusively, as every call did before (#1083). Lambdas over
    / the arguments, not projections of `locked`: a fully-applied projection
    / is a CALL, and would run the write before the lock is taken.
    / finish takes a second, ignored argument so it stays a function of one.
    `write`write_keyed`flush`finish`recover`eod_waiting`missed`days_of`partition_column`holds`stream`held!(
        {[r;p;t;b] .qetl.io.claimed[r;`$string[t],"/*";.qetl.io.write_hdb;(r;p;t;b)]}[root;partition_column];
        {[r;p;t;b;o] .qetl.io.claimed[r;`$string[t],"/*";.qetl.io.write_hdb_keyed;(r;p;t;b;o)]}[root;partition_column];
        {[r;u] .qetl.io.stream_refuse[r;"flush"]; .qetl.io.locked[r;.qetl.io.flush_hdb;(r;u)]}[root];
        {[r;x] .qetl.io.stream_drop r; .qetl.io.locked[r;.qetl.io.finish_hdb;(r;x)]}[root];
        {[r;a;b;c] .qetl.io.locked[r;.qetl.io.recover_hdb;(r;a;b;c)]}[root];
        / which dates end of day has not yet handed over - the plan reads it (#2186)
        .qetl.io.eod_waiting[root];
        / and why end of day never will, for one of them
        .qetl.io.missed_day[root];
        / the root's own partition calendar, so a plan's range maps to the dates written (#2193)
        .qetl.io.days_of[root];
        partition_column;
        / which of a batch's rows are still there - a remote receiver asks (#2845, io_hdb_held.q)
        {[r;p;t;b;o] .qetl.io.holds_restored[r;p;t;b;o]}[root;partition_column];
        / a date written a sym at a time and swapped in once (io_hdb_stream.q, #3566)
        `open`append`commit`abort`spared`spared_syms`held!(.qetl.io.stream_open[root;;];.qetl.io.stream_append;.qetl.io.stream_commit;.qetl.io.stream_abort;.qetl.io.stream_spared;.qetl.io.stream_spared_syms;.qetl.io.stream_held);
        / the rows a window holds: read by the local transport, which sets .qetl.io.readers`held when it loads - a direct reference back
        / would join the two files in one dependency cycle
        {[r;t;b;o] (.qetl.io.readers`held)[r;t;b;o]}[root])}

/ Private: readers a manager's keys call that another file owns, set by it when it loads: `held, the rows a window holds (source_local_hdb.q).
/ @private
.qetl.io.readers:enlist[`held]!enlist {[root;target;batch;opts] '"held: the local transport (source_local_hdb.q) is not loaded"}

/ Private: how many rows a date's table holds; 0 when it has none or is not there. Its first column's, not the table's:
/ PeachQ throws 'corrupt on one whose columns are uneven, as another process's append leaves them for a moment.
/ @private
.qetl.io.part_rows:{[root;d;t]
    base:.qetl.io.part_path[root;d;t];
    c:$[()~key hsym `$base,"/.d"; (); get hsym `$base,"/.d"];
    $[count c; count get hsym `$base,"/",string first c; 0]}

/ The partition date of each time: the calendar date, except in a root a scoped manager was made
/ for, where it is the native stack's own (.qetl.io.scoped_day_of, #2193).
/ @param root the HDB root
/ @param times a timestamp or a list of them
/ @return the date or dates
/ @eg .qetl.io.days_of[`:/no/such/root;2026.01.02D10:00:00.000000000]  ->  2026.01.02
.qetl.io.days_of:{[root;times] $[.qetl.io.is_scoped root; .qetl.io.scoped_day_of times; `date$times]}

/ Private: append one window into its date partitions.
/ @private
.qetl.io.write_hdb:{[root;partition_column;target;batch]
    if[0=count batch; :0];
    .qetl.io.restore_retired[root;target];
    data:.qetl.io.hdb_rows[root;partition_column;target;batch];
    days:.qetl.io.days_of[root;data`time];
    / Every date's types are checked before any is touched, and before .Q.en
    / extends the sym file (#2329).
    {[root;target;data;days;d] .qetl.io.align_part[root;d;target]; .qetl.io.require_part_types[root;hsym `$(string .Q.par[root;d;target]),"/";data where days=d]
        }[root;target;data;days] each distinct days;
    / the sym mutex, only for the enumeration: the table's own claim is already held (#3076)
    data:.qetl.io.sym_locked[root;.qetl.io.enum_rows;(root;data)];
    {[root;target;data;days;d]
        part:hsym `$(string .Q.par[root;d;target]),"/";
        rows:data where days=d;
        / a date with no rows of the table: staged and swapped in whole
        if[.qetl.io.write_first[root;d;target;rows]; :`.qetl.io.touched upsert (root;d;target)];
        / A partition a previous run finished carries p#sym; appending out of order to it is not safe, so the attribute
        / comes off here and finish sorts and puts it back. A declared rule's other attributes (s#time, say) would
        / refuse the append the same way, so every column of the rule loses its own.
        .qetl.io.strip_attribute[root;d;target] each (get ` sv .Q.par[root;d;target],`.d) inter $[count r:.qetl.io.declared_rule[target]; key r; `sym];
        .[{[root;d;target;part;rows] .qetl.io.append_begin[root;d;target;.qetl.io.part_rows[root;d;target];count rows]; part upsert rows; .qetl.io.append_end[root;d;target]};(root;d;target;part;rows);{[root;d;target;part;rows;e]
              / PeachQ's xasc leaves a string column of a finished date as 77h, which its splayed upsert refuses ('nyi):
              / the date is rewritten from a copy instead, staged and swapped in as a keyed write is
              if[not (.qetl.io.on_peachq) and "nyi"~e; 'e];
              .qetl.io.rewrite[root;d;target;{[part;rows;root;d;t] .qetl.io.stage[root;d;t;(flip {x til count x} each flip select from get part),rows]; 1b}[part;rows]]}[root;d;target;part;rows]];
        `.qetl.io.touched upsert (root;d;target);
        }[root;target;data;days] each distinct days;
    count batch}

/ Private: the enumeration domains a table directory's columns are enumerated against.
/ @param part the table directory, a file symbol
/ @return the domain names, `sym symbols when none is enumerated
/ @private
.qetl.io.part_domains:{[part]
    base:string part;
    base:$["/"=last base; base; base,"/"];
    if[()~key hsym `$base,".d"; :`symbol$()];
    dom:{[base;c] x:get hsym `$base,string c; $[(abs type x) within 20 76h; key x; `symbol$()]}[base];
    distinct raze dom each get hsym `$base,".d"}

/ Private: run f over args with this root's enumeration domains (sym, and any other the
/ partitions use) read FROM THE ROOT'S FILES, whatever this process had loaded.
/ A mapped splayed table with an enumerated column cannot be read - meta throws '..sym, and xasc
/ sorts by the symbols it resolves, so a stale copy orders another worker's new symbols as nulls (#3499) -
/ unless the domain is loaded and current. So every read of a mapped partition goes through here: each
/ domain is set from the file under the root it belongs to, and the process's own copy is put back
/ afterwards (or removed, when it had none) - another root's sym is not disturbed. Nothing is written.
/ @param root the HDB root, a file symbol
/ @param parts the table directories to be read, file symbols
/ @param f the function to run
/ @param args its arguments
/ @return what f returns
/ @private
.qetl.io.with_domains:{[root;parts;f;args]
    ds:distinct `sym,raze .qetl.io.part_domains each parts;
    held:{$[x in key `.; (1b;get x); (0b;::)]} each ds;
    {[root;d] file:.Q.dd[root;d]; d set $[()~key file; `symbol$(); get file]}[root] each ds;
    res:.[{[f;a] (1b;f . a)};(f;args);{(0b;x)}];
    {[d;h] $[h 0; d set h 1; ![`.;();0b;enlist d]]}'[ds;held];  / not a query: removes a global variable
    $[res 0; res 1; 'res 1]}

/ Private: refuse rows whose column types are not their partition's own (#2329).
/ .
/ upsert onto a splayed table appends column by column, so a batch with one
/ column of another type threw part-way and left the partition's columns of
/ different lengths. scripts/jobs/attached_forced.q makes the
/ same check for its writer (#2208). Every column the partition has must be
/ in the batch with its type. A general-list column on disk takes only a
/ general list (#2869): a typed vector appended to one throws 'type after the
/ columns before it were written - the same torn partition.
/ `meta get part`, not `meta part`: PeachQ v0.92 still throws 'type on meta of a
/ directory, and on KDB-X the two are the same.
/ @param root the HDB root, whose sym file the partition's enumerated columns are read against
/ @private
.qetl.io.require_part_types:{[root;part;rows]
    if[()~key part; :1b];
    / an empty table is written as a first write is, whatever its types (#3260 COREB-3)
    if[0=count get part; :1b];
    .qetl.io.with_domains[root;enlist part;.qetl.io.check_part_types;(part;rows)]}

/ Private: require_part_types' comparison, run with the partition's enumeration domains loaded.
/ @private
.qetl.io.check_part_types:{[part;rows]
    disk:get part;
    native:exec c!t from meta disk;
    batch:exec c!t from meta rows;
    k:key native;
    bad:k where not (k in key batch) and native[k]=batch k;
    / meta's character hides two more (#3389): a column enumerated against another domain
    / reads "s" as sym's does (.Q.en enumerates a plain symbol against sym), and a nested
    / column is typed by its first row, so an atom further down read as "C" or "J"
    dom:{[x] $[(abs type x) within 20 76h; key x; `sym]};
    ks:k where (native[k]="s") and k in key batch;
    domain:ks where not {[dom;d;r;c] dom[d c]~dom r c}[dom;disk;rows] each ks;
    kn:(k where native[k] in .Q.A) except bad;
    nested:kn where not {[n;r;c] all ((.Q.t?lower n c)=type each r c) or (0h=type each r c) and 0=count each r c}[native;rows] each kn;
    / a column the partition lacks: splayed upsert threw a bare 'mismatch (#3404)
    extra:(key batch) except k;
    if[0=count[bad]+count[domain]+count[nested]+count extra; :1b];
    '"hdb: the batch does not match the partition ",(1_string part)," - nothing was written; ",
        "; " sv ({[n;b;c] string[c],": partition ",$[" "=n c; "a general list"; n c],", batch ",$[not c in key b; "(absent)"; " "=b c; "a general list"; b c]}[native;batch] each bad),
        ({[dom;d;r;c] string[c],": partition enumerated against ",string[dom d c],", batch against ",string dom r c}[dom;disk;rows] each domain),
        ({[n;c] string[c],": partition ",n[c],", batch has a row of another type"}[native] each nested),
        {string[x],": batch only"} each extra}

/ Private: refuse times no date partition can hold: infinite ones, judged on the times, not their dates
/ (PeachQ casts 0Wp to a date in 2292, not 0Wd, #3260 TIME-7), and null ones. The HDB writer and the
/ --any-writer manager (scoped_check_date) both call it.
/ @param target the table
/ @param times the rows' times
/ @return the times
/ @throws error naming the table when a time is infinite or null
/ @private
.qetl.io.require_real_times:{[target;times]
    if[any times in 0W -0Wp;
        '"hdb: ",string[target]," has rows with an infinite time (0Wp or -0Wp) - no date partition can hold them;",
         " give those rows a real time, or drop them, before the write"];
    if[any null times;
        '"hdb: ",string[target]," has rows with a null time - no partition to put them in"];
    times}

/ Private: the batch with the plant's `time` column, refused when it cannot
/ be partitioned, would land in the tickerplant's dates, or would land in a
/ date end of day has not yet handed over (io_hdb_eod.q), or would hold a
/ column named after a virtual one - the partition's `date` or the row
/ index `i` - which a query then reads in place of the real one (#3339).
/ @private
.qetl.io.hdb_rows:{[root;partition_column;target;batch]
    tc:.qetl.plant.time_column;
    virtual:`date`i inter cols batch;
    if[count virtual;
        '"hdb: ",string[target],"'s batch has a column named ",(", " sv string virtual),
         " - a date-partitioned table already has that column virtually, and a query would read",
         " one in place of the other; rename it (trade_date, say) before the write"];
    if[not any (tc;partition_column) in cols batch;
        '"hdb: ",string[target],"'s batch has neither time nor ",string[partition_column]," to partition by"];
    data:$[tc in cols batch; batch; tc xcols ![batch;();0b;enlist[tc]!enlist partition_column]];  / not a query: drops a column from the batch being written
    .qetl.io.require_real_times[target;data tc];
    days:.qetl.io.days_of[root;data tc];
    .qetl.io.require_handed_over[root;target;distinct days];
    data}

/ Private: write a batch under opts`on_conflict, one date partition at a time.
/ .
/ Every partition the batch touches is read, resolved and rewritten whole -
/ which is why `append stays a separate, faster path. Under `replace, every
/ date the WINDOW covers is visited too, rows or not: a day the source has
/ emptied is exactly the day that must lose what it had. Days from today on
/ are never cleared - they are the tickerplant's.
/ .
/ Resolved for every date BEFORE any is written, so a `fail on the third
/ date leaves the first two untouched rather than half a window written.
/ .
/ THE SPILL (#884). A row's key is one row, wherever a writer put it. A
/ stream job stamps a row when it RECEIVES it - at or after the event - so
/ near midnight it can file under the next day a row whose backfill twin
/ files under this one: both writers, one key, two partitions, and a
/ `replace of this day alone would leave the live copy as a duplicate.
/ So under `replace, the partition holding the window's END loses every
/ row whose key the window wrote AND whose time column lies inside the
/ window (#2197: by key alone it deleted the next day's own rows). Only when the key leaves out the time
/ column - with time in the key, a later partition cannot hold the same
/ key - and never in today's partition, which is the tickerplant's: a
/ refill of yesterday cannot reach a row still on its way to end-of-day.
/ Under `upsert too (#3260 ETLSRC-3): an upsert's key is one row, and the
/ live copy filed after midnight was otherwise kept beside the twin.
/ @private
.qetl.io.write_hdb_keyed:{[root;partition_column;target;batch;opts]
    strategy:.qetl.io.require_strategy opts`on_conflict;
    / a date its rebuild streamed (io_hdb_stream.q) is committed whole, whatever the batch (a marker) - before restore_retired, which sweeps staging
    if[`range_from in key opts; if[not null sid:.qetl.io.stream_for[root;target;.qetl.io.days_of[root;opts`range_from]]; :.qetl.io.stream_commit sid]];
    .qetl.io.restore_retired[root;target];
    if[`append=strategy; :.qetl.io.write_hdb[root;partition_column;target;batch]];
    / Shaped even when empty: a `replace of a day the source has emptied
    / still needs the target's columns to resolve against.
    data:.qetl.io.hdb_rows[root;partition_column;target;batch];
    days:.qetl.io.days_of[root;data`time];
    dates:distinct days;
    if[`replace=strategy;
        span:{[f;t] f+til 1+t-f}[.qetl.io.days_of[root;opts`range_from];.qetl.io.days_of[root;opts[`range_to]-1]];
        dates:distinct dates,span where (span<.qetl.io.plant_today root) and
            {[root;target;d] not ()~key hsym `$(string .Q.par[root;d;target]),"/"}[root;target] each span;
        / a visited day is written too, rows or not (#2186)
        .qetl.io.require_eod_done[root;target;dates]];
    .qetl.io.align_part[root;;target] each dates;
    o:opts,enlist[`target]!enlist target;
    / Every refusal before .Q.en extends the sym file, as the append path's: a refused
    / batch's new symbols otherwise stayed in the sym file for good (#3404, #3432 COREB3-12).
    / They resolve against the held partition, and .Q.en has loaded no sym yet: with the root's own (#3499).
    .qetl.io.with_domains[root;{[root;target;d] hsym `$(string .Q.par[root;d;target]),"/"}[root;target] each dates;
        .qetl.io.keyed_refusals;(root;target;data;days;dates;strategy;o)];
    data:.qetl.io.sym_locked[root;.qetl.io.enum_rows;(root;data)];
    / NEW KEYS ARE APPENDED, not resolved into a rewrite (#1086). Every
    / window used to read its date whole, resolve and swap it back, so a
    / day filled window by window was rewritten once per window. Under
    / upsert, ignore and fail, a batch none of whose keys a date already
    / holds resolves to that date plus the batch - folded within itself, per date, as
    / resolve folds it - so it is appended, as the append path does. Only
    / when EVERY date is clean: one clash sends the whole batch the slow way,
    / so a `fail on one date still leaves every date untouched. replace
    / always rewrites - it removes the window's rows.
    if[not `replace=strategy;
        kc:(),opts`row_key;
        / The fold IS resolve's: each date's rows resolved against an empty
        / table, one call per date as the slow path makes one per partition
        / (#1160; the hand copy drifted once, #1142).
        fo:(`target,())!(),target;
        folds:{[strategy;kc;data;days;fo;d]
            .qetl.io.resolve[strategy;0#data;data where days=d;fo,enlist[`row_key]!enlist kc]}[strategy;kc;data;days;fo] each dates;
        fold:raze folds;
        clean:{[root;target;kc;rows;d]
            part:hsym `$(string .Q.par[root;d;target]),"/";
            if[()~key part; :1b];
            if[not (exec t from meta rows)~exec t from meta get part; :0b];
            / the partition's existing keys: a logged query (.qetl.query.local), so the switch shows it
            not any (kc#rows) in .qetl.query.local[`storage;{[part;kc] ?[part;();0b;kc!kc]};(part;kc)]}[root;target;kc]'[folds;dates];
        / ...and the next day owes it no late-filed twin (#3260 ETLSRC-3): that is the full path's
        if[(all clean) and not count .qetl.io.spill_steps[root;target;data;opts;dates;strategy];
            .qetl.io.write_hdb[root;partition_column;target;fold]; :count fold]];
    / The window is cleared on opts`time_column - the column it was cut on, as
    / the output holds it (#972) - while the PARTITION is still by `time`. They
    / differ when a transform moves time (markouts: trade_time+horizon), and
    / then the visited dates are cleared - the window's own days and the
    / batch's - and the day the window ends on (spill). A row filed later than
    / that, which this batch no longer produces, is not reached.
    / NO ROW OF THE WINDOW ON DISK: the replace is an append (#3102, io_hdb_window.q)
    if[`replace=strategy;
        fold:.qetl.io.window_append[root;target;data;days;dates;o];
        / a key without time may also owe the next day's late-filed twins: that is the full path's
        spills:$[0b~fold; 0b; count .qetl.io.spill_steps[root;target;data;opts;dates;strategy]];
        if[(not 0b~fold) and not spills; .qetl.io.write_hdb[root;partition_column;target;fold]; .qetl.io.log_next_day[root;target;data;opts;dates]; :count fold]];
    was:.qetl.io.stands[root;;target] each dates; / before any is read
    plan:{[root;target;data;days;strategy;o;d]
        part:hsym `$(string .Q.par[root;d;target]),"/";
        rows:data where days=d;
        / A COPY, not the mapped table: the partition is about to be
        / rewritten from the result, and a result that still pointed into
        / the files being overwritten would read them mid-write.
        / Copied by indexing every column, not by -9!-8!: on KDB-X that
        / round trip returns a mapped splayed table still (so `in` throws
        / 'splay), and turns an enumerated sym into plain symbols (so the
        / splayed `set` below throws 'type). Indexing keeps the enumeration.
        existing:$[()~key part; 0#rows; flip {x til count x} each flip select from get part];
        rows:.qetl.io.without_superseded[existing;rows;o];
        r:.qetl.io.resolve[strategy;existing;rows;o];
        if[`fill=strategy; .qetl.io.log_fill[target;existing;rows;o]];
        if[`replace=strategy; .qetl.io.log_spared[target;r;rows;o;d]];
        (part;d;.qetl.io.plain r;.qetl.io.written[strategy;existing;rows;r;o])
        }[root;target;data;days;strategy;o];
    steps:plan each dates;
    spill:.qetl.io.spill_steps[root;target;data;opts;dates;strategy];
    / STAGED, THEN SWAPPED; a date another process wrote to meanwhile is resolved again. Writing `set` straight onto the live partition
    / rewrote it column by column while the HDB had it mapped: a kill part way
    / left columns of different lengths, and a reload in between mapped a
    / half-written table. Every date is written whole into the staging area
    / first - an error there leaves the HDB exactly as it was - and only then
    / renamed into place, one directory at a time.
    {[root;target;step] .qetl.io.stage[root;step 1;target;step 2]}[root;target] each steps;
    again:{[plan;root;d;t] st:plan d; `.qetl.io.redone set st 3; .qetl.io.stage[root;d;t;st 2]; 1b}[plan];
    n:{[root;target;again;step;was]
        r:.[{.qetl.io.swap . x; 1b};enlist (root;step 1;target;was);{[e] e}];
        if[not 1b~r; if[not r like "*",.qetl.io.changed_text; 'r]; .qetl.io.rewrite[root;step 1;target;again]];
        `.qetl.io.touched upsert (root;step 1;target);
        $[1b~r; step 3; .qetl.io.redone]}[root;target;again]'[steps;was];
    if[count spill;
        .qetl.io.rewrite[root;d:(first spill) 1;target;{[data;opts;dates;strategy;root;d;t]
            sp:.qetl.io.spill_steps[root;t;data;opts;dates;strategy];
            $[count sp; [.qetl.io.stage[root;d;t;(first sp) 2]; 1b]; 0b]}[data;opts;dates;strategy]];
        `.qetl.io.touched upsert (root;d;target)];
    if[`replace=strategy; .qetl.io.log_next_day[root;target;data;opts;dates]];
    / the rows written, not the batch: a repeated key folds (#2870)
    sum "j"$n}

/ Private: the rows the last date resolved again came to (write_hdb_keyed).
/ @private
.qetl.io.redone:0

/ Private: throw what a keyed write would refuse, before anything is enumerated
/ or written (#3432 COREB3-12). Per date: the append path's own check of the
/ partition's types (#2329, #3389); resolve on the partition's first row, for
/ its column, type, guid-key and replace-window refusals; and under `fail,
/ resolve on the partition's whole key, for a clash. The batch's symbols are still
/ plain here, which these compare as the enumerated ones they will become.
/ @param data the batch, shaped by hdb_rows and not enumerated
/ @param days the partition date of each row
/ @param dates every date the write visits
/ @param o the write's options, with target
/ @return 1b when nothing is refused
/ @private
.qetl.io.keyed_refusals:{[root;target;data;days;dates;strategy;o]
    {[root;target;data;days;strategy;o;d]
        part:hsym `$(string .Q.par[root;d;target]),"/";
        rows:data where days=d;
        held:not ()~key part;
        / the append path's own check first, so a keyed batch is refused as an append is (#3404)
        if[held and count rows; .qetl.io.require_part_types[root;part;rows]];
        existing:$[held; flip {x til 1&count x} each flip select from get part; 0#rows];
        .qetl.io.resolve[strategy;existing;rows;o];
        if[held and (`fail=strategy) and count[rows] and count existing;
            kc:(),o`row_key;
            ks:.qetl.query.local[`storage;{[part;kc] ?[part;();0b;kc!kc]};(part;kc)];
            .qetl.io.resolve[`fail;ks;kc#rows;o]];
        }[root;target;data;days;strategy;o] each dates;
    1b}

/ Private: the spill steps a keyed write owes (#884): spill's, with a window to
/ judge by and a key that leaves out `time, under `replace, or under `upsert
/ when the key leaves out the window column too; () otherwise.
/ @private
.qetl.io.spill_steps:{[root;target;data;opts;dates;strategy]
    if[not strategy in `replace`upsert; :()];
    if[not all `row_key`time_column`range_from`range_to in key opts; :()];
    if[`time in (),opts`row_key; :()];
    if[(opts[`time_column] in (),opts`row_key) and strategy=`upsert; :()];
    .qetl.io.spill[root;target;data;opts;dates;strategy]}

/ Private: the partition after a keyed window, without the window's late-filed twins:
/ rows whose key the window wrote AND that are the window's own - their time
/ column lies inside the window, or their key holds an event date or
/ timestamp, which no other day's row can share (#3260 ETLSRC-3: a decoder's
/ row keyed by its broker time, stamped just after midnight). A partitioned
/ worker's twins are its own partition's only (#3260 COREB-1): a sibling's
/ row sharing a key that omits the partition column is not this window's.
/ .
/ Under a `replace cut on another column than `time, also every row of the window filed there, whatever its key: a bar
/ stamped with its end, a markout with its horizon, that the batch no longer makes. A batch holding any row of that day
/ clears them as it plans the day; one holding none left them.
/ .
/ Empty when there is nothing to do: the window ends at midnight on a day
/ already planned, on today or later, on a day with no such partition, or
/ on one holding none of the keys. Only the key, window and partition
/ columns are read until a twin is found.
/ @param root the HDB root
/ @param target the table
/ @param data the window's rows, enumerated
/ @param opts the write's options: row_key, time_column, range_from, range_to,
/   and partition_column and partition for a partitioned worker
/ @param dates the dates already planned
/ @param strategy `replace or `upsert
/ @return () or one (part;date;rows) step, as write_hdb_keyed plans them
/ @private
.qetl.io.spill:{[root;target;data;opts;dates;strategy]
    d:.qetl.io.days_of[root;opts`range_to];
    part:hsym `$(string .Q.par[root;d;target]),"/";
    if[(d in dates) or (d>=.qetl.io.plant_today root) or ()~key part; :()];
    tc:opts`time_column;
    whole:$[(strategy=`replace) and not tc=`time; 0=count .qetl.io.eod_waiting[root;enlist d]; 0b];
    / a key holding the window's own time has no twin elsewhere: only the whole window is cleared, on a day end of day has handed over
    kc:$[tc in (),opts`row_key; `symbol$(); (),opts`row_key];
    pc:$[(`partition_column in key opts) and not null opts`partition_column; opts`partition_column; `];
    have:cols tbl:get part;
    if[not all (kc,tc) in have; :()];
    rc:distinct kc,tc,$[null pc; `symbol$(); pc],$[`life_columns in key opts; opts`life_columns; `symbol$()];
    if[not all rc in have; :()];
    / a logged query (.qetl.query.local), as the fast path's key check is
    sel:.qetl.query.local[`storage;{[part;rc] ?[part;();0b;rc!rc]};(part;rc)];
    / A key alone proves nothing - the next day's row of the same account is a
    / different row (#2197) - unless the key itself is an event time.
    / A row whose subject ended inside the window is its late-filed twin too (window_rows).
    own:.qetl.io.window_rows[sel;opts];
    if[any (type each data kc) in 12 14 15h; own[1]:count[sel]#1b];
    if[not null pc; own:own and\: (sel pc)=opts`partition];
    hit:$[count kc; own[1] and (kc#sel) in kc#data; count[sel]#0b] or $[whole; own 0; count[sel]#0b];
    if[not any hit; :()];
    existing:flip {x til count x} each flip select from tbl;
    / a worker that spares by subject clears here what the batch holds or could have made; a name corrected away is left (remade)
    if[`subject in key opts;
        hit[i]:.qetl.io.remade[existing i:where hit;data;opts];
        if[not any hit; :()]];
    enlist (part;d;.qetl.io.plain existing where not hit)}

/ Private: refuse, by name, a writer step whose module this process never loaded (#3157 ARCH-6).
/ The plant, the pointer columns and the compression policy load after this file, so they are
/ read at call time; a lock-only loader (scripts/hdb/lock.q) loads this file without them and
/ never writes. A writer without them once wrote unsorted, unnumbered or uncompressed
/ partitions and said nothing.
/ @param step what needs the module, for the message
/ @param probe the namespace and the name in it the module defines, as `ns`name
/ @param file the file that defines it
/ @return the generic null when the module is loaded
/ @throws error naming the step, the missing name and the file to load
/ @private
.qetl.io.require_module:{[step;probe;file]
    if[(last probe) in key first probe; :(::)];
    '"io_hdb: ",step," needs ",string[` sv probe]," - load ",file," (src/etl/init.q loads it)"}

/ Private: the declared sort rule of `tbl` as column -> attribute in sort order
/ (` for none), or the empty dictionary when the table declares none (#1861).
/ A table the plant does not know, as a scoped writer's, has no rule: the
/ default applies. A process that never loaded the plant is refused.
/ @param tbl the table
/ @return a dictionary of sort column to attribute, empty when nothing is declared
/ @throws error when .qetl.plant is not loaded
/ @private
.qetl.io.declared_rule:{[tbl]
    .qetl.io.require_module["the sort rule of ",string tbl;`.qetl.plant`sort_rules;"src/etl/plant_registry.q"];
    exec column!att from .qetl.plant.sort_rules where table=tbl}

/ Private: how a partition of `tbl` with columns `c` is finished: the declared
/ sort rule, else sym then time with p# on sym - a table with no sym gets no
/ attribute, and xasc leaves s# on its first sort column.
/ @param tbl the table
/ @param c the partition's columns
/ @return a dictionary of sort column to attribute, in sort order
/ @private
.qetl.io.sort_rule:{[tbl;c]
    if[count r:.qetl.io.declared_rule[tbl]; :r];
    order:`sym`time inter c;
    order!{$[x=`sym;`p;`]} each order}

/ Private: sort a partition by its rule and put each attribute on, which is every
/ column file this finish rewrites.
/ @private
.qetl.io.sort_and_attribute:{[part;rule]
    if[count rule; (key rule) xasc part];
    .qetl.io.attribute_columns[part;rule]}

/ Private: put each attribute of a rule on its column file - what a partition already in order needs (a streamed one).
/ @private
.qetl.io.attribute_columns:{[part;rule]
    {[part;col;a] if[not null a; @[part;col;#[a;]]]}[part]'[key rule;value rule];
    }

/ Private: give a finished partition its row numbers, for a table that declares a row-number column
/ (.qetl.plant.row_ids): each row's position in the partition AS NOW SORTED. Written after the sort,
/ never before, because the sort is what fixes a row's position; and in the staged copy with it, so
/ the swap puts the sorted rows and their numbers in together.
/ @param part the staged table directory, a file symbol with a trailing slash
/ @param tbl the table
/ @private
.qetl.io.assign_row_ids:{[part;tbl]
    .qetl.io.require_module["the row numbers of ",string tbl;`.qetl.plant`row_ids;"src/etl/plant_tables.q"];
    .qetl.io.require_module["the pointer columns of ",string tbl;`.qetl.mapped.pointers`write;"src/etl/core/mapped_pointers.q"];
    if[not tbl in key .qetl.plant.row_ids; :(::)];
    col:.qetl.plant.row_ids tbl;
    base:-1_string part;
    c:get hsym `$base,"/.d";
    others:c except col;
    if[(not col in c) or 0=count others; :(::)];
    (hsym `$base,"/",string col) set til count get hsym `$base,"/",string first others;
    / the pointer columns of the table's declared conditions (#3000) lie on the same final order
    .qetl.mapped.pointers.write[part;tbl];}

/ Private: sort a staged partition by its rule, put each attribute on, and number its rows.
/ @private
.qetl.io.order_partition:{[part;rule;tbl]
    .qetl.io.sort_and_attribute[part;rule];
    .qetl.io.assign_row_ids[part;tbl]}

/ Private: what this partition is compressed with when it is finished: the
/ table's write-time triple, or the empty list; refused where the policy module is
/ not loaded. On PeachQ v0.92 the sort compresses under .z.zd as on KDB-X, but -19!
/ is 'nyi, and a column override is applied with it (.qetl.compression.apply_columns,
/ #2153): so there a table with an override is left uncompressed rather than
/ compressed only in part.
/ @private
.qetl.io.write_triple:{[tbl;part]
    .qetl.io.require_module["the compression of ",string tbl;`.qetl.compression`for_write;"src/etl/core/compression.q"];
    if[.qetl.io.on_peachq and count .qetl.compression.column_triples tbl; :()];
    .qetl.compression.for_write[tbl;part]}

/ Private: sort and attribute these partitions of `root`, fill every
/ partition with every table, and forget them.
/ @param root the HDB directory
/ @param todo a table of dt and tbl
/ @return how many partitions were finished
/ @private
.qetl.io.finish_parts:{[root;todo]
    / Nothing to finish.
    if[0=count todo; :0];
    .qetl.io.restore_retired[root;] each distinct todo`tbl;
    .qetl.io.finish_part[root]'[todo`dt;todo`tbl];
    / Not over a native stack's root (io_hdb_scoped.q): it would fill dates and
    / tables nobody asked about.
    / .Q.chk fills EVERY partition of the root, so it must not run while one
    / waits for end of day: its empty tables there are what makes movetohdb abort (#2186).
    / Every table a dead writer left retired goes back FIRST (#2866): .Q.chk
    / would fill its missing partition with an empty table, which its owner's
    / sweep then took for the replacement and deleted the retired rows.
    if[not .qetl.io.is_scoped root;
        $[count w:.qetl.io.eod_waiting[root;.qetl.io.part_dates root];
            .qetl.log.ch.warn[`eod;"not filling the HDB's missing tables - a partition is still waiting for end of day";enlist[`waiting]!enlist w];
            [.qetl.io.restore_every_retired root; .Q.chk root]]];
    `.qetl.io.touched set .qetl.io.touched except ([] hdb_root:count[todo]#root),'todo;
    count todo}

/ Private: is this partition finished, as finish_parts leaves it?
/ .
/ Read off the file, because `touched` lives in the process that wrote it and
/ dies with it. finish_parts puts p# on sym, and xasc leaves s# on time for a
/ table without sym; write_hdb takes p# OFF when it appends. So a partition
/ with neither was written and never finished. One with neither column has
/ nothing to judge by and reads as finished, as does one that does not exist or holds no rows.
/ @private
.qetl.io.is_finished:{[root;d;t] .qetl.io.is_finished_in[root;string .Q.par[root;d;t]]}

/ Private: 1b where PeachQ drops the declared attribute from a column file, so a partition is not judged by it there:
/ g#, u#, and s# on an enumerated symbol column (p# and s# elsewhere are kept). Nothing is excused on KDB-X.
/ @private
.qetl.io.attr_unkept:{[file;a] $[not .qetl.io.on_peachq; 0b; a in `g`u; 1b; a=`s; (type get file) within 20 76h; 0b]}

/ Private: is_finished of the table directory at `base`, wherever it is - a reader that found the
/ partition itself (a segmented root, relative segments) judges the one it found, not the one .Q.par
/ computes from the root (#3499).
/ @param root the HDB root
/ @param base the table's directory, a string without a trailing slash
/ @return 1b when finished, or when there is nothing to judge
/ @private
.qetl.io.is_finished_in:{[root;base]
    t:`$last "/" vs base;
    if[(()~key hsym `$base,"/.d") or .qetl.io.part_empty base; :1b];
    c:get hsym `$base,"/.d";
    / A declared rule is judged by its own attributes, or by its order where
    / it declares none it can keep: see attr_unkept.
    if[count r:.qetl.io.declared_rule[t];
        / `#`, not `r where`: indexing a dictionary by its keys gives a list of
        / values, whose key is no column name (#1891)
        have:(key[r] where not {[base;c;a] (null a) or .qetl.io.attr_unkept[hsym `$base,"/",string c;a]}[base]'[key r;value r])#r;
        :$[0=count have;
            .qetl.io.in_order[root;base;key r];
            all {[base;col;a] a=attr get hsym `$base,"/",string col}[base]'[key have;value have]]];
    $[`sym in c; `p=attr get hsym `$base,"/sym";
      `time in c; `s=attr get hsym `$base,"/time";
      1b]}

/ Private: is the partition at `base` sorted by `order`, finish's sort columns?
/ How a declared rule with no attribute tells a finished partition.
/ @private
.qetl.io.in_order:{[root;base;order]
    if[0=count order; :1b];
    t:flip order!{[base;x] get hsym `$base,"/",string x}[base] each order;
    .qetl.io.with_domains[root;enlist hsym `$base,"/";{[order;t] t~order xasc t}[order];enlist t]}

/ Private: queue the partitions of `target` in [range_from;range_to) that
/ were written and never finished, for the next finish.
/ @private
.qetl.io.recover_hdb:{[root;target;from_ts;to_ts]
    if[not from_ts<to_ts; :0];
    / First what a killed keyed write left in staging, so the partitions read
    / below are the ones the HDB will map.
    restored:.qetl.io.sweep_staging[root;target];
    span:{[f;t] f+til 1+t-f}[.qetl.io.days_of[root;from_ts];.qetl.io.days_of[root;to_ts-1]];
    / A table with a column file missing is set aside first (#2185), so the trim
    / below never meets a column it cannot read.
    quarantined:span where .qetl.io.quarantine_incomplete[root;;target] each span;
    torn:span where .qetl.io.repair_torn[root;;target] each span;
    if[(restored>0) or (count torn) or count quarantined;
        @[{.qetl.log.ch.warn[`storage;"repaired partitions a killed write left behind";x]};
          `restored`trimmed`quarantined!(restored;torn;quarantined);{[e] (::)}]];
    / A trimmed partition is queued whatever its attributes say: trimming
    / rewrote only the long columns, so p#sym can survive on a partition that
    / still needs re-sorting.
    ds:distinct torn,span where not .qetl.io.is_finished[root;;target] each span;
    `.qetl.io.touched upsert ([] hdb_root:count[ds]#root; dt:ds; tbl:count[ds]#target);
    count ds}

/ Private: every partition this root was written to.
/ @private
.qetl.io.finish_hdb:{[root;ignored]
    .qetl.io.stream_drop root;
    .qetl.io.stream_settle[root;0Wd]+.qetl.io.finish_parts[root;distinct select dt, tbl from .qetl.io.touched where hdb_root=root]}

/ Private: the partitions of this root dated wholly before `upto` - every one
/ written, when it is 0Wp: a newest-first run's (window_order.q) - and how many
/ of its partitions are still open after them.
/ @private
.qetl.io.flush_hdb:{[root;upto]
    before:$[0Wp=upto; 0Wd; .qetl.io.days_of[root;upto]];
    n:.qetl.io.stream_settle[root;before]+.qetl.io.finish_parts[root;distinct select dt, tbl from .qetl.io.touched where hdb_root=root, dt<before];
    `finished`pending!(n;count distinct select dt, tbl from .qetl.io.touched where hdb_root=root)}

\d .
