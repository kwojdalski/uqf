"""Centralized loguru-based logging, ported from a sibling project's
generic `logger` package (see git history for provenance) with the
project-specific parts (component presets, env var names) stripped out -
what's left is the generic loguru wrapper and its console formatting. The
call-tracing decorators, context helpers and file sink it came with are gone:
nothing in the tree used them (UQSREST-16).
"""

from uqs.logger.core import (
    LOG_LEVEL_ENV,
    configure_logging,
    get_logger,
    json_requested,
    setup_logging,
)

__all__ = [
    "LOG_LEVEL_ENV",
    "configure_logging",
    "get_logger",
    "json_requested",
    "setup_logging",
]
