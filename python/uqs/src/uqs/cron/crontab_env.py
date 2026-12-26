"""The variables an installed crontab line carries, and what `install` and `status` run
from another shell make of them.

cron runs a line with a bare environment, so `install` writes onto it what located the
entries and the stack in its own (runtimes#11). That shell's environment is not every
shell's: one that lacks a variable says nothing about the line, so `install` keeps what
the line has, and `status` calls it no difference. A variable given a value there
replaces the line's; one set to nothing (`UQS_DATA_ROOT= uqs cron install`) takes it off.

The run loads `.env` again, so no line carries what that gave. `.envrc` it loads through
direnv, which cron's short PATH often has not: then the line carries what `.envrc` gave, and
whatever else is in the file - a credential, never written here - is said to be missing.
"""

from __future__ import annotations

import os
import re
import shlex
import shutil
from collections.abc import Mapping
from dataclasses import dataclass, field
from pathlib import Path

from uqs.cron.crontab_text import split
from uqs.logger import get_logger
from uqs.stack import envfiles

log = get_logger()

#: What located the entries and the stack, and says who lets its connections in.
CARRIED = (
    *("UQS_DATA_ROOT", "UQS_ATTACH_DIR", "TORQHOME", "TORQAPPHOME", "KDBSECURE"),
    *("QCMD", "QHOME"),
)
ENTRY_ENV = "UQS_CRON_ENTRY"
#: The PATH cron gives a line when the crontab sets none.
CRON_PATH = "/usr/bin:/bin"
_PATH = re.compile(r"[ \t]*PATH[ \t]*=[ \t]*(.*?)[ \t]*")

Pairs = tuple[tuple[str, str], ...]


@dataclass(frozen=True)
class Shell:
    """CARRIED as this process has them: `given` in its environment, `filed` by the
    checkout's .env or .envrc where the run loads that again, so no line carries them - and
    `cleared`, set to nothing."""

    given: Mapping[str, str] = field(default_factory=dict)
    filed: Mapping[str, str] = field(default_factory=dict)
    cleared: frozenset[str] = frozenset()

    def onto(self, line: Mapping[str, str]) -> Pairs:
        """What `install` writes for an entry whose installed line carries `line`."""
        out = {}
        for name in CARRIED:
            if name in self.given:
                out[name] = self.given[name]
            elif name in line and name not in self.cleared:
                # a file's own value would be outranked by an older one on the line
                if self.filed.get(name, line[name]) == line[name]:
                    out[name] = line[name]
        return tuple(out.items())

    def differs(self, line: Mapping[str, str]) -> list[str]:
        """Each variable this shell gives another value than the line does, or sets to
        nothing, in words."""
        here = {**self.filed, **self.given}
        off = [f"{n} is set to nothing here and {line[n]} on the line"
               for n in CARRIED if n in self.cleared and n in line]  # fmt: skip
        return off + [
            f"{n} is {here[n]} here and {line.get(n, 'not set')} on the line"
            for n in CARRIED
            # one a file gives needs no place on the line
            if n in here and here[n] != line.get(n, self.filed.get(n) if n in self.filed else None)
        ]


def cron_path(table: str) -> str:
    """The PATH the crontab `table` gives the uqs block's lines: its own last one above it."""
    set_to = [m[1].strip("\"'") for line in split(table).before if (m := _PATH.fullmatch(line))]
    return set_to[-1] if set_to else CRON_PATH


def shell(table: str, repo: Path) -> Shell:
    """This process's, for a line of the crontab `table`, with a warning when a run from
    there would lack something `repo`'s .envrc gives here."""
    path = cron_path(table)
    direnv = shutil.which("direnv", path=path) is not None
    if not direnv and (repo / ".envrc").is_file():
        here = envfiles.LOADED.set_from_envrc
        lacking = sorted(set(here) - set(CARRIED))
        if lacking or not here:  # none loaded: the shell had them already, and which is unknown
            log.warning(
                "cron's PATH ({}) has no direnv, so a scheduled run does not load {}{}: put what "
                "it needs in .env, or a PATH line with direnv's folder above the uqs block "
                "(`crontab -e`)",
                path,
                repo / ".envrc",
                f" and lacks {', '.join(lacking)}" if lacking else "",
            )
    given = dict(envfiles.set_outside_files(CARRIED, envrc=direnv))
    now = {n: os.environ[n] for n in CARRIED if n in os.environ}
    filed = {n: v for n, v in now.items() if v and n not in given}
    return Shell(given, filed, frozenset(n for n, v in now.items() if not v))


def on_line(line: str) -> dict[str, str]:
    """The CARRIED variables an installed schedule line sets, after its ENTRY_ENV."""
    try:
        words = shlex.split(line.replace("\\%", "%"))
    except ValueError:  # edited by hand, which findings reports
        return {}
    marks = [i for i, w in enumerate(words) if w.startswith(f"{ENTRY_ENV}=")]
    out: dict[str, str] = {}
    for word in words[marks[0] + 1 :] if marks else []:
        name, sep, value = word.partition("=")
        if not sep or name not in CARRIED:
            break
        out[name] = value
    return out
