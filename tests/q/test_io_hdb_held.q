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
/ good once it was back. Refused on claims of the run's own key and range alone: the ledger may be shared by several HDBs.
.qt.qetl.io.claimed_rows.test_a_root_without_a_date_is_refused_over_claims_of_the_same_run:{[t]
    empty:.qt.qetl.io.claimed_rows.root `date$(); gone:`$string[empty],"/away/hdb";
    ask:{[root;v;f;to] .qetl.io.require_mounted[root;(`held_t;`;v);f;to]};
    .qunit.assertEquals[ask[;`v1;2026.09.11D;2026.09.13D] each (empty;gone);(empty;gone);"a first run: nothing is claimed, so a new HDB is made"];
    .qt.qetl.io.claimed_rows.claim[2026.09.11;0;`date$()];
    .qt.qetl.io.claimed_rows.claim[2026.09.12;3;enlist 2026.09.12];
    {[ask;r] .qunit.assertThrows[ask[r;`v1;2026.09.11D;];2026.09.14D;"hdb: the root holds no date, but the ledger claims 1 window(s) of held_t (v1) with rows in this range. Volume not mounted? Mount it. A new or emptied HDB? Give it a status directory of its own*";
        "missing or empty, both ways out are named"]}[ask] each (empty;gone);
    .qunit.assertEquals[(ask[empty;`v1;2026.09.11D;2026.09.12D];ask[empty;`v2;2026.09.11D;2026.09.14D];ask[empty;`v1;2026.09.13D;2026.09.14D]);3#empty;
        "a claim without rows, another release, or days nobody claimed: a new HDB beside another's ledger"];
    other:.qt.qetl.io.claimed_rows.root enlist 2026.10.01;
    .qunit.assertEquals[ask[other;`v1;2026.09.11D;2026.09.14D];other;"a root with other days is mounted: a site's cleanup may have removed the claimed ones"];
    .qetl.coverage.supersede[`held_t;`;`v1;2026.09.12D;2026.09.13D];
    .qunit.assertEquals[ask[empty;`v1;2026.09.11D;2026.09.14D];empty;"claims withdrawn with their rows (uqs clean, retention) refuse nothing"]};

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
