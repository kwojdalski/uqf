"""What still names a job after `uqs job remove` has planned its own edits (#717).

The removal works from naming conventions, so it knows only the files a
scaffold writes. Anything added later that names the job - an example script,
a docs page, a diagram, a test in another suite - is left behind, and goes
stale silently: an example script that names a removed worker then fails in
the q-scripts lane, long after the removal looked clean.

So after the plan is made, the tree is searched for every name the removal
takes away - the job, its process, its source when that goes too, and the
tables it drops - and each surviving line is reported. Rewritten files are
searched in their NEW text; deleted files are not searched at all. Generated
files are skipped, because the command regenerates them - and so is the one
generated block of a page that is otherwise prose - as is the port lock,
which keeps a removed process's offset on purpose. A name the removal KEEPS
(a table or a source something else uses) is not searched: its other
references are why it was kept.
"""

from __future__ import annotations

import os
import re
from dataclasses import dataclass
from pathlib import Path

#: Directories never searched wherever they appear: version control,
#: environments, caches, and other sessions' worktrees.
_SKIP_DIRS = {
    ".git",
    ".venv",
    "node_modules",
    "__pycache__",
    "worktrees",
    ".pytest_cache",
    ".ruff_cache",
}

#: Files the removal regenerates (cli/job/regenerate.py) or deliberately keeps
#: naming the job. q_facts.py and tableproperties.csv name every table a
#: scaffold adds, so leaving them out made --strict refuse every such job (#2838);
#: q_producers.py, written by the same q-facts run, names every job (UQS3-1).
_SKIP_FILES = {
    Path("docs/reference/processes.md"),
    Path("python/uqs/src/uqs/generated/q_facts.py"),
    Path("python/uqs/src/uqs/generated/q_producers.py"),
    Path("python/uqf_airflow_provider/src/uqf_airflow_provider/q_facts.py"),
    Path("scripts/torqconfig/dataaccess/tableproperties.csv"),
    Path("scripts/processes/process_ports.csv"),
}

#: Pages the removal regenerates one block of, with the starts of the lines
#: that open and close it (scripts/generate/operational_docs.py writes them).
#: The profile table names every profile's processes, so counting its rows
#: made --strict refuse every job in a profile (#2920). The prose around the
#: block is a person's, and is searched.
_GENERATED_BLOCKS = {
    Path("docs/guides/runtimes-and-profiles.md"): (
        "<!-- BEGIN GENERATED profile table",
        "<!-- END GENERATED profile table",
    ),
}

#: Trees skipped at their own path - not any directory of that name, since
#: tests/lib holds the suite's helpers: the vendored TorQ trees, build and run
#: output (output/ is the stack's data and logs, gitignored - UQSREST-8), the
#: contract surface, which is re-exported after a removal, and
#: the job graph and load plan, which are regenerated.
_SKIP_PREFIXES = (
    Path("lib"),
    Path("build"),
    Path("output"),
    Path("scripts/output"),
    Path("docs/reference/surfaces"),
    Path("src/etl/generated"),
)

#: What is searched: source, tests, docs, config. A rendered .svg is not - its
#: .d2 source is, and that is the file to edit.
_SUFFIXES = {".q", ".py", ".md", ".qmd", ".d2", ".yml", ".yaml", ".toml", ".sh", ".csv", ".txt"}


#: Prose: a common word - `fx`, `rates`, `alerts` - is a job's name and a
#: thousand sentences' word, so --strict could never pass for such a job
#: (MODSCAF-11). In prose a name counts only as code: in a `code span`, a
#: fenced block, as a file (NAME.q) or as a qualified q name (.qpipe.job.<name>).
_PROSE = {".md", ".qmd", ".txt"}
_SPAN = re.compile(r"`[^`]*`")
_FENCE = ("```", "~~~")


def _code_of(line: str, fenced: bool) -> str:
    """What of a prose `line` is code: all of it inside a fence, else its spans."""
    return line if fenced else " ".join(_SPAN.findall(line))


@dataclass(frozen=True)
class Reference:
    """One line that still names something the removal takes away."""

    path: Path
    line: int
    text: str

    def render(self) -> str:
        return f"{self.path}:{self.line}: {self.text.strip()[:120]}"


def _searched(repo_root: Path) -> list[Path]:
    """Every searchable file, relative to `repo_root`, in a stable order.

    os.walk, pruning as it goes: the environment and the vendored trees are
    most of the files on disk, and descending into them only to discard them
    made this the slow part of a removal.
    """
    found = []
    for here, dirs, files in os.walk(repo_root):
        base = Path(here).relative_to(repo_root)
        dirs[:] = sorted(
            d
            for d in dirs
            if d not in _SKIP_DIRS and not any((base / d) == p for p in _SKIP_PREFIXES)
        )
        for f in sorted(files):
            rel = base / f
            if rel.suffix in _SUFFIXES and rel not in _SKIP_FILES:
                found.append(rel)
    return sorted(found)


def stale_references(
    repo_root: Path,
    names: set[str],
    deletes: list[Path],
    rewrites: dict[Path, str],
    jobs: set[str] | None = None,
    sources: set[str] | None = None,
) -> list[Reference]:
    """Every line outside the removal's own edits that still names one of `names`,
    or calls into the namespace `.qpipe.job.<job>` of one of `jobs`.

    A name matches on word boundaries, so a backfill's NAME does not match
    inside NAME_backfill - which is why the caller passes both. `jobs` is
    searched even when the same spelling is a kept table's name (#1589): a
    call into a removed job's namespace is never a use of the table. `sources` are
    removed sources whose name a surviving job shares (a twin's): only a use of the
    source itself - `.qpipe.source.<name>`, `for_source[`<name>` - is stale.
    """
    alternatives = []
    if names:
        alternatives.append(
            r"(?<![\w])(?:"
            + "|".join(re.escape(n) for n in sorted(names, key=len, reverse=True))
            + r")(?![\w])"
        )
    if jobs:
        alternatives.append(
            r"\.qpipe\.job\.(?:"
            + "|".join(re.escape(j) for j in sorted(jobs, key=len, reverse=True))
            + r")(?![\w])"
        )
    if sources:
        spelled = "|".join(re.escape(n) for n in sorted(sources, key=len, reverse=True))
        alternatives.append(
            rf"\.qpipe\.source\.(?:{spelled})(?![\w])|for_source\[?\s*`(?:{spelled})(?![\w])"
        )
    if not alternatives:
        return []
    pattern = re.compile("|".join(alternatives))
    # A file named for one: src/etl/streaming/NAME.q, test_NAME.q, NAME_feed.py.
    # and a qualified q name, `.qpipe.job.<name>`, written outside a code span.
    files = re.compile(r"[\w/.-]*\.(?:q|py|d2)(?![\w])|\.qpipe\.[\w.]+")
    gone = set(deletes)
    refs = []
    for rel in _searched(repo_root):
        if rel in gone:
            continue
        text = rewrites.get(rel)
        if text is None:
            text = (repo_root / rel).read_text(errors="replace")
        begin, end = _GENERATED_BLOCKS.get(rel, (None, None))
        generated = fenced = False
        prose = rel.suffix in _PROSE
        for lineno, line in enumerate(text.splitlines(), 1):
            if begin and line.startswith(begin):
                generated = True
            elif end and line.startswith(end):
                generated = False
            if prose and line.lstrip().startswith(_FENCE):
                fenced = not fenced
                continue
            searched = (
                (_code_of(line, fenced) + " " + " ".join(files.findall(line))) if prose else line
            )
            if not generated and pattern.search(searched):
                refs.append(Reference(rel, lineno, line))
    return refs
