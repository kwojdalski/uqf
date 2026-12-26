/ lob_measure.q - the live order-book features (.qpipe.job.lob_measure, #3125).
/ .
/ One rolling job: lob_measure1 subscribes to `market_data` and publishes, per (sym; venue), the features of the registry's default set
/ (.qpipe.transform.lob_measure.specs: about 45 (measure; variant; agg) triples of .qf.mkt.lob_measures) over the last 30 seconds and 5 minutes
/ every 30 seconds, and over the last hour every 5 minutes, into `lob_measure`: a long table, one row per (sym; venue; window; as_of; measure;
/ variant; agg), so a feature added to the set is a row and not a column.
/ .
/ ONE PERIOD, THREE CADENCES. The rolling kind has one period per job, so the job runs on the fastest grid (30 seconds) and the hour is published
/ only at the grid points that are multiples of 5 minutes. That is the transform's decision, by the instant alone (.qpipe.transform.lob_measure.due),
/ not the job's state, so a restart and the backfill twin make the same one. The cost is that the kind offers the hour's books to the hour on the
/ 30-second points where nothing is published from them; the transform ignores them.
/ .
/ THE OPENING BOOK. A time-weighted feature needs the book standing when a window opened, which is the last book BEFORE it. The kind's look-back
/ (`lookback`, the books' max_age) offers the books older than the longest window to every window length, `inside` false, and the transform's
/ .qf.mkt.lob_book picks the opening book among them. The twin reads from the window's start less .qetl.job.stream.rolling.history_span.
/ .
/ NO ARITHMETIC HERE, OR IN THE TRANSFORM. Every value is .qf.mkt.lob_measure[name;window;params] (or its two halves, lob_series and lob_reduce,
/ for a state feature computed once over the longest window). The kind owns the windows' edges, the lateness, eviction, the restart and the
/ midnight roll. THE CLOCK is the book's `source_time`, the venue's own stamp; a row with none is dropped by the kind and logged.
/ .
/ A SOURCE THE ETL HAS NOT DECLARED (.qetl.venue.ladder_sources) publishes nothing, and is logged once by name, rather than be taken for an
/ exchange book: an additive and a full-amount ladder price a size differently. The other sources are published.
/ .
/ On demand, never with the stack: it buffers an hour and a few seconds of every book, and a venue the stack does not record has nothing to measure.
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ. `time` is not published - .u.upd stamps its own.

.qetl.job.stream.at_rolling[`lob_measure;`procname`events`event_time`transform`outputs`windows`lateness`period`lookback`start_with_all`note!(
    `lob_measure1;
    `market_data;
    `source_time;
    `lob_measure;
    enlist `lob_measure;
    .qpipe.transform.lob_measure.windows;
    .qpipe.transform.lob_measure.lateness;
    .qpipe.transform.lob_measure.period;
    .qpipe.transform.lob_measure.max_age;
    0b;
    "rolling order-book features over the books, per source: about 45 (measure; variant; agg) triples over the last 30s and 5m every 30s and the last hour every 5m. On demand: it buffers an hour of books")];
