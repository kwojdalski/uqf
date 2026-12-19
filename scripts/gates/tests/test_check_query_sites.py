"""Tests for the query-sites rule, `scripts/gates/policy/query_sites.py` (#3001)."""

from __future__ import annotations

import importlib.util
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]

_SPEC = importlib.util.spec_from_file_location(
    "query_sites", REPO / "scripts" / "gates" / "policy" / "query_sites.py"
)
assert _SPEC and _SPEC.loader
gate = importlib.util.module_from_spec(_SPEC)
sys.modules["query_sites"] = gate
_SPEC.loader.exec_module(gate)

FILE = "src/etl/core/thing.q"


def _problems(tmp_path: Path, body: str, unwired: dict | None = None) -> list[str]:
    """The gate over a one-file tree, with the real tree's UNWIRED list out of the way."""
    f = tmp_path / FILE
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_text("\\d .qetl.thing\n" + body)
    return gate.problems(tmp_path, unwired=unwired or {})


def test_the_real_tree_is_clean():
    assert gate.problems(REPO) == []


def test_the_command_runs_and_passes():
    r = subprocess.run(
        [sys.executable, "scripts/gates/check.py", "query-sites"],
        cwd=REPO,
        capture_output=True,
        text=True,
        check=False,
    )
    assert r.returncode == 0, r.stderr
    assert "query site" in r.stdout


def test_a_functional_select_off_the_road_is_refused_with_its_line(tmp_path):
    found = _problems(tmp_path, "read:{[t] ?[t;();0b;`x`y!`x`y]}\n")
    assert len(found) == 1 and found[0].startswith(f"{FILE}:2:")


def test_a_space_before_the_bracket_is_still_a_query_site(tmp_path):
    """#3542 SC-6."""
    found = _problems(tmp_path, "read:{[t] ? [t;();0b;`x`y!`x`y]}\ndrop:{[t] ![t;();0b;`x]}\n")
    assert len(found) == 2


def test_the_vector_conditional_is_not_a_query(tmp_path):
    assert _problems(tmp_path, "pick:{[c;a;b] ?[c;a;b]}\nnest:{[c;a;b] ?[c;?[c;a;b];b]}\n") == []


def test_a_delete_is_a_query_site_too(tmp_path):
    assert len(_problems(tmp_path, "drop:{[t] ![t;();0b;enlist `x]}\n")) == 1


def test_a_definition_that_calls_the_road_is_wired(tmp_path):
    body = "read:{[t] .qetl.query.local[`storage;{[t] ?[t;();0b;`x`y!`x`y]};enlist t]}\n"
    assert _problems(tmp_path, body) == []


def test_a_second_query_beside_a_wired_one_is_refused(tmp_path):
    """#3402: any `.qetl.query.` call in the definition wired every site in it, so a
    query run directly beside one logged through the road passed unseen."""
    body = (
        "f:{[t]\n"
        "    a:.qetl.query.local[`storage;{[t] ?[t;();0b;()]};enlist t];\n"
        "    b:?[t;();0b;()];\n"
        "    a,b}\n"
    )
    found = _problems(tmp_path, body)
    assert len(found) == 1 and found[0].startswith(f"{FILE}:4:"), found


def test_the_road_in_a_neighbouring_definition_does_not_count(tmp_path):
    body = "a:{[t] .qetl.query.local[`storage;{[t] t};enlist t]}\nb:{[t] ?[t;();0b;`x`y!`x`y]}\n"
    assert len(_problems(tmp_path, body)) == 1


def test_a_line_that_says_why_it_is_not_a_query_is_allowed(tmp_path):
    assert (
        _problems(tmp_path, "drop:{[t] ![t;();0b;enlist `x]}  / not a query: drops a column\n")
        == []
    )


def test_a_helper_that_does_not_run_the_query_is_no_road(tmp_path):
    """D6: `rows` and `say` evaluate or print what they are handed, unlogged."""
    body = (
        "a:{[t] .qetl.query.rows[?[t;();0b;()]]}\n"
        "b:{[t] .qetl.query.say[`info;`storage;?[t;();0b;()];()!()]}\n"
    )
    found = _problems(tmp_path, body)
    assert [f.split(":")[1] for f in found] == ["2", "3"], found


def test_the_exemption_in_a_string_literal_exempts_nothing(tmp_path):
    """D7: a log message quoting the marker is not the marker."""
    body = 'd:{[t] r:?[t;();0b;()]; log["skipped / not a query: cache"]; r}\n'
    assert len(_problems(tmp_path, body)) == 1


def test_a_gateway_call_off_the_road_is_refused(tmp_path):
    found = _problems(
        tmp_path, 'ask:{[h] h(`.gw.syncexec;"1";`rdb)}\nfetch:{[h] h(`.dataaccess.getdata;()!())}\n'
    )
    assert len(found) == 2


def test_a_comment_or_a_string_is_not_code(tmp_path):
    body = '/ ?[t;();0b;()] and .gw.syncexec in a comment\nmsg:"?[t;();0b;()] .gw.x"\n'
    assert _problems(tmp_path, body) == []


def test_an_unwired_file_is_skipped_and_a_missing_one_is_reported(tmp_path):
    found = _problems(
        tmp_path,
        "read:{[t] ?[t;();0b;`x`y!`x`y]}\n",
        {FILE: "later", "src/etl/core/gone.q": "later"},
    )
    assert len(found) == 1 and "gone.q" in found[0]


def test_a_block_comment_and_the_text_after_a_lone_backslash_are_not_code(tmp_path):
    """q reads neither: a `/` line opens a block a `\\` line closes, and a `\\`
    line outside a block ends the file (#3187, GATES-16)."""
    body = (
        "/\nold:{[t] ?[t;();0b;`x`y!`x`y]}\n\\\n"
        "live:{[t] ?[t;();0b;`x`y!`x`y]}\n"
        "\\\nnotes:{[t] ?[t;();0b;`x`y!`x`y]}\n"
    )
    found = _problems(tmp_path, body)
    assert len(found) == 1 and found[0].startswith(f"{FILE}:5:"), found


def test_the_rank_5_and_6_selects_are_query_sites_too(tmp_path):
    """`?[t;c;b;a;n]` and `?[t;c;b;a;n;(g;cn)]` were not read as queries (GATES-11)."""
    body = "head:{[t] ?[t;();0b;();10]}\nsorted:{[t] ?[t;();0b;();10;(idesc;`x)]}\n"
    found = _problems(tmp_path, body)
    assert [f.split(":")[1] for f in found] == ["2", "3"], found


def test_a_parenthesized_or_applied_verb_is_a_query_site_too(tmp_path):
    """T15: `(?)[t;c;b;a]` and `.[?;(t;c;b;a)]` run the same query."""
    body = "a:{[t] (?)[t;();0b;()]}\nb:{[t] .[?;(t;();0b;())]}\nc:{[t] (!) [t;();0b;`x]}\n"
    assert len(_problems(tmp_path, body)) == 3
    assert _problems(tmp_path, "d:{[c;a;b] (?)[c;a;b]}\n") == []


def test_eval_of_a_verb_headed_list_and_dot_applied_verb_are_query_sites(tmp_path):
    """GATEMUT G9: eval (?;...), (?) . (...) and ( ? )[...]."""
    body = "a:{[t] eval (?;t;();0b;())}\nb:{[t] (?) . (t;();0b;())}\nc:{[t] ( ? )[t;();0b;()]}\n"
    assert len(_problems(tmp_path, body)) == 3


def test_the_vector_conditional_in_a_list_is_not_a_query(tmp_path):
    assert _problems(tmp_path, ".x.capped:{[c] (?;(>;c;100);100;c)}\n") == []


def test_a_dictionary_built_with_the_bang_verb_is_not_a_query(tmp_path):
    assert _problems(tmp_path, "d:{[k;v] (!) . (k;v)}\nv:{[x] x in (?;!)}\n") == []


def test_a_wired_call_with_a_space_before_its_bracket_is_wired(tmp_path):
    """GATEMUT G10: a false positive."""
    body = "h:{[t;s] .qetl.query.run [s;{[t;u] ?[t;();0b;()]}[t]]}\n"
    assert _problems(tmp_path, body) == []


def test_a_site_in_the_args_of_local_is_evaluated_before_the_road_runs(tmp_path):
    """GATEMUT G11."""
    body = "f:{[t] .qetl.query.local[`zz;{x};enlist ?[t;();0b;()]]}\n"
    assert len(_problems(tmp_path, body)) == 1
    ok = "f:{[t] .qetl.query.local[`zz;{[t] ?[t;();0b;()]};enlist t]}\n"
    assert _problems(tmp_path, ok) == []
