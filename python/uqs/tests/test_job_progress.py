"""`uqs job progress`, `job state` and `job attachment state`: one progress definition (#3603).

The arithmetic is q's (`.qetl.metrics.progress`, tests/q/test_metrics.q); these tests hold
what Python adds: the gateway expression, the refusals, and that the three commands show the
same records.
"""

from __future__ import annotations

import json
import subprocess
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs.cli.common import shared
from uqs.paths import UqsError
from uqs.stack import job_progress, job_state

RECORD = {
    "job": "demo_deals_backfill",
    "run_id": 1,
    "kind": "bounded",
    "state": "running",
    "pct_complete": 0.5,
    "eta_seconds": 12.0,
    "rows_per_second": 3.0,
    "refused_per_second": None,
    "lag_seconds": None,
    "last_beat_age_seconds": 4.0,
    "deadline": None,
    "past_deadline": False,
    "top_items": "",
}
SNAPSHOT = {
    "process": "demo_deals_backfill1",
    "at": "2026-09-10T12:00:00.000000000",
    "jobs": [RECORD, {**RECORD, "job": "other_job", "kind": "streaming", "pct_complete": None}],
    "counters": [
        {"job": "demo_deals_backfill", "name": "windows_planned", "item": "", "total": 4.0},
        {"job": "other_job", "name": "rows_out", "item": "", "total": 9.0},
    ],
}


def test_query_runs_the_one_progress_definition_on_the_gateway():
    q = job_progress.query("j_1", 3661)
    assert q.startswith('.gw.syncexecj["select time:time-.eodtime.getdailyadjustment[],job,')
    # on the plant's clock: a data zone off GMT read no rows, or rates off by the offset
    assert "time>(.z.p+.eodtime.getdailyadjustment[])-0D01:01:01,job=`j_1" in q
    assert q.endswith("{[r] .qetl.metrics.progress raze r}]")


def test_query_refuses_anything_that_is_not_a_job_name():
    with pytest.raises(UqsError, match="not a job name"):
        job_progress.query('j; system "x"', 60)


def test_of_job_narrows_to_the_job_and_its_counters():
    doc = job_state.of_job(SNAPSHOT, "other_job")
    assert [j["job"] for j in doc["jobs"]] == ["other_job"]
    assert [c["name"] for c in doc["counters"]] == ["rows_out"]


def test_of_job_refuses_a_job_the_process_has_not_counted():
    with pytest.raises(UqsError, match="counted nothing for nope yet .*demo_deals_backfill"):
        job_state.of_job(SNAPSHOT, "nope")


def test_a_publisher_that_counted_nothing_names_no_job():
    """attachment state asks with no job: the refusal read "has counted nothing for None"."""
    with pytest.raises(UqsError, match=r"pub1 has counted nothing yet \(it holds: no job\)"):
        job_state.of_job({"process": "pub1", "at": "x", "jobs": [], "counters": []}, None)


def test_of_job_says_what_a_process_without_the_core_answered():
    with pytest.raises(UqsError, match="does not load .qetl.metrics"):
        job_state.of_job({"error": "this process does not load .qetl.metrics", "jobs": []}, None)


def test_parse_refuses_what_is_not_a_snapshot():
    with pytest.raises(UqsError, match="did not answer with a job snapshot"):
        job_state.parse("not json")
    with pytest.raises(UqsError, match="not with a job snapshot"):
        job_state.parse("[1]")
    assert job_state.parse(json.dumps(SNAPSHOT))["process"] == "demo_deals_backfill1"


def _run(args):
    from uqs.cli import entry

    return CliRunner().invoke(entry.app, args)


def test_progress_state_and_attachment_state_agree_on_the_same_record(monkeypatch):
    """Rows the gateway computed, the live process's snapshot and an attachment's answer
    all go through one renderer and one document shape, so the record is the same."""
    from uqs.cli.connector import attachment_state
    from uqs.cli.job import progress, state

    monkeypatch.setattr(progress, "_proc_port", lambda *_: 1)
    monkeypatch.setattr(progress, "q_password", lambda _: "x")
    monkeypatch.setattr(state, "_proc_port", lambda *_: 1)
    monkeypatch.setattr(state, "q_password", lambda _: "x")
    monkeypatch.setattr(state.job_state, "procname", lambda job: "demo_deals_backfill1")
    # one `runtime`, asked two ways: the gateway's progress expression, the process's snapshot
    monkeypatch.setattr(
        state.runtime,
        "query",
        lambda expr, *a, **k: json.dumps(SNAPSHOT) if expr == job_state.SNAPSHOT else [RECORD],
    )

    class Ipc:
        def call(self, endpoint, op, request):
            assert (op, endpoint.local, endpoint.procname) == ("job_state", True, "pub1")
            return {**SNAPSHOT, "jobs": [RECORD], "counters": SNAPSHOT["counters"][:1]}

    att = type("Att", (), {"publisher": type("P", (), {"procname": "pub1"})()})()
    monkeypatch.setattr(attachment_state.config, "load", lambda name: att)
    monkeypatch.setattr(
        attachment_state.planning, "publisher_port", lambda a, root: type("Pp", (), {"port": 5})()
    )
    monkeypatch.setattr(attachment_state.service, "ipc_for", lambda a: Ipc())

    a = _run(["job", "progress", "--json"])
    b = _run(["job", "state", "demo_deals_backfill", "--json"])
    c = _run(["job", "attachment", "state", "mine", "--json"])
    for out in (a, b, c):
        assert out.exit_code == 0, out.output
    assert json.loads(a.stdout)["jobs"] == json.loads(b.stdout)["jobs"] == [RECORD]
    assert json.loads(c.stdout)["jobs"] == [RECORD]
    assert json.loads(c.stdout)["attachment"] == "mine"
    text = _run(["job", "state", "demo_deals_backfill"])
    assert text.exit_code == 0 and "running" in text.output and "0.5" in text.output


def test_state_of_a_job_the_process_has_not_counted_is_refused(monkeypatch):
    from uqs.cli.job import state

    monkeypatch.setattr(state, "_proc_port", lambda *_: 1)
    monkeypatch.setattr(state, "q_password", lambda _: "x")
    monkeypatch.setattr(state.job_state, "procname", lambda job: "p1")
    monkeypatch.setattr(state.runtime, "query", lambda *a, **k: json.dumps(SNAPSHOT))
    errors = []
    monkeypatch.setattr(
        shared, "log", type("L", (), {"error": lambda self, m, *a: errors.append(m.format(*a))})()
    )
    out = _run(["job", "state", "nope"])
    assert out.exit_code != 0 and "counted nothing for nope" in errors[0]


def test_query_spells_a_week_as_days_not_168_hours():
    assert '])-7D00:00:00"' in job_progress.query(None, 7 * 86400)  # U2
    assert '])-0D00:30:00"' in job_progress.query(None, 1800)


JOB_STATE_Q = Path(__file__).resolve().parents[1] / "src" / "uqs" / "attach" / "q" / "job_state.q"


@pytest.mark.parametrize("setup", ["", ".qetl.metrics.snapshot:{[] ()!()};"])
def test_an_older_or_absent_core_says_what_is_true(setup, kdbx, tmp_path):
    """A publisher on a tree from before snapshot_json was told it "does not load .qetl.metrics"."""
    script = tmp_path / "js.q"
    script.write_text(
        f'{setup}\nf:value "\\n" sv read0 hsym `$"{JOB_STATE_Q}";\n-1 f "{{}}";\nexit 0\n'
    )
    out = subprocess.run(
        [str(kdbx), str(script), "-q"], capture_output=True, text=True, timeout=60,
        stdin=subprocess.DEVNULL, check=True,
    )  # fmt: skip
    error = json.loads(out.stdout.strip().splitlines()[-1])["error"]
    want = "predates .qetl.metrics.snapshot_json - upgrade it" if setup else "does not load"
    assert want in error
