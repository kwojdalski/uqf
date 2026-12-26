# Sidecar bundles

A **bundle** is a versioned folder of jobs kept apart from the tree's own, plus
the plant tables, catalog entries and process overrides they need. It can live
outside this repository or under `sidecars/` in it. The same installer puts it
into an instance (`uqs job install`) or a release (`uqs deploy build --bundle`).
A deployment starts only the jobs you name. Bundles are installed as copies, so
a release runs on a clean server with no workstation or Git checkout behind it.

## Layout

```
piggybank/
  bundle.json              {"name": "piggybank", "version": "1.4.0"}
  *.q                      sources, workers, streaming jobs and reactions
  test_*.q                 its tests: run by `test_bundle_suites.py`
  tables.q                 optional: plant tables, nested[...] contracts,
                           sorting[...] rules, row_ids[...] and condition[...]
  catalog.q                optional: .qcat.describe (or .qcat.hidden, for a raw
                           table) entries for those tables,
                           and .qcat.unbounded reasons
  process_overrides.csv    optional: procname,field,value for its own processes
  *_feed.py                optional: a connector - the publisher outside the
                           plant that feeds one of its tables (FEED = ...)
  *_streamer.py            optional: the process a *_feed.py starts
  test_*.py                its Python tests: run by `test_bundle_suites.py`
```

Each `.q` file is placed by what it declares, as `uqs job install` does for any
folder. `test_*.q`, `test_*.py` and every other non-`.q` file (`.env`, logs,
data) stay out of the tree, except the bundle's connectors (below). A job's own
file may also hold the transforms it uses and, for a Kafka decoder, its topics
(`sidecars/kafka_example`, [Kafka](../services/kafka.md)).

`tables.q` takes one `name:([]...)`, `nested[...]`, `sorting[...]` ([sort
rules](attach-existing-torq.md#sort-rules)), `row_ids[...]` or `condition[...]`
(after its table's `sorting[...]`) line per entry. `catalog.q` must describe
every table it defines, or hide it with `` .qcat.hidden[`table]:"reason" `` when
it is the raw input to a fold. A bundle cannot add rows to `querypolicy.csv`, so
a table of its own that the browser may read without a policy needs a
`` .qcat.unbounded[`table]:"reason" `` line in `catalog.q`. If an operator adds
a row for a bundle's table by hand, and it has no role and allows `raw`, it also
publishes the table to [outside
subscribers](real-time-subscribers.md#which-tables-are-open). An indented
`catalog.q` line continues the entry above it, so it may hold only that entry's
quoted text (`    "a description";`).

A `row_ids[...]` column is numbered at end of day, after TorQ's sort. The
pointer column of a `condition[...]` is written only when that sort is the
table's `sorting[...]`: `sort.csv` needs the table's own rows
(`tabname,att,column,sort`), one per `sorting[...]` column, in its order.
Without them TorQ sorts the table by the `default` rows, so the end-of-day job
numbers the rows, leaves the pointer columns null and logs a line naming the
table.

A bundle's `tables.q` is first read as text, line by line: the line forms above
are the whole grammar, one statement per line (in `catalog.q` too), and anything
else is refused. Only text that passes is run: q loads `plant_tables.q` with the
bundle's block in a temporary copy, so a `tables.q` q cannot load is refused
before anything is written, `--dry-run` included. The install then has q
evaluate `src/etl/plant_tables.q` again and rewrite
`src/etl/generated/plant_schema.json`, the schema metadata every uqs command
reads, so installing a bundle (and building a release with `--bundle`) needs a q
interpreter (`$QCMD`). If the rewrite fails, the bundle stays installed and
every schema read reports the metadata as stale and names the command that
rewrites it.

### Connectors

A bundle can carry the process outside the plant that feeds its raw table, as
`sidecars/databento` and `sidecars/flink` do: a `NAME_feed.py` declaring
`FEED = ExternalFeed(...)` - its start options and the tables it `produces` -
and the `NAME_streamer.py` it starts beside itself. Every top-level `*.py` but
`test_*.py` is copied, at install, into `src/etl/connectors/<bundle>/` and
listed under `"connectors"` in the bundle's ledger entry;
`uqs connector start|stop|restart|status|logs NAME` then knows the connector,
with its options, and the dependency warnings know what it feeds.

- **Installed, never loaded in place.** Only the copies listed in the ledger are
  imported, so a connector and the job, table and schema it feeds are one
  version: editing the bundle's `*_feed.py` changes nothing until the bundle is
  installed again.
- **Checked at install.** A feed's name must not be one `uqs` or another bundle
  already has, and every table it `produces` must be one the bundle's `tables.q`
  defines.
- **Imports.** A connector may import `uqs` and the standard library at module
  level and nothing else (it is imported on every `uqs` command); anything else
  (`databento`, `pyflink`) goes inside the process it starts. A connector that
  raises on import is reported by name and the others still work.

`uqs job new NAME --kind connector --bundle FOLDER` writes `NAME_feed.py`,
`NAME_streamer.py` and their test into the bundle, and nothing into `uqs`.

## Which q a job runs on

The tree runs on kdb+ 4.0, KDB-X 5 and PeachQ. A job that needs something only
some of them have (an ODBC source, a KDB-X module, a primitive PeachQ lacks)
names the ones it runs on in its declaration's `q` key. Every streaming kind and
`.qetl.job.bounded.define` take it:

```q
.qetl.job.stream.define[`piggy_spread;`procname`subscribe_to`outputs`on_batch`q!(
    `piggy_spread1; enlist `quote; enlist `piggy_tape; {[t;x] ...}; "kdbx>=4.1 peachq")];
```

  | Term        | Runs on                               |
  | ----------- | ------------------------------------- |
  | `kdbx`      | any kdb+ or KDB-X                     |
  | `kdbx>=4.1` | that `.z.K` or later                  |
  | `kdbx=4`    | that version prefix: `4` is every 4.x |
  | `peachq`    | PeachQ                                |

Leave the key out and the job runs on every q. q refuses a malformed value when
the file loads. The q a job does not name is refused here:

- **`uqs start`**: starting the job's process when `$QCMD` is a q it does not
  name. `--skip-q-version-check --reason R` starts it anyway.
- **`uqs deploy push --jobs`**: the release records each bundle job's `q`, and
  preflight refuses a job the server's q does not support. A bundled q counts as
  PeachQ. `--override accept-job-q --reason R` deploys it anyway, and the report
  records the override.

## Scaffold a bundle job

`uqs job new` takes `--bundle FOLDER` for every kind of job. Into
`sidecars/mockups`, a new backfill, and a job reacting to the bundle's own
`mock_trades`:

```bash
uqs job new mock_fixings --kind backfill --outputs mock_fixings \
    --schema "sym:symbol, px:float" --bundle sidecars/mockups --dry-run
uqs job new mock_rollup --triggered-by mock_trades --bundle sidecars/mockups
```

- **What it writes.** The job's `.q` files and its test go into the folder, its
  table into `tables.q` and its catalog entry into `catalog.q`. A folder that is
  not a bundle yet gets a `bundle.json` named after it, at version `0.1.0`.
- **What it does not write.** Nothing in the tree: no `run_tests.q` entry, no
  table in `test_stack_tables.q`, no service docs, profile or example script.
  The dry run names each one.
- **What it checks against.** The tree with the bundle already installed, so a
  bundle job can react to, or subscribe to, another job in the same bundle.
- `--profile` and `--unprofiled` are refused: a bundle's processes join a stack
  through a runtime and `uqs deploy push --jobs`.

## Test a bundle

```bash
uv run python scripts/dev/bundle_suite.py --load            # every bundle loads: seconds, no test runs
uv run pytest tests/qrun/test_bundle_suites.py -m release   # every bundle under sidecars/ (-k NAME: one)
uv run python scripts/dev/bundle_suite.py ../piggybank
```

`--load` installs each bundle alone into a copy of the checkout and loads the
tree there in one q process, the bundle's declarations among the tree's. A
transform example or declaration is checked when it is defined, so a plant table
that gained a column a bundle's example lacks fails here, naming the bundle and
q's message. The `bundle-load` hook runs it on a change to `src/etl/`, to a
bundle under `sidecars/` or to the installer, and CI's hooks job runs it on
PeachQ for every pull request.

Each bundle is installed into a temporary copy of the checkout, its `test_*.py`
run with pytest against the installed connectors, its `test_*.q` files are added
to the suite, and the whole q suite runs there. The checkout is never written
to.

## Install into an instance

An install writes tracked files, so it is refused in a development checkout: a
git checkout of this repository, or any worktree of one. Test a bundle with
`bundle_suite.py` (above) and ship one with `uqs deploy build --bundle`. To run
one, use a separate clone and mark it as an instance with an untracked
`.uqf-instance` file. A worktree is refused even with the marker. `--dry-run`
works anywhere.

```bash
git clone https://github.com/kwojdalski/uqf ~/uqf-instances/demo
cd ~/uqf-instances/demo && touch .uqf-instance
uqs job install ~/src/piggybank --dry-run   # the plan
uqs job install ~/src/piggybank --yes
```

The q additions go between `/ BEGIN bundle <name>` and `/ END bundle <name>` in
`plant_tables.q` and `uqs_catalog.q`. A bundle's `process_overrides.csv` rows go
into the ignored `python/uqs/bundle_overrides.csv`; host settings stay in
`python/uqs/process_overrides.csv` and take precedence when the stack starts.
`src/etl/installed_bundles.json` records what each bundle installed: its job
`files`, `tables`, `overrides` and `connectors`. The commit hook refuses staging
any of them. Reinstalling is idempotent, and an upgrade replaces only the
bundle's own files. It never replaces or deletes one that has been edited since -
a job file, one the new version no longer ships, or a connector copy: the ledger
holds each file's sha256 as installed, and a file whose text differs is refused
(`edited since install: <path>`). Carry the edit into the bundle's folder, or
replace it deliberately with `--override bundle-edited-files --reason TEXT`. A
conflict with the tree or another bundle is refused before anything is written.
That includes a source or transform the tree already registers (q would silently
keep one of the two) and a table named like one of the TorQ starter pack's own
(`quote`, `trade`). A file identical to one the tree already has stays the
tree's: it is left in place and not recorded, so a later version that drops it
never removes it. An upgrade may rename its own job files. Installs into one
tree take turns on its write lock (`.uqs-job.lock`, the one `uqs job new`
takes), so two at once cannot lose each other's ledger entry.

An install stopped part-way leaves its ledger entry marked `pending`: some job
files may already be the new version's while the entry still names the old one.
Until the install is run again, `uqs deploy build` and `uqs runtime prepare`
(unless it reinstalls that bundle itself) refuse the tree, so it is never
shipped as the old version. Commands that read the stack's process list, such as
`uqs start` and `uqs stop`, warn and go on, so the stack can still be stopped.
Rerun `uqs job install <folder>`, or `uqs runtime prepare` for a runtime's
bundle, to finish the install.

## Bundles a runtime declares

A runtime decides which stack exists, so it also decides which bundles are in
it. Declare them in `runtime_bundles.json` at the repository root (gitignored),
or in a file `UQS_RUNTIME_BUNDLES` names, with folders relative to the file:

```json
{"uqf": ["../piggybank"], "crypto": ["../piggybank", "../marketwarehouse"]}
```

```bash
uqs --runtime crypto runtime prepare --dry-run   # the composition, nothing written
uqs --runtime crypto runtime prepare             # install it
```

A runtime has its declared bundles' jobs, the processes they depend on and their
tables, and no other bundle's. So a profile cannot start a bundle job its
runtime does not declare. A bundle a runtime stops declaring leaves that
runtime's stack, but stays installed. `uqs job install <bundle>` adds a bundle
to the runtime it runs under. `prepare` starts nothing.

`uqs --runtime crypto deploy build` resolves the same composition. `--bundle`
adds folders to the declared ones, never replaces them. The manifest records the
`runtime`, and each bundle's `source` (`runtime` or `explicit`); `push` runs the
release under that runtime. `uqs deploy build --dry-run` prints the composition
without building.

A checkout you ran `prepare` in is not a build tree. `prepare` installs a bundle
by writing `/ BEGIN bundle <name>` blocks into tracked files (`plant_tables.q`,
`uqs_catalog.q`). The build copies the working tree, so it refuses any block
from outside the release's own composition, naming the file, even with
`--override allow-dirty`. The `bundle-blocks` pre-commit hook refuses to commit
one at all. Build from a clean checkout, or restore the files it names from git
(`git restore <file>`) first: there is no command that uninstalls a bundle.

## Build and deploy

```bash
uqs deploy build --bundle ../piggybank
uqs deploy push dist/uqf-<release>.tar.gz --ssh uqf-server --dest /opt/uqf \
  --torq-home /opt/torq --torq-app-home /opt/torq-finance-starter-pack \
  --profile essential --jobs pb_quotes --live --dry-run
```

- **`--jobs`** names streaming jobs from the artifact's bundles. Each starts
  beside the profile with the processes it depends on, and `--dry-run` prints
  the resolved list. Without `--jobs`, no sidecar job starts.

- **Workers are installed, never run.** Naming one in `--jobs` is refused. A
  backfill is a separate, deliberate step:

  ```bash
  ssh uqf-server 'cd /opt/uqf/current && source ./deploy.env && \
    .venv/bin/uqs job backfill pb_backfill --source-version v1 --from 2026-09-01 --to 2026-09-02'
  ```

- **Verification** checks that the added processes answer as themselves and that
  `stp1` carries the bundle tables. Failure blocks activation, and rollback
  restores the previous release's processes.

## Credentials and ODBC

Credentials never enter an artifact. On the server, put them in
`<dest>/shared/config/`:

- `scripts/torqconfig/sources.csv`: what each source connects to, naming the
  variable that holds any secret (`uqs config sources`);
- `secrets.env`: the `NAME=VALUE` lines for those variables. `deploy.env` reads
  it as data and runs nothing in it: blank lines and `#` comments are skipped,
  and an `export ` prefix is taken off. Put a value, without backslashes added
  for a shell, in single quotes unless it is plain letters, digits and
  `_./:=+@%,-`. Older releases sourced this file, or read it without the shell's
  quoting, so a deployment refuses, by line and variable, a value those two
  readings give differently: an unquoted `$`, backslash, space or quote, or a
  `\$` in double quotes. It refuses before it stops anything, and an installed
  release keeps the reader it came with: a line edited after a push is read as
  it stands, with a warning. A value that holds a single quote goes in double
  quotes, and can then hold no double quote, `$`, backtick or backslash: no
  spelling of one that does reads the same to every release, so choose another
  password. A deployment also refuses the file if others can read it. A bundle's
  connector presents the tickerplant credential every connector shares:
  `UQF_TP_CREDENTIAL` here replaces the starter pack's demo login ([connector
  configuration](../reference/environment.md#connector-configuration)).

ODBC sources also need a driver set up: see [ODBC](odbc.md).

## Fixtures and real connections

- **Fixture runs.** The q suites, and any source run without a credential, read
  the source's declared fixture. They prove the code, not the connection.
- **`--live`.** A deployment with `--live` refuses a source with no credential
  instead of falling back to its fixture, so fixture rows are never published as
  real ones.
- **Real connection check.**
  `uv run pytest tests/qrun/test_external_smoke.py -m external --smoke-targets HOST:PORT --smoke-tables TABLE:COL,COL`
  checks that each live source answers and its tables still have those columns.
  It is never part of ordinary CI.

Not done by a deployment: data migration, automatic backfills, or probing
sources before a job connects.

## PeachQ

`peachq-etl` is an **experimental** runtime: PeachQ's capture stack with this
tree's layers, plus the bundles declared for it. It has no uqf pipelines of its
own. The `peachq` runtime is unchanged and still runs the capture stack only.

Its binary is `QCMD` when that is PeachQ, else the pinned build (a PeachQ other
than the pinned build is used, and named in a warning):

```bash
export QCMD=/path/to/peachq/q    # or leave QCMD alone for the pinned build
uqs --runtime peachq-etl runtime prepare --bundle ../synthpq --dry-run
uqs --runtime peachq-etl runtime prepare --bundle ../synthpq
uqs --runtime peachq-etl start --profile capture
uqs --runtime peachq-etl start synthfeed1
```

Bundles are declared and installed as for any other runtime, through
`runtime_bundles.json` or `--bundle`, with the same installer. The ledger
records `peachq-etl` as each one's runtime, so the jobs join no other runtime.

### The converted q tree

A kdb+ older than 5.0 cannot load a nested `\d` context. The `peachq-etl`
runtime therefore loads a converted copy of the tree, not the checkout, in
`output/uqs-peachq-etl/qtree`:

- **What it holds.** `src/` and `scripts/` from the checkout, installed bundle
  jobs included. Each q file is rewritten by
  `scripts/portable/flatten_contexts.py`, the converter that
  `uqs deploy build --q-version 4.0` uses. `UQF_ROOT`, `UQF_SCRIPTS` and both
  service layers point at the copy.
- **When it is built.** Every `start`, before anything starts. A dry run of
  `runtime prepare` converts the tree and the bundles' files in memory and
  writes nothing.
- **When it is refused.** If any place cannot be converted with certainty, the
  error names its file and line. The copy must also load `src/init.q` and
  `src/etl/init.q` on PeachQ and print a sentinel. q exits 0 whatever happens
  while it loads, so only the sentinel counts.
- **Publishing.** The copy is built beside the published tree and swapped in by
  rename. A failed preparation leaves the previous tree as it was, records the
  reason in `qtree-failed.json`, and starts nothing. `qtree.json` records what
  was converted.
- **Rebuilding.** An unchanged checkout reuses the tree. `stop` and `status`
  never rebuild it.
- **What is never written.** The checkout and the vendored TorQ trees.

### What runs, and what is refused

Verified by `test_peachq_pipelines.py`:

- the capture stack: discovery, the tickerplants, rdb1, hdb1 and gateway1;
- a bundle's streaming job publishing into rdb1;
- a bundle's bounded worker writing into the HDB, with its run status and
  coverage recorded.

PeachQ cannot upsert onto a partition on disk, set an attribute there, or run
`.Q.chk`. So on PeachQ, `src/etl/core/io_hdb.q` works differently:

- **Appending.** It rewrites a partition whole, rather than upserting onto it.
- **Finishing.** It sorts each partition by sym, then time, but sets no `p#sym`
  and runs no `.Q.chk`. uqs's bootstrap fills in missing tables from the schema
  instead.
- **Telling a partition is finished.** With no attribute to read, a partition
  counts as finished when it is in that order.

KDB-X does exactly what it did before.

Before a backfill starts on `peachq-etl`, uqs asks the PeachQ binary what it
supports. Today that is one thing: whether it can load a shared library (`2:`).
A worker whose source uses ODBC needs a driver, which is a shared library, so it
is refused on a build that cannot load one, naming the reason. The pinned build
(`scripts/peachq/resolve.py`) can; a static download cannot. `--mode validate`
and `plan` open no source, so they need nothing.

Bounded workers still never start on their own. Installing, preparing and
starting the stack run no backfill.

Not yet proven on PeachQ:

- the rest of the ETL tree's sources and jobs;
- end-of-day, keyed rewrites (`--on-conflict replace`) and the other HDB
  operations still listed in `tests/q/peachq_known_gaps.txt`;
- `uqs deploy` of this runtime.

`UQF_PEACHQ_STACK_TEST=1` runs the whole-stack test. It needs the `peachq-etl`
runtime's ports (base 7050).
