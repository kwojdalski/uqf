"""Resolving a process.csv row's placeholders to the values torq.sh would
start the process with.

process.csv has two placeholder styles: `${VAR}` / `$VAR` (shell parameter
expansion, which torq.sh resolves with envsubst at runtime - `envsubst`
below, the one reader start_lines.py shares) inside e.g. `load`/`U`/`extras`;
and the `port` grammar (`{VAR}`, `{VAR}+N`, `{VAR}-N`, a literal), which
uqs.portexpr owns and the occupancy check, carriable.py and the frontend share.
"""

from __future__ import annotations

import os
import re
from collections.abc import Mapping

from uqs import portexpr
from uqs.paths import UqsError

#: envsubst's variable reference: `$NAME` or `${NAME}`.
_VARIABLE = re.compile(r"\$(?:\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))")


class PortOutOfRange(UqsError):
    """A base port pushes a process's port outside 1..65535: the operator's mistake,
    not a lookup that failed, so a caller that treats a failed look as advisory
    must let this one through (#3508)."""


def envsubst(value: str, env: Mapping[str, str]) -> str:
    """`echo value | envsubst`: each variable its value, an unset one empty,
    and every other `$` - `$$`, `${A:-x}` - left as written."""
    return _VARIABLE.sub(lambda m: env.get(m.group(1) or m.group(2), ""), value)


def _resolve_value(value: str, env: Mapping[str, str]) -> str:
    if portexpr.is_placeholder(value):
        port = portexpr.resolve(value, env)
        # unknown/non-numeric var - leave the placeholder as-is
        return value if port is None else str(port)
    return envsubst(value, env)


def resolve_process_config(row: dict[str, str], env: dict[str, str]) -> dict[str, str]:
    """The row as torq.sh would start it: `env` (build_env's) over the
    caller's own environment, which torq.sh's envsubst also sees. Refuses a
    port the base port pushes outside 1..65535: no process can listen there,
    and leaving the cell unresolved would read as "unknown" rather than as
    the operator's mistake (#2609)."""
    env = {**os.environ, **env}
    port = portexpr.evaluate(row.get("port"), env)
    if port is not None and not portexpr.in_range(port):
        raise PortOutOfRange(
            f"{row.get('procname', '?')} would listen on port {port} "
            f"({row['port']} with KDBBASEPORT={env.get('KDBBASEPORT', '?')}) - "
            f"every port must be 1..{portexpr.MAX_PORT}: choose a "
            f"{'lower' if port > portexpr.MAX_PORT else 'higher'} --base-port"
        )
    return {field: _resolve_value(value, env) for field, value in row.items()}
