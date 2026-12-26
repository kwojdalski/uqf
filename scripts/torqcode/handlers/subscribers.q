/ subscribers.q - what an outside real-time subscriber may do on the chained
/ tickerplant (sctp1, #984).
/ .
/ uqs adds the users of scripts/torqconfig/permissions/subscriber_users.csv
/ to sctp1's access list (stack/gateway_access.py) so they can subscribe there
/ as themselves. sctp1 runs no .pm - only the gateway turns it on - so without
/ this file such a login got q's default .z.pg: any expression, `system`
/ included, as the stack's OS user.
/ .
/ Every login that is not one of the starter pack's (every process user and
/ admin, read as handlers/pmusers.q reads them) may only subscribe: .u.sub,
/ and TorQ's subscription path (.sub.subscribe asks tptype, then tablelist,
/ then subdetails), each with symbol arguments only. HTTP, websockets and
/ console text (qcon's, which q hands to .z.pi) are refused to them. Process
/ logins are untouched.
/ .
/ And only to a table the catalog describes and querypolicy.csv lets everyone read raw:
/ sctp1 carries every plant table, our executions and client flow among them.
/ Both files are read here when the process starts, the gateway's own copies,
/ so there is no list of tables to keep. When either cannot be read, no table
/ is open. An unnamed table (`) means every open one.
/ .
/ Loaded with the other handlers, after TorQ's own and after pmusers.q (whose
/ .pm.accesslogins it uses), so it wraps the handlers outermost.

/ The calls a subscriber may make, by name.
.uqf.subscriber.entries:`.u.sub`tablelist`subdetails

/ The probe TorQ's .sub.subscribe sends first, to learn the tickerplant's type:
/ (lambda;`), compared by its text - a lambda from another context never matches by value.
.uqf.subscriber.tptype:"{@[value;`tptype;`standard]}"

/ The logins held to subscribing: everyone outside this set. Messages on
/ handles this process opened arrive as the blank user or its own (pmusers.q).
.uqf.subscriber.full:`symbol$()

/ The symbol an argument of a parse tree is a constant of (,`t or enlist `a`b), else 0N - a name like `x is a variable.
/ @eg .uqf.subscriber.constant enlist `t  ->  `t
/ @eg .uqf.subscriber.constant `x  ->  0N
.uqf.subscriber.constant:{[a] $[(11h=type a) and 1=count a; first a; (0h=type a) and (1=count a) and 11h=type first a; first a; 0N]}

/ The tables an outside subscriber may take: none until the declarations are read (below).
.uqf.subscriber.tables:`symbol$()

/ The tables open to outside subscribers: described in the catalog, not hidden there, and with a policy row that is for no
/ one role (a role's exception opens the table to that role alone) and allows `raw`, which is what a subscription sends.
/ @param catalog path of uqs_catalog.q, as text
/ @param policy path of querypolicy.csv, as text
/ @return symbol list
/ @throws when either file cannot be read, or the gateway would refuse the policy file (.checkinputs.readquerypolicy)
.uqf.subscriber.declared:{[catalog;policy]
    system"l ",catalog;
    policies:.checkinputs.readquerypolicy hsym`$policy;
    (exec tablename from policies where null role, `raw in/:operations) inter .qcat.surface[]`table}

/ The subscription call m makes, as (entry point; its arguments), or () when it is anything else.
/ .
/ What is run is this, never m, so nothing runs that was not judged.
/ @param m the message, as .z.pg receives it
/ @return a list
/ @eg .uqf.subscriber.request ".u.sub[`eg_t;`]"  ->  (`.u.sub;`eg_t;`)
/ @eg .uqf.subscriber.request "system\"id\""  ->  ()
.uqf.subscriber.request:{[m]
    / text, as cryptorust and pykx send ".u.sub[`t;`]", is judged by its parse tree, never run
    if[10h=type m; p:@[parse;m;{()}]; if[(not 0h=type p) or 2>count p; :()]; m:(first p),.uqf.subscriber.constant each 1_p];
    / (`tablelist;`) is a symbol list, 11h, which q evaluates as a call too
    if[(not type[m] in 0 11h) or 0=count m; :()];
    f:first m;
    name:$[-11h=type f; f; 10h=type f; `$f; `];
    / every argument present: with one missing q would answer a projection
    $[(count[m]=1+(.uqf.subscriber.entries!2 1 2) name) and all 11h=abs type each 1_m; enlist[name],1_m; ()]}

/ Is m TorQ's tptype probe?
.uqf.subscriber.probe:{[m] $[(0h=type m) and 2=count m; (100h=type first m) and (`~last m) and .uqf.subscriber.tptype~string first m; 0b]}

/ The tables u's request for t is served: t itself when every table in it is open, and for ` every open table this plant publishes.
/ @param u the login
/ @param t the table argument: a symbol, or a list of them
/ @return t, or a symbol list for `
/ @throws "subscriber: <u> may not subscribe ..." when a table is not open
.uqf.subscriber.ask:{[u;t]
    open:.uqf.subscriber.tables;
    every:any null t;
    bad:$[every; `symbol$(); (t,()) except open];
    / under 255 characters, where KDB-X cuts an error's text
    if[0=count open; '"subscriber: ",string[u]," may not subscribe: no table is open to an outside login, and this process's log says why"];
    if[count bad;
        '"subscriber: ",string[u]," may not subscribe to ",(", "sv string bad)," - it needs a description in uqs_catalog.q, a raw, no-role row in querypolicy.csv and a restart of this process. Open now: ",", "sv string open];
    $[every; open inter .stpps.t; t]}

/ Run subscription call r for subscriber u through handler f, for the open tables only.
/ .
/ subdetails names no log file: a tickerplant log holds every table's rows, whichever tables were asked for.
.uqf.subscriber.serve:{[f;u;r]
    if[`tablelist~first r; :.uqf.subscriber.tables inter f r];
    t:.uqf.subscriber.ask[u;r 1];
    if[`subdetails~first r; :@[f (`subdetails;t;r 2);`logfilelist`logdir;:;(();`)]];
    $[-11h=type t; f (`.u.sub;t;r 2); {[f;s;x] f (`.u.sub;x;s)}[f;r 2] each t]}

/ Run message m for user u through handler f, unless u is a subscriber: it gets a subscription call to an open table, and nothing else.
/ @param f the handler this wraps
/ @param u the caller, .z.u
/ @param m the message
/ @return what f returns
/ @throws "subscriber: <u> may only subscribe ..." for anything else
.uqf.subscriber.call:{[f;u;m]
    if[(u in .uqf.subscriber.full) or .uqf.subscriber.probe m; :f m];
    r:.uqf.subscriber.request m;
    if[0=count r; '"subscriber: ",string[u]," may only subscribe - .u.sub, tablelist or subdetails with symbol arguments"];
    .uqf.subscriber.serve[f;u;r]}

/ Refuse u, a subscriber, a way in that is not IPC; anyone else goes to f.
.uqf.subscriber.ipconly:{[f;u;x]
    if[not u in .uqf.subscriber.full; '"subscriber: ",string[u]," may only use IPC, not HTTP, websockets or the console"];
    f x}

/ Not where the site authenticates its own way (UQF_SITE_AUTH, #1847): it has
/ no starter-pack access list to tell process logins from subscribers.
if[(`segmentedchainedtickerplant~@[value;`.proc.proctype;`]) and not (enlist"1")~getenv`UQF_SITE_AUTH;
    .uqf.subscriber.full:distinct (`;.z.u),first each .pm.accesslogins hsym`$getenv[`KDBAPPCONFIG],"/passwords/accesslist.txt";
    / the catalog of the tree this file came from: KDBSERVCODE is scripts/torqcode
    .uqf.subscriber.tables:.[.uqf.subscriber.declared;(getenv[`KDBSERVCODE],"/../processes/uqs_catalog.q";getenv[`KDBSERVCONFIG],"/dataaccess/querypolicy.csv");
        / a warning, not .lg.e, which ends a process that is still loading: the stack's own subscribers need this one
        {.lg.w[`subscribers;"no table is open to outside subscribers: the catalog or querypolicy.csv was refused or could not be read - ",x]; `symbol$()}];
    .dotz.set[`.z.pg;{[f;m] .uqf.subscriber.call[f;.z.u;m]} @[value;.dotz.getcommand`.z.pg;{{[x]}}]];
    .dotz.set[`.z.ps;{[f;m] .uqf.subscriber.call[f;.z.u;m]} @[value;.dotz.getcommand`.z.ps;{{[x]}}]];
    {[h] .dotz.set[h;{[f;x] .uqf.subscriber.ipconly[f;.z.u;x]} @[value;.dotz.getcommand h;{{[x]}}]]} each `.z.ph`.z.pp`.z.ws`.z.pi;
    .lg.o[`subscribers;"logins outside the access list may only subscribe: ",string[count .uqf.subscriber.full]," full logins; open to them: ",", "sv string .uqf.subscriber.tables]]
