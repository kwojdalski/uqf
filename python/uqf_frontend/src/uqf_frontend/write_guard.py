"""Who may change the stack: a token, and the hosts a request may name (#631).

The control routes stop and restart processes, rewrite process_overrides.csv
and start backfills. Before this, the only gate was
`UQF_FRONTEND_ENABLE_WRITES`: once on, anyone who could reach the port could do
all of it, and the identity header (authz.IDENTITY_HEADER) is claimed, not
verified. authz.py argues - rightly - that per-user authorisation is not
reachable on a single-host demo. This is not about users. It is the difference
between "anyone who can reach the port" and "the operator who started the API".

Two checks:

  token   while writes are enabled, every state-changing request under
          /control carries `Authorization: Bearer <UQF_FRONTEND_WRITE_TOKEN>`,
          compared in constant time. The server refuses to START with writes
          on and no token, rather than running with writes open.
  host    every request's Host header names an allowed host - with writes
          on or off. Binding to 127.0.0.1 does not stop a page in a browser
          on the same machine: DNS rebinding points evil.example at
          127.0.0.1, and the browser then sends `Host: evil.example` to this
          server. Refusing a Host this server was not told it is closes that.
          It guards reads too: a read-only deployment still serves desk
          tables, every process's query text, the audit log and the policy,
          and a rebound page could read all of them (#3344). The allow-list
          defaults to the loopback names, so a correct deployment pays
          nothing for it.

A GET of /control says whether writes are on, and needs no token - the UI
needs it to decide whether to show controls.
"""

from __future__ import annotations

import hmac
from collections.abc import Mapping
from typing import Any

from uqf_frontend.config import Settings

#: Methods that never change anything here; every control route that does is
#: a POST or a PUT.
_SAFE_METHODS = frozenset({"GET", "HEAD", "OPTIONS"})


def require_configured(settings: Settings) -> None:
    """Refuse to start with writes on and no token - the configuration in
    which writes would be open to anyone who can reach the port."""
    if settings.enable_writes and not settings.write_token:
        raise ValueError(
            "UQF_FRONTEND_ENABLE_WRITES is on but UQF_FRONTEND_WRITE_TOKEN is unset - set it "
            "to a long random secret (e.g. `openssl rand -hex 32`); every control action "
            "must then carry it as `Authorization: Bearer <token>`"
        )


def is_write(method: str, path: str) -> bool:
    """Does this request change the stack - or the frontend's own settings
    and access policy (/settings, #2046)?"""
    return method.upper() not in _SAFE_METHODS and any(
        path == root or path.startswith(root + "/") for root in ("/control", "/settings")
    )


def is_remote(path: str) -> bool:
    """Does this request reach a server over ssh? Everything under a target
    in /services does; the list itself does not (#1950). It carries the
    token like a write: the operator's ssh key, not the caller's, opens it."""
    return path.startswith("/services/")


def route_path(scope: Mapping[str, Any]) -> str:
    """The path the router matches: the request's path less the ASGI
    `root_path` a reverse proxy serves the API under (`--root-path /api`).

    Every check that keys on a path - the token, the policy, the audit - must
    judge THIS path, not `request.url.path`, which keeps the prefix. Judged on
    the URL, `/api/control/...` reaches the control handler while matching no
    guarded prefix, and runs without the token (#2018). The same rule as
    Starlette's router (starlette._utils.get_route_path), kept here because
    that one is private.
    """
    path = str(scope.get("path", ""))
    root_path = str(scope.get("root_path", "") or "")
    if not root_path or not path.startswith(root_path):
        return path
    if path == root_path:
        return ""
    return path[len(root_path) :] if path[len(root_path)] == "/" else path


def needs_token(method: str, path: str) -> bool:
    """Must this request carry the write token?"""
    return is_write(method, path) or is_remote(path)


def host_refusal(settings: Settings, host_header: str | None) -> str | None:
    """Why this Host is refused, or None when it is allowed.

    The port is not part of the comparison: the allow-list names hosts, and
    the port a client reached is already the one this server listens on.
    """
    host = _hostname(host_header or "")
    if host in settings.allowed_hosts:
        return None
    allowed = ", ".join(settings.allowed_hosts)
    return (
        f"Host {host or '(none)'!r} is not one this API serves "
        f"(allowed: {allowed}). Reach it by one of those, or add the name to "
        "UQF_FRONTEND_ALLOWED_HOSTS"
    )


#: What needs the token, as a refusal names it: a change, or a read that
#: reaches a deploy target over ssh - not every refusal is of a control
#: action, and a read told it was one learns the wrong thing (#3185).
CHANGES = "a change needs the write token"
OVER_SSH = (
    "a read that reaches a deploy target over ssh, with the server's own key, "
    "needs the write token too"
)


def token_reason(method: str) -> str:
    """What a refusal of this request says needs the token: CHANGES for a
    method that changes something, OVER_SSH for a read."""
    return OVER_SSH if method.upper() in _SAFE_METHODS else CHANGES


def token_refusal(settings: Settings, authorization: str | None, why: str = CHANGES) -> str | None:
    """Why this request's credential is refused, or None when it carries the
    token. Never echoes what was sent. *why* says what needs the token:
    CHANGES or OVER_SSH."""
    scheme, _, presented = (authorization or "").partition(" ")
    if scheme.lower() != "bearer" or not presented:
        return (
            f"{why}: send `Authorization: Bearer <token>` "
            "with the value of UQF_FRONTEND_WRITE_TOKEN"
        )
    if not hmac.compare_digest(presented.strip().encode(), settings.write_token.encode()):
        return "the write token does not match UQF_FRONTEND_WRITE_TOKEN"
    return None


def _hostname(host_header: str) -> str:
    """`localhost:8000` -> `localhost`, `[::1]:8000` -> `::1`, lower-cased."""
    value = host_header.strip().lower()
    if value.startswith("["):
        return value[1 : value.find("]")] if "]" in value else value
    return value.rsplit(":", 1)[0] if value.count(":") == 1 else value
