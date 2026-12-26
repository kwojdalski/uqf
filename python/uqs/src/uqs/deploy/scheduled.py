"""The server's crontab lines that name a release: what a push, a rollback or a prune says
of them. `uqs cron install` writes lines that follow `current` (cron/release_path.py); one
an earlier release installed, or one typed by hand, runs its own release whatever `current`
names, and fails at its `cd` once that release is pruned."""

from __future__ import annotations

import re

from uqs.deploy.config import DeployError, redact
from uqs.deploy.remote import q
from uqs.deploy.server import Server
from uqs.logger import get_logger

log = get_logger()


def releases(dep: Server, stage: str = "inspect") -> list[str]:
    """The releases the server's crontab runs from, by name; none when it has no crontab."""
    said = dep.run(
        stage,
        "reading the crontab",
        f"(cd {q(dep.releases)} 2>/dev/null && pwd -P) || echo",
        "crontab -l 2>/dev/null || true",
    ).splitlines()
    # install wrote the resolved path; a line typed by hand has --dest as the operator spells it
    roots = "|".join(re.escape(r) for r in {*said[:1], dep.releases} if r)
    named = re.compile(rf"(?:{roots})/([^/\s'\";&|]+)")
    lines = [line for line in said[1:] if not line.lstrip().startswith("#")]
    return sorted({name for line in lines for name in named.findall(line)})


def warn(dep: Server) -> None:
    """After `current` moved: name the releases the crontab still runs. Never fails a
    deployment that is done."""
    try:
        found = releases(dep)
    except DeployError as exc:
        log.warning("could not read the server's crontab: {}", redact(str(exc)))
        return
    if found:
        on = f"`uqs --target {dep.cfg.target} " if dep.cfg.target else "on the server, `uqs "
        log.warning(
            "the crontab on {} still runs release {} by its own directory: those lines do not "
            "follow current, and prune keeps the release while they are there - {}cron install` "
            "writes them again to follow it",
            dep.cfg.ssh, ", ".join(found), on,
        )  # fmt: skip
