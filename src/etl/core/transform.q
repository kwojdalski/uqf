/ transform.q - the transform building block every ETL job is built from
/ (.qetl.transform).
/ .
/ A job, whether a bounded backfill (.qetl.job.bounded) or a tickerplant subscriber
/ (scripts/torq_*_etl.q), is the same three things: SOURCE rows in, a
/ TRANSFORM, rows out to a SINK. The source and sink are effects - a query, a
/ subscription, a tickerplant publish, a coverage record - and cannot be
/ deterministic. The transform can, and this file is where it has to be.
/ .
/ WHAT A DECLARED TRANSFORM IS
/ .
/   inputs    name -> empty typed table. The exact tables the transform
/             reads, so a caller handing it a mistyped or widened table is
/             refused at the boundary rather than half-way through a join.
/   output    an empty typed table. The exact columns, IN ORDER, that come
/             out - order matters because .u.upd publishes columns
/             positionally.
/   fn        a function of the input tables, in declared order. With
/             `as_of` declared, the instant is appended as a last argument.
/   examples  input tables and the output table expected from them, written
/             by hand. At least one must carry rows.
/ .
/ WHY THE CLOCK IS AN ARGUMENT
/ .
/ A transform that reads .z.p is not a function of its inputs: the same rows
/ produce a different table on every call, so no expected table can be
/ written for it and no rerun can reproduce it. Declaring `as_of` makes the
/ instant an input like any other - the caller reads the clock once, and the
/ examples say which instant they were written for.
/ .
/ WHAT `verify` PROVES AND WHAT IT CANNOT
/ .
/ For every example: the output has the declared schema, it matches the
/ expected table, and a second call on the same inputs returns an identical
/ table. And, for free on every transform, all-empty inputs return an empty
/ table of the declared schema - the window with no rows is the case most
/ often broken and least often written down.
/ .
/ The repeat check catches a transform that stamps .z.p or draws a random
/ number into its output. It cannot prove purity: a transform that reads a
/ global passes it as long as the global does not change between the two
/ calls. q has no way to enforce that; the declaration's input list is the
/ statement of what a transform may read, and review holds it to that.
/ .
/ tests/q/test_transform.q verifies every registered transform on every run
/ of the suite, so a transform whose examples fail fails the build.

\d .

/ name -> declaration, as a KEYED TABLE declared with its columns (#512).
/ .
/ It was a dictionary of dictionaries, which q silently collapses into a table
/ on the first entry - correct here only because define writes the same five
/ keys every time, and refused on PeachQ, where adding a row by key to a
/ collapsed dictionary throws. Declared, nothing depends on the collapse.
/ .
/ The general columns hold dictionaries, tables and functions; as_of is typed,
/ so a row's default is a boolean false rather than whatever the first
/ registration happened to store. A row is .qetl.transform.def; the names are
/ .qetl.transform.defined.
.qetl.transform.registry:([name:`symbol$()] inputs:(); output:(); fn:(); examples:(); as_of:`boolean$())

/ Every registered transform's name.
/ @return a symbol vector, empty when nothing has registered
/ @eg .qetl.transform.defined[]
.qetl.transform.defined:{[] (key .qetl.transform.registry)`name}

.qetl.transform.required_keys:`inputs`output`fn`examples

/ When two floats are the same value, for an output against its expected table and for two
/ producers' or environments' rows. Hand-written expected values are decimal literals, and
/ a product like 1.0842*149.82 does not land on the same binary value as the literal a
/ person types for it. How far apart two may lie follows the larger one's size m:
/   up to 1       1e-9 of m: variances of 1e-13, or a coin priced 0.0000081, are told apart
/   1 to 1000     1e-9, far below any price or P&L precision this library reports
/   past 1000     1e-12 of m: a sum of volumes taken in another order is the same sum
/ A value is the same as 0, or as one of the other sign, only when both are what a
/ subtraction that should give 0 leaves: within 1e-11 of it (bps of a price), or within
/ 1e-12 of the column's largest value (a flat position's P&L among ordinary ones). Two nulls are the same, a null
/ and a number are not, and an infinity is the same as itself alone.
.qetl.transform.float_tolerance:1e-9
.qetl.transform.float_tolerance_large:1e-12
.qetl.transform.float_zero:1e-11
.qetl.transform.float_zero_of_column:1e-12

/ Whether each float of x is the same value as the one beside it in y.
/ @param x a float or real vector, a whole column: its largest value says how near 0 is 0
/ @param y another, as long
/ @return booleans
/ @eg .qetl.transform.same_floats[1e-10 1 22345679.1 0 0n 0w;4e-10 1.0000000001 22345679.099999996 1e-15 0n 1]  ->  011110b
.qetl.transform.same_floats:{[x;y]
    x:`float$x; y:`float$y;
    m:abs[x]|abs y;
    allowed:(.qetl.transform.float_tolerance*m)&.qetl.transform.float_tolerance|.qetl.transform.float_tolerance_large*m;
    largest:max 0f,m where m<0w;
    nought:(m<=.qetl.transform.float_zero|largest*.qetl.transform.float_zero_of_column) and 1>signum[x]*signum y;
    / x=y first: it is all that holds for an infinity, whose difference from anything is no distance
    (null[x]=null y) and null[x] or (x=y) or (m<0w) and nought or allowed>=abs x-y}

/ ----------------------------------------------------------------- SCHEMA

/ Private: column -> meta type character.
/ @private
.qetl.transform.col_types:{[tbl] exec c!t from meta tbl}

/ Private: the problems stopping `tbl` from matching a declared schema, as
/ strings - empty when it matches.
/ .
/ A declared type of " " (a general list, e.g. a column of float vectors
/ declared as ()) accepts any list type, because an empty general column has
/ no element type to declare. An empty ACTUAL column of type " " is accepted
/ for the same reason in reverse.
/ @param schema an empty typed table
/ @param tbl the table to check
/ @param ordered 1b when column order must match too (outputs)
/ @return list of strings, empty when tbl conforms
/ @private
.qetl.transform.problems:{[schema;tbl;ordered]
    if[not 98h=type tbl;
        :enlist "expected an unkeyed table, got type ",string type tbl];
    / Fast path: the same columns in the same order with the same vector types is
    / a match under every rule below, ordered or not, and costs a fifth of the
    / meta reads. Anything else - an enum against a symbol, a generic column -
    / falls through to the full check, so the answer is unchanged (#3102 item 51).
    / Nested, not `and`: q evaluates both sides, and indexing tbl by a column it
    / lacks throws on PeachQ before the full check can name what is missing.
    c:cols schema;
    if[c~cols tbl; if[(type each schema c)~type each tbl c; :()]];
    want:.qetl.transform.col_types[schema];
    got:.qetl.transform.col_types[tbl];
    missing:(key want) except key got;
    extra:(key got) except key want;
    out:();
    if[count missing; out,:enlist "missing column(s) ",", " sv string missing];
    if[count extra; out,:enlist "unexpected column(s) ",", " sv string extra];
    if[count out; :out];
    if[ordered and not (key want)~key got;
        :enlist "columns out of order: expected ",(" " sv string key want),", got ",(" " sv string key got)];
    shared:key want;
    bad:shared where not .qetl.transform.type_ok'[want shared;got shared;count tbl];
    $[count bad;
        enlist "wrong type(s): ",", " sv {[w;g;c] string[c],"(expected '",w,"', got '",g,"')"}'[want bad;got bad;bad];
        ()]}

/ Private: does an actual meta type satisfy a declared one?
/ @private
.qetl.transform.type_ok:{[declared;actual;n]
    if[declared=actual; :1b];
    if[declared=" "; :1b];
    (actual=" ") and n=0}

/ ---------------------------------------------------------------- COMPARE

/ Private: why `actual` differs from `expected`, as strings - empty when
/ they match. Row order is significant: a deterministic transform returns
/ its rows in a deterministic order, and a consumer that publishes them
/ sees that order.
/ @private
.qetl.transform.differences:{[expected;actual]
    if[not (count expected)=count actual;
        :enlist "expected ",string[count expected]," row(s), got ",string count actual];
    s:.qetl.transform.problems[expected;actual;1b];
    if[count s; :s];
    t:.qetl.transform.col_types[expected];
    bad:(key t) where not .qetl.transform.col_equal'[t key t;expected key t;actual key t];
    if[0=count bad; :()];
    / Name the first differing value, not just the column: "mismatched column(s)
    / unrealized_pnl" sends the reader back to recompute every row by hand.
    c:first bad;
    / a float is judged beside its whole column, as col_equal judged it
    row:first where not $[t[c] in "fe"; .qetl.transform.same_floats[expected c;actual c]; expected[c]~'actual c];
    enlist "mismatched column(s) ",(", " sv string bad),
        " - first at row ",string[row]," of ",string[c],
        ": expected ",(.qf.util.full expected[c] row),", got ",.qf.util.full actual[c] row}

/ Private: one column's values equal, with float tolerance.
/ @private
.qetl.transform.col_equal:{[typ;e;a]
    if[not typ in "fe"; :e~a];
    all .qetl.transform.same_floats[e;a]}

/ -------------------------------------------------------------- DECLARING

/ Declare a transform.
/ .
/ The declaration is checked here, the examples are RUN by `verify`: a
/ transform may call library functions that load after it, and q binds a
/ call when it happens rather than when it is written.
/ @param name the transform's name
/ @param decl dict of inputs, output, fn and examples, and optionally
/   as_of (1b when fn takes the instant as its last argument)
/ @return name
/ @throws error naming what is wrong with the declaration
/ @eg .qetl.transform.define[`mid_quotes;`inputs`output`fn`examples!(enlist[`quotes]!enlist ([] sym:`symbol$(); bid:`float$(); ask:`float$()); ([] sym:`symbol$(); mid:`float$()); {[q] select sym, mid:(bid+ask)%2 from q}; enlist `inputs`expected!(enlist[`quotes]!enlist ([] sym:enlist`EURUSD; bid:1.1; ask:1.2); ([] sym:enlist`EURUSD; mid:1.15)))]
.qetl.transform.define:{[name;decl]
    .qetl.declared.require_form["transform";name;decl];
    who:"define: transform ",string[name];
    .qetl.declared.refuse_unknown[who;"a transform";decl;.qetl.transform.required_keys,`as_of];
    missing:.qetl.transform.required_keys where not .qetl.transform.required_keys in key decl;
    if[count missing; 'who," is missing ",", " sv string missing];
    ins:decl`inputs;
    if[not $[99h=type ins; 11h=type key ins; 0b];
        'who,"'s inputs must be a dictionary of name -> empty typed table"];
    if[0=count ins; 'who," reads no inputs - a transform of nothing is a constant"];
    if[not all 98h=type each value ins;
        'who,"'s inputs must each be an unkeyed table"];
    if[not 98h=type decl`output;
        'who,"'s output must be an unkeyed table - a keyed table cannot be published"];
    clock:$[`as_of in key decl; decl`as_of; 0b];
    if[not -1h=type clock; 'who,"'s as_of must be a boolean"];
    fn:decl`fn;
    .qetl.declared.require_methods[who;decl;enlist[`fn]!enlist (count ins)+clock];
    exs:decl`examples;
    if[0=count exs; 'who," has no examples - a transform with no expected output asserts nothing"];
    .qetl.transform.check_example[name;ins;decl`output;clock] each exs;
    if[not any {[e] any 0<count each value e`inputs} each exs;
        'who,"'s examples are all empty - at least one must carry rows"];
    / upsert: a second define of one name replaces its row, unless a job is registered against it
    .qetl.transform.refuse_breaking_redefine[who;name;ins;decl`output];
    `.qetl.transform.registry upsert (name;ins;decl`output;fn;exs;clock);
    name}

/ The jobs that apply a transform: bounded workers and streaming jobs declaring it,
/ and normalizers mapping a source table through it.
/ @param xf the transform's name
/ @return the job names, a symbol list, empty when none uses it
/ @eg .qetl.transform.users `mid_quotes  ->  `symbol$()
.qetl.transform.users:{[xf]
    / each registry is read only when its file has loaded: transform.q loads before them
    absent:(`symbol$())!();
    cfg:@[value;`.qetl.job.bounded.worker_cfg;([] name:`symbol$(); transform:`symbol$())];
    j:@[value;`.qetl.job.stream.jobs;absent];
    r:@[value;`.qetl.job.stream.normalizer.registry;absent];
    s:$[count j; (key j) where xf={[d] d`transform} each first each value j; `symbol$()];
    n:$[count r; (key r) where {[nm;d] nm in value d`input}[xf] each first each value r; `symbol$()];
    distinct (exec name from cfg where transform=xf),s,n}

/ Private: refuse a redefinition that changes what a registered job was validated against (#2953).
/ A job's declaration was checked against the transform's inputs and output; replacing
/ either leaves the job registered against a transform it was never checked with.
/ @private
.qetl.transform.refuse_breaking_redefine:{[who;name;ins;output]
    if[not name in .qetl.transform.defined[]; :()];
    old:.qetl.transform.registry name;
    if[(old[`inputs]~ins) and old[`output]~output; :()];
    if[count u:.qetl.transform.users name;
        'who," is already defined with another input or output, and ",(", " sv string u)," apply it - a job was checked against the first"]}

/ Private: an example is well-formed against its transform's declaration.
/ @private
.qetl.transform.check_example:{[name;ins;output;clock;ex]
    who:"define: transform ",string[name];
    if[not 99h=type ex; 'who,"'s examples must be dictionaries of inputs and expected"];
    if[not all `inputs`expected in key ex; 'who," has an example without inputs and expected"];
    if[clock and not `as_of in key ex; 'who," takes as_of, so every example must say which instant it was written for"];
    if[clock and not -12h=type ex`as_of; 'who,"'s example as_of must be a timestamp"];
    given:ex`inputs;
    if[not (99h=type given) and (asc key given)~asc key ins;
        'who," has an example whose inputs are not exactly ",", " sv string key ins];
    {[who;schema;input_name;tbl]
        p:.qetl.transform.problems[schema;tbl;0b];
        if[count p; 'who,"'s example input ",string[input_name],": ","; " sv p]
      }[who]'[ins key given;key given;value given];
    p:.qetl.transform.problems[output;ex`expected;1b];
    if[count p; 'who,"'s example expected output: ","; " sv p];
    }

/ Declare a transform that publishes its one input unchanged.
/ .
/ For a job that genuinely changes nothing - a backfill copying a source into
/ its target. Declaring it is the point: "this job transforms nothing" becomes
/ a named, tested claim rather than a missing step, and the day the job does
/ need a transform there is one place to write it.
/ @param name the transform's name
/ @param input_name the name its one input is read under
/ @param schema the empty typed table in and out
/ @param rows a non-empty example of that table
/ @return name
/ @eg .qetl.transform.passthrough[`demo_deals_passthrough;`batch;0#.qpipe.source.demo_deals.fixture[];.qpipe.source.demo_deals.fixture[]]
.qetl.transform.passthrough:{[name;input_name;schema;rows]
    .qetl.transform.define[name;`inputs`output`fn`examples!(
        (enlist input_name)!enlist schema;
        schema;
        {[batch] batch};
        enlist `inputs`expected!((enlist input_name)!enlist rows;rows))]}

/ A transform's declaration, or a refusal naming it - the same lookup every
/ registry's `def` makes.
/ @param name the transform's name
/ @return the transform's declaration
/ @throws error naming the transform and the defined ones
/ @eg .qetl.transform.def `no_such_transform  -> throws
.qetl.transform.def:{[name]
    .qetl.declared.require_defined["transform";name;.qetl.transform.defined[]];
    .qetl.transform.registry name}

/ A transform's declaration, refusing in the name of the declaration that needs it: what a
/ job's define says when the transform it names was never declared.
/ @param who the caller, for the message - the job or step that needs the transform
/ @param name the transform's name
/ @return the transform's declaration
/ @throws error naming the caller and the transform
/ @eg .qetl.transform.require["define: demo";`no_such_transform]  -> throws
.qetl.transform.require:{[who;name]
    if[not name in .qetl.transform.defined[];
        'who,": transform ",string[name]," is not registered - declare it with .qetl.transform.define"];
    .qetl.transform.registry name}

/ The input names a transform reads, in the order its fn takes them.
.qetl.transform.input_names:{[name] key (.qetl.transform.def[name])`inputs}

/ The empty output table a transform produces.
.qetl.transform.output_schema:{[name] (.qetl.transform.def[name])`output}

/ --------------------------------------------------------------- APPLYING

/ Run a transform that takes no instant.
/ .
/ The inputs are checked against the declaration before the call and the
/ output after it. Errors from fn itself are NOT trapped: whether a failed
/ transform fails the window, the tick or the process is the caller's
/ decision, not this layer's.
/ @param name the transform
/ @param given dict input name -> table
/ @return the output table
/ @throws error when an input or the output does not match the declaration
/ @eg .qetl.transform.define[`eg_mid;`inputs`output`fn`examples!(enlist[`q]!enlist ([] sym:`symbol$(); bid:`float$(); ask:`float$()); ([] sym:`symbol$(); mid:`float$()); {[q] select sym, mid:(bid+ask)%2 from q}; enlist `inputs`expected!(enlist[`q]!enlist ([] sym:enlist `EURUSD; bid:1.1; ask:1.2); ([] sym:enlist `EURUSD; mid:1.15)))];
/   .qetl.transform.apply[`eg_mid;enlist[`q]!enlist ([] sym:`EURUSD`GBPUSD; bid:1.10 1.25; ask:1.12 1.27)]  ->  ([] sym:`EURUSD`GBPUSD; mid:1.11 1.26)
.qetl.transform.apply:{[name;given]
    d:.qetl.transform.def[name];
    if[d`as_of; '"apply: transform ",string[name]," takes as_of - use .qetl.transform.apply_as_of"];
    .qetl.transform.run[name;d;given;()]}

/ Run a transform that takes the instant as its last argument.
/ @param name the transform
/ @param given dict input name -> table
/ @param as_of the instant, read once by the caller
/ @return the output table
/ @throws error when an input or the output does not match the declaration
.qetl.transform.apply_as_of:{[name;given;as_of]
    d:.qetl.transform.def[name];
    if[not d`as_of; '"apply_as_of: transform ",string[name]," takes no as_of - use .qetl.transform.apply"];
    if[not -12h=type as_of; '"apply_as_of: as_of must be a timestamp"];
    .qetl.transform.run[name;d;given;enlist as_of]}

/ Private: check inputs, call, check the output.
/ @private
.qetl.transform.run:{[name;d;given;extra]
    ins:d`inputs;
    if[not (99h=type given) and (asc key given)~asc key ins;
        '"transform ",string[name]," takes inputs ",(", " sv string key ins),
         " - got ",$[99h=type given; ", " sv string key given; "a non-dictionary"]];
    {[name;schema;input_name;tbl]
        p:.qetl.transform.problems[schema;tbl;0b];
        if[count p; '"transform ",string[name]," input ",string[input_name],": ","; " sv p]
      }[name]'[ins key ins;key ins;given key ins];
    args:(given key ins),extra;
    out:(d`fn) . args;
    p:.qetl.transform.problems[d`output;out;1b];
    if[count p; '"transform ",string[name]," output: ","; " sv p];
    .[{.qetl.log.ch.dbg[`transform;y;(enlist[`transform]!enlist x),z]};(name;"transform applied";
        `rows_in`rows_out!(sum count each given key ins;count out));::];
    out}

/ -------------------------------------------------------------- VERIFYING

/ Run a transform's examples, and its empty-input case.
/ @param name the transform
/ @return table of example (index, or `empty), passed and detail - one row
/   per example plus one for the empty case
/ @eg .qetl.transform.verify `mid_quotes
.qetl.transform.verify:{[name]
    d:.qetl.transform.def[name];
    exs:d`examples;
    rows:.qetl.transform.verify_example[name;d] each exs;
    empty_inputs:{0#x} each d`inputs;
    empty_case:`inputs`expected!(empty_inputs;d`output);
    / (first exs)`as_of, not first exs`as_of: examples with differing keys are a list of dicts, not a table (#3261)
    if[d`as_of; empty_case[`as_of]:$[count exs; (first exs)`as_of; 0Np]];
    rows,:enlist .qetl.transform.verify_example[name;d;empty_case];
    ([] example:(`$string til count exs),`empty;
        passed:rows[;0];
        detail:rows[;1])}

/ Private: (passed; detail) for one example.
/ @private
.qetl.transform.verify_example:{[name;d;ex]
    call:$[d`as_of;
        {[name;ex;x] .qetl.transform.apply_as_of[name;ex`inputs;ex`as_of]}[name;ex]; / noqa: QF016 applied to :: by the trap
        {[name;ex;x] .qetl.transform.apply[name;ex`inputs]}[name;ex]]; / noqa: QF016 applied to :: by the trap
    first_out:@[call;::;{[e] (`error;e)}];
    if[(0h=type first_out) and `error~first first_out;
        :(0b;"threw: ",last first_out)];
    diff:.qetl.transform.differences[ex`expected;first_out];
    if[count diff; :(0b;"; " sv diff)];
    second_out:@[call;::;{[e] (`error;e)}];
    if[not first_out~second_out;
        :(0b;"not deterministic: a second call on the same inputs returned a different table")];
    (1b;"")}

/ Verify every registered transform.
/ @return table of transform, example, passed, detail
.qetl.transform.verify_all:{[]
    raze {[name] update transform:name from .qetl.transform.verify name} each .qetl.transform.defined[]}

/ Verify one transform, or throw naming the first failure.
/ @throws error naming the transform, the example and why it failed
.qetl.transform.require_verified:{[name]
    r:select from .qetl.transform.verify name where not passed;
    if[count r;
        '"transform ",string[name]," failed example ",string[first r`example],": ",first r`detail];
    name}

\d .
