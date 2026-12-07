"""What `uqs job remove` must prove before it takes a file or a name, beyond
its markers: who still claims a name with no job file (#3320), what a bundle
installed, and whether a test is the stub the scaffold wrote.

Split from scaffold/remove_policy.py, which sat at the package's 400-line
budget. The seam: everything here answers "is this still the scaffold's to
take" from evidence other than a SCAFFOLDED marker - a declaration, the bundle
ledger, the regenerated stub text, a reference that resolves.
"""

from __future__ import annotations

import json
import re
import subprocess
from pathlib import Path

from uqs.model.declarations import declaration_calls, read_declarations, symbols
from uqs.paths import BUNDLE_LEDGER, REACTION_DIR, TEST_DIR, UqsError
from uqs.scaffold.columns import TIME_COLUMN
from uqs.scaffold.jobs import test_namespace
from uqs.scaffold.samples import fixture_values
from uqs.scaffold.templates import test_stub


def bundle_ledger(repo_root: Path) -> dict[str, dict]:
    """The installed bundles' ledger, or {} when no bundle was installed."""
    path = repo_root / BUNDLE_LEDGER
    if not path.is_file():
        return {}
    try:
        return json.loads(path.read_text())
    except ValueError as exc:
        raise UqsError(f"{BUNDLE_LEDGER} is not JSON ({exc}) - fix or remove it by hand") from None


def bundle_owners(
    repo_root: Path,
    files: set[str],
    names: set[str],
    tables: set[str],
) -> list[str]:
    """The bundles whose ledger entry claims one of `files`, a job or process
    in `names`, or one of `tables`."""
    return sorted(
        bundle
        for bundle, entry in bundle_ledger(repo_root).items()
        if files & set(entry.get("files", {}))
        or names & {n for j in entry.get("jobs", []) for n in (j.get("name"), j.get("procname"))}
        or tables & set(entry.get("tables", []))
    )


_REINSTALL = (
    "and uqs job remove only undoes a scaffold: take the job out of the bundle's folder and "
    "install the bundle again (`uqs job install <folder>`, or `uqs runtime prepare` for a "
    "runtime's bundles), which removes what its earlier version put there"
)


def refuse_bundled(repo_root: Path, job_file: Path) -> None:
    """Refuse a job a bundle installed, override or not (#2923). Its file, its
    table and catalog entries in the bundle's `/ BEGIN bundle` blocks and the
    ledger's record of all three are the install's: removed here, the file
    went, the blocks were cut into, and the ledger still claimed them. The
    step that exists is the bundle's own - an install replaces whatever an
    earlier version of the same bundle put there."""
    owners = bundle_owners(repo_root, {str(job_file)}, set(), set())
    if owners:
        raise UqsError(
            f"{job_file} was installed by bundle {owners[0]} ({BUNDLE_LEDGER}), {_REINSTALL}"
        )


def refuse_bundled_leftovers(
    repo_root: Path, job: str, proc: str, files: list[Path], tables: list[str]
) -> None:
    """Refuse the leftovers of a job a bundle installed, override or not
    (MODSCAF3-15): with its file gone the job file is no evidence, so the
    ledger is asked for the job, its process, the files and the tables. Cut
    out here, the bundle's blocks lost a table the ledger still claimed."""
    owners = bundle_owners(repo_root, {str(f) for f in files}, {job, proc}, set(tables))
    if owners:
        raise UqsError(f"{job} was installed by bundle {owners[0]} ({BUNDLE_LEDGER}), {_REINSTALL}")


def refuse_claimed(repo_root: Path, name: str, job: str, proc: str) -> None:
    """Refuse to treat `job` as a scaffold whose file is gone while a living
    declaration still claims it or its process `proc` (MODSCAF3-1). The
    leftovers path guesses the process is NAME1; `crossarb` would otherwise
    strip crossarb1, cross_arbitrage's process, from the profiles, `tap`
    the exemption of tap1, a process with its own script, and `lag` the test
    and doc stubs of a streaming job named lag_backfill."""
    if (repo_root / REACTION_DIR / f"{job}.q").is_file():
        raise UqsError(
            f"no job file is named {name}, and {REACTION_DIR / f'{job}.q'} is a reaction "
            f"called {job} - remove it by that name: uqs job remove {job}"
        )
    from uqs.model.registry import NON_JOB_PIPELINES, vendored_procnames

    if proc in {p.procname for p in NON_JOB_PIPELINES} | vendored_procnames(repo_root):
        raise UqsError(
            f"no job file is named {name}, and {proc} is a process the stack runs that no job "
            "declares (model/registry.py's NON_JOB_PIPELINES, or the vendored TorQ stack) - "
            "it is not a scaffold's to remove"
        )
    for d in read_declarations(repo_root):
        claimed = {job, proc} & {d.name, d.procname}
        if claimed:
            raise UqsError(
                f"no job file is named {name}, and {sorted(claimed)[0]} is declared by job "
                f"{d.name} ({d.path.relative_to(repo_root)}), process {d.procname} - nothing "
                f"is left over: remove that job by its name, uqs job remove {d.name}"
            )


def untouched_test(path: Path, text: str) -> bool:
    """Whether the q test `path` is still the stub `templates.test_stub`
    wrote, with or without its contract driver. A written test that kept the
    stub's header read as a scaffold by its markers and was deleted
    (MODSCAF3-16), so the regenerated text is the proof. Its first line,
    naming what the suite tests, differs by job kind and is matched alone."""
    if path.parent != TEST_DIR or not path.name.startswith("test_"):
        return False
    job = path.stem.removeprefix("test_")
    ns = test_namespace(job)
    head, _, body = text.partition("\n")
    if not re.fullmatch(rf"/ test_{re.escape(job)}\.q - .+ \(\.{re.escape(ns)}\)\.", head):
        return False
    return any(
        body == test_stub(job, ns, "-", driver=driver).partition("\n")[2]
        for driver in (False, True)
    )


def _source_value(text: str, source: str, leaf: str) -> str | None:
    """What the source file `text` assigns to `leaf`: by its whole path, as
    a written file has it, or bare inside its `\\d` block."""
    ns = re.escape(f".qpipe.source.{source}.")
    found = re.search(rf"^(?:{ns})?{leaf}\s*:\s*(.+?)\s*$", text, re.MULTILINE)
    return found.group(1) if found else None


def untouched_source(text: str, source: str) -> bool:
    """Whether the source file `text` still holds the parts the scaffold
    regenerates from its declared columns: the placeholder fixture row, the
    guessed row key and the UTC zone. A source whose fixture was written
    still had its `query` stub, so it read as a scaffold and was deleted
    (MODSCAF3-16). A slice's value is the one thing the file does not
    record, so one symbol column may hold any single symbol."""
    names = re.fullmatch(r"(?:enlist\s*)?((?:`\w+)+)", _source_value(text, source, "columns") or "")
    types = re.fullmatch(r'(?:enlist\s*)?"([^"]*)"', _source_value(text, source, "types") or "")
    if not (names and types):
        return False
    cols = list(zip(names.group(1).strip("`").split("`"), types.group(1), strict=False))
    key = [TIME_COLUMN, *(c for c, t in cols if c != TIME_COLUMN and t == "s")]
    if _source_value(text, source, "row_key") != "`" + "`".join(key):
        return False
    if _source_value(text, source, "tz") != "`UTC" or len(cols) != len(types.group(1)):
        return False
    ns = re.escape(f".qpipe.source.{source}.")
    row = re.search(rf"^(?:{ns})?fixture:\{{\[\]\s*\(\[\] (.*?)\)\}}", text, re.M | re.S)
    if not row:
        return False
    given = [cell.partition(":enlist ") for cell in row.group(1).split("; ")]
    if [(c, sep) for c, sep, _ in given] != [(c, ":enlist ") for c, _ in cols]:
        return False
    odd = [
        (t, v) for (_, t), (_, _, v) in zip(cols, given, strict=True) if v not in fixture_values(t)
    ]
    return not odd or (
        len(odd) == 1 and odd[0][0] == "s" and bool(re.fullmatch(r"`\w+", odd[0][1]))
    )


#: A call into the source registry that READS a source by name - not
#: `define`, which makes one, nor the transport calls, which take a transport.
_SOURCE_CALL = r"\.qetl\.source\.(?!define\b|register_transport\b|transport_def\b)\w+\s*\[?\s*`"


def reads_source(text: str, source: str) -> bool | None:
    """Whether q `text` resolves `source` as a source: a declaration whose
    `source` names it, or a `.qetl.source` call taking it by name. A lone
    symbol - a config key spelling the name - is not one (MODSCAF3-4). None
    when a declaration here cannot be read without q, so the caller judges."""
    if re.search(_SOURCE_CALL + re.escape(source) + r"\b", text):
        return True
    try:
        calls = declaration_calls(text)
    except UqsError:
        return None
    return any(source in symbols(fields.get("source", "")) for _, _, fields in calls)


def refuse_written_job(repo_root: Path, job_file: Path, text: str, marker: str) -> None:
    """Refuse a job file that no longer reads as the scaffold's, saying which
    it is. One with no `marker` at all was told its marker was gone "but its
    description and note", which a job the tree ships never had, and a file git
    tracks was offered the override instead of `git rm` (ERRMSG3-16)."""
    why = (
        f"{job_file} has no {marker} marker left but its description and note, or a stub "
        "of it is written - it has been written"
        if marker in text
        else f"{job_file} carries no {marker} marker - it was written by hand or never scaffolded"
    )
    tracked = subprocess.run(
        ["git", "-C", str(repo_root), "ls-files", "--error-unmatch", str(job_file)],
        capture_output=True,
        check=False,
    )
    way = (
        "git tracks it: remove it by hand (`git rm`)"
        if tracked.returncode == 0
        else "Pass --override even-if-edited --reason REASON to remove it anyway"
    )
    raise UqsError(f"{why}, and uqs job remove only undoes a scaffold. {way}")
