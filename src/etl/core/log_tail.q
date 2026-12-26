/ log_tail.q - where the whole messages of a tickerplant log end after an append that failed, and the cut (.qetl.logtail).
/ .
/ A full disk can leave the first part of a message in a log, and no replay reads past it. Shared by the two plants that
/ write one: tick.q, and stp1 (scripts/processes/uqs_whole_log.q), which loads this file and nothing else of src/etl, so it
/ stands alone. Both ask only once an append has failed: a plant that looked at its log before every batch spent more time
/ on that than on the batch.

\d .

/ Where a log's whole messages end.
/ .
/ Read off the end of the file: what a failed append left there is the start of the bytes it would have written, and
/ sixteen of them (two type bytes, a count, the function and the table's name) are found nowhere else. Fewer than that, or
/ none, cannot be told from the end of the message before, so the log is walked from its start: about a second per GB of
/ large batches, five per GB of one-row ones, and the plant waits.
/ @param path the log, as an hsym
/ @param msg the message whose append failed, as it was given to the log
/ @return the number of bytes that hold whole messages
/ @throws error when the log cannot be read
.qetl.logtail.ended:{[path;msg]
    size:hcount path;
    b:"c"$8_-8!msg;
    / never a whole message: that append would not have failed. 8 bytes are the file's own header
    w:(size-8)&count[b]-1;
    if[w<16; :.qetl.logtail.walk path];
    tail:"c"$read1 (path;size-w;w);
    at:tail ss 16#b;
    / the earliest: a later one is the message's own data
    at:at where {[tail;b;i] (i _ tail)~(count[tail]-i)#b}[tail;b] each at;
    $[count at; (size-w)+first at; .qetl.logtail.walk path]}

/ Private: ended, by reading the whole log. -11!(-2) answers a count, or (count; bytes) when bytes of no message follow.
/ @private
.qetl.logtail.walk:{[path] c:-11!(-2;path); $[-7h=type c; hcount path; last c]}

/ Shorten a file in place to its first `n` bytes. q has no truncate, and writing the head back needs space a full disk has
/ not got; a dd that copies nothing and seeks to `n` ends the file there, on Linux and macOS.
/ @param path the file, as an hsym
/ @param n its new size
/ @return nothing
/ @throws error when the file is not `n` bytes afterwards
.qetl.logtail.cut:{[path;n]
    @[system;"dd if=/dev/null of='",(ssr[1_string path;"'";"'\\''"]),"' bs=1 seek=",string[n]," 2>/dev/null";::];
    if[not n=hcount path; '"it stays at ",string[hcount path]," bytes, not ",string n];}
