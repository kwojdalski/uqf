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
/ on floats, where `in` is exact.
/ @eg .uqf.like_eq[1.13 1.1300000000000001 1.2;enlist 1.13]  ->  110b
like_eq:{[c;v] (count[c]#0b)|any c=/:v}

/ A where clause list with those on column c first, each side in its own order.
/ @eg .uqf.clauses_first[`sym;((within;`time;0 1);(>=;`sym;1);(<;`sym;2))]  ->  ((>=;`sym;1);(<;`sym;2);(within;`time;0 1))
clauses_first:{[c;clauses] on:c~/:clauses[;1]; clauses[where on],clauses where not on}

/ Private: the first of two columns, null where the second is.
paired:{[x] (+;x 0;(*;0;x 1))}

/ The aggregates a tier runs otherwise than by q's function of that name, as parse trees
/ of their columns. `nonnull (the values that are there; of a pair, both), `sumpair,
/ `avgpair and `varpair (the sum, mean and variance of the first where the second is there
/ too) are the parts the gateway asks for. `cov and `cor are here because KDB-X, over
/ several partitions, divides theirs by a count that includes nulls.
tier_aggregates:`nonnull`sumpair`avgpair`varpair`cov`cor!(
    {[x] (sum;(not;(null;$[1=count x; first x; paired x])))};
    {[x] (sum;paired x)};
    {[x] (avg;paired x)};
    {[x] (var;paired x)};
    {[x] (cov;paired x;paired reverse x)};
    {[x] (cor;paired x;paired reverse x)})

/ Correct TorQ's data-access code, once it is loaded.
correct_dataaccess:{[]
    if[1b~@[value;`.uqf.dataaccess_corrected;0b]; :(::)];
    .queryorder.reorderbyattr:{[queryparams;clauses]
        $[count clauses; .uqf.clauses_first[.checkinputs.gettableproperty[queryparams;`attributecolumn];clauses]; clauses]};
    .queryorder.splitquerybysym:{[f;query] $[1=sum (in;`sym)~/:2#'query 2; f query; enlist query]}[.queryorder.splitquerybysym];
    .eqp.extracteachaggregation:{[f;func;columns;deftime]
        if[not func in key .uqf.tier_aggregates; :f[func;columns;deftime]];
        (`$string[func],3_string first f[`sum;columns;deftime];.uqf.tier_aggregates[func] (),columns)}[.eqp.extracteachaggregation];
    .schema.validfuncs:distinct .schema.validfuncs,key tier_aggregates;
    .schema.returnone,:`nonnull`sumpair`avgpair`varpair;
    .schema.allowedops,:like_eq;
    .schema.allowednot,:like_eq;
    .uqf.dataaccess_corrected:1b;}

\d .

if[(not ()~key`.dataaccess.init) and not 1b~@[value;`.uqf.init_wrapped;0b];
    .dataaccess.init:{[f;p]
        .proc.loaddir getenv[`KDBCODE],"/dataaccess";
        .uqf.correct_dataaccess[];
        f p}[.dataaccess.init];
    .uqf.init_wrapped:1b]
