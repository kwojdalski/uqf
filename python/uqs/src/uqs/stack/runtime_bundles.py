"""Which sidecar bundles a runtime declares, resolved once for every caller (#852).

A runtime decides which stack exists (runtimes.py); a bundle supplies jobs,
tables and catalog entries (stack/bundles.py); a profile decides what starts.
Which bundles belong to which runtime is the operator's, not this tree's, so it
is declared outside the source, in `runtime_bundles.json` at the repository
root - or wherever $UQS_RUNTIME_BUNDLES names:

    {"uqf": ["../piggybank"], "crypto": ["../piggybank", "../marketwarehouse"]}

Folders are relative to that file. `resolve` turns a runtime's declaration,
plus any explicit `--bundle` folders (added to it, never replacing it), into
the composition - and `uqs runtime prepare` and `uqs deploy build` both call
it, so the stack prepared here and the release built for a server cannot
disagree. Installing records the runtime in the bundle ledger, which is what
runtime membership reads (model/runtime_members.py).
"""

from __future__ import annotations

import json
import os
from dataclasses import dataclass
from pathlib import Path

from uqs import state
from uqs.model import registry
from uqs.model.connectors import feed_names
from uqs.model.declarations import read_file
from uqs.model.runtime_members import half_installed
from uqs.paths import UqsError
from uqs.runtimes import RUNTIMES
from uqs.stack import bundle_shadowing, bundles, generated
from uqs.stack.bundle_blocks import BundleError
from uqs.stack.install import Kind

DECLARATION = "runtime_bundles.json"
DECLARATION_ENV = "UQS_RUNTIME_BUNDLES"


@dataclass(frozen=True)
class Member:
    """One bundle in a runtime's composition, and why it is there."""

    bundle: bundles.Bundle
    #: "runtime" - the runtime declares it; "explicit" - a --bundle argument
    source: str


def declaration_path(root: Path) -> Path:
    configured = os.environ.get(DECLARATION_ENV, "").strip()
    return Path(configured).expanduser() if configured else root / DECLARATION


def read_declaration(root: Path) -> dict[str, list[Path]]:
    """{runtime: [bundle folder, ...]}; {} when there is no declaration."""
    path = declaration_path(root)
    if not path.is_file():
        if os.environ.get(DECLARATION_ENV, "").strip():
            raise BundleError(f"{DECLARATION_ENV}={path} does not exist")
        return {}
    try:
        data = json.loads(path.read_text())
    except ValueError as exc:
        raise BundleError(f"{path}: not JSON ({exc})") from None
    if not isinstance(data, dict):
        raise BundleError(f'{path}: must map a runtime to its bundles, e.g. {{"uqf": ["../x"]}}')
    declared: dict[str, list[Path]] = {}
    for runtime, folders in data.items():
        if runtime not in RUNTIMES:
            raise BundleError(f"{path}: {runtime!r} is not a runtime - {', '.join(RUNTIMES)}")
        if not RUNTIMES[runtime].pipelines:
            raise BundleError(
                f"{path}: the {runtime} runtime has none of this tree's pipelines, "
                "so it cannot have a bundle's jobs"
            )
        if not isinstance(folders, list) or not all(isinstance(f, str) for f in folders):
            raise BundleError(f"{path}: {runtime} must list bundle folders as strings")
        declared[runtime] = [(path.parent / f).resolve() for f in folders]
    return declared


def resolve(runtime: str, root: Path, explicit: list[Path] | tuple[Path, ...] = ()) -> list[Member]:
    """`runtime`'s composition: its declared bundles, then `explicit` ones.

    Every manifest is read and checked here. One bundle named twice from the
    same folder counts once; two folders claiming one bundle name is refused.
    """
    if runtime not in RUNTIMES:
        raise BundleError(f"{runtime!r} is not a runtime - {', '.join(RUNTIMES)}")
    wanted = [(f, "runtime") for f in read_declaration(root).get(runtime, [])]
    wanted += [(Path(f).resolve(), "explicit") for f in explicit]
    members: dict[str, Member] = {}
    for folder, source in wanted:
        if not bundles.is_bundle(folder):
            raise BundleError(bundles.not_a_bundle(folder))
        bundle = bundles.read_bundle(folder)
        seen = members.get(bundle.name)
        if seen is None:
            members[bundle.name] = Member(bundle, source)
        elif seen.bundle.root != bundle.root:
            raise BundleError(
                f"bundle {bundle.name} is named by both {seen.bundle.root} and {bundle.root}"
            )
    if members and not RUNTIMES[runtime].pipelines:
        raise BundleError(f"the {runtime} runtime has no pipelines, so it cannot have bundles")
    return list(members.values())


def plan_all(members: list[Member], root: Path) -> list[bundles.Plan]:
    """Every member planned against the tree, and checked against each
    other - two bundles placing one file, defining one table, declaring one
    job, running one procname, or defining one source or transform - so a
    conflict is refused before the first one is installed. Each plan alone
    sees only the tree, and the job, procname and source checks were each
    plan's own: the first bundle installed and the second was refused part-way
    (#3241)."""
    plans = [bundles.plan(m.bundle, root) for m in members]
    owner: dict[str, str] = {}
    for p in plans:
        claims = [str(i.destination) for i in p.jobs] + [f"table {t}" for t in p.tables]
        claims += [f"connector {n}" for c in p.connectors if c.name.endswith("_feed.py")
                   for n in feed_names(c)]  # fmt: skip
        for claim in claims:
            if claim in owner and owner[claim] != p.bundle.name:
                raise BundleError(f"bundles {owner[claim]} and {p.bundle.name} both claim {claim}")
            owner[claim] = p.bundle.name
    _refuse_shared_names(plans, root)
    return plans


def _refuse_shared_names(plans: list[bundles.Plan], root: Path) -> None:
    """Refuse two plans declaring one job name or procname, or defining one
    source, transform or topic: the registry's rule and the load plan, read
    with every plan's files in place at once."""
    names = " and ".join(p.bundle.name for p in plans)
    declared = [
        d
        for p in plans
        for i in p.jobs
        if i.kind in (Kind.WORKER, Kind.STREAMING)
        for d in read_file(i.source)
    ]
    try:
        registry.refuse_taken(declared, [], root)
        bundle_shadowing.refuse(
            root, [i for p in plans for i in p.jobs], [s for p in plans for s in p.stale]
        )
    except UqsError as exc:
        raise BundleError(f"bundles {names}: {exc}") from None


def planned_q(plans: list[bundles.Plan], root: Path) -> dict[str, str]:
    """Each q file the plans would install, by its path in the tree: what a
    dry run converts beside the tree, before anything is written."""
    return {
        str(i.destination.relative_to(root)): i.source.read_text(encoding="utf-8")
        for p in plans
        for i in p.jobs
        if i.destination is not None and i.destination.suffix == ".q"
    }


def prepare(runtime: str, members: list[Member], root: Path) -> dict[str, dict]:
    """Install `members` into the tree for `runtime`, and take `runtime` off
    every installed bundle it no longer declares. Nothing is uninstalled -
    a bundle no runtime has is in no stack - and nothing is started.

    Under the tree's write lock throughout, so no other install changes the
    tree between the plans and the last ledger write (#3241)."""
    with generated.tree_lock(root):
        return _prepare(runtime, members, root)


def _prepare(runtime: str, members: list[Member], root: Path) -> dict[str, dict]:
    # a member's half-done install is finished here; any other one is refused,
    # never left pending under a runtime that was just prepared (STACKA3-3)
    reinstalled = frozenset(m.bundle.name for m in members)
    if why := half_installed(bundles.read_ledger(root), reinstalled):
        raise BundleError(why)
    plan_all(members, root)
    entries = {
        m.bundle.name: bundles.install(bundles.plan(m.bundle, root), root, runtime) for m in members
    }
    ledger = bundles.read_ledger(root)
    changed = False
    for name, entry in ledger.items():
        # an entry with no `runtimes` (written before #852) is in every runtime: name them
        listed = entry.get("runtimes", list(RUNTIMES))
        if name not in entries and runtime in listed:
            entry["runtimes"] = [r for r in listed if r != runtime]
            changed = True
    if changed:
        state.write_atomic(
            root / bundles.LEDGER, json.dumps(ledger, indent=2, sort_keys=True) + "\n"
        )
    return entries


def composition(runtime: str, members: list[Member]) -> dict:
    """The manifest's and the dry run's record of what was resolved."""
    return {
        "runtime": runtime,
        "bundles": [
            {
                "name": m.bundle.name,
                "version": m.bundle.version,
                "source": m.source,
                "folder": str(m.bundle.root),
            }
            for m in members
        ],
    }
