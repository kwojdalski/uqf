"""The unguarded-route marker.

Every route is behind `app.guard`, which asks the access policy (access.py:
a Casbin RBAC policy over features and their actions, keyed on the identity
identity.py vouches for - a user named by a trusted authenticating proxy, or
`anonymous`) and inspection mode. The one way out is `unguarded` on the
endpoint itself, with its reason; a route added later is guarded without doing
anything. The write token and Host check (write_guard.py) stand in front of
every write either way.

IDENTITY_HEADER is claimed, not verified: it is recorded in the activity
history as a claim and nothing more. The identity a route sees is identity.py's.
"""

from __future__ import annotations

from collections.abc import Callable
from typing import Any, TypeVar

from uqf_frontend import identity

__all__ = [
    "ANONYMOUS",
    "IDENTITY_HEADER",
    "unguarded",
    "unguarded_reason",
]

#: Header carrying the caller's claimed identity. Claimed, not verified -
#: anyone can set it, so it never reaches the policy.
IDENTITY_HEADER = "x-uqf-user"

#: The identity of a caller no trusted proxy vouched for - on a single-host
#: demo, every caller.
ANONYMOUS = identity.ANONYMOUS


#: The attribute `unguarded` sets on an endpoint.
_UNGUARDED = "__uqf_unguarded__"

_F = TypeVar("_F", bound=Callable[..., Any])


def unguarded(reason: str) -> Callable[[_F], _F]:
    """Mark a route's endpoint as answering without asking the policy, with its reason."""
    if not reason:
        raise ValueError("an unguarded route must say why")

    def mark(endpoint: _F) -> _F:
        setattr(endpoint, _UNGUARDED, reason)
        return endpoint

    return mark


def unguarded_reason(endpoint: object) -> str | None:
    """Why *endpoint* is outside the seam, or None when it is behind it."""
    return getattr(endpoint, _UNGUARDED, None)
