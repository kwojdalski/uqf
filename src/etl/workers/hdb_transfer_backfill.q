/ hdb_transfer_backfill.q - copy trades from one kdb+ HDB into another, adding
/ each trade's notional (.qpipe.job.hdb_transfer_backfill).
/ .
/ The worker half of the HDB-to-HDB example (source: hdb_transfer.q). Mostly a
/ declaration: windowing, retries, coverage, checkpoints and dry-run are
/ .qetl.job.bounded's. WHERE the rows go is the runner's choice, not this
/ file's - under TorQ, torq_backfill.q writes into the stack's HDB; the
/ example script points .qetl.io.default at a second HDB directory.
/ .
/ Scaffolded with:
/   uqs job new hdb_transfer --kind backfill --transport local --outputs trades_copy \
/       --columns 'trade_id:long,sym:symbol,price:float,size:long,side:symbol,notional:float'

\d .

/ What this run SAW, beyond its row count: how many pairs, and the notional
/ moved - a partial extract changes both. Survives an empty batch.
/ .
/ Notional is price * size, in each pair's QUOTE currency, so it is one fact
/ per quote currency (notional_USD, notional_JPY, ...): a single sum added
/ USDJPY's yen to the dollars of every other pair (#1339). A sym that is not a
/ currency pair (an equity the HDB also holds) has no quote currency to read:
/ its notional is the one fact notional_unknown, never a throw that fails the
/ window over a fact (#3199).
/ @param batch the transformed rows
/ @return a dictionary of facts
/ @eg key .qpipe.job.hdb_transfer_backfill.facts ([] sym:`EURUSD`AAPL; notional:1e6 5e3)  ->  `rows`syms`notional_USD`notional_unknown
.qpipe.job.hdb_transfer_backfill.facts:{[batch]
    if[0=count batch; :(enlist `window)!enlist "empty window"];
    / a 6-letter sym is a pair only when its quote is a currency the library knows: ABCDEF is not (#3542 SC-10)
    known:(key .qf.px.pip_size_by_quote),.qf.px.pip_size_default_quotes;
    pairq:{[known;s] q:@[{(.qf.px.ccy_pair_legs x)`quote};s;{[e] `unknown}]; $[q in known; q; `unknown]};
    quote:(distinct batch`sym)!pairq[known] each distinct batch`sym;
    / group, not exec ... by: PeachQ's exec-by returns a keyed table, not a dictionary
    n:sum each batch[`notional] group quote batch`sym;
    (`rows`syms,`$"notional_",/:string key n)!(count batch;count distinct batch`sym),value n}

/ The transform: the source's trades, plus notional = price * size, in
/ trades_copy's column order.
.qpipe.job.hdb_transfer_backfill.with_notional:{[batch] cols[.qetl.plant.shape `trades_copy] xcols update notional:price*size from batch}

\d .

.qetl.transform.define[`hdb_transfer_with_notional;`inputs`output`fn`examples!(
    enlist[`batch]!enlist 0#.qpipe.source.hdb_transfer.fixture[];
    .qetl.plant.shape `trades_copy;
    .qpipe.job.hdb_transfer_backfill.with_notional;
    enlist `inputs`expected!(
        enlist[`batch]!enlist ([] time:enlist 2026.01.05D09:00; trade_id:enlist 1; sym:enlist `EURUSD;
            price:enlist 1.25; size:enlist 1000000; side:enlist `buy);
        ([] time:enlist 2026.01.05D09:00; trade_id:enlist 1; sym:enlist `EURUSD;
            price:enlist 1.25; size:enlist 1000000; side:enlist `buy; notional:enlist 1250000f)))];

/ `procname` is the process that runs this worker - the process registry is
/ read from this declaration, so there is no entry to add anywhere else.
.qetl.job.bounded.define[`hdb_transfer_backfill;
    `source`outputs`width`transform`facts`procname`note!
        (`hdb_transfer;enlist `trades_copy;1D;`hdb_transfer_with_notional;.qpipe.job.hdb_transfer_backfill.facts;
         `hdb_transfer_backfill1;
         "bounded - copies trades from a kdb+ HDB on this machine into trades_copy, adding notional; the HDB-to-HDB example")];
