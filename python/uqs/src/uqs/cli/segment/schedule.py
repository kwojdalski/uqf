"""The scheduled daily refit of flow segmentation's model (#3056).

The refit IS the batch job: `hdb_flow_segment_backfill` fits a window's model on the
`fit_span` (7 days) before the window, stores it as a `flow_model` snapshot and assigns the
window's trades, and `flow_segment_live` picks the newest snapshot up within its
`refresh_every`. So the schedule is that backfill, once a day, for the days that are complete.
Overlapping runs cost nothing (coverage skips a window already done at this source version),
which is why it asks for the last two days and not one: a run that was missed is made up by the
next. A window whose fit span holds fewer than `min_fit` trades is held back by the source's
`ready` hook, fits nothing and stores nothing, and the run's log says so ("window not ready").

`uqs cron` keeps its entries per machine (cron/cron.toml), never in the repository, because an
entry may name an attachment. What the repository can hold is the one entry flow segmentation
asks for, so there is one place it is written down, one test that it is admitted, and one
command in the guide that is this one:

    uqs cron add {NAME} --cron '{CRON}' -- {RUN}
    uqs cron install

Part of flow segmentation, and removed with it (tests/qrun/test_segmentation_removal.py).
"""

from __future__ import annotations

from uqs.cron import entries, schedule

#: The entry's name in cron.toml.
NAME = "flow-segment-refit"
#: 01:30 UTC: after the day's last markout has been written (a trade's rows land when its
#: furthest horizon has passed) and clear of the writers' end-of-day roll.
CRON = "30 1 * * *"
TZ = schedule.DEFAULT_TZ
#: What `uqs` is given, after the name: the crypto runtime has the worker and the HDB it reads.
RUN = "--runtime crypto job backfill hdb_flow_segment_backfill --last 2d --source-version v1"


def entry() -> entries.Entry:
    """The refit's entry, checked as `uqs cron add` checks one: its name, five fields and zone."""
    return entries.entry(NAME, CRON, RUN, TZ)


def add_command() -> str:
    """The command that saves the entry on a machine, as the guide prints it."""
    return f"uqs cron add {NAME} --cron '{CRON}' -- {RUN}"
