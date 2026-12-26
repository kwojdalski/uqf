/ pagerduty1's ledger: one row per event it delivered, dry-ran, dropped or gave up on, with PagerDuty's answer.
pagerduty_event:([]time:`timestamp$(); dedup_key:`symbol$(); action:`symbol$(); rule:`symbol$(); status:`symbol$(); attempts:`long$(); http_status:`long$(); response:(); event:())
nested[`pagerduty_event;`response`event!"CC"];
