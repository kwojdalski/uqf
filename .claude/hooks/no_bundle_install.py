#!/usr/bin/env python3
"""Claude Code PreToolUse hook: never install a sidecar bundle into this checkout (#2731).

`uqs job install <bundle>` and `uqs runtime prepare` write tracked files - job
files under src/etl/, `/ BEGIN bundle` blocks, installed_bundles.json - and the
checkout and its worktrees are shared by several sessions. This blocks either
command, with exit 2 and the reason on stderr, unless it is a dry run or the
directory is an instance (an untracked INSTANCE_MARKER beside it). A plain
folder of jobs that is not a bundle may still be installed: that is adding a job
to the tree. Standard library only: it runs under a bare python3.
"""

from __future__ import annotations

import json
import os
import re
import shlex
import sys
from pathlib import Path

INSTANCE_MARKER = ".uqf-instance"
MANIFEST = "bundle.json"
#: What separates one shell command from the next.
SEPARATORS = frozenset({"&&", "||", ";", "|", "&", "(", ")", "{", "}"})
#: Commands that move the shell to another directory.
CHDIR = frozenset({"cd", "pushd"})
#: Shells whose `-c` script is another command line to read.
SHELLS = frozenset({"bash", "sh", "zsh", "dash", "ksh"})
DRY_RUN = frozenset({"--dry-run", "-n"})
#: The options of uqs and of these two commands that take a value.
VALUED = frozenset({"--runtime", "--override", "--reason", "--bundle"})

WHY = (
    "a sidecar bundle installed here writes tracked files every session sharing this "
    "checkout then sees (#2731). Test it with `uv run python scripts/dev/bundle_suite.py "
    "<bundle>`, ship it with `uqs deploy build --bundle <bundle>`, or install it in a "
    f"separate clone holding an untracked {INSTANCE_MARKER}; --dry-run is allowed"
)


_HEREDOC = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1")


def _logical_lines(command: str) -> list[str]:
    """`command` as the shell reads it line by line: a heredoc's body dropped (an
    apostrophe in it made shlex refuse the whole command), and a line left open
    by a quote or a trailing backslash joined to the next (D05)."""
    lines, ending = [], None
    for line in command.splitlines():
        if ending is not None:
            if line.strip() == ending:
                ending = None
            continue
        lines.append(line)
        if heredoc := _HEREDOC.search(line):
            ending = heredoc.group(2)
    joined, pending = [], ""
    for line in lines:
        pending = f"{pending}\n{line}" if pending else line
        if pending.endswith("\\") or _unbalanced(pending):
            continue
        joined.append(pending)
        pending = ""
    if pending:  # never closed: its lines singly, whatever of them can be read
        joined.extend(pending.splitlines())
    return joined


def _unbalanced(text: str) -> bool:
    try:
        list(_lexer(text))
    except ValueError:
        return True
    return False


def _lexer(text: str) -> shlex.shlex:
    lexer = shlex.shlex(text, posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    return lexer


def _segments(command: str) -> list[list[str]]:
    """The simple commands of `command`: split at a separator and at a newline."""
    found: list[list[str]] = []
    for line in _logical_lines(command):
        try:
            words = list(_lexer(line))
        except ValueError:  # a quote this hook cannot read: the other lines are still read
            continue
        found.append([])
        for word in words:
            if word in SEPARATORS:
                found.append([])
            else:
                found[-1].append(word)
    return [s for s in found if s]


def _uqs_calls(words: list[str]) -> list[list[str]]:
    """The arguments of every uqs invocation in `words` (D05: not just the first)."""
    calls = []
    for i, word in enumerate(words):
        if Path(word).name == "uqs":
            calls.append(words[i + 1 :])
        elif word == "-m" and words[i + 1 : i + 2] == ["uqs"]:
            calls.append(words[i + 2 :])
    return calls


def _dry_run(args: list[str]) -> bool:
    """A dry-run flag as its own option, not the value of the option before it
    (`--reason -n` is reason="-n" to click, and installs for real)."""
    return any(
        _is_dry_run_flag(word) and (i == 0 or args[i - 1] not in VALUED)
        for i, word in enumerate(args)
    )


def _is_dry_run_flag(word: str) -> bool:
    """`--dry-run`, `-n`, or a cluster of short flags holding it (`-yn`): these
    commands' short options (-n, -y) take no value."""
    return word in DRY_RUN or (re.fullmatch(r"-[A-Za-z]+", word) is not None and "n" in word)


def _positional(args: list[str]) -> list[str]:
    found, skip = [], False
    for word in args:
        if skip:
            skip = False
        elif word in VALUED:
            skip = True
        elif not word.startswith("-"):
            found.append(word)
    return found


def _unknowable(word: str) -> bool:
    """A word whose value the shell decides: a variable, a substitution, a glob."""
    return any(c in word for c in "$`*?[{~")


def _is_bundle(word: str, dirs: list[Path]) -> bool:
    folder = Path(word)
    if folder.is_absolute():
        return (folder / MANIFEST).is_file()
    return any((d / folder / MANIFEST).is_file() for d in dirs)


def _scripts(words: list[str]) -> list[str]:
    """The `-c` script of every shell invocation in `words`, and the words after an `eval`
    (D01: each is one shlex word, so it is never read as commands unless it is lexed again)."""
    found = []
    for i, word in enumerate(words):
        if word == "eval":
            found.append(" ".join(words[i + 1 :]))
            break
        if Path(word).name not in SHELLS:
            continue
        for j in range(i + 1, len(words)):
            flag = words[j]
            if not flag.startswith("-") or flag.startswith("--"):
                break
            if "c" in flag and j + 1 < len(words):
                found.append(words[j + 1])
                break
    return found


def refusal(command: str, root: Path) -> str | None:
    """Why `command`, run in `root`, may not run; None when it may."""
    if (root / INSTANCE_MARKER).exists():
        return None
    return _refusal(command, root, root, [])


def _refusal(command: str, root: Path, here: Path, seen: list[Path]) -> str | None:
    for words in _segments(command):
        if words[0] in CHDIR and len(words) > 1:
            here = here / words[1] if not _unknowable(words[1]) else root
            seen.append(here)  # a subshell's cd is undone, a pushd popped: keep every one
            continue
        for script in _scripts(words):
            if why := _refusal(script, root, here, seen):
                return why
        dirs = [here, *seen, root]
        for args in _uqs_calls(words):
            if _dry_run(args):
                continue
            positional = _positional(args)
            if positional[:2] == ["runtime", "prepare"]:
                return f"`uqs runtime prepare` is blocked in this checkout: {WHY}"
            if positional[:2] == ["job", "install"]:
                # every word after `install`, not the first: an option's value (`--override
                # NAME --reason TEXT`) comes before the folder (D06)
                for word in positional[2:]:
                    if _is_bundle(word, dirs):
                        return f"`uqs job install {word}` is blocked in this checkout: {WHY}"
                    if _unknowable(word):
                        return (
                            f"`uqs job install {word}` names its folder by a variable, a glob or "
                            f"a substitution this hook cannot resolve, so it cannot tell whether "
                            f"it is a bundle: spell the folder out. {WHY}"
                        )
    return None


def main() -> int:
    try:
        event = json.load(sys.stdin)
    except ValueError:
        return 0
    command = (event.get("tool_input") or {}).get("command") or ""
    root = Path(event.get("cwd") or os.environ.get("CLAUDE_PROJECT_DIR") or ".")
    why = refusal(command, root)
    if why:
        print(why, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
