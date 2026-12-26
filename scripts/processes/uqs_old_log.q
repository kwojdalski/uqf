/ uqs_old_log.q - stp1 does not start on a day's log whose rows were written under other columns than its tables have.
/ .
/ A tickerplant opens the next day's log at the roll, and writes to it until it is stopped. A release that changed a column's
/ type or name since then starts into that log: rdb1 and wdb1 replay it, the first old row gives a string column of the table
/ the old type (it is an untyped list until then), and every later insert of the DAY is refused with a bare 'type - no row of
/ the table reaches the RDB, nor, through wdb1, the HDB. One with a column more or less is refused by its length. So the plant,
/ which knows both the columns recorded with each log (stpmeta) and its own, compares them before it opens anything, and exits
/ naming the table, the columns and the way out. Every process that replays the day replays this plant's log, so this one
/ place is before them all.
/ .
/ stp1 loads this after TorQ's own segmented tickerplant code and BEFORE segmentedtickerplant.q, whose init calls
/ .stplg.createdld (VENDORED_LOAD_OVERLAY in python/uqs/src/uqs/stack/procs.py). `uqs data replay` loads it for the
/ comparison alone (stack/replay_tables.py).

/ The names of q's types, by number: 0 is an untyped list, which is what a string column is in a declared table.
.qtorq.logshape.names:(0 1 2 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19h)!`string`boolean`guid`byte`short`int`long`real`float`char`symbol`timestamp`month`date`datetime`timespan`minute`second`time

/ A table's columns, each with the name of its type.
/ @param t a table
/ @return a dictionary, in the table's order
/ @eg .qtorq.logshape.of ([] sym:`$(); id:())  ->  `sym`id!`symbol`string
.qtorq.logshape.of:{[t] t:0!t; (cols t)!`nested^.qtorq.logshape.names type each value flip t}

/ How the columns a log's rows were written under differ from the table's, for a reader. With the live schema change on, a log
/ narrower at the END does not: every replay pads its rows (uqs_replay_pad.q).
/ @param logged the table recorded with the log
/ @param declared the table a replay inserts into
/ @return the differences, "" when a row of the log fits the table
/ @eg .qtorq.logshape.differs[([] sym:`$(); id:`$());([] sym:`$(); id:())]  ->  "id is a symbol in the log, now a string"
/ @eg .qtorq.logshape.differs[([] a:1 2);([] a:0#0; b:0#0)]  ->  "b is not in the log"
.qtorq.logshape.differs:{[logged;declared]
    was:.qtorq.logshape.of logged; now:.qtorq.logshape.of declared;
    if[was~now; :""];
    if[(enlist"1")~getenv`UQF_EXPERIMENTAL_LIVE_SCHEMA; if[was~(count was)#now; :""]];
    both:(key was) inter key now;
    said:({(string x)," is not in the log"} each (key now) except key was),
        ({(string x)," is only in the log"} each (key was) except key now),
        {[was;now;c] (string c)," is a ",(string was c)," in the log, now a ",string now c}[was;now] each both where not (was both)~'now both;
    $[count said; ", " sv said; "the same columns in another order"]}

/ The tables of a plant's day directory with rows logged under other columns than `declared` has, from what stpmeta recorded. A
/ log nothing was written to holds 8 bytes, whatever it was opened for. A table the plant no longer has is not compared: nothing
/ replays it. Nor is a directory with no stpmeta, or one that cannot be read: TorQ starts a new one.
/ shortcut: a log several tables share (not the default, one per table) counts as holding rows of each of them.
/ @param dir the day's directory, a file symbol
/ @param declared a dictionary of table name to table
/ @return one line per table, "table: its differences"
/ @eg .qtorq.logshape.changed[`:/nonexistent/stp1_2026.10.09;()!()]  ->  ()
.qtorq.logshape.changed:{[dir;declared]
    m:@[get;` sv dir,`stpmeta;{[e] ()}];
    if[not 98h=type m; :()];
    if[not all `logname`schema in cols m; :()];
    / by the last part of the name: the directory may have been moved since
    written:{[dir;f] 8<@[hcount;` sv dir,last ` vs f;0]}[dir] each m`logname;
    raze distinct {[declared;recorded]
        if[not 99h=type recorded; :()];
        ts:(key recorded) inter key declared;
        said:.qtorq.logshape.differs'[recorded ts;declared ts];
        {[t;s] (string t),": ",s}'[ts;said] where 0<count each said}[declared] each (m`schema) where written}

/ Exit rather than start on such a log. The rows are readable by the release that wrote them, and by no other.
/ @param dir the day's directory, a file symbol
/ @param declared a dictionary of table name to table
/ @return nothing, when the plant may open the day's logs
/ @private
.qtorq.logshape.refuse:{[dir;declared]
    if[0=count bad:distinct .qtorq.logshape.changed[dir;declared]; :(::)];
    .lg.e[`uqs_old_log;"not started: the log of this day, ",(1_string dir),", holds rows written under other columns than this release has - ",("; " sv bad),
        ". rdb1 and wdb1 replay it, and would refuse every row of these tables for the rest of the day. Start the release that wrote it and end its day as the upgrading guide (upgrading.md) says. ",
        "To give up what the log holds instead - its rows would reach neither the RDB nor the HDB, and a book that carries positions loses the snapshot that opens it - move the directory out of the log root"];
    exit 1}

/ Once, at the start: the directory of a day the running plant rolls into is new, and it is not a plant's to exit at a roll.
if[`createdld in key `.stplg;
    if[not `uqs_createdld in key `.stplg;
        .stplg.uqs_createdld:.stplg.createdld;
        .stplg.createdld:{[name;date]
            .stplg.uqs_createdld[name;date];
            .stplg.createdld:.stplg.uqs_createdld;
            .qtorq.logshape.refuse[.stplg.dldir;.stpps.schemas];}]];
