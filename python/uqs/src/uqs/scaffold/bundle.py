"""`uqs job new ... --bundle DIR`: a scaffold written into a sidecar bundle.

A bundle (stack/bundles.py) is a folder of job files plus the tables.q and
catalog.q additions they need. Its jobs have the same shape as the tree's, so
they are scaffolded by the same planners - this module only changes WHERE the
plan lands, and WHAT the planners see.

WHAT THEY SEE. A planner reads the tree to refuse what would not load: a table
defined twice, a reaction on a dataset no worker fills, a subscription to a
table the plant does not carry. A bundle job is checked against the tree AND
its own bundle, so `tree_with` builds a scratch copy of what the planners read
and installs the bundle into it with the real installer. A second job in a
bundle then sees the first, exactly as the tree will once both are installed.

WHERE IT LANDS. `into_bundle` keeps the actions a bundle can carry - job
files, their tests, the table and the catalog entry - and drops the ones that
register a job with the TREE: test_stack_tables.q, the process docs,
profiles, the example script. Those describe the tree's own
jobs, and installing a bundle never writes them. The bundle's tests run
through `uv run python scripts/dev/bundle_suite.py DIR`, which installs that
bundle into a throwaway copy of the tree - wherever its folder is, where
tests/qrun/test_bundle_suites.py runs only those under sidecars/.
"""

from __future__ import annotations

import json
import re
import shutil
import tempfile
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

from uqs.paths import (
    CATALOG_FILE,
    ETL_DIR,
    PACKAGE_DIR,
    REACTION_DIR,
    SOURCE_DIR,
    STREAM_DIR,
    TABLES_FILE,
    TEST_DIR,
    TRANSFORM_DIR,
    WORKER_DIR,
    UqsError,
    repo_root,
)
from uqs.scaffold import profile
from uqs.scaffold.external import EXTERNAL_DIR, PY_TEST_DIR
from uqs.scaffold.plan import FileAction, ScaffoldPlan, WriteMode
from uqs.scaffold.write import flat_source
from uqs.stack import bundle_additions, bundles

#: Tree folders whose new files are a bundle's job files.
_JOB_DIRS = (SOURCE_DIR, WORKER_DIR, STREAM_DIR, REACTION_DIR)
#: ...and the q a bundle job carries: a streaming job's own transform joins its file.
_Q_DIRS = (*_JOB_DIRS, TRANSFORM_DIR)
#: The version a bundle's manifest starts at.
FIRST_VERSION = "0.1.0"


def _job_files(folder: Path) -> list[Path]:
    """The bundle's .q files that are jobs: not its additions, not its tests."""
    return [
        p
        for p in folder.rglob("*.q")
        if p.name not in bundle_additions.ADDITIONS and not p.name.startswith("test_")
    ]


@contextmanager
def tree_with(bundle_dir: Path, repo_root: Path) -> Iterator[Path]:
    """A scratch root holding what the planners read from `repo_root`, with
    the bundle at `bundle_dir` installed into it. Removed on exit.

    A bundle with no job files yet - a first scaffold - is not installed:
    there is nothing for a planner to see, and the installer refuses a bundle
    that declares no job.
    """
    with tempfile.TemporaryDirectory(prefix="uqs-bundle-view-") as tmp:
        root = Path(tmp)
        shutil.copytree(repo_root / ETL_DIR, root / ETL_DIR)
        (root / CATALOG_FILE).parent.mkdir(parents=True)
        shutil.copy2(repo_root / CATALOG_FILE, root / CATALOG_FILE)
        for rel in (bundles.OVERRIDES_FILE, PACKAGE_DIR / "process_overrides.csv"):
            override = repo_root / rel
            (root / rel).parent.mkdir(parents=True, exist_ok=True)
            if override.is_file():
                shutil.copy2(override, root / rel)
        if bundles.is_bundle(bundle_dir) and _job_files(bundle_dir):
            try:
                bundle = bundles.read_bundle(bundle_dir)
                bundles.install(bundles.plan(bundle, root), root)
            except bundles.BundleError as exc:
                raise UqsError(f"{bundle_dir} does not install into this tree: {exc}") from None
        yield root


def check_folder(bundle_dir: Path) -> None:
    """Refuse a folder that cannot become a bundle, before planning anything."""
    if bundles.is_bundle(bundle_dir):
        bundles.read_bundle(bundle_dir)  # a bad manifest is refused here
        return
    if bundle_dir.exists() and not bundle_dir.is_dir():
        raise UqsError(f"--bundle {bundle_dir} is a file, not a folder")
    # The name into_bundle writes into bundle.json: the folder's, resolved - a
    # symlink's target, `.` the current folder - not as typed (#2841).
    name = bundle_name(bundle_dir)
    if not bundles.NAME.fullmatch(name):
        raise UqsError(
            f"--bundle {bundle_dir}: a new bundle is named after its folder, and "
            f"{name!r} is not lower_snake_case"
        )


def bundle_name(bundle_dir: Path) -> str:
    """The name a new bundle at `bundle_dir` takes: its resolved folder's."""
    return bundle_dir.resolve().name


def into_bundle(plan: ScaffoldPlan, bundle_dir: Path) -> ScaffoldPlan:
    """`plan`, written into the bundle at `bundle_dir` instead of the tree.

    Paths in the result are `bundle_dir`'s, as given: apply it against the
    directory that path is relative to.
    """
    named_as_tests = sorted(
        a.path.name
        for a in plan.actions
        if a.mode is WriteMode.CREATE
        and a.path.parent in _JOB_DIRS
        and a.path.name.startswith("test_")
    )
    if named_as_tests:
        # The installer reads every test_*.q in a bundle as a test, so a job
        # file so named would be written and then never install (#1583).
        raise UqsError(
            f"a bundle cannot hold a job file named {', '.join(named_as_tests)}: "
            "every test_*.q in a bundle is read as a test - pick a name not starting test_"
        )
    actions: list[FileAction] = []
    if not bundles.is_bundle(bundle_dir):
        manifest = {"name": bundle_name(bundle_dir), "version": FIRST_VERSION}
        actions.append(FileAction(bundle_dir / bundles.MANIFEST, json.dumps(manifest) + "\n"))
    dropped: list[Path] = []
    for action in plan.actions:
        target = _destination(action, bundle_dir)
        if target is not None and action.path.suffix == ".py":
            # An external feed's publisher, its feed module and their test: a
            # bundle carries its connectors (#1776), installed with its q. The
            # test runs beside the installed copies (scripts/dev/bundle_suite.py),
            # where the streamer is a top-level module, not uqs.external's.
            action = FileAction(action.path, connector_text(action.body), action.mode)
        elif target is not None and action.path.parent in _Q_DIRS and action.path.suffix == ".q":
            # Written fully qualified, as apply_plan writes it into src/: the
            # bundle's path no longer says src/, and installing copies it there
            # verbatim, so `\d .qpipe.job.<name>` would fail nested-contexts
            # in both places (#2502).
            action = FileAction(action.path, flat_source(action.body, repo_root()), action.mode)
        if target is None:
            dropped.append(action.path)
            continue
        created = {a.path: i for i, a in enumerate(actions) if a.mode is WriteMode.CREATE}
        if (action.mode is WriteMode.APPEND or action.path.parent == TRANSFORM_DIR) and (
            target in created
        ):
            # A later append to a file this plan creates joins that create:
            # two creates of one path would leave only the second (#1569). So
            # does a streaming job's own transform file: a bundle holds job
            # files only, and installs them before the tree's workers (#3204).
            # The transform goes FIRST: the job's define refuses a transform
            # not yet registered, so after it the tree stopped loading (#3348).
            first = actions[created[target]]
            if action.path.parent == TRANSFORM_DIR:
                body = action.body.rstrip("\n") + "\n" + first.body
            else:
                body = first.body.rstrip("\n") + "\n" + action.body
            actions[created[target]] = FileAction(target, body)
        elif action.mode is WriteMode.CREATE and target in created:
            raise UqsError(f"this scaffold would create {target} more than once")
        elif action.mode is WriteMode.APPEND and not target.is_file():
            # The bundle's first table or catalog entry makes the file.
            actions.append(FileAction(target, action.body.lstrip("\n")))
        else:
            actions.append(FileAction(target, action.body, action.mode))
    renamed = {str(TABLES_FILE): str(bundle_dir / bundle_additions.TABLES),
               str(CATALOG_FILE): str(bundle_dir / bundle_additions.CATALOG)}  # fmt: skip
    notes = []
    for note in plan.notes:
        if any(str(p) in note for p in dropped):
            continue
        if m := profile.NO_CHOICE.match(note):
            note = profile.bundle_route(m[1])
        if ".qcat.hidden" in note:
            # The installer refuses a bundle table its catalog.q leaves out.
            note = note.split(" - or,")[0] + " - a bundle describes every table it defines"
            note = note.replace(" (or swap that for a querypolicy.csv row)", "")
        for old, new in renamed.items():
            note = note.replace(old, new)
        note = note.replace(f"{EXTERNAL_DIR}/", f"{bundle_dir}/")
        notes.append(note)
    if dropped:
        notes.append(
            "not written - they register a job with the tree, which installing a bundle "
            f"never does: {', '.join(sorted({str(p) for p in dropped}))}"
        )
    notes.append(
        f"see what installing it would do: uqs job install {bundle_dir} --dry-run; "
        f"its tests run with: uv run python scripts/dev/bundle_suite.py {bundle_dir}"
    )
    return ScaffoldPlan(plan.name, actions, notes)


def connector_text(body: str) -> str:
    """A scaffolded connector file as a bundle holds it: what it imported from
    uqs.external, where the tree's own connectors live, it imports from beside
    itself."""
    return re.sub(r"^from uqs\.external import (\w+_streamer)$", r"import \1", body, flags=re.M)


def _destination(action: FileAction, bundle_dir: Path) -> Path | None:
    """Where in the bundle `action` goes, or None when a bundle carries no such thing."""
    path = action.path
    if path.suffix == ".py" and str(path.parent) in (EXTERNAL_DIR, PY_TEST_DIR):
        return bundle_dir / path.name
    if action.mode is WriteMode.CREATE and path.parent in (*_Q_DIRS, TEST_DIR):
        return bundle_dir / path.name
    if path == TABLES_FILE:
        return bundle_dir / bundle_additions.TABLES
    if path == CATALOG_FILE:
        return bundle_dir / bundle_additions.CATALOG
    return None
