/ attached_lib.q - what both attached launchers load: the destination's HDB readers and TorQ's
/ own calendar (#1454, #1650, #2193).
/ .
/ Loaded by scripts/jobs/attached_backfill.q, which writes the destination itself, and by
/ scripts/jobs/attached_receiver.q, which writes it for a backfill extracted on another machine:
/ both tell the same verified readers, in the same way, once rows are finished, and both name a
/ row's partition by the stack's own calendar. The --any-writer path (attached_forced.q, #1866)
/ and the planner (attached_plan.q, its own process) stay separate files.
/ .
/ Every name is defined from the root; nothing here opens a context.

/ ------------------------------------------------------------ CALENDAR
/ .
/ A TorQ stack names a row's partition .eodtime.getday of its UTC instant: shifted by the roll zone's
/ adjustment, less rolltimeoffset. src/ may not read TorQ, so the launchers (and the tests) load this:
/ it fills the hooks .qetl.io.use_calendar calls. The functions are TorQ's, loaded from the vendored
/ tree over its own timezone table (lib/torq/config/tzinfo, what .tz.t holds in a TorQ process) for
/ the roll zone the stack's writer_state named, in the roll model the stack has (#3551). Two
/ models exist and the stack's, not the vendored tree's, decides which one files a row:
/   roll=6 (TorQ 6): getday and getroll work in the zone's local time (.tz.lg and .tz.gl, from
/     timezone.q), at the instant they are given: what the vendored eodtime.q does.
/   roll=5 (TorQ 5, and any calendar text without a roll field): the roll's time of day is the
/     offset in force at the instant asked about, and the STP asks it at the roll before. The
/     vendored eodtime.q no longer has that code, so it is restored here (getroll5, getday5),
/     with the adjustment looked up at each instant, not at .z.p (#3249).
/ A stack upgraded from 5 to 6 keeps its earlier DST-day partitions as TorQ 5 filed them; the model
/ is the stack's today, so a backfill of those days is filed as TorQ 6 would (a known limit).
/ With no zone named (an older
/ writer_state), the one adjustment reported is all there is, and it applies everywhere. A row is
/ then filed by the roll the STP made before it (.qdev.calendar.day), not by getday at the row: the
/ two differ for an hour on the days the roll zone's clock changes (#3373).

/ Private: TorQ's timezone table, the rows for one zone.
/ @private
.qdev.calendar.zone_rows:{[zone]
    f:"lib/torq/config/tzinfo";
    if[()~key hsym `$f; '"calendar: ",f," not found - run from the repository root"];
    rows:select timezoneID, gmtDateTime, adjustment, localDateTime from (get hsym `$f) where timezoneID=zone;
    if[0=count rows; '"calendar: roll zone ",string[zone]," is not in ",f];
    `gmtDateTime xasc rows}

/ The instant a fixed-offset roll zone's one row begins: before everything uqf files, not 1970, so a time before 1970.01.08
/ (the walk starts a week back) finds its adjustment instead of a null, whose roll made `rolls` loop for ever.
.qdev.calendar.epoch:1900.01.01D00:00:00.000000000

/ Load eodtime.q for a stack that rolls at `offset_ns` in roll zone `zone` (or, with none named, at a
/ fixed `adj_ns` from UTC).
/ @param offset_ns the stack's rolltimeoffset, nanoseconds
/ @param adj_ns the roll zone's adjustment the writer reported, nanoseconds: used only when zone is `
/ @param zone the roll zone's name, as TorQ's tzinfo spells it (`America/New_York), or `
/ @param model 5 or 6, the stack's roll model
/ @throws error when eodtime.q or tzinfo cannot be found (run from the repository root), or the zone is not in tzinfo
.qdev.calendar.adopt:{[offset_ns;adj_ns;zone;model]
    f:"lib/torq/code/common/eodtime.q";
    if[()~key hsym `$f; '"calendar: ",f," not found - run from the repository root"];
    roll:$[null zone;
        ([] timezoneID:enlist `uqf_roll; gmtDateTime:enlist .qdev.calendar.epoch; adjustment:enlist `timespan$adj_ns; localDateTime:enlist .qdev.calendar.epoch+`timespan$adj_ns);
        update timezoneID:`uqf_roll from .qdev.calendar.zone_rows zone];
    / timezone.q (.tz.lg, .tz.gl) reads its table through TorQ's .proc.getconfigfile: point that at tzinfo for the load
    if[not `lg in key `.tz;
        g:@[value;`.proc.getconfigfile;::];
        `.proc.getconfigfile set {[x] enlist `:lib/torq/config/tzinfo};
        system "l lib/torq/code/common/timezone.q";
        $[g~(::); ![`.proc;();0b;enlist `getconfigfile]; `.proc.getconfigfile set g]];
    `.tz.t set roll,([] timezoneID:enlist `uqf_data; gmtDateTime:enlist .qdev.calendar.epoch; adjustment:enlist 0D; localDateTime:enlist .qdev.calendar.epoch);
    `.eodtime.rolltimeoffset set `timespan$offset_ns;
    `.eodtime.rolltimezone set `uqf_roll;
    `.eodtime.datatimezone set `uqf_data;
    system "l ",f;
    if[5=model;
        `.eodtime.adjtime set .qdev.calendar.adjustment_at;
        `.eodtime.getroll set .qdev.calendar.getroll5;
        `.eodtime.getday set .qdev.calendar.getday5];
    (::)}

/ TorQ 5's roll zone adjustment, looked up at the instant given (its adjtime read .z.p).
/ @param p a timestamp or a list of them (UTC)
/ @return the adjustment, one per instant
.qdev.calendar.adjustment_at:{[p]
    r:exec adjustment from aj[`timezoneID`gmtDateTime;([] timezoneID:count[p,()]#.eodtime.rolltimezone; gmtDateTime:p,());.tz.t];
    $[0>type p; first r; r]}

/ TorQ 5's eodtime.q getroll (the roll after p, at the offset in force at p), as it was before 6.0.
/ @param p a timestamp (UTC)
/ @return the roll
.qdev.calendar.getroll5:{[p]
    z:.eodtime.rolltimeoffset-.eodtime.adjtime[p];
    z:`timespan$(mod) . "j"$z, 1D;
    ("d"$p) + $[z <= p;z+1D;z]}

/ TorQ 5's eodtime.q getday, as it was before 6.0.
/ @param p a timestamp (UTC)
/ @return the date in the roll zone
.qdev.calendar.getday5:{[p]
    p+:.eodtime.adjtime[p];
    "d"$p-.eodtime.rolltimeoffset}

/ The rolls a TorQ STP makes from a week before `a` until the first after `b`, each computed
/ as the STP computes it: .eodtime.getroll at the roll before, so with the roll zone's
/ adjustment in force at THAT roll (under roll=5 the STP asks it at the instant it rolls; under roll=6 the offset at the roll itself). A seed a week back has settled onto the stack's own rolls well
/ before `a`, so the answer does not depend on how far back the batch reaches.
/ @param a the earliest instant to cover (UTC)
/ @param b the latest instant to cover (UTC)
/ @return the roll instants, ascending
/ @throws error when either bound is null or infinite: no rolls can be listed to it
.qdev.calendar.rolls:{[a;b]
    if[any (null a;null b;a in -0W 0Wp;b in -0W 0Wp); '"calendar: no native day for a null or infinite timestamp"];
    r:enlist .eodtime.getroll a-7D;
    / a null roll - the roll zone has no row that early - ends nothing: `b>=0Np` holds for ever. Refused by name.
    while[b>=last r; if[null n:.eodtime.getroll last r; '"calendar: the roll zone has no adjustment that early (",string[a],"): its table begins later"]; r,:n];
    if[null first r; '"calendar: the roll zone has no adjustment that early (",string[a],"): its table begins later"];
    r}

/ The stack's native day over a list of UTC instants: the date its STP filed each under (#3373).
/ .
/ TorQ does not name a row's partition by getday at the row: the STP holds .eodtime.d and
/ advances it by one at each roll, and computes each roll with the offset in force at the
/ roll before. On the days a roll zone's clock changes the two disagree for an hour: a 17:00
/ New York stack rolled at 22:00Z on 2026-03-08, so it filed 21:00-22:00Z under 03-08 where
/ getday at the instant says 03-09; on 2026-11-01 it rolls at 21:00Z and again at 22:00Z,
/ and the hour between is a day of its own. So each row is filed by the roll that opened
/ its period - getday AT that roll, which is the date the STP advanced to - and the period a
/ double roll opens takes the next date. The STP then runs a day ahead of getday until it
/ restarts; when that was is not known here, so later periods are filed by getday at their
/ roll, as a restarted STP files them (the fence refuses a backfill while the stack is
/ still ahead, backfill_fence native-ahead).
/ @param times a timestamp or a list of them (UTC)
/ @return the date or dates
/ @throws error when an instant is infinite
.qdev.calendar.day:{[times]
    t:times,();
    w:t where not null t;
    if[0=count w; :$[0>type times; 0Nd; `date$t]];
    r:.qdev.calendar.rolls[min w;max w];
    raw:.eodtime.getday r;
    lab:raw+"j"$raw=prev raw;
    d:lab r bin t;
    $[0>type times; first d; d]}

.qetl.io.calendar_adopter:{[offset_ns;adj_ns;zone;model] .qdev.calendar.adopt[offset_ns;adj_ns;zone;model]}
.qetl.io.native_day_fn:{[times] .qdev.calendar.day times}

/ ------------------------------------------------------------ OWNER RECORD
/ .
/ A UTC timestamp as ISO 8601, for the owner record attached_backfill.q writes: Python's
/ datetime.fromisoformat reads it, and q's own `string` - 2026.12.06D10:00:00.000000000 - it cannot
/ (uqs job runs stop threw on it, #3249). .j.j is no help: PeachQ's writes the D too.
/ @param ts a timestamp (UTC)
/ @return the string
/ @eg .qdev.attached.iso 2026.12.06D10:00:00.000000000  ->  "2026-12-06T10:00:00.000000000"
.qdev.attached.iso:{[ts] s:string ts; ssr[10#s;".";"-"],"T",11_s}

/ Record who is running into which destination, with the pid space its pid is
/ numbered in, as backfill_owner.claim records it: without one, a container
/ sharing the hostname and state dir judged this live run by host and pid alone (#3392).
/ @param opts the parsed command line
/ @return the owner record's path
/ @eg .qdev.attached.claim `owner`worker`attachment`destid!(enlist "build/eg_attached/w.owner.json";enlist "w";enlist "a";enlist "abcdef012345")  ->  "build/eg_attached/w.owner.json"
.qdev.attached.claim:{[opts]
    path:first opts`owner;
    .qetl.job.bounded.state.ensure_dir (neg 1+count last "/" vs path)_path;
    r:`pid`host`pid_space`proc_start`worker`attachment`destination`started!(.z.i;string .z.h;.qetl.job.bounded.state.pid_space;.qetl.job.bounded.state.proc_start .z.i;first opts`worker;first opts`attachment;first opts`destid;.qdev.attached.iso .z.p);
    (hsym `$path) 0: enlist .j.j r;
    path}

/ Drop the owner record, whatever happened to the run.
/ @param opts the parsed command line
/ @return the generic null
/ @eg .qdev.attached.release (enlist `owner)!enlist enlist "build/eg_attached/w.owner.json"
.qdev.attached.release:{[opts] @[hdel;hsym `$first opts`owner;{[e] (::)}]}

/ ------------------------------------------------------------ READERS
/ .
/ Reached with the credentials the launcher passes, never the runtime's own: an attached stack is
/ somebody else's, and its HDB readers are the verified ones for this destination.

/ The readers named on the command line.
/ @param opts the parsed command line
/ @return a table of name, host and port - an empty one for none, typed so `name` reads as
/   a symbol list either way (an untyped () made the closing RESULT line throw)
.qdev.attached.readers:{[opts] .qdev.attached.endpoints first opts`readers}

/ The gateways named on the command line (-gateways): told `reloadend` after the readers reload, so
/ they route the backfilled dates (#3315) - never `reloadstart`, which fails their in-flight queries (#3383).
/ @param opts the parsed command line
/ @return a table of name, host and port, as readers returns
.qdev.attached.gateways:{[opts] .qdev.attached.endpoints first opts`gateways}

/ Private: name@host:port,... as a table of name, host and port; "_none_" for none.
/ @private
.qdev.attached.endpoints:{[v]
    if[v~"_none_"; :([] name:`symbol$(); host:`symbol$(); port:`long$())];
    {[s] p:"@" vs s; hp:":" vs p 1; `name`host`port!(`$p 0;`$hp 0;"J"$hp 1)} each "," vs v}

/ The gateways to tell: set by the launcher (gateways).
.qdev.attached.gateways_named:([] name:`symbol$(); host:`symbol$(); port:`long$())

/ The columns and types of the table a run writes, as a partition of it holds them: the
/ declared output (a bounded worker's transform, a receiver's contract) with `time` first, as
/ the HDB writer files it (.qetl.io.hdb_rows copies the source's time column to `time`).
/ A column the declaration leaves general (type " ", a nested column) is not compared by type.
/ @param out the declared output, an empty table
/ @return dict columns (symbols) and types (a char per column)
/ @eg .qdev.attached.shape_of[([] time:`timestamp$(); sym:`symbol$())]`types  ->  "ps"
.qdev.attached.shape_of:{[out]
    m:select c, t from 0!meta out;
    m:$[`time in m`c; m; ([] c:enlist `time; t:enlist "p"),m];
    `columns`types!(m`c;m`t)}

/ The shape the run's partitions are expected to have: set by the runner (shape_of).
.qdev.attached.shape:`columns`types!(`symbol$();"")

/ Evaluated BY THE READER, over IPC, and nothing here is a row scan: it keys directories, reads
/ the `.d` of a partition and the types of its columns (a splayed table is mapped, not read). It
/ stays in the root context and names only q, so it serialises as a plain lambda and works on any
/ HDB that holds a par root - the root is an argument, `:. for the process's own database.
/ @param root the HDB root as a file symbol
/ @param ds the table
/ @param dates the dates a query is promised to be served for
/ @param want_cols the columns each of those partitions must hold
/ @param want_types the type char of each column; " " is not compared
/ @return strings, one per problem - empty when the reader can serve the dates
/ @eg .qdev.attached.inspect[`:.;`no_such;`date$();`symbol$();""]  ->  ,"no date partitions are mapped: not a partitioned database"
.qdev.attached.inspect:{[root;ds;dates;want_cols;want_types]
    pv:@[{.Q.pv};::;{[e] `date$()}];
    if[0=count pv; :enlist "no date partitions are mapped: not a partitioned database"];
    problems:();
    latest:max pv;
    if[()~key .Q.par[root;latest;ds];
        problems,:enlist "latest partition ",string[latest]," has no ",string[ds]," directory, so the database does not list the table"];
    problems,:raze {[root;ds;want_cols;want_types;d]
        p:.Q.par[root;d;ds];
        if[()~key p; :enlist string[d],": no ",string[ds]," directory"];
        have:@[get;` sv p,`.d;{[e] `symbol$()}];
        gone:want_cols where not want_cols in have;
        out:$[count gone; enlist string[d],": ",string[ds]," lacks column(s) ",", " sv string gone; ()];
        / meta of the mapped table, not of the path: PeachQ v0.92 throws 'type on `meta` of a directory
        m:@[{select c, t from 0!meta get x};hsym `$string[p],"/";{[e] ()}];
        if[()~m; :out,enlist string[d],": ",string[ds]," cannot be read as a table"];
        want:want_cols!want_types;
        / plain indexing, not qSQL: a name inside a where clause is a column before it is a local
        have_cols:(m`c) where (m`c) in want_cols;
        wanted:want have_cols;
        found:(m`t) (m`c)?have_cols;
        wrong:have_cols where (" "<>wanted) and wanted<>found;
        out,$[count wrong; enlist string[d],": ",string[ds]," has incompatible type for ",", " sv string wrong; ()]}[root;ds;want_cols;want_types] each asc distinct (),dates;
    problems}

/ The attachment the run writes for, as its remedies name it: set by the runner from -attachment.
.qdev.attached.attachment:"NAME"

/ What to run for the problems a reader reported (ERRMSG3-8): `data check` fills a missing table
/ or column and never repairs a changed type, which `data migrate --cast` does, partition by partition.
/ @param ds the table
/ @param bad the problems, as .qdev.attached.inspect returns them
/ @param fix the data check command
/ @return the remedy, as a sentence
/ @eg .qdev.attached.remedy[`t;enlist "2026.09.10: t has incompatible type for px";"F"]  ->  "data check never repairs a type: cast each column named to its declared type with uqs data migrate --table t --attachment NAME --date DATE --cast COLUMN"
.qdev.attached.remedy:{[ds;bad;fix]
    typed:bad like "*has incompatible type for *";
    cast:ssr[;"ATTACHMENT";.qdev.attached.attachment] ssr["data check never repairs a type: cast each column named to its declared type with uqs data migrate --table TABLE --attachment ATTACHMENT --date DATE --cast COLUMN";"TABLE";string ds];
    $[all typed; cast; any typed; "fill the older partitions with ",fix,", and ",cast; "fill the older partitions with ",fix]}

/ Ask one reader to reload the way a native wdb does at end of day: `(`reload; date)`, which a TorQ
/ HDB answers by re-mapping its database - and then ask it whether it SERVES the data (#1773). A reload
/ that succeeds is not queryable: a partitioned HDB takes its table list from its LATEST partition, so
/ a table written only into an older date is invisible to it until the latest partition holds the table
/ too (a native end of day writes it; `uqs data check --attachment ATTACHMENT --apply` fills it) - and a query
/ restricted to a covered date is served only if THAT date's partition holds the table with the
/ expected columns, which the table list says nothing about. So the reader is asked, by metadata only,
/ about every date the release covers. Unrestricted queries over older dates are not promised.
/ @param user the user to connect as
/ @param pass its password
/ @param need dict: dataset, dates, columns, types - what the reader must serve
/ @param r the reader: name, host, port
/ @return (1b; "") when it reloaded and serves the dates, else (0b; why)
.qdev.attached.reload_one:{[user;pass;need;r]
    addr:`$":",string[r`host],":",string[r`port],":",user,":",pass;
    h:@[hopen;(addr;10000);{[e] e}];
    if[10h=type h; :(0b;"cannot connect: ",h)];
    fix:ssr["uqs data check --attachment ATTACHMENT --apply";"ATTACHMENT";.qdev.attached.attachment];
    res:.[{[h;n;fix]
            ds:n`dataset;
            h(`reload;.z.d);
            if[not h({[t] t in tables[]};ds);
                :(0b;"reloaded, but its HDB does not define ",string[ds]," yet: an HDB takes its tables from its latest partition, which does not hold it - it appears after the stack's next end of day writes the table, or once the latest partition is filled (",fix,")")];
            bad:h(.qdev.attached.inspect;`:.;ds;n`dates;n`columns;n`types);
            $[0=count bad; (1b;"");
              (0b;"reloaded, but cannot serve ",string[ds]," for the covered dates (",string[count distinct n`dates]," checked): ",("; " sv bad),
                  " - the rows are written and covered; ",.qdev.attached.remedy[ds;bad;fix])]};
          (h;need;fix);{[e] (0b;"reload failed: ",e)}];
    @[hclose;h;{[e] (::)}];
    res}

/ Tell one gateway `message`, as TorQ's wdb.q informgateway does: `(message;`)`.
/ @param user the user to connect as
/ @param pass its password
/ @param message `reloadstart or `reloadend
/ @param g the gateway: name, host, port
/ @return (1b; "") when it took the message, else (0b; why)
.qdev.attached.inform_one:{[user;pass;message;g]
    addr:`$":",string[g`host],":",string[g`port],":",user,":",pass;
    h:@[hopen;(addr;10000);{[e] e}];
    if[10h=type h; :(0b;"cannot connect: ",h)];
    res:.[{[h;m] h(m;`); (1b;"")};(h;message);{[m;e] (0b;string[m]," failed: ",e)}[message]];
    @[hclose;h;{[e] (::)}];
    res}

/ Ask every named reader, and say how it went. The named gateways are then told `reloadend` (#3315):
/ it makes a gateway re-read the dates and tables its servers hold, so until it is told a backfilled
/ date cannot be routed. They are NOT told `reloadstart` (#3383): this runs at every mid-run reload,
/ every hdb_reload_seconds, and TorQ's reloadstart fails every query the gateway has in flight ("query
/ did not return prior to eod reload") - a native end of day does that once a day, a backfill would do
/ it every 30 seconds. A gateway counts as one more process to reload: it reloaded when it took reloadend.
/ @param dates the dates every reader must be able to serve: those of the claims being released
/ @return dict: registered, opened (reached), reloaded, and failed as "name: why" strings
.qdev.attached.reload_all:{[dates]
    rs:.qdev.attached.readers_named;
    gs:.qdev.attached.gateways_named;
    user:.qdev.attached.reach_user;
    pass:getenv `UQF_ATTACH_REACH_PASSWORD;
    need:(`dataset`dates!(.qdev.attached.dataset;asc distinct `date$dates)),.qdev.attached.shape;
    out:.qdev.attached.reload_one[user;pass;need] each rs;
    told:.qdev.attached.inform_one[user;pass;`reloadend] each gs;
    names:(rs`name),gs`name;
    out:out,told;
    ok:first each out;
    failed:{[n;o] (string n),": ",o 1}'[names where not ok;out where not ok];
    reached:{not (x 1) like "cannot connect*"} each out;
    `registered`opened`reloaded`failed!(count out;sum "j"$reached;sum "j"$ok;failed)}

/ The dates the receiver (attached_receiver.q) has committed rows for, for the dataset it serves, whose
/ partition is still in the HDB: what its readers must be able to serve (#1773). The extractor's coverage
/ ledger is not there, so the journal - which persists, and holds every committed window with its range -
/ stands in for the claims being released. A window that committed no rows left no partition and is skipped;
/ [from; to) is half-open, so a window ending at midnight does not name the next day. The dates are the
/ partitions the writer filed the rows in - the stack's calendar (.qetl.io.scoped_day_of), not UTC midnight
/ (GH2-10): a stack that rolls at 17:00 New York files a 22:00 UTC row in the next day's partition. The journal
/ keeps every window ever committed, and the stack's retention removes old partitions: a date whose partition
/ directory is gone is not one a reader can be asked to serve - asking failed every reload of the receiver
/ forever after one partition was retired (#3249). The receiver writes the HDB on this machine, so it looks.
/ A partition that is there without the dataset is still asked about: that is a reader that cannot serve rows
/ that were written, which is what the check is for. Here, beside the other reload helpers, so a test loads it.
/ Only the windows committed at or after `since` are read (ATTACH4-6): every reload re-checked every date the
/ receiver had ever written, a cost that grew with its whole history. Null reads them all.
/ @param root the HDB root, as a file symbol
/ @param since the time of the last reload every reader acknowledged, or 0Np for every window
/ @return the dates, sorted
.qdev.receiver.written_dates:{[root;since]
    j:select range_from, range_to from .qetl.io.remote.journal
        where dataset=.qdev.attached.dataset, state=`committed, rows>0, not null range_from, not null range_to, range_to>range_from,
            (null since) or at>=since;
    d:asc distinct `date$raze {[f;t] d0:.qetl.io.scoped_day_of f; d0+til 1+(.qetl.io.scoped_day_of t-1)-d0}'[j`range_from;j`range_to];
    d where {[root;x] not ()~key ` sv root,`$string x}[root] each d}

/ When the receiver's last reload that every reader acknowledged began; null until one has, so the first
/ reload of each receiver process asks for every date - an earlier process's reload may have failed before it
/ stopped (ATTACH4-6). In memory on purpose: a restart re-checks the whole history once, never skips a date.
.qdev.receiver.asked_since:0Np

/ Ask every reader for the dates committed since the last reload they all acknowledged, and move that mark
/ only when they all acknowledge this one: a reader that failed is asked again for everything it missed.
/ @param root the HDB root, as a file symbol
/ @return reload_all's result
.qdev.receiver.reload_owed:{[root]
    began:.z.p;
    r:.qdev.attached.reload_all .qdev.receiver.written_dates[root;.qdev.receiver.asked_since];
    if[not (.qetl.io.acknowledged[`dirty`last!(0b;began);r])`dirty; `.qdev.receiver.asked_since set began];
    r}

/ The receiver's -max_staged_rows, read and refused at startup: a null or too-small limit refused every
/ chunked window later, with nothing saying why (#3249).
/ @param text the flag's value
/ @return the limit, a long
/ @throws error naming the flag when it is not a whole number of rows of at least one chunk
/ @eg .qdev.receiver.staged_limit "5000000"  ->  5000000
.qdev.receiver.staged_limit:{[text]
    n:"J"$text;
    if[(null n) or n<.qetl.io.remote.chunk_rows;
        '"-max_staged_rows ",text," is not a whole number of rows of at least ",string[.qetl.io.remote.chunk_rows],
            ", the rows of one chunk - no chunked window could be staged"];
    n}

/ The receiver's gate: .z.pg admits the entry points .qetl.io.remote.permitted allows, and every other
/ handler q evaluates text through is refused. q's default .z.ph `value`s an HTTP GET's query, so a
/ gate on .z.pg alone let the writer run any q over HTTP, and its default .z.pq does the same with a
/ line of text sent after the login, as qcon sends it.
/ @return the generic null; sets .z.pg, .z.ps, .z.ph, .z.pp, .z.pm, .z.ws and .z.pq
.qdev.receiver.gate:{[]
    .z.pg:{[m]
        if[not .qetl.io.remote.permitted m; '"attached_receiver: not an entry point"];
        value m};
    .z.ps:{[m] '"attached_receiver: asynchronous messages are refused"};
    .z.ph:{[x] '"attached_receiver: HTTP requests are refused"};
    .z.pp:{[x] '"attached_receiver: HTTP requests are refused"};
    .z.pm:{[x] '"attached_receiver: HTTP requests are refused"};
    .z.ws:{[x] '"attached_receiver: websocket messages are refused"};
    .z.pq:{[x] '"attached_receiver: console messages are refused"};
    }

/ What has been finished and not yet reloaded, and when the last reload was.
.qdev.attached.reload_state:`dirty`last!(0b;0Np)

/ The table the run writes: what a reader must serve for the rows to be queryable.
.qdev.attached.dataset:`

/ The readers that failed the last reload, for the closing line.
.qdev.attached.last_failed:()

/ Seconds between mid-run reloads: hdb_reload_seconds, else 30 (0 reloads at every finished day).
.qdev.attached.reload_interval:{[]
    v:.qetl.cfg.raw `hdb_reload_seconds;
    n:$[0=count v; 30; null j:"J"$v; 30; j<0; 30; j];
    n*0D00:00:01}

/ ------------------------------------------------------------ OUTCOME

/ The outcome of a run, and the exit code that says it.
/ @param result the lifecycle's result dictionary
/ @param dry whether the run wrote nothing by mode
/ @param forced whether it wrote through -force, where no reader is told: written_forced, never queryable
/ @return dict: outcome, queryable, code
.qdev.attached.outcome:{[result;dry;forced]
    code:.qetl.job.bounded.stop.result_code result;
    owed:.qdev.attached.reload_state`dirty;
    o:$[`uncovered in key result; `incomplete;
        not 0=code; $[result[`state] in `partial`stopped; result`state; `failed];
        dry; `dry_run;
        forced; `written_forced;
        owed; `written_not_queryable;
        `lost in key result; `not_in_hdb;
        `queryable];
    `outcome`queryable`code!(o;o~`queryable;$[o~`written_not_queryable; 3; o~`not_in_hdb; 1i; code])}

/ The result with `lost: why rows its coverage vouches for are not queryable - their dates hold none on disk. The range is
/ covered, so the run planned nothing for them, and a reader that reloads cannot show what is not there.
/ @param result the lifecycle's result dictionary
/ @param root the HDB root
/ @param worker the worker that ran
/ @return result, with `lost when a date is
.qdev.attached.with_lost:{[result;root;worker]
    if[not result[`state] in `completed`idle; :result];
    decl:.qetl.job.bounded.def worker; s:.qetl.job.bounded.spec worker;
    d:.qetl.io.lost_dates[root;decl`dataset;(decl`dataset;decl`partition;s`source_version);s`range_from;s`range_to];
    if[0=count d; :result];
    result,enlist[`lost]!enlist string[decl`dataset]," is covered but holds no row in the HDB for ",string[count d]," date(s): ",(", " sv string 5 sublist d),$[5<count d; ", ..."; ""],
        ". They were removed under their coverage: restore them, fill them again with another --source-version, or start the range after them (--from)"}
