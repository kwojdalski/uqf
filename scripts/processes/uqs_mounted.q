/ uqs_mounted.q - whether an HDB root that holds no day is a new one, or one whose volume is not mounted (.qtorq.mounted).
/ .
/ hdb1, hdb2 and wdb1 ask it as they start (uqs_first_day.q, uqs_sym_check.q) and do not start on the latter. Loaded after
/ src/etl/core/io_hdb.q and io_hdb_claims.q, which name the files beside an HDB, and hdb_history.q (HISTORY in
/ python/uqs/src/uqs/stack/fence_load.py). python/uqs/src/uqs/stack/left_over.py answers the same without a q, and
/ python/uqs/tests/test_left_over.py holds the two equal.

/ Private: does an HDB root hold a day?
/ @private
.qtorq.mounted.holds_day:{[root] any .qetl.io.entries[root] like "[0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9]"}

/ Private: the empty file beside a root that says it is meant to hold no day.
/ @private
.qtorq.mounted.marker:{[root] hsym `$(-10_.qetl.io.hdb_lock root),"new"}

/ Take that file away once the root holds a day: left lying, it would hide the day its volume is not mounted. Called by whatever
/ has just written a day, and at a start.
/ @param root the HDB root, a file symbol
/ @return 1b when it went
/ @eg .qtorq.mounted.no_longer_new `:/no/such/hdb  ->  0b
.qtorq.mounted.no_longer_new:{[root] $[()~key m:.qtorq.mounted.marker root; 0b; .qtorq.mounted.holds_day root; @[{hdel x; 1b};m;0b]; 0b]}

/ Why an HDB root that holds no day is taken for one whose volume is not mounted, "" when it is not.
/ .
/ A new HDB, and an unmounted one's empty mount point, look the same from inside. Outside, a used one has left its sym file's size recorded
/ beside it (.qetl.io.domain_record), or the tickerplant's log of an earlier day the WDB no longer holds, which was therefore saved
/ somewhere. Either will do: the record can lie on the volume that is missing. A stack stopped on its first evening still has that
/ day in the WDB's directory, and is new. An empty file `<root>.new says that the root is meant to be empty (marker).
/ shortcut: the coverage ledger is not asked. Its claims do not say which HDB, and a live job's stand for rows not saved yet.
/ @param root the HDB root, a file symbol
/ @param logs the tickerplants' log root, a file symbol
/ @param wdb the WDB's directory, a file symbol
/ @return the reason, with the ways out
/ @eg .qtorq.mounted.refusal[`:/no/such/hdb;`:/no/such/tplogs;`:/no/such/wdbhdb]  ->  ""
.qtorq.mounted.refusal:{[root;logs;wdb]
    if[any (root;logs;wdb) in (`:;`); :""];
    n:.qetl.io.entries root; new:.qtorq.mounted.marker root;
    if[.qtorq.mounted.holds_day[root] or (any n like "par.txt") or not ()~key new; :""];
    size:0^first .qetl.io.domain_known .qetl.io.domain_record root;
    days:asc distinct "D"$-10#'.qetl.io.log_dirs logs;
    days:days where (days<.z.d) and not days in "D"$.qetl.io.entries wdb;
    days:days where .qetl.io.day_logged[logs;;"*"] each days;
    if[(0=count days) and (size=0) or any n like "sym"; :""];
    / the ways out first: q keeps 254 characters of a thrown text
    "no day in the HDB at ",(1_string root),", but ",
        $[count days; "the tickerplant logged ",(string last days),", which is not in wdb1's directory (saved, unless wdb1 did not run)"; "its sym file is on record with ",(string size)," bytes"],
        ". Volume not mounted? Mount it, then start again. New, or emptied on purpose? `touch ",(1_string new),"`"}
