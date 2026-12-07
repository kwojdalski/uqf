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


def urllib_send(
    method: str, url: str, headers: dict[str, str], body: bytes | None, timeout: float
) -> Reply:
    request = urllib.request.Request(url, data=body, headers=headers, method=method)
    try:
        with urllib.request.urlopen(request, timeout=timeout) as answer:  # noqa: S310 - the operator's --api
            return Reply(answer.status, answer.read())
    except urllib.error.HTTPError as exc:
        return Reply(exc.code, exc.read())
    except (urllib.error.URLError, OSError) as exc:  # TimeoutError and ConnectionError too
        raise Lost(str(getattr(exc, "reason", exc))) from None
    except http.client.HTTPException as exc:  # IncompleteRead, BadStatusLine: dropped mid-answer
        raise Lost(f"{type(exc).__name__}: {exc}") from None
