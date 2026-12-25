"""The one rule for a string with bytes that are not UTF-8 is written three times in q, because each
runs where the others are not loaded: qjson.UTF8 (a query's result and error), settings/default.q
(a published log message, a gateway error) and gateway/browse.q (the Desk). They must agree."""

from __future__ import annotations

import re
import subprocess
from pathlib import Path

from test_json_reports import needs_q, q_interpreter

from uqs import kola_safe, qjson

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


@needs_q
def test_the_walk_repairs_text_at_any_depth_and_leaves_the_rest_alone(tmp_path):
    """UTF8_WALK is the road for a program whose answer holds text a client wrote: a table's text
    column, a dictionary's value and a list in a list are made valid UTF-8, and an answer with no
    such text comes back as it was."""
    script = tmp_path / "w.q"
    script.write_text(
        f"w:{kola_safe.UTF8_WALK};\n"
        'bad:"c"$99 97 102 233; good:"c"$99 97 102 195 169;\n'
        "t:([] n:1 2; q:(bad;good); s:`a`b);\n"
        "r:w t; -1 .Q.s1 (r`n;r`q;r`s);\n"
        "d:w `a`b!(bad;(good;enlist bad)); -1 .Q.s1 d;\n"
        "k:w ([k:1 2] q:(bad;good)); -1 .Q.s1 k;\n"
        "p:([] n:1 2; s:`a`b); -1 .Q.s1 (w p)~p;\n"
        "-1 .Q.s1 w 42; exit 0\n"
    )
    done = subprocess.run(
        [str(q_interpreter()), str(script), "-q"], capture_output=True, text=True, timeout=60
    )
    assert done.returncode == 0, done.stdout + done.stderr
    lines = done.stdout.splitlines()
    assert lines[0] == '(1 2;("caf\\357\\277\\275";"caf\\303\\251");`a`b)', lines
    assert "caf\\357\\277\\275" in lines[1] and "caf\\351" not in lines[1], lines
    assert "caf\\357\\277\\275" in lines[2], lines
    assert lines[3:5] == ["1b", "42"], lines
