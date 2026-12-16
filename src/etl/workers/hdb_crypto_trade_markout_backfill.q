/ hdb_crypto_trade_markout_backfill.q - mark out a window of PUBLIC crypto trades from the HDB
/ (.qpipe.job.hdb_crypto_trade_markout_backfill, #3013).
/ .
/ The bounded counterpart of crypto_trade_markout: for each window the hdb_crypto_trade_markouts source reads
/ the HDB's crypto_public_trades and market_data, this worker's transform scores them with the calculation the
/ live job applies (crypto_trade_markout_score, src/etl/transforms/crypto_trade_markout_outputs.q), and the
/ rows land in the SAME `crypto_trade_markout` table the live job feeds, under one key: (venue; sym;
/ fill_id; horizon; kind; step). A window the live job also scored is replaced, not counted twice.
/ .
/ The only differences are the two the live job cannot have: the inputs come from the HDB rather than a
/ queue, and `time` is the core's own - source_time plus the furthest horizon, the earliest the live row could
/ have been stamped. on_conflict `replace for the reason hdb_crypto_markout_backfill gives: one key can sit in two
/ date partitions near midnight, and only `replace clears across that boundary.

\d .

/ A markout is missing only where no book covered the pair, or the only books were on another clock;
/ anything infinite is broken, and a net figure that is not the gross one less the fee means the two were
/ priced differently. A trade with no aggressor carries null bps by design and is not a failure.
/ @param batch the transformed rows
/ @return no failures, or the offending rows' count by reason
/ @eg count .qpipe.job.hdb_crypto_trade_markout_backfill.quality_check[0#.qetl.plant.shape `crypto_trade_markout]  ->  0
.qpipe.job.hdb_crypto_trade_markout_backfill.quality_check:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    inf:sum batch[`markout_bps] in -0w 0w;
    tot:select from batch where kind=`total, not null fee_bps, not null markout_bps;
    off:sum 1e-9<abs (tot`markout_net_bps)-(tot[`markout_bps]-tot`fee_bps);
    bad:`infinite_bps`net_is_not_gross_less_fee!(inf;off);
    names:where 0<bad;
    pinned:.qpipe.transform.config_markout.check_published[batch];
    $[0=count names;
      pinned;
      pinned,([] check:names; status:(count names)#`fail;
          detail:{[n;c] string[c]," row(s) ",$[n=`infinite_bps;"with infinite bps";"whose net bps is not the gross bps less the fee"]}'[names;bad names])]}

/ What a run records about its window.
/ @param batch the transformed rows
/ @return trades scored, horizons, those whose markout could not be priced, those on another clock than the books, and those with no aggressor
/ @eg .qpipe.job.hdb_crypto_trade_markout_backfill.facts[0#.qetl.plant.shape `crypto_trade_markout]  ->  (enlist `span)!enlist "empty window"
.qpipe.job.hdb_crypto_trade_markout_backfill.facts:{[batch]
    if[0=count batch; :(enlist `span)!enlist "empty window"];
    `trades`horizons`unpriced`clock_mismatch`unknown_side`config_id`status_counts!(count distinct `venue`sym`fill_id#batch;count distinct batch`horizon;
        .qpipe.transform.config_markout.executions_with[batch;`unavailable];
        .qpipe.transform.config_markout.executions_with[batch;`clock_mismatch];
        .qpipe.transform.config_markout.executions_with[batch;`unknown_side];distinct batch`config_id;.qpipe.transform.config_markout.status_counts batch)}

\d .

/ The twin's scoring: the live job's calculation, with the core's `time` kept (source_time plus the
/ furthest horizon). Worked by hand in crypto_trade_markout_outputs.q.
.qetl.transform.define[`hdb_crypto_trade_markout_long;`inputs`output`fn`examples!(
    `crypto_public_trades`market_data!(.qpipe.transform.crypto_trade_markout_outputs.trades_in;.qpipe.transform.crypto_markout_outputs.market_data_in);
    .qetl.plant.shape `crypto_trade_markout;
    .qpipe.transform.crypto_trade_markout_outputs.rows;
    enlist `inputs`expected!(
        `crypto_public_trades`market_data!(.qpipe.transform.crypto_trade_markout_outputs.sample_trades[];.qpipe.transform.crypto_markout_outputs.sample_books[]);
        .qpipe.transform.crypto_trade_markout_outputs.sample_rows[]))];

.qetl.job.bounded.define[`hdb_crypto_trade_markout_backfill;
    `source`outputs`width`transform`check`facts`procname`note`target_key`window_column`on_conflict`pin`output_reach`twin_of!
    (`hdb_crypto_trade_markouts;enlist `crypto_trade_markout;0D01;`hdb_crypto_trade_markout_long;
     .qpipe.job.hdb_crypto_trade_markout_backfill.quality_check;.qpipe.job.hdb_crypto_trade_markout_backfill.facts;
     `hdb_crypto_trade_markout_backfill1;
     "bounded: marks out the HDB's public crypto trades against its market_data, into crypto_trade_markout, with the calculation crypto_trade_markout1 applies live";
     `venue`sym`fill_id`horizon`kind`step;`source_time;`replace;.qpipe.transform.crypto_markout_outputs.pin;{[] .qpipe.transform.markout_core.reach .qpipe.transform.crypto_markout_outputs.job_spec};`crypto_trade_markout)];
