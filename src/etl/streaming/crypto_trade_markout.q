/ crypto_trade_markout.q - live markouts on PUBLIC crypto trades (.qpipe.job.crypto_trade_markout, #3013).
/ .
/ Subscribes to `crypto_public_trades` (every trade a venue printed, with its aggressor) and
/ `market_data`, queues each trade and scores it once its horizons are covered, publishing the long
/ layout of the markout contract onto `crypto_trade_markout`: at each horizon of the crypto markout spec the
/ trade's price against the BEST MID ACROSS VENUES, in basis points, with the AGGRESSOR as the side and no fee.
/ It is crypto_markout's job over the market's flow instead of our fills: the same spec, grid, core and
/ domain (src/etl/transforms/crypto_markout_outputs.q), applied by src/etl/transforms/
/ crypto_trade_markout_outputs.q, which says what differs and why.
/ .
/ A trade whose aggressor the venue did not report (side 0) is published with status `unknown_side
/ and no figures that a sign would decide - never scored with a guessed direction. A trade with no venue
/ source_time is not scored: against venue books it could only be a clock_mismatch row.
/ .
/ NEVER INTO `executions` OR `crypto_markout`. Those hold our own fills; a markout of the market's flow in
/ them would make every figure about our execution a figure about everyone's.
/ .
/ WHAT THE DECLARATION SAYS differs from crypto_markout's (the rest is the shared markout job's):
/   events, outputs   crypto_public_trades, crypto_trade_markout
/   identity          (venue; sym; trade_id): a redelivery before scoring replaces the pending trade; one scored
/                     within `remember` is dropped. A venue numbers its public trades per symbol, so sym is part of
/                     it (#3149). A trade id is a string, so this is a key of symbols and a string
/   keep              only trades the core can score and only books of pairs it prices from
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.

\d .

/ What this job keeps of a batch of either table. The predicate is the transform namespace's, which the
/ bounded twin shares; the job declares it as its own `keep`.
/ @param x a batch of crypto_public_trades or of market_data
/ @return a boolean per row
/ @eg .qpipe.job.crypto_trade_markout.keep[([] sym:enlist `$"BTC-USDT"; venue:enlist `a)]  ->  ,1b
.qpipe.job.crypto_trade_markout.keep:{[x] .qpipe.transform.crypto_trade_markout_outputs.keep x}

/ Each pending trade's legs: the reference keys readiness waits on.
/ @param pending the pending crypto_public_trades
/ @return a list of symbol lists
/ @eg .qpipe.job.crypto_trade_markout.legs[([] source_time:enlist 2026.09.17D10:00:00; venue:enlist `a; sym:enlist `$"BTC-USDT"; side:enlist 1; price:enlist 62000f; size:enlist 1f; trade_id:enlist enlist "t")]  ->  enlist enlist `$"BTC-USDT"
.qpipe.job.crypto_trade_markout.legs:{[pending] .qpipe.transform.crypto_trade_markout_outputs.legs pending}

/ Each pending trade's alternatives: any one of a quote group's members readies it (none without a quote_group), and the
/ transform is handed the books of them all, which its legs leave out.
/ @param pending the pending crypto_public_trades
/ @return a list of symbol-list lists
/ @eg .qpipe.job.crypto_trade_markout.any_of[.qpipe.transform.crypto_trade_markout_outputs.sample_trades[]]  ->  2#enlist ()
.qpipe.job.crypto_trade_markout.any_of:{[pending]
    .qpipe.transform.crypto_markout_outputs.any_of .qpipe.transform.crypto_trade_markout_outputs.as_executions pending}

\d .

.qetl.job.stream.at_horizons[`crypto_trade_markout;.qpipe.transform.markout_job.decl[`crypto_trade_markout;(
    (`procname;`crypto_trade_markout1);
    (`events;`crypto_public_trades);
    (`reference;`market_data);
    (`transform;`crypto_trade_markout_score);
    (`outputs;enlist `crypto_trade_markout);
    (`horizon;.qpipe.transform.crypto_markout_outputs.wait[]);
    (`legs;.qpipe.job.crypto_trade_markout.legs);
    (`any_of;.qpipe.job.crypto_trade_markout.any_of);
    (`lookback;.qpipe.transform.crypto_markout_outputs.lookback[]);
    (`max_age;(.qpipe.transform.crypto_markout_outputs.job_spec)`max_age);
    (`remember;.qpipe.transform.crypto_markout_outputs.remember);
    (`lateness;.qpipe.transform.crypto_markout_outputs.lateness);
    (`expire_after;.qpipe.transform.crypto_markout_outputs.expire_after[]);
    (`keep;.qpipe.job.crypto_trade_markout.keep);
    (`note;"markouts on public crypto trades, in bps against the best mid across venues with the aggressor as the side and no fee, from crypto_public_trades and market_data. Not started with the stack: its inputs come from cryptorust's recorder (with trades_table set) or from cryptomock1 in its place, neither of which starts by default - `uqs start --profile crypto` brings it up with the mock");
    (`ephemeral;"trades waiting for their horizons at a restart are not scored, and the venue-book history is rebuilt from the next books; the job publishes scores, it holds no book of record - hdb_crypto_trade_markout_backfill re-derives any window from the HDB");
    (`identity;`venue`sym`trade_id);
    (`on_start;{[] .qpipe.transform.crypto_markout_outputs.pin[]; (::)}))]];
