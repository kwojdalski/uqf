/ test_hdb_sym.q - scripts/hdb/sym.q, behind `uqs data sym check` and `uqs data sym compact` (.qt.qproc.hdbsym, #3494).
/ .
/ The script exits when it has run, so each test runs it as a child q over a scratch HDB built here: two date partitions
/ of a table `t`, its `s` column enumerated against a sym file that holds three symbols no column uses and `AAA` twice,
/ and on KDB-X a nested `tags` column (PeachQ cannot write one). What a column decodes to is read back from the files,
/ by position against the domain file, never through this process's own `sym`.

.qt.qproc.hdbsym.scratch:{[] first system "(cd \"$(mktemp -d)\" && pwd -P)"}

.qt.qproc.hdbsym.nested:{[] not .qetl.io.on_peachq}

/ The fixture: sym `junk1`AAA`junk2`BBB`AAA`CCC`junk3; s holds 1 1 3 and 3 4, p# on the first partition.
/ @return the root, as a string
.qt.qproc.hdbsym.build:{[]
    root:.qt.qproc.hdbsym.scratch[],"/hdb";
    r:hsym `$root;
    keep:@[get;`sym;{[e] `symbol$()}];
    `sym set `junk1`AAA`junk2`BBB`AAA`CCC`junk3;
    (` sv r,`sym) set sym;
    t1:([] s:`sym!1 1 3i; px:1 2 3f);
    t2:([] s:`sym!3 4i; px:4 5f);
    if[.qt.qproc.hdbsym.nested[]; t1:t1,'([] tags:(`sym!enlist 5i;`sym!1 3i;`sym!`int$())); t2:t2,'([] tags:(`sym!enlist 1i;`sym!enlist 3i))];
    .Q.dd[r;2026.01.01,`t`] set t1;
    @[.Q.dd[r;2026.01.01,`t];`s;`p#];
    .Q.dd[r;2026.01.02,`t`] set t2;
    `sym set keep;
    root}

/ Run the script: (its JSON document, or () when it printed none; its exit code).
.qt.qproc.hdbsym.run:{[args]
    out:.qt.qproc.hdbsym.scratch[],"/out.txt";
    code:"J"$first system "env ",.qt.support.q_interpreter[]," scripts/hdb/sym.q ",args," -json -q < /dev/null > ",out," 2>&1; echo $?";
    lines:read0 hsym `$out;
    js:lines where lines like "{*";
    ($[count js; .j.k last js; ()];code)}

/ What every enumerated column decodes to, by partition: decoded against the domain FILE, by position.
.qt.qproc.hdbsym.decoded:{[root]
    r:hsym `$root;
    dom:get ` sv r,`sym;
    {[r;dom;d]
        p:` sv r,(`$string d),`t;
        out:enlist[`s]!enlist dom "j"$get ` sv p,`s;
        if[.qt.qproc.hdbsym.nested[]; out[`tags]:{[dom;x] dom "j"$x}[dom] each get ` sv p,`tags];
        out}[r;dom] each 2026.01.01 2026.01.02}

.qt.qproc.hdbsym.snapshot:{[root] fs:system "find ",root," -type f | sort"; fs!read1 each hsym each `$fs}

/ --- check ---------------------------------------------------------------------------------------------------

.qt.qproc.hdbsym.test_a_healthy_domain_reports_what_it_holds_and_what_is_used:{[t]
    r:.qt.qproc.hdbsym.run "-hdb ",.qt.qproc.hdbsym.build[];
    .qunit.assertEquals[last r;0;"healthy: exit 0"];
    d:first (first r)`domains;
    used:$[.qt.qproc.hdbsym.nested[]; 4f; 3f];
    .qunit.assertEquals[(d`domain;d`entries;d`used;d`duplicates);("sym";7f;used;1f);"seven entries, the used ones counted, AAA twice"];
    .qunit.assertEquals[(first r)`status;"ok";"ok"]};

.qt.qproc.hdbsym.test_a_position_past_the_domains_end_is_a_problem_naming_its_column:{[t]
    root:.qt.qproc.hdbsym.build[];
    / a sym file cut short, as a crash mid-append leaves it: s holds position 4, now past the end
    (hsym `$root,"/sym") set `junk1`AAA`junk2`BBB;
    r:.qt.qproc.hdbsym.run "-hdb ",root;
    .qunit.assertEquals[last r;1;"exit 1"];
    p:(first r)`problems;
    .qunit.assertTrue[any p like "partition 2026.01.02 t.s holds position *, past the end (4 entries)";"naming the partition and the column"]};

.qt.qproc.hdbsym.test_a_missing_or_malformed_domain_is_a_problem:{[t]
    root:.qt.qproc.hdbsym.build[];
    hdel hsym `$root,"/sym";
    r:.qt.qproc.hdbsym.run "-hdb ",root;
    .qunit.assertEquals[last r;1;"a missing domain: exit 1"];
    .qunit.assertTrue[any 0<count each ((first r)`problems) ss\: " is missing: ";"named"];
    (hsym `$root,"/sym") set 1 2 3;
    r:.qt.qproc.hdbsym.run "-hdb ",root;
    .qunit.assertTrue[any 0<count each ((first r)`problems) ss\: " is not a symbol list";"one that is not symbols, named"]};

/ --- compact --------------------------------------------------------------------------------------------------

.qt.qproc.hdbsym.test_a_plan_writes_nothing:{[t]
    root:.qt.qproc.hdbsym.build[];
    before:.qt.qproc.hdbsym.snapshot root;
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact";
    .qunit.assertEquals[((first r)`status;last r);("planned";0);"planned"];
    s:first (first r)`steps;
    after:$[.qt.qproc.hdbsym.nested[]; 3f; 2f];
    .qunit.assertEquals[(s`entries;s`after);(7f;after);"seven entries become the used ones, each once"];
    .qunit.assertEquals[.qt.qproc.hdbsym.snapshot root;before;"no file changed"]};

.qt.qproc.hdbsym.test_a_compaction_keeps_every_value_and_attribute_and_backs_the_domain_up:{[t]
    root:.qt.qproc.hdbsym.build[];
    was:.qt.qproc.hdbsym.decoded root;
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact -apply";
    .qunit.assertEquals[((first r)`status;last r);("applied";0);"applied"];
    want:$[.qt.qproc.hdbsym.nested[]; `AAA`BBB`CCC; `AAA`BBB];
    .qunit.assertEquals[get hsym `$root,"/sym";want;"the used symbols, each once, in the order the domain held them"];
    .qunit.assertEquals[.qt.qproc.hdbsym.decoded root;was;"every column decodes to what it did"];
    .qunit.assertEquals[attr get hsym `$root,"/2026.01.01/t/s";`p;"p# kept"];
    .qunit.assertEquals[get hsym `$((first r)`backup),"/sym";`junk1`AAA`junk2`BBB`AAA`CCC`junk3;"the old domain backed up beside the root"];
    .qunit.assertTrue[()~key hsym `$root,".sym-compact.json";"the journal is gone"];
    again:.qt.qproc.hdbsym.run "-hdb ",root;
    .qunit.assertEquals[(((first again)`domains)[0]`unused;last again);(0f;0);"a second check finds nothing to compact"]};

.qt.qproc.hdbsym.test_a_domain_with_a_problem_is_never_compacted:{[t]
    root:.qt.qproc.hdbsym.build[];
    (hsym `$root,"/sym") set `junk1`AAA`junk2`BBB;
    before:.qt.qproc.hdbsym.snapshot root;
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact -apply";
    .qunit.assertEquals[((first r)`status;last r);("refused";1);"refused"];
    .qunit.assertEquals[.qt.qproc.hdbsym.snapshot root;before;"and nothing written"]};

.qt.qproc.hdbsym.test_a_compaction_stopped_in_its_renames_is_finished_by_the_next:{[t]
    / the end state, from a clean run on one copy
    done:.qt.qproc.hdbsym.build[];
    .qt.qproc.hdbsym.run "-hdb ",done," -compact -apply";
    / a copy stopped part way: its side files written (the clean run's files), the journal recorded, two moves made
    root:.qt.qproc.hdbsym.build[];
    was:.qt.qproc.hdbsym.decoded root;
    rel:{[root;f] (count root)_f}[done] each system "find ",done," -type f -not -name '*.d' | sort";
    rel:rel where not rel like "*/px";
    {[done;root;x] system "command cp ",done,x," ",root,x,".uqf-symnew"}[done;root] each rel;
    moves:{[root;x] (root,x,".uqf-symnew";root,x)}[root] each rel;
    / the domain last, as the script orders it
    moves:(moves where not (last each moves) like "*/sym"),moves where (last each moves) like "*/sym";
    (hsym `$root,".sym-compact.json") 0: enlist .j.j enlist[`moves]!enlist moves;
    {[m] system "mv ",m[0]," ",m 1} each 2#moves;
    r:.qt.qproc.hdbsym.run "-hdb ",root;
    .qunit.assertEquals[last r;1;"check reports the stopped compaction"];
    .qunit.assertTrue[any ((first r)`problems) like "a compaction was stopped part way*";"and how to finish it"];
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact -apply";
    .qunit.assertEquals[((first r)`status;last r);("applied";0);"finished"];
    .qunit.assertEquals[.qt.qproc.hdbsym.decoded root;was;"every column decodes to what it did"];
    .qunit.assertEquals[get hsym `$root,"/sym";get hsym `$done,"/sym";"the same domain as the run that was not stopped"]};

.qt.qproc.hdbsym.test_a_compressed_column_is_written_compressed_as_it_was:{[t]
    root:.qt.qproc.hdbsym.build[];
    f:hsym `$root,"/2026.01.02/t/s";
    v:get f;
    (f;17;2;6) set v;
    before:-21!f;
    .qunit.assertTrue[0<count before;"the fixture's column is compressed"];
    was:.qt.qproc.hdbsym.decoded root;
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact -apply";
    .qunit.assertEquals[last r;0;"applied"];
    after:-21!f;
    .qunit.assertEquals[after`algorithm`logicalBlockSize`zipLevel;before`algorithm`logicalBlockSize`zipLevel;"compressed as it was"];
    .qunit.assertEquals[.qt.qproc.hdbsym.decoded root;was;"and decodes as it did"]};
