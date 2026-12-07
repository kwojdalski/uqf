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
manifest, a file already linked to shared/config being the site's own.
"""

from __future__ import annotations

import shlex
from pathlib import PurePosixPath

from uqs.deploy import status
from uqs.deploy.artifact import MANIFEST
from uqs.deploy.config import SHARED_CONFIG, DeployError
from uqs.deploy.stages import Deployment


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
    keep = " && ".join(
        f"mkdir -p {shlex.quote(str(PurePosixPath(dep.shared_config, rel).parent))} && "
        f"cp -p {shlex.quote(f'{dep.releases}/{current}/{rel}')} "
        f"{shlex.quote(f'{dep.shared_config}/{rel}')}"
        for rel in edited
    )
    raise DeployError(
        "preflight",
        f"release {current}'s {', '.join(edited)} differs from what it shipped - edited on "
        "the server - and this push would drop the edit: a new release brings its own copy, "
        "and links shared/config's only when one is there. To keep it in every later "
        f"release (shared/config's copy then replaces the shipped one): {keep}. To drop it, "
        "put the shipped copy back; `uqs deploy status` lists the file as EDITED until then",
    )
