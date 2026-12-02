.qcat.describe[`pagerduty_event]:
    "One PagerDuty Events API v2 event the pagerduty bundle handled: its dedup_key and action (trigger or resolve), the rule that built it, the outcome (sent, dry_run, dropped or failed), the attempts it took, PagerDuty's HTTP status and response, and the event as sent (the routing key is never recorded).";
/ One row per event delivered, a handful an incident, never a stream: read whole.
.qcat.unbounded[`pagerduty_event]:"one row per alert event, a handful an incident";
