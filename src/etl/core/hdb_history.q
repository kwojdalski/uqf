/ hdb_history.q - what the files around an HDB say of its past (.qetl.io): which days a tickerplant logged rows on, and whether an HDB
/ root that holds no day is a new one or one whose volume is not mounted.
/ .
/ It stands alone, as hdb1 and wdb1 load it beside TorQ's own code (python/uqs/src/uqs/stack/fence_load.py).
/ python/uqs/src/uqs/stack/left_over.py answers the same two questions without a q; tests/test_left_over.py holds the two equal.

\d .

/ Private: a directory's entries as strings, none when it is not there.
/ @private
.qetl.io.entries:{[dir] k:@[key;dir;()]; $[11h=type k; string k; ()]}

/ Private: a tickerplant's day directories, `<procname>_<YYYY.MM.DD>, under its log root.
/ @private
.qetl.io.log_dirs:{[logs] n where (n:.qetl.io.entries logs) like "?*_[0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9]"}

/ Does a tickerplant's log of a day hold a row of a table the WDB saves? By file size alone: an empty log is its 8-byte header, and
/ the last four bytes of a gzipped one are the size it had.
/ @param logs the log root (TorQ's KDBTPLOG), a file symbol
/ @param day a date
/ @return 1b when one does
/ @eg .qetl.io.day_logged[`:/no/such/tplogs;2026.01.05]  ->  0b
.qetl.io.day_logged:{[logs;day]
    held:{[dir]
        n:.qetl.io.entries dir;
        n:n where not any n like/: ("stpmeta*";"*_heartbeat_*";"*_logmsg_*";"*_segmentederrorlogfile_*");
        any {[dir;n] f:` sv dir,`$n;
            8<@[{[f;gz] $[gz; 0x0 sv reverse read1 (f;hcount[f]-4;4); hcount f]}[;n like "*.gz"];f;0]}[dir] each n};
    any held each ` sv/: logs,/:`$d where (d:.qetl.io.log_dirs logs) like "*_",string day}

/ Why an HDB root that holds no day is taken for one whose volume is not mounted, "" when it is not.
/ .
/ A new HDB, and an unmounted one's empty mount point, look the same from inside. Outside, a used one has left its sym file's size recorded
/ beside it (io_hdb_claims.q), or the tickerplant's log of an earlier day the WDB no longer holds, which was therefore saved
/ somewhere. Either will do: the record can lie on the volume that is missing. A stack stopped on its first evening still has that
/ day in the WDB's directory, and is new. An empty file `<root>.new says that the root is meant to be empty.
/ shortcut: the coverage ledger is not asked. Its claims do not say which HDB, and a live job's stand for rows not saved yet.
/ @param root the HDB root, a file symbol
/ @param logs the tickerplants' log root, a file symbol
/ @param wdb the WDB's directory, a file symbol
/ @return the reason, with the ways out
/ @eg .qetl.io.unmounted[`:/no/such/hdb;`:/no/such/tplogs;`:/no/such/wdbhdb]  ->  ""
.qetl.io.unmounted:{[root;logs;wdb]
    if[any (root;logs;wdb) in (`:;`); :""];
    n:.qetl.io.entries root; new:hsym `$(1_string root),".new";
    if[(any n like "[0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9]") or any n like "par.txt"; :""];
    if[not ()~key new; :""];
    size:0^"J"$first " " vs @[{first read0 x};hsym `$(1_string root),".size";""];
    days:asc distinct "D"$-10#'.qetl.io.log_dirs logs;
    days:days where (days<.z.d) and not days in "D"$.qetl.io.entries wdb;
    days:days where .qetl.io.day_logged[logs] each days;
    if[(0=count days) and (size=0) or any n like "sym"; :""];
    / the ways out first: q keeps 254 characters of a thrown text
    "no day in the HDB at ",(1_string root),", but ",
        $[count days; "the tickerplant logged ",(string last days),", which wdb1 has saved"; "its sym file is on record with ",(string size)," bytes"],
        ". Volume not mounted? Mount it, then start again. New, or emptied on purpose? `touch ",(1_string new),"`"}
