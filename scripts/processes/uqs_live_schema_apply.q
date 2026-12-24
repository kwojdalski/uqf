/ uqs_live_schema_apply.q - the half of a live schema change that CHANGES things. Loaded by uqs_live_schema.q only when
/ UQF_EXPERIMENTAL_LIVE_SCHEMA=1 was in the environment of a tickerplant or chained tickerplant when it started: with the switch off none
/ of this exists, so nothing - IPC, CLI, MCP - can call it, and the publish path is not wrapped.
/ .
/ ONE CALL, ONE AT A TIME. q is single-threaded, so everything in `apply` runs between two messages: no row is published half in the old
/ shape and half in the new. In order: flush what the table holds to its subscribers (old shape, so every subscriber has it before the
/ notice); write the in-band marker into the log that holds the table (and count it, or a replay stops one message short); widen the table
/ and the plant's copies of its schema; send the notice, ASYNC and on the handle the data goes on, to each subscriber that said it takes
/ one; record the change. A subscriber answers its notice itself (.qtorq.schema.ack): the plant never waits on one, so a subscriber that is
/ hung cannot stop the plant, and an unanswered notice stays `sent. A subscriber that did not say it takes notices is PLAIN, and is sent
/ the old shape for as long as it lives (strip_pub).

/ Who may call from outside this process. UQF_LIVE_SCHEMA_USERS, when it is set, names them EXACTLY (no implicit admin): the logins every job and
/ TorQ's own connections use is admin, so with the variable unset the gate is only as strong as the admin password the whole stack shares. Never the blank login.
.qtorq.schema.allowed:.qtorq.schema.allowed_from getenv`UQF_LIVE_SCHEMA_USERS

/ Only the control path: this process itself, or a login in `allowed` that is not a subscriber.
/ @throws error for anyone else
/ @private
.qtorq.schema.authorize:{[]
    if[0=.z.w; :(::)];
    subs:distinct raze (value .stpps.subrequestall),.qtorq.schema.caps,exec handle from .stpps.subrequestfiltered;
    if[(.z.w in subs) or not .z.u in .qtorq.schema.allowed;
        '"qtorq.schema: ",string[.z.u]," may not change the schema - only the control login, never a subscriber"]}

/ The audit line: durable, one line per change, beside the plant's data.
/ @private
.qtorq.schema.audit:{[line]
    d:getenv`TORQDATA;
    f:hsym `$$[count d;d;"/tmp"],"/live_schema_audit.log";
    h:hopen f;
    h line,"\n";
    hclose h}

/ The null of one cell of a row published as atoms (a string column's is "", a nested column's an empty list of its type).
/ @private
.qtorq.schema.nullatom:{[y] $[y in "C "; ""; y in .Q.A; (lower y)$(); first y$()]}

/ An upd that pads a row short by exactly the columns added today: a publisher that loaded the old declaration (an external recorder, a
/ decoder not yet restarted) keeps publishing, and its rows get typed nulls for the new columns, counted per table, with the publisher
/ (handle and login) remembered in `stale`. Any other width reaches `f` as it came, so it is refused as it always was.
/ @param f the upd it wraps
/ @param t the table
/ @param x the message: a list of columns without `time`, a row of atoms, or a table
/ @return what f returns
/ @private
.qtorq.schema.pad_upd:{[f;t;x]
    if[(-11h=type t) and t in key .qtorq.schema.widths;
        tv:value t;
        case:$[98h=type x; 1; (0h=type x) and 0<count x; $[0>type first x; 2; 3]; 0];
        w:$[case=1; count cols x; case>1; count x; 0];
        if[(case>0) and w in .qtorq.schema.widths t;
            n:$[case=1; count x; case=2; 1; count first x];
            miss:(1+w)_cols tv;
            x:$[case=1; .qtorq.replay.widen[x;miss;.qtorq.replay.letters[t;tv;miss]];
                case=2; x,.qtorq.schema.nullatom each .qtorq.replay.letters[t;tv;miss];
                x,.qtorq.replay.nulls[;n] each .qtorq.replay.letters[t;tv;miss]];
            .qtorq.schema.padded[t]:(0j^.qtorq.schema.padded t)+n;
            `.qtorq.schema.stale upsert (.z.w;t;.z.u;.z.p;n)]];
    f[t;x]}

/ Publish to the handles that did not take the change what THEY hold: for a table changed today, a handle in `narrow` (a plain subscriber, or one whose
/ notice failed) is sent the columns it has, never wrong columns and never an error in a process that cannot take them; every other handle gets the rows as
/ they are, through the publish this wraps (so filtered subscribers get them once). The narrow groups are sent directly, never through the wrapped publish,
/ and a handle that subscribed AFTER the change has no row in `narrow`: it was given the wider schema and gets wider rows. It outlives the day roll.
/ @param f the publish it wraps
/ @param t the table
/ @param x the rows, a table
/ @private
.qtorq.schema.strip_pub:{[f;t;x]
    if[not count .qtorq.schema.narrow; :f[t;x]];
    everyone:.stpps.subrequestall t;
    held:{[t;h] $[(h;t) in key .qtorq.schema.narrow; (.qtorq.schema.narrow (h;t))`held; `symbol$()]}[t] each everyone;
    isn:(0<count each held) and not held~\:cols x;
    if[not any isn; :f[t;x]];
    bc:@[{.proc.capabilities`broadcast};::;1b];
    if[count x;
        / one send per distinct set of columns held
        {[t;x;bc;ev;held;isn;c]
            hs:ev where isn and held~\:c;
            msg:(`upd;t;c#x);
            $[bc; -25!(hs;msg); neg[hs]@\:msg]}[t;x;bc;everyone;held;isn] each distinct held where isn];
    .stpps.subrequestall[t]:everyone where not isn;
    r:.[f;(t;x);{[e] e}];
    .stpps.subrequestall[t]:everyone;
    if[10h=type r; 'r];}

/ Put the padding and the stripping in front of the plant's publish and upd: the first change installs them, so a plant that never changes pays nothing.
/ The publish wrapper stays for the life of the process (it costs one count while `narrow` is empty): a handle that did not take a change keeps getting
/ its own columns after the day rolls. The upd wrappers and the day-roll hook are removed by `reset`; the originals are kept for it.
/ @private
.qtorq.schema.wrap_upd:{[]
    .qtorq.schema.gate[];
    if[not `strip_on in key `.qtorq.schema;
        `.stpps.pub set .qtorq.schema.strip_pub[.stpps.pub];
        `.u.pub set .stpps.pub;
        `.ps.publish set .stpps.pub;
        / a handle that subscribes again (a plain one calling .u.sub on its open connection) is given the table as it is now: the shape it held
        / before no longer applies to it, or it would get the new schema and stripped rows for as long as it lives
        `.stpps.suball set {[f;t] .qtorq.schema.narrow:select from .qtorq.schema.narrow where not (handle=.z.w) and table=t; f t}[.stpps.suball];
        .qtorq.schema.strip_on:1b];
    if[count .qtorq.schema.orig; :(::)];
    .qtorq.schema.orig:`upd`stpupd`endofday!(.u.upd;@[value;`.stp.upd;::];@[value;`.stplg.endofday;::]);
    `.u.upd set .qtorq.schema.pad_upd[.u.upd];
    if[`upd in key `.stp; `.stp.upd set .qtorq.schema.pad_upd[.stp.upd]];
    / the plant's day roll: TorQ's end of day FIRST - its last flush and the rows it sends still go out in the shape each handle holds - then the
    / change record is forgotten (the next day starts from plant_tables.q again)
    `.stplg.endofday set {[f;a;b]
        / the record is forgotten whether or not TorQ's end of day threw
        r:.[f;(a;b);{(`err;x)}];
        .qtorq.schema.inside:1b; @[.qtorq.schema.reset;::;{[e] ::}]; .qtorq.schema.inside:0b;
        if[(2=count r) and `err~first r; 'last r];
        r}[.stplg.endofday]}

/ The day is over: forget today's changes and unwrap the upd. The tables stay as they are (the plant does not restart at the end of day, and its tables are
/ what plant_tables.q now declares); old-shape publishers are refused again, as the docs say; handles that did not take a change keep their columns.
/ @private
.qtorq.schema.reset:{[]
    .qtorq.schema.gate[];
    if[not count .qtorq.schema.orig; :(::)];
    o:.qtorq.schema.orig;
    `.u.upd set o`upd;
    if[`upd in key `.stp; `.stp.upd set o`stpupd];
    `.stplg.endofday set o`endofday;
    `.qtorq.schema.version set (`symbol$())!`long$();
    `.qtorq.schema.base set (`symbol$())!();
    `.qtorq.schema.widths set (`symbol$())!();
    `.qtorq.schema.padded set (`symbol$())!`long$();
    `.qtorq.schema.orig set ()!();
    `.qtorq.schema.changes set 0#.qtorq.schema.changes;
    `.qtorq.schema.stale set 0#.qtorq.schema.stale;
    `.qtorq.schema.notices set 0#.qtorq.schema.notices}

/ Widen the plant's own table and its copies of the schema, install the wrappers, and record the change (columns before, widths an old publisher may
/ still send, version).
/ @private
.qtorq.schema.widen_plant:{[t;nm;ty;old]
    .qtorq.replay.inside:1b;
    .qtorq.replay.marker[t;nm;ty];
    .qtorq.replay.inside:0b;
    `.stpps.schemas set @[.stpps.schemas;t;.qtorq.replay.widen[;nm;ty]];
    `.stpps.schemasnoattributes set @[.stpps.schemasnoattributes;t;.qtorq.replay.widen[;nm;ty]];
    `.stpps.tabcols set @[.stpps.tabcols;t;:;cols value t];
    .qtorq.schema.hook[`after_widen;0];
    .qtorq.schema.wrap_upd[];
    if[not t in key .qtorq.schema.base; .qtorq.schema.base[t]:old];
    .qtorq.schema.widths[t]:distinct .qtorq.schema.widths[t],-1+count old;
    .qtorq.schema.version[t]:1+0j^.qtorq.schema.version t;
    ::}

/ Tell the subscribers of `t`: the handles that take notices are sent the notice (async, on the handle the data goes on, ordered before the first wider
/ row, never a wait on a subscriber); the ones that do not keep the columns they have, in `narrow`, whatever later changes or day rolls do.
/ @return one row per subscriber: handle, who, capable, outcome
/ @private
.qtorq.schema.notify:{[t;nm;ty;old]
    hs:distinct .stpps.subrequestall t;
    live:hs where hs in key .z.W;
    cap:live in .qtorq.schema.caps;
    / a handle that does not take the change keeps the columns it has (a second change leaves a first one's alone)
    {[t;old;h] if[not (h;t) in key .qtorq.schema.narrow; `.qtorq.schema.narrow upsert (h;t;old)]}[t;old] each live where not cap;
    {[t;nm;ty;h] neg[h](`uqf_schema;t;nm;ty); .qtorq.schema.hook[`after_notice;h]}[t;nm;ty] each live where cap;
    `.qtorq.schema.notices upsert ([] ts:(count live)#.z.p; table:(count live)#t; version:(count live)#.qtorq.schema.version t; handle:live;
        who:.qtorq.schema.who each live; state:?[cap;`sent;`plain]; detail:{$[x;"";"old shape kept"]} each cap; old:(count live)#enlist old);
    rep:([] handle:live; who:.qtorq.schema.who each live; capable:cap; outcome:{$[x;"sent";"plain: old shape kept"]} each cap);
    rep}

/ What pubclear published for `t`, counted as the next timer would (defaultbatch: a replay reads the first `msgcount` messages of a live log). This table's
/ pending count only: the other tables' stay for the timer, or their subscribers would see them twice.
/ @private
.qtorq.schema.flush_counts:{[t]
    if[not `defaultbatch=@[value;`.stplg.batchmode;`]; :(::)];
    @[`.stplg.msgcount;t;+;$[t in key .stplg.tmpmsgcount; .stplg.tmpmsgcount t; 0]];
    @[`.stplg.rowcount;t;+;$[t in key .stplg.tmprowcount; .stplg.tmprowcount t; 0]];
    `.stplg.tmpmsgcount set (enlist t) _ .stplg.tmpmsgcount;
    `.stplg.tmprowcount set (enlist t) _ .stplg.tmprowcount}

/ Apply a change to this process: flush, mark the log, widen, notify, record. Shared by the plant's add_column and the chained plant's notice
/ handler (uqf_schema). No authorization here: callers do that.
/ @param t the table
/ @param nm the added columns
/ @param ty their types (meta letters)
/ @return a table, one row per subscriber: handle, who, takes the notice, outcome; empty when the change was already live
.qtorq.schema.apply:{[t;nm;ty]
    .qtorq.schema.gate[];
    .qtorq.replay.widen[0#value t;nm;ty];     / a column already there with another type throws here, before anything moves
    / a capable subscriber holding the table keyed by a column that is not first cannot take it (the chained plant's notice reaches here too, and fails the notice)
    if[count kr:.qtorq.schema.keyed_refusal[t;cols value t]; 'kr];
    cur:exec c!t from meta t;
    fresh:where not nm in key cur;
    if[not count fresh; :([] handle:`int$(); who:`symbol$(); capable:`boolean$(); outcome:())];
    nm:nm fresh; ty:ty fresh;
    old:cols value t;
    .qtorq.schema.hook[`before_marker;0];
    .stpps.pubclear[enlist t];
    .qtorq.schema.flush_counts t;
    lh:@[value;`loghandles;()!()]; h:$[t in key lh; lh t; 0Ni];
    logged:(-6h=type h) and not null h;
    if[logged;
        h enlist (`uqf_schema;t;nm;ty);
        / the marker is one of the log's messages: counted like a row's
        @[`.stplg.msgcount;t;+;1]];
    .qtorq.schema.hook[`after_marker;0];
    .qtorq.schema.widen_plant[t;nm;ty;old];
    rep:.qtorq.schema.notify[t;nm;ty;old];
    `.qtorq.schema.changes upsert ([] ts:enlist .z.p; table:enlist t; columns:enlist nm; types:enlist ty; version:enlist .qtorq.schema.version t; logged:enlist logged; outcome:enlist rep);
    / a log line that cannot be written must not undo or fail a change that is made
    @[.qtorq.schema.audit;(string .z.p)," ",(string t)," +",(","sv string nm)," ",ty," v",(string .qtorq.schema.version t)," by ",(string .z.u),$[logged;" marked";" unmarked"];{[e] ::}];
    rep}

/ The entry points. They are defined here, in the apply file, so with the switch off they do not exist.
/ .qtorq.schema.add_column_declared[t;nm;ty;declared;window_s] refuses (before anything moves) a change the plant knows it must not make, one
/ made after a deadline (a timestamp) or inside `window_s` seconds of the plant's day roll (a long; 0 = no window), and a caller that is not the control path.
.qtorq.schema.add_column_declared:{[t;nm;ty;declared;window_s]
    .qtorq.schema.authorize[];
    nm:(),nm; ty:(),ty;
    why:.qtorq.schema.check[t;nm;ty;declared];
    if[count why; 'why];
    / the 5th argument is a DEADLINE (a UTC timestamp, null for none): the plant refuses a change called after it - the caller's own check of the
    / day roll may be minutes old by then - or a WINDOW (seconds before the plant's day roll within which it refuses)
    if[-12h=type window_s;
        if[(not null window_s) and .z.p>window_s; '"qtorq.schema: the deadline for this change has passed - nothing was changed"];
        window_s:0];
    nr:@[value;`.eodtime.nextroll;0Np];
    / the day roll is DUE but has not run yet (it runs at the next publish or timer): a change now would be wiped by it or split across it, so the
    / plant refuses, whatever the window - atomically, in the one message that sees both the clock and the table
    if[(not null nr) and nr<.z.p; '"qtorq.schema: the plant's day roll is due - nothing was changed; try again after it"];
    if[(window_s>0) and not null nr;
        if[window_s>(`long$(nr-.z.p)) div 1000000000; '"qtorq.schema: the plant's day rolls in under ",(string window_s),"s - restart the stack instead"]];
    if[.qtorq.schema.busy; '"qtorq.schema: another change is running"];
    .qtorq.schema.busy:1b;
    .qtorq.schema.inside:1b;
    r:@[{(1b;.qtorq.schema.apply . x)};(t;nm;ty);{(0b;x)}];
    .qtorq.schema.inside:0b; .qtorq.replay.inside:0b;
    .qtorq.schema.busy:0b;
    if[not first r; 'last r];
    last r}

/ Add columns at the END of a published, unkeyed table, with no restart: .qtorq.schema.add_column[`quote;enlist `venue;"s"] returns a table,
/ one row per subscriber (handle, who, capable, outcome: "sent" - the answers arrive in .qtorq.schema.notices - or plain); throws when refused.
.qtorq.schema.add_column:{[t;nm;ty] .qtorq.schema.add_column_declared[t;nm;ty;();0]}

/ A chained plant takes the notice only from the plant above it (the handle it subscribed through), and answers it.
if[.qtorq.schema.proctype=`segmentedchainedtickerplant;
    `uqf_schema set {[t;nm;ty]
        if[not .z.w=@[value;`.sctp.tph;0N]; '"uqf_schema: only the plant this one subscribes to may change its tables"];
        .qtorq.schema.inside:1b; .qtorq.replay.inside:1b;
        r:@[{(1b;.qtorq.schema.apply . x)};(t;nm;ty);{(0b;x)}];
        .qtorq.schema.inside:0b; .qtorq.replay.inside:0b;
        .[{[w;x;y;z] neg[w](`.qtorq.schema.ack;x;@[value;`.proc.procname;`unknown];y;z)};(.z.w;t;$[r 0;`ok;`failed];$[r 0;"";r 1]);::];
        if[not r 0; 'r 1];
        cols value t}]
