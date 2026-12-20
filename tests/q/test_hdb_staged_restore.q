/ test_hdb_staged_restore.q - the tools that read a table as missing put back what a killed write left in staging first
/ (.qt.qproc.hdbstaged, #2866).
/ .
/ A writer killed between its swap's two renames leaves the only copy of a day's table in <root>.staging/old. fill.q,
/ `alter -fill` and seed.q each took that day for missing a table: fill and alter wrote an empty one over it, whose
/ presence the next write's sweep read as the replacement - and deleted the retired rows. seed planned the day as
/ held-by-nothing and replaced it without overwrite. Each now restores, under its hold, before it decides what is missing.
/ The state is made by hand, as a kill leaves it: the table directory moved into the staging area.

.qt.qproc.hdbstaged.scratch:{[] first system "(cd \"$(mktemp -d)\" && pwd -P)"}

/ A root with 2025.01.01/tt of `n` rows, then retired into <root>.staging/old as a kill between the swap's renames leaves it.
/ @return the root, as a string
.qt.qproc.hdbstaged.killed:{[base;name;syms]
    root:base,"/",name;
    r:hsym `$root;
    (` sv r,`2025.01.01`tt`) set .Q.en[r;([] time:2025.01.01D10+til count syms; sym:syms; px:1.0*1+til count syms)];
    system "mkdir -p ",root,".staging/old/2025.01.01 && mv ",root,"/2025.01.01/tt ",root,".staging/old/2025.01.01/tt";
    root}

/ The rows `tt` holds on 2025.01.01 as the partition's files read, -1 when it is not there.
.qt.qproc.hdbstaged.rows:{[root]
    d:hsym `$root,"/2025.01.01/tt";
    $[()~key ` sv d,`.d; -1; count get ` sv d,`px]}

.qt.qproc.hdbstaged.schema:"tt:([] time:`timestamp$(); sym:`symbol$(); px:`float$())\n"

/ Run a script as a child q from the repository root: (its output lines; exit code).
.qt.qproc.hdbstaged.run:{[base;script;args]
    out:base,"/out.txt";
    code:"J"$first system "env ",.qt.support.q_interpreter[]," ",script," ",args," -q < /dev/null > ",out," 2>&1; echo $?";
    (read0 hsym `$out;code)}

.qt.qproc.hdbstaged.test_the_fill_restores_a_killed_writes_table_instead_of_writing_an_empty_one:{[t]
    if[count .qt.support.no_kx_os[]; :.qunit.assertTrue[1b;"skipped: ",.qt.support.no_kx_os[]]];
    base:.qt.qproc.hdbstaged.scratch[];
    root:.qt.qproc.hdbstaged.killed[base;"hdb";`A`B`C];
    sf:base,"/schema.q";
    (hsym `$sf) 0: enlist .qt.qproc.hdbstaged.schema;
    r:.qt.qproc.hdbstaged.run[base;"scripts/hdb/fill.q";root," ",sf];
    .qunit.assertEquals[last r;0;"the fill ran"];
    .qunit.assertEquals[.qt.qproc.hdbstaged.rows root;3;"the day's three rows are back, not an empty table"];
    .qunit.assertTrue[()~key hsym `$root,".staging/old/2025.01.01/tt";"and nothing is left retired"]};

.qt.qproc.hdbstaged.test_alter_fill_restores_a_killed_writes_table_instead_of_writing_an_empty_one:{[t]
    if[count .qt.support.no_kx_os[]; :.qunit.assertTrue[1b;"skipped: ",.qt.support.no_kx_os[]]];
    if[.qetl.io.on_peachq; :.qunit.assertTrue[1b;"alter.q refuses PeachQ"]];
    base:.qt.qproc.hdbstaged.scratch[];
    root:.qt.qproc.hdbstaged.killed[base;"hdb";`A`B`C];
    r:.qt.qproc.hdbstaged.run[base;"scripts/hdb/alter.q";"-hdb ",root," -fill -apply -table tt"];
    .qunit.assertEquals[.qt.qproc.hdbstaged.rows root;3;"the day's three rows are back (", (" | " sv r 0),")"]};

.qt.qproc.hdbstaged.test_a_seed_without_overwrite_skips_a_day_the_target_holds_only_in_staging:{[t]
    if[count .qt.support.no_kx_os[]; :.qunit.assertTrue[1b;"skipped: ",.qt.support.no_kx_os[]]];
    base:.qt.qproc.hdbstaged.scratch[];
    src:base,"/src";
    sr:hsym `$src;
    (` sv sr,`2025.01.01`tt`) set .Q.en[sr;([] time:2025.01.01D10 2025.01.01D11; sym:`X`Y; px:100 200f)];
    root:.qt.qproc.hdbstaged.killed[base;"dst";`A`B`C];
    sf:base,"/schema.q";
    (hsym `$sf) 0: enlist .qt.qproc.hdbstaged.schema;
    r:.qt.qproc.hdbstaged.run[base;"scripts/hdb/seed.q";src," ",root," ",sf," - - - 0"];
    .qunit.assertEquals[last r;0;"the seed ran: ",(" | " sv r 0)];
    .qunit.assertEquals[.qt.qproc.hdbstaged.rows root;3;"the target's own three rows stay"];
    .qunit.assertTrue[any (r 0) like "*skipped 1*";"and the day is reported skipped"]};
