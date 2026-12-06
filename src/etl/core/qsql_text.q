/ qsql_text.q - a source's query as readable qSQL, for the TRACE log (.qetl.qsql).
/ .
/ A source builds its query as a lambda that runs on the far side, so the
/ lambda's text names `from_ts`, `syms`, `skew`: what the query asked for is
/ in the ARGUMENTS, not in the text. This resolves the arguments into the
/ query's parse tree and renders the tree with patmok/unparse (vendored,
/ unchanged, at lib/unparse - see lib/unparse/NOTICE.md), so a currency pair
/ and a timestamp read as values:
/ .
/   select from trade where sym in `EURUSD`GBPUSD, time>=2026.10.09D10:00:00.000000000
/ .
/ NEVER SILENTLY SHORT. Two things cut a rendering without an error: the
/ console width (\c, at most 2000 columns - .Q.s1 and -3! both stop there and
/ end in "..") and a form unparse cannot spell. So every rendering is
/ (1) made with the console at its widest, (2) PARSED BACK and compared with
/ the tree it came from - a cut or a misspelt form fails that comparison
/ - and (3) when it fails, replaced by the whole parse tree, rendered in
/ pieces so no console width applies (`full`). Which one you got is the
/ `form`: `qsql or `tree.
/ .
/ unparse is optional at runtime: a release carries no lib/ but dbmaint
/ (python/uqs/.../deploy/payload.py), and unparse has no licence, so a tree
/ without lib/unparse renders every query as `tree - complete, less pretty.
/ Not loading it is the supported state, not an error.
/ .
/ Only the query and its arguments are rendered. A handle, a connection
/ string, a user or a password is never an input here.

\d .

/ Whether unparse is loaded. This file does not load it: src/etl/init.q, which
/ names every file from the repository root, does, when lib/unparse is there.
/ @return 1b when `.unparse.unparse` is defined
/ @eg .qetl.qsql.available[]  ->  1b
.qetl.qsql.available:{[] `unparse in key `.unparse}

/ Private: run `f x` with the console at its widest, and put it back even if
/ `f` throws.
/ @param f a unary function
/ @param x its argument
/ @return f x
/ @private
.qetl.qsql.wide:{[f;x]
    c:@[system;"c";{[e] ()}];
    if[2<>count c; :f x];
    @[system;"c ",string[c 0]," 2000";::];
    r:@[{(1b;x y)}[f];x;{(0b;x)}];
    @[system;"c "," " sv string c;::];
    if[not first r; 'last r];
    last r}

/ ------------------------------------------------------------- THE FULL TREE

/ The widest a rendering can be: q's console maximum is 2000 columns and a
/ cut one is one short of it.
.qetl.qsql.cut_at:1998

/ A parse tree (or any value) as text, IN FULL - however wide.
/ .
/ -3! and .Q.s1 stop at the console width, which is at most 2000 columns and
/ 79 by default, so a wide query came out as its first 79 characters and "..".
/ Here a general list, a dictionary and a table are rendered piece by piece
/ and a simple vector too long for one piece is split in two until each half
/ fits, joined with `,`. The text is for a person: it reads like -3!, and is
/ not guaranteed to parse back.
/ @param x any value, usually a parse tree
/ @return its text
/ @eg .qetl.qsql.full (+;1;2)  ->  "(+;1;2)"
.qetl.qsql.full:{[x]
    t:type x;
    $[t=0h; $[0=count x; "()"; 1=count x; ",",.z.s first x; "(",(";" sv .z.s each x),")"];
      t=99h; "(",.z.s[key x],")!(",.z.s[value x],")";
      t=98h; "+",.z.s flip x;
      t=100h; string x;
      t=10h; .qetl.log.value1 x;
      .qetl.qsql.leaf x]}

/ Private: a non-nested value, halving a vector that does not fit one piece.
/ @private
.qetl.qsql.leaf:{[x]
    r:.qetl.qsql.wide[-3!;x];
    if[(.qetl.qsql.cut_at<count r) and (0<t:type x) and (1<count x);
        h:count[x] div 2;
        :"(",.z.s[h#x],"),(",.z.s[h _ x],")"];
    r}

/ ---------------------------------------------------- RESOLVING ARGUMENTS

/ Private: a value as it stands in a parse tree, or `::` when it cannot be
/ spelt there (a general list, a table, a function, an empty vector).
/ A bare symbol atom in a tree is a variable's NAME, so a literal symbol is
/ enlisted: an atom is `,`a`, a vector `,`a`b`, and a one-element vector
/ `(enlist; ,`a)`.
/ @private
.qetl.qsql.embed:{[v]
    t:type v;
    $[t<0h; $[t=-11h; enlist v; v];
      t=11h; $[0=count v; (::); 1=count v; (enlist; .z.s first v); enlist v];
      (t>0h) and t<20h; $[0=count v; (::); 1=count v; (enlist; .z.s first v); v];
      ::]}

/ Private: `x` with every bare symbol naming a key of `m` replaced by its
/ value. Walks lists and dictionary values; a list nothing changed in is
/ returned as it came, so an all-symbol general list never narrows.
/ @private
.qetl.qsql.subst:{[m;x]
    t:type x;
    if[t=-11h; :$[x in key m; m x; x]];
    if[t=99h; :$[0h=type value x; (key x)!.z.s[m] each value x; x]];
    if[t<>0h; :x];
    r:.z.s[m] each x;
    / elementwise: each narrows an all-symbol general list (exec's column list) to a symbol vector, which ~ then calls different
    $[all r~'x; x; r]}

/ Private: a lambda's parameter names and its body text.
/ @param f a lambda
/ @return (parameter symbols; body text)
/ @private
.qetl.qsql.body:{[f]
    s:string f;
    b:$[(s 1)="["; (1+s?"]") _ s; 1 _ s];
    ((value f) 1; trim -1 _ b)}

/ Private: a lambda, or a projection of one, with every argument it runs on.
/ A projection's fixed arguments come first and the call's own fill its gaps,
/ then follow any beyond them - the order q applies them in.
/ @param f a lambda or a projection
/ @param args the call's own arguments, a list
/ @return (lambda; its arguments in parameter order), or `::` for a function that is not a lambda underneath
/ @private
.qetl.qsql.bind:{[f;args]
    if[.qetl.declared.lambda f; :(f;args)];
    if[104h<>type f; :(::)];
    v:value f;
    r:1_v;
    / A gap is q's elided-argument value, and handed to a function of two it
    / makes a projection rather than a value: the fold over the fixed arguments
    / that did that returned a list of projections (#3260 COREB-12). So the gaps
    / are found by type and text - each a function of one - and filled by
    / indexing, which applies nothing.
    g:where (101h=type each r) and "::"~/:string each r;
    pos:@[til count r;g;:;count[r]+til count g];
    .z.s[first v; ((r,args) pos),(count g)_args]}

/ ------------------------------------------------------------------ RENDERING

/ Private: a functional select/exec/update/delete CALL tree as the tree qSQL
/ parses to, or the tree unchanged.
/ .
/ `parse "?[t;enlist(>;`px;1.5);0b;()]"` is a call whose where, by and select
/ arguments are expressions that BUILD the clauses; `parse "select from t where
/ px>1.5"` holds the clauses themselves, quoted. unparse spells only the second
/ as qSQL (the first it prints as the call). The arguments are evaluated here -
/ they hold constants and primitives once the call's parameters are resolved -
/ and the where list quoted again. An argument that will not evaluate (a column
/ or a local the tree cannot see) leaves the whole tree as it came.
/ @param tree a parse tree
/ @return the quoted form of a functional call, else `tree`
/ @private
.qetl.qsql.quote:{[tree] @[.qetl.qsql.quote0;tree;{[t;unused_e] t}[tree]]}

/ Private: quote, unprotected.
/ @private
.qetl.qsql.quote0:{[tree]
    if[not (0h=type tree) and 5=count tree; :tree];
    if[not (first tree) in (?;!); :tree];
    if[not 11h=abs type tree 1; :tree];
    built:{[x] (0h=type x) and (count x)and (enlist~first x)};
    if[not built tree 2; if[not ()~tree 2; :tree]];
    ev:{[x] @[{(1b;eval x)};x;{(0b;x)}]};
    c:$[()~tree 2; (1b;()); ev tree 2];
    b:$[0b~tree 3; (1b;0b); ev tree 3];
    a:$[()~tree 4; (1b;()); ev tree 4];
    if[not all (c 0;b 0;a 0); :tree];
    / delete's column list is quoted as the where list is; update's dictionary is not.
    (tree 0; tree 1; $[count c 1; enlist c 1; ()]; b 1; $[(11h=type a 1) and (0<count a 1) and (!)~tree 0; enlist a 1; a 1])}

/ A parse tree as qSQL, or as the whole tree when qSQL cannot carry it.
/ .
/ Tried in order: unparse, with the console at its widest; the result parsed
/ back and compared with the tree (`~`); and, if either step fails or throws,
/ `full tree`. A rendering that does not round-trip is never returned as qSQL.
/ A functional call (`?[t;c;b;a]` with its arguments as expressions) is quoted
/ first (`quote`) and compared in that form.
/ @param tree a parse tree, e.g. `parse "select from t"`
/ @return (form; text): form is `qsql, `call (unparse spelt it as ?[...] or ![...], still complete) or `tree
/ @eg .qetl.qsql.render parse "select from t where x>1"  ->  (`qsql;"select from t where x>1")
.qetl.qsql.render:{[tree]
    q:.qetl.qsql.quote tree;
    if[.qetl.qsql.available[];
        text:@[.qetl.qsql.wide[.unparse.unparse];q;{[e] ""}];
        if[(0<count text) and @[{x~parse y}[q];text;{[e] 0b}];
            text:.qetl.qsql.tidy[q;text];
            :($[text like "[?!][[]*"; `call; `qsql]; text)]];
    (`tree; .qetl.qsql.full tree)}

/ Private: a comparison unparse spells as a call - >=[a;b], <=[a;b], <>[a;b], one whose two arguments hold no bracket or ; - written
/ infix, a>=b. Applied to every such call in the text.
/ @param text a rendering
/ @return the text, its simple comparison calls infix
/ @private
.qetl.qsql.infix:{[text]
    one:{[text;op]
        i:first ss[text;op,"[[]"];
        if[null i; :text];
        rest:(i+3) _ text;
        j:rest?"]";
        inner:j#rest;
        if[(j=count rest) or (1<>sum inner=";") or any inner in "[]"; :text];
        k:inner?";";
        (i#text),(k#inner),op,((k+1)_inner),(j+1)_rest};
    {[one;t] {[one;t;op] one[t;op]}[one]/[t;(">=";"<=";"<>")]}[one]/[text]}

/ Private: a checked rendering made easier to read, each change kept only when the text still parses back to the tree: a simple
/ comparison written infix (time>=x, not >=[time;x]), `exec` spelt `select` where q reads the two the same - a select by with
/ named columns parses to the very tree unparse spells as exec ... by - and a column selected under its own name written once
/ (time, not time:time).
/ @param q the tree the text was checked against
/ @param text a rendering that parses back to q
/ @return the text, tidied where the tidy form parses back to q
/ @private
.qetl.qsql.tidy:{[q;text]
    same:{[q;t] @[{x~parse y}[q];t;{[e] 0b}]};
    t1:.qetl.qsql.infix text;
    if[same[q;t1]; text:t1];
    t2:ssr[text;"exec ";"select "];
    if[same[q;t2]; text:t2];
    / a column selected under its own name: time:time is time
    t3:{[t;n] n:string n; ssr[ssr[t;n,":",n,",";n,","];n,":",n," ";n," "]}/[text;.qetl.qsql.names q];
    $[same[q;t3]; t3; text]}

/ A source's query as readable text, with its arguments resolved.
/ .
/ `f` is what the source sends - a lambda, or a projection of one that closed
/ over the source's own values (syms, skew) - and `args` what the far side
/ runs it on (the window's bounds, a cursor). Each parameter's name in the
/ lambda's body is replaced by the value it was called with, then the tree is
/ rendered by `render`, whose parse-back check decides `qsql against `tree.
/ A column named like a parameter would be taken for the parameter - qSQL
/ itself prefers the column, so keep parameter names off column names, as the
/ sources here do.
/ .
/ NEVER A PARAMETER NAME IN THE TEXT. A value a tree cannot spell as a literal
/ (an empty vector, a general list, a table, a guid's -3! that does not parse
/ back) is put into the tree as the value itself and the WHOLE tree is
/ returned, form `tree: complete, not pasteable - never qSQL that names `s`
/ where the query ran on a value (#3029). A parameter the body never uses
/ costs nothing.
/ .
/ A body of several statements (`r:select ..; flip r`) is not one query to
/ paste - unparse would spell it as the call ";"[..] - so its QUERIES are
/ rendered instead (#3140): every outermost select/exec/update/delete in it,
/ with the arguments substituted and the constant parts folded (`fold`), each
/ checked by `render` and joined by "; ". The form says the text is a part of
/ the program, not the program: `lambda_qsql when every query rendered as
/ qSQL and names no local the body assigns, `lambda_partial when one names
/ such a local (kept as written - its value is the far side's) or fell back
/ to its tree. A body with no query in it, or one that will not parse, is
/ the lambda's text and its arguments, in full, form `lambda. A body of one
/ `:x` return is rendered as its x.
/ .
/ REPLAY. A `tree or `lambda text is complete but cannot be pasted, and a table
/ argument has no literal at all. For those two forms a third item, `replay`,
/ is the call's arguments as text q reads back to the very value: "-9!0x"
/ and the bytes of -8! of the arguments, so `value replay` is `args`, a table,
/ an empty typed vector and a guid included. `qsql and `call forms need none:
/ their text is the query.
/ @param f the lambda or projection the source sends
/ @param args its arguments, a list
/ @return (form; text) for `qsql and `call; (form; text; replay) for `tree, `lambda, `lambda_qsql and `lambda_partial, replay being a string that `value` turns back into args
/ @eg .qetl.qsql.of_call[{[s;t] select from trade where sym=s, time>t};(`EURUSD;2026.10.09D10:00:00.000000000)]  ->  (`qsql;"select from trade where sym=`EURUSD,time>2026.10.09D10:00:00.000000000")
/ @eg first .qetl.qsql.of_call[{[s] select from trade where sym in s};enlist `symbol$()]  ->  `tree
/ @eg value last .qetl.qsql.of_call[{[s] select from trade where sym in s};enlist ([] x:1 2)]  ->  enlist ([] x:1 2)
.qetl.qsql.of_call:{[f;args]
    r:.qetl.qsql.of_call0[f;args];
    $[(first r) in `tree`lambda`lambda_qsql`lambda_partial; r,enlist .qetl.qsql.replay args; r]}

/ Private: the arguments of a call as text that `value` turns back into them.
/ @param args the call's arguments
/ @return "-9!0x" and the serialized bytes of args, in hex
/ @eg value .qetl.qsql.replay (1;`a)  ->  (1;`a)
/ @private
.qetl.qsql.replay:{[args] "-9!0x",raze string -8!args}

/ Private: of_call before the replay text is added.
/ @private
.qetl.qsql.of_call0:{[f;args]
    b:.qetl.qsql.bind[f;args];
    if[(::)~b; :(`lambda; .qetl.qsql.full (f;args))];
    pb:.qetl.qsql.body b 0;
    vals:b 1;
    tree:@[parse;pb 1;{[e] (::)}];
    if[(::)~tree; :(`lambda; .qetl.qsql.full b)];
    if[(count pb 0)<>count vals; :(`lambda; .qetl.qsql.full b)];
    if[.qetl.qsql.statements tree; :.qetl.qsql.of_statements[b;pb 0;vals;tree]];
    if[.qetl.qsql.returns tree; tree:last tree];
    r:.qetl.qsql.resolve[pb 0;vals;tree];
    $[`tree~first r; (`tree; .qetl.qsql.full last r); .qetl.qsql.render last r]}

/ Private: a tree with the call's values put in for the parameters, then the
/ constant parts folded. A value with a literal spelling goes in as the
/ literal; one without (an empty vector, a table) goes in as the value
/ itself, and then the tree can only be shown, not rendered.
/ @param ps the parameter names
/ @param vals the values, in parameter order
/ @param tree a parse tree
/ @return (`ok; resolved tree), or (`tree; tree with the values in) when a value has no literal and the tree uses it
/ @private
.qetl.qsql.resolve:{[ps;vals;tree]
    e:.qetl.qsql.embed each vals;
    / A literal only where it evaluates back to the value it stands for.
    ok:{[v;x] $[(::)~x; 0b; @[{[v;x] v~eval x}[v];x;{[e] 0b}]]}'[vals;e];
    t1:.qetl.qsql.fold .qetl.qsql.subst[(ps where ok)!e where ok;tree];
    bad:where not ok;
    if[count bad;
        t2:.qetl.qsql.subst[(ps bad)!vals bad;t1];
        if[not t2~t1; :(`tree;t2)]];
    (`ok;t1)}

/ Private: a multi-statement body's queries, each resolved and rendered.
/ @param b (lambda; its arguments)
/ @param ps the parameter names
/ @param vals the values, in parameter order
/ @param tree the body's tree, (";";statement;..)
/ @return (form; text): `lambda_qsql, `lambda_partial, or `lambda when the body holds no query
/ @private
.qetl.qsql.of_statements:{[b;ps;vals;tree]
    qs:.qetl.qsql.queries tree;
    if[0=count qs; :(`lambda; .qetl.qsql.full b)];
    locals:.qetl.qsql.locals tree;
    one:{[ps;vals;locals;q]
        r:.qetl.qsql.resolve[ps;vals;q];
        if[`tree~first r; :(0b; .qetl.qsql.full last r)];
        rd:.qetl.qsql.render last r;
        clean:(first[rd] in `qsql`call) and not any locals in .qetl.qsql.names last r;
        (clean; last rd)}[ps;vals;locals] each qs;
    ($[all one[;0]; `lambda_qsql; `lambda_partial]; "; " sv one[;1])}

/ Private: is a parse tree a select, exec, update or delete - (?;t;c;b;a),
/ (?;t;c;b;a;n) or (!;t;c;b;a) with a table, a table's name or another query
/ as t? A functional call qualifies: `quote` turns it into the qSQL form.
/ @private
.qetl.qsql.is_query:{[x]
    if[not (0h=type x) and (count x) in 5 6; :0b];
    if[not any (first x)~/:(?;!); :0b];
    (type x 1) in -11 11 0 98h}

/ Private: every outermost query in a tree, in the order they are written; a
/ query inside another is part of it.
/ @private
.qetl.qsql.queries:{[x]
    if[.qetl.qsql.is_query x; :enlist x];
    if[not 0h=type x; :()];
    raze .z.s each x}

/ Private: the names a body assigns - `r:..` in any statement, at any depth.
/ @private
.qetl.qsql.locals:{[x]
    if[not 0h=type x; :`symbol$()];
    own:$[(3=count x) and ((:)~first x) and -11h=type x 1; enlist x 1; `symbol$()];
    distinct own,raze .z.s each x}

/ Private: every bare symbol in a tree - a column's, a local's or a global's
/ name. A quoted symbol is a vector, so it is not one.
/ @private
.qetl.qsql.names:{[x]
    t:type x;
    $[t=-11h; enlist x; t=0h; distinct raze .z.s each x; t=99h; distinct raze .z.s each value x; `symbol$()]}

/ ------------------------------------------------------------------ FOLDING

/ The primitives a constant part may be made of: casts, arithmetic, enlist.
/ Nothing here reads a table, a global or a handle, so folding can run on any
/ tree without touching the query's data.
.qetl.qsql.pure:($;+;-;*;%;neg;enlist)

/ Private: is a tree node a literal - a value, not a name? A bare symbol is a
/ name; a symbol vector is a quoted symbol; a function is not a value here.
/ @private
.qetl.qsql.literal:{[x] t:type x; ((t<0h) and t<>-11h) or t within 1 19h}

/ Every part of a tree made only of literals and .qetl.qsql.pure primitives,
/ replaced by its value - the cast in `date$(2026.09.22D10:00;..) becomes the
/ dates it means. A part whose value has no literal spelling, or that does not
/ evaluate, is left as written; so is everything that names a column, a local
/ or a global.
/ @param x a parse tree
/ @return the tree, its constant parts folded
/ @eg .qetl.qsql.fold parse "x within `date$(2026.09.22D10:00;2026.09.22D11:00-1)"  ->  (within;`x;2026.09.22 2026.09.22)
.qetl.qsql.fold:{[x]
    if[not (0h=type x) and 0<count x; :x];
    r:.z.s each x;
    / each narrows an all-symbol general list (a column list) to a symbol vector, a QUOTED symbol in a tree: a list nothing folded in is
    / returned as it came, compared element by element (as subst does), since ~ calls the narrowed list different
    if[all r~'x; r:x];
    if[not any (first r)~/:.qetl.qsql.pure; :r];
    if[not all .qetl.qsql.literal each 1_r; :r];
    v:@[{(1b;eval x)};r;{[e] (0b;e)}];
    if[not first v; :r];
    e:.qetl.qsql.embed last v;
    if[(::)~e; :r];
    $[(last v)~@[eval;e;{[x] (::)}]; e; r]}

/ Private: is a parse tree several statements - `a; b` parses to (";";a;b)?
/ @private
.qetl.qsql.statements:{[tree] (0h=type tree) and (1<count tree) and (";")~first tree}

/ Private: is a parse tree one `:x` return - (":";x)?
/ @private
.qetl.qsql.returns:{[tree] (0h=type tree) and (2=count tree) and (":")~first tree}

\d .
