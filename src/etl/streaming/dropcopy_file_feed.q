/ dropcopy_file_feed.q - tails a FIX drop-copy log and publishes each line as a record (.qpipe.job.dropcopy_file_feed, #3091).
/ .
/ A venue's drop copy is often a FILE before it is a topic: the session's message log, one
/ ExecutionReport per line, SOH or pipe separated. This job follows such a file the way `tail -f`
/ does and publishes every complete line onto `kafka_message` under the topic uqf.dropcopy.file,
/ the envelope the Kafka consumer publishes: dropcopy_decoder1 reads it with the one decoder
/ it uses for a Kafka topic and the synthetic source. The job decodes nothing, so a line that is
/ not a valid message is the decoder's to count, log and dead-letter, and the tail goes on.
/ .
/ THE COORDINATES. The partition is 0 and the offset counts lines, so a lost line is a gap in
/ the offsets, which is how "no gaps" is checked on order_events. The broker time is the instant
/ the line was read: a file has no broker, and a time that is the same every run would make a
/ re-read look like a redelivery of records the decoder had already seen.
/ .
/ WHERE IT STARTS. At the END of the file, so a restart does not replay the whole log into
/ order_events a second time: the offsets start again at 0 and the decoder takes the
/ restart's records as new. The end is the end of its last COMPLETE line: a line the venue is
/ half-way through writing at start is read whole once it ends, never its tail alone as a record
/ (#3199). UQF_DROPCOPY_FROM=start reads the file from its first line instead, for a one-off load
/ into a stack that has not seen it.
/ .
/ A LINE IS PUBLISHED WHEN IT ENDS. A write that has not yet reached its newline is held until
/ the next poll, never published half. A line is published BEFORE the position moves past it,
/ so a publish that throws is read again: a re-read is a repeat, never a loss. A file that gets
/ shorter has been rotated: it is read again from its start. So has one whose first bytes are no
/ longer the ones read (#3199): a new file already longer than the old read position is not
/ caught by its size, and its first lines were skipped.
/ .
/ CONFIGURATION is environment only (docs/reference/environment.md): UQF_DROPCOPY_FILE, the log
/ to tail (required: the process does not start without it), and UQF_DROPCOPY_FROM.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.
/ `time` is not published - .u.upd stamps its own (invariant 1).

\d .

/ Where rows go. A stub until .qetl.job.stream.wire points it at the tickerplant (the runner) or a recorder (a test).
.qpipe.job.dropcopy_file_feed.publish:.qetl.job.stream.unwired `dropcopy_file_feed;

/ The topic the lines are published under: one of the decoder's.
.qpipe.job.dropcopy_file_feed.topic:`uqf.dropcopy.file

/ The file being tailed, the bytes of it already published, the unfinished line held back, the lines published,
/ and the file's first bytes as read (what tells a rotated file from the one being followed).
.qpipe.job.dropcopy_file_feed.path:""
.qpipe.job.dropcopy_file_feed.pos:0
.qpipe.job.dropcopy_file_feed.pending:""
.qpipe.job.dropcopy_file_feed.offset:0
.qpipe.job.dropcopy_file_feed.head:""

/ How many of a file's first bytes identify it.
.qpipe.job.dropcopy_file_feed.head_bytes:256

/ The first bytes of the file, up to head_bytes and no further than n.
/ @param path the file
/ @param n how many bytes of it may be read
/ @return text
/ @private
.qpipe.job.dropcopy_file_feed.head_of:{[path;n]
    k:n&.qpipe.job.dropcopy_file_feed.head_bytes;
    $[k>0; "c"$read1 (hsym `$path;0;k); ""]}

/ The position just after the file's last newline: where its last complete line ends, 0 when it has none.
/ @param path the file
/ @param size its size
/ @return bytes
/ @eg .qpipe.job.dropcopy_file_feed.line_end["/no/such/dropcopy.log";0]  ->  0
.qpipe.job.dropcopy_file_feed.line_end:{[path;size]
    e:size;
    while[e>0;
        b:e-4096&e;
        chunk:"c"$read1 (hsym `$path;b;e-b);
        nl:where chunk="\n";
        if[count nl; :b+1+last nl];
        e:b];
    0}

/ A fixed clock, for a test; null in a running job.
.qpipe.job.dropcopy_file_feed.clock:0Np

/ The instant a line was read: the clock, or the wall clock when none is set.
/ @return a timestamp
.qpipe.job.dropcopy_file_feed.now:{[] $[null .qpipe.job.dropcopy_file_feed.clock; .z.p; .qpipe.job.dropcopy_file_feed.clock]}

/ The size of the file, 0 while it does not exist yet.
/ @param path the file
/ @return bytes
/ @eg .qpipe.job.dropcopy_file_feed.size "/no/such/dropcopy.log"  ->  0
.qpipe.job.dropcopy_file_feed.size:{[path]
    if[()~key hsym `$path; :0];
    hcount hsym `$path}

/ The complete lines in what was read, and the part of a line still being written.
/ @param held the unfinished line held from the last poll
/ @param fresh the bytes read since, as text
/ @return dict of `lines` (each non-empty, carriage return removed) and `pending` (what follows the last newline)
/ @eg .qpipe.job.dropcopy_file_feed.split["ab";"c\nd\ne"]`lines  ->  ("abc";enlist "d")
.qpipe.job.dropcopy_file_feed.split:{[held;fresh]
    parts:"\n" vs held,fresh;
    done:-1_parts;
    done:{x except "\r"} each done;
    `lines`pending!(done where 0<count each done;last parts)}

/ The kafka_message rows of lines.
/ @param lines the lines
/ @param first_offset the offset of the first
/ @param at the broker time to give them
/ @return rows of kafka_message, less `time`
/ @eg .qpipe.job.dropcopy_file_feed.envelope[("a";"b");5;2026.10.01D10:00:00]`offset  ->  5 6
.qpipe.job.dropcopy_file_feed.envelope:{[lines;first_offset;at]
    n:count lines;
    ([] topic:n#.qpipe.job.dropcopy_file_feed.topic; partition:n#0j; offset:first_offset+til n; msg_key:n#enlist "";
        broker_time:n#at; payload:lines)}

/ One poll: read what the file gained and publish its complete lines.
/ @return the number of lines published
.qpipe.job.dropcopy_file_feed.poll:{[]
    path:.qpipe.job.dropcopy_file_feed.path;
    if[0=count path; :0];
    size:.qpipe.job.dropcopy_file_feed.size path;
    pos:.qpipe.job.dropcopy_file_feed.pos;
    held:.qpipe.job.dropcopy_file_feed.pending;
    head:.qpipe.job.dropcopy_file_feed.head;
    rotated:$[size<pos; 1b; count head; not head~.qpipe.job.dropcopy_file_feed.head_of[path;count head]; 0b];
    if[rotated;
        .qetl.log.ch.warn[`source;"drop-copy log was rotated (shorter than it was read, or new first bytes) - reading it from its start";`path`was`now!(path;pos;size)];
        pos:0;
        held:""];
    if[size=pos; :0];
    fresh:"c"$read1 (hsym `$path;pos;size-pos);
    s:.qpipe.job.dropcopy_file_feed.split[held;fresh];
    n:count s`lines;
    if[n;
        .qpipe.job.dropcopy_file_feed.publish[`kafka_message;.qpipe.job.dropcopy_file_feed.envelope[s`lines;.qpipe.job.dropcopy_file_feed.offset;.qpipe.job.dropcopy_file_feed.now[]]]];
    .qpipe.job.dropcopy_file_feed.pos:size;
    .qpipe.job.dropcopy_file_feed.head:.qpipe.job.dropcopy_file_feed.head_of[path;size];
    .qpipe.job.dropcopy_file_feed.pending:s`pending;
    .qpipe.job.dropcopy_file_feed.offset:.qpipe.job.dropcopy_file_feed.offset+n;
    n}

/ One tick: poll the file.
.qpipe.job.dropcopy_file_feed.on_timer:{[] .qpipe.job.dropcopy_file_feed.poll[]; }

/ Start: take the file from the environment and decide where to read from.
/ @throws error naming UQF_DROPCOPY_FILE when it is not set, or UQF_DROPCOPY_FROM when it is not start or end
.qpipe.job.dropcopy_file_feed.on_start:{[]
    path:getenv `UQF_DROPCOPY_FILE;
    if[0=count path; '"dropcopy_file_feed: UQF_DROPCOPY_FILE is not set - the drop-copy log to tail"];
    mode:getenv `UQF_DROPCOPY_FROM;
    if[0=count mode; mode:"end"];
    if[not mode in ("start";"end"); '"dropcopy_file_feed: UQF_DROPCOPY_FROM must be start or end, not ",mode];
    .qpipe.job.dropcopy_file_feed.path:path;
    size:.qpipe.job.dropcopy_file_feed.size path;
    .qpipe.job.dropcopy_file_feed.pos:$[mode~"end"; .qpipe.job.dropcopy_file_feed.line_end[path;size]; 0];
    .qpipe.job.dropcopy_file_feed.pending:"";
    .qpipe.job.dropcopy_file_feed.head:.qpipe.job.dropcopy_file_feed.head_of[path;.qpipe.job.dropcopy_file_feed.pos];
    .qetl.log.ch.info[`source;"tailing the drop-copy log";`path`from`pos!(path;mode;.qpipe.job.dropcopy_file_feed.pos)];
    }

\d .

/ The process registry is read from this declaration: `procname` is the
/ process that runs it, and `start_with_all` whether `uqs start all` starts it
/ (absent: on demand, until the connection budget has room).
.qetl.job.stream.define[`dropcopy_file_feed;`procname`subscribe_to`outputs`period`on_timer`on_start`note`state`ephemeral!(
    `dropcopy_file_feed1;
    `symbol$();
    enlist `kafka_message;
    0D00:00:01;
    .qpipe.job.dropcopy_file_feed.on_timer;
    .qpipe.job.dropcopy_file_feed.on_start;
    "tails the FIX drop-copy log named by UQF_DROPCOPY_FILE and publishes each complete line onto kafka_message (topic uqf.dropcopy.file) for dropcopy_decoder1, which decodes it. Needs the variable, so it is started on demand, never with the stack";
    `path`pos`pending`offset`clock`head;
    "the position in the file is re-found at start (the end, or the start with UQF_DROPCOPY_FROM=start), and the decoder reads restarted offsets as a restarted partition")];
