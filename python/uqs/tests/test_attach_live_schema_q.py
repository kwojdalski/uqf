"""attach/q/live_schema.q (the probe `uqs table apply --experimental` sends an opted-in
attachment's tickerplant, #3674): the exact lambda text, run in one q with a stubbed
`.qtorq.schema`, as the plant has it with the switch on or off."""

from __future__ import annotations

import json
import subprocess
from pathlib import Path

from uqs.attach.remote import source
from uqs.paths import repo_root

_SCRIPT = """mode:`$getenv`UQS_MODE;
if[mode in `on`broken; .qtorq.schema.add_column_declared:{x}];
subs:([] handle:7 8i; who:`rdb1`theirs1; capable:10b);
if[mode=`on; .qtorq.schema.survey:{[t] `columns`subscribers!(`time`px;subs)}];
if[mode=`broken; .qtorq.schema.survey:{[t] '"boom"}];
if[mode=`check;
  .qtorq.schema.check:{[t;n;ty;d]
    "no ",string[t]," ",(" " sv string n)," ",ty," ",(" " sv string d)}];
if[mode=`apply;
  .qtorq.schema.add_column_declared:{[t;n;ty;d;dl]
    ([] who:enlist `rdb1; outcome:enlist string dl)}];
if[mode=`notices;
  .qtorq.schema.notices:([] table:`quote`quote`pos; version:1 2 2; handle:7 7 8i;
    who:`rdb1`rdb1`wdb1; state:`acked`failed`acked; detail:("";"too wide";""))];
if[mode=`memory; quote:([] a:1 2 3)];
f:value "\\n" sv read0 hsym `$getenv`UQS_PROBE_Q;
-1 "OUT ",f getenv`UQS_REQ;
exit 0
"""


def _op(q_binary, tmp_path: Path, op: str, mode: str, request: str = '{"table":"quote"}') -> dict:
    q, env = q_binary
    tmp_path.mkdir(exist_ok=True)
    (tmp_path / "op.q").write_text(source(op) + "\n")
    (tmp_path / "run.q").write_text(_SCRIPT)
    run = subprocess.run(
        [q, str(tmp_path / "run.q"), "-q"],
        env={
            **env,
            "UQS_MODE": mode,
            "UQS_PROBE_Q": str(tmp_path / "op.q"),
            "UQS_REQ": request,
        },
        cwd=repo_root(),
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
    )
    lines = [x[4:] for x in run.stdout.splitlines() if x.startswith("OUT ")]
    assert lines, f"q printed nothing:\n{run.stdout}\n{run.stderr}"
    return json.loads(lines[0])


def _probe(q_binary, tmp_path: Path, mode: str) -> dict:
    return _op(q_binary, tmp_path, "live_schema", mode)


def test_the_check_is_the_plants_own_and_its_answer_comes_back_as_why(q_binary, tmp_path: Path):
    req = '{"table":"quote","names":["venue"],"types":"s","declared":["time","venue"]}'
    said = _op(q_binary, tmp_path, "live_schema_check", "check", req)
    assert said == {"why": "no quote venue s time venue"}


def test_the_apply_passes_the_deadline_as_a_timestamp_and_returns_the_outcomes(
    q_binary, tmp_path: Path
):
    req = (
        '{"table":"quote","names":["venue"],"types":"s","declared":["venue"],'
        '"deadline":"2026.12.20D14:05:06.250000000"}'
    )
    said = _op(q_binary, tmp_path, "live_schema_apply", "apply", req)
    assert said == {"outcomes": [{"who": "rdb1", "outcome": "2026.12.20D14:05:06.250000000"}]}
    none = _op(
        q_binary,
        tmp_path,
        "live_schema_apply",
        "apply",
        req.replace("2026.12.20D14:05:06.250000000", ""),
    )
    assert none["outcomes"][0]["outcome"] == ""  # a null timestamp: no deadline


def test_the_memory_op_reports_rows_and_memory(q_binary, tmp_path: Path):
    said = _op(q_binary, tmp_path, "live_schema_memory", "memory")
    assert said["rows"] == 3 and said["mphy"] > 0
    other = _op(q_binary, tmp_path, "live_schema_memory", "memory", '{"table":"nothere"}')
    assert other["rows"] == -1


def test_a_plant_without_the_switch_answers_no_change(q_binary, tmp_path: Path):
    assert _probe(q_binary, tmp_path, "off") == {"change": False, "survey": None, "subscribers": []}


def test_a_plant_with_the_function_lists_its_subscribers_and_who_takes_the_notice(
    q_binary, tmp_path: Path
):
    said = _probe(q_binary, tmp_path, "on")
    assert said["change"] is True
    assert said["survey"]["columns"] == ["time", "px"]
    assert [(s["who"], s["capable"]) for s in said["subscribers"]] == [
        ("rdb1", True),
        ("theirs1", False),
    ]


def test_a_survey_that_throws_is_no_subscribers_not_an_error(q_binary, tmp_path: Path):
    assert _probe(q_binary, tmp_path, "broken") == {
        "change": True,
        "survey": None,
        "subscribers": [],
    }


def test_the_notices_are_the_latest_versions_answers_of_that_table(q_binary, tmp_path: Path):
    said = _op(q_binary, tmp_path, "live_schema_notices", "notices")
    assert said == {
        "notices": [{"handle": 7, "who": "rdb1", "state": "failed", "detail": "too wide"}]
    }
