.qcat.describe[`q_benchmark]:
    "One benchmark case timed on one q interpreter in one run: median, p10, p90 and min nanoseconds, rows a second, memory, a hash of the answer, and a status (ok, unsupported, crashed or skipped) with its error.";
/ One row per case, interpreter and size in a run, a few hundred rows a run.
.qcat.unbounded[`q_benchmark]:"a few hundred rows a run, one run a window";
