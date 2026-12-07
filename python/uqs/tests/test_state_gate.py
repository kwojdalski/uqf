"""The gate for durable shared state (#3306): uqs.state is the one place that
locks a file or renames one into place, and the modules registered as owning
a state file write it only through uqs.state.

Every state file used to reinvent the lock and the atomic write, and the same
races came back one file at a time (a lock beside a symlink, a read outside the
lock, a write that was not one rename). So:

- anywhere in the package, ``fcntl`` (its import, ``flock``, ``lockf``),
  ``os.replace``/``os.rename`` (or a bare ``replace``/``rename`` imported
  from os), ``shutil.move``, a ``Path.replace``/``Path.rename`` (either
  spelling: ``p.replace(t)`` or ``Path.replace(p, t)``) and
  ``tempfile.mkstemp`` are refused outside state.py;
- in a module registered in STATE_MODULES, a direct ``write_text``,
  ``write_bytes``, ``os.open`` or ``open`` for writing (the builtin or a
  method, a "+" mode included) is refused too.

A caller not yet migrated is listed in ALLOWED with its reason. The list may
only shrink: an entry whose function no longer does what it is listed for
fails, so it is taken out when the caller moves onto uqs.state.
"""

from __future__ import annotations

import ast
from pathlib import Path

import pytest

PACKAGE = Path(__file__).resolve().parents[1] / "src" / "uqs"
HELPER = "state.py"

#: Modules that own a durable shared state file, and the file. They write it
#: through uqs.state only (the write rules), as well as taking no lock of
#: their own (the package-wide rules).
STATE_MODULES: dict[str, str] = {
    "deploy/target_changes.py": "deploy_targets.toml",
    "deploy/history.py": "deploy history (deploy_history.json)",
    "deploy/tunnel_record.py": "tunnel check records",
    "attach/config.py": "an attachment's attachment.json",
    "attach/manifest.py": "an attachment's manifest.json",
    "attach/backfill_owner.py": "a backfill worker's owner record",
    "attach/registry.py": "a site's process.csv",
    "attach/receiver_contract.py": "approved receiver contracts",
    "attach/schema_files.py": "a stack's schema file",
    "attach/sort_file.py": "a stack's sort.csv",
    "cron/entries.py": "uqs cron entries (entries.toml)",
    "external/lifecycle.py": "an external process's pid file",
    "model/plant_metadata_gen.py": "the generated plant metadata",
    "stack/source_settings.py": "a tree's sources.csv",
    "stack/odbc_home.py": "the ODBC home and its .links.json",
}

#: "module:function" -> why it still does it itself. Shrink only.
ALLOWED: dict[str, str] = {
    "attach/config.py:<module>": "imports fcntl for file_locked (below)",
    "attach/config.py:file_locked": (
        "flock on the stack's schema file or sort.csv itself, not beside it: a "
        "sibling lock would drop a new file into the stack's directory (#2909)"
    ),
    "stack/generated.py:<module>": "imports fcntl for file_lock (below)",
    "stack/generated.py:write_text": (
        "the generated-file writer every stack/* config goes through; generated.py "
        "is changed by open PR #3298 - follow-up: delegate to state.write_atomic"
    ),
    "stack/generated.py:file_lock": (
        "the lifecycle lock and TREE_LOCK, raising StackBusy (the frontend's 409); "
        "open PR #3298 - follow-up: delegate to state.locked(reentrant=True)"
    ),
    "stack/generated.py:_taken": "file_lock's non-blocking try (above)",
    "stack/odbc_home.py:_write_config": (
        "etc/ and env.sh of a version being staged in a fresh folder, shared only "
        "once the folder is renamed into place (install)"
    ),
    "stack/odbc_home.py:_point": "swaps a symlink (`current`) in one rename: not a file write",
    "stack/odbc_home.py:install": "renames a staged directory into place: not a file write",
    "stack/odbc_home.py:_set_pair": (
        "the ODBC home's current/previous pair file, temp + rename without fsync; "
        "open PR #3311 changes odbc_home.py - follow-up: state.write_atomic"
    ),
    "external/lifecycle.py:_start": (
        "truncates the process's log file for its stdout: a log, not the pid file"
    ),
    "deploy/python_runtime.py:from_release": (
        "a verified download renamed into the build folder: a build output, not shared state"
    ),
    "stack/hdb_sample.py:_move_in": "renames an HDB partition directory into place",
    "stack/qtree.py:prepare": (
        "swaps a converted q tree directory into place; open PR #3300 changes qtree.py"
    ),
    "stack/runtime.py:_seed_data_dir": "renames a seeded data directory into place",
}

_LOCK_CALLS = {
    ("os", "replace"),
    ("os", "rename"),
    ("tempfile", "mkstemp"),
    ("shutil", "move"),
    ("fcntl", "flock"),
    ("fcntl", "lockf"),
}
_WRITE_MODES = ("w", "a", "x")


def _hits(source: str, owned: bool) -> dict[str, list[str]]:
    """Each function (or <module>) of `source` and what it does that the gate
    refuses; `owned` adds the write rules of a registered state module."""
    tree = ast.parse(source)
    found: dict[str, list[str]] = {}

    def visit(node: ast.AST, where: str) -> None:
        for child in ast.iter_child_nodes(node):
            if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef)):
                visit(child, where if where != "<module>" else child.name)
                continue
            said = _refused(child, owned)
            if said:
                found.setdefault(where, []).append(f"line {getattr(child, 'lineno', '?')}: {said}")
            visit(child, where)

    visit(tree, "<module>")
    return found


def _refused(node: ast.AST, owned: bool) -> str:
    """What `node` does that the gate refuses, "" for nothing."""
    if isinstance(node, ast.Import) and any(a.name == "fcntl" for a in node.names):
        return "imports fcntl"
    if isinstance(node, ast.ImportFrom) and node.module == "fcntl":
        return "imports from fcntl"
    if not isinstance(node, ast.Call):
        return ""
    if isinstance(node.func, ast.Name):
        # `from os import replace` / `from shutil import move`, and the builtin open (#3404)
        name = node.func.id
        if name in ("replace", "rename", "move") and len(node.args) == 2:
            return name
        if owned and name == "open" and _writes(node, first=1):
            return "open for writing"
        return ""
    if not isinstance(node.func, ast.Attribute):
        return ""
    attr, owner = node.func.attr, node.func.value
    if isinstance(owner, ast.Name) and (owner.id, attr) in _LOCK_CALLS:
        return f"{owner.id}.{attr}"
    # Path.replace/rename take one argument; str.replace takes two
    if attr in ("replace", "rename") and len(node.args) == 1 and not node.keywords:
        return f"Path.{attr}"
    if isinstance(owner, ast.Name) and owner.id == "Path" and attr in ("replace", "rename"):
        return f"Path.{attr}"
    if not owned:
        return ""
    # generated.write_text is the stack's own atomic writer (ALLOWED below)
    helper = isinstance(owner, ast.Name) and owner.id in ("state", "generated")
    if attr in ("write_text", "write_bytes") and not helper:
        return attr
    if isinstance(owner, ast.Name) and (owner.id, attr) == ("os", "open"):
        return "os.open"
    if attr == "open" and _writes(node):
        return "open for writing"
    return ""


def _writes(call: ast.Call, first: int = 0) -> bool:
    """Whether `call` - an `open` - asks for a writing mode ("r+" too); `first`
    skips the builtin's path argument."""
    modes: list[ast.expr] = list(call.args[first:]) + [
        k.value for k in call.keywords if k.arg == "mode"
    ]
    return any(
        isinstance(m, ast.Constant)
        and isinstance(m.value, str)
        and (m.value[:1] in _WRITE_MODES or "+" in m.value)
        for m in modes
    )


def _violations() -> dict[str, list[str]]:
    out: dict[str, list[str]] = {}
    for path in sorted(PACKAGE.rglob("*.py")):
        rel = path.relative_to(PACKAGE).as_posix()
        if rel == HELPER:
            continue
        for where, said in _hits(path.read_text(), rel in STATE_MODULES).items():
            out[f"{rel}:{where}"] = said
    return out


def test_no_lock_or_rename_outside_uqs_state():
    """A new state file goes through uqs.state; a caller that cannot is listed
    in ALLOWED, with its reason."""
    unlisted = {k: v for k, v in _violations().items() if k not in ALLOWED}
    assert not unlisted, (
        "lock or atomic write written outside uqs.state - use state.locked, "
        "state.write_atomic or state.locked_update (#3306):\n"
        + "\n".join(f"  {k}: {'; '.join(v)}" for k, v in sorted(unlisted.items()))
    )


def test_the_allowlist_only_shrinks():
    """An entry whose function no longer does what it is listed for is stale:
    take it out, so the list cannot grow back unnoticed."""
    stale = sorted(set(ALLOWED) - set(_violations()))
    assert not stale, f"migrated or gone - remove from ALLOWED: {stale}"


@pytest.mark.parametrize("module", sorted(STATE_MODULES))
def test_each_registered_state_module_exists(module):
    assert (PACKAGE / module).is_file(), module


def test_the_gate_sees_what_it_refuses():
    """The scanner itself, on a module that does each thing once."""
    source = (
        "import fcntl\n"
        "def a(p):\n    p.with_suffix('.tmp').replace(p)\n"
        "def b(p):\n    os.replace(p, p)\n"
        "def c(p):\n    p.write_text('x')\n"
        "def d(p):\n    p.open('a')\n"
        "def e(p):\n    'x'.replace('a', 'b')\n    p.read_text()\n    p.open()\n"
        "def f(p):\n    open(p, 'w')\n"
        "def g(p):\n    replace(p, p)\n"
        "def h(p):\n    shutil.move(p, p)\n"
        "def i(p):\n    Path.replace(p, p)\n"
        "def j(p):\n    p.open('r+')\n"
        "def k(p):\n    open(p)\n    open(p, 'rb')\n"
    )
    found = _hits(source, owned=True)
    assert sorted(found) == ["<module>", "a", "b", "c", "d", "f", "g", "h", "i", "j"]
    assert set(_hits(source, owned=False)) == {"<module>", "a", "b", "g", "h", "i"}
