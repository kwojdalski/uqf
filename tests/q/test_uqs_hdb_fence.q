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
    system"l scripts/processes/uqs_hdb_fence.q"};

.qt.qtorq.fence.afterNamespace_restore:{[]
    delete uqs_savetables, uqs_endofdaysort, uqs_idbreload, idbreload, uqs_inittable, inittable, hdbsettings, savetables, endofdaysort from `.wdb;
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
    .qunit.assertEquals[.wdb.savetables[`:/wdbdir;2026.01.02;0b;`trade];`trade;"and a wrapper returns what the original does"]};

.qt.qtorq.fence.test_a_savedown_holds_the_sym_mutex_and_not_the_root:{[t]
    .wdb.savetables[`:/wdbdir;2026.01.02;0b;`trade];
    .qunit.assertEquals[.qt.qtorq.fence.seen;enlist 10b;"it enumerates against the HDB's sym file, and writes outside the HDB"];
    .qunit.assertEquals[.qt.qtorq.fence.held[];00b;"and gives the mutex up after"]};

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
