/ continuous_state.q - the continuous-worker poll-and-cursor pattern
/ (.qetl.job.continuous).
/ .
/ The continuous-worker pattern: "implement continuous workers as long-running
/ poll loops: load a local cursor at startup, publish a transformed page,
/ then advance and persist the cursor. Do not publish a resume-completion
/ claim merely because a continuous cursor advanced."
/ .
/ THE ASYMMETRY WITH BOUNDED WORKERS IS DELIBERATE
/ .
/ There is no registry here and no enforced contract, unlike
/ .qetl.job.bounded.state.bounded_workers. Bounded workers get both because the
/ thing being prevented is specific: "a bounded worker must not silently
/ become an unbounded tailer". A continuous worker is already unbounded, so
/ there is no such failure to prevent, and a registry with nothing to enforce
/ is ceremony. Issue #62 asks whether that should change; this
/ file deliberately does not pre-empt that answer by inventing a contract.
/ .
/ THE SENTENCE THIS FILE EXISTS TO ENFORCE
/ .
/ "Do not publish a resume-completion claim merely because a continuous
/ cursor advanced." A continuous cursor moving forward means "I have seen up
/ to here", NOT "everything up to here is published and complete". Those are
/ different claims, and conflating them is how a dataset gets declared
/ complete because a tailer happened to get far enough. So this file has NO
/ path to .qetl.coverage.stage_completion.
/ .
/ WHAT A CURSOR MEANS (#2055). Two kinds of cursor live in this tree and they
/ are not interchangeable:
/ .
/   - a CONTINUOUS cursor (this file) is the LAST EVENT OBSERVED: the time of
/     the newest row the feed has published. A fetch "after the cursor" asks for
/     rows STRICTLY later, so a row at exactly the cursor is not re-read - which
/     also means a row that arrives LATE with that same time is not read at all.
/     A feed that can see such rows keeps a compound cursor (time plus a
/     tie-breaker, lexically_after) instead of a bare time.
/   - a BOUNDED checkpoint (.qetl.job.bounded.state.save_checkpoint) is the
/     EXCLUSIVE END of the last completed window: the range_to of [from;to). A
/     resume starts AT it, so the row timed exactly at the cursor belongs to the
/     next window and is read once.
/ .
/ Neither is ever "last event plus one tick": that spelling makes the bound depend
/ on the column's precision.
/ .
/ Whether continuous workers need a cross-worker freshness contract is #62's open
/ question; the per-worker and per-dataset freshness API that stood in for one
/ had no caller and was removed (#3614).

\d .

/ ----------------------------------------------------------------- STATE

/ Where a continuous worker's cursor lives. Shares the status directory with
/ bounded workers' checkpoints, but the FILENAME differs (.cursor, not
/ .checkpoint) so the two can never be read for each other - a bounded
/ resume reading a tailer's cursor would skip history it never published.
.qetl.job.continuous.cursor_path:{[worker] (.qetl.job.bounded.state.lock_dir[]),"/",string[worker],".cursor"}

/ Load the cursor at startup.
/ .
/ Returns 0Np when there is none, which a worker reads as "start from
/ whatever its own policy says" - typically now, or a configured lookback.
/ Deliberately NOT an error: a first run has no cursor, and treating that as
/ a failure would make every fresh deployment need manual seeding.
/ .
/ Unlike .qetl.job.bounded.state.load_checkpoint this takes no run specification, because a
/ continuous worker has no bounded run to compare against. That is the whole
/ structural difference between the two kinds of state, and it is why they
/ are separate functions rather than one with a flag.
/ .
/ A cursor file that will not parse is NOT "no cursor": read as one, a feed
/ restarts from its own beginning and republishes everything, with nothing
/ downstream to notice (#633). It falls back to the previous generation -
/ an earlier cursor, so a page is fetched again rather than skipped - and is
/ refused when that is unreadable too.
/ @throws error when the cursor file and its .bak are both unreadable
.qetl.job.continuous.load_cursor:{[worker]
    path:.qetl.job.continuous.cursor_path[worker];
    if[()~key hsym `$path; :0Np];
    .qetl.job.bounded.state.durable_read["load_cursor";path;.qetl.job.continuous.read_cursor_file]}

/ Private: one generation of a cursor file as its timestamp, throwing unless
/ it holds a `cursor` that parses to one. A durable_read reader: checked only
/ after the read, {"cursor":"not-a-time"} came back as 0Np - a first start -
/ and a primary with no `cursor` threw, each without trying the .bak (#2314).
/ advance never saves a null, so a null here is always a bad file.
/ @private
.qetl.job.continuous.read_cursor_file:{[path]
    saved:.qetl.job.bounded.state.read_json_dict path;
    if[not `cursor in key saved; '"no cursor field - ",-3!saved];
    c:@[{"P"$x};saved`cursor;{[e] 0Np}];
    if[null c; '"cursor ",(-3!saved`cursor)," is not a timestamp"];
    c}

/ Persist the cursor AFTER the page it acknowledges has been published
/.
/ .
/ The ordering is the requirement. Persisting first and publishing second
/ means a crash between them loses the page for good: the cursor says it was
/ handled and nothing will ever fetch it again. Publishing first risks
/ re-publishing the page on restart, which retry-safe publication tolerates.
/ Under-claim over over-claim, exactly as bounded coverage does it.
/ .
/ Written through durable_lines, never 0: onto the file: 0: truncates first,
/ so a kill mid-write left a file load_cursor could not read.
.qetl.job.continuous.save_cursor:{[worker;cursor]
    .qetl.job.bounded.state.ensure_dir .qetl.job.bounded.state.lock_dir[];
    .qetl.job.bounded.state.durable_lines[.qetl.job.continuous.cursor_path[worker];enlist .j.j `cursor`saved_at!(cursor;.z.p)]}

/ Forget a feeder's saved cursor, so its next run starts from the source's
/ own beginning.
/ .
/ Deliberately separate from advance: losing a cursor is a decision, not a
/ side effect of moving one. Continuous output has no coverage ledger to
/ notice re-published pages, so this is destructive in a way the bounded
/ path's checkpoint is not.
/ @param worker the feeder's name, as a symbol
/ @return the worker's name
/ @eg .qetl.job.continuous.clear_cursor `fx_feed_2
.qetl.job.continuous.clear_cursor:{[worker]
    .qetl.job.bounded.state.durable_remove each (.qetl.job.continuous.cursor_path;.qetl.job.continuous.cursor_value_path)@\:worker;
    .qetl.job.continuous.cursor_path[worker]}

/ ------------------------------------------------------ COMPOUND CURSORS
/ .
/ A timestamp cannot page through rows that share one: three rows at 09:41
/ and a page of two leave no timestamp that says "after the second" (#666).
/ Such a feed's cursor is the row's position - (time, securityId,
/ priceBookType) - and these keep it as a q value, so no field is dropped
/ and none changes type on the way through a file.

/ Where a compound cursor lives: beside the timestamp one, a different suffix.
.qetl.job.continuous.cursor_value_path:{[worker] (.qetl.job.bounded.state.lock_dir[]),"/",string[worker],".cursorq"}

/ A compound cursor, or (::) when the worker has none yet - a first run.
/ An unreadable file is not a first run: see load_cursor.
/ @param worker the worker's name
/ @return the saved cursor as it was saved, or (::)
/ @throws error when the cursor file and its .bak are both unreadable
/ @eg .qetl.job.continuous.load_cursor_value `nosuchworker  ->  (::)
.qetl.job.continuous.load_cursor_value:{[worker]
    path:.qetl.job.continuous.cursor_value_path[worker];
    $[()~key hsym `$path; (::); .qetl.job.bounded.state.durable_read["load_cursor_value";path;{get hsym `$x}]]}

/ Save a compound cursor - any q value - after the page it acknowledges is
/ published, for the reason save_cursor gives.
/ @param worker the worker's name
/ @param cursor the cursor, e.g. `time`securityId`priceBookType!(...)
/ @return the path written
.qetl.job.continuous.save_cursor_value:{[worker;cursor]
    .qetl.job.bounded.state.ensure_dir .qetl.job.bounded.state.lock_dir[];
    .qetl.job.bounded.state.durable_set[.qetl.job.continuous.cursor_value_path[worker];cursor]}

/ Is `proposed` strictly after `current`, comparing the fields `ks` in order?
/ .
/ The tuple order a paginated source sorts by: the first field that differs
/ decides, so (09:41, B) is after (09:41, A) and before (09:42, A). Equal is
/ not after - a page that does not move the cursor re-publishes - and a first
/ run, with no cursor, is after nothing. A field that is not an atom (a string
/ id) is ordered as `iasc` orders it, lexically, rather than with `>`, which
/ gave a boolean vector and threw at the first tie on time (#2857).
/ @param ks the fields, in sort order
/ @param current the saved cursor, a dictionary carrying ks, or (::)
/ @param proposed the cursor a page would move to
/ @return 1b when proposed is strictly after current
/ @eg .qetl.job.continuous.lexically_after[`t`id;`t`id!(1;`a);`t`id!(1;`b)]  ->  1b
/ @eg .qetl.job.continuous.lexically_after[`t`id;`t`id!(1;`b);`t`id!(1;`b)]  ->  0b
/ @eg .qetl.job.continuous.lexically_after[`t`id;`t`id!(1;"AAB");`t`id!(1;"AB")]  ->  1b
.qetl.job.continuous.lexically_after:{[ks;current;proposed]
    if[(::)~current; :1b];
    a:current ks;
    b:proposed ks;
    i:first where not a~'b;
    if[null i; :0b];
    $[(0>type a i) and 0>type b i; b[i]>a[i]; 0=first iasc (a i;b i)]}

\d .
