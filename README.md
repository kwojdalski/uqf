# uqf

uqf is a q/kdb+ repository for building and running an electronic trading data
platform. It contains a pipeline framework for data engineering, a quantitative
library, data processing for market data, and the tools that start, inspect and
configure the whole stack. The `uqs` command line and its MCP server operate the
stack.

## Features

- **Pipeline framework.** Declare a source, a transform and a worker in q. The
  framework runs windows, retries and checkpoints, and records which time ranges
  are complete in a bitemporal coverage ledger.
- **Quant library.** Pure q functions with no I/O: forwards, options and Greeks,
  position risk, VaR and execution analytics.
- **Market data processing.** Wide venue order books, microstructure features,
  volatility estimators and data-quality checks.
- **Stack operations.** `uqs` generates TorQ configuration, starts, stops and
  queries processes, and reads their logs. Generated files are checked against
  their sources.
- **Interfaces.** An HTTP gateway, a React browser application, an Airflow
  sensor and an MCP server expose the same stack.

## Architecture

![Four nested boxes, from the outside in: a real production system, uqf, TorQ or other frameworks, and pure q/kdb+. Each box lists its distinctive parts as badges, such as operators and access control, declarations and markouts, tickerplant and HDB, aj and qSQL](docs/diagrams/uqf-containment.svg)

The diagram shows scope and composition. Each layer lists the parts it is known
by; bold ones are its main parts. uqf is written in q/kdb+ and runs on TorQ or
on other frameworks. It does not own the vendored TorQ code in `lib/`, which is
never edited here. The boxes are not authorization boundaries, and the diagram
does not say that uqf or an AI agent operates a production system on its own.

uqf supports human-directed agentic AI work. An agent or a person can use:

- inspectable schemas and contracts;
- deterministic CLI and MCP operations;
- previewable plans and dry runs;
- generated configuration and operational surfaces;
- reproducible tests;
- status, audit and provenance records.

Production actions stay subject to operator approval, access control and
organizational policy.

[`docs/architecture/stack.md`](docs/architecture/stack.md) describes the running
stack.

## Getting started

Install `uqs`, start the stack and check it (the requirements are under
[Installation](#installation)):

```bash
./install.sh
uqs start all
uqs status
```

Run the quant library in a plain q session, with no stack:

```bash
q src/init.q
```

```q
q).qf.px.gk_call[1.10;1.12;0.045;0.02;0.10;0.75]   / Garman-Kohlhagen call premium
```

Run commands from the repository root. [Running the stack](docs/guides/uqs.md)
covers the next steps, and
[`scripts/examples/notebooks/`](scripts/examples/notebooks/README.md) holds q
notebooks that explain the framework by running it.

## Use cases

- Land and backfill market data with bounded workers, and see which ranges are
  covered.
- Add a streaming job or a feed with one command: `uqs job new` writes the
  files, and `--dry-run` shows them first. See [Adding a data
  pipeline](docs/guides/new-pipeline.md).
- Price FX forwards and options, and measure execution quality after a trade.
- Query live and historical data, or inspect and maintain the HDB.
- Let an MCP client drive the stack through the same commands a person types.

## Installation

KDB-X is the preferred q interpreter and the one this repository is verified
against. Its Community Edition is free; install it from the [KX
guide](https://code.kx.com/get-started/install.html). You also need
[uv](https://docs.astral.sh/uv/) for the Python packages and `uqs`.

`./install.sh` checks these tools, says how to install any that is missing, and
installs `uqs`. It never runs `sudo`. `./install.sh --help` lists the options
for development, the browser application and ODBC.
[Prerequisites](docs/reference/environment.md#prerequisites-not-configuration)
lists every optional tool and how to choose another q interpreter.

## Components

  | Component                   | Where                                                                                                                        | What it does                                                         |
  | ---                         | ---                                                                                                                          | ---                                                                  |
  | **Data engineering**        | [`src/etl/`](src/etl)                                                                                                        | The pipeline framework and its coverage ledger                       |
  | **Quant library**           | [`src/foundation/`](src/foundation), [`pricing/`](src/pricing), [`portfolio/`](src/portfolio), [`execution/`](src/execution) | Pricing, risk and execution analytics                                |
  | **Data processing**         | [`src/market_data/`](src/market_data)                                                                                        | Order books, microstructure, volatility and data-quality checks      |
  | **Stack and orchestration** | [`scripts/`](scripts), [`python/uqs/`](python/uqs)                                                                           | The running stack, and the `uqs` CLI and MCP server                  |
  | **Scheduling and access**   | [`python/uqf_airflow_provider/`](python/uqf_airflow_provider), [`python/uqf_frontend/`](python/uqf_frontend), [`web/`](web)  | An Airflow sensor, an HTTP gateway and a browser application         |
  | **Database metadata**       | [`src/metadata/`](src/metadata)                                                                                              | Partition profiling of an HDB ([guide](docs/guides/metatables.md))   |

## Documentation

[`docs/README.md`](docs/README.md) is the index of every page. Each directory
answers one question:

- [`docs/guides/`](docs/guides/README.md): how do I do this?
- [`docs/scaffolding/`](docs/scaffolding/README.md): how do I create a job of
  one type?
- [`docs/services/`](docs/services/README.md): what does each process do?
- [`docs/architecture/`](docs/architecture/README.md): why is it built this way?
- [`docs/reference/`](docs/reference/README.md): what is the contract?

Short answers are in the [FAQ](docs/faq.md).

## Contributing

This repository accepts pull requests from its owner only; to report a bug or
propose a change, open an issue. See [`CONTRIBUTING.md`](CONTRIBUTING.md), which
also explains hooks and CI. To run the tests:

```bash
uv run pytest -n auto --dist loadgroup
```

A test whose interpreter is missing is skipped, and the output says so.
[`CONTRIBUTING.md`](CONTRIBUTING.md#running-the-tests) lists the other
selections.

## License

This repository's own code is MIT licensed: see [`LICENSE`](LICENSE). Vendored
dependencies under `lib/` and `tests/lib/` have their own terms, and one of
them, the qUnit test framework, is non-commercial.
[`LICENSING.md`](LICENSING.md) lists each one.
