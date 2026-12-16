/ demo_deals.q - a generic analogue of an external relational deal source
/ (.qpipe.source.demo_deals).
/ .
/ WHY THIS IS AN ANALOGUE AND NOT A PORT (an analogue, not a port)
/ .
/ The canonical tree has workers over `marketwarehouse_deals` and
/ `piggybank_general_ledger`. Those names, their schemas, and the business
/ logic over them are bank-internal and must not appear in a public
/ repository - that is settled and it is not a technical
/ limitation to be worked around.
/ .
/ So this file reproduces the SHAPE of such a source and none of its
/ content: an external relational table of dealt trades, read in bounded
/ windows by a timestamp, landing in a local table. Every column here is one
/ any FX deal capture system would have, and the fixture's values are
/ synthetic. Nothing about the bank's actual schema, naming or logic is
/ recoverable from it.
/ .
/ Two consequences worth stating plainly, rather than discovering later:
/ .
/   1. This CANNOT validate the real source contract. The source contract asks that live
/      external metadata be validated against the same declaration as the
/      fixture, and the machinery for that is built - but the declaration
/      itself is a guess at a shape nobody here can see. Running
/      `.qetl.source.validate_live` against the real source is the only thing that
/      would settle it, and that has to happen on the work machine.
/ .
/   2. A worker built on this is a real worker with a synthetic source, not a
/      demo of a worker. The lifecycle, coverage and retry behaviour it
/      exercises are the production ones.

\d .

.qpipe.source.demo_deals.source_name:`demo_deals

/ The columns this adapter reads, and their q types. Deliberately a small
/ subset of what such a table would have: the source contract asks for the required columns,
/ not every field, and declaring columns the worker does not read would make
/ an upstream change to an unused column break the run.
.qpipe.source.demo_deals.columns:`deal_id`deal_time`sym`side`notional`rate
/ j=long, p=timestamp, s=symbol, j=long (side: buy 1, sell -1), f=float, f=float
.qpipe.source.demo_deals.types:"jpsjff"

/ The local table this lands in.

/ The column the bounded window is taken on. Declared rather than assumed so
/ .qetl.source can window the fixture exactly as the live query windows the source.
.qpipe.source.demo_deals.time_column:`deal_time

/ What identifies a row uniquely. `deal_id` is the natural key for a
/ deal-shaped source and is obviously right for this synthetic one, where
/ the fixture generates distinct ids.
/ .
/ Worth stating that a natural key is NOT obviously right for a real source:
/ it is only correct if the source guarantees uniqueness, and a source that
/ reuses ids after a purge would silently merge unrelated rows. That choice
/ is per-source, which is why the key is declared here rather than inferred.
.qpipe.source.demo_deals.row_key:`deal_id

/ The zone deal_time is expressed in.
/ .
/ Stated rather than left to a default, because an unstated zone is exactly
/ the shape of the bug: every later reader assumes UTC while the source may
/ have been handing over wall-clock local time all along, and the two differ
/ by an offset that changes twice a year. `UTC` here is a claim about this
/ source that .qetl.source.validate_live can be run against - not an absence of
/ information.
/ .
/ It is also the only value that needs no zone table at all, which is why a
/ real integration should push the conversion upstream rather than declare a
/ zone: see .qetl.source.local_to_utc for the hour of local timestamps that is
/ irrecoverable in any other arrangement.
.qpipe.source.demo_deals.tz:`UTC

/ ------------------------------------------------------------- THE QUERY

/ A PARAMETERISED lambda, never string concatenation (the question bank).
/ .
/ The window bounds are arguments to a functional select evaluated on the
/ remote side, so no caller value is ever spliced into query text. The
/ alternative - building "select from t where time>=" ,string range_from -
/ is how a symbol name or a crafted timestamp string becomes an injection,
/ and it is also how a type coercion bug becomes a silent wrong answer
/ rather than an error.
/ .
/ Half-open [range_from;range_to) throughout: >= on the lower
/ bound and < on the upper. Getting that wrong by one operator
/ double-publishes every boundary row, which then appears as a duplicate
/ nobody can explain.
.qpipe.source.demo_deals.query:{[h;range_from;range_to]
    / The remote side spells a side buy/sell; it becomes the library's +1/-1 here, at ingest (#3088).
    @[;`side;.qetl.coerce.to_side[`demo_deals]] .qetl.source.ipc[h;{[from_ts;to_ts]
        select deal_id, deal_time, sym, side, notional, rate
            from `demo_deals
            where deal_time>=from_ts, deal_time<to_ts
      };range_from;range_to]}

/ ------------------------------------------------------------ THE FIXTURE

/ A synthetic table of the same shape (an analogue, not a port).
/ .
/ Deterministic - fixed values, no .z.p, no random - because a fixture that
/ changes between runs makes a failing assertion impossible to attribute.
/ The one thing it must be is contract-satisfying, and
/ test_source_contract.q asserts exactly that.
.qpipe.source.demo_deals.fixture:{[]
    ([] deal_id:1 2 3 4 5j;
        deal_time:2026.09.11D09:00:00.000000000+(1D*til 5);
        sym:`EURUSD`GBPUSD`EURUSD`USDJPY`EURUSD;
        side:1 -1 1 -1 1;
        notional:1000000 2500000 750000 3000000 1250000f;
        rate:1.0842 1.2631 1.0847 149.82 1.0851)}

/ The physical table, as the live check reads it: the remote side spells a side buy/sell,
/ which `query` maps to the declared long (#3088).
.qpipe.source.demo_deals.raw:enlist[`demo_deals]!enlist ([] deal_id:`long$(); deal_time:`timestamp$(); sym:`symbol$(); side:`symbol$(); notional:`float$(); rate:`float$())

/ Register on load, so the declaration and the implementation cannot drift:
/ there is no way to have one without the other.
.qetl.source.define[.qpipe.source.demo_deals.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`raw!
    (.qpipe.source.demo_deals.source_name;`demo_deals;.qpipe.source.demo_deals.time_column;.qpipe.source.demo_deals.row_key;.qpipe.source.demo_deals.columns;.qpipe.source.demo_deals.types;.qpipe.source.demo_deals.query;.qpipe.source.demo_deals.fixture;.qpipe.source.demo_deals.tz;.qpipe.source.demo_deals.raw)];

\d .
