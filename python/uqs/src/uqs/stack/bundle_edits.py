"""The `bundle-edited-files` guard: what a bundle install may not overwrite or
delete without being told to (#3129).

Split from stack/bundles.py, which plans and installs; this is the one check
that compares what a bundle installed with what the tree holds now. It covers
every file an install replaces or removes - a job file it overwrites, one the
new version no longer ships (stale), and its connector copies - since each
loses an operator's edit the same way (#3348).
"""

from __future__ import annotations

import hashlib
from pathlib import Path

from uqs.guardrails import Guardrail
from uqs.stack.bundle_blocks import BundleError

#: The one refusal `uqs job install <bundle>` may be told past (#3129): the install
#: would overwrite or delete a file the bundle owns that someone has edited since.
EVEN_IF_EDITED = "bundle-edited-files"
GUARDRAILS = (
    Guardrail(
        EVEN_IF_EDITED,
        ("job install",),
        "install a bundle over files it installed that have been edited since, replacing "
        "those edits with the bundle's own text",
        risk="the edits are overwritten and are in no ledger: only git, if anything, has them",
        action="copy or commit the edited files first; carry the edits into the bundle's folder",
    ),
)


def sha256(path: Path) -> str:
    """`path`'s text as the ledger records it."""
    return hashlib.sha256(path.read_bytes()).hexdigest()


def refuse_edited(
    root: Path, entry: dict, destinations: list[Path], allow_edited: bool = False
) -> list[Path]:
    """The files this install would replace or delete that the bundle's ledger
    entry owns and whose text is no longer what was installed: its recorded
    sha256, under `files` for a q file and `connector_files` for a connector.

    Raised, naming each, as `edited since install: <path>` unless `allow_edited`
    (`--override bundle-edited-files --reason TEXT`); returned, for the caller
    to report, when it is. An entry still `pending` - an install stopped part-way
    - may have written some files' NEW text, recorded under `installing`: a file
    holding either text is not edited, any other text is (#3173). A file that
    is gone, or was recorded without a hash, is not edited."""
    recorded = {**entry.get("files", {}), **entry.get("connector_files", {})}
    installing = entry.get("installing", {})
    edited = [
        d
        for d in destinations
        if d.is_file()
        and (want := recorded.get(rel := str(d.relative_to(root))))
        and sha256(d) not in {want, *installing.get(rel, [])}
    ]
    if edited and not allow_edited:
        raise BundleError(
            "; ".join(f"edited since install: {d.relative_to(root)}" for d in edited)
            + " - installing would overwrite or delete the edit; carry it into the bundle's "
            f"folder, or pass --override {EVEN_IF_EDITED} --reason TEXT to replace it"
        )
    return edited
