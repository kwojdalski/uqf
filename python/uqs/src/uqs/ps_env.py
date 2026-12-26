"""The environment `ps` and `lsof` are asked in, so what they print does not depend on
the caller's locale. A leaf: the MCP server's child runner imports it too."""

from __future__ import annotations

import functools
import locale
import os


@functools.cache
def _utf8_ctype() -> str:
    """A UTF-8 character type this machine has: the first of these its C library loads."""
    before = locale.setlocale(locale.LC_CTYPE, None)
    try:
        for name in ("C.UTF-8", "en_US.UTF-8", "UTF-8"):
            try:
                locale.setlocale(locale.LC_CTYPE, name)
                return name
            except locale.Error:
                continue
        return "C"
    finally:
        locale.setlocale(locale.LC_CTYPE, before)


def ps_env() -> dict[str, str]:
    """This process's environment, in a UTF-8 locale whatever the caller's. In any other,
    `ps` escapes each byte that is not ASCII (macOS: `José` as `JosM-CM-)`; Linux: `?`), so
    a stack whose data path holds one read as stopped, and `uqs clean` deleted its data."""
    kept = {k: v for k, v in os.environ.items() if not k.startswith(("LC_", "LANG"))}
    return kept | {"LC_CTYPE": _utf8_ctype()}
