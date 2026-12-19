"""A login-shell banner before a remote JSON document is skipped by every reader of one."""

from __future__ import annotations

import json
import subprocess

from uqs.deploy import previous, rollback, status
from uqs.deploy.config import make_config
from uqs.deploy.stages import Deployment

BANNER = "Welcome to host\n[prod] last login: today\n"
REPORT = {"profile": "fx", "processes": [{"process": "rdb1"}], "extra_processes": []}


class Banner:
    connect_timeout = 0

    def __init__(self, body: dict) -> None:
        self.out = BANNER + json.dumps(body, indent=2) + "\n"

    def run(self, script, timeout, stage, as_login=False):
        return subprocess.CompletedProcess([], 0, self.out, "")

    def put(self, *a, **kw) -> None:
        raise AssertionError("nothing is copied")


def _dep(body: dict) -> Deployment:
    cfg = make_config(artifact="", ssh="h", dest="/srv/uqf", profile="fx")
    return Deployment(cfg, Banner(body))


def test_the_profile_is_read_past_a_banner():
    assert _dep({"processes": ["rdb1"]}).resolve_profile("/r") == ["rdb1"]


def test_a_release_file_is_read_past_a_banner():
    assert status.release_json(_dep({"a": 1}), "r", "x.json") == {"a": 1}


def test_the_previous_report_is_read_past_a_banner():
    assert previous.processes(_dep(REPORT), "r")[0] == "fx"


def test_a_rollback_reads_a_report_past_a_banner():
    assert rollback._report(_dep(REPORT), "r")["profile"] == "fx"
