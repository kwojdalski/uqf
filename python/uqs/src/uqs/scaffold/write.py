"""Applying a scaffold plan: writing its files, and placing each appended line.

Split from scaffold/jobs.py when it crossed the 400-line threshold this package
holds its modules to - the seam `scaffold/plan.py` already names: jobs.py BUILDS
a plan, this APPLIES one. The two change for different reasons - a new kind of
job there, a new file with its own idea of where an appended line goes here.
"""

from __future__ import annotations

import hashlib
import importlib.util
import os
import sys
from pathlib import Path

from uqs import paths
from uqs.model.declarations import read_declarations, read_file_text
from uqs.model.jobs import SCAFFOLD_MARKER
from uqs.model.load_plan import facts, read_facts
from uqs.model.registry import refuse_taken
from uqs.paths import (
    ETL_DIR,
    STACK_TABLES_LIST,
    STACK_TABLES_TEST,
    STREAM_DIR,
    WORKER_DIR,
    UqsError,
)
from uqs.scaffold import profile
from uqs.scaffold.docs import SHOWCASE_PAGE, with_card
from uqs.scaffold.plan import FileAction, ScaffoldPlan, WriteMode

CONVERTER = Path("scripts") / "portable" / "flatten_contexts.py"


def flat_source(text: str, repo_root: Path) -> str:
    """A scaffolded src/ file with no `\\d` more than a root switch (#1411).

    The templates write a job as `\\d .qpipe.job.<name>` and bare names, which is
    how it reads; this tree keeps no q with a context two levels deep, so the
    file is written the way every other declaration in src/ is: each name fully
    qualified from the root. The repository's own converter does it - the same
    lexer that wrote the rest of the tree - so a template cannot disagree with
    it. The tree being written to may be a partial copy without the converter, so
    the one uqs itself was installed from is the fallback.
    """
    path = next(
        (p for p in (repo_root / CONVERTER, paths.repo_root() / CONVERTER) if p.is_file()), None
    )
    if "\\d ." not in text or path is None:
        return text
    # Named by the converter's own path and registered fresh each call: its
    # dataclasses resolve through sys.modules while it executes, and a name
    # shared across trees kept the first tree's converter for every later one
    # in the same process (#1601).
    resolved = path.resolve()
    name = "flatten_contexts_scaffold_" + hashlib.sha1(str(resolved).encode()).hexdigest()[:12]
    spec = importlib.util.spec_from_file_location(name, resolved)
    if spec is None or spec.loader is None:  # pragma: no cover - a broken checkout
        return text
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    converter = module.Converter("4.0", False)
    converter.collect("scaffold.q", text)
    converter.propagate()
    result = converter.convert("scaffold.q", text)
    if result.refusals:
        raise UqsError(
            "the scaffolded file cannot be written with fully qualified names: "
            + "; ".join(f"line {r.line}: {r.reason}" for r in result.refusals)
        )
    return result.output


def apply_plan(plan: ScaffoldPlan, repo_root: Path) -> list[Path]:
    """Write a plan, or refuse the whole thing.

    Every file's resulting content is computed BEFORE anything is written (see
    `prepare`). A write that fails part way is undone.
    """
    contents, created = prepare(plan, repo_root)
    _write_all(contents, created, repo_root)
    return [action.path for action in plan.actions]


def check_plan(plan: ScaffoldPlan, repo_root: Path) -> None:
    """Every refusal that reads only the plan and the tree it is planned
    against: a filename too long, a job name or procname taken, a transform
    registered twice. `plan`'s paths are the TREE's: a --bundle scaffold runs
    this on its plan before it is redirected into the bundle, against the
    planning root (the tree with the bundle installed), so a bundle job is
    judged by the same rules as a tree one (#2824, #2836)."""
    _check_filenames(plan)
    _check_processes(plan, repo_root)
    _check_transforms(plan, repo_root)


def _collision(target: Path) -> str:
    """What to do about a file a scaffold would create that exists already.
    Removal is offered only for another scaffold's file: the one in the way is
    often shipped code - the catalog suite, the Kafka connector (#3402)."""
    if target.is_file() and SCAFFOLD_MARKER in target.read_text(errors="replace"):
        return "pick another name, or undo the scaffold that wrote it with `uqs job remove`"
    return "pick another name"


def prepare(plan: ScaffoldPlan, repo_root: Path) -> tuple[dict[Path, str], set[Path]]:
    """Every file `plan` would write, with its resulting content - or the
    refusal. Writes nothing, so --dry-run runs it too: a dry run that printed a
    plan the real run then refused told the author to run it again (#2827).

    A scaffold that created three files and then refused the fourth would leave
    a tree that neither loads nor reverts cleanly, and the half of it that did
    land registers itself on load. An append can refuse on what its file holds
    (a profile it cannot read, a list it cannot find), so existence alone
    is not enough to check (#1568).
    """
    check_plan(plan, repo_root)
    contents: dict[Path, str] = {}
    created: set[Path] = set()
    for action in plan.actions:
        target = repo_root / action.path
        match action.mode:
            case WriteMode.CREATE:
                if target in contents or target.exists():
                    raise UqsError(f"{action.path} already exists - {_collision(target)}")
                is_src = action.path.parts[:1] == ("src",) and action.path.suffix == ".q"
                contents[target] = flat_source(action.body, repo_root) if is_src else action.body
                created.add(target)
            case WriteMode.APPEND:
                if target not in contents and not target.is_file():
                    raise UqsError(
                        f"{action.path} does not exist, so there is nothing to append to"
                    )
                existing = contents[target] if target in contents else target.read_text()
                contents[target] = _appended(existing, action)
            case _:  # pragma: no cover - unreachable while WriteMode has two members
                # Named rather than folded into the append branch, which is
                # what the old `else` did: a third mode added later would have
                # been silently appended instead of refused.
                raise UqsError(f"unknown write mode {action.mode!r} for {action.path}")

    return contents, created


def _write_all(contents: dict[Path, str], created: set[Path], repo_root: Path) -> None:
    """Write every file in `contents`, or, if one write fails, put back the
    ones already written: files this plan created are removed (with any
    folders made for them), appended files get their old text back."""
    originals = {t: t.read_bytes() for t in contents if t not in created}
    made_dirs: list[Path] = []
    done: list[Path] = []
    try:
        for target, text in contents.items():
            missing = [p for p in [target.parent, *target.parent.parents] if not p.exists()]
            target.parent.mkdir(parents=True, exist_ok=True)
            made_dirs.extend(reversed(missing))
            done.append(target)
            target.write_text(text)
    except BaseException:
        for target in done:
            if target in created:
                # lexists, not unlink(missing_ok=True): a path the filesystem
                # refused (a name too long) raises again on unlink (#2507).
                if os.path.lexists(target):
                    target.unlink()
            elif target.read_bytes() != originals[target]:
                # An open refused before truncation leaves the file unchanged
                # (and may still refuse writes). Restore only changed bytes.
                target.write_bytes(originals[target])
        for folder in reversed(made_dirs):
            if folder.is_dir() and folder != repo_root and not any(folder.iterdir()):
                folder.rmdir()
        raise


#: The longest filename, in bytes, the filesystems this runs on take.
MAX_FILENAME = 255


def _check_filenames(plan: ScaffoldPlan) -> None:
    """Refuse a file the filesystem would refuse, before anything is written.

    A name passes the identifier pattern at any length, and becomes a filename
    with a prefix and a suffix (`test_<name>.q`); one past the limit failed the
    write part way, with a traceback, instead of being refused (#2507).
    """
    for action in plan.actions:
        name = action.path.name
        if len(name.encode()) > MAX_FILENAME:
            raise UqsError(
                f"{name[:40]}... would be a {len(name.encode())}-byte filename, over the "
                f"{MAX_FILENAME} a filesystem takes - pick a shorter name"
            )


def _check_processes(plan: ScaffoldPlan, repo_root: Path) -> None:
    """Refuse a job whose process another job already runs (#1572), or whose
    name another job already has (#2500).

    One process runs one job: the tree refuses to load with two claiming the
    same procname, so the clash is caught here, before any file is written,
    rather than by the load or the registry after it. Job names share one
    namespace, `.qpipe.job.<name>`, across kinds: a streaming job named like a
    bounded worker has no file of its name to clash with, and `.qetl.job.*.define`
    refuses it only when the tree next loads. The rule itself is
    model/registry.py's `refuse_taken`, which the bundle installer asks too.
    """
    new = [
        d
        for a in plan.actions
        if a.mode is WriteMode.CREATE
        and a.path.suffix == ".q"
        and a.path.parent in (STREAM_DIR, WORKER_DIR)
        for d in read_file_text(a.body, a.path)
    ]
    if not new:
        return
    refuse_taken(new, read_declarations(repo_root), repo_root)


def _check_transforms(plan: ScaffoldPlan, repo_root: Path) -> None:
    """Refuse a plan registering a transform the tree already registers (#2499).

    A scaffold derives its transforms' names from the job's or the source's
    (`<job>_passthrough`, `<job>_from_<src>`, `<src>_passthrough`), and
    `.qetl.transform.define` upserts: the new file would silently replace an
    existing job's transform in every process. Read with the load plan's own
    scan, which refuses the same duplicate once it is on disk.
    """
    new = {
        a.path.as_posix(): a.body
        for a in plan.actions
        if a.mode is WriteMode.CREATE and a.path.suffix == ".q" and a.path.parent.parent == ETL_DIR
    }
    if not new:
        return
    registered: dict[str, str] = {}
    for f in read_facts(repo_root):
        for key in f.registers:
            registered.setdefault(key, f.path)
    for rel, body in new.items():
        for key in sorted(k for k in facts(rel, body).registers if k.startswith("transform:")):
            if key in registered:
                name = key.split(":", 1)[1]
                raise UqsError(
                    f"{rel} would register transform {name}, which {registered[key]} already "
                    "registers - q keeps one silently, so the existing job would run the new "
                    "one. Pick another name (the transform's is derived from the job's, or "
                    "from a reused source's)"
                )
            registered[key] = rel


def _appended(existing: str, action: FileAction) -> str:
    """`existing` with the action's body added where that file wants it.

    Some files take their content somewhere other than the end, and refuse
    rather than guess when they do not look the way this expects - appending to
    the end would be syntactically valid and register nothing.

    test_stack_tables.q: the table belongs at the end of the `expected` list.

    The Showcase page: a card belongs at the end of its section - see
    scaffold/docs.py's with_card.
    """
    if action.path == STACK_TABLES_TEST:
        return _with_expected_table(existing, action.body)
    if action.path in (profile.PROFILES_FILE, profile.UNPROFILED_FILE):
        return profile.apply(existing, action)
    if action.path == SHOWCASE_PAGE:
        return with_card(existing, action.body, action.anchor)
    return existing.rstrip("\n") + "\n" + action.body


def _with_expected_table(existing: str, entry: str) -> str:
    """`test_stack_tables.q` with `entry` added to its `expected:` list.

    One line of backtick symbols with no terminator, so the entry goes at its
    end. Refusals rather than guesses: exactly one `expected:` line, and
    the table not already on it - a name the q file already defines means the
    scaffold would be redefining someone else's table.
    """
    lines = existing.splitlines(keepends=True)
    found = [i for i, line in enumerate(lines) if line.startswith(f"{STACK_TABLES_LIST}:")]
    if len(found) != 1:
        raise UqsError(
            f"{STACK_TABLES_TEST} has {len(found)} lines starting "
            f"`{STACK_TABLES_LIST}:`, expected 1 - "
            "this scaffold cannot tell where a table goes, so add it by hand"
        )
    index = found[0]
    line = lines[index].rstrip("\n").rstrip()
    listed = line.removeprefix(f"{STACK_TABLES_LIST}:").split("`")
    if entry.lstrip("`") in listed:
        raise UqsError(
            f"{entry} is already in {STACK_TABLES_TEST}'s expected list - "
            "that table exists, so pick another name"
        )
    lines[index] = line + entry + "\n"
    return "".join(lines)
