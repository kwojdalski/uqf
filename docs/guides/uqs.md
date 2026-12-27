# Running the uqf stack

`uqs` starts, inspects and stops the TorQ fleet this tree runs: the vendored
`lib/torq/` and `lib/torq-finance-starter-pack/` plus uqf's own jobs. It writes
nothing into either `lib/` directory. [The stack page](../architecture/stack.md)
draws the topology.

  | To                                                                     | Read                                                      |
  | ---                                                                    | ---                                                       |
  | Choose which processes start, read `status`, change a process's config | [Runtimes, profiles and status](runtimes-and-profiles.md) |
  | Read logs and find where a process stopped                             | [Logs](logs.md)                                           |
  | Query a process, here or on a server                                   | [Connecting](connecting.md)                               |
  | Inspect, migrate, compress or compare HDB tables                       | [Inspecting and maintaining the HDB](hdb.md)              |
  | Script `uqs`: verbs, `--json`, exit codes                              | [The uqs command line](../reference/cli.md)               |

## Quick start

```bash
./install.sh               # once: checks prerequisites, puts `uqs` on your PATH
uqs start all              # every startwithall=1 process
uqs status                 # status table
uqs stop all               # stop every running process of the stack
```

You need KDB-X (`q` on `PATH`) and `envsubst` (on macOS:
`brew install gettext`).

Without the install, in CI or a fresh checkout, prefix each command with
`uv run --project python/uqs`. Either form runs from any directory.

The first `start` creates the data directory `output/uqs/` (gitignored) and
copies the sample `hdb/` and `dqe/` data into it. Logs, tickerplant logs and
every process's writes stay inside it. [`uqs clean`](#cleaning-up) wipes it.

## Commands

`uqs --help` lists every command, and `uqs <command> --help` gives its arguments
and options.

`PROCS` is `all` (the default) or one or more process names, each its own word:

```bash
uqs start posbook1 crypto_markout1
```

Four groups hold what is not a lifecycle command:

- `uqs job` writes a job into the tree (`new`, `remove`, `install`), operates it
  (`backfill`, `preview`, `gaps`, `runs`) and attaches it to a TorQ stack that
  is already running ([attaching to an existing TorQ](attach-existing-torq.md)).
- `uqs setup odbc` installs, loads and rolls back a private ODBC setup
  ([ODBC](odbc.md)).
- `uqs connector` runs the external publishers (databento, kafka, the cryptorust
  recorders), which are processes outside TorQ.
- `uqs cron` runs uqs commands on a schedule from your crontab ([scheduling
  commands with cron](#scheduling-commands-with-cron)).

```bash
uqs connector start kafka --topics uqf.client.flow
uqs connector restart kafka --group uqf-replay     # start's options, given again
uqs connector logs kafka -f
uqs connector stop kafka
eval "$(uqs setup odbc env)"                       # this shell, on the private ODBC setup
```

`uqs connector restart` does not remember the options `start` was given. It
checks the ones given before it stops anything, so a refused option leaves the
connector running.

Putting a release on a server is `uqs deploy`: see [Deploying to a
server](deploy.md).

### Configuration snapshots

Markout rows name the configuration they were computed with in their `config_id`
column. `uqs data snapshot` reads those snapshots:

```bash
uqs data snapshot list --dataset fx_markout
uqs data snapshot show markout_5cefbe2bdcc61b7f --json | jq '.parameters.rate_timing'
```

`list` exits 1 when a snapshot's digest does not match its content.

### What `uqs stop` stops

`uqs start all` starts the `startwithall=1` processes. `uqs stop` with no names,
or `uqs stop all`, stops those and every other process of the stack that is
running, including one you started by name later (`uqs start crypto_book_1s1`).
It prints a line for each process it stopped. `uqs stop PROC...` and
`uqs stop --profile NAME` stop only what they name, and `--dry-run` lists what
would be stopped.

`uqs restart all` stops only the `startwithall=1` processes, because those are
the only ones it starts again. A process started by name keeps running.

`uqs stop` never stops a connector, because a connector is not a stack process:
stop one with `uqs connector stop NAME`. It also leaves alone a process of the
same name that another checkout started on the same base port.

### Stopping a process that will not stop

`uqs stop` asks each process to exit, then waits up to 15 seconds. A process
still running after that is named, and the command exits 1. `uqs restart` starts
nothing until the stop is confirmed.

```bash
uqs stop rdb1 --kill
```

`--kill` sends SIGKILL to whatever is still running after the wait. Nothing
shuts down cleanly, and a tickerplant killed mid-write may leave its log's last
message torn. `uqs connector stop`, `uqs job receiver stop` and
`uqs job attachment remove` take the same `--kill`.

### Cleaning up

`uqs clean` wipes `output/uqs/`, the HDB included. None of it is reversible, so
run `--dry-run` first. It lists what would go, with sizes, and asks before
removing.

```bash
uqs clean --dry-run                           # what a full wipe would remove
uqs clean --match '^logs$' --dry-run          # the logs alone, still removing nothing
uqs clean --match '^(logs|tplogs)$'           # and now remove them, after asking
uqs clean --match 'out_rdb1'                  # one process's files, wherever they sit
uqs job checkpoint remove demo_deals_backfill # one backfill worker's resume point
```

`--match REGEX` searches each path under `output/uqs/`. Anchor with `^` and `$`
to match exactly. A directory the pattern matches goes whole. The tickerplant
logs are the exception: a pattern reaches `tplogs/` only by naming it from the
start of the path (`^tplogs`, `tplogs/tp1`), so `--match logs` takes `logs/` and
leaves them. `--yes` skips the question, and a script without a terminal needs
it.

When the pattern takes the HDB, or days or tables of it, and the coverage ledger
in `status/` stays, the claims of the backfilled rows that go are withdrawn, so
the same backfill fetches them again. The list says which, and the command that
refills them. `uqs data seed --on-conflict replace` does the same for the rows
it copies over. A ledger that `UQF_STATUS_DIR` keeps elsewhere is left as it is
and named: it may serve several runtimes, and does not say whose HDB a claim is
of. A backfill of the days that went then needs another `--source-version`.

A table a [reaction](../scaffolding/reaction.md) writes, such as
`deal_positions`, has no claims of its own. When its rows go and the rows it is
computed from stay, repeating the backfill finds nothing to do. The list then
says how to rebuild it: remove the ledger of what the reactions have done, and
repeat the backfill over those days, which runs the reactions again and writes
nothing twice.

`uqs clean` refuses while any of the stack's processes is up, or while a start,
stop or restart is under way: the running stack is writing these files, and
today's tickerplant log may be the only copy of data not yet in the HDB. Run
`uqs stop` first. It also refuses while a writer that is not a stack process has
live state in the data directory: an attached backfill that is running
(`uqs job attachment status`), a process holding the HDB's write lock or a claim
on it, or a frontend that has its activity history open. `--dry-run` still
lists.

When `output/uqs/` is a symlink, a full wipe is refused, naming where the link
points: removing it would remove only the link and leave the data there.
`--match '^[^/]+$'` removes everything under it, `tplogs/` included, and keeps
the link. A bare `--match .` leaves `tplogs/` behind: a match under it must name
the whole `tplogs` component.

## Listing things

Each noun lists its own records: `uqs process list`, `profile list`, `job list`,
`job attachment list`, `job attachment status`, `runtime list`, `target list`,
`config list`, `config field list`, `config env` (the resolved `KDBBASEPORT`,
`KDBHDB` and the rest) and `config housekeeping show`.

`uqs process list` shows what is declared. `uqs status` asks the fleet what is
up.

Every listing takes the same flags:

```bash
uqs process list --sort port --reverse
uqs process list --export processes.parquet    # or .csv
uqs job list --sort state                      # unfinished scaffolds together
uqs process list --json
```

`-i` opens the table in a browser that filters as you type. A space between
terms means every term must match. Enter prints the highlighted row and Escape
prints nothing.

```bash
uqs process list -i      # type "hdb" to keep the hdb rows
uqs status -i            # "down" for what is down
uqs job runs list -i     # Enter prints the run you picked, for `uqs job runs show`
```

`uqs status -i` also acts on the highlighted process: `s` starts it, `x` stops
it, `r` restarts it and `R` re-reads the table. There `/` opens the filter. The
table re-reads every 2 seconds, and `--every N` changes that (`--every 0` turns
it off).

`uqs graph` draws every process and who feeds whom, with each edge labelled by
the tables it carries:

```bash
uqs graph                      # from the feeds down: "if this stops, what starves"
uqs graph posbook1 --upstream  # what must be up for posbook1 to work
uqs graph --upstream --offline # the same for every process, without asking the fleet
uqs graph -i                   # browse it: type to filter, ctrl+t to turn it over
```

## Adding a process

Declare a job in q and let `uqs job new` scaffold it: see [adding a
pipeline](new-pipeline.md). What each running process does is in
[Services](../services/README.md).

### Installing jobs from elsewhere

Jobs written outside the tree, in a `sidecars/` folder or another repository,
are installed with:

```bash
uqs job install ../sidecars                        # the wizard
uqs job install ../sidecars --dry-run              # just the plan
uqs job install ../sidecars --link --yes           # no questions, for scripts
```

The plan table shows every `.q` file and what happens to it. A helper that
declares nothing, a file that declares more than one kind, a name the tree
already declares and any `test_*.q` are skipped, with the reason.

`--copy` takes a snapshot the tree owns: edit the sidecar and install again.
Given over a file installed the other way, `--copy` or `--link` treats it as a
conflict and replaces it. A file that defines a source, transform or job the
tree already defines under another filename is refused before anything is
copied. `--link` keeps the sidecar the source of truth, so moving or deleting it
breaks the tree; use it on a development checkout only. To ship jobs to a
server, see [sidecar bundles](sidecar-bundles.md). A source that queries its
handle directly (`h"select ..."`, under any name it holds the handle by) is
refused, a bundle's as well as a loose folder's, because `--trace` could not
show the query: send it through `.qetl.source.ipc_call`, `.qetl.source.ipc`,
`.qetl.source.local` or `.qetl.io.odbc.run_sql`, or end the line with
`/ untraced: <why>`.

Installing regenerates the derived files. Then check the job runs:

```bash
uqs process list                      # the registry sees the new processes
uqs start --dry-run <procname>        # the exact start line
uqs start <procname>                  # streaming jobs
uqs job backfill <worker> --source-version v1 --from 2026-09-01 --to 2026-09-02 --mode plan
uqs status --columns status           # up, and Responds shows a round trip in ms
uqs logs <procname> -f
```

Commit what `git status` shows afterwards, derived files included.

### Capping what a run reads (`--max-read-span`)

A window reads its own span, plus its source's reference lookback before it and
the horizon reach after it. `--max-read-span DURATION` refuses a run whose
widest window would read more than that, and says the span, its parts and the
cap. It never clips the window: narrow the range or the worker's width, or raise
the cap. A source states what it reads beyond its window as `read_margin` (see
the declaration reference); one that declares none reads its window only. It
runs in this stack, not with `--attachment`.

```bash
uqs job backfill hdb_eq_markout_backfill --from 2026-11-01 --to 2026-11-02 \
  --source-version v1 --max-read-span 6h
```

### Bounding how long a run takes (`--max-duration`)

`--max-duration DURATION` (or the worker's own `max_duration`) ends a run at the
first window boundary past it. q looks between windows and never inside one, so
every window it did start has finished, and the ledger holds only those. The run
ends `failed`, naming the limit, the windows done and where coverage stands, or,
for a worker that declares `on_max_duration complete`, `completed` with
`clipped_to` set to where it stopped, so `--wait` and the Airflow sensor do not
take the range as covered, and the backfill process itself exits 1. Either way
the next run plans what is left. A window that hangs never reaches a boundary:
the status file's `deadline` (the start plus the limit) lets `--wait`, the
sensor and the backfill view say the run is past it. Nothing is killed - a kill
mid-window can leave a lock half taken. It runs in this stack, not with
`--attachment`.

```bash
uqs job backfill hdb_eq_markout_backfill --from 2026-11-01 --to 2026-11-30 \
  --source-version v1 --max-duration 1h
```

### Fills that arrived too late to be scored (`uqs job stranded`, `--date-skew`)

A markout source reads its executions where the partition date is within its
declared `date_skew` days of the window. A fill the plant received later than
that (a Friday fill redelivered on Monday) sits in a partition no window of its
day reads, so it is never scored. `uqs job stranded [WORKER] --from D --to D`
(or `--date`, `--last`) counts them over those arrival partitions, reading only
`source_time`, per arrival date and day stamped, with how late and how many, and
prints the backfill that refills each run of days:

```bash
uqs job stranded hdb_fx_markouts_backfill --from 2026-09-01 --to 2026-10-01
uqs job backfill hdb_fx_markouts_backfill --from 2026-09-11 --to 2026-09-13 \
  --date-skew 3 --source-version v1.skew3
```

`--date-skew DAYS` widens the days a run reads either side of a window, for that
run only; a value under the source's declared one is refused. The declared skew
is not widened, so ordinary backfills read no more than before. It runs in this
stack, not with `--attachment`.

### Specific days (`--date` repeated)

`--date D` is one day, `[D, D+1)`. Given more than once, a backfill runs those
days and none between, in one process under one worker lock, so a set of days
that failed or need redoing is one command and one run in the history:

```bash
uqs job backfill hdb_fx_markouts_backfill --source-version v1 \
  --date 2026-10-19 --date 2026-11-04 --date 2026-11-20
```

Days run in the `--window-order` order (oldest first by default), and a day
given twice counts once. Coverage is unchanged: a day already covered at this
`--source-version` is skipped and named (`days already covered: ...` in the log,
and in the status of a run that found nothing to do); to redo one, pass a new
`--source-version`. If a day fails, the run stops there and the status names the
days it completed and those it did not; run the same command again for the rest.
(A range, by contrast, goes on to its later windows after one fails.) The run
records the days, so `uqs job runs show` prints a re-run command with the same
`--date` flags. `--date` repeated is refused with `--from`, `--to` or `--last`
and with `--attachment`; every other command that takes `--date` (`data replay`,
`data migrate`, `data compress`, `data sample`, ...) takes one day and refuses a
second.

### Process settings for one run (`--set`)

A worker run is its own q process, so a setting that suits it belongs to the
run, not to the host. `--set KEY=VALUE` (repeatable) is for this run only:
nothing is written to `process_overrides.csv`, and the process ends with its
settings.

```bash
uqs job backfill hdb_fx_markouts_backfill --from 2026-11-01 --to 2026-11-02 \
  --source-version v1 --set T=600 --set hdb_lock_wait_seconds=1800
```

q owns the keys: `T` (client query timeout, whole seconds, 0 for none), `g` (GC
mode, 0 or 1), `retry_max_attempts`, `retry_base_delay_ms`,
`retry_max_delay_ms`, `webhook_timeout_ms` and `hdb_lock_wait_seconds` (whole
seconds the HDB write lock is waited for; the default is 600). The workspace
limit `w` is a q command-line option neither KDB-X nor PeachQ sets at runtime,
so it is refused by name. An unknown key, a malformed value or a repeated key is
refused naming the known keys, and all of them are checked before any is
applied. A config setting an exported `UQF_*` variable outranks is refused too,
as `--window-order` is.

A worker may declare its own `settings` in `.qetl.job.bounded.define`
(`settings` => `` `T`hdb_lock_wait_seconds!(600;1800) ``). They apply at run
start and a `--set` of the same key outranks them; an exported `UQF_*` variable
outranks a declared one without a refusal. The run records what `--set` gave as
run facts (`set_<key>`), so `uqs job runs show` prints a re-run command that
repeats it; declared settings come back on their own. It runs in this stack, not
with `--attachment`.

### The newest data first (`--window-order newest-first`)

A backfill runs its windows oldest first. `--window-order newest-first` runs the
same windows from the newest back, so the latest hours are there first:

```bash
uqs job backfill hdb_fx_markouts_backfill --from 2026-11-01 --to 2026-12-01 \
  --source-version v1 --window-order newest-first
```

Either order stores the same rows. A run that stops part way is finished by a
run in either order, because coverage says which windows are left.

- **A part-filled day is queryable.** When a worker's windows are shorter than a
  day, the day is finished after each of them, so it first appears with only its
  newest hours. Coverage says which hours are in.
- **It costs more.** That day is sorted again after every window: 24 times for
  one-hour windows. With one-day windows there is no extra sort.
- **A correction stays.** Under `upsert`, a key that a later window already
  wrote is not overwritten by the older row. `ignore`, `fill` and `fail` keep
  whichever row came first, so they are refused unless the key holds the
  window's own column.
- It runs in this stack, not with `--attachment`.

### A run that fetched nothing

A run whose every completed window fetched 0 rows is still `completed`, since an
empty window is positive evidence the range held nothing. It logs a WARNING and
the reason is the status `error` that `--wait` prints, so a wrong range or an
unloaded source does not pass as work done. The status file and `--json` carry
`rows_fetched` beside `rows_published`.

### Patching a window's gaps (`--on-conflict fill`)

A markout window computed while books were still missing holds `unavailable`
rows. Once the books are in, restate it under a new source version with `fill`:
a stored row with a null where the new row has a value is replaced whole, a
complete row stays exactly as stored, new keys are added and nothing is deleted.
The run's storage log counts appended, patched, kept and kept-but-different
rows.

```bash
uqs job backfill hdb_crypto_markout_backfill --from 2026-11-01 --to 2026-11-08 \
  --source-version v1-patch1 --on-conflict fill
```

Two options narrow which gaps count, for this run only:

- `--fill-columns COLUMN,...` checks only the output columns named,
  comma-separated or repeated. Without it every column but the key and `time` is
  checked.
- `--fill-when any|all`: `any` (the default) patches a row with a gap in one of
  the checked columns, `all` only a row that is null in every one of them.

```bash
# patch only the rows still missing a markout price, whatever else they lack
uqs job backfill hdb_crypto_markout_backfill --from 2026-11-01 --to 2026-11-08 \
  --source-version v1-patch2 --on-conflict fill --fill-columns markout_bps
```

A patched row is still replaced whole, so a stored value in a column you did not
name changes too. A row the new one is null in where the stored row holds a
value is kept, whichever columns you named. A worker can declare the same policy
with `fill_columns` and `fill_when` ([pipeline
declarations](../reference/pipeline-declarations.md)); the options outrank it,
and `UQF_FILL_COLUMNS` / `UQF_FILL_WHEN` sit between the two. Either option is
refused when the run does not write under `fill`, and with `--attachment`.
`uqs job runs show`'s re-run command repeats them, with the run's
`--on-conflict`.

## Presets: a command saved under a name

A preset is a uqs command saved under a name, so you run it by the name instead
of retyping every argument:

```bash
uqs preset add deals-catchup --note "one day" -- \
  job backfill demo_deals_backfill --date 2026-10-19 --source-version v1
uqs preset run deals-catchup              # exactly as saved
uqs preset run deals-catchup --dry-run    # options for this one time, appended
uqs preset list                           # where each comes from, how it last ended
uqs preset show deals-catchup
uqs preset remove deals-catchup
```

- **Checked when added.** The command is parsed by uqs itself, as `uqs cron add`
  parses its command: a word it doesn't take, a missing argument, a bad value, a
  help option, a group alone or another `preset run` is refused.
- **Two files.** `runs.toml` at the repository root is tracked and holds the
  shared presets (`add --shared`, `remove --shared`). This machine's own
  presets, which may name its attachments or hosts, live beside the cron entries
  and override a shared preset of the same name.
- **Options for one time are added, never contradicting.** An option the preset
  already gives is refused, so a second `--source-version` never silently wins.
  A repeatable one such as `--date` or `--set` is appended. Save another preset
  for another value.
- **Its runtime and outcome.** A preset runs on the runtime it was saved on
  (`uqs --runtime` when you add it), as a child uqs with its output on your
  terminal. `uqs preset run` exits with the command's code, and each run's
  outcome is recorded for `list` and `show`.
- **What it holds.** What a job always uses (its declared `source_version`,
  `on_conflict`, `settings`, `fill_columns`) belongs in the job's declaration. A
  preset holds how you invoke it: the range, the attachment, the mode.

A cron entry can run a preset:
`uqs cron add deals-daily --cron '10 6 * * 1-5' -- preset run deals-catchup` is
checked as the command the preset runs, and each firing runs the preset as it is
saved then, so editing the preset updates the schedule.

## Scheduling commands with cron

`uqs cron` runs uqs commands on a schedule from your own crontab. An entry is a
five-field cron expression, a time zone (UTC when you give none) and the uqs
command, exactly as you would type it after `uqs`:

```bash
uqs cron add trades-daily --cron '10 6 * * 1-5' -- job backfill upstream_trades_backfill --last 3d --source-version v1
uqs cron add ldn-feed --cron '0 8 * * *' --tz Europe/London -- job run demo_deals_feed --once
uqs cron list                 # each entry, its next runs in its zone and in UTC
uqs cron install --dry-run    # the crontab diff
uqs cron install
uqs cron status               # last outcome per entry; running, overdue, failing, no work, stopped, stray lines
uqs cron remove ldn-feed      # then install again
```

Only finite units can be scheduled: `job backfill` (coverage skips windows
already done, so a `--last` range also picks up a missed run) and
`job run --once`. `add` refuses a streaming job (TorQ supervises it), a reaction
(it runs when its window is published), an unknown job or attachment, and
options that make no sense under cron (`--dry-run`, `--mode`, `--follow`,
`--json`). It parses the command with uqs itself and runs a backfill once with
`--mode plan` (without the entry's `--wait` or `--once`, which a plan refuses),
so the stack must be up. With `--attachment`, a time within the end-of-day fence
of the attachment's writers is refused. The plan reports each day's roll for the
next two weeks, walked through any clock change in the writers' roll zone, and
the fence is held around each of them.

Entries are kept per machine in `cron/cron.toml`, beside the attachments
directory, with each entry's log (`<entry>.log`) and one outcome record per run
(`<entry>.outcomes.jsonl`). A run renames either file to `<file>.1` once it
reaches `UQS_CRON_LOG_MAX_BYTES` (10 MiB unless set), so one earlier generation
is kept and neither grows without limit. The crontab calls `uqs cron run ENTRY`,
which adds `--wait` to a backfill, logs the command's output and exits with its
code. The environment comes from `.env` and `.envrc`, which uqs loads itself
(`.envrc` only where cron finds `direnv`, see below). An entry records the
runtime `add` checked it on (`uqs --runtime fx cron add ...`), and its command
runs on that runtime. One run of an entry happens at a time: a firing while the
last run is still going logs that it was skipped and exits 0. `status` reads a
last exit of 6 (`--once` had nothing to do) as `no work` and 4 (a run stopped on
request) as `stopped`, not `failing`.

`install` writes one managed block and leaves every other line as it was. A
schedule line looks like:

```
# uqs-cron: entry=deals-daily managed-by=uqs schedules=/data/cron/cron.toml repo=/srv/uqf tz=UTC sha=9b2d4c1e07fa
10 6 * * 1-5 cd /srv/uqf && UQS_CRON_ENTRY=deals-daily UQS_DATA_ROOT=/data /srv/uqf/.venv/bin/uqs cron run deals-daily
```

- The `uqs-cron:` comment records ownership (cron has no trailing comments);
  `UQS_CRON_ENTRY` carries the entry's name into every process the command
  starts.
- cron runs a line with a bare environment, so the line carries what located the
  entry and the stack as `install` saw them: `UQS_DATA_ROOT`, `UQS_ATTACH_DIR`,
  `TORQHOME`, `TORQAPPHOME`, `KDBSECURE`, `QCMD` and `QHOME`, each only when
  set, and not from `.env`, which the run loads again. `status` reports a line
  whose carried value differs from this shell's. Run `install` again after
  changing one.
- `.envrc` is loaded through `direnv`, and cron's `PATH` is `/usr/bin:/bin`,
  which has no Homebrew `direnv`. There the line carries those variables from
  `.envrc` too, and `install` and `status` warn that the rest of the file, such
  as a credential, does not reach the run: put it in `.env`, or add a `PATH`
  line with `direnv`'s folder above the block (`crontab -e`).
- If the block was edited by hand, `install` refuses and shows it. Make the
  change with `uqs cron`, or delete the block with `crontab -e` and install
  again.
- `status` reports a line no entry owns (unknown), one whose entry changed since
  install or whose fields no longer suit the host's zone (stale), an entry
  missing from the block, a line whose checkout is gone (dead), and any
  `uqs cron run` line outside the block (an orphan, which uqs never changes).
- Each line names its schedules file. `install` replaces only its own file's
  lines, so checkouts with different schedules files share one crontab. A line
  whose checkout was moved or deleted can never run, and `install` removes it.
- On a deployed server the line names `<dest>/current`, not the release that
  wrote it, so it runs the release a push or rollback left current. A line
  installed before 2026-12-26 names its release: `status` calls it stale, and
  `install` writes it again.
- `install` refuses to write if the crontab changed after it read it, such as a
  `crontab -e` saved meanwhile. Run it again.
- An entry is one line: `add` refuses a line break or other control character in
  its command, and the line quotes the uqs path and escapes `%`. cron reads `\%`
  as `%` and leaves every other backslash alone, so a path with a backslash
  right before a `%` is refused.

Every entry has an explicit zone, spelled as the zone database spells it
(`europe/london` is saved as `Europe/London`). cron runs lines in the system's
zone, the one `/etc/localtime` names, not the `TZ` of your shell. Not every cron
reads `CRON_TZ` (macOS's does not). In the host's zone the line is written as
given. In any other zone the line fires every hour at the entry's minute, or
every minute for a zone a fraction of an hour away, and `uqs cron run` checks
the five fields in the entry's zone. A firing that is not due exits 0 before
`.env` or the command line loads, and records nothing, so a daylight-saving
change needs no crontab rewrite. Only the crontab's firing is checked, which it
marks with `UQS_CRON_ENTRY`. A `uqs cron run ENTRY` you type yourself runs the
entry now. If the host's zone changes, `status` reports the line as stale until
you run `install` again.

`uqs cron run` and `status` handle a clock change the way cron does. An entry at
a fixed time, with neither its minute nor its hour a `*`, runs once on the day
the clocks skip its wall time, at that minute after the jump. When the clocks
repeat its wall time, it runs only the first time. An entry whose minute or hour
is a `*` fires at every wall time the clock shows.

Retries, alerting and dependencies between entries are left to an orchestrator.

## Other `torq.sh` verbs

`uqs exec -- <args>` passes straight through to `lib/torq/torq.sh`:

```bash
uqs exec -- debug rdb1     # run one process in the foreground
uqs exec -- top rdb1
```

`debug` names exactly one process and is refused as `uqs start` is.

## Installing

`./install.sh` checks the prerequisites, installs `uqs` as an editable tool and
checks that it runs; it never runs `sudo`, and says how to install anything
missing. It is safe to run again, and source edits are live at once. The tools
it checks for are listed under
[Prerequisites](../reference/environment.md#prerequisites-not-configuration).

```bash
./install.sh --dev     # also the Python workspace and the pre-commit hooks
./install.sh --web     # also the browser application in web/, installed and built
./install.sh --odbc    # also ODBC for q: see the ODBC guide
./install.sh --check   # check the selected components' prerequisites only
```

The [ODBC guide](odbc.md) covers `--odbc`.

Tab completion, once per shell, from an interactive terminal:

```bash
uqs --install-completion      # bash, zsh, fish or PowerShell, detected
```
