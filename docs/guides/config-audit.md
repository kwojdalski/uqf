# Auditing runtime configuration changes

Someone sets `.qpipe.job.cross_arbitrage.notional` to 5,000,000 over IPC at
14:32. An hour later the edges in `cross_arbitrage` look different. Nothing
records the connection between those two facts.

`.qetl.cfg.audit` records the value side of it, into a `config_change` table.

```q
q) select from config_change where name like "*notional*"
time                          owner           name                            old       new        as_of
2026.09.19D14:02:11.084       cross_arbitrage .qpipe.job.cross_arbitrage.notional  ""        "1000000"  ...
2026.09.19D14:32:47.201       cross_arbitrage .qpipe.job.cross_arbitrage.notional  "1000000" "5000000"  ...
```

The first row, with an empty `old`, is written the first time the process sees
the variable --- so the log says what it **started** with. A log that only
records later edits cannot tell you what they were edits from.

## What it cannot do

**q has no hook on global assignment.** There is no `.z` callback for `x:5`, and
a view (`x::expr`) recomputes lazily when *read* rather than firing when its
inputs change. Nothing can observe a change as it happens.

A logging setter would be useless for the plain assignments that ad-hoc IPC
makes, so the only approach that cannot be bypassed is to look periodically and
compare. The cost: **a change made and reverted inside one poll interval is
never seen**, and a change's timestamp is when it was *noticed*, not when it
happened. `.qetl.cfg.audit.period` is 5 seconds.

## Who changed it

Not in this table, and deliberately not --- because the answer already exists.
TorQ's `logusage.q` writes every incoming IPC command per process, with the
user, the host, the handle and the command text:

```
2026.09.19D14:32:47.198|32781|10045|`ps|`metrics|`crossarb1|"c"|2130706433i|`krzysztofwojdalski|...|".qpipe.job.cross_arbitrage.notional:5000000"|...
```

Join a `config_change` row to `usage_<procname>_<date>.log` at the same
timestamp and you have both halves. Neither can answer the question alone: the
usage log does not know whether a command *changed* anything, and the audit
table does not know who was on the handle.

## Declaring what counts as configuration

Watched, not scanned: a namespace holds state as well as tunables, and
snapshotting it every five seconds would be wrong and expensive. A job names its
own tunables, in its own file, beside their definitions:

<!-- q-example: run -->
```q
.qetl.cfg.audit.watch[`cross_arbitrage;
    `.qpipe.job.cross_arbitrage.notional`.qpipe.job.cross_arbitrage.max_skew];
```

A plain assignment is not checked, so a job reads its tunable defensively where
it uses it: `notional` may be set to any positive number (`5000000` is
`5000000f`), and any other value is logged and the last usable notional kept. A
timespan setting (`max_skew`, `max_age`, `max_clock_lead`) set to a plain number
is nanoseconds, so write `0D00:00:05`, not `5`.

Names must be fully qualified: a bare `` `notional `` would resolve against
whatever namespace is current when the timer fires, so it is refused.

Watching today (`.qetl.cfg.audit.watched` holds the live list):

  | job               | variables                                                                                                                                                                                                                      |
  | ---               | ---                                                                                                                                                                                                                            |
  | `superbook`       | `max_age` — the expiry window that decides which liquidity counts as live; `max_clock_lead` — how far a source's clock may lead this host's: the job's own copy, taken from `.qf.mkt.max_clock_lead` at load, so set the job's |
  | `cross_arbitrage` | `notional`, `max_skew` — the size every edge is quoted at, and how far apart a route's legs may be                                                                                                                             |
  | `fx_positions`    | `limits` — the desk's position limits                                                                                                                                                                                          |

A job that watches anything must also declare `config_change` among its
`outputs`, because the audit publishes through the job's own seam. A test holds
the two together.

## Why every process, not one

Configuration lives in each process's own memory. A central poller would need a
handle to every watched process, and connections are the scarce resource here
(sixteen per process on the community licence, [the
budget](../architecture/stack.md#what-starts-and-why-not-all-of-it)). In-process
costs no connection and reuses what exists: a second timer publishing through
the job's own publish seam.

## Adding a variable

Two lines, in the file that owns it:

<!-- q-example: run -->
```q
.qetl.cfg.audit.watch[`my_job;`.qpipe.job.my_job.my_tunable];
```

and `config_change` in that job's `.qetl.job.stream.define` `outputs`. Nothing
else --- the table already exists, the runner already polls anything declared,
and `tests/q/test_config_audit.q` will fail if the name resolves to nothing or
the publish is not declared.
