/ io_hdb_whole.q - is what an HDB's files hold whole? The two questions a reader of stored columns asks before it trusts them.
/ .
/ A partition whose columns have different lengths (what a killed append leaves, or a file cut short) and a symbol position past
/ the end of its domain file both read without an error on KDB-X: rows are lost, values come back null or blank. Whoever
/ reads the files directly asks here and refuses by name. A leaf: it depends on nothing, so the standalone scripts
/ (scripts/hdb/sample.q, seed.q, stage_migration.q, replay_hdb.q) load it alone.

\d .

/ How the columns of a table directory differ in length, "" when they do not. Every column of its .d counts, asked for or
/ not: a torn partition is torn whichever columns a read names. Each is mapped, not read, so it costs a file open. One the
/ caller does not hold is passed by where counting it would read it whole (a nested column, on PeachQ) or where it cannot be
/ mapped at all: that is the caller's to refuse, if it needs it.
/ @param base the table directory, a string with no trailing slash
/ @param held the columns the caller has mapped, a dictionary of name to column
/ @return the first column of each length with it, or ""
/ @eg .qetl.io.uneven["/no/such/hdb/2026.01.05/trades";`time`px!(1 2 3;4 5)]  ->  "time 3, px 2"
.qetl.io.uneven:{[base;held]
    rest:@[get;hsym `$base,"/.d";{[e] `symbol$()}] except key held;
    rest:rest where not (`$string[rest],\:"#") in key hsym `$base;
    n:(count each held),rest!{[base;c] @[{count get x};hsym `$base,"/",string c;{[e] 0N}]}[base] each rest;
    n:(where not null n)#n;
    f:first each group n;
    $[1<count f; ", " sv {string[x]," ",string y}'[value f;key f]; ""]}

/ Refuse symbol positions past the end of the domain they point into: they decode to the blank symbol.
/ @param what the column, as the refusal names it
/ @param f the domain file, or the domain's name when it is a loaded variable
/ @param vals the domain's symbols; anything else (a linked column names a table) has no positions to judge
/ @param ix the positions, or the enumerated values themselves
/ @return ()
/ @throws error naming the column, the entries it needs and those the domain holds
/ @eg .[.qetl.io.require_positions;("tt.sym";`:/db/sym;`a`b;0 2);{x}]  ->  "tt.sym needs 3 entries of `sym, and /db/sym holds 2: put the HDB's own file back (`uqs data sym check` names what needs it)"
.qetl.io.require_positions:{[what;f;vals;ix]
    if[(0=count ix) or not 11h=type vals; :()];
    m:max "j"$ix;
    if[m>=count vals;
        'what," needs ",string[1+m]," entries of `",string[last ` vs f],", and ",$[":"=first string f; 1_string f; string f]," holds ",string[count vals],
            ": put the HDB's own file back (`uqs data sym check` names what needs it)"];
    ()}
