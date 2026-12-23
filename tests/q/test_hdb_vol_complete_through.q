/ test_hdb_vol_complete_through.q - the volatility twins' complete_through hooks run against a REAL partitioned HDB (#3102).
/ .
/ Every other test of a hook stubs the handle, so the query the hook ships never runs against a mapped partition - and
/ KDB-X refuses `exec` on a partitioned table with 'nyi, which is what these hooks used to send. This maps a small HDB
/ whose newest partition is EMPTY in a child q (.qt.support.complete_through_on_hdb) and asserts each hook answers the
/ newest row of the newest partition that holds one, never -0Wp from the empty day - capped, since #3342, by what that partition's date
/ can vouch for (.qetl.mapped.held_cap): its midnight, as a row stamped before the newest can be in the next partition. Needs KDB-X to map the HDB.

.qt.qetl.complete_through.hdb_vol.test_every_vol_hook_walks_back_over_an_empty_newest_partition:{[t]
    a:.qt.support.complete_through_on_hdb `hdb_vol_book`hdb_vol_history`hdb_vol_trades;
    newest:"2026.09.16D00:00:00.000000000";
    .qunit.assertEquals[a`hdb_vol_book;newest;"vol_book answers from the books of the day before"];
    .qunit.assertEquals[a`hdb_vol_history;newest;"vol_history"];
    .qunit.assertEquals[a`hdb_vol_trades;newest;"vol_trades"]};

/ The three readers that window on source_time without a hook of their own claimed a window before the next receipt
/ partition was held, and a late-filed row was lost for good: they answer like the twins above.
.qt.qetl.complete_through.hdb_vol.test_the_plain_hdb_readers_declare_a_hook_capped_by_the_partition_date:{[t]
    a:.qt.support.complete_through_on_hdb `hdb_crypto_book`hdb_market_data`hdb_executions;
    newest:"2026.09.16D00:00:00.000000000";
    .qunit.assertEquals[a`hdb_crypto_book;newest;"crypto_book"];
    .qunit.assertEquals[a`hdb_market_data;newest;"market_data"];
    .qunit.assertEquals[a`hdb_executions;newest;"executions"]};
