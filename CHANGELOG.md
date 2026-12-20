# Changelog

Daily stable snapshots of this repository. Newest first.

## stable/2026-12-20

Three days of bug hunting and fixing: about 700 verified defects were found
across the tree, and the fixes land here in 40 PRs, each fix with a regression
test and a regression review of the fix itself. The PeachQ pin moves to
v0.94.20261216.

**Security.** The gateway refuses string queries that could run arbitrary q
(#3641); the attached receiver refuses HTTP and websocket requests; outside
subscriber logins on sctp1 may only subscribe (string subscriptions are judged
by their parse tree); access lists are written 0600 and the demo subscriber
login is kept out of releases; deploy refuses a release id that could leave its
directory (#3648, #3642).

**Data integrity (q, `src/etl/`, `scripts/`).** Kafka never commits past records
it did not read, and handles recreated partitions and redelivered tails (#3659);
the gateway reads only the window a policy approved and caps reads in time order
(#3658); markout twins take a fill's last delivery before windowing; carry
recovery after a missed end of day no longer applies a fill twice; end of day
waits out a compaction journal instead of filing a day under the wrong date
(#3660); rebuilds work on a real HDB, apply the publish check and rebuild
`book_levels`; compare sees infinities and HDB-only tables (#3662); FIX 4.4
order states and a much faster order lifecycle (#3670).

**uqs CLI and MCP (`python/uqs`).** Exit codes, `--dry-run` and `--json` hold on
every path; runtime- and target-scoped commands agree; wait options are capped
while spans are not; the MCP server reads env files fresh, bounds child output
and refuses commands that answer for themselves (#3666); config set/unset, cron,
presets and target edits keep what they do not change (#3627-#3629, #3650,
#3652, #3656).

**Deploy.** Ignored files no longer ship in wheels, the seeded HDB is writable,
`secrets.env` is read as data, adopt rolls back a failed move, monitor checks
run (#3661).

**Frontend (`python/uqf_frontend`, `web/`).** Target registry changes are picked
up, helper requests go on stdin, config push/restore clean up after themselves,
activity retention runs, and the browser respects write permissions (#3665,
#3667, #3645, #3637).

**Tooling.** The `-> throws` examples gate fails a misspelled function; push
hooks, CI scoping and master-red ordering fixes (#3647, #3640).

656 files changed, 13652 insertions(+), 5645 deletions(-)

## stable/2026-12-17

A bug-hunt day: 182 verified defects were found across the tree, and most of
them are fixed here in five PRs, each fix with a regression test that fails
without it. The gateway no longer evaluates a filter value as q, dbmaint is
re-vendored at KX's 4.0.0, and `uqs data locks` lists and frees an HDB root's
lock register.

**Gateway (`scripts/torqcode/gateway`)**: a filter value must be data (an atom
or a list of one type); an expression is refused before it runs, closing
arbitrary q through getdata and browse. Grouping without aggregations is a raw
read.

**ETL framework and jobs (`src/etl/`)**: - Streaming: stream jobs declare
`memory` days of log to replay at start, so dedup survives midnight
(fx_positions, posbook, the Kafka and drop-copy decoders). Deferred units count
as work. Withheld counts are per job. A restarted Kafka partition fences off its
old generation. - Backfills: the rolling vol backfills upsert instead of
replacing, so a quiet hour no longer deletes live rows. Empty days and one-sided
books are not fitted. - Smaller fixes: segment lateness, zero-sized levels,
stale cross legs, autumn-fallback lock times, `-dates` on calendar roots, and
Kafka endpoint and credential parsing.

**Quant library (`src/`)**: - A measured row finer than a limit is refused. - An
n=0 wide book is handled. - A null-priced fill nulls the parent VWAP.

**HDB (`scripts/hdb/`, `lib/kx-dbmaint`)**: - dbmaint 4.0.0 is loaded through
`use`. fill and alter write through it; a KDB-X without kx.os refuses them. -
The HDB scripts fix the gzip default level, spaced paths and empty backup
directories. - New `scripts/hdb/locks.q`.

**uqs CLI (`python/uqs/`)**: - New `uqs data locks [--hdb] [--break] [--json]`.
The q staleness rule decides, and `--break` removes stale entries only. - q
values reach JSON and CSV faithfully (guids, dates, infinities, months).
Undecodable output is a refusal. - deploy: - reads the live release back after
an ambiguous activate; - releases its lock on Ctrl-C; - moves its rollback
helpers into `deploy/rollback.py`. - attach: - quotes rsync paths; - refuses ssh
users that start with `-`; - follows TorQ's writer calendar. - Status readers
share one clip rule (`status_rules.py`), and `--wait` uses exact nanoseconds. -
Edge fixes: profiles, presets, overrides, activity, progress spans and log
parsing.

**Frontend (`python/uqf_frontend/`)**: markout window overflow; compare reads
short timestamps the way /query does; operator-like filter values.

**Gates and dev tooling (`scripts/`)**: - q-traps audits nested qlinter configs
and inline noqa. - hook-scopes sees through `|| true`. - Reach and impact
records are rebuilt or corrected (`python_test_reach`, `q_test_impact`, coverage
reseed). - `revendor` takes tag names, and `pmusers` refuses malformed lines.

**Tests (`tests/`)**: 34 tests that could not fail now assert the guard's own
message. The normalized rebuild test no longer leaks HDB processes.

Files changed: 270 files changed, 5592 insertions(+), 1375 deletions(-)

## stable/2026-12-16

### Overview

A week of features and hardening, landed as four merge trains (#3610, #3611,
#3615, #3616) on top of six bug-hunt fix rounds. Jobs now report state: counters
in a `job_metrics` plant table, live progress and a common metrics registry.
Stored columns take one spelling each, with HDB migrations. The mapped
`market_data` readers and the markouts get faster and stricter.

### Changes by area

- **Job state (`src/etl/core/metrics*.q`)** - counters published as deltas into
  `job_metrics` (#3597), one `.qetl.metrics.define` registry (#3603-#3609),
  percent-complete progress (#3602, #3586, #3571) and an optional `max_duration`
  that fails or completes a job with a reason (#3601).
- **Column renames (#3088)** - `source` becomes `venue` (the OMS becomes `oms`),
  `side` is a long, `trade_price` becomes `price`, and `fee_ccy`, `bar_start`,
  `fill_id` and `deal_id` take one spelling each. `uqs data alter` gains
  `--map`; `docs/guides/upgrading.md` gives the commands, tested end to end.
- **ETL** - a streamed, staged rebuild worker (#3566); an append log for
  reactions and run metadata (#3567); `any_of` readiness; equity horizons capped
  at the close (#3573); the bounded worker split (#3575).
- **Market data and markouts** - a mapped locator and readers (#3553, #3488,
  #3556); strict mode, mid-to-mid and normalized markouts (#3139); a
  `book_levels` mock feed (#3581).
- **Quant API (`src/pricing/`, `src/portfolio/`)** - one fill price spelling,
  pair-derived pip factor, delivered-forward GK Greeks, book level helpers
  (#3584).
- **uqs and frontend (`python/`)** - MCP safety and gateway load fixes from the
  ponytail audit (#3612-#3614), pooled IPC handles, cut-timestamp filters,
  TorQ's monitor pointed at generated per-job checks (#3609).
- **Vendored (`lib/torq`)** - TorQ 6 (#3551); PeachQ v0.94 (#3531); qlinter 0.43
  (#3545).
- **Gates** - the core cycle cap held at 53 (#3576); architecture ratchets
  (#3583).

### Files changed

1359 files changed, 39451 insertions(+), 8867 deletions(-)

## stable/2026-12-09

### Overview

Five days of hardening plus a set of settled design decisions. Fixes from three
bug hunts (#3143-#3156, #3172-#3205, the third hunt #3337-#3405) and the
2026-12-09 hunt (#3458-#3468) land across the ETL core, the uqs CLI,
deploy/attach and the frontend. New this snapshot: newest-first backfills, a
markout contract at version 3, a stranded-fill report, and order latency
measured to our record receipt.

### Changes by area

- **Markout contract (`src/etl/transforms/`)** - `contract_version` 3: a
  null-size fill is `no_size`, not `ok` (#3470); t0 reads the book strictly
  before the fill (#3477); crypto markouts carry `crossed_ref` for a crossed
  consolidated reference (#3476). Every `config_id` moves; stored history needs
  a re-backfill to be re-scored.
- **Bounded workers (`src/etl/core/`)** - `--window-order newest-first` runs a
  range's latest window first (#3456); the run ledger closes a killed run's row
  on the next start (#3452); window planning survives a 0Wn width (#3463).
- **HDB markout backfills** - `uqs job stranded` lists fills received later than
  a source's `date_skew` and prints their refill;
  `uqs job backfill --date-skew N` widens one run (#3471).
- **Order latency** - `order_events.receipt_time` (our receipt of the raw
  record) is what live and rebuilt `venue_to_receipt`/`sending_to_receipt`
  measure to (#3472). Existing partitions gain the column via
  `uqs data check --apply`.
- **ETL core and streaming** - locks, run ledger, HDB writes, coercion, Kafka
  marks, bars/rolling roll-safety, horizon expiry, reaction replay, restart
  catch-up bounded day by day; TorQ DST rolls modeled on uqf's side.
- **Quant library (`src/{foundation,pricing,execution,market_data}`)** -
  forwards day count, ncdf tail, pip rules, implied-vol settings, delivery-time
  GK, flat books and null dates.
- **uqs CLI (`python/uqs/`)** - refuses options a command would drop,
  scaffolding/remove/install fixes (Rich markup crash, bundle regeneration,
  `--strict --dry-run` exit), gaps refill bounds, runs re-run lines,
  cron/zone/DST handling, MCP parameter descriptions.
- **Deploy and attach** - interrupted rollbacks reported, attached backfills
  follow the native stack's partitions, rolls and gateways, preflight
  persistence split out.
- **Frontend (`python/uqf_frontend/`, `web/`)** - read-side gaps, typed compare
  filters, stale states; the worker-config route answers 410.
- **Gates and tests (`scripts/gates/`, `tests/`)** - module line budgets as
  ratcheted exemptions, core cycle cap 76 -> 52, coverage-map gaps 715 -> 289, q
  tests that proved nothing now fail, deterministic flaky tests, push-time
  selection fails instead of passing on nothing.
- **Docs** - markout contract, uqs guide (newest-first, stranded fills),
  drop-copy guide, environment and declaration references brought in line with
  the code.

### Files changed

1391 files changed, 65026 insertions(+), 13460 deletions(-) across 284 commits.

## stable/2026-12-04

**Overview.** This release:

- retires the local KDB-X attestation: master merges on hosted CI, and the q
  gates it ran now run on PeachQ in CI;
- adds the `lob_` order-book feature library (30 features) and its opt-in `lob`
  sidecar;
- closes gaps found deploying and running markout jobs, from edited bundle files
  to empty windows;
- adds a wide/nested-book crypto markout sidecar, `--no-lock` backfills, and
  rendered queries inside query lambdas.

**Changes by area**

- **CI and merging (#3132):**
  - The KDB-X attestation, its workflow and its trailer are removed; the master
    ruleset requires only "Repository checks".
  - CI's hooks job runs the contract-surface, q-facts, plant-schema,
    compression-config and bundle-load gates on PeachQ; the PeachQ q suite runs
    on q PRs again.
  - A loadpassword test no longer depends on the console width (`string`, not
    `-3!`).
- **Order-book features (#3125):**
  - Framework: rolling jobs take a `lookback`; shared `.qf.util.param_*` checks;
    one sweep for additive and full-amount ladders, with the ladder kind
    declared per source (#3126).
  - Library: `.qf.mkt.lob_*` registry, time weighting and 30 features (#3127).
  - Sidecar `sidecars/lob/`: `lob_measure` published live and by an HDB twin
    over the same transform (#3128).
- **Markout deploys and runs (#3129):**
  - Deploy and `job attachment show` report bundle files edited since install,
    and refuse to overwrite them without a flag.
  - `--source-version` uses one validator when recorded and reused;
    `--max-read-span` bounds the book span; sources declare `read_margin`.
  - A run whose every window fetched 0 events warns; `rows_fetched` reaches the
    status API and frontend.
  - A credential of the wrong form for its transport is refused by name; job
    files are checked against a shared file's declared methods at load.
- **Sidecar `wide_markout` (#3131):** markouts of synthetic crypto fills from
  wide and nested `crypto_book` layouts, one row per fill-horizon or one per
  fill, with a strict no-market-data mode.
- **Backfills:** `uqs job backfill --no-lock [--reason]` lifts locking for one
  run, also over MCP (#3123).
- **Query log:** each select inside a multi-statement query lambda is rendered
  with its arguments substituted (#3140).

**Files changed:** 217 files changed, 7058 insertions(+), 3453 deletions(-),
over 57 commits.

## stable/2026-12-02

**Overview.** This release:

- speeds up markouts and the paths that feed them, after a hunt that found 54
  bugs, and makes live markouts publish at a feed stop as the backfill does;
- fixes every finding of a new lock audit, including an end-of-day deadlock;
- makes much of the API consistent across q, the ETL, the CLI and MCP;
- adds a PagerDuty sidecar, an interactive architecture diagram, hover text on
  every diagram, and one coloring rule for CLI output.

**Changes by area**

- **Markouts and order-book features (#3102):**
  - Correctness:
    - six HDB twins sent `exec` to a partitioned table, which KDB-X refuses;
    - full-amount FX ladders were priced additively;
    - book imbalance came out null on shallow books;
    - an expiring live event now publishes the horizons it can answer.
  - Speed, each with output checked identical:
    - t0 priced once per fill;
    - each live tick reads only its own legs;
    - `replace` windows with no rows append;
    - cross markouts 10×;
    - vectorized sweeps, top of book and feature paths (#3104, #3109, #3121).
- **Locks (#3106):**
  - `lock-auditor` agent (#3107).
  - End of day reloads after its exclusive hold.
  - `data replay` and `data check --apply` hold the root.
  - Every reload holds the root.
  - A child process can adopt its parent's hold.
  - Each refusal names its lock kind.
  - A release removes only the caller's own lock.
  - The lock runners share one parameter order (#3121).
- **API consistency (#3088):**
  - q:
    - scalar formulas refuse a side other than ±1;
    - argument order and parameter names aligned;
    - US spelling.
  - ETL: one wording for refusals and lookups.
  - CLI and MCP:
    - `job runs stop` exits 0;
    - `deploy push --keep` asks first;
    - `ok` tracks the exit code;
    - `--json` and `dry_run` on every state change;
    - one wording for unknown-name refusals (#3121).
  - Column renames that need data migrations are left open.
- **CLI output:** one coloring rule, the log highlighter's. It resolved 69
  inconsistencies in the attached backfill plan and in related output (#3119).
- **Sidecars:** `pagerduty` sends Events API v2 triggers and resolves from
  declared rules, with dedup, retries, storm collapse and a dry run (#3103).
- **Docs:**
  - README rewritten as a concise landing page (#3110), with a containment
    diagram that badges each layer's parts (#3112, #3113).
  - Hover text and links on every diagram on the docs site (#3115, #3117).
  - The end-of-day `.Q.gc` guide removed.
  - The Pages deploy waits for its artifact (#3120).

**Files changed:** 365 files changed, 7035 insertions(+), 2636 deletions(-),
over 138 commits.

## stable/2026-12-01

**Overview.** This release adds order-level execution data on crypto: a FIX
drop-copy recorder, a child-order lifecycle, and order latency per venue. Each
has run as live processes on real recorded books from two venues. It also adds
two measure families (volatility and execution benchmarks), a coordinator for
every HDB write, offline compression, and a replay harness. A lean pass over the
docs is included.

**Changes by area**

- **Order data, crypto first:**
  - FIX drop copy into `order_events` (#3096): a declared-dialect parser,
    Kafka/file/synthetic feeds and a backfill twin.
  - `order_lifecycle` per child order (#3096), with violations counted and
    `.qf.exec.parent_rollup`.
  - `order_latency` histograms per venue (#3097): hourly bars, missing and
    negative stamps counted.
  - Synthetic drop copy stamped at receipt time when a book has no venue time
    (#3098).
- **Market and execution measures:**
  - 52 volatility measures (#3071) and 37 execution benchmarks (#3072). Each has
    live jobs, twins and a daily fit.
  - The two families share one API (#3073, #3075).
  - The base-port gap is widened to 200 (#3070).
- **HDB maintenance:**
  - Lock waits are reported, and compression locks per partition (#3077).
  - Exclusive holds plus scoped claims, with sym as a leaf mutex (#3078).
  - TorQ's WDB savedowns and end of day are fenced into the coordinator (#3079).
  - `uqs data compress --offline` compresses in a local q process, with a
    journal, resume and recovery (#3086).
- **Backfill:**
  - `on_conflict fill` patches incomplete rows and keeps complete ones, for
    markouts whose books arrived late (#3089).
  - `uqs data check` guardrails can be waived with `--override`/`--reason`
    (#3066).
- **Replay:** `uqs data replay --from-hdb` replays HDB tables into a test stack
  at a chosen speed (#3095).
- **Flow segmentation:**
  - Market-state features, real-time assignment, drift and a daily refit,
    statistics jobs and MCP tools (#3043-#3062).
  - 44 bug fixes (#3068) and 11 logic fixes (#3082).
- **Crypto markouts:** a synthetic cross per venue, and one reference across
  USDT/USD/USDC (#3057).
- **Sidecars:** `kdbx_vs_peachq` times 34 q cases across KDB-X and each PeachQ
  build, and checks the answers agree (#3100).
- **Docs and conventions:**
  - A lean pass over 55 docs, with a dozen factual fixes (#3081, #3084).
  - US spelling everywhere (#3090).
- **Tooling:** PeachQ pinned to v0.92.20261125 (#3048), qlinter v0.42.0 (#3055),
  and `ship.sh` and CI fixes (#3040, #3050, #3059).

**Files changed:** 370 files changed, 37656 insertions(+), 4377 deletions(-),
over 56 pull requests.

## stable/2026-11-28.1

**Overview.** A follow-up to stable/2026-11-28 on a commit where every check is
green, including the whole-suite coverage run that had failed since #3022. It
adds flow segmentation on the crypto runtime, a `uqs stop` that stops everything
it started, and `sort.csv` generated from the sort declarations.

**Changes by area**

- **Runtimes (`python/uqs/src/uqs/model`).** A one-profile runtime now includes
  the bounded workers that are twins of its jobs or whose declared `reads` it
  holds, so the crypto runtime runs flow segmentation and public-trade markout
  backfills over its own recorded HDB, on demand and outside the licence budget;
  `.qetl.job.bounded.define` takes an optional `reads` key (#3032).
- **`uqs stop` (`python/uqs/src/uqs/stack`).** A bare `uqs stop` stops every
  running process of the stack, including ones started by name after it, and
  names each; `stop <name>` and `restart` are unchanged and other stacks are
  never touched (#3033).
- **TorQ config (`scripts/generate`, `scripts/torqconfig`).** `sort.csv` is
  generated from the plant's sort declarations and checked in the hooks; attach
  still appends only an attached table's rows to a stack's own file, through the
  same code (#3035).
- **Testing.** `test_every_suite_runs_isolated` checks the runner's behaviour
  rather than comparing it by value, so it holds under the coverage-map run;
  `tests/q/coverage_map.txt` is regenerated (#3038).

**Files changed:** 29 files changed, 2174 insertions(+), 749 deletions(-)

## stable/2026-11-28

**Overview.** Markout references grew most: rule-table reference regimes,
declared transform columns and stored conditions, consolidated-book,
venue-weighted and anti-spoof mids, plus a reference-price job, public crypto
trades with markouts, and flow segmentation by markout curve. Several markout
correctness and memory fixes landed with them, along with a framework-wide query
log, string unique ids, and lock and deploy safety fixes in `uqs`. Ten q
notebooks now walk through the framework by running it.

**Changes by area**

- **Markout references (`src/etl/core`, `src/etl/transforms`).** A rule table
  chooses the reference sources and mid method per instant, and a rule's max_age
  is checked against what the spec's read can honour (#2996). Transforms declare
  the columns they read, conditions are answered by a stored pointer, and search
  keys come from the declared sort (#3000). New combines: consolidated micro and
  VWAP (#3002/#3019) and parameterised `venue_wmean` and `anti_spoof` mids,
  whose trade windows never cross midnight or use the wrong clock (#3017).
- **Markout fixes.** The median combine skips null venues, a variant's mid is
  its combine's, and a stale longer than max_age is refused (#3003-#3005). The
  search no longer decodes every equality-key column in full on each call
  (#3027). Live horizon jobs score a fill made before the first book once past
  the grace, as the backfill does (#3015), and key events by an md5 guid instead
  of an interned symbol (#3016).
- **New jobs and analysis.** A reference-price job writes reference mids from
  market data by time regime, with trailing windows and an output interval
  (#3009). Public crypto trades enter the plant with markouts at every horizon
  (#3013). Flow segmentation fits declared entity, feature, window, model and
  label parts on the past and assigns forward, using `lib/ml` k-means (#3014).
- **Plant schema.** Unique ids (`fill_id`, `exchange_fill_id`, `request_id`) are
  strings, stored partitions are migrated, and symbol id columns are refused
  (#3010). `crypto_book` declares its on-disk order as sym, venue, time (#3006).
- **Query log.** Every query the framework runs can be logged as readable qSQL
  behind one switch, via vendored unparse (#3001); the captured log now rethrows
  errors, and text that is not runnable qSQL is no longer labelled as qSQL
  (#3028, #3029).
- **`python/uqs`.** Stale-lock breaking goes through a tombstone and judges a
  holder by host and pid space (#2986); deploy, remote upload, clean, receiver
  stop and data sample lock hazards fixed (#2978-#2985). New `uqs cron`
  schedules uqs commands with explicit time zones (#2987), and `uqs-mcp` derives
  its tools from the CLI command tree (#2988). `connector start` for crypto
  writes the book-depth key current connectors accept (#3007).
- **Testing and CI.** Pre-push hooks are lighter and test records are kept per
  worktree; master's red CI opens an issue and closes it when green; the PeachQ
  lanes are green again, and pull requests run the scoped test suites again
  (#3018). The test runner fails a suite that leaves a log switch changed
  (#3031). A pre-merge check installs and loads every sidecar bundle against the
  tree (#3025), and a sidecar example's stale column was fixed (#3024).
- **Notebooks (`scripts/examples/notebooks`).** Notebooks 01-03 cover the quant
  library, books and execution, and the pipeline in one process; 04-10 cover
  markouts, reference search, the consolidated book, reference prices, the query
  log, flow segmentation, and venue-weighted and anti-spoof mids.
- **Docs and skills.** Documented an end of day interrupted in `.Q.gc[]`; the
  developer skills put `uqs job new` scaffolding first.

**Files changed:** 345 files changed, 22352 insertions(+), 1945 deletions(-)

## stable/2026-11-26

**Overview.** One attached-backfill defect fixed and the q linter pin moved from
v0.36 to v0.41. An attached backfill whose window ends exactly where the active
TorQ partition begins is now admitted instead of refused with the whole UTC
date.

**Changes by area**

- **Attach (`python/uqs/src/uqs/attach`).** Writer coordination now checks a
  backfill's exact `[from, to)` windows against the active native partition, not
  only the UTC dates they touch (#2974). On a stack rolling at 17:00 Toronto,
  the completed `[00:00, 22:00)` part of a UTC day is admitted; a window one
  microsecond past the roll, or a whole `--date` crossing it, is still refused,
  and the refusal names the boundary. Missing or inconsistent windows fall back
  to the whole-date fence, and `--skip-eod-fence` does not lift it.
- **Tooling.** qlinter is pinned to v0.41.0 (#2973, via v0.37-v0.40), which
  carries about 1,000 fixes from two bug hunts; the tree still lints with no
  findings. The q test-impact selector's test expects 0.41.0's reading of a name
  built from a namespace prefix as a dependency on that namespace.

**Files changed:** 12 files changed, 221 insertions(+), 27 deletions(-)

## stable/2026-11-23

**Overview.** Three days of fixing the job workflows end to end: two defect
trains over the job framework (77 issues), a review of how jobs are created,
installed, attached and backfilled (54 issues), and two long-open defects in
`uqs clean` and the bundled-TorQ push. The q linter pin moved from v0.22 to
v0.36, and the tree lints with no findings on it.

**Changes by area**

- **Attach (`python/uqs/src/uqs/attach`).** Every IPC call ends within a bound
  (#2902). A second attachment of one publisher no longer closes the start gate
  for a verified one (#2904); a schema-file write whose answer was lost is
  settled from the file, so `remove` cleans it up (#2905, #2908); hosts in
  another domain are other machines, and sort and HDB readers are asked at their
  listed host (#2906, #2907). Shared schema files and sort.csv are locked per
  file (#2909), preflight checks the directory a file is replaced in (#2910),
  sort.csv is read as TorQ reads it (#2914), and segmented HDBs and gzipped logs
  count as published history (#2913).
- **Creating and removing jobs (`scaffold/`, `cli/job/`).** Fresh backfill and
  horizon scaffolds pass the plant-tables gate (#2915, #2944); `job new` exits 1
  when regeneration fails, takes a lock against a concurrent run, wraps long
  profile tuples and refuses a profile past its connection budget (#2916, #2917,
  #2919, #2921). `job remove` refuses a producer another job reads and a job a
  bundle installed, and takes a scaffold's leftovers when its file is gone
  (#2923, #2925, #2945).
- **Backfills.** A forced write is audited before it runs (#2928); a clipped
  range ends `not_complete`, a leftover stop file stops nothing, and `job runs`
  reports stopped, forced and receiver runs truthfully (#2929, #2930, #2950).
- **Declarations and streaming jobs (`src/etl/core`).** Every define verb checks
  its name, form and values the same way; a differing redeclaration, a dotted
  job name or an output that does not fit its plant table is refused at define,
  and a subscription to a table the tickerplant lacks names the job and the
  table (#2933, #2934, #2935, #2953, #2954).
- **Operations.** `uqs clean` refuses while the stack runs and `--match logs`
  leaves the tickerplant logs (#2742); a bundled-TorQ push refuses the starter
  pack's demo logins without `--override accept-demo-logins`, and every push
  refuses root (#2739). `config set` refuses a port another process holds
  (#2927).
- **Linting (`.qlinter-version`).** Pinned at v0.36.0 (#2957); five loops append
  in place.
- **Guidance (`docs/`, `.claude/skills`).** Nine places where the job guidance
  named commands, options or numbers the code does not have were corrected
  (#2936-#2942, #2955, #2956).
- **Files changed:** 274 files changed, 9440 insertions(+), 1591 deletions(-).

## stable/2026-11-20

**Overview.** A week of making attached data honest about what it keeps, of one
way to run a job once, and of moving the q linter from v0.16 to v0.22. The
PeachQ pin moved to v0.92, which loads nested contexts and partitioned HDBs, so
the tree dropped its PeachQ workarounds. The tree now lints with no findings,
after every finding of q-lint 0.21 was checked and the real ones fixed.

**Changes by area**

- **Attached data (`python/uqs`, `scripts/hdb`).** A runtime-only attachment and
  a durable one now behave as they say: `--replace` replaces only what was given
  and is refused while a backfill or its publisher runs (#2758, #2760, #2762); a
  re-run on a lost registration is refused (#2765, #2761); an HDB pin is held to
  every wdb it came from, with `--repin-storage` (#2767); stops kill only a
  publisher the attachment registered (#2757); restart-safety is judged from the
  blocks that define a table (#2759, #2763). Attachment blocks are kept out of
  the vendored starter-pack tables (#2801).
- **Jobs (`src/etl`, `uqs job`).** `--once` is one option across job kinds, run
  through the new `uqs job run JOB`, with q runners that report an outcome
  (#2798). `uqs data sample` builds a row-limited, re-enumerated rehearsal HDB
  (#2812). `uqs exec -- debug` is gated as a start (#2756).
- **PeachQ v0.92 (`scripts/peachq`, `src/etl/core`).** The HDB writer, seed,
  fill, alter and compress take the KDB-X path; nested contexts are no longer
  flattened and `scripts/peachq/init.q` is gone; the known-gap lists shrink to
  what v0.92 still cannot do (#2794).
- **Linting (`.qlinter-version`, `.qlinter.toml`, `src/`, `tests/`).** The pin
  moved through v0.16.0, v0.17.0, v0.17.1, v0.21.0 and v0.22.0 (#2791, #2796,
  #2810, #2816, #2818). Every mixed-precedence infix line is parenthesised
  (#2814). Dead stores, `l` locals and redundant parentheses were fixed, and the
  rules this tree does not follow are ignored with reasons (#2816); QP006 is
  back on now that it reports only rank-2+ juxtaposition (#2818).
- **CLI layout (`python/uqs/src/uqs/cli`).** Modules are grouped into
  subpackages by command group (#2800), and six modules are back under the
  400-line budget (#2788). Files can be pushed into a target's `shared/config`
  through the frontend API (#2786).
- **Tests and CI.** The live_stack and release lanes are fixed: log.q's
  proc_name trap, stale stack tests and a reverse-order leak (#2808); the ODBC
  parity run fails or skips instead of hanging a push (#2792); the dry-run walk
  keeps the data compress case off a running stack (#2802).
- **Agents and skills (`.claude/`).** The uqf-developer skill and agent were
  added, with torq-developer, and the uqf-framework skill folded into it (#2804,
  #2806).

**Files changed.** 565 files changed, 14748 insertions(+), 3682 deletions(-).

## stable/2026-11-13

**Overview.** Four days of hardening what uqs does to a remote target and how
jobs run. Deploys got an owner-checked lock, a free-space floor and a safer HDB
alter. Jobs can now declare which q they run on, sidecar bundles are kept out of
development checkouts, and the stop path became one policy. The scripts tree was
reorganised by purpose, and the PeachQ pin moved to v0.91.

**Changes by area** - **Deploy and HDB (`python/uqs/src/uqs/deploy`,
`scripts/hdb`).** The deploy lock is released or broken only while its owner is
the expected one, and rollback beats through its steps (#2741). Push refuses a
target below a free-space floor and warns when no `keep` is set (#2743).
`hdb/alter.q` holds the HDB write lock on whichever host it writes (#2740).
Housekeeping registers its HDBs once (#2714). - **Jobs and the ETL framework
(`src/etl`).** - A job may declare the q interpreters it runs on, and
`uqs start` and `deploy push` refuse any other (#2747). - A transform logs
`rows_in` as a scalar total (#2750). - Streaming declarations are stored
normalised (#2657), and readiness derives from the resolved io manager (#2658). -
`.qetl.venue` owns which market an execution belongs to (#2650, #2651). -
posbook seeds its mid history from the HDB after a restart (#2460). - Ledger
writes fork a shell once or twice instead of five to seven times (#2729). -
**Stopping and attached backfills.** There is now one stop policy for every stop
path (#2689, #2688). `uqs job runs stop` and `--kill` stop an attached backfill
(#2690), and a bounded run stops cleanly with a stop file (#2679). `--follow`
was added to attached backfills (#2677), and `--trace` traces live jobs' source
queries from startup (#2675). - **Sidecar bundles.** Installing a bundle into a
development checkout is refused (#2732), and a Claude hook blocks it (#2731). A
design note covers loading installed bundles from an overlay outside the tracked
tree (#2733). - **Scripts and tooling (`scripts/`).** `scripts/` is regrouped by
purpose: `deploy`, `hdb`, `jobs`, `peachq` and `bench` (#2704--#2713). There is
one KDB-X attestation command, more gates moved under `check.py` (#2706), and
the CLI redesign's old spellings are retired (#2649). - **Interop.** uqf vendors
its own `odbc.q` over KX's `odbc.so` (#2508). Databento rows go through ACCEPT_Q
(#2698), and cwd-relative loads are taken out of `src/` and gated (#2653). -
**Docs and agents.** The guides were restructured: `uqs.md` became six pages and
deploy/attach were cut to a third. A `security-auditor` agent was added for what
runs on a target host. - **Pins.** PeachQ is now v0.91, which closes 30 known
gaps (#2717), and q-lint is v0.14.21 (#2727).

- **CLI: old spellings removed (#2752).** The 85 old spellings stable/2026-11-09
  shipped are gone, including `uqs list ...`, `uqs job receive`,
  `--dry-run`/`-n` on the `data` and `target adopt` commands, which now show the
  plan by default and write only with `--apply`, and the renamed `deploy`,
  `data`, `job` and `setup odbc` options. A few refuse and name the new
  spelling.

**Files changed:** 643 files changed, 14725 insertions(+), 13418 deletions(-).

## stable/2026-11-09

**Overview.** Eleven days, about 300 merged PRs and 1,255 commits. The bulk is
correctness: three bugfinder merge trains (#2377-#2454, #2455-#2507,
#2514-#2636) plus a 44-PR train fixing ETL durability, locking and source edge
cases (#2302-#2337). Alongside: a cross-asset markout core (FX, crypto, equity),
HDB compression on TorQ's `.cmp`, a CLI and frontend API that say each thing one
way, and a Compare view / `uqs data diff`.

**Changes by area**

- **`src/etl` and `tests/q`:** markout contract, core transform and FX/crypto/
  equity domains with bounded twins (#1923-#1936, #1981); markouts run as-of
  against mapped market_data, never copied (#2288); compression policy
  generating TorQ's compressionconfig.csv, housekeeping on a schedule,
  write-time mode (#2146-#2155); declared log channels (#2274, #2279); backfill
  fenced on TorQ's end of day, resubscribe after tickerplant restart,
  quarantined unreplayable batches (#2186, #2195, #2201, #2214); cryptorust
  Kafka book snapshots (#1495).
- **`python/uqs`:** one vocabulary, exit-code set, confirmation model and
  `--json` key contract (#1855-#1893, #2122, #2226, #2229); every bypass is
  `--override NAME --reason`, credentials off the command line (#1852, #1853);
  `uqs data compress`, `data diff`, `data migrate --reset-empty`, `job check`,
  `target tunnel plan|check` (#2147, #2033, #2251, #1851, #2030).
- **`python/uqf_frontend` and `web/`:** Compare, Services and Settings views,
  SSH file browser and uploads, prepared Plotly charts, trusted-proxy identity
  with Casbin policy, inspection mode, one API error shape and naming per fact
  (#2029-#2046, #2104-#2111, #2238, #2255); modules split by area (#2168).
- **`lib/`:** vendored kdb-fix-adaptor and patmok/unparse; every vendored tree
  held to its recorded upstream (#2157, #2292).
- **`scripts/` and CI:** registries, environment tables and CLI choices derived
  from their authorities (#2170, #1893); owner-only PRs enforced; qlinter
  v0.14.20 pinned; PR test suites moved to master and nightly (#2167).
- **`docs/`:** derived facts no longer restated; generated environment tables.

**Known issue:** master CI's PeachQ Python lane fails
`test_cli_activity.py::test_an_out_of_range_limit_is_refused_not_clamped` (ANSI
colour in the error output breaks a plain-text match).

**Files changed:** 1557 files changed, 227913 insertions(+), 21518 deletions(-)

## stable/2026-10-29

**Overview.** Eight days, 145 merged PRs. The headline: the uqs CLI redesign
(#1738), which gives every command one grammar - noun first, the thing acted on
positional, one meaning per option, a fixed verb vocabulary - with the old
spellings kept as hidden, logged aliases for one release. Also: `QCMD` as the
only interpreter variable, deploys built from content-addressed bundled
runtimes, attaching to and backfilling a TorQ stack on another machine, and CI
cut from about ten minutes to under two.

- **Breaking: `QCMD` is the only interpreter variable (#1753).** Which q it is,
  KDB-X or PeachQ, is asked of the binary. `UQF_Q_IMPL`, `UQF_PEACHQ` and
  `UQF_PEACHQ_REASON` are refused by `uqs`, `scripts/test.py`, pytest and
  deploy's preflight, each naming its replacement. `deploy.env` now writes only
  `QCMD` and `QHOME`: **a release deployed before this sets the removed
  variables, so redeploy it.** Unset them in your shell.

**Changes by area**

- **`python/uqs` CLI (#1727-#1740, #1768):** `uqs clean`, `status`,
  `data check`/`data alter` (scoped HDB maintenance, #1755), `config show`,
  `deploy check`, `deploy component build`, `start --follow`, `exec`, connector
  restart/logs, every noun owning its `list`, positional `PROC`/`JOB`, one time
  range (`--from/--to`, `--date`, `--last`), `--json` everywhere, and one safety
  vocabulary (`--dry-run/-n`, `--yes/-y`, `--override NAME --reason`). Deploy
  commands take a `TARGET`; `--host` is `--ssh` and `rollback --to` is
  `--release`. A test over the Typer tree holds the conventions, with no
  exceptions left.
- **Deploy (#1557, #1646, #1713, #1756):** layered configuration, recorded
  policy overrides, bundled TorQ, PeachQ and Python runtimes, an offline
  installer with a host contract, the frontend carried prebuilt, and
  `uqs target set/unset/rename/edit/log/revert/adopt` as validated, atomic
  changes. `uqs query --target` tunnels to a deployed target.
- **Remote stacks (#1650, #1651, #1717, #1746, #1760):** attach a local
  publisher to a stack on another machine, extract a backfill there and commit
  it through the stack's own writer, and start the receiver from an approved
  contract rather than a worker. Receivers no longer leak.
- **`src/etl`, scaffolding:** about forty `uqs job new` refusals for scaffolds
  that would previously be written broken (#1566-#1602), Kafka fixes (offsets,
  provenance, retention), and refusal of bad book data (#1501-#1503).
- **CI and tests:** four balanced Python shards, parallel PeachQ suites, q
  suites selected from qlinter's dependency graph, a blocking KDB-X attestation
  whose q-coverage is scoped to the modules a change reaches (#1719), and
  `scripts/dev/ship.sh` to merge a PR. qlinter pinned at 0.14.17.
- **`docs/`, `.claude/`:** the guides, reference, skills and agents brought in
  line with the new CLI spellings and `QCMD`.

**Files changed:** 608 files changed, 49473 insertions(+), 5667 deletions(-)

## stable/2026-10-21

**Overview.** A week of work, 59 merged PRs. The headline additions: attaching
uqf jobs to an existing TorQ stack, including attached backfills; native Kafka
ingestion in q (KX kfk) with per-topic decoders; and a wide crypto book table
decoded from cryptorust's Kafka feed. Also: the quant library consolidated into
seven `.qf` domains, test suites organised under `.qt`, new markout, liquidity
and order-quality jobs with bounded twins, and a long run of bugfinder fixes.

**Changes by area**

- **`src/etl/core`:** Kafka ingest, topics, decoders and diagnostics: an
  envelope table, dedup on (topic, partition, offset), dead letters, and offsets
  committed only after their rows are published. Horizon `ready_on`/`retain_by`.
  Fixes: a replace write confined to its own partition, the clip rounded down to
  the bar edge, `max_age` 0Wn, zoned dates refused, rolling eviction on the
  grid, and the carry replay.
- **`src/etl/streaming`, `transforms`, `workers`:** `kafka_feed1`, `kafka_flow1`
  and `crypto_book_decoder1` (`crypto_book_snapshot`). fx_markout long and wide
  plus bounded twins, a one-minute book liquidity job, and the order-quality
  series and its twin. Bounded outputs take their shape from the plant.
- **`src/` quant library:** seven PeachQ-native `.qf` domains with one-level
  `\d` everywhere. Fixes: cross attribution with non-canonical syms,
  `.qdesk.apply_fills` refusing null fills, and `cross_pairs` excluding pairs
  that are quoted directly.
- **`python/uqs`:** `uqs job attach`/`detach`/`list attachments` with a plan,
  preflight, verify, rollback, auditable overrides and a start gate. The CLI is
  regrouped; `deploy history`; connection-budget planning for monitor1.
- **`tests/`, `scripts/`, CI:** test suites under `.qt`, found by discovery.
  Closed CI and hook gate holes, a diagram port-label gate, and qlinter findings
  in our own q cut from 105 to 4.
- **`lib/`:** vendored KX ml 4.1.0; HDB repair through KX dbmaint.
- **`sidecars/`, `docs/`:** Kafka example and crypto example bundles, a
  cryptorust Kafka books guide, and the attach workflow documented.

**Files changed:** 1212 files changed, 156517 insertions(+), 17864 deletions(-)
(702 files and 52804 insertions outside the vendored `lib/`).

## stable/2026-10-14

**Overview.** Four days of bug and architecture fixes, 101 merged PRs. Most
close bugfinder findings in the pipeline framework, the quant library and the
desk frontend, each with a regression test that failed before the fix. New work:
a rolling-window job kind, one-second crypto book snapshots, a shared as-of
enrichment helper, offline HDB migrations and a TorQ recovery contract.

**Changes by area**

- **`src/etl/core`:** rolling-window job kind with fill/reject rates;
  `.qasof.lookup` and `.qetl.enrich` for event-time marking; sources may declare
  `complete_through`; coverage now means written, with a separate readiness
  watermark. Fixes to keyed HDB fast paths, out-of-window replace refusal,
  unaligned bar ranges, carry across end of day and the carry-cap restore error,
  plant-day recovery, and `.qetl.tick.reset` forgetting the closed day.
- **`src/etl/streaming`, `workers`, `transforms`:** posbook marks each fill as
  of its own time; markouts, eq_orderbook and alert_sink no longer duplicate or
  drop rows on refill or restart; stable FX `fill_id`s; crypto shards readable
  while the recorder runs; bounded workers take their output shape from the
  plant.
- **`src/market_data`, `pricing`, `portfolio`, `execution`:** one crossed-book
  rule (`.qbook.crossed_top`, price and size); `sweep_price` uses only usable
  levels and reports `levels_used`; GK zero variance, `vwmp_skew`, OFI
  autocorrelation, volume buckets and one flat-position tolerance fixed.
- **`python/uqf_frontend`, `web/`:** timestamps and timespans carried to the
  nanosecond, infinities as infinity; request bodies and ops rows held to the
  API models, unknown fields refused, lifecycle requests must name processes.
- **`python/uqs`, Airflow provider:** status-file states and liveness from one
  q-derived source; `uqs gaps` refills aligned to the bar grid and the
  microsecond; backfill flags no longer outranked by env; migrate takes the HDB
  lock through q; deploy builds compose `hdb_shape` from the staged tree.
- **Gates and tooling:** qlinter pinned at v0.14.14 with tree-wide cleanups;
  four CI gate holes closed; hook and attestation scopes tightened;
  reverse-order test isolation fixed.
- **`docs/`:** diagrams and prose caught up with the merges; TorQ appendix added
  to the presentation.

**Files changed:** 331 files changed, 15269 insertions(+), 2077 deletions(-).

## stable/2026-10-10

**Overview.** Five days of pipeline-framework hardening, two new streaming job
kinds (horizon, bars), carried stream state and remote deployment. Most of the
work closed architecture and bug findings: data that could be lost, duplicated
or served stale now fails loudly or is handled, each with a regression test.
KDB-X runs are now recorded against the exact tree they passed on.

**Changes by area** - **`src/etl/core`:** - New job kinds: horizon jobs
(`.qetl.job.stream.at_horizons`), time bars, and stream state carried across
days by the shell (`carry`, exact on restart via `carried_to`). - Data safety: -
backfill writers take a per-HDB-root lock; - a torn tick log is cut back on
reopen; - a remote plant replays its log to a restarting job; - fixture coverage
no longer satisfies live runs; - HDB reload debt is kept until every running HDB
acknowledges it; - reaction outcomes are scoped by partition and release; -
durable ledgers are type-checked. - Declared recovery for stateful jobs
(`replay` or `ephemeral`). - Keyed backfills append new keys instead of
rewriting the day (about 8x faster). - A source no longer declares a destination
(`target`). - **`src/etl/streaming`:** `last_value`, `alert_sink` and
`flink_vwap` jobs added. One per-market price rule (`.qmicro.price_rules`) is
shared by `posbook` and `last_value`. `market_data` withholds bad levels, future
stamps and per-venue stale books at its publish check. - **`src/market_data`,
`src/pricing`:** one level-validity rule (`.qbook.level_ok`), one
book-transition rule under the OFI family, fixes to VPIN buckets, the
large-trade threshold, empty-sym results and `cross_ref_price_at`, and
settlement calendars per pair (`settle_via`). - **`python/uqs`:** - remote
targets (`uqs --target`); - deploy push, rollback, soak and prune; -
`uqs logs --channel`; - a sidecar bundle scaffold. - Fixes: rollback stops
exactly what it started, process overrides refuse shell metacharacters, and pid
identity is checked in a fixed locale. - **`python/uqf_frontend`:** `/coverage`
reads the persisted ledger on the gateway, guid filters work, and
`require_coverage` honours the access policy. - **`scripts/gates`, CI:** - KDB-X
attestation (`scripts/dev/attest_kdbx.py`, advisory CI check); - registry-enlist
and q module-size gates; - the PeachQ lane runs the whole suite against recorded
gaps; - qlinter pinned. - **`tests`:** about 2,560 KDB-X qUnit tests, plus
multi-process tests for remote replay, synchronous publish and the plant's day
roll. - **`sidecars/mockups`, `.claude`:** a mock-data bundle, plus a uqf
framework skill and new agents.

**Files changed:** 659 files changed, 57012 insertions(+), 9390 deletions(-)

## stable/2026-10-05

This snapshot covers 147 commits since `stable/2026-10-02`. Four review rounds
drove most of it: bug fixes, operability (run identity, uptime, runbooks,
write-API protection), and backfills that can be traced and interrupted safely.
Streaming gained polling feeds, and the quant library FX settlement calendars.

### ETL framework (`src/etl/`)

- **Backfills:**
  - run modes (validate, plan, dry-run, run), and TRACE logging of every query,
    correlated by worker, run and window;
  - staged keyed HDB writes, recovered after a kill, and durable cursors and
    checkpoints (#633);
  - one run phase (#610), split window stages (#618), and one bounded worker per
    process.
- **Reactions:** outcomes are recorded durably, and owed reactions are re-fired;
  a run that leaves some owed ends `partial` (#632).
- **Status and streaming:** the status file carries `pid`, `host` and `run_id`,
  and the Airflow sensor matches its own run. Streaming uptime feeds `uqs gaps`.
  Polling feeds come with `uqs stream preview`, and microstructure analytics are
  checkpointed (#332).
- **Other:** the `local` HDB transport, the HDB markouts backfill, UTC zone
  offsets, and refusing ambiguous numbers.

### Quant library (`src/`)

- **FX:** settlement calendars, broken dates, swap valuation and quote
  conversion; one pip rule (`.qccy.pip_factor`).
- **Fixes:** cross prices, flat books, VaR rounding, stale quotes and opposing
  lots.

### CLI, frontend and Airflow (`python/`, `web/`)

- **`uqs`:** `summary --sort` and `-i`, `graph`, `run show` with the resume
  command, and `backfill --wait`.
- **Frontend:** the catalog error and Start Backfill are fixed; the write API
  needs a token and an allowed host; connections are reused; API types are
  checked against the models.

### Docs, CI and tooling

- **Docs:** a "when it breaks" runbook, a markouts page, and quant conventions.
- **CI:** PeachQ is built from a pinned commit. New
  `production-readiness-critic` agent. Master's KDB-X suite is green again
  (#683).

247 files changed, 15098 insertions(+), 2026 deletions(-)

## stable/2026-10-02

This snapshot covers 13 commits in 13 merged PRs (#563, #569--#580) since
`stable/2026-10-01`. Three external reviews (`data-platform-critic`,
`architecture-basher`, `software-architect`) drove most of it: fixes to data
that was lost or corrupted on restarts, crashes and replays; CI that now blocks
on q tests; and records that were copied or generated by hand, replaced by
single sources registered at load.

### ETL framework and streaming (`src/etl/`)

- **Stream jobs restore their state at start (#575).**
  - **One start sequence:** a single `.qetl.job.stream.start` is used by both
    runners.
  - **Opt-in replay:** a job can replay the day's log before going live, with
    its output muted during the replay.
  - **Bugs fixed:** `posbook1` no longer restarts with positions at zero, and
    `kafka_flow1` no longer loses rows that arrived while it was down. Verified
    on a running stack.
- **Reactions replace their window's output (#571).** `rebuild_positions`
  appended, and doubled positions when a range was re-run.
- **An interrupted backfill's HDB partitions are finished (#572).** A re-run now
  sorts them and sets `p#sym`, instead of leaving them unsorted.
- **Ledger files survive a crash mid-write (#574).** They are written to a temp
  file and renamed, with a `.bak` fallback. Breaking a stale lock can no longer
  free a live one.
- **The job graph reads streaming jobs from q (#570).** Backfills no longer
  appear twice in it.

### Single sources instead of copies

- **Plant table schemas (#577, #579).** They now live in
  `src/etl/plant_tables.q` and are looked up through `.qetl.plant`. All 23
  hand-written copies across 12 job files are gone, and a test refuses new ones.
- **`docs/man.q` reads the qDoc comments at load (#580).** It shrank from 3,233
  lines to 202, and its generator, hook and CI check are gone.

### Quant, metadata and tooling

- **Metatable names start with `meta_` (#563).**
- **kola reaches q on `localhost` with a timeout (#573).** This fixed the 8
  `kola_ipc` tests and `uqs summary`'s heartbeat check.
- **A new `data-platform-critic` agent (#569).**

### CI

- **q tests now block merges (#576).** CI runs the 17 quant suites that pass on
  PeachQ (495 tests), and any failure fails the build.
- **The PeachQ checksum is re-pinned (#578).** Upstream had rebuilt v0.88.

127 files changed, 2,225 insertions(+), 4,026 deletions(-).

## stable/2026-10-01

This snapshot covers 67 commits in 56 merged PRs (#485--#567) since
`stable/2026-09-25`. Most of the work went into the ETL framework, which gained
conflict handling, a run ledger and reactions, and into `uqs`, whose commands
were regrouped and gained a gateway-routed `query`. Master's q-unit and
q-examples lanes are green again.

### ETL framework (`src/etl/`)

- **`on_conflict`** sets what a backfill does with a row that is already there:
  `upsert` (the default), `replace`, `ignore`, `append` or `fail`, checked per
  HDB date partition. Workers whose transforms rename key columns declare a
  `target_key`.
- **`etl_runs`** records every run's range, window width and counts.
  `uqs run status|list|show|audit` reads it back.
- **Reactions** are the first triggered jobs: `rebuild_positions` runs on
  `demo_deals`, and `uqs job new --triggered-by` scaffolds new ones.
- **Backfills** reload the HDB as each day finishes, retry the source query,
  release their locks on every exit, and treat an idle run as a success.
- **New workers:** a bounded DuckDB worker for cryptorust's recorded crypto
  capture, and a headless backfill runner that makes ODBC reachable on macOS.

### Quant and metadata (`src/`)

- **`.qmeta`:** collected rows carry a definition fingerprint that `refresh`
  enforces. `.qmeta.reconcile` compares observed row counts with the coverage
  ledger's `rows_published`.
- **`.qdqc`** reports a one-sided quote as `one_sided`, not as a crossed book.
- **`execution`** gains `venue_quality` as an abstract method.

### `uqs` (`python/uqs/`)

- **Commands regrouped** under `job`, `feed`, `data`, `config` and `run`. The
  MCP server now ships as `uqs-mcp`.
- **`uqs query`** defaults to the gateway, routes expressions through
  `.gw.syncexec`, and prints results as q's console does, including answers from
  the gateway.
- **Environment:** `uqs` loads `.env` and `.envrc` into every process it starts.
  `.envrc` goes through direnv, so it must be approved with `direnv allow`.
- **Logs:** `uqs logs -f` follows a process across restarts.

### Interpreters, tests and docs

- **PeachQ** is supported opt-in (`UQF_Q_IMPL=peachq`), and CI runs the `docs/`
  q blocks on it.
- **Fixed on master:** HDB keyed writes on KDB-X (`-9!-8!` does not copy a
  splayed table), empty windows refused by the type check, and stale `@eg`
  examples.
- **Environment variables** now follow one convention: `UQF_ROOT`,
  `UQF_SCRIPTS`, `UQF_STATUS_DIR`.

226 files changed, 12,326 insertions(+), 2,285 deletions(-).

## stable/2026-09-25

This snapshot covers 133 commits in 49 merged PRs (#431--#484) since
`stable/2026-09-24`. 352 files changed, +21,300 / -12,801 lines. Two threads
dominate: the ETL namespaces were consolidated into one hierarchy, and the four
test lanes that had been red on master are all green again. Alongside those, the
tree gained a Kafka subscriber, a DuckDB backfill and tickerlog replay.

### Namespaces --- one hierarchy, and it is a breaking rename

- **`.qsub.<job>` is now `.qpipe.job.<job>`**, `.qstream` is `.qetl.job.stream`,
  and the old `.qpipe` TorQ adapter is `.qtorq`. Every job, test and doc moved
  with it; the README says what each name became.
- **Names converged on TorQ's vocabulary**, in this tree's snake_case: one
  spelling per argument concept (`table_name` for a symbol naming a table,
  `decl` for a declaration dict, `as_of`, `range_from`/`range_to`), and one verb
  for declaring a block (`define`/`defined`/`def`). `.qcfgaudit` became
  `.qaudit`.

### `src/` (66 files, +2,414 / -1,556)

- **Kafka:** `kafka_flow1` consumes a topic through an external Python consumer
  and deduplicates on each record's `(partition;offset)`, so a broker redelivery
  cannot show a trade twice. The offset commit sits *after* the publish,
  deliberately --- a duplicate is detectable, a lost row is not.
- **Backfills** write straight into the HDB partition of each row's own date.
  `duckdb_deals_backfill` adds mock FX deals over ODBC.
- **Execution/microstructure:** horizon-specific empirical fill probabilities
  (#323), odd-lot trade ratio and imbalance (#360), and `bid`/`ask` as the one
  book side everywhere, with a mistyped side refused rather than thrown at
  (#415).
- **Options:** `delta`, `theta` and `rho` gained the `is_call` dispatcher
  `gk_price` already had (#419).
- **Foundation:** one `require_cols` replaced thirteen hand-written column
  checks (#418).

### `python/` (88 files, +4,245 / -836)

- **`uqs` gained** `replay tplog` (TorQ's tickerlogreplay, aimed by what is
  running), `install-jobs`, `conn PROCNAME`, `--profile essential`, and a bare
  `query` that opens a qcon session.
- **Liveness** is checked with one `ps` and one `lsof` rather than parsing
  `torq.sh` output.
- **One q-interpreter rule** --- `$QCMD`, else a bare `q`, as TorQ does, with no
  `~/.kx/bin/q` fallback (#414).

### Tests and lanes (61 files, +3,146 / -2,162)

All four red lanes are green: the coverage tool no longer untypes the empty
containers it rebuilds (#460), the dag adoption test reads `table_name` as the
contract declares it (#464), the `.qpipe` functions that need no tickerplant are
covered and only those that do are baselined (#462), and the frontend control
tests name a q interpreter that exists on macOS (#461).

**1,588 q tests pass, 0 failed.** Every pre-commit hook is green, including
`contract_surface`, which had drifted.

### `docs/` (65 files, +6,496 / -5,389)

A FAQ, a Quarto deck on how uqf differs from plain TorQ, site navigation and a
home page that is the map, publishing to GitHub Pages, a gate that resolves
every link and anchor, and `panache` formatting across the tree.

## stable/2026-09-24

This snapshot covers 185 commits in 56 merged PRs (#354--#424) since
`stable/2026-09-22`. 400 files changed, +21,072 / -16,627 lines. Most of the
work was on the stack's Python side. `uqf-stack` was renamed `uqs`, and adding a
job now needs no hand-kept list edits. The tree was reorganised into folders
named for their layers. Legacy parts were removed: `env/`, `uqf_client`, log4q
and the old release builder.

### `python/` --- `uqs`, the stack CLI (138 files, +12,090 / -6,515)

- **Rename:** `uqf-stack`, and before it `torq_orchestrator`, is now `uqs`. The
  `core.py` facade and its re-exports are gone.
- **Process registry:** now derived from the q declarations instead of
  hard-coded Python values.
- **`uqs new-job`:** now also scaffolds normalizers, output-contract drivers and
  desk catalog entries. It refuses a dataset another worker already fills, and
  closes three silent failures.
- **New commands:** `uqs multitail`, `uqs query --console` (an interactive
  qcon), named start profiles, tab completion, a `summary` Responds column with
  a 0.5s probe, and `summary --debug` load timings. `uqs list processes` shows
  each process's inputs and outputs, and logs are now in colour.
- **Backfills:** a backfill's worker, version and range are flags, not
  environment variables.
- **Data directory:** moved to `output/uqs`.
- **`uqf_client`:** removed. The repo-wide tests it hosted moved elsewhere.

### `src/` (39 files, +408 / -227)

- **Folders:** the thirty-one flat modules became six folders named for their
  layers.
- **Logging:** `.qlog` everywhere; the vendored log4q was removed from `lib/`.
- **Timestamps:** the timestamp column is `time` everywhere.
- **Ratios:** a ratio with no denominator is now null, not infinity.
- **ETL:** fixes to worker procname handling and populated-column meta types.
  What streaming jobs publish is now checked against what they declare.

### Tests, gates and tooling

- **Tests:** 27 test files changed (+1,258). An errored test now reports what it
  threw.
- **New gates:**
  - `KDBSTACKID` and env-var producers.
  - Profile slot arithmetic.
  - A `contract-surface` pre-commit hook, since hosted CI has no KDB-X and never
    ran that check.
- **Scripts:** `scripts/dev/install.sh` puts the repo's commands on PATH.
- **Removed:** the release builder that never built a release, and the
  new-process wizard.

### `docs/` (68 files, +3,556 / -3,480)

- **Structure:** an index for each `docs/` directory; `docs/services/` has one
  page per service, and `docs/scaffolding/` one per job shape.
- **Diagrams:** all in one language (d2), with the repo overview and FX
  positions diagrams redrawn.
- **Retired:** `ROADMAP.md`, `docs/migrations/`, `docs/audits` and
  `restatement-design.md`.
- **Renamed:** `surfaces/uqf-local` is now `surfaces/current`.

### After the entry above was written (#421--#424, 101 files, +1,355 / -1,187)

- **`uqs up`:** start, and stream every started process's log to the console
  until Ctrl-C --- the foreground form of `start` + `logs -f`, the way
  `docker compose up` is.
- **One sink, two shapes of record:** the kdb log format needs
  `extra[kdb_time]`, and loguru formats with `format_map`, so every record `uqs`
  logged *itself* during a stream raised `KeyError` inside the handler ---
  printing a traceback and dropping the message. Safe while `logs` was a leaf
  command; `up` is not. A run that hit the moved data directory printed eight
  tracebacks and none of the instruction explaining what to run. The format is a
  per-record chooser now.
- **Start profiles:** an `all` profile, and `UQS_LICENCE_CONNECTIONS` to set the
  budget rather than edit the constant.
- **`uqs summary`:** default `--timeout` 120s, not 10s.
- **`.qdqc` scope:** data quality only --- business limits belong to `.qlimit`.
- **`docs/`:** `frontend-requirements.md` removed with every `FE-nn` citation of
  it; the stack page is architecture and its generated process table is
  reference; `docs/README.md` states where a document goes and what is there in
  one table.
- **`README.md`:** 458 lines to 307. The `qlinter`, Quant modules and Coverage
  sections moved to the files that already documented them.

## stable/2026-09-22

The largest snapshot so far: 119 commits and 124 PRs since
`stable/2026-09-16.1`, 453 files changed (145 added, 128 deleted, 156 modified),
+38,371 / -14,211 lines. The thrust was `src/etl/`: the pipeline framework was
reorganised into one namespace tree, streaming jobs were split one-per-file out
of the old monolithic scripts, and every job was forced to declare the process
that runs it. Around that, four new services landed, q gained statement-level
coverage, and the decision register was deleted in favour of docs that describe
the code.

### `src/etl/` --- the pipeline framework (50 files, +6,040 / -378)

The namespace tree was flattened into predictable roots: source declarations
under `.qfeed`, subscriber processes under `.qsub`, worker instances under
`.qwrk`, with `src/namespaces.q` enumerating the lot. `.qcov` became `.qmatz`
and `coverage.q` became `materialisation.q`, so the ledger is named for what it
records. New core modules: `transform.q` (a transform is now part of every job,
backfill and subscribe alike), `react.q` (recompute a dataset when the one it
reads publishes, deriving the graph edge where it can be derived),
`normalizer.q` (many differently-shaped sources into one canonical table),
`run.q` (a persisted run ledger, so `run_id` points at something),
`stream_job.q`, `tick.q`, `status.q` and `config_audit.q`. Every bounded worker
now declares its process rather than implying it, and `database.q` is generated
from what pipelines actually publish rather than from declared schemas.

### Streaming jobs and new services

The nine `scripts/torq_*.q` monoliths were retired: eighteen jobs now live one
per file under `src/etl/streaming/`, run by a single process that takes any of
them. New alongside them --- `fx_positions.q`, an FX positions service that runs
on stock kdb+ with no TorQ; `crypto_mock.q`, a mock crypto trading process so
crypto fills reach a position without cryptorust; `databento_book.q`, a live
Databento adapter folded by the same transform the backfill uses; and
`superbook.q` + `cross_arbitrage.q`, which build the direct FX superbook and
hunt cross-currency arbitrage by pricing the direct book against a synthetic
route.

### Quant modules --- four correctness fixes and a new area

`src/portfolio/` is new: `allocation.q` attributes realised P&L to trades under
a choice of lot-matching method, plus `desk_positions.q` and `limits.q` (+944
lines). Fixed: cross attribution now reprices the full book instead of
approximating; multi-level OFI was missing ask depth entirely;
`cancel_to_trade_ratio_by` returned infinity rather than null for a group with
no trades; and `var_historical`'s docstring promised a sign the function never
guaranteed. `src/metadata/metatables.q` adds bounded eFX metatable definitions
with temporal, null and quality profiling, and a TorQ DQE adapter.

### Tests and gates (58 files, +7,261 / -654)

Twenty-nine new test files. The shell test runner was replaced by
`scripts/test.py` with a coverage lane, and q gained real statement-level
coverage --- first as `qcov`, then consolidated into a single `.cov` API shaped
like KX's, with the gaps it found closed. Every documented `@eg` example now
runs and is checked (`run_examples.q`), the build fails when a function no test
enters is a new one, publisher invariants are checked against every feed rather
than two, and each registry's guard is tested against the trap it exists for.
Python coverage went 78% → 93%.

### Frontend (43 files across `web/` and `python/uqf_frontend/`)

The Desk became a glimpse --- pick a table from a panel and see its rows at
once. The table catalog moved to CSV with schema wildcards, every column got a
decimal width from the catalog, lifecycle processes are picked from a list
rather than a text box, and setters were added behind an off-by-default flag.
The frontend now points at the gateway and refuses a process that is not one;
the Vite dev server proxies `/control` so the Control view can start TorQ.

### Docs (≈150 files)

The decision register and drift reports were deleted along with every citation
of them --- 111 files under `docs/decisions/`, 2,389 lines. In their place: d2
diagrams in `docs/diagrams/` including a holistic view of the repository in
`docs/README.md`, a pipeline-building guide, an example architecture composed
from the implemented services, `LICENSING.md`, and a README rewrite describing
the repository as the several components it is. A gate now checks that
documented functions actually exist.

### Tooling

`qlinter` moved to its own repository, and thirteen q-trap rules were delegated
to it. New agents: `architecture-basher` (the prosecution case against our own
design) and `docs-maintainer` (remembers what it was told). `CLAUDE.md` now
requires a new git worktree for every GitHub issue an agent picks up.

## stable/2026-09-16.1

The second snapshot of the day, cut after `stable/2026-09-16` because six PRs
landed behind it. The thrust was the ETL framework: `src/etl/` was assessed
against a Dagster-shaped design and the named gaps were closed (IO managers,
data-quality gating, bitemporal coverage), while the surrounding fleet work made
processes that already existed actually *visible* --- backfill workers and
cryptorust to discovery, and the heartbeat to the summary that reports it.

### `src/etl/` --- the pipeline framework

D-11 landed: coverage claims are now bitemporal, true-until-superseded rather
than overwritten, with `superseded_at` and a required as-of on `is_covered` so a
restatement cannot silently rewrite history. The publish path is gated on data
quality --- `.qdqc` had nine check functions that nothing called, which meant
the coverage ledger could record a window as complete that had failed its own
checks. An IO-manager seam (`.qio`, `memory` and `discard`) and a
`bounded_worker` config contract came out of the gap assessment in
`docs/architecture/pipeline-framework-gaps.md`.

### Sources --- SingleStore over ODBC

`.qodbc` adds the connector half of E-04, modelled on kx's q-client-for-ODBC:
`with_connection`, parameterised `window_query`, and exactly one `escape_text`
for the driver that cannot parameterise (E-08). Two q builtins (`eval`,
`tables`) were shadowed by the first draft and aborted the load, which exposed a
missing rule --- `check_q_traps.py` had rules for reserved parameters and locals
but not namespace-level definitions, and now has eleven.

### Fleet visibility --- discovery, heartbeats, KDB-X

Spawnable backfill workers are wired to discovery under their own `backfill`
proctype, so a bounded job registers rather than running unseen; cryptorust is
now tracked where TorQ already tracks non-TorQ processes. `torq-demo summary`
reports the heartbeat alongside the PID --- a PID cannot tell a hung process
from a working one --- and `monitor1`, which upstream ships off, now starts with
the stack so there is something collecting them. PeachQ support was dropped:
this tree targets KDB-X only, and a second interpreter that silently satisfied
the test search was a pass that meant less than no pass.

### Tooling and vocabulary

An abbreviation auditor was added, built from what a measurement of the tree
actually showed rather than from a style opinion, and `config` was settled to
`cfg` throughout. Output destinations are declared rather than assumed, which
surfaced a registry bug in the process.

### Files changed

89 files changed, 2955 insertions(+), 409 deletions(-)

## stable/2026-09-16

## Overview

Three weeks in which this repository stopped being a description of another
system and became its own. The ETL framework landed in full --- source contract,
generic bounded-worker shell, coverage ledger, continuous feeders, event tape,
job graph --- alongside a React desk application, an Airflow provider that does
not require Airflow, and a nine-module split of the orchestrator. The
reimplementation question bank went from open to **110 answered, 0 open**, and
the drift ledger was closed: A-02/A-03 record that canonical is frozen and this
tree is the primary lineage now.

The through-line in the defects found was **things that existed and did
nothing**. `docs/man.q` had never loaded in its life (a bare `\d` in a string
aborts the file), so its 78 registrations existed nowhere at runtime. The
operational-docs CI gate died on an import before checking anything, so master
was red for it and nobody could tell. `check_q_traps` skipped untracked files ---
exactly where a new-file bug lives. `.qwcfg.set_layers` populates three of four
documented config layers and is called only by tests. Each is now either fixed
or documented as the narrower thing it actually is.

## Changes by area

**`src/etl/` (new).** The framework the four-part series specified: `.qsrc`
source contract with parameterised q lambdas and environment-only credentials,
`.qbw` generic bounded worker, `.qmatz` append-only coverage ledger with
half-open intervals and `source_version` provenance, `.qcont` continuous feeders
with dataset freshness, `.qcoer` shared text coercion, `.qlog` four levels over
TorQ's `.lg`, `.qhb` per-worker heartbeat, and `.qdag` --- a job graph that
derives its edges from the three registries rather than re-declaring them, so a
DAG can be ordered and drawn in pure q.

**`src/market_data/`.** The event tape (#46) and the features over it: VPIN on
equal-volume buckets, trade arrival rate, signed and cumulative trade flow,
cancel-to-trade ratio. `large_trade_ratio` (#27) was unparked by taking a
*quantile* rather than an invented size threshold, shipped alongside
`large_trade_volume_share` because the count share is pinned near `1-q` by
construction and mostly restates its own input.

**`python/`.** A React desk and operations application (#120) over a FastAPI
BFF; `uqf_airflow_provider` that reads q's status files rather than calling into
q, with Airflow imported lazily so the package is testable without it;
`torq_orchestrator`'s `core.py` split into nine modules behind a facade that
defines nothing.

**Gates.** Eleven now, several of which caught their own author on the first
run: `check_q_traps` (10 rules for q constructs that return a wrong answer
rather than erroring), `check_hook_scopes`, `check_env_reference`,
`check_etl_layering`, the contract-surface export and its baseline check, the
generated `man.q`, `processes.md`, `pipeline_dag.q` and decision register, and
the requirement-id citation check.

**`docs/`.** Reorganised into the five-way taxonomy (`guides/`, `architecture/`,
`reference/`, `decisions/`, `integrations/`) with the rule stated: the category
is what a document is *for*. 110 generated decision pages, a machine-checked
environment reference, and `man.q` regenerated from source --- 78 functions to
422, with a coverage ratchet.

**`tests/`.** 843 q tests and 382 Python. The 113 `@eg` examples in the qDoc
blocks are now executed, which found 21 wrong --- eleven documenting an atom
where the function returns a one-element vector, three overstating precision,
and one that no environment could ever have satisfied.

## stable/2026-08-23

## Overview

A big day: `src/positions.q` lands as a new module (weighted-average-cost FX
position tracking, per-currency exposure decomposition/revaluation, and
trades-vs-reference reconciliation), joined by `src/dqchecks.q` (data quality /
risk limit checks with actionable output). The `torq-demo` orchestrator grows
substantially - Typer CLI + FastMCP server rewrite, a debug tap, a cryptorust
IPC proof of concept, CSV/Parquet export, and a `new-process` wizard that now
offers ready-to-run recipes instead of only blank skeletons. Two
numerical-method functions (`implied_vol`/`bisect_vol`, `cross_size_at_price`)
get their hardcoded tuning extracted into named config. This repo's own
daily-snapshot skill now actually maintains a `CHANGELOG.md`.

## Changes by area

**src/positions.q (new)** - Weighted-average-cost FX position tracking
(`apply_fill`/`apply_fills`), per-currency exposure
(`ccy_exposure`/`ccy_exposure_in`, chaining through `forwards.q`'s
`cross_book_at` to revalue into one reporting currency), and `reconcile_trades`
(diff a computed book against an independent reference, flagging qty/avg_price
breaks). 33 new qUnit tests.

**src/dqchecks.q (new)** - Data quality / risk limit checks mirroring
`reconcile_trades`'s output shape (one row per entity/check, breaches sorted
first): `check_limit` (generic per-entity threshold check) with
`check_position_notional_limits`/`check_ccy_exposure_limits` wrappers,
`check_market_data_quality` (crossed books, outlier spreads),
`check_stale_quotes`, and `summarize_checks` (flattens several checks into one
actionable report). 24 new tests - surfaced and fixed 3 real cross-interpreter q
bugs (a locked builtin, `select`/`update` clause ordering, vectorized `$`
conditionals), now recorded in the `kdb-q-conventions` skill.

**src/options.q / src/forwards.q** - `implied_vol`/`bisect_vol`'s and
`cross_size_at_price`'s iteration caps, tolerances, and search brackets are now
named, documented, overridable module-level constants instead of inline magic
numbers.

**src/forwards.q / src/microstructure.q** - Bug fixes:
`cross_markout_at_horizons` checks chain connectivity before use,
`markout_at_horizons` validates required columns up front, `depth_ratio`'s
`%`/`+` chain is correctly parenthesized.

**python/torq_orchestrator** - `torq_demo.sh` rewritten as a Typer CLI with a
FastMCP server sharing the same `core.py` logic; `--export` (CSV/Parquet) on
every tabular command; a generic `list` command (fields/overrides/env, not just
processes); `config-get` resolves `${VAR}`/`{VAR}+N` placeholders; new `tap1`
debug-tap and `crypto start/stop/status` (cryptorust market-data recorder IPC
proof of concept) processes; the `new-process` wizard now offers "FX quotes
feed"/"cross-rate reprice ETL" ready-to-run recipes alongside the original blank
publisher/subscriber skeletons; the MCP server gains
`print`/`logs`/crypto-lifecycle tools to match the CLI.

**env/ (new)** - Empty, typed table schemas for a broader trading system
(positions, trades, markouts, ccy_exposure, reference data, ...) plus `seed.q`,
a small coherent example scenario built from real calls into
`positions.q`/`execution.q`, not hand-typed values.

**.claude/skills, .github/skills** - New `wire-external-kdb` skill (MCP-only,
live-discovery workflow for wiring uqf to a real external kdb+ database). The
`snapshot` skill now actually writes `CHANGELOG.md` (this entry) instead of only
a GitHub Release.

**lib/** - Vendored TorQ-Finance-Starter-Pack (the layered reference app
`torq_demo.sh`/`torq-demo` drives).

Test coverage grew from 318 to 342 qUnit tests, verified passing on both PeachQ
and real KDB-X throughout.

## Files changed

196 files changed, 11158 insertions(+), 84 deletions(-)

## stable/2026-08-21

## Overview

A major restructuring release: the shared `.qf` namespace is split into one flat
namespace per `src/*.q` module, several new pricing/execution functions land
(`hit_ratio_by`, the `cross_markout`/`cross_impact` family,
`cross_size_at_price`), four new third-party dependencies get vendored for
reference, and the example scripts gain consistent command-line parametrization
plus a new timer-driven simulated-data pattern.

## Changes by area

\*\*src/\*.q\*\* - Added `hit_ratio_by` (windowed, grouped, time-bucketed hit
ratio), the markout family (`cross_markout_at_horizons`, `cross_markout_decomp`,
`cross_impact_at_horizons`), `cross_size_at_price` (inverse of `cross_book_at`),
`require_depth_quotes` fail-early validation, and configurable
`ts_col`/`col_precedence` output shaping. Then the whole library's namespace
split: one flat namespace per file (`.qstats`, `.qccy`, `.qdcf`, `.qrates`,
`.qfwd`, `.qopt`, `.qrisk`, `.qexec`, `.qbook`, `.qmicro`, `.qex`/`.qdata`)
instead of one shared `.qf`, with every cross-file call explicitly qualified.

**scripts/** - New `cross_markout_example.q` and `timer_replay_example.q`
(adapts a vendored timer-replay pattern to write simulated data into a live,
growing, disk-persisted table instead of building it all upfront). The
markout/reshape example scripts were parametrized consistently via command-line
args (`n_ticks`/`n_rows`/`rows_per_pair`), which also surfaced and fixed a real
bug where `reshape_wide_order_book_example.q`'s identifier columns were
hardcoded to exactly 3 rows.

**lib/** - Vendored TorQ (kdb+ production framework), kdb-parquet (Parquet
bridge), and qAutomatedTrading (timer-replay reference), alongside the
already-tracked log4q/q-doc.

**docs/** - Now tracked in git (previously gitignored, generated-output-only);
added `docs/ROADMAP.md` cataloguing LOB microstructure feature candidates.

**.claude/** - Ported and rewrote a set of code-quality/issue-workflow skills
for this q/kdb+ library, plus a new `uqf-developer` agent.

Test coverage grew from 201 to 296 qUnit tests, verified passing on both PeachQ
and real KDB-X throughout.

## Files changed

1100 files changed, 76067 insertions(+), 596 deletions(-)

## stable/2026-08-20

First stable checkpoint of uqf: an eFX quant library in q/kdb+ covering CIRP
forwards, Garman-Kohlhagen options, position risk, execution analytics, and
depth-aware synthetic cross rates - now with automatic multi-leg chain
discovery, a small dev-tooling ecosystem (vendored logger, live qDoc server,
Python data client), and a 233+-test qUnit suite validated on both real
kdb+/KDB-X and the MIT-licensed PeachQ interpreter.

## Changes by area

- \*\*src/\*.q\*\*: the `.uqf` namespace's core - stats (normal-dist helpers),
  ccy (pair symbol convention), daycount, rates, forwards (CIRP, cross rates,
  N-leg synthetic cross books via
  `cross_book_chain_at_sizes`/`cross_book_at`/`cross_decomp`), options
  (Garman-Kohlhagen + Greeks), risk (P&L/VaR), execution (markouts, slippage,
  sweep pricing), and book (reshaping wide/mis-typed order book tables into the
  library's vector-column book dict shape).
- **tests/**: one qUnit file per module plus a 1mm-row execution scale test;
  grew alongside every new function, including the new currency-graph
  pathfinding and as-of quote lookup.
- **scripts/**: worked examples (wide-table reshape, multi-pair reshape, N-leg
  cross chain) plus `gen-docs.sh` for qDoc generation.
- **lib/**: vendored third-party deps under their own licenses - `log4q`
  (logging) and `q-doc`+`kdb-common` (a live-server documentation alternative to
  qStudio's bundled qDoc).
- **python/uqf-client**: a Python package for the Databento parquet loader side
  of the project.
- **.claude/skills/**: `kdb-q-conventions` (this repo's q-language gotchas and
  style) and `snapshot` (this daily-build checkpoint itself).
- **README.md, .pre-commit-config.yaml**: project documentation and a pre-commit
  hook running the qUnit suite on every commit.

## Files changed

73 files changed, 7494 insertions(+), 637 deletions(-)
