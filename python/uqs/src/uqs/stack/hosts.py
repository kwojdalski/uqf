"""Whether two host names mean one machine - a leaf, standard library only.

stack/overrides.py asks it before two processes may share a port, and
attach/preflight.py whether a name is the stack's own machine.
"""

from __future__ import annotations

import ipaddress

#: Names that mean "this machine" wherever they are resolved: Debian's and Red
#: Hat's hosts files give the loopback these too (#3177).
LOOPBACK_NAMES = ("localhost", "localhost.localdomain", "ip6-localhost", "ip6-loopback")


def loopback(name: str) -> bool:
    """Whether `name` means, to whichever machine resolves it, that machine: a
    loopback name, a loopback address (an IPv4 one also as IPv6-mapped,
    ::ffff:127.0.0.1), or the unspecified address (0.0.0.0, ::)."""
    bare = name.strip().strip("[]").lower()
    if bare in LOOPBACK_NAMES or bare.endswith(".localhost"):
        return True
    try:
        ip = ipaddress.ip_address(bare)
    except ValueError:
        return False
    if isinstance(ip, ipaddress.IPv6Address) and ip.ipv4_mapped is not None:
        ip = ip.ipv4_mapped
    return ip.is_loopback or ip.is_unspecified


def same_host(a: str | None, b: str | None) -> bool:
    """Whether two process.csv host cells name one machine: alike but for case
    and spaces, or both loopback (localhost, 127.0.0.1, ::1) - not only the
    same text (STACK-19, #3175)."""
    a, b = (a or "").strip().lower(), (b or "").strip().lower()
    return a == b or (loopback(a) and loopback(b))
