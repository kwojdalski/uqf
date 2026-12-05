"""scripts/hdb/sort_lib.q in a q of its own: the script defines its names in the
root context and sets `sym`, so it is never loaded into a test runner."""

from __future__ import annotations

import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]


def _run(q_binary, tmp_path: Path, body: str) -> subprocess.CompletedProcess[str]:
    q, env = q_binary
    script = tmp_path / "run.q"
    script.write_text('system "l scripts/hdb/sort_lib.q";\n' + body + "\nexit 0\n")
    return subprocess.run(
        [q, str(script), "-q"], capture_output=True, text=True, timeout=120,
        env=env, cwd=ROOT, stdin=subprocess.DEVNULL, check=False,
    )  # fmt: skip


def test_the_sampled_stamp_pairs_are_distinct(q_binary, tmp_path):
    """GH2-2: past stamp_full_rows the pairs are dealt, never drawn with
    replacement. Sampling as many pairs as there are, every pair is judged
    once: of 999 pairs with every other one backwards, exactly 500 are."""
    out = _run(
        q_binary,
        tmp_path,
        "stamp_full_rows:10; stamp_sample_pairs:999; n:1000;\n"
        "r:stamp_order[n#`a;n#`x;raze flip (2*til 500;-1+2*til 500)];\n"
        '-1 "checked=",string[r`checked]," backwards=",string r`backwards;',
    )
    assert "checked=999 backwards=500" in out.stdout, out.stdout + out.stderr


def test_a_partition_in_another_segment_is_refused_by_name(q_binary, tmp_path):
    """GH2-1: q maps a partition from whichever segment holds it, but the
    staged rewrite swaps in only where .Q.par puts it. A partition elsewhere
    is named, never reported as already in order."""
    root, a, b = (tmp_path / n for n in ("root", "a", "b"))
    for d in (root, a, b):
        d.mkdir()
    (root / "par.txt").write_text(f"{a}\n{b}\n")
    out = _run(
        q_binary,
        tmp_path,
        f'root:hsym `$"{root}"; dt:2026.01.01;\n'
        'seg:$[`a=last ` vs first ` vs first ` vs .Q.par[root;dt;`tq]; "b"; "a"];\n'
        f'p:hsym `$"{tmp_path}/",seg,"/2026.01.01/tq/";\n'
        "p set .Q.en[root] ([] sym:`b`a`c; px:1 2 3f);\n"
        "r:@[sort_partition[root;dt;`tq;];(enlist `sym)!enlist `p;{[e] e}];\n"
        '-1 "said=",$[10h=type r; r; .Q.s1 r];',
    )
    said = next((ln for ln in out.stdout.splitlines() if ln.startswith("said=")), "")
    assert "sort: tq 2026.01.01 is not where .Q.par puts it" in said, out.stdout + out.stderr
    assert "swaps in only there - move " in said
