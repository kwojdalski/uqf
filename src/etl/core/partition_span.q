/ partition_span.q - which date partitions a window can be read from (.qetl.io.partition_span, #3550).
/ .
/ A reader of an HDB used to send a blanket day either side of the window's UTC dates. This resolves them instead: the window
/ through the stack's calendar (io_hdb_scoped.q's scoped_day_of), widened by the skew the reader states. A file of its own, with the
/ ipc_span that sends the dates, so no core file depends on the HDB writer for them: only the sources and segment_tools.q call it.

\d .

/ How far a venue's own timestamp (`source_time`) can sit from the plant's `time`, the column an HDB is partitioned by: the
/ default every source filtering on venue time shares, each overridable by a source's own `skew` constant. An update is stamped by
/ the venue, then by the plant a moment later, so the plant files it under the roll's day AFTER the venue's stamp when it
/ crosses one. Transit and clock offset are seconds in a live feed; an hour is a margin of about three orders of magnitude, and
/ costs one neighbor partition only for a window within an hour of a roll, where the old blanket day cost two on every window.
/ WHAT THIS CAN LOSE: a row whose venue time is further than the skew from the plant's time is filed outside the span and is
/ never read - the one way a skewed read drops data, and silently. A source fed by replays or a delayed gateway sets a larger
/ skew; a row exactly at the skew is read (partition_span's bounds are inclusive of it).
.qetl.io.venue_skew:0D01:00:00.000000000

/ The date partitions a window can be read from: the first and last date a row whose filter time is in [lo;hi) can be filed
/ under, as the pair `date within` takes. Instants go through the stack's calendar (scoped_day_of: its shifted roll and DST,
/ or UTC midnight when none is adopted), never `date$, because a stack rolling at 17:00 files 17:30 under the next day.
/ day_of is monotone, so the two ends are enough; a bound within skew of a roll adds that neighbor only. The caller computes
/ it, because the HDB process runs none of this tree's code: the pair travels as an argument. A window with lo>=hi answers a
/ pair no date is within - it reads nothing, never everything. Not covered: an HDB whose calendar is not the stack's in force
/ (every reader of this tree reads the stack's own).
/ @param lo inclusive lower bound of the filter column, a finite timestamp
/ @param hi exclusive upper bound, a finite timestamp
/ @param skew how far the filter column can sit from the partition column: 0D when it is that column
/ @return (first date; last date), or (0Wd;-0Wd) for an empty window
/ @throws error when a bound is not a finite timestamp or the skew is not a non-negative timespan
/ @eg .qetl.io.partition_span[2026.01.02D10:00;2026.01.02D11:00;0D]  ->  2026.01.02 2026.01.02
.qetl.io.partition_span:{[lo;hi;skew]
    if[not (-12h=type lo) and -12h=type hi; '"partition_span: the bounds are timestamps"];
    if[any (null lo,hi) or (lo,hi) in -0W 0Wp; '"partition_span: a window needs two finite bounds - an unbounded read is refused"];
    if[not (-16h=type skew) and (not null skew) and skew>=0D; '"partition_span: the skew is a non-negative timespan, 0D for none"];
    if[hi<=lo; :(0Wd;-0Wd)];
    .qetl.io.scoped_day_of (lo-skew;(hi-1)+skew)}


/ .qetl.source.ipc for a read of a date-partitioned table: `f` also takes the date span the window can be filed under
/ (.qetl.io.partition_span), computed HERE because the far side runs none of this tree's code, and logged beside the bounds.
/ @param h the handle to the source process
/ @param f the function the source process runs, taking (from_ts;to_ts;span), span being (first date;last date)
/ @param range_from the inclusive lower bound
/ @param range_to the exclusive upper bound
/ @param skew how far f's filter column sits from the partition column (0D for the partition column itself)
/ @return what `f` returns on the far side
/ @eg .qetl.source.ipc_span[{value x};{[a;b;s] s};2026.01.02D10:00;2026.01.02D11:00;0D]  ->  2026.01.02 2026.01.02
.qetl.source.ipc_span:{[h;f;range_from;range_to;skew]
    span:.qetl.io.partition_span[range_from;range_to;skew];
    .qetl.source.traced_ipc[h;f;(range_from;range_to;span);`range_from`range_to`span!(range_from;range_to;span)]}

\d .
