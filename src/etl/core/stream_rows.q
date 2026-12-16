/ stream_rows.q - the rows of a streaming job's batch: counted, cut, and how late (.qetl.job.stream).
/ .
/ A batch is a table, a dict or a list of column vectors; these helpers answer for any of them.
/ Split from stream_job.q, which holds the lifecycle and is at its line budget.

\d .

/ A batch in any shape a publisher takes, as a table (#1164): a table as it is,
/ a list of column vectors flipped under the names in `c`, a dict as ONE row
/ when any value is an atom or every value a string (a string id #3189, a
/ ladder), else flipped to N rows. The one reading of "the rows of this batch":
/ the contract and .qtorq.publish both use it (#3341); throws when ragged.
/ @param c the table's column names, for a list of column vectors
/ @param x a table, keyed table, dict or list of column vectors
/ @return an unkeyed table
/ @eg count .qetl.job.stream.as_rows[`sym`px;`sym`px!(`X;1 2f)]  ->  1
/ @eg count .qetl.job.stream.as_rows[`sym`px;`sym`px!(`X`Y;1 2f)]  ->  2
.qetl.job.stream.as_rows:{[c;x]
    if[99h=type x; if[not .Q.qt x;
        vt:type each value x;
        :$[(any vt<0) or all vt=10h; enlist x; flip x]]];
    0!$[.Q.qt x; x; flip c!x]}

/ Private: how many rows a batch holds, whatever its shape (#1164). A batch
/ that cannot be made a table (ragged) counts as 1: it is withheld whole.
/ @private
.qetl.job.stream.row_count:{[t;x]
    c:$[t in .qetl.plant.names[]; cols .qetl.plant.published t; `$"c",/:string til count x];
    @[{[c;x] count .qetl.job.stream.as_rows[c;x]}[c];x;{[e] 1}]}

/ Private: can this batch be cut by row - a table, keyed or not, a dict of
/ atoms (one row) or of equal-length vectors, or a list of equal-length column
/ vectors? A ragged one cannot (#3153).
/ @private
.qetl.job.stream.has_rows:{[x]
    $[.Q.qt x; 1b;
      99h=type x; $[all 0>type each value x; 1b; 1=count distinct count each value x];
      0h=type x; $[count x; 1=count distinct count each x; 0b];
      0b]}

/ Private: the rows `w` of a batch, in the batch's own shape (#3153).
/ @private
.qetl.job.stream.keep_rows:{[x;w]
    $[98h=type x; x w;
      .Q.qt x; (keys x) xkey (0!x) w;
      99h=type x; $[all 0>type each value x; x; flip (flip x) w];
      x@\:w]}

/ Seconds the newest row of a batch is behind the process clock, null for a batch with no time column or while a replay runs. The replay flag is passed in, so this file reads no other.
/ @param replaying 1b while the job is replaying its log
/ @param x a batch
/ @return a float
/ @eg .qetl.job.stream.lag_of[0b;1 2]  ->  0n
.qetl.job.stream.lag_of:{[replaying;x]
    $[replaying; 0n;
      not 98h=type x; 0n;
      not `time in cols x; 0n;
      not -12h=type t:max x`time; 0n;
      (`float$.z.p-t)%1e9]}

/ Private: a publisher that counts the rows it passes on as the job's rows_out.
/ @private
.qetl.job.stream.counted:{[job;publisher;t;x]
    r:publisher[t;x];
    .qetl.metrics.stream[job;`out;.qetl.job.stream.row_count[t;x];0n];
    r}

\d .
