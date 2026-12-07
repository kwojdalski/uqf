# Contributing

This repository accepts pull requests from its owner only.

**A pull request is merged only if Krzysztof Wojdalski (`kwojdalski`) authored
it.** Pull requests from anyone else, including forks and automated accounts,
are not reviewed or merged, and are closed. This applies however small or well
tested the change is.

The rule is enforced, not only stated. The "Pull request author" job in
`.github/workflows/ci.yml` fails any pull request whose author is not
`kwojdalski`, without checking out its code. The required "Repository checks"
job depends on it, so such a pull request can never satisfy the branch ruleset.

To report a bug or propose a change, open an issue instead.

## Running the tests

pytest runs every test. qUnit stays the q suite's framework and `.cov` its
coverage instrumenter: pytest drives them, as it drives the worked examples, the
docs' q blocks and the checks that need real processes.

```bash
uv run pytest -n auto --dist loadgroup             # everything; a test whose interpreter is missing skips, saying so
uv run pytest -m "not q_backend"                   # without the q scripts run as tests
uv run pytest tests/qrun/test_q_suite.py::test_the_q_suite_passes   # the qUnit suite on KDB-X;
                                                   # --q-files test_a.q,test_b.q runs only those files' suites
uv run pytest tests/qrun/test_q_suite.py -m peachq      # the whole suite on PeachQ, held to its known gaps
uv run pytest tests/qrun/test_worked_examples.py   # every scripts/examples/*.q and notebooks/*.qnb, on KDB-X
uv run pytest tests/qrun/test_doc_blocks.py -m kdbx     # the docs' marked q blocks (-m peachq: on PeachQ)
uv run pytest tests/qrun/test_documented_examples.py   # every @eg in src/ and scripts/
uv run pytest tests/qrun/test_process_runners.py       # real processes, a second q, a temp HDB
uv run pytest -m coverage tests/qrun/test_q_coverage.py   # the q coverage gate
uv run pytest -m release                           # release checks, each sidecar bundle installed and tested
uv run pytest -m live_stack                        # the attach workflow on isolated TorQ stacks
uv run pytest tests/remote -m docker               # a stack on another machine, in Docker
uv run pytest tests/qrun/test_external_smoke.py -m external --smoke-targets HOST:PORT --smoke-tables TABLE:COL,COL
```

`coverage`, `release`, `live_stack`, `docker` and `external` are opt-in: a test
carrying one skips, saying how to select it, unless `-m` names it. `-m kdbx` and
`-m peachq` select by interpreter; `--require-q kdbx` (or `peachq`) turns a skip
for a missing interpreter into a failure. To pick the interpreter, see
[Prerequisites](docs/reference/environment.md#prerequisites-not-configuration).

Coverage measures what the suites **execute**: line coverage for Python
(`uv run pytest --cov`) and statement and branch coverage for q through the
[`.cov` library](scripts/dev/coverage.q). The q half is the gate: it fails when
the set of functions nothing enters differs from `tests/q/coverage_baseline.txt`
in either direction.

### A rule written twice: one shared case table

Some rules are implemented in both q and Python on purpose (uqs reads
`sources.csv`, masks secrets and reads back a run's version without a q
process), and a few twice in Python. Each such pair is held to one table of
cases under `tests/lib/<name>_cases.tsv` that both sides' tests read: q through
`.qt.support.cases` (`tests/lib/support.q`), Python through
`python/uqs/tests/twin_cases.py`. `tests/lib/twins.tsv` lists the pairs, and
`python/uqs/tests/test_twin_cases.py` fails when a listed pair's table is
missing or empty, when a side's test does not read it, or when a table belongs
to no pair. A new case goes in the table, never in one side's test alone; a row
the two sides answer differently is fixed in the side that is wrong (#3305).

## Hooks and CI

Each check runs in one place: **commit** hooks are fast and static, **push**
hooks run the targeted Python and q suites the branch reaches, a pull request's
CI runs the gates and the q suite on PeachQ - the merge gate - and master's CI
(every push, and nightly) is the full run on PeachQ. `scripts/dev/ci_scope.py`
says in the "Scope" job's summary which groups ran and why.

Once per clone (`./install.sh --dev` does both):

```bash
pre-commit install                                  # commit, push, post-merge, post-rewrite hooks
python3 scripts/dev/merge_generated.py install      # merge driver for generated files
```

The driver keeps one side of a generated file on a merge or rebase; the
`regenerate-merged` hook then reruns its generator, and the file's `--check`
gate still decides. A merge that stops on another file runs no post-merge, so
the commit that concludes it (`git commit`, `git merge --continue`) runs
`regenerate-merge-commit` instead: it regenerates, and stops the commit until
you stage the result.

Full mode is one switch away:

```bash
UQF_HOOKS_FULL=1 git commit ...               # this commit's hooks in full
UQF_HOOKS_FULL=1 git push ...                 # this push's in full: the whole Python and q suites
python3 scripts/dev/hooks_full.py --all       # both over the whole tree
gh pr edit <n> --add-label ci:full            # CI: every job on this pull request
```

The KDB-X-only hooks (tagged `# kdbx-only` in `.pre-commit-config.yaml`), which
hosted CI cannot run, run in your push hooks when you have KDB-X.
