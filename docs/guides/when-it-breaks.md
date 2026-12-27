# When it breaks

Four failures are worth walking through: a backfill that fails partway through
its range, a streaming job that dies, one that knows its carried positions are
incomplete, and a day that never reached the HDB. What each log line means is in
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

- the backfill process exits non-zero (`partial` and `failed` both count).
  `uqs job backfill` itself returns as soon as torq.sh has started the process,
  so its exit code says only whether it started. **`--wait`** follows the run to
  its outcome and exits with that (`uqs job backfill --help` lists the codes):
  use it in a script or a scheduler. A process that died before recording
  anything, for example while loading the tree, ends the wait after 30 seconds
  and points at `uqs logs`;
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
process with it on. Every query the framework runs (a source's fetch, a read of
a partition, a request through the gateway) logs one INFO line when it is done,
with the query as qSQL, where it ran, the rows it returned and the milliseconds
it took:

```
2026.10.09D10:00:03.114|INFO|source|query transport=`ipc request=3 qsql_form=`qsql qsql="select from trade where sym in `EURUSD`GBPUSD,time>2026.10.09D10:00:00.000000000" target=`hdb1 rows=120 ms=14
```

`qsql_form` says how it was spelt: `qsql` pastes into q and runs; `call` is the
same as a functional `?[...]`; `tree` is the parse tree, for a query qSQL cannot
express; `lambda` is the function's text and arguments; a gateway request is
described rather than rendered. For `tree` and `lambda`, `.qetl.qsql.of_call`
also returns a replay string, `-9!0x...`, that `value` turns back into the
call's exact arguments (a table included); the log line carries only the text.
The text is never cut, and the target is a process name, never a handle, host,
user or password. A query that throws logs `query failed` and still throws. With
the switch off no query is rendered.

### 3. Fix the cause, then re-run the same command

Re-running **is** the resume. Coverage records only the windows that published,
so the same command fetches only what is still missing. Any window that did not
publish is fetched again.

- A **wrong credential** is reported by name. The error names the `sources.csv`
  file and row, or the `UQF_SOURCE_CRED_<SOURCE>` variable, that configured it.
  A backfill whose source has neither is refused unless `--fixture` asks for its
  fixture; it then runs on it, with a WARNING saying so. `uqs config sources`
  shows which file the stack reads and what each row still lacks.
- A **lock left by a killed run** is broken by the next run when its pid is gone
  on the same host. A lock held by a live process, or by another host, is
  refused with the holder's name.
- A **checkpoint** for a different range or version is ignored
  (`checkpoint is for another run`). A checkpoint never decides what a run does:
  coverage plans the windows, and the checkpoint's cursor is only the progress
  the run reports.

`uqs job checkpoint remove <worker>` does not make a run start over: the next
one still skips every window the ledger covers. To fetch those windows again,
run under a new `--source-version`. The command refuses while a run of that
worker may still be live.

### 4. Confirm

`uqs job runs show <new_run_id>` should show `completed` with no failed windows,
or `idle` if every window was already covered. Rows in the RDB or HDB are where
[the FAQ](../faq.md#where-do-a-backfills-rows-end-up) says. A run that ends
`failed` with "is covered but holds no row in the HDB for" names days whose
table is gone though the ledger covers them, as after putting an older HDB back
beside a newer `status/`. Nothing is refilled unasked: restore those days, fill
them under another `--source-version`, or leave them out of the run.
`uqs data check` reports a partition missing a table or column.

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

If the disk was full, free space first. Each batch the tickerplant could not log
was refused, and its publisher told: a polling feed fetches the page again by
itself, and anything else has to send those rows again.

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

## A job that carries positions says its state is incomplete

`uqs status` shows `fxpositions1`, `posbook1` or `order_lifecycle1` as `failing`
with *its carried state is incomplete*, then the day and what is missing. The
job was down across an end of day, and could not replay all of the days it
missed. Its book lacks those rows. Until this is settled, it publishes no
end-of-day snapshot and moves no end-of-day marker, on this day or any later
one.

**If what is missing can come back, put it back and restart the job.** Restore
the tickerplant log of the day named, or `gunzip` a day that housekeeping
compressed, or restore the marker (`carry_<job>` in the status directory), then:

```
uqs stop fxpositions1 && uqs start fxpositions1
```

It replays the same days again. Once it reads `ok`, its book is whole.

**If it cannot, take the state as it is:**

```bash
uqs query fxpositions1 '.qetl.job.stream.accept_carry `fx_positions'
```

This publishes the book the job holds as today's snapshot, records yesterday as
the last end of day it saw, and answers with what was accepted. The job is
healthy from its next beat, and a restart restores that snapshot. What was
missing stays missing: work out the difference from the HDB or your upstream
records, and book it as adjusting fills.

A job that was starting at the very moment the plant ended its day can say so
too: the day that ended fell between the logs it replayed and the one it
subscribed on. Restart it, and it replays that day.

A log cut off by a crash usually lacks only the message being written when the
plant died. The job cannot tell how much followed it, so it asks all the same.

## A day never reached the HDB

TorQ writes a day to the HDB once, when the tickerplant ends it and `wdb1` is
there to hear it. If the stack was stopped in the evening and started the next
morning, or `wdb1` died in its save, or `stp1` was down across the roll, nothing
moves that day later. `uqs start`, `uqs status` and `uqs data check` name it:

```
2026.11.10 never reached the HDB: wdb1 did not see that day end (...)
```

With `stp1`, `wdb1` and `hdb1` up, run the command they give, once per day:

```
uqs data replay --date 2026-11-10 --apply
```

If a backfill's coverage names that day too, as when an older HDB was put back,
the replay withdraws it and prints the backfills to repeat afterwards. A
backfill of such a day names this replay and nothing else until it has run.

It writes the whole day from the tickerplant's log, whatever `wdb1` had saved of
it, and nothing twice: run again, it writes the same day. Then it removes
`wdb1`'s part of the day from `wdbhdb/`. If that part has more rows of a table
than the log, it is moved to `wdbhdb.kept/` instead and the command says so:
those rows are in no log and not in the HDB.

Housekeeping gzips a log after seven days. A gzipped one is replayed on Linux
only: elsewhere, `gunzip` the files of `tplogs/stp1_2026.11.10/` first.

A log cut off by a crash is refused: *is torn after its first N messages*, with
the file's name. Cut the file back to its whole messages, from the root of the
checkout, then run the replay again:

```bash
f=output/uqs/tplogs/stp1_2026.11.10/stp1_trade20261110000000
cp -p "$f" /tmp/
echo 'f:hsym `$"'"$f"'"; .qetl.logtail.cut[f;.qetl.logtail.walk f]' | q src/etl/core/log_tail.q -q
```

What is cut off is the message being written when the plant died. `cp` keeps the
file as it was.

Until a day is written, no backfill can write it, and one over a longer range
stops the day before it. A day on which nothing was published needs the same
command, which then only clears `wdb1`'s empty copy.

*No day in the HDB at ..., but ...* is something else: the HDB's directory is
empty, and it was not always. Its volume is not mounted, most likely, so `hdb1`
and `wdb1` do not start, and no day is named: a replay would write into the
empty mount point. Mount the volume and start them. For an HDB that is new, or
that you emptied, make the empty file the message names and start them. The file
goes away by itself once the HDB holds a day, and `uqs clean` makes it when it
takes the whole HDB.

After you empty a development HDB to refill it with backfills, the tickerplant's
logs still hold the days it had. Once the first of them is back, the later ones
are refused to a backfill as days no end of day wrote: replay each, or delete
its directory under `tplogs/` first.

To stop a stack every evening without this, stop it after the plant's daily roll
and once `wdb1` has logged `end of day is now complete`.
