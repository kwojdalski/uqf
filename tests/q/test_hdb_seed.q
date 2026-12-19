/ test_hdb_seed.q - `uqs data seed` (scripts/hdb/seed.q) on real on-disk HDBs (.qt.qproc.hdbseed).
/ .
/ Runs the script as a child q over HDBs built in a scratch directory, as test_hdb_staged_restore.q does,
/ and borrows its scratch, run and schema helpers.

/ A nested symbol column holds indices into its HDB's sym file, as a flat one does: seeded as they stand
/ they read, in a target whose sym file is ordered otherwise, as other symbols, with exit 0 (#3539).
.qt.qproc.hdbseed.test_a_nested_symbol_column_is_re_enumerated_against_the_target:{[t]
    if[.qetl.io.on_peachq; :.qunit.assertTrue[1b;"PeachQ cannot write a nested symbol column"]];
    base:.qt.qproc.hdbstaged.scratch[];
    sr:hsym `$src:base,"/src";
    dr:hsym `$dst:base,"/dst";
    rows:([] time:2025.01.01D10+til 3; sym:`A`B`C; px:1 2 3f; srcs:(`x`y;enlist `z;`symbol$()));
    (` sv sr,`2025.01.01`tt`) set .Q.en[sr;rows];
    / the target's sym file already holds other symbols, so the source's indices mean something else there
    (` sv dr,`2025.01.01`other`) set .Q.en[dr;([] time:enlist 2025.01.01D10; sym:enlist `other; v:enlist `z`y`x`w`v)];
    sf:base,"/schema.q";
    (hsym `$sf) 0: enlist "tt:([] time:`timestamp$(); sym:`symbol$(); px:`float$(); srcs:())\n";
    r:.qt.qproc.hdbstaged.run[base;"scripts/hdb/seed.q";src," ",dst," ",sf," - - - 0"];
    .qunit.assertEquals[last r;0;"the seed ran: ",(" | " sv r 0)];
    d:(` sv dr,`2025.01.01`tt`);
    c:get ` sv d,`srcs;
    dom:get ` sv dr,`sym;
    .qunit.assertEquals[{[dom;e] dom `long$e}[dom] each c;(`x`y;enlist `z;`symbol$());"each list reads as the source's symbols"];
    .qunit.assertEquals[(dom `long$get ` sv d,`sym);`A`B`C;"and the flat column too"]};

/ a compressed source column is staged compressed with the same parameters, not plain
.qt.qproc.hdbseed.test_a_compressed_source_column_is_seeded_compressed:{[t]
    base:.qt.qproc.hdbstaged.scratch[];
    sr:hsym `$src:base,"/src";
    dr:hsym `$dst:base,"/dst";
    (` sv sr,`2025.01.01`tt`) set .Q.en[sr;([] time:2025.01.01D10+til 3; sym:`A`B`C; px:1 2 3f)];
    {[f] v:get f; hdel f; (f;17;2;6) set v} each ` sv/:(` sv sr,`2025.01.01`tt),/:`time`sym`px;
    (` sv dr,`2025.01.01`other`) set .Q.en[dr;([] time:enlist 2025.01.01D10; sym:enlist `other; v:enlist 1f)];
    sf:base,"/schema.q";
    (hsym `$sf) 0: enlist "tt:([] time:`timestamp$(); sym:`symbol$(); px:`float$())\n";
    r:.qt.qproc.hdbstaged.run[base;"scripts/hdb/seed.q";src," ",dst," ",sf," - - - 0"];
    .qunit.assertEquals[last r;0;"the seed ran: ",(" | " sv r 0)];
    d:` sv dr,`2025.01.01`tt;
    .qunit.assertEquals[{`long$(-21!x)`zipLevel} each ` sv/:d,/:`time`sym`px;3#6;"each column kept the source's compression"]};
