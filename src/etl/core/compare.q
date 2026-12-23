/ compare.q - one table on two endpoints, compared: its schema, a bounded
/ sample of its rows paired by the table's key, and its publication coverage
/ (.qetl.compare, #2033).
/ .
/ Validating local processing against production meant collecting both sides
/ by hand. `uqs data diff` reaches each side's gateway - this machine's stack,
/ or a deploy target through an ssh tunnel - and hands this file the two
/ addresses. Everything that decides what the comparison SAYS is here, in q:
/ which rows are read, how a filter's text becomes a typed value, how rows
/ are paired, what counts as a difference, and the six outcomes. uqs opens
/ the tunnels and prints; the frontend asks uqs; neither holds a rule.
/ .
/ NOTHING HERE IS A SECOND CONTRACT. Each side is read through what the
/ stack already serves:
/   schema    `meta` on the RDB, routed by the gateway (.gw.syncexec) - what
/             the frontend's catalog reads
/   rows      .uqf.browse on the gateway, under the caller's query policy
/             (scripts/torqcode/gateway/browse.q) - the frontend's /query
/   coverage  .qetl.coverage.claims on the gateway, composed and gapped with
/             .qetl.coverage.compose and .gaps - the frontend's /coverage
/ and rows are paired with .qetl.verify.compare_rows, on the row key and the
/ equivalence basis the table's producers declare (.qetl.verify.producers,
/ .qetl.plant.equivalence) - the rule `uqs job check` holds producers to.
/ .
/ A SAMPLE IS NOT THE TABLE. Each side is read to at most `limit` rows. A read
/ that stopped there is TRUNCATED: rows past the cut were never compared, and
/ because each side cut at its own place, a key the other side's sample lacks
/ says nothing - it may simply lie past that side's cut. So in a truncated
/ comparison only paired rows are judged, and the keys a CUT side lacks are
/ counted as unpaired, not reported missing. A side read whole lacks a key for
/ certain, so a key the cut side holds and it lacks is a real difference (an
/ empty side against a full one is never equal). `equal_in_sample` is
/ the only "equal" there is, and its label says whether every row in the
/ window was read or only a sample - never that the tables are equal.
/ .
/ A TABLE WITH NO KEY CANNOT BE JUDGED FROM A CUT SAMPLE (#2065). Its rows
/ are matched whole, so a row whose value changed is not "changed" but one
/ row on each side alone - exactly what a truncated comparison discards as
/ unpaired. Pairing by position or by `time` is no remedy: `time` is stamped
/ on receipt, so the two environments' samples are cut at different rows and
/ share no common prefix. Such a comparison is `not_comparable`, never
/ `equal_in_sample`, however many rows differ. Read it whole (narrow the
/ window, raise the limit) or declare a key.
/ .
/ THE OUTCOMES, first that applies:
/   endpoint_unavailable  a side could not be reached or did not answer
/   missing_table         a side has no such table
/   differs               the schemas differ, the published coverage differs
/                         (one side has published part of the window the
/                         other has not), or the rows differ
/   not_comparable       the table declares no row key and a sample was cut,
/                         so no row could be judged (see above)
/   incomplete_coverage   both sides agree, but neither has published the
/                         whole window, so nothing past their coverage was
/                         compared
/   equal_in_sample       nothing differs in what was read
/ .
/ `time` is the destination's own (the tickerplant stamps it on receipt), so
/ it is left out of the value comparison - two environments receive the same
/ row at different times - but it is what a window is read by, as the plant
/ reads every table (.qetl.plant.time_column).

\d .

/ The outcomes a comparison reaches, in the order they are decided.
/ @eg .qetl.compare.outcomes  ->  `endpoint_unavailable`missing_table`differs`not_comparable`incomplete_coverage`equal_in_sample
.qetl.compare.outcomes:`endpoint_unavailable`missing_table`differs`not_comparable`incomplete_coverage`equal_in_sample

/ The tiers a sample is read from.
.qetl.compare.tiers:`rdb`hdb

/ A filter's operator, as typed, and the .uqf.browse operator it is.
.qetl.compare.ops:(enlist "=";"!=";enlist "<";"<=";enlist ">";">=")!`eq`ne`lt`le`gt`ge

/ How long opening a side may take, in milliseconds.
.qetl.compare.open_timeout:10000

/ The program the RDB runs for a table's schema: its columns and their types,
/ or nothing when it has no such table. Sent as text, with the table as its
/ argument, so a TorQ tier's `value` applies it (see the frontend's queries.py).
.qetl.compare.meta_program:"{[tn] $[tn in tables[]; select c, t from 0!meta tn; ()]}"

/ ------------------------------------------------------------ FILTERS

/ A filter as typed - COLUMN OP VALUE, e.g. sym=EURUSD, px>=1.1,
/ sym=EURUSD,GBPUSD (a list: = is in, != not in) - split into its parts.
/ @param f the filter's text
/ @return a dict column (symbol), op (a .uqf.browse operator), values (the
/   value texts; more than one only for = and !=)
/ @throws error naming the filter when it is not COLUMN OP VALUE
/ @eg .qetl.compare.parse_filter["sym=EURUSD,GBPUSD"]`op  ->  `in
.qetl.compare.parse_filter:{[f]
    f:(),f;
    i:first where f in "=!<>";
    if[null i; '"filter ",f,": expected COLUMN OP VALUE, e.g. sym=EURUSD - OP one of = != < <= > >="];
    / the whole run of operator characters, so `<>` is refused as itself, not read as `<` of a value ">x" (#3499)
    r:(i _ f) in "=!<>";
    w:$[all r; count r; first where not r];
    op:f i+til w;
    o:.qetl.compare.ops op;
    if[null o; '"filter ",f,": ",op," is not an operator - one of = != < <= > >="];
    c:`$i#f;
    parts:"," vs (i+w)_f;
    if[(null c) or any 0=count each parts; '"filter ",f,": expected COLUMN OP VALUE, e.g. sym=EURUSD"];
    if[(1<count parts) and not o in `eq`ne; '"filter ",f,": only = and != take a list of values"];
    `column`op`values!(c;$[(`eq=o) and 1<count parts; `in; o];parts)}

/ One filter value's text as the type its column holds - the value /query's
/ filter means (#2472): a timespan given as digits is a count of nanoseconds,
/ the form the frontend sends one in (q's "N"$ reads "1234" as 12:34); a
/ timestamp goes through .qetl.coerce.to_timestamp, so a Z or +hh:mm offset
/ is applied ("P"$ drops or refuses it); a char is exactly one character; a
/ boolean is true, false, 1 or 0 and a byte two hex digits (#2872): "B"$ reads
/ "true" as 0b and "X"$ reads "zz" as 0x00, and neither type has a null to
/ refuse them by. A number goes through .qetl.coerce.to_long or to_float and a
/ date through to_date_as_midnight, so "--5", an overflow to infinity and a
/ slashed date are refused, not read as 5, 0w and a guessed day; a time of day
/ past 23:59 is refused, where "T"$"25:00:00" reads it (#3195). A timespan
/ not in digits, and a time, minute or second, go through to_timespan, a
/ datetime through to_timestamp, and 0W of a short, int or long is refused
/ as an overflow (#3389).
/ @param ty the column's meta type character
/ @param v the value's text
/ @return the typed atom
/ @throws error when the column is nested, or the text is not one of its type
/ @eg .qetl.compare.typed["f";"1.5"]  ->  1.5
/ @eg .qetl.compare.typed["n";"1234"]  ->  0D00:00:00.000001234
/ @eg .qetl.compare.typed["b";"true"]  ->  1b
/ @eg .qetl.compare.typed["p";"2026-09-13T06:00:00+02:00"]  ->  2026.09.13D04:00:00.000000000
.qetl.compare.typed:{[ty;v]
    / a nested column reports " " while empty and an upper-case letter once it has rows (#3499)
    if[(ty=" ") or ty in .Q.A; '"a nested column cannot be filtered on"];
    if[(ty="c") and not 1=count v; '"\"",v,"\" is not a ",.qetl.verify.type_name ty];
    d:$["-"=first v; 1_v; v];
    if[(ty="b") and not (lower v) in ("true";"false";enlist "1";enlist "0");
        '"\"",v,"\" is not a ",.qetl.verify.type_name ty];
    if[(ty="x") and not (2=count v) and all (lower v) in .Q.n,"abcdef";
        '"\"",v,"\" is not a ",.qetl.verify.type_name ty];
    a:$[ty="s"; `$v;
        ty="c"; first v;
        ty="b"; (lower v) in ("true";enlist "1");
        ty="p"; .qetl.coerce.to_timestamp v;
        ty="z"; ty$.qetl.coerce.to_timestamp v;
        ty="d"; "d"$.qetl.coerce.to_date_as_midnight v;
        (ty="n") and (0<count d) and all d in .Q.n; "n"$"J"$v;
        ty="n"; $["-"=first v; neg; ::] .qetl.coerce.to_timespan d;
        ty in "tuv"; .qetl.compare.clock[ty;v;d];
        (ty in "hij") and null .qetl.coerce.to_long v; 0N;
        (ty in "ef") and null .qetl.coerce.to_float v; 0n;
        (upper ty)$v];
    if[(not ty in "sc") and null a; '"\"",v,"\" is not a ",.qetl.verify.type_name ty];
    / $[], not `and`: q's `and` evaluates both sides, and abs of a date is 'type
    if[$[ty in "ef"; 0w=abs a; ty in "hij"; a in (neg w;w:ty$0W); ty in "uvt"; not a within (0;-1+`long$ty$1D); 0b];
        '"\"",v,"\" is not a ",.qetl.verify.type_name ty];
    a}

/ Private: a time of day's text as a time, minute or second (ty), through
/ .qetl.coerce.to_timespan (#3389): "T"$ read "1.5" as 01:00:00.500, and a
/ value finer than the type - 09:30:15 for a minute - is refused, not cut.
/ @private
.qetl.compare.clock:{[ty;v;d]
    s:.qetl.coerce.to_timespan d;
    if[(null s) or "D" in d; :ty$0N];
    if[not s=`timespan$ty$s; :ty$0N];
    $["-"=first v; neg; ::] ty$s}

/ The filters as .uqf.browse takes them, each value typed by its column.
/ @param m the table's schema: a table c, t
/ @param fs the parsed filters (parse_filter)
/ @return (columns;operators;values)
/ @throws error naming a column the table does not have, or a value its type refuses
/ @eg first .qetl.compare.browse_filters[([] c:enlist `sym; t:enlist "s");enlist .qetl.compare.parse_filter "sym=EURUSD"]  ->  enlist `sym
.qetl.compare.browse_filters:{[m;fs]
    types:exec c!t from m;
    one:{[types;f]
        c:f`column;
        if[not c in key types; '"filter on ",string[c],": no such column"];
        vals:.[{[ty;texts] .qetl.compare.typed[ty] each texts};(types c;f`values);{[c;e] '"filter on ",string[c],": ",e}[c]];
        / chars as a vector would reach browse as a guid's text ("G"$): != takes one char at a time, and = a list cannot be said
        if[(types[c]="c") and f[`op]=`in; '"filter on ",string[c],": a char column takes one value per = (!= may take a list)"];
        if[(types[c]="c") and f[`op]=`ne; :{[c;v] (c;`ne;v)}[c] each vals];
        enlist (c;f`op;$[f[`op] in `in`ne; vals; first vals])}[types] each fs;
    one:raze one;
    $[count one; (one[;0];one[;1];one[;2]); (`symbol$();`symbol$();())]}

/ ------------------------------------------------------------ ONE SIDE

/ Open one side: its address with the login, or the reason it could not be.
/ @param ep a dict name, address ("host:port", or "" when it was not reached),
/   error (why it was not reached, or "")
/ @param login "user:password"
/ @return a handle, or the reason as a string
.qetl.compare.open:{[ep;login]
    if[count ep`error; :ep`error];
    .[{[a;l] hopen (`$":",a,":",l;.qetl.compare.open_timeout)};(ep`address;login);
        {[a;e] "could not connect to ",a,": ",e}[ep`address]]}

/ A program run on one tier behind a gateway: routed by TorQ's .gw.syncexec to the servers of that type (rdb, hdb), their answers
/ joined, and logged as one query. The one place src/ sends a program down through a gateway, so the route and its log line are written
/ once: a table's schema on the RDB (or the HDB, for a table only it holds) here, and the other read-only commands' reads of a table across the tiers (#3061).
/ @param h the gateway: a handle, or a function of one list standing in for one (a fixture)
/ @param tier the server type, a symbol
/ @param what what the program reads, for the log line
/ @param program the program, as text: a TorQ tier `value`s it with its arguments (see the frontend's queries.py)
/ @param args its arguments, a list
/ @return what the tier's servers returned, joined
/ @throws error when the gateway or a server refuses the call
/ @eg .qetl.compare.on_tier[{[m] value m 1};`rdb;"a sum";"{[a;b] a+b}";1 2]  ->  3
.qetl.compare.on_tier:{[h;tier;what;program;args]
    .qetl.query.run[`channel`transport`target`describe!(`ipc;`gateway;.qetl.query.target_of h;{[w;unused_u] (`program;w)}[what]);
        {[h;tier;program;args;unused_u] h(`.gw.syncexec;enlist[program],args;tier)}[h;tier;program;args]]}

/ What one side holds of a table: read through the stack's own contracts.
/ `h` is a handle, or a function of one list standing in for one (a fixture):
/ every read is `h (name; args...)`.
/ @param h the side's gateway
/ @param tbl the table
/ @param req a dict range_from, range_to, filters (parsed), limit,
/   source_version (` for none: coverage not checked), partition (` for none)
/ @return a dict available, reason, exists, schema (c, t), rows, truncated,
/   coverage ((::) when not checked, else a dict covered, gaps), filter_absent
/   (the filter columns the table lacks on this side) and filter_refused (why
/   this side's types refuse a filter value, or ""); when either, the side is
/   returned with its schema and no rows, since the filter cannot apply -
/   `verdict` reports that as a schema difference, or the table as not
/   comparable when neither side can take the filter
.qetl.compare.snapshot:{[h;tbl;req]
    none:`available`reason`exists`schema`rows`truncated`coverage`filter_absent`filter_refused!(1b;"";0b;([] c:`symbol$(); t:`char$());();0b;(::);`symbol$();"");
    schema:{[h;tbl;tier] .[{[h;tbl;tier] .qetl.compare.on_tier[h;tier;.qetl.compare.meta_program," on ",string[tier],", table ",string tbl;.qetl.compare.meta_program;enlist tbl]};
        (h;tbl;tier);{[e] (`failed;e)}]}[h;tbl];
    m:schema`rdb;
    / a table only the HDB holds (a bounded worker's dataset) has its schema there: browse reads both tiers
    if[0=count m; m:schema`hdb];
    if[(0h=type m) and `failed~first m; :none,`available`reason!(0b;"reading ",string[tbl],"'s schema failed: ",last m)];
    if[0=count m; :none];
    m:select c, t from 0!m;
    lack:distinct (`symbol$({x`column} each req`filters)) except m`c;
    if[count lack; :none,`exists`schema`filter_absent!(1b;m;lack)];
    / a value this side's type refuses: the column's type drifted, which the verdict reports, not a reason to stop every table
    fl:@[.qetl.compare.browse_filters[m];req`filters;{[e] (`refused;e)}];
    if[`refused~first fl; :none,`exists`schema`filter_refused!(1b;m;last fl)];
    lim:req`limit;
    got:@[h;(`.uqf.browse;tbl;`time`time,fl 0;`ge`lt,fl 1;(req`range_from;req`range_to),fl 2;lim+1;.qetl.compare.tiers);{[e] (`failed;e)}];
    if[(0h=type got) and `failed~first got; :none,`available`reason`exists`schema!(0b;"reading ",string[tbl],"'s rows failed: ",last got;1b;m)];
    rows:.qetl.compare.as_schema[m;0!got`rows];
    trimmed:(lim<count rows) or (count[rows]>=got`cap) and got[`cap]<=lim;
    cv:$[null req`source_version; (::); .qetl.compare.coverage[h;tbl;req]];
    if[10h=type cv; :none,`available`reason`exists`schema!(0b;cv;1b;m)];
    none,`exists`schema`rows`truncated`coverage!(1b;m;lim sublist rows;trimmed;cv)}

/ Private: a browse reply's integral columns back in the schema's types. Browse floats an integral column that holds an infinity
/ (browse.q browse_infinity), and a column of floats beside the other side's integers would drop out of the comparison.
/ @private
.qetl.compare.as_schema:{[m;rows]
    ty:exec c!t from m;
    c:cols[rows] where (9h=value type each flip rows) and (ty cols rows) in "hij";
    {[r;c;t] @[r;c;t$]}/[rows;c;ty c]}

/ A side's published coverage of the window: the claims current now, composed,
/ and what of the window they leave out.
/ @param h the side's gateway
/ @param tbl the table, as a dataset
/ @param req as snapshot's
/ @return a dict covered, gaps (tables range_from, range_to), or why the
/   ledger could not be read, as a string
.qetl.compare.coverage:{[h;tbl;req]
    c:@[h;(`.qetl.coverage.claims;tbl;req`partition;req`source_version;.z.p);{[e] (`failed;e)}];
    if[(0h=type c) and `failed~first c; :"reading ",string[tbl],"'s coverage failed: ",last c];
    `covered`gaps!(.qetl.coverage.compose c;.qetl.coverage.gaps[req`range_from;req`range_to;c])}

/ ------------------------------------------------------------ THE VERDICT

/ The row key and basis a table is compared on: what its producers declare,
/ or - when none, or they disagree - every compared column as `events`, so a
/ row is matched whole.
/ @param tbl the table
/ @return a dict key (symbols, empty for whole rows), basis
/ @eg .qetl.compare.basis[`demo_deals]  ->  `key`basis!(enlist `deal_id;`events)
.qetl.compare.basis:{[tbl]
    p:@[.qetl.verify.producers;tbl;{[e] ([] key_cols:())}];
    kc:distinct {`#asc (),x} each p[`key_cols] where 0<count each p`key_cols;
    ks:$[1=count kc; first kc; `symbol$()];
    b:.qetl.verify.basis tbl;
    `key`basis!(ks;$[(null b) or 0=count ks; `events; b])}

/ The columns the destination stamps itself, left out of the comparison.
/ @eg .qetl.compare.generated `demo_deals  ->  enlist `time
.qetl.compare.generated:{[tbl] d:.qetl.verify.destination tbl; $[(::)~d; enlist .qetl.plant.time_column; d`generated]}

/ The schemas' differences: a column one side lacks, or holds as another type.
/ @param l the left schema (c, t)
/ @param r the right schema
/ @return a table column, left, right - a type's name, or "absent"
/ @eg count .qetl.compare.schema_differences[([] c:`a`b; t:"jf");([] c:`a`b; t:"jj")]  ->  1
.qetl.compare.schema_differences:{[l;r]
    l:0!l; r:0!r;
    lt:exec c!t from l; rt:exec c!t from r;
    every:(l`c) union r`c;
    name:{[ts;c] $[c in key ts; .qetl.verify.type_name ts c; "absent"]};
    / meta reports a general column as " " while the table is empty and as an upper-case letter once it has
    / rows: an unknown element type is no difference (#3499)
    same:{[a;b] (a=b) or ((a=" ") and b in .Q.A) or (b=" ") and a in .Q.A};
    d:every where not {[same;lt;rt;c] (c in key lt) and (c in key rt) and same[lt c;rt c]}[same;lt;rt] each every;
    ([] column:d; left:name[lt] each d; right:name[rt] each d)}

/ Private: a side's coverage, for the report.
/ @private
.qetl.compare.coverage_out:{[c] $[(::)~c; `checked`covered`gaps!(0b;();()); `checked`covered`gaps!(1b;0!c`covered;0!c`gaps)]}

/ Private: the verdict before anything is known - the shape every outcome fills.
/ @private
.qetl.compare.blank:{[tbl]
    `table`outcome`label`truncated`key`basis`read`schema`rows`unpaired`coverage`reasons!(
        tbl;`;"";0b;`symbol$();`;0 0j;
        ([] column:`symbol$(); left:(); right:());
        .qetl.verify.no_differences[];0j;
        `left`right!2#enlist `checked`covered`gaps!(0b;();());
        `left`right!("";""))}

/ Private: the differences, said from the sides' names - only_left, only_right,
/ and each count under the side it is.
/ @private
.qetl.compare.sided:{[names;diffs]
    side:{[k] $[k=`missing; `only_left; k=`extra; `only_right; k]} each diffs`kind;
    said:{[names;k;d] $[k=`missing; "on ",names[0]," only"; k=`extra; "on ",names[1]," only";
        k=`duplicated; ssr/[d;("first producer";"second";"\001";"\002");("\001";"\002";names 0;names 1)]; d]}[names]'[diffs`kind;diffs`detail];
    update kind:side, detail:said from diffs}

/ Whether a table is matched whole rows at a time: its producers declare no
/ key, or a key column is not one both samples hold as one type. Under such a
/ pairing a changed row is a missing row and an extra one, so a cut sample
/ cannot judge it.
/ @param tbl the table
/ @param lr the left sample
/ @param rr the right sample
/ @return a boolean
/ @eg .qetl.compare.keyless[`demo_deals;([] deal_id:1 2j);([] deal_id:1 2j)]  ->  0b
.qetl.compare.keyless:{[tbl;lr;rr]
    b:.qetl.compare.basis[tbl];
    lt:exec c!t from meta lr; rt:exec c!t from meta rr;
    same:((cols[lr] inter cols rr) except .qetl.compare.generated[tbl]);
    same:same where lt[same]=rt same;
    (0=count b`key) or 0<count (b`key) except same}

/ Private: two samples' rows with the rows both hold, floats within tolerance, taken out of each (a multiset: n equal
/ rows on one side meet at most n on the other). Whole rows meet first so one missing row cannot shift every pairing after it.
/ @param cs the columns compared
/ @param lr the left sample
/ @param rr the right sample
/ @return (left;right) the rows left over
/ @private
.qetl.compare.unmatched:{[cs;lr;rr]
    nl:count lr; both:(cs#lr),cs#rr;
    ty:exec c!t from meta both; fl:cs where ty[cs] in "ef";
    k:flip (cs!both cs),fl!.qetl.verify.cluster_floor each both fl;
    num:{[cs;t] 0!![t;();cs!cs;(enlist `qetl_row)!enlist (til;(count;`i))]}[cs];  / not a query: numbers equal rows in memory, within a side
    kl:num nl#k; kr:num nl _ k;
    i:kr?kl; m:i<count kr;
    (lr where not m;rr where not (til count rr) in i where m)}

/ Private: a key left over by the whole-row match that the other side holds too is a duplicate, with the real counts: the match took
/ the equal rows out, and what was left of a key held more often looks absent. Counted over the left-over keys only, so equal tables cost nothing.
/ @param ks the key columns
/ @param l the left rows
/ @param r the right rows
/ @param diffs the differences found
/ @return the differences with those named duplicated
/ @private
.qetl.compare.multiples:{[ks;l;r;diffs]
    if[0=count diffs; :diffs];
    / a whole row that differs beyond tolerance is one row on each side alone, as matching whole rows says: said last, after the counting
    ch:select from diffs where kind=`changed; diffs:select from diffs where kind<>`changed;
    if[count diffs;
        cnt:{[ks;t] g:0!?[t;();ks!ks;(enlist `c)!enlist (count;`i)]; (.qetl.verify.key_text[ks] each g)!g`c}[ks];  / not a query: counts rows in memory
        ca:cnt l; cb:cnt r; t:diffs`rowkey; a:0^ca t; b:0^cb t; d:(0<a)&0<b;
        det:{"first producer ",string[x]," time(s), second ",string y}'[a;b];
        diffs:update kind:?[d;`duplicated;kind], detail:{$[x;y;z]}'[d;det;detail] from diffs];
    diffs,(update kind:`missing, detail:(count i)#enlist "in the first producer only" from ch),
        update kind:`extra, detail:(count i)#enlist "in the second producer only" from ch}

/ The rows two samples hold, compared: paired on the table's key with
/ .qetl.verify.compare_rows, over the columns both hold as one type, the
/ destination's own (`time`) left out. A key one sample holds and the other
/ lacks may lie past the other's cut, so a side that was cut cannot say a key
/ is missing from it: those rows are counted as unpaired, not judged. A side
/ read whole did read every row of the window, so a key it lacks IS missing
/ (a key on the left alone is not judged when the right was cut, one on the
/ right alone when the left was; every other is). A key with more than one row in a sample
/ that either side cut may have more past the cut, so a change found in its pairing is
/ counted as unpaired too. A table with no usable key is matched whole rows at a time - a
/ float column compared within tolerance, not paired on - and judges nothing from a cut sample.
/ @param tbl the table
/ @param names the sides' names
/ @param lr the left sample
/ @param rr the right sample
/ @param trunc whether each sample was cut: (left;right), or one boolean for both
/ @return a dict key, basis, rows (rowkey, kind, detail), unpaired
/ @eg (.qetl.compare.rows_compared[`demo_deals;("a";"b");([] deal_id:1 2j; rate:1 2f);([] deal_id:1 2j; rate:1 3f);0b])`unpaired  ->  0
.qetl.compare.rows_compared:{[tbl;names;lr;rr;trunc]
    b:.qetl.compare.basis[tbl];
    lt:exec c!t from meta lr; rt:exec c!t from meta rr;
    common:(cols[lr] inter cols rr) except .qetl.compare.generated[tbl];
    same:common where lt[common]=rt common;
    / matched whole rows, a float is compared within tolerance, not paired on exactly
    whole:$[count fx:same where not lt[same] in "ef"; fx; same];
    nokey:(0=count b`key) or 0<count (b`key) except same;
    ks:$[nokey; whole; b`key];
    if[nokey; b[`basis]:`events];
    u:$[nokey and 0<(count same)&(count lr)&count rr; .qetl.compare.unmatched[same;lr;rr]; (lr;rr)];
    diffs:$[(0=count ks) or 0=count[u 0]+count u 1; .qetl.verify.no_differences[];
        .qetl.verify.compare_rows[same#u 0;same#u 1;ks;`symbol$();b`basis]];
    if[nokey; dk:distinct ks#(same#u 0),same#u 1; diffs:.qetl.compare.multiples[ks;(same#lr) where (ks#lr) in dk;(same#rr) where (ks#rr) in dk;diffs]];
    sides:2#trunc;
    / a keyless table, or a duplicate, is judged from no cut sample; a key a CUT side lacks says nothing
    undecided:$[not any sides; `symbol$();
        .qetl.compare.keyless[tbl;lr;rr]; `missing`extra`duplicated;
        `duplicated,(`missing`extra) where reverse sides];
    / a key with more rows than one in a cut sample may have more past the cut, so its pairing cannot say it changed
    multi:$[(any sides) and count ks; {[ks;t] g:count each group ks#t; .qetl.verify.key_text[ks] each key[g] where 1<value g}[ks] each (lr;rr); (();())];
    past:(diffs[`kind]=`changed) & diffs[`rowkey] in raze multi;
    unpaired:sum "j"$past | diffs[`kind] in undecided;
    diffs:diffs where not past | diffs[`kind] in undecided;
    `key`basis`rows`unpaired!(ks;b`basis;.qetl.compare.sided[names;diffs];unpaired)}

/ Private: "n thing" or "n things".
/ @private
.qetl.compare.counted:{[n;word] string[n]," ",word,$[1=n; ""; "s"]}

/ Private: the label of a comparison that differs, naming each aspect.
/ @private
.qetl.compare.differs_label:{[v;aspects]
    said:{[v;a] $[a=`schema; "schema (",.qetl.compare.counted[count v`schema;"column"],")";
        a=`coverage; "published coverage";
        "rows (",.qetl.compare.counted[count v`rows;"difference"],$[v`truncated; ", in a truncated sample"; ""],")"]}[v] each aspects;
    "differs - ",", " sv said}

/ Private: the label of a comparison in which nothing differs.
/ @private
.qetl.compare.equal_label:{[v;lim]
    $[v`truncated;
        "equal in a sample cut at ",string[lim]," rows per side - NOT proof the tables are equal: rows past the cut were not compared",
            $[v`unpaired; " (",.qetl.compare.counted[v`unpaired;"key"]," not judged: in one sample only, or with more than one row in a cut one)"; ""];
        "equal in the sample - every row in the window was read on both sides and compared (",string[first v`read]," rows)"]}

/ Private: why each snapshot could not take the filter, as (left;right) texts, "" for a side that could: a filter column
/ it lacks, or a value its type refuses.
/ @private
.qetl.compare.filter_problems:{[l;r]
    absent:{[s] $[`filter_absent in key s; s`filter_absent; `symbol$()]} each (l;r);
    refused:{[s] $[`filter_refused in key s; s`filter_refused; ""]} each (l;r);
    {[a;f] $[count a; "lacks the filter column ",", " sv string a; count f; "cannot take the filter - ",f; ""]}'[absent;refused]}

/ Private: the refusal of a filter neither side can take: the column on neither side, or a value neither side's type takes.
/ @private
.qetl.compare.filter_refusal:{[l;r]
    both:(l`filter_absent) inter r`filter_absent;
    $[count both; "filter on ",string[first both],": no such column"; count l`filter_refused; l`filter_refused; r`filter_refused]}

/ Private: the verdict of a table where one side cannot take the filter (filter_problems):
/ the filter cannot apply there, so the schema difference is the finding and no
/ rows are compared.
/ @private
.qetl.compare.filter_absent:{[v;names;ls;rs;why]
    lacks:0<count each why;
    v[`schema]:.qetl.compare.schema_differences[ls;rs];
    v[`reasons]:`left`right!why;
    said:"; " sv {[n;w] n," ",w}'[names where lacks;why where lacks];
    v,`outcome`label!(`differs;.qetl.compare.differs_label[v;enlist `schema],"; rows not compared: ",said)}

/ Compare one table's two snapshots. Pure: reads nothing but its arguments
/ and the tree's declarations of the table's key and basis.
/ @param tbl the table
/ @param names the two sides' names, as strings (left;right)
/ @param l the left snapshot (snapshot's)
/ @param r the right snapshot
/ @param lim the row limit each side was read to
/ @return a dict table, outcome, label, truncated, key, basis, read (rows
/   read each side), schema (schema_differences), rows (rowkey, kind, detail),
/   unpaired (keys one truncated side holds alone, not judged), coverage (each
/   side's checked, covered, gaps), reasons (each side's, when unavailable)
/ @eg .qetl.compare.verdict[`t;("a";"b");`available`reason!(0b;"down");`available`reason!(0b;"down");10]`outcome  ->  `endpoint_unavailable
.qetl.compare.verdict:{[tbl;names;l;r;lim]
    v:.qetl.compare.blank[tbl];
    down:not (l`available;r`available);
    if[any down;
        v[`reasons]:`left`right!{[s;d] $[d; s`reason; ""]}'[(l;r);down];
        :v,`outcome`label!(`endpoint_unavailable;"endpoint unavailable - ",", " sv {[n;s] n,": ",s`reason}'[names where down;(l;r) where down])];
    gone:not (l`exists;r`exists);
    if[any gone; :v,`outcome`label!(`missing_table;"missing table - ",string[tbl]," is not on ",(" or " sv names where gone))];
    why:.qetl.compare.filter_problems[l;r];
    / neither side can take it: this table cannot be compared under the filter (run refuses a filter no table takes)
    if[all 0<count each why;
        e:.qetl.compare.filter_refusal[l;r];
        v[`reasons]:`left`right!2#enlist e;
        :v,`outcome`label!(`not_comparable;"not comparable - ",e)];
    if[any 0<count each why; :.qetl.compare.filter_absent[v;names;l`schema;r`schema;why]];
    trunc:any (l`truncated;r`truncated);
    v,:`truncated`read`schema`coverage!(trunc;(count l`rows;count r`rows);.qetl.compare.schema_differences[l`schema;r`schema];
        `left`right!.qetl.compare.coverage_out each (l`coverage;r`coverage));
    v,:.qetl.compare.rows_compared[tbl;names;l`rows;r`rows;(l`truncated;r`truncated)];
    gaps:{[c] $[(::)~c; (); 0!c`gaps]} each (l`coverage;r`coverage);
    checked:not (::)~l`coverage;
    aspects:(`schema`coverage`rows) where (0<count v`schema;checked and not (~). gaps;0<count v`rows);
    if[count aspects; :v,`outcome`label!(`differs;.qetl.compare.differs_label[v;aspects])];
    if[trunc and .qetl.compare.keyless[tbl;l`rows;r`rows];
        :v,`outcome`label!(`not_comparable;"not comparable - ",string[tbl]," declares no row key and a sample was cut at ",
            string[lim]," rows per side, so a changed row cannot be told from one past the cut; narrow the window or raise the limit to read it whole")];
    if[checked and 0<count first gaps;
        :v,`outcome`label!(`incomplete_coverage;"incomplete coverage - neither side has published the whole window (",
            .qetl.compare.counted[count first gaps;"gap"],"); the rows both have agree")];
    v,`outcome`label!(`equal_in_sample;.qetl.compare.equal_label[v;lim])}

/ ------------------------------------------------------------ THE RUN

/ Compare tables on two endpoints over one window.
/ @param left the left endpoint: a dict name, address, error (see open); or a
/   handle-like function (a fixture) under `h
/ @param right the right endpoint
/ @param tabs the tables, symbols
/ @param req a dict range_from, range_to, filters (the texts, as typed), limit,
/   source_version (` for none), partition (` for none), login ("user:password")
/ @return a dict left, right (the sides' names), range_from, range_to, limit, filters,
/   source_version, tables (one verdict per table), outcome (the first of
/   .qetl.compare.outcomes any table reached)
/ @throws error naming a filter that is not COLUMN OP VALUE, a limit that is
/   not positive, an empty window, or one longer than a day (the reads run as
/   the trusted login, so no query policy bounds them: #3613)
.qetl.compare.run:{[left;right;tabs;req]
    if[not req[`range_to]>req`range_from; '"the window must be non-empty: --from before --to"];
    if[1D<req[`range_to]-req`range_from; '"the window is longer than 1 day: a comparison reads as the trusted login, with no query policy - narrow --from/--to"];
    if[not 0<req`limit; '"the row limit must be positive"];
    tabs:(),tabs;
    if[0=count tabs; '"name at least one table"];
    fs:.qetl.compare.parse_filter each req`filters;
    r2:@[req;`filters;:;fs];
    hs:{[login;ep] $[`h in key ep; ep`h; .qetl.compare.open[ep;login]]}[req`login] each (left;right);
    names:{[ep] ep`name} each (left;right);
    one:{[hs;names;r2;tbl]
        s:{[r2;tbl;h] $[10h=type h; `available`reason!(0b;h); .qetl.compare.snapshot[h;tbl;r2]]}[r2;tbl] each hs;
        .qetl.compare.verdict[tbl;names;s 0;s 1;r2`limit]}[hs;names;r2] each tabs;
    {[h] if[-6h=type h; @[hclose;h;{[e] ::}]]} each hs;
    / a filter no table can take is the filter's mistake
    if[all {[v] (v[`outcome]=`not_comparable) and all 0<count each v`reasons} each one; 'first (first one)`reasons];
    worst:.qetl.compare.outcomes min .qetl.compare.outcomes?one`outcome;
    `left`right`range_from`range_to`limit`filters`source_version`partition`tables`outcome!(
        names 0;names 1;req`range_from;req`range_to;req`limit;req`filters;req`source_version;req`partition;one;worst)}

\d .
