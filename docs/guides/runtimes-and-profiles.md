# Runtimes, profiles and status

## What actually starts

A plain `uqs start` starts the processes marked `startwithall=1`. In the default
runtime these are the vendored starter pack's rows plus uqf's own pipelines.
`uqs process list` shows every declared process, its port and `startwithall`.

`reporter1`, `filealerter1`, `dqc1`/`dqcdb1` and `dqe1`/`dqedb1` stay off
because of the KDB-X community edition's connection limits. `killtick` and
`tpreplay1` are on-demand utilities.
[`data replay`](hdb.md#replaying-a-tickerplant-log) starts `tpreplay1` for one
replay.

After the launch, `start` and `restart` wait `--grace` (3 seconds by default)
and check every process they started. A process that died while loading fails
the command, which names it and prints the last lines of its log. With
`--follow` the stream shows that instead, so `--grace` is refused there.

### Runtimes

A runtime is a whole stack: its processes, tables, config layers, data directory
and base port. `uqf` is the default. `torq` is the starter pack as it ships,
with nothing of this tree's added.

```bash
uqs --runtime torq start      # or UQS_RUNTIME=torq uqs start
uqs runtime list             # each one: processes, tables, layers, data, ports, what is up
uqs runtime diff uqf torq     # what one has that the other lacks
uqs --runtime crypto runtime prepare   # install the bundles it declares
```

  |                | `uqf` (default)                                                         | `torq`                                                                                                           | `peachq`            | `crypto`                                                                                        | `fx`                                                                                        | `peachq-etl`                                                                        |
  | ---            | ---                                                                     | ---                                                                                                              | ---                 | ---                                                                                             | ---                                                                                         | ---                                                                                 |
  | processes      | the vendored rows, with overlays, plus every pipeline                   | the vendored `process.csv`: `feed1` on, `monitor1` off, each row without an access list given the starter pack's | as `torq`           | the vendored rows, with overlays, plus the `crypto` profile's pipelines and what they depend on | the vendored rows, with overlays, plus the `fx` profile's pipelines and what they depend on | as `peachq`, with overlays, plus its declared bundles' jobs and what they depend on |
  | tables         | `database.q` plus this tree's (`fx_orderbook`, the crypto mocks, ...)   | the starter pack's `database.q`: `trade`, `quote`, `packets`                                                     | as `torq`           | `database.q` plus the tables those pipelines read and write                                     | `database.q` plus the tables those pipelines read and write                                 | `database.q` plus the tables those jobs read and write                              |
  | config layers  | TorQ's, `scripts/torqconfig` and `scripts/torqcode`, the starter pack's | TorQ's and the starter pack's                                                                                    | as `torq`           | as `uqf`                                                                                        | as `uqf`                                                                                    | as `uqf`, from a flattened copy (below)                                             |
  | data directory | `output/uqs`                                                            | `output/uqs-torq`                                                                                                | `output/uqs-peachq` | `output/uqs-crypto`                                                                             | `output/uqs-fx`                                                                             | `output/uqs-peachq-etl`                                                             |
  | base port      | `6050`                                                                  | `6250`                                                                                                           | `6850`              | `6450`                                                                                          | `6650`                                                                                      | `7050`                                                                              |
  | interpreter    | KDB-X                                                                   | KDB-X                                                                                                            | PeachQ              | KDB-X                                                                                           | KDB-X                                                                                       | PeachQ                                                                              |

Port spans do not overlap, so `uqs start` and `uqs --runtime torq start` run
side by side with no flags; the same query against both shows whether a problem
is TorQ's or this tree's. Runtimes are declared in
[`python/uqs/src/uqs/runtimes.py`](../../python/uqs/src/uqs/runtimes.py), and
[sidecar bundles](sidecar-bundles.md#bundles-a-runtime-declares) covers the
bundles `runtime prepare` installs. It and `uqs job install` refuse to install a
bundle into a development checkout or worktree: run them in a separate clone
marked with `.uqf-instance`
([instances](sidecar-bundles.md#install-into-an-instance)).

`--profile` takes only the selected runtime's profiles (`uqs profile list`).
Start `crypto`, `fx` and `peachq` with one:

```bash
uqs --runtime crypto start --profile crypto   # cryptomock1, crypto_markout1 and what they read, on 6450
uqs --runtime peachq start --profile capture
```

- `crypto` and `fx` hold one profile's pipelines and everything they depend on.
  A plain `start` there leaves the profile's own leaves off.
- On `torq`, commands that work only on this tree's pipelines refuse, and
  `uqs runtime diff uqf torq` lists them. Its `essential` profile leaves out
  `feed1`, so nothing publishes. `feed` adds it. `torq` has none of the [query
  policies](../architecture/query-policies.md).
- `peachq` is `torq`'s stack on [PeachQ](https://github.com/peachq-org/peachq),
  with no connection cap and no licence needed. `capture` leaves out `wdb1`,
  `sort1` and `reporter1`, and a gateway query that routes to `hdb1` fails. So
  end of day and the HDB do not work there. `peachq-etl` is experimental, see
  [sidecar bundles on PeachQ](sidecar-bundles.md#peachq).

A new runtime's HDB holds only the starter pack's two sample partitions. To
compare it with `uqf` on the same history, copy `uqf`'s partitions of the tables
both declare. A partition the target already holds is skipped unless
`--on-conflict replace`. A running HDB sees the new ones once restarted. The
seed holds the target's write lock while it runs, so it refuses while a backfill
or another writer holds it. A segmented HDB (`par.txt`) on either side is
refused.

```bash
uqs --runtime torq data seed --from-runtime uqf             # the partitions it would copy
uqs --runtime torq data seed --from-runtime uqf --apply     # every table torq declares
```

### Profiles

A profile names the processes you came for, its leaves; everything they read is
derived from the dependency graph. Profiles are declared in
`python/uqs/src/uqs/model/profiles.py`.

A profile can leave a table unfed on purpose, for the subscribers it names in
`PROFILE_UNFED_INPUTS`: `crypto` leaves the FX tables its normalizers also map
unfed for those normalizers. Only they are exempt. Any other member reading such
a table brings its producer in, and `uqs job new --profile crypto` refuses a job
that reads one, because nothing in `crypto` would feed it: pick another profile,
or pass `--unprofiled REASON`.

```bash
uqs profile list
uqs start --profile arbitrage
uqs start --profile depth,arbitrage   # two profiles that fit together
uqs start --profile essential      # the TorQ stack alone, no uqf jobs
uqs start --profile essential vectorize1 cross1   # a profile plus named processes
UQS_LICENCE_CONNECTIONS=32 uqs start --profile all   # on a licence that allows it
```

Process names given beside `--profile` are added to the set. They are not
widened to what they read, and `all` cannot be added. `restart`,
`start --follow` and `stop --profile` take the same combination.

The community licence leaves fourteen tickerplant slots (sixteen connections,
two held back for ad-hoc handles). A profile start over the cap is refused
before anything starts; a positional start is only warned about. Two profiles
that each fit can be over together, as `fx` and `arbitrage` are. The table shows
the uqf runtime's profiles against those fourteen; `uqs profile list` reports
against this machine's licence.

<!-- BEGIN GENERATED profile table - scripts/generate/operational_docs.py; CI runs it with --check, so edit the profiles, not this table -->

  | profile     | leaves                                                                                                           | processes | plant slots          |
  | ---         | ---                                                                                                              | ---       | ---                  |
  | `all`       | `arbitrage1`, `cross1`, `crossarb1`, `fxorderbookfeed1`, `fxpositions1`, `last_value1`, `posbook1`, `vectorize1` | 29        | 19/14 - over the cap |
  | `arbitrage` | `arbitrage1`, `crossarb1`                                                                                        | 20        | 10/14                |
  | `crypto`    | `cryptomock1`, `crypto_markout1`, `crypto_book_1s1`, `crypto_trade_markout1`                                     | 20        | 10/14                |
  | `default`   | `posbook1`, `fxpositions1`, `fxorderbookfeed1`                                                                   | 22        | 12/14                |
  | `depth`     | `vectorize1`, `cross1`                                                                                           | 18        | 8/14                 |
  | `essential` | none - the TorQ stack alone                                                                                      | 14        | 4/14                 |
  | `fx`        | `posbook1`, `fxpositions1`, `last_value1`                                                                        | 23        | 13/14                |

<!-- END GENERATED profile table -->

`all` is the union of the other profiles' leaves and needs a larger licence: set
`UQS_LICENCE_CONNECTIONS` to your licence's concurrent connections and every
start is held to that budget. PeachQ has no cap. `all` leaves out `crypto`; ask
for both with `--profile all,crypto`.

`essential` is the TorQ stack with nothing on top. It also starts `reporter1`
and `tpreplay1`, which no other profile starts. `tpreplay1` exits at startup, so
expect it shown down. `--profile essential,fx` starts both sets. A profile stops
at a table fed from outside the stack: `fx` needs `crypto_book` but does not
start `cryptomock1`.

On a runtime with this tree's overlays, `housekeeping1` and `reporter1` read
`housekeeping.csv` and `reporter.csv` in the data directory. Every start
rewrites both, so the site's `appconfig` copies are not read.

### Skipping a start check

`start` and `restart` let you override two checks by name, for one command, with
a reason. `q-version-check` starts despite a KDB-X older than 5.0.
`profile-budget-check` starts a `--profile` past the connection-budget estimate.
Each use is appended to `start_overrides.jsonl` in the runtime's data directory.

```bash
uqs start rdb1 --override q-version-check --reason "checking which jobs load on uat's 4.1"
uqs start --profile fx --override profile-budget-check --reason "full licence on this host"
```

## Reading status

`uqs status` names the runtime and base port in its title. Its first line names
the q that runs the fleet and the connection budget that follows from it. The
whole command has one time budget, 120s by default. `uqs status --timeout 10`
fails fast and `uqs status --timeout 0` waits forever.

`Depends on` resolves a process's `Inputs` to the processes that produce them,
and names a table produced outside the process list as external.
`uqs status --columns status` drops the graph columns on a narrow terminal.

### Idle subscribers

A subscriber started without its producer comes up, heartbeats and reports `up`.
It receives nothing, and the only symptom is an output table that stays empty.
`start` and `restart` warn about it, and `status` lists such processes as
`up, but idle` with the command that starts the producer.

The same happens the other way round: restart the tickerplant (`stp1`) and the
TorQ subscribers that were already up (`rdb1`, `wdb1`, `sctp1`, `metrics1`) stay
subscribed to its previous run, up with a heartbeat `ok`, receiving nothing, so
every row from then on misses the RDB and the HDB. `start` and `restart` of the
tickerplant name them with the `uqs restart` command, and `status` flags any
that started before their tickerplant did. uqf's own jobs resubscribe
themselves.

The warnings never block a start. Processes named in the same command count as
present, so start a chain together; [`--profile arbitrage`](#profiles) starts
this one with both detectors, `arbitrage1` and
[`crossarb1`](../services/cross-arbitrage.md).

```bash
uqs start marketdata1 superbook1 arbitrage1
```

### Responds column

`Status` comes from a PID lookup, and a hung process still has a PID. `Responds`
asks every `up` process whether it can complete the kdb+ handshake within
`--probe-timeout` (0.5s by default). No q code runs on the process, and
`--probe-timeout 0` skips the probe.

  | Responds   | Meaning                                                                               |
  | ---        | ---                                                                                   |
  | `4ms`      | it answered, in that long                                                             |
  | `timeout`  | it accepted the connection but did not answer in time: busy, or at its connection cap |
  | `reset`    | it dropped the connection, as a process past its connection cap does to a new handle  |
  | `rejected` | it closed the connection without answering: it refused the credentials                |
  | `refused`  | nothing is listening on its port                                                      |
  | `unprobed` | up, but `status`'s own budget ran out before it was asked: listed as not answering    |
  | `-`        | not probed: the process is down, or has no port                                       |

### Batches column

A streaming job whose batch handler throws keeps its PID, heartbeat and
handshake, and drops the batch. `Batches` says what each job's batches did since
its last uptime beat, once a minute: `ok`, `failing (N)` with N its failed
batches so far, `stale` when the job stopped writing its beat (or its last one
is stamped in the future, from before a clock was set back), or `-` for a
process that runs no streaming job. `failing` is also what a job shows, with the
reason under the table, while its batches are handled and its data is short or
goes nowhere: carried positions known to be incomplete, a `kafka_feed1` that
cannot get its records through (brokers down, credentials refused, no such
topic, publishes refused), alerts no webhook takes, rows a polling feed holds
back because they are stamped in the future, a drop-copy log that is not there.
`uqs job gaps <job>` lists the span a failing job dropped.

### monitor1

`monitor1` is the only process that collects heartbeats. Without it the
Heartbeat column reads "not collected" on a healthy stack. Upstream ships it off
and uqs turns it on. `uqs config set monitor1 startwithall=0` restores the
upstream behaviour. If `status` cannot reach it in time, the column reads
"monitor1 could not be reached".

Under the community licence, coverage is partial. `monitor1` stops monitoring
`sortworker`, `reporter`, `housekeeping`, `feed`, then `metrics` processes until
the rest fit in its 16 connections. Those show `-` in the Heartbeat column, and
`start`, `restart` and `status` print one line naming the proctypes given up.
`backfill` workers are not monitored. On a fully licensed kdb+/KDB-X, or on
PeachQ, nothing is dropped.

## Default ports

Every port is the stack's base port plus a fixed offset. The base is the
runtime's own, listed in the [runtime table](#runtimes), and `--base-port <n>`
overrides it. `uqs process list` prints every port at the base in effect. The
generated [process table](../reference/processes.md) has them at the default.

## Changing a process's config

`uqs config set` writes an override to `python/uqs/process_overrides.csv`, which
belongs to this host and is ignored by git. Every command regenerates
`process.csv` and applies the overrides, so do not edit the generated file. A
change takes effect on the next `start` or `restart` of that process.

```bash
uqs config show fxfeed1
uqs config show fxfeed1 startwithall
uqs config set fxfeed1 startwithall=0
```

The fields are `process.csv`'s columns: `host`, `port`, `proctype`, `procname`,
`U`, `localtime`, `g`, `T`, `w`, `load`, `startwithall`, `extras`, `qcmd`. The
frontend's write API sets only `port`, `startwithall`, `localtime`, `g`, `T` and
`w`. The others choose what, how or where a process runs, so only
`uqs config set` on the host sets them.

A value with a comma, a double quote or a newline is refused. To pass a list,
separate it with spaces. A column TorQ lacks, such as `taskset_no` for CPU
affinity, must be declared in `UQS_PROCESS_FIELDS` for every command. See
[columns the site launcher reads](deploy.md#columns-the-site-launcher-reads).

```bash
uqs config set fxfeed1 "extras=-pairs EURUSD USDJPY"
export UQS_PROCESS_FIELDS=taskset_no
uqs config set stp1 taskset_no=3:5
```

### What sources connect to

`uqs config sources` shows the `sources.csv` the stack reads. For each source it
shows where the credential comes from and what would stop it resolving.
`uqs config sources stub duckdb_deals` adds a `SCAFFOLDED` row for that source
to the gitignored application layer's file, for you to fill in. See [where a
source
connects](../reference/pipeline-declarations.md#where-a-source-connects-sourcescsv).
