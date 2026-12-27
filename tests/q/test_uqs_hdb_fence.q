/ test_uqs_hdb_fence.q - TorQ's own HDB writes, inside uqf's coordinator (scripts/processes/uqs_hdb_fence.q,
/ #3076). The vendored .wdb functions are stood in for by doubles that record what is held while they run;
/ the overlay is loaded over them, as VENDORED_LOAD_OVERLAY loads it over wdb.q, and everything is put back.

.qt.qtorq.fence.beforeNamespace_load:{[]
    system"rm -rf build/test-fence";
    system"mkdir -p build/test-fence/hdb";
    `.qt.qtorq.fence.had_wdb set `wdb in key `;
    `.qt.qtorq.fence.saved set $[.qt.qtorq.fence.had_wdb; get `.wdb; ()];
    root:hsym `$"build/test-fence/hdb";
    .wdb.hdbsettings:(`compression`hdbdir)!(();root);
    / each double records whether the sym mutex and the root lock were held while it ran
    .wdb.savetables:{[dir;pt;forcesave;tablename] .qt.qtorq.fence.seen,:enlist .qt.qtorq.fence.held[]; tablename};
    .wdb.endofdaysort:{[dir;pt;tablist;writedownmode;mergelimits;hdbsettings;mergemethod]
        .qt.qtorq.fence.seen,:enlist .qt.qtorq.fence.held[]; pt};
    .wdb.inittable:{[t;pt] .qt.qtorq.fence.seen,:enlist .qt.qtorq.fence.held[]; t};
    .wdb.idbreload:{[pt] .qt.qtorq.fence.seen,:enlist .qt.qtorq.fence.held[]; pt};
    .wdb.endofdaysave:{[dir;pt] .qt.qtorq.fence.seen,:enlist .qt.qtorq.fence.held[]; pt};
    .wdb.doreload:{[pt] .qt.qtorq.fence.seen,:enlist pt; neg[.qt.qtorq.fence.tier] "reloaded:1b"};
    .wdb.handler:{[x] .qt.qtorq.fence.seen,:enlist x; .wdb.reloadcomplete:1b};
    system"l scripts/processes/uqs_hdb_fence.q"};

.qt.qtorq.fence.afterNamespace_restore:{[]
    delete uqs_doreload, doreload, uqs_handler, handler, uqs_savetables, uqs_endofdaysort, uqs_idbreload, idbreload, uqs_inittable, inittable, uqs_endofdaysave, endofdaysave, hdbsettings, savetables, endofdaysort from `.wdb;
    if[.qt.qtorq.fence.had_wdb; `.wdb set .qt.qtorq.fence.saved];
    if[not .qt.qtorq.fence.had_wdb; delete wdb from `.];
    delete fence from `.qtorq;
    system"rm -rf build/test-fence"};

.qt.qtorq.fence.setUp_clear:{[]
    `.qt.qtorq.fence.seen set ();
    r:.wdb.hdbsettings`hdbdir;
    system"rm -rf ",.qetl.io.hdb_claims[r]," ",.qetl.io.hdb_lock[r]," ",.qetl.io.hdb_sym_lock[r]};

/ (sym mutex held; root lock held) right now.
.qt.qtorq.fence.held:{[]
    r:.wdb.hdbsettings`hdbdir;
    (not ()~key hsym `$.qetl.io.hdb_sym_lock r; not ()~key hsym `$.qetl.io.hdb_lock r)}

.qt.qtorq.fence.test_the_vendored_functions_are_kept:{[t]
    .qunit.assertTrue[all `uqs_savetables`uqs_endofdaysort in key `.wdb;"the originals, under names of their own"];
    .qunit.assertEquals[.wdb.savetables[`:/wdbdir;2026.01.02;1b;`trade];`trade;"and a wrapper returns what the original does"]};

.qt.qtorq.fence.test_a_savedown_holds_the_sym_mutex_and_not_the_root:{[t]
    .wdb.savetables[`:/wdbdir;2026.01.02;1b;`trade];
    .qunit.assertEquals[.qt.qtorq.fence.seen;enlist 10b;"it enumerates against the HDB's sym file, and writes outside the HDB"];
    .qunit.assertEquals[.qt.qtorq.fence.held[];00b;"and gives the mutex up after"]};

.qt.qtorq.fence.test_a_timer_tick_with_nothing_to_save_takes_no_lock:{[t]
    / TorQ's timer calls savetables for every table every tick: under maxrows it writes nothing, so it must not take
    / the mutex (nor wait behind a backfill holding it) - a live compaction journal would refuse it otherwise
    r:.wdb.hdbsettings`hdbdir;
    j:.qetl.io.compaction_journal r;
    hsym[`$j] 0: enlist "renames";
    `.wdb.maxrows set {[t] 10};
    `.qt.qtorq.fence.few set ([] x:1 2 3);
    got:@[.wdb.savetables[`:/wdbdir;2026.01.02;0b;];`.qt.qtorq.fence.few;{x}];
    system"rm -f ",j;
    delete maxrows from `.wdb;
    .qunit.assertEquals[got;0b;"nothing saved, as the vendored body says, and no refusal"];
    .qunit.assertEquals[.qt.qtorq.fence.seen;();"the vendored body was not even called"]};

.qt.qtorq.fence.test_end_of_day_holds_the_root_exclusively:{[t]
    .wdb.endofdaysort[`:/wdbdir;2026.01.02;()!();`default;();.wdb.hdbsettings;`part];
    .qunit.assertEquals[.qt.qtorq.fence.seen;enlist 11b;"the root lock and the sym mutex, for its merge, move and reload"];
    .qunit.assertEquals[.qt.qtorq.fence.held[];00b;"and gives both up after"]};

.qt.qtorq.fence.test_a_save_inside_end_of_day_runs_within_its_hold:{[t]
    / TorQ's end of day can save inside the sort (savetables from endofdaysort): the hold it has is enough
    f:{[dir;pt;tablist;writedownmode;mergelimits;hdbsettings;mergemethod] .wdb.savetables[dir;pt;1b;`trade]; pt};
    saved:.wdb.uqs_endofdaysort;
    .wdb.uqs_endofdaysort:f;
    got:@[.wdb.endofdaysort[`:/wdbdir;2026.01.02;()!();`default;();.wdb.hdbsettings;];`part;{x}];
    .wdb.uqs_endofdaysort:saved;
    .qunit.assertEquals[got;2026.01.02;"it completes, not waiting on itself"];
    .qunit.assertEquals[.qt.qtorq.fence.seen;enlist 11b;"the save ran inside the hold"]};

.qt.qtorq.fence.test_end_of_day_waits_for_a_backfills_claim:{[t]
    r:.wdb.hdbsettings`hdbdir;
    other:"J"$first system"ps -o ppid= -p ",string .z.i;
    e:.qetl.io.claim_take[r;`$"trade/*";0D;other];
    saved:.qtorq.fence.wait;
    .qtorq.fence.wait:0D00:00:00.2;
    got:@[.wdb.endofdaysort[`:/wdbdir;2026.01.02;()!();`default;();.wdb.hdbsettings;];`part;{x}];
    .qtorq.fence.wait:saved;
    .qetl.io.claim_give e;
    .qunit.assertTrue[got like "hdb claim: could not take*";"a backfill mid-write holds end of day off until it is done"];
    .qunit.assertEquals[.qt.qtorq.fence.seen;();"and the sort did not run beside it"]};

.qt.qtorq.fence.test_end_of_day_waits_out_a_stopped_compaction_journal:{[t]
    / refused at once, end of day kept TorQ's partition on its day, and the next day's rows were saved under it
    r:.wdb.hdbsettings`hdbdir;
    j:.qetl.io.compaction_journal r;
    saved:.qtorq.fence.wait;
    .qtorq.fence.wait:0D00:00:05;
    hsym[`$j] 0: enlist "renames";
    system"(sleep 0.5; rm -f ",j,") >/dev/null 2>&1 &";
    t0:.z.p;
    got:@[.wdb.endofdaysave[`:/wdbdir;];2026.01.02;{x}];
    waited:.z.p-t0;
    .qtorq.fence.wait:0D00:00:00.3;
    hsym[`$j] 0: enlist "renames";
    eod:@[.wdb.endofdaysort[`:/wdbdir;2026.01.02;()!();`default;();.wdb.hdbsettings;];`part;{x}];
    .qtorq.fence.wait:saved;
    system"rm -f ",j;
    .qunit.assertEquals[got;2026.01.02;"the end-of-day save waits for the journal to go, then saves"];
    .qunit.assertTrue[waited>0D00:00:00.4;"rather than throwing at once"];
    .qunit.assertTrue[eod like "*was stopped part way*";"a sort the journal outlasts is refused, loudly: ",eod];
    .qunit.assertEquals[.qt.qtorq.fence.seen;enlist 00b;"and nothing ran beside it"]};

.qt.qtorq.fence.test_an_intraday_savedown_is_refused_at_once_on_a_compaction_journal:{[t]
    / the timer's savedown and inittable must not block the WDB's updates and queries for the whole wait
    r:.wdb.hdbsettings`hdbdir;
    j:.qetl.io.compaction_journal r;
    saved:.qtorq.fence.wait;
    .qtorq.fence.wait:0D00:00:02;
    hsym[`$j] 0: enlist "renames";
    t0:.z.p;
    s:@[.wdb.savetables[`:/wdbdir;2026.01.02;1b;];`trade;{x}];
    i:@[.wdb.inittable[;2026.01.02];`trade;{x}];
    took:.z.p-t0;
    .qtorq.fence.wait:saved;
    system"rm -f ",j;
    .qunit.assertTrue[took<0D00:00:01;"no wait: ",string took];
    .qunit.assertTrue[s like "*was stopped part way*";"the savedown is refused: ",s];
    .qunit.assertTrue[i like "*was stopped part way*";"and the empty table: ",i];
    .qunit.assertEquals[.qt.qtorq.fence.seen;();"neither ran"]};

.qt.qtorq.fence.test_end_of_day_reloads_after_its_hold_is_given_up:{[t]
    / idbreload makes a sync call to the WDB, which may be waiting on the sym mutex: it must not run held
    f:{[dir;pt;tablist;writedownmode;mergelimits;hdbsettings;mergemethod] .wdb.idbreload pt+1; pt};
    saved:.wdb.uqs_endofdaysort;
    .wdb.uqs_endofdaysort:f;
    got:.wdb.endofdaysort[`:/wdbdir;2026.01.02;()!();`default;();.wdb.hdbsettings;`part];
    .wdb.uqs_endofdaysort:saved;
    .qunit.assertEquals[got;2026.01.02;"end of day returns what it did"];
    .qunit.assertEquals[.qt.qtorq.fence.seen;enlist 00b;"and idbreload ran once, with neither lock held"];
    .qunit.assertEquals[.qtorq.fence.defer;0b;"and the deferral is over"]};

.qt.qtorq.fence.test_idbreload_outside_end_of_day_runs_at_once:{[t]
    .wdb.idbreload 2026.01.03;
    .qunit.assertEquals[.qt.qtorq.fence.seen;enlist 00b;"nothing to defer"]};

.qt.qtorq.fence.test_an_empty_table_is_made_holding_the_sym_mutex:{[t]
    got:.wdb.inittable[`trade;2026.01.02];
    .qunit.assertEquals[got;`trade;"it returns what the original does"];
    .qunit.assertEquals[.qt.qtorq.fence.seen;enlist 10b;"its .Q.en runs under the sym mutex, not the root"];
    .qunit.assertEquals[.qt.qtorq.fence.held[];00b;"which is given up after"]}

/ `uqs start wdb1 --no-lock` (#3484): the flag on the start line lifts the fence's own savedown and end-of-day
/ locks. Proved in a child q, because the flag is read from the process's own command line: it loads the
/ coordinator and the fence as wdb1 does, runs both wrappers, and says what was held while they ran.
.qt.qtorq.fence.probe:{[flag]
    f:"build/test-fence/probe.q";
    (hsym `$f) 0: (
        "\\l src/etl/core/log.q";
        "\\l src/etl/core/status.q";
        "\\l src/etl/core/backfill_state.q";
        "\\l src/etl/core/lock_wait.q";
        "\\l src/etl/core/io_hdb.q";
        "\\l src/etl/core/io_hdb_claims.q";
        ".wdb.hdbsettings:(`compression`hdbdir)!(();hsym `$\"build/test-fence/probe_hdb\");";
        "held:{r:.wdb.hdbsettings`hdbdir; string sum (not ()~key hsym `$.qetl.io.hdb_sym_lock r; not ()~key hsym `$.qetl.io.hdb_lock r)};";
        ".wdb.savetables:{[dir;pt;forcesave;tablename] -1 \"savedown held \",.wdb.held[]; tablename};";
        ".wdb.endofdaysort:{[dir;pt;tablist;writedownmode;mergelimits;hdbsettings;mergemethod] -1 \"eod held \",.wdb.held[]; pt};";
        ".wdb.inittable:{[t;pt] t};";
        ".wdb.idbreload:{[pt] pt};";
        ".wdb.endofdaysave:{[dir;pt] pt}; .wdb.doreload:{[pt] pt}; .wdb.handler:{[x] x};";
        ".wdb.held:held;";
        "\\l scripts/processes/uqs_hdb_fence.q";
        "-1 \"lifted \",string `int$.qetl.io.locks_lifted[];";
        ".wdb.savetables[`:x;2026.01.02;1b;`trade];";
        ".wdb.endofdaysort[`:x;2026.01.02;()!();`default;();.wdb.hdbsettings;`part];";
        "exit 0");
    system "rm -rf build/test-fence/probe_hdb*";
    system "env UQF_STATUS_DIR=build/test-fence/status ",.qt.support.q_interpreter[]," ",f," ",flag," -q < /dev/null 2>&1"}

.qt.qtorq.fence.test_the_start_flag_no_lock_lifts_the_fences_locks:{[t]
    locked:.qt.qtorq.fence.probe "";
    lifted:.qt.qtorq.fence.probe "-no_lock";
    .qunit.assertTrue[any locked like "lifted 0";"a start without the flag leaves the locks on"];
    .qunit.assertTrue[any locked like "savedown held 1";"and a savedown holds the sym mutex"];
    .qunit.assertTrue[any locked like "eod held 2";"and end of day the root lock too"];
    .qunit.assertTrue[any lifted like "lifted 1";"-no_lock lifts the process's locks"];
    .qunit.assertTrue[any lifted like "savedown held 0";"a savedown then takes no sym mutex"];
    .qunit.assertTrue[any lifted like "eod held 0";"and end of day takes no root lock"]};

/ The reloads left the WDB when it was back in its main loop: busy for longer than its wait, it told the gateway first.
.qt.qtorq.fence.test_the_tiers_are_asked_to_reload_before_anything_else_is_done:{[t]
    port:.qt.support.free_port[]; f:"build/test-fence/tier.q"; (hsym `$f) 0: enlist "reloaded:0b;";
    pid:.qt.support.spawn_q[f;port;"";"build/test-fence/tier.out"];
    .qt.support.await_serving[port;30;"a tier";"build/test-fence/tier.out"];
    hs:hopen each 2#`$":localhost:",string port;
    `.qt.qtorq.fence.tier set hs 0;
    had:@[get;`.servers;{[e] ::}];
    `.servers set `getservers`SERVERS!({[h;c;ty;a;b;o] $[ty=`hdb; ([] w:enlist h); ([] w:`int$())]}[hs 0];([] procname:enlist `hdb1; proctype:enlist `hdb; w:enlist hs 0));
    .wdb.reloadorder:`hdb`rdb; .wdb.hdbtypes:`hdb; .wdb.rdbtypes:`rdb; .wdb.gatewaytypes:`gateway;
    / asked over another handle, in the same call: what is still in this process's own buffer is not there yet
    got:{[h] .wdb.doreload 2026.01.02; h "reloaded"} hs 1;
    $[had~(::); ![`.;();0b;enlist `servers]; `.servers set had]; delete reloadorder, hdbtypes, rdbtypes, gatewaytypes from `.wdb;
    hclose each hs; .qt.support.stop_pid pid;
    .qunit.assertEquals[got;1b;"the reload is with the tier when .wdb.doreload returns"]};

.qt.qtorq.fence.test_the_gateway_is_told_again_of_a_tier_that_reloaded_late:{[t]
    .wdb.informgateway:{[m] .qt.qtorq.fence.seen,:enlist first m};
    delete reloadcomplete from `.wdb;
    .wdb.handler `on_time; on_time:.qt.qtorq.fence.seen; .wdb.handler `late;
    delete informgateway, reloadcomplete from `.wdb;
    .qunit.assertEquals[on_time;enlist `on_time;"within the wait the gateway is TorQ's to tell"];
    .qunit.assertEquals[.qt.qtorq.fence.seen;`on_time`late`reloadend;"after it, told of the answer"]};

/ wdb1 died between the move and the reloads: the RDB held two days for ever, and every query of both tiers failed on it.
.qt.qtorq.fence.test_a_new_wdb_tells_the_tiers_of_a_day_moved_and_not_told:{[t]
    b:first system "mktemp -d"; was:(.wdb.hdbsettings;.wdb.doreload); had:@[get;`.servers;{[e] ::}];
    system "mkdir -p ",b,"/hdb/2026.01.05 ",b,"/hdb/2026.01.06 ",b,"/wdbhdb/2026.01.06 ",b,"/wdbhdb/2026.01.08";
    .wdb.hdbsettings:enlist[`hdbdir]!enlist hsym `$b,"/hdb"; .wdb.savedir:hsym `$b,"/wdbhdb";
    .wdb.rdbtypes:`rdb; .wdb.gatewaytypes:`gateway; .wdb.sorttypes:`sort; proc:@[get;`.proc.proctype;`]; `.proc.proctype set `wdb;
    .wdb.doreload:{[pt] .qt.qtorq.fence.seen,:`$string pt}; .wdb.informgateway:{[m] .qt.qtorq.fence.seen,:enlist first m};
    ask:{[sorts;days] `.servers set enlist[`getservers]!enlist {[sorts;days;c;ty;a;b;o] $[ty=`sort; ([] w:sorts#1i); ([] w:enlist {[d;q] d}[days])]}[sorts;days]; .qtorq.fence.reload_owed[]};
    lg:@[get;`.lg;{[e] ::}]; `.lg set enlist[`w]!enlist {[a;b]};
    got:ask[0] each (enlist 2026.01.08;2026.01.05 2026.01.06 2026.01.07 2026.01.08);
    / while a sort process is up the gateway is its to tell, not a new WDB's
    ask[1;enlist 2026.01.08]; `.proc.proctype set `sort; ask[1;enlist 2026.01.08];
    $[null proc; ![`.proc;();0b;enlist `proctype]; `.proc.proctype set proc];
    $[lg~(::); ![`.;();0b;enlist `lg]; `.lg set lg];
    .wdb.hdbsettings:was 0; .wdb.doreload:was 1; delete savedir, rdbtypes, gatewaytypes, sorttypes, informgateway from `.wdb;
    $[had~(::); ![`.;();0b;enlist `servers]; `.servers set had];
    .qunit.assertEquals[got;(`date$();enlist 2026.01.05);"nothing on any other start; then the day the HDB holds, not one still to be written nor one it lacks"];
    .qunit.assertEquals[.qt.qtorq.fence.seen;`reloadend`2026.01.05`reloadend;"as an end of day tells them; and the gateway of the end of a reload that nobody ended, once, by the process that sorts"]};

/ hdb1 started less than five minutes before the roll: wdb1 had no connection to it yet, did not ask it, and nobody did later.
.qt.qtorq.fence.test_a_tier_not_reached_at_end_of_day_is_asked_once_it_is:{[t]
    had:@[get;;{[e] ::}] each `.servers`.timer`.lg`.proc; `.qt.qtorq.fence.later set ();
    .wdb.hdbtypes:`hdb; .wdb.rdbtypes:`rdb; .wdb.gatewaytypes:`gateway; .wdb.reloadorder:`hdb`rdb; was:.wdb.uqs_doreload; .wdb.uqs_doreload:{[pt] .qt.qtorq.fence.seen,:`$string pt};
    `.servers set `getservers`retry`SERVERS!({[a;b;c;d;e] ([] w:`int$())};{[] .qt.qtorq.fence.seen,:enlist `retry};([] procname:`hdb1`hdb2`stp1; proctype:`hdb`hdb`stp; w:0N 0N 0Ni));
    `.timer set enlist[`one]!enlist {[at;f;d;c] .qt.qtorq.fence.later,:enlist f}; `.lg set enlist[`w]!enlist {[a;b]}; `.proc set enlist[`cp]!enlist {[] .z.p};
    tick:{[] f:last .qt.qtorq.fence.later; `.qt.qtorq.fence.later set (); value f; count .qt.qtorq.fence.later};
    .wdb.doreload 2026.01.05; a:tick[]; `.servers.SERVERS set update w:7i from .servers.SERVERS where procname=`hdb1; b:tick[];
    c:tick[]; .wdb.uqs_doreload:was; delete hdbtypes, rdbtypes, gatewaytypes, reloadorder from `.wdb;
    {[n;v] $[v~(::); ![`.;();0b;enlist `$1_string n]; n set v]}'[`.servers`.timer`.lg`.proc;had];
    .qunit.assertEquals[(a;b;c);1 1 1;"it looks again each minute, for the one that never comes too"];
    .qunit.assertEquals[.qt.qtorq.fence.seen;`retry`2026.01.05`retry`2026.01.05;"tried once more before the reload; asked again when hdb1 is there, and not for hdb2"]};

.qt.qtorq.fence.test_the_day_is_opened_once_a_sort_process_has_moved_the_last:{[t]
    .wdb.savedir:hsym `$first system "mktemp -d"; .wdb.currentpartition:2026.01.06; .wdb.initmissingtables:{[pt] .qt.qtorq.fence.seen,:pt};
    system "mkdir ",d:(1_string .wdb.savedir),"/2026.01.05"; .qtorq.fence.open_day[]; a:count .qt.qtorq.fence.seen;
    system "rm -r ",d; .qtorq.fence.open_day[]; delete savedir, currentpartition, initmissingtables from `.wdb;
    .qunit.assertEquals[(a;.qt.qtorq.fence.seen);(0;enlist 2026.01.06);"not beside a day still waiting for it"]};

/ A savedown judges the day the WDB saves into; one left over from before stopped every save of today.
.qt.qtorq.fence.test_only_the_day_being_saved_is_judged_with_the_hdb:{[t]
    .qunit.assertEquals[.qetl.io.domain_also[];`symbol$();"a process with no WDB directory of its own"];
    b:first system "mktemp -d"; r:hsym `$b,"/hdb"; w:hsym `$b,"/wdbhdb";
    put:{[r;d;day;s] (` sv d,(`$string day),`trade`) set .Q.en[r;([] sym:s)]}[r];
    put[r;2026.01.05;enlist `A]; put[w;2026.01.07;`A`B]; put[w;2026.01.06;`A`B`C];
    k:get f:` sv r,`sym;
    .wdb.savedir:w; .wdb.currentpartition:2026.01.07;
    judge:{[r;f;s] f set s; .qetl.io.domain_judged:(`symbol$())!(); @[.qetl.io.require_domain;r;{[e] e}]}[r;f];
    got:(.qetl.io.domain_also[];judge 2#k;judge 1#k);
    delete savedir, currentpartition from `.wdb;
    .qunit.assertEquals[got 0;enlist ` sv w,`2026.01.07;"today's directory"];
    .qunit.assertEquals[got 1;"";"an earlier day that needs more does not stop the save"];
    .qunit.assertTrue[got[2] like "hdb: the sym file holds 1 entries and wdbhdb/2026.01.07/trade.sym*";"today's own rows do"]};
