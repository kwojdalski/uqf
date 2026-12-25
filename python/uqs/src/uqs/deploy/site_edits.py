"""A push's refusal to drop a site's edit to a shipped SHARED_CONFIG file (DEPLOY4-5).

prepare links each SHARED_CONFIG file kept in shared/config into the new
release, and seeds shared/config from the current release only for a file the
release does not ship (uqs.deploy.config.shared_config_lines, #3353). A shipped
file - sources.csv, gateway_users.csv - edited in place in the current release
is not seeded, since that would pin its rows over every later release's: so the
next push installed the new release's copy and the edit was gone, unsaid.

Seeding it anyway is a design change every reader of those files would have to
follow (an overlay of site rows over shipped ones). Until then the push refuses,
before anything is changed, naming the file and the two ways on: keep the edit
in shared/config, or put the shipped copy back. The edit is found as
`uqs deploy status` finds one: the file's sha256 against the current release's
manifest, a file already linked to shared/config being the site's own. One
whose very bytes shared/config holds is kept - the operator ran the refusal's
command - and prepare links it, so nothing is refused for it.
"""

from __future__ import annotations

from pathlib import PurePosixPath

from uqs.deploy import status
from uqs.deploy.artifact import MANIFEST
from uqs.deploy.config import SHARED_CONFIG, DeployError
from uqs.deploy.remote import q
from uqs.deploy.stages import Deployment

#: For each file named after the release and shared/config: `same=` when both hold
#: the same bytes, `differs=` when shared/config holds others; nothing when it has none.
COMPARE_PY = """
import os, sys
release, shared, *names = sys.argv[1:]
for name in names:
    kept = os.path.join(shared, name)
    if os.path.isfile(kept):
        with open(kept, "rb") as a, open(os.path.join(release, name), "rb") as b:
            print(("same=" if a.read() == b.read() else "differs=") + name)
"""


def refuse_lost_edits(dep: Deployment, current: str | None) -> None:
    """Refuse the push when `current` holds a shipped SHARED_CONFIG file edited
    on the server and not kept in shared/config: the push would drop the edit."""
    if not current:
        return
    files = (status.release_json(dep, current, MANIFEST) or {}).get("files") or {}
    shipped = {rel: files[rel] for rel in SHARED_CONFIG if rel in files}
    edited = status.modified_files(dep, current, shipped) if shipped else []
    if not edited:
        return
    found = dep.run(
        "preflight",
        "comparing the edited files with shared/config",
        f"python3 -c {q(COMPARE_PY)} {q(f'{dep.releases}/{current}')} {q(dep.shared_config)} "
        + " ".join(q(rel) for rel in edited),
    ).splitlines()
    edited = [rel for rel in edited if f"same={rel}" not in found]
    if not edited:
        return
    keep = " && ".join(
        f"mkdir -p {q(str(PurePosixPath(dep.shared_config, rel).parent))} && "
        f"cp -p {q(f'{dep.releases}/{current}/{rel}')} {q(f'{dep.shared_config}/{rel}')}"
        for rel in edited
    )
    # the cp would replace a copy the site has already changed: say so, with the way to keep it
    other = [rel for rel in edited if f"differs={rel}" in found]
    warn = "".join(
        f" shared/config already holds a different {rel}, which that replaces: compare them "
        f"first, and to keep shared/config's instead run cp -p "
        f"{q(f'{dep.shared_config}/{rel}')} {q(f'{dep.releases}/{current}/{rel}')}."
        for rel in other
    )
    raise DeployError(
        "preflight",
        f"release {current}'s {', '.join(edited)} differs from what it shipped - edited on "
        "the server - and this push would drop the edit: a new release brings its own copy, "
        "and links shared/config's only when one is there. To keep it in every later "
        f"release (shared/config's copy then replaces the shipped one): {keep}.{warn} To drop it, "
        "put the shipped copy back; `uqs deploy status` lists the file as EDITED until then",
    )
