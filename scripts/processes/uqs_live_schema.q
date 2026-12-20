/ uqs_live_schema.q - the plant side of an experimental live schema change: add a column to a table the plant is already
/ publishing, with no restart. Loaded AFTER uqs_replay_pad.q (it uses its typed nulls and its `uqf_schema` marker) into the
/ tickerplant and the chained tickerplant, and into the processes that subscribe, which only announce themselves.
/ .
/ OFF BY DEFAULT. `.qtorq.schema.add_column` exists only when UQF_EXPERIMENTAL_LIVE_SCHEMA=1 was in the plant's environment when
/ it started: nothing - IPC, CLI, MCP - can call what is not defined.
/ .
/ ONE CALL, ONE AT A TIME. q is single-threaded, so everything in `.qtorq.schema.apply` runs between two messages: no row is
/ published half in the old shape and half in the new. In order: flush what the table holds to its subscribers (old shape, so
/ every subscriber has it before the notice); write the in-band marker into the log that holds the table; widen the table and
/ the plant's copies of its schema; send the notice to each subscriber that said it takes one; record the change. A subscriber
/ that did not say so is a PLAIN one, and is sent the old shape for as long as it lives (strip_pub, below).
/ .
/ WHAT A CHANGE REFUSES: a table with row numbers or declared conditions (their columns are always LAST, so nothing can be appended), a keyed table, a table that is not published, the Kafka envelope (a change would stall every topic),
/ a subscriber that filters the table, a column that is already there with another type, columns not in the order plant_tables.q
/ declares them (when the caller says what it declares), and a caller that is not the control path.

.qtorq.schema.on:(enlist"1")~getenv`UQF_EXPERIMENTAL_LIVE_SCHEMA

/ The handles of subscribers that said they take a schema notice (see announce); pruned against the open handles on use.
.qtorq.schema.caps:`int$()

/ Subscriber side: tell a plant, on the handle it subscribed through, that this process applies `uqf_schema`.
/ @param proc the plant's row as .sub.subscribe takes it (its `w` is the handle)
/ @return null
/ @private
.qtorq.schema.announce:{[proc] @[{neg[x](`.qtorq.schema.register;::)};proc`w;{[e] ::}]; ::}

/ Plant side: the calling handle takes schema notices.
.qtorq.schema.register:{[unused] .qtorq.schema.caps:distinct .qtorq.schema.caps,.z.w; ::}

/ A subscribe that announces itself afterwards, so a process that subscribes through TorQ's .sub.subscribe (rdb, wdb, the
/ chained plant) registers its capability on every (re)subscription, handle by handle.
if[(`subscribe in key `.sub) and not `plain_subscribe in key `.qtorq.schema;
    .qtorq.schema.plain_subscribe:.sub.subscribe;
    .sub.subscribe:{[a;b;c;d;p] r:.qtorq.schema.plain_subscribe[a;b;c;d;p]; .qtorq.schema.announce p; r}];

.qtorq.schema.proctype:@[value;`.proc.proctype;`]

/ --- the plant ----------------------------------------------------------------------------------------

/ What the plant must not change live.
.qtorq.schema.refused_tables:`kafka_message`kafka_dead_letter

/ Who may call from outside this process: the stack's control login. The environment can name more.
.qtorq.schema.allowed:(distinct `admin,`$"," vs getenv`UQF_LIVE_SCHEMA_USERS) except `

/ The change counter per table, the columns the table had before the day's first change, and the widths (without `time`) of
/ the messages an old publisher may still send. All empty until a change.
.qtorq.schema.version:(`symbol$())!`long$()
.qtorq.schema.base:(`symbol$())!()
.qtorq.schema.widths:(`symbol$())!()
.qtorq.schema.padded:(`symbol$())!`long$()
.qtorq.schema.changes:([] ts:`timestamp$(); table:`symbol$(); columns:(); types:(); version:`long$(); logged:`boolean$(); outcome:())
.qtorq.schema.busy:0b

/ The tables plant_tables.q gives row-number or pointer columns (always last): where this process has loaded the declarations.
/ @private
.qtorq.schema.declared_last:{[]
    r:@[{key .qetl.plant.row_ids};::;`symbol$()];
    c:@[{exec distinct table from .qetl.plant.conditions};::;`symbol$()];
    distinct r,c}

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

/ The name of a subscriber's handle for a report.
/ @private
.qtorq.schema.who:{[h] @[{exec first procname from .clients.clients where w=x};h;{`unknown}]}

/ An upd that pads a row short by exactly the columns added today: a publisher that loaded the old declaration (an external
/ recorder, a decoder not yet restarted) keeps publishing, and its rows get typed nulls for the new columns, counted per table. Any
/ other width reaches `f` as it came, so it is refused as it always was.
/ @param f the upd it wraps
/ @param t the table
/ @param x the message, a list of columns without `time`
/ @return what f returns
/ @private
.qtorq.schema.pad_upd:{[f;t;x]
    if[(-11h=type t) and t in key .qtorq.schema.widths;
        tv:value t;
        short:{[tv;x;w] (1+w)_cols tv}[tv;x];
        case:$[98h=type x; 1; (0h=type x) and 0<count x; $[0>type first x; 2; 3]; 0];
        w:$[case=1; count cols x; case>1; count x; 0];
        if[(case>0) and w in .qtorq.schema.widths t;
            n:$[case=1; count x; case=2; 1; count first x];
            miss:short w;
            x:$[case=1; .qtorq.replay.widen[x;miss;.qtorq.replay.letters[tv;miss]];
                case=2; x,.qtorq.schema.nullatom each .qtorq.replay.letters[tv;miss];
                x,.qtorq.replay.nulls[;n] each .qtorq.replay.letters[tv;miss]];
            .qtorq.schema.padded[t]:(0j^.qtorq.schema.padded t)+n]];
    f[t;x]}

/ The null of one cell of a row published as atoms (a string column's is "", a nested column's an empty list of its type).
/ @private
.qtorq.schema.nullatom:{[y] $[y in "C "; ""; y in .Q.A; (lower y)$(); first y$()]}

/ A publish that keeps sending the OLD shape to a subscriber that did not say it takes a notice: for a table changed today, the
/ handles that are not capable get the columns the table had before the day's first change - never wrong columns, never an error
/ in a process that cannot take one. Capable handles get the rows as they are.
/ @param f the publish it wraps
/ @param t the table
/ @param x the rows, a table
/ @private
.qtorq.schema.strip_pub:{[f;t;x]
    if[not (-11h=type t) and t in key .qtorq.schema.base; :f[t;x]];
    everyone:.stpps.subrequestall t;
    plain:everyone where not everyone in .qtorq.schema.caps;
    if[not count plain; :f[t;x]];
    r:.[{[f;t;x;everyone;plain;base]
        .stpps.subrequestall[t]:everyone except plain; f[t;x];
        .stpps.subrequestall[t]:plain; f[t;base#x]};(f;t;x;everyone;plain;.qtorq.schema.base t);{[e] e}];
    .stpps.subrequestall[t]:everyone;
    if[10h=type r; 'r];}

/ A closed handle is no longer capable: handle numbers are reused.
if[`closesub in key `.stpps; .stpps.closesub:{[f;h] .qtorq.schema.caps:.qtorq.schema.caps except h; f h}[.stpps.closesub]];

/ Put the padding in front of the plant's upd, once: the first change installs it, so a plant that never changes pays nothing.
/ @private
.qtorq.schema.wrap_upd:{[]
    if[`pad_upd_on in key `.qtorq.schema; :(::)];
    `.stpps.pub set .qtorq.schema.strip_pub[.stpps.pub];
    `.u.pub set .stpps.pub;
    `.ps.publish set .stpps.pub;
    `.u.upd set .qtorq.schema.pad_upd[.u.upd];
    if[`upd in key `.stp; `.stp.upd set .qtorq.schema.pad_upd[.stp.upd]];
    .qtorq.schema.pad_upd_on:1b}

/ A seam for the interruption tests: called at each step of a change - before_marker, after_marker, after_widen, and after_notice (with the
/ subscriber's handle) - and does nothing. A test replaces it to kill a process at exactly that step.
/ @param pt the step
/ @param x the subscriber's handle at after_notice, else 0
/ @private
.qtorq.schema.hook:{[pt;x] ::}

/ Apply a change to this process: flush, mark the log, widen, notify, record. Shared by the plant's add_column and the chained
/ plant's notice handler (uqf_schema). No authorization here: callers do that.
/ @param t the table
/ @param nm the added columns
/ @param ty their types (meta letters)
/ @return a table, one row per subscriber: handle, who, takes the notice, outcome; empty when the change was already live
.qtorq.schema.apply:{[t;nm;ty]
    .qtorq.replay.widen[0#value t;nm;ty];     / a column already there with another type throws here, before anything moves
    cur:exec c!t from meta t;
    fresh:where not nm in key cur;
    if[not count fresh; :([] handle:`int$(); who:`symbol$(); capable:`boolean$(); outcome:())];
    nm:nm fresh; ty:ty fresh;
    old:cols value t;
    .qtorq.schema.hook[`before_marker;0];
    .stpps.pubclear[enlist t];
    lh:@[value;`loghandles;()!()];
    h:$[t in key lh; lh t; 0Ni];
    logged:(-6h=type h) and not null h;
    if[logged;
        h enlist (`uqf_schema;t;nm;ty);
        / a replay reads the first `msgcount` messages of a live log: the marker is one of them, so it is counted like a row's message
        / (defaultbatch counts in tmpmsgcount until its next publish, the other modes count at once)
        $[`defaultbatch=@[value;`.stplg.batchmode;`]; @[`.stplg.tmpmsgcount;t;+;1]; @[`.stplg.msgcount;t;+;1]]];
    .qtorq.schema.hook[`after_marker;0];
    .qtorq.replay.marker[t;nm;ty];
    `.stpps.schemas set @[.stpps.schemas;t;.qtorq.replay.widen[;nm;ty]];
    `.stpps.schemasnoattributes set @[.stpps.schemasnoattributes;t;.qtorq.replay.widen[;nm;ty]];
    `.stpps.tabcols set @[.stpps.tabcols;t;:;cols value t];
    .qtorq.schema.hook[`after_widen;0];
    if[not t in key .qtorq.schema.base; .qtorq.schema.base[t]:old];
    .qtorq.schema.widths[t]:distinct .qtorq.schema.widths[t],-1+count old;
    .qtorq.schema.version[t]:1+0j^.qtorq.schema.version t;
    hs:`int$();
    hs:distinct hs,.stpps.subrequestall t;
    live:hs where hs in key .z.W;
    cap:live in .qtorq.schema.caps;
    out:{[t;nm;ty;h;c]
        r:$[c; .[{x y; "applied"};(h;(`uqf_schema;t;nm;ty));{"FAILED: ",x}]; "plain: old shape kept"];
        .qtorq.schema.hook[`after_notice;h];
        r}[t;nm;ty]'[live;cap];
    rep:([] handle:live; who:.qtorq.schema.who each live; capable:cap; outcome:out);
    .qtorq.schema.wrap_upd[];
    `.qtorq.schema.changes upsert ([] ts:enlist .z.p; table:enlist t; columns:enlist nm; types:enlist ty; version:enlist .qtorq.schema.version t; logged:enlist logged; outcome:enlist rep);
    .qtorq.schema.audit (string .z.p)," ",(string t)," +",(","sv string nm)," ",ty," v",(string .qtorq.schema.version t)," by ",(string .z.u),$[logged;" marked";" unmarked"];
    rep}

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
    if[t in .qtorq.schema.refused_tables; :"qtorq.schema: ",string[t]," is refused: changing it would stall every feed that shares it - restart the stack instead"];
    if[t in .qtorq.schema.declared_last[]; :"qtorq.schema: ",string[t]," carries row-number or condition columns that must stay last - restart the stack instead"];
    if[99h=type value t; :"qtorq.schema: ",string[t]," is keyed - restart the stack instead"];
    if[count select from .stpps.subrequestfiltered where tbl=t; :"qtorq.schema: ",string[t]," has a subscriber that filters it - restart the stack instead"];
    live:cols value t;
    clash:.[{[t;nm;ty] .qtorq.replay.widen[0#value t;nm;ty]; ""};(t;nm;ty);{x}];
    if[count clash; :clash];
    if[count declared;
        want:live,nm where not nm in live;
        if[not want~(count want)#declared; :"qtorq.schema: plant_tables.q declares ",string[t]," as ",(", " sv string declared)," - columns must be appended at the end in that order (live: ",(", " sv string live),") - restart the stack instead"]];
    ""}

/ What the plant knows about one table, read-only: its live columns and types, who is subscribed and whether each takes a notice,
/ how many rows of it came in the old shape, and how long to the plant's next day roll. `uqs table apply` prints it.
/ @param t the table
/ @return a dictionary (columns, types, subscribers, version, padded, roll_s)
.qtorq.schema.survey:{[t]
    hs:$[t in key .stpps.subrequestall; .stpps.subrequestall t; `int$()];
    live:hs where hs in key .z.W;
    tv:value t;
    nr:@[value;`.eodtime.nextroll;0Np];
    `columns`types`subscribers`version`padded`roll_s!(cols tv;`$string each exec t from meta tv;
        ([] handle:live; who:.qtorq.schema.who each live; capable:live in .qtorq.schema.caps);
        0j^.qtorq.schema.version t; 0j^.qtorq.schema.padded t; $[null nr; 0Nj; `long$(nr-.z.p) div 1000000000])}

/ The live changes of the day, one row per table: when, which version, how many old-shape rows were padded. `uqs status` prints it.
/ @return a table (table, ts, version, columns, padded)
.qtorq.schema.status:{[]
    c:select last ts,last version,columns:last columns by table from .qtorq.schema.changes;
    update padded:0j^.qtorq.schema.padded table from 0!c}

/ Define the change entry points. Called only when the switch is on, so with it off they do not exist to be called.
/ @private
.qtorq.schema.define:{[]
    `.qtorq.schema.add_column_declared set {[t;nm;ty;declared]
        .qtorq.schema.authorize[];
        nm:(),nm; ty:(),ty;
        why:.qtorq.schema.check[t;nm;ty;declared];
        if[count why; 'why];
        if[.qtorq.schema.busy; '"qtorq.schema: another change is running"];
        .qtorq.schema.busy:1b;
        r:@[{(1b;.qtorq.schema.apply . x)};(t;nm;ty);{(0b;x)}];
        .qtorq.schema.busy:0b;
        if[not first r; 'last r];
        last r};
    / Add columns at the END of a published, unkeyed table, with no restart: .qtorq.schema.add_column[`quote;enlist `venue;"s"]
    / returns a table, one row per subscriber (handle, who, capable, outcome); throws when the change is refused.
    `.qtorq.schema.add_column set {[t;nm;ty] .qtorq.schema.add_column_declared[t;nm;ty;()]};
    }

if[.qtorq.schema.on and .qtorq.schema.proctype in `segmentedtickerplant`segmentedchainedtickerplant; .qtorq.schema.define[]];

/ The chained plant's end: the plant above it sends the notice on the handle it sends data on.
if[.qtorq.schema.proctype=`segmentedchainedtickerplant; `uqf_schema set {[t;nm;ty] .qtorq.schema.apply[t;nm;ty]; cols value t}];
/ The plant itself is no place for a notice: nothing sends one, and a caller must not widen its tables around add_column.
if[.qtorq.schema.proctype=`segmentedtickerplant; `uqf_schema set {[t;nm;ty] '"uqf_schema: the tickerplant changes only through .qtorq.schema.add_column"}];
