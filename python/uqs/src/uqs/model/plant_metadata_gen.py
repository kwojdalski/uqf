"""Write `src/etl/generated/plant_schema.json`: ask q, then rename into place (#1781).

The reader, the fingerprints and the shapes are uqs.model.plant_metadata's;
this is the half that needs q. scripts/generate/export_plant_schema.q loads
plant_tables.q and the plant_registry.q it calls, alone - no init.q, no
feed, no worker, no port - on KDB-X or PeachQ, and prints JSON; this checks
it, renders it with the fingerprints of the inputs it was made from, and
writes it through a temporary file and an atomic rename. It refuses when
the inputs change while q runs, and a failure leaves the previous file in
place - which the fingerprint then calls stale.
derive.py's plant-schema target is the command; a bundle install calls
ensure() itself.

    uv run python scripts/generate/derive.py plant-schema           # ensure(): regenerate if stale
    uv run python scripts/generate/derive.py plant-schema --force   # write(): regenerate (needs q)
    uv run python scripts/generate/derive.py plant-schema --check   # generate(): compare (needs q)
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

from uqs import state
from uqs.model.plant_metadata import (
    ATTRIBUTES,
    EXPORTER,
    EXPORTER_VERSION,
    GENERAL,
    PLANT_SCHEMA_FILE,
    Q_TYPES,
    SchemaMetadataError,
    is_current,
    tree_fingerprint,
    vendored_fingerprint,
    vendored_schema,
)
from uqs.paths import PLANT_REGISTRY_FILE, TABLES_FILE, TORQAPPHOME_ENV, repo_root


def export(root: Path, vendored: Path | None = None) -> dict:
    """Run the exporter over the tree at `root` - beside the starter pack
    `vendored` (a database.q) when given; return what q printed."""
    from uqs.interpreter import q_interpreter

    env = os.environ.copy()
    if vendored is not None:
        env[TORQAPPHOME_ENV] = str(vendored.parent)
    q = q_interpreter(env)
    if q is None:
        raise SchemaMetadataError(
            f"cannot generate {root / PLANT_SCHEMA_FILE}: no q interpreter - set $QCMD, "
            "or put q on PATH"
        )
    env.setdefault("QHOME", str(Path.home() / ".kx"))
    try:
        r = subprocess.run(
            [str(q), str(repo_root() / EXPORTER), "-q"],
            cwd=root,
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            errors="replace",
            timeout=120,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise SchemaMetadataError(f"the plant schema exporter could not run: {exc}") from None
    lines = [ln for ln in r.stdout.split("\n") if ln.strip()]
    if r.returncode or not lines:
        said = (r.stderr.strip() or r.stdout.strip())[-2000:]
        raise SchemaMetadataError(
            f"q could not load {root / TABLES_FILE} to export its schemas "
            f"(exit {r.returncode}):\n{said}"
        )
    try:
        return json.loads(lines[-1])
    except ValueError as exc:
        raise SchemaMetadataError(f"the plant schema exporter printed no JSON: {exc}") from None


def _check(found: dict) -> None:
    """Refuse what the metadata cannot represent, naming it."""
    seen: set[str] = set()
    for t in found["tables"]:
        if t["name"] in seen:
            raise SchemaMetadataError(f"table {t['name']} is exported twice")
        seen.add(t["name"])
        names = [c["name"] for c in t["columns"]]
        for n in (t["name"], *names):
            if "\ufffd" in n:
                raise SchemaMetadataError(f"{t['name']}: the name {n!r} is not valid UTF-8")
        if dup := sorted({n for n in names if names.count(n) > 1}):
            raise SchemaMetadataError(f"table {t['name']} has duplicate columns: {', '.join(dup)}")
        for c in t["columns"]:
            where = f"{t['name']}.{c['name']}"
            if c["type"] not in Q_TYPES and c["type"] != GENERAL:
                raise SchemaMetadataError(
                    f"{where} has q type {c['type']!r}, which the schema metadata does not "
                    "carry: declare a list-per-row column as () and give its element type "
                    "with .qetl.plant.nested"
                )
            if c["attribute"] not in ATTRIBUTES:
                raise SchemaMetadataError(f"{where} has unknown attribute {c['attribute']!r}")


def check_text(root: Path, tables_text: str) -> None:
    """Refuse `tables_text` as `root`'s plant_tables.q when q cannot load it, or
    loads tables the metadata cannot carry - evaluated in a temporary copy
    beside `root`'s plant_registry.q and starter pack, so nothing in `root` is
    written (#3348). A bundle install asks this before it writes: evaluated only
    after, a bad line was left in the tree with stale metadata that then refused
    the corrected bundle."""
    with tempfile.TemporaryDirectory(prefix="uqs-plant-") as tmp:
        copy = Path(tmp)
        (copy / TABLES_FILE).parent.mkdir(parents=True)
        state.write_atomic(copy / TABLES_FILE, tables_text)
        shutil.copy2(root / PLANT_REGISTRY_FILE, copy / PLANT_REGISTRY_FILE)
        _check(export(copy, vendored_schema(root)))


def render(root: Path, found: dict, vendored: Path) -> str:
    """The metadata file: one line per table, so a diff names the table."""
    head = {
        "exporter_version": EXPORTER_VERSION,
        "fingerprint": {
            "tree": tree_fingerprint(root),
            "vendored": vendored_fingerprint(vendored),
        },
        "bindings": sorted(found.get("bindings") or []),
    }
    out = ["{"]
    for k, v in head.items():
        out.append(f"  {json.dumps(k)}: {json.dumps(v)},")
    out.append('  "tables": {')
    rows = []
    for t in found["tables"]:
        body = {
            "vendored": t["vendored"],
            "columns": [
                {"name": c["name"], "type": c["type"], "attribute": c["attribute"]}
                for c in t["columns"]
            ],
            "nested": t["nested"] or {},
            "sorting": [list(p) for p in t["sorting"]],
            "time_column": t["time_column"],
            "instrument_column": t["instrument_column"],
            "row_ids": t["row_ids"],
            "conditions": [list(p) for p in t["conditions"]],
        }
        rows.append(f"    {json.dumps(t['name'])}: {json.dumps(body)}")
    out.append(",\n".join(rows))
    out.append("  }")
    out.append("}")
    return "\n".join(out) + "\n"


def generate(root: Path | None = None) -> str:
    """The metadata `root`'s tree should have, made by q now. Refused when
    the inputs change while q runs: it would describe neither snapshot."""
    root = (root or repo_root()).resolve()
    vendored = vendored_schema(root)
    before = (tree_fingerprint(root), vendored_fingerprint(vendored))
    found = export(root)
    _check(found)
    if (tree_fingerprint(root), vendored_fingerprint(vendored)) != before:
        raise SchemaMetadataError(
            f"{root / TABLES_FILE} (or {PLANT_REGISTRY_FILE.name}) changed while its schemas "
            "were exported - run again"
        )
    return render(root, found, vendored)


def write(root: Path | None = None) -> bool:
    """Regenerate `root`'s metadata through a temporary file and an atomic
    rename; True when it changed. A failure leaves the previous file."""
    root = (root or repo_root()).resolve()
    text = generate(root)
    path = root / PLANT_SCHEMA_FILE
    if path.is_file() and path.read_text() == text:
        return False
    # the old file's mode, or what the umask gives a new one: mkstemp's 0600
    # renamed over a shared release's 0644 file locks out every other account
    # (#2632) - uqs.state keeps it
    state.write_atomic(path, text)
    return True


def ensure(root: Path | None = None, *, create: bool = True) -> bool:
    """Regenerate only if stale - what a bundle install or a scaffold calls
    after changing plant_tables.q. True when it wrote. Needs q only then.

    `create=False` leaves a tree that carries no metadata at all as it is
    (a stand-in tree, not a checkout or a release): its readers already
    refuse, naming the command, and there is nothing current to keep."""
    root = (root or repo_root()).resolve()
    if is_current(root) or not (create or (root / PLANT_SCHEMA_FILE).is_file()):
        return False
    return write(root)
