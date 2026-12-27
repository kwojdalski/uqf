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

/ Run the script: (its JSON document, or () when it printed none; its exit code). With no WDB named it says there is none.
.qt.qproc.hdbsym.run:{[args]
    wdb:$[(0<count args ss "-wdb") or 0<count args ss "-no_wdb"; ""; " -no_wdb"];
    .qt.qproc.hdbsym.run_as_given[args,wdb]}

/ Run the script with exactly these arguments: (its JSON document, or (); its exit code).
.qt.qproc.hdbsym.run_as_given:{[args]
    out:.qt.qproc.hdbsym.scratch[],"/out.txt";
    code:"J"$first system "env ",.qt.support.q_interpreter[]," scripts/hdb/sym.q ",args," -json -q < /dev/null > ",out," 2>&1; echo $?";
    lines:read0 hsym `$out;
    js:lines where lines like "{*";
    ($[count js; .j.k last js; ()];code)}

/ Checksum and size of a file as the journal records them, "-" when it is not there.
.qt.qproc.hdbsym.fp:{[f] $[()~key hsym `$f; "-"; first system "cksum < '",f,"'"]}

/ Leave `root` as a compaction killed after two renames does: the clean run `done`'s files beside the live ones, the journal
/ recorded with their checksums, two moves made, the domain last.
.qt.qproc.hdbsym.stop_part_way:{[done;root]
    rel:{[root;f] (count root)_f}[done] each system "find ",done," -type f -not -name '*.d' | sort";
    rel:rel where not rel like "*/px";
    {[done;root;x] system "command cp ",done,x," ",root,x,".uqf-symnew"}[done;root] each rel;
    moves:{[root;x] (root,x,".uqf-symnew";root,x)}[root] each rel;
    / the domain last, as the script orders it
    moves:(moves where not (last each moves) like "*/sym"),moves where (last each moves) like "*/sym";
    doc:`side`live`sidefp`livefp`domains`columns!(moves[;0];moves[;1];.qt.qproc.hdbsym.fp each moves[;0];.qt.qproc.hdbsym.fp each moves[;1];enlist "sym";$[.qt.qproc.hdbsym.nested[]; 4; 2]);
    (hsym `$root,".sym-compact.json") 0: enlist .j.j doc;
    {[m] system "mv ",m[0]," ",m 1} each 2#moves;
    }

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
    .qt.qproc.hdbsym.stop_part_way[done;root];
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

/ Does some line of `lines` (a string or a list of them) hold `text`, as it is? `like` is 'nyi on KDB-X past one wildcard.
.qt.qproc.hdbsym.says:{[lines;text]
    lines:$[10h=type lines; enlist lines; lines];
    any 0<count each {[t;l] l ss t}[text] each lines}

/ --- what the walk sees, and what it refuses (#3498) ---------------------------------------------------------

/ The positions a table directory's enumerated column `c` holds, decoded against the domain FILE.
.qt.qproc.hdbsym.decoded_dir:{[root;dir;c] (get hsym `$root,"/sym") "j"$get hsym `$dir,"/",c}

/ A splayed table at the root enumerated against sym: AAA junk2 BBB CCC.
.qt.qproc.hdbsym.add_root_table:{[root]
    r:hsym `$root;
    keep:@[get;`sym;{[e] `symbol$()}];
    `sym set get ` sv r,`sym;
    (` sv r,`inst`) set ([] s:`sym!1 2 3 5i; lot:10 20 30 40);
    `sym set keep;
    root,"/inst"}

.qt.qproc.hdbsym.test_a_splayed_table_at_the_root_is_walked_and_re_enumerated:{[t]
    root:.qt.qproc.hdbsym.build[];
    dir:.qt.qproc.hdbsym.add_root_table root;
    r:.qt.qproc.hdbsym.run "-hdb ",root;
    .qunit.assertEquals[(first r)`problems;();"healthy"];
    d:first (first r)`domains;
    .qunit.assertEquals[d`used;$[.qt.qproc.hdbsym.nested[]; 5f; 5f];"its positions are counted as used: AAA junk2 BBB AAA CCC"];
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact -apply";
    .qunit.assertEquals[((first r)`status;last r);("applied";0);"applied"];
    .qunit.assertEquals[.qt.qproc.hdbsym.decoded_dir[root;dir;"s"];`AAA`junk2`BBB`CCC;"the root table reads the symbols it did"];
    .qunit.assertEquals[count get hsym `$root,"/sym";4;"and the domain holds what the walk found used, each once"]};

.qt.qproc.hdbsym.test_a_flat_table_or_an_unknown_directory_at_the_root_refuses_the_compaction:{[t]
    root:.qt.qproc.hdbsym.build[];
    r:hsym `$root;
    keep:@[get;`sym;{[e] `symbol$()}];
    `sym set get ` sv r,`sym;
    (` sv r,`flat) set ([] s:`sym!1 2i);
    `sym set keep;
    before:.qt.qproc.hdbsym.snapshot root;
    c:.qt.qproc.hdbsym.run "-hdb ",root;
    .qunit.assertEquals[((first c)`problems;last c);((),();0);"a check finds no defect"];
    .qunit.assertTrue[.qt.qproc.hdbsym.says[(first c)`blockers;"the root's flat table flat is enumerated against sym"];"but says what a compaction would refuse"];
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact -apply";
    .qunit.assertEquals[((first r)`status;last r);("refused";1);"refused"];
    .qunit.assertTrue[.qt.qproc.hdbsym.says[(first r)`refused;"flat table flat"];"naming the table"];
    system "rm -rf ",root,"/flat; mkdir ",root,"/mystery";
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact -apply";
    .qunit.assertTrue[.qt.qproc.hdbsym.says[(first r)`refused;"the root holds mystery"];"a directory it cannot classify"];
    .qunit.assertEquals[(get hsym `$root,"/sym";()~key hsym `$root,".sym-compact.json");(`junk1`AAA`junk2`BBB`AAA`CCC`junk3;1b);"nothing was written"]};

.qt.qproc.hdbsym.test_a_segment_that_is_not_there_is_a_problem_and_never_compacted:{[t]
    root:.qt.qproc.hdbsym.build[];
    base:first system "dirname ",root;
    system "mkdir ",base,"/s1 ",base,"/s2; mv ",root,"/2026.01.01 ",base,"/s1/; mv ",root,"/2026.01.02 ",base,"/s2/";
    (hsym `$root,"/par.txt") 0: (base,"/s1";base,"/s2");
    c:.qt.qproc.hdbsym.run "-hdb ",root;
    .qunit.assertEquals[last c;0;"both segments mounted: healthy"];
    .qunit.assertEquals[((first c)`domains)[0]`used;$[.qt.qproc.hdbsym.nested[]; 4f; 3f];"both are walked"];
    system "mv ",base,"/s2 ",base,"/s2gone";
    before:.qt.qproc.hdbsym.snapshot root;
    c:.qt.qproc.hdbsym.run "-hdb ",root;
    .qunit.assertEquals[last c;1;"a check exits 1"];
    .qunit.assertTrue[.qt.qproc.hdbsym.says[(first c)`problems;"s2 named in par.txt does not exist or cannot be listed"];"naming the segment"];
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact -apply";
    .qunit.assertEquals[((first r)`status;last r);("refused";1);"a compaction refuses"];
    .qunit.assertEquals[.qt.qproc.hdbsym.snapshot root;before;"and writes nothing"]};

.qt.qproc.hdbsym.test_a_column_this_q_cannot_read_is_a_problem_not_not_enumerated:{[t]
    root:.qt.qproc.hdbsym.build[];
    hdel hsym `$root,"/2026.01.02/t/px";
    before:.qt.qproc.hdbsym.snapshot root;
    c:.qt.qproc.hdbsym.run "-hdb ",root;
    .qunit.assertEquals[last c;1;"a check exits 1"];
    .qunit.assertTrue[.qt.qproc.hdbsym.says[(first c)`problems;"partition 2026.01.02 t, column px cannot be read by this q: "];"naming the column"];
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact -apply";
    .qunit.assertEquals[((first r)`status;last r);("refused";1);"refused"];
    .qunit.assertEquals[.qt.qproc.hdbsym.snapshot root;before;"nothing written"]};

.qt.qproc.hdbsym.test_a_table_a_killed_write_left_in_staging_is_a_problem_and_never_compacted:{[t]
    root:.qt.qproc.hdbsym.build[];
    system "mkdir -p ",root,".staging/old/2026.01.01 && mv ",root,"/2026.01.01/t ",root,".staging/old/2026.01.01/t";
    before:.qt.qproc.hdbsym.snapshot root;
    c:.qt.qproc.hdbsym.run "-hdb ",root;
    .qunit.assertEquals[last c;1;"a check exits 1"];
    .qunit.assertTrue[.qt.qproc.hdbsym.says[(first c)`problems;"holds 1 table(s) a killed write left (old/2026.01.01/t)"];"naming it"];
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact -apply";
    .qunit.assertEquals[((first r)`status;last r);("refused";1);"refused"];
    .qunit.assertEquals[.qt.qproc.hdbsym.snapshot root;before;"nothing written"]};

/ An unfinished offline compression keeps the original columns in a backup, enumerated against the present domain: a compaction would
/ change what they read when they are put back. It is refused while the marker stands.
.qt.qproc.hdbsym.test_a_compaction_is_refused_while_an_offline_compression_is_unfinished:{[t]
    root:.qt.qproc.hdbsym.build[];
    j:.qt.qproc.hdbsym.scratch[],"/journal/t.json"; system "mkdir -p ","/" sv -1_"/" vs j; (hsym `$j) 0: enlist "{\"state\":\"installing\"}";
    mk:root,".staging/compress/2026.01.01.t"; system "mkdir -p ","/" sv -1_"/" vs mk; (hsym `$mk) 0: enlist j;
    before:.qt.qproc.hdbsym.snapshot root;
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact -apply";
    .qunit.assertEquals[((first r)`status;last r);("refused";1);"refused"];
    .qunit.assertEquals[.qt.qproc.hdbsym.snapshot root;before;"nothing written"]};

/ A copy kept in quarantine is enumerated against the present domain too: whole, nested in a directory of its own, or with no .d, it refuses the
/ compaction, plan and apply alike. A quarantine directory holding no copy does not.
.qt.qproc.hdbsym.test_a_compaction_is_refused_while_quarantine_keeps_a_copy:{[t]
    root:.qt.qproc.hdbsym.build[]; q:root,".staging/quarantine/";
    system "mkdir -p ",q,"2026.01.02/t.late.9";
    .qunit.assertEquals[last .qt.qproc.hdbsym.run "-hdb ",root," -compact";0;"empty directories hold nothing up"];
    live:root,"/2026.01.01/t";
    system "mkdir -p ",q,"2026.01.01/t.compress.1/backup ",q,"2026.01.01/t.torn && cp -R ",live," ",q,"2026.01.01/t.late.1 && cp ",live,"/s ",q,"2026.01.01/t.torn/s && cp ",live,"/s ",q,"2026.01.01/t.compress.1/backup/s";
    before:.qt.qproc.hdbsym.snapshot root;
    rs:.qt.qproc.hdbsym.run each ("-hdb ",root," -compact";"-hdb ",root," -compact -apply");
    .qunit.assertEquals[{((x 0)`status;x 1)} each rs;2#enlist ("refused";1);"refused, planned or applied"];
    .qunit.assertTrue[all {[r] m:(r 0)`refused; all {[m;n] 0<count m ss n}[m] each ("keeps 3 copies in quarantine";"2026.01.01/t.compress.1";"2026.01.01/t.late.1";"2026.01.01/t.torn";"then delete the copies under")} each rs;"naming the copies and the way past"];
    .qunit.assertEquals[.qt.qproc.hdbsym.snapshot root;before;"nothing written"]};

/ A finished compression can leave its marker behind. It holds nothing up, and a check, which writes nothing, leaves it.
.qt.qproc.hdbsym.test_a_check_leaves_a_finished_compressions_marker:{[t]
    root:.qt.qproc.hdbsym.build[];
    mk:root,".staging/compress/2026.01.01.t"; system "mkdir -p ","/" sv -1_"/" vs mk; (hsym `$mk) 0: enlist "/no/such/journal.json";
    r:.qt.qproc.hdbsym.run "-hdb ",root;
    .qunit.assertFalse[.qt.qproc.hdbsym.says[(first r)`blockers;"an offline compression is unfinished"];"not unfinished"];
    .qunit.assertFalse[()~key hsym `$mk;"and the marker is still there"]};

.qt.qproc.hdbsym.test_a_wdb_save_directory_that_holds_anything_or_is_not_named_refuses:{[t]
    root:.qt.qproc.hdbsym.build[];
    c:.qt.qproc.hdbsym.run_as_given "-hdb ",root;
    .qunit.assertEquals[((first c)`problems;last c);((),();0);"a check without it finds no defect"];
    .qunit.assertTrue[.qt.qproc.hdbsym.says[(first c)`blockers;"the WDB save directory is not named"];"but says what a compaction would refuse"];
    r:.qt.qproc.hdbsym.run_as_given "-hdb ",root," -compact -apply";
    .qunit.assertTrue[.qt.qproc.hdbsym.says[(first r)`refused;"uqs: --no-wdb"];"a compaction told neither refuses, naming the CLI flags"];
    wdb:first system "dirname ",root;
    wdb,:"/wdb";
    / what TorQ's end of day leaves there for the next day: an empty splay, which references no symbol
    (hsym `$wdb,"/2026.01.04/t/") set ([] v:`long$());
    r:.qt.qproc.hdbsym.run "-hdb ",root," -wdb ",wdb," -compact";
    .qunit.assertFalse[.qt.qproc.hdbsym.says[.Q.s1 first r;"WDB save directory"];"empty splays are not in the way"];
    system "rm -rf ",wdb,"/2026.01.04";
    (hsym `$wdb,"/2026.01.03/t/") set ([] v:enlist 1);
    before:.qt.qproc.hdbsym.snapshot root;
    r:.qt.qproc.hdbsym.run "-hdb ",root," -wdb ",wdb," -compact -apply";
    .qunit.assertTrue[.qt.qproc.hdbsym.says[(first r)`refused;"the WDB save directory ",wdb," holds 1 entry"];"a save directory holding a partition refuses"];
    .qunit.assertEquals[.qt.qproc.hdbsym.snapshot root;before;"nothing written"];
    system "rm -rf ",wdb,"/2026.01.03";
    r:.qt.qproc.hdbsym.run "-hdb ",root," -wdb ",wdb," -compact -apply";
    .qunit.assertEquals[((first r)`status;last r);("applied";0);"an empty one is not in the way"];
    r:.qt.qproc.hdbsym.run "-hdb ",root," -wdb ",wdb,"_typo -compact -apply";
    .qunit.assertTrue[.qt.qproc.hdbsym.says[(first r)`refused;"wdb_typo: no such directory"];"a save directory that does not exist refuses, as a typo must not clear the blocker"]};

.qt.qproc.hdbsym.test_a_held_root_is_refused_before_anything_is_scanned:{[t]
    root:.qt.qproc.hdbsym.build[];
    .qetl.io.exclusive_take[hsym `$root;0D;.z.i];
    r:@[{[root] .qt.qproc.hdbsym.run "-hdb ",root," -compact -apply"};root;{[e] .qetl.io.exclusive_give[hsym `$root;.z.i]; 'e}];
    .qetl.io.exclusive_give[hsym `$root;.z.i];
    .qunit.assertTrue[.qt.qproc.hdbsym.says[(first r)`refused;"the HDB write lock is held - "];"refused for the hold"];
    .qunit.assertFalse[`domains in key first r;"and it had not scanned: no domain was read before the hold"]};

.qt.qproc.hdbsym.test_the_plan_the_caller_confirmed_must_be_the_plan_under_the_hold:{[t]
    root:.qt.qproc.hdbsym.build[];
    before:.qt.qproc.hdbsym.snapshot root;
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact -apply -planned sym:7:99:2";
    .qunit.assertTrue[.qt.qproc.hdbsym.says[(first r)`refused;"the HDB is not as it was when the plan was made - planned sym:7:99:2, now sym:7:"];"refused, saying both"];
    .qunit.assertEquals[.qt.qproc.hdbsym.snapshot root;before;"nothing written"];
    p:.qt.qproc.hdbsym.run "-hdb ",root," -compact";
    s:first (first p)`steps;
    spec:":" sv (s`domain;string "j"$s`entries;string "j"$s`after;string "j"$s`columns);
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact -apply -planned ",spec;
    .qunit.assertEquals[((first r)`status;last r);("applied";0);"the plan as confirmed applies"]};

.qt.qproc.hdbsym.test_an_hdb_path_with_a_space_is_compacted:{[t]
    root:.qt.qproc.hdbsym.build[];
    base:first system "dirname ",root;
    spaced:base,"/my hdb";
    system "mv ",root," '",spaced,"'";
    r:.qt.qproc.hdbsym.run "-hdb ",spaced," -compact -apply";
    .qunit.assertEquals[((first r)`status;last r);("applied";0);"applied"];
    .qunit.assertTrue[()~key hsym `$base,"/my";"and no stray directory was made at the first word"]};

.qt.qproc.hdbsym.test_a_root_given_with_a_trailing_slash_backs_up_beside_it_not_inside_it:{[t]
    root:.qt.qproc.hdbsym.build[];
    r:.qt.qproc.hdbsym.run "-hdb ",root,"/ -compact -apply";
    .qunit.assertEquals[((first r)`status;last r);("applied";0);"applied"];
    .qunit.assertTrue[not (first r)[`backup] like root,"/*";"H6: the backup is not inside the HDB"]};

.qt.qproc.hdbsym.test_the_script_runs_from_a_directory_with_a_space_in_its_name:{[t]
    / H4: it loads the lock modules by path, and `\l` refuses a path holding a space
    root:.qt.qproc.hdbsym.build[];
    home:.qt.qproc.hdbsym.scratch[],"/uqf root";
    system "mkdir -p '",home,"/scripts/hdb' '",home,"/src/etl/core'";
    system "command cp scripts/hdb/sym.q '",home,"/scripts/hdb/'";
    system "command cp src/etl/core/*.q '",home,"/src/etl/core/'";
    out:.qt.qproc.hdbsym.scratch[],"/out_space.txt";
    code:"J"$first system "env ",.qt.support.q_interpreter[]," '",home,"/scripts/hdb/sym.q' -hdb ",root," -no_wdb -json -q < /dev/null > ",out," 2>&1; echo $?";
    .qunit.assertEquals[code;0;"the script loaded its lock modules and ran"]};

.qt.qproc.hdbsym.test_the_tap_loads_its_logger_from_a_root_with_a_space_in_its_name:{[t]
    / H5: scripts/processes/torq_tap.q read log.q by `\l`, which refuses such a path ('nyi); what it
    / does after the logger is TorQ's, and absent here, so only the first failure is looked at
    home:.qt.qproc.hdbsym.scratch[],"/uqf root";
    system "mkdir -p '",home,"/src/etl/core'";
    system "command cp src/etl/core/log.q '",home,"/src/etl/core/'";
    out:.qt.qproc.hdbsym.scratch[],"/out_tap.txt";
    system "env UQF_ROOT='",home,"' ",.qt.support.q_interpreter[]," scripts/processes/torq_tap.q -q < /dev/null > ",out," 2>&1; true";
    text:" " sv read0 hsym `$out;
    .qunit.assertTrue[0=count text ss "nyi";"the logger loaded: no 'nyi from the path"]};

.qt.qproc.hdbsym.test_an_hdb_with_no_enumerated_column_or_with_a_second_domain_reports:{[t]
    base:.qt.qproc.hdbsym.scratch[];
    system "mkdir ",base,"/empty";
    c:.qt.qproc.hdbsym.run "-hdb ",base,"/empty";
    .qunit.assertEquals[((first c)`status;last c;(first c)`domains);("ok";0;());"an empty HDB is ok, with no domains"];
    root:.qt.qproc.hdbsym.build[];
    r:hsym `$root;
    `ven set `V1`V2;
    (` sv r,`ven) set ven;
    .Q.dd[r;2026.01.01,`u`] set ([] v:`ven!0 1i);
    ![`.;();0b;enlist `ven];
    hdel ` sv r,`ven;
    c:.qt.qproc.hdbsym.run "-hdb ",root;
    .qunit.assertEquals[last c;1;"a missing second domain: exit 1, not a trace"];
    .qunit.assertTrue[.qt.qproc.hdbsym.says[(first c)`problems;"ven is missing: 1 column(s) are enumerated against it"];"the documented problem"]};

/ a domain file no column names any more is still reported, with every entry unused, and a compaction leaves it be
.qt.qproc.hdbsym.test_a_domain_no_column_uses_is_reported_and_not_compacted:{[t]
    root:.qt.qproc.hdbsym.build[];
    r:hsym `$root;
    (` sv r,`gone) set `a`b`c;
    c:.qt.qproc.hdbsym.run "-hdb ",root;
    d:first ds where {x[`domain]~"gone"} each ds:(first c)`domains;
    .qunit.assertEquals[(d`entries;d`used;d`unused;d`columns);3 0 3 0f;"the domain is reported: three entries, none used"];
    p:.qt.qproc.hdbsym.run "-hdb ",root," -compact";
    .qunit.assertTrue[not any {x[`domain]~"gone"} each (first p)`steps;"and it is not planned for compaction"]};

/ --- a stopped compaction stops every writer (#3498) ---------------------------------------------------------

.qt.qproc.hdbsym.test_a_journal_written_while_the_sym_mutex_was_awaited_refuses_the_write:{[t]
    root:.qt.qproc.hdbsym.build[];
    r:hsym `$root;
    j:.qetl.io.compaction_journal r;
    real:.qetl.io.compaction_refusal;
    .qt.qproc.hdbsym.ticks:0;
    / no journal at the first look (before the wait), one by the time the mutex is held
    .qetl.io.compaction_refusal:{[r] $[1<.qt.qproc.hdbsym.ticks+:1; "the compaction journal appeared"; ""]};
    .qt.qproc.hdbsym.ran:0b;
    e:@[{[r] .qetl.io.sym_locked_within[r;0D;{[x] .qt.qproc.hdbsym.ran:1b; x};enlist 1]; ""};r;{[e] e}];
    .qetl.io.compaction_refusal:real;
    .qunit.assertEquals[e;"the compaction journal appeared";"refused under the mutex"];
    .qunit.assertTrue[not .qt.qproc.hdbsym.ran;"and the body did not run"];
    .qunit.assertEquals[(key hsym `$.qetl.io.hdb_sym_lock r);();"and the sym mutex is given back"]};

.qt.qproc.hdbsym.test_a_stopped_compaction_refuses_every_claim_and_hold_until_it_is_finished:{[t]
    root:.qt.qproc.hdbsym.build[];
    r:hsym `$root;
    j:.qetl.io.compaction_journal r;
    (hsym `$j) 0: enlist "{}";
    msg:"*was stopped part way*";
    .qunit.assertThrows[{[a] .qetl.io.claim_take[a 0;`$"t/*";0D;.z.i]};enlist r;msg;"a write claim"];
    .qunit.assertThrows[{[a] .qetl.io.claim_take_as[a 0;`$"t/*";`read;0D;.z.i]};enlist r;msg;"a read claim"];
    .qunit.assertThrows[{[a] .qetl.io.exclusive_take[a 0;0D;.z.i]};enlist r;msg;"an exclusive hold"];
    .qunit.assertThrows[{[a] .qetl.io.sym_locked_within[a 0;0D;{x};enlist 1]};enlist r;msg;"the sym mutex"];
    .qunit.assertEquals[(key hsym `$.qetl.io.hdb_lock r);();"and the root lock is not left taken by a refusal"];
    / the compaction itself is the one that passes
    .qetl.io.compacting,:`$j;
    e:@[{[r] .qetl.io.exclusive_take[r;0D;.z.i]; 1b};r;{[e] e}];
    .qetl.io.exclusive_give[r;.z.i];
    .qetl.io.compacting:.qetl.io.compacting except `$j;
    hdel hsym `$j;
    .qunit.assertEquals[e;1b;"the process declared as the compaction takes its hold"];
    .qunit.assertEquals[.qetl.io.claim_give .qetl.io.claim_take[r;`$"t/*";0D;.z.i];1b;"and with the journal gone a claim is taken again"]};

.qt.qproc.hdbsym.test_finishing_refuses_when_a_live_file_changed_since_the_plan:{[t]
    done:.qt.qproc.hdbsym.build[];
    .qt.qproc.hdbsym.run "-hdb ",done," -compact -apply";
    root:.qt.qproc.hdbsym.build[];
    .qt.qproc.hdbsym.stop_part_way[done;root];
    / a write the journal did not know of: the domain, which is moved last, gains an entry
    dom:hsym `$root,"/sym";
    dom set (get dom),`NEWSYM;
    before:.qt.qproc.hdbsym.snapshot root;
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact -apply";
    .qunit.assertEquals[((first r)`status;last r;(first r)`failed);("refused";1;"");"refused"];
    .qunit.assertTrue[.qt.qproc.hdbsym.says[(first r)`refused;"the HDB changed since the compaction was planned, so it will not be finished - nothing was moved: "] and .qt.qproc.hdbsym.says[(first r)`refused;"sym: live_changed"];"naming the file"];
    .qunit.assertEquals[.qt.qproc.hdbsym.snapshot root;before;"and nothing moved"]};

/ An HDB whose compaction the script itself left part way: its second rename failed, so its own journal lists the rest.
.qt.qproc.hdbsym.stopped:{[]
    root:.qt.qproc.hdbsym.build[]; shim:.qt.qproc.hdbsym.scratch[];
    (hsym `$shim,"/mv") 0: ("#!/bin/sh";"case \"$*\" in *uqf-symnew*) [ -e '",shim,"/one' ] && exit 1; touch '",shim,"/one';; esac";"exec /bin/mv \"$@\"");
    system "chmod +x ",shim,"/mv";
    path:getenv `PATH; setenv[`PATH;shim,":",path];
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact -apply";
    setenv[`PATH;path];
    .qunit.assertEquals[((first r)`status;()~key hsym `$root,".sym-compact.json");("failed";0b);"stopped, its journal left"];
    root}

/ The journal named every file by its full path: finished from a copy of the data directory it renamed the ORIGINAL's files, and after
/ a move it refused for good.
.qt.qproc.hdbsym.test_a_stopped_compaction_is_finished_in_a_copy_and_after_a_move:{[t]
    root:.qt.qproc.hdbsym.stopped[]; dir:-4_root; copied:.qt.qproc.hdbsym.scratch[],"/copy"; moved:.qt.qproc.hdbsym.scratch[],"/moved";
    was:.qt.qproc.hdbsym.decoded .qt.qproc.hdbsym.build[];
    system "command cp -Rp ",dir," ",copied;
    before:.qt.qproc.hdbsym.snapshot root;
    r:.qt.qproc.hdbsym.run "-hdb ",copied,"/hdb -compact -apply";
    .qunit.assertEquals[((first r)`status;.qt.qproc.hdbsym.decoded copied,"/hdb");("applied";was);"finished in the copy"];
    .qunit.assertEquals[.qt.qproc.hdbsym.snapshot root;before;"and nothing of the original was touched"];
    system "mv ",dir," ",moved;
    r:.qt.qproc.hdbsym.run "-hdb ",moved,"/hdb -compact -apply";
    .qunit.assertEquals[((first r)`status;.qt.qproc.hdbsym.decoded moved,"/hdb");("applied";was);"finished where it was moved to"]};

/ An older version's journal keeps full paths: refused away from its HDB, with the way out, and finished in place.
.qt.qproc.hdbsym.test_an_older_journal_is_finished_in_its_own_place_only:{[t]
    done:.qt.qproc.hdbsym.build[]; .qt.qproc.hdbsym.run "-hdb ",done," -compact -apply";
    root:.qt.qproc.hdbsym.build[]; was:.qt.qproc.hdbsym.decoded root;
    .qt.qproc.hdbsym.stop_part_way[done;root];
    dir:-4_root; other:.qt.qproc.hdbsym.scratch[],"/other";
    refused:{[other;why]
        before:.qt.qproc.hdbsym.snapshot other,"/hdb";
        rs:.qt.qproc.hdbsym.run each ("-hdb ",other,"/hdb -compact"),/:(""; " -apply");
        .qunit.assertTrue[all {[why;r] .qt.qproc.hdbsym.says[(first r)`refused;why]}[why] each rs;"planned or applied: ",why];
        .qunit.assertEquals[.qt.qproc.hdbsym.snapshot other,"/hdb";before;"nothing moved"]};
    system "command cp -Rp ",dir," ",other;
    refused[other;"This HDB is a copy made part way: finish the compaction in ",root];
    system "rm -rf ",other," && mv ",dir," ",other;
    refused[other;"The HDB was moved part way: put it back at ",root];
    system "ln -s ",other," ",dir;
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact -apply";
    .qunit.assertEquals[((first r)`status;.qt.qproc.hdbsym.decoded root);("applied";was);"the way out works: a link at the old place"]};

/ par.txt naming segments inside the root by full path: a copy's still names the original's, where the renames would have been checked.
.qt.qproc.hdbsym.test_a_stopped_compaction_is_refused_where_par_txt_names_the_place_it_came_from:{[t]
    root:.qt.qproc.hdbsym.stopped[]; dir:-4_root; copied:.qt.qproc.hdbsym.scratch[],"/copy"; (hsym `$root,"/par.txt") 0: enlist root,"/s0";
    system "mkdir ",root,"/s0; command cp -Rp ",dir," ",copied;
    ask:{[copied] .qt.qproc.hdbsym.says[(first .qt.qproc.hdbsym.run "-hdb ",copied,"/hdb -compact -apply")`refused;] each ("its par.txt names ";"a segment of that HDB";"which is not there";"Nothing was moved")};
    before:.qt.qproc.hdbsym.snapshot copied;
    .qunit.assertEquals[ask copied;1101b;"a copy names the original's segment"];
    system "mv ",dir," ",dir,".off";
    .qunit.assertEquals[ask copied;1011b;"after a move it is not there"];
    .qunit.assertEquals[.qt.qproc.hdbsym.snapshot copied;before;"nothing moved"]};

/ A segment par.txt names outside the root is shared by a copy of the root.
.qt.qproc.hdbsym.test_a_stopped_compaction_with_segments_elsewhere_is_not_finished_from_a_copy:{[t]
    root:.qt.qproc.hdbsym.stopped[]; copied:.qt.qproc.hdbsym.scratch[],"/copy"; j:root,".sym-compact.json";
    d:.j.k raze read0 hsym `$j; d[`live]:@[d`live;0;{[root;p] root,"/",p}[root]]; (hsym `$j) 0: enlist .j.j d;
    system "command cp -Rp ",(-4_root)," ",copied;
    r:.qt.qproc.hdbsym.run "-hdb ",copied,"/hdb -compact -apply";
    .qunit.assertTrue[.qt.qproc.hdbsym.says[(first r)`refused;"lists files of the HDB at "] and .qt.qproc.hdbsym.says[(first r)`refused;"is a copy made part way"];"refused, naming the original"]};

/ A duplicate symbol in the domain merges two positions; a `p# column whose rows for them are apart no longer keeps it.
/ The apply stopped on it with the backup already made; the plan now refuses it (#3539).
.qt.qproc.hdbsym.test_a_plan_refuses_a_column_whose_attribute_the_merged_duplicates_would_break:{[t]
    root:.qt.qproc.hdbsym.scratch[],"/hdb";
    r:hsym `$root;
    (` sv r,`sym) set `AAA`BBB`AAA;
    .Q.dd[r;2026.01.01,`t`] set ([] s:`sym!0 0 1 1 2 2i; px:til[6]*1f);
    @[.Q.dd[r;2026.01.01,`t];`s;`p#];
    before:.qt.qproc.hdbsym.snapshot root;
    r:.qt.qproc.hdbsym.run "-hdb ",root," -compact";
    .qunit.assertEquals[((first r)`status;last r);("refused";1);"the plan is refused"];
    .qunit.assertTrue[((first r)`refused) like "*attribute*";"naming the attribute: ",(first r)`refused];
    .qunit.assertEquals[.qt.qproc.hdbsym.snapshot root;before;"nothing changed, and no backup was made"]};

/ A link column (`ref!0 1 0, a foreign key) names a table, not a domain file: it is no sym-domain column, so the check
/ passes and a compaction is not refused for a "missing domain file" (#3539). Both a link to a table splayed at the
/ root and one to a table held in the partitions.
.qt.qproc.hdbsym.link_hdb:{[at_root]
    root:.qt.qproc.hdbsym.scratch[],"/hdb";
    r:hsym `$root;
    `sym set `AAA`BBB;
    (` sv r,`sym) set sym;
    ref:.Q.en[r;([] k:`AAA`BBB; v:1 2f)];
    $[at_root; (` sv r,`ref`) set ref; (` sv r,`2026.01.01`ref`) set ref];
    lnk:`ref!0 1 0i;
    (` sv r,`2026.01.01`t`) set .Q.en[r;([] s:`AAA`BBB`AAA; px:1 2 3f)];
    (` sv r,`2026.01.01`t`lnk) set lnk;
    (` sv r,`2026.01.01`t`.d) set `s`px`lnk;
    root}

.qt.qproc.hdbsym.test_a_link_column_is_not_taken_for_a_symbol_domain:{[t]
    {[at_root]
        r:.qt.qproc.hdbsym.run "-hdb ",.qt.qproc.hdbsym.link_hdb at_root;
        .qunit.assertEquals[(last r;(first r)`problems);(0;());"a clean check, link table at the root: ",string at_root];
        .qunit.assertEquals[`$(first r)[`domains][;`domain];enlist `sym;"only the symbol file is a domain"]} each 01b};
