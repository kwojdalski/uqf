# kdbx_vs_peachq

Times a matrix of q cases on every q interpreter you declare (KDB-X, each PeachQ
build) and records the results, so a slowdown or speed-up between versions shows
up over time. A bounded worker (`q_benchmark_backfill`) runs one matrix per
window and publishes one row per case, interpreter and size to `q_benchmark`.

Synthetic data only: every case builds its rows with arithmetic, never random
draws, so every interpreter times and answers on the same rows.

## Run it

Never install the bundle into a development checkout (see CLAUDE.md). Test it in
a throwaway copy, and install it only into an instance or a runtime:

```bash
uv run python scripts/dev/bundle_suite.py sidecars/kdbx_vs_peachq
```

In an instance with the bundle installed, the credential is the default size in
rows, and one window is one run:

```bash
UQF_SOURCE_CRED_Q_BENCHMARK=100000 \
    uqs job backfill q_benchmark_backfill --source-version 2026-12-01-a \
    --from 2026-12-01 --to 2026-12-02
```

- **One window per measurement.** The history over time is a series of windows:
  run a new day (or any new window) for each build you want on the record, and
  the rows of every window are kept, each under its own `run_id`. The same
  window and `--source-version` again is skipped as covered, so a run is
  recorded once. The same window under another `--source-version` runs again, as
  a restatement does for any worker.
- **Without a credential** the worker publishes a three-row fixture, never a
  measurement.

Settings, as `UQF_<KEY>` environment variables or overrides:

  | Key                  | Default                  | Meaning                                              |
  | -------------------- | ------------------------ | ---------------------------------------------------- |
  | `bench_sizes`        | the credential           | comma-separated row counts, such as `10000,100000`   |
  | `bench_reps`         | 5                        | timed repetitions per case                           |
  | `bench_warmup`       | 1                        | untimed repetitions first                            |
  | `bench_groups`       | all four                 | `core,storage,ipc,framework`                         |
  | `bench_interpreters` | discovered               | a csv of `name,path,kind,version`                    |
  | `bench_max_size`     | 10000000                 | the largest size a run may name                      |

Interpreters are data. Unless `bench_interpreters` names a csv, the run finds
`~/.kx/bin/q`, the checkout's `./q` and every build under `~/.cache/uqf/peachq`.
`kind` is `kdbx` or `peachq`. A binary that is not there is recorded as one
`skipped` row naming the path, never dropped and never faked. Interpreters run
one at a time.

## What is measured

Each group of cases runs in a child process of the interpreter under test, so
the timings are that interpreter's own. Per case: warmup and timed repetitions;
median, p10, p90 and min in nanoseconds; rows per second; memory (`.Q.w[]` used,
after a run minus before it, with the result held); and `result_hash`, an md5 of
the answer with floats rounded to 1e-6.

  | Group       | Cases                                                                                                                                                      |
  | ----------- | ----------------------------------------------------------------------------------------------------------                                                 |
  | `core`      | sort, `xasc`, select-where, group-by, `aj`, `wj`, `lj`, `ij`, `ej`, `uj`, `like`, `ss`, `value`, `parse`, `.j.j`, `.j.k`, `each` against a vector, `peach` |
  | `storage`   | splayed `set` and `get`, `.Q.en`, partitioned writes (`.Q.dpft`), mmap reads, compressed writes per codec                                                  |
  | `ipc`       | sync and async round trips and a table echo with a local child, on a free port from 45000, never 15108, 15601 or 17771                                     |
  | `framework` | `.qf.exec.markout_at_horizons`, `.qf.mkt.vol_measure`, `.qetl.fix.parse`, a bars aggregation                                                               |

`status` is `ok`, `unsupported` (the case threw or is `nyi`: `error` says what),
`crashed` (the child died; the case is retried alone first) or `skipped` (the
interpreter is absent). Nothing is dropped, so a missing codec or primitive is a
row with its reason.

## Read the results

`.qpipe.job.q_benchmark_backfill` holds the comparison, over any `q_benchmark`
rows:

```q
t:select from q_benchmark where run_id=...;
.qpipe.job.q_benchmark_backfill.ratios[t;`kdbx]        / median against the baseline: above 1 is slower
.qpipe.job.q_benchmark_backfill.mismatches t           / cases whose answers differ between interpreters
-1 "\n" sv .qpipe.job.q_benchmark_backfill.report[t;`kdbx;10]
```

- **A ratio** is an interpreter's median over the baseline's, for the same run,
  case and size. A case the baseline measured as 0 ns (below the clock's
  resolution) has no ratio: raise the size.
- **A mismatch** is a case whose `result_hash` differs between interpreters in
  one run. Read it as a difference in the answer, not in speed.
- **The report** lists the slowest ratios, the unsupported cases with their
  errors, the skipped interpreters and the mismatches.

The comparison is a library, not a reaction: the baseline is a question asked of
the history, so storing ratios would fix one answer.

Numbers from one machine are a comparison between rows of one run, not a figure
to quote. Do not read a ratio at a size small enough that a case takes
microseconds.
