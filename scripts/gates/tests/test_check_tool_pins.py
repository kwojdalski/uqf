"""The tool-pins rule, `scripts/gates/policy/tool_pins.py`: every copy of a
tool's version pin agrees with its authority (#1838)."""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]


def _load(name: str, rel: str):
    spec = importlib.util.spec_from_file_location(name, REPO / rel)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


tp = _load("tool_pins", "scripts/gates/policy/tool_pins.py")
check = _load("gates_check", "scripts/gates/check.py")


def _pins(*tools: str):
    return tuple(p for p in tp.PINS if p.tool in tools)


def _tree(tmp_path: Path, files: dict[str, str]) -> Path:
    for rel, text in files.items():
        (tmp_path / rel).parent.mkdir(parents=True, exist_ok=True)
        (tmp_path / rel).write_text(text)
    return tmp_path


CI = """\
jobs:
  hooks:
    steps:
      - uses: astral-sh/setup-uv@abc # v10
        with:
          version: "0.12.14"
          python-version: "3.14"
      - run: uv tool run --from pre-commit==4.6.2 pre-commit run --all-files
"""

PRE_COMMIT_COPIES = {
    ".github/workflows/ci.yml": CI,
    "install.sh": 'PRE_COMMIT="pre-commit==4.6.2"\n',
    "scripts/dev/hooks_full.py": 'PRE_COMMIT = "pre-commit==4.6.2"\n',
}


def test_the_real_tree_is_clean():
    assert tp.problems(REPO) == []


def test_every_pin_has_more_than_one_copy_in_the_real_tree():
    """A pin with one copy has nothing to disagree with: it belongs in the
    list only while it is repeated."""
    for pin in tp.PINS:
        found, empty = tp.copies(REPO, pin)
        assert len(found) >= 2 and not empty, (pin.tool, found, empty)


def test_a_copy_that_disagrees_fails_naming_it_and_the_authority(tmp_path):
    stale = 'x=1\nPRE_COMMIT="pre-commit==4.5.0"\n'
    root = _tree(tmp_path, {**PRE_COMMIT_COPIES, "install.sh": stale})
    assert tp.problems(root, _pins("pre-commit")) == [
        "install.sh:2: pre-commit '4.5.0', but its authority .github/workflows/ci.yml:8 "
        "pins '4.6.2' - bump every copy together"
    ]


def test_a_bump_of_the_authority_alone_names_every_copy_left_behind(tmp_path):
    files = dict(PRE_COMMIT_COPIES)
    files[".github/workflows/ci.yml"] = CI.replace("4.6.2", "4.7.0")
    out = tp.problems(_tree(tmp_path, files), _pins("pre-commit"))
    assert [line.split(":")[:2] for line in out] == [
        ["install.sh", "1"],
        ["scripts/dev/hooks_full.py", "1"],
    ]
    assert all("authority .github/workflows/ci.yml:8 pins '4.7.0'" in line for line in out)


def test_a_required_copy_that_disappears_fails_rather_than_dropping_out(tmp_path):
    root = _tree(tmp_path, {**PRE_COMMIT_COPIES, "install.sh": "# no pin here\n"})
    assert tp.problems(root, _pins("pre-commit")) == [
        "install.sh: holds no pre-commit pin any more - if it was moved or reworded, "
        "point scripts/gates/policy/tool_pins.py at the new copy"
    ]


def test_a_glob_s_files_are_each_required_to_hold_the_copy(tmp_path):
    root = _tree(
        tmp_path,
        {
            "pyproject.toml": 'requires-python = ">=3.14"\ntarget-version = "py314"\n',
            "python/uqs/pyproject.toml": 'requires-python = ">=3.14"\n',
            "python/airflow/pyproject.toml": 'requires-python = "~=3.14"\n',
            "python/other/pyproject.toml": "[project]\n",
            ".github/workflows/ci.yml": CI.replace('"3.14"', '"3.14"'),
        },
    )
    out = tp.problems(root, _pins("python"))
    head = "holds no python pin"
    assert sorted(line.split(":")[0] for line in out if head in line) == [
        "python/airflow/pyproject.toml",
        "python/other/pyproject.toml",
    ], out


def test_a_step_s_key_is_never_taken_from_the_next_step(tmp_path):
    """A setup-uv step with no `version:` must not read the quarto step's."""
    wf = """\
steps:
  - uses: astral-sh/setup-uv@abc
    with:
      python-version: "3.14"
  - uses: quarto-dev/quarto-actions/setup@v2
    with:
      version: "1.10.18"
"""
    read = tp._in_block(tp._SETUP_UV, "version")
    assert read(wf) == []
    assert tp._in_block(tp._SETUP_UV, "python-version")(wf) == [(4, "3.14")]


def test_the_workflow_python_must_match_requires_python(tmp_path):
    root = _tree(
        tmp_path,
        {
            "pyproject.toml": 'requires-python = ">=3.14"\ntarget-version = "py314"\n',
            "python/uqs/pyproject.toml": 'requires-python = ">=3.14"\n',
            ".github/workflows/ci.yml": CI.replace('"3.14"', '"3.15"'),
        },
    )
    assert tp.problems(root, _pins("python")) == [
        ".github/workflows/ci.yml:7: python '3.15', but its authority pyproject.toml:1 "
        "pins '3.14' - bump every copy together"
    ]


def test_a_node_range_written_shorter_is_the_same_range(tmp_path):
    files = {
        "web/package.json": (
            '{\n  "engines": {\n    "node": "^22.13.0 || ^24.0.0 || >=26.0.0"\n  }\n}\n'
        ),
        "install.sh": 'NODE_RANGE="^22.13 || ^24 || >=26"\n',
        "docs/reference/environment.md": (
            "| **Node** | the app, `^22.13 \\|\\| ^24 \\|\\| >=26` | no |\n"
        ),
        "web/README.md": "Requires Node **`^22.13 || ^24 || >=26`** (CI uses Node 24)\n",
    }
    assert tp.problems(_tree(tmp_path, files), _pins("node")) == []
    files["install.sh"] = 'NODE_RANGE="^22.13 || >=24"\n'
    (out,) = tp.problems(_tree(tmp_path, files), _pins("node"))
    expect = "install.sh:1: node '^22.13 || >=24', but its authority web/package.json:3"
    assert out.startswith(expect)


def test_pinned_reads_the_authority():
    assert tp.pinned("pre-commit") == tp.copies(REPO, _pins("pre-commit")[0])[0][0].value
    assert tp.pinned("python") == "3.14"


def test_the_check_fails_with_each_disagreement_on_stderr(capsys, tmp_path):
    files = dict(PRE_COMMIT_COPIES)
    files["scripts/dev/hooks_full.py"] = 'PRE_COMMIT = "pre-commit==4.0.0"\n'
    root = _tree(
        tmp_path, {**files, "src/.keep": "", "scripts/peachq/pin.json": '{"release": "v1.2.3"}'}
    )
    rc = check.main(["tool-pins", "--root", str(root)])
    out, err = capsys.readouterr()
    assert rc == 1 and out == ""
    assert "scripts/dev/hooks_full.py:1: pre-commit '4.0.0', but its authority" in err


def test_a_workflow_naming_a_peachq_tag_literally_fails(tmp_path):
    root = _tree(
        tmp_path,
        {
            "scripts/peachq/pin.json": '{"commit": "abc", "release": "v1.2.3"}',
            ".github/workflows/ci.yml": "- run: curl .../peachq/releases/download/v1.2.3/q.tgz\n",
        },
    )
    assert tp.peachq_problems(root) == [
        ".github/workflows/ci.yml:1: names a PeachQ tag literally - read the "
        '"release" in scripts/peachq/pin.json instead'
    ]


def test_a_pin_without_a_release_tag_fails(tmp_path):
    root = _tree(tmp_path, {"scripts/peachq/pin.json": '{"commit": "abc"}'})
    assert len(tp.peachq_problems(root)) == 1
    assert 'no "release" tag' in tp.peachq_problems(root)[0]


def test_a_setup_uv_step_that_loses_its_version_fails(tmp_path):
    """Without `version:` setup-uv installs the newest uv; the step dropped out of
    the comparison while another workflow still held a copy (#3188, GH2-8)."""
    release = """\
jobs:
  build:
    steps:
      - uses: astral-sh/setup-uv@abc # v10
        with:
          python-version: "3.14"
      - run: uv build
"""
    root = _tree(
        tmp_path, {".github/workflows/ci.yml": CI, ".github/workflows/release.yml": release}
    )
    assert tp.problems(root, _pins("uv")) == [
        ".github/workflows/release.yml:4: uv '(no pin)', but its authority "
        ".github/workflows/ci.yml:6 pins '0.12.14' - bump every copy together"
    ]
    root = _tree(tmp_path / "ok", {".github/workflows/ci.yml": CI})
    assert tp.problems(root, _pins("uv")) == []


def test_a_python_version_file_with_a_patch_release_is_compared(tmp_path):
    """`3.13.2` matched no pattern, so the optional site dropped out (#3187, GATES-5)."""
    files = {
        "pyproject.toml": 'requires-python = ">=3.14"\ntarget-version = "py314"\n',
        "python/uqs/pyproject.toml": 'requires-python = ">=3.14"\n',
        ".github/workflows/ci.yml": CI,
    }
    stale = _tree(tmp_path / "a", {**files, "python/uqs/.python-version": "3.13.2\n"})
    assert tp.problems(stale, _pins("python")) == [
        "python/uqs/.python-version:1: python '3.13.2', but its authority pyproject.toml:1 "
        "pins '3.14' - bump every copy together"
    ]
    same = _tree(tmp_path / "b", {**files, "python/uqs/.python-version": "# pin\n3.14.1\n"})
    assert tp.problems(same, _pins("python")) == []


def test_every_road_a_workflow_sets_up_a_python_by_is_compared(tmp_path):
    """#3402: only setup-uv's python-version and `uv run --python` were read, so
    setup-python, `uv sync --python` and `uv python install` passed any version."""
    extra = """\
jobs:
  x:
    steps:
      - uses: actions/setup-python@abc # v5
        with:
          python-version: "3.11"
      - run: uv sync --python 3.12
      - run: uv python install 3.13
"""
    root = _tree(
        tmp_path,
        {
            "pyproject.toml": 'requires-python = ">=3.14"\ntarget-version = "py314"\n',
            "python/uqs/pyproject.toml": 'requires-python = ">=3.14"\n',
            ".github/workflows/ci.yml": CI,
            ".github/workflows/extra.yml": extra,
        },
    )
    said = tp.problems(root, _pins("python"))
    assert [p.split(":")[1] for p in said] == ["7", "8", "6"], said
    assert all(p.startswith(".github/workflows/extra.yml:") for p in said)


def test_a_yaml_extension_workflow_is_compared_too(tmp_path):
    """GATEMUT G19: GitHub runs `.yaml` as well as `.yml`."""
    nightly = CI.replace("0.12.14", "0.4.0")
    root = _tree(
        tmp_path, {".github/workflows/ci.yml": CI, ".github/workflows/nightly.yaml": nightly}
    )
    out = tp.problems(root, _pins("uv"))
    assert out and all("nightly.yaml" in line for line in out), out


def test_a_single_quoted_version_reads_as_its_value(tmp_path):
    """GATEMUT G20: a false positive."""
    release = CI.replace('"0.12.14"', "'0.12.14'")
    root = _tree(
        tmp_path, {".github/workflows/ci.yml": CI, ".github/workflows/release.yml": release}
    )
    assert tp.problems(root, _pins("uv")) == []
