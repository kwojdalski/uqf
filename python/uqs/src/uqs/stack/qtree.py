"""The flattened q tree a `q_tree="flattened"` runtime's processes load.

A kdb+ older than 5.0 cannot load a nested `\\d` context (PeachQ v0.92 and
KDB-X 5 both can). scripts/portable/flatten_contexts.py (#856) rewrites q
so it needs none, and deploy/portable.py already runs it over a release's
staged copy. This runs the same converter for a local runtime: over a COPY of
`src/` and `scripts/` - installed bundle jobs included, since `uqs runtime
prepare` puts them under `src/etl/` - written to `<data dir>/qtree`, which
UQF_ROOT, UQF_SCRIPTS and the service layers then name (stack/env.py). The
checkout and the vendored TorQ trees are never written.

A tree is published only once it is proven:

  - every q file converts with certainty, or nothing is written and the
    refusals are named, file and line;
  - the copy loads `src/init.q` and `src/etl/init.q` on the runtime's own
    interpreter and prints SENTINEL. q exits 0 whatever happened while it
    loaded, so the sentinel is the proof, never the exit code;
  - it is built beside the published tree and swapped in by rename, so a
    failed preparation leaves the previous tree - and the processes that
    loaded it - exactly as they were.

What was converted is in REPORT beside the tree; a refusal is in FAILED. An
unchanged source (FINGERPRINT over every copied file and the converter) reuses
the published tree, so a `stop` or `status` does not convert again.

In a git checkout the copied files are the ones git carries - tracked, or
untracked and not ignored, as an installed bundle job is - so an ignored
scripts/output (a former data directory, gigabytes of HDB) is neither copied
nor hashed on every start (STACK3-10). A release has no .git and nothing
ignored in it, so every file under COPIED is taken.
"""

from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import shutil
import subprocess
import sys
from collections.abc import Mapping
from pathlib import Path
from types import ModuleType

from uqs.interpreter import (
    KDBX,
    loads_nested_contexts,
    nested_contexts_problem,
    q_command,
    q_impl,
    q_interpreter,
    q_version,
)
from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths
from uqs.qsaid import said as q_said
from uqs.stack import converted

log = get_logger()

CONVERTER = Path("scripts") / "portable" / "flatten_contexts.py"
#: What the tree copies from the checkout; every other top-level entry is
#: linked, so a path a process builds from UQF_ROOT still finds it.
COPIED = ("src", "scripts")
#: Never copied, and never linked: Python tests, caches, and the runtimes'
#: own output, which holds this tree.
SKIPPED_DIRS = frozenset({"__pycache__", ".pytest_cache", "tests"})
UNLINKED = frozenset({*COPIED, "output", ".git", ".venv", "node_modules", ".claude"})
#: What kdb+ version the converter flattens for: 4.0's rule, no nested
#: contexts, is PeachQ's.
Q_TARGET = "4.0"
TREE = "qtree"
REPORT = "qtree.json"
FAILED = "qtree-failed.json"
SENTINEL = "UQS_QTREE_LOADED"
#: How many refusals an error lists before saying how many more.
SHOWN = 10
#: Loads what every pipeline process loads, then says so. Unprotected, so a
#: failure stops it before the sentinel with the interpreter's own report of
#: where - the file and line - which is what an operator needs to see.
PROBE = f'system"l src/init.q";\nsystem"l src/etl/init.q";\n-1 "{SENTINEL}";\nexit 0\n'
PROBE_TIMEOUT = 300.0
#: The schema the probe loads against (see probe).
VENDORED_SCHEMA = Path("lib") / "torq-finance-starter-pack" / "database.q"


def is_flattened(paths: UqsPaths) -> bool:
    """Whether this runtime's processes load a tree flattened HERE. Not for a
    release whose q was converted when it was built (#936): it already is, and
    loads its packaged code as shipped - converting it again would be work, and
    a second copy of q to trust."""
    return (
        paths.runtime_declaration.q_tree == "flattened"
        and converted.recorded_target(paths.repo_root) is None
    )


def refuse_unloadable(paths: UqsPaths, env: Mapping[str, str]) -> None:
    """Refuse to start a stack whose q cannot load the tree it is given (#882).

    The tree as written uses nested working contexts. A KDB-X runtime loading
    it, on a q older than 5.0, would start processes that die on the first
    nested `\\d` with the failure only in their logs - the same q that deploy's
    preflight refuses. A flattened runtime loads a converted tree, and PeachQ
    (v0.92) loads nested contexts, so neither is asked here. Nor is an
    unanswered version: no evidence, no refusal. `env` is the runtime's own
    (stack/env.with_interpreter): this module cannot import it, env importing
    this one.

    A release converted at build time is the exception, on its evidence rather
    than its runtime's q_tree (#936): stack/converted.recognise checks the
    manifest's record and every q file's integrity, and refuses - by name -
    a record that does not hold."""
    if is_flattened(paths) or q_impl(env) != KDBX:
        return
    q = q_interpreter(env)
    if q is None:
        return  # torq.sh refuses a missing q itself, in its own words
    version = q_version(str(q))
    if loads_nested_contexts(KDBX, version) is False:
        evidence = converted.recognise(paths.repo_root, version, env)
        if evidence is not None:
            log.info(
                "release {} was converted for kdb+ {}: {} q file(s) verified{}",
                evidence.release,
                evidence.q,
                evidence.checked,
                " - started under its deployment's override" if evidence.override else "",
            )
            return
        raise UqsError(
            nested_contexts_problem(
                f"{q_command(env)} ({q})",
                version,
                "set QCMD to KDB-X 5.0 or later, or start a runtime whose q_tree is "
                "flattened. Nothing was started",
            )
        )


def tree_dir(paths: UqsPaths) -> Path:
    return paths.torqdata / TREE


def code_root(paths: UqsPaths) -> Path:
    """What UQF_ROOT names for this runtime: the checkout, or its tree."""
    return tree_dir(paths) if is_flattened(paths) else paths.repo_root


def converter(root: Path) -> ModuleType:
    """The converter of the tree being prepared, loaded by path."""
    path = root / CONVERTER
    if not path.is_file():
        raise UqsError(f"no {CONVERTER} in {root} - it converts the q tree for PeachQ")
    spec = importlib.util.spec_from_file_location("flatten_contexts", path)
    if spec is None or spec.loader is None:  # pragma: no cover - a broken checkout
        raise UqsError(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules.setdefault("flatten_contexts", module)
    # No __pycache__ beside it: preparing a tree never writes the checkout.
    written, sys.dont_write_bytecode = sys.dont_write_bytecode, True
    try:
        spec.loader.exec_module(module)
    finally:
        sys.dont_write_bytecode = written
    return module


def _carried(root: Path) -> list[Path] | None:
    """The files under COPIED that git carries - tracked, or untracked and not
    ignored - or None where `root` is no git checkout (a release)."""
    if not (root / ".git").exists():
        return None
    # A hook's GIT_DIR would point git at another repository than `root`.
    env = {k: v for k, v in os.environ.items() if k not in ("GIT_DIR", "GIT_WORK_TREE")}
    try:
        done = subprocess.run(
            ["git", "-C", str(root), "ls-files", "-z", "--cached", "--others",
             "--exclude-standard", "--", *COPIED],
            env=env, capture_output=True, text=True, errors="surrogateescape",
            timeout=60, check=False,
        )  # fmt: skip
    except OSError, subprocess.TimeoutExpired:
        return None
    if done.returncode != 0:
        return None
    return [root / rel for rel in done.stdout.split("\0") if rel]


def sources(root: Path) -> dict[str, Path]:
    """Every file the tree copies, by its path relative to `root`."""
    carried = _carried(root)
    if carried is None:
        carried = [path for top in COPIED for path in (root / top).rglob("*")]
    found: dict[str, Path] = {}
    for path in sorted(carried):
        rel = path.relative_to(root)
        if path.is_file() and not SKIPPED_DIRS & set(rel.parts) and path.suffix != ".pyc":
            found[rel.as_posix()] = path
    return found


def fingerprint(root: Path, files: Mapping[str, Path]) -> str:
    digest = hashlib.sha256()
    for rel in sorted({*files, CONVERTER.as_posix()}):
        try:
            name = rel.encode()
        except UnicodeEncodeError:  # git listed a name that is not UTF-8
            shown = rel.encode("utf-8", "replace").decode()
            raise UqsError(f"{shown}: a file name that is not UTF-8 - rename it") from None
        digest.update(name + b"\0" + (root / rel).read_bytes() + b"\0")
    return digest.hexdigest()


def convert(root: Path, texts: Mapping[str, str]) -> dict[str, str]:
    """Each q file of `texts` (relative path -> source) as the tree holds it.

    Every file is read before any is converted, so a definition in one informs
    the others. Refused - writing nothing - when any place cannot be converted
    with certainty, naming each."""
    fc = converter(root)
    conv = fc.Converter(Q_TARGET, False)
    qfiles = sorted(f for f in texts if f.endswith(".q"))
    for f in qfiles:
        conv.collect(f, texts[f])
    conv.propagate()
    results = [conv.convert(f, texts[f]) for f in qfiles]
    refusals = [x for r in results for x in r.refusals]
    if refusals:
        lines = [f"  {x.path}:{x.line}:{x.col + 1} {x.code}: {x.reason}" for x in refusals]
        more = f"\n  ... and {len(lines) - SHOWN} more" if len(lines) > SHOWN else ""
        raise UqsError(
            f"{len(refusals)} place(s) in the q tree cannot be converted for PeachQ with "
            "certainty, so no tree was prepared:\n" + "\n".join(lines[:SHOWN]) + more
        )
    return {r.path: (r.output if r.action == "transformed" else texts[r.path]) for r in results}


def check(root: Path, extra: Mapping[str, str] | None = None) -> dict[str, int]:
    """Convert the tree, plus `extra` (relative path -> q) placed in it, in
    memory - for a dry run, which writes nothing. Raises as convert does."""
    texts = {
        rel: p.read_text(encoding="utf-8") for rel, p in sources(root).items() if rel.endswith(".q")
    }
    texts.update(extra or {})
    out = convert(root, texts)
    return {"q_files": len(out), "transformed": sum(out[f] != texts[f] for f in out)}


def probe(tree: Path, qcmd: str, env: Mapping[str, str], timeout: float = PROBE_TIMEOUT) -> None:
    """Load the tree as a pipeline process does, on `qcmd`; refuse unless it
    prints SENTINEL. Run from the tree, as every loader here is.

    Against the vendored starter pack's schema when the tree has it, not
    $TORQAPPHOME's: the probe proves the CONVERSION, which loads every
    declaration, and a managed schema without the demo's tables cannot load
    them all by design. Each process checks its own jobs against the
    deployment's schema when it starts (src/etl/core/declaration_load.q, #902)."""
    script = tree / ".uqs_qtree_probe.q"
    script.write_text(PROBE)
    if (tree / VENDORED_SCHEMA).is_file():
        env = {k: v for k, v in env.items() if k != "TORQAPPHOME"}
    try:
        r = subprocess.run(
            [qcmd, script.name, "-q"],
            cwd=tree,
            stdin=subprocess.DEVNULL,
            env=dict(env),
            capture_output=True,
            text=True,
            errors="replace",
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired:
        raise UqsError(f"the converted q tree did not load on {qcmd} within {timeout:g}s") from None
    except OSError as exc:
        raise UqsError(f"cannot run {qcmd} to check the converted q tree: {exc}") from None
    finally:
        script.unlink(missing_ok=True)
    if SENTINEL not in r.stdout.splitlines():
        text = q_said(r.stderr or r.stdout, keep=8, sep="\n") or "(nothing)"
        raise UqsError(
            f"the converted q tree does not load on {qcmd} (exit {r.returncode}, and no "
            f"{SENTINEL}):\n{text}"
        )


def _write(
    staging: Path, root: Path, files: Mapping[str, Path], converted: Mapping[str, str]
) -> None:
    for rel, src in files.items():
        dest = staging / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        if rel in converted:
            dest.write_text(converted[rel], encoding="utf-8")
        else:
            shutil.copy2(src, dest)
    for entry in sorted(root.iterdir()):
        if entry.name not in UNLINKED:
            (staging / entry.name).symlink_to(entry)


def _published(paths: UqsPaths, fp: str, qcmd: str | None = None) -> bool:
    """Whether the published tree is built from `fp` - and, given `qcmd`, was
    proven on that interpreter: a tree loaded on another q is not proof."""
    report = paths.torqdata / REPORT
    if not tree_dir(paths).is_dir() or not report.is_file():
        return False
    try:
        said = json.loads(report.read_text())
    except ValueError:
        return False
    return said.get("fingerprint") == fp and (qcmd is None or said.get("interpreter") == qcmd)


def is_current(paths: UqsPaths, qcmd: str) -> bool:
    """Whether the published tree is the one `prepare` would publish now on
    `qcmd`: a start that would write nothing to it (a rehearsal's check,
    #1902). A tree proven on another q is not current (STACKB-9): `prepare`
    would probe it again, and a rehearsal must not."""
    root = paths.repo_root
    return _published(paths, fingerprint(root, sources(root)), qcmd)


def prepare(paths: UqsPaths, qcmd: str, env: Mapping[str, str]) -> Path:
    """The runtime's tree, converted, proven on `qcmd` and published - or the
    published one, when nothing it is built from has changed."""
    root = paths.repo_root
    files = sources(root)
    fp = fingerprint(root, files)
    tree = tree_dir(paths)
    if _published(paths, fp, qcmd):
        return tree
    paths.torqdata.mkdir(parents=True, exist_ok=True)
    failed = paths.torqdata / FAILED
    staging = paths.torqdata / f"{TREE}.staging"
    shutil.rmtree(staging, ignore_errors=True)
    log.info("converting the q tree for {} into {}", paths.runtime, tree)
    try:
        texts = {
            rel: p.read_text(encoding="utf-8") for rel, p in files.items() if rel.endswith(".q")
        }
        converted = convert(root, texts)
        _write(staging, root, files, converted)
        probe(staging, qcmd, env)
    except UqsError as exc:
        shutil.rmtree(staging, ignore_errors=True)
        failed.write_text(json.dumps({"fingerprint": fp, "error": str(exc)}, indent=2) + "\n")
        raise
    old = paths.torqdata / f"{TREE}.old"
    shutil.rmtree(old, ignore_errors=True)
    if tree.exists():
        tree.rename(old)
    staging.rename(tree)
    shutil.rmtree(old, ignore_errors=True)
    report = {
        "fingerprint": fp,
        "q_target": Q_TARGET,
        "interpreter": qcmd,
        "files": len(files),
        "q_files": len(converted),
        "transformed": sorted(f for f in converted if converted[f] != texts[f]),
        "loaded": SENTINEL,
    }
    (paths.torqdata / REPORT).write_text(json.dumps(report, indent=2) + "\n")
    failed.unlink(missing_ok=True)
    log.info("q tree ready: {} of {} q files converted", len(report["transformed"]), len(converted))
    return tree
