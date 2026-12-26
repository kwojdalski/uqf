/ stream_poll.q - polling feeds, and previewing one without running it
/ (.qetl.job.stream, beside stream_job.q).
/ .
/ A polling feed fetches a page from outside the stack, normalizes it,
/ publishes it and advances a cursor - all in one timer tick. Written as one
/ on_timer lambda, those steps cannot be run apart: the only way to see what
/ a feed would publish was to let it publish, and advance its cursor (#663).
/ .
/ So a feed may declare `poll` instead of `on_timer`: its steps as separate
/ functions. `define` builds the timer from them - `tick`, which checks the
/ cursor advances, publishes, and THEN saves it - and `preview` runs the same
/ fetch, normalize and advance check with neither the publish nor the save.
/ They are not a muted copy of the timer: preview never calls publish, never
/ saves a cursor,
/ and runs in a process (`uqs job preview`) whose publish is the unwired
/ stub, so a publish reached any other way throws rather than lands.
/ .
/   poll    dict of
/     fetch        [cursor] -> the page after `cursor`, a table. The cursor
/                  is null on a first run; what that means is the feed's own
/                  policy, as for any continuous worker
/     normalize    [page] -> what is published: a table when the feed
/                  publishes one table, else a dictionary of table -> rows
/     next_cursor  [page] -> the cursor that acknowledges the page
/     source       optional symbol, a registered .qetl.source: lets preview
/                  say whether the page is live (its credential is set) or
/                  the fixture
/     cursor       optional symbol naming the cursor file, default the job
/     close        optional niladic, releasing whatever fetch opened; preview
/                  calls it on success and on failure
/     load, save, advances
/                  optional, all three or none: the cursor's own handling,
/                  for a cursor that is not a timestamp (#666). load[name]
/                  -> the saved cursor; save[name;cursor] after a publish;
/                  advances[current;proposed] -> 1b when proposed is
/                  strictly ahead. Absent, the cursor is a timestamp, kept
/                  by .qetl.job.continuous.load_cursor/save_cursor - correct
/                  only for a source whose timestamps strictly increase in
/                  commit order: a row committed later at the cursor's own
/                  time is never fetched (#2458). For a compound cursor -
/                  (time, securityId, priceBookType), or demo_deals_feed's
/                  (deal_time, deal_id) - the
/                  stock answer is .qetl.job.continuous.load_cursor_value,
/                  save_cursor_value and lexically_after[fields]
/     start_cursor optional [instant] -> the cursor positioned just before
/                  `instant`: fetching after it returns the rows at or after
/                  it. What `uqs job preview --last` starts from (#681).
/                  A timestamp cursor needs none - it is the LAST EVENT
/                  OBSERVED, so the cursor just before an instant is the
/                  largest timestamp below it, instant minus 1ns (q's
/                  timestamps are nanoseconds, so there is nothing between
/                  the two; a fetch after it returns the rows AT or after
/                  the instant). A recent-data window is therefore [from;to):
/                  a row at `to` is out, a row at `from` is in (#2055) -
/                  but a feed with its own load/save/advances must declare
/                  one, because only the feed knows its tie-breakers
/     page_limit   optional positive long, the most rows fetch returns in one
/                  page - reported by a recent-data preview, so a window
/                  holding more than one page says it was cut short
/     row_key      optional symbol(s), the columns that identify one
/                  published row (never `time`). With a reader wired, a
/                  page fetched while the previous one is in doubt is
/                  published only for the keys the table does not already
/                  hold (stream_delivery.q, #1651)
/     max_ahead    optional positive timespan, default 0D00:05: how far ahead
/                  of this process's clock a row's cursor time may be and the
/                  row still be published (below)
/     ack          optional boolean, 1b to confirm every publish with the
/                  plant's logged count, failing the tick when it did not
/                  advance (stream_delivery.q, #1651)
/ .
/ A ROW STAMPED IN THE FUTURE. A cursor saved at such a row's time passes over
/ every row that comes after it until that date, with the feed idle and healthy:
/ one deal typed as 2099 stopped a feed for good. So a row whose cursor time - a
/ timestamp cursor, or the first field of a compound one - is more than
/ `max_ahead` past this process's clock is held back: not published, and not
/ acknowledged, while the rows before it are. It is fetched again at every poll
/ and published, once, when it is corrected or its time comes; until then the
/ job reads failing, naming it. A bounded backfill stops at now for the same
/ reason. `max_ahead` is for a source that stamps in another zone's time, or
/ whose clock is known to run ahead. A cursor that is not a time is not judged.
/ A cursor already saved in the future refuses the tick: `rewind` moves it.
/ .
/ RECENT-DATA PREVIEW (preview_recent, #681). The saved cursor can be far
/ behind, and the feed's first-run lookback wider than a troubleshooter
/ wants. preview_recent takes a duration instead: it captures one UTC
/ instant `to`, asks the feed for the cursor before `to - duration` and
/ fetches after it, and keeps the rows in [from, to) - judged row by row
/ with the feed's own next_cursor and advances, so a compound cursor's
/ tie-breakers decide the edges exactly as they decide a run's progress.
/ The saved cursor is never read, let alone written, and the live poll is
/ not changed: the window lives only in the preview.
/ .
/ Subscribers are not previewable here: their input arrives from the plant,
/ so there is no page to fetch. Previewing one would need a supplied batch or
/ a replay with isolated state, which is a different feature.

\d .

/ What a poll declaration must carry.
.qetl.job.stream.poll_keys:`fetch`normalize`next_cursor

/ Private: check a declaration's `poll` and give it the timer built from it.
/ Called by `define` before it checks the timer pair.
/ @param job the job's name
/ @param decl the declaration, carrying `poll`
/ @return the declaration with its generated on_timer
/ @throws error naming what is wrong with the poll declaration
/ @private
.qetl.job.stream.poll_declared:{[job;decl]
    p:decl`poll;
    if[not 99h=type p;
        '"define: ",string[job],"'s poll must be a dictionary of fetch, normalize and next_cursor"];
    if[count missing:.qetl.job.stream.poll_keys where not .qetl.job.stream.poll_keys in key p;
        '"define: ",string[job],"'s poll is missing ",", " sv string missing];
    / `(enlist `close) inter`, never `` `close inter ``: inter indexes its left
    / argument, and an atom cannot be indexed - 'type at every define.
    fns:.qetl.job.stream.poll_keys,`close`start_cursor inter key p;
    if[count bad:fns where not .qetl.declared.callable each p fns;
        '"define: ",string[job],"'s poll ",(", " sv string bad)," must be functions"];
    custom:`load`save`advances inter key p;
    if[(count custom) and 3<>count custom;
        '"define: ",string[job],"'s poll declares ",(", " sv string custom),
         " - a custom cursor needs load, save and advances together, or none of them for a timestamp"];
    if[count bad:custom where not .qetl.declared.callable each p custom;
        '"define: ",string[job],"'s poll ",(", " sv string bad)," must be functions"];
    if[count bad:(`source`cursor inter key p) where not -11h=type each p `source`cursor inter key p;
        '"define: ",string[job],"'s poll ",(", " sv string bad)," must be symbols"];
    / two feeds on one cursor skip each other's pages: each advances it past what the other has not fetched (#3261)
    c:$[`cursor in key p; p`cursor; job];
    others:(.qetl.job.stream.defined[] except job) where {[j] `poll in key .qetl.job.stream.def j} each .qetl.job.stream.defined[] except job;
    if[count sharing:others where c=.qetl.job.stream.cursor_name each others;
        '"define: ",string[job],"'s poll cursor ",string[c]," is already advanced by ",(", " sv string sharing)," - give each feed a cursor of its own"];
    if[`page_limit in key p;
        if[not $[-7h=type p`page_limit; 0<p`page_limit; 0b];
            '"define: ",string[job],"'s poll page_limit must be a positive long - the most rows one fetch returns"]];
    if[`max_ahead in key p;
        if[not $[-16h=type p`max_ahead; 0D<p`max_ahead; 0b];
            '"define: ",string[job],"'s poll max_ahead must be a positive timespan - how far ahead of our clock its source may stamp a row"]];
    .qetl.job.stream.delivery.check[job;decl];
    if[count decl`subscribe_to;
        '"define: ",string[job]," declares poll and subscribes to ",(", " sv string decl`subscribe_to),
         " - a polling job fetches its own input; a job fed by the plant declares on_batch"];
    if[`on_timer in key decl;
        '"define: ",string[job]," declares both poll and on_timer - a polling job's timer is built from poll"];
    if[not `period in key decl;
        '"define: ",string[job]," declares poll without period - how often to poll"];
    decl[`on_timer]:{[job;unused] .qetl.job.stream.tick job}[job];
    decl}

/ The cursor file a polling job advances.
/ @param job the job's name
/ @return the cursor's name, as .qetl.job.continuous names cursors
.qetl.job.stream.cursor_name:{[job] p:(.qetl.job.stream.def job)`poll; $[`cursor in key p; p`cursor; job]}

/ Private: normalize's result as table -> rows, refusing a table the job
/ does not declare it publishes.
/ @param job the job's name
/ @param out what normalize returned
/ @return dict of published table -> rows
/ @throws error when the result is neither a table nor such a dictionary
/ @private
.qetl.job.stream.outputs:{[job;out]
    pubs:(.qetl.job.stream.def job)`outputs;
    if[.Q.qt out;
        if[1<>count pubs;
            '"normalize: ",string[job]," returned one table but declares outputs ",(", " sv string pubs)," - return a dictionary of table -> rows"];
        :(enlist first pubs)!enlist out];
    if[not 99h=type out;
        '"normalize: ",string[job]," must return a table, or a dictionary of published table -> rows"];
    if[count bad:(key out) except pubs;
        '"normalize: ",string[job]," returned ",(", " sv string bad),", which it does not declare in outputs"];
    out}

/ Private: the timestamp cursor's rule: strictly forward.
/ @private
.qetl.job.stream.default_advances:{[current;proposed] (not null proposed) and (null current) or proposed>current}

/ How a polling job keeps its cursor: its own load, save and advances, or the
/ timestamp defaults. The one place both the timer and the preview get them,
/ so the two cannot disagree about what counts as progress.
/ @param job the job's name
/ @return dict of load [name], save [name;cursor] and advances [current;proposed]
.qetl.job.stream.cursor_ops:{[job]
    p:(.qetl.job.stream.def job)`poll;
    $[`load in key p;
      `load`save`advances#p;
      `load`save`advances!(.qetl.job.continuous.load_cursor;.qetl.job.continuous.save_cursor;.qetl.job.stream.default_advances)]}

/ How far ahead of this process's clock a row's cursor time may be: clocks differ by seconds, not by this.
.qetl.job.stream.max_ahead:0D00:05

/ The time a cursor stands at: itself, or the first field of a compound one.
/ @param cursor a cursor, or (::)
/ @return a timestamp; null when the cursor is not, or does not begin with, a time
/ @eg .qetl.job.stream.cursor_time `deal_time`deal_id!(2026.09.13D09:00;7)  ->  2026.09.13D09:00:00.000000000
/ @eg null .qetl.job.stream.cursor_time 42  ->  1b
.qetl.job.stream.cursor_time:{[cursor]
    c:$[99h=type cursor; first value cursor; cursor];
    $[(type c) in -12 -15h; `timestamp$c; 0Np]}

/ Private: the latest cursor time a row of the job's may have now.
/ @private
.qetl.job.stream.latest_time:{[job] p:(.qetl.job.stream.def job)`poll; .z.p+$[`max_ahead in key p; p`max_ahead; .qetl.job.stream.max_ahead]}

/ The furthest a source's clock is ahead of UTC only because it stamps its own zone's time.
.qetl.job.stream.zone_reach:0D14

/ Private: refuse a saved cursor that is itself in the future. One within a zone's reach is most likely a source that stamps
/ local time, whose rows are all published up to it: rewinding it would publish them again. Further on, one row moved it.
/ The command in single quotes: a shell runs what backticks hold inside double ones.
/ @private
.qetl.job.stream.require_cursor_now:{[job;current]
    ahead:.qetl.job.stream.cursor_time[current]-.z.p;
    if[not ahead>.qetl.job.stream.latest_time[job]-.z.p; :(::)];
    / KDB-X cuts an error at 254 characters: what to do comes first
    if[ahead<=.qetl.job.stream.zone_reach;
        '"poll: ",string[job],"'s saved cursor is in the future. If its source stamps ahead of UTC, declare max_ahead in its poll, at least 0D",
            (string `minute$0D00:15*ceiling ahead%0D00:15),". If one row was stamped wrong: see the feed scaffolding guide. It is ",-3!current];
    '"poll: ",string[job],"'s saved cursor is in the future and passes over every row before it. Put it back: uqs query ",string[(.qetl.job.stream.def job)`procname],
        " '.qetl.job.stream.rewind[`",string[job],";",string[.z.d-1],"D00:00]' - rows after that are published again. It is ",-3!current}

/ Private: which rows of a page are stamped further ahead than latest_time.
/ The page's own cursor is its last row's, so a page without one costs one look.
/ @private
.qetl.job.stream.ahead_rows:{[job;page]
    next_cursor:((.qetl.job.stream.def job)`poll)`next_cursor;
    latest:.qetl.job.stream.latest_time job;
    if[0=count page; :`boolean$()];
    if[not latest<.qetl.job.stream.cursor_time next_cursor page; :(count page)#0b];
    latest<{[next_cursor;page;i] .qetl.job.stream.cursor_time next_cursor enlist page i}[next_cursor;page] each til count page}

/ Private: the page without the rows stamped in the future, which the job's health then names; cleared once there are none.
/ @private
.qetl.job.stream.hold_ahead:{[job;page]
    ahead:.qetl.job.stream.ahead_rows[job;page];
    if[not any ahead; .qetl.stream_health.clear job; :page];
    .qetl.stream_health.stand[job;sum `long$ahead;.qetl.job.stream.ahead_said[page;ahead]];
    page where not ahead}

/ Private: what is said of the rows held back.
/ @private
.qetl.job.stream.ahead_said:{[page;ahead] string[sum ahead]," row(s) stamped in the future are held back - correct them at the source, or declare max_ahead in the poll when it stamps ahead of UTC: the first is ",-3!first page where ahead}

/ Put a polling job's saved cursor just before an instant: its next poll
/ publishes the rows at or after it again, or for the first time.
/ @param job the job's name
/ @param instant a timestamp, not in the future
/ @return the cursor saved
/ @throws error for an instant that is not a past timestamp, or a feed with its own cursor and no start_cursor
.qetl.job.stream.rewind:{[job;instant]
    if[not $[-12h=type instant; (not null instant) and instant<=.z.p; 0b]; '"rewind: the instant must be a timestamp, not in the future - got ",-3!instant];
    c:.qetl.job.stream.start_cursor_of[job] instant;
    name:.qetl.job.stream.cursor_name job;
    (.qetl.job.stream.cursor_ops[job]`save)[name;c];
    .qetl.job.stream.delivery.unmark name;
    .qetl.log.ch.warn[`coverage;"cursor moved by hand";`job`cursor!(job;c)];
    c}

/ One poll: fetch the page after the cursor, normalize it, check the cursor
/ it would move to, publish every table, then save that cursor. What a
/ polling job's generated on_timer calls.
/ .
/ The advance is checked BEFORE publishing: a cursor that would not move is a
/ page the next tick fetches again, so publishing it now would publish it
/ twice. The save comes after: a publish that throws leaves the cursor where
/ it was and the page is fetched again, rather than skipped.
/ .
/ Around the publish sits the in-flight marker (stream_delivery.q): written
/ before, removed after the save. A marker found at the start says the page
/ about to be fetched may already be in the plant, and settle decides what of
/ it to send.
/ @param job the job's name
/ @return dict of state (`idle or `published), rows and cursor
/ @throws error when the page does not fit its plant tables (.qetl.plant.problems),
/   the proposed cursor does not advance, a publish is not acknowledged, the
/   publish check holds the page (on_fail `hold, or a page withheld whole under
/   `drop), or a step throws
.qetl.job.stream.tick:{[job]
    d:.qetl.job.stream.def job;
    p:d`poll;
    / A deployment's --live (#800): a feed whose source has no credential
    / publishes nothing, rather than its fixture.
    if[`fixture~.qetl.job.stream.liveness[job]; .qetl.source.refuse_fixture["tick: ",string job;p`source]];
    ops:.qetl.job.stream.cursor_ops[job];
    name:.qetl.job.stream.cursor_name[job];
    current:ops[`load] name;
    .qetl.job.stream.require_cursor_now[job;current];
    doubt:.qetl.job.stream.delivery.in_doubt[name;current];
    / Every line the fetch logs - a traced query above all - carries the job
    / and the cursor it fetched after.
    page:.qetl.job.stream.hold_ahead[job;.qetl.log.with_context[`job`cursor!(job;current);p`fetch;enlist current]];
    if[0=count page; :`state`rows`cursor!(`idle;0;current)];
    out:.qetl.job.stream.outputs[job;p[`normalize] page];
    / Checked before anything is published or saved: a page the plant would
    / mis-store is refused whole, so no table of it lands and the cursor stays
    / where it was - the page is fetched again once the job is fixed.
    if[count failures:raze .qetl.job.stream.contract_failures'[key out;value out];
        '"tick: ",string[job]," would publish what the plant does not take - ","; " sv failures];
    proposed:p[`next_cursor] page;
    if[not ops[`advances][current;proposed];
        '"tick: ",string[job],"'s next cursor ",(-3!proposed)," does not move past ",(-3!current),
         " - publishing it would publish the page again next tick"];
    out:.qetl.job.stream.delivery.settle[job;doubt;out];
    n:sum .qetl.job.stream.row_count'[key out;value out];
    .qetl.job.stream.delivery.mark[name;current;proposed;n];
    n0:.qetl.metrics.total_of[job;`withheld_batches]; r0:.qetl.metrics.total_of[job;`withheld_rows];
    .qetl.job.stream.delivery.send[job;out];
    / A page the publish check holds returns :: and no error, as the carry
    / snapshot found (#1307): saving now would skip rows never published. Under
    / `hold the cursor stays and the page is fetched again; what
    / `drop withholds by row is the job's declared loss (#2312). A page `drop
    / withholds whole - a check that threw or named no row - is held as under
    / `hold, as bars, rolling and horizon hold it (#3337). One table of several is
    / enough: the tables that were published are sent again with the page, in doubt.
    if[count .qetl.job.stream.withheld_since[job;n0];
        / A page held WHOLE - every row withheld - reached the plant nowhere, so this
        / tick's marker would make the next tick count it possibly duplicated (#3197):
        / the marker goes back to what it was before this tick (none, or the earlier
        / page's doubt). A page only partly held keeps it: some of it did land.
        if[n=.qetl.metrics.total_of[job;`withheld_rows]-r0;
            $[doubt~(::); .qetl.job.stream.delivery.unmark name; .qetl.job.stream.delivery.mark[name;doubt`from;doubt`to;doubt`rows]]];
        '"tick: ",string[job],"'s page was held by its publish check - the cursor stays at ",(-3!current),
         " and the page is fetched again"];
    ops[`save][name;proposed];
    .qetl.job.stream.delivery.unmark name;
    / the rows sent: a `drop check's rows are not (#3337)
    n-:.qetl.metrics.total_of[job;`withheld_rows]-r0;
    `state`rows`cursor!(`published;n;proposed)}

/ Private: what is wrong with `rows` for plant table `t` - the plant's own
/ contract, .qetl.plant.problems, so the preview and the timer hold a page to
/ the same rules and the plant's nested element types are declared once. A
/ table the plant does not carry has nothing to compare against.
/ @return a list of messages, empty when it matches
/ @private
.qetl.job.stream.contract_failures:{[t;rows] $[t in .qetl.plant.names[]; .qetl.plant.problems[t;rows]; ()]}

/ Private: whether a polling job's page is live data, the fixture, or
/ unknown - known only when its poll names the source it reads.
/ @private
.qetl.job.stream.liveness:{[job]
    p:(.qetl.job.stream.def job)`poll;
    $[not `source in key p; `unknown; .qetl.source.has_credentials p`source; `live; `fixture]}

/ Preview one page of a polling job: what it would fetch, publish and advance
/ to, with nothing published and nothing saved.
/ .
/ Reads the job's cursor and never writes it; fetches through the job's own
/ fetch, so a live preview really queries the source; normalizes; and holds
/ each table against the plant's. A missing credential or a failing
/ conversion is the job's own error, raised - after `close`, which runs
/ either way.
/ @param job the job's name
/ @param n how many rows of each table to return as a sample
/ @return dict of job, mode (`next_page), state (`previewed, `idle or
/   `invalid), live, cursor, fetched, next_cursor, advances, rows and sample
/   (each table -> ...), and failures (messages; empty unless `invalid); and
/   held, what a run would hold back, only when a row is stamped in the future
/ @throws error when the job is not a polling feed, or its fetch, normalize
/   or next_cursor throws
.qetl.job.stream.preview:{[job;n] .qetl.job.stream.run_preview[job;n;::]}

/ Preview the RECENT data of a polling job: the rows in [now - span, now),
/ fetched from a temporary cursor, with nothing published and nothing saved.
/ .
/ For troubleshooting a feed whose saved cursor or first-run lookback covers
/ more than is wanted. `now` is one UTC instant, captured once. The start
/ comes from the feed's start_cursor (instant minus 1ns for a timestamp
/ cursor); rows past the window's end are dropped by the feed's own
/ next_cursor and advances. The saved cursor is not read and the live poll is
/ not changed - this is a sample of recent data, not the job's next page.
/ @param job the job's name
/ @param n how many rows of each table to return as a sample
/ @param span the window's length, a positive timespan
/ @return preview's dict with mode `recent, cursor the temporary start
/   cursor, and window (from, to, start_cursor, end_cursor), kept (rows in
/   the window), page_limit and limited (the page was full, so the window
/   may hold rows the sample did not reach)
/ @throws error for a span that is not a positive timespan, a feed with its
/   own cursor and no start_cursor, or anything preview throws
.qetl.job.stream.preview_recent:{[job;n;span]
    if[not -16h=type span;
        '"preview_recent: span must be a timespan, e.g. 0D00:00:30 - got ",.Q.s1 span];
    if[not span>0D; '"preview_recent: span must be positive - got ",string span];
    .qetl.job.stream.run_preview[job;n;span]}

/ Preview the rows of a polling feed in a window given outright: what
/ preview_recent does for [now - span, now), for [window_start, window_end)
/ - `uqs job preview --from/--to` and `--date` (#1735). The window can lie
/ anywhere the source still holds; the saved cursor is not read and the live
/ poll is not changed.
/ @param job the job's name
/ @param n how many rows of each table to return as a sample
/ @param window_start the window's first instant, a timestamp
/ @param window_end the instant after its last, a timestamp after window_start
/ @return preview_recent's dict, with mode `window
/ @throws error for bounds that are not timestamps, an empty window, a feed
/   with its own cursor and no start_cursor, or anything preview throws
.qetl.job.stream.preview_window:{[job;n;window_start;window_end]
    if[not (-12h=type window_start) and -12h=type window_end;
        '"preview_window: the bounds must be timestamps - got ",.Q.s1 (window_start;window_end)];
    if[not window_start<window_end;
        '"preview_window: the window is empty - ",string[window_start]," is not before ",string window_end];
    .qetl.job.stream.run_preview[job;n;(window_start;window_end)]}

/ Private: preview's guard, the page, and `close` either way.
/ @private
.qetl.job.stream.run_preview:{[job;n;span]
    d:.qetl.job.stream.def job;
    if[count d`subscribe_to;
        '"preview: ",string[job]," subscribes to ",(", " sv string d`subscribe_to),
         " - its input arrives from the plant, so there is no page to fetch. Preview supports polling feeds"];
    if[not `poll in key d;
        '"preview: ",string[job]," declares no poll - its on_timer is one function, and running it would publish and advance. Declare poll (fetch, normalize, next_cursor) to preview it"];
    r:.[.qetl.job.stream.preview_page;(job;n;span);{[e] (`preview_failed;e)}];
    if[`close in key d`poll; @[(d`poll)`close;::;{[e] ::}]];
    if[(0h=type r) and `preview_failed~first r; 'last r];
    r}

/ Private: the [instant] -> cursor function a recent-data preview starts
/ from: the feed's start_cursor, or instant minus 1ns for a timestamp cursor.
/ @throws error for a feed with its own cursor and no start_cursor
/ @private
.qetl.job.stream.start_cursor_of:{[job]
    p:(.qetl.job.stream.def job)`poll;
    if[`start_cursor in key p; :p`start_cursor];
    if[`load in key p;
        '"preview: ",string[job]," keeps its own cursor (load, save, advances) and declares no start_cursor - ",
         "declare poll`start_cursor [instant] -> the cursor just before instant"];
    {[instant] instant-1}}

/ Private: the window a windowed preview covers - for a span, the span up to
/ one captured instant; for a (start;end) pair of timestamps, that pair.
/ @private
.qetl.job.stream.recent_window:{[job;span]
    / `from` is a qSQL keyword, so neither bound is named after its key
    window_end:$[-16h=type span; .z.p; last span];
    window_start:$[-16h=type span; window_end-span; first span];
    start:.qetl.job.stream.start_cursor_of[job];
    `from`to`start_cursor`end_cursor!(window_start;window_end;start window_start;start window_end)}

/ Private: which rows of `page` lie in the window: after its start cursor and
/ not after its end cursor, each row's cursor being next_cursor of that row
/ alone, compared with the feed's own advances.
/ @private
.qetl.job.stream.in_window:{[job;window;page]
    p:(.qetl.job.stream.def job)`poll;
    ops:.qetl.job.stream.cursor_ops[job];
    row_cursor:{[next_cursor;page;i] next_cursor enlist page i}[p`next_cursor;page;] each til count page;
    after_start:ops[`advances][window`start_cursor;] each row_cursor;
    after_end:ops[`advances][window`end_cursor;] each row_cursor;
    after_start and not after_end}

/ Private: preview's body, between the guard and `close`. `span` is (::)
/ for the next page after the saved cursor, else the recent window's length,
/ or the (start;end) of a window given outright.
/ @private
.qetl.job.stream.preview_page:{[job;n;span]
    p:(.qetl.job.stream.def job)`poll;
    ops:.qetl.job.stream.cursor_ops[job];
    recent:not span~(::);
    window:$[recent; .qetl.job.stream.recent_window[job;span]; (::)];
    current:$[recent; window`start_cursor; ops[`load] .qetl.job.stream.cursor_name job];
    / Every line the fetch logs - a traced query above all - carries the job
    / and the cursor it fetched after; a recent preview's, its window and
    / page limit too.
    limit:$[`page_limit in key p; p`page_limit; 0N];
    context:`job`cursor!(job;current);
    if[recent; context,:`window`page_limit!(window`from`to;limit)];
    fetched:.qetl.log.with_context[context;p`fetch;enlist current];
    if[not recent; .qetl.job.stream.require_cursor_now[job;current]];
    ahead:$[recent; (count fetched)#0b; .qetl.job.stream.ahead_rows[job;fetched]];
    page:fetched where $[recent; .qetl.job.stream.in_window[job;window;fetched]; not ahead];
    base:`job`mode`live`cursor`fetched!(job;$[not recent; `next_page; -16h=type span; `recent; `window];.qetl.job.stream.liveness[job];current;count fetched);
    if[recent;
        base,:`window`kept`page_limit`limited!(window;count page;limit;(not null limit) and limit<=count fetched)];
    if[any ahead; base,:enlist[`held]!enlist .qetl.job.stream.ahead_said[fetched;ahead]];
    if[0=count page;
        :base,`state`next_cursor`advances`rows`sample`failures!(`idle;(::);0b;()!();()!();())];
    out:.qetl.job.stream.outputs[job;p[`normalize] page];
    failures:raze .qetl.job.stream.contract_failures'[key out;value out];
    next_cursor:p[`next_cursor] page;
    advances:ops[`advances][current;next_cursor];
    if[not advances;
        failures,:enlist "next_cursor ",(-3!next_cursor)," does not move past ",(-3!current),
            " - a run would refuse to advance"];
    base,`state`next_cursor`advances`rows`sample`failures!(
        $[count failures; `invalid; `previewed];next_cursor;advances;
        count each out;(n sublist) each out;failures)}

\d .
