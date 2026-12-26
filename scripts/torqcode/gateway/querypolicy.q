/ querypolicy.q - per-table query policies on the gateway's data-access API.
/ .
/ A request to .dataaccess.getdata on the gateway goes
/ .
/   client -> getdata -> .checkinputs.checkinputs (TorQ's checks, then the
/   table's policy) -> routing -> rdb/hdb getdata -> autojoin (merge, then
/   the response-size check) -> client
/ .
/ Nothing here is a new process or namespace. TorQ's own two steps are
/ wrapped where getdata already calls them: .checkinputs.checkinputs, which
/ getdata runs before it routes, and .dataaccess.autojoin, whose function
/ the gateway applies to the backends' results before it replies. Both are
/ called by name, so redefining them here is what getdata picks up.
/ .
/ WHERE IT LOADS. uqs points KDBSERVCODE at scripts/torqcode, and torq.q
/ loads KDBSERVCODE/<proctype>/ straight after KDBCODE/<proctype>/ - so this
/ file runs on every gateway, after TorQ's gateway/dataaccess.q has defined
/ autojoin and after common/checkinputs.q has defined checkinputs.
/ .
/ WHO IT APPLIES TO. Every caller of getdata whose .pm roles do not include
/ one of .checkinputs.trustedroles. Trusted roles can run raw q on the
/ gateway anyway, so holding their getdata calls to a policy would protect
/ nothing. With .pm off nobody has a role, so the policy applies to everyone.
/ .
/ POLICIES are scripts/torqconfig/dataaccess/querypolicy.csv: one row per
/ table (role blank) plus a row per role exception. A separate file, not
/ extra columns on tableproperties.csv: TorQ reads that one with a fixed
/ type string (readtableproperties, "ssssstsss"), so a column it does not
/ know is not a column it keeps.
/ .
/ THE BROWSER (#889). The frontend reads tables as the `browser` role, through
/ .uqf.browse (browse.q), so its reads are held here like any other login's.
/ A table the catalog lets the browser read with no policy row - one of
/ .qcat.unbounded, with its reason - gets a policy for that role ALONE,
/ built when a request asks (unboundedpolicies): a row cap and the
/ ceiling's range, bytes and timeout, no required filter. A table that has a
/ real row is held to it, the browser included. A hidden table has neither,
/ and is refused.

\d .checkinputs

/ The finest timebar an aggregate-only policy lets through (#4), and the
/ aggregations whose result is a list per group, so no row count bounds them (#5).
mintimebar:@[value;`mintimebar;0D00:00:01]
listaggregations:enlist`distinct

/ A timebar's width as a timespan; an unknown unit is TorQ's to refuse.
/ @param tb (size;unit;timecolumn)
timebarspan:{[tb] $[(u:tb 1) in key m:.schema.timebarmap; `timespan$(tb 0)*m u; 0Wn]}

/ The policy file, the ceilings no row or exception can exceed, and the
/ roles that are not held to a policy. scripts/torqconfig/settings/gateway.q
/ sets all three; these are what a gateway gets without that file.
querypolicypath:@[value;`querypolicypath;{hsym`$getenv[`KDBSERVCONFIG],"/dataaccess/querypolicy.csv"}]
policyceiling:@[value;`policyceiling;`maxrange`maxrows`maxbytes`timeout!(31D;5000000;128000000;0D00:05)]
trustedroles:@[value;`trustedroles;`admin`administrator]

/ The frontend's role, and the most rows it may take from a table that has
/ no policy of its own: the frontend's default max_rows.
browserrole:@[value;`browserrole;`browser]
browsermaxrows:@[value;`browsermaxrows;10000]

/ Request parameters an ordinary caller may not send, with why. Each runs
/ code or a query the policy cannot see into, so allowing any one of them is
/ the bypass the policy exists to close.
prohibitedparams:`sqlquery`freeformwhere`freeformby`freeformcolumn`postprocessing`postback`join!(
    "a SQL string skips TorQ's own parameter checks";
    "a free-form where clause is q the policy cannot read - use filters";
    "a free-form by clause is q the policy cannot read - use grouping or timebar";
    "a free-form select clause is q the policy cannot read - use columns or aggregations";
    "a postprocessing lambda runs arbitrary q on the gateway";
    "a postback lambda runs arbitrary q on the gateway";
    "a join runs a second query the policy has not checked")

/ The operations a policy row can allow.
policyoperations:`raw`aggregate

/ Private: "a|b" as `a`b, and "" as an empty list rather than one null.
policylist:{[s] {x where not null x}`$"|"vs s}

/ Private: a timespan cell as one: any form "N" parses (0D01:00:00, 1D, 01:00:00, 0D01:00). A bare number is
/ refused (null): "N" reads it as hours on KDB-X and as null on PeachQ, so it has no one meaning.
policyspan:{[s] $[s like "*[D:]*"; "N"$s; 0Nn]}

/ The policies in a policy file, keyed by table and role, refusing a file
/ that would quietly allow more than it says.
/ @param path the file, as a file symbol
/ @return tablename,role-keyed table: maxrange, requiredfilters, operations, functions, maxrows, maxbytes, timeout, basis
/ @eg .checkinputs.readquerypolicy `:scripts/torqconfig/dataaccess/querypolicy.csv
readquerypolicy:{[path]
    t:("SS****JJ**";enlist",")0:path;
    / A blank line reads as an all-null row, which would refuse the file (#2592).
    t:select from t where not null tablename;
    / Qualified: inside qSQL a bare name resolves at the root, not in this
    / namespace, so `policylist` alone was 'policylist at load.
    t:update maxrange:.checkinputs.policyspan each maxrange, timeout:.checkinputs.policyspan each timeout,
        requiredfilters:.checkinputs.policylist each requiredfilters,
        operations:.checkinputs.policylist each operations,
        functions:.checkinputs.policylist each functions from t;
    bad:{[t;c;f] exec tablename from t where not f each t c};
    if[count b:bad[t;`operations;{(count x)&all x in .checkinputs.policyoperations}];
        '"querypolicy: ",(", "sv string b)," - operations must be one or more of ","|"sv string policyoperations];
    if[count b:bad[t;`maxrange;{x>0}],bad[t;`maxrows;{x>0}],bad[t;`maxbytes;{x>0}],bad[t;`timeout;{x>0}];
        '"querypolicy: ",(", "sv string distinct b)," - maxrange, maxrows, maxbytes and timeout must all be set and positive"];
    if[count d:exec tablename from select from t where 1<(count;i) fby ([]tablename;role);
        '"querypolicy: ",(", "sv string distinct d)," - one row per table and role"];
    `tablename`role xkey t}

/ The policy a request runs under: the table's own row, or - when the caller
/ holds a role with an exception for the table - the most permissive of
/ those exceptions, field by field. Either way capped by the ceiling, which
/ is what keeps an exception from becoming unlimited.
/ @param policies what readquerypolicy returned
/ @param caps a maxrange, maxrows, maxbytes and timeout no policy may exceed
/ @param table the table asked for
/ @param roles the caller's roles
/ @return dict: maxrange, requiredfilters, operations, functions, maxrows, maxbytes, timeout, basis
/ @eg .checkinputs.resolvepolicy[.checkinputs.readquerypolicy `:scripts/torqconfig/dataaccess/querypolicy.csv;.checkinputs.policyceiling;`mkt_orderbook;`quant]
resolvepolicy:{[policies;caps;table;roles]
    rows:0!select from policies where tablename=table;
    exceptions:select from rows where role in roles;
    p:$[count exceptions;
        `maxrange`requiredfilters`operations`functions`maxrows`maxbytes`timeout`basis!(
            max exceptions`maxrange;
            (inter/)exceptions`requiredfilters;
            distinct raze exceptions`operations;
            $[any 0=count each exceptions`functions;`symbol$();distinct raze exceptions`functions];
            max exceptions`maxrows;max exceptions`maxbytes;max exceptions`timeout;
            first exceptions`basis);
        count d:select from rows where null role;
        `tablename`role _ first d;
        '"querypolicy: ",string[table]," has no query policy",$[count rows;" for your role";""],
            " - it cannot be read through getdata; ask for a row in querypolicy.csv"];
    k:`maxrange`maxrows`maxbytes`timeout;
    @[p;k;&;caps k]}

/ The time a request covers. A date end means the whole of that day, which
/ is how TorQ's own routing reads it.
/ @eg .checkinputs.requestspan[2026.01.01D00:00;2026.01.01D01:00]  ->  0D01:00:00.000000000
/ @eg .checkinputs.requestspan[2026.01.01;2026.01.01]  ->  1D00:00:00.000000000
requestspan:{[s;e] ((`timestamp$e)+$[-14h=type e;1D;0D])-`timestamp$s}

/ Whether a request bound is a real time: not null and not infinite. TorQ's
/ own checks accept 0Np and -0Wp, and either makes requestspan null or wrap
/ negative, which no span limit catches - while getdata reads `time within`
/ such a bound as the table's whole history (#2443).
/ @eg .checkinputs.finitebound each (2026.01.01D00:00;0Np;-0Wp;0Nd;0Wd)  ->  10000b
finitebound:{[x] t:`timestamp$x; not (null t)|(abs `long$t)>=0W-1}

/ Private: whether one getdata filter pair keeps a column to the values it
/ names - (=;v) or (in;v). A not form, a comparison, within and like do not.
narrows:{[pair] any (first pair)~/:(=;in)}

/ The columns a request narrows to named values: those with an = or in
/ filter, and the instrument column when instruments is non-empty. A column's
/ value is a list of pairs or, before TorQ's checkfilters enlists it, one
/ pair - told apart the way checkfilters does.
/ @param instcol the table's instrument column, which `instruments` filters on
/ @param dict the request
/ @return symbols
/ @eg .checkinputs.narrowedcols[`sym;enlist[`filters]!enlist `sym`px!((=;`EURUSD);(>;1.08))]  ->  enlist `sym
narrowedcols:{[instcol;dict]
    f:$[`filters in key dict;dict`filters;()!()];
    pairs:{$[all 0h=type each x;x;enlist x]} each f;
    (`symbol$where any each .checkinputs.narrows each' pairs),
        $[(`instruments in key dict)&0<count dict`instruments;instcol;`symbol$()]}

/ Whether a filter value is data: an atom or a list of one type. A general list - a
/ function and its argument, say - is what a where clause evaluates as an expression,
/ so it would run on the gateway: a filter value is never one.
/ @eg .checkinputs.isdata each (`EURUSD;1.1 1.2;();({1};0))  ->  1110b
isdata:{[v] t:type v; (()~v)|(t within -76 -1)|t within 1 76}

/ Private: refuse a request whose filters carry anything but values. A pair is
/ (op;value) or (not;op;value), the forms narrows reads.
/ @param dict the request
checkvalues:{[dict]
    f:$[`filters in key dict;dict`filters;()!()];
    pairs:{$[all 0h=type each x;x;enlist x]} each f;
    vals:{$[(not)~first x;2_x;1_x]}each'pairs;
    if[count bad:where not all each {all .checkinputs.isdata each x}each' vals;
        '"querypolicy: ",string[dict`tablename],"'s filter on ",(", "sv string bad),
            " holds an expression, not a value - send an atom or a list of one type"];}

/ Private: refuse a request that leaves one of the policy's required
/ columns unfiltered, or filters it without narrowing it. A required filter
/ is there to keep a request to the values it names, so only = or in on the
/ column (or instruments) satisfies it: `sym ne ZZZ` or `sym > `` names the
/ column and still reads every pair (#1254).
/ @param required the policy's requiredfilters
/ @param instcol the table's instrument column, which `instruments` filters on
/ @param dict the request
checkrequired:{[required;instcol;dict]
    t:string dict`tablename;
    filtered:$[`filters in key dict;key dict`filters;`symbol$()],
        $[(`instruments in key dict)&0<count dict`instruments;instcol;`symbol$()];
    if[count missing:required except filtered;
        '"querypolicy: ",t," needs a filter on ",(", "sv string missing),
            $[instcol in missing;" - pass instruments (e.g. `EURUSD) or a filters condition on it";" - add a filters condition on it"]];
    if[count wide:required except narrowedcols[instcol;dict];
        '"querypolicy: ",t," needs ",(", "sv string wide)," narrowed with = or in",
            " - a not, <, >, within or like condition on a required filter still reads every value",
            $[instcol in wide;"; pass instruments (e.g. `EURUSD) or an = or in condition on it";""]];}

/ Check one request against its table's policy, after TorQ's own checks have
/ passed. Refuses with the reason and what to change; returns the request
/ with its timeout capped and the limits the merge is checked against.
/ @param policy what resolvepolicy returned
/ @param instcol the table's instrument column, which `instruments` filters on
/ @param dict the request, as TorQ's checkinputs returned it
/ @return the request, with timeout and querypolicy set
checkrequest:{[policy;instcol;dict]
    t:string dict`tablename;
    if[not all finitebound each dict`starttime`endtime;
        '"querypolicy: ",t," needs a finite starttime and endtime - a null or infinite bound covers the table's whole history"];
    span:requestspan[dict`starttime;dict`endtime];
    / within, not >: a null or negative span is never inside the policy (#2443)
    if[not span within (0D;policy`maxrange);
        '"querypolicy: ",t," allows at most ",string[policy`maxrange]," per request and this one covers ",
            string[span]," - narrow starttime/endtime or split the request"];
    checkvalues dict;
    checkrequired[policy`requiredfilters;instcol;dict];
    / grouping alone returns every row, grouped: still a raw read
    / grouped by the row index, every row is a group of its own: `last per i is the raw table (a unique
    / data column does the same, which only the data could show)
    / an aggregation that returns a list per group (distinct) is no bound on the rows: one group holds a
    / whole column of the window, which maxrows counts as one row (#5)
    listagg:(`aggregations in key dict) and any key[dict`aggregations] in listaggregations;
    op:$[(any`aggregations`timebar in key dict) and not ((`i in raze enlist dict`grouping) or listagg);`aggregate;`raw];
    / a bucket finer than the data's resolution leaves one row per bucket: `last per nanosecond is the
    / raw table; only where raw is not allowed, as elsewhere it gives nothing away (#4)
    if[(op=`aggregate) and (`timebar in key dict) and not `raw in policy`operations;
        if[(timebarspan dict`timebar)<mintimebar;
            '"querypolicy: ",t," allows aggregates and a timebar finer than ",string[mintimebar]," returns almost every row - use a coarser timebar"]];
    if[not op in policy`operations;
        '"querypolicy: ",t," allows ",("|"sv string policy`operations)," and this request is ",string[op],
            $[op=`raw;" - send aggregations, e.g. `max`count!(`price;`sym)";" - drop aggregations, timebar and grouping"]];
    if[(op=`aggregate)&(count policy`functions)&`aggregations in key dict;
        if[count bad:key[dict`aggregations] except policy`functions;
            '"querypolicy: ",t," allows the aggregations ",(", "sv string policy`functions)," - not ",", "sv string bad]];
    dict[`timeout]:$[`timeout in key dict;policy[`timeout]&dict`timeout;policy`timeout];
    dict[`querypolicy]:(`tablename,`maxrows`maxbytes)#(enlist[`tablename]!enlist dict`tablename),policy;
    dict}

/ The check TorQ's checkinputs.csv names for `procs` and defines nowhere
/ (#2): with it missing every request that carried procs - which .uqf.browse
/ always does - threw '.checkinputs.checkprocs. Its description is "Checks the
/ procs is the correct servers": a symbol or list of symbols, each a server type
/ this gateway has. Left out, getdata routes by the table and the time range.
/ Named, they are narrowed to the tiers that hold the table (TorQ's partdict):
/ TorQ splits a request across the named tiers by each one's dates
/ (adjustqueries), and a tier without the table got a mangled leg - a null
/ window, or no table name. A tier that holds the table but none of the window
/ is kept, its leg clipped to nothing (clipqueries): narrowing it away would
/ change the columns - the rdb adds `date` only when read beside another tier.
/ They are named oldest dates first (partdict's order), whatever order the caller
/ used: the answers are joined in this order, and `first`, `last` and a grouping's
/ last row take it as time.
/ @param dict the request
/ @param parameter `procs
/ @return the request, its procs narrowed to the tiers that hold the table, oldest first
checkprocs:{[dict;parameter]
    dict:checktype[-11 11h;dict;parameter];
    p:(),dict parameter;
    if[count bad:p except exec distinct servertype from .gw.servers;
        '`$"checkprocs: no such server type ",(", "sv string bad)];
    pd:.dataaccess.partdict dict;
    if[not count p:(key pd) inter p;
        '`$"checkprocs: ",string[dict`tablename]," is on none of ",", "sv string (),dict parameter];
    dict[parameter]:p;
    dict};

/ Refuse a parameter no policy can see into. Before TorQ's checks, because
/ a sqlquery request returns from them early, unchecked.
checkprohibited:{[dict]
    if[count p:key[dict] inter key prohibitedparams;
        '"querypolicy: ",(", "sv string p)," not allowed for your role - ",prohibitedparams first p];
    dict}

/ The caller's .pm roles: none with .pm off, everything when typed at the
/ gateway's own console.
callerroles:{[] $[0=.z.w;trustedroles;@[{exec role from .pm.userrole where user=x};.z.u;`symbol$()]]}

/ The instrument column for a table, from TorQ's table properties: the one
/ TorQ filters `instruments` on, whatever a request names.
policyinstcol:{[table]
    @[{first exec instrumentcolumn from .checkinputs.tablepropertiesconfig where tablename=x};table;`sym]}

/ The time column a policy's maxrange bounds: the table's primary time
/ column in TorQ's table properties.
policytimecol:{[table]
    @[{first exec primarytimecolumn from .checkinputs.tablepropertiesconfig where tablename=x};table;`time]}

/ Refuse a request that names its own instrument or time column. TorQ
/ ignores a request's instrument column and filters instruments on the
/ table's, so trusting it would let instruments satisfy a required filter on
/ a column that is never filtered (#2593). The span check bounds the primary
/ time column alone: `date reads every row of each day the window touches,
/ and another column is one no policy considered (#2589).
/ @param instcol the table's instrument column
/ @param timecol the table's primary time column
/ @param dict the request
checkcolumns:{[instcol;timecol;dict]
    t:string dict`tablename;
    if[(`instrumentcolumn in key dict)&not instcol~dict`instrumentcolumn;
        '"querypolicy: ",t," filters instruments on ",string[instcol]," - drop instrumentcolumn"];
    if[(`timecolumn in key dict)&not timecol~dict`timecolumn;
        '"querypolicy: ",t," bounds starttime/endtime on ",string[timecol]," - drop timecolumn"];
    dict}

/ The policies this gateway enforces. Read once, as it loads; a missing or
/ malformed file leaves none, which refuses every ordinary request rather
/ than allowing them all.
querypolicies:@[readquerypolicy;querypolicypath;{[e]
    @[{.lg.e[`querypolicy;x]};"no query policies loaded - every ordinary getdata request will be refused: ",e;()];
    `tablename`role xkey flip`tablename`role`maxrange`requiredfilters`operations`functions`maxrows`maxbytes`timeout`basis!
        (`symbol$();`symbol$();`timespan$();();();();`long$();`long$();`timespan$();())}]

/ The browser's policies for the tables the catalog lets it read unbounded:
/ one row each, for browserrole only, from .qcat.unbounded and its reasons.
/ Built per request, so it follows the catalog as loaded, and empty on a
/ gateway without one. A table that already has a policy row keeps it. Each
/ gets a 1-day range, not the ceiling: a table that needs more has its own row.
/ @param policies what readquerypolicy returned
/ @return rows of the same table
/ @eg .checkinputs.unboundedpolicies .checkinputs.querypolicies
unboundedpolicies:{[policies]
    u:@[value;`.qcat.unbounded;{[e] (`symbol$())!()}];
    t:(key u) except exec tablename from policies;
    n:count t;
    `tablename`role xkey flip `tablename`role`maxrange`requiredfilters`operations`functions`maxrows`maxbytes`timeout`basis!(
        t;n#browserrole;n#1D;n#enlist`symbol$();n#enlist policyoperations;n#enlist`symbol$();
        n#browsermaxrows;n#policyceiling`maxbytes;n#0D00:00:30;
        {"browsable unbounded: ",x} each u t)}

/ Every policy in force: the file's, and the browser's for unbounded tables.
/ @return the keyed policies
allpolicies:{[] querypolicies,unboundedpolicies[querypolicies]}

/ What the caller's getdata requests on a table are held to - so a refusal
/ can be understood without reading the file.
/ @eg .checkinputs.querypolicyfor `mkt_orderbook
querypolicyfor:{[table]
    r:callerroles[];
    $[any r in trustedroles;`trusted;resolvepolicy[allpolicies[];policyceiling;table;r]]}

/ Only on a gateway that has TorQ's checkinputs: this file is also loaded by
/ its tests, in a process with none of TorQ.
if[(not ()~key`.checkinputs.checkinputs)&not`querypolicywrapped in key`.checkinputs;
    checkinputs:{[f;dict]
        if[99h<>type dict;:f dict];
        r:callerroles[];
        if[any r in trustedroles;:f dict];
        c:policyinstcol dict`tablename;
        dict:f checkprohibited checkcolumns[c;policytimecol dict`tablename] dict;
        checkrequest[resolvepolicy[allpolicies[];policyceiling;dict`tablename;r];c;dict]}[checkinputs];
    querypolicywrapped:1b]

\d .dataaccess

/ The merged result against the policy's row and byte limits. After the
/ merge, so the limits are on what the client would receive; a refusal
/ reaches the client as the gateway's "failed to apply join function"
/ error, carrying this message.
/ @param limits tablename, maxrows and maxbytes
/ @param res the merged result
/ @return res, unchanged, when it fits
checkresponsesize:{[limits;res]
    t:string limits`tablename;
    if[(n:count res)>limits`maxrows;
        '"querypolicy: ",t," returns at most ",string[limits`maxrows]," rows and this result has ",string[n],
            " - narrow the time range, add filters, or aggregate"];
    if[(b:-22!res)>limits`maxbytes;
        '"querypolicy: ",t," returns at most ",string[limits`maxbytes]," bytes and this result is ",string[b],
            " - ask for fewer columns or a shorter time range"];
    res}

/ The window a request asked for, as timestamps: a date end is the whole of that day. A
/ datetime is cast like a timestamp.
/ @eg .dataaccess.askedwindow[2026.01.01;2026.01.02]  ->  2026.01.01D00:00:00.000000000 2026.01.02D23:59:59.999999999
askedwindow:{[s;e] (`timestamp$s;$[-14h=type e;-1+`timestamp$e+1;`timestamp$e])}

/ Each leg of a request TorQ splits across tiers, clipped to the window asked for. TorQ's
/ adjustqueries starts the first leg at that tier's first partition and the last at its
/ first midnight - a timestamp starttime is never applied - so the policy checked one span
/ and the HDB was read for its whole history.
/ .
/ The hdb and the rdb are split where the plant's first day that only the rdb holds begins
/ (partdict), not at that date's midnight and not at all for a window of dates: at the end
/ of a day both tiers hold it until the rdb drops it, and each row is read once throughout.
/ @param options the request, as checkinputs returned it
/ @param part the dates each tier is read for, (first;last), as partdict returned them
/ @param r what adjustqueries returned: the request, or a dictionary of one per tier
/ @return r, each leg's starttime and endtime inside the asked window. A leg the window
/   misses reads `nothing`, as a backend refuses a starttime after its endtime
clipqueries:{[options;part;r]
    if[not (type options`starttime) in -12 -14 -15h; :r];
    w:askedwindow . options`starttime`endtime;
    / one tier: a date's end is the last instant of its day, where TorQ reads on to the next midnight's row
    if[2>count options`procs; :$[-14h=type options`endtime; @[r;`starttime`endtime;:;w]; r]];
    r:(raze key r)!value r;  / TorQ keys each leg by a one-item list
    bounds:{askedwindow . x`starttime`endtime} each r;
    primary:$[`timecolumn in key options; options[`timecolumn]~.checkinputs.policytimecol options`tablename; 1b];
    if[primary and (all `hdb`rdb in key r) and -14h=type first part`rdb;
        s:.uqf.plant_day_start first part`rdb;
        bounds[`hdb`rdb]:((w 0;s-1);(s;w 1))];
    {[w;q;b] b:(w[0]|b 0;w[1]&b 1); @[q;`starttime`endtime;:;$[b[0]>b 1; 2#nothing; b]]}[w]'[r;bounds]}

/ An instant no table holds a row at.
nothing:1800.01.01D00:00:00

/ The plant's days a window touches, which are what the tiers' dates are: a stack that rolls
/ at 17:00 holds its evening under the next date, and TorQ's attributesrouting takes the
/ calendar's.
/ @return the request with starttime and endtime as dates
plantwindow:{[options]
    if[not (type options`starttime) in -12 -14 -15h; :options];
    @[options;`starttime`endtime;:;.uqf.plant_day each askedwindow . options`starttime`endtime]}

/ The tiers' answers as one table. When every tier answers with the same columns this is `raze`. When they differ - a live schema change
/ gave the RDB a column the HDB has not got yet (or the HDB has it from today's partition and an older one does not) - `raze` of tables
/ with different columns is a list of dictionaries, not a table, and no error: `uj` unions the columns and pads the rows with nulls.
/ @param res the answers, one per tier
/ @return the rows of every tier as one table (what raze returns when the answers are not all tables)
.uqf.tiermerge:{[res]
    / a table, or a KEYED table (a grouping query with no aggregates): not a plain dictionary, which raze joins as it always did
    tab:{$[99h=type x; 98h=type key x; 98h=type x]};
    if[not all tab each res; :raze res];
    / a tier that answered no rows adds nothing: its columns (a live column change the HDB has not got yet, or the other way) must not add columns or
    / reorder the rows of those that did
    ne:res where 0<count each res;
    / keyed answers with different columns: `raze` of them is a dictionary of dictionaries; `uj` unions them, and where it cannot (key types differ) the old raze stands
    $[1<count distinct cols each ne; $[all 98h=type each ne; (uj/) ne; @[(uj/);ne;{[r;e] e; raze r}[res]]]; count ne; raze ne; (uj/) res]}

/ An aggregate no two partial answers combine into - a median, an aggregate of a grouping's
/ own `freeformcolumn` - is right only for a group ONE tier answered. TorQ razes the tiers'
/ answers, and razing keyed tables keeps the last tier's: every aggregate of the request was
/ then today's alone. Refused by name, as `uqs query` refuses the same join (#3508).
/ Grouped by `date` no group is on two tiers, so nothing is refused there. Ungrouped, a tier
/ that holds no row of the window still answers one, a null: `tierrows says so (askrows).
/ @param options the request
/ @param res the tiers' answers
/ @throws error naming the table, and what to change
checkmergeable:{[options;res]
    if[not any `aggregations`freeformcolumn in key options; :(::)];
    k:$[all 99h=type each res; raze {flip value flip key x} each res;
        `aggregations in key options; raze (count each res)#\:0;
        ()];
    if[(count k)>count distinct k;
        '"querypolicy: ",string[options`tablename]," cannot join ",
            $[count b:$[`aggregations in key options;key options`aggregations;`symbol$()] except key aggadjust; (", "sv string b)," over"; "this aggregate over"],
            " ",(" and "sv string (),options`procs)," - each tier holds only its own days' share of a group; ",
            $[`freeformcolumn in key options; "ask for it with aggregations, "; ""],"group by date, or ask one tier (procs)"];}

/ While the WDB's reload runs (.gw.eod) TorQ holds a request for two tiers until reloadend, but it was split on
/ arrival: the hdb was told to stop before the day that ended, and the rdb has dropped it by then - the day was
/ missing with no error, as it was from a request routed to the rdb alone. Refused in the words TorQ's own
/ synchronous path uses, which a client reads as `ask again`. A window without that day is answered as it was.
/ @param options the request: its starttime and endtime
/ @param part the dates of each tier, as partdict returned them
/ @param tiers those the request is for
/ @throws error naming the table, while the day it asks for changes hands
refusehandover:{[options;part;tiers]
    if[not 1b~@[value;`.gw.eod;0b]; :(::)];
    if[(not `rdb in tiers) or not (type options`starttime) in -12 -14 -15h; :(::)];
    if[not -14h=type ended:first part`rdb; :(::)];
    days:.uqf.plant_day each askedwindow . options`starttime`endtime;
    if[not ended within days; :(::)];
    said:"querypolicy: ",string[options`tablename]," - unable to query multiple servers during eod reload: ",
        string[ended]," is being saved, ask again in a moment";
    / a caller waiting on an async request, which TorQ would have answered, is told too
    if[not @[{.gw.call x};.z.w;1b]; @[neg .z.w;.gw.errorprefix,said;()]];
    'said}

/ Private: the count that rides with ungrouped aggregates the tiers' answers cannot be reduced from.
tierrows:`tierrows

/ Private: whether a request is one: aggregates with no group, one of them not reducible.
irreducible:{[options]
    $[not `aggregations in key options; 0b; any `grouping`timebar`freeformby in key options; 0b;
        not all key[options`aggregations] in key aggadjust]}

/ Private: ask each tier how many rows it answers from, beside the aggregates themselves.
/ @param r the request of each tier
askrows:{[options;r]
    if[(2>count options`procs) or not irreducible options; :r];
    c:first (raze/) value options`aggregations;
    {[c;q] a:q`aggregations; @[q;`aggregations;:;((key a),tierrows)!(value a),enlist enlist c]}[c] each r}

/ Private: the answers of the tiers that hold rows (the first, when none does), without that count.
heldrows:{[options;res]
    if[not irreducible options; :res];
    n:{[t] last value first t} each res;
    {[t] (-1_cols t)#t} each $[any 0<n; res where 0<n; 1#res]}

/ TorQ splits an aggregate across tiers into parts each tier can answer (aggadjust) and
/ reduces the parts (mapaggregate). Its avg, var, dev, cov and cor divided by a count that
/ includes nulls, which q's own leave out; its wavg failed; its first and last took a tier
/ that holds no row for one. These are the entries that replace them. `nonnull, `sumpair,
/ `avgpair and `varpair are parts scripts/torqcode/handlers/dataaccess.q teaches the tiers.
/ A variance is reduced as the tiers' own plus the spread of their means, not from a sum of
/ squares, which rounds a price's small variance away.

/ Private: the parts of a one-column aggregate.
/ @param fs the parts
/ @param x the column
onecol:{[fs;x]
    if[not -11h=type x; '"aggregations: ",(string first fs)," takes one column at a time"];
    flip(fs;count[fs]#x)}

/ Private: a two-column aggregate's columns, or a refusal: a bare `size`px reads as two columns, one at a time.
twocol:{[f;x]
    if[not 2=count x; '"aggregations: ",string[f]," takes pairs of columns - (enlist `",string[f],")!enlist enlist `size`px"];
    x}

/ Private: a covariance's parts.
covparts:{[x] (`cov`nonnull`avgpair,\:enlist enlist x),enlist(`avgpair;enlist reverse x)}

/ What each tier is asked for in place of an aggregate, as aggadjust holds it.
tierparts:`avg`var`dev`first`last`wavg`cov`cor!(
    onecol[`avg`nonnull];
    onecol[`var`avg`nonnull];
    onecol[`var`avg`nonnull];
    onecol[`first`count];
    onecol[`last`count];
    {`wsum`sumpair,\:enlist enlist twocol[`wavg;x]};
    {covparts twocol[`cov;x]};
    {covparts[twocol[`cor;x]],((`varpair;enlist x);(`varpair;enlist reverse x))})

/ Private: a part's column in the razed answers. x is a column as TorQ names it in a
/ result (`px is "Px"), or a pair of them.
partname:{[f;x] `$f,raze x}

/ Private: the parse tree of a variance or covariance over the tiers, from each one's own
/ over n values and its mean(s) of them.
spread:{[n;own;mx;my] (%;(+;(wsum;n;own);(sum;(*;n;(*;(-;mx;(wavg;n;mx));(-;my;(wavg;n;my))))));(sum;n))}
varover:{[x] spread[partname["nonnull";x];partname["var";x];m;m:partname["avg";x]]}
covover:{[x] spread[partname["nonnull";x];partname["cov";x];partname["avgpair";x];partname["avgpair";reverse x]]}
varpairover:{[x;y] spread[partname["nonnull";x];partname["varpair";y];m;m:partname["avgpair";y]]}

/ Private: the first or last answer among the tiers that hold a row for it.
heldover:{[f;x] (value f;(@;partname[f;x];(where;(<;0;partname["count";x]))))}

/ How the parts are reduced, each a parse tree over the razed answers.
tierreduce:`avg`var`dev`first`last`wavg`cov`cor!(
    {[x] (wavg;partname["nonnull";x];partname["avg";x])};
    varover;
    {[x] (sqrt;varover x)};
    heldover["first"];
    heldover["last"];
    {[x] (%;(sum;partname["wsum";x]);(sum;partname["sumpair";x]))};
    covover;
    {[x] (%;covover x;(sqrt;(*;varpairover[x;x];varpairover[x;reverse x])))})

/ Several tiers' rows, in time order. Each tier's rows arrive in its own order and the
/ tiers in the order they were named, so a cap (sublist) applied to the bare raze kept the
/ RDB's rows and then the HDB's oldest: not a slice of the result. An ordering the caller
/ asked for is TorQ's to apply, and a result without the time column is left as it is.
/ @param options the request
/ @param r the razed rows
/ @return r, sorted on the table's time column where it has one
timeordered:{[options;r]
    c:$[`timecolumn in key options;options`timecolumn;.checkinputs.policytimecol options`tablename];
    $[(98h=type r) and (c in cols r) and not `ordering in key options; c xasc r; r]}

if[(not ()~key`.dataaccess.autojoin)&not`querypolicywrapped in key`.dataaccess;
    adjustqueries:{[f;options;part] if[1<count options`procs; refusehandover[options;part;options`procs]]; askrows[options;clipqueries[options;part;f[options;part]]]}[adjustqueries];
    attributesrouting:{[f;options;part]
        tiers:f[$[-14h=type first first value part; plantwindow options; options];part];
        refusehandover[options;part;tiers];
        tiers}[attributesrouting];
    / enlisted: TorQ's razeresults razes again, and raze of a bare table is not that table
    razeresults:{[f;options;res] res:heldrows[options;res]; checkmergeable[options;res]; f[options;enlist timeordered[options;.uqf.tiermerge res]]}[razeresults];
    aggadjust,:tierparts;
    / TorQ's entries answer a one-item dictionary, the result's column and its tree
    mapaggregate,:key[tierreduce]!{[f;tree] {[f;tree;x] enlist[partname[f;x]]!enlist tree x}[f;tree]}'[string key tierreduce;value tierreduce];
    / .uqf.browse_reply is built for every read .uqf.browse sends (.uqf.browsing), the trusted
    / login's too: getdata defers the reply (-30!) and sends this, so browse's own value never
    / reaches the client (#3)
    autojoin:{[f;options]
        j:f options;
        lim:$[`querypolicy in key options;options`querypolicy;()];
        b:1b~@[value;`.uqf.browsing;0b];
        if[not b or count lim; :j];
        {[lim;b;since;o;j;r]
            r:j r;
            if[count lim; r:checkresponsesize[lim;r]];
            $[b;.uqf.browse_reply[r;o`sublist;since];r]}[lim;b;@[value;`.uqf.browsed_since;0Np];options;j]}[autojoin];
    querypolicywrapped:1b]

\d .
