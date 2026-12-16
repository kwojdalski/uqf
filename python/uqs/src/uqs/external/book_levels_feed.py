"""A liquidity provider's level-per-row book feed, as a claim (#3581).

Something outside the plant publishes `book_levels` in a deployment: the site's own
gateway for its LPs, calling `.u.upd` with the plant table's columns. No process of
the tree does that, so this connector starts nothing - it exists so the dependency
checks know `book_levels` is fed from outside and `marketdata1` is not "unfed"
(the way `crypto_feed` does for cryptorust's recorders). To see the path with no
gateway, start `booklevelsmock1`, INSTEAD of the gateway, never beside it.
"""

from __future__ import annotations

from collections.abc import Mapping
from typing import Any

from uqs.external import connection
from uqs.external.feeds import ExternalFeed
from uqs.paths import UqsError, UqsPaths

#: What book_levels is fed by, besides the in-stack mock.
GATEWAY = "the site's LP book gateway (one row per level; booklevelsmock1 stands in for it)"


def _start(paths: UqsPaths, options: Mapping[str, Any]) -> int:
    raise UqsError(
        "no book_levels process ships with uqf: your LP gateway publishes it. "
        "`uqs start booklevelsmock1` runs a synthetic one instead"
    )


FEED = ExternalFeed(
    "book-levels",
    _start,
    lambda paths, kill=False: None,
    lambda paths: {"book_levels": "published by the site's gateway, not by uqs"},
    options=(connection.BASE_PORT, connection.TP_CREDENTIAL),
    produces={"book_levels": GATEWAY},
    title="book_levels feed status",
    about="LP order books, a level a row (claim only)",
)
