/ test_hdb_dbmaint.q - the dbmaint module (lib/kx-dbmaint, KxSystems/dbmaint 4.0.0) as scripts/hdb/alter.q and fill.q use it
/ (.qt.qproc.hdbdbmaint, #3600): one probe per operation they call, on a small fixture HDB, and the refusal of an engine
/ without the kx.os module the module needs. The probes are in-process, through the module loaded by name as the scripts
/ load it, and run only where kx.os loads (PeachQ, KDB-X 5 with kx.os); the refusal runs everywhere.

.qt.qproc.hdbdbmaint.skip_reason:.qt.support.no_kx_os

/ The module, loaded from the tree, its log silenced.
.qt.qproc.hdbdbmaint.module:{[]
    d:first[system "pwd"],"/lib/kx-dbmaint";
    if[not d in .Q.m.SP; .Q.m.SP,:enlist d];
    m:use`dbmaint;
    m[`setLogger] `info`warn`error!3#enlist {[x]};
    m}

/ A fixture HDB of table t over two dates, enumerated against its sym file.
/ @return its root, a file symbol
.qt.qproc.hdbdbmaint.build:{[]
    r:hsym `$first[system "(cd \"$(mktemp -d)\" && pwd -P)"],"/hdb";
    {[r;d] (` sv r,(`$string d),`t`) set .Q.en[r] ([] time:d+0D 0D01 0D02; sym:`a`b`c; px:1 2 3f; n:4 5 6i)}[r] each 2026.01.01 2026.01.02;
    r}

/ A table's files in one partition.
.qt.qproc.hdbdbmaint.files:{[r;d] key ` sv r,(`$string d),`t}

/ The rows a child q reads from the HDB loaded whole: (exit code; output).
.qt.qproc.hdbdbmaint.select:{[r;query]
    f:first[system "mktemp -d"],"/select.q";
    (hsym `$f) 0: ("system \"l ",(1_string r),"\";";"-1 .j.j ",query,";";"exit 0");
    out:f,".out";
    code:"J"$first system "env ",.qt.support.q_interpreter[]," ",f," -q < /dev/null > ",out," 2>&1; echo $?";
    (code;read0 hsym `$out)}

.qt.qproc.hdbdbmaint.test_addCol_writes_the_column_then_lists_it_in_every_partition:{[t]
    r:.qt.qproc.hdbdbmaint.build[];
    .qt.qproc.hdbdbmaint.module[][`addCol][r;`t;`side;`buy];
    .qunit.assertEquals[get ` sv r,`2026.01.02`t`.d;`time`sym`px`n`side;"listed in .d"];
    .qunit.assertEquals[(.qt.qproc.hdbdbmaint.select[r;"cols t"]) 0;0;"the database loads"];
    .qunit.assertEquals[(get ` sv r,`sym) get ` sv r,`2026.01.02`t`side;3#`buy;"every row holds the default, enumerated"]};

.qt.qproc.hdbdbmaint.test_reorderCols_and_renameCol_change_every_partition:{[t]
    r:.qt.qproc.hdbdbmaint.build[];
    m:.qt.qproc.hdbdbmaint.module[];
    m[`reorderCols][r;`t;`n`px`sym`time];
    m[`renameCol][r;`t;`px;`price];
    .qunit.assertEquals[get ` sv r,`2026.01.01`t`.d;`n`price`sym`time;"reordered and renamed in .d"];
    .qunit.assertFalse[`px in .qt.qproc.hdbdbmaint.files[r;2026.01.02];"the old file is gone"];
    .qunit.assertEquals[(.qt.qproc.hdbdbmaint.select[r;"cols t"]) 0;0;"the database loads"]};

.qt.qproc.hdbdbmaint.test_setAttr_and_rmAttr_change_one_date:{[t]
    r:.qt.qproc.hdbdbmaint.build[];
    m:.qt.qproc.hdbdbmaint.module[];
    m[`setAttr][r;`t;`px;`s;2026.01.02];
    .qunit.assertEquals[(attr get ` sv r,`2026.01.02`t`px;attr get ` sv r,`2026.01.01`t`px);`s`;"only the date named"];
    m[`rmAttr][r;`t;`px;2026.01.02];
    .qunit.assertEquals[attr get ` sv r,`2026.01.02`t`px;`;"and removed again"]};

.qt.qproc.hdbdbmaint.test_fnCol_rewrites_a_column_and_enumerates_a_symbol_result:{[t]
    r:.qt.qproc.hdbdbmaint.build[];
    m:.qt.qproc.hdbdbmaint.module[];
    m[`fnCol][r;`t;`n;{`long$x};2026.01.01];
    .qunit.assertEquals[type get ` sv r,`2026.01.01`t`n;7h;"cast"];
    m[`fnCol][r;`t;`sym;{`z`y`x};2026.01.01];
    .qunit.assertEquals[(.qt.qproc.hdbdbmaint.select[r;"cols t"]) 0;0;"the database loads"];
    .qunit.assertEquals[(get ` sv r,`sym) get ` sv r,`2026.01.01`t`sym;`z`y`x;"symbols enumerated, as written"]};

.qt.qproc.hdbdbmaint.test_plan_reports_a_conflict_and_writes_nothing:{[t]
    r:.qt.qproc.hdbdbmaint.build[];
    before:key ` sv r,`2026.01.01`t;
    p:.qt.qproc.hdbdbmaint.module[][`plan][`renameCol;(r;`t;`px;`n)];
    .qunit.assertTrue[`conflict in p`status;"renaming onto an existing column is a conflict"];
    .qunit.assertTrue[any (p`detail) like "EEXIST*";"saying so"];
    .qunit.assertEquals[key ` sv r,`2026.01.01`t;before;"and nothing changed"]};

.qt.qproc.hdbdbmaint.test_a_rename_stopped_after_linking_leaves_a_loadable_database:{[t]
    r:.qt.qproc.hdbdbmaint.build[];
    p:1_string ` sv r,`2026.01.01`t;
    / dbmaint's first phase: the new name hard-linked beside the old, .d not yet changed
    system "ln ",p,"/px ",p,"/price";
    q:.qt.qproc.hdbdbmaint.select[r;"cols t"];
    .qunit.assertEquals[q 0;0;"the database loads"];
    .qunit.assertEquals[`$/:.j.k last q 1;`date`time`sym`px`n;"with the old name"];
    e:@[{.qt.qproc.hdbdbmaint.module[][`renameCol][x;`t;`px;`price]};r;{x}];
    .qunit.assertTrue[e like "EEXIST*";"and a rerun stops on dbmaint's refusal, naming the file"]};

/ --- an engine without kx.os -------------------------------------------------------------------------

/ The refusal is the script's, so it runs where kx.os is missing; where it is there is nothing to refuse.
.qt.qproc.hdbdbmaintrefusal.test_the_scripts_refuse_an_engine_without_kx_os_saying_what_to_install:{[t]
    if[not count .qt.support.no_kx_os[]; :.qunit.assertTrue[1b;"kx.os loads here: there is nothing to refuse"]];
    d:first system "mktemp -d";
    (hsym `$d,"/schema.q") 0: enlist "";
    run:{[d;cmd] code:"J"$first system "env ",.qt.support.q_interpreter[]," ",cmd," < /dev/null > ",d,"/out 2>&1; echo $?"; (read0 hsym `$d,"/out";code)}[d];
    a:run["scripts/hdb/alter.q -hdb ",d," -table pb -q"];
    f:run["scripts/hdb/fill.q ",d," ",d,"/schema.q -q"];
    .qunit.assertEquals[(a[1];f[1]);1 1;"both exit 1"];
    msg:"needs the kx.os module: install KDB-X 5 or later with kx.os, or run under PeachQ";
    .qunit.assertTrue[(any {0<count x ss y}[;msg] each a 0) and any {0<count x ss y}[;msg] each f 0;"saying what to install"]};
