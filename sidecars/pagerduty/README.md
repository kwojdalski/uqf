# pagerduty

Sends the stack's alert conditions to PagerDuty through the Events API v2: a
trigger when a condition appears, a resolve when it clears. Delivery is at least
once, through the transport `alert_sink` uses (`src/etl/core/webhook.q`).

## Install and run

```bash
uqs job install sidecars/pagerduty --dry-run        # the plan (an install needs an instance, see docs/guides/sidecar-bundles.md)
export UQF_SOURCE_CRED_PAGERDUTY=<events v2 integration routing key>
uqs start pagerduty1
```

The job refuses to start without `UQF_SOURCE_CRED_PAGERDUTY`, and the message
names it. The key is read from the environment only: it is never in a file, a
log line, the queue or the ledger.

**Dry run.** `UQF_PAGERDUTY_DRY_RUN=1` posts nothing and needs no key. Each
event it would send is recorded in `pagerduty_event` with status `dry_run`.

## Rules

A rule maps one plant table to events (`.qpipe.job.pagerduty.define_rule` in
`pagerduty.q`; add one before the job declaration to cover another table).

  | Table             | Trigger                                 | Resolve                                         | Severity                                    | dedup_key                                                              |
  | ---               | ---                                     | ---                                             | ---                                         | ---                                                                    |
  | `fx_limit_breach` | every breach row                        | no row for `clear_after` (11 minutes)           | `hard` critical, `soft` warning, else error | `pagerduty:fx_limit_breach:<sym>/<book>/<product>/<metric>/<severity>` |
  | `connections`     | status `down`, `disconnected`, `failed` | status `up`, `connected`, `ok`                  | error                                       | `pagerduty:connections:<venue>`                                        |

`fx_limit_breach` has no "cleared" row. `fx_positions` re-publishes a standing
breach every 5 minutes and stops when the book is back inside its cap, so the
job resolves an incident that has not been re-reported for two periods and a
minute.

The `dedup_key` depends only on the rule and the identity columns, so a re-sent
trigger never opens a second incident and the resolve closes the right one.

## Delivery

- 2xx: delivered. 429, 5xx and connection failures: retried with exponential
  backoff (10 s doubling to 5 min, longer if `Retry-After` says so), at most 6
  attempts, then recorded as `failed`.
- Any other 4xx (PagerDuty answers 400 for a malformed event) can never succeed:
  it is dropped, logged and recorded as `dropped`.
- A later action on an incident never overtakes an earlier one still waiting.
- The same `dedup_key` and action is not queued again within 10 minutes unless
  its severity changed. Trigger, resolve, trigger always reopens.
- State is in memory: a restart loses what was queued and which incidents are
  open.

## What was sent

`pagerduty_event` has one row per event handled: `dedup_key`, `action`, `rule`,
`status` (`sent`, `dry_run`, `dropped`, `failed`), `attempts`, `http_status`,
PagerDuty's `response` and the `event` as sent.
