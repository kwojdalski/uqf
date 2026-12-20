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
if[mode=`on; .qtorq.schema.survey:{[t] (enlist `subscribers)!enlist subs}];
if[mode=`broken; .qtorq.schema.survey:{[t] '"boom"}];
f:value "\\n" sv read0 hsym `$getenv`UQS_PROBE_Q;
-1 "OUT ",f "{\\"table\\":\\"quote\\"}";
exit 0
"""


def _probe(q_binary, tmp_path: Path, mode: str) -> dict:
    q, env = q_binary
    tmp_path.mkdir(exist_ok=True)
    (tmp_path / "live_schema.q").write_text(source("live_schema") + "\n")
    (tmp_path / "run.q").write_text(_SCRIPT)
    run = subprocess.run(
        [q, str(tmp_path / "run.q"), "-q"],
        env={
            **env,
            "UQS_MODE": mode,
            "UQS_PROBE_Q": str(tmp_path / "live_schema.q"),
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


def test_a_plant_without_the_switch_answers_no_change(q_binary, tmp_path: Path):
    assert _probe(q_binary, tmp_path, "off") == {"change": False, "subscribers": []}


def test_a_plant_with_the_function_lists_its_subscribers_and_who_takes_the_notice(
    q_binary, tmp_path: Path
):
    said = _probe(q_binary, tmp_path, "on")
    assert said["change"] is True
    assert [(s["who"], s["capable"]) for s in said["subscribers"]] == [
        ("rdb1", True),
        ("theirs1", False),
    ]


def test_a_survey_that_throws_is_no_subscribers_not_an_error(q_binary, tmp_path: Path):
    assert _probe(q_binary, tmp_path, "broken") == {"change": True, "subscribers": []}
