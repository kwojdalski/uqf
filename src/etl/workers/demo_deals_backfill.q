/ demo_deals_backfill.q - the demo deals bounded worker (.qpipe.job.demo_deals_backfill).
/ .
/ A declaration over the generic shell in src/etl/core/bounded_worker.q
/ (#124). This file was 238 lines of which four were worker-specific; the
/ other 234 were glue every bounded worker needs, and are now in .qetl.job.bounded once.
/ .
/ WHAT IT IS AND IS NOT
/ .
/ A real worker with a synthetic source, not a demonstration of a worker.
/ The lifecycle, coverage and retry behaviour are the production ones; only
/ the rows are invented. Its tests say nothing about the real source's
/ schema, which only .qetl.source.validate_live on the work machine can settle.
/ .
/ WHERE THE CONTRACT'S NAMES ARE
/ .
/ In this namespace, stamped by the define call at the bottom (#227):
/ The contract's globals and the delegating methods are written here by .qetl.job.bounded
/ because require_contract looks for them HERE, and a worker that wanted a
/ different fetch or publish would define its own above that call. This
/ file declares only what is this worker's: its check and its transform.

\d .

/ --- the data-quality gate ------------------------------------------------

/ Refuse a batch that is shaped correctly but cannot be true.
/ .
/ Runs between fetch and publish, so a batch that fails is never published
/ and its window is never recorded as covered - the next run plans it again.
/ Before this gate existed the ledger would have recorded a window of nulls
/ or of zero rates as complete, and read as published forever.
/ .
/ The four conditions are deliberately ones no correct deal can meet, rather
/ than statistical outlier detection: a side other than buy or sell is one
/ rebuild_positions cannot net and refuses after the write (#3199), a
/ non-positive rate or notional is
/ arithmetically impossible for a trade, and a null deal_id cannot be
/ reconciled against anything. A check that fires on merely UNUSUAL data
/ would train its reader to ignore it, and an ignored check is worse than
/ none because it still reads as protection.
/ .
/ Returns FAILURES, so an empty table means the batch passed - the shape
/ .qf.mkt.summarize_checks already uses.
/ @param batch the fetched rows, before publication
/ @return a table check/status/detail, one row per offending row
/ @eg .qpipe.job.demo_deals_backfill.quality_check[.qpipe.source.demo_deals.fixture[]]  ->  an empty table
.qpipe.job.demo_deals_backfill.quality_check:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    bad_rate:select from batch where not rate>0;
    bad_notional:select from batch where not notional>0;
    bad_id:select from batch where null deal_id;
    / the side vocabulary rebuild_positions nets: anything else would fail the reaction after the write (#3199)
    bad_side:select from batch where not side in `buy`sell;
    raze {[nm;t]
        if[0=count t; :.qetl.job.bounded.no_failures[]];
        ([] check:count[t]#nm; status:count[t]#`breach; detail:.qf.util.full each t)
      }'[`nonpositive_rate`nonpositive_notional`null_deal_id`unknown_side;
         (bad_rate;bad_notional;bad_id;bad_side)]}

\d .

/ The transform. Pass-through: this job copies deals into their target
/ unchanged, and declaring that is what makes it a tested claim. The example
/ is the source's own hand-written fixture. Its schema is the plant table's, the
/ one demo_deals_feed publishes too: the feed is this worker's streaming twin,
/ and both apply this one transform (#1851).
.qetl.transform.passthrough[`demo_deals_passthrough;`batch;.qetl.plant.published `demo_deals;.qpipe.source.demo_deals.fixture[]];

/ Window width is this worker's own business rather than part of the
/ contract, but it is what makes the bound observable window by window.
/ .
/ `align:1D` (#2570): this worker's reaction, rebuild_positions, keys a position
/ by its window's START and clears by it over [from;to). A run that starts
/ mid-day (a restatement of [12D00;12D12)) shares its start with that day's rows
/ and so deleted the positions of deals outside it. Whole-day edges keep every
/ window on one grid, where a start identifies a window; init refuses the rest.
/ .
/ `check` is optional on the declaration; this worker declares one, which
/ makes it unskippable for every window this worker ever fetches.
.qetl.job.bounded.define[`demo_deals_backfill;
    `source`outputs`width`align`transform`check`procname`note`twin_of`twin_calculation!
    (`demo_deals;enlist `demo_deals;1D;1D;`demo_deals_passthrough;.qpipe.job.demo_deals_backfill.quality_check;
     `deals_backfill1;
     "bounded: runs a window range and exits, so it must not start with the stack";`demo_deals_feed;`shared)];
