/ uqs_whole_log.q - stp1's logs keep no half message after a disk that was full for a moment.
/ .
/ TorQ appends each batch to its table's log and goes on after an append that failed. A full disk leaves the first part of
/ that batch in the file; once there is space again every later batch lands after it, is accepted, and is read by no replay:
/ an rdb1, wdb1 or job restarted later in the day comes back without them. So an append that fails has its log cut back to
/ where it ended before, and the error goes to the publisher as it did.
/ .
/ stp1 loads this after TorQ's own segmented tickerplant code and BEFORE segmentedtickerplant.q, which reads .stplg.upd as
/ it starts (VENDORED_LOAD_OVERLAY in python/uqs/src/uqs/stack/procs.py).
/ shortcut: `memorybatch (not the default) logs from the timer, which is not wrapped; wrap .stplg.zts when a plant uses it.

/ Shorten a log in place to `n` bytes and open it again there, for every table it holds. The dd copies nothing and ends the
/ file where it seeks to: no space is needed, which a full disk has not got.
/ @param lname the log, a file symbol
/ @param n its new size in bytes
/ @throws error when it cannot be cut
/ @private
.qtorq.wholelog.cut:{[lname;n]
    system "dd if=/dev/null of='",(ssr[1_string lname;"'";"'\\''"]),"' bs=1 seek=",(string n)," 2>/dev/null";
    if[not n=hcount lname; '"it is ",(string hcount lname)," bytes, not ",string n];
    was:exec distinct handle from `..currlog where logname=lname,not null handle;
    h:hopen lname;
    / `currlog, not `..currlog: PeachQ does not refresh the loghandles view for the second spelling
    update handle:h from `currlog where logname=lname,not null handle;
    {[h] @[hclose;h;::]} each was;}

/ Run one of TorQ's functions that append to the log of `nm`, and leave no half message when it fails.
/ @param nm the log's name in currlog: a table, or the error log
/ @param f the function
/ @param args its arguments, a list
/ @return nothing
/ @throws what f throws
/ @private
.qtorq.wholelog.guarded:{[nm;f;args]
    lname:(`..currlog nm)`logname;
    n:$[null lname; 0N; @[hcount;lname;0N]];
    r:.[{[f;args] f . args; (1b;"")};(f;args);{[e] (0b;e)}];
    if[r 0; :(::)];
    if[not null n;
        if[n<@[hcount;lname;0N];
            .[{[lname;n] .qtorq.wholelog.cut[lname;n]; .lg.e[`uqs_whole_log;"a batch could not be logged and was refused; ",(string lname)," is cut back to its whole messages, ",(string n)," bytes"]};(lname;n);
                {[lname;n;e] .lg.e[`uqs_whole_log;(string lname)," ends in half a message at byte ",(string n)," and could not be cut back: ",e,". No replay reads what is logged after it: restart stp1, which opens a new log"]}[lname;n]]]];
    'r 1}

/ @private
.qtorq.wholelog.install:{[]
    {[b] .stplg.upd[b]:{[f;t;x;now] .qtorq.wholelog.guarded[t;f;(t;x;now)]}[.stplg.upd b]} each `defaultbatch`immediate;
    .stplg.badmsg:{[f;e;t;x] .qtorq.wholelog.guarded[.stplg.errorlogname;f;(e;t;x)]}[.stplg.badmsg];}

if[`badmsg in key `.stplg; if[not 104h=type .stplg.badmsg; .qtorq.wholelog.install[]]];
