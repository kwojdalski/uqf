/ uqs_replay_clean.q - tpreplay1 empties a day although one of its tables has no partition there, and leaves the day whole.
/ .
/ tickerlogreplay.q's cleanhdb deletes the tables it replays one after another with .os.deldir (`rm -r`), which throws on a
/ directory that is not there: the replay died with the tables before it already deleted, and every later one died there too.
/ A day holding only backfilled tables, or a table added since, is such a day. `uqs data replay` always names the tables
/ (python/uqs/src/uqs/stack/replay_tables.py), so it is reached. Nothing to delete is nothing to do.
/ tpreplay1 loads this BEFORE tickerlogreplay.q, which replays as it loads (VENDORED_LOAD_OVERLAY in
/ python/uqs/src/uqs/stack/procs.py).
if[not `uqs_deldir in key `.os; .os.uqs_deldir:.os.deldir];
/ What a killed uqf write left of the day in <hdb>.staging is set aside with it: beside the replayed table it is a second copy
/ nobody can tell from it, and every uqf write of the date was refused. So is an unfinished offline compression - its backup,
/ its journal entry and, last, the marker that names it: the recovery it prints moves an old column over the replayed rows.
.os.uqs_aside:{[dir]
    p:"/" vs .os.pth dir; d:p count[p]-2; t:last p; at:string "j"$.z.p; q:{"'",ssr[x;"'";"'\\''"],"'"};
    s:first[system "(cd ",q[.os.pth .replay.hdbdir]," && pwd -L)"],".staging";
    if[not ()~key hsym `$old:"/" sv (s;"old";d;t);
        kept:"/" sv (s;"quarantine";d;t,".replayed.",at);
        system "mkdir -p ",q "/" sv (s;"quarantine";d); system "mv ",q[old]," ",q kept;
        .lg.o[`replay;"set aside what a killed write left of the day: ",kept]];
    if[not ()~key hsym `$mark:s,"/compress/",d,".",t;
        scratch:"/" sv -2_"/" vs j:first read0 hsym `$mark;
        kept:"/" sv (s;"quarantine";d;t,".compress.",at); system "mkdir -p ",q kept;
        {[q;kept;f] if[not ()~key hsym `$f 0; system "mv ",q[f 0]," ",q kept,"/",f 1]}[q;kept] each
            ((scratch,"/backup/",d,"/",t;"backup");(j;"journal.json");(mark;"marker"));
        .lg.o[`replay;"set aside an unfinished compression of the day: ",kept]];
    system "rm -rf ",q "/" sv (s;"new";d;t);}
/ After the delete, not before: one that is refused leaves the partition, and a compression's originals are then still where
/ its recovery looks for them. A replay killed between the two is run again, and finds them here again.
.os.deldir:{[dir] if[not ()~key hsym `$.os.pth dir; .os.uqs_deldir dir]; .os.uqs_aside dir};

/ A segment par.txt names relatively is beside the HDB, as q's own load reads it, but KDB-X's .Q.par names it against the
/ working directory, which is TorQ's: the replay wrote the day outside the HDB. PeachQ's already names it against the root.
if[not `uqs_par in key `.Q; .Q.uqs_par:.Q.par];
.Q.par:{[h;d;t] p:.Q.uqs_par[h;d;t];
    $[("/"=first 1_string p) or ()~key ` sv h,`par.txt; p; hsym `$(1_string h),"/",1_string p]};

/ A partition short of a table fails every query of that table over a range that includes the day. TorQ's own replay of the whole
/ log wrote every schema table, empty where the log had none; one given a table list writes the listed ones. So the schema's
/ others are written empty where the day has no directory for them, through TorQ's hook for it, which runs once a log file is
/ saved. A directory that is there is never touched, whatever is in it.
.replay.uqs_not_schema:tables[]
/ @param h the HDB root
/ @param d the day replayed
.replay.postreplay:{[h;d]
    {[h;d;t]
        path:.Q.par[h;d;t];
        if[()~key path;
            .lg.o[`replay;"the day has no ",string[t],": writing it empty"];
            (hsym `$string[path],"/") set .Q.en[h;0!0#value t]]}[h;d] each tables[] except .replay.uqs_not_schema;
    / the replay enumerated outside the coordinator: the sym file's size is recorded, as after any write (uqs_sym_check.q)
    @[{.qtorq.sym_check.record[]};::;::];}
