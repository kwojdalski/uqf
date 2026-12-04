/ stream_buffer.q - a streaming job's buffer: take or remove the rows a mask
/ selects, read once (.qetl.job.stream.drain, .qetl.job.stream.evict).
/ .
/ The same namespace as stream_job.q; loaded straight after it. Split out of it
/ for size alone (q-module-size, #3153).

\d .

/ ------------------------------------------------------------ THE BUFFER

/ Take every row matching mask out of a buffer table and return it, leaving
/ the rest behind - the queue block's drain step. mask is evaluated ONCE by
/ the caller and used for both the read and the delete, so a row arriving
/ between the two cannot be dropped unscored; hand-written drain code that
/ recomputes its cutoff in the delete clause has exactly that race.
/ .
/ Lived in scripts/processes/torq_pipeline.q until the jobs moved into src/, where
/ nothing may call .qtorq. It belongs here anyway: buffering is the
/ job's own business, not TorQ's.
/ @param table_name the buffer table's fully-qualified name, e.g. `.qpipe.job.crypto_markout.pending
/ @param mask a boolean vector over that table, as long as it is
/ @return the drained rows, in their original order
/ @eg `.qetl.job.stream.eg_buffer set ([] a:1 2 3); .qetl.job.stream.drain[`.qetl.job.stream.eg_buffer;101b]  ->  ([] a:1 3)
/ @see .qetl.job.stream.evict - use that instead when a failed publish should retry
/   the batch rather than lose it (drain is at-most-once, evict at-least-once)
.qetl.job.stream.drain:{[table_name;mask]
    buffer:get table_name;
    if[0=count buffer; :buffer];
    ready:buffer where mask;
    table_name set buffer where not mask;
    ready}

/ Remove every row matching mask from a buffer table, keeping the rest, and
/ return how many went - the eviction step of a read-then-confirm flow:
/ compute the mask once, read the batch with it, publish it, and only then
/ evict. Use this rather than `drain` whenever losing a batch matters,
/ because the runner's timer wrapper swallows a publish failure: with
/ `drain` the rows are already gone and the batch is lost (at-most-once);
/ with `evict` they are still buffered and the next tick retries them
/ (at-least-once). Pass the SAME mask to the read and to evict - a
/ recomputed cutoff between the two is the race both helpers prevent.
/ @param table_name the buffer table's fully-qualified name
/ @param mask the boolean vector already used to read the batch
/ @return the number of rows removed
/ @eg `.qetl.job.stream.eg_buffer set ([] a:1 2 3); .qetl.job.stream.evict[`.qetl.job.stream.eg_buffer;101b]  ->  2i
.qetl.job.stream.evict:{[table_name;mask]
    buffer:get table_name;
    if[0=count buffer; :0];
    table_name set buffer where not mask;
    sum mask}

\d .
