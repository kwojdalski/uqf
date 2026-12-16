# Guides

How to do a thing, start to finish. A guide is written to be *followed* ---
every command in one has been run against this tree and its output is what was
printed --- where an [architecture](../architecture/) page is written to be
understood and a [reference](../reference/) page to be consulted.

  | Page                                                     | Answers                                                                                                                                                          |
  | ---                                                      | ---                                                                                                                                                              |
  | [`uqs.md`](uqs.md)                                       | running the stack: start, stop, list, clean up, install                                                                                                          |
  | [`runtimes-and-profiles.md`](runtimes-and-profiles.md)   | which processes start, reading `status`, ports, and changing a process's config                                                                                  |
  | [`logs.md`](logs.md)                                     | reading logs by process and channel, and finding where a process stopped                                                                                         |
  | [`connecting.md`](connecting.md)                         | querying a process, here or on a deployed target, tunnels, and the MCP server                                                                                    |
  | [`hdb.md`](hdb.md)                                       | the HDB: schema, checking and migrating partitions, altering a table, compressing, comparing                                                                     |
  | [`upgrading.md`](upgrading.md)                           | the commands that bring an existing HDB to a release that renamed a stored column                                                                                |
  | [`new-pipeline.md`](new-pipeline.md)                     | adding a pipeline end to end — a streaming job, or a source and a bounded worker, including the implementation                                                   |
  | [`when-it-breaks.md`](when-it-breaks.md)                 | a backfill that failed partway, or a streaming job that died: finding the cause and recovering                                                                   |
  | [`upgrading.md`](upgrading.md)                           | the commands an existing HDB needs when a release renames a stored column                                                                                        |
  | [`metatables.md`](metatables.md)                         | partition profiling over an HDB                                                                                                                                  |
  | [`config-audit.md`](config-audit.md)                     | recording runtime configuration changes, and joining them to who made them                                                                                       |
  | [`deploy.md`](deploy.md)                                 | building a release artifact, deploying it to a server with an existing TorQ, verifying it, and rolling back                                                      |
  | [`sidecar-bundles.md`](sidecar-bundles.md)               | packaging jobs kept outside the tree as a versioned bundle, installing it, and deploying selected jobs                                                           |
  | [`attach-existing-torq.md`](attach-existing-torq.md)     | attaching a job's table to a TorQ stack that is already running: plan, validate, apply, verify, start, detach                                                    |
  | [`odbc.md`](odbc.md)                                     | a private ODBC setup on a server, checking sources live, and gating a deployment on it                                                                           |
  | [`kafka-crypto-example.md`](kafka-crypto-example.md)     | Kafka to kdb+ end to end with a disposable broker: connectivity, permissions, restarts, redelivery, and a verifier that queries the RDB                          |
  | [`cryptorust-kafka-books.md`](cryptorust-kafka-books.md) | streaming cryptorust's order books over Kafka into `crypto_book_snapshot`: setup, run, check, and what breaks                                                    |
  | [`flow-segmentation.md`](flow-segmentation.md)           | grouping trades by the shape of their markout curve: declared parts, the statistics, fitting on the past, the job and its table, and what real time still needs  |
  | [`execution-benchmarks.md`](execution-benchmarks.md)     | thirty-odd execution benchmarks behind one call: the API contract, the levels, the registry, the jobs, their twins and the daily fit of the pre-trade cost model |
  | [`volatility.md`](volatility.md)                         | the volatility measures behind one call: the API contract, the registry, the measures, the live jobs, their twins and the daily model fit                        |
  | [`reference-prices.md`](reference-prices.md)             | defining a reference price from market data: rule tables, windows, `every`, fallbacks, the live job and its backfill                                             |
  | [`drop-copy.md`](drop-copy.md)                           | recording a venue's FIX drop copy into `order_events`, and reading the child-order lifecycle built from it                                                       |
  | [`real-time-subscribers.md`](real-time-subscribers.md)   | following a table live from outside: subscribing on sctp1, snapshotting through the gateway                                                                      |
  | [`upgrading.md`](upgrading.md)                           | what to run on an existing HDB when a release renames or retypes a stored column                                                                                 |

Choosing the *shape* of a new job, rather than walking one end to end, is
[`scaffolding/`](../scaffolding/). What one running service does is
[`services/`](../services/).
