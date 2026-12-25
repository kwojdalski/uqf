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
/ nobody can tell from it, and every uqf write of the date was refused.
.os.uqs_aside:{[dir]
    p:"/" vs .os.pth dir; d:p count[p]-2; t:last p; q:{"'",ssr[x;"'";"'\\''"],"'"};
    s:first[system "(cd ",q[.os.pth .replay.hdbdir]," && pwd -L)"],".staging";
    if[not ()~key hsym `$old:"/" sv (s;"old";d;t);
        kept:"/" sv (s;"quarantine";d;t,".replayed.",string "j"$.z.p);
        system "mkdir -p ",q "/" sv (s;"quarantine";d); system "mv ",q[old]," ",q kept;
        .lg.o[`replay;"set aside what a killed write left of the day: ",kept]];
    system "rm -rf ",q "/" sv (s;"new";d;t);}
.os.deldir:{[dir] .os.uqs_aside dir; if[not ()~key hsym `$.os.pth dir; .os.uqs_deldir dir]};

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
            (hsym `$string[path],"/") set .Q.en[h;0!0#value t]]}[h;d] each tables[] except .replay.uqs_not_schema;}
