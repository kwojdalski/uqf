---
name: uqf-developer
description: >-
  The main developer guide for the uqf repository: where everything lives (the q
  quant library and ETL framework under src/, the TorQ adapter and overlays
  under scripts/, the uqs CLI and MCP under python/uqs, the frontend, sidecar
  bundles, the vendored lib/), how uqf sits on TorQ, the generated files and
  their generators, testing and gates (qUnit, pytest, qlinter, git hooks, PeachQ
  in CI), the repository workflow (a worktree per issue, claim and release, no
  shims), and debugging a running stack. Anything the framework declares - a
  job, table, source, transform, reaction or process - starts from `uqs job
  new`. TRIGGER when: adding a job, feed, backfill, table or pipeline stage;
  doing development work anywhere in this repository - orienting in an
  unfamiliar area, changing code in any layer, writing or reviewing q under src/
  or scripts/, running or adding tests, a hook, gate or CI failure, a stale
  generated file, a uqs command, process.csv or process overrides, runtimes,
  profiles, attachments, deployments or bundles, finding the right doc, or
  diagnosing a process that is down, idle or wrong. SKIP: plain TorQ questions
  with no uqf code involved (torq-developer); q style and precedence alone
  (kdb-q-conventions). For the step-by-step of one job, this skill hands off to
  new-job and takes it back to test and ship.
---

uqf is several components built **around** TorQ, not a replacement for it: a
pure-q eFX quant library (`src/`, seven `.qf` domains), a declaration-driven ETL
framework (`src/etl/`, `.qetl.*`, instances under `.qpipe.*`), one TorQ adapter
(`.qtorq`, `scripts/processes/torq_pipeline.q`), service-layer overlays on TorQ
(`scripts/torqconfig`, `scripts/torqcode`), and the `uqs` CLI (`python/uqs`)
that generates TorQ's configuration from the declarations and runs, inspects and
deploys the stack - plus a browser frontend, an Airflow provider and optional
sidecar bundles. TorQ and its Finance Starter Pack are vendored under `lib/` and
never edited.

This skill is the map and the procedures. Every fact cites the file that holds
it; when a file and this skill disagree, **the file wins** and the gap is worth
reporting. `CLAUDE.md` is binding and is summarised in rule group W.

--------------------------------------------------------------------------------

# HOW THE GUIDANCE IS SPLIT

  | Need                                                                                                                                                                                                          | Go to                                                                                                                         |
  | ---                                                                                                                                                                                                           | ---                                                                                                                           |
  | the map, the workflow, tests and gates, the CLI, TorQ integration, debugging                                                                                                                                  | **this skill** and its companion files                                                                                        |
  | the binding rules for q under `src/` and `scripts/` (layering L, declarations J, names and tables N, config K, logging G, traps Q, verification V), a q review checklist and the two-stage gate for a new job | `uqf-q-rules.md` - read it whenever you write or review q there                                                               |
  | q style: precedence, naming, sign conventions, qDoc                                                                                                                                                           | `kdb-q-conventions`                                                                                                           |
  | adding one job (feed, etl, normalizer, horizon, backfill, reaction)                                                                                                                                           | `new-job` skill; the `job-developer` agent does it end to end                                                                 |
  | TorQ itself: `.servers`, `.gw`, `.sub`, `.timer`, EOD, startup                                                                                                                                                | `torq-developer`                                                                                                              |
  | claiming and releasing an issue                                                                                                                                                                               | `claim`, `release` skills                                                                                                     |
  | a new doc page / changing an existing one                                                                                                                                                                     | `docs-writer` skill / `docs-maintainer` agent                                                                                 |

Specialist agents (hand work to them where they are the specialist):

  | Agent                           | Owns                                                                                                                                                                                                                                                                                                                         |
  | ---                             | ---                                                                                                                                                                                                                                                                                                                          |
  | `pipeline-developer`            | the ETL **framework**: bounded lifecycle, coverage ledger, run identity, IO managers, job graph, source contracts                                                                                                                                                                                                            |
  | `job-developer`                 | creating or changing jobs and sidecar pipelines                                                                                                                                                                                                                                                                              |
  | `uqf-quant-developer`           | the eFX quant modules under `src/foundation`, `pricing`, `portfolio`, `execution`, `market_data`                                                                                                                                                                                                                             |
  | `integration-automator`         | removing a second copy of a fact across TorQ/q/Python/docs                                                                                                                                                                                                                                                                   |
  | `round-trip-integrity-engineer` | scaffold, declaration-reader and generator round trips                                                                                                                                                                                                                                                                       |
  | `docs-maintainer`               | edits to existing docs (carries `.claude/docs-preferences.md`)                                                                                                                                                                                                                                                               |
  | `qlint-reviewer`                | ruling on qlinter findings                                                                                                                                                                                                                                                                                                   |
  | read-only auditors              | `ci-expert`, `security-auditor`, `q-authority-auditor`, `framework-coherence-auditor`, `dead-code-hunter`, `feature-duplication-auditor`, `causality-auditor`, `docstring-example-verifier`, `naming-cohesion-auditor`, `abbreviation-auditor`, `architecture-basher`, `data-platform-critic`, `production-readiness-critic` |

--------------------------------------------------------------------------------

# CORE PRINCIPLES

1. **A claim is true, or absent.** Publish, then record coverage, then
   checkpoint; an interruption must leave an under-claim. A wrong status or
   coverage row hides a gap nobody looks for again
   (`docs/architecture/pipeline-philosophy.md` §1).
2. **Derive; do not restate.** A fact has one home: TorQ's config, then the q
   declarations and `src/etl/plant_tables.q`, then Python, then docs. Anything
   written twice is generated and `--check`ed. Edit the source, regenerate,
   commit both - never hand-edit an output.
3. **Read what you call.** Before an IPC call, a qSQL query on a plant table, a
   `.qetl.*` call or a `uqs` flag, read its definition (or `--help`). Never
   infer from a name.
4. **Refuse at the boundary, by name.** Malformed input stops where it enters,
   with a message naming the fix. No silent healing, no fallbacks that hide a
   missing dependency, no backward-compatibility shims.
5. **Verify against a real q, and only what you touched.** KDB-X is the
   reference interpreter. Run the tests your change reaches, at most `-n 2`; the
   hooks and CI run the rest.
6. **Scaffold, then fill.** New framework objects come from `uqs job new`, and
   new behaviour comes from a framework kind before a hand-written handler. The
   scaffold is the current template and wires every list a job touches; a
   hand-copied declaration is a fork of an old one. See SCAFFOLD FIRST.

--------------------------------------------------------------------------------

# RULES

## Workflow (W) - from `CLAUDE.md` and the hooks

- **W1** Work on an issue in a **new worktree**: `/claim <n>` first (stop if
  claimed), then `git fetch origin` and
  `git worktree add .claude/worktrees/issue-<n> -b kwojdalski/issue-<n>-<slug> origin/master`.
  `.claude/worktrees/` is gitignored. Only read-only triage may stay in the main
  checkout.
- **W2** Never run `git checkout`, `switch`, `stash` or `reset` in the main
  checkout: other sessions use it. It may be far behind `origin/master`; read
  current code in a worktree on `origin/master`. The git stash stack is shared
  by every worktree - prefer a WIP commit.
- **W3** Commit and push only when asked. Never commit to `master`
  (`no-commit-to-branch` refuses it); push a branch with an explicit refspec
  (`git push origin HEAD:refs/heads/<branch>`); never force-push.
- **W4** Never `--no-verify`, and never `SKIP=<id>` on your own initiative:
  skipping a hook broken on master is the user's decision - stop and report a
  hook you cannot pass. (`SKIP=peachq-push git push` is the one routine skip.)
- **W5** Run targeted tests only - never the whole Python suite, the whole q
  suite, `scripts/peachq/full_suite.py`, `UQF_HOOKS_FULL=1` or a stack test
  unless asked; `-n 2` at most (several sessions share 11 cores). Before
  pushing: `pre-commit run --from-ref origin/master --to-ref HEAD`, then the
  same with `--hook-stage pre-push`.
- **W6** The merge gate is hosted CI's "Repository checks": the q generator
  checks, the bundle load and the docs' q blocks run there on PeachQ, and the
  whole q suite on PeachQ when the change reaches it. The KDB-X-only hooks
  (`# kdbx-only`) run only in your local hooks, so run them when you have KDB-X.
  `scripts/dev/ship.sh` merges on green. Never merge unless asked; only PRs
  authored by `kwojdalski` merge (`CONTRIBUTING.md`).
- **W7** When done with an issue: push, open the PR with `Closes #<n>` in its
  body, `/release <n>` (removes `in-progress`; the merge closes the issue), then
  `git worktree remove .claude/worktrees/issue-<n>`.
- **W8** Never `uqs job install` or `uqs runtime prepare` in this checkout or a
  worktree (`--dry-run` is fine); `.claude/hooks/no_bundle_install.py` blocks
  them. Test a bundle with `uv run python scripts/dev/bundle_suite.py <bundle>`.
- **W9** Never edit `lib/torq`, `lib/torq-finance-starter-pack` or any `lib/`
  tree (`check.py vendored`; `scripts/dev/revendor.py` is the only way they
  change). **Vendor, don't reinvent**: wrap upstream q rather than rewriting it,
  and surface a missing licence to the user.
- **W10** No backward compatibility: a rename refuses the old spelling with a
  message naming the new one (`python/uqs/src/uqs/cli/common/renames.py`); no
  alias columns, no dual writes, no reader that branches on a version
  (`docs/architecture/markout-contract.md`, `bundle-overlay.md`).
- **W10a** Markout performance comes first: book and market data stay
  memory-mapped (date-only selects, the `.qetl.mapped` search, depth read at
  matched rids, persisted pointers and locators); no candidate table by
  `where`-beyond-date, `xasc`, `raze` or `update`; no interpreted per-target
  loop; never `local_read` or a whole-window read of a book (use the mapped
  search through `.qetl.source.hdb_call`, or on the HDB over IPC; the opt-in
  `.qetl.mapped.window_fallback` is a last resort); memory scales with probes.
  `check.py markout-mapped` enforces it; a regression needs a benchmark.
- **W11** The repository is public: no bank-internal table names, hosts, schemas
  or logic, in code, tests, comments or commit messages - use generic analogues
  (`demo_deals`). Credentials never go in a file in the tree.
- **W12** Every filed issue gets a kind label and one rank label (`severity:*`
  for a defect, `priority:*` for an idea) (`CLAUDE.md`).
- **W13** `UQF_PEACHQ` is refused by `uqs` and pytest; if your shell exports it,
  run with `env -u UQF_PEACHQ`. `QCMD` alone picks the q.

## Layers (L) - the full rules are `uqf-q-rules.md` L1-L6

- **L1** Nothing under `src/` knows TorQ; `.lg`, `.servers` and `.proc` are read
  only in `src/etl/core/log.q`, `worker_dependencies.q` and `run.q`
  (`check.py etl-layering`). `.qtorq` is the one TorQ-aware namespace.
- **L2** `src/etl/core/` never names a declaration; `src/` never reaches into
  `scripts/`.
- **L3** The quant library is pure: seven `.qf` domains, names fully qualified
  from the root, no `\d` deeper than one level anywhere
  (`check.py nested-contexts`), one definition per name, module edges reviewed
  in `scripts/gates/policy/module_deps.py`.
- **L4** Python derives from q; it never restates a schema, a table list or a
  process list (`python/uqs/src/uqs/model/` reads declarations as text).

## Jobs and the plant (J) - see `uqf-etl-framework.md`, `uqf-q-rules.md` J1-J15

- **J1** A job is one declaration file; there is no registration step. It is
  scaffolded, never hand-started: see SCAFFOLD FIRST below.
- **J2** A job calls its own `publish`, never `.u.upd`, never publishes `time`,
  and publishes only tables defined in `src/etl/plant_tables.q` (unkeyed, `time`
  first).
- **J3** Windows are half-open `[range_from;range_to)`; source queries are
  parameterised; fixtures are deterministic; `source_version` is required.
- **J4** A new standing process needs a profile or an `--unprofiled` reason and
  no `start_with_all` unless asked: the licence gives the plant 14 subscriber
  slots.
- **J5** Market data is never copied into a heap: `aj` on memory-mapped
  partitions, `date`-only selects, flat top-of-book columns.

## Generated files (D) - see `uqf-testing-and-gates.md` §6

- **D1** `scripts/generate/derive.py TARGET [--check]`: `operational-docs`
  (processes.md, `pipeline_dag.q`, `load_plan.q`, `process_ports.csv`, the
  profile table), `contract-surface`, `q-facts`, `plant-schema`,
  `compression-config` (these four need a q, KDB-X or PeachQ), `sort-config`,
  `table-properties`, `housekeeping-config`, `environment-tables`, `diagrams`.
- **D2** `process.csv`, `database.q` and the TorQ config CSVs under `$TORQDATA`
  are generated at bootstrap; overrides go through `uqs config set`, never an
  edit (`uqf-on-torq.md`).

## Tests (T) - see `uqf-testing-and-gates.md`

- **T1** A q suite is `.qt.<owner>[.<suite>]`, every name defined from the root
  with its whole path; never `\d .qt...`; helpers in `.qt.support`, doubles in
  `.qt.fixture.*`.
- **T2** Assert the message: `.qunit.assertThrows[f;arg;"*text*";"why"]`, not
  `assertError` (which passes on a typo). Keep `like` patterns to `"prefix*"` or
  `"*middle*"`.
- **T3** Restore what you replace; prove the negative; wire a job's `publish`
  before driving it; assert a reference value, not "didn't throw".
- **T4** Run `qlinter` on a q file before tracing it by hand; its findings are
  clues, a clean run is not proof, and the commit gate needs exactly the version
  in `.qlinter-version`.

## CLI (C) - see `uqf-cli.md`

- **C1** A group is a noun, a leaf a verb from one vocabulary; positionals
  `PROC`, `JOB`, `TARGET`, ...; `--json` on what reports, `--dry-run`/`-n` on
  what changes state, `--yes` on what asks, `--override NAME --reason` as the
  only bypass.
- **C2** A new command carries an effect mark (`ReadOnly`, `ChangesState`,
  `ConfirmsOnServer`), is imported in `cli/entry.py` (import order is help
  order), and gets its `test_json_stdout.py` and `test_dry_run_tree.py` cases.

--------------------------------------------------------------------------------

# SCAFFOLD FIRST

uqf is a strict framework: windowing, retries, coverage, checkpoints, carry, end
of day, the job graph, ports, profiles, the catalog and the contract tests are
already written. A new job's code is its declaration and its handler body, and
nothing else. The scaffold is how a job enters that framework: it is **red** on
purpose (the handler throws, the test fails) until the job is real.

**Which shape.** Ask where the rows come from (`docs/scaffolding/README.md`),
then walk the **kind ladder** in `new-job` Step 1: a horizon, bars, rolling,
normalizer or transform kind before a custom `on_batch`. A custom handler is the
last rung, and its commit message names the rungs ruled out.

**The scaffold toolbox**, in the order a job meets it:

  | Step                         | Command                                                                          | What it gives you                                                                             |
  | ---                          | ---                                                                              | ---                                                                                           |
  | see the plan                 | `uqs job new NAME ... --dry-run`                                                 | every file and line it would write; show it to the user                                       |
  | write it                     | the same without `--dry-run`                                                     | job, table, process, port, catalog, docs card, failing test; derived files regenerated        |
  | the to-do list               | `uv run pytest -q python/uqs/tests/test_no_scaffold_left.py`                     | every `SCAFFOLDED` placeholder as `path:line`                                                 |
  | first run, no stack          | `q scripts/examples/NAME_example.q` (backfill)                                   | the worker on its fixture into a throwaway HDB; exit 1 unless it published                    |
  | one page of a polling feed   | `uqs job preview JOB`                                                            | what it would publish and where the cursor would move, nothing saved                          |
  | one unit in a real process   | `uqs job run JOB`                                                                | one poll, one cycle or one batch with `-once`, then the outcome                               |
  | verify a dataset             | `uqs job check DATASET`                                                          | schema, behaviour, cross-mode equivalence, completeness: PASS, FAIL or UNVERIFIED             |
  | refill a streaming job       | `uqs job new NAME --kind backfill --twin-of JOB`, then `uqs job gaps JOB`        | a twin worker applying the job's own transform; gaps names its refill commands                |
  | outside the tree             | `uqs job new ... --bundle DIR`, then `uqs job install` (never in a checkout, W8) | the same scaffold into a sidecar bundle                                                       |
  | undo                         | `uqs job remove NAME --dry-run`, then without                                    | every scaffolded line taken back; other lines naming the job listed                           |
  | see what exists              | `uqs job list`                                                                   | every streaming job, normalizer and worker, with its process                                  |

**When the scaffold falls short.** A shape it cannot write (bars and rolling
today), a flag it lacks, or a scaffold that does not load is a **scaffold gap**:
scaffold the nearest shape, convert by hand from the model file `new-job` names,
and report the gap (or file it) so the next job gets it for free. The scaffolder
is `python/uqs/src/uqs/scaffold/` with `cli/job/create*.py`, and its kinds are
declared in `python/uqs/src/uqs/model/kinds.py` (`SCAFFOLD_KINDS`).

--------------------------------------------------------------------------------

# THE DEVELOPMENT LOOP

1. **Claim and isolate** (W1). Read the issue and the code it names, in the
   worktree.

2. **Orient.** `uqf-layers.md` for where it lives; the module's header comment
   (this tree argues its design in headers); the matching `tests/q/test_*.q` or
   `python/*/tests/test_*.py` for the established style; `docs/architecture/`
   for why.

3. **Find what exists before writing.** Primitives in the file you are editing,
   a framework kind that already does it (`.qetl.job.stream.at_horizons`,
   `at_bars`, `at_rolling`, normalizers, reactions), an upstream tree in `lib/`.
   A loop over days in a job means you are rebuilding `.qetl.job.bounded`. If
   the change adds a job, table, source, transform or reaction, the first
   command is `uqs job new ... --dry-run` (SCAFFOLD FIRST).

4. **Change the source of truth**, then regenerate what derives from it in the
   same commit (D1).

5. **Test what you touched** (W5): the q suites of the files you changed
   (`--q-files`), the Python tests of the modules you changed,
   `tests/qrun/test_documented_examples.py` after an `@eg` change, and load the
   tree after an ETL change:
   ```bash
   env -u UQF_PEACHQ q -q <<'EOF'
   \l src/init.q
   \l src/etl/init.q
   -1 "stream jobs: ",string count .qetl.job.stream.defined[];
   exit 0
   EOF
   ```

6. **Gates.** `qlinter` on the changed q files; the relevant `check.py` gates
   one at a time; `pre-commit run --from-ref origin/master --to-ref HEAD`.

7. **Commit** with the hooks on; if `operational-docs` rewrote a file, `git add`
   it and commit again. Commit messages follow the repository's attribution
   lines when the session supplies them.

8. **Push and PR** when asked (W3), CI is the merge gate (W6), `/release` (W7).

--------------------------------------------------------------------------------

# REVIEW CHECKLIST

1. **Layering** - no TorQ name under `src/`; no declaration name in
   `src/etl/core/`; no new owner file for a TorQ facility; no edit under `lib/`.
2. **One home per fact** - no hand-kept list of tables, processes, ports,
   sources or env names; generated outputs regenerated in the same commit; a doc
   table derived or gated.
3. **Declarations** - one file per job, scaffolded (the `SCAFFOLDED` markers
   were there and are gone, not never written); the highest rung of the kind
   ladder that fits, or a commit message naming the rungs ruled out; `publish`,
   not `.u.upd`; no `time` column; published tables in `plant_tables.q`;
   half-open windows; parameterised queries; deterministic fixtures.
4. **q correctness** - no builtin as a name, no parameter named after a column
   it filters, `@[f;::;h]` for niladics, explicit parentheses for mixed
   arithmetic, no bare `/` line; qlinter clean at the pinned version.
5. **Tests** - assert messages; restore state; cover the negative; suite under
   `.qt`, defined from the root; on PeachQ too, or listed as a known gap with a
   `peachq-lacks:` or `tree-bug: #N` reason.
6. **CLI** - vocabulary, effect mark, `--json`/`--dry-run`/`--yes` where the
   conventions require them, no bespoke bypass flag, no hidden alias, the new
   command's test cases added.
7. **Live path** - every new check or capability is reached from a running path,
   not only from a test.
8. **Budget and safety** - no new `start_with_all`; nothing that installs a
   bundle into the checkout; no secret in a file; TLS verification on.
9. **Docs** - every `.qetl.*`/`.qf.*` name in prose exists
   (`check.py doc-references`); every `@eg` runs; generated pages untouched.
10. **Workflow** - in a worktree, on a branch, hooks run, no force-push, the
    issue claimed and released.

--------------------------------------------------------------------------------

# DEBUGGING - FIRST STEPS

Read state freely; start, stop or restart a stack only when asked.

```bash
uqs status                          # up? responding? wired? the footers name silent, failing, starved processes
uqs logs PROC --level ERROR         # the last line says where it stopped; -f to follow
uqs query PROC ".qetl.log.debug 1b" # DEBUG for one process, no restart
uqs query PROC                      # a session: .qetl.job.stream.def`job, .qpipe.job.<job>, .qtorq.received
uqs job runs list --unfinished      # a backfill that did not finish; re-running the same command resumes
uqs job gaps JOB --from T --to T    # where a streaming job was down, and refill commands
uqs config sources check SOURCE     # a source that won't connect or has the wrong shape
uqs data check                      # HDB partitions missing tables or columns (--apply to fix)
```

`up` but its table empty: its producer is not running - start through a profile.
Full ladder, failure table and the q traps: `uqf-debugging.md`.

--------------------------------------------------------------------------------

# COMPANION FILES

Read only when the task needs it; they are not auto-loaded.

- **`uqf-layers.md`** - the repository map: the four layers and the one arrow,
  every `src/` file and its `.qf` domain, `src/etl/`, every `scripts/`
  directory, the Python packages, `web/`, `sidecars/`, `lib/`, `tests/`, and the
  docs taxonomy. Read to orient or to find the right doc.
- **`uqf-etl-framework.md`** - load order and selective loading, every
  declaration verb and its required keys (`model/kinds.py`), the bounded
  lifecycle and `finish_window`, sources and transports, transforms, reactions,
  twins, variants, Kafka, verify; the plant registry; coverage, run identity,
  status, the job graph, IO managers, config, logging; `.qtorq` and the runners;
  the Python model. Read before changing the ETL tree.
- **`uqf-on-torq.md`** - the environment (`KDBSERVCONFIG`/`KDBSERVCODE` and the
  rest), the overlays, how `process.csv` and `database.q` are composed, process
  overrides, the gateway's policies, the processes, runtimes, profiles and the
  connection budget, attachments, deployments and targets, bundles and
  connectors, and TorQ/KDB-X behaviour this tree has paid for.
- **`uqf-cli.md`** - every `uqs` command group, the conventions and what
  enforces them, how a command registers and how to add one, the MCP server, the
  Python package map, the frontend and Airflow provider.
- **`uqf-testing-and-gates.md`** - KDB-X vs PeachQ, the q runner and suite
  layout, qUnit, pytest markers and options, qlinter and the q-traps gate, every
  `check.py` gate, every `derive.py` target, the hooks by stage, the KDB-X-only
  hooks, CI, the `scripts/dev` tools.
- **`uqf-q-rules.md`** - the binding rules for q under `src/` and `scripts/` (L,
  J, N, K, G, Q, V), the review checklist for a q diff, and the two-stage gate
  for adding a job. Read before writing or reviewing q.
- **`uqf-q-traps.md`** - each q trap with its measured reproduction, and the
  nine TorQ invariants from `torq_pipeline.q`. Read when a q change "works" but
  a value downstream is wrong.
- **`uqf-debugging.md`** - the outside-in ladder, missing-data protocol, a
  failed backfill, a dead streaming job, start refusals, a failure table, q
  traps measured on KDB-X, hook and gate failures, and machine quirks.
