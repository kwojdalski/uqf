"""Fail if a pre-commit scope is dead, or if tracked Python is ungated.

Two distinct failures, and only the first is obvious:

1. **A dead scope** - a hook scoped to a path that no longer exists matches
   nothing, exits zero, and reports green. Worse than no hook, because the
   commit looks gated when it is not.
2. **Ungated code** - a scope that is still *valid* but too *narrow*. Python
   added outside it is simply never linted, and nothing anywhere complains.

The second is what actually happened here - twice, because the first version
of this script checked only the LINT hooks. While it reported 43/43 lint
coverage and exited zero, 229 of the repository's 231 Python tests were not
run by any hook, and no CI existed to catch them either. A gate-checker blind
to half the gates is its own version of the bug it exists to prevent, so it
now checks both.

A hook scoped with ``files:`` to a path that no longer exists does not fail -
it matches nothing, exits zero, and reports green. That is strictly worse
than having no hook: the commit looks gated when it is not.

The ruff hooks were scoped ``^python/uqf-client/`` while Python was being
added under ``python/uqs/`` and ``python/uqf_frontend/``. That
scope was never dead - the directory still exists - so a dead-scope check
alone would have passed it, which is why the coverage check exists too. Four
consecutive pull requests of Python went through a lint gate pointed at a
different directory. One bug that slipped past - a module shadowed by a
same-named endpoint function - was caught by ruff within seconds of it
finally being pointed at the code.

A third, of the same kind: the q suite hooks (q-tests, q-coverage) must
start for every data file a q file reads by path, since their selector walks
one from its reader. Scoped to `.q` alone, a push changing only a CSV ran no
q suite at all (#3316).

Run standalone to audit, or as a pre-commit hook to enforce:

    python3 scripts/gates/check.py hook-scopes

`--kdbx-only` prints, instead, the ids of the hooks tagged `# kdbx-only`,
comma-joined, for ci.yml's SKIP list.
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

#: This checkout: scripts/gates/policy/<this file>. Its doc_examples.py is the
#: one that reads the documents.
REPO = Path(__file__).resolve().parents[3]

#: The hook config, under the root checked.
CONFIG = Path(".pre-commit-config.yaml")

#: Hook ids that constitute the Python lint gate. Every tracked .py file must
#: be matched by at least one of them.
LINT_HOOKS = ("ruff", "ruff-format")

#: Hook ids that constitute the Python test gate. Same requirement: tracked
#: Python outside these is never exercised on commit.
TEST_HOOKS = ("python-tests",)

#: Hook ids that constitute the Python TYPE gate. Same requirement again.
#:
#: Checked here rather than trusted because the lint gate already drifted
#: once, from a directory scope that stayed valid while the code moved out
#: from under it - 43 of 47 files ungated, and nothing complained. A type
#: gate can drift exactly the same way, and the symptom is identical:
#: everything passes because almost nothing is checked.
TYPE_HOOKS = ("ty",)

#: Hook ids that run the q blocks in docs/. Each one's scope must take
#: exactly the documents that carry a `q-example:` marker among the files
#: scripts/dev/doc_examples.py reads - a narrower scope would leave a marked
#: block unrun on a docs edit, a wider one starts the q lane on a docs edit
#: that cannot change what runs.
DOC_HOOKS = ("q-docs", "q-docs-peachq")

#: Hook ids that run the q suites, selected by scripts/dev/q_test_impact.py.
#: It walks a data file from the q file naming it by a path literal, so each
#: scope must take every such file: one outside it never started the hook,
#: and a push changing only that file passed with no suite run (#3316).
Q_SUITE_HOOKS = ("q-tests", "q-coverage")

#: The files that rule holds the scopes to: what q names by path - data, and
#: the scripts and documents a q file names one by one (#3376). A q file must
#: name such a file, never `scripts/` or `src/` as a directory: that would hold
#: the q hooks to every Python file and document, which the python-tests and
#: docs hooks own.
Q_DATA_SUFFIXES = (".csv", ".tsv", ".json", ".txt", ".py", ".md", ".sh")

#: Path prefixes exempt from needing lint coverage, each with its reason.
#: Vendored trees only: this repository's standing rule is never to edit a
#: vendored tree, so linting one would produce findings nobody may fix.
LINT_EXEMPT: dict[str, str] = {
    "lib/": "vendored third-party trees are never edited here, so linting them is noise",
}


def tracked_files(root: Path) -> list[str]:
    out = subprocess.run(
        ["git", "ls-files", "-z"],  # -z: git quotes a non-ASCII path otherwise
        capture_output=True,
        text=True,
        check=True,
        cwd=root,
    )
    return [p for p in out.stdout.split("\0") if p]


def _doc_examples():
    import importlib.util

    path = REPO / "scripts" / "dev" / "doc_examples.py"
    spec = importlib.util.spec_from_file_location("doc_examples", path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    # Registered first: its dataclass resolves annotations through sys.modules.
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def doc_files_and_marked(root: Path) -> tuple[set[str], set[str]]:
    """(every document doc_examples.py reads under `root`, the ones with a
    q-example marker)."""
    docex = _doc_examples()
    docs = {f.relative_to(root).as_posix() for f in docex._doc_files(root)}
    return docs, set(docex.marked_docs(root))


def doc_scope_drift(
    hooks: list[tuple[str, str, str | None]], docs: set[str], marked: set[str]
) -> list[str]:
    """What is wrong with each DOC_HOOKS scope, one line per problem.

    A hook is judged only when the config has it: dropping a q-docs hook
    from the config is a decision, not a scope drifting.
    """
    problems: list[str] = []
    for hook_id, pattern, exclude in hooks:
        if hook_id not in DOC_HOOKS:
            continue
        files, excl = re.compile(pattern), re.compile(exclude) if exclude else None
        taken = {d for d in docs if files.search(d) and not (excl and excl.search(d))}
        for doc in sorted(marked - taken):
            problems.append(f"{hook_id}: {doc} has a q-example block its scope does not take")
        for doc in sorted(taken - marked):
            problems.append(f"{hook_id}: its scope takes {doc}, which has no q-example block")
    return problems


def _q_test_impact():
    import importlib.util

    path = REPO / "scripts" / "dev" / "q_test_impact.py"
    name = "q_test_impact"
    if name in sys.modules:
        return sys.modules[name]
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    loaded = set(sys.modules)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    # It loads the etl_layering rule for itself: left registered, this check
    # would read as importing another check's rule (test_check.py).
    for other in set(sys.modules) - loaded - {name}:
        source = getattr(sys.modules[other], "__file__", None) or ""
        if Path(source).resolve().is_relative_to(REPO / "scripts"):
            del sys.modules[other]
    return module


def q_data_files(root: Path, files: list[str]) -> set[str]:
    """The tracked data files (Q_DATA_SUFFIXES, outside vendored lib/) some q
    file under `root` names by a path literal."""
    data = [f for f in files if f.endswith(Q_DATA_SUFFIXES) and not f.startswith("lib/")]
    if not data:
        return set()
    return {f for f, readers in _q_test_impact().q_readers(data, root).items() if readers}


def q_scope_drift(hooks: list[tuple[str, str, str | None]], data: set[str]) -> list[str]:
    """Each data file q reads that a Q_SUITE_HOOKS scope does not take, one
    line per (hook, file). A hook is judged only when the config has it."""
    problems: list[str] = []
    for hook_id, pattern, exclude in hooks:
        if hook_id not in Q_SUITE_HOOKS:
            continue
        files, excl = re.compile(pattern), re.compile(exclude) if exclude else None
        for path in sorted(data):
            if not files.search(path) or (excl and excl.search(path)):
                problems.append(f"{hook_id}: q reads {path}, which its scope does not take")
    return problems


#: The comment that marks a KDB-X-only hook: on the line right under its
#: `- id:`. The one place the set is written (#2170): CI's SKIP list and its
#: tests read it from here.
KDBX_ONLY_TAG = "# kdbx-only"


def kdbx_only_hooks(config_text: str) -> list[str]:
    """The ids of the hooks tagged `# kdbx-only`, in file order - the hooks
    that need KDB-X, which PeachQ cannot stand in for, and so run on a
    contributor's machine, not on hosted CI."""
    ids: list[str] = []
    current: str | None = None
    for line in config_text.splitlines():
        id_match = re.match(r"\s*-\s*id:\s*(\S+)", line)
        if id_match:
            current = id_match.group(1)
        elif current and line.strip() == KDBX_ONLY_TAG:
            ids.append(current)
            current = None
    return ids


#: The stages at which a hook stops a change on its way in: a commit, a merge
#: commit and a push (python-tests runs at the push), under pre-commit's names
#: and the legacy spellings it still accepts. `manual` runs only when asked, and
#: post-merge/post-rewrite run after the fact: neither gates anything.
GATING_STAGES = frozenset(
    {"pre-commit", "commit", "pre-merge-commit", "merge-commit", "pre-push", "push"}
)


#: identify's file-type tags, as the file names that carry them - the tags this
#: tree's config can use in `types:`, `types_or:` and `exclude_types:`. `file`
#: and `text` take every file a gate counts. A tag not listed here makes the hook
#: reach nothing, so a gate the rule cannot read is never counted as one.
TYPE_PATTERNS: dict[str, str] = {
    "file": r"",
    "text": r"",
    "python": r"\.pyi?$",
    "pyi": r"\.pyi$",
    "markdown": r"\.(?:md|markdown|mdx)$",
    "yaml": r"\.ya?ml$",
    "json": r"\.json$",
    "toml": r"\.toml$",
    "shell": r"\.(?:sh|bash)$",
    "bash": r"\.(?:sh|bash)$",
    "sh": r"\.sh$",
}


def _type_filter(hook: dict) -> str | None:
    """A regex lookahead for a hook's `types:` (all must hold), `types_or:`
    (one must) and `exclude_types:` (none may); None when it has none."""
    types = hook.get("types") or []
    types_or = hook.get("types_or") or []
    exclude_types = hook.get("exclude_types") or []
    if not (types or types_or or exclude_types):
        return None
    known = TYPE_PATTERNS
    if any(t not in known for t in (*types, *types_or, *exclude_types)):
        return "(?!)"
    parts = [f"(?=.*?{known[t]})" for t in types]
    if types_or:
        parts.append("(?=" + "|".join(f".*?{known[t]}" for t in types_or) + ")")
    parts += [f"(?!.*?{known[t]})" for t in exclude_types if known[t]]
    parts += ["(?!)" for t in exclude_types if not known[t]]
    return "^" + "".join(parts)


#: Entries that run nothing and exit 0: a hook entered as one gates nothing.
_NO_OP_ENTRIES = frozenset({"true", ":", "echo"})


def _cannot_fail(hook: dict) -> bool:
    """Whether a hook can never fail a commit: `--exit-zero` among its args or
    entry, or an entry that runs nothing (`true`, `:`, `echo ...`). Such a hook
    gates nothing, and counting it was the "looks gated when it is not" failure
    this rule exists for (#3402)."""
    entry = str(hook.get("entry") or "").split()
    words = [str(a) for a in hook.get("args") or []] + entry
    if any(w == "--exit-zero" or w.startswith("--exit-zero=") for w in words):
        return True
    # `cmd || true`, `|| :`, and `sh -c "cmd; exit 0"` / `; true` (a `language: system` entry
    # runs without a shell, so `sh -c` is how it spells these) swallow the failure
    if re.search(r"(?:\|\||;)\s*(?:true|:|exit\s+0)(?!\w)", " ".join(entry)):
        return True
    return bool(entry) and entry[0].rsplit("/", 1)[-1] in _NO_OP_ENTRIES


def _hooks(config_text: str) -> list[tuple[str, str | None, str | None, bool, bool]]:
    """Every hook as (id, files, exclude, gates, scoped), in file order.

    Read with a YAML parser (#3187). The regex this replaced kept a trailing
    `# comment` as part of the pattern, read a block scalar's `|` as the
    pattern itself, and never looked at `stages:` - so a hook moved to
    `stages: [manual]` still counted as a gate.

    `files` is None for a hook that has none and no filter narrows it - it
    takes every file. A column-0 `files:`/`exclude:` is pre-commit's global
    filter, applied to every hook as well as its own (#2539): both files
    patterns must match, and either exclude drops a file - for a hook without
    a `files:` too, which the global one alone then scopes. A hook's `types:`,
    `types_or:` and `exclude_types:` narrow it the same way (GATES-15: both
    were ignored, so a hook narrowed to another type still counted as a
    gate). `scoped` is whether the hook has a `files:` of its own. A hook gates when its `stages:` -
    or, without one, the top-level `default_stages:` - includes one of
    GATING_STAGES; with neither it runs at every stage.
    """
    # Imported here: the hook runs under `uv run`, while --kdbx-only, which CI
    # runs under a bare python3, never parses the YAML.
    import yaml

    config = yaml.safe_load(config_text) or {}
    top_files, top_exclude = config.get("files"), config.get("exclude")
    default_stages = config.get("default_stages")
    hooks: list[tuple[str, str | None, str | None, bool, bool]] = []
    for repo in config.get("repos") or []:
        for hook in repo.get("hooks") or []:
            own = hook.get("files")
            files = own
            if files is not None and top_files:
                # both must search-match: the global one as a lookahead from the start
                files = f"^(?=.*?(?:{top_files})).*?(?:{files})"
            elif top_files:
                files = str(top_files)
            type_filter = _type_filter(hook)
            if type_filter is not None:
                files = f"{type_filter}.*?(?:{files})" if files is not None else type_filter
            excludes = [x for x in (top_exclude, hook.get("exclude")) if x]
            if len(excludes) > 1:
                excludes = ["|".join(f"(?:{x})" for x in excludes)]
            stages = hook.get("stages", default_stages)
            gates = stages is None or bool(GATING_STAGES & set(stages))
            gates = gates and not _cannot_fail(hook)
            hooks.append(
                (str(hook["id"]), files, next(iter(excludes), None), gates, own is not None)
            )
    return hooks


def scoped_hooks(config_text: str) -> list[tuple[str, str, str | None]]:
    """Every (hook id, files pattern, exclude pattern) of a hook with a `files:`,
    at any stage, in file order: the scopes that can be dead.

    `exclude` is read as well as `files`, and both halves of the check apply
    it. The per-hook diagnostic once counted the 5 vendored files under `lib/`
    that every hook excludes, reporting "54 file(s)" for a gate that enforced
    on 49. The coverage half ignored it for longer, and that was not cosmetic:
    an exclude widened to `^(lib|python)/` took nearly all Python out of the
    lint, test and type gates while coverage still read 396/396 (#1335).
    """
    return [(h, f, x) for h, f, x, _, scoped in _hooks(config_text) if scoped and f is not None]


def gating_hooks(config_text: str) -> list[tuple[str, str, str | None]]:
    """(hook id, files pattern, exclude pattern) of every hook that runs on a
    commit or a push - a hook with no `files:` as the pattern that takes every
    file. The coverage half's input: a manual hook gates nothing."""
    return [(h, f or "", x) for h, f, x, gates, _ in _hooks(config_text) if gates]


def run(root: Path, kdbx_only: bool = False) -> int:
    """`root`'s hook scopes against its tracked files; the exit status. With
    `kdbx_only`, print the `# kdbx-only` hook ids instead. The findings are a
    per-hook table and per-gate counts, so the rule reports them itself."""
    config = root / CONFIG
    if not config.is_file():
        print(f"no pre-commit config at {config}", file=sys.stderr)
        return 1
    if kdbx_only:
        # comma-joined, for ci.yml's SKIP: `SKIP=$SKIP,$(... --kdbx-only)`
        print(",".join(kdbx_only_hooks(config.read_text())))
        return 0

    files = tracked_files(root)
    hooks = scoped_hooks(config.read_text())
    gating = gating_hooks(config.read_text())
    if not hooks:
        # A regex that matches nothing would make this check pass vacuously -
        # the exact failure mode it exists to prevent.
        print(
            "hook-scopes: parsed no scoped hooks, which cannot be right",
            file=sys.stderr,
        )
        return 1

    dead: list[tuple[str, str]] = []
    print(f"hook-scopes: {len(hooks)} path-scoped hook(s) in {CONFIG}")
    for hook_id, pattern, exclude in hooks:
        try:
            matcher = re.compile(pattern)
        except re.error as exc:
            print(f"  {hook_id:28} INVALID REGEX {pattern!r}: {exc}", file=sys.stderr)
            dead.append((hook_id, pattern))
            continue
        try:
            excluder = re.compile(exclude) if exclude else None
        except re.error as exc:
            print(f"  {hook_id:28} INVALID EXCLUDE {exclude!r}: {exc}", file=sys.stderr)
            dead.append((hook_id, pattern))
            continue
        matched = [f for f in files if matcher.search(f)]
        if excluder is not None:
            matched = [f for f in matched if not excluder.search(f)]
        count = len(matched)
        status = "ok" if count else "MATCHES NOTHING"
        shown = pattern if not exclude else f"{pattern} less {exclude}"
        print(f"  {hook_id:28} {shown:34} {count:>5} file(s)  {status}")
        if not count:
            dead.append((hook_id, pattern))

    # --- coverage: is any tracked Python outside either gate? -----------
    py_files = [
        f
        for f in files
        if f.endswith(".py")
        and "/.venv/" not in f
        and not any(f.startswith(prefix) for prefix in LINT_EXEMPT)
    ]

    ungated: list[str] = []
    print()
    for gate_name, gate_hooks in (
        ("lint", LINT_HOOKS),
        ("test", TEST_HOOKS),
        ("type", TYPE_HOOKS),
    ):
        # A hook reaches a file its `files:` matches AND its `exclude:` does
        # not. Reading `files:` alone reported 396/396 covered while an
        # exclude of `^(lib|python)/` had taken 356 of them out of every gate
        # (#1335) - a narrowed scope, the very thing this half exists to see.
        scopes = [
            (re.compile(p), re.compile(x) if x else None)
            for hook_id, p, x in gating
            if hook_id in gate_hooks
        ]
        if not scopes:
            print(
                f"  NO {gate_name.upper()} GATE  none of {gate_hooks} runs on a commit or push",
                file=sys.stderr,
            )
            ungated.extend(py_files)
            continue
        missed = [
            f
            for f in py_files
            if not any(m.search(f) and not (x and x.search(f)) for m, x in scopes)
        ]
        print(
            f"hook-scopes: {len(py_files) - len(missed)}/{len(py_files)} "
            f"tracked .py file(s) covered by the {gate_name} gate {gate_hooks}"
        )
        for f in missed:
            if f not in ungated:
                ungated.append(f)
        if missed:
            by_dir: dict[str, int] = {}
            for f in missed:
                top = "/".join(f.split("/")[:2])
                by_dir[top] = by_dir.get(top, 0) + 1
            for directory, count in sorted(by_dir.items()):
                print(
                    f"  UNGATED ({gate_name})  {directory:30} {count:>5} file(s)",
                    file=sys.stderr,
                )

    drift: list[str] = []
    if any(hook_id in DOC_HOOKS for hook_id, _, _ in hooks):
        drift = doc_scope_drift(hooks, *doc_files_and_marked(root))
        for problem in drift:
            print(f"  DOC SCOPE  {problem}", file=sys.stderr)

    q_drift: list[str] = []
    if any(hook_id in Q_SUITE_HOOKS for hook_id, _, _ in hooks):
        q_drift = q_scope_drift(hooks, q_data_files(root, files))
        for problem in q_drift:
            print(f"  Q SCOPE  {problem}", file=sys.stderr)

    if dead:
        print(file=sys.stderr)
        print(
            "These hooks are scoped to paths that match no tracked file:",
            file=sys.stderr,
        )
        for hook_id, pattern in dead:
            print(f"  - {hook_id}: {pattern}", file=sys.stderr)
        print(
            "\nA hook that matches nothing exits zero and reports green, so the commit "
            "looks gated when it is not. Fix the scope.",
            file=sys.stderr,
        )
        return 1

    if drift:
        print(file=sys.stderr)
        print(
            f"The scopes of {DOC_HOOKS} must name exactly the documents with a "
            "`<!-- q-example: ... -->` block (scripts/dev/doc_examples.py). Edit the "
            "`docs/(...)\\.md$` alternation in .pre-commit-config.yaml to match.",
            file=sys.stderr,
        )
        return 1

    if q_drift:
        print(file=sys.stderr)
        print(
            f"The scopes of {Q_SUITE_HOOKS} must take every data file a q file names: "
            "scripts/dev/q_test_impact.py selects suites for it, and a hook its scope "
            "skips never asks. Widen the `files:` of each in .pre-commit-config.yaml.",
            file=sys.stderr,
        )
        return 1

    if ungated:
        print(file=sys.stderr)
        print(
            f"{len(ungated)} tracked Python file(s) fall outside the lint gate "
            f"{LINT_HOOKS}, the test gate {TEST_HOOKS} or the type gate "
            f"{TYPE_HOOKS}, so they are not fully "
            f"checked on commit. Widen the relevant scopes, or add a path to "
            f"LINT_EXEMPT with a reason.",
            file=sys.stderr,
        )
        return 1

    return 0
