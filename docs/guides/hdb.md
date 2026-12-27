# Inspecting and maintaining the HDB

This page shows how to read the database's shape, repair and migrate HDB
partitions, compress them, replay a tickerplant log or an HDB and compare
tables.

## Reading the database's shape

`schema` lists the tables a running process holds and the shape of each.

```bash
uqs schema                  # every table on rdb1, with row and column counts
uqs schema fx_orderbook     # one table's columns, types and attributes
uqs schema 'crypto*'        # every table matching a pattern, one block each
uqs schema hdb1             # the history instead of today
uqs schema --port 6052      # a port directly, skipping PROC resolution
uqs schema -i               # browse it, re-read every 2 seconds
uqs schema -i --every 500ms # faster; --every 0 re-reads only on R
```

Quote a pattern, or the shell expands it against your filenames first. A
`float vector` column holds one list per row. An empty vector column reports as
`general` until a row exists, so a table can read `general` before its first
publish and `float vector` after.

## Missing partitions

```text
$ uqs schema hdb1
could not read the schema from hdb1 (6053):
  "./2015.01.07/arbitrage. OS reports: No such file or directory"
```

The table is not missing. A partitioned kdb+ database needs every table in every
partition, and one absent directory fails the whole query. The error names
whichever table sorts first, so it does not say which partition is short.

```bash
uqs data check           # which partitions are missing what
uqs data check --apply   # write each missing table and column, via vendored KX dbmaint
```

`--apply` shows what it would write and asks first. `--yes` skips the question,
and without a terminal `--apply` needs it. The fill is additive: an existing
table directory is left alone, and a second run changes nothing. Every command
that bootstraps the stack (`start`, `restart`, `exec`, `job run`,
`job backfill`, `data replay`, `data seed`) runs this fill, so you rarely need
it by hand; `status`, `query` and `stop` do not.

The fill and `uqs data alter` write through KX's dbmaint module, which needs the
`kx.os` module: PeachQ has it, and a KDB-X 5 install needs it added. Without it
they refuse, saying what to install, and write nothing.

## Bringing old partitions up to date

Partitions written by older versions can lack columns, or the row order, that
current code expects. `uqs data check` reports them, and
`uqs data check --apply` fixes them after asking. Run `--apply` yourself: the
fill that runs with every bootstrapping command leaves existing markout and
`market_data` partitions as they are.

Before the first `--apply`:

- Stop the stack. The `market_data` fix rewrites each partition that is out of
  order.
- Expect markout partitions to lose three columns. `contract_version`,
  `rate_timing` and `report_ccy` are folded into one `config_id`, which
  [`uqs data snapshot show`](uqs.md#configuration-snapshots) reads back.
- Check `scripts/hdb/clock_rules.csv`. The `clock` column of `executions` and
  `market_data` is filled from its rules, and a row no rule matches gets
  `unknown`, which markouts refuse. If a source is not covered, add a rule row
  (`table,market,name,clock`, where `*` as the name matches any source of that
  market). A partition already filled `unknown` is not revisited by a later run.

A table whose `.d` and column files disagree is reported on its own. A column
file that `.d` does not name, or a name in `.d` with no file, is left by a write
that stopped partway. `--apply` never writes over it: check the file, then add
it to `.d` or delete it by hand.

## Renamed or retyped HDB columns

`data check --apply` does not rewrite existing columns. When a release renames
or retypes one, stop the stack and migrate each affected date and table.

```bash
uqs data migrate --table trade --date 2026-01-01 --rename old_price:price --cast price
uqs data migrate --table trade --date 2026-01-01 --rename old_price:price --cast price --apply
uqs data check
uqs restart hdb1
```

Without `--apply` the command is a dry run. `--apply` shows the same plan and
asks before writing, and `--yes` skips the question. `--cast` allows a type
change only when every value survives conversion back to its original type. A
stored column that the current schema does not name must be mapped with
`--rename`. The applied command prints the old directory's backup path for
rollback. It does not work on a segmented HDB.

An empty table that kept an obsolete schema is rebuilt from its current
declaration instead. The old table is kept at the reported backup path.

```bash
uqs data migrate --table trade --date 2026-01-01 --reset-empty          # eligibility and the schema change; writes nothing
uqs data migrate --table trade --date 2026-01-01 --reset-empty --apply  # after asking; --yes does not ask
```

## Rehearsing a migration on a sample

Rehearse a migration on a small copy before running it on production.
`data sample` copies at most `--rows` rows of each table per day into another
HDB, spread evenly over the day. It keeps column order, types and attributes.

```bash
uqs data sample --hdb /prod/hdb --into-hdb /tmp/hdb-rehearsal --date 2026-11-19 \
  --table quote --table trade --rows 1000                               # the plan; writes nothing
uqs data sample ... --apply --quiesced                                  # after asking
uqs data alter --table quote --hdb /tmp/hdb-rehearsal --rename bid:bid_px --apply   # the rehearsal
```

Symbols are decoded against the source's `sym` file and enumerated into the
destination's. A copied symbol column would decode there to the wrong values.

- The source is only read.
- The schema is checked against the destination's own table, if it has one,
  before anything is written.
- A table the destination already holds on a sampled day is refused. Pass
  `--on-conflict ignore` to keep it, or `replace` to sample over it.
- A day that has the source partition but lacks a table gets an empty table, so
  the destination stays queryable. So does each table the destination already
  holds and the run does not sample, in each partition the run adds, and each
  sampled table new to the destination, in each partition it already has.
- `--apply` needs `--quiesced` (the source's writers are stopped, and its write
  lock is not held) or `--point-in-time` (accept a copy of files that may change
  as they are read).

Each table is staged beside the destination and moved in only when it is
complete. An interrupted run leaves no partial table visible, and the next
`--apply` removes its stage. A segmented HDB is not sampled.

## One table, in any HDB

`data check` and `data alter` also work on one table across a whole HDB: this
runtime's, a release's, or an attached TorQ stack's.

```bash
uqs data check --attachment pb-prod                          # the plan: which dates lack the table
uqs data check --attachment pb-prod --apply                  # write an empty one there, after asking
uqs data alter --attachment pb-prod --reorder time,sym,amount,note
uqs data alter --attachment pb-prod --reorder time,sym,amount,note --apply
uqs data alter --attachment pb-prod --undo /data/hdb.uqf-alter/20261028D101500123-pb.json --apply
```

Name the HDB with exactly one handle. The plan says which was used.

  | handle                             | the HDB                                                                                     | runs                                     |
  | ---                                | ---                                                                                         | ---                                      |
  | `uqs --target NAME data ...`       | the deployed release's own configured HDB                                                   | on the server, from the release          |
  | `uqs data ... --attachment NAME`   | the attachment's pinned `storage.hdb_dir`, else (a read only) its live wdb's `.wdb.hdbdir`  | on the stack's host, over ssh            |
  | `uqs data ... --hdb DIR`           | that directory                                                                              | on this machine                          |
  | none                               | this runtime's own HDB (what `--target` reaches on a server)                                | on this machine                          |

With `--attachment`, a pinned HDB that a live wdb of the stack contradicts is
refused. If the stack moved it, re-pin it with
`uqs job attachment add NAME --replace --repin-storage`. With `--attachment`,
the table defaults to the attachment's own. The q that writes the HDB must be
KDB-X: PeachQ is refused.

With `--attachment`, a command that writes follows the same rule as an attached
backfill. That is `data check --apply` and `data alter`, including the plan
`data alter` prints without `--apply`. The attachment must be `verified`
(`uqs job attachment status`) and must pin its HDB. A detached, rolled-back or
unverified attachment is refused, and so is an empty `storage.hdb_dir`: a write
never goes to the directory a wdb reports instead. `data check` without
`--apply` writes nothing, so it takes an attachment in any state and falls back
to the live wdb's `.wdb.hdbdir`. To write a directory no attachment vouches for,
name it with `--hdb DIR`.

`data check --table T` (or `--attachment`, `--hdb`) exits 1 when a partition
lacks the table, as the check of the whole runtime does, and with `--apply`
gives each such partition an empty one. The schema is this runtime's declaration
when it declares the table. Otherwise it comes from the latest partition holding
the table, or from `--template YYYY.MM.DD`.

`data alter [--table TABLE]` makes one change per run, in each partition holding
the table:

  | operation                     | writes                                                     |
  | ---                           | ---                                                        |
  | `--reorder c1,c2,...`         | each partition's `.d`; it must list every existing column  |
  | `--rename old:new`            | the column's files renamed, and `.d`                       |
  | `--attr col:p\|s\|g\|u\|none` | the column's attribute (its header)                        |
  | `--cast col:TYPE`             | the column, written beside it and renamed over it          |
  | `--map col:FROM=TO,...`       | a symbol column's values as longs, written like a cast     |

A cast to or from symbol is refused; `--map` is how a symbol column becomes a
long (`--map side:buy=1,sell=-1`): the map must be one-to-one and name every
value the column holds, or nothing is written. The partitions holding the table
must agree on its columns, order and types before `data alter` writes anything.

Dry run first. Both commands print the plan and write nothing until `--apply`,
which shows the same plan and asks once. `--yes` skips the question.

`data alter` writes a journal before its first write, beside the HDB at
`<hdb>.uqf-alter/<stamp>-<table>.json`. If a run stops part way, run the same
operation again to resume it. `--undo JOURNAL` puts back the journalled `.d` or
attribute, or renames the column back, and is a preview until you add `--apply`.
A completed cast is undone by a cast back, which is exact only for a lossless
cast. A cast keeps the column's compression and attribute, and its plan refuses
a cast whose values would no longer satisfy the attribute. `data check --apply`
journals its fill the same way: undoing it removes the empty tables it wrote,
each only while it is still empty. A journal undoes only the HDB it names.

An applied run holds the HDB exclusively ([who waits for
whom](#who-waits-for-whom)), on the host where it writes. While one run is
alive, a second is refused, naming it. A run whose ssh session was interrupted
can still be running on the stack's host. With `--attachment`, a run is refused
within an hour of the stack's end of day. With `--hdb`, end of day is not
checked, and the applied run (not the dry-run plan) prints the reload command
for you to run. On this runtime's own HDB, the HDB processes are asked to reload
on the runtime's ports. For a stack started with `--base-port N`, pass the same
`--base-port N`.

### Waiving a check on an attachment's HDB

Two of the checks before a write through `--attachment` may be waived for one
run, with a reason, by the mechanism an attached backfill uses
(`uqs override list` names them):

  | waiver                                      | taken by                           | lifts                                                       |
  | ---                                         | ---                                | ---                                                         |
  | `--skip-eod-fence` (`--override eod-fence`) | `data check --apply`               | the refusal within an hour of the wdb's end of day          |
  | `--override unverified-attachment`          | `data check --apply`, `data alter` | the refusal of a planned, applied or rolled-back attachment |

```bash
uqs data check --attachment pb-prod --apply --skip-eod-fence --reason "EOD finished early"
uqs data alter --attachment pb-prod --reorder time,sym,amount,note \
  --override unverified-attachment --reason "verify fails on the publisher only"
```

Each is warned about, shown in the result (`overrides` under `--json`) as
accepted, never as passing, and recorded before the write in the attachment's
`backfill_overrides.jsonl`, which `uqs job attachment show NAME` lists. If the
record cannot be written, nothing is written. A plan without `--apply` checks
nothing a waiver lifts, so it records nothing. A waiver is refused without
`--attachment`, and without `--reason`.

The rest are never waived, and a refusal names its check:

- `attachment-detached`: the stack is no longer the attachment's to write.
- `hdb-unpinned` and `hdb-pin-contradicted`: the write would go to a directory
  nothing names as the HDB.
- `backfill-running`: a change between a backfill's batches can leave partitions
  of two shapes.
- `stack-unanswered`, `writer-unreachable` and `clock-unknown`: missing
  evidence.
- `reload-in-progress`: the HDB is changing now.
- `eod-fence` on `data alter`: a change of shape racing an end of day leaves
  partitions of two shapes, which q cannot load whole.

To write a directory with none of these checks, name it with `--hdb DIR`.

### On production

For a table a backfill wrote into a production TorQ HDB on some dates only:

1. Attach the job if it is not attached (`uqs job attachment add`, which leaves
   it `verified` with its HDB pinned), with `--ssh` naming an account on the
   HDB's host that can write it. Check that
   `ssh -o BatchMode=yes USER@HOST true` works.
2. Let any attached backfill finish (`uqs job attachment status`), and pick a
   time well away from end of day.
3. Read the plan from `uqs data check --attachment NAME`. Check that the HDB it
   names is the directory you mean, then add `--apply`.
4. To change the layout, plan with
   `uqs data alter --attachment NAME --reorder ...` (or `--rename`, `--attr`,
   `--cast`), then add `--apply`. Keep the journal path the `--apply` run
   prints: each run names a fresh journal, so the path a plan without `--apply`
   prints is never written. `uqs data alter --attachment NAME --undo JOURNAL`
   takes it to reverse the change.

## Stale locks

A writer killed mid-run leaves its lock behind: the root lock, a claim or
pending marker in the register beside the root, or the sym mutex.
`uqs data locks` lists them, one row per entry with its holder and a state
(`live`, `stale`, `other-host`, `unreadable`). `--break` frees the stale ones,
the way the coordinator does, and nothing else; it exits 1 while a live,
other-host or unreadable entry remains. Remove one of those by hand once its
holder is known dead.

```bash
uqs data locks                     # this runtime's HDB; --hdb DIR for another
uqs data locks --break             # frees the stale entries only
```

## The sym file

A symbol column stores positions, so a sym file that is missing, or an earlier
and shorter copy, must get no new entries: the next batch would take positions
the stored partitions already use, and they would read as its symbols. Every uqf
write, a TorQ WDB savedown in a stack uqs runs, `uqs data seed` and
`uqs data sample --into-hdb` refuse such an HDB and write nothing, and `wdb1`
and the replay process do not start on one. The way out:

1. Put the HDB's own sym file back from a backup. An older copy will do, as long
   as it holds every position the partitions need: `uqs data sym check` names
   the columns that need more.
2. Restart the WDB (`uqs restart wdb1`), even if it kept running. Its start
   deletes what it had saved of today and makes it again from the tickerplant's
   log, against the file as it is now.
3. If no copy holds what a partition needs, move that day's directory out of the
   HDB, then make the day again: `uqs data replay`, or its backfills.

The check costs a file size and one short read. The size the file had when it
was last extended is kept beside the root, in `<hdb>.write.size`. Only a smaller
file, or a root with no complete record, is judged by the positions its
partitions hold: the date, month, year or int partitions and the splayed tables
at the root, as `sym check` walks them. Nobody waits for that scan, which takes
no lock; it runs for a minute at most in one process, says so at WARN, and the
next process that writes goes on from where it stopped. Deleting the record is
safe.

It does not see a sym file replaced by another of the same size or more, or an
entry a tool outside uqf added and that was then lost, and it does not open
nested columns: `uqs data sym check` reads everything.

Every enumerated column holds positions into a domain file at the HDB's root,
`sym` usually, and nothing else in kdb+ looks after it. `uqs data sym check`
reads every partition, table and enumerated column (nested ones too) and
reports, per domain, its entries and bytes, how many some column uses, and
duplicate symbols:

```bash
uqs data sym check                 # this runtime's HDB; --hdb DIR for another
uqs data sym compact               # the plan: writes nothing
uqs data sym compact --apply       # asks, then compacts
```

These are problems, and `check` exits 1 on any of them:

- a missing domain file, or one that isn't a symbol list;
- a column holding a position past the domain's end, named by partition and
  column. Those rows read as blank symbols with no error anywhere. A sym file
  cut short by a crash or a bad copy does this; restore an earlier copy (any
  copy at least as long holds the same entries) or rebuild the data from source;
- a `par.txt` segment that does not exist or cannot be listed (an unmounted
  disk, say), or a table whose `.d` or column file this q cannot read: a nested
  enumerated column on PeachQ is one. Such a column is never "not enumerated";
- a table a killed write left in `<hdb>.staging` (`uqs data check --apply`
  restores it);
- a compaction stopped part way.

`check` also lists what `compact` would refuse without the HDB being defective,
and does not exit 1 for it. That is the rule for what the tool cannot see.

**What it walks.** Every partition (a date, month, year or int) of the root or
of each `par.txt` segment, every splayed table at the root, every flat table
file at the root, and every column of each, nested ones too. A compaction
refuses what it cannot walk or rewrite: a flat table enumerated against a
domain, a directory that is not a partition, a table or a segment, and the WDB.
It also refuses while `<hdb>.staging/quarantine` keeps a copy of a table: the
copy is enumerated against the present domain, and its symbols would read as
others. Put the rows you want back into the HDB, then delete the copies; moving
them elsewhere does not help, since they still need this domain.

**The WDB.** A running WDB enumerates today's splays against this HDB's sym file
and keeps them in its own save directory, outside the root, where the compaction
cannot see them. Those rows would read as other symbols after it, and end of day
would move them into the HDB so. So `compact` is told the directory and refuses
while it holds anything: this runtime's own HDB names its WDB directory itself;
for an HDB named with `--hdb`, pass `--wdb DIR` or say `--no-wdb`. Nothing else
outside the root but `<hdb>.staging` is looked at: whatever else writes symbols
into the HDB is a writer, and the hold stops it.

`compact` rewrites each domain to hold only the symbols some column uses, each
once, in the order it held them, and re-enumerates every column against it.
Values, attributes (`p#` and `s#` stay true) and compression are kept. Any
problem, or anything it cannot see, refuses it. With `--apply`:

1. It holds the HDB exclusively, before it reads anything, and keeps the hold to
   the end: the scan that decides what is unused is made under it, and must find
   the plan you confirmed.
2. It copies each domain to `<hdb>.sym-backup-<time>/`.
3. It writes every new column and domain beside its live file, reads each back
   decoded, and refuses unless it gives the symbols the live one does. Nothing
   live changes.
4. It records the renames, with a checksum of each file, in
   `<hdb>.sym-compact.json`.
5. It makes the renames, reads the whole HDB again, and only if every column is
   there, nothing has a problem and no compacted domain keeps an unused entry or
   a duplicate removes the journal and asks this runtime's HDB processes to
   reload.

A run stopped during the renames is finished by the next `--apply`, in a copy of
the data directory or after a move too: the journal's paths are relative to the
HDB. A journal an older version wrote holds full paths and is finished only at
the place it names; elsewhere the run is refused and says how to get there. So
is a copy whose `par.txt` names segments outside the HDB, which it shares with
the original, or by full path inside the original: name its own there first.

A run stopped during the renames leaves the journal, and **every writer of the
HDB is refused until it is finished**: a claim, an exclusive hold and the sym
mutex all fail naming the journal, so nothing writes to a root that is half old
and half new. The next `compact --apply` finishes it, and nothing else. First it
checks each file against the journal and, if any changed since the plan, refuses
and moves nothing; then the files must be restored from before the compaction or
from the backup beside the root, and the journal removed by hand. Stop whatever
writes symbols to the HDB as values that are always new (order ids, say) first,
or the domain grows straight back: write them as strings.

`--attachment` is refused: a compaction needs every reader of the HDB reloaded,
which uqs asks only of this runtime's stack, or tells you for an HDB named with
`--hdb`.

## How the HDB is compressed

```bash
uqs data compress --report            # per table and column: algorithm, block size, ratio
uqs data compress --report --json     # the same, as one document
uqs --target uat data compress --report
uqs --target kdb_prd data compress --report --hdb /data/hdb   # a TorQ server without uqf
```

`--report` reads what the HDB holds and changes nothing. After the per-column
figures it lists the largest uncompressed partitions, then each partition that
is not in the order, or lacks the attribute, that `sort.csv` declares. The
report does not re-sort. On a large HDB it is substantial read I/O.

Under `--target`, `--hdb DIR` is a path on that target, which needs q and the
HDB and no uqf. Sorting is then judged only against `--sort-csv FILE`, also a
path on the target. This form reports only: it refuses `--apply`.

## Compressing the HDB

`data compress` brings the HDB's older partitions to the [compression
policy](../reference/compression-policy.md). Without `--apply` nothing changes.

```bash
uqs data compress                              # the plan, the estimate, the disk it needs
uqs data compress --table market_data --older-than 30d
uqs data compress --date 2026-11-02 --apply    # that day now, whatever the policy's minage
uqs data compress --apply                      # asks, then one partition at a time
uqs --target prod data compress                # a release's own HDB, run there
```

`--apply` asks first, and `--yes` answers. It stops before writing when a
filesystem is short of space. It compresses one partition at a time, oldest
first, and asks the HDBs to reload once after the last. Each partition is
compressed under a claim on just the tables compressed in it, and the reload
holds the HDB exclusively ([who waits for whom](#who-waits-for-whom)).
Partitions a backfill is still writing are `held` until it finishes. A file that
fails its check stops the run. Every partition already done is valid, and a
second run continues from there. `uqs activity list --action hdb.compress` lists
the runs.

## Compressing offline

`data compress --offline` compresses a local HDB in a q process of its own: no
housekeeping, no IPC, no reload. It does not stop or start anything, so you
quiesce readers and writers first, and reload the readers afterwards.

```bash
uqs data compress --offline --hdb /data/hdb --table trades_flat \
  --from 2024-08-01 --to 2024-09-01 --algo gzip --blocksize 17 --gzip-level 6 \
  --tmp-dir /data/hdb_tmp                    # preview: the plan, and everything it would write
uqs data compress --offline --report --hdb /data/hdb --table trades_flat \
  --from 2024-08-01 --to 2024-09-01 --tmp-dir /data/hdb_tmp    # state, and unfinished work
uqs data compress --offline --apply --quiesced ...             # asks first; --yes answers
```

The tables are named, the range is whole days (start included, end excluded),
and `--tmp-dir` is on the HDB's filesystem, so the install is a rename. Each
column takes the compression policy managed compression reads
(`scripts/torqconfig/compressionconfig.csv`): its own row's algorithm, block
size and level, else its table's, else the default's. `--algo`, `--blocksize`
and `--gzip-level` replace them for this run. A column the policy leaves
uncompressed (algorithm 0, such as `quote.time`) is held and never touched,
whatever `--algo` says. `--older-than` means what it means to managed
compression. Without a range it selects every partition at least as old as the
policy's minimum age for its table plus `--older-than`, counted from today as
TorQ counts it. With a range the policy's minimum age is set aside, and
`--older-than` alone bounds the age. The newest partition is never compressed: a
range that ends on it (`--to`, `--date`) is refused, and a selection with no end
of its own (`--older-than`, `--from` or `--days` alone) leaves it out.
`--stop-file FILE`, `--stop-at TIME` (with its timezone), a Ctrl-C, a SIGTERM
and a closed terminal end the run cleanly before the next column (a second
signal, two seconds or more later, ends it at once); `--reserve-bytes` is the
free space to keep. The codec must be one this q can write: `gzip` and `qipc` on
KDB-X and PeachQ, `snappy` where its library is present. An unsupported one is
refused by name, never replaced by gzip. A nested column is written in KX's `c`
and `c#` layout or the run is refused before it starts, which PeachQ always
does.

Each partition's table is worked under a claim on `table/partition`. Each column
is read, written compressed into `--tmp-dir`, and verified against its source:
content, type, attribute, and the algorithm, block size and level its file
reports. It is swapped in by rename only if the source has not changed since the
copy began and the partition is still not the newest, and the installed file is
verified again. A column already at the target is skipped, so a rerun resumes.
Only one column's backup exists at a time: it is deleted once its install is
journaled, so nothing here keeps the original.

The run ends `completed`, `stopped` (a stop file or time, exit 0; a signal, exit
130), `failed` (a column could not be done, the source untouched; exit 1) or
`recovery-required`. The first failure ends the run. The journal, one file per
column under `--tmp-dir`, is written by temp file, fsync and rename before each
step.

`recovery-required` means a run died between moving a source to its backup and
installing the copy. Nothing repairs it for you. `--report`, and the next
`--apply`, name each file's live and backup paths. For each backup that is
present, `mv BACKUP LIVE` puts the original back; then delete the journal entry
and rerun. Until then every write to that table's day is refused, in a copy of
the HDB or after a move too, and the log gives the commands: they put the
originals back, then remove the marker in `<hdb>.staging/compress` and the
journal entry. A copy that finds only the original HDB's backup copies from it
and leaves it. When a column is nowhere to be found no command is given:
deleting the marker anyway lets writes in, and that table's day is then to be
refilled. Nested columns written by KX's own tools have not been checked against
this layout in production.

## Who waits for whom

Every uqf process that changes an HDB goes through one coordinator for its root
(`src/etl/core/io_hdb_claims.q`). It holds the root in one of two ways:

  | Holds                                     | How                                                                                     | Who                                                                                                                                                                                                                           |
  | ---                                       | ---                                                                                     | ---                                                                                                                                                                                                                           |
  | the root, exclusively                     | `<hdb>.write.lock`, taken once no claim is live, then the sym mutex; new claims wait    | `data migrate`, `data sample`, `data alter`, `data replay` (for the whole run), every reload (the CLI's, the scheduled compression's, a backfill's), a backfill's flush, finish and recover, TorQ's end-of-day sort and merge |
  | a claim on `table/partition` or `table/*` | an entry in `<hdb>.write.claims`; claims that share nothing run at once                 | a backfill's write (`table/*`), a compression (`table/partition`)                                                                                                                                                             |
  | the sym mutex                             | `<hdb>.write.sym`, around each enumeration against the sym file                         | a backfill's write, inside its claim; a TorQ WDB savedown or empty-table init                                                                                                                                                 |

So two backfills of different tables write at the same time, and a compression
holds off only the backfills of the tables it is compressing.

A claim is a write unless it says it is a read. A process reading the
partitions' files directly takes a read claim on each `table/partition` it
reads: reads of one partition run at once, and a read waits for a write that
overlaps it, as a write waits for the read. A write that has to wait leaves a
pending marker beside the claims, and a new read of what it waits for waits
behind it, so a stream of readers cannot hold a writer off until its wait runs
out. A claim recorded without a mode, by a process older than read claims, is
taken as a write. A process that holds a claim takes nothing else on that root,
only the sym mutex: an exclusive taker waiting for its claim to end keeps the
root lock, so a second claim or an exclusive hold taken inside the first would
wait on the taker, which waits on the claim, until one of the two waits runs
out. A writer claims everything it needs in one claim. Whoever waits reports it
at once and every 30 seconds, naming the holder and its operation. A holder that
died is found by its pid and host and set aside.

TorQ's writes are fenced in only in a stack uqs runs
(`scripts/processes/uqs_hdb_fence.q`), not in an attached stack. End of day
waits up to six hours rather than fail; the reload and the WDB's next-day
initialisation that end it run once its hold is given up, since the WDB may be
waiting on the sym mutex and cannot answer a call made from inside it; a
backfill behind it fails its window after its own wait, and the next run writes
it again.

### A backfill reading the HDB's files

`hdb_market_data` and `hdb_reference_price` read the stack's HDB either over
IPC, from an HDB process, or straight from its partitions, with no process at
all. Their credential decides, and they share one: `hdb`.

```bash
export UQF_SOURCE_CRED_HDB=/data/hdb        # from the files
export UQF_SOURCE_CRED_HDB=localhost:6053   # over IPC, from hdb1
```

A row for `hdb` in `sources.csv` does the same, and a source's own variable or
row points that source alone elsewhere. From the files, a read:

- memory-maps the column files and copies out only the window's rows, so the
  worker's memory is the rows it reads, not the partitions;
- takes a read claim on what it reads, so end of day, a compression or a
  backfill rewriting the same date waits for it, and it for them; it never sees
  a partition half-written;
- refuses a date a backfill appended to and has not finished sorting;
- refuses a date whose columns have different lengths, looking at the columns it
  asked for and at the table's first and last, and a table directory with no
  `.d`: a killed append or a cut file. Rerun the worker that writes the date,
  which repairs it or says why it cannot, or restore it. Over IPC there is no
  such check: on KDB-X, q's own select silently returns fewer rows;
- runs the same mapped search (`.qetl.mapped.*`) the HDB process runs for a
  reference price, against the files.

It needs the HDB on a local disk: on a network filesystem a file another host
replaces under a mapping can stop the worker. The claims are written beside the
HDB, so its parent directory must be writable, or the run needs `--no-lock`.

### Running one backfill without locks

Locking is the default, and stays it. For the occasional run that has to go
ahead regardless, `uqs job backfill ... --no-lock` lifts the locks for that one
run (`--reason TEXT` says why, and is optional but worth giving):

```
uqs job backfill demo_deals_backfill --source-version v1 --date 2026-09-13 --no-lock --reason "rerun after the stuck lock"
```

It takes no worker instance lock, no HDB claim, exclusive hold or sym mutex,
and, with `--attachment`, no attachment file lock. The ledgers' own brief file
locks stay, because they protect the worker's files, not the HDB. Another
process, a compression or another `uqs` command is not affected: only the run
that asked skips what it would have taken, and nothing is saved, so the next run
is locked again. An unlocked run writing alongside compression, end of day or
another writer can corrupt a partition. The run says `locks lifted for this run`
at WARN when it starts; `--mode plan` shows a `LOCKS` line; an attached run adds
a `no-lock` entry to its `backfill_overrides.jsonl` (`uqs job attachment show`
lists it), and a run in a stack adds one to the runtime's
`start_overrides.jsonl`. It is not available with `--writer`.

### Starting processes without locks

`uqs start PROCS --no-lock` and `uqs restart PROCS --no-lock` (`--reason TEXT`
says why) start those processes without their locks: the pipeline and stream
writers, the HDB fence in `wdb1` and `sort1` (savedown and end of day take no
sym mutex and no exclusive hold) and compression in `housekeeping1` (no
partition claim, no root hold for its reload). The flag goes on their start line
as `-no_lock` (the reason as `-lock_reason`, hex-encoded), so only the processes
that command starts are affected, and nothing is saved: the next start without
it is locked again, and `uqs restart` without it puts the locks back. A process
that takes no locks ignores it. Each process logs `locks lifted for this run` at
WARN when it starts, the command warns about the risk, and each use adds an
entry naming the processes and the reason to the runtime's
`start_overrides.jsonl`. The risk is the backfill's: a process writing alongside
compression, end of day or another writer can corrupt a partition.

## Replaying a tickerplant log

`data replay` runs TorQ's `tickerlogreplay`, the `tpreplay1` process. A replay
deletes each table it replays from the day's partition before it writes it, so
rows there that are not in the log are lost.

```bash
uqs data replay                                                   # the plan; runs nothing
uqs data replay --date 2026-09-22 --table quote --table trade --apply
```

`--apply` shows the plan and asks first, and `--yes` answers. The log directory
and schema are read from the running plant, and the database from the hdb
process on the same stack. To replay a log after its stack has stopped, give
`--tplogdir`, `--schema-file` and `--hdb` yourself. `uqs data replay PROC` picks
the plant when more than one is up with a log of its own.

It replays the tables you name with `--table`, or every table the log has rows
of; the plan lists them. No other table is touched: a table the plant knows but
logged nothing for keeps its partition, and so does one only a backfill wrote. A
table of the schema that the day has no partition for is written empty, as a
partitioned database needs. Before anything starts it refuses a name the log has
no rows of, a table the schema file does not define, a torn or missing log file,
and a log whose tables cannot be told. A gzipped log is replayed on Linux only.

A day the plant is on, or whose end of day is still to run, is refused. A day
whose end `wdb1` did not see is written by this command and by nothing else: see
[a day never reached the HDB](when-it-breaks.md#a-day-never-reached-the-hdb).

A segmented HDB (`par.txt`) is replayed into the segment q assigns the day to. A
segment added to `par.txt`, or moved in it, reassigns the days written before: a
replay of a day another segment holds is refused, naming where to move it.

A table can hold both logged rows and rows a backfill published. When the
coverage ledger claims rows of it for that day, the replay is refused until you
name it:

```bash
uqs data replay --date 2026-09-22 --replace-backfilled quote --apply
```

For an attached stack's database the ledger is the attachment's; if the
attachment is gone, the replay can only warn. The option deletes the backfilled
rows, withdraws every claim over them whole, and prints the `uqs job backfill`
command that puts them back; run it after the replay. A ledger kept outside this
data directory (by `UQF_STATUS_DIR`, or because the directory is a copy whose
last start used the original's) is left as it is and named, as `uqs clean` does:
its claims may be another HDB's. The refill is then given under another
`--source-version`, for when they are this one's. When such a ledger cannot be
read, the replay is refused until `--replace-backfilled` names the tables. A
backfill that appended gets one command per window. Where such a window wrote
other days too, repeating it would store their rows twice: the replay then gives
a `--on-conflict upsert` command, or, for a table without a key or a writer that
only appends, says which rows to remove by hand. Remove only the rows that
backfill wrote, never a whole day: it may hold rows of the log or the live
stack, which no refill brings back. The refill of an attached stack that needs
an `--override` also needs a `--reason` from you. Rows the ledger does not
record, such as those of `data seed`, are lost without a warning beyond the
question `--apply` asks.

A replay that is refused or dies before it deletes a table gives that table its
claims back, and there is then nothing to refill. If the `uqs` that runs it is
killed, the claims stay withdrawn: look whether the backfilled rows are still
there before you refill them.

Rows that went through a receiver (`--writer`) are also in the receiver's batch
journal, which would answer the refill as already written. The replay takes them
out of a journal beside the ledger, and is refused while that receiver runs:
stop it first. For a journal on another machine the refill says what to do
there.

The replay holds the HDB root exclusively until `tpreplay1` has finished, so no
backfill, compression or end of day writes beside it. It is refused, naming the
holder, when something else holds the root; `uqs` waits for the process to exit.
Once it has, and before the root is released, the stack's hdb processes that
serve the replayed database are reloaded, so a query sees the days it wrote; one
that cannot be reloaded is reported, and `uqs restart hdb1` reloads it. The RDB
and the gateway are then told of the day, as at an end of day.

## Replaying an HDB into a stack

`data replay --into-tickerplant` is the other direction: it takes a range of an
HDB's tables and publishes them into a tickerplant you name, to stress-test or
rehearse a stack with recorded market data. It reads the HDB, publishes through
the target's tickerplant, and writes nothing else.

```bash
uqs data replay --into-tickerplant --hdb /data/hdb --from 2026-11-17 --to 2026-11-18 \
  --port 25100                                    # the plan; publishes nothing
uqs data replay --into-tickerplant --hdb /data/hdb --date 2026-11-17 --port 25100 \
  --speed 10 --start-offset 1h --apply            # asks first; --yes answers
```

The tables default to `crypto_book` and `crypto_public_trades`; `--table` names
others, any plant table. A date of the range whose partition lacks a table is
named in the plan and skipped. They are merged by `source_time` (a table without
one, or a row with it null, by `time`), ties in the order the tables are named.
The range is a date or a timestamp and cuts by event time. `--speed N` replays N
times as fast as recorded (1 is real time, 0 as fast as the target takes it);
`--start-offset DURATION` skips into the range. A q process of the command does
the pacing and the publishing, so Python is not in the loop, and it holds only
the event times of the rows in range, never a day of books. `--progress-every`
sets how often it reports. The summary gives rows per table, the largest lag
behind schedule, and drops (batches the target refused).

The tickerplant stamps `time` itself, so on the target `time` is when a row was
replayed and `source_time` is when it happened. The target must define the
tables with the same columns, which the plan checks, so a missing one is refused
rather than discarded silently.

The target is never guessed. `--port` is required (`--host` if it is on another
machine), and a port that belongs to the stack whose HDB is being read is
refused, since the rows would become that stack's history. Point it at a scratch
runtime: `uqs data sample` copies a slice of an HDB, and a runtime on another
base port takes it.

`--stop-file FILE`, `--stop-at TIME`, a Ctrl-C, a SIGTERM and a closed terminal
end the run cleanly between batches, never inside a tie, and print the command
to resume it: `--from` is the first event not sent, so the rest is sent exactly
once. A second signal, two seconds or more later, ends it at once. After a
SIGKILL of `uqs` nobody prints the resume point: take the latest `source_time`
the run sent from the target's tables, and resume with `--from` there; the rows
of that one instant are sent again. A stop waits for an event whose own date is
the partition it is filed in, since `--from` reads from the partition of its
date: a row filed just across midnight is sent before the run stops. A lost
connection ends the run the same way, but the batch in flight may have been
stored and is then sent again; a connection lost at a row filed across midnight
names no resume point. Order is exact within a date partition and partition
order across them: a row belongs to the partition of its plant `time`, and a
`source_time` just across midnight is not moved. It replays recorded data as it
is: it adds no gaps, bursts or crossed books.

## Checking a dataset's producers

A dataset can be filled by more than one job, such as a polling feed and a
backfill of the same table. `uqs job check DATASET` checks, read only, that they
fit the destination, agree with each other and miss nothing.

```bash
uqs job check demo_deals --date 2026-09-11 --scope sym=EURUSD --gateway gw1:6060
```

It reports four results: `schema`, `behaviour`, `cross_mode` and `completeness`.
Each is `PASS`, `FAIL` or `UNVERIFIED`. A check that could not run reads
`UNVERIFIED`, with the reason. `cross_mode` needs the dataset's declared basis
(`events`, `revisions` or `final_state`). The command exits 1 on `FAIL`, and
with `--fail-unverified` on `UNVERIFIED` too.

## Comparing a table on two endpoints

`uqs data diff` compares one table, or several, on two endpoints. An endpoint is
`local` for this machine's stack, or a deploy target.

```bash
uqs data diff --left local --right prod --table demo_deals --date 2026-09-11 \
    --filter sym=EURUSD --limit 5000 --source-version v1
```

It compares each side's schema, at most `--limit` rows per side in the window,
and, with `--source-version`, the published coverage. Rows are paired on the row
key the table's producers declare. `time` is left out, because each side stamps
it on receipt.

The outcome `equal_in_sample` does not mean the tables are equal. Its label says
whether every row in the window was read on both sides or the read stopped at
`--limit`. Narrow the window or raise `--limit` to read it all. The command
exits 1 on any other outcome.
