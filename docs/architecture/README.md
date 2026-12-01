# Architecture

Decisions that cut across services: why the tree is shaped the way it is, rather
than what it does or how to run it. A page here should still be worth reading
after the code it describes has been rewritten - if it goes stale the moment a
function is renamed, it belongs in [`reference/`](../reference/) or beside the
code as a qDoc block.

  | Page                                                                   | What it is                                                                                                          |
  | ---                                                                    | ---                                                                                                                 |
  | [`pipeline-philosophy.md`](pipeline-philosophy.md)                     | position: the ten beliefs `src/etl/` is built on, and what enforces each                                            |
  | [`pipeline-architecture-example.md`](pipeline-architecture-example.md) | synthesis: a desk system composed from the implemented services, in seven bands                                     |
  | [`stack.md`](stack.md)                                                 | the running stack: topology, the connection budget, the data pipeline table by table, config generation             |
  | [`markout-contract.md`](markout-contract.md)                           | implemented contract: one cross-asset markout core - columns, resolver, clocks, conversion, versioning              |
  | [`markout-memory.md`](markout-memory.md)                               | markouts over tens of terabytes of market data: mapped, never copied, with the measurements                         |
  | [`event-tape.md`](event-tape.md)                                       | design, implemented: the per-event order/trade tape and the features it unblocked                                   |
  | [`query-policies.md`](query-policies.md)                               | design: per-table query policies on the gateway's data-access API, and who is held to them                          |
  | [`cryptorust-discovery.md`](cryptorust-discovery.md)                   | one decision: why a non-listening process belongs in TorQ's client table and not its server one                     |
  | [`zero-downtime.md`](zero-downtime.md)                                 | design, **not built**: upgrading without an outage                                                                  |
  | [`bundle-overlay.md`](bundle-overlay.md)                               | design, **not built** (#2733): installing sidecar bundles outside the tracked tree                                  |

A design note opens with where it stands. Where one and the code disagree, the
code is right and the note is corrected. Positions, single decisions, the
synthesis and the stack page carry no status: they describe what is held or
implemented when you read them.

Not here: *how do I run this?* is [`guides/`](../guides/) and
[`services/`](../services/); *what does CI hold the code to?* is
[`reference/`](../reference/); *which process listens where?* is
[`reference/processes.md`](../reference/processes.md), generated from the
registry.
