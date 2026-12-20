/ job_state.q - READ-ONLY: where the jobs in this process stand, as JSON.
/ .
/ Sent over IPC as one lambda by uqs.attach (uqs job attachment state) to an attached job's publisher.
/ It changes nothing: it reads .qetl.metrics.snapshot_json[], the process's own counters and, from
/ .qetl.metrics.progress, one record per job. A process that does not load the ETL core, or
/ loads one from before snapshot_json, answers an error document, which the Python side refuses with its text.
/ .
/ @param req JSON, ignored (kept so every operation takes one string)
/ @return JSON string
{[req]
 $[`snapshot_json in key `.qetl.metrics;
   .qetl.metrics.snapshot_json[];
   `snapshot in key `.qetl.metrics;
   .j.j `error`jobs`counters!("this publisher's uqf predates .qetl.metrics.snapshot_json - upgrade it";();());
   .j.j `error`jobs`counters!("this process does not load .qetl.metrics";();())]}
