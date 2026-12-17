# Licensing

Everything in this repository is MIT licensed (see [`LICENSE`](LICENSE)),
**except** the vendored dependencies below:

Every tree under `lib/` is recorded in [`lib/VENDORED.toml`](lib/VENDORED.toml):
its upstream, pinned commit, licence and what was copied, with each file's git
blob id in `lib/.vendored/<tree>.tsv`. They are never edited here: the
`vendored` pre-commit hook (`python3 scripts/gates/check.py vendored`)
recomputes every file's blob id and fails on any byte that is not upstream's,
and `python3 scripts/dev/revendor.py <tree> [--commit SHA]` is the one way to
change a tree - it refetches upstream and rewrites the record in the same
commit. Four trees carry whitespace changes made when they were vendored; they
are listed, not accepted, in `lib/.vendored/<tree>.drift.tsv`.

- `tests/lib/qunit.q`, vendored from [TimeStored's
  qUnit](https://github.com/timestored/kdb/blob/master/qunit/qunit.q) (see also
  [the guide](https://www.timestored.com/kdb-guides/kdb-regression-unit-tests)),
  distributed under its own license (CC BY-NC-SA 2.0 UK -
  Attribution-NonCommercial-ShareAlike). That file's non-commercial term applies
  only to the test framework itself, not to `src/`; if you need to use this
  library commercially and want to keep a fully-commercial-license test setup,
  swap `tests/lib/qunit.q` for a permissively-licensed alternative (e.g.
  [q-unit](https://github.com/jasraj/q-unit) or
  [qtb2](https://github.com/ktsr42/qtb2)) - the `tests/lib/support.q` helper and
  all `test_*.q` files use only qUnit's documented
  `assertThat`/`assertEquals`/`assertTrue`/`assertFalse`/`assertError` API, so
  swapping frameworks should be a small, mechanical change.
- `lib/kdb-parquet/`, vendored from
  [DataIntellectTech/kdb-parquet](https://github.com/DataIntellectTech/kdb-parquet)
  at commit `e5cd641`. **Unlike the vendored files above, upstream has no
  LICENSE file at all** (verified against its full git tree, not just GitHub's
  auto-detection) - no explicit grant of rights exists, so ordinary copyright
  applies. It's vendored here regardless, at the repo owner's explicit choice;
  see `lib/kdb-parquet/NOTICE.md` for the full caveat plus what wasn't copied
  (the Arrow submodule) and why the checked-in `libPQ.so` (a Linux x86-64 build)
  can't be used as-is on this repo's primary macOS dev machine. Not loaded by
  `src/init.q` or anything else in this repo, and not verified working here -
  it's a native `2:` extension and would need a from-source rebuild for the
  target platform before it could be loaded. KDB-X also bundles its own official
  parquet module at `~/.kx/mod/kx/pq/`, worth checking as a licensed alternative
  first.
- `lib/unparse/`, vendored from
  [patmok/unparse](https://github.com/patmok/unparse) at commit `079b8a2`,
  unchanged. **Upstream has no LICENSE file** - no explicit grant of rights
  exists, so ordinary copyright applies and **no redistribution right is granted
  until upstream adds a licence**. Vendored here at the repo owner's explicit
  choice (#2263); see `lib/unparse/NOTICE.md`. It is loaded only when present,
  by `src/etl/core/qsql_text.q`, to print a source's query as qSQL in the TRACE
  log. A release carries no `lib/` but `kx-dbmaint`, so a released tree never
  ships it and falls back to the full parse tree.
- `lib/kdb-fix-adaptor/`, vendored from
  [DataIntellectTech/kdb-fix-adaptor](https://github.com/DataIntellectTech/kdb-fix-adaptor)
  (originally AquaQ Analytics') at commit `1194145`, distributed under the MIT
  License (full text at `lib/kdb-fix-adaptor/LICENSE-kdb-fix-adaptor`). A
  QuickFIX-based FIX engine for kdb+, a native `2:` library; it ships pugixml
  (MIT) and KX's `k.h`, and builds against QuickFIX, which is not included
  (QuickFIX Software License). Upstream calls it alpha and unused in production.
  Four compiled executables upstream committed and its `.gitignore` were not
  copied (#2292). `CMakeLists.txt` and `src/main.cxx` carry small local patches
  so that it builds against current QuickFIX and CMake (#2448); they are listed
  in `lib/kdb-fix-adaptor/NOTICE.md`. Not loaded by `src/` or anything else in
  this repo; compiled once, but never loaded or run: it needs KDB-X, since
  PeachQ has no `2:`.
- `lib/torq/`, vendored from
  [DataIntellectTech/TorQ](https://github.com/DataIntellectTech/TorQ) at commit
  `d9c2ec1` (TorQ 6.0.0), distributed under the MIT License (full text at
  `lib/torq/LICENSE-torq`) - permissive and fine to combine with this
  repository's MIT code. TorQ is a full kdb+ production framework (process
  management, tickerplant/RDB/HDB/gateway, EOD lifecycle, monitoring) - this
  library is a stateless collection of pure pricing/risk/execution functions
  with no long-running processes for any of that machinery to manage, so nothing
  in `src/*.q` calls into it. Not loaded by `src/init.q` or anything else in
  this repo, and not verified working here; vendored for reference only, at the
  repo owner's explicit choice.
- `lib/qAutomatedTrading/`, vendored from
  [shahrzl/qAutomatedTrading](https://github.com/shahrzl/qAutomatedTrading) at
  commit `e508156`, distributed under the MIT License (full text at
  `lib/qAutomatedTrading/LICENSE-qAutomatedTrading`) - permissive and fine to
  combine with this repository's MIT code. A small automated-trading example
  (tick replay, order management, a portfolio/P&L tracker) - the part of
  interest here is `histTickData/timersvc.q`'s pattern for simulating a live
  feed from historical data: load a CSV into a table, then a `.z.ts` timer
  callback advances through it row-by-row on a fixed interval, publishing each
  row rather than generating the whole synthetic dataset upfront in one
  vectorized batch (uqf's own `scripts/*.q` examples do the latter). Not loaded
  by `src/init.q` or anything else in this repo; vendored for reference only.
- `lib/ml/`, vendored from [KxSystems/ml](https://github.com/KxSystems/ml) at
  release `4.1.0` (commit `5509fa6`), distributed under the Apache License 2.0
  (full text at `lib/ml/LICENSE-ml`) - permissive and fine to combine with this
  repository's MIT code; Apache 2.0 asks that its licence and any NOTICE travel
  with redistributed copies, which they do. KX's machine-learning toolkit
  (`.ml`), with its `nlp` (`.nlp`) and `automl` (`.automl`) modules. Four
  pickle-based example models were not copied - see `lib/ml/NOTICE.md`. Not
  loaded by `src/init.q` or anything else in this repo, and not verified working
  here: it needs a Python bridge (PyKX or embedPy) that PeachQ does not support.
  Vendored for reference only, at the repo owner's explicit choice.
- `lib/kx-dbmaint/`, vendored from
  [KxSystems/dbmaint](https://github.com/KxSystems/dbmaint) (`dbmaint.q` and its
  `docs/reference.md`) at tag `4.0.0`, commit `45ceda1`, distributed under the
  Apache License 2.0 (full text at `lib/kx-dbmaint/LICENSE-kx-kdb`) - permissive
  and fine to combine with this repository's MIT code; Apache 2.0 asks that its
  licence travel with redistributed copies, and release artifacts carry it
  explicitly (the one part of `lib/` they include). KX's database maintenance
  module, loaded by `scripts/hdb/fill.q` for `uqs data check --apply` and by
  `scripts/hdb/alter.q` for `uqs data alter`; it needs the `kx.os` module.
  Provenance in `lib/kx-dbmaint/NOTICE.md`. Distinct from the unmodified fixture
  copy inside `lib/torq`, which nothing here uses.
- `lib/torq-finance-starter-pack/`, vendored from
  [DataIntellectTech/TorQ-Finance-Starter-Pack](https://github.com/DataIntellectTech/TorQ-Finance-Starter-Pack)
  at commit `50fcd5a`, distributed under the MIT License (full text at
  `lib/torq-finance-starter-pack/LICENSE-torq-finance-starter-pack`) -
  permissive and fine to combine with this repository's MIT code. The layered
  reference application built on top of `lib/torq` - a full example data-capture
  system (feed handlers, tickerplant, RDB, an HDB with two days of sample
  quote/trade data, gateway config) rather than the bare framework TorQ itself
  is. Same rationale as `lib/torq`: this library has no long-running processes
  for any of that machinery to manage, so nothing in `src/*.q` calls into it -
  vendored for reference only, at the repo owner's explicit choice.
  `src/etl/plant_tables.q` declares this tree's own tickerplant tables, covering
  some of the same shapes (quotes/trades) without the process/feed-handler layer
  this pulls in. It can still be started up and queried, though - the `uqs` CLI
  (a Typer CLI) and `uqs-mcp` (a FastMCP server exposing the same controls as
  MCP tools) bridge it with `lib/torq` (see
  [docs/guides/uqs.md](docs/guides/uqs.md)) so the two vendored trees can run as
  one demo without either being modified.
