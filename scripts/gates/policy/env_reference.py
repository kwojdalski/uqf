"""Keep ``docs/reference/environment.md`` and the code's actual environment surface in
agreement, in both directions.

It was asked what the required-versus-optional environment set is and where it
is documented as one list. The list is hand-written, because "optional, and
here is what happens when it is unset" is a judgement no generator can read
off a ``os.environ.get`` call. A hand-written list decays, so this gate
checks it rather than a generator producing it - the same shape as
``check.py hook-scopes``, and the settled split: generate what is
mechanical, check what is not.

Two directions, because each catches a different failure:

* **Undocumented** - a variable the code reads that the page never mentions.
  This is the state the repository was in before the page existed.
* **Stale** - a row for a variable nothing reads any more, which is how a
  reference page ends up describing a previous version of the system. This is
  the direction a generator would give for free and a hand-written page
  otherwise never gets.

Scope is the *operator's* surface: ``src/``, ``scripts/``, ``sidecars/`` (a
bundle's code reads its own variables once installed), each package's
``src/``, ``web/``, and the smoke scripts under ``tests/q/``. Fixtures are
excluded on purpose - ``tests/q/test_worker_config.q`` sets eleven throwaway
keys to prove the precedence order, and demanding rows for ``UQF_X`` and
``UQF_ONLY_YAML`` would bury the twenty-three variables that matter.

    python3 scripts/gates/check.py env-reference
"""

from __future__ import annotations

import ast
import csv
import importlib.util
import re
import sys
from pathlib import Path


def _load_q_source():
    """scripts/gates/q_source.py: the q comment model every rule shares (#3187)."""
    path = Path(__file__).resolve().parents[1] / "q_source.py"
    loaded = sys.modules.get("q_source")
    if loaded is not None and Path(getattr(loaded, "__file__", "") or "").resolve() == path:
        return loaded
    spec = importlib.util.spec_from_file_location("q_source", path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules["q_source"] = module
    spec.loader.exec_module(module)
    return module


q_source = _load_q_source()

#: Every path below is relative to the repository root, which
#: scripts/gates/check.py resolves and passes in.
DOC = Path("docs/reference/environment.md")

#: THE declaration of every variable the page documents (#2169): one CSV row
#: each, whose first column is the name. The page's two variable tables are
#: rendered from these by `derive.py environment-tables` (scripts/generate/
#: environment_tables.py), and `documented` below reads the same rows, so a
#: variable is declared in exactly one place. Adding one is adding a row.
READ_TABLE = Path("docs/reference/environment/read.csv")
PRODUCED_TABLE = Path("docs/reference/environment/produced.csv")
DECLARATIONS = (READ_TABLE, PRODUCED_TABLE)

#: Directories whose reads are an operator's business. `web/` is included
#: because a Vite config's `process.env` is as much a knob as a q `getenv`.
SCOPE_DIRS = ("src", "scripts", "sidecars", "web")
#: Package sources, found rather than listed so a new workspace member is
#: covered the day it is added instead of the day someone remembers.
PACKAGE_SRC_GLOB = "python/*/src"
#: Operator tools that happen to live in the test tree. Run by hand against a
#: real source, which is exactly why they are not in the unit lane.
EXTRA_FILES = ("tests/q/smoke_external_metadata.q",)

SCANNED_SUFFIXES = {".q", ".py", ".ts", ".js", ".sh", ".yaml", ".yml"}

#: A literal environment read. Only literals: `getenv \`$env_var` builds its
#: name at runtime and has no name to collect, which is what the doc's
#: pattern rows are for.
LITERAL_READS = (
    # q: getenv `NAME and getenv[`NAME]
    re.compile(r"getenv\s*[\[@]?\s*`([A-Z][A-Z0-9_]*)"),
    # Python: os.environ.get("NAME"), os.getenv("NAME"), os.environ["NAME"]
    re.compile(r"os\.(?:environ\.get|getenv)\s*\(\s*[\"']([A-Z][A-Z0-9_]*)[\"']"),
    re.compile(r"os\.environ\s*\[\s*[\"']([A-Z][A-Z0-9_]*)[\"']\s*\](?!\s*=[^=])"),
    # the name by keyword, os.getenv(key="NAME")
    re.compile(r"os\.(?:environ\.get|getenv)\s*\(\s*key\s*=\s*[\"']([A-Z][A-Z0-9_]*)[\"']"),
    # The same reads through an alias - `env = os.environ if environ is None
    # else environ`, a mapping passed in for a test - by the names this tree
    # gives one: `env.get("NAME")`, `environ["NAME"]`. A subscript that is
    # ASSIGNED (`env["NAME"] = ...`) builds a child's environment; it reads
    # nothing (GATES-13).
    re.compile(r"(?<![\w.])(?:env|environ)\.get\s*\(\s*[\"']([A-Z][A-Z0-9_]*)[\"']"),
    re.compile(r"(?<![\w.])(?:env|environ)\s*\[\s*[\"']([A-Z][A-Z0-9_]*)[\"']\s*\](?!\s*=[^=])"),
    # click reads an option's default from `envvar="NAME"`; one named by a
    # module constant is the `..._ENV = "NAME"` pattern below.
    re.compile(r"\benvvar\s*=\s*[\"']([A-Z][A-Z0-9_]*)[\"']"),
    # uqf_frontend's typed helpers, which wrap os.environ.get one level down.
    # ANY `_<word>_env("NAME")`, not an enumerated list of them: the list read
    # `_(?:int|path)_env` and a third helper - `_flag_env`, for a boolean -
    # was therefore invisible the day it was written. Its variable reported as
    # documented-but-read-by-nothing, which points the reader at the docs
    # when the gate is what needs changing. A gate that must be edited
    # whenever the code grows a sibling of something it already understands
    # is a gate that will one day not be.
    re.compile(r"_[a-z]+_env\s*\(\s*[\"']([A-Z][A-Z0-9_]*)[\"']"),
    # A module constant naming a variable, e.g. CRYPTORUST_ROOT_ENV = "..."
    re.compile(r"^(?:[A-Z][A-Z0-9_]*_)?ENV\s*=\s*[\"']([A-Z][A-Z0-9_]*)[\"']", re.MULTILINE),
    # A q process DECLARING the variables it requires as a symbol vector, then
    # reading them through a loop: `required_env:`A`B`C` with `getenv nm`.
    # The read itself carries no literal, so without this the names look
    # unread - which is how scripts/processes/torq_backfill.q's four variables were
    # reported as documented-but-dead on their first run. Declaring the set is
    # better practice than four scattered getenv calls (it lets the process
    # refuse naming every missing one at once), so the gate should
    # understand the better idiom rather than push code toward the worse one.
    re.compile(r"required_env\s*:\s*((?:`[A-Z][A-Z0-9_]*)+)"),
    # q reading several at once: `getenv each `A`B`C`. torq.q reads KDBCODE,
    # KDBSERVCODE and KDBAPPCODE this way to find the handler directories, and
    # without this KDBSERVCODE - set by build_env, read only there - looked
    # exported to nobody.
    re.compile(r"getenv\s+each\s+((?:`[A-Z][A-Z0-9_]*)+)"),
    # q: a name cast from a string, getenv`$"NAME", and a list in parentheses,
    # `getenv each (`A;`B)` - a literal name in the text of each (D19).
    re.compile(r"getenv\s*\[?\s*`\$\s*\"([A-Z][A-Z0-9_]*)\""),
    re.compile(r"getenv\s+each\s*\(\s*((?:`[A-Z][A-Z0-9_]*\s*;?\s*)+)\)"),
    # TypeScript: process.env.NAME
    re.compile(r"process\.env\.([A-Z][A-Z0-9_]*)"),
    re.compile(r"process\.env\s*\[\s*[\"']([A-Z][A-Z0-9_]*)[\"']\s*\]"),
    # `.qdata.cfg` wraps getenv with a `.env`-file fallback, so its reads are
    # invisible to the getenv pattern above. Requires an upper-case backtick
    # name immediately, which keeps it off unrelated `cfg[` calls.
    re.compile(r"(?:\.qdata\.)?cfg\s*\[\s*`([A-Z][A-Z0-9_]*)"),
)

#: A shell or YAML read of one of this tree's variables, `$UQF_X` or `${UQF_X:-default}`
#: (GATES3-11): every pattern above is q, Python, TS or click syntax, so the .sh and .yaml
#: SCANNED_SUFFIXES claim read nothing. Held to the UQF_/UQS_ prefixes, so a script's own
#: locals (`$PREFIX`) are not taken for knobs.
SHELL_READ = re.compile(r"\$\{?((?:UQF|UQS)_[A-Z0-9_]*)")
SHELL_SUFFIXES = frozenset({".sh", ".yaml", ".yml"})

#: The ONE read in the code that consults a .env file. `.qdata.cfg` is the only
#: reader with a file fallback; everything else reads the OS environment. uqs
#: also loads .env into the processes IT starts (uqs.stack.envfiles), but a
#: process started any other way never sees it, so this pattern, alone, decides
#: what may appear in .env.example: a key read any other way works under uqs
#: and is silently ignored everywhere else.
DOTENV_READ = LITERAL_READS[-1]

ENV_EXAMPLE = Path(".env.example")

#: q comments are not reads: `worker_config.q`'s own `@eg` line reads
#: `.qetl.cfg.explain[`backfill_from]`, which made the first run of this gate
#: demand a row for UQF_BACKFILL_FROM - a variable nothing sets, illustrating
#: the mechanical mapping rather than configuring anything. Documentation is
#: not a call site. q_source decides what is a comment, string-aware, so a
#: trailing ` /` comment and a block comment are stripped too (#3187).
#: `.qetl.cfg` maps a config key to UQF_ plus the upper-cased key, so a
#: production read of `dry_run` means UQF_DRY_RUN is live with that string
#: appearing in no file. This is the one case grep cannot answer and the
#: strongest reason the doc exists.
QWCFG_READ = re.compile(r"\.qetl\.cfg\.(?:get_long|get_flag|raw|explain)\s*\[?\s*`([a-z_]+)")

#: `build_env`'s dict keys: produced for TorQ, never read back by us, so they
#: are exempt from the stale direction but still required to be documented -
#: and, per `producer_consumers` below, required to have a consumer SOMEWHERE.
#: Exempting them from both directions is what let `KDBSTACKID` sit here for
#: months exporting `-stackid <port>` to nobody.
ENV_PRODUCER = Path("python/uqs/src/uqs/stack/env.py")

#: Where a produced variable may legitimately be consumed. Mostly the vendored
#: trees: `build_env` exists to feed them, so `lib/` is the answer for nearly
#: every row, and a check that ignored it would call all 22 of them dead.
CONSUMER_ROOTS = ("lib", "src", "scripts", "python", "web", "tests")

#: Consumers that do not count, each for a stated reason. Excluding one is a
#: claim that a hit there does not keep the variable alive.
NON_CONSUMERS = (
    # The vendored framework's own test harness and docs. We run neither, so a
    # variable used only by `lib/torq/tests/**/run.sh` is dead FOR US even
    # though the file is real - which is the whole distinction this check
    # draws.
    "lib/torq/tests/",
    "lib/torq/docs/",
    # Monit templates: an ops integration this repository does not deploy.
    "lib/torq/monit/",
    # The vendored launcher `uqs` replaced. It does not merely go unused - it
    # ASSIGNS the variables it reads (`KDBSTACKID="-stackid ${KDBBASEPORT}"`),
    # so a hit here never demonstrates that our value is wanted.
    "start_torq_demo_mac",
    # Both vendored setenv.sh files DEFINE these rather than consume them, and
    # bootstrap() points SETENV at a generated file instead, so neither runs.
    "lib/torq/setenv.sh",
    "lib/torq-finance-starter-pack/setenv.sh",
)

#: The consumer scan needs suffixes the READ scan does not. `process.csv` is
#: where most of `build_env` is consumed - every `${KDBHDB}`-style placeholder
#: in a process row - and `.csv` is absent from SCANNED_SUFFIXES, so without
#: this the check reported `KDBAPPCODE` (consumed only by the vendored
#: process.csv) as exported to nobody. A false positive on a live variable is
#: worse than the hole it was added to close: it teaches the reader to
#: disbelieve the gate.
CONSUMER_SUFFIXES = SCANNED_SUFFIXES | {".csv", ".txt", ".tsx", ".toml"}

#: A shell or CSV expansion of a variable: `$NAME` or `${NAME}`. process.csv
#: placeholders and torq.sh both look like this, and between them they are how
#: most of `build_env` is actually consumed.
EXPANSION = re.compile(r"\$\{?([A-Z][A-Z0-9_]*)\}?")

#: This file. Its own regexes contain example variable names, and scanning
#: itself made the first run report a variable called NAME - the same
#: self-inclusion bug `test_module_split.py` hit when it demanded the facade
#: export a symbol named `thing`. Named by its place in the tree, not by
#: `__file__`, because the tree checked need not be the one this file runs
#: from (`check.py env-reference --root DIR`): a copy of this file in DIR is
#: as much this file as the one running.
SELF = Path("scripts/gates/policy/env_reference.py")

#: Read to locate the interpreter and the user's home, not to configure
#: anything - and TZ, which q's own clock (`.z.P`, `ltime`) reads with no name in
#: any file. Documented under "Prerequisites", which is prose, not a row.
PREREQUISITES = frozenset({"HOME", "QHOME", "PATH", "TZ"})


def python_reads(text: str) -> set[str]:
    """The literal variable names a Python module reads, however its environment is
    reached (D19): `getenv("N")` after `from os import getenv`, `"N" in os.environ`,
    `os.environ.setdefault("N", ...)` and `.pop("N")`, beside the `.get` and `[...]`
    forms the patterns above read. A module that does not parse is left to them."""
    try:
        tree = ast.parse(text)
    except SyntaxError:
        return set()

    def name_of(node: ast.AST | None) -> str | None:
        if isinstance(node, ast.Constant) and isinstance(node.value, str):
            return node.value if re.fullmatch(r"[A-Z][A-Z0-9_]*", node.value) else None
        return None

    def is_environ(node: ast.AST) -> bool:
        return (isinstance(node, ast.Attribute) and node.attr == "environ") or (
            isinstance(node, ast.Name) and node.id == "environ"
        )

    found: set[str] = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Call):
            # click: envvar=["A", "B"] (a list is accepted) - each name is a read
            for kw in node.keywords:
                if kw.arg == "envvar" and isinstance(kw.value, ast.List | ast.Tuple):
                    found.update(n for e in kw.value.elts if (n := name_of(e)))
        if isinstance(node, ast.Call) and node.args:
            func = node.func
            bare = isinstance(func, ast.Name) and func.id == "getenv"
            method = isinstance(func, ast.Attribute) and (
                func.attr == "getenv"
                or (func.attr in ("get", "setdefault", "pop") and is_environ(func.value))
            )
            if (bare or method) and (n := name_of(node.args[0])):
                found.add(n)
        elif isinstance(node, ast.Compare) and len(node.ops) == 1:
            if isinstance(node.ops[0], ast.In | ast.NotIn) and is_environ(node.comparators[0]):
                if n := name_of(node.left):
                    found.add(n)
    return found


def scanned_files(root: Path) -> list[Path]:
    """Every file whose environment reads this gate holds the doc to."""
    out: list[Path] = []
    roots = [root / d for d in SCOPE_DIRS]
    roots += sorted(root.glob(PACKAGE_SRC_GLOB))
    for scope in roots:
        if not scope.is_dir():
            continue
        for path in sorted(scope.rglob("*")):
            if path.is_file() and path.suffix in SCANNED_SUFFIXES:
                if "node_modules" in path.parts or ".venv" in path.parts:
                    continue
                if path.relative_to(root) == SELF:
                    continue
                out.append(path)
    out += [root / f for f in EXTRA_FILES if (root / f).is_file()]
    return out


def read_names(root: Path) -> dict[str, list[str]]:
    """Variable name -> the files that read it, for a message that names a
    file rather than leaving the reader to grep for it."""
    found: dict[str, list[str]] = {}
    for path in scanned_files(root):
        text = path.read_text(encoding="utf-8", errors="replace")
        if path.suffix == ".q":
            text = q_source.code(text)
        rel = str(path.relative_to(root))
        names = set()
        for pattern in LITERAL_READS:
            for m in pattern.findall(text):
                # A backtick run like "`A`B`C" is one match; split it.
                names.update(
                    x.strip(" ;") for x in m.split("`") if x.strip(" ;")
                ) if "`" in m else names.add(m)
        names |= {"UQF_" + key.upper() for key in QWCFG_READ.findall(text)}
        if path.suffix == ".py":
            names |= python_reads(text)
        if path.suffix in SHELL_SUFFIXES:
            names.update(SHELL_READ.findall(text))
        for name in names:
            found.setdefault(name, []).append(rel)
    return found


def produced_names(root: Path) -> set[str]:
    """The keys `build_env` returns, parsed from its own dict literal."""
    producer = root / ENV_PRODUCER
    if not producer.is_file():
        return set()
    text = producer.read_text(encoding="utf-8")
    return set(re.findall(r'^\s*"([A-Z][A-Z0-9_]*)":\s', text, re.MULTILINE))


def producer_consumers(root: Path, produced: set[str]) -> dict[str, list[str]]:
    """{produced variable: files that consume it}, excluding NON_CONSUMERS.

    Separate from `read_names` because the scope is different in both
    directions: this one must include `lib/`, which the read side deliberately
    excludes ("their surface is not ours to verify"), and must exclude parts of
    `lib/` that exist but never run here.

    A variable with an empty list is exported to nobody. That is not the same
    as unused-by-us: `KDBTESTS` is read only by `lib/torq/torq.q`, which every
    process loads, and is live. The distinction is whether the consuming file
    is on a path this repository actually executes.
    """
    found: dict[str, list[str]] = {name: [] for name in produced}
    producer = (root / ENV_PRODUCER).resolve()
    for root_name in CONSUMER_ROOTS:
        scope = root / root_name
        if not scope.is_dir():
            continue
        for path in sorted(scope.rglob("*")):
            if not path.is_file() or path.suffix not in CONSUMER_SUFFIXES:
                continue
            rel = str(path.relative_to(root))
            if any(skip in rel for skip in NON_CONSUMERS):
                continue
            if "node_modules" in path.parts or ".venv" in path.parts:
                continue
            if path.relative_to(root) == SELF or path.resolve() == producer:
                continue
            try:
                text = path.read_text(encoding="utf-8", errors="replace")
            except OSError:
                continue
            hits = set(EXPANSION.findall(text))
            for pattern in LITERAL_READS:
                for match in pattern.finditer(text):
                    hits.update(re.findall(r"[A-Z][A-Z0-9_]*", match.group(1)))
            for name in hits & produced:
                found[name].append(rel)
    return found


def declared_rows(root: Path, table: Path) -> list[dict[str, str]]:
    """The rows of one declaration file, by column name: the one parser of the
    format, which the table generator imports rather than repeats.

    A row with more cells than the header is refused, naming its line: an
    unquoted comma in a description split it, and DictReader would otherwise
    drop the tail silently from the rendered table (#3202)."""
    with (root / table).open(newline="", encoding="utf-8") as handle:
        reader = csv.DictReader(handle)
        rows = []
        for row in reader:
            if None in row or None in row.values():
                raise ValueError(
                    f"{table}:{reader.line_num}: {len(reader.fieldnames or [])} columns expected "
                    "(quote a cell that holds a comma)"
                )
            rows.append(row)
        return rows


def documented(root: Path) -> tuple[set[str], set[str]]:
    """(exact names, prefixes) declared in DECLARATIONS.

    Only declared rows count; prose may name anything it likes - the stale
    check would otherwise fire on a sentence explaining why a variable was
    removed. A `NAME<PLACEHOLDER>` row declares a prefix.
    """
    exact: set[str] = set()
    prefixes: set[str] = set()
    for table in DECLARATIONS:
        for row in declared_rows(root, table):
            match = re.fullmatch(r"`([A-Z][A-Z0-9_]*)(<[A-Z_]+>)?`", row["variable"].strip())
            if not match:
                continue
            if match.group(2):
                prefixes.add(match.group(1))
            else:
                exact.add(match.group(1))
    return exact, prefixes


def dotenv_read_names(root: Path) -> set[str]:
    """Every variable that `.qdata.cfg` reads - the only way .env is read."""
    names: set[str] = set()
    for path in scanned_files(root):
        if path.suffix != ".q":
            continue
        text = q_source.code(path.read_text(encoding="utf-8", errors="replace"))
        names.update(DOTENV_READ.findall(text))
    return names


def env_example_keys(root: Path) -> set[str]:
    """The KEY=VALUE keys in .env.example, ignoring comments and blanks."""
    example = root / ENV_EXAMPLE
    if not example.is_file():
        return set()
    keys: set[str] = set()
    for line in example.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        keys.add(line.split("=", 1)[0].strip())
    return keys


#: Where a UQS_ variable may be read: the uqs Python package, which names it.
UQS_READERS = ("python/uqs/",)


def prefix_problems(reads: dict[str, list[str]]) -> dict[str, list[str]]:
    """UQS_ variable -> the files outside the uqs package that read it (#1890):
    `UQS_` is the uqs Python's own prefix, `UQF_` everything else's."""
    return {
        name: sorted(f for f in set(files) if not f.startswith(UQS_READERS))
        for name, files in sorted(reads.items())
        if name.startswith("UQS_") and any(not f.startswith(UQS_READERS) for f in files)
    }


#: Words that make a variable's value a length of time, as `_` tokens of its
#: name. `UQF_FRONTEND_TIMEOUT` held seconds and said so nowhere: an operator
#: who set `UQF_FRONTEND_TIMEOUT_SECONDS` by analogy with
#: `UQF_HDB_RELOAD_SECONDS` was ignored without a word (#2111).
DURATION_WORDS = frozenset(
    {"TIMEOUT", "INTERVAL", "RETENTION", "DELAY", "TTL", "PERIOD", "WAIT", "BACKOFF", "DURATION"}
)
#: The unit a duration variable's name ends in.
DURATION_UNITS = ("MS", "SECONDS", "MINUTES", "HOURS", "DAYS")


def unitless_durations(names: set[str]) -> list[str]:
    """The variables in `names` that hold a length of time - by a word in
    DURATION_WORDS - and do not end in one of DURATION_UNITS."""
    return sorted(
        name
        for name in names
        if DURATION_WORDS & set(name.split("_")) and name.rsplit("_", 1)[-1] not in DURATION_UNITS
    )


def run(root: Path) -> int:
    """Report every disagreement between the page and the code under `root`;
    the exit status. The findings are grouped by direction, each group with
    what to do about it, so the rule reports them itself."""
    for needed in (DOC, *DECLARATIONS):
        if not (root / needed).is_file():
            print(f"error: {needed} is missing", file=sys.stderr)
            return 1

    reads = read_names(root)
    produced = produced_names(root)
    exact, prefixes = documented(root)

    def is_documented(name: str) -> bool:
        return name in exact or any(name.startswith(p) for p in prefixes)

    undocumented = {
        name: files
        for name, files in sorted(reads.items())
        if name not in PREREQUISITES and not is_documented(name)
    }
    missing_produced = sorted(name for name in produced if not is_documented(name))
    consumers = producer_consumers(root, produced)
    unconsumed = sorted(name for name, files in consumers.items() if not files)
    stale = sorted(
        name
        for name in exact
        if name not in reads and name not in produced and name not in PREREQUISITES
    )

    problems = 0
    unitless = unitless_durations(set(reads) | produced | exact)
    if unitless:
        problems += len(unitless)
        print("A duration variable whose name does not say its unit:", file=sys.stderr)
        for name in unitless:
            print(f"  {name}", file=sys.stderr)
        print(
            f"\nEnd it in one of {', '.join('_' + u for u in DURATION_UNITS)} (#2111), and refuse "
            "the old name in uqs.renamed_env.RENAMED_ENV.",
            file=sys.stderr,
        )
    misprefixed = prefix_problems(reads)
    if misprefixed:
        problems += len(misprefixed)
        print("A UQS_ variable read outside the uqs Python package:", file=sys.stderr)
        for name, files in misprefixed.items():
            print(f"  {name}  ({', '.join(files[:3])})", file=sys.stderr)
        print(
            "\nUQS_ is the uqs Python's own; a variable q or another package reads is "
            "UQF_ (#1890).\nRename it, refusing the old name in uqs.interpreter.REMOVED_ENV.",
            file=sys.stderr,
        )
    if undocumented:
        problems += len(undocumented)
        print(
            "Read by the code, absent from docs/reference/environment/read.csv "
            "(add a row, then `derive.py environment-tables`):",
            file=sys.stderr,
        )
        for name, files in undocumented.items():
            print(f"  {name}  ({', '.join(sorted(set(files))[:3])})", file=sys.stderr)
    if missing_produced:
        problems += len(missing_produced)
        print(
            "\nProduced by build_env, absent from docs/reference/environment.md:",
            file=sys.stderr,
        )
        for name in missing_produced:
            print(f"  {name}", file=sys.stderr)
    if unconsumed:
        problems += len(unconsumed)
        print(
            "\nExported by build_env, consumed by nothing that runs here:",
            file=sys.stderr,
        )
        for name in unconsumed:
            print(f"  {name}", file=sys.stderr)
        print(
            "\nEvery variable build_env exports is written into the generated "
            "setenv.sh and\ninherited by every process torq.sh starts, so one "
            "nothing reads is cost with no\neffect. Delete it from build_env "
            "and from docs/reference/environment.md - or, if\nsomething really "
            "does consume it, say where in NON_CONSUMERS' reasoning.",
            file=sys.stderr,
        )
    if stale:
        problems += len(stale)
        print("\nListed in docs/reference/environment.md, read by nothing:", file=sys.stderr)
        for name in stale:
            print(f"  {name}", file=sys.stderr)
        print(
            "\nEither the variable came back under a new name, or the row should go.",
            file=sys.stderr,
        )

    # .env.example may list only what is READ FROM .env. A key that the code
    # reads some other way - from the OS environment, as every Python and
    # TorQ component does - looks set in the file and is not, and the code
    # then reports it missing while the file plainly contains it. The four
    # themes that must stay out (secrets, per-run arguments, deployment
    # wiring, developer knobs) are explained in the file's own header.
    dotenv_only = dotenv_read_names(root)
    wrong_file = sorted(k for k in env_example_keys(root) if k not in dotenv_only)
    if wrong_file:
        problems += len(wrong_file)
        print("\nIn .env.example, but not read from .env by anything:", file=sys.stderr)
        for name in wrong_file:
            how = ", ".join(sorted(set(reads.get(name, [])))[:3]) or "nothing reads it at all"
            print(f"  {name}  (read from the OS environment only, by: {how})", file=sys.stderr)
        print(
            "\nOutside uqs, only .qdata.cfg reads .env. Set these in the shell or .envrc "
            "instead - see the header of .env.example for which theme each belongs to.",
            file=sys.stderr,
        )

    if problems:
        print(
            f"\n{problems} problem(s). docs/reference/environment.md is the operator-facing list;",
            file=sys.stderr,
        )
        print("it is only worth having while it is complete.", file=sys.stderr)
        return 1

    read_count = len(reads) - len(PREREQUISITES & set(reads))
    print(
        f"docs/reference/environment.md matches the code: {read_count} read, "
        f"{len(produced)} produced (each consumed somewhere), "
        f"{len(prefixes)} pattern(s)."
    )
    return 0
