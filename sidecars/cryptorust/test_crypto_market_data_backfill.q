/ test_crypto_market_data_backfill.q - the crypto_market_data source, its
/ five-level fold and its bounded worker (.qpipe.source.crypto_market_data,
/ .qpipe.transform.crypto_market_data, .qpipe.job.crypto_market_data_backfill).
/ .
/ No ODBC driver and no DuckDB file are needed, and none is used. What these
/ prove is everything on this side of the driver: the SQL each window sends
/ (bounds half-open, rounded UP to the millisecond), the conversion of what
/ KX's ODBC client hands back into the contract's types, the fold of twenty
/ level columns into four vectors, the quality gate, and a full run on the
/ fixture path. Whether DuckDB answers that SQL with the right rows was
/ checked against cryptorust's own data/market_data.duckdb, outside q; a run
/ against the file itself needs the driver - see the source's header.


/ Hour n of 2026.09.11, the fixture's date. Earlier than the 2026.09.25
/ capture it is drawn from, because .qetl.io.hdb refuses rows dated today or
/ later - see the source's fixture.
.qt.qpipe.job.crypto_market_data_backfill.h:{[n] 2026.09.11D00:00:00.000000000+(n*0D01)}

.qt.qpipe.job.crypto_market_data_backfill.spec_for:{[version;from_n;to_n]
    `source_version`range_from`range_to!(version;.qt.qpipe.job.crypto_market_data_backfill.h[from_n];.qt.qpipe.job.crypto_market_data_backfill.h[to_n])}

/ What KX's ODBC client returns for sql_for's statement, derived from the
/ fixture rather than typed out again: epoch milliseconds as longs, the text
/ columns as strings, and the snapshot flag as the INTEGER the SQL casts it
/ to. Derived, so a column added to the source cannot be forgotten here.
.qt.qpipe.job.crypto_market_data_backfill.driver_rows:{[]
    t:.qpipe.source.crypto_market_data.fixture[];
    t:@[t;`source_time`local_time;{"j"$(x-1970.01.01D00:00)%1000000}];
    t:@[t;`venue`sym`trade_side;{string x}];
    @[t;`is_snapshot;{"i"$x}]}

.qt.qpipe.job.crypto_market_data_backfill.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

.qt.qpipe.job.crypto_market_data_backfill.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_CRYPTO_MARKET_DATA;""];
    setenv[`UQF_CRYPTO_CAPTURE_GLOB;""];
    .qetl.job.bounded.state.release_lock `crypto_market_data_backfill;
    .qetl.job.bounded.state.clear_checkpoint `crypto_market_data_backfill;
    `crypto_market_data set 0#.qpipe.transform.crypto_market_data.book;
    }

.qt.qpipe.job.crypto_market_data_backfill.tearDown_release:{[] setenv[`UQF_CRYPTO_CAPTURE_GLOB;""]; .qpipe.job.crypto_market_data_backfill.cleanup[];}

/ --- the SQL a window sends ----------------------------------------------

.qt.qpipe.job.crypto_market_data_backfill.test_a_bound_rounds_up_to_the_millisecond:{[t]
    .qunit.assertEquals[.qpipe.source.crypto_market_data.epoch_ms_bound[.qt.qpipe.job.crypto_market_data_backfill.h[21]];
        "1789160400000";
        "a whole millisecond is itself"];
    .qunit.assertEquals[.qpipe.source.crypto_market_data.epoch_ms_bound[1+.qt.qpipe.job.crypto_market_data_backfill.h[21]];
        "1789160400001";
        "one nanosecond past it is the NEXT millisecond - flooring here would refetch the one before on every window"]};

.qt.qpipe.job.crypto_market_data_backfill.test_the_window_is_half_open:{[t]
    sql:.qpipe.source.crypto_market_data.sql_for[.qt.qpipe.job.crypto_market_data_backfill.h[21];.qt.qpipe.job.crypto_market_data_backfill.h[22]];
    .qunit.assertTrue[sql like "* WHERE timestamp_ms >= 1789160400000 AND timestamp_ms < 1789164000000 *";
        ">= the lower bound and < the upper, so a row on a boundary is fetched once"]};

.qt.qpipe.job.crypto_market_data_backfill.test_the_bound_is_not_a_function_of_the_column:{[t]
    sql:.qpipe.source.crypto_market_data.sql_for[.qt.qpipe.job.crypto_market_data_backfill.h[21];.qt.qpipe.job.crypto_market_data_backfill.h[22]];
    .qunit.assertEquals[sum sql like "*epoch_ns(*";0b;
        "timestamp_ms is compared as it stands, so DuckDB can still skip row groups by min/max"]};

.qt.qpipe.job.crypto_market_data_backfill.test_a_window_is_ordered:{[t]
    sql:.qpipe.source.crypto_market_data.sql_for[.qt.qpipe.job.crypto_market_data_backfill.h[21];.qt.qpipe.job.crypto_market_data_backfill.h[22]];
    .qunit.assertTrue[sql like "* ORDER BY timestamp_ms, symbol, latency_count";
        "the same window is the same table on every fetch"]};

.qt.qpipe.job.crypto_market_data_backfill.test_the_select_list_renames_what_duckdb_calls_it:{[t]
    sql:.qpipe.source.crypto_market_data.sql_for[.qt.qpipe.job.crypto_market_data_backfill.h[21];.qt.qpipe.job.crypto_market_data_backfill.h[22]];
    .qunit.assertTrue[sql like "SELECT timestamp_ms AS source_time, local_timestamp_ms AS local_time, venue, symbol AS sym, CAST(is_snapshot AS INTEGER) AS is_snapshot,*";
        "the four columns DuckDB spells differently, and the boolean the driver's handling of is unmeasured"]};

.qt.qpipe.job.crypto_market_data_backfill.test_the_sql_selects_from_the_declared_table:{[t]
    sql:.qpipe.source.crypto_market_data.sql_for[.qt.qpipe.job.crypto_market_data_backfill.h[21];.qt.qpipe.job.crypto_market_data_backfill.h[22]];
    .qunit.assertTrue[sql like "* FROM ",string[.qetl.source.def[`crypto_market_data]`table_name]," *";
        "sql_for reads table_name rather than spelling it again - the dumped file calls it market_data and the live one market_data_live, and that is the only difference between them"]};

/ --- reading shards while the recorder runs (#1079) ---------------------

.qt.qpipe.job.crypto_market_data_backfill.test_a_capture_glob_reads_the_shards_not_the_locked_file:{[t]
    setenv[`UQF_CRYPTO_CAPTURE_GLOB;"/rec/data/live*.parquet"];
    sql:.qpipe.source.crypto_market_data.sql_for[.qt.qpipe.job.crypto_market_data_backfill.h[21];.qt.qpipe.job.crypto_market_data_backfill.h[22]];
    setenv[`UQF_CRYPTO_CAPTURE_GLOB;""];
    .qunit.assertTrue[0<count ss[sql;" FROM read_parquet('/rec/data/live[*].parquet', union_by_name=true) WHERE "];
        "the finalised shards are the relation, so the recorder's DuckDB write lock is never taken"];
    .qunit.assertEquals[.qpipe.source.crypto_market_data.from_expr[];"market_data_live";
        "unset, the declared table is read exactly as before"]};

.qt.qpipe.job.crypto_market_data_backfill.test_a_relative_capture_glob_is_refused:{[t]
    setenv[`UQF_CRYPTO_CAPTURE_GLOB;"data/live*.parquet"];
    .qunit.assertThrows[.qpipe.source.crypto_market_data.from_expr;::;"crypto_market_data: UQF_CRYPTO_CAPTURE_GLOB must be an absolute glob*";
        "a relative glob resolves against the backfill's directory, so it is refused rather than matching nothing"]};

.qt.qpipe.job.crypto_market_data_backfill.test_the_source_points_at_the_live_view:{[t]
    .qunit.assertEquals[.qetl.source.def[`crypto_market_data]`table_name;`market_data_live;
        "data/live.duckdb's view over the rolling parquet shards, not the dumped market_data table"]};

.qt.qpipe.job.crypto_market_data_backfill.test_every_level_column_is_read:{[t]
    sql:.qpipe.source.crypto_market_data.sql_for[.qt.qpipe.job.crypto_market_data_backfill.h[21];.qt.qpipe.job.crypto_market_data_backfill.h[22]];
    .qunit.assertEquals[count where {[s;f] s like "*",string[f],"*"}[sql] each .qpipe.source.crypto_market_data.level_fields;
        20;
        "five levels, bid and ask, price and size - a column not selected is a null vector nobody notices"]};

/ --- what the driver hands back ----------------------------------------

.qt.qpipe.job.crypto_market_data_backfill.test_driver_rows_become_the_contract:{[t]
    .qunit.assertTrue[.qetl.source.validate[`crypto_market_data;.qpipe.source.crypto_market_data.adapt .qt.qpipe.job.crypto_market_data_backfill.driver_rows[]];
        "epoch milliseconds become timestamps, strings become symbols, the integer flag becomes a boolean"]};

.qt.qpipe.job.crypto_market_data_backfill.test_adapt_is_the_inverse_of_what_the_driver_did:{[t]
    .qunit.assertEquals[.qpipe.source.crypto_market_data.adapt .qt.qpipe.job.crypto_market_data_backfill.driver_rows[];
        .qpipe.source.crypto_market_data.fixture[];
        "nothing is lost on the way out and back - the source records milliseconds, and so does the round trip"]};

.qt.qpipe.job.crypto_market_data_backfill.test_adapt_reads_the_snapshot_flag_as_a_flag:{[t]
    r:.qpipe.source.crypto_market_data.adapt update is_snapshot:0 1 0 1 0 1i from .qt.qpipe.job.crypto_market_data_backfill.driver_rows[];
    .qunit.assertEquals[r`is_snapshot;010101b;"1 is true and 0 is false, not a long nobody compared"]};

.qt.qpipe.job.crypto_market_data_backfill.test_adapt_puts_columns_in_contract_order:{[t]
    r:.qpipe.source.crypto_market_data.adapt `trade_side`venue xcols .qt.qpipe.job.crypto_market_data_backfill.driver_rows[];
    .qunit.assertEquals[cols r;.qpipe.source.crypto_market_data.columns;"whatever order the driver returns"]};

.qt.qpipe.job.crypto_market_data_backfill.test_the_source_is_reached_over_odbc:{[t]
    .qunit.assertEquals[.qetl.source.def[`crypto_market_data]`transport;`odbc;"its credential is a connection string, not host:port"]};

.qt.qpipe.job.crypto_market_data_backfill.test_the_credential_variable:{[t]
    .qunit.assertEquals[.qetl.source.credential_var `crypto_market_data;"UQF_SOURCE_CRED_CRYPTO_MARKET_DATA";"named mechanically from the source"]};

/ --- the fold ------------------------------------------------------------

.qt.qpipe.job.crypto_market_data_backfill.test_the_fold_is_level_1_first:{[t]
    b:.qpipe.transform.crypto_market_data.to_book 1#.qpipe.source.crypto_market_data.fixture[];
    .qunit.assertEquals[first b`bid_prices;121.5 121.49 121.48 121.47 121.46;"the touch first, then away from it"];
    .qunit.assertEquals[first b`ask_prices;121.51 121.52 121.53 121.54 121.55;"and the same on the other side"]};

.qt.qpipe.job.crypto_market_data_backfill.test_the_fold_pairs_each_price_with_its_own_size:{[t]
    f:.qpipe.source.crypto_market_data.fixture[];
    f:update bid_size_3:99f from f;
    b:.qpipe.transform.crypto_market_data.to_book f;
    .qunit.assertEquals[(first b`bid_sizes) 2;99f;"bid_size_3 is the third element, not the third column of some other side"]};

.qt.qpipe.job.crypto_market_data_backfill.test_an_empty_batch_folds_into_a_typed_empty_book:{[t]
    b:.qpipe.transform.crypto_market_data.to_book 0#.qpipe.source.crypto_market_data.fixture[];
    .qunit.assertEquals[(count b;first exec t from meta b where c=`source_time);(0;"p");
        "flip over five empty columns would otherwise give a list with no rows to type"]};

.qt.qpipe.job.crypto_market_data_backfill.test_the_fold_does_not_carry_a_time:{[t]
    .qunit.assertEquals[`time in cols .qpipe.transform.crypto_market_data.book;0b;
        ".qetl.io.hdb copies source_time into time - a time written here would be overwritten or wrong"]};

/ --- the data-quality gate and facts ------------------------------------

.qt.qpipe.job.crypto_market_data_backfill.test_the_fixture_passes_the_quality_check:{[t]
    b:.qpipe.transform.crypto_market_data.to_book .qpipe.source.crypto_market_data.fixture[];
    .qunit.assertEquals[count .qpipe.job.crypto_market_data_backfill.quality_check b;0;"six recorded rows, no failures"]};

.qt.qpipe.job.crypto_market_data_backfill.test_the_quality_check_names_a_crossed_book:{[t]
    f:update bid_price_1:84000f from .qpipe.source.crypto_market_data.fixture[] where sym=`$"BTC-USD", source_time<2026.09.11D22:00;
    r:.qpipe.job.crypto_market_data_backfill.quality_check .qpipe.transform.crypto_market_data.to_book f;
    .qunit.assertEquals[r`check;enlist `crossed_book;"a bid above the ask in a snapshot means the levels were paired wrong"]};

.qt.qpipe.job.crypto_market_data_backfill.test_the_quality_check_names_an_impossible_trade:{[t]
    f:update trade_size:0f from .qpipe.source.crypto_market_data.fixture[] where sym=`$"ETH-USD";
    r:.qpipe.job.crypto_market_data_backfill.quality_check .qpipe.transform.crypto_market_data.to_book f;
    .qunit.assertEquals[r`check;2#`nonpositive_trade;"two ETH rows printed at a zero size"]};

.qt.qpipe.job.crypto_market_data_backfill.test_a_trade_with_no_size_is_absent_not_impossible:{[t]
    f:update trade_size:0n from .qpipe.source.crypto_market_data.fixture[] where sym=`$"ETH-USD";
    r:.qpipe.job.crypto_market_data_backfill.quality_check .qpipe.transform.crypto_market_data.to_book f;
    .qunit.assertEquals[count r;0;"a missing size, like a missing price, is no print to judge"]};

.qt.qpipe.job.crypto_market_data_backfill.test_the_quality_check_names_a_latency_that_cannot_be:{[t]
    f:update latency_min_ms:5f from .qpipe.source.crypto_market_data.fixture[] where latency_count=2;
    r:.qpipe.job.crypto_market_data_backfill.quality_check .qpipe.transform.crypto_market_data.to_book f;
    .qunit.assertEquals[r`check;enlist `negative_latency;"a running minimum above the sample it bounds"]};

.qt.qpipe.job.crypto_market_data_backfill.test_the_quality_check_names_a_negative_latency:{[t]
    f:update latency_ms:-1f from .qpipe.source.crypto_market_data.fixture[] where latency_count=2;
    r:.qpipe.job.crypto_market_data_backfill.quality_check .qpipe.transform.crypto_market_data.to_book f;
    .qunit.assertEquals[r`check;enlist `negative_latency;"a sample below zero"]};

/ #734: q orders a null below every number, so `0n<0` and `5f>0n` are both
/ 1b - and a row with no latency sample failed the window as negative.
.qt.qpipe.job.crypto_market_data_backfill.test_a_missing_latency_sample_is_absent_not_negative:{[t]
    f:update latency_ms:0n, latency_min_ms:0n from .qpipe.source.crypto_market_data.fixture[] where latency_count=2;
    r:.qpipe.job.crypto_market_data_backfill.quality_check .qpipe.transform.crypto_market_data.to_book f;
    .qunit.assertEquals[count r;0;"a sample nobody took is not a negative one"]};

.qt.qpipe.job.crypto_market_data_backfill.test_a_missing_sample_under_a_known_minimum_is_absent_not_negative:{[t]
    f:update latency_ms:0n from .qpipe.source.crypto_market_data.fixture[] where latency_count=2;
    r:.qpipe.job.crypto_market_data_backfill.quality_check .qpipe.transform.crypto_market_data.to_book f;
    .qunit.assertEquals[count r;0;"a running minimum is not above a sample that is not there"]};

.qt.qpipe.job.crypto_market_data_backfill.test_an_unquoted_level_is_absent_not_wrong:{[t]
    f:update bid_price_1:0n, ask_price_1:0n from .qpipe.source.crypto_market_data.fixture[];
    r:.qpipe.job.crypto_market_data_backfill.quality_check .qpipe.transform.crypto_market_data.to_book f;
    .qunit.assertEquals[count r;0;"a side the venue did not quote is not a crossed book"]};

.qt.qpipe.job.crypto_market_data_backfill.test_facts_describe_the_window:{[t]
    b:.qpipe.transform.crypto_market_data.to_book .qpipe.source.crypto_market_data.fixture[];
    f:.qpipe.job.crypto_market_data_backfill.facts b;
    .qunit.assertEquals[(f`rows;f`venues;f`pairs);6 1 3;"six rows, one venue, three pairs"]};

.qt.qpipe.job.crypto_market_data_backfill.test_facts_report_the_wire_lag:{[t]
    b:.qpipe.transform.crypto_market_data.to_book update local_time:source_time+0D00:00:00.004 from .qpipe.source.crypto_market_data.fixture[];
    .qunit.assertEquals[(.qpipe.job.crypto_market_data_backfill.facts b)`max_lag;0D00:00:00.004000000;
        "local_time minus source_time - the number the capture exists to measure"]};

.qt.qpipe.job.crypto_market_data_backfill.test_facts_survive_an_empty_window:{[t]
    f:.qpipe.job.crypto_market_data_backfill.facts .qpipe.transform.crypto_market_data.book;
    .qunit.assertEquals[f`window;"empty window";"a zero-row window is legal and says so"]};

/ --- the fixture is backfillable ---------------------------------------

.qt.qpipe.job.crypto_market_data_backfill.test_the_fixture_is_dated_before_today:{[t]
    .qunit.assertTrue[all .z.d>`date$.qpipe.source.crypto_market_data.fixture[]`source_time;
        ".qetl.io.hdb refuses a batch dated today or later, so a fixture carrying the capture's own date would make the HDB path undemonstrable on exactly the day it was written"]};

/ --- a full pass on the fixture ----------------------------------------

.qt.qpipe.job.crypto_market_data_backfill.test_no_credential_means_the_fixture_path:{[t]
    .qpipe.job.crypto_market_data_backfill.init[.qt.qpipe.job.crypto_market_data_backfill.spec_for[`v1;21;23]];
    .qunit.assertTrue[null .qpipe.job.crypto_market_data_backfill.handle;"no connection string, so the demo path - deliberately"]};

.qt.qpipe.job.crypto_market_data_backfill.test_a_full_run_completes_every_window:{[t]
    .qpipe.job.crypto_market_data_backfill.init[.qt.qpipe.job.crypto_market_data_backfill.spec_for[`v1;21;23]];
    r:.qpipe.job.crypto_market_data_backfill.run[];
    .qunit.assertEquals[(r`state;r`windows_completed;r`windows_failed);(`completed;2;0);"two hours, two windows, none failed"]};

.qt.qpipe.job.crypto_market_data_backfill.test_a_full_run_lands_every_fixture_row_once:{[t]
    .qpipe.job.crypto_market_data_backfill.init[.qt.qpipe.job.crypto_market_data_backfill.spec_for[`v1;21;23]];
    .qpipe.job.crypto_market_data_backfill.run[];
    .qunit.assertEquals[value `crypto_market_data;
        .qpipe.transform.crypto_market_data.to_book .qpipe.source.crypto_market_data.fixture[];
        "three rows an hour, folded, into crypto_market_data"]};

.qt.qpipe.job.crypto_market_data_backfill.test_a_window_with_no_rows_is_still_a_completed_window:{[t]
    .qpipe.job.crypto_market_data_backfill.init[.qt.qpipe.job.crypto_market_data_backfill.spec_for[`v1;19;22]];
    r:.qpipe.job.crypto_market_data_backfill.run[];
    .qunit.assertEquals[(r`state;r`windows_completed;count value `crypto_market_data);(`completed;3;3);
        "19:00 and 20:00 recorded nothing - legal, and covered, so no later run refetches them"]};

.qt.qpipe.job.crypto_market_data_backfill.test_a_full_run_leaves_the_range_covered:{[t]
    .qpipe.job.crypto_market_data_backfill.init[.qt.qpipe.job.crypto_market_data_backfill.spec_for[`v1;21;23]];
    .qpipe.job.crypto_market_data_backfill.run[];
    .qunit.assertTrue[.qetl.coverage.is_covered[`crypto_market_data;`;`$"v1~fixture";.z.p;.qt.qpipe.job.crypto_market_data_backfill.h[21];.qt.qpipe.job.crypto_market_data_backfill.h[23]];
        "the two windows compose into the requested range"]};

.qt.qpipe.job.crypto_market_data_backfill.test_a_completed_run_releases_the_lock:{[t]
    / Until 2026-09-25 release_lock was reached on ONE path - the failure
    / branch of run_pass - so a run that FAILED unlocked and a run that
    / SUCCEEDED did not. The lock directory outlived the process and every
    / later run refused to start against a process that had exited cleanly.
    .qpipe.job.crypto_market_data_backfill.init[.qt.qpipe.job.crypto_market_data_backfill.spec_for[`v1;21;23]];
    .qunit.assertTrue[.qetl.job.bounded.state.lock_held `crypto_market_data_backfill;"init takes the lock"];
    r:.qpipe.job.crypto_market_data_backfill.run[];
    .qunit.assertEquals[r`state;`completed;"the run finished"];
    .qunit.assertEquals[.qetl.job.bounded.state.lock_held `crypto_market_data_backfill;0b;
        "and gave the lock back - a second instance may now start"]};

.qt.qpipe.job.crypto_market_data_backfill.test_an_idle_run_releases_the_lock_too:{[t]
    / The early return, which is the other terminal exit from run.
    .qpipe.job.crypto_market_data_backfill.init[.qt.qpipe.job.crypto_market_data_backfill.spec_for[`v1;21;23]];
    .qpipe.job.crypto_market_data_backfill.run[];
    .qpipe.job.crypto_market_data_backfill.init[.qt.qpipe.job.crypto_market_data_backfill.spec_for[`v1;21;23]];
    r:.qpipe.job.crypto_market_data_backfill.run[];
    .qunit.assertEquals[r`state;`idle;"nothing left to do"];
    .qunit.assertEquals[.qetl.job.bounded.state.lock_held `crypto_market_data_backfill;0b;
        "a run that found no work still gives the lock back"]};

.qt.qpipe.job.crypto_market_data_backfill.test_a_second_run_is_idle:{[t]
    .qpipe.job.crypto_market_data_backfill.init[.qt.qpipe.job.crypto_market_data_backfill.spec_for[`v1;21;23]];
    .qpipe.job.crypto_market_data_backfill.run[];
    r:.qpipe.job.crypto_market_data_backfill.run[];
    .qunit.assertEquals[(r`state;count value `crypto_market_data);(`idle;6);"already covered: nothing fetched, nothing duplicated"]};

/ --- the shard glob's completeness bound (#1186) ---------------------------------
/ No driver and no DuckDB file: the bound is checked by replacing
/ .qetl.io.odbc.run_sql for the length of one test.

/ Run niladic `f` with run_sql answering `newest` (milliseconds, or null) and
/ the capture glob set, restoring both whether or not it throws.
.qt.qpipe.job.crypto_market_data_backfill.with_shards:{[newest;f]
    keep:.qetl.io.odbc.run_sql;
    setenv[`UQF_CRYPTO_CAPTURE_GLOB;"/rec/data/live*.parquet"];
    `.qetl.io.odbc.run_sql set {[n;h;sql] .qt.qpipe.job.crypto_market_data_backfill.sql:sql; ([] newest:enlist n)}[newest];
    r:@[f;::;{[e] (`failed;e)}];
    `.qetl.io.odbc.run_sql set keep;
    setenv[`UQF_CRYPTO_CAPTURE_GLOB;""];
    if[(0h=type r) and `failed~first r; 'last r];
    r}

.qt.qpipe.job.crypto_market_data_backfill.test_the_shard_glob_is_complete_through_the_newest_finished_row:{[t]
    / 21:30 on 2026.09.11 in epoch milliseconds
    r:.qt.qpipe.job.crypto_market_data_backfill.with_shards[1789162200000;{.qpipe.source.crypto_market_data.complete_through 7i}];
    .qunit.assertEquals[r;2026.09.11D21:30:00.000000000;
        "the unfinished shard holds rows from there on, so a window may end at it, not past it"];
    .qunit.assertTrue[0<count ss[.qt.qpipe.job.crypto_market_data_backfill.sql;"FROM read_parquet('/rec/data/live"];
        "the bound is read from the finished shards the glob matches"]};

.qt.qpipe.job.crypto_market_data_backfill.test_a_window_into_the_unfinished_shard_is_clipped:{[t]
    r:.qt.qpipe.job.crypto_market_data_backfill.with_shards[1789162200000;{
        .qetl.source.clip_to_complete[`crypto_market_data_backfill;`crypto_market_data;7i;1b;2026.09.11D22:00:00.000000000]}];
    .qunit.assertEquals[r;2026.09.11D21:30:00.000000000;"21:00-22:00 is planned only to 21:30"]};

.qt.qpipe.job.crypto_market_data_backfill.test_no_finished_shard_means_nothing_is_complete:{[t]
    r:.qt.qpipe.job.crypto_market_data_backfill.with_shards[0N;{
        .qetl.source.clip_to_complete[`crypto_market_data_backfill;`crypto_market_data;7i;1b;2026.09.11D22:00:00.000000000]}];
    .qunit.assertEquals[r;-0Wp;"an empty glob is not a finished capture"]};

.qt.qpipe.job.crypto_market_data_backfill.test_without_a_glob_the_capture_is_closed_data:{[t]
    .qunit.assertEquals[.qpipe.source.crypto_market_data.complete_through 7i;0Wp;
        "the named table or view of a finished capture is not clipped"]};

/ --- one rule for a crossed book: the live check and this backfill's gate -----

/ (#1176) "is this book crossed" has one rule (.qf.mkt.crossed_top), so the live check
/ and the backfill gate agree on a locked, a one-sided and a crossed book. These cases
/ lived in the tree's test_dqchecks.q while the tree held the worker (#1775).
.qt.qpipe.job.crypto_market_data_backfill.live_quotes:{[b] ([] time:count[b]#2026.01.01D00:00:00.000000000; sym:count[b]#`X; bid_prices:b`bid_prices; bid_sizes:b`bid_sizes; ask_prices:b`ask_prices; ask_sizes:b`ask_sizes)}

/ The live check's crossed count and the gate's, for one fixture variant.
.qt.qpipe.job.crypto_market_data_backfill.gate_crossed:{[f]
    b:.qpipe.transform.crypto_market_data.to_book f;
    live:count select from .qf.mkt.check_market_data_quality[.qt.qpipe.job.crypto_market_data_backfill.live_quotes b;1000] where status=`crossed;
    gate:count select from .qpipe.job.crypto_market_data_backfill.quality_check[b] where check=`crossed_book;
    (live;gate)}

.qt.qpipe.job.crypto_market_data_backfill.test_a_locked_book_is_not_crossed_on_the_live_check_or_the_gate:{[t]
    f:update bid_price_1:ask_price_1 from .qpipe.source.crypto_market_data.fixture[];
    .qunit.assertEquals[.qt.qpipe.job.crypto_market_data_backfill.gate_crossed f;0 0;"locked (bid = ask): both pass it"]};

.qt.qpipe.job.crypto_market_data_backfill.test_a_one_sided_book_is_not_crossed_on_the_live_check_or_the_gate:{[t]
    f:update bid_price_1:0n from .qpipe.source.crypto_market_data.fixture[];
    .qunit.assertEquals[.qt.qpipe.job.crypto_market_data_backfill.gate_crossed f;0 0;"one-sided: absent, not crossed, on both"]};

.qt.qpipe.job.crypto_market_data_backfill.test_a_crossed_book_is_crossed_on_the_live_check_and_the_gate:{[t]
    f:update bid_price_1:ask_price_1+1f from .qpipe.source.crypto_market_data.fixture[] where i=0;
    .qunit.assertEquals[.qt.qpipe.job.crypto_market_data_backfill.gate_crossed f;1 1;"bid above ask: flagged by both"]};

/ #1210: a level 0 at a positive price but zero size is absent on every path.
.qt.qpipe.job.crypto_market_data_backfill.test_a_zero_size_top_is_absent_not_crossed_on_the_live_check_or_the_gate:{[t]
    f:update bid_price_1:ask_price_1+1f, bid_size_1:0f from .qpipe.source.crypto_market_data.fixture[] where i=0;
    .qunit.assertEquals[.qt.qpipe.job.crypto_market_data_backfill.gate_crossed f;0 0;"zero-size top bid: not crossed on either"];
    b:.qpipe.transform.crypto_market_data.to_book f;
    r:.qf.mkt.check_market_data_quality[.qt.qpipe.job.crypto_market_data_backfill.live_quotes b;1000];
    .qunit.assertEquals[count select from r where status=`one_sided;1;"the live check calls the zero-size top one_sided"]};

/ --- what the tree's shared suites held of this worker ------------------------

/ test_io_remote_contract.q: a () column is typed by .qetl.plant.nested.
.qt.qpipe.job.crypto_market_data_backfill.test_a_nested_column_carries_the_plants_element_type:{[t]
    c:.qetl.io.remote.contract.of `crypto_market_data_backfill;
    ty:(`$first each c`columns)!raze last each c`columns;
    .qunit.assertEquals[ty`bid_prices;"F";"a () column is typed by .qetl.plant.nested"]};

/ test_source_contract.q: a source can declare what its credential looks like.
.qt.qpipe.job.crypto_market_data_backfill.test_the_source_declares_what_its_credential_looks_like:{[t]
    .qunit.assertEquals[.qetl.source.credential_example `crypto_market_data;
        "DRIVER=DuckDB;Database=/path/live.duckdb;access_mode=READ_ONLY";
        "DuckDB is embedded: a path and a mode, with no host, user or password"]};

/ test_etl_lifecycle.q: the connect error survives being thrown intact, for this source's name too.
.qt.qpipe.job.crypto_market_data_backfill.test_the_connect_error_survives_a_throw_intact:{[t]
    e:@[{.qetl.io.odbc.require_available[]};::;{[x] x}];
    m:.qetl.job.bounded.connect_error[`crypto_market_data;e];
    .qunit.assertEquals[m;@[{'x};m;{[x] x}];"what connect throws is what an operator reads - not a prefix of it"]};
