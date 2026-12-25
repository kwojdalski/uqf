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

/ Is m a subscription call: an entry point by name, with symbols only?
/ @param m the message, as .z.pg receives it
/ @return boolean
/ @eg .uqf.subscriber.permitted (".u.sub";`trade;`)  ->  1b
/ @eg .uqf.subscriber.permitted "system\"id\""  ->  0b
.uqf.subscriber.permitted:{[m]
    / text, as cryptorust and pykx send ".u.sub[`t;`]", is judged by its parse tree, never run
    if[10h=type m; p:@[parse;m;{()}]; if[(not 0h=type p) or 2>count p; :0b]; m:(first p),.uqf.subscriber.constant each 1_p];
    / (`tablelist;`) is a symbol list, 11h, which q evaluates as a call too
    if[(not type[m] in 0 11h) or 0=count m; :0b];
    if[(2=count m) and (100h=type first m) and `~last m; :.uqf.subscriber.tptype~string first m];
    f:first m;
    name:$[-11h=type f; f; 10h=type f; `$f; `];
    (name in .uqf.subscriber.entries) and all 11h=abs type each 1_m}

/ Run message m for user u through handler f, unless u is a subscriber and m
/ is not a subscription call.
/ @param f the handler this wraps
/ @param u the caller, .z.u
/ @param m the message
/ @return what f returns
/ @throws "subscriber: <u> may only subscribe ..." for anything else
.uqf.subscriber.call:{[f;u;m]
    if[not (u in .uqf.subscriber.full) or .uqf.subscriber.permitted m;
        '"subscriber: ",string[u]," may only subscribe - .u.sub, tablelist or subdetails with symbol arguments"];
    f m}

/ Refuse u, a subscriber, a way in that is not IPC; anyone else goes to f.
.uqf.subscriber.ipconly:{[f;u;x]
    if[not u in .uqf.subscriber.full; '"subscriber: ",string[u]," may only use IPC, not HTTP, websockets or the console"];
    f x}

/ Not where the site authenticates its own way (UQF_SITE_AUTH, #1847): it has
/ no starter-pack access list to tell process logins from subscribers.
if[(`segmentedchainedtickerplant~@[value;`.proc.proctype;`]) and not (enlist"1")~getenv`UQF_SITE_AUTH;
    .uqf.subscriber.full:distinct (`;.z.u),first each .pm.accesslogins hsym`$getenv[`KDBAPPCONFIG],"/passwords/accesslist.txt";
    .dotz.set[`.z.pg;{[f;m] .uqf.subscriber.call[f;.z.u;m]} @[value;.dotz.getcommand`.z.pg;{{[x]}}]];
    .dotz.set[`.z.ps;{[f;m] .uqf.subscriber.call[f;.z.u;m]} @[value;.dotz.getcommand`.z.ps;{{[x]}}]];
    {[h] .dotz.set[h;{[f;x] .uqf.subscriber.ipconly[f;.z.u;x]} @[value;.dotz.getcommand h;{{[x]}}]]} each `.z.ph`.z.pp`.z.ws`.z.pi;
    .lg.o[`subscribers;"logins outside the access list may only subscribe: ",string[count .uqf.subscriber.full]," full logins"]]
