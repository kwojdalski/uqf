"""master-red.yml makes a red master loud (#3018).

The step's own shell runs here against a stand-in `gh` that records what it
was asked: a failure opens one issue labelled bug and severity:high, or
comments on the open one; a success closes it; nothing else writes.
"""

from __future__ import annotations

import os
import stat
import subprocess
from pathlib import Path

import pytest
import yaml

REPO = Path(__file__).resolve().parents[3]
WORKFLOW = yaml.safe_load((REPO / ".github" / "workflows" / "master-red.yml").read_text())
JOB = WORKFLOW["jobs"]["report"]
STEP = JOB["steps"][0]

#: Answers `issue list` with $OPEN_ISSUE (empty: none open), `run view` with
#: one failed job, `api .../commits/master` with $TIP, and logs each call's
#: arguments as one line.
FAKE_GH = """#!/bin/sh
{ printf '%s' "$*" | tr '\\n' ' '; echo; } >> "$GH_LOG"
case "$1 $2" in
  "issue list") printf '%s' "$OPEN_ISSUE" ;;
  "api repos/o/r/commits/master") printf '%s' "$TIP" ;;
  "run view") printf -- '- PeachQ Python tests (1/4)\\n' ;;
esac
"""


def _run(
    tmp_path: Path, conclusion: str, open_issue: str, tip: str = "0123456789abcdef"
) -> list[str]:
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    gh = bin_dir / "gh"
    gh.write_text(FAKE_GH)
    gh.chmod(gh.stat().st_mode | stat.S_IEXEC)
    log = tmp_path / "gh.log"
    env = {
        **os.environ,
        "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
        "GH_LOG": str(log),
        "OPEN_ISSUE": open_issue,
        "CONCLUSION": conclusion,
        "RUN_ID": "42",
        "RUN_URL": "https://github.com/o/r/actions/runs/42",
        "SHA": "0123456789abcdef",
        "TIP": tip,
        "GH_REPO": "o/r",
        "EVENT": "schedule",
    }
    subprocess.run(["bash", "-c", STEP["run"]], env=env, check=True)
    return log.read_text().splitlines() if log.exists() else []


def test_it_runs_after_ci_on_master_and_alone_may_write_issues():
    assert WORKFLOW[True]["workflow_run"] == {
        "workflows": ["CI"],
        "types": ["completed"],
        "branches": ["master"],
    }
    assert WORKFLOW["permissions"] == {"actions": "read", "contents": "read", "issues": "write"}
    assert not any("uses" in step for step in JOB["steps"]), "it runs no code from the tree"
    assert "push" in JOB["if"] and "schedule" in JOB["if"] and "cancelled" not in JOB["if"]


def test_a_failure_with_none_open_files_one_bug_of_high_severity(tmp_path):
    calls = _run(tmp_path, "failure", "")
    created = [c for c in calls if c.startswith("issue create")]
    assert len(created) == 1
    assert "--label bug --label severity:high" in created[0]
    assert "PeachQ Python tests (1/4)" in created[0] and "runs/42" in created[0]


def test_a_failure_with_one_open_comments_on_it(tmp_path):
    calls = _run(tmp_path, "timed_out", "17")
    assert not any(c.startswith("issue create") for c in calls)
    assert any(c.startswith("issue comment 17 ") for c in calls)


@pytest.mark.parametrize(("open_issue", "closed"), [("17", True), ("", False)])
def test_a_success_closes_the_open_one_and_nothing_else(tmp_path, open_issue, closed):
    calls = _run(tmp_path, "success", open_issue)
    assert any(c.startswith("issue close 17 ") for c in calls) is closed
    assert not any(c.startswith(("issue create", "issue comment")) for c in calls)


def test_a_green_run_of_an_older_commit_leaves_the_issue_open(tmp_path):
    """hunt1220 devtools #8: runs finish out of commit order - an older commit's slow green
    run closed the issue while master's tip was still red."""
    calls = _run(tmp_path, "success", "17", tip="fedcba9876543210")
    assert not any(c.startswith("issue close") for c in calls)
