/ test_io_hdb_held.q - what an HDB still holds of what its ledger says was written there (.qetl.io.require_mounted,
/ lost_dates). holds_hdb is tested with the receiver that asks it, in test_io_remote.q.

/ A status directory of its own: every claim in it is this test's.
.qt.qetl.io.claimed_rows.setUp_fresh:{[]
    setenv[`UQF_STATUS_DIR;first system "mktemp -d"];
    .qt.support.reset_coverage_ledger[];}

/ One claim of `held_t`, over the day `d`, of `n` rows written on `touched`.
.qt.qetl.io.claimed_rows.claim:{[d;n;touched] .qetl.coverage.stage_written[`held_t;`;`v1;`timestamp$d;`timestamp$d+1;n;touched]}
/ A new root holding held_t on each day.
.qt.qetl.io.claimed_rows.root:{[days]
    root:`$":",first system "mktemp -d";
    {[root;d] (` sv .Q.par[root;d;`held_t],`) set ([] time:enlist `timestamp$d)}[root] each days;
    root}

/ With the HDB's volume away, a run made a new HDB in the empty mount point and claimed the days, which were then missing for
/ good once it was back. Refused on claims of the run's own key, whatever its range: a daily run asks for a day nobody claimed.
.qt.qetl.io.claimed_rows.test_a_root_without_a_date_is_refused_over_claims_of_its_own_key:{[t]
    empty:.qt.qetl.io.claimed_rows.root `date$(); gone:`$string[empty],"/away/hdb";
    ask:{[root;v] .qetl.io.require_mounted[root;(`held_t;`;v)]};
    .qt.qetl.io.claimed_rows.claim[2026.09.11;0;`date$()];
    .qunit.assertEquals[ask[;`v1] each (empty;gone);(empty;gone);"a first run, or claims of windows without rows: a new HDB is made"];
    .qt.qetl.io.claimed_rows.claim[2026.09.12;3;enlist 2026.09.12];
    {[ask;r] .qunit.assertThrows[ask[r;];`v1;"hdb: the root holds no date, but the ledger claims rows of held_t (v1) in 1 window(s). Volume not mounted? Mount it. A new HDB, or one emptied (by hand, by retention)? Use a status directory of its own*";
        "missing or empty, the ways out are named"]}[ask] each (empty;gone);
    .qunit.assertEquals[ask[empty;`v2];empty;"a new HDB beside another's ledger, under another release"];
    other:.qt.qetl.io.claimed_rows.root enlist 2026.10.01;
    .qunit.assertEquals[ask[other;`v1];other;"a root with other days is mounted: a site's cleanup may have removed the claimed ones"];
    .qetl.coverage.supersede[`held_t;`;`v1;2026.09.12D;2026.09.13D];
    .qunit.assertEquals[ask[empty;`v1];empty;"claims withdrawn with their rows (uqs clean, uqf's retention) refuse nothing"]};

/ What a launcher asks before it opens anything: the same, by the worker's own dataset and release.
.qt.qetl.io.claimed_rows.test_a_launcher_is_refused_by_its_workers_own_claims:{[t]
    w:`demo_deals_backfill; empty:.qt.qetl.io.claimed_rows.root `date$(); other:.qt.qetl.io.claimed_rows.root enlist 2026.10.01;
    spec:{[v] `source_version`range_from`range_to!(v;2026.09.12D;2026.09.13D)};
    .qetl.coverage.stage_written[`demo_deals;`;.qetl.job.bounded.runtime.run_version[.qetl.job.bounded.def w;`v1];2026.09.11D;2026.09.12D;3;enlist 2026.09.11];
    .qunit.assertThrows[.qetl.job.bounded.require_mounted[w;;empty];spec `v1;"hdb: the root holds no date, but the ledger claims rows of demo_deals*";"a day not claimed yet, in a root without a date"];
    .qunit.assertEquals[.qetl.job.bounded.require_mounted[w;spec `v2;empty];empty;"another release claims nothing here"];
    .qunit.assertEquals[.qetl.job.bounded.require_mounted[w;spec `v1;other];other;"nor is a root with a date refused"]};

.qt.qetl.io.claimed_rows.test_a_claimed_date_without_its_table_is_lost:{[t]
    root:.qt.qetl.io.claimed_rows.root 2026.09.11 2026.09.13;
    .qt.qetl.io.claimed_rows.claim'[2026.09.10 2026.09.11 2026.09.12 2026.09.13 2026.09.14;1 1 1 1 0;(enlist 2026.09.10;enlist 2026.09.11;enlist 2026.09.12;2026.09.13 2026.09.15;`date$())];
    ask:{[root;v;f;to] .qetl.io.lost_dates[root;`held_t;(`held_t;`;v);f;to]}[root];
    .qunit.assertEquals[ask[`v1;2026.09.11D;2026.09.12D];`date$();"the range asked holds its rows"];
    .qunit.assertEquals[ask[`v1;2026.09.10D;2026.09.14D];enlist 2026.09.12;"not a day before the HDB's first, which retention took, nor one outside the range"];
    .qunit.assertEquals[ask[`v1;2026.09.10D;2026.09.16D];2026.09.12 2026.09.15;"a day another's rows were filed under counts inside the range"];
    .qunit.assertEquals[ask[`v2;2026.09.10D;2026.09.16D];`date$();"another release claims nothing here"];
    (` sv .Q.par[root;2026.09.12;`held_t],`) set ([] time:`timestamp$());
    .qunit.assertEquals[ask[`v1;2026.09.10D;2026.09.14D];`date$();"an empty table is a day whose source was emptied"]};

/ What a run says of such a date, where its launcher named the HDB: nothing for a worker that writes elsewhere or a dry run.
.qt.qetl.io.claimed_rows.test_a_run_names_the_dates_its_hdb_has_lost:{[t]
    w:`demo_deals_backfill; root:.qt.qetl.io.claimed_rows.root 2026.09.11 2026.09.13;
    .qetl.coverage.stage_written[`demo_deals;`;`v1;2026.09.12D;2026.09.13D;3;enlist 2026.09.12];
    ks:`source_version`range_from`range_to; kept:.qetl.job.bounded.read_state[w] each ks; put:.qetl.job.bounded.write_state[w]'[ks;];
    put (`v1;2026.09.11D;2026.09.14D);
    none:.qetl.job.bounded.lost.notes w;
    .qetl.job.bounded.lost.root:root;
    said:.qetl.job.bounded.lost.notes w;
    keep:.qetl.cfg.override_values; .qetl.cfg.set_override[`mode;"dry_run"]; dry:.qetl.job.bounded.lost.notes w; .qetl.cfg.override_values:keep;
    put kept; .qetl.job.bounded.lost.root:`;
    .qunit.assertEquals[(none;count said;dry);(();1;());"only where an HDB is named, and written to"];
    .qunit.assertTrue[(first said) like "demo_deals is covered but holds no row in the HDB for 1 date(s): 2026.09.12. *";"naming the date"]};
