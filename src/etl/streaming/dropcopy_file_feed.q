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
/ re-read look like a redelivery of records the decoder had already seen. A poll whose publish threw keeps its
/ instant for the re-read of the same lines, which IS a redelivery (#3506); that instant is saved with the
/ position BEFORE the publish, so a restart from a position that lags the publish (a crash between the two,
/ or a save that failed) re-reads the lines with it too, not as a new generation decoded again.
/ .
/ WHERE IT STARTS. Where the last run stopped, when it can be known (#3263): after each poll the
/ position - the end of the last complete line, the next offset and the file's first bytes - is
/ written to <status_dir>/dropcopy_file_feed.position, and a restart on the same file resumes
/ there with the offsets running on, so the lines written while it was down are published and
/ nothing is published twice. The file holds the log being tailed, one line, as every release has read it: one that
/ reads the whole file as a single object still resumes after a rollback. The places of the other logs (the newest
/ kept_paths of them) are in <that file>.others, a line each, so a start on another log, or on a mistyped path,
/ does not lose this one's place. A restart used to lose those lines (from the end) or publish the
/ whole log again (from the start), with no gap to see. The saved position is used only for the
/ same path and only while the file still starts with the bytes it had; a rotated file, another
/ path or no status directory (UQF_STATUS_DIR or TORQDATA) falls back to UQF_DROPCOPY_FROM.
/ Delete the log's line, in whichever of the two files holds it, to read a log again.
/ .
/ With no saved position it starts at the END of the file, and saves that position at once, so a
/ restart before the first new line resumes there too (unless it is given UQF_DROPCOPY_FROM=start:
/ nothing was published yet, so the whole log can still be loaded). A first start does not replay the
/ whole log into order_events. The end is the end of its last COMPLETE line: a line the venue is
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
/ A FILE THAT IS NOT THERE IS NOT A ROTATED ONE. A share unmounted for one poll read as an empty file, and the whole log
/ was published again when it came back. While the file is absent the place is kept and the job reads failing (a WARNING
/ once, and `uqs status`); its size and first bytes decide once it is there again.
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

/ The instant of a poll whose publish threw, held until a publish returns: the lines are read again with the same
/ offsets, and a later broker time would make the decoder take them for a restarted partition and decode them twice (#3506).
.qpipe.job.dropcopy_file_feed.retry_at:0Np

/ How many of a file's first bytes identify it.
.qpipe.job.dropcopy_file_feed.head_bytes:256

/ The file the read position is saved in, set by on_start; "" saves nothing (a test that polls
/ without starting, or a process with no status directory).
.qpipe.job.dropcopy_file_feed.position_file:""

/ Where a running feed saves its position: <status_dir>/dropcopy_file_feed.position, or "" when no
/ status directory is configured.
/ @return a path, as a string
/ @eg 10h=type .qpipe.job.dropcopy_file_feed.position_path[]  ->  1b
.qpipe.job.dropcopy_file_feed.position_path:{[]
    d:@[.qetl.status.status_dir;::;{[e] ""}];
    $[count d; d,"/dropcopy_file_feed.position"; ""]}

/ How many logs' positions the file keeps: a log named by its date is a new path every day.
.qpipe.job.dropcopy_file_feed.kept_paths:100

/ The file beside a position file that keeps the places of the logs it no longer tails.
/ @param f the position file
/ @return its path, "" for ""
/ @eg .qpipe.job.dropcopy_file_feed.others_file "/s/dropcopy_file_feed.position"  ->  "/s/dropcopy_file_feed.position.others"
.qpipe.job.dropcopy_file_feed.others_file:{[f] $[count f; f,".others"; ""]}

/ Every place saved, one per path, the newest last: the position file's own line of a log is newer than the others' file's.
/ @param f the position file
/ @return as lines_of
/ @private
.qpipe.job.dropcopy_file_feed.position_lines:{[f]
    t:reverse raze .qpipe.job.dropcopy_file_feed.lines_of each (.qpipe.job.dropcopy_file_feed.others_file f;f);
    reverse t where (til count t)=(t`path)?t`path}

/ A file's lines, by the path each was saved for: `path and `line, a table, the newest last. A line that
/ cannot be read is left out.
/ @param f the file
/ @return the table, empty when there is no file
/ @private
.qpipe.job.dropcopy_file_feed.lines_of:{[f]
    ls:$[(0=count f) or ()~key hsym `$f; (); @[{[f] read0 hsym `$f};f;{[e] ()}]];
    ps:{[l] d:@[.j.k;l;{[e] ()}]; $[99h=type d; $[`path in key d; d`path; ""]; ""]} each ls;
    ok:where 0<count each ps;
    ([] path:ps ok; line:ls ok)}

/ Save the position: the end of the last complete line read, the next offset, the file's first
/ bytes (hex, as the head of a FIX log holds SOH characters) and the instant of a publish in flight
/ (null when none is). Nothing when no position file is set.
/ A position file that holds another log's place gives it to the others' file FIRST: a crash between the two loses none.
/ Each is renamed into place, so one mid-write loses none either.
/ A write that fails is logged and the tail goes on: the position only shortens the next restart.
/ @param path the file being tailed
/ @param pos the end of its last complete line read
/ @param offset the next offset
/ @param head its first bytes
/ @param at the broker time of the lines after pos being published, null when none is
/ @return nothing
/ @private
.qpipe.job.dropcopy_file_feed.save_position:{[path;pos;offset;head;at]
    f:.qpipe.job.dropcopy_file_feed.position_file;
    if[0=count f; :()];
    j:.j.j `path`pos`offset`head`at!(path;pos;offset;raze string "x"$head;string at);
    r:@[{[f;path;j]
        if[any not (.qpipe.job.dropcopy_file_feed.lines_of[f]`path)~\:path;
            .qetl.job.bounded.state.durable_lines[.qpipe.job.dropcopy_file_feed.others_file f;
                neg[.qpipe.job.dropcopy_file_feed.kept_paths] sublist .qpipe.job.dropcopy_file_feed.position_lines[f]`line]];
        .qetl.job.bounded.state.durable_lines[f;enlist j]; ""}[f;path];j;{[e] e}];
    if[count r; .qetl.log.ch.warn[`source;"could not save the drop-copy read position - a restart will start from UQF_DROPCOPY_FROM";`file`error!(f;r)]];
    }

/ The position saved for this path, when the file still starts with the bytes it had.
/ @param f the position file
/ @param path the file to tail
/ @param size its size
/ @return dict `pos`offset`head`at, or an empty dict when there is none to resume from
/ @eg count .qpipe.job.dropcopy_file_feed.saved_position["/no/such/dropcopy_file_feed.position";"/no/such/dropcopy.log";0]  ->  0
.qpipe.job.dropcopy_file_feed.saved_position:{[f;path;size]
    none:()!();
    held:.qpipe.job.dropcopy_file_feed.position_lines f;
    ls:(held`line) where (held`path)~\:path;
    if[0=count ls; :none];
    d:.j.k last ls;
    if[not all `pos`offset`head in key d; :none];
    pos:"j"$d`pos;
    head:"c"$"X"$2 cut d`head;
    if[size<pos; :none];
    if[not head~.qpipe.job.dropcopy_file_feed.head_of[path;count head]; :none];
    at:$[(`at in key d) and 10h=type d`at; "P"$d`at; 0Np];
    `pos`offset`head`at!(pos;"j"$d`offset;head;at)}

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
/ @return dict of `lines` (each non-empty, the carriage returns at its ends removed) and `pending` (what follows the last newline)
/ @eg .qpipe.job.dropcopy_file_feed.split["ab";"c\nd\ne"]`lines  ->  ("abc";enlist "d")
.qpipe.job.dropcopy_file_feed.split:{[held;fresh]
    parts:"\n" vs held,fresh;
    done:-1_parts;
    / CRs at an end of the line are its terminator (CR LF, CR CR LF, LF CR); one inside is the message's own, and its
    / BodyLength and CheckSum count it
    done:{$[count i:where not x="\r"; (first i)_(1+last i)#x; ""]} each done;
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

/ Whether the log is not there, which the job's health then says.
/ @private
.qpipe.job.dropcopy_file_feed.missing:{[path]
    if[not ()~key hsym `$path; :0b];
    .qetl.stream_health.stand[`dropcopy_file_feed;1;"the drop-copy log ",path," is not there: nothing is read until it is"];
    1b}

/ Take the place the last run saved for this log, if there is one.
/ @return whether there was
/ @private
.qpipe.job.dropcopy_file_feed.resume:{[path;size]
    saved:.qpipe.job.dropcopy_file_feed.saved_position[.qpipe.job.dropcopy_file_feed.position_file;path;size];
    if[0=count saved; :0b];
    / a position no line was ever published from does not outrank an explicit from=start: the log can still be loaded whole
    if[((getenv `UQF_DROPCOPY_FROM)~"start") and (0=saved`offset) and null saved`at; :0b];
    .qpipe.job.dropcopy_file_feed.pos:saved`pos;
    .qpipe.job.dropcopy_file_feed.offset:saved`offset;
    .qpipe.job.dropcopy_file_feed.head:saved`head;
    .qpipe.job.dropcopy_file_feed.retry_at:saved`at;
    .qetl.log.ch.info[`source;"tailing the drop-copy log from where the last run stopped";`path`pos`offset!(path;saved`pos;saved`offset)];
    1b}

/ One poll: read what the file gained and publish its complete lines.
/ @return the number of lines published
.qpipe.job.dropcopy_file_feed.poll:{[]
    path:.qpipe.job.dropcopy_file_feed.path;
    if[$[0=count path; 1b; .qpipe.job.dropcopy_file_feed.missing path]; :0];
    size:.qpipe.job.dropcopy_file_feed.size path;
    / a start while the log was away found no place to resume from: look again now it is here
    if[.qetl.stream_health.clear[`dropcopy_file_feed] and 0=.qpipe.job.dropcopy_file_feed.pos+.qpipe.job.dropcopy_file_feed.offset; .qpipe.job.dropcopy_file_feed.resume[path;size]];
    pos:.qpipe.job.dropcopy_file_feed.pos;
    held:.qpipe.job.dropcopy_file_feed.pending;
    head:.qpipe.job.dropcopy_file_feed.head;
    rotated:$[size<pos; 1b; count head; not head~.qpipe.job.dropcopy_file_feed.head_of[path;count head]; 0b];
    if[rotated;
        .qetl.log.ch.warn[`source;"drop-copy log was rotated (shorter than it was read, or new first bytes) - reading it from its start";`path`was`now!(path;pos;size)];
        pos:0;
        held:"";
        / kept, not only local: an emptied file would otherwise read as rotated on every poll (#3462)
        .qpipe.job.dropcopy_file_feed.pos:0;
        .qpipe.job.dropcopy_file_feed.pending:"";
        .qpipe.job.dropcopy_file_feed.head:"";
        .qpipe.job.dropcopy_file_feed.save_position[path;0;.qpipe.job.dropcopy_file_feed.offset;"";0Np]];
    if[size=pos; :0];
    fresh:"c"$read1 (hsym `$path;pos;size-pos);
    s:.qpipe.job.dropcopy_file_feed.split[held;fresh];
    n:count s`lines;
    if[n;
        at:$[null .qpipe.job.dropcopy_file_feed.retry_at; .qpipe.job.dropcopy_file_feed.now[]; .qpipe.job.dropcopy_file_feed.retry_at];
        .qpipe.job.dropcopy_file_feed.retry_at:at;
        / the position as it was, with the instant: a restart before the position below is saved re-reads these lines at it
        / the kept head, not the local: a rotation above cleared it, and the old file's head would refuse the resume
        .qpipe.job.dropcopy_file_feed.save_position[path;pos-count held;.qpipe.job.dropcopy_file_feed.offset;.qpipe.job.dropcopy_file_feed.head;at];
        .qpipe.job.dropcopy_file_feed.publish[`kafka_message;.qpipe.job.dropcopy_file_feed.envelope[s`lines;.qpipe.job.dropcopy_file_feed.offset;at]];
        .qpipe.job.dropcopy_file_feed.retry_at:0Np];
    .qpipe.job.dropcopy_file_feed.pos:size;
    .qpipe.job.dropcopy_file_feed.head:.qpipe.job.dropcopy_file_feed.head_of[path;size];
    .qpipe.job.dropcopy_file_feed.pending:s`pending;
    .qpipe.job.dropcopy_file_feed.offset:.qpipe.job.dropcopy_file_feed.offset+n;
    / saved at the end of the last complete line: a line still being written is read whole after a restart
    .qpipe.job.dropcopy_file_feed.save_position[path;size-count s`pending;.qpipe.job.dropcopy_file_feed.offset;.qpipe.job.dropcopy_file_feed.head;0Np];
    n}

/ One tick: poll the file.
.qpipe.job.dropcopy_file_feed.on_timer:{[] .qpipe.job.dropcopy_file_feed.poll[]; }

/ Save where a start with no position to resume from begins, before any line is read: a restart resumes there, not at the
/ end the log has by then. Not over the position of a log that is only missing for now (mid-rotation, an unmounted
/ disk): saved as 0, it would have the log read again from its start.
/ @private
.qpipe.job.dropcopy_file_feed.save_beginning:{[]
    path:.qpipe.job.dropcopy_file_feed.path;
    held:.qpipe.job.dropcopy_file_feed.position_lines .qpipe.job.dropcopy_file_feed.position_file;
    if[()~key hsym `$path; if[any (held`path)~\:path; :()]];
    .qpipe.job.dropcopy_file_feed.save_position[path;.qpipe.job.dropcopy_file_feed.pos;.qpipe.job.dropcopy_file_feed.offset;.qpipe.job.dropcopy_file_feed.head;0Np];
    }

/ Start: take the file from the environment and decide where to read from - the saved position
/ when there is one for this file, else the end (or the start, with UQF_DROPCOPY_FROM=start).
/ @throws error naming UQF_DROPCOPY_FILE when it is not set, or UQF_DROPCOPY_FROM when it is not start or end
.qpipe.job.dropcopy_file_feed.on_start:{[]
    path:getenv `UQF_DROPCOPY_FILE;
    if[0=count path; '"dropcopy_file_feed: UQF_DROPCOPY_FILE is not set - the drop-copy log to tail"];
    mode:getenv `UQF_DROPCOPY_FROM;
    if[0=count mode; mode:"end"];
    if[not mode in ("start";"end"); '"dropcopy_file_feed: UQF_DROPCOPY_FROM must be start or end, not ",mode];
    .qpipe.job.dropcopy_file_feed.path:path;
    .qpipe.job.dropcopy_file_feed.missing path;
    size:.qpipe.job.dropcopy_file_feed.size path;
    f:.qpipe.job.dropcopy_file_feed.position_path[];
    .qpipe.job.dropcopy_file_feed.position_file:f;
    .qpipe.job.dropcopy_file_feed.pending:"";
    if[.qpipe.job.dropcopy_file_feed.resume[path;size]; :()];
    .qpipe.job.dropcopy_file_feed.pos:$[mode~"end"; .qpipe.job.dropcopy_file_feed.line_end[path;size]; 0];
    .qpipe.job.dropcopy_file_feed.head:.qpipe.job.dropcopy_file_feed.head_of[path;.qpipe.job.dropcopy_file_feed.pos];
    .qpipe.job.dropcopy_file_feed.save_beginning[];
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
    `path`pos`pending`offset`clock`head`position_file`retry_at;
    "the position in the file is saved at start and after each poll in the status directory and resumed at start, offsets running on; with none saved (a first start, another file, a rotated one) it is the end, or the start with UQF_DROPCOPY_FROM=start, and the decoder reads restarted offsets as a restarted partition")];
