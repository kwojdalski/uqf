"""Tests for the q traps this repository checks for - that each rule FIRES.

A checker nobody has seen fail is a checker that might match nothing. This
repository has hit that failure mode three times: a lint hook scoped to a
path that matched 4 of 47 files, a drift test that skipped 5 of 5 cases, and
a `.replace()` against an anchor that was not there. So every rule gets a
sample it must flag and a sample it must not.

The must-NOT-flag cases are the more important half. Each is real code from
this repository that an earlier, naive version of the rule wrongly flagged -
`cross_ref_price_at` in particular, whose trailing-semicolon projection is
correct and which the first draft of the `@` rule reported as a bug.

## Why these now drive a binary

Thirteen of the fifteen rules moved to the standalone q linter, so the
corpus below is checked against `qlinter` rather than against Python
functions. The corpus is the part worth keeping: it is this repository's
accumulated evidence about what must and must not be flagged, and it is
still the thing that would catch the linter silently ceasing to match.

`_flagged` runs the real binary over a snippet on stdin, which also means
these tests exercise the same path the hook does. They skip when the linter
is not installed, because a missing tool is not a failing rule - but the
hook itself refuses in that case rather than passing vacuously.
"""

from __future__ import annotations

import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

# scripts/ is not a package, so the checker is loaded by path. It must be
# registered in sys.modules BEFORE exec_module: @dataclass resolves its
# annotations through sys.modules[cls.__module__], which is None for a module
# that is mid-import, and fails with a bare "'NoneType' has no attribute
# '__dict__'" that says nothing about the real cause.
_SPEC = importlib.util.spec_from_file_location(
    "q_traps", Path(__file__).resolve().parents[1] / "policy" / "q_traps.py"
)
assert _SPEC and _SPEC.loader
cqt = importlib.util.module_from_spec(_SPEC)
sys.modules["q_traps"] = cqt
_SPEC.loader.exec_module(cqt)

QLINTER = os.environ.get("QLINTER") or shutil.which("qlinter")
needs_linter = pytest.mark.skipif(
    QLINTER is None,
    reason="qlinter is not installed; see scripts/gates/policy/q_traps.py for the install",
)


def _flagged(source: str, code: str, name: str = "t.q") -> list:
    """The linter's findings of one code over a snippet, through stdin.

    stdin rather than a temporary file so the snippet is linted exactly as
    an unsaved editor buffer would be, and so `name` can claim a path the
    filesystem does not have.

    Returns `cqt.Finding` rather than raw JSON so the assertions below read
    the same as when these rules were Python functions - the corpus is the
    point, and rewriting every assertion would have risked changing what it
    claims while moving it.
    """
    if QLINTER is None:
        pytest.skip("qlinter is not installed; see scripts/gates/policy/q_traps.py")
    result = subprocess.run(
        [QLINTER, "-", "--stdin-filename", name, "--format", "json", "--profile", "uqf"],
        input=source,
        capture_output=True,
        text=True,
        check=False,
    )
    assert result.returncode in (0, 1), result.stderr
    return [
        cqt.Finding(
            path=f["path"], line=f["line"], rule=f["rule"], detail=f["detail"], why=f["why"]
        )
        for f in json.loads(result.stdout or "[]")
        if f["code"] == code
    ]


# ------------------------------------------------------------ bare slash


def test_a_lone_slash_is_flagged():
    found = _flagged("a:1\n/\nb:2\n", "QP001")
    assert len(found) == 1
    assert found[0].line == 2


def test_the_intended_blank_comment_line_is_not_flagged():
    """`/ .` is what this repo uses, and must stay quiet."""
    assert not _flagged("/ header\n/ .\n/ more\n", "QP001")


def test_a_normal_comment_is_not_flagged():
    assert not _flagged("/ this is prose\n", "QP001")


# ------------------------------------------------- reserved parameters


@pytest.mark.parametrize("name", ["desc", "tables", "sv", "load"])
def test_each_name_that_has_bitten_this_repo_is_flagged(name):
    found = _flagged("f:{[" + name + ";ok] ok}", "QF001")
    assert len(found) == 1
    assert name in found[0].detail


def test_a_safe_parameter_name_is_not_flagged():
    assert not _flagged("f:{[label;ok] ok}", "QF001")


def test_the_repo_s_own_renames_are_not_flagged():
    """timer_desc, sub_tables and label are the fixes; they must stay quiet."""
    src = "f:{[timer_desc;sub_tables;label] 1}"
    assert not _flagged(src, "QF001")


def test_a_reserved_name_in_prose_is_not_flagged():
    assert not _flagged("/ this mentions {[desc;x] ...} in a comment", "QF001")


# ------------------------------------------------------------- `. ()`


def test_applying_to_an_empty_list_is_flagged():
    assert _flagged("r:f . ()", "QA004")


def test_the_correct_niladic_application_is_not_flagged():
    assert not _flagged("r:f . enlist(::)", "QA004")


# ------------------------------------------------- multiparam under @


def test_a_two_parameter_lambda_under_at_is_flagged():
    found = _flagged("r:@[{[a;b] a+b};x;{0n}]", "QA003")
    assert len(found) == 1
    # The wording is the linter's, not this repository's; what the corpus
    # claims is that a 2-parameter lambda under unary @ is reported, and
    # that the count appears so a reader knows which lambda.
    assert "2" in found[0].detail


def test_the_smoke_check_bug_shape_is_flagged():
    """The actual bug: a 2-parameter lambda trapped with a pair."""
    src = "m:@[{[h;t] h(meta;t)};(h;tbl);{[e] (::)}]"
    assert _flagged(src, "QA003")


def test_a_one_parameter_lambda_under_at_is_not_flagged():
    assert not _flagged("m:@[{[t] h t};tbl;{(::)}]", "QA003")


def test_a_trailing_semicolon_projection_is_not_flagged():
    """`cross_ref_price_at`'s real shape, which the first draft flagged.

    Four parameters, three supplied, trailing `;` leaving one open - so the
    projection is unary and the code is correct.
    """
    src = (
        "cross_ref_price_at:{[quotes;sym;ref_size;t]\n"
        "    @[{[quotes;sym;ref_size;t] first cross_book_at[quotes;sym;t]`mid}"
        "[quotes;sym;ref_size;];t;{0n}]};"
    )
    assert not _flagged(src, "QA003")


def test_a_partially_applied_projection_is_not_flagged():
    """`@[{[spec;w] ...}[spec];w;{x}]` - two params, one supplied, so unary."""
    src = "@[{[spec;w] f[spec;w]}[spec];w;{x}]"
    assert not _flagged(src, "QA003")


def test_a_lambda_body_containing_braces_is_matched_correctly():
    """Brace-matching, not a regex: a nested lambda must not end the body."""
    src = "@[{[a;b] {x+1} each a}[a];b;{0n}]"
    assert not _flagged(src, "QA003")


def test_a_named_function_under_at_is_not_flagged():
    """Arity is not local information, so this is deliberately out of scope."""
    assert not _flagged("@[some.func;x;{0n}]", "QA003")


def test_dot_apply_with_an_argument_list_is_not_flagged():
    """`.[f;(a;b);h]` genuinely takes an argument list - only `@` is unary."""
    assert not _flagged(".[{[a;b] a+b};(x;y);{0n}]", "QA003")


# --------------------------------------------------- reserved locals


def test_the_var_bug_is_flagged():
    """The real bug: `var:credential_var source` in source_contract.q.

    `var` is variance. Assigning it as a lambda local throws `assign at LOAD
    time and aborts the rest of the file, leaving a half-populated namespace -
    and the parameter-name rule cannot see it, because it is not a parameter.
    Sixth reserved-name collision in this repo, first as a local.
    """
    bug = "f:{[source]\n    var:credential_var source;\n    v:getenv `$var;\n    }"
    found = _flagged(bug, "QF003")
    assert len(found) == 1
    assert "var" in found[0].detail


def test_the_rename_is_not_flagged():
    ok = "f:{[source]\n    env_var:credential_var source;\n    }"
    assert not _flagged(ok, "QF003")


def test_a_namespace_level_definition_is_not_flagged():
    """Outside a lambda the same name is legal - it defines `.ns.var`."""
    assert not _flagged("\\d .qetl.source\nvar:1\n", "QF003")


def test_a_qsql_column_alias_is_not_flagged():
    """`select max:max px` is an alias, not an assignment."""
    assert not _flagged("f:{[t] select max:max px from t}", "QF003")


def test_a_global_assignment_through_a_symbol_is_not_flagged():
    """Backtick-set is absolute and unambiguous, so it is not a local."""
    assert not _flagged("f:{[x] `var set x;}", "QF003")


# ------------------------------------------------ underscore params


def test_an_underscore_parameter_is_flagged():
    """`_` is q's drop operator, so applying such a lambda throws `'match`.

    It parses and projects without complaint and fails only when applied -
    `bounded_worker.q` loaded cleanly, planned its windows, and died on the
    first publish.
    """
    found = _flagged("f:{[a;_] a+1}" + "\n", "QF002")
    assert len(found) == 1
    assert "_" in found[0].detail


def test_the_conventional_replacement_is_not_flagged():
    assert not _flagged("f:{[a;unused] a+1}" + "\n", "QF002")


def test_a_snake_case_parameter_is_not_flagged():
    """Names merely containing an underscore are the norm in this tree."""
    assert not _flagged("f:{[from_ts;to_ts] 1}" + "\n", "QF002")


def test_an_underscore_in_a_comment_is_not_flagged():
    assert not _flagged("/ mentions {[a;_] x} in prose" + "\n", "QF002")


# -------------------------------------------------- overlong throws


def test_a_long_thrown_message_is_flagged():
    """q truncates a thrown string at 255 bytes, silently."""
    msg = "x" * 260
    found = _flagged("f:{[x] '\"" + msg + '"}', "QB004")
    assert len(found) == 1
    # q-lint 0.15.0 counts bytes, as q truncates by bytes (q-lint #230).
    assert "260 bytes" in found[0].detail


def test_a_short_thrown_message_is_not_flagged():
    assert not _flagged('f:{[x] \'"too small"}', "QB004")


def test_a_message_containing_an_apostrophe_is_measured_correctly():
    """The case that broke the first two drafts.

    `'"cannot normalize '",s,"' to a pair"` contains the sequence `'"` inside
    its own text, so a naive scan started from there and ran past the end of
    the function - reporting a 150-character message as 5142 once it had
    swallowed the rest of the file.
    """
    src = (
        "normalize:{[s]\n"
        '    if[not ok s; \'"normalize: cannot normalize \'",s,"\' to a 6-letter pair"];\n'
        "    `$s};\n"
    )
    assert not _flagged(src, "QB004")


def test_a_dollar_bracket_throw_does_not_swallow_the_next_function():
    """The case that broke the first draft.

    A throw inside `$[...]` closes with `]}`, not `];`, so scanning to the
    next `];` ran into the following function's string literals.
    """
    src = (
        "owner:{[c]\n"
        "    $[c in a; `q;\n"
        '      \'"owner: not an assigned concern, so the split needs amending"]}\n'
        "\n"
        'other:{[x] "' + "y" * 300 + '"}\n'
    )
    assert not _flagged(src, "QB004")


def test_a_long_message_inside_a_comment_is_not_flagged():
    """Prose can contain anything, including an apostrophe and a quote."""
    src = "/ this comment mentions '\"" + ("z" * 400) + '"\nf:{[x] x}\n'
    assert not _flagged(src, "QB004")


def test_interpolated_values_are_not_counted():
    """Only literal text is counted, so a match is unambiguous.

    The real budget is tighter once values are substituted; the threshold
    sits below 255 to leave room for them.
    """
    src = 'f:{[x] \'"short: ",string[x]," also short"}'
    assert not _flagged(src, "QB004")


# ------------------------------------------------------ self comparison


def test_a_self_comparison_in_a_where_clause_is_flagged():
    found = _flagged("select from t where dataset=dataset, ts<x", "QB001")
    assert len(found) == 1
    assert "dataset=dataset" in found[0].detail


def test_the_repo_s_renamed_parameters_are_not_flagged():
    assert not _flagged("select from t where dataset=ds", "QB001")


def test_arithmetic_on_the_same_name_is_not_flagged():
    """`x+x` and `x&x` are legitimate; only `=` and `~` are nonsensical."""
    assert not _flagged("select from t where x+x>0", "QB001")


def test_a_self_comparison_outside_qsql_is_not_flagged():
    """Scoped to qSQL, so a non-query line does not fire."""
    assert not _flagged("flag:a=a", "QB001")


# ---------------------------------------------------------------- wiring


# ------------------------------------------- interior `like` wildcard


def _like(src: str):
    return _flagged(src, "QB002")


def test_an_interior_wildcard_is_flagged():
    """q throws a bare 'nyi on this, naming nothing - so it reads as a
    broken tool rather than a broken pattern."""
    assert _like('x:s like "*a*b*";')


def test_a_wildcard_with_text_on_both_sides_is_flagged_without_a_trailing_star():
    assert _like('x:s like "*a*d";')


def test_the_finding_quotes_the_pattern():
    # "an interior wildcard exists somewhere on this line" is not actionable
    # when the line holds two like tests.
    (finding,) = _like('x:s like "*a*b*";')
    assert '"*a*b*"' in finding.detail


def test_a_leading_and_trailing_star_is_fine():
    """The form the whole repository uses. Flagging it would make the rule
    fire on 30-odd correct lines and get the checker switched off."""
    assert not _like('x:s like "*abc*";')


def test_a_leading_star_alone_is_fine():
    assert not _like('x:s like "*abc";')


def test_a_trailing_star_alone_is_fine():
    assert not _like('x:s like "abc*";')


def test_no_wildcard_at_all_is_fine():
    assert not _like('x:s like "abc";')


def test_a_character_class_is_not_a_wildcard():
    """`[abc]` is a class and `?` is a single-character wildcard; q handles
    both. Only `*` has the restriction."""
    assert not _like('x:s like "*[abc]*";')
    assert not _like('x:s like "*a?c*";')


def test_a_pattern_in_a_comment_is_ignored():
    assert not _like('/ s like "*a*b*" would throw')


@needs_linter
def test_the_real_repository_has_none():
    """Asserted against the tree rather than a sample: the rule was written
    after the trap was hit, so it has to be true of the code that exists.

    Through the checker's own file list, which excludes the vendored trees
    this repository must not edit.
    """
    found = [
        f
        for f in cqt._linter_findings(QLINTER, cqt._tracked_q_files())
        if f.rule.startswith("QB002")
    ]
    assert not found, found


# --------------------------------------------- unparenthesised `sv`


def _sv(body: str):
    """The snippet as a COMPLETE lambda.

    These used to be bare fragments, which suited a line-by-line regex. The
    linter reads structure, so an unbalanced fragment trips the delimiter
    rule (QE001) and never reaches this one - the check would have looked
    like it stopped working when it had only stopped being reachable.
    """
    return _flagged("f:{[clash;xs] " + body + "}\n", "QB003")


def test_a_join_after_sv_is_flagged():
    """The live shape: four instances of this existed, each with a passing
    test, because the tests asserted the NAME appeared and it did - right
    before the wreckage."""
    assert _sv('\'"claimed by ",", " sv string clash," - two workers share it"')


def test_the_finding_quotes_the_offending_fragment():
    (finding,) = _sv('\'"a ",", " sv string xs," b"')
    # Since q-lint 0.14.9 the detail quotes the tail that sv swallows.
    assert '," b"' in finding.detail


def test_a_parenthesised_sv_is_correct_and_not_flagged():
    assert not _sv('\'"claimed by ",(", " sv string clash)," - two workers share it"')


def test_an_sv_that_ends_the_expression_is_not_flagged():
    """`...,(", " sv string xs)];` with nothing after it is the common,
    correct form. Flagging it would fire on every correct line in the tree."""
    assert not _sv('\'"missing: ",", " sv string missing];')


def test_a_commented_example_is_ignored():
    assert not _sv('/ \'"a ",", " sv string xs," b" is the trap')


@needs_linter
def test_the_real_repository_is_clean():
    """Against the tree, not a sample. The rule was written after four live
    instances were found and fixed, so it has to hold for the code that
    exists.

    Scoped through the checker's OWN file list rather than a raw
    `git ls-files`: `lib/torq` is vendored and never edited, and it
    does carry an instance of this trap. Holding this repository to a rule
    it cannot act on in a tree it must not touch is how a gate gets
    switched off.
    """
    found = [
        f
        for f in cqt._linter_findings(QLINTER, cqt._tracked_q_files())
        if f.rule.startswith("QB003")
    ]
    assert not found, found


def test_every_rule_left_here_is_still_called():
    """A rule defined but never called would pass silently - this checker's
    own version of the bug it exists to catch.

    The registries this used to compare against are gone with the thirteen
    rules that moved, so it reads `main` instead: the one that stayed must
    appear there, and a second rule added later must be wired in rather than
    merely written.

    `rule_bare_remote_table` was the other survivor until it moved to
    tests/q/test_source_contract.q, where it is read from the source text of
    every file under src/etl/sources/ rather than from a Python rule.
    """
    import inspect

    defined = {n for n in dir(cqt) if n.startswith("rule_")}
    assert defined == {"rule_reserved_name_in_embedded_q"}, f"unexpected rule(s) here: {defined}"
    called = inspect.getsource(cqt.run)
    unwired = {n for n in defined if n not in called}
    assert not unwired, f"defined but never called: {unwired}"


@needs_linter
def test_the_delegated_rules_are_the_ones_the_linter_has():
    """The split is only safe while the linter really carries the codes this
    file gave up. If one disappeared upstream, this repository would lose a
    check and nothing else would say so. An opt-out for a code the linter no
    longer has is dead, and would silently exempt whatever reuses the code.
    """
    assert QLINTER is not None  # narrowed by @needs_linter, but not for the type checker
    listed = set(cqt._catalogue(QLINTER))
    missing = (cqt.EXTRA_CODES | set(cqt.OPTED_OUT)) - listed
    assert not missing, f"no longer in the linter's catalogue: {missing}"


@needs_linter
def test_every_correctness_rule_is_gated_unless_opted_out():
    """#965: the gate is the linter's correctness set minus the opt-outs, so a
    rule added upstream is enforced the day the pin moves. It was thirteen
    hand-listed codes, and QB010 was not one of them.
    """
    assert QLINTER is not None
    listed = subprocess.run([QLINTER, "--rules"], capture_output=True, text=True, check=True)
    correctness = {
        line.split()[0]
        for line in listed.stdout.splitlines()
        if line.split()[1] in ("[syntax]", "[application]", "[correctness]", "[domain]")
    }
    assert len(correctness) >= 40, sorted(correctness)
    gated = {c for c in cqt._catalogue(QLINTER) if cqt._gated(c)}
    assert gated == (correctness | cqt.EXTRA_CODES) - set(cqt.OPTED_OUT)
    assert all(reason.strip() for reason in cqt.OPTED_OUT.values())


def test_apply_not_subtract_is_flagged_and_gated():
    """QB010, the rule the thirteen-code list missed: `a -1` applies `a`."""
    found = _flagged("a:5; b:a -1\n", "QB010")
    assert len(found) == 1, found
    assert cqt._gated("QB010")
    assert not _flagged("a:5; b:a - 1\n", "QB010")


# ------------------------------------------------------- the pinned version


def test_the_pin_is_a_release_tag():
    assert re.fullmatch(r"v\d+\.\d+\.\d+", cqt._pinned_version())


def test_every_written_mention_of_the_pin_agrees():
    """#969: the version was written in four files with nothing holding them
    equal. CI and install.sh now read .qlinter-version; the prose that
    quotes an install command must quote the same tag.
    """
    pinned = cqt._pinned_version()
    for name in ("docs/reference/environment.md", "CLAUDE.md"):
        tags = re.findall(r"q-lint --tag (v[\d.]+)", (cqt.REPO / name).read_text())
        assert tags, f"{name} no longer quotes the install command"
        assert set(tags) == {pinned}, f"{name} quotes {tags}, the pin is {pinned}"
    for name in (".github/actions/install-qlinter/action.yml", "install.sh"):
        text = (cqt.REPO / name).read_text()
        assert ".qlinter-version" in text, f"{name} no longer reads the pin"
        assert not re.search(r"QLINT_VERSION[:=]\s*\"?v\d", text), f"{name} writes its own pin"


def _fake_linter(tmp_path: Path, version: str) -> str:
    fake = tmp_path / "qlinter"
    fake.write_text(f"#!/bin/sh\necho 'qlinter {version}'\n")
    fake.chmod(0o755)
    return str(fake)


def test_another_installed_version_is_refused(tmp_path):
    message = cqt._check_version(_fake_linter(tmp_path, "0.1.0"))
    assert message is not None
    assert "v0.1.0" in message
    assert cqt._pinned_version() in message
    assert f"--tag {cqt._pinned_version()}" in message


def test_the_pinned_version_passes(tmp_path):
    assert cqt._check_version(_fake_linter(tmp_path, cqt._pinned_version()[1:])) is None


def test_the_checker_finds_the_repo_s_q_files():
    """Guards against the excluded-prefix logic matching everything - the
    checker would then report 0 files clean and exit 0.
    """
    files = cqt._tracked_q_files()
    rel = [str(f.relative_to(cqt.REPO)) for f in files]
    assert len(rel) > 50
    # The exclusion is on the PREFIX `lib/` - the vendored TorQ tree. It is
    # deliberately not a substring match: `tests/lib/` holds this repo's own
    # qUnit harness and the ETL doubles, which should be checked.
    assert not any(p.startswith("lib/") for p in rel)
    assert "tests/lib/etl_test_doubles.q" in rel


def test_the_type_gate_is_registered_in_the_scope_checker():
    """`ty` must be in the scope checker's gate list, not just in the config.

    A hook present in .pre-commit-config.yaml but absent from
    the hook-scopes rule is unenforced: it can narrow to a stale path and
    nothing complains - which is exactly how 43 of 47 files went unlinted.
    """
    scope_checker = Path(__file__).resolve().parents[1] / "policy" / "hook_scopes.py"
    text = scope_checker.read_text()
    assert 'TYPE_HOOKS = ("ty",)' in text
    assert '("type", TYPE_HOOKS)' in text


@needs_linter
def test_q_outside_src_tests_and_scripts_is_linted(tmp_path, capsys):
    """sidecars/ and uqs's attach/q/ were counted clean but never linted (#2538)."""
    for name in (".qlinter-version", ".qlinter.toml"):
        (tmp_path / name).write_text((cqt.REPO / name).read_text())
    for rel, src in {
        "src/a.q": "f:{[x] x+1}\n",
        "sidecars/demo/bad.q": "g:{[count] count+1}\n",
        "python/uqs/src/uqs/attach/q/bad.q": "h:{[prior] prior+1}\n",
    }.items():
        (tmp_path / rel).parent.mkdir(parents=True, exist_ok=True)
        (tmp_path / rel).write_text(src)
    subprocess.run(["git", "init", "-q"], cwd=tmp_path, check=True)
    assert cqt.run(tmp_path) == 1
    out = capsys.readouterr().err
    assert "sidecars/demo/bad.q:1: [QF001" in out
    assert "python/uqs/src/uqs/attach/q/bad.q:1: [QF001" in out


@needs_linter
def test_the_real_repo_is_clean():
    """The rules hold on every tracked .q file, so the hook is committable."""
    assert cqt.run(cqt.REPO) == 0


# ------------------------------------------- q embedded in Python strings


def _py_rule(source: str):
    return cqt.rule_reserved_name_in_embedded_q("t.py", source)


#: The offending column name, CONCATENATED rather than written whole.
#:
#: This file is itself scanned by the rule under test, so a fixture
#: containing the literal `([] cols:...` would make the checker report its
#: own tests - the same self-reference the rule already dodges for
#: docstrings. Building the string at runtime means no `ast.Constant` here
#: holds the pattern, so no exemption list is needed and the rule stays
#: honest about what it finds. (The rule does read a `+` chain as one string,
#: but with each non-literal operand - `_BAD_COL` here - standing in as a
#: placeholder that is no builtin, so these fixtures stay invisible to it.)
_BAD_COL = "".join(reversed("sloc"))  # a call the rule cannot read, so it stays a placeholder


def test_a_builtin_as_a_column_name_in_an_embedded_literal_is_flagged():
    # The exact shape that shipped in `uqs schema` and threw 'assign
    # against a live process. `cols` was already in RISKY_PARAM_NAMES; no
    # rule was looking in Python.
    source = 'expr = "([] name:string tables `; ' + _BAD_COL + ':count each x)"\n'
    found = _py_rule(source)
    assert len(found) == 1
    assert _BAD_COL in found[0].detail


# The four shapes #1332 found passing - each throws 'assign on KDB-X
# (`value "([k:1 2] cols:3 4)"`, `value "([cols:1 2] v:3 4)"`). The test
# SOURCE is built at runtime from `_BAD_COL`, so the Python handed to the rule
# holds the shape whole while this file holds no constant the rule would read.


def test_a_builtin_as_a_value_column_of_a_keyed_literal_is_flagged():
    source = 'expr = "([name:string tables `] ' + _BAD_COL + ':count each x)"\n'
    found = _py_rule(source)
    assert len(found) == 1
    assert _BAD_COL in found[0].detail


def test_a_builtin_as_the_key_column_of_a_keyed_literal_is_flagged():
    source = 'expr = "([' + _BAD_COL + ':`a`b] v:1 2)"\n'
    found = _py_rule(source)
    assert len(found) == 1
    assert _BAD_COL in found[0].detail


def test_a_builtin_after_an_f_string_placeholder_is_flagged():
    # The text after an f-string's first `{...}` is a separate constant that
    # does not contain `([`, so a rule reading constants one at a time never
    # looked at it. python/uqs/src/uqs/stack/uptime.py builds q this way.
    source = 'expr = f"([] name:{names}; ' + _BAD_COL + ':{counts})"\n'
    found = _py_rule(source)
    assert len(found) == 1
    assert _BAD_COL in found[0].detail


def test_a_builtin_in_a_concatenated_literal_is_flagged():
    source = 'expr = "([] name:string tables `;" + " ' + _BAD_COL + ':count each x)"\n'
    found = _py_rule(source)
    assert len(found) == 1
    assert _BAD_COL in found[0].detail
    # Reported once, for the whole expression - not again for a piece of it.
    assert found[0].line == 1


def test_a_placeholder_in_a_column_position_is_not_flagged():
    # What Python fills in at runtime is unknown here; reporting it would be
    # a guess, so it reads as a name that is no builtin.
    assert _py_rule('expr = f"([] {col}:1 2; n:{n})"\n') == []
    assert _py_rule('expr = "([] " + name + ":1 2)"\n') == []


def test_a_safe_keyed_literal_passes():
    assert _py_rule('expr = "([sym:`a`b] px:1 2; n:3 4)"\n') == []


def test_a_builtin_READ_inside_an_expression_is_not_flagged():
    # `count each cols each tables` uses the builtins as the functions they
    # are, which is correct and common. Flagging it would make the rule
    # useless, so only the column-name position counts.
    assert _py_rule('expr = "([] n:count each cols each tables `)"\n') == []


def test_a_docstring_is_not_scanned():
    # A docstring is prose ABOUT code, not code that reaches q - and the
    # rule's own docstring quotes the bad expression, so without this the
    # checker reports itself.
    source = '"""Example: ([] ' + _BAD_COL + ':1 2 3) is wrong."""\n'
    assert _py_rule(source) == []


def test_a_safe_column_name_passes():
    safe = 'expr = "([] name:string tables `; ncols:count each cols each tables `)"\n'
    assert _py_rule(safe) == []


def test_a_string_without_a_table_literal_is_ignored():
    # Deliberately conservative: only `([]` marks a string as embedded q. A
    # broader heuristic would start firing on English prose, and a gate that
    # cries wolf gets switched off rather than fixed.
    assert _py_rule('msg = "the value: something, count: 3"\n') == []


def test_unparseable_python_is_not_this_rule_s_problem():
    # ruff already reports a syntax error; this rule returning findings for
    # one would be noise attached to the wrong tool.
    assert _py_rule("def (\n") == []


def test_a_path_with_a_space_and_a_deleted_tracked_file_are_handled(tmp_path, monkeypatch):
    """`ls-files` split on whitespace made two paths of `a b.q`, and a tracked
    file deleted in the working tree was read and crashed the hook (#3187, GATES-18)."""
    for name in [n for n in os.environ if n.startswith("GIT_")]:
        monkeypatch.delenv(name)
    subprocess.run(["git", "init", "-q", str(tmp_path)], check=True)
    for name in ("a b.q", "gone.q", "kept.py"):
        (tmp_path / name).write_text("x:1\n")
    subprocess.run(["git", "-C", str(tmp_path), "add", "-A"], check=True)
    (tmp_path / "gone.q").unlink()
    (tmp_path / "new one.q").write_text("y:2\n")
    assert sorted(p.name for p in cqt._tracked_q_files(tmp_path)) == ["a b.q", "new one.q"]
    assert [p.name for p in cqt._python_files(tmp_path)] == ["kept.py"]


def test_a_bare_command_name_in_qlinter_env_is_resolved_on_path(tmp_path, monkeypatch):
    """`$QLINTER=qlinter-pinned` was read as a missing linter: only a path was
    tried, so the hook blamed an install that was there (GATES-20)."""
    fake = _fake_linter(tmp_path, cqt._pinned_version()[1:])
    named = tmp_path / "qlinter-pinned"
    Path(fake).rename(named)
    monkeypatch.setenv("PATH", f"{tmp_path}{os.pathsep}{os.environ.get('PATH', '')}")
    monkeypatch.setenv("QLINTER", "qlinter-pinned")
    assert cqt._qlinter() == (str(named), "")


def test_a_qlinter_env_that_names_nothing_is_the_cause_reported(tmp_path, monkeypatch, capsys):
    monkeypatch.setenv("QLINTER", str(tmp_path / "gone"))
    assert cqt.run(cqt.REPO) == 1
    err = capsys.readouterr().err
    assert "$QLINTER names" in err and "neither a file nor a command on PATH" in err


def test_a_root_with_no_pin_reads_this_checkout_s(tmp_path):
    """`--root` at a tree with no .qlinter-version threw FileNotFoundError (GATES-20)."""
    assert cqt._pinned_version(tmp_path) == cqt._pinned_version()
    assert cqt._check_version(_fake_linter(tmp_path, cqt._pinned_version()[1:]), tmp_path) is None


# ------------------------------------------------------------ .qlinter.toml


REPO = cqt.REPO


def _config(tmp_path: Path, extra: str) -> list:
    """The real .qlinter.toml with `extra` appended, as config_findings reads it."""
    (tmp_path / ".qlinter.toml").write_text((REPO / ".qlinter.toml").read_text() + extra)
    return cqt.config_findings(tmp_path)


def test_the_real_config_turns_off_no_gated_code():
    assert cqt.config_findings(REPO) == []


def test_a_per_file_ignore_of_a_gated_code_is_refused(tmp_path):
    """qlinter reads per-file-ignores itself: one line dropped QF001 for a file
    and q-traps called it clean (GATES3-5)."""
    out = _config(tmp_path, '"src/a.q" = ["QF001"]\n')
    assert [(f.rule, f.detail) for f in out] == [
        ("per-file-ignores", "`QF001` for src/a.q is gated by q-traps")
    ]
    assert "OPTED_OUT" in out[0].why


def test_a_global_ignore_of_a_gated_code_or_prefix_is_refused(tmp_path):
    root = tmp_path
    text = (REPO / ".qlinter.toml").read_text()
    (root / ".qlinter.toml").write_text(
        text.replace('ignore = ["QS001", "QS008", "QS010"]', 'ignore = ["QS001", "QF001", "QB"]')
    )
    out = cqt.config_findings(root)
    assert [f.detail for f in out] == ["`QF001` is gated by q-traps", "`QB` is gated by q-traps"]


def test_an_exclude_beyond_the_vendored_trees_is_refused(tmp_path):
    text = (REPO / ".qlinter.toml").read_text()
    (tmp_path / ".qlinter.toml").write_text(
        text.replace('exclude = ["lib/**", ', 'exclude = ["lib/**", "src/a.q", ')
    )
    out = cqt.config_findings(tmp_path)
    assert [(f.rule, f.detail) for f in out] == [
        ("exclude", "`src/a.q` is excluded from the linter")
    ]


def test_a_test_exempt_code_under_tests_and_a_style_code_pass(tmp_path):
    assert _config(tmp_path, '"tests/q/x.q" = ["QP002", "QS006"]\n') == []


def test_select_baseline_and_lint_table_keys_are_audited(tmp_path):
    """T3: `select` and `baseline` narrow the report; a [lint] table is read like the top level."""
    cfg = tmp_path / ".qlinter.toml"
    cfg.write_text('baseline = "b.json"\n')
    assert [f.rule for f in cqt.config_findings(tmp_path)] == ["baseline"]
    cfg.write_text('select = ["QS"]\n')
    assert [f.rule for f in cqt.config_findings(tmp_path)] == ["select"]
    cfg.write_text('[lint]\nignore = ["QF001"]\n')
    assert [f.detail for f in cqt.config_findings(tmp_path)] == ["`QF001` is gated by q-traps"]


def test_a_nested_config_is_audited_too(tmp_path):
    """T4: qlinter reads the nearest config, so a sub-directory's one governs its files."""
    import subprocess

    subprocess.run(["git", "init", "-q"], cwd=tmp_path, check=True)
    (tmp_path / "src").mkdir()
    (tmp_path / "src" / ".qlinter.toml").write_text('ignore = ["QF001"]\n')
    out = cqt.config_findings(tmp_path)
    assert [(f.path, f.detail) for f in out] == [
        ("src/.qlinter.toml", "`QF001` is gated by q-traps")
    ]


def test_an_inline_noqa_of_a_gated_code_is_refused(tmp_path):
    """T5: `/ noqa: QF001` made the linter drop the finding before the gate saw it."""
    q = tmp_path / "a.q"
    q.write_text("f:{[x] x} / noqa: QF016 handler\ng:{[x] x} / noqa: QF001\nh:{[x] x} / noqa\n")
    out = cqt.noqa_findings([q], tmp_path)
    assert [(f.line, f.detail) for f in out] == [
        (2, "`noqa` silences `QF001`, which q-traps gates on"),
        (3, "`noqa` silences `ALL`, which q-traps gates on"),
    ]


def test_a_spaced_table_literal_is_read():
    """GATEMUT G28: `( [] cols:1 2)` is the same literal to q."""
    source = 'expr = "( [] ' + _BAD_COL + ':1 2)"\n'
    assert len(_py_rule(source)) == 1


def test_a_head_held_in_a_variable_a_join_and_a_bytes_literal_are_read():
    """GATEMUT G29: three ways the literal's pieces never met in one constant."""
    var = 'head = "([] name:`a`b; "\nh(head + "' + _BAD_COL + ':1 2)")\n'
    joined = 'h(" ".join(["([] name:`a`b;", "' + _BAD_COL + ':1 2)"]))\n'
    raw = 'h(b"([] ' + _BAD_COL + ':1 2)")\n'
    for source in (var, joined, raw):
        assert len(_py_rule(source)) == 1, source
