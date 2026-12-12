"""Where attachments are kept, and the one question the start path asks of them.

`uqs job attachment add` (uqs.attach) keeps one folder per attachment: its saved
configuration and its operation manifest. The START PATH has to consult them -
a publisher whose attachment has not been verified, or one started under the
wrong base port, must be refused wherever the start comes from (`uqs start`,
the MCP server, the browser) - and `stack` may not import `attach`, which sits
above it. So the location, the file names and the gate live here, in the layer
both can reach, and uqs.attach.config re-exports them.

Reads the two JSON files by hand, with no knowledge of their other contents:
this module's only questions are "which process does this attachment publish
from", "which stack", and "what state is it in". `uqs job attachment list`
asks the same of every attachment (stack/attach_inventory.py).
"""

from __future__ import annotations

import json
import os
import re
import socket
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths, repo_root
from uqs.stack.hosts import loopback
from uqs.stack.procs import effective_process_rows

log = get_logger()

ATTACH_DIR_ENV = "UQS_ATTACH_DIR"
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
MANIFEST_FILE = "manifest.json"
NAME = re.compile(r"^[a-z][a-z0-9-]{0,47}$")
#: The only manifest state in which the publisher may start.
VERIFIED = "verified"
#: Asks the stack whether attachment NAME's tables are still registered, and
#: raises UqsError when they are not or that cannot be told (#1651). Set by
#: uqs.attach.live when it is imported - `stack` may not import `attach` - and
#: every front end that starts processes imports it. None refuses the start.
live_check: Callable[[str], None] | None = None


def state_root() -> Path:
    """`$UQS_ATTACH_DIR`, else `$UQS_DATA_ROOT` or the checkout's `output/`, plus `attachments/`."""
    configured = os.environ.get(ATTACH_DIR_ENV, "").strip()
    if configured:
        return Path(configured).expanduser()
    data_root = os.environ.get("UQS_DATA_ROOT", "").strip()
    return (Path(data_root).expanduser() if data_root else repo_root() / "output") / "attachments"


def directory(name: str, root: Path | None = None) -> Path:
    if not NAME.fullmatch(name):
        raise UqsError(
            f"{name!r} is not an attachment name - lowercase letters, digits and '-', "
            "starting with a letter"
        )
    return (root or state_root()) / name


@dataclass(frozen=True)
class Published:
    """One attachment's publisher, as the start path needs to know it.

    `state` is the manifest's, "planned" when nothing has been applied, or
    UNREADABLE when the manifest is there and cannot be read - which the gate
    refuses like any other state but VERIFIED (#1442); `problem` says why.
    """

    attachment: str
    procname: str
    stack_id: int
    state: str
    problem: str = ""
    #: the stack's discovery as TorQ spells it (`:host:port`) when it is on
    #: another machine, else "": see `publisher_extras`
    remote_discovery: str = ""


#: The state of a publisher whose manifest exists but cannot be read (#1442).
UNREADABLE = "unreadable"


def scan(root: Path | None = None) -> tuple[list[Published], list[str]]:
    """Every attachment's publisher, and a line for each attachment whose
    publisher cannot be known (its folder or attachment.json unreadable)."""
    base = root or state_root()
    found: list[Published] = []
    broken: list[str] = []
    try:
        if not base.is_dir():
            return found, broken
        folders = sorted(base.iterdir())
    except OSError as exc:
        return found, [f"{base} cannot be listed ({exc})"]
    for folder in folders:
        cfg_path = folder / CONFIG_FILE
        if not folder.is_dir():
            continue
        if not NAME.fullmatch(folder.name):
            # a copy of one (`cp -r b b.bak`) can never be an attachment, whatever its
            # attachment.json says: every later `directory(name)` refuses its name, which
            # stopped `uqs stop` and every detach (#3508). Said, not read.
            if cfg_path.is_file():
                log.warning(
                    "{} is not an attachment: {!r} is not an attachment name - lowercase "
                    "letters, digits and '-', starting with a letter. Move it out of {}",
                    folder,
                    folder.name,
                    base,
                )
            continue
        try:
            # read, not is_file first: is_file says False for a folder this
            # user may not enter, which would make that attachment invisible
            cfg = json.loads(cfg_path.read_text())
            refuse_old_config(cfg, cfg_path)
            procname, stack_id = cfg["publisher"]["process"], int(cfg["stack"]["base_port"])
            if not isinstance(procname, str) or not procname:
                raise ValueError(f"publisher.process is {procname!r}")
        except FileNotFoundError, NotADirectoryError:
            continue  # not an attachment: config.save writes attachment.json first
        except UqsError as exc:
            log.warning("attachment {}: {}", folder.name, exc)
            broken.append(str(exc))
            continue
        except (OSError, ValueError, KeyError, TypeError) as exc:
            log.warning("attachment {}: {} cannot be read: {}", folder.name, cfg_path, exc)
            broken.append(f"{cfg_path} cannot be read ({exc})")
            continue
        state, problem = _manifest_state(folder / MANIFEST_FILE)
        found.append(
            Published(folder.name, procname, stack_id, state, problem, _remote_discovery(cfg))
        )
    return found, broken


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


def _remote_discovery(cfg: dict) -> str:
    """`:host:port` of the attachment's discovery when its host is not this
    machine by name, else "". By name only, as TorQ's own process.csv names
    it: an address this machine owns is still a name TorQ would connect to.

    This machine by name is its name or the short form of it, as
    uqs.attach.facts.Host.is_local has it: two names that both carry a domain
    and differ are two machines, however alike their first labels (#2906)."""
    stack = cfg.get("stack") or {}
    host = str(stack.get("discovery_host") or "").lower()
    port = stack.get("discovery_port")
    here = socket.gethostname().lower()
    # hosts.loopback, the one list: a private three-name copy had drifted (#3398)
    if not host or not port or loopback(host):
        return ""
    named, mine = host.split("."), here.split(".")
    if host == here or (named[0] == mine[0] and 1 in (len(named), len(mine))):
        return ""
    return f":{host}:{int(port)}"


def _manifest_state(manifest: Path) -> tuple[str, str]:
    """(state, problem): "planned" with no manifest, UNREADABLE with a reason
    when one is there but unreadable, truncated, or without a string `state`."""
    try:
        state = json.loads(manifest.read_text())["state"]
        if not isinstance(state, str) or not state:
            raise ValueError(f"its state is {state!r}")
        return state, ""
    except FileNotFoundError:
        return "planned", ""
    except (OSError, ValueError, KeyError, TypeError) as exc:
        reason = f"no state key ({exc})" if isinstance(exc, KeyError) else str(exc)
        log.warning("attachment manifest {} cannot be read: {}", manifest, reason)
        return UNREADABLE, f"{manifest} cannot be read ({reason})"


def publishers(root: Path | None = None) -> list[Published]:
    """Every saved attachment's publisher and manifest state ("planned" when
    nothing has been applied, UNREADABLE when the manifest cannot be read).
    An attachment whose attachment.json cannot be read is left out, with a
    warning - refuse_unverified_start refuses every start over it instead."""
    return scan(root)[0]


#: Where an attachment's publisher listens: `runtime.start` starts it on this
#: machine, whichever host the stack it publishes to runs on (#1651, #2768).
#: `job attachment list`/`show` and `uqs.attach` all probe it here.
PUBLISHER_HOST = "localhost"

#: The manifest record of the row a native registration wrote (uqs.attach.native.ROW).
REGISTERED_ROW = "process_row"


def registered_process_files(stack_id: int, root: Path | None = None) -> dict[str, set[Path]]:
    """procname -> the site process files attachments under stack `stack_id`
    registered that publisher in (uqs.attach.native, #1845), resolved.

    A native start from that file - the site's torq.sh - puts it on the start
    line as `-procfile`, so a process carrying it, with the publisher's name
    and the stack's id, is the attachment's own: `uqs stop` stops it as it
    stops one started from this tree's process.csv (#2757). Only the file the
    manifest records for that publisher: never any process file."""
    found: dict[str, set[Path]] = {}
    for pub in publishers(root):
        if pub.stack_id != stack_id:
            continue
        manifest = directory(pub.attachment, root) / MANIFEST_FILE
        try:
            rec = json.loads(manifest.read_text()).get("registrations", {}).get(REGISTERED_ROW)
            if rec and rec["procname"] == pub.procname:
                found.setdefault(pub.procname, set()).add(Path(rec["path"]).resolve())
        except FileNotFoundError:
            continue
        except (OSError, ValueError, KeyError, TypeError, AttributeError) as exc:
            log.warning("attachment manifest {} cannot be read: {}", manifest, exc)
    return found


def _started_by(paths: UqsPaths, wanted: set[str]) -> set[str]:
    """The processes a start of `wanted` launches: `all` (or nothing named,
    which torq.sh reads as `all`) is every startwithall=1 row of the
    effective process.csv - the same expansion deployment.py records (#1441)."""
    if wanted and "all" not in wanted:
        return wanted
    every = {
        row["procname"] for row in effective_process_rows(paths) if row.get("startwithall") == "1"
    }
    return (wanted - {"all"}) | every


#: The states `uqs job attachment remove` leaves an attachment in. Its folder
#: stays, so the gate still reads it: it holds its publisher under its own
#: stack, until `add` has verified it again, and under no other (#2904).
REMOVED = ("rolled_back", "detached")


def _judged(found: list[Published], procname: str, effective: int) -> list[Published]:
    """The attachments a start of `procname` under base port `effective` is
    judged by (#2904).

    One job may be attached to several stacks, and a removed attachment keeps
    its folder, so the publisher's name alone does not say which attachment a
    start is of: the stack being started does. The attachments ON that stack
    decide, whatever the others say - the verified ones when any is, since
    they share the one process and its tables, else one that was not removed.
    With none on it, the publisher is held by one on another stack that was
    not removed - a verified one first, whose refusal names the base port that
    works - and by nothing when every one of them was removed.
    """
    mine = [pub for pub in found if pub.procname == procname]
    here = [pub for pub in mine if pub.stack_id == effective]
    if here:
        verified = [pub for pub in here if pub.state == VERIFIED]
        return verified or sorted(here, key=lambda pub: pub.state in REMOVED)[:1]
    held = [pub for pub in mine if pub.state not in REMOVED]
    return sorted(held, key=lambda pub: pub.state != VERIFIED)[:1]


def refuse_unverified_start(paths: UqsPaths, procs: str, base_port: int | None) -> None:
    """Refuse a start of an attachment's publisher unless it was verified AND
    is started under its attachment's stack.

    Two refusals, both about the same publisher: held stopped until `verify`
    has passed (the table it publishes may not be there yet - rows published
    onto a table a tickerplant lacks are discarded without a word), and never
    started with uqf's default base port, which looks for discovery at the
    wrong address. `procs` is `start_policy.started_procs`'s words, and `all`
    is expanded to the startwithall=1 rows it launches before anything is
    checked: a streaming job declared `start_with_all 1b` is one of them, so
    `uqs start`, `start all` and `restart all` are gated too (#1441).

    A publisher several attachments name is judged by the one whose stack is
    being started (`_judged`, #2904): an attachment of the same job to another
    stack, or one that was removed, does not close the gate for a verified one.

    It fails CLOSED (#1442): a publisher whose manifest cannot be read is
    refused, and an attachment whose attachment.json cannot be read - so whose
    publisher cannot be known - refuses every start until it is fixed.

    A verified publisher started under its stack is then checked LIVE
    (`live_check`, #1651): a runtime-only registration, or one on another
    machine, can be gone while the manifest still says verified.
    """
    found, broken = scan()
    if broken:
        raise UqsError(
            "an attachment cannot be read, so whether this start launches its publisher "
            f"cannot be told: {'; '.join(broken)}. Make it readable to this user, or move "
            f"that folder out of {state_root()} if the attachment is gone. Nothing was started."
        )
    if not found:
        return
    wanted = _started_by(paths, set(procs.split()))
    effective = paths.runtime_declaration.resolve_base_port(base_port)
    judged = [pub for procname in sorted(wanted) for pub in _judged(found, procname, effective)]
    for pub in judged:
        if pub.state == UNREADABLE:
            raise UqsError(
                f"{pub.procname} is the publisher of attachment {pub.attachment} (stack "
                f"{pub.stack_id}), whose manifest is unreadable: {pub.problem}. It stays "
                "stopped until that file is readable again - it records what apply changed on "
                f"the stack, so restore it rather than delete it - and `uqs job attachment add "
                f"{pub.attachment}` has verified it. Nothing was started."
            )
        if pub.state != VERIFIED:
            raise UqsError(
                f"{pub.procname} is the publisher of attachment {pub.attachment} (stack "
                f"{pub.stack_id}), which is {pub.state}: it may start once "
                f"`uqs job attachment add {pub.attachment}` has verified it"
            )
        if effective != pub.stack_id:
            raise UqsError(
                f"{pub.procname} belongs to attachment {pub.attachment} on stack {pub.stack_id}; "
                f"started under base port {effective} it would look for discovery at "
                f"{effective + 1}, not {pub.stack_id + 1}. Start it with "
                f"`uqs job attachment add {pub.attachment}`, or --base-port {pub.stack_id}"
            )
        if live_check is None:
            raise UqsError(
                f"{pub.procname} is the publisher of attachment {pub.attachment} (stack "
                f"{pub.stack_id}), and whether its tables are still registered there cannot "
                "be checked: uqs.attach.live is not loaded by this front end. Start it with "
                f"`uqs start` or `uqs job attachment add {pub.attachment}`. Nothing was started."
            )
        live_check(pub.attachment)


def publisher_extras(paths: UqsPaths, procs: str, base_port: int | None = None) -> list[str]:
    """The torq.sh `-extras` words that point a publisher at its stack's
    discovery when that stack is on another machine (#1651).

    A TorQ process finds discovery through its process.csv, whose discovery
    row is this machine's. A publisher attached to a stack elsewhere would
    look for discovery here, find none (or another stack's), and never reach
    the tickerplant - while its start reported success. `-.servers.DISCOVERY`
    adds the attachment's discovery to the ones TorQ tries (trackservers.q).

    `procs` is `start_policy.started_procs`'s words. Such a publisher must be
    started on its own: `-extras` reaches every process of one torq.sh call,
    and no other process may be pointed at that discovery.

    A publisher several attachments name is pointed at the discovery of the
    one whose stack `base_port` starts (`_judged`, as refuse_unverified_start
    judges it, #3172): an attachment of the same job to a remote stack does
    not send a start under the local stack's base port to that remote one.
    """
    found, _ = scan()
    if not any(pub.remote_discovery for pub in found):
        return []
    wanted = _started_by(paths, set(procs.split()))
    effective = paths.runtime_declaration.resolve_base_port(base_port)
    named = [
        pub
        for procname in sorted(wanted)
        for pub in _judged(found, procname, effective)
        if pub.remote_discovery
    ]
    if not named:
        return []
    if len(wanted) > 1:
        raise UqsError(
            f"{', '.join(p.procname for p in named)} publishes to a stack on another machine and "
            "is told that stack's discovery when it starts, which no other process may be: "
            f"start it on its own (`uqs job attachment add {named[0].attachment}`). "
            "Nothing was started."
        )
    return ["-.servers.DISCOVERY", named[0].remote_discovery]
