/ source_fetch.q - fetching a window: the ipc and mock transports, fixture windowing, zone bounds.
/ .
/ Part of the external-source contract (.qetl.source): one namespace spread over
/ several files, loaded in order by src/etl/init.q after source_contract.q, which
/ carries the design record. Public names are unchanged by the split (#970).

\d .

/ ------------------------------------------------------- COMPLETE THROUGH

/ How far a source can vouch for its data, in UTC (see COMPLETE THROUGH in
/ source_registry.q).
/ .
/ Whether the run is on the fixture is stated, never read off the handle: a
/ null handle means "closed data" on the fixture and "nobody opened the source
/ yet" on a live run, and only the second is an error (#1201).
/ @param source a registered source name
/ @param h the open handle; ignored on the fixture, required when live
/ @param live 1b when the run reads the real source, 0b on the fixture (closed data)
/ @return the exclusive instant every row before which is present; 0Wp when unbounded
/ @throws error naming the source when live without a handle, or when complete_through does not return a timestamp
/ @eg .qetl.source.complete_through_of[`demo_deals;0Ni;0b]  ->  0Wp
.qetl.source.complete_through_of:{[source;h;live]
    if[not live; :0Wp];
    if[null h; '"complete_through: ",string[source]," is live but has no open handle to ask"];
    ct:((.qetl.source.def source)`complete_through) h;
    if[not -12h=type ct;
        '"complete_through: ",string[source]," returned type ",string[type ct],", not a timestamp atom"];
    $[null ct; -0Wp; ct]}

/ Clip a planned range's end to what the source can vouch for.
/ .
/ The part past the bound is NOT covered, so the next run, once the bound has
/ advanced, plans it. The clip is logged at WARN so a stalled feed shows as
/ a repeating line rather than as a window that silently never completes.
/ .
/ NOTHING AFTER NOW IS COMPLETE, whatever the source says (#2867): "closed
/ data", the default, describes the past. A window that ends after now was
/ fetched empty and claimed with zero rows, for good.
/ @param worker the worker's name, for the log
/ @param source a registered source name
/ @param h the open handle (ignored on the fixture)
/ @param live 1b when the run reads the real source, 0b on the fixture
/ @param range_to the requested exclusive end
/ @return the end to plan to: range_to, or the source's bound when earlier
/ @throws as complete_through_of
/ @eg .qetl.source.clip_to_complete[`w;`demo_deals;0Ni;0b;2026.09.11D00:00]  ->  2026.09.11D00:00:00.000000000
.qetl.source.clip_to_complete:{[worker;source;h;live;range_to]
    now:.z.p;
    ct:.qetl.source.complete_through_of[source;h;live];
    bound:now&ct;
    if[bound>=range_to; :range_to];
    / The clock's cap is not the source's: a range asked past now is no stalled
    / feed, and was reported at WARN as the source's complete_through on every
    / run (#3260 COREB-13). It is said as what it is, at INFO.
    if[ct>=now;
        .qetl.log.ch.info[`source;"range clipped to now - nothing after now is complete; the rest stays uncovered for the next run";
            `worker`source`now`requested_to!(worker;source;bound;range_to)];
        :bound];
    .qetl.log.ch.warn[`source;"range clipped to the source's complete_through - the rest stays uncovered for the next run";
        `worker`source`complete_through`requested_to!(worker;source;bound;range_to)];
    bound}

/ ------------------------------------------------------------- FETCHING

/ Send an IPC source's query: call `f` on the handle with the window's bounds,
/ logging the call at TRACE (.qetl.log.trace) - the lambda's text and the bounds
/ it runs with - before it is sent, and the rows and milliseconds when it
/ returns.
/ .
/ The ipc counterpart of .qetl.io.odbc.run_sql, so one switch shows every
/ query a backfill sends whichever transport it uses. A source's `query`
/ calls this rather than `h(f;from;to)` itself - a direct call is invisible
/ to tracing, which python/uqs/tests/test_source_queries.py refuses.
/ @param h the handle to the source process
/ @param f the function the source process runs, taking (from_ts;to_ts)
/ @param range_from the inclusive lower bound, in the source's clock
/ @param range_to the exclusive upper bound
/ @return what `f` returns on the far side: the window's rows
/ @eg .qetl.source.ipc[{value x};{[a;b] ([] x:a,b)};1;2] -> ([] x:1 2)
/ .
/ Each request is numbered (.qetl.log.next_request), so its sent, returned
/ and failed lines share `request`, and two requests in one window - a
/ source that reads two tables - stay apart. The run, worker, source,
/ window and attempt come from the scoped log context the bounded worker
/ sets, so a sidecar sending through here is correlated without saying so.
/ With TRACE off nothing is numbered, timed or formatted: the query is sent.
.qetl.source.ipc:{[h;f;range_from;range_to]
    .qetl.source.traced_ipc[h;f;(range_from;range_to);`range_from`range_to!(range_from;range_to)]}

/ .qetl.source.ipc for any arguments: `h(f;a;b...)`, traced the same way.
/ .
/ What a POLLING feed's fetch sends through: its query takes a cursor, not a
/ window, so `h({[c] select ... where time>c};cursor)` becomes
/ .qetl.source.ipc_call[h;{[c] select ... where time>c};enlist cursor] - and
/ `uqs job preview --trace` shows it, as `uqs job backfill --trace` shows a
/ window's. The arguments are logged at TRACE, so never pass a credential as
/ one: credentials belong to the handle, which is not logged.
/ @param h the handle to the source process
/ @param f the function the source process runs
/ @param args its arguments, as a list - enlist cursor for one
/ @return what `f` returns on the far side
/ @eg .qetl.source.ipc_call[{value x};{[c] c+1};enlist 41] -> 42
.qetl.source.ipc_call:{[h;f;args] .qetl.source.traced_ipc[h;f;args;enlist[`args]!enlist args]}

/ Run f . args where the stack's HDB is, for a source's query (#3488): on the HDB process over IPC (ipc_call), or, given the
/ HDB's directory, in this process as the local transport runs it - under a read claim on the tables f reads, the mapped readers
/ pointed at the directory and the HDB's sym file as `sym`, both put back however f ends. What f computes is the same either
/ way: the mapped readers read their partitions through one provider (mapped_books.q's WHERE THE BOOKS ARE). f must return
/ what it read copied out, not views of the files: the claim ends with the call.
/ @param h the source's handle: the HDB root as a file symbol (local), or a handle to the HDB process
/ @param reads the tables f reads, claimed whole for the call when it runs here
/ @param f the function, as ipc_call takes it
/ @param args its arguments, a list
/ @return what f returns
/ @throws what f throws
/ @eg .qetl.source.hdb_call[{value x};`market_data;{[a] a+1};enlist 1]  ->  2
.qetl.source.hdb_call:{[h;reads;f;args]
    if[not -11h=type h; :.qetl.source.ipc_call[h;f;args]];
    (first .qetl.source.hdb_callers`local)[h;reads;f;args]}

/ hdb_call for a function of the mapped readers (mapped_books.q, mapped_windows.q, mapped_depth.q): it reads the table they
/ search, market_data, and that is what it claims when it runs here.
/ @param h the source's handle, as hdb_call takes it
/ @param f the function, as ipc_call takes it
/ @param args its arguments, a list
/ @return what f returns
/ @eg .qetl.source.mapped_call[{value x};{[a] a+1};enlist 1]  ->  2
.qetl.source.mapped_call:{[h;f;args] .qetl.source.hdb_call[h;`market_data;f;args]}

/ The namespaces of this tree: a lambda naming a global under one of them runs only where the tree is loaded.
.qetl.source.tree_roots:`qetl`qpipe`qf`qdev`qtorq`uqf`qproc`qcat

/ Every symbol a value holds, at any depth: a lambda's globals, and the names a qSQL select keeps in its constants as a parse
/ tree - a `where` clause's globals are there, not among the lambda's globals (`value` index 3). A nested lambda is read through tree_globals.
/ @private
.qetl.source.names_in:{[k]
    $[.qetl.declared.lambda k; .qetl.source.tree_globals k;
      -11h=type k; enlist k;
      11h=type k; k;
      99h=type k; .qetl.source.names_in (key k;value k);
      0h=type k; raze .qetl.source.names_in each k;
      `symbol$()]}

/ The globals of this tree a lambda names, nested lambdas included. `value f` lists a lambda's globals and constants (everything
/ after its bytecode, in both KDB-X and PeachQ, whose layouts differ past index 4); a projection's first element is the lambda it fixes.
/ shortcut: a symbol literal spelled like a global of this tree is read as a reference - refuse, then pass it as data another way.
/ @param f any value; only a lambda or a projection of one is read
/ @return the symbols naming a global under this tree's namespaces
/ @private
.qetl.source.tree_globals:{[f]
    if[104h=type f; f:first value f];
    if[not .qetl.declared.lambda f; :`symbol$()];
    / PeachQ keeps a lambda's own `.z.s` among its constants: skip itself
    own:1_value f;
    sy:distinct raze .qetl.source.names_in each own where not f~/:own;
    root:{p:"." vs string x; $[(3>count p) or not ""~first p; `; `$p 1]} each sy;
    sy where root in .qetl.source.tree_roots}

/ Refuse a lambda that names a global of this tree the receiving process does not load (.qetl.source.far_side, generated from
/ the overlay the process loads). Checked once per distinct lambda text: a verdict of "fine" is remembered.
/ @param f the function about to be sent, or an argument that may be one
/ @return 1b
/ @throws error naming each global the far side lacks
/ @private
.qetl.source.require_self_contained:{[f]
    if[not type[f] in 100 104h; :1b];
    t:`$string f;
    if[t in key .qetl.source.self_contained; :1b];
    bad:.qetl.source.tree_globals[f] except .qetl.source.far_side;
    if[count bad;
        '"IPC query names ",(", " sv string bad),", which the receiving process does not load - pass it as an argument"];
    .qetl.source.self_contained[t]:1b;
    1b}
.qetl.source.self_contained:(`$())!`boolean$()

/ Private: send `f` with `args` over `h` as a logged query (.qetl.query.run):
/ at TRACE with `shown` beside the call - before it is sent, and with the rows
/ and milliseconds, or the error, when it comes back; with the queries switch
/ alone, one line when it is done. With both off it is just sent.
/ @private
.qetl.source.traced_ipc:{[h;f;args;shown]
    if[-6h=type h; .qetl.source.require_self_contained each enlist[f],args];
    .qetl.query.run[`channel`transport`target`f`args`shown!(`source;`ipc;.qetl.query.target_of h;f;args;shown);
        {[h;msg;unused_u] h msg}[h;enlist[f],args]]}

/ A mock source's seed, from its credential.
/ @param cred the credential, a string
/ @return a long
/ @throws error when the credential is not an integer
/ @eg .qetl.source.mock_seed "42"  ->  42
.qetl.source.mock_seed:{[cred]
    s:"J"$cred;
    if[null s; '"mock: the credential is an integer seed, such as 42"];
    s}

/ A mock table's columns: what the mock source reading it declares - there
/ is no table anywhere to ask.
/ @param tbl the table a mock source reads
/ @return ([] c:symbols; t:chars), one row per declared column
/ @throws error when no mock source reads `tbl`
.qetl.source.mock_meta:{[tbl]
    / Indexed rather than selected: in qSQL `transport` is this table's
    / column or .qetl.source.transport, and the PeachQ converter will not guess.
    src:0!.qetl.source.sources;
    mock:src[`transport]=`mock;
    / A raw contract names the physical table; it is what the mock holds.
    byraw:where mock & {[tbl;r] tbl in key r}[tbl] each src`raw;
    if[count byraw;
        c:(src[`raw] first byraw) tbl;
        :([] c:cols c; t:.qetl.source.type_chars[c])];
    s:first src[`name] where (src[`table_name]=tbl) & mock;
    if[null s; '"mock_meta: no mock source reads ",string tbl];
    d:.qetl.source.sources s;
    ([] c:d`columns; t:d`types)}

/ Fetch one window, from the live source or from the fixture.
/ .
/ The fixture is not a fallback for a FAILED connection - that would turn an
/ outage into silently synthetic data, which is the worst possible outcome
/ for a coverage ledger that then records the window as complete. It is the
/ path taken when no credential is configured at all, which is an explicit
/ statement that this is a demo.
/ .
/ So: credential present means live, and a failure there is a failure.
/ Credential absent means fixture, and that is announced in the return value
/ rather than inferred.
/ @param source a registered source name
/ @param h an open handle, or 0Ni when running on the fixture
/ @param range_from window start
/ @param range_to window end, exclusive
/ The fixture is WINDOWED here, on the declared time_column, using the same
/ half-open [range_from;range_to) bounds the live query uses. Without that
/ the fixture returns every row for every window, so a three-window run
/ publishes the fixture three times - triplicating the data while coverage
/ records each window as correctly complete. Nothing errors, the row counts
/ merely lie, and the target table quietly holds three copies.
/ .
/ It is done here rather than in each fixture so a fixture author cannot
/ forget it, and so the windowing is provably the same on both paths - the
/ live query filters `>=from, <to` and so does this.
/ @return (`live or `fixture; the table)
/ .
/ For a non-UTC source the window is translated in BOTH directions here -
/ bounds out, timestamps back - so neither the query nor the fixture author
/ has to know about zones. See source_bounds and narrow_to_utc.
.qetl.source.fetch_window:{[source;h;range_from;range_to]
    .qetl.source.fetch_window_via[source;h;range_from;range_to;(.qetl.source.def source)`query]}

/ Make `read` the function fetch_window is, returning the one it replaces: how a throwaway process
/ injects a fault into a source read (verify_behaviour_bounded.q), without that file assigning a name this one defines.
/ @param read a lambda taking source, handle, range_from and range_to
/ @return the function that was fetch_window before
/ @eg .qetl.source.replace_fetch_window[.qetl.source.fetch_window]  ->  .qetl.source.fetch_window
.qetl.source.replace_fetch_window:{[read] was:.qetl.source.fetch_window; `.qetl.source.fetch_window set read; was}

/ fetch_window with the live read named: a source that reads a window in two steps
/ (batch_read, #1921) fetches its first step through the same bounds, validation and
/ logging as the one-step query. The fixture path is the same as fetch_window's.
/ @param source a registered source name
/ @param h an open handle, or 0Ni when running on the fixture
/ @param range_from window start
/ @param range_to window end, exclusive
/ @param read a lambda taking (handle;range_from;range_to), the live read to use
/ @return (`live or `fixture; the table)
/ @eg .qetl.source.fetch_window_via[`demo_deals;0Ni;2026.09.11D00:00;2026.09.12D00:00;{[h;a;b] ()}] 0  ->  `fixture
.qetl.source.fetch_window_via:{[source;h;range_from;range_to;read]
    t0:.z.p;
    decl:.qetl.source.def[source];
    bounds:.qetl.source.source_bounds[decl;range_from;range_to];
    .[{.qetl.log.ch.dbg[x;y;z]};(`source;"fetching";
        `source`path`range_from`range_to`source_from`source_to`tz!
            (source;$[null h;`fixture;`live];range_from;range_to;bounds 0;bounds 1;decl`tz));::];
    page:$[null h;
        (`fixture;.qetl.source.window_fixture[decl;bounds 0;bounds 1]);
        (`live;read[h;bounds 0;bounds 1])];
    out:.qetl.source.narrow_to_utc[decl;page 1;range_from;range_to];
    if[(page 0)=`live; .qetl.source.require_live_window[source;decl;out;range_from;range_to]];
    / fetched vs kept differ only for a zoned source, whose bounds are padded:
    / the difference is the neighbouring windows' rows, dropped on purpose.
    .[{.qetl.log.ch.dbg[x;y;z]};(`source;"fetched";
        `source`path`fetched`kept`ms!(source;page 0;count .qetl.source.primary[source;page 1];count .qetl.source.primary[source;out];
            `long$(.z.p-t0)%1000000));::];
    (page 0;out)}

/ Private: refuse excess live primary rows before coverage can claim a window.
/ Supporting inputs are context and may lie outside it.
/ @private
.qetl.source.require_live_window:{[source;decl;out;range_from;range_to]
    tbl:.qetl.source.primary[source;out];
    f:decl`time_column;
    if[not f in .qetl.source.column_names tbl;
        '"fetch_window: ",string[source],"'s primary input has no ",string[f]," time column"];
    ts:tbl f;
    if[n:sum null ts;
        '"fetch_window: ",string[source]," returned ",string[n]," primary row(s) with a null ",string[f]];
    outside:where (ts<range_from)|(ts>=range_to);
    if[count outside;
        '"fetch_window: ",string[source]," returned ",string[count outside],
            " primary row(s) outside the requested UTC window on ",string[f]];
    ()}

/ How far to widen a non-UTC source's window, in its own clock.
/ .
/ One day, which is far more than any offset change in tzdata (the largest
/ is the date-line jump, 24h). It buys correctness at the cost of
/ over-fetching, and the exact narrowing in narrow_to_utc throws the excess
/ away - so the only cost is bandwidth on sources that are not UTC.
.qetl.source.bound_padding:1D

/ Private: the window bounds to hand the source, in the SOURCE's clock.
/ .
/ For `UTC this is the identity, and that is the path every source in this
/ tree takes today.
/ .
/ For a zoned source the bounds are deliberately WIDE rather than exact, and
/ this is the trap worth stating because the obvious implementation is
/ silently wrong. Converting each bound with the offset in effect AT THAT
/ BOUND is not monotonic across an autumn transition: measured for
/ Europe/London, the UTC window [2026.10.25D00:30; 2026.10.25D01:30)
/ converts to local [01:30; 01:30) - an EMPTY range. The query returns no
/ rows, nothing errors, and the coverage ledger records an hour of missing
/ trades as a complete window.
/ .
/ So: pad the bounds, fetch a superset, and narrow exactly in UTC afterwards
/ where the arithmetic is unambiguous.
/ @private
.qetl.source.source_bounds:{[decl;range_from;range_to]
    tz:decl`tz;
    if[`UTC~tz; :(range_from;range_to)];
    .qetl.source.require_zone_table[tz];
    (.qetl.source.utc_to_local[tz;range_from-.qetl.source.bound_padding];
     .qetl.source.utc_to_local[tz;range_to+.qetl.source.bound_padding])}

/ Private: convert a fetched page's time_column to UTC and narrow it to the
/ requested half-open range.
/ .
/ For `UTC this returns the query (or window_fixture) rows unchanged. The live
/ path verifies the query's bounds in fetch_window rather than silently
/ filtering excess primary rows after the fact.
/ .
/ For a zoned source the narrowing is NOT optional - source_bounds
/ deliberately over-fetched, so without this every window would publish up
/ to a day of its neighbours' rows while coverage recorded the narrow range.
/ .
/ It does NOT simply call local_to_utc on the column, and the reason is the
/ padding above. local_to_utc refuses an ambiguous reading outright, which is
/ right when a caller asks about one instant - but here the over-fetch has
/ pulled in up to a day of a NEIGHBOUR's rows, and failing this window
/ because of an ambiguous row that belongs to the next one would make every
/ window on an autumn transition day unbackfillable, not just the affected
/ hour. So the rule is range-scoped:
/ .
/   - an ambiguous row is refused only if one of its candidate instants
/     actually lands in [range_from;range_to). Otherwise it is dropped: it is
/     not this window's row, and the window that owns it will refuse it.
/   - a NONEXISTENT reading is refused unconditionally, range or no range.
/     There is no instant to compare against a range, and a source emitting a
/     wall-clock time its own calendar never had means the declared zone is
/     wrong - which is a contract breach, not a windowing question.
/ @private
.qetl.source.narrow_to_utc:{[decl;tbl;range_from;range_to]
    tz:decl`tz;
    if[`UTC~tz; :tbl];
    f:decl`time_column;
    local_ts:tbl f;
    if[0=count local_ts; :tbl];
    / a null time has no instant: refused as that, not blamed on the zone table (#3260 COREB-14)
    if[n:sum null local_ts;
        '"narrow_to_utc: ",$[`source in key decl; string decl`source; "the source"],"'s ",string[f]," is null on ",string[n]," row(s) - a row with no time has no window to fall in"];
    cs:.qetl.source.local_candidates[tz;local_ts];
    nvalid:count each cs;
    if[any 0=nvalid;
        '"narrow_to_utc: ",.qetl.source.nonexistent_message[tz;first local_ts where 0=nvalid]];
    in_range:{[lo;hi;c] any (c>=lo) and c<hi}[range_from;range_to] each cs;
    if[any in_range and 1<nvalid;
        pos:first where in_range and 1<nvalid;
        '"narrow_to_utc: ",.qetl.source.ambiguous_message[tz;local_ts pos;cs pos]];
    / Every surviving row now has exactly one reading, so the conversion is
    / unambiguous and the half-open bound is applied in UTC - the direction
    / where the arithmetic cannot double-count or skip.
    / Cast, since `first each` over no rows is an untyped list: a window whose
    / padded read holds only its neighbours' rows is empty, not mistyped.
    kept:tbl where in_range;
    ![kept;();0b;(enlist f)!enlist enlist `timestamp$first each cs where in_range]}  / not a query: drops a column from rows already fetched

/ Private: apply the window to a fixture, on its declared time_column.
/ .
/ Functional select (`?[t;where;0b;()]`) rather than qSQL, because the column
/ name is a variable: `select from t where time_column>=from_ts` would compare
/ the literal symbol, not the column it names.
/ @private
.qetl.source.window_fixture:{[decl;range_from;range_to]
    t:(decl`fixture)[];
    if[0=count decl`supporting; :.qetl.source.window_rows[decl;t;range_from;range_to]];
    / Only the primary owns the window; supporting rows are context and may
    / lie outside it.
    if[not 99h=type t;
        '"window_fixture: ",string[decl`source],"'s fixture must return a dict of its inputs - it declares supporting input(s) ",
         ", " sv string key decl`supporting];
    @[t;decl`table_name;.qetl.source.window_rows[decl;;range_from;range_to]]}

/ Private: one table's rows inside [range_from;range_to) on time_column.
/ @private
.qetl.source.window_rows:{[decl;t;range_from;range_to]
    f:decl`time_column;
    if[not f in .qetl.source.column_names t;
        '"window_fixture: ",string[decl`source],"'s fixture has no ",string[f],
         " column, so the window cannot be applied - it would return every row for every window and triplicate the data"];
    ?[t;((>=;f;range_from);(<;f;range_to));0b;()]}  / not a query: clips fetched rows to the window

\d .
