"""`driver.deploy` as a test reads it: the report written to `out` as the
JSON `uqs deploy push --json` carries for one target. The driver hands its
report to the command rather than printing it (#2125); a dry run's plan
still goes to `out` alone."""

from __future__ import annotations

import json
import re
import subprocess

from uqs.cli.common import json_out
from uqs.deploy import driver
from uqs.deploy.report import Report
from uqs.deploy.selection import started_by


def deploy(cfg, remote, *, out, on_report=None) -> int:
    def shown(report: Report) -> None:
        if report.status != "planned":
            out.write(json.dumps(json_out.plain(report.as_dict()), indent=2))

    return driver.deploy(cfg, remote, out=out, on_report=on_report, on_result=shown)


_PROFILE_SHOW = re.compile(r"uqs profile show (\S+) --json")


def profile_answer(script: str) -> subprocess.CompletedProcess | None:
    """What the release's own `uqs profile show P --json` prints, for a fake remote
    that has no rule for it (#3578): the profile's members as this tree resolves
    them. None when the script asks no such thing, so a rule or the fake's own
    empty answer still applies - and a release that prints nothing is still refused."""
    match = _PROFILE_SHOW.search(script)
    if match is None:
        return None
    body = json.dumps({"profile": match[1], "processes": started_by(match[1], [])})
    return subprocess.CompletedProcess([], 0, stdout=body + "\n", stderr="")
