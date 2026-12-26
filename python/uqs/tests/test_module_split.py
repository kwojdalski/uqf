"""Guards on the uqs package's shape: module size, and layering.

The package was once one 1578-line `core.py`. It was split into focused
modules, and there is no facade over them: a caller imports from the module
that defines what it needs, so there is one path to each name.
"""

from __future__ import annotations

import ast
import importlib.util
import re
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
PKG = REPO / "python" / "uqs"

#: Every module that must import on its own. Dotted, because the package is
#: foldered: `model/` is what the stack declares, `stack/` is the running
#: fleet, `checks/` reads it and `external/` is the processes we start but do
#: not own.
MODULES = (
    "model.schemas",
    "model.pipeline",
    "model.pipelines",
    "paths",
    "runtimes",
    "interpreter",
    "stack.env",
    "stack.procs",
    "stack.listing",
    "stack.runtime",
    "stack.logs",
    "external.crypto",
    "checks.schema_view",
)


@pytest.mark.parametrize("module", MODULES)
def test_each_module_exists_and_imports(module):
    """Each module must import on its own.

    A module that only works when another has already been imported has a
    hidden dependency on import order, which is the kind of thing that works
    in the test suite and fails in a fresh process.
    """
    __import__(f"uqs.{module}")


def _line_budget():
    """scripts/gates/line_budget.py: the rule the three module-size gates share (#3307)."""
    path = REPO / "scripts" / "gates" / "line_budget.py"
    loaded = sys.modules.get("line_budget")
    if loaded is not None and Path(getattr(loaded, "__file__", "") or "").resolve() == path:
        return loaded
    spec = importlib.util.spec_from_file_location("line_budget", path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules["line_budget"] = module
    spec.loader.exec_module(module)
    return module


line_budget = _line_budget()
Exemption = line_budget.Exemption

#: Lines a uqs module may have without an entry in EXEMPT.
BUDGET = 400

#: The modules allowed past BUDGET, dotted from `uqs`: each with its cap, why
#: it is one responsibility a split would cut in two, and the issue or PR that
#: recorded it (scripts/gates/line_budget.py has what each entry must hold).
EXEMPT: dict[str, Exemption] = {
    "external.lifecycle": Exemption(
        443,
        "one detached process's lifecycle - start, identify, record its pid, settle, stop; "
        "its start helpers were split into external/started.py only to make room, and are "
        "folded back",
        "#3307",
    ),
}


def test_no_module_is_past_its_line_budget():
    """The split exists because one file had grown to 1578 lines.

    400 is the default, not 1578: it is roughly the point at which a file
    stops being readable in one sitting, and a module past it usually holds
    more than one responsibility - so the first response is a split along
    one. It is an alarm, not a wall: a module that IS one responsibility may
    pass it with an entry in EXEMPT, whose cap ratchets down and may not be
    passed silently. What still fails is growth nobody recorded or reviewed.

    EVERY module in the package is checked, not the eleven that came out of
    the original core.py split. That list was the reason cli.py reached 1270
    lines across twenty-four commands without anything objecting: it was
    never in it, so the rule it appeared to be under never applied to it.

    `rglob`, not `glob`, and that distinction is the whole rule now the
    package is foldered: a flat glob would go on passing while checking only
    the two modules left at the top level. Same failure as the eleven-module
    list, one directory deeper.
    """
    package = PKG / "src" / "uqs"
    sizes = {
        str(path.relative_to(package).with_suffix("")).replace("/", "."): len(
            path.read_text().splitlines()
        )
        for path in sorted(package.rglob("*.py"))
        if path.name != "__init__.py"
    }
    assert len(sizes) > 100, f"found only {len(sizes)} modules under {package}"
    found = line_budget.problems(sizes, BUDGET, EXEMPT, "EXEMPT in test_module_split.py")
    assert not found, "\n".join(found)


#: What each folder is allowed to import from, and nothing else. The order is
#: the layering: `model/` is what the stack declares, `stack/` is the fleet
#: that runs, `external/` and `checks/` act on a running fleet, `deploy/` puts
#: a release of it on a server, and `cli/` and `scaffold/` are front ends,
#: which import what they use from where it is defined.
#:
#: The LEAVES - `paths`, `logger`, `duration`, `cells`, `timefmt`, ... - are
#: omitted from every list because everything may import them. They are not
#: listed anywhere (#2170): `_leaves()` reads them from the source, as the
#: top-level modules and the `logger` package whose uqs imports reach only
#: other leaves, so they cannot take part in a cycle. A new leaf module is one
#: new file; one that starts importing a folder simply stops being a leaf, and
#: the layering test then holds its importers to that folder's rules.
#: `generated` sits under everything: modules written from the q tree
#: (uqs.generated.q_facts, #818), which import nothing from this package -
#: so any layer may read them and none of them can close a cycle.
ALLOWED_IMPORTS = {
    "generated": set(),
    "model": {"generated"},
    "stack": {"generated", "model"},
    "external": {"generated", "model", "stack"},
    "checks": {"generated", "model", "stack"},
    "scaffold": {"generated", "model", "stack"},
    "deploy": {"generated", "model", "stack"},
    # attaching a job to a stack that already exists: reads declarations and bundles
    # (model, stack) and talks to running processes; nothing above it but the CLI.
    "attach": {"generated", "model", "stack"},
    # scheduled uqs commands (#2987): the entries sit beside the attachments (stack);
    # what `run` means is handed in by the CLI, so nothing above it but the CLI.
    "cron": {"generated", "model", "stack"},
    # presets (#3491): a uqs command saved under a name, kept beside the cron entries (stack)
    # and its outcomes rotated as theirs are (cron); parsing one is the CLI's.
    "preset": {"generated", "model", "stack", "cron"},
    "cli": {
        "generated",
        "model",
        "stack",
        "scaffold",
        "external",
        "checks",
        "deploy",
        "attach",
        "cron",
        "preset",
    },  # fmt: skip
}

_IMPORT = re.compile(r"^\s*(?:from|import) uqs(?:\.(\w+))?(?: import ([\w, ]+))?", re.M)


def _uqs_targets(source: str) -> set[str]:
    """The uqs folders and modules `source` imports - read from its syntax tree,
    not its text, so a scaffold template that WRITES `from uqs.external ...`
    into a generated file is not mistaken for an import of its own (#715).
    Imports inside functions count, as the lazy ones in cli/ must."""
    out: set[str] = set()
    for node in ast.walk(ast.parse(source)):
        if isinstance(node, ast.ImportFrom) and node.module:
            parts = node.module.split(".")
            if parts[0] != "uqs":
                continue
            # `from uqs import paths as stack_paths`: the target is the name.
            out.update([parts[1]] if len(parts) > 1 else [a.name for a in node.names])
        elif isinstance(node, ast.Import):
            out.update(
                a.name.split(".")[1]
                for a in node.names
                if a.name.startswith("uqs.") and len(a.name.split(".")) > 1
            )
    return out


def _unit_imports() -> dict[str, set[str]]:
    """Each top-level module and package of uqs, and the other top-level names
    its source imports. `__init__`/`__main__` are the package's entry, not units."""
    root = PKG / "src" / "uqs"
    units: dict[str, list[Path]] = {}
    for path in sorted(root.glob("*.py")):
        if not path.name.startswith("__"):
            units[path.stem] = [path]
    for folder in sorted(p for p in root.iterdir() if (p / "__init__.py").is_file()):
        units[folder.name] = sorted(folder.rglob("*.py"))
    return {
        name: set().union(*(_uqs_targets(f.read_text()) for f in files)) - {name}
        for name, files in units.items()
    }


def _leaves() -> set[str]:
    """The units that import no folder of uqs (#2170): the largest set of units
    each of whose uqs imports is itself in the set. Read from the source, so
    a leaf is added by writing the file and lost by importing a layer."""
    imports = _unit_imports()
    leaves = {name for name in imports if name not in ALLOWED_IMPORTS}
    while True:
        kept = {name for name in leaves if imports[name] <= leaves}
        if kept == leaves:
            return leaves
        leaves = kept


LEAVES = _leaves()


def _folder_imports(folder: str) -> set[str]:
    """Which other folders the modules in `folder` reach into."""
    out: set[str] = set()
    for path in sorted((PKG / "src" / "uqs" / folder).rglob("*.py")):
        out |= _uqs_targets(path.read_text())
    out.discard(folder)
    return out - LEAVES


def test_the_leaves_stay_leaves():
    """A leaf that imported a folder could close a cycle through it."""
    source = (PKG / "src" / "uqs" / "interpreter.py").read_text()
    reached = {m.group(1) or m.group(2) for m in _IMPORT.finditer(source)}
    # logger reaches nothing of uqs beyond itself, as paths already relies on.
    assert reached <= {"paths", "logger", "renamed_env"}, reached
    # uqs.timerange (#1735): the one time-range parser, for every layer
    source = (PKG / "src" / "uqs" / "timerange.py").read_text()
    reached = {m.group(1) or m.group(2) for m in _IMPORT.finditer(source)}
    assert reached <= {"paths", "timefmt", "duration"}, reached
    # `timefmt` and `liveness` must import nothing: uqf_frontend's read path
    # imports them (#1326, #1362). `runtimes` is what `paths` builds on.
    imports = _unit_imports()
    for leaf in ("runtimes", "timefmt", "liveness", "portexpr"):
        assert not imports[leaf], leaf
    # a leaf cycle would be one the layering never sees: leaves import leaves
    order: list[str] = []
    pending = {name: imports[name] & LEAVES for name in LEAVES}
    while pending:
        free = sorted(n for n, deps in pending.items() if not deps - set(order))
        assert free, f"leaves import each other in a cycle: {sorted(pending)}"
        order += free
        pending = {n: d for n, d in pending.items() if n not in free}


def test_the_derived_leaves_equal_the_hand_kept_list_they_replaced():
    """The migration pin (#2170): the one deliberate copy, so that a module
    gaining or losing leaf status is noticed. mcp and mcp_server import cli."""
    assert LEAVES == {
        "duration", "activity_log", "activity_export", "cells", "paths", "logger", "interpreter",
        "runtimes", "timefmt", "timerange", "liveness", "portexpr", "guardrails",
        "renamed_env", "process_stop", "qjson", "qsaid", "state", "remedy",
        "status_rules", "toml_blocks", "mcp_child", "kola_safe", "ps_env", "reader",
    }  # fmt: skip


@pytest.mark.parametrize("folder", sorted(ALLOWED_IMPORTS))
def test_the_folders_are_layers(folder):
    """The package was thirty-one flat modules; the folders are a claim about
    which of them may depend on which, and a claim in a README is not a rule.

    The one that matters is `model/` importing nothing: it is the DECLARED
    shape of the stack - which pipelines exist, what tables they write, what
    depends on what - and it has to be readable without the code that starts
    processes. `uqs status` on a dead fleet, the generated docs and the
    scaffolder all rely on that, and each would fail in a different confusing
    way if a `stack/` import crept in.
    """
    extra = _folder_imports(folder) - ALLOWED_IMPORTS[folder]
    assert not extra, (
        f"{folder}/ imports from {sorted(extra)}, which is above it in the layering - "
        f"it may only reach {sorted(ALLOWED_IMPORTS[folder]) or ['paths', 'logger']}"
    )


def test_every_folder_is_in_the_layering():
    """A new folder that nobody added to ALLOWED_IMPORTS would be exempt from
    the rule, which is how the flat package went 1270 lines unchecked."""
    package = PKG / "src" / "uqs"
    folders = {
        d.name for d in package.iterdir() if d.is_dir() and d.name not in {"__pycache__", "logger"}
    }
    assert folders == set(ALLOWED_IMPORTS), folders ^ set(ALLOWED_IMPORTS)
