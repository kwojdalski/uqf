/ hdb_history.q - which days a tickerplant logged rows on, told by its files (.qetl.io). It stands alone, as wdb1 and hdb1 load it
/ too (scripts/processes/uqs_mounted.q). python/uqs/src/uqs/stack/left_over.py answers the same without a q.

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
/ @param plant the tickerplant's process name, "*" for any
/ @return 1b when one does
/ @eg .qetl.io.day_logged[`:/no/such/tplogs;2026.01.05;"*"]  ->  0b
.qetl.io.day_logged:{[logs;day;plant]
    held:{[dir]
        n:.qetl.io.entries dir;
        n:n where not any n like/: ("stpmeta*";"*_heartbeat_*";"*_logmsg_*";"*_segmentederrorlogfile_*");
        any {[dir;n] f:` sv dir,`$n;
            8<@[{[f;gz] $[gz; 0x0 sv reverse read1 (f;hcount[f]-4;4); hcount f]}[;n like "*.gz"];f;0]}[dir] each n};
    any held each ` sv/: logs,/:`$d where (d:.qetl.io.log_dirs logs) like plant,"_",string day}
