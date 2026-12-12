"""Whether an attachment.json is one this uqs writes: its schema and required fields.

Split from stack/attach_state.py, which reads every attachment's config on the start
path; an older config is never read, it is planned again.
"""

from __future__ import annotations

from pathlib import Path

from uqs.paths import UqsError

CONFIG_FILE = "attachment.json"

#: attachment.json's schema; a file of another is refused, never read.
CONFIG_SCHEMA = 1
#: What every attachment.json this uqs writes holds. A file without one of them
#: was written before #1845 (`native`), #2122 (`stack.base_port`,
#: `publisher.process`) or #3343 (`external`), and is refused, never read (#2723).
CONFIG_FIELDS = (
    "name", "stack", "publisher", "tables", "storage", "persist", "origin", "overrides",
    "native", "external", "stack.base_port", "publisher.process",
)  # fmt: skip


def config_problem(cfg: object) -> str:
    """Why `cfg` is not an attachment.json this uqs writes, or "" when it is."""
    if not isinstance(cfg, dict):
        return "it is not an object"
    if cfg.get("schema") != CONFIG_SCHEMA:
        return f"it is attachment config schema {cfg.get('schema')!r}, not {CONFIG_SCHEMA}"
    if missing := [f for f in CONFIG_FIELDS if not _has(cfg, f)]:
        return f"it has no {', '.join(missing)}, which an older uqs did not write"
    return ""


def _has(cfg: dict, field: str) -> bool:
    head, _, tail = field.partition(".")
    return head in cfg and (not tail or (isinstance(cfg[head], dict) and tail in cfg[head]))


def replan(name: str) -> str:
    """The remedy for a config this uqs does not read."""
    return (
        f"Plan the attachment again - move its {CONFIG_FILE} aside, then "
        f"`uqs job attachment add {name} --job JOB --base-port PORT`"
    )


def refuse_old_config(cfg: object, path: Path) -> None:
    """Raise UqsError unless `cfg`, read from `path`, is an attachment.json this
    uqs writes: one of an older format is never read, it is planned again."""
    if problem := config_problem(cfg):
        raise UqsError(f"{path} cannot be read: {problem}. {replan(path.parent.name)}")
