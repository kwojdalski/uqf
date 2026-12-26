# uqf_airflow_provider

Reads the status files `.qetl.status.write_status` (`src/etl/core/status.q`)
writes, and translates them into Airflow's sensor vocabulary --- a poke that is
pending, succeeded, or failed.

Every bounded run writes one, under its instance id - the process's TorQ
`procname` (e.g. `deals_backfill1`), or the worker's name in plain q: `starting`
at init, `running` once the run begins, then `idle`, `completed` or `failed`. A
run that finishes with failed windows reports `failed`, as its exit code does. A
dry run writes it too: it reports how the process ended, and records no data.
`validate` and `plan` write none.

## Waiting for the right run

```python
from uqf_airflow_provider.sensor import build_sensor_class

QWorkerStatusSensor = build_sensor_class()

wait = QWorkerStatusSensor(
    task_id="wait_for_deals_backfill",
    status_dir="/srv/uqf/status",
    worker="demo_deals_backfill",
    instance_id="deals_backfill1",
    source_version="v1",
    range_from="{{ data_interval_start }}",
    range_to="{{ data_interval_end }}",
    # required: when the LAUNCHING task started
    not_before="{{ dag_run.get_task_instance('launch_deals_backfill').start_date }}",
)
```

There is one status file per instance, and every run rewrites it. So the sensor
is told which run it waits for (`source_version` and the range), and treats a
file for any other run as **pending**. Without that, a poke landing before the
new process wrote `starting` would read the previous run's outcome as this
one's. `not_before` covers the one case the spec cannot: a re-run of the same
range (an Airflow clear, a retry, a backfill reset), where the last run's file
matches. A file last written before it is ignored. It is **required**: a DAG
cannot know that a run will never be cleared, and without it a re-run succeeded
on the previous run's `completed` before the new worker wrote anything. One that
renders empty is refused by name. Give it when the task that launched the worker
started, never `{{ ti.start_date }}`: `ti` is the sensor's own task, which
starts after the launch - a worker that finished first, or a sensor retry after
it finished, would leave its final file older than `not_before` and pending
forever.

The file also records the run's `mode`. The sensor waits for `mode="run"` unless
it is given another, so a rehearsal (`mode="dry_run"`) that completed having
published nothing does not succeed the task waiting for the real run. Pass
`mode="dry_run"` (or `dry-run`, as `uqs job backfill` spells it) to wait for a
rehearsal; a mode q does not have is refused. A file that records no mode (the
writer had none to give) is judged on the rest. `range_from` and `range_to` take
ISO-8601 or a q timestamp (`2026.09.13D06:00`), as `uqs job backfill` does.

A file that describes another run but was written **after** `not_before` fails
the task, naming both runs: a later run of the instance rewrote it before this
run's outcome was read (its outcome is in the run ledger, `uqs job runs list`),
or the sensor's spec does not match what the launch started.

A `starting` or `running` file whose process is gone **fails** the task, saying
so and naming `uqs logs <instance_id>`. The file records the writer's `pid` and
`host`; the heartbeat dies with the process, so nothing else would ever record
an outcome, and the sensor would otherwise wait until Airflow's own timeout. A
process is judged gone only on the host that ran it. On another host the sensor
keeps waiting. The file records the writer's `pid_space` (boot id and pid
namespace) too, because two containers can share a hostname and a status
directory: a pid recorded in another pid space is judged by when it was written,
never by whether this machine has that pid. And its `proc_start`, which process
the pid was, so a pid given to another process since is told from the writer
without the clock; a file of an older uqf has none, and on Linux its live pid
counts as the writer.

## A run that did not cover its range fails

A worker plans only as far as its source vouches for its data
(`complete_through`). Against a source that lags, the plan is clipped and the
run ends `idle` (nothing before the cut) or `completed` (only the windows before
it): q-side successes that leave the rest of the range uncovered. The status
file records where the plan stopped as `clipped_to` (`""` when it did not), and
a success with `clipped_to` before `range_to` **fails** the task, saying where
coverage stopped. It does not stay pending: the worker has exited and will never
rewrite the file, so waiting would end only at Airflow's timeout, without the
reason. Re-run the task once the source has caught up. A file written before q
recorded `clipped_to` is judged by its state alone. `uqs job backfill --wait`
exits 1 on the same file, and the frontend's backfill view counts it as
`uncovered`.

## A run past its deadline fails

A worker may declare a `max_duration`; q checks it between windows, and the
status file carries the run's `deadline` (its start plus the limit, `""` for
none). A run still `running` after its deadline is stuck inside a window, where
q never looks: the sensor **fails** the task, saying so, and kills nothing. A
run that reaches the limit between windows ends `failed`, or `completed` with
`clipped_to` set (`on_max_duration complete`), which fails as above.
`uqs job backfill --wait` exits 1 on both.

## What this package refuses to do

It reads only q's side of [the authority
split](../../docs/architecture/pipeline-philosophy.md#8-authority-is-split-and-written-down)
and maps it onto Airflow's poke contract (`pending` / `success` / `failure`). It
never manufactures a retry count, a timeout or any other Airflow-owned fact;
`translate.py`'s tests assert the mapping touches only the fields q writes.

## Airflow is optional

This package has **no `apache-airflow` dependency**. `translate.py` and
`status_reader.py` are plain stdlib and fully testable without Airflow installed
anywhere. `sensor.py` defers its `import airflow` to inside
`build_sensor_class()`, called only when a real DAG is being authored in an
environment that actually has Airflow. Tests exercise it against a fake
`airflow` package injected into `sys.modules`.

`tests/test_status_reader.py` parses `src/etl/core/status.q` directly, so this
reader cannot drift from the format q writes.
