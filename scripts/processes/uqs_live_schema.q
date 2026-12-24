/ uqs_live_schema.q - the plant side of an experimental live schema change: add a column to a table the plant is already
/ publishing, with no restart. Loaded with uqs_replay_pad.q (it uses its typed nulls and its `uqf_schema` marker): AFTER the
/ tickerplant's and the chained tickerplant's script, and BEFORE rdb.q and wdb.q, where it only announces the process as one that takes a
/ notice (see stack/schema_load.py).
/ .
/ OFF BY DEFAULT. Everything that CHANGES anything - `.qtorq.schema.add_column`, `apply`, the padding and stripping of what is published, the
/ chained plant's notice handler - is in uqs_live_schema_apply.q, which this file loads only when UQF_EXPERIMENTAL_LIVE_SCHEMA=1 was in the
/ plant's environment when it started: with the switch off none of it exists to be called. What stays is read-only (check, survey, status).
/ .
/ ONE CALL, ONE AT A TIME. q is single-threaded, so everything in `.qtorq.schema.apply` runs between two messages: no row is
/ published half in the old shape and half in the new. In order (the apply file): flush what the table holds to its subscribers (old shape, so
/ every subscriber has it before the notice); write the in-band marker into the log that holds the table; widen the table and
/ the plant's copies of its schema; send the notice to each subscriber that said it takes one; record the change. A subscriber
/ that did not say so is a PLAIN one, and is sent the old shape for as long as it lives (strip_pub, in the apply file).
/ .
/ WHAT A CHANGE REFUSES: a table with row numbers or declared conditions (their columns are always LAST, so nothing can be appended), a keyed table, a table a capable subscriber holds keyed by a column that is not among the table's first (keyed_refusal), a table that is not published, the Kafka envelope (a change would stall every topic),
/ a subscriber that filters the table, a column that is already there with another type, columns not in the order plant_tables.q
/ declares them (when the caller says what it declares), and a caller that is not the control path.

.qtorq.schema.on:(enlist"1")~getenv`UQF_EXPERIMENTAL_LIVE_SCHEMA

/ The handles of subscribers that said they take a schema notice (see announce), and the name each gave; pruned against the open handles on use.
.qtorq.schema.caps:`int$()
.qtorq.schema.names:(`int$())!`symbol$()

/ Subscriber side: tell a plant, on the handle it subscribed through, that this process applies `uqf_schema`. Only when the switch is on:
/ a plant without the feature (an attached stack's) has no function to call and would log an error for each subscription.
/ @param proc the plant's row as .sub.subscribe takes it (its `w` is the handle)
/ @return null
/ @private
.qtorq.schema.announce:{[proc]
    if[not .qtorq.schema.on; :(::)];
    @[{neg[x](`.qtorq.schema.register;@[value;`.proc.procname;`unknown])};proc`w;{[e] ::}];
    / the tables this process holds keyed, so the plant can refuse before it changes anything (keyed_refusal): sent right behind the registration, in order
    @[{neg[x](`.qtorq.schema.register_keyed;.qtorq.replay.keyed_tables[])};proc`w;{[e] ::}]; ::}

/ Plant side: the calling handle takes schema notices, and is called `nm`.
.qtorq.schema.register:{[nm] .qtorq.schema.caps:distinct .qtorq.schema.caps,.z.w; .qtorq.schema.names[.z.w]:$[-11h=type nm;nm;`unknown]; ::}

/ The tables each capable handle holds keyed, and their key columns (handle -> table -> keys): what a subscriber said when it subscribed. A table it keys
/ AFTER that is not known here; its own upsert fails loudly, as it always did.
.qtorq.schema.keyed:(`int$())!()

/ Plant side: the calling handle holds these tables keyed, by these columns (.qtorq.replay.keyed_tables).
.qtorq.schema.register_keyed:{[kd] .qtorq.schema.keyed[.z.w]:kd; ::}

/ A subscribe that announces itself FIRST, so a process that subscribes through TorQ's .sub.subscribe (rdb, wdb, the chained plant) is
/ registered on the handle before its subscription: TorQ's subscribe registers at the plant, replays the log (it can take minutes), and only
/ then returns, and rows published meanwhile must reach it in the shape it will have (an async register, then the sync subscribe, are read
/ in order). Only with the switch on.
.qtorq.schema.announcing_subscribe:{[a;b;c;d;p] .qtorq.schema.announce p; .qtorq.replay.hook_sub[]; .qtorq.schema.plain_subscribe[a;b;c;d;p]}
if[.qtorq.schema.on and (`subscribe in key `.sub) and not `plain_subscribe in key `.qtorq.schema;
    .qtorq.schema.plain_subscribe:.sub.subscribe;
    .sub.subscribe:.qtorq.schema.announcing_subscribe];

.qtorq.schema.proctype:@[value;`.proc.proctype;`]

/ --- the plant (read-only) ----------------------------------------------------------------------------

/ What the plant must not change live.
.qtorq.schema.refused_tables:`kafka_message`kafka_dead_letter

/ The stp1 logging modes a change has been tested in (tests/q/test_live_schema_interrupt.q): the marker lands in the log the table's rows go
/ to and a replay of the day reads it back in order. Any other mode is refused. (A chained plant's own logging, create or parent or none, is
/ tested too, and needs no check: the change is applied there by the notice.)
.qtorq.schema.tested_modes:`tabperiod`tabular`singular`periodic`custom

/ The change counter per table, the columns the table had before the day's first change, and the widths (without `time`) of
/ the messages an old publisher may still send. All empty until a change.
.qtorq.schema.version:(`symbol$())!`long$()
.qtorq.schema.base:(`symbol$())!()
.qtorq.schema.widths:(`symbol$())!()
.qtorq.schema.padded:(`symbol$())!`long$()
.qtorq.schema.changes:([] ts:`timestamp$(); table:`symbol$(); columns:(); types:(); version:`long$(); logged:`boolean$(); outcome:())
.qtorq.schema.busy:0b

/ The handles that did NOT take a change, and the columns each still holds (handle, table): a plain subscriber, or one whose notice failed. A publish
/ sends these handles only those columns - never wrong columns - for as long as the handle lives, whatever the day does. A handle with no row here has
/ the table as the plant has it (it subscribed after the change, or took the notice). `lastold` is the columns the latest change started from.
.qtorq.schema.narrow:([handle:`int$(); table:`symbol$()] held:())
.qtorq.schema.lastold:(`symbol$())!()

/ Set only while the plant's own change code runs: the functions that change anything refuse a remote caller outside it.
.qtorq.schema.inside:0b
.qtorq.schema.gate:{[] if[(.z.w>0) and not .qtorq.schema.inside; '"qtorq.schema: this changes the plant: only through add_column, a notice, or the day roll"]}
/ The plant's own publish and upd, kept while the padding and stripping are installed (uqs_live_schema_apply.q).
.qtorq.schema.orig:()!()

/ One row per notice sent to a subscriber: sent, then acked or failed by the subscriber's own answer (.qtorq.schema.ack). A notice that
/ was not answered stays `sent`. Publishers whose last batch to a changed table was old-shape are in `stale`: handle, table, user, when, rows.
.qtorq.schema.notices:([] ts:`timestamp$(); table:`symbol$(); version:`long$(); handle:`int$(); who:`symbol$(); state:`symbol$(); detail:(); old:())
.qtorq.schema.stale:([handle:`int$(); table:`symbol$()] user:`symbol$(); ts:`timestamp$(); rows:`long$())

/ A subscriber's answer to a notice: it applied it (`ok) or could not (`failed, with why). A handle that failed is no longer capable: it gets
/ the old shape of the table from then on, not rows it cannot take.
/ @param t the table
/ @param who the subscriber's name
/ @param state `ok or `failed
/ @param detail the error text
.qtorq.schema.ack:{[t;who;state;detail]
    h:.z.w;
    n:.qtorq.schema.notices;
    / notices on one handle are processed in the order they were sent, so an answer is for the OLDEST one still unanswered: with two changes before
    / the first answer, each failure falls back to the columns its own change started from
    i:first exec i from n where table=t,handle=h,state=`sent;
    if[null i; :(::)];
    st:n`state; st[i]:`acked`failed state=`failed; @[`.qtorq.schema.notices;`state;:;st];
    dt:n`detail; dt[i]:detail; @[`.qtorq.schema.notices;`detail;:;dt];
    wh:n`who; wh[i]:who; @[`.qtorq.schema.notices;`who;:;wh];
    if[state=`failed;
        .qtorq.schema.caps:.qtorq.schema.caps except h;
        / it still holds the table as it was: the plant sends it that, not rows it cannot take
        if[not (h;t) in key .qtorq.schema.narrow; `.qtorq.schema.narrow upsert (h;t;(n`old) i)]];
    ::}

/ A closed handle is no longer capable, holds no narrow shape, and answers no notice (a publisher it was stays in `stale`: that is the operator's record): handle numbers are reused, and the next connection on this
/ number must not be taken for the one that is gone (its ack would answer the dead one's notice, and its failure fall back to the dead one's columns).
if[.qtorq.schema.on and `closesub in key `.stpps;
    .stpps.closesub:{[f;h]
        .qtorq.schema.caps:.qtorq.schema.caps except h;
        .qtorq.schema.names:.qtorq.schema.names _ h;
        .qtorq.schema.keyed:.qtorq.schema.keyed _ h;
        .qtorq.schema.narrow:select from .qtorq.schema.narrow where not handle=h;
        n:.qtorq.schema.notices;
        st:n`state; st[where ((n`handle)=h) and st=`sent]:`closed;
        @[`.qtorq.schema.notices;`state;:;st];
        f h}[.stpps.closesub]];

/ The logins that may change a schema from outside, from UQF_LIVE_SCHEMA_USERS (comma separated): exactly those named - never the blank login, and no implicit
/ admin - or admin alone when nothing is named.
/ @param txt the variable's text
/ @return the logins, symbols
/ @eg .qtorq.schema.allowed_from "ops,sre"  / `ops`sre
.qtorq.schema.allowed_from:{[txt]
    names:{x where 0<count each x} trim each "," vs (),txt;
    $[count names; distinct `$names; enlist `admin]}

/ The tables plant_tables.q gives row-number or pointer columns (always last): where this process has loaded the declarations.
/ @private
.qtorq.schema.declared_last:{[]
    if[not all `row_ids`conditions in key `.qetl.plant; '"plant_tables.q is not loaded in this plant, so the tables whose row numbers must stay last are not known"];
    distinct (key .qetl.plant.row_ids),exec distinct table from .qetl.plant.conditions}

/ The name of a subscriber's handle for a report.
/ @private
.qtorq.schema.who:{[h] $[h in key .qtorq.schema.names; .qtorq.schema.names h; `unknown]}

/ A seam for the interruption tests: called at each step of a change - before_marker, after_marker, after_widen, and after_notice (with the
/ subscriber's handle) - and does nothing. A test replaces it to kill a process at exactly that step.
/ @param pt the step
/ @param x the subscriber's handle at after_notice, else 0
/ @private
.qtorq.schema.hook:{[pt;x] ::}

/ Why a capable subscriber of a table cannot take a column added to it: it holds the table KEYED by a column that is not among the table's first, in
/ the plant's order. A keyed table lists its keys first, so its columns no longer line up with the rows and the logged messages the plant sends (a
/ replay pads a short message by position), the table never widens and its upsert fails. The plant cannot see a subscriber's tables: it knows only
/ what a subscriber said when it subscribed (register_keyed), so this is the earliest the plant can refuse. Keys that ARE the table's first columns, in
/ order, widen as value columns (a snapshot).
/ @param t the table
/ @param live the plant's columns of t, in its order
/ @return the refusal as text naming the table, the subscriber and the key column, or ""
/ @private
.qtorq.schema.keyed_refusal:{[t;live]
    hs:((distinct $[t in key .stpps.subrequestall; .stpps.subrequestall t; `int$()]) inter .qtorq.schema.caps) inter key .qtorq.schema.keyed;
    ks:{[t;h] kd:.qtorq.schema.keyed h; $[t in key kd; kd t; `symbol$()]}[t] each hs;
    bad:where {[live;k] (0<count k) and not k~(count k)#live}[live] each ks;
    if[0=count bad; :""];
    k:ks first bad; col:first k where not k=(count k)#live;
    "qtorq.schema: ",string[.qtorq.schema.who hs first bad]," holds ",string[t]," keyed by ",(", " sv string k),", and ",string[col]," is not among its first columns in the plant's order (",(", " sv string (count k)#live),"): a keyed table lists its keys first, so it cannot be widened live - restart the stack instead"}

/ Why a change would be refused, or "" when it would go through: everything the plant can know, read-only. `uqs table apply`
/ asks this for its preview, and add_column asks it again before it changes anything.
/ @param t the table
/ @param nm the added columns, symbols
/ @param ty their types (meta letters)
/ @param declared the columns plant_tables.q now declares for t, in order, or () when the caller cannot say
/ @return the refusal as text, or ""
.qtorq.schema.check:{[t;nm;ty;declared]
    nm:(),nm; ty:(),ty;
    if[not (count nm)=count ty; :"qtorq.schema: ",string[count nm]," columns but ",string[count ty]," types"];
    if[not t in .stpps.t; :"qtorq.schema: ",string[t]," is not a table this plant publishes"];
    mode:@[value;`.stplg.multilog;`];
    if[(.qtorq.schema.proctype=`segmentedtickerplant) and not mode in .qtorq.schema.tested_modes;
        :"qtorq.schema: the plant logs in mode ",(string mode)," which a live change has not been tested in - restart the stack instead"];
    if[t in .qtorq.schema.refused_tables; :"qtorq.schema: ",string[t]," is refused: changing it would stall every feed that shares it - restart the stack instead"];
    bm:@[value;`.stplg.batchmode;`];
    if[not bm in `defaultbatch`immediate; :"qtorq.schema: the plant batches in mode ",(string bm)," (memorybatch publishes rows it has not logged yet) - restart the stack instead"];
    dl:@[{(1b;.qtorq.schema.declared_last[])};::;{(0b;x)}];
    if[not first dl; :"qtorq.schema: ",last dl," - restart the stack instead"];
    if[t in last dl; :"qtorq.schema: ",string[t]," carries row-number or condition columns that must stay last - restart the stack instead"];
    if[99h=type value t; :"qtorq.schema: ",string[t]," is keyed (a key column cannot be added live, and TorQ's tickerplant does not hold a keyed table at all) - restart the stack instead"];
    if[count select from .stpps.subrequestfiltered where tbl=t; :"qtorq.schema: ",string[t]," has a subscriber that filters it - restart the stack instead"];
    live:cols value t;
    kr:.qtorq.schema.keyed_refusal[t;live];
    if[count kr; :kr];
    clash:.[{[t;nm;ty] .qtorq.replay.widen[0#value t;nm;ty]; ""};(t;nm;ty);{x}];
    if[count clash; :clash];
    if[count declared;
        want:live,nm where not nm in live;
        if[not want~(count want)#declared; :"qtorq.schema: plant_tables.q declares ",string[t]," as ",(", " sv string declared)," - columns must be appended at the end in that order (live: ",(", " sv string live),") - restart the stack instead"]];
    ""}

/ What the plant knows about one table, read-only: its live columns and types, who is subscribed and whether each takes a notice,
/ how many rows of it came in the old shape, and how long to the plant's next day roll. `uqs table apply` prints it.
/ @param t the table
/ @return a dictionary (columns, types, subscribers, stale - the publishers whose last batch to it was old-shape: handle, user, ts, rows - version, padded, roll_s)
.qtorq.schema.survey:{[t]
    hs:$[t in key .stpps.subrequestall; .stpps.subrequestall t; `int$()];
    live:hs where hs in key .z.W;
    tv:value t;
    nr:@[value;`.eodtime.nextroll;0Np];
    `columns`types`subscribers`stale`version`padded`roll_s!(cols tv;`$string each exec t from meta tv;
        ([] handle:live; who:.qtorq.schema.who each live; capable:live in .qtorq.schema.caps);
        0!select handle,user,ts,rows from .qtorq.schema.stale where table=t;
        0j^.qtorq.schema.version t; 0j^.qtorq.schema.padded t; $[null nr; 0Nj; `long$(nr-.z.p) div 1000000000])}

/ The live changes of the day, one row per table: when, which version, how many old-shape rows were padded. `uqs status` prints it.
/ @return a table (table, ts, version, columns, padded)
.qtorq.schema.status:{[]
    c:select last ts,last version,columns:last columns by table from .qtorq.schema.changes;
    c:update padded:0j^.qtorq.schema.padded table from 0!c;
    / the publishers whose last batch to the table was old-shape, as user@handle
    update publishers:{[t] (string each exec user from .qtorq.schema.stale where table=t),'"@",/:string each exec handle from .qtorq.schema.stale where table=t} each table from c}

/ The notice a subscriber is sent when the change reaches it: no apply file, no widening (see uqs_live_schema_apply.q).
/ A chained plant with the switch off refuses a notice rather than widen its tables without its publish schemas.
if[.qtorq.schema.proctype=`segmentedchainedtickerplant; `uqf_schema set {[t;nm;ty] '"uqf_schema: live schema changes are off on this plant"}];
/ The plant itself is no place for a notice: nothing sends one.
if[.qtorq.schema.proctype=`segmentedtickerplant; `uqf_schema set {[t;nm;ty] '"uqf_schema: the tickerplant changes only through .qtorq.schema.add_column"}];

/ The mutating half, only with the switch on and only in a plant.
if[.qtorq.schema.on and .qtorq.schema.proctype in `segmentedtickerplant`segmentedchainedtickerplant;
    system"l ",getenv[`UQF_SCRIPTS],"/processes/uqs_live_schema_apply.q"];
