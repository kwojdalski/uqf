"""Tests for `check.py hook-scopes` (scripts/gates/policy/hook_scopes.py), its coverage half.

The gate exists to fail on a hook that is valid but too narrow. It read only
each gate hook's `files:`, so an `exclude:` that took nearly all Python out
of the lint, test and type gates still reported full coverage (#1335). Each
case writes a small config and a fixed file list, so what is judged is the
scope logic alone, not this repository's current config.
"""

from __future__ import annotations

import importlib.util
import re
import subprocess
import sys
from pathlib import Path

import pytest
import yaml

REPO = Path(__file__).resolve().parents[3]
_SPEC = importlib.util.spec_from_file_location(
    "hook_scopes", REPO / "scripts" / "gates" / "policy" / "hook_scopes.py"
)
assert _SPEC and _SPEC.loader
chs = importlib.util.module_from_spec(_SPEC)
sys.modules["hook_scopes"] = chs
_SPEC.loader.exec_module(chs)

FILES = [
    "lib/vendored/a.py",
    "python/uqs/src/uqs/cli.py",
    "python/uqs/tests/test_cli.py",
    "scripts/gates/check_x.py",
]


def _config(exclude: str) -> str:
    hooks = "".join(
        f"      - id: {hook}\n        files: '\\.py$'\n        exclude: '{exclude}'\n"
        for hook in ("ruff", "ruff-format", "python-tests", "ty")
    )
    return f"repos:\n  - repo: local\n    hooks:\n{hooks}"


@pytest.fixture
def run(tmp_path, monkeypatch, capsys):
    def go(config_text: str) -> tuple[int, str]:
        (tmp_path / chs.CONFIG).write_text(config_text)
        monkeypatch.setattr(chs, "tracked_files", lambda root: FILES)
        code = chs.run(tmp_path)
        out = capsys.readouterr()
        return code, out.out + out.err

    return go


def test_an_exclude_that_drops_python_from_every_gate_is_reported(run):
    code, out = run(_config("^(lib|python)/"))
    assert code == 1
    assert "1/3 tracked .py file(s) covered by the lint gate" in out
    assert "UNGATED (lint)  python/uqs" in out
    assert "UNGATED (test)  python/uqs" in out
    assert "UNGATED (type)  python/uqs" in out


def test_the_vendored_exclude_alone_leaves_everything_gated(run):
    code, out = run(_config("^lib/"))
    assert code == 0, out
    assert "3/3 tracked .py file(s) covered by the lint gate" in out
    assert "UNGATED" not in out


def test_an_exclude_before_files_or_at_top_level_is_applied(run):
    """Both spellings dropped python/ from the gates while coverage read 3/3
    (#2539): a hook's keys count in any order, and a column-0 key is global."""
    before = (
        "repos:\n  - repo: local\n    hooks:\n"
        "      - id: ruff\n        exclude: '^python/'\n        files: '\\.py$'\n"
    )
    code, out = run(before)
    assert code == 1
    assert "UNGATED (lint)  python/uqs" in out
    top = "exclude: '^python/'\n" + _config("^lib/") + "      - id: other\n        files: '.'\n"
    code, out = run(top)
    assert code == 1
    assert "1/3 tracked .py file(s) covered by the lint gate" in out
    assert "UNGATED (type)  python/uqs" in out


def test_a_top_level_files_narrows_every_hook():
    hooks = chs.scoped_hooks(
        "files: '^python/'\nrepos:\n  - hooks:\n      - id: a\n        files: 'src/'\n"
    )
    [(hook, files, exclude)] = hooks
    assert (hook, exclude) == ("a", None)
    assert [f for f in FILES if re.search(files, f)] == ["python/uqs/src/uqs/cli.py"]
    assert not re.search(files, "scripts/src/x.py")


def test_the_real_config_gates_all_tracked_python():
    """The repository's own config passes, so the hook is committable."""
    assert chs.run(REPO) == 0


# --- the q-docs scopes name exactly the documents with q-example blocks ----

DOCS = {"docs/a.md", "docs/b.md", "docs/plain.md", "README.md"}
MARKED = {"docs/a.md", "docs/b.md"}


def _doc_hooks(pattern: str) -> list[tuple[str, str, str | None]]:
    return [(hook, pattern, None) for hook in chs.DOC_HOOKS] + [("q-tests", r"\.q$", None)]


def test_a_doc_scope_naming_exactly_the_marked_documents_passes():
    assert chs.doc_scope_drift(_doc_hooks(r"\.q$|^docs/(a|b)\.md$"), DOCS, MARKED) == []


def test_a_marked_document_outside_the_doc_scope_is_reported():
    """Its block would go unrun on a docs edit."""
    problems = chs.doc_scope_drift(_doc_hooks(r"\.q$|^docs/a\.md$"), DOCS, MARKED)
    assert problems == [
        f"{hook}: docs/b.md has a q-example block its scope does not take" for hook in chs.DOC_HOOKS
    ]


def test_a_doc_scope_taking_an_unmarked_document_is_reported():
    """An edit to it would start a q lane that judges nothing new."""
    problems = chs.doc_scope_drift(_doc_hooks(r"\.(q|md)$"), DOCS, MARKED)
    assert "q-docs: its scope takes docs/plain.md, which has no q-example block" in problems
    assert "q-docs: its scope takes README.md, which has no q-example block" in problems


def test_the_real_doc_scopes_match_the_marked_documents():
    hooks = chs.scoped_hooks((REPO / chs.CONFIG).read_text())
    assert {h for h, _, _ in hooks} >= set(chs.DOC_HOOKS)
    assert chs.doc_scope_drift(hooks, *chs.doc_files_and_marked(REPO)) == []


# --- the q suite hooks start for every data file q reads (#3316) -----------


def _q_hooks(pattern: str) -> list[tuple[str, str, str | None]]:
    return [(hook, pattern, None) for hook in chs.Q_SUITE_HOOKS] + [("q-docs", r"\.md$", None)]


def test_a_data_file_q_reads_outside_the_q_hook_scopes_is_reported():
    """The selector walks scripts/torqconfig/sort.csv from the suite naming
    it; a scope of q files alone never started the hook for a push changing it."""
    data = {"scripts/torqconfig/sort.csv"}
    assert chs.q_scope_drift(_q_hooks(r"\.q$|^scripts/.+\.csv$"), data) == []
    assert chs.q_scope_drift(_q_hooks(r"\.q$"), data) == [
        f"{hook}: q reads scripts/torqconfig/sort.csv, which its scope does not take"
        for hook in chs.Q_SUITE_HOOKS
    ]


def test_only_the_data_files_a_q_file_names_are_held_to_the_scope(tmp_path):
    (tmp_path / "src").mkdir()
    (tmp_path / "src" / "a.q").write_text('t:("SS";enlist ",") 0: `:conf/read.csv\n')
    files = ["src/a.q", "conf/read.csv", "conf/unread.csv", "conf/notes.md"]
    for f in files[1:]:
        (tmp_path / f).parent.mkdir(exist_ok=True)
        (tmp_path / f).write_text("x\n")
    subprocess.run(["git", "init", "-q", str(tmp_path)], check=True)
    subprocess.run(["git", "-C", str(tmp_path), "add", "."], check=True)
    assert chs.q_data_files(tmp_path, files) == {"conf/read.csv"}


def test_the_real_q_hook_scopes_take_every_data_file_q_reads():
    hooks = chs.scoped_hooks((REPO / chs.CONFIG).read_text())
    assert {h for h, _, _ in hooks} >= set(chs.Q_SUITE_HOOKS)
    data = chs.q_data_files(REPO, chs.tracked_files(REPO))
    assert "tests/lib/kafka_classify_cases.tsv" in data
    assert chs.q_scope_drift(hooks, data) == []


def test_a_script_or_document_q_names_is_held_to_the_scope(tmp_path):
    """The .py, .md and .sh files q names were left out (#3376): a push
    changing only one of them started no q suite."""
    (tmp_path / "tests").mkdir()
    (tmp_path / "tests" / "a.q").write_text('l:read0 `:docs/read.md;\n"run tools/fix.sh"\n')
    files = ["tests/a.q", "docs/read.md", "docs/other.md", "tools/fix.sh", "tools/x.py"]
    for f in files[1:]:
        (tmp_path / f).parent.mkdir(exist_ok=True)
        (tmp_path / f).write_text("x\n")
    subprocess.run(["git", "init", "-q", str(tmp_path)], check=True)
    subprocess.run(["git", "-C", str(tmp_path), "add", "."], check=True)
    assert chs.q_data_files(tmp_path, files) == {"docs/read.md", "tools/fix.sh"}


def test_the_real_q_hook_scopes_take_every_script_and_document_q_names():
    """And no q file names `scripts/` or `src/` as a whole directory: that held
    the q hooks to over a hundred Python files and documents (#3376)."""
    hooks = chs.scoped_hooks((REPO / chs.CONFIG).read_text())
    data = chs.q_data_files(REPO, chs.tracked_files(REPO))
    named = {f for f in data if f.endswith((".py", ".md", ".sh"))}
    assert "docs/guides/volatility.md" in named
    assert len(named) < 20, sorted(named)
    assert chs.q_scope_drift(hooks, data) == []


# --- every hook runs the project's interpreter, not PATH's (#2449) ----------

# `python3`/`python` as a command word: at the start of a line, or after a
# shell separator or `$(` - not inside `uv run python` or a path.
_BARE_PYTHON = re.compile(r"(?:^|[\s;&|(])(python3?)(?=\s)", re.MULTILINE)


def _bare_python_hooks(config_text: str) -> list[str]:
    bare = []
    for repo in yaml.safe_load(config_text)["repos"]:
        for hook in repo.get("hooks", []):
            command = " ".join([hook.get("entry", ""), *hook.get("args", [])])
            if _BARE_PYTHON.search(command.replace("uv run python", "uv-run-python")):
                bare.append(hook["id"])
    return bare


def test_a_hook_calling_python3_from_path_is_caught():
    config = (
        "repos:\n  - repo: local\n    hooks:\n"
        "      - id: a\n        entry: python3 scripts/x.py\n"
        "      - id: b\n        entry: bash\n        args: ['-c', 'x=$(python3 scripts/y.py)']\n"
        "      - id: c\n        entry: uv run python scripts/z.py\n"
    )
    assert _bare_python_hooks(config) == ["a", "b"]


def test_no_real_hook_runs_whichever_python_is_first_on_path():
    """q_test_impact.py and friends are 3.14 code (ruff's py314 target writes
    `except A, B:`); a python3 from PATH may be 3.12 and fail to parse them."""
    assert _bare_python_hooks((REPO / chs.CONFIG).read_text()) == []


def test_kdbx_only_prints_the_tagged_hooks_and_checks_nothing(tmp_path, monkeypatch, capsys):
    """ci.yml reads stdout as its SKIP list, so it is the ids alone."""
    (tmp_path / chs.CONFIG).write_text(
        "repos:\n  - repo: local\n    hooks:\n"
        "      - id: a\n        # kdbx-only\n        files: 'nothing-matches'\n"
        "      - id: b\n        files: '.'\n"
        "      - id: c\n        # kdbx-only\n"
    )
    monkeypatch.setattr(chs, "tracked_files", lambda root: pytest.fail("read the tree"))
    assert chs.run(tmp_path, kdbx_only=True) == 0
    assert capsys.readouterr().out == "a,c\n"


def test_a_manual_only_gate_hook_gates_nothing(run):
    """`stages: [manual]` runs only when asked; the gate counted it (#3187, GATES-3)."""
    manual = _config("^lib/").replace(
        "      - id: ruff\n        files: '\\.py$'\n        exclude: '^lib/'\n",
        "      - id: ruff\n        files: '\\.py$'\n        exclude: '^lib/'\n"
        "        stages: [manual]\n",
    )
    assert "stages: [manual]" in manual
    code, out = run(manual)
    assert code == 0, out  # ruff-format still lints every file
    code, out = run(
        manual.replace("id: ruff-format\n", "id: ruff-format\n        stages: [manual]\n")
    )
    assert code == 1
    assert "NO LINT GATE  none of ('ruff', 'ruff-format') runs on a commit or push" in out


@pytest.mark.parametrize(
    ("hook", "neuter", "gate"),
    [
        ("ruff", "        args: [--exit-zero]\n", None),
        ("python-tests", '        entry: "true"\n', "NO TEST GATE"),
        ("ty", "        entry: echo ty\n", "NO TYPE GATE"),
        ("python-tests", '        entry: "/usr/bin/true"\n', "NO TEST GATE"),
        ("ty", '        entry: "ty check || true"\n', "NO TYPE GATE"),
        # GATEMUT G30: the spellings a `language: system` entry has without a shell
        ("ty", "        entry: 'sh -c \"ty check; exit 0\"'\n", "NO TYPE GATE"),
        ("ty", "        entry: 'sh -c \"ty check; true\"'\n", "NO TYPE GATE"),
        ("ty", "        entry: 'sh -c \"ty check || :\"'\n", "NO TYPE GATE"),
        ("ty", '        entry: "ty check || :"\n', "NO TYPE GATE"),
    ],
)
def test_a_gate_hook_that_cannot_fail_gates_nothing(run, hook, neuter, gate):
    """#3402: the gate looked only at hook ids, so `ruff --exit-zero` or an entry of
    `true` counted as full coverage though it could never fail a commit."""
    config = _config("^lib/").replace(f"id: {hook}\n", f"id: {hook}\n{neuter}")
    if gate is None:  # ruff alone neutered: ruff-format still lints every file
        config = config.replace("id: ruff-format\n", f"id: ruff-format\n{neuter}")
        gate = "NO LINT GATE"
    code, out = run(config)
    assert code == 1 and gate in out, out


def test_default_stages_apply_to_a_hook_without_its_own(run):
    code, out = run("default_stages: [manual]\n" + _config("^lib/"))
    assert code == 1 and "NO TEST GATE" in out
    code, out = run("default_stages: [pre-push]\n" + _config("^lib/"))
    assert code == 0, out


def test_a_trailing_comment_and_a_block_scalar_are_yaml_not_pattern():
    """The hand parser kept `  # note` in the pattern and read a block scalar
    as the pattern `|` (#3187, GATES-4)."""
    config = (
        "repos:\n  - repo: local\n    hooks:\n"
        "      - id: a\n        files: '\\.py$'\n        exclude: '^python/'  # generated\n"
        "      - id: b\n        files: |\n          (?x)^(\n            tool\\.py\n          )$\n"
    )
    [(_, files_a, exclude_a), (_, files_b, _)] = chs.scoped_hooks(config)
    assert exclude_a == "^python/"
    assert files_b != "|" and re.search(files_b, "tool.py") and not re.search(files_b, "x.py")


def test_a_gate_hook_with_no_files_takes_every_file(run):
    config = _config("^lib/").replace(
        "      - id: ruff\n        files: '\\.py$'\n        exclude: '^lib/'\n",
        "      - id: ruff\n        types: [python]\n",
    )
    assert [h for h, _, _ in chs.gating_hooks(config)][0] == "ruff"
    code, out = run(config)
    assert code == 0, out


def test_run_fails_when_the_config_holds_no_scoped_hook(run):
    """A config with no `files:` anywhere would make every check vacuous (#3205)."""
    code, out = run("repos:\n  - repo: local\n    hooks:\n      - id: ruff\n")
    assert code == 1 and "parsed no scoped hooks" in out


def test_run_fails_on_a_dead_scope_naming_it(run):
    code, out = run(_config("^lib/") + "      - id: gone\n        files: '^nowhere/'\n")
    assert code == 1
    assert "gone" in out and "MATCHES NOTHING" in out
    assert "match no tracked file:\n  - gone: ^nowhere/" in out


def test_run_fails_on_an_invalid_pattern(run):
    code, out = run(_config("^lib/") + "      - id: broken\n        files: '(['\n")
    assert code == 1 and "INVALID REGEX" in out and "- broken: ([" in out


def test_the_global_files_filter_scopes_a_hook_with_no_files_of_its_own(run):
    """A gate hook without `files:` took every file, ignoring the global filter
    that narrows it (GATES-15)."""
    config = "files: '^scripts/'\n" + _config("^lib/").replace(
        "      - id: ruff\n        files: '\\.py$'\n        exclude: '^lib/'\n",
        "      - id: ruff\n",
    )
    code, out = run(config)
    assert code == 1 and "UNGATED (lint)  python/uqs" in out, out


@pytest.mark.parametrize(
    "narrowing",
    ["types: [markdown]", "types_or: [yaml, json]", "exclude_types: [python]", "types: [cython]"],
)
def test_a_hook_narrowed_to_another_type_is_no_gate_for_python(run, narrowing):
    """`types:` was never read, so a hook narrowed to another type still counted
    as the lint gate; a tag the rule cannot read counts for nothing (GATES-15)."""
    config = (
        _config("^lib/")
        .replace(
            "      - id: ruff\n        files: '\\.py$'\n        exclude: '^lib/'\n",
            f"      - id: ruff\n        {narrowing}\n",
        )
        .replace(
            "      - id: ruff-format\n        files: '\\.py$'\n        exclude: '^lib/'\n",
            "",
        )
    )
    code, out = run(config)
    assert code == 1 and "UNGATED (lint)" in out, out


def test_a_hook_typed_python_with_a_global_filter_still_gates_what_both_take(run):
    config = "files: '^(python|scripts)/'\n" + _config("^lib/").replace(
        "      - id: ruff\n        files: '\\.py$'\n        exclude: '^lib/'\n",
        "      - id: ruff\n        types_or: [python, pyi]\n",
    )
    code, out = run(config)
    assert code == 0, out


@pytest.mark.parametrize(
    ("hook", "path"),
    [
        ("variant-gather", "src/foundation/stats.q"),
        ("module-deps", ".qlinter-version"),
        ("core-cycles", ".qlinter-version"),
    ],
)
def test_a_rule_s_hook_runs_on_what_the_rule_reads(hook, path):
    """variant-gather reads all of src/ but ran on src/etl/ only; the graph rules
    read the pinned qlinter's graph but did not run when the pin moved (GATES-18)."""
    scopes = {h: f for h, f, _ in chs.scoped_hooks((REPO / chs.CONFIG).read_text())}
    assert re.search(scopes[hook], path), (hook, scopes[hook])


def test_a_non_ascii_tracked_path_is_listed_as_written(tmp_path):
    """T18: without -z git quotes `"caf\\303\\251.q"`, so the file matched no scope."""
    subprocess.run(["git", "init", "-q", str(tmp_path)], check=True)
    (tmp_path / "café.q").write_text("x:1\n")
    subprocess.run(["git", "-C", str(tmp_path), "add", "-A"], check=True)
    assert chs.tracked_files(tmp_path) == ["café.q"]
