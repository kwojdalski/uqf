# When it breaks

Two failures happen often enough to walk through end to end: a backfill that
fails partway through its range, and a streaming job that dies. Each section
goes from "something is wrong" to "it is fixed", with the command for every
step. What each log line means is in
[`logs.md`](logs.md#where-a-process-stopped); this page is the order to read
things in.

## A backfill failed, or was killed, partway through its range

### 1. See that it did not finish

```
uqs job runs list --unfinished
```

lists every run that did not finish its range: one still going, one whose
process died (which nothing else records), and one that ended `stopped`,
`partial` or `failed`. `uqs job runs list` shows every run with its outcome:
`completed`, `idle` (nothing to do), `partial` (some windows failed), `stopped`
(an operator asked it to stop between two windows; the windows it finished stand
and the same command again does the rest) or `failed`.

The process also told whoever started it:

- the backfill process exits non-zero (`partial` and `failed` both count as
  failures). `uqs job backfill` itself returns as soon as torq.sh has started
  the process, so its exit code says only whether the process started. With
  `--wait` it follows the run to its outcome and exits with that: 0 for
  `completed` or `idle`, 1 for `failed`, `partial`, a refusal or a process that
  died, 4 for `stopped`, and - with `--attachment` - 3 for rows written and
  covered that a reader has not reloaded, which running the same command again
  retries. That includes a process that died before it recorded anything, for
  example while loading the tree: once it has had 30 seconds to start and is no
  longer running, the wait ends and points at `uqs logs`. Use `--wait` in a
  script or a scheduler;
- the Airflow sensor fails the task with q's error;
- the browser's **Backfills** view shows **Failure**.

A run killed before it could record an outcome shows as **Abandoned** in the
Backfills view, and the sensor fails it as "its process is gone". Both judge
that only on the host that ran it.

### 2. Find the cause

```
uqs job runs show <run_id>
```

prints the run: its range, how many windows were planned, completed and failed,
and the facts it recorded. It then prints the two things to do next:

```
logs   uqs logs deals_backfill1 --level ERROR
         .../torqdata/logs/out_deals_backfill1.log
         .../torqdata/logs/err_deals_backfill1.log
re-run uqs job backfill demo_deals_backfill --from 2026-09-13T00:00:00 --to 2026-09-15T00:00:00 --source-version v1 --fixture
         covered windows are skipped, so this resumes rather than repeats
```

In the log, a failure is a `backfill process failed` line followed by a
`backtrace`. Every line logged during a window carries `worker`, `run` and the
window's `range_from`/`range_to`, so `grep` for the run id finds that run's
lines.

If the error alone doesn't explain it, re-run with more detail:

- `--debug` adds the coverage gaps planned, each fetch's bounds and row counts,
  retries, locks and checkpoints;
- `--trace` adds every query the source was sent. A live job takes it too:
  `uqs restart <procname> --trace`. It also switches on query logging, below.

See [the DEBUG level](logs.md#where-a-process-stopped).

#### What query did it actually run?

When a job reads the wrong rows, switch on query logging and read the queries
themselves. It is one switch per process, and it works on a running one:

```bash
uqs query hdb_fx_markouts_backfill1 ".qetl.log.queries 1b"   # on, no restart
uqs query hdb_fx_markouts_backfill1 ".qetl.log.queries 0b"   # off again
```

`uqs job backfill --trace` and `uqs restart <procname> --trace` start the
process with it on (and with the TRACE lines above). Every query the framework
runs - a source's fetch, a read of a partition, a request through the gateway -
logs one INFO line when it is done, with the query as qSQL, where it ran, the
rows it returned and the milliseconds it took:

```
2026.10.09D10:00:03.114|INFO|source|query transport=`ipc request=3 qsql_form=`qsql qsql="select from trade where sym in `EURUSD`GBPUSD,time>2026.10.09D10:00:00.000000000" target=`hdb1 rows=120 ms=14
```

`qsql_form` says how it was spelt: `qsql` is a query you can paste into q and
run; `call` is the same query as a functional `?[...]`; `tree` is the whole
parse tree, used when the query cannot be written as qSQL - an argument with no
literal (an empty list, a general list, a table) stands in it as its value,
never as a parameter's name; `lambda` is the function's text and its arguments,
for a body that is more than one statement; a request to the gateway is
described rather than rendered. The text is never cut. The target is the name of
the process the query was sent to - never a handle, a host and port, a user or a
password. A query that throws logs `query failed` with the error and still
throws. With the switch off the framework does not render a query at all.

### 3. Fix the cause, then re-run the same command

Re-running **is** the resume. Coverage records only the windows that published,
so the same command fetches only what is still missing. Any window that did not
publish is fetched again.

- A **wrong credential** is reported by name. The error names the `sources.csv`
  file and row, or the `UQF_SOURCE_CRED_<SOURCE>` variable, that configured it.
  A source with neither runs on its fixture, with a WARNING saying so.
  `uqs config sources` shows which file the stack reads and what each row still
  lacks.
- A **lock left by a killed run** is broken by the next run when its pid is gone
  on the same host. A lock held by a live process, or by another host, is
  refused with the holder's name.
- A **checkpoint** for a different range or version is ignored, and the run
  starts from the beginning of its own range (`checkpoint is for another run`).

You need `uqs job checkpoint remove <worker>` only to restart a range from its
beginning on purpose. It refuses while a run of that worker may still be live.

### 4. Confirm

`uqs job runs show <new_run_id>` should show `completed` with no failed windows,
or `idle` if every window was already covered. Rows in the RDB or HDB are where
[the FAQ](../faq.md#where-do-a-backfills-rows-end-up) says. `uqs data check`
reports a partition missing a table or column.

## A streaming job died

### 1. See which one

```
uqs status
```

shows every process's status beside what it subscribes to and publishes. A job
that is `down` is the one to look at. A job that is `up` with an empty output is
the other case, and [the
FAQ](../faq.md#my-process-is-up-but-its-table-stays-empty-why) covers it.

### 2. Find the cause

```
uqs logs <procname> --level ERROR
```

`on_batch failed` names the table and the error. If there is no ERROR line, read
the last few lines without `--level`: [where a process
stopped](logs.md#where-a-process-stopped) says what each one means, from a q
file that failed to load to a tickerplant that was never up.

### 3. Fix it and start it again

```
uqs start <procname>
```

or `uqs start <procname> -f` to start it and watch its log in the foreground.

### 4. Decide what to do about the gap

**Rows the job would have published while it was down are not published when it
restarts.** A job declared with `replay 1b` rebuilds its *state* from the day's
tickerplant log at start, but with its publish muted, because republishing a
whole day would duplicate everything already sent. Only what the job's own
`on_replayed` handler sends afterwards is published.

Every streaming job records the sessions it was up and subscribed, so the gap
can be asked for directly:

```
uqs job gaps <job> --from <start> --to <end>
```

It lists each stretch of the range when the job was not up, or was up but had a
batch fail: a batch handler that throws is trapped, so the process keeps running
while it drops rows. For a job with a bounded "twin" (a backfill worker filling
the table the job publishes), it then prints the backfill command that refills
each gap. For FX markouts the twin is `hdb_fx_markouts_backfill` (see [FX
markouts](../services/fx-markout.md)). A job with no twin cannot be refilled
from here, and `uqs job gaps` says so;
`uqs job new NAME --kind backfill --twin-of JOB` scaffolds one (see
[backfills](../scaffolding/backfill.md)).

Two things to know about the answer:

- **It records uptime and failed batches, not output.** A job that was up but
  received nothing, or published nothing, shows no gap. One whose batches threw
  does, from its last beat before the failure to the first beat after a batch
  succeeds; `uqs status` shows such a job as `failing` in its Batches column.
- **A gap can be wider than the outage, never narrower.** A session's end is its
  last beat, recorded once a minute (`.qetl.uptime.period`), so a gap can start
  up to a minute before the job really stopped. Refilling a little extra costs
  nothing: covered windows are skipped.
- **Today can't be refilled until end of day.** A backfill can't write rows
  dated today: those belong to the tickerplant until end of day, and the HDB
  writer refuses them. So the commands stop at today's UTC midnight. A gap that
  lies entirely in today gets no command, and `uqs job gaps` says to run it
  again after end of day.

Runs from before uptime was recorded have no sessions, and `uqs job gaps`
reports the whole range as down. For those, the log still tells you: the gap
runs from the job's last line before it died to `streaming job wired - running`
after the restart.
