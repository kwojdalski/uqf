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

The plant must have been started with `UQF_EXPERIMENTAL_LIVE_SCHEMA=1` in its
environment (see [the environment reference](../reference/environment.md)).
Without it the plant does not define the change function at all, so nothing -
the CLI, the MCP server, a stray IPC call - can make a change.

## What the plan shows

The table and the columns it would add, every subscriber of the table and
whether it **takes the notice** or is **plain** (it keeps the old shape; see
below), the memory each process holding the table needs for the new column (8
bytes a row, rounded up to a power of two), and every reason it would refuse.

## What it refuses, and why

Each refusal says what to do instead, which is always: restart the stack.

  | Refused                                                                         | Why                                                                |
  | ---                                                                             | ---                                                                |
  | no `--experimental`                                                             | it is experimental                                                 |
  | the plant started without the switch                                            | the change function does not exist there                           |
  | `--target`                                                                      | a deployed release gets a new `plant_tables.q` only with a release |
  | any attachment exists                                                           | an attached stack's plant is not ours to change (#3674)            |
  | a column renamed, retyped, dropped, reordered or inserted                       | only appended columns can be added live                            |
  | a keyed table                                                                   | a key column cannot be added; value columns later (#3672)          |
  | tables with row numbers or declared conditions (`market_data`, ...)             | their columns must stay last                                       |
  | `kafka_message`, `kafka_dead_letter`                                            | the envelope is shared by every topic                              |
  | the WDB already saved the table to disk today                                   | a wider table cannot be written onto a saved splay (#3677)         |
  | the plant's day rolls within the window (900 s, `UQF_LIVE_SCHEMA_EOD_WINDOW_S`) | the HDB fill races the end of day                                  |
  | more than 1e8 rows, or over a quarter of a process's free memory                | adding a column allocates it in one step                           |
  | a subscriber that filters the table                                             | it would see a wider table than it asked for                       |

## What an apply does, in order

1. Regenerates `plant_schema.json` and the plant's `database.q` (every `uqs`
   command that reads the plant metadata refuses until this is done).
2. Under the HDB's write lock, writes the column into every earlier partition of
   the table, and asks each hdb to reload. Without this, the first end of day
   makes every older date of the table unreadable.
3. Calls the plant, which in one step: flushes what the table holds to its
   subscribers (in the old shape), writes a `uqf_schema` marker into the table's
   log, widens the table, and tells every subscriber that takes a notice. The
   plant is last, so a failure before it leaves the plant as it was.

Every subscriber's outcome is printed: applied, FAILED with the error, or plain.

## What happens to everyone else

- **A subscriber that takes the notice** (rdb1, wdb1, sctp1, jobs, tap1) widens
  its own table with typed nulls. One that missed the notice widens from the
  first wider batch it receives.
- **A plain subscriber** (anything without our overlay, and every outside
  subscriber of sctp1) keeps receiving the **old shape**: never wrong columns.
  If it restarts mid-day and replays the log it will stop on the `uqf_schema`
  marker until it is restarted with the new code.
- **A publisher still sending the old shape** (a job not restarted, a decoder,
  an external recorder) is padded by the plant with typed nulls, and counted;
  any other width is refused as before. Restart the publishers when convenient.
- **A replay** (rdb or wdb start-up, `tpreplay1`, `uqs data replay`) pads a
  short message and applies the marker in order.
- **The gateway** merges an RDB answer and an HDB answer of different widths
  with `uj`: nulls, not an error.

## How long it lasts

Until the end of day or any restart; both start again from `plant_tables.q`.
`uqs status` shows
`quote: live schema change at 14:02 (experimental), 312 old-shape rows padded`
while a change is live. Undo it by removing the column from `plant_tables.q` and
restarting. Every change also writes one line to `live_schema_audit.log` in the
data directory.

## Known risks

- A WDB that restarts after the change replays a log that starts in the old
  shape: handled, but it is the least-tested path. Do not apply close to an end
  of day.
- A plain subscriber that replays after the change (above).
- Adding a column to a very large table pauses the holding process while the
  column is allocated.
- A producer started between editing `plant_tables.q` and the apply publishes
  the wider shape to a narrower plant and is refused: `assert_publishable` stops
  a job at start, and the Kafka streamer exits, naming the apply.
- Typed nulls: a symbol column pads with the null symbol, a string column with
  empty strings, a number with its type's null.
