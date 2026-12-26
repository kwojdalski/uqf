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
/ good once it was back.
.qt.qetl.io.claimed_rows.test_a_root_without_a_date_is_refused_while_the_ledger_claims_rows_there:{[t]
    empty:.qt.qetl.io.claimed_rows.root `date$(); gone:`$string[empty],"/away/hdb";
    .qunit.assertEquals[.qetl.io.require_mounted each (empty;gone);(empty;gone);"a first run: nothing is claimed, so a new HDB is made"];
    .qt.qetl.io.claimed_rows.claim[2026.09.11;0;`date$()];
    .qunit.assertEquals[.qetl.io.require_mounted empty;empty;"a claim of an empty window wrote no date"];
    .qt.qetl.io.claimed_rows.claim[2026.09.12;3;enlist 2026.09.12];
    {[r] .qunit.assertThrows[.qetl.io.require_mounted;r;"hdb: the root holds no date, but its ledger claims rows in 1. Volume not mounted? Mount it. Emptied on purpose? Move etl_coverage*";
        "missing or empty, both ways out are named"]} each (empty;gone);
    other:.qt.qetl.io.claimed_rows.root enlist 2026.10.01;
    .qunit.assertEquals[.qetl.io.require_mounted other;other;"a root with other days is mounted: a site's cleanup may have removed the claimed ones"];
    .qetl.coverage.supersede[`held_t;`;`v1;2026.09.12D;2026.09.13D];
    .qunit.assertEquals[.qetl.io.require_mounted empty;empty;"claims withdrawn with their rows (uqs clean, retention) refuse nothing"]};

.qt.qetl.io.claimed_rows.test_a_claimed_date_without_rows_is_lost:{[t]
    root:.qt.qetl.io.claimed_rows.root 2026.09.11 2026.09.13;
    .qt.qetl.io.claimed_rows.claim'[2026.09.11 2026.09.12 2026.09.13 2026.09.14;1 1 1 0;(enlist 2026.09.11;enlist 2026.09.12;2026.09.13 2026.09.15;`date$())];
    ask:.qetl.io.lost_dates[root;`held_t;(`held_t;`;`v1)];
    .qunit.assertEquals[ask[2026.09.11D;2026.09.12D];`date$();"the range asked holds its rows"];
    .qunit.assertEquals[ask[2026.09.11D;2026.09.16D];2026.09.12 2026.09.15;"a date claimed with rows and holding none, wherever the rows were filed; an empty window claims none"];
    .qunit.assertEquals[.qetl.io.lost_dates[root;`held_t;(`held_t;`;`v2);2026.09.11D;2026.09.16D];`date$();"another release claims nothing here"]};
