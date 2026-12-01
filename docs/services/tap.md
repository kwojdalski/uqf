# Tickerplant inspector

A diagnostic subscriber, started on demand, that logs every batch the
tickerplant publishes. Starting, stopping and inspecting the stack as a whole is
in [running the uqf stack](../guides/uqs.md).

![tap1 subscribes to stp1 and logs every batch unmodified, publishing nothing; uqs logs reads the log, and uqs config sets which tables it taps, read once at start](../diagrams/tap.svg)

`tap1` (`torq_tap.q`) subscribes to some (by default every) table on the
tickerplant and logs each incoming batch unmodified; the table name lands in the
log line's `id` field, so `uqs logs -f tap1 | grep fx_orderbook` filters without
narrowing the subscription. `startwithall=0`: a debug utility, not part of the
standing stack:

```
uqs start tap1
uqs logs -f tap1
```

Restrict it to specific tables through `extras`:

```
uqs config set -- tap1 extras "-tables quote wide_orderbook"
uqs restart tap1
```

(the leading `--` is needed so the CLI doesn't try to parse `-tables` as one of
its own options). Set `extras` back to `""` to return to "every table".
