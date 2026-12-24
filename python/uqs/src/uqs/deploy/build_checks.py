"""What `uqs deploy build` refuses before it packages anything (#3182).

Split from deploy/build.py so `deploy build --dry-run` runs the very checks a
build makes - a bundle that does not resolve, a malformed --python, a dirty
tree, a --python-component, --frontend or --kfk-home that does not fit, a block another
runtime owns - rather than naming the composition and checking none of them.
"""

from __future__ import annotations

import subprocess
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path

from uqs.deploy import foreign_blocks, frontend, kafka, portable, python_runtime
from uqs.deploy.artifact import ReleaseError, Target
from uqs.deploy.payload import (
    Runner,
    check_output_dir,
    default_python,
    dirty_under,
    revision,
    tracked_files,
    untracked_in_wheels,
)


@dataclass(frozen=True)
class Checked:
    """What the checks read, which the build goes on with."""

    members: list
    rev: str
    dirty: bool
    target: Target
    carried: python_runtime.PythonRuntime | None
    front: frontend.Selected
    files: list[str]


def checked(
    root: Path,
    runtime: str,
    bundles: Sequence[str] = (),
    *,
    arch: str = "x86_64",
    python: str | None = None,
    allow_dirty: bool = False,
    q_target: str | None = None,
    python_runtime_file: Path | str | None = None,
    frontend_dist: Path | str | None = None,
    kafka_home: Path | str | None = None,
    output_dir: Path | str | None = None,
    runner: Runner = subprocess.run,
) -> Checked:
    """Every refusal a build makes before packaging, as a ReleaseError; nothing is written."""
    if output_dir is not None:
        check_output_dir(Path(output_dir))
    members = composition_members(runtime, root, bundles)
    if python is not None:
        python_runtime.check_version(python, default_python(root))
    if q_target is not None and q_target not in portable.Q_TARGETS:
        # refused here, not after the bundles are staged (#3396 CLIB3-6)
        raise ReleaseError(
            "arguments", f"--q-version {q_target!r} must be one of {', '.join(portable.Q_TARGETS)}"
        )
    if kafka_home is not None:  # what kafka.select packages, checked without the copy
        kafka.checked(kafka_home, arch, runner)
    rev, dirty = revision(root, runner)
    # A bundle's folder (sidecars/, or one outside the tree) is packaged but is not
    # under payload.ALLOWLIST, so `revision` never sees an edit to it (D01).
    dirty = dirty or any(dirty_under(m.bundle.root, runner) for m in members)
    if dirty and not allow_dirty:
        why = (
            "the tree has uncommitted changes, or a bundle folder holds an ignored file the "
            "installer would take - commit or move them out, or --override allow-dirty --reason R"
        )
        raise ReleaseError("package", why)
    # The wheels are built from the working tree, untracked and gitignored files and all (J01)
    extra = untracked_in_wheels(root, runner)
    if extra and not allow_dirty:
        raise ReleaseError(
            "package",
            f"files git does not track would ship in the Python wheels: {', '.join(extra)} - "
            "uv_build packs them even when gitignored; remove or move them, or "
            "--override allow-dirty --reason R",
        )
    dirty = dirty or bool(extra)
    target = Target(os="linux", arch=arch, python=python or default_python(root), q=q_target)
    carried = python_runtime.for_release(python_runtime_file, target.as_dict())
    front = frontend.select(frontend_dist)
    files = tracked_files(root, runner)
    # a tracked file deleted but not committed (an allow-dirty build): refused
    # here, before any wheel is fetched, not as a traceback when it is packed
    gone = [f for f in files if not (root / f).exists() and not (root / f).is_symlink()]
    if gone:
        more = f" and {len(gone) - 5} more" if len(gone) > 5 else ""
        raise ReleaseError(
            "package",
            f"tracked file(s) deleted from the working tree: {', '.join(gone[:5])}{more} - "
            "commit the deletion or restore them",
        )
    # push refuses any archive member that is not a regular file, so a tracked
    # symlink would build an artifact no server accepts
    links = [f for f in files if (root / f).is_symlink()]
    if links:
        raise ReleaseError(
            "package",
            f"tracked symlink(s) {', '.join(links[:5])} - a release carries regular files "
            "only: commit the file it points at in its place",
        )
    foreign_blocks.refuse(root, files, runtime, {m.bundle.name for m in members})
    return Checked(members, rev, dirty, target, carried, front, files)


def composition_members(runtime: str, root: Path, bundles: Sequence[str] = ()) -> list:
    """`runtime`'s bundles, declared and explicit, or the refusal as a
    ReleaseError - before anything is copied or built. A bundle whose install
    was stopped part-way in the checkout is refused too (STACKA3-3)."""
    from uqs.model.runtime_members import half_installed
    from uqs.stack import runtime_bundles
    from uqs.stack.bundle_blocks import BundleError
    from uqs.stack.bundles import read_ledger

    try:
        if why := half_installed(read_ledger(root)):
            raise BundleError(why)
        return runtime_bundles.resolve(runtime, root, [Path(b) for b in bundles])
    except BundleError as exc:
        raise ReleaseError("bundle", str(exc)) from None
