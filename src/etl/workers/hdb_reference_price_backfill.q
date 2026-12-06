/ hdb_reference_price_backfill.q - fill a window of reference prices from the HDB (.qpipe.job.hdb_reference_price_backfill, #3009).
/ .
/ The bounded counterpart of reference_price: for each window the hdb_reference_price source computes every defined reference price
/ from the HDB's market_data with the core the live job runs (src/etl/core/refprice.q), and the rows land in the SAME `reference_price`
/ table, under one key: (definition; sym; source_time). A window the live job also produced is replaced, not counted twice. A changed
/ definition has a new config_id: its history is recomputed by running this over the range, and `source_version` says which run it is.
/ .
/ The rows are the source's own - the pass-through transform, `time` kept (it is the instant, which the window is on).
/ on_conflict `replace, as the markout backfills declare: the live job stamps a row when it RECEIVES it, the twin at the instant the
/ price is for, so near midnight one key can sit in two date partitions, and only `replace clears across that boundary. window_column
/ is source_time, so `replace clears the rows the window produced and not a neighbour's late ones.

\d .

/ A reference price is missing only where no venue of its rule had a book within its staleness: null, never infinite, and one row an instant.
/ @param batch the transformed rows
/ @return no failures, or the offending rows' count by reason
/ @eg count .qpipe.job.hdb_reference_price_backfill.quality_check[0#.qetl.plant.shape `reference_price]  ->  0
.qpipe.job.hdb_reference_price_backfill.quality_check:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    inf:sum (batch[`bid] in -0w 0w) or (batch[`ask] in -0w 0w) or batch[`mid] in -0w 0w;
    / distinct over the keyed columns as a table counts rows; over batch`definition`sym`source_time it would count the three columns
    dup:(count batch)-count distinct `definition`sym`source_time#batch;
    bad:`infinite_price`repeated_instant!(inf;dup);
    names:where 0<bad;
    $[0=count names;
      .qetl.job.bounded.no_failures[];
      ([] check:names; status:(count names)#`fail;
          detail:{[n;c] string[c]," row(s) ",$[n=`infinite_price;"with an infinite price";"repeating an instant of a definition"]}'[names;bad names])]}

/ What a run records about its window: the prices, the definitions and the rules that produced them, and how many are null.
/ @param batch the transformed rows
/ @return the facts, or the empty window
/ @eg .qpipe.job.hdb_reference_price_backfill.facts[0#.qetl.plant.shape `reference_price]  ->  (enlist `window)!enlist "empty window"
.qpipe.job.hdb_reference_price_backfill.facts:{[batch]
    if[0=count batch; :(enlist `window)!enlist "empty window"];
    `rows`definitions`rules`null_prices`config_id!(count batch;count distinct batch`definition;count distinct batch`rule;"j"$sum null batch`mid;distinct batch`config_id)}

\d .

/ Pass-through: the batch is published as fetched. Its shape is reference_price's, `time` kept, taken from the plant rather than
/ copied from the fixture (#1360); the example is what .qetl.transform checks it against. The input is named after reference_price
/ because it carries its columns: the plant-tables suite holds it to that name.
.qetl.transform.passthrough[`hdb_reference_price_passthrough;`reference_price;.qetl.plant.shape `reference_price;.qpipe.source.hdb_reference_price.fixture[]];

/ `procname` is the process that runs this worker - the process registry is read from this declaration, so there is no entry to add
/ anywhere else. `twin_of` names the live job this worker repairs: q refuses the pair if reference_price stops publishing
/ reference_price, or this transform's output breaks the dataset's contract, even when another table has the same columns.
/ reference_price declares no transform, so calculation equivalence is established by tests/q/test_refprice.q, not by the declaration.
.qetl.job.bounded.define[`hdb_reference_price_backfill;
    `source`outputs`width`transform`check`facts`twin_of`procname`note`target_key`window_column`on_conflict!
        (`hdb_reference_price;enlist `reference_price;0D01;`hdb_reference_price_passthrough;.qpipe.job.hdb_reference_price_backfill.quality_check;.qpipe.job.hdb_reference_price_backfill.facts;`reference_price;
         `hdb_reference_price_backfill1;
         "bounded: computes the defined reference prices over a window from the HDB's market_data, with the core reference_price1 runs live, into reference_price; the way to recompute history under a changed definition";
         `definition`sym`source_time;`source_time;`replace)];
