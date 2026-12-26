/ tick.q - a pub/sub tickerplant in stock kdb+, with no TorQ (.qetl.tick).
/ .
/ WHY THIS EXISTS. Every streaming job in this tree is already TorQ-free:
/ a job calls `publish` in its own namespace and .qetl.job.stream.wire points that
/ at something. But the only thing that ever wired it was
/ scripts/processes/torq_stream.q, and the only pub/sub in the repository
/ is TorQ's own u.q under lib/. So a job's CODE did not need TorQ while
/ RUNNING one did, which made "TorQ-free" a claim about the source tree
/ rather than about the service. This file closes that gap: it is the
/ ~200 lines of tickerplant the seam was always waiting for, and with it
/ any registered job runs under bare q.
/ .
/ It is deliberately NOT a replacement for TorQ. No discovery, no process
/ manager, no HDB writedown, no chained plants, no access control - TorQ
/ does all of that and does it better. What is here is the part a single
/ service needs to run on its own: subscribe, publish, log, replay.
/ .
/ THE INVARIANTS ARE TorQ'S, ON PURPOSE. A job must behave identically
/ whichever plant carries it, so the three rules that bite in this
/ repository are the same three rules here:
/ .
/   1. the PLANT stamps `time`, never the publisher - and a publisher that
/      sends one anyway has it STRIPPED and replaced, silently. That is
/      .qtorq.publish's behaviour, and matching it is the point: a job
/      developed against the TorQ stack must not fail on first contact
/      with this plant, which is the whole reason these invariants are
/      TorQ's rather than invented here.
/      .
/      Forgiveness with a cost, worth naming: a source's OWN event time,
/      if it is called `time`, is discarded here without a word. That is
/      why the normalizers name theirs `source_time`, and why a schema
/      that means "when it happened" should never spell it `time`.
/   2. keyed tables are refused. A tickerplant appends; upserting by key
/      silently drops the history that makes a tick log a tick log.
/   3. the row count comes from column length, so every column must be a
/      LIST. A scalar column makes a one-row batch look like a
/      one-COLUMN batch, which is the single most common way a feed
/      written against this shape goes wrong.
/ .
/ THE SINK IS A CALLABLE, which is what makes this testable. A real
/ subscriber is registered as `neg h` and q's own IPC send does the work;
/ a test registers a function and reads what would have gone out. Both
/ are applied the same way - sink[(`upd;tbl;rows)] - because applying an
/ integer handle to a message IS the async send in q, so one code path
/ serves both and the tested path is the shipped one.

\d .

/ ------------------------------------------------------------- THE STATE

/ Who wants what. One row per subscription, not per subscriber: a process
/ that wants two tables is two rows, which makes the fan-out for a table a
/ select rather than a scan through nested lists.
.qetl.tick.subscribers:([] sink:(); tbl:`symbol$(); registered:`timestamp$())

/ Table name -> its empty schema, learned from the first batch published
/ to it or declared up front by schema.
/ .
/ A plant that knows its schemas can refuse a batch of the wrong shape at
/ the door, where the publisher's name is still known, rather than letting
/ it land and be found by whoever queries the table next.
.qetl.tick.schemas:(`symbol$())!()

/ The open log file's handle and how many messages have gone into it.
/ Both null until open_log.
.qetl.tick.log_handle:0N
.qetl.tick.log_path:`
.qetl.tick.msg_count:0
/ Where the log's whole messages end, from an append that failed until the next that did not; else 0N.
.qetl.tick.whole_to:0N
/ What open_log was given, so roll can open the next day's log beside it.
.qetl.tick.log_dir:""
.qetl.tick.log_name:`
.qetl.tick.log_date:0Nd

/ ---------------------------------------------------------- SUBSCRIPTION

/ Declare a table's schema before anything publishes to it.
/ .
/ Optional - a first publish learns the schema anyway - but a plant that
/ is told up front can refuse the first bad batch as well as the second,
/ and a subscriber that connects before any data flows gets the schema it
/ needs to build its own empty table.
/ @param table_name the table name
/ @param empty an empty table of the right shape, `time` first
/ @return the table name
/ @throws error when empty is not a table, or is keyed
/ @eg .qetl.tick.schema[`eg_quote;([] time:`timestamp$(); sym:`symbol$(); bid:`float$())] -> `eg_quote
.qetl.tick.schema:{[table_name;empty]
    if[not 98h=type empty;
        '"schema: ",string[table_name],"'s schema must be an unkeyed table"];
    if[count empty;
        '"schema: ",string[table_name],"'s schema must be EMPTY - it declares a shape, not data"];
    if[not `time=first cols empty;
        '"schema: ",string[table_name],"'s first column must be `time` - the plant stamps it there, and a schema that omits it describes rows nobody will ever receive"];
    .qetl.tick.schemas[table_name]:empty;
    table_name}

/ Subscribe a sink to one or more tables.
/ .
/ Returns the schemas of what was subscribed to, the way a tickerplant
/ does: a subscriber needs to build its own tables, and a second round
/ trip to ask for them is a race against the first batch.
/ @param want the table names, or ` for every table the plant knows
/ @param sink where batches go - `neg h` for a real subscriber, a function in a test
/ @return a dict of table name -> empty schema, for the tables subscribed to
/ @throws error when the sink is not callable, or a named table is unknown
/ @eg .qetl.tick.reset[]; .qetl.tick.schema[`eg_t;([] time:`timestamp$(); a:`long$())]; key .qetl.tick.subscribe[`eg_t;{[m] m}] -> enlist `eg_t
.qetl.tick.subscribe:{[want;sink]
    if[not .qetl.tick.can_send sink;
        '"subscribe: a sink must be callable as sink[(`upd;table;rows)] - a function, or `neg h` for a real subscriber"];
    t:$[(11h=type want) or -11h=type want; (),want; '"subscribe: tables must be a symbol or symbol list, or ` for all"];
    t:$[t~enlist `; key .qetl.tick.schemas; t];
    unknown:t where not t in key .qetl.tick.schemas;
    if[count unknown;
        '"subscribe: no schema for ",(", " sv string unknown)," - declare it with .qetl.tick.schema before subscribing, so a subscriber cannot wait forever on a typo"];
    / A sink already subscribed to a table is not added again (#2491): two
    / rows for one sink sent it every batch of that table twice.
    held:.qetl.tick.subscribers[`tbl] where {[s;x] s~x}[sink] each .qetl.tick.subscribers`sink;
    add:(distinct t) except held;
    `.qetl.tick.subscribers upsert ([] sink:(count add)#enlist sink; tbl:add; registered:(count add)#.z.p);
    t!.qetl.tick.schemas t}

/ Drop every subscription held by a sink - what a process calls from .z.pc
/ when a subscriber's connection drops.
/ .
/ Matching on ~ rather than =: a sink may be a function, and = on two
/ functions is not a comparison q will do.
/ @param sink the sink to remove
/ @return how many subscriptions went
/ @eg .qetl.tick.reset[]; .qetl.tick.unsubscribe[{[m] m}] -> 0
.qetl.tick.unsubscribe:{[sink]
    gone:count where {[s;row] row[`sink]~s}[sink] each .qetl.tick.subscribers;
    `.qetl.tick.subscribers set .qetl.tick.subscribers where not {[s;row] row[`sink]~s}[sink] each .qetl.tick.subscribers;
    gone}

/ Private: can this value be applied to a message?
/ .
/ A function (100-112h) or an INTEGER HANDLE - applying a negative handle
/ to a message is q's own async send, so a real subscriber and a test
/ recorder are called by identical code.
/ @private
.qetl.tick.can_send:{[sink] (.qetl.declared.callable sink) or (type sink) in -6 -7h}

/ ------------------------------------------------------------- PUBLISHING

/ Private: refuse a batch that a tickerplant cannot carry, naming the rule
/ it breaks. See the header for why each of these is a rule.
/ @private
.qetl.tick.require_batch:{[t;x]
    if[99h=type x;
        if[not 98h=type key x;
            '"publish: ",string[t]," was given a dictionary - publish a table (enlist a one-row dictionary) or a list of column vectors"];
        '"publish: ",string[t]," was given a KEYED table - a tickerplant appends, and upserting by key would silently drop ticks"];
    if[98h=type x; :1b];
    if[0h<>type x;
        '"publish: ",string[t],"'s rows must be a table, or a list of one column vector each"];
    if[not all 0<=type each x;
        '"publish: ",string[t]," has a column that is an ATOM - the row count comes from column length, so a one-row batch of atoms reads as a one-column batch"];
    1b}

/ Private: refuse a batch whose columns or types are not its table's
/ registered schema - declared, or learned from the first batch - naming
/ each column that differs. Without it a batch of any shape was logged and
/ sent while the schema subscribers were given said otherwise (#2326). A
/ general (0h) column on either side matches any type: it is what an empty
/ or nested column is, and it carries no type to compare.
/ @private
.qetl.tick.require_schema:{[t;batch]
    if[not t in key .qetl.tick.schemas; :1b];
    want:{(cols x)!type each value flip x} .qetl.tick.schemas t;
    got:{(cols x)!type each value flip x} batch;
    missing:(key want) except key got;
    extra:(key got) except key want;
    both:(key want) inter key got;
    bad:both where not {[w;g] (w=g) or 0h in w,g}'[want both;got both];
    if[0=count[missing]+count[extra]+count bad; :1b];
    '"publish: ",string[t]," does not match its schema -",
        $[count missing; " missing ",(", " sv string missing),";"; ""],
        $[count extra; " unexpected ",(", " sv string extra),";"; ""],
        raze {[w;g;c] " ",string[c]," is type ",string[g],"h, the schema's is ",string[w],"h;"}'[want bad;got bad;bad]}

/ Publish a batch: stamp it, log it, and fan it out to whoever wants it.
/ .
/ The equivalent of .u.upd, and named `publish` rather than `upd` because
/ nothing here is called by a remote over a wire the way .u.upd is - the
/ runner installs the root `upd` that forwards to this.
/ .
/ THE ORDER IS LOG, THEN SEND. A message that reached a subscriber but not
/ the log cannot be replayed after a restart, so the subscriber's state
/ and the plant's history disagree and nothing says so. The other way
/ round, a crash between the two costs a resend, which recovery handles.
/ @param t the table name
/ @param x a table, or a list of one column vector per column
/ @return the number of rows published
/ @throws error naming the invariant a malformed batch breaks
/ @eg .qetl.tick.reset[]; .qetl.tick.schema[`eg_t;([] time:`timestamp$(); a:`long$())]; .qetl.tick.publish[`eg_t;enlist enlist 1] -> 1
.qetl.tick.publish:{[t;x]
    .qetl.tick.require_batch[t;x];
    / `time` FIRST, matching every declared schema in
    / src/etl/plant_tables.q and .u.upd's own convention. A
    / plant that appended it instead would build tables whose columns are
    / one position out from everything else in this repository.
    now:.z.p;
    / Invariant 1: strip a publisher-supplied `time` rather than refusing
    / it, so this plant and .qtorq treat the same mistake the same way.
    / Only the table form can carry one - the list-of-columns form has no
    / names to check.
    / .
    / A NESTED cond, not `(98h=type rows) and `time in cols rows`: q's `and`
    / does not short-circuit, so the single-condition spelling evaluates
    / `cols` on every batch, and `cols` of a list of column vectors throws
    / `type`. The $[c;v;c;v;else] form does short-circuit between pairs.
    x:$[98h<>type x; x;
        `time in cols x; ![x;();0b;enlist `time];  / not a query: drops a column from a batch in hand
        x];
    stamped:$[98h=type x;
        ([] time:(count x)#now) ,' x;
        (enlist (count first x)#now),x];
    if[(not t in key .qetl.tick.schemas) and 98h=type stamped; .qetl.tick.schemas[t]:0#stamped];
    / ONE canonical form - a table - logged and sent. The list-of-columns
    / spelling is a convenience for feeds and it stops here.
    / .
    / Logging the raw form instead is a bug with a long fuse: a feed that
    / publishes columns would have its columns in the log and its TABLE on
    / the wire, so a subscriber's live path and its recovery path receive
    / different shapes. Everything works until the day something restarts.
    batch:$[98h=type stamped; stamped; .qetl.tick.learn[t;stamped]];
    .qetl.tick.require_schema[t;batch];
    / A batch stamped on a later local day than the open log's goes into that
    / day's log, rolled first: the timer that rolls it may not have run since
    / midnight, and a restart would replay those rows as yesterday's (#3259).
    if[(not null .qetl.tick.log_handle) and (not (::)~.qetl.tick.on_new_day) and .z.D>.qetl.tick.log_date;
        .qetl.tick.on_new_day .z.D];
    .qetl.tick.record[(`upd;t;batch)];
    .qetl.tick.fan_out[t;batch];
    count batch}

/ What publish calls, with the new local date, when a batch arrives on a later
/ day than the open log's: (::) - nothing - unless the process owns its day.
/ The standalone runner sets it to its end of day, which rolls the log and then
/ tells its jobs, so the rows go into the new day's log; a plant whose log a
/ test opens on a fixed past date keeps (::), and so keeps that log.
.qetl.tick.on_new_day:(::)

/ Private: build a table from a declared schema's column names and a list
/ of column vectors, so a plant that was told its schema can hand
/ subscribers a table rather than a bare list.
/ @private
.qetl.tick.learn:{[table_name;stamped]
    if[not table_name in key .qetl.tick.schemas;
        '"publish: ",string[table_name]," was published as a list of columns and has no declared schema, so the plant cannot name them - call .qetl.tick.schema first"];
    c:cols .qetl.tick.schemas table_name;
    if[(count c)<>count stamped;
        '"publish: ",string[table_name]," was given ",string[-1+count stamped]," column(s) and its schema has ",string[-1+count c],
            " besides time - the plant stamps time, so leave it out of a list of columns"];
    if[1<count distinct count each stamped;
        '"publish: ",string[table_name],"'s columns have different lengths (",(" " sv string 1_count each stamped),")"];
    flip c!stamped}

/ Private: send one batch to every sink subscribed to that table.
/ @private
.qetl.tick.fan_out:{[name;batch]
    / `where tbl=name`, never `where tbl=tbl`: inside a qSQL clause the
    / column shadows a same-named parameter, so the second spelling
    / compares the column with itself, is true for every row, and sends
    / every table to every subscriber. It reads correct and is not.
    dst:exec sink from .qetl.tick.subscribers where tbl=name;
    / Each sink under its own trap (#2492): the batch is already logged, so
    / the plant has accepted it. A sink that throws costs that sink the
    / batch and no other - untrapped, it stopped delivery to every later
    / subscriber and reached the publisher as a refusal, whose retry then
    / logged the batch twice.
    {[name;batch;sink] @[sink;(`upd;name;batch);.qetl.tick.sink_failed[name;sink]]}[name;batch] each dst;
    count dst}

/ Private: record a subscriber that threw on a batch, and carry on.
/ @private
.qetl.tick.sink_failed:{[name;sink;err]
    .[{.qetl.log.ch.err[`ipc;"a subscriber threw on a batch - it alone misses it";x]};
        enlist `table`sink`error!(name;.Q.s1 sink;err);::];}

/ ---------------------------------------------------------------- THE LOG

/ Private: the one rule that names a day's log file, shared by open_log and
/ day_log so the two cannot drift.
/ @param dir the log directory, as a string
/ @param name the log's base name
/ @param dt the date
/ @return the file, as an hsym
/ @private
.qetl.tick.log_file:{[dir;name;dt] hsym `$dir,"/",string[name],ssr[string dt;".";""]}

/ Open (or reopen) the log for a given day, and say how many messages are
/ already in it.
/ .
/ Appending to an existing log rather than truncating it is what makes a
/ restart mid-day recoverable: the messages already written are the ones
/ replay will hand back.
/ @param dir the directory to log into - created if absent
/ @param name the log's base name, e.g. `fxpositions
/ @param dt the date the log is for
/ @return the number of messages already in the log
/ @throws error when the directory cannot be created
/ @eg .qetl.tick.reset[] -> `
.qetl.tick.open_log:{[dir;name;dt]
    d:$[10h=abs type dir; dir; string dir];
    / one shell word: unquoted, a directory with a space made one directory per word (#1168)
    .qetl.job.bounded.state.ensure_dir d;
    path:.qetl.tick.log_file[d;name;dt];
    / -11!(-2;path) counts the messages without replaying them. Bare
    / -11!path REPLAYS them, calling whatever `upd` is installed, and
    / -11!(-1;path) still resolves `upd` and so throws in a process that
    / has none. Only the -2 form reads a log without needing a handler,
    / which is what opening one should do. repair also cuts off a torn tail.
    existing:$[() ~ key path; 0; .qetl.tick.repair[path]];
    if[() ~ key path; path set ()];
    / before anything is remembered: a log that cannot be opened leaves the plant on the one it has
    h:hopen path;
    `.qetl.tick.log_path set path;
    `.qetl.tick.log_dir set d;
    `.qetl.tick.log_name set name;
    `.qetl.tick.log_date set dt;
    `.qetl.tick.log_handle set h;
    `.qetl.tick.whole_to set 0N;
    `.qetl.tick.msg_count set existing;
    existing}

/ Private: count the whole messages in a log, cutting off a torn tail.
/ .
/ A crash mid-write leaves the start of a message nobody finished. -11!(-2)
/ then answers (whole messages; bytes they take) instead of a count, and a
/ plant that appended after the torn bytes would put every later message
/ where no replay can reach it (#1048). So the file is cut back to its whole
/ messages, with a warning naming what was dropped, before anything is
/ appended. What is cut off is kept beside the log, as `<log>.torn.<when>`: a
/ release before this one went on appending after the half message a full disk
/ left, so batches it accepted may be in there. When it cannot be kept, the log
/ is left as it is and not opened.
/ @param path the log file, as an hsym, which must exist
/ @return the number of whole messages in the log
/ @throws error when what follows them can neither be kept nor, so, cut off
/ @private
.qetl.tick.repair:{[path]
    / a header (8 bytes) cut short holds no message: -11! answers a count for 1-7 bytes and 'type for none, so the file would be
    / appended to and replay nothing - or the open would throw. Start the log again (#3537 ETL-7)
    if[8>size:hcount path;
        if[size; .qetl.log.ch.warn[`storage;"restarted a log whose header a crash left torn";`path`dropped_bytes!(path;size)]];
        path set ();
        :0];
    r:-11!(-2;path);
    if[-7h=type r; :r];
    aside:.qetl.tick.keep_tail[path;last r;size-last r];
    .qetl.logtail.cut[path;last r];
    .qetl.log.ch.warn[`storage;"cut a torn tail off the log - a crash or a full disk left a partly written message";
        `path`messages`kept_bytes`dropped_bytes`dropped_to!(path;first r;last r;size-last r;aside)];
    first r}

/ Private: copy what follows a log's whole messages into a file beside it.
/ @return the file
/ @throws error when it cannot be written whole, naming both ways on
/ @private
.qetl.tick.keep_tail:{[path;from;n]
    aside:`$string[path],".torn.",string `long$.z.p;
    err:.[{[aside;path;from;n] aside 1: read1 (path;from;n); $[n=hcount aside; ""; "written in part"]};(aside;path;from;n);{[e] e}];
    if[0=count err; :aside];
    @[hdel;aside;::];
    '"open_log: the log ends in half a message, and the ",string[n]," bytes after byte ",string[from]," cannot be kept beside it (",(60 sublist err),"). Free the disk and start again, or move the log away to start without it: ",1_string path}

/ End the day: close today's log and open the one for `dt` beside it.
/ .
/ The plant's half of end of day (#943), and TorQ's order: the log rolls
/ FIRST, so whatever a job publishes from its on_endofday goes into the new
/ day's log - the one a restart replays. A remote subscriber is sent
/ .qetl.job.stream.end_of_day to call in its own process; the runner calls
/ it for the jobs it holds itself.
/ @param dt the new day
/ @return the date that ended
/ @throws error when no log is open - a plant with none has no day to end
/ @eg .qetl.tick.roll 2026.10.10  ->  throws
.qetl.tick.roll:{[dt]
    if[null .qetl.tick.log_handle; '"roll: no log is open - open_log first"];
    ended:.qetl.tick.log_date;
    was:.qetl.tick.log_handle;
    / closed last: a new log that cannot be opened (a full disk) leaves the plant on the one it has, to roll again at the next batch
    .qetl.tick.open_log[.qetl.tick.log_dir;.qetl.tick.log_name;dt];
    hclose was;
    handles:{x where (type each x) in -6 -7h} exec sink from .qetl.tick.subscribers;
    {[ended;h] @[neg abs h;(`.qetl.job.stream.end_of_day;ended);::]}[ended] each distinct handles;
    ended}

/ Private: append one message to the log, when there is one to append to.
/ .
/ A plant with no log still publishes - that is the shape a test wants,
/ and a service that genuinely does not need recovery should be able to
/ say so by not opening one, rather than by writing to /dev/null.
/ .
/ An append that fails (a full disk) may leave half the message in the file,
/ and no replay reads past that: the log is cut back to its whole messages
/ before the error goes to the publisher, whose batch is then neither logged
/ nor sent. Where they end is looked for once, and kept until a batch is logged
/ again: nothing is asked of the file while appends work, nor again for every
/ batch a full disk refuses.
/ @private
.qetl.tick.record:{[msg]
    if[null .qetl.tick.log_handle; :0];
    failed:not null .qetl.tick.whole_to;
    if[failed; .qetl.tick.mend[]];
    @[.qetl.tick.append;msg;.qetl.tick.append_failed[msg]];
    if[failed; `.qetl.tick.whole_to set 0N];
    `.qetl.tick.msg_count set .qetl.tick.msg_count+1;
    .qetl.tick.msg_count}

/ Private: write one message to the open log.
/ @private
.qetl.tick.append:{[msg] .qetl.tick.log_handle enlist msg}

/ Private: an append that failed: find where the log's whole messages end, the
/ first time, and cut it back there.
/ @throws err, or why the log could not be cut
/ @private
.qetl.tick.append_failed:{[msg;err]
    if[null .qetl.tick.whole_to;
        / null when the file was removed under the plant
        `.qetl.tick.whole_to set .[.qetl.logtail.ended;(.qetl.tick.log_path;msg);{[e] 0N}];
        if[not null .qetl.tick.whole_to;
            .qetl.log.ch.err[`storage;"a batch could not be logged and was refused - every batch is, until one can be; the log is kept at its whole messages";
                `path`bytes`error!(.qetl.tick.log_path;.qetl.tick.whole_to;err)]]];
    if[not null .qetl.tick.whole_to; .qetl.tick.mend[]];
    'err}

/ Private: cut the log back to `whole_to`, when more is there, and open it
/ again. While it cannot be, every publish is refused by name: one accepted
/ after the half message would be in the log and in no replay.
/ @throws error naming the log and why it could not be cut back
/ @private
.qetl.tick.mend:{[]
    if[.qetl.tick.whole_to=@[hcount;.qetl.tick.log_path;.qetl.tick.whole_to]; :(::)];
    .[{[path;n]
        .qetl.logtail.cut[path;n];
        / the old handle's place is past the new end
        was:.qetl.tick.log_handle;
        `.qetl.tick.log_handle set hopen path;
        @[hclose;was;::]};(.qetl.tick.log_path;.qetl.tick.whole_to);
        {[err] '"publish: no batch is accepted - the log ends in half a message and could not be cut back (",(100 sublist err),"): make it writable, or restart the plant. ",1_string .qetl.tick.log_path}];}

/ Replay a log through a handler, returning how many messages it carried.
/ .
/ WHY THE HANDLER IS INSTALLED AT ROOT. q's own -11! streaming replay
/ calls `upd` at root by name - it is not given a function. So this saves
/ whatever `upd` is there, installs the handler, replays, and puts the old
/ one back, which is what lets a service replay its own log inside a
/ process that is already running one.
/ .
/ A REPLAYED MESSAGE ALREADY HAS ITS `time`, because the plant stamped it
/ on the way in. That is the point of replaying rather than re-publishing:
/ recovery has to reproduce the original stamps, not invent new ones.
/ @param path the log file, as an hsym
/ @param handler a function of (table name; rows), called per message
/ @return the number of messages replayed, or 0 when the log does not exist
/ @throws error when the handler is not callable
/ @eg .qetl.tick.replay[hsym `$"/nonexistent/log";{[t;r] r}] -> 0
.qetl.tick.replay:{[path;handler]
    if[not .qetl.tick.can_send handler; '"replay: the handler must be callable as handler[table;rows]"];
    if[() ~ key path; :0];
    / A torn log - one a crash cut off mid-message - answers -11!(-2) with
    / (whole messages; bytes), and bare -11! on it throws 'badtail. Replay
    / the whole messages and leave the file alone: repairing it is the
    / writing plant's job (open_log), and a reader that rewrote it could
    / race the plant appending to it.
    cnt:-11!(-2;path);
    n:first cnt;
    if[0=n; :0];
    if[not -7h=type cnt;
        .qetl.log.ch.warn[`storage;"replaying only the whole messages of a torn log";
            `path`messages`valid_bytes`log_bytes!(path;n;last cnt;hcount path)]];
    saved:$[`upd in key `.; enlist get `upd; ()];
    / a live schema change writes `(`uqf_schema;table;columns;types)` into the log: a reader that keeps no table of its own has
    / nothing to widen, so it passes the marker over - unless it defined `uqf_schema` itself (the replaying processes do)
    own:`uqf_schema in key `.;
    if[not own; `uqf_schema set {[t;nm;ty] ()}];
    `upd set handler;
    / Restore the previous root upd whether the replay finished or threw:
    / leaving a replay handler installed would send live traffic into
    / recovery code, which is worse than the failure that caused it.
    r:.[{[n;path] -11!(n;path); 1b}; (n;path); {[e] e}];
    $[count saved; `upd set first saved; ![`.;();0b;enlist `upd]];  / not a query: deletes a global
    if[not own; ![`.;();0b;enlist `uqf_schema]];  / not a query: deletes a global
    if[not 1b~r; '"replay: ",$[10h=type r; r; .Q.s1 r]];
    n}

/ The tables a request for `want` names: every one the plant knows for ` or
/ enlist `, as subscribe reads both. Read as one table named `, enlist `
/ subscribed to every table and replayed none of them (#3259).
/ @param want the table names, or ` (or enlist `) for every table the plant knows
/ @return the table names, a list
/ @eg .qetl.tick.reset[]; .qetl.tick.wanted `a`b  ->  `a`b
.qetl.tick.wanted:{[want] $[(want~`) or want~enlist `; key .qetl.tick.schemas; (),want]}

/ The plant's half of a REMOTE replay (#1071): replay its log for `want`,
/ then subscribe `sink`, in one call, and hand back what was replayed.
/ .
/ A subscriber in another process cannot read this plant's log, and asking
/ for the log and then subscribing in two calls leaves a gap a publish can
/ fall into. Done here in ONE synchronous request it cannot: this process is
/ single-threaded, so nothing is published between the replay and the
/ subscription, and the live messages the subscription sends from then on
/ are async - the subscriber reaches them only after it has applied what
/ this returns. The local transport keeps the same order by calling replay
/ and subscribe itself.
/ .
/ The whole replay comes back as the call's result, so it holds the wanted
/ tables' messages of the day so far - the standalone runner's scale, not a
/ production tickerplant's.
/ @param want the table names, or ` for every table the plant knows
/ @param sink where live batches go: `neg .z.w` for the calling subscriber
/ @return the replayed (table;rows) pairs for `want`, in log order
/ @throws whatever subscribe throws - a sink that cannot be called, an
/   unknown table
/ @eg .qetl.tick.reset[]; .qetl.tick.schema[`eg_t;([] time:`timestamp$(); a:`long$())]; .qetl.tick.replay_then_subscribe[`eg_t;{[m] m}]  ->  ()
.qetl.tick.replay_then_subscribe:{[want;sink]
    w:.qetl.tick.wanted want;
    `.qetl.tick.handoff set ();
    if[not null .qetl.tick.log_path;
        .qetl.tick.replay[.qetl.tick.log_path;{[w;t;r] if[t in w; .qetl.tick.handoff,:enlist (t;r)];}[w]]];
    .qetl.tick.subscribe[want;sink];
    m:.qetl.tick.handoff;
    `.qetl.tick.handoff set ();
    m}

/ The log file the plant keeps for a day, as open_log names it.
/ @param dt the date
/ @return the file, as an hsym (it may not exist), or ` when no log was opened
/ @eg .qetl.tick.reset[]; .qetl.tick.day_log 2026.10.09  ->  `
.qetl.tick.day_log:{[dt]
    $[0=count .qetl.tick.log_dir; `; .qetl.tick.log_file[.qetl.tick.log_dir;.qetl.tick.log_name;dt]]}

/ Whether the plant holds a log for a day.
/ @param dt the date
/ @return 1b when that day's log file exists
/ @eg .qetl.tick.reset[]; .qetl.tick.has_log 2026.10.09  ->  0b
.qetl.tick.has_log:{[dt] p:.qetl.tick.day_log[dt]; $[null p; 0b; not () ~ key p]}

/ The day the plant's open log is for: the log a subscription replays, and so
/ the authority on which days are "earlier" (#1190). 0Nd when no log is open.
/ @return a date, or 0Nd
/ @eg .qetl.tick.reset[]; .qetl.tick.plant_day[]  ->  0Nd
.qetl.tick.plant_day:{[] .qetl.tick.log_date}

/ The wanted tables' messages from the logs of earlier days, oldest first
/ (#1072). A job that was down across an end of day restarts into a log
/ whose opening snapshot was never written; the snapshot that carries its
/ state is at the head of the log of the day AFTER the last end of day it
/ saw, and every day since adds fills on top. Replaying those logs in order,
/ then today's, rebuilds what a job left running would hold. A day with no
/ log (the plant was down too, or it was cleared) contributes nothing.
/ @param want the table names, or ` for every table the plant knows
/ @param first_day the first date to read
/ @param last_day the last date to read, inclusive
/ @return the (table;rows) pairs, in log order
/ @eg .qetl.tick.reset[]; .qetl.tick.earlier_days[`;2026.10.08;2026.10.09]  ->  ()
.qetl.tick.earlier_days:{[want;first_day;last_day]
    w:.qetl.tick.wanted want;
    `.qetl.tick.handoff set ();
    {[w;dt] p:.qetl.tick.day_log[dt];
        if[.qetl.tick.has_log[dt];
            .qetl.tick.replay[p;{[w;t;r] if[t in w; .qetl.tick.handoff,:enlist (t;r)];}[w]]]}[w] each first_day+til 0|1+last_day-first_day;
    m:.qetl.tick.handoff;
    `.qetl.tick.handoff set ();
    m}

/ ----------------------------------------------------------------- RESET

/ Forget every subscription, schema and log handle - what a test calls
/ between cases, and what a process calls at start of day.
/ @return the log path that was closed, or ` when none was open
/ @eg .qetl.tick.reset[] -> `
.qetl.tick.reset:{[]
    was:.qetl.tick.log_path;
    if[not null .qetl.tick.log_handle; hclose .qetl.tick.log_handle];
    `.qetl.tick.subscribers set 0#.qetl.tick.subscribers;
    `.qetl.tick.schemas set (`symbol$())!();
    `.qetl.tick.log_handle set 0N;
    `.qetl.tick.whole_to set 0N;
    `.qetl.tick.log_path set `;
    / What open_log remembered goes with the log: plant_day and day_log read
    / these, and a closed day must not still be reported as the plant's.
    `.qetl.tick.log_dir set "";
    `.qetl.tick.log_name set `;
    `.qetl.tick.log_date set 0Nd;
    `.qetl.tick.msg_count set 0;
    was}

\d .
