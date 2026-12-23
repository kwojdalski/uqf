#!/usr/bin/env python3
"""Run a hook's command when the change reaches it - deletions included.

pre-commit hands a hook only the paths a commit or push ADDS or CHANGES: a
deleted path is dropped before `files:` is applied, so a hook scoped by `files:`
and not `always_run` is skipped ("no files to check") for a change that only
removes files. A removal-only branch ran no Python test, no q suite and none of
the gates that read the whole tree, though deleting a module breaks what
imports it (#3502 D02).

These hooks are `always_run: true` and start their command through this
wrapper, which asks the question itself over every changed path, deleted ones
too, with the hook's own `files:` regex from .pre-commit-config.yaml - one place
for the scope:

    uv run python scripts/dev/hook_reach.py --stage push q-tests -- bash -c '...'

`--stage push` reads origin/master...the commit being pushed (PRE_COMMIT_TO_REF,
which need not be HEAD), as q_test_impact reads it; `--stage commit` reads the
index. When nothing at all has changed the command runs, as it does for
`pre-commit run --all-files`; so it does for any run git did not start (an `--all-files`
or `--files` run, or a `--from-ref` one), whatever else is staged (D05). Not reached: exit 0,
one line saying so.

Needs PyYAML (the project's own environment has it, as hook_scopes.py needs it).
"""

from __future__ import annotations

import importlib.util
import os
import re
import subprocess
import sys
from collections.abc import Mapping
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
CONFIG = REPO / ".pre-commit-config.yaml"
BASE = "origin/master"
#: Either one asks for every hook to run whole (CONTRIBUTING.md, "Running the tests").
FULL_ENV = ("UQF_HOOKS_FULL", "UQF_Q_TESTS_FULL")


def _git_module():
    spec = importlib.util.spec_from_file_location("_git", REPO / "scripts" / "dev" / "_git.py")
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def hook_files(hook_id: str, config: Path = CONFIG) -> str:
    """The `files:` regex of the hook `hook_id`."""
    import yaml

    for repo in yaml.safe_load(config.read_text())["repos"]:
        for hook in repo.get("hooks", []):
            if hook["id"] == hook_id:
                if "files" not in hook:
                    raise SystemExit(f"hook_reach: hook {hook_id!r} has no files: to reach")
                return str(hook["files"])
    raise SystemExit(f"hook_reach: no hook {hook_id!r} in {config.name}")


def hook_exclude(hook_id: str, config: Path = CONFIG) -> str | None:
    """The `exclude:` regex of the hook `hook_id`, or None."""
    import yaml

    for repo in yaml.safe_load(config.read_text())["repos"]:
        for hook in repo.get("hooks", []):
            if hook["id"] == hook_id:
                return hook.get("exclude")
    return None


def changed(stage: str, environ: Mapping[str, str] | None = None, root: Path = REPO) -> list[str]:
    """Every path the commit (the index) or the push changes, a deleted one too."""
    env = os.environ if environ is None else environ
    git = _git_module()
    if stage == "commit":
        return git.changed("--cached", cwd=root, status=False)
    pushed = env.get("PRE_COMMIT_TO_REF") or "HEAD"
    return git.changed(f"{BASE}...{pushed}", cwd=root, status=False)


def started_by_git(stage: str, environ: Mapping[str, str] | None = None) -> bool:
    """Whether git itself started this run: a commit (git sets GIT_INDEX_FILE for its hooks) or
    a push (pre-commit's pre-push script sets PRE_COMMIT_TO_REF). Anything else - `pre-commit
    run --all-files`, `--files`, `--from-ref` - asked for the hook over files the index or the
    pushed range does not name, and the staged paths are no answer to it (D05)."""
    env = os.environ if environ is None else environ
    if stage == "commit":
        return "GIT_INDEX_FILE" in env
    # a manual `pre-commit run --to-ref` sets the ref too, but only a real push names its remote
    return "PRE_COMMIT_TO_REF" in env and "PRE_COMMIT_REMOTE_NAME" in env


def reached(paths: list[str], pattern: str, exclude: str | None = None) -> bool:
    """Whether some path matches `pattern` and not `exclude`, as pre-commit applies
    them; an empty change reaches everything."""
    if not paths:
        return True
    rx, skip = re.compile(pattern), re.compile(exclude) if exclude else None
    return any(rx.search(p) and not (skip and skip.search(p)) for p in paths)


def main(argv: list[str]) -> int:
    if "--" not in argv:
        print("usage: hook_reach.py --stage commit|push HOOK_ID -- COMMAND...", file=sys.stderr)
        return 2
    cut = argv.index("--")
    head, command = argv[:cut], argv[cut + 1 :]
    if len(head) != 3 or head[0] != "--stage" or head[1] not in ("commit", "push") or not command:
        print("usage: hook_reach.py --stage commit|push HOOK_ID -- COMMAND...", file=sys.stderr)
        return 2
    stage, hook_id = head[1], head[2]
    if any(os.environ.get(v) == "1" for v in FULL_ENV):
        return subprocess.run(command, check=False).returncode
    if not started_by_git(stage):
        return subprocess.run(command, check=False).returncode
    pattern = hook_files(hook_id)
    try:
        paths = changed(stage)
    except subprocess.CalledProcessError as exc:  # no origin/master: run, never skip
        print(f"hook_reach: cannot diff ({(exc.stderr or '').strip()}); running {hook_id}")
        paths = []
    if not reached(paths, pattern, hook_exclude(hook_id)):
        print(f"{hook_id}: nothing this {stage} changes or deletes reaches it - not run")
        return 0
    return subprocess.run(command, check=False).returncode


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
