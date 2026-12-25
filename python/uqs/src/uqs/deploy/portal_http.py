"""The HTTP side of a config push through the frontend's API (portal_push).

One request, one answer: a Reply with its status and body, or Lost when no
answer came - refused, dropped (mid-answer too) or timed out. A lost
connection's outcome is unknown, which portal_push decides from Lost.
"""

from __future__ import annotations

import http.client
import json
import urllib.error
import urllib.request
from collections.abc import Callable
from dataclasses import dataclass
from typing import Any


@dataclass
class Reply:
    """An HTTP answer: its status and body; `payload` is the body as JSON,
    None when it is not."""

    status: int
    body: bytes

    @property
    def payload(self) -> Any:
        try:
            return json.loads(self.body)
        except ValueError:
            return None


class Lost(Exception):
    """The request got no answer: refused, dropped or timed out."""


#: (method, url, headers, body, timeout) -> Reply, or Lost. urllib by default;
#: a test passes the frontend app itself.
Send = Callable[[str, str, dict[str, str], bytes | None, float], Reply]


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Never follow a redirect: the write token authorizes writes into a
    shared config, so it goes to the --api the operator named and nowhere a
    redirect points (urllib copies Authorization to the new origin) (J03)."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):  # noqa: PLR0913
        return None


_OPENER = urllib.request.build_opener(_NoRedirect)


def _redirect_reply(exc: urllib.error.HTTPError) -> Reply:
    """A redirect answer, as the error body portal_push reads: it names the
    location, which was not followed."""
    where = exc.headers.get("Location", "") if exc.headers else ""
    detail = (
        f"the API answered with a redirect ({exc.code}) to {where or 'another location'}, "
        "which is not followed: the write token goes only to the --api given"
    )
    return Reply(exc.code, json.dumps({"error": "Redirect", "detail": detail}).encode())


def urllib_send(
    method: str, url: str, headers: dict[str, str], body: bytes | None, timeout: float
) -> Reply:
    request = urllib.request.Request(url, data=body, headers=headers, method=method)
    try:
        try:
            with _OPENER.open(request, timeout=timeout) as answer:  # noqa: S310 - operator's --api
                return Reply(answer.status, answer.read())
        except urllib.error.HTTPError as exc:
            if 300 <= exc.code < 400:
                return _redirect_reply(exc)
            return Reply(exc.code, exc.read())  # cut mid-body, it is Lost like any other answer
    except (urllib.error.URLError, OSError) as exc:  # TimeoutError and ConnectionError too
        raise Lost(str(getattr(exc, "reason", exc))) from None
    except http.client.HTTPException as exc:  # IncompleteRead, BadStatusLine: dropped mid-answer
        raise Lost(f"{type(exc).__name__}: {exc}") from None
