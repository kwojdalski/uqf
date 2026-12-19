"""The q traps this repository checks for that `qlinter` does not.

Most of them it does. This file used to hold fifteen hand-written rules over
`.q` source; thirteen of those moved to the standalone q linter
(https://github.com/kwojdalski/q-lint) as QE/QF/QA/QB/QP codes, and keeping a
second implementation of a rule is keeping a second place for it to be wrong.
So they are delegated: this script runs `qlinter` and reports what it finds -
now every correctness rule it has, not only the thirteen (`_gated`), and only
from the version pinned in `.qlinter-version` (`_check_version`).

## What did NOT move, and why

One rule has no counterpart in the linter, and dropping it to tidy the
delegation would be losing a check to gain a diagram:

  rule_reserved_name_in_embedded_q  reads PYTHON files. The linter discovers
                                  `.q` files only - `qlinter some.py` returns
                                  nothing - and q does not only live in `.q`
                                  files here: the orchestrator and the gateway
                                  build q expressions in Python and send them
                                  over IPC. A table literal using `cols` as a
                                  column name threw 'assign against a live
                                  process, which is the bug this rule exists
                                  for and which no `.q` rule could have seen.

It is a candidate for upstreaming into the linter - which needs it to scan
`.py` too - at which point this file becomes a two-line wrapper. Until then
it is the smaller half of a split, not a duplicate.

Run through the pre-commit hook, or directly. Exits 1 on any finding:

    python3 scripts/gates/check.py q-traps
"""

from __future__ import annotations

import ast
import importlib.util
import json
import re
import subprocess
import sys
import tomllib
from dataclasses import dataclass
from pathlib import Path


def _load_qlint_graph():
    """scripts/gates/qlint_graph.py: the one resolution of the qlinter binary and
    its pin, which this rule shared only by copy until the copies drifted (GATES-20)."""
    spec = importlib.util.spec_from_file_location(
        "qlint_graph", Path(__file__).resolve().parents[1] / "qlint_graph.py"
    )
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules.setdefault("qlint_graph", module)
    spec.loader.exec_module(module)
    return module


qlint_graph = _load_qlint_graph()

#: This checkout: scripts/gates/policy/<this file>. The default root; check.py
#: passes the one it is given.
REPO = Path(__file__).resolve().parents[3]

#: Vendored trees are not ours to fix, and `build/` is generated.
EXCLUDED_PREFIXES = ("lib/", "build/")

#: Where to find the linter. `$QLINTER` first so a checkout can point at a
#: build that is not on PATH, which is the same escape hatch pytest
#: gives for the q interpreter. Resolved by qlint_graph.binary.
QLINTER_ENV = qlint_graph.ENV

#: The one place the qlinter version is written (#969), under the root. CI and
#: install.sh read the file; README.md and CLAUDE.md quote it, and a test holds
#: them equal.
VERSION_FILE = qlint_graph.VERSION_FILE


def _pinned_version(root: Path = REPO) -> str:
    """The pinned release tag, e.g. `v0.14.14` - this checkout's when `root`
    has no pin, where it threw (GATES-20)."""
    return qlint_graph.pinned_version(root)


def install_hint(root: Path = REPO) -> str:
    """How to install the pinned linter."""
    return (
        "cargo install --git https://github.com/kwojdalski/q-lint "
        f"--tag {_pinned_version(root)} --locked\n"
        f"    or set ${QLINTER_ENV} to a built binary"
    )


#: q's own words - `.Q.res` and every name in the `.q` context - which the one
#: rule that reads this, reserved-name-in-embedded-q, refuses as a column name
#: in a q table literal built in Python: a table literal's column names are
#: assignments, so EVERY one of these throws `'assign`, and none is noise.
#: It began as the names someone would plausibly reach for, recalled rather
#: than read, and so held two that are not q words (`fill`, `find`) and missed
#: eighty-three that are (#1795). The list is now all of them: KDB-X's, plus
#: PeachQ's one word KDB-X lacks (`rlike`), since the PeachQ lane loads the
#: same tree. scripts/ cannot import uqs, so it stays a copy;
#: python/uqs/tests/test_qnames.py holds it equal to uqs.model.qnames.Q_WORDS
#: and to a running q, in both directions.
RISKY_PARAM_NAMES = frozenset(
    """abs acos aj aj0 ajf ajf0 all and any asc asin asof atan attr avg avgs bin binr by
    ceiling cols cor cos count cov cross csv cut delete deltas desc dev differ distinct div
    do dsave each ej ema enlist eval except exec exit exp fby fills first fkeys flip floor
    from get getenv group gtime hclose hcount hdel hopen hsym iasc idesc if ij ijf in insert
    inter inv key keys last like lj ljf load log lower lsq ltime ltrim mavg max maxs mcount
    md5 mdev med meta min mins mmax mmin mmu mod msum neg next not null or over parse peach
    pj prd prds prev prior rand rank ratios raze read0 read1 reciprocal reval reverse rlike
    rload rotate rsave rtrim save scan scov sdev select set setenv show signum sin sqrt ss
    ssr string sublist sum sums sv svar system tables tan til trim type uj ujf ungroup union
    update upper upsert use value var view views vs wavg where while within wj wj1 wsum ww
    xasc xbar xcol xcols xdesc xexp xgroup xkey xlog xprev xrank""".split()
)


@dataclass(frozen=True)
class Finding:
    path: str
    line: int
    rule: str
    detail: str
    why: str


def _tracked_q_files(root: Path = REPO) -> list[Path]:
    """Every `.q` file git knows about, TRACKED OR NOT YET ADDED.

    `git ls-files` alone was the original implementation, and it skipped
    exactly the files that need checking most. A brand-new module is where a
    reserved-name collision or a `/`-only line is most likely, and it is
    unstaged for the whole time it is being written - so the author gets no
    signal until after `git add`, by which point they have already debugged
    the symptom by hand. `heartbeat.q` was written, hit `'prior` at load
    time, and reported clean twice before this was noticed.

    `--others --exclude-standard` adds untracked files while still honouring
    .gitignore, so build output and vendored trees stay out.
    """
    return _git_files(root, "*.q")


def _git_files(root: Path, pattern: str) -> list[Path]:
    """Every file matching `pattern` git knows about, tracked or not yet added,
    that is on disk - outside EXCLUDED_PREFIXES.

    NUL-separated (`-z`), so a path with a space is one path, not two; and a
    tracked file deleted in the working tree is skipped rather than read - the
    whitespace split and the read of a deleted file each crashed the hook (#3187).
    """
    found: list[str] = []
    for extra in ([], ["--others", "--exclude-standard"]):
        out = subprocess.run(
            ["git", "ls-files", "-z", *extra, pattern],
            cwd=root,
            capture_output=True,
            text=True,
            check=True,
        ).stdout
        found += [p for p in out.split("\0") if p]
    return [
        root / p
        for p in dict.fromkeys(found)
        if not p.startswith(EXCLUDED_PREFIXES) and (root / p).is_file()
    ]


def _python_files(root: Path = REPO) -> list[Path]:
    """Every `.py` file git knows about, tracked or not yet added.

    Same reasoning as `_tracked_q_files`: a brand-new module is where a
    collision is most likely and it is unstaged the whole time it is being
    written.
    """
    return _git_files(root, "*.py")


#: A q table literal opens with `([` - `([]` unkeyed, `([k:...]` keyed.
#: Deliberately the only thing treated as embedded q: it is unambiguous, it is
#: where a column name is written, and it is exactly where the collision this
#: rule exists for occurred. A broader heuristic - "contains a colon", "is
#: passed to query()" - would start firing on English prose, and a
#: documentation gate that cries wolf gets switched off rather than fixed.
_TABLE_LITERAL = re.compile(r"\(\s*\[")

#: `name:` in a position a q table literal takes a COLUMN NAME, which is an
#: assignment as far as q is concerned: right after `([]`, after `([` (a keyed
#: literal's first key column), after the `]` that closes the key columns, or
#: after a `;` inside one. A keyed literal throws `'assign` for a builtin in
#: either half, key or value.
_EMBEDDED_COLUMN = re.compile(r"(?:\(\s*\[\s*\]?|;|\])\s*([a-zA-Z][a-zA-Z0-9_]*)\s*:")

#: What stands in for a value Python fills in at runtime - an f-string's
#: `{...}`, or a non-literal operand of `+`. A plain name that is no builtin,
#: so a placeholder in a column position is never reported, while the text on
#: either side of it is still read as the one string q will receive.
_PLACEHOLDER = "x"


def _as_q_text(node: ast.AST, names: dict[str, ast.expr] | None = None) -> str | None:
    """The string `node` builds, with each runtime value as `_PLACEHOLDER`.

    A string constant, an f-string, or a `+` chain with at least one string
    in it; None for anything else. An f-string's literal text after its first
    `{...}` is a SEPARATE constant, and so is each operand of a `+`, so reading
    constants one at a time misses a column name that is not in the same piece
    as the `([` that opens the literal.
    """
    names = names or {}
    if isinstance(node, ast.Constant):
        if isinstance(node.value, bytes):
            return node.value.decode("utf-8", "replace")
        return node.value if isinstance(node.value, str) else None
    if isinstance(node, ast.Name) and isinstance(node.ctx, ast.Load) and node.id in names:
        # a literal's head held in a variable assigned once (G29)
        return _as_q_text(names[node.id], {k: v for k, v in names.items() if k != node.id})
    if (
        isinstance(node, ast.Call)
        and isinstance(node.func, ast.Attribute)
        and node.func.attr == "join"
        and isinstance(node.func.value, ast.Constant)
        and isinstance(node.func.value.value, str)
        and len(node.args) == 1
        and isinstance(node.args[0], ast.List | ast.Tuple)
    ):
        parts = [_as_q_text(e, names) for e in node.args[0].elts]
        if all(x is None for x in parts):
            return None
        return node.func.value.value.join(_PLACEHOLDER if x is None else x for x in parts)
    if isinstance(node, ast.JoinedStr):
        return "".join(
            part.value
            if isinstance(part, ast.Constant) and isinstance(part.value, str)
            else _PLACEHOLDER
            for part in node.values
        )
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Add):
        left, right = _as_q_text(node.left, names), _as_q_text(node.right, names)
        if left is None and right is None:
            return None
        return (left if left is not None else _PLACEHOLDER) + (
            right if right is not None else _PLACEHOLDER
        )
    return None


def rule_reserved_name_in_embedded_q(path: str, text: str) -> list[Finding]:
    r"""A q builtin used as a column name in q embedded in a Python string.

    THE GAP THIS CLOSES. Every other rule here reads `.q` files, because
    `_tracked_q_files` globs `*.q`. The orchestrator builds q expressions in
    Python and sends them over IPC, and those were invisible to all eleven
    rules - including the one that already knew the name.

    `uqs schema` shipped with:

        expr = "([] name:string tables `; rows:...; cols:count each cols each tables `)"

    `cols` was ALREADY in RISKY_PARAM_NAMES. The literal threw `'assign`
    against a live process, because a table literal's column names are
    assignments and the checker was not looking in Python.

    Keyed literals count (`([k:..] v:..)` throws for a builtin in either
    half), and so does q assembled from pieces - an f-string, or a `+` chain
    of strings - which is read as the one string q receives (#1332).

    Only the column-name position is checked. A builtin READ inside an
    expression (`count each cols each tables`) is correct and common - it is
    being used as the function it is. Flagging that would make the rule
    useless.
    """
    findings: list[Finding] = []
    try:
        tree = ast.parse(text, filename=path)
    except SyntaxError:
        # Not this rule's job to report unparseable Python; ruff already does.
        return findings

    # Docstrings are prose ABOUT code, not code that reaches q - and this
    # rule's own docstring quotes the expression it exists to catch, so
    # without this the checker reports itself. Skipping them is not an
    # exemption for convenience: a string in a docstring position is never
    # sent anywhere.
    docstrings = set()
    for holder in ast.walk(tree):
        if not isinstance(
            holder, ast.Module | ast.FunctionDef | ast.AsyncFunctionDef | ast.ClassDef
        ):
            continue
        body = getattr(holder, "body", [])
        if (
            body
            and isinstance(body[0], ast.Expr)
            and isinstance(body[0].value, ast.Constant)
            and isinstance(body[0].value.value, str)
        ):
            docstrings.add(id(body[0].value))

    # The pieces of an f-string or a `+` chain already read as part of the
    # whole. `ast.walk` visits a parent before its children, so the whole is
    # read first and its pieces are then skipped, not reported a second time.
    read: set[int] = set()
    # Names assigned exactly once, plainly: their text is read where they are used.
    assigned: dict[str, list[ast.expr]] = {}
    for node in ast.walk(tree):
        if isinstance(node, ast.Assign) and len(node.targets) == 1:
            if isinstance(node.targets[0], ast.Name):
                assigned.setdefault(node.targets[0].id, []).append(node.value)
    names = {k: v[0] for k, v in assigned.items() if len(v) == 1}
    for node in ast.walk(tree):
        if not isinstance(node, ast.expr) or id(node) in read or id(node) in docstrings:
            continue
        q_text = _as_q_text(node, names)
        if q_text is None:
            continue
        read.update(id(sub) for sub in ast.walk(node))
        if not _TABLE_LITERAL.search(q_text):
            continue
        for match in _EMBEDDED_COLUMN.finditer(q_text):
            name = match.group(1)
            if name not in RISKY_PARAM_NAMES:
                continue
            findings.append(
                Finding(
                    path=path,
                    line=node.lineno,
                    rule="reserved-name-in-embedded-q",
                    detail=f"q table literal uses the builtin `{name}` as a column name",
                    why=(
                        "a table literal's column names are assignments, so this throws "
                        "'assign when the expression reaches q - and it reaches q at "
                        "runtime, against a live process, not at import. Rename the "
                        "column (`n"
                        f"{name}` or similar) and rename it back on the Python side."
                    ),
                )
            )
    return findings


def _qlinter() -> tuple[str | None, str]:
    """(the linter binary, "") - or (None, why there is none): a `$QLINTER` that
    names nothing is not the same cause as no linter at all."""
    try:
        return qlint_graph.binary(), ""
    except qlint_graph.GraphUnavailable as exc:
        return None, str(exc).split(" Needed:", 1)[0]


def _linter_findings(binary: str, q_files: list[Path], root: Path = REPO) -> list[Finding]:
    """Everything `qlinter` reports over `q_files`, the ones the gate counts.

    The files themselves, not a few roots: `src tests scripts` left the 53
    under sidecars/, python/uqs/.../attach/q/ and docs/ unlinted while the
    summary counted them clean (#2538).

    `--profile uqf` because two of the rules that moved - the bare-slash
    comment block and the legacy datetime - are this repository's policy
    rather than general q advice, and live behind that profile.

    Exclusions are NOT passed here: the linter reads them from `.qlinter.toml`
    itself, and passing them twice would be two places to change one list.
    """
    result = subprocess.run(
        [binary, *map(str, q_files), "--format", "json", "--profile", "uqf"]
        + ["--extend-select", ",".join(CORRECTNESS_PREFIXES)],
        cwd=root,
        capture_output=True,
        text=True,
        check=False,
    )
    # 0 = clean, 1 = findings; anything else is the linter failing rather
    # than the code being wrong, and must not read as a clean run.
    if result.returncode not in (0, 1):
        raise SystemExit(f"q-traps: qlinter failed ({result.returncode}): {result.stderr.strip()}")
    return [
        Finding(
            path=rel,
            line=item["line"],
            rule=f"{item['code']} {item['rule']}",
            detail=item["detail"],
            why=item["why"],
        )
        for item in json.loads(result.stdout or "[]")
        for rel in [_relative(item["path"], root)]
        if _gated(item["code"]) and not _exempt(item["code"], rel)
    ]


#: What this hook gates on: every correctness rule, by CATEGORY (#965).
#:
#: It used to be a list of thirteen codes - the rules that had lived in this
#: file - and it stopped growing the day it was written: qlinter went on to
#: forty correctness rules, and QB010 (apply-not-subtract, the production
#: timer bug) was not among the thirteen. A prefix enforces a new upstream rule
#: the day the pin in .qlinter-version moves, and moving the pin is the
#: deliberate edit: `_check_version` refuses any other installed version, so
#: an upstream release alone cannot turn a commit here red.
#:
#: Style, naming-convention and disclosure codes (QS, QL, QP004/QP006, QF016,
#: ...) stay out: they are advice, and `qlinter src tests scripts` shows them.
CORRECTNESS_PREFIXES = ("QE", "QA", "QB", "QD")

#: Codes outside those categories that moved here from this file, and stay.
EXTRA_CODES = frozenset(
    {
        "QF001",  # reserved-parameter
        "QF002",  # underscore-parameter
        "QF003",  # reserved-local
        "QF004",  # reserved-definition
        "QP001",  # bare-slash-block
        "QP002",  # datetime-type
    }
)

#: Correctness codes this hook does NOT gate on, each with its reason. Empty
#: today - all forty run clean over the tree. An entry needs the reason, the
#: way .qlinter.toml's `ignore` carries one for style.
OPTED_OUT: dict[str, str] = {}


def _gated(code: str) -> bool:
    if code in OPTED_OUT:
        return False
    return code in EXTRA_CODES or code.startswith(CORRECTNESS_PREFIXES)


def _catalogue(binary: str) -> list[str]:
    """Every rule code the installed linter knows, from `qlinter --rules`."""
    listed = subprocess.run([binary, "--rules"], capture_output=True, text=True, check=True)
    return [line.split()[0] for line in listed.stdout.splitlines() if line.strip()]


def _check_version(binary: str, root: Path = REPO) -> str | None:
    """None when the installed linter is the pinned one, else why not (#969).

    Rules change between releases (QB003 at 0.14.6 and 0.14.9, QB010 at
    0.14.10), so a hook on another version and CI on the pin pass and fail
    different code. Refused rather than warned: a warning in a hook's output
    is read as a pass.
    """
    installed = qlint_graph.installed_version(binary)
    pinned = _pinned_version(root)
    if installed == pinned:
        return None
    return (
        f"q-traps: {binary} is qlinter {installed}, but this repository pins\n"
        f"{pinned} (.qlinter-version). Rules differ between releases, so this\n"
        "hook and CI would pass and fail different code. Install the pin:\n\n"
        f"    {install_hint(root)}"
    )


#: Rule codes this repository does not apply to its own tests, and why.
#:
#: QP002 forbids the legacy datetime type, which has no legitimate use here -
#: except in the test that PROVES the trap, which has to construct the value
#: the trap needs. `tests/q/test_time_zone.q` does exactly that, seven times.
#: The rule carried this scoping when it lived in this file; the linter's
#: port of it does not, so it is applied here rather than lost.
#:
#: Narrowing the scope beats a suppression comment: a rule with an escape
#: hatch gets the hatch used, and then it protects nothing.
TEST_EXEMPT_CODES = frozenset({"QP002"})


#: The linter's configuration, under the root. qlinter reads it itself.
CONFIG_FILE = ".qlinter.toml"

#: What `exclude` in CONFIG_FILE may name: the vendored and generated trees
#: (EXCLUDED_PREFIXES) and the other sessions' worktrees.
EXCLUDABLE = ("lib/**", "build/**", ".claude/worktrees/")


def _silences_gated(code: str) -> bool:
    """Would ignoring `code` - a code or a prefix of codes, as qlinter reads
    one - drop a code this hook gates on?"""
    if code.upper() == "ALL":
        return True
    return (
        _gated(code)
        or any(p.startswith(code) for p in CORRECTNESS_PREFIXES)
        or any(c.startswith(code) for c in EXTRA_CODES if c not in OPTED_OUT)
    )


def config_findings(root: Path = REPO) -> list[Finding]:
    """Every entry of every qlinter config that would turn off a gated code (GATES3-5).

    qlinter reads the global `ignore`, `[per-file-ignores]` and `exclude`
    itself, so one line there drops a correctness trap this hook claims to
    gate on, with none of OPTED_OUT's reason. A gated code may go only through
    OPTED_OUT (or TEST_EXEMPT_CODES for tests/**), and `exclude` only names
    EXCLUDABLE. `select` and `baseline` narrow what is reported, so they are
    refused outright; a `[lint]` table is read as the top level is, and a
    config under a subdirectory governs its own files, so each is audited.
    """
    paths = [root / CONFIG_FILE]
    try:
        for pattern in ("*.qlinter.toml", "*qlinter.toml"):
            paths += [p for p in _git_files(root, pattern) if p not in paths]
    except subprocess.CalledProcessError:  # not a git checkout: only the root's config
        pass
    found: list[Finding] = []
    for path in paths:
        if path.is_file():
            found += _config_file_findings(path, str(path.relative_to(root)))
    return found


def _config_file_findings(path: Path, name: str) -> list[Finding]:
    text = path.read_text(encoding="utf-8")

    def line_of(*words: str) -> int:
        """The first line of the file holding every one of `words`, quoted."""
        for n, line in enumerate(text.splitlines(), 1):
            if all(f'"{w}"' in line for w in words):
                return n
        return 1

    try:
        config = tomllib.loads(text)
    except tomllib.TOMLDecodeError as exc:
        return [Finding(name, 1, "config", f"unreadable: {exc}", "q-traps reads it")]
    lint = config.get("lint", {})
    why = (
        "a correctness code may be dropped only through OPTED_OUT in "
        "scripts/gates/policy/q_traps.py, with its reason"
    )
    found = []
    for key in ("select", "baseline"):
        if key in config or key in lint:
            found.append(
                Finding(
                    name,
                    1,
                    key,
                    f"`{key}` narrows what qlinter reports",
                    "q-traps gates on the whole rule set and the whole tree: a "
                    "`select` or a baseline file hides findings it counts on",
                )
            )
    for code in config.get("ignore", []) + lint.get("ignore", []):
        if _silences_gated(code):
            found.append(
                Finding(name, line_of(code), "ignore", f"`{code}` is gated by q-traps", why)
            )
    per_file = {**lint.get("per-file-ignores", {}), **config.get("per-file-ignores", {})}
    for pattern, codes in per_file.items():
        for code in codes:
            if not _silences_gated(code):
                continue
            if code in TEST_EXEMPT_CODES and pattern.startswith("tests/"):
                continue
            found.append(
                Finding(
                    name,
                    line_of(pattern, code),
                    "per-file-ignores",
                    f"`{code}` for {pattern} is gated by q-traps",
                    why,
                )
            )
    for pattern in config.get("exclude", []) + lint.get("exclude", []):
        if pattern not in EXCLUDABLE:
            found.append(
                Finding(
                    name,
                    line_of(pattern),
                    "exclude",
                    f"`{pattern}` is excluded from the linter",
                    f"only {', '.join(EXCLUDABLE)} may be: an excluded file is gated on nothing",
                )
            )
    return found


#: An inline suppression: `/ noqa` (every code) or `/ noqa: QF016, QB003 reason`.
_NOQA = re.compile(r"/\s*noqa\b(?::\s*((?:[A-Z]{1,3}\d{3}\s*,?\s*)+))?")


def noqa_findings(q_files: list[Path], root: Path = REPO) -> list[Finding]:
    """An inline `noqa` that silences a gated code (or every code): qlinter
    honors it, so the finding never reaches this hook - the same drop
    `.qlinter.toml`'s `ignore` is audited for."""
    found = []
    for path in q_files:
        rel = _relative(str(path), root)
        for n, line in enumerate(
            path.read_text(encoding="utf-8", errors="replace").splitlines(), 1
        ):
            m = _NOQA.search(line)
            if not m:
                continue
            codes = re.findall(r"[A-Z]{1,3}\d{3}", m.group(1) or "")
            for code in codes or ["ALL"]:
                if _silences_gated(code) and not _exempt(code, rel):
                    found.append(
                        Finding(
                            rel,
                            n,
                            "noqa",
                            f"`noqa` silences `{code}`, which q-traps gates on",
                            "a gated code may go only through OPTED_OUT in "
                            "scripts/gates/policy/q_traps.py, with its reason",
                        )
                    )
    return found


def _relative(path: str, root: Path = REPO) -> str:
    """The linter reports absolute paths; findings here are root-relative."""
    try:
        return str(Path(path).resolve().relative_to(root.resolve()))
    except ValueError:
        return path


def _exempt(code: str, rel: str) -> bool:
    return code in TEST_EXEMPT_CODES and rel.startswith("tests/")


def run(root: Path) -> int:
    """Every tracked or not-yet-added .q file under `root` through the pinned
    linter, and every .py file through the embedded-q rule; the exit status.
    Each finding carries its own reason, so the rule reports them itself."""
    binary, why = _qlinter()
    if binary is None:
        print(
            f"q-traps: no qlinter to run - {why}.\nIt owns all but one of "
            "the rules this hook checks. Skipping would leave the hook\n"
            "reporting success over checks that did not run.\n\n"
            f"    {install_hint(root)}",
            file=sys.stderr,
        )
        return 1
    mismatch = _check_version(binary, root)
    if mismatch:
        print(mismatch, file=sys.stderr)
        return 1

    q_files = _tracked_q_files(root)
    if not q_files:
        print("q-traps: no tracked .q files found - refusing to pass vacuously", file=sys.stderr)
        return 1

    findings = (
        config_findings(root)
        + noqa_findings(q_files, root)
        + _linter_findings(binary, q_files, root)
    )

    # q does not only live in .q files. The orchestrator and the gateway build
    # q expressions in Python and send them over IPC, and those are invisible
    # both to every .q rule and to the linter, which discovers .q files only.
    python_files = _python_files(root)
    for path in python_files:
        rel = str(path.relative_to(root))
        text = path.read_text(encoding="utf-8", errors="replace")
        findings.extend(rule_reserved_name_in_embedded_q(rel, text))

    if findings:
        print(f"q-traps: {len(findings)} finding(s)\n", file=sys.stderr)
        for f in sorted(findings, key=lambda f: (f.path, f.line)):
            print(f"{f.path}:{f.line}: [{f.rule}] {f.detail}", file=sys.stderr)
            print(f"    {f.why}\n", file=sys.stderr)
        return 1

    print(
        f"q-traps: {len(q_files)} .q + {len(python_files)} .py file(s) clean "
        f"({sum(map(_gated, _catalogue(binary)))} rules through qlinter, 1 here)"
    )
    return 0
