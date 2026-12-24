# Adding a column to a live table (experimental)

`uqs table apply --experimental` brings a RUNNING stack up to the columns
`src/etl/plant_tables.q` declares, without a restart. q stays the authority: you
add the column to the file first, and this only does early what the next restart
would do. Off by default, and experimental: if anything here is in doubt,
restart the stack, which is always correct.

## What it can do

Add one or more columns at the **end** of one **unkeyed** plant table, nulls for
the rows already there. Each column is appended to the table's declaration in
`plant_tables.q`, and you name the table with `--table`:

```text
uqs table apply --table quote --experimental            # the plan: nothing changes
uqs table apply --table quote --experimental --apply    # asks, then does it (--yes answers)
```

Export `UQF_EXPERIMENTAL_LIVE_SCHEMA=1` where you run `uqs start` (see [the
environment reference](../reference/environment.md)): it makes the stack load
the live-schema files (stp1, sctp1, rdb1, wdb1 and tpreplay1) and the plant
define the change function. Without it nothing loads them, every process loads
exactly what it loaded before this feature, and nothing - the CLI, the MCP
server, a stray IPC call - can make a change. A process restarted by hand in a
shell without the variable starts without them.

## Who may call it

The plant's change function never accepts a subscriber's handle or the blank
login. Of the rest: with `UQF_LIVE_SCHEMA_USERS` unset only `admin`; with it
set, exactly the logins it lists (`admin` is not implied). Every uqf job and
publisher also logs in to stp1 as the shared `admin`, so with the default any of
them passes that check. To make the apply the only caller, give the CLI a login
of its own: list only that login in `UQF_LIVE_SCHEMA_USERS` on the plant (and in
stp1's password file) and export `UQF_LIVE_SCHEMA_CREDENTIAL=user:password`
where you run `uqs table apply`; the CLI then logs in to stp1 as that user.

## What the plan shows

The table and the columns it would add, every subscriber of the table and
whether it **takes the notice** or is **plain** (it keeps the old shape; see
below), the publishers whose last batch to the table was old-shape (login,
handle, when, rows: padded today, refused tomorrow; `uqs status` lists them
after the change), the memory each process holding the table needs for the new
columns, and every reason it would refuse.

The memory estimate is per column type: its width a row (guid 16, timestamp,
symbol, long and float 8, int and date 4, char and boolean 1), rounded up to a
power of two as q's allocator does. A nested column (a string) is estimated at a
conservative 64 bytes a row: the new rows are empty, but later ones are not. It
is compared with each process's own free memory: its `-w` limit less what it
uses, else the machine's memory less what every process of the stack uses. The
holders are `rdb1`, `wdb1`, `sctp1` and every job the plant lists as a
subscriber of the table.

## What it refuses, and why

Each refusal says what to do instead, which is always: restart the stack.

  | Refused                                                                         | Why                                                                                  |
  | ---                                                                             | ---                                                                                  |
  | no `--experimental`                                                             | it is experimental                                                                   |
  | the plant started without the switch                                            | the change function does not exist there                                             |
  | `--target`                                                                      | a deployed release gets a new `plant_tables.q` only with a release                   |
  | an attachment that has not opted in, or one without the capability              | an attached stack's plant is not ours to change (#3674, below)                       |
  | an attachment's HDB with no coordinator, unless `--override` says so            | its own writers do not honor uqf's HDB write lock (#3674, below)                     |
  | a plant that does not answer                                                    | down or frozen is not "started without the switch"; look at it                       |
  | a column renamed, retyped, dropped, reordered or inserted                       | only appended columns can be added live                                              |
  | a keyed table                                                                   | a key column cannot be added; value columns later (#3672)                            |
  | a table a subscriber holds keyed by a column that is not among its first        | its keyed order is not the plant's; the plant knows it from the subscription (#3680) |
  | tables with row numbers or declared conditions (`market_data`, ...)             | their columns must stay last                                                         |
  | a new column with a sort role in `plant_tables.q`                               | the running wdb and rdb keep the sort rules they started with                        |
  | `kafka_message`, `kafka_dead_letter`                                            | the envelope is shared by every topic                                                |
  | the plant's day rolls within the window (900 s, `UQF_LIVE_SCHEMA_EOD_WINDOW_S`) | the HDB fill races the end of day                                                    |
  | more than 1e8 rows, or over a quarter of a process's free memory                | adding a column allocates it in one step                                             |
  | a plant that batches in `memorybatch` mode                                      | it publishes rows it has not logged yet, so the marker could not be ordered          |
  | a subscriber that filters the table                                             | it would see a wider table than it asked for                                         |

## Attachments (#3674)

`--attachment NAME` changes the stack an attachment names instead of this
machine's own. It is refused by default; this machine's stack is never asked or
changed when it is given.

- **Opt in, by hand**: `"live_schema": true` in the attachment's
  `attachment.json` (a missing key means no).
- **A local apply ignores attachments**: without `--attachment` the command
  changes this machine's own stack however many attachments are configured.
- **The attached plant must authorize the attachment's login**: its change
  function accepts only the logins `UQF_LIVE_SCHEMA_USERS` lists on *their*
  plant (`admin` when it is unset, and never a subscriber's handle). If the
  attachment's user is not one of them the plant refuses the call and the apply
  reports it.
- **The columns are given on the command line**: `--column NAME:TYPE`, one per
  new column, a simple q type letter (`venue:s`). The attached stack has no
  `plant_tables.q` here, so the declared shape is the attached plant's live
  columns plus these. A column the plant already has with another type is
  refused; one it has with the same type is left alone.
- **Everything is asked of the attached stack** through the attachment's own
  channel (discovery, then each process, with the attachment's credential): the
  plant's survey and its day roll, the memory and rows of each process holding
  the table.
- **Capabilities, each a refusal that names it**: the plant has the change
  function (`UQF_EXPERIMENTAL_LIVE_SCHEMA=1` and this tree's overlay; an
  unmodified TorQ tickerplant does not, so this is for a stack that runs our
  overlay), and **every** subscriber of the table is registered as taking the
  notice (an attached stack gets no "plain" subscribers).
- **The earlier days** are filled through the attachment's pinned HDB, the path
  `uqs data alter --attachment` uses (verified attachment, its writers and end
  of day checked, over ssh on the stack's host): `hdb/alter.q -addcol`, with a
  plan, a journal and an undo
  (`uqs data alter --attachment NAME --undo JOURNAL`). The dry run prints how
  many partitions each column reaches. A nested column (a string) cannot be
  added this way and is refused.
- **No coordinator**: the attached stack's own writers (its WDB, sort and
  compression jobs, its end of day) take no part in uqf's HDB write lock, so
  nothing fences them while the column is added to earlier partitions. The apply
  is refused unless `--override no-hdb-coordinator --reason TEXT` says the run
  is attended; the reason is recorded. What could race is printed with the plan:
  a job rewriting or reloading a partition while it gets the column, and queries
  spanning dates that fail until the run ends.
- **Their declaration is theirs**: nothing regenerates a `plant_schema.json`
  here. Add the column to the attached stack's own declaration, or its next
  restart drops it (the apply says so).

```text
uqs table apply --table quote --attachment prod --column venue:s --experimental
uqs table apply --table quote --attachment prod --column venue:s --experimental \
    --apply --override no-hdb-coordinator --reason "attended, wdb idle"
```

**Do not use this against another team's production stack.** The probe shows
what is installed, not that anyone there agreed: their plant, their HDB (the
fill writes into earlier partitions), their subscribers and their end of day are
not yours. It is experimental code that changes a running plant; restart through
their own change process.

## What an apply does, in order

1. Regenerates `plant_schema.json` and the plant's `database.q` (every `uqs`
   command that reads the plant metadata refuses until this is done). Only for
   this machine's stack: an attached stack's declaration is theirs.
2. Under the HDB's write lock, writes the column into every earlier partition of
   the table, and asks each hdb to reload. Without this, the first end of day
   makes every older date of the table unreadable.
3. Surveys the plant's day roll again (the fill and the prompt take minutes),
   refuses if it is now inside the window, and calls the plant with a deadline:
   the instant the window opens, after which the plant refuses to start. The
   call is
   `.qtorq.schema.add_column_declared[table;names;types;declared;deadline]`. The
   plant, in one step: flushes what the table holds to its subscribers (in the
   old shape), writes a `uqf_schema` marker into the table's log, widens the
   table, and tells every subscriber that takes a notice. The plant is last, so
   a failure before it leaves the plant as it was.

Every subscriber's outcome is printed: applied, FAILED with the error, "no
answer within 10s" (a subscriber that takes the notice but did not ack), or
plain. The wait ends as soon as every subscriber that takes the notice has
answered; a plain one is sent nothing and not awaited.

## What happens to everyone else

- **A subscriber that takes the notice** (rdb1, wdb1, sctp1, jobs, tap1) widens
  its own table with typed nulls. One that missed the notice widens from the
  first wider batch it receives.
- **A subscriber whose notice failed** (it answered FAILED) is treated as plain
  from then on, and sent the old shape.
- **A plain subscriber** (anything without our overlay, and every outside
  subscriber of sctp1) keeps receiving the **old shape** for as long as its
  connection lives, across the day roll too: never wrong columns. A process that
  subscribes after the change is given the wider table, and so is one that calls
  `.u.sub` again on its open connection: its old narrow shape is dropped and it
  gets wide rows from then on (it is expected to take the schema the
  subscription returns). If it restarts mid-day and replays the log it reads
  past the `uqf_schema` marker (the stack's `default.q` makes it a no-op) and
  then stops on the first row wider than its table, until it is restarted with
  the new code.
- **A publisher still sending the old shape** (a job not restarted, a decoder,
  an external recorder) is padded by the plant with typed nulls, and counted;
  any other width is refused as before. Restart the publishers when convenient.
- **A replay** (rdb or wdb start-up, `tpreplay1`, `uqs data replay`) pads a
  short message and applies the marker in order.
- **The gateway** merges an RDB answer and an HDB answer of different widths
  with `uj`: nulls, not an error.

## How long it lasts

Until the end of day or any restart; both start again from `plant_tables.q` (a
same-day restart replays the marker; see undo below). `uqs status` shows
`quote: live schema change at 14:02 (experimental), 312 old-shape rows padded`
while a change is live.

**Undo is not clean.** Removing the column from `plant_tables.q` and restarting
returns the plant to the old shape, but:

- the HDB fill of the earlier partitions is permanent: those partitions keep an
  all-null column that the declaration no longer has (`uqs data check` reports
  it; removing it is a `dbmaint` delete you do on purpose);
- a restart on the same day replays today's log, which holds the `uqf_schema`
  marker, so the replay adds the column again from the marker until the day
  rolls. To go back to the old shape today, remove the day's log segments as
  well (or wait for the end of day).

Every change also writes one line to `live_schema_audit.log` in the data
directory.

## Known risks

- A WDB that restarts after the change replays a log that starts in the old
  shape: it pads and applies the marker (tested on a real wdb, across the day
  roll too). Even so, do not apply close to an end of day.
- A plain subscriber that replays after the change (above).
- Adding a column to a very large table pauses the holding process while the
  column is allocated.
- A producer started between editing `plant_tables.q` and the apply publishes
  the wider shape to a narrower plant and is refused: `assert_publishable` stops
  a job at start, and the Kafka streamer exits, naming the apply.
- Typed nulls: a symbol column pads with the null symbol, a string column with
  empty strings, a number with its type's null.
