/ uqs_replay_pad.q - a replay that tolerates a log written one shape narrower than the table (live schema change, phase 1).
/ .
/ A tickerplant log holds what the plant received, a list of columns, under the schema the plant had when it opened
/ that log. When a column is added to a table at the END mid-day, the day's earlier segment is one column short of
/ the table a restarting rdb or wdb (or tpreplay1) replays it into, and `insert` throws 'length: the process
/ abandons the rest of the replay. This pads such a message with TYPED nulls for the missing trailing columns, taking
/ the types from the target table, and refuses (throws) rather than guess when the columns it does have do not match the
/ table's first columns by type.
/ .
/ The padding is wired through the processes' own `upd`, and TorQ's files are not edited. rdb1, wdb1 and tpreplay1 load this BEFORE
/ their script (VENDORED_LOAD_OVERLAY in python/uqs/src/uqs/stack/procs.py, stack/schema_load.py): a restarted rdb replays the day's
/ log while rdb.q is still loading, and tickerlogreplay.q starts its replay as it loads and reads `.replay.upd` once. A message as wide
/ as the table, or wider, is passed through untouched.

/ The tables this process holds keyed and their key columns, for the plant to refuse a change a keyed table cannot take (see .qtorq.schema.keyed_refusal).
/ @return a dictionary: table -> its key columns
/ @eg .qtorq.replay.keyed_tables[]
.qtorq.replay.keyed_tables:{[]
    ts:tables[];
    ts:ts where 99h=type each value each ts;
    ts!keys each value each ts}

/ How many rows were padded, per table, since this process started.
.qtorq.replay.padded:(`symbol$())!`long$()

/ n typed nulls for a column of type letter y: the null of the type; empty strings for a string column ("C" or " "); an empty list of
/ its own type for a nested column (an upper-case letter).
/ @param y the column's meta type letter
/ @param n the number of rows
/ @return a list of n nulls of the column's type
/ @private
.qtorq.replay.nulls:{[y;n] $[y in "C "; n#enlist ""; y in .Q.A; n#enlist (lower y)$(); n#first y$()]}

/ The nested columns a marker added, as `table.column -> type letter`: meta shows an empty nested column and an empty string column alike (" "), so
/ the letter the marker carried is what tells them apart.
/ @private
.qtorq.replay.kinds:(`symbol$())!`char$()

/ The type letters of some columns of a table, as meta shows them - except a nested column a marker added, which is the letter the marker gave.
/ @param t the table's name
/ @param tv the table
/ @param names the columns
/ @return one char each
/ @private
.qtorq.replay.letters:{[t;tv;names]
    m:(exec c!t from meta tv) names;
    k:.qtorq.replay.kinds `$((string t),".") ,/: string names;
    ?[(m=" ") and not k=" ";k;m]}

/ A logged message widened to the table's width, for a message short at the END.
/ @param t the target table, by name
/ @param x the message: a list of column vectors (the form a tickerplant logs)
/ @return x with typed nulls for each missing trailing column; x itself when it is not short
/ @throws error when x is short and its columns do not match the table's first columns by type
/ @eg eg_pad:flip `a`b!(`long$();`symbol$()); .qtorq.replay.pad[`eg_pad;enlist 1 2]  / (1 2; ``)
.qtorq.replay.pad:{[t;x]
    if[(0h<>type x) or 0>type first x; :x];
    tv:value t;
    if[99h=type tv; tv:0!tv];
    nm:cols tv;
    w:count x;
    if[w>=count nm; :x];
    have:w#nm;
    / by the type of each column's element: a row logged as atoms (a single-row publish) holds atoms beside the time's vector, which an insert broadcasts
    if[not (abs type each x)~type each tv have; '"qtorq.replay.pad: a message of ",(string w)," columns does not match the first ",(string w)," columns of ",(string t)," (",(", " sv string have),") by type, so it is not padded"];
    n:count first x;
    .qtorq.replay.padded[t]:n+0j^.qtorq.replay.padded t;
    x,.qtorq.replay.nulls[;n] each .qtorq.replay.letters[t;tv;w _ nm]}

/ A table with columns added at the end: typed nulls for every row it holds.
/ @param tv the table
/ @param nm the added columns, symbols
/ @param ty each column's type as meta shows it (" " or "C" for a string column)
/ @return the table with the columns added (those it already has are left alone)
/ @throws error when a column already there has another type
.qtorq.replay.widen:{[tv;nm;ty]
    / a keyed table (a subscriber may hold one and upsert into it): the new columns are VALUE columns, added at the end; the keys stay as they are
    if[99h=type tv; :(cols key tv) xkey .qtorq.replay.widen[0!tv;nm;ty]];
    cur:exec c!t from meta tv;
    {[cur;tv;c;y]
        if[c in key cur;
            / a column that holds only empty lists cannot tell a string from a nested column (meta says " " for both, and a restarted process padded it
            / with "" before the marker was read): it takes the marker's type. One that holds data keeps its own, and a marker that disagrees throws.
            if[(cur c) in "C ";
                if[(y in .Q.A) and not y="C";
                    if[0=count raze tv c; :@[tv;c;:;.qtorq.replay.nulls[y;count tv]]]]];
            bad:$[(cur c)=" "; not (y in "C ") or y in .Q.A; y in "C "; not (cur c) in "C "; not (cur c)=y];
            if[bad; '"uqf_schema: ",(string c)," is ",(string cur c)," but the marker says ",y];
            :tv];
        / @[;;:;] adds the column, keeps the others' attributes, and takes a symbol vector as data (a functional update would read it as names)
        @[tv;c;:;.qtorq.replay.nulls[y;count tv]]}[cur]/[tv;nm;ty]}

/ THE MARKER. A change writes a `(`uqf_schema; table; columns; types)` message into the table's log at the point it
/ happened, so a replay in order sees the old shape before it and the new one after. It is a call of a ROOT FUNCTION, not
/ an `upd` on a table, because every filter a replay applies sits in front of `upd`: tickerlogreplay's table list
/ (.replay.realupd) and a subscription's (.sub.replayupd) both drop a table they were not asked for. A message to
/ `uqf_schema` reaches no filter. A replayer that does not define it fails with a name error: loud, never skipped.
/ @param t the table
/ @param nm the added columns, symbols
/ @param ty each column's type as meta shows it (" " or "C" for a string column)
/ @return the table's column names after
/ @throws error when a column already there has another type
.qtorq.replay.inside:0b

.qtorq.replay.marker:{[t;nm;ty]
    if[(.z.w>0) and not .qtorq.replay.inside; '"uqf_schema: a table is widened only by a replay of the log or by the plant's own notice"];
    if[not (@[{type value x};t;0h]) in 98 99h; :()];
    t set .qtorq.replay.widen[value t;nm;ty];
    {[t;c;y] if[(y in .Q.A) and not y="C"; .qtorq.replay.kinds[`$(string t),".",string c]:y]}[t]'[(),nm;(),ty];
    cols value t}

/ THE WDB'S SAVED PIECES (#3677). The wdb writes today's rows to its save directory as splayed tables, one directory per partition (and starts
/ the day with an EMPTY splay of every table), and each save appends to them: a wider table upserted onto a splay of the old shape fails
/ 'mismatch. When the table gains a column, every piece of it saved so far gets the column too, typed nulls, written the way the wdb writes
/ one (a symbol enumerated against the HDB's sym file). Runs inside the notice, which runs between two saves of this single-threaded process,
/ so no save sees half of it. A layout other than the default (partbyenum, partbyfirstchar) is not patched: the notice fails, the plant
/ sends this wdb the old shape, and it carries on as it was.
/ @param t the table
/ @param nm the added columns
/ @param ty their type letters
/ @return the number of splays patched
/ @throws error for a saved layout it cannot patch
.qtorq.replay.widen_saved:{[t;nm;ty]
    sd:@[value;`.wdb.savedir;`];
    if[null sd; :0];
    parts:key sd;
    if[not 11h=type parts; :0];
    pieces:{[sd;t;p] d:` sv sd,p,t; $[11h=type key d; d; ()]}[sd;t] each parts;
    pieces:pieces where not ()~/:pieces;
    if[not count pieces; :0];
    if[not `default=@[value;`.wdb.writedownmode;`default];
        '"uqf_schema: the wdb saves ",(string t)," as ",(string @[value;`.wdb.writedownmode;`default])," pieces, which are not patched - restart the stack instead"];
    hdb:@[value;`.wdb.hdbdir;`:hdb];
    `.qtorq.replay.undo set ();
    r:.[{[hdb;nm;ty;pieces] .qtorq.replay.patch[hdb;nm;ty] each pieces; 1b};(hdb;nm;ty;pieces);{[e] e}];
    / a piece that could not be patched leaves none half-patched: what this call wrote is taken back, and the notice fails
    if[10h=type r;
        {[u] {@[hdel;x;{[e] ::}]} each raze {[f] f,`$(string f),/:("#";"##")} each u 1; (` sv (u 0),`.d) set u 2} each .qtorq.replay.undo;
        'r];
    count pieces}

/ One saved piece of the table gets the new columns: typed nulls, written the way the wdb writes a column. What it writes is remembered in
/ `.qtorq.replay.undo` (piece; new column files; the piece's old .d).
/ @private
.qtorq.replay.patch:{[hdb;nm;ty;d]
    have:@[get;` sv d,`.d;`symbol$()];
    n:count get ` sv d,first have;
    todo:nm except have;
    `.qtorq.replay.undo set .qtorq.replay.undo,enlist (d;{[d;c] ` sv d,c}[d] each todo;have);
    {[hdb;d;n;c;y]
        / the sym file is the HDB's, shared with its other writers: enumerate under the same mutex their .Q.en holds (uqs_hdb_fence.q) - but wait only
        / seconds for it, not the fence's hours: a notice that cannot get it fails, and the plant sends this wdb the old shape
        en:{[hdb;n] (.Q.en[hdb;([] x:n#`)]) `x};
        v:$[y="s";
            $[(`sym_locked_within in key `.qetl.io) and `root in key `.qtorq.fence;
                .qetl.io.sym_locked_within[.qtorq.fence.root[];0D00:00:05;en;(hdb;n)];
                en[hdb;n]];
            .qtorq.replay.nulls[y;n]];
        (` sv d,c) set v;
        (` sv d,`.d) set (get ` sv d,`.d),c}[hdb;d;n]'[todo;ty where not nm in have]}

/ Is the caller of this message a tickerplant this process is subscribed to? Where the process keeps no TorQ subscription table (a test's own
/ subscriber), every handle is taken for one.
/ @private
.qtorq.replay.from_plant:{[]
    if[not `SUBSCRIPTIONS in key `.sub; :1b];
    .z.w in exec w from .sub.SUBSCRIPTIONS where active, proctype in `segmentedtickerplant`segmentedchainedtickerplant`tickerplant`chainedtickerplant}

/ A warning line: TorQ's log where there is one, else stdout.
/ @param m the text
/ @private
.qtorq.replay.warn:{[m] @[{.lg.w[`uqf_schema;x]};m;{[m;e] -1 m," (",e,")"}[m]]; ::}

/ A table widened here: in a wdb the pieces it already saved first (if that fails nothing in memory has changed), then the table in memory.
/ @param t the table
/ @param nm the added columns
/ @param ty their types
/ @return the table's columns
/ @private
.qtorq.replay.widen_both:{[t;nm;ty]
    if[`wdb=@[value;`.proc.proctype;`]; .qtorq.replay.widen_saved[t;nm;ty]];
    .qtorq.replay.marker[t;nm;ty]}

/ The notice as a subscriber takes it: apply the marker and, when a plant sent it (a handle, not a replay), answer the plant on that handle - ok, or
/ failed with the error - so the plant never waits on a subscriber and knows which handles to send the old shape.
/ @param t the table
/ @param nm the added columns
/ @param ty their types
/ @return the table's columns
.qtorq.replay.notice:{[t;nm;ty]
    / sent by a process, it must be the plant this one subscribed to: a stranger's handle cannot widen a table (or patch a wdb's disk). (A login that
    / can evaluate strings can set the inside flag as well: the gate stops a call of these functions, not a caller who may run any q.)
    if[(.z.w>0) and not .qtorq.replay.from_plant[]; '"uqf_schema: a notice comes only from the tickerplant this process subscribed to"];
    .qtorq.replay.inside:1b;
    / a wdb widens what it has already saved to disk FIRST: if that cannot be done (and is taken back) nothing in memory has changed, the notice fails, and
    / the plant sends this wdb the old shape. Then the table in memory.
    r:@[{(1b;.qtorq.replay.widen_both . x)};(t;nm;ty);{(0b;x)}];
    .qtorq.replay.inside:0b;
    if[.z.w>0;
        .[{[w;x;y;z] neg[w](`.qtorq.schema.ack;x;@[value;`.proc.procname;`unknown];y;z)};(.z.w;t;$[r 0;`ok;`failed];$[r 0;"";r 1]);::]];
    $[r 0; r 1; 'r 1]}

/ Only where the change is on, or a replay of a log may hold a marker (tickerlogreplay): elsewhere the no-op default.q defines is all a process needs.
if[(enlist"1")~getenv`UQF_EXPERIMENTAL_LIVE_SCHEMA; uqf_schema:.qtorq.replay.notice]

/ A message brought to the table's width. A SHORT one is padded (pad). A WIDER live batch - a table, so its columns have names - from
/ a plant that changed the table before this process heard of it (a notice missed, a reconnect) widens the table first, when the
/ batch's first columns are the table's columns: the extra columns' types are read off the batch, never guessed. Anything else
/ (a wider list of unnamed columns, other first columns) is left to fail as it always did.
/ @param t the table
/ @param x a table (a live batch) or a list of columns (a logged message)
/ @return x, ready for insert
.qtorq.replay.fit:{[t;x]
    nm:cols value t;
    if[98h=type x;
        if[(count nm)<count cols x;
            / the table's columns in any order: a keyed table lists its keys first, the batch has them as the plant declares them
            if[(asc nm)~asc (count nm)#cols x;
                / widening from a batch is this process's own doing, not a caller's
                .qtorq.replay.inside:1b;
                r:@[{.qtorq.replay.widen_both . x};(t;(count nm)_cols x;(count nm)_exec t from meta x);{x}];
                .qtorq.replay.inside:0b;
                if[10h=type r;
                    .qtorq.replay.warn["uqf_schema: a wider batch for ",(string t)," was dropped: ",r," (its rows stay in the plant's log)"];
                    'r]]];
        :x];
    .qtorq.replay.pad[t;x]}

/ An upd that fits the message to the table before it applies.
/ @param f the upd it wraps, a function of (table; rows)
/ @param t the table
/ @param x the rows as logged or published
/ @return what f returns
.qtorq.replay.wrap:{[f;t;x] f[t;$[t in tables[];.qtorq.replay.fit[t;x];x]]}

/ TorQ's replay filter for a subscriber of some syms (.sub.replayupd) turns a logged message into a table by the table's CURRENT columns BEFORE it reaches the
/ wrapped upd, so a message logged before a change is one column short there and the flip throws. This puts the pad in front of it. Done where the
/ subscription is made (a subscribing process has loaded .sub by then; a file loaded before it has not).
/ @param g the original .sub.replayupd
/ @param f the upd it wraps
/ @param tabs the subscribed tables
/ @param syms the subscribed syms
/ @param t the table
/ @param x the message
/ @private
.qtorq.replay.sub_replayupd:{[g;f;tabs;syms;t;x] g[f;tabs;syms;t;$[((t in tabs) or tabs~`) and t in tables[]; .qtorq.replay.pad[t;x]; x]]}

/ Put the pad in front of .sub.replayupd, once, in an rdb or wdb with the switch on.
/ @private
.qtorq.replay.hook_sub:{[]
    if[not (enlist"1")~getenv`UQF_EXPERIMENTAL_LIVE_SCHEMA; :(::)];
    if[not @[value;`.proc.proctype;`] in `rdb`wdb; :(::)];
    if[(`replayupd in key `.sub) and not `sub_hooked in key `.qtorq.replay;
        `.sub.replayupd set .qtorq.replay.sub_replayupd[.sub.replayupd];
        .qtorq.replay.sub_hooked:1b];
    ::}

/ Wire it into a process: only the three that replay a plant's log have anything to do.
/ @private
.qtorq.replay.install:{[]
    pt:@[value;`.proc.proctype;`];
    / rdb: the root `upd` rdbstandard.q set from .rdb.upd; wdb: .wdb.upd, which wdb.q reads as it loads to build its replay upd.
    / Loaded BEFORE their script, since a restarted rdb replays the log while rdb.q loads.
    / Only with the switch on: with it off a plant sends no marker and no wider row, and the wrap would cost every upd a check and turn a
    / refusal of a wrong-width row into silent padding.
    on:(enlist"1")~getenv`UQF_EXPERIMENTAL_LIVE_SCHEMA;
    if[on and pt=`rdb; `upd set .qtorq.replay.wrap[value `upd]];
    if[on and pt=`wdb; `.wdb.upd set .qtorq.replay.wrap[@[value;`.wdb.upd;{insert}]]];
    if[on and pt=`tickerlogreplay; `.replay.upd set .qtorq.replay.wrap[@[value;`.replay.upd;{{[t;x] insert[t;x]}}]]];
    }

.qtorq.replay.install[]
.qtorq.replay.hook_sub[]
