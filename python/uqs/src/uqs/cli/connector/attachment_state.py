"""`uqs job attachment state NAME`: where an attached job is, asked of its publisher (#3603)."""

from __future__ import annotations

from uqs.attach import config, service
from uqs.attach import plan as planning
from uqs.attach.remote import Endpoint
from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.safety import ReadOnly
from uqs.cli.common.shared import _die, _paths
from uqs.cli.connector.attach import NameArg
from uqs.cli.connector.attachment import attachment_app
from uqs.cli.job.progress import JOB_FIELDS, show_jobs
from uqs.paths import UqsError
from uqs.stack import job_state
from uqs.stack.attach_state import PUBLISHER_HOST

StateJson = json_opt(
    '{"attachment", "process", "at", "jobs": ['
    + JOB_FIELDS
    + '], "counters": [{job, name, item, total}]}'
)


@attachment_app.command("state", cls=ReadOnly)
def state(name: NameArg, as_json: StateJson = False) -> None:
    """Show where an attached job is: the same reading `uqs job state` gives a local job.

    The attachment's publisher runs on this machine; it is asked through the attachment's
    IPC, read-only, for its counters. Needs the publisher running.
    """
    try:
        att = config.load(name)
        port = planning.publisher_port(att, _paths().repo_root).port
        if port is None:
            raise UqsError(f"{att.publisher.procname} has no port: is it in process_ports.csv?")
        ep = Endpoint(att.publisher.procname, PUBLISHER_HOST, port, local=True)
        doc = job_state.of_job(service.ipc_for(att).call(ep, "job_state", {}), None)
    except UqsError as exc:
        _die(exc)
    if as_json:
        emit({"attachment": name, **doc})
        return
    show_jobs(doc["jobs"])
