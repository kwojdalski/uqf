/ scripts/torqcode/handlers/dataaccess.q - TorQ's data-access API (getdata),
/ corrected on every process that serves it: the rdb, the hdb and the gateway.
/ .
/ WHAT IS WRONG UPSTREAM.
/   .queryorder.reorderbyattr moves the filters on a table's attribute column
/   to the front by assigning clauses to positions that repeat when there are
/   two of them, so one of two conditions on `sym` was dropped without a word:
/   `sym >= EUR` and `sym < EV` read every sym from EUR on.
/   .queryorder.splitquerybysym runs a request grouped by sym once per value of
/   its `sym in` filter. With two such filters it wrote both at one position.
/   getdata gives an rdb's rows, read beside the hdb's, the date .rdb.rdbpartition
/   holds. From the plant's roll until the WDB's reload it holds two, and every
/   such read failed with 'length.
/   Dates are the calendar's where a stack that rolls at another hour files a row
/   under the plant's day (.eodtime), so its evening rows were on no tier's side.
/ .
/ THE FIX, HERE, without editing the vendored tree: reorderbyattr is replaced
/ and splitquerybysym left out where it cannot split. tests/q/test_torq_dataaccess.q
/ pins the vendored text of each, so a new TorQ says to look here again.
/ .
/ It also teaches the tiers the partial aggregates the gateway's reductions
/ need (tierparts in gateway/querypolicy.q), and the gateway's filter check
/ the one operator .uqf.browse adds.
/ .
/ HOW IT LOADS. torq.q loads KDBSERVCODE/handlers after all library code, on
/ every process. TorQ loads its getdata code later, in .dataaccess.init, which
/ runs on a process's first connection; this wraps init to load that code first
/ (loaddir skips it the second time) and correct it before anyone can call it.

\d .uqf

/ Whether each value of c equals one of v as `=` has it: with q's comparison tolerance
/ on floats, where `in` is exact. A value within the tolerance of any of v is within it of the
/ nearest one below or above, so each is held to its neighbors in v sorted: comparing with
/ every one of v held a byte a row for each.
/ @eg .uqf.like_eq[1.13 1.1300000000000001 1.2;enlist 1.13]  ->  110b
like_eq:{[c;v]
    s:asc v where not null v;
    at:(`float$s) bin `float$c;
    near:(c=s at)|(c=s at+1)|c=s at-1;
    / a null equals a null alone; an index past either end of s reads as one
    ?[null c;any null v;near]}

/ A where clause list with those on column c first, each side in its own order.
/ @eg .uqf.clauses_first[`sym;((within;`time;0 1);(>=;`sym;1);(<;`sym;2))]  ->  ((>=;`sym;1);(<;`sym;2);(within;`time;0 1))
clauses_first:{[c;clauses] on:c~/:clauses[;1]; clauses[where on],clauses where not on}

/ Private: the first of two columns, null where the second is.
paired:{[x] (+;x 0;(*;0;x 1))}

/ Private: what replaces .queryorder.reorderbyattr, and says that TorQ's code is corrected.
attribute_first:{[queryparams;clauses]
    $[count clauses; clauses_first[.checkinputs.gettableproperty[queryparams;`attributecolumn];clauses]; clauses]}

/ The aggregates a tier runs otherwise than by q's function of that name, as parse trees
/ of their columns. `nonnull (the values that are there; of a pair, both), `sumpair,
/ `avgpair and `varpair (the sum, mean and variance of the first where the second is there
/ too) are the parts the gateway asks for. `cov and `cor are here because KDB-X, over
/ several partitions, divides theirs by a count that includes nulls. `tierrows (how many
/ rows it answers from) is asked beside an aggregate no two tiers combine into.
tier_aggregates:`tierrows`nonnull`sumpair`avgpair`varpair`cov`cor!(
    {[x] (count;first x)};
    {[x] (sum;(not;(null;$[1=count x; first x; paired x])))};
    {[x] (sum;paired x)};
    {[x] (avg;paired x)};
    {[x] (var;paired x)};
    {[x] (cov;paired x;paired reverse x)};
    {[x] (cor;paired x;paired reverse x)})

/ The date the plant files an instant under, as .eodtime.getday has it: the roll zone's day,
/ rolltimeoffset after its midnight. `time` is stamped in the data zone.
/ @param t a time column's values: timestamps, or datetimes
/ @return their dates
/ @eg .uqf.plant_day 2026.01.01D23:59:59.999999999 2026.01.02D00:00:00  ->  2026.01.01 2026.01.02
plant_day:{[t]
    t:`timestamp$t;
    if[not .eodtime.datatimezone=.eodtime.rolltimezone; t:.tz.ttz[.eodtime.rolltimezone;.eodtime.datatimezone;t]];
    `date$t-.eodtime.rolltimeoffset}

/ The first instant the plant files under a date, stamped as `time` is.
/ @eg .uqf.plant_day_start 2026.01.02  ->  2026.01.02D00:00:00.000000000
plant_day_start:{[d]
    t:.eodtime.rolltimeoffset+`timestamp$d;
    $[.eodtime.datatimezone=.eodtime.rolltimezone; t; .tz.ttz[.eodtime.datatimezone;.eodtime.rolltimezone;t]]}

/ Private: getdata on an rdb. TorQ adds `date` by a functional update whose value is
/ .rdb.rdbpartition, so for the call that holds the expression of each row's own day.
/ @param f TorQ's getdata
/ @param request the request, or one per process type
rdb_getdata:{[f;request]
    q:$[`rdb in key request; request`rdb; request];
    tc:@[.checkinputs.getdefaulttime;q;{[q;e] e; q`timecolumn}[q]];
    was:.rdb.rdbpartition;
    .rdb.rdbpartition:enlist (plant_day;tc);
    r:@[{[f;x] (1b;f x)}[f];request;{[e] (0b;e)}];
    .rdb.rdbpartition:was;
    $[first r; last r; 'last r]}

/ Private: an rdb has no date column, and TorQ reads `date` as `time.date`, the calendar's.
/ @param part which of the query's parts names it: `grouping or `columns
rdb_date:{[part;f;request;query]
    r:f[request;query];
    d:r part;
    tc:.checkinputs.getdefaulttime request;
    k:`$string[tc],".date";
    if[$[99h=type d; k in key d; 0b]; r[part]:(key d)!{[k;tc;x] $[x~k; (plant_day;tc); x]}[k;tc] each value d];
    r}

/ Private: the partitions an hdb reads for a window: the plant's days it touches.
hdb_partitions:{[f;tab;window;proctype;timecolumn]
    if[not `date~@[value;`.Q.pf;`]; :f[tab;window;proctype;timecolumn]];
    ends:last window;
    plant_day each (first window;$[-14h=type ends; -1+`timestamp$ends+1; ends])}

/ Correct TorQ's data-access code, once it is loaded.
correct_dataaccess:{[]
    if[attribute_first~.queryorder.reorderbyattr; :(::)];
    .queryorder.reorderbyattr:attribute_first;
    .queryorder.splitquerybysym:{[f;query] $[1=sum (in;`sym)~/:2#'query 2; f query; enlist query]}[.queryorder.splitquerybysym];
    .eqp.extracteachaggregation:{[f;func;columns;deftime]
        if[not func in key .uqf.tier_aggregates; :f[func;columns;deftime]];
        (`$string[func],3_string first f[`sum;columns;deftime];.uqf.tier_aggregates[func] (),columns)}[.eqp.extracteachaggregation];
    if[`rdb=@[value;`.proc.proctype;`];
        @[`.;`getdata;rdb_getdata];
        .eqp.extractgrouping:rdb_date[`grouping;.eqp.extractgrouping];
        .eqp.extractcolumns:rdb_date[`columns;.eqp.extractcolumns]];
    .dacustomfuncs.partitionrange:hdb_partitions[.dacustomfuncs.partitionrange];
    .schema.validfuncs:distinct .schema.validfuncs,key tier_aggregates;
    .schema.returnone,:key tier_aggregates;
    .schema.allowedops,:like_eq;
    .schema.allowednot,:like_eq;}

\d .

if[(not ()~key`.dataaccess.init) and not 1b~@[value;`.uqf.init_wrapped;0b];
    .dataaccess.init:{[f;p]
        .proc.loaddir getenv[`KDBCODE],"/dataaccess";
        .uqf.correct_dataaccess[];
        f p}[.dataaccess.init];
    .uqf.init_wrapped:1b]
