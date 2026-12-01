/ test_hdb_crypto_markout_fill.q - a markout window computed without part of its books is patched
/ later by a restatement under on_conflict `fill (#3087).
/ .
/ The first run has no ETH-USDT books, so f2's rows come out unavailable (null reference and bps);
/ the second adds them and runs under a new source_version with on_conflict fill. Its rows for f1
/ and f3 were complete (or unpriceable by the clock) before and must be exactly what was stored,
/ time included; f2's become the scored ones, each row whole.

.qt.qpipe.job.hdb_crypto_markout_backfill.fill.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    .qt.support.reset_snapshots[];
    }

.qt.qpipe.job.hdb_crypto_markout_backfill.fill.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_CRYPTO_MARKOUTS;""];
    .qetl.job.bounded.state.release_lock `hdb_crypto_markout_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_crypto_markout_backfill;
    `crypto_markout set 0#.qetl.plant.shape `crypto_markout;
    .qt.support.reset_snapshots[];
    }

.qt.qpipe.job.hdb_crypto_markout_backfill.fill.tearDown_release:{[]
    .qetl.cfg.reset[];
    / the on_conflict override the test sets outlives cfg.reset, and a later suite's worker would read it
    .qetl.cfg.set_layers[()!();()!();()!()];
    .qpipe.job.hdb_crypto_markout_backfill.cleanup[];
    }

/ The fixture without the ETH-USDT books.
.qt.qpipe.job.hdb_crypto_markout_backfill.fill.no_eth:{[]
    f:.qpipe.source.hdb_crypto_markouts.fixture[];
    @[f;`market_data;{select from x where not sym=`$"ETH-USDT"}]}

/ The full fixture with every BTC-USDT book moved up: what f1 would be recomputed to, were it restated.
.qt.qpipe.job.hdb_crypto_markout_backfill.fill.drifted:{[]
    f:.qpipe.source.hdb_crypto_markouts.fixture[];
    @[f;`market_data;{update bid:bid+5f, ask:ask+5f from x where sym=`$"BTC-USDT"}]}

/ One window over the fixture's day, run under `version with the fixture replaced by `f`.
.qt.qpipe.job.hdb_crypto_markout_backfill.fill.run_as:{[version;f]
    keep:(.qetl.source.def `hdb_crypto_markouts)`fixture;
    .[`.qetl.source.sources;(`hdb_crypto_markouts;`fixture);:;f];
    d:.qt.qpipe.job.hdb_crypto_markout_backfill.day[];
    .qpipe.job.hdb_crypto_markout_backfill.init[.qt.qpipe.job.hdb_crypto_markout_backfill.spec_for[version;d 0;d 1]];
    r:@[{.qpipe.job.hdb_crypto_markout_backfill.run[]};::;{[e] `threw,e}];
    .qpipe.job.hdb_crypto_markout_backfill.cleanup[];
    .[`.qetl.source.sources;(`hdb_crypto_markouts;`fixture);:;keep];
    if[`threw~first r; 'last r];
    r}

.qt.qpipe.job.hdb_crypto_markout_backfill.fill.test_a_restatement_under_fill_patches_the_gap_rows_and_keeps_the_complete_ones:{[t]
    .qpipe.transform.crypto_markout_outputs.pin[];
    r1:.qt.qpipe.job.hdb_crypto_markout_backfill.fill.run_as[`v1;{.qt.qpipe.job.hdb_crypto_markout_backfill.fill.no_eth[]}];
    before:`fill_id`horizon`kind`step xasc get `crypto_markout;
    gap:select from before where fill_id~\:"f2";
    .qunit.assertEquals[(r1`state;count before);(`completed;12);"v1 wrote every row of the window"];
    .qunit.assertTrue[all `unavailable=gap`status;"f2 is unavailable without its books"];
    .qunit.assertTrue[all null gap`markout_bps;"with no bps"];
    .qetl.cfg.set_override[`on_conflict;"fill"];
    / f1 recomputed on the drifted books differs - which is what a kept row must not take
    f1_again:select from .qetl.transform.apply[`hdb_crypto_markout_long;.qt.qpipe.job.hdb_crypto_markout_backfill.fill.drifted[]] where fill_id~\:"f1";
    .qunit.assertFalse[(delete time from f1_again)~delete time from select from before where fill_id~\:"f1";"the drift is real: f1 would change if rewritten"];
    r2:.qt.qpipe.job.hdb_crypto_markout_backfill.fill.run_as[`v2;{.qt.qpipe.job.hdb_crypto_markout_backfill.fill.drifted[]}];
    after:`fill_id`horizon`kind`step xasc get `crypto_markout;
    .qunit.assertEquals[(r2`state;count after);(`completed;12);"v2 added no row and deleted none"];
    .qunit.assertEquals[select from after where not fill_id~\:"f2";select from before where not fill_id~\:"f2";
        "f1 and f3 are exactly as stored, time included"];
    patched:select from after where fill_id~\:"f2";
    .qunit.assertTrue[not any `unavailable=patched`status;"f2's rows are no longer unavailable"];
    .qunit.assertFalse[any null (select from patched where kind=`total)`markout_bps;"and carry their bps"];
    scored:select from .qetl.transform.apply[`hdb_crypto_markout_long;.qt.qpipe.job.hdb_crypto_markout_backfill.fill.drifted[]] where fill_id~\:"f2";
    .qunit.assertEquals[patched;`fill_id`horizon`kind`step xasc scored;"each is the v2 computation's row whole, time included"]};
