/ q_benchmark_backfill.q - the q_benchmark bounded worker (.qpipe.job.q_benchmark_backfill).
/ .
/ A declaration: windowing, retries, coverage, checkpoints and run identity are
/ .qetl.job.bounded's. One window is one run of the matrix; re-running it at the
/ same --source-version is skipped as covered; at another version it is a RESTATEMENT,
/ which replaces that window's rows (the framework's rule for a window). The history
/ over time is one window per measurement, so a regression between two builds shows
/ up as two windows. The comparison below is a library over the recorded rows, not a
/ reaction: the baseline is a question asked of the history, so it is a parameter of
/ each look and stores nothing a different baseline would make wrong.

\d .

/ Rows with an answer: the cases an interpreter ran.
/ @param t q_benchmark rows
/ @return the rows whose status is ok
/ @eg .qpipe.job.q_benchmark_backfill.answered .qpipe.source.q_benchmark.fixture[]
.qpipe.job.q_benchmark_backfill.answered:{[t] select from t where status=`ok}

/ Each answered case against the baseline interpreter's, in the same run and size.
/ @param t q_benchmark rows
/ @param baseline the interpreter the others are divided by
/ @return a table of run_id, interpreter, case_name, case_group, size, median_ns, baseline_ns and ratio (above 1: slower than the baseline), without the baseline's own rows and without a case whose baseline time is below the clock's resolution (0)
/ @eg .qpipe.job.q_benchmark_backfill.ratios[.qpipe.source.q_benchmark.fixture[];`kdbx]
.qpipe.job.q_benchmark_backfill.ratios:{[t;baseline]
    a:.qpipe.job.q_benchmark_backfill.answered t;
    base:select baseline_ns:first median_ns by run_id, case_name, size from a where interpreter=baseline, median_ns>0;
    j:(select run_id, interpreter, case_name, case_group, size, median_ns from a where not interpreter=baseline) lj base;
    update ratio:median_ns%baseline_ns from select from j where not null baseline_ns}

/ The cases whose answers differ between interpreters in one run and size.
/ @param t q_benchmark rows
/ @return a table of run_id, case_name, size and the interpreters that answered, with their distinct hash count
/ @eg .qpipe.job.q_benchmark_backfill.mismatches .qpipe.source.q_benchmark.fixture[]
.qpipe.job.q_benchmark_backfill.mismatches:{[t]
    a:.qpipe.job.q_benchmark_backfill.answered t;
    g:select hashes:count distinct result_hash, interpreters:interpreter by run_id, case_name, size from a;
    0!select from g where hashes>1}

/ The slowest ratios, the unsupported cases and the answer mismatches, as lines of text.
/ @param t q_benchmark rows
/ @param baseline the interpreter the others are divided by
/ @param top how many ratios to list
/ @return a list of strings
/ @eg .qpipe.job.q_benchmark_backfill.report[.qpipe.source.q_benchmark.fixture[];`kdbx;5]
.qpipe.job.q_benchmark_backfill.report:{[t;baseline;top]
    r:`ratio xdesc .qpipe.job.q_benchmark_backfill.ratios[t;baseline];
    slow:{string[x`interpreter],"  ",string[x`case_name],"  size ",string[x`size],"  x",.Q.f[2;x`ratio]} each top sublist r;
    uns:select distinct interpreter, case_name, status, error from t where status in `unsupported`crashed;
    unsupported:{string[x`interpreter],"  ",string[x`case_name],"  ",string[x`status],": ",x`error} each uns;
    sk:select distinct interpreter, error from t where status=`skipped;
    skipped:{string[x`interpreter],": ",x`error} each sk;
    mm:.qpipe.job.q_benchmark_backfill.mismatches t;
    disagree:{string[x`case_name],"  size ",string[x`size],"  ",", " sv string x`interpreters} each mm;
    (enlist "slowest against ",string baseline),slow,(enlist "unsupported or crashed: ",string count uns),unsupported,
        (enlist "skipped interpreters: ",string count sk),skipped,(enlist "answers that differ: ",string count mm),disagree}

/ What this run SAW, beyond its row count.
/ @param batch one window's rows
/ @return a dictionary of facts
/ @eg .qpipe.job.q_benchmark_backfill.facts .qpipe.source.q_benchmark.fixture[]
.qpipe.job.q_benchmark_backfill.facts:{[batch]
    if[0=count batch; :(enlist `window)!enlist "empty window"];
    `rows`interpreters`unsupported`skipped`mismatches!(count batch;count distinct batch`interpreter;
        count select from batch where status in `unsupported`crashed;count select from batch where status=`skipped;
        count .qpipe.job.q_benchmark_backfill.mismatches batch)}

\d .

/ Published as measured.
.qetl.transform.passthrough[`q_benchmark_passthrough;`q_benchmark;.qetl.plant.shape `q_benchmark;.qpipe.source.q_benchmark.fixture[]];

.qetl.job.bounded.define[`q_benchmark_backfill;
    `source`outputs`width`transform`facts`procname`source_version`note!
        (`q_benchmark;enlist `q_benchmark;1D;`q_benchmark_passthrough;.qpipe.job.q_benchmark_backfill.facts;
         `q_benchmark_backfill1;`v1;
         "Times a matrix of q cases on every declared interpreter, one run per window, for comparing KDB-X with PeachQ builds over time")];
