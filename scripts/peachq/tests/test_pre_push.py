"""The pre-push PeachQ run (#1965): which suite files it picks, and which
failures stop a push. The documented-examples suite joins when an `@eg`
line changes (#1978)."""

from __future__ import annotations

import importlib.util
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
_spec = importlib.util.spec_from_file_location("peachq_push", REPO / "scripts/peachq/pre_push.py")
assert _spec and _spec.loader
pp = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(pp)

suite = pp._load("full_suite", "scripts/peachq/full_suite.py")
KNOWN_GAP = next(iter(suite.read_gaps()))


def test_a_changed_suite_file_is_picked():
    assert pp.select(["tests/q/test_forwards.q", "README.md"]) == ["test_forwards.q"]


def test_a_changed_module_picks_its_namesake_suite():
    assert pp.select(["src/pricing/forwards.q"]) == ["test_forwards.q"]


def test_a_module_without_a_namesake_and_a_helper_pick_nothing():
    picked = pp.select(["src/no_such_module.q", "tests/lib/support.q", "tests/q/run_coverage.q"])
    assert picked == []


ADDS_EG = """\
diff --git a/src/pricing/forwards.q b/src/pricing/forwards.q
--- a/src/pricing/forwards.q
+++ b/src/pricing/forwards.q
@@ -10,0 +11 @@
+/ @eg .qf.px.fwd_cont[1.1;0.02;0.01;0.5]  ->  1.105528
"""

NO_EG = """\
diff --git a/src/pricing/forwards.q b/src/pricing/forwards.q
--- a/src/pricing/forwards.q
+++ b/src/pricing/forwards.q
@@ -20 +20 @@
-    s*exp (rd-rf)*t}
+    s*exp t*rd-rf}
@@ -30 +30 @@
-/ The @eg above shows the continuous case.
+/ The @eg above shows the continuously compounded case.
"""


def test_adding_an_eg_line_picks_the_examples_suite():
    assert pp.touches_eg(ADDS_EG)
    picked = pp.select(["src/pricing/forwards.q"], examples=pp.touches_eg(ADDS_EG))
    assert picked == ["test_docstring_examples.q", "test_forwards.q"]


def test_removing_an_eg_line_picks_it_too():
    assert pp.touches_eg(ADDS_EG.replace("+/ @eg", "-/ @eg"))


def test_deleting_a_file_that_holds_an_eg_line_picks_it_too(tmp_path, monkeypatch):
    """hunt1220 devtools #10: the diff left deleted files out, so removing examples by
    deleting their file did not run the examples suite."""
    import subprocess

    def git(*args):
        subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *args],
                       cwd=tmp_path, check=True, capture_output=True)  # fmt: skip

    git("init", "-q", "-b", "main")
    (tmp_path / "m.q").write_text("/ @eg .m.f[1]  -> 2\n.m.f:{x+1}\n")
    git("add", "m.q")
    git("commit", "-qm", "base")
    git("rm", "-q", "m.q")
    git("commit", "-qm", "delete")
    monkeypatch.setattr(pp, "REPO", tmp_path)
    assert pp.touches_eg(pp.q_diff("HEAD~1"))


def test_a_change_touching_no_eg_line_does_not():
    assert not pp.touches_eg(NO_EG), "code and prose that mentions @eg are not a tag"
    assert pp.select(["src/pricing/forwards.q"], examples=pp.touches_eg(NO_EG)) == [
        "test_forwards.q"
    ]


@pytest.fixture
def fake_q(tmp_path, monkeypatch):
    """A `q` that reports the tests named in $FAKE_FAILED as failed, and
    $FAKE_RAN as run."""
    q = tmp_path / "q"
    q.write_text(
        "#!/bin/sh\n"
        'printf "%b" "$FAKE_RAN" > "$UQF_TEST_RESULTS"\n'
        'printf "%b" "$FAKE_FAILED" > "$UQF_TEST_FAILURES"\n'
    )
    q.chmod(0o755)
    monkeypatch.setattr(pp, "peachq", lambda: str(q))
    monkeypatch.setattr(pp, "changed", lambda base, head="HEAD": ["tests/q/test_forwards.q"])
    monkeypatch.setattr(pp, "q_diff", lambda base, head="HEAD": "")
    return q


def test_a_known_gap_failing_does_not_stop_the_push(fake_q, monkeypatch, capsys):
    monkeypatch.setenv("FAKE_RAN", f".qt.x\t{KNOWN_GAP}\n")
    monkeypatch.setenv("FAKE_FAILED", f"{KNOWN_GAP}\tfail\tnope\n")
    assert pp.run("origin/master") == 0
    assert "1 known gap(s) failed as expected" in capsys.readouterr().out


def test_a_new_failure_stops_the_push_and_is_named(fake_q, monkeypatch, capsys):
    monkeypatch.setenv("FAKE_RAN", ".qt.x\t.qt.x.test_new\n")
    monkeypatch.setenv("FAKE_FAILED", ".qt.x.test_new\terror\ttype\n")
    assert pp.run("origin/master") == 1
    err = capsys.readouterr().err
    assert "FAILED .qt.x.test_new  error: type" in err
    assert "-files test_forwards.q" in err, "says how to reproduce it"


def test_a_suite_that_never_finished_loading_stops_the_push(tmp_path, monkeypatch, capsys):
    q = tmp_path / "q"
    q.write_text(
        '#!/bin/sh\necho "\'nyi" >&2\nfor i in $(seq 40); do echo trace >&2; done\nexit 1\n'
    )
    q.chmod(0o755)
    monkeypatch.setattr(pp, "peachq", lambda: str(q))
    monkeypatch.setattr(pp, "changed", lambda base, head="HEAD": ["tests/q/test_forwards.q"])
    monkeypatch.setattr(pp, "q_diff", lambda base, head="HEAD": "")
    assert pp.run("origin/master") == 1
    err = capsys.readouterr().err
    assert "did not finish loading" in err
    assert "'nyi" in err, "the error itself, not only the end of its trace"


def test_an_eg_change_runs_the_examples_suite_on_peachq(fake_q, monkeypatch, capsys):
    """Wired through run(): the suite is on the command line, even when the
    changed module has no namesake suite of its own."""
    monkeypatch.setattr(pp, "changed", lambda base, head="HEAD": ["src/no_such_module.q"])
    monkeypatch.setattr(pp, "q_diff", lambda base, head="HEAD": ADDS_EG)
    monkeypatch.setenv("FAKE_RAN", ".qt.man.examples\t.qt.man.examples.test_x\n")
    monkeypatch.setenv("FAKE_FAILED", "")
    assert pp.run("origin/master") == 0
    assert "1 suite file(s) on PeachQ: test_docstring_examples.q" in capsys.readouterr().out


def test_nothing_to_run_passes(monkeypatch, capsys):
    monkeypatch.setattr(pp, "changed", lambda base, head="HEAD": ["README.md"])
    monkeypatch.setattr(pp, "q_diff", lambda base, head="HEAD": "")
    assert pp.run("origin/master") == 0
    assert "nothing to run" in capsys.readouterr().out


def test_a_push_diffs_the_commit_being_pushed_not_head(monkeypatch, capsys):
    """`git push origin other:other` pushes a commit that is not HEAD: the
    diff ends at PRE_COMMIT_TO_REF, as the q-tests selector's does (#3316)."""
    seen = []
    monkeypatch.setenv("PRE_COMMIT_TO_REF", "0123abc")
    monkeypatch.setattr(pp, "changed", lambda base, head="HEAD": seen.append(head) or [])
    monkeypatch.setattr(pp, "q_diff", lambda base, head="HEAD": seen.append(head) or "")
    assert pp.run("origin/master") == 0
    assert seen == ["0123abc", "0123abc"]
    assert "origin/master...0123abc" in capsys.readouterr().out


def test_outside_a_push_the_diff_ends_at_head():
    assert pp.pushed_head({}) == "HEAD"
    assert pp.pushed_head({"PRE_COMMIT_TO_REF": "feedbeef"}) == "feedbeef"


def test_the_peachq_run_gets_more_time_for_more_suite_files():
    assert pp.timeout_for(["a.q"]) == pp.TIMEOUT_FLOOR
    assert pp.timeout_for([f"t{i}.q" for i in range(9)]) == 9 * pp.TIMEOUT_PER_FILE
