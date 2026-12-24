"""The one rule for a string with bytes that are not UTF-8 is written three times in q, because each
runs where the others are not loaded: qjson.UTF8 (a query's result and error), settings/default.q
(a published log message, a gateway error) and gateway/browse.q (the Desk). They must agree."""

from __future__ import annotations

import re
import subprocess
from pathlib import Path

from test_json_reports import needs_q, q_interpreter

from uqs import qjson

REPO = Path(__file__).resolve().parents[3]

#: Strings that are valid, cut short, overlong, surrogate, past U+10FFFF, or a stray continuation.
_CASES = [
    '"plain"',
    '"caf\\351"',
    '"\\303\\251"',
    'enlist "\\303"',
    '"a\\200b"',
    '"\\355\\240\\200"',
    '"\\360\\200\\200\\200"',
    '"\\364\\220\\200\\200"',
    '"\\360\\237\\230\\200x"',
    '"\\377\\376"',
    '""',
]


def _lambda(path: str, name: str) -> str:
    text = (REPO / path).read_text()
    match = re.search(rf"^{name}:(\{{.*?^    o\}})", text, re.S | re.M)
    assert match, (path, name)
    return match[1]


@needs_q
def test_the_three_utf8_routines_agree(tmp_path):
    names = {
        "qjson": qjson.UTF8,
        "default": _lambda("scripts/torqconfig/settings/default.q", "uqf_utf8"),
        "browse": _lambda("scripts/torqcode/gateway/browse.q", "browse_utf8"),
    }
    lines = [f"{k}:{v};" for k, v in names.items()]
    lines.append(f"c:({';'.join(_CASES)});")
    lines += [f"-1 .Q.s1 {k} each c;" for k in names] + ["exit 0"]
    script = tmp_path / "u.q"
    script.write_text("\n".join(lines) + "\n")
    done = subprocess.run(
        [str(q_interpreter()), str(script), "-q"], capture_output=True, text=True, timeout=60
    )
    assert done.returncode == 0, done.stdout + done.stderr
    qjson_out, default_out, browse_out = done.stdout.strip().splitlines()
    assert "\\357\\277\\275" in qjson_out, qjson_out
    assert qjson_out == default_out == browse_out
