# How the pipeline framework thinks

`src/etl/` has a shape, and the shape came from a small number of positions held
consistently. This page states them, because the code says what each piece does,
but not *why* the whole is arranged this way. Someone changing `src/etl/` needs
the why, or the next change will be locally reasonable and globally wrong.

Where a principle is enforced, the enforcement is named. A principle nothing
enforces is an intention, and this page tries not to contain any.

--------------------------------------------------------------------------------

## 1. A claim is true, or absent

This is the one every other position is downstream of.

The coverage ledger says "this window of this dataset is published at this
source release". Something reads that and decides not to re-fetch. So a coverage
row that is *wrong* does not cause an error --- it causes a gap that nobody ever
looks for again. A coverage row that is *missing* causes work to be redone,
which is merely wasteful.

Those two failures are not symmetrical, and almost every ordering decision in
the framework falls out of preferring the second:

- **Publish, then record coverage, then checkpoint.**
  `.qetl.job.bounded.runtime.finish_window` sequences all three, and the order
  is the requirement, not an implementation detail. Interrupt it anywhere and
  the result is an under-claim.
- **A failed data-quality check takes the same path as a failed fetch.** The
  window is not published, no coverage is staged, the run continues, and the
  next run plans that window again because coverage never claimed it. That is
  what makes a check safe to add to a worker that already exists: the worst case
  is work redone.
- **A window that published nothing is still recorded** (`rows_published=0`). An
  empty window is positive evidence that the range was examined and held
  nothing. Without the row, a reader cannot tell that from a range never
  attempted.
- **`run_id` is the null guid outside a run**, rather than an invented identity.
  Absent attribution is visibly absent; wrong attribution reads as correct.

The same instinct governs reporting outside the ledger. `uqs status`
distinguishes three heartbeat states --- a value, `-` (the collector is up and
has no row for this process), and `not collected` (nothing is collecting at all) ---
because rendering the last two identically would turn a monitoring gap into an
all-clear.

## 2. State the weakest true guarantee

The framework could have promised "exactly-once processing". It promises the
opposite, in as many words: **do not assume exactly-once** --- it establishes
retry-safe publication and coverage skipping, which is a weaker and more honest
guarantee.

That sentence is doing real work. A caller who believes in exactly-once writes
code with no defence against a duplicate. A caller told "retries are safe, and
covered ranges are skipped" writes code that tolerates one. The second caller is
correct on a system that can actually be built; the first is correct only on a
system nobody has.

Consequently the framework advertises what it enforces and stays quiet about
what it merely usually does.

The same rule decides where a weaker fact goes. A streaming job records when it
was up and subscribed ([`.qetl.uptime`](../../src/etl/core/uptime.q)), so
`uqs job gaps` can name the holes in its output. That is weaker than coverage: a
job can be subscribed and publish nothing. So it has a table of its own and
never enters the coverage ledger, whose rows a backfill trusts enough to skip a
window. A weak claim filed beside a strong one would borrow its strength. Each
uptime session also ends at its last beat rather than at the moment the job
stopped: it under-claims by up to one beat, never over-claims.

## 3. Nothing exists that does nothing.

A capability that is defined, tested, and reached from no live path is worse
than a missing one, because it reads as protection while asserting nothing.

This tree has produced the failure repeatedly and the examples are kept rather
than tidied away: `dqchecks.q` (`.qf.mkt`) carried nine data-quality check
functions that nothing called, which meant the coverage ledger could record a
window as complete that had failed its own checks. `docs/man.q` was generated
for months and never loaded by anything. `.qetl.cfg.set_layers` implemented
three documented configuration layers with no production caller.

So: **a check that is not on the publish path is decoration**, and a capability
that works only under the test runner is not a capability. When something is
added here, the question asked first is which live path reaches it.

The corollary is restraint. `.qetl.io` defines `write` and nothing else --- no
`read`, no `exists` --- because nothing in this framework reads a target back
through an abstraction. Those go in when something calls them.

## 4. Derive; do not restate.

Anything written down twice will disagree eventually, and the disagreement is
silent. So the second copy is generated, or checked, or both:

  | Derived thing                      | From                              | Held by                                |
  | ---                                | ---                               | ---                                    |
  | `src/etl/generated/pipeline_dag.q` | `NON_JOB_PIPELINES`               | `derive.py operational-docs --check`   |
  | `docs/man.q`                       | the qDoc blocks in `src/`         | read when it loads; nothing to check   |
  | `docs/reference/processes.md`      | the pipeline registry             | `derive.py operational-docs --check`   |
  | `docs/reference/environment.md`    | the code that reads each variable | `check.py env-reference`               |
  | the contract surface               | the loaded q tree                 | `derive.py contract-surface --check`   |

Where a thing genuinely must be declared by hand, the declaration is verified
against the code it describes: `verify_pipeline_edges` reads each pipeline's
`.sub.subscribe` and `.u.upd` calls back out of its own q script and fails if
they disagree with the registry. A hand-drawn diagram goes stale silently; that
one cannot.

Prose cannot be generated, so it is checked instead --- the split settled:
generate what is mechanical, check what is not. `check.py doc-references` reads
every living document and confirms that each `.q*` function it names exists, and
that any call it shows passes no more arguments than the function takes. The
gate's first run found two references left behind by renames: a design note
citing `.qf.mkt.require_sorted_tape` (the function is `require_tape`) and an
agent citing `.qetl.coerce.coerce` (it is `coerce_column`). Neither was caught
by anything else, because a name that appears in no generated artifact has
nothing to disagree with.

The same reflex applies to borrowed values. The orchestrator extends
`monitor1`'s subscription list by *parsing the vendored list and appending to
it*, rather than pinning a copy made on the day it was written.

## 5. Refuse at the boundary

A component handed something malformed should stop, naming what is wrong, before
the first read that would depend on it:

- `.qetl.coverage.require_schema` refuses a ledger built to a different shape,
  because every read here would otherwise aggregate across whatever the
  unexpected column distinguishes, and a range covered for one value of it would
  report as covered for all.
- `.qetl.job.bounded.advanced_to` refuses a cursor that would stand still or
  move backwards, because a run's progress cursor is what tells a stuck run from
  a finished one. (It used to be `plan`'s lower bound as well, which made a
  restatement behind the cursor unreachable; coverage decides what to plan now,
  and the cursor tracks progress within a run.)
- `.qetl.job.bounded.define` refuses two workers declaring the same dataset
  *and* partition, because their coverage rows would then be indistinguishable,
  and refuses a worker that supplies its own `ns`, because the namespace is
  derived from the worker's name --- `.qpipe.job.<worker name>`.
- `.qetl.coverage.require_interval` refuses a zero-width or reversed window,
  because recording one claims completeness for no data.

Each refusal names a specific failure it prevents. A guard whose comment cannot
name one is usually guarding nothing.

### Bounded windows are `[start, end)`, everywhere (#2055)

One contract for every bounded request: `ts >= start` and `ts < end`. Adjacent
requests `[a, b)` and `[b, c)` then compose without a gap and without the row at
`b` twice, and `tests/q/test_half_open_windows.q` holds that for every shipped
HDB source, the local reader, the bounded worker and the preview window, at
millisecond, microsecond and nanosecond alignment with several events sharing
the boundary instant.

- An exclusive end is never written as "end minus one tick". That spelling is
  right at one timestamp precision and wrong at the others, and leaves every
  caller to repeat it. Where a *date* is wanted from an exclusive end (partition
  pruning, which is inclusive on dates and followed by a timestamp filter), the
  comparison is with midnight, not with the previous microsecond.
- A provider's own semantics stay inside its adapter. TorQ's `getdata` reads
  `time within (starttime; endtime)`, closed at both ends, so the browser's
  `.uqf.browse` sends every `time` condition as a column filter too: the window
  only narrows what is read, and the operators decide the boundary.
- A cursor is one of two things, and says which. A *continuous* cursor is the
  last event observed (a fetch takes rows strictly after it). A *bounded*
  checkpoint is the exclusive end of the last completed window (a resume starts
  at it).
- What is deliberately not half-open: rolling analytics that are right-closed
  (`(as_of - reach, as_of]`), as-of lookups, and containment tests on claims.

The inverse --- silent healing --- is treated as a bug even in test scaffolding.
`.qt.support.reset_coverage_ledger` carries a comment about a version that
returned an empty *symbol vector* instead of an empty table, which every suite
then healed on first use, hiding the fault until something called `meta`
directly.

## 6. Required for choices, ambient for facts

`source_version` is a required parameter of `.qetl.coverage.stage_completion`,
not an optional filter, on the grounds that an optional filter is one a caller
forgets --- and forgetting this one merges coverage across releases.

`run_id` looks like the same case and is not. `source_version` is a *choice* the
caller makes, and the wrong choice is silent corruption. `run_id` is a *fact
about the executing process*, like `recorded_at`'s `.z.p`, with exactly one
correct value at any instant. Threading it through five signatures would create
the opportunity to pass a wrong one --- a failure mode that otherwise does not
exist.

So the test is not "is this important" but **"can the caller be wrong about
it?"** If yes, demand it. If no, read it.

## 7. History accumulates

The coverage ledger is append-only. A restatement does not edit the row it
replaces --- it stamps `superseded_at`, and every read takes an as-of instant
(see [`.qetl.coverage.supersede`](../../src/etl/core/materialisation.q)). A
claim is therefore *true until superseded* rather than *true or gone*, and "what
did we believe on Tuesday" stays answerable.

Current rows carry a far-future sentinel (`0Wp`) rather than a null, so an as-of
comparison needs no special case. `.qetl.run` uses the same device for a run
that has not ended.

There are exactly two mutations of a shared record in the ETL tree, each argued
for in place:

- `.qetl.run.finish` updates the row `begin` wrote. A run's outcome is not known
  when it starts, and appending a second row would make "how many runs were
  there" ambiguous.
- `.qetl.uptime.beat` moves a session's `last_seen`. A session is one interval,
  and a row per beat would turn "when was the job up" into an aggregation over a
  table that grows every minute.

**Nothing is deleted unless a declaration says so.** The ledgers, the uptime
record and the HDB's partitions grow for as long as the stack runs, and no
default prunes them: there is no default horizon, and the tree ships no
retention. A dataset is pruned only when a
[`.qetl.retention.define`](../../src/etl/core/retention.q) call names it, with
an explicit horizon. Three kinds exist: old HDB date partitions, withdrawn
`etl_coverage` rows and ended `etl_runs` rows, and uptime sessions.

The rule that makes it safe to add is the coverage ledger's own:

- **Dry run is the default.** `run` removes only with `apply`; without it, it
  returns the table an applied run would act on, and nothing else changes.
- **Coverage is never left claiming what is gone.** A run that would remove data
  an `etl_coverage` claim still covers is refused, whole, before it removes
  anything - unless it is also told to `supersede`, which withdraws those claims
  first. Supersede first, remove second: an interruption leaves unclaimed data
  (a redundant refill), never a claim over nothing (a window a backfill skips
  for good).
- **It records what it removed.** `etl_retention` is append-only, written after
  each removal, and no declaration can prune it.
- **HDB partitions are removed through the writer's staging**
  (`.qetl.io.retire`), so a kill mid-removal is put right by the same recovery
  that puts right a killed write.

Pruning uptime sessions makes `uqs job gaps` report the pruned span as a gap, as
it would for a job that was never up; ask it only within the horizon. Removing
other things (a source's files, a table) remains an operator's act, and nothing
in the framework assumes old rows are gone.

**Schema change has two paths.** A column or table *added* to the schema reaches
older partitions through `uqs data check --apply`
([`stack/hdb_shape.py`](../../python/uqs/src/uqs/stack/hdb_shape.py)). A column
whose *type* changes, or that is *renamed*, needs an explicit offline migration:
`uqs data migrate` rebuilds one date/table from named renames and lossless
casts, validates its staged rows against the current declaration, then exchanges
the table directories atomically. It retains the old directory as a rollback
copy. An unmapped source column or a cast that loses values is refused before
the exchange. The migration holds the HDB writer's lock, taken through q
([`scripts/hdb/lock.q`](../../scripts/hdb/lock.q)) in the migration's own name,
so a migration killed mid-way leaves a lock the next backfill breaks. The stack
must still be stopped, because its HDB processes map the table being replaced;
its end of day waits for the migration's hold (#3076). Segmented HDBs still
require an operator migration outside this command.

## 8. Authority is split, and written down

The split of who owns what is explicit. q and TorQ own process startup, source
reads, query failures, checkpoints, run and window counts, and coverage events.
Airflow owns task ordering, scheduling, retries, timeouts, concurrency and alert
routing. The two exchange **structured status** --- neither infers the other's
facts from its log text.

This is why there is no scheduler here, and why adding one would be a regression
rather than a feature: it would create a second authority for ordering and
retries, and the two would disagree.

The same rule governs the vendored trees. `lib/torq` and
`lib/torq-finance-starter-pack` are never edited; they are extended through
overlays, overrides, and command-line configuration that the framework applies
*after* every vendored layer. An edit would work until the next upgrade and then
be silently lost.

## 9. Declarations live apart, arrive together

`src/etl/core/` defines the contract. `sources/` and `workers/` declare against
it. The core never depends on a declaration --- `check.py etl-layering` enforces
that in CI --- so the framework can be reasoned about without knowing what is
declared on top of it.

But a declaration *registers itself as it loads*, which is why `src/etl/init.q`
loads declarations last. There is deliberately no way to have a declaration
without its implementation, or a registry entry describing something that is not
there.

## 10. Two frameworks, one adapter

There are two kinds of ETL process here, and they are deliberately *two*
frameworks of the same shape rather than one framework with a flag:

  |             | bounded (batch)                                                           | streaming                                                                                       |
  | ---         | ---                                                                       | ---                                                                                             |
  | framework   | `.qetl.job.bounded` — `core/bounded_worker.q`                             | `.qetl.job.stream` — `core/stream_job.q`                                                        |
  | an instance | `.qpipe.job.<worker>`, `workers/`                                         | `.qpipe.job.<job>`, `streaming/`                                                                |
  | declaration | `.qetl.job.bounded.define[name; source dataset width transform …]`        | `.qetl.job.stream.define[name; procname subscribe_to publishes on_batch on_timer …]`            |
  | runner      | `scripts/processes/torq_backfill.q`                                       | `scripts/processes/torq_stream.q`                                                               |
  | lifecycle   | init → plan → fetch → transform → publish → cover → **done**              | wire `publish` → subscribe → `on_batch` per tick, `on_timer` per period → **forever**           |

A bounded worker covers a stated range and finishes, so it can carry a contract
(`.qetl.job.bounded.state.require_contract`) and a coverage claim. A streaming
job never finishes, so it carries neither (§2: state the weakest guarantee that
is true --- for a tailer that is freshness, not completion). Forcing the two
under one abstraction would give every instance a lifecycle half of which is
null. The instance namespace is derived from the name in both (`.qpipe.job.x`,
`.qpipe.job.x`), and an instance file is its own logic plus one declaration: on
the bounded side `define` stamps the inherited lifecycle methods into the
namespace (#227), on the streaming side the declaration carries the callbacks
and the runner wires only `publish`.

**Nothing under `src/etl/` knows TorQ exists**. That is what lets a worker or
job load in a plain q process and be tested with a recorder in place of a
tickerplant. The one namespace allowed to know TorQ is `.qtorq`
(`scripts/processes/torq_pipeline.q`), the adapter: find the tickerplant, open
the access-listed handle, reshape rows for `.u.upd`, trap a timer so it is not
silently deactivated. It is called by the runners and by nothing in `src/`. The
arrow points one way --- `src/` never reaches into `scripts/` --- and the day it
pointed the other way the symptom was a try-with-fallback around
`.qtorq.status_dir` in `backfill_state.q`, guarding against a namespace that
might not be loaded (#229). A dependency you have to guard against being absent
is a dependency pointing the wrong way.

What both halves share and the outside world reads --- the status file the
Airflow sensor and the frontend poll --- lives in `core/status.q`
(`.qetl.status`), not in the adapter, because it is not TorQ plumbing: it is a
cross-repository contract, and its header names its readers.

*Enforced by* `scripts/gates/check.py etl-layering`, three times: `core/` may
not reference a declaring namespace (§9), nothing under `src/etl/` may reference
`.qtorq`, and each TorQ facility `src/` reads has one owner file. Logging
(`.lg`) is read only in `core/log.q`, connected services (`.servers`) only in
`core/worker_runtime.q`, and the process name (`.proc`) only in `core/run.q`'s
`.qetl.run.proc_name`. Every other file goes through those, so where the ETL
asks TorQ, and what it does when TorQ is absent, is decided once per facility
(#619).

## 11. A unit has one owner of its end

`--once` (#2798) runs one unit of a job and leaves: one poll, one timer cycle,
one input batch, one planned window, or one reaction under its parent. What a
unit is depends on the job's kind, and *who ends the process* does not: it is
always the framework's runner for that kind (`.qetl.job.stream.once`,
`.qetl.job.bounded.once`), and never the job. A job that wrote its own one-shot
loop would be one more place for the contract to drift, so
`python/uqs/tests/test_once_contract.py` refuses a job file that reads the flag,
and a scaffolded job gets the runner by declaring what it always did.

Two things the unit never does, because both would be a claim that is not true:
it does not make up output to have something to show, and it does not flush an
event-time job's pending state to finish early. A unit that found nothing is
`no_work`, a different exit code from a unit that ran, so a scheduler is not
told that nothing happening is the same as something happening.
