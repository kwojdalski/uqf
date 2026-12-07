# Scaffolding

`uqs job new` writes the skeleton of a process: its q files, its table and a
failing test. Seven shapes, one page each. Every command below was run against
this tree, and the output shown is what it printed.

## Which shape

The question that picks it is **where the rows come from**, not what you do with
them:

  |                                                | rows come from         | shape          | guide                          |
  | ---                                            | ---                    | ---            | ---                            |
  | nothing — you make them                        | a timer                | **feed**       | [feed.md](feed.md)             |
  | one or more plant tables                       | a subscription         | **etl**        | [etl.md](etl.md)               |
  | several tables that mean the same thing        | a subscription each    | **normalizer** | [normalizer.md](normalizer.md) |
  | an event, judged by a table some time after it | events and a reference | **horizon**    | [horizon.md](horizon.md)       |
  | outside the stack, for a past window           | a query you write      | **backfill**   | [backfill.md](backfill.md)     |
  | a window a backfill just published             | its publication        | **reaction**   | [reaction.md](reaction.md)     |
  | outside q: a broker, a vendor's stream         | a Python publisher     | **external**   | [external.md](external.md)     |

The first four are **streaming**: long-running processes that subscribe, compute
and republish forever. The fifth is **bounded**: it takes a window from the
environment, fills it, records coverage and exits. Picking the wrong one is the
only structural mistake here that is expensive to undo, which is why the
question is asked here, before anything is written.
[new-pipeline.md](../guides/new-pipeline.md) takes the two shells apart once you
have chosen.

`--kind` names five of them --- `streaming` (the default), `normalizer`,
`horizon`, `backfill`, `connector` (the **external** row). There is no
`--kind feed`: a streaming job that subscribes to nothing *is* a feed, and the
scaffold derives that rather than asking twice. A reaction is
`--triggered-by DATASET`, and is the one shape with no process of its own: it
runs inside the process that publishes `DATASET`.

For a backfill taken all the way from scaffold to a filled database, see the
worked example [from one kdb+ database to another](hdb-transfer.md). One script
builds a source HDB, runs the scaffolded job into a second HDB and checks the
result.

## What every shape has in common

Every shape with a process writes these changes, and the reason each exists is
the same across shapes. A reaction writes only the job itself and its test: it
has no table and no process.

```
create src/etl/<streaming|sources+workers>/<name>.q   the job itself
append to src/etl/plant_tables.q              its table
append to tests/q/test_stack_tables.q                 that table's name
append to scripts/processes/uqs_catalog.q             a SCAFFOLDED description
create tests/q/test_<name>.q                          a test that FAILS
append to docs/services/README.md                     a SCAFFOLDED Showcase card
append to docs/architecture/stack.md                  a SCAFFOLDED comment naming the process
```

A backfill also gets `scripts/examples/<name>_example.q`, which runs the worker
once on its fixture into a throwaway HDB under `build/` - no stack - and exits 1
unless it published a row. Run it straight after scaffolding:
`q scripts/examples/<name>_example.q`.

Then it regenerates the process table and the other derived files a new job
makes stale --- you do not run those, unless it says it could not.

**It writes the shape, never the logic.** The generated handler throws and the
generated test fails, on purpose. A scaffold that left something green behind
would make "generated" and "implemented" look the same from outside, which is
how you get a process that is `up`, heartbeating, and publishing nothing.

**These stay yours**, and each is gated so you cannot forget:

  |                                           | what fails until you do it                          |
  | ---                                       | ---                                                 |
  | the handler body                          | `test_<name>_is_implemented`                        |
  | the test                                  | the same one — delete it when you write a real test |
  | the catalog description                   | `test_no_scaffold_left.py`                          |
  | the Showcase card and the stack-page line | `test_no_scaffold_left.py`                          |

A streaming job also lands in **no profile**, so `uqs start --profile` cannot
reach it. The scaffold says so; `test_profiles.py` fails until it is in one or
in `UNPROFILED` (`model/unprofiled.py`) with a reason. Backfills are exempt ---
see [backfill.md](backfill.md).

## Table columns

`--schema` spells a new table as `name:type` pairs, and each is written into
`plant_tables.q` as the q column it stands for:

```
--schema "sym:symbol, venue:g#symbol, px:float, bid_prices:list"
```

`sym` is grouped (`` `g#`symbol$() ``) without asking; any other column is
grouped with `g#` before its type, and `list` is a general column, the
vector-valued kind `fx_orderbook` uses. The types are `timestamp`, `symbol`,
`float`, `long`, `int`, `short`, `boolean`, `char`, `date`, `time`, `timespan`
and `list`, and `time` is added first when you leave it out. What each means is
decided in one place, `python/uqs/src/uqs/scaffold/columns.py`.

When the new table is shaped like one the plant already has, copy it instead:

```bash
uqs job new spread2 --subscribe-to quote --outputs spread2 --schema-from fx_orderbook
```

`--schema-from TABLE` takes that table's shape exactly, from `plant_tables.q` or
the vendored `database.q`: its columns with their attributes, its nested element
types and its sort rule. It is refused alongside `--schema`.

## Before you run it

`--dry-run` prints the plan and writes nothing:

```bash
uqs job new <name> ... --dry-run
```

One dry run for each of three common shapes:

```bash
# a streaming job: reads quote, publishes a table of its own
uqs job new spread_stats --subscribe-to quote \
    --outputs spread_stats --schema "sym:symbol, spread_pips:float" --dry-run

# a feed: subscribes to nothing, publishes on a timer
uqs job new rates_feed --outputs rates \
    --schema "sym:symbol, mid:float" --dry-run

# a bounded worker, with its source and transform, one day per window
uqs job new eod_rates --kind backfill --outputs eod_rates \
    --schema "sym:symbol, mid:float" --width 1D --dry-run
```

Each lists every file it would create or append to. The generated tests fail
until you fill the scaffold in; [Adding a data
pipeline](../guides/new-pipeline.md) walks one through end to end.

To take a scaffold back out - a typo in the name, a wrong shape - run
`uqs job remove <name>`. It works out every file and line the scaffold wrote
from the tree, deletes only files the scaffold wrote, keeps any table or source
another job still uses, and refuses a job or file that has been written unless
`--override even-if-edited --reason TEXT`. Written means a stub no longer
throws, or no SCAFFOLDED marker is left but the one-line description and the
note - those two stay until you describe the job, so they do not keep it a
scaffold. A test counts as written once it is no longer the generated stub,
whatever header it kept. A source counts as used only where something reads it
as a source (a worker's `source`, a `.qetl.source` call), not where a symbol
happens to spell its name. A table is the other way round on purpose
(MODSCAF3-4): any backtick symbol naming it in `src/`, `scripts/` or `tests/`
keeps it, because a handler's `` t=`market_data `` or a transform's input
dictionary uses a table that no declaration lists. A config key that spells a
table's name keeps that table too: remove it by hand. `uqs job list` calls a job
`scaffolded` by the same marker-and-stub rule, with one exception (MODSCAF3-6):
a `--transform` job, which carries no marker, lists as `written` although
`job remove` still recognizes its untouched text and removes it. When the job
file is already gone, a name another job or process still answers to, or one a
bundle installed, is refused rather than read as leftovers. It also lists, with
line numbers, every other line that still names the job - an example script,
another suite's test, a docs page that names it as code (a `code span`, a file,
`.qpipe.job.<name>`) - and leaves those alone; `--strict` refuses to remove
anything while any remain.

## After you run it

The order that gives the shortest feedback loop, from [the new-job
skill](../../.claude/skills/new-job/SKILL.md):

1. the handler body
2. the test, replacing the stub entirely
3. the docstrings --- `docs/man.q` reads them when it loads

Then `q tests/run_tests.q -files test_<name>.q`, and
`uv run python scripts/gates/stack_smoke.py` against a real stack, which is the
only thing that proves the wiring.
