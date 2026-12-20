"""Tests for `scripts/generate/derive.py`, the one command for derived artifacts (#1804).

What it promises, each held below: a target runs only when named, and naming
it imports no other target's generator; `--check` compares and writes
nothing; a write is all-or-refused and atomic; the exit status is 0, 1 or 2
for current, stale and misuse. The per-target cases prove each target reaches
its generator and that the committed output is what it derives.
"""

from __future__ import annotations

import dataclasses
import importlib.util
import os
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
SCRIPT = REPO / "scripts" / "generate" / "derive.py"

# scripts/ is not a package, so the script is loaded by path - the idiom
# test_diagrams.py uses, and for the same reason.
_SPEC = importlib.util.spec_from_file_location("derive", SCRIPT)
assert _SPEC and _SPEC.loader
derive = importlib.util.module_from_spec(_SPEC)
sys.modules["derive"] = derive
_SPEC.loader.exec_module(derive)


def _run(*args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(SCRIPT), *args],
        cwd=REPO,
        capture_output=True,
        text=True,
        timeout=300,
        check=False,
    )


# ------------------------------------------------------------ the registry


def test_the_targets_are_registered_by_hand_and_there_is_no_all():
    assert "all" not in derive.TARGETS
    for name, target in derive.TARGETS.items():
        assert target.name == name
        assert target.command().endswith(f"scripts/generate/derive.py {name}")


def test_help_lists_every_target():
    result = _run("--help")
    assert result.returncode == 0
    for name in derive.TARGETS:
        assert name in result.stdout


@pytest.mark.parametrize("argv", [[], ["no-such-target"], ["all"]])
def test_no_or_an_unknown_target_is_a_usage_error(argv, capsys):
    with pytest.raises(SystemExit) as exited:
        derive.main(argv)
    assert exited.value.code == 2


def test_a_target_runs_alone(monkeypatch):
    """Dispatch reaches the named target and no other."""
    ran = []
    for name, target in derive.TARGETS.items():
        monkeypatch.setitem(
            derive.TARGETS,
            name,
            dataclasses.replace(target, run=lambda args, name=name: ran.append(name) or 0),
        )
    assert derive.main(["table-properties", "--check"]) == 0
    assert ran == ["table-properties"]


def test_an_option_of_another_target_is_refused(capsys):
    with pytest.raises(SystemExit) as exited:
        derive.main(["table-properties", "--require"])
    assert exited.value.code == 2


# ----------------------------------------------------------- the lifecycle


def _outputs(tmp_path: Path) -> list:
    return [
        derive.text(tmp_path / "a.txt", "one\n"),
        derive.text(tmp_path / "sub" / "b.txt", "two\n"),
    ]


def _state(tmp_path: Path) -> dict[str, tuple[bytes, int]]:
    return {
        str(p.relative_to(tmp_path)): (p.read_bytes(), p.stat().st_mtime_ns)
        for p in sorted(tmp_path.rglob("*"))
        if p.is_file()
    }


def test_write_then_check_is_current(tmp_path, capsys):
    outputs = _outputs(tmp_path)
    assert derive.settle(outputs, check=False, hint="h") == 0
    assert (tmp_path / "sub" / "b.txt").read_text() == "two\n"
    assert derive.settle(outputs, check=True, hint="h") == 0
    assert "is current" in capsys.readouterr().out


def test_check_reports_a_stale_output_with_a_diff_and_writes_nothing(tmp_path, capsys):
    outputs = _outputs(tmp_path)
    derive.settle(outputs, check=False, hint="h")
    (tmp_path / "a.txt").write_text("edited by hand\n")
    before = _state(tmp_path)
    assert derive.settle(outputs, check=True, hint="run the generator") == 1
    err = capsys.readouterr().err
    assert "a.txt is stale - run the generator" in err
    assert "-edited by hand" in err and "+one" in err
    assert _state(tmp_path) == before


def test_check_reports_a_missing_output_and_creates_nothing(tmp_path, capsys):
    assert derive.settle(_outputs(tmp_path), check=True, hint="h") == 1
    assert "is missing" in capsys.readouterr().err
    assert _state(tmp_path) == {}


def test_a_rendered_output_names_its_source_instead_of_a_diff(tmp_path, capsys):
    target = tmp_path / "d.svg"
    target.write_bytes(b"<svg old/>")
    source = tmp_path / "d.d2"
    assert derive.compare([derive.Output(target, b"<svg new/>", source=source)], "h") == 1
    err = capsys.readouterr().err
    assert "d.d2 has changed since it was rendered" in err
    assert "<svg" not in err


def test_write_leaves_a_current_file_untouched(tmp_path, capsys):
    outputs = _outputs(tmp_path)
    derive.settle(outputs, check=False, hint="h")
    before = _state(tmp_path)
    assert derive.settle(outputs, check=False, hint="h") == 0
    assert _state(tmp_path) == before
    assert "is unchanged" in capsys.readouterr().out


def test_write_keeps_the_mode_and_leaves_no_temporary_file(tmp_path):
    path = tmp_path / "a.txt"
    path.write_text("old\n")
    path.chmod(0o640)
    derive.write([derive.text(path, "new\n")])
    assert path.read_text() == "new\n"
    assert path.stat().st_mode & 0o777 == 0o640
    assert [p.name for p in tmp_path.iterdir()] == ["a.txt"]


def test_a_failed_write_raises_rather_than_reporting_success(tmp_path):
    """A target whose second file cannot be written must not exit 0."""
    (tmp_path / "blocked").mkdir()
    outputs = [
        derive.text(tmp_path / "a.txt", "one\n"),
        derive.text(tmp_path / "blocked", "a directory is in the way\n"),
    ]
    with pytest.raises(OSError):
        derive.settle(outputs, check=False, hint="h")
    assert [p.name for p in sorted(tmp_path.iterdir())] == ["a.txt", "blocked"]


def test_an_empty_output_set_is_refused(capsys):
    assert derive.settle([], check=True, hint="h") == 1
    assert "no outputs" in capsys.readouterr().err


# --------------------------------------------------------------- isolation


def _imports_after(*argv: str) -> set[str]:
    """The modules a fresh interpreter holds after running `derive.py ARGV`.

    Starting a process is refused in the probe, so a target that needs q or
    d2 stops at its first subprocess - after importing what it imports, which
    is what is being measured, and without needing the interpreter.
    """
    probe = (
        "import contextlib, io, runpy, subprocess, sys\n"
        "def refuse(*args, **kwargs):\n"
        "    raise RuntimeError('no processes in this probe')\n"
        "subprocess.run = subprocess.Popen = refuse\n"
        f"sys.argv = ['derive.py', *{list(argv)!r}]\n"
        "try:\n"
        "    with contextlib.redirect_stdout(io.StringIO()):\n"
        f"        runpy.run_path({str(SCRIPT)!r}, run_name='__main__')\n"
        "except (SystemExit, RuntimeError):\n"
        "    pass\n"
        "print('\\n'.join(sorted(sys.modules)))\n"
    )
    result = subprocess.run(
        [sys.executable, "-c", probe],
        cwd=REPO,
        capture_output=True,
        text=True,
        timeout=300,
        check=False,
    )
    assert result.returncode == 0, result.stderr
    return set(result.stdout.split())


#: Each target's generator: the domain module it asks for its outputs.
GENERATORS = {
    "table-properties": "uqs.stack.gateway_access",
    "diagrams": "diagrams",
    "operational-docs": "operational_docs",
    "contract-surface": "contract_surface",
    "q-facts": "q_facts",
    "plant-schema": "uqs.model.plant_metadata_gen",
    "compression-config": "compression_config",
    "housekeeping-config": "housekeeping_config",
    "sort-config": "sort_config",
    "environment-tables": "environment_tables",
}


def test_every_target_names_its_generator_here():
    assert set(GENERATORS) == set(derive.TARGETS)


@pytest.mark.parametrize("name", sorted(GENERATORS))
def test_running_a_target_loads_its_generator_and_no_other(name):
    loaded = _imports_after(name, "--check")
    assert GENERATORS[name] in loaded
    assert not loaded & (set(GENERATORS.values()) - {GENERATORS[name]})


def test_diagrams_needs_no_workspace():
    """It runs under CI's and the hook's bare python3: nothing from uqs."""
    assert not {m for m in _imports_after("diagrams", "--check") if m.split(".")[0] == "uqs"}


def test_help_imports_no_generator():
    loaded = _imports_after("--help")
    assert not loaded & set(GENERATORS.values())
    assert "uqs" not in loaded


# --------------------------------------------------------- table-properties


def test_table_properties_is_current_and_its_check_writes_nothing():
    path = REPO / "scripts" / "torqconfig" / "dataaccess" / "tableproperties.csv"
    before = path.stat().st_mtime_ns
    result = _run("table-properties", "--check")
    assert result.returncode == 0, result.stderr
    assert path.stat().st_mtime_ns == before


def test_table_properties_check_fails_when_the_rows_change(monkeypatch, capsys):
    from uqs.stack import gateway_access

    rows = gateway_access.table_properties_rows()
    monkeypatch.setattr(gateway_access, "table_properties_rows", lambda: [*rows, ",extra,,,,,,,"])
    path = REPO / "scripts" / "torqconfig" / "dataaccess" / "tableproperties.csv"
    committed = path.read_bytes()
    assert derive.main(["table-properties", "--check"]) == 1
    err = capsys.readouterr().err
    assert "tableproperties.csv is stale" in err and "+,extra" in err
    assert "derive.py table-properties" in err
    assert path.read_bytes() == committed


def test_table_properties_does_not_run_q(monkeypatch):
    """It reads the committed q_facts.py; it must never start an interpreter."""

    def no_q(*args, **kwargs):
        raise AssertionError(f"started a process: {args}")

    monkeypatch.setattr(subprocess, "run", no_q)
    monkeypatch.setattr(subprocess, "Popen", no_q)
    assert derive.main(["table-properties", "--check"]) == 0


def test_writing_is_atomic_per_file(tmp_path, monkeypatch):
    """os.replace is the only thing that touches the destination."""
    path = tmp_path / "a.txt"
    path.write_text("old\n")
    seen = []
    real = os.replace
    monkeypatch.setattr(os, "replace", lambda a, b: seen.append(Path(b).name) or real(a, b))
    derive.write([derive.text(path, "new\n")])
    assert seen == ["a.txt"]


# --------------------------------------------------------- contract-surface


def test_contract_surface_refuses_out_with_check(capsys):
    assert derive.main(["contract-surface", "--check", "--out", "/nowhere"]) == 2
    assert "--check writes nothing" in capsys.readouterr().err


def test_contract_surface_check_reports_the_contract_difference(monkeypatch, capsys):
    """A semantic diff, not a byte diff: a gained parameter is named as one."""
    contract = derive.load("contract_surface")
    committed = contract.read_surface(contract.BASELINE)
    current = {**committed, "functions": {k: list(v) for k, v in committed["functions"].items()}}
    ns = sorted(current["functions"])[0]
    entry = dict(current["functions"][ns][0])
    entry["name"] = "a_function_no_tree_has"
    current["functions"][ns] = [*current["functions"][ns], entry]
    monkeypatch.setattr(contract, "build_surface", lambda: current)
    before = {p.name: p.read_bytes() for p in contract.BASELINE.iterdir()}
    assert derive.main(["contract-surface", "--check"]) == 1
    err = capsys.readouterr().err
    assert "## Only in current (1)" in err and "a_function_no_tree_has" in err
    assert "derive.py contract-surface" in err
    assert {p.name: p.read_bytes() for p in contract.BASELINE.iterdir()} == before


def test_contract_surface_check_tells_a_re_split_row_from_the_original(monkeypatch, capsys):
    """GATEMUT G22: `qetl.coverage,claims` and `qetl,coverage.claims` joined to one name."""
    contract = derive.load("contract_surface")
    committed = contract.read_surface(contract.BASELINE)
    fn = {"kind": "function", "name": "claims", "params": ["a"], "rank": 1}
    a = {**committed, "functions": {"qetl.coverage": [fn]}}
    b = {**committed, "functions": {"qetl": [{**fn, "name": "coverage.claims"}]}}
    out = contract.diff_surfaces(a, b, "a", "b")
    assert "\n## Only in a (1)" in out and "\n## Only in b (1)" in out


def test_contract_surface_refuses_an_extra_meta_row(tmp_path):
    """GATEMUT G22: a meta.csv row nothing writes was never compared."""
    import shutil

    contract = derive.load("contract_surface")
    shutil.copytree(contract.BASELINE, tmp_path / "s")
    with (tmp_path / "s" / "meta.csv").open("a") as f:
        f.write("stray,1\n")
    with pytest.raises(ValueError, match="holds stray"):
        contract.read_surface(tmp_path / "s")


def test_contract_surface_check_names_a_missing_file(tmp_path, monkeypatch, capsys):
    contract = derive.load("contract_surface")
    monkeypatch.setattr(contract, "BASELINE", tmp_path)
    assert derive.main(["contract-surface", "--check"]) == 1
    assert "is missing functions.csv" in capsys.readouterr().err
    assert list(tmp_path.iterdir()) == []


# ------------------------------------------------------------------ q-facts


def test_q_facts_check_reports_a_changed_fact_and_writes_nothing(monkeypatch, capsys):
    """Without q: the export is replaced by the committed values, one changed."""
    q_facts = derive.load("q_facts")
    from uqs.generated import q_facts as committed
    from uqs.generated import q_producers

    # each fact from the generated module that carries it (DAG_PRODUCERS has its own, #3056)
    facts = {
        name: getattr(committed, name, getattr(q_producers, name, None)) for name in q_facts.FACTS
    }
    facts = {k: (list(v) if isinstance(v, tuple) else v) for k, v in facts.items()}
    facts["LOG_LEVELS"] = [*committed.LOG_LEVELS, "CHATTY"]
    monkeypatch.setattr(q_facts, "export", lambda: facts)
    path = next(iter(q_facts.MODULES))
    before = path.read_bytes()
    assert derive.main(["q-facts", "--check"]) == 1
    err = capsys.readouterr().err
    assert "generated/q_facts.py is stale" in err and '"CHATTY"' in err
    assert path.read_bytes() == before


def test_q_facts_without_q_refuses(monkeypatch):
    q_facts = derive.load("q_facts")
    import uqs.interpreter

    monkeypatch.setattr(uqs.interpreter, "q_interpreter", lambda env=None: None)
    with pytest.raises(SystemExit, match="no q interpreter"):
        q_facts.export()


# ------------------------------------------------------------- plant-schema


def test_plant_schema_refuses_force_with_check(capsys):
    assert derive.main(["plant-schema", "--check", "--force"]) == 2
    assert "--check writes nothing" in capsys.readouterr().err


def test_plant_schema_write_needs_no_q_when_current(monkeypatch, capsys):
    """The fingerprint says current, so q is never asked and nothing is written."""
    from uqs.model import plant_metadata_gen

    monkeypatch.setattr(plant_metadata_gen, "export", lambda *a, **k: pytest.fail("ran q"))
    assert derive.main(["plant-schema"]) == 0
    assert "plant_schema.json is unchanged" in capsys.readouterr().out


def test_plant_schema_check_reports_a_difference_and_writes_nothing(monkeypatch, capsys):
    from uqs.model import plant_metadata_gen
    from uqs.model.plant_metadata import PLANT_SCHEMA_FILE

    path = REPO / PLANT_SCHEMA_FILE
    committed = path.read_text()
    monkeypatch.setattr(
        plant_metadata_gen, "generate", lambda root: committed.replace('"tables"', '"tablez"')
    )
    assert derive.main(["plant-schema", "--check"]) == 1
    err = capsys.readouterr().err
    assert "plant_schema.json is stale" in err and "derive.py plant-schema" in err
    assert path.read_text() == committed


def test_plant_schema_reports_a_refusal_without_a_traceback(monkeypatch, capsys):
    from uqs.model import plant_metadata_gen
    from uqs.model.plant_metadata import SchemaMetadataError

    def no_q(root):
        raise SchemaMetadataError("no q interpreter - set $QCMD, or put q on PATH")

    monkeypatch.setattr(plant_metadata_gen, "generate", no_q)
    assert derive.main(["plant-schema", "--check"]) == 1
    assert "plant-schema: no q interpreter" in capsys.readouterr().err


# -------------------------------------------------------- compression-config


def test_compression_config_check_reports_a_stale_file_and_writes_nothing(monkeypatch, capsys):
    """Without q: the render is replaced by the committed text with a row changed."""
    config = derive.load("compression_config")
    committed = config.OUT.read_text()
    changed = committed.replace("default,7,default,2,16,6", "default,8,default,2,16,6")
    assert changed != committed
    monkeypatch.setattr(config, "render", lambda: changed)
    assert derive.main(["compression-config", "--check"]) == 1
    err = capsys.readouterr().err
    assert "compressionconfig.csv is stale" in err and "derive.py compression-config" in err
    assert config.OUT.read_text() == committed


def test_compression_config_without_q_refuses(monkeypatch):
    config = derive.load("compression_config")
    import uqs.interpreter

    monkeypatch.setattr(uqs.interpreter, "q_interpreter", lambda env=None: None)
    with pytest.raises(SystemExit, match="no q interpreter"):
        config.render()


def test_the_committed_compression_config_passes_torqs_own_checkcsv():
    """The point of the file: the vendored `.cmp` accepts it. Its loader and
    checkcsv (lib/torq/code/common/compress.q, read only) run over the committed
    CSV, so a policy row that function would reject cannot be committed."""
    config = derive.load("compression_config")
    text = config.OUT.read_text()
    assert config.torq_check(text) == len(text.splitlines()) - 1


@pytest.mark.parametrize(
    "row, message",
    [
        ("t,7,default,4,16,6", "incorrect compression algo"),
        ("t,7,default,5,16,6", "incorrect compression algo"),
        ("t,7,default,2,21,6", "incorrect compression blocksize"),
        ("t,7,default,2,16,10", "incorrect compression level"),
    ],
)
def test_torqs_checkcsv_refuses_what_the_policy_must_never_render(row, message):
    """The control for the test above: the same harness fails when it should, so
    its passing is not the harness accepting anything."""
    config = derive.load("compression_config")
    with pytest.raises(SystemExit, match=message):
        config.torq_check(config.OUT.read_text() + row + "\n")


# --------------------------------------------------------------- sort-config


def test_sort_config_is_current_and_its_check_writes_nothing():
    path = REPO / "scripts" / "torqconfig" / "sort.csv"
    before = path.stat().st_mtime_ns
    result = _run("sort-config", "--check")
    assert result.returncode == 0, result.stderr
    assert path.stat().st_mtime_ns == before


def test_sort_config_holds_torqs_defaults_and_every_declared_rule_in_order():
    config = derive.load("sort_config")
    derive._uqs()
    from uqs.model import plant_metadata

    rows = [line.split(",") for line in config.render().splitlines()]
    assert rows[0] == ["tabname", "att", "column", "sort"]
    torq = [
        row.split(",")
        for row in config.TORQ.read_text().splitlines()[1:]
        if row.startswith("default,")
    ]
    assert [r for r in rows if r[0] == "default"] == torq
    want = [
        [name, att, col, "1"]
        for name, t in plant_metadata.load().own().items()
        for col, att in t.sorting
    ]
    assert [r for r in rows[1:] if r[0] != "default"] == want
    assert ["market_data", "p", "sym", "1"] in want


def test_sort_config_gains_a_row_for_a_new_declaration(monkeypatch):
    derive._uqs()
    from uqs.model import plant_metadata

    config = derive.load("sort_config")
    meta = plant_metadata.load()
    table = next(t for t in meta.own().values() if t.sorting)
    new = dataclasses.replace(table, name="brand_new", sorting=(("sym", "p"), ("time", "")))
    monkeypatch.setattr(
        plant_metadata,
        "load",
        lambda *a, **k: dataclasses.replace(meta, tables={**meta.tables, "brand_new": new}),
    )
    assert "brand_new,p,sym,1\nbrand_new,,time,1\n" in config.render()


def test_sort_config_check_fails_when_the_file_is_stale(tmp_path, monkeypatch, capsys):
    config = derive.load("sort_config")
    stale = tmp_path / "sort.csv"
    stale.write_text(config.OUT.read_text().replace("crypto_book,,venue,1\n", ""))
    monkeypatch.setattr(config, "OUT", stale)
    before = stale.read_text()
    assert derive.main(["sort-config", "--check"]) == 1
    err = capsys.readouterr().err
    assert "sort.csv is stale" in err and "derive.py sort-config" in err
    assert stale.read_text() == before


def test_attach_and_sort_config_read_a_declaration_through_one_function():
    derive._uqs()
    from uqs.attach import sort_file

    assert sort_file.declared_keys([("sym", "p"), ("time", "")]) == [
        ("p", "sym", True),
        ("", "time", True),
    ]


# -------------------------------------------------------- housekeeping-config


def test_housekeeping_config_is_current_and_its_check_writes_nothing():
    out = REPO / "scripts" / "torqconfig"
    files = [out / "housekeeping.csv", out / "housekeeping_schedule.csv"]
    before = [f.stat().st_mtime_ns for f in files]
    result = _run("housekeeping-config", "--check")
    assert result.returncode == 0, result.stderr
    assert [f.stat().st_mtime_ns for f in files] == before


def test_housekeeping_config_is_what_bootstrap_writes(tmp_path):
    """The committed rendering and housekeeping1's generated copy are one text."""
    from uqs.paths import UqsPaths
    from uqs.stack import housekeeping

    paths = UqsPaths(
        repo_root=tmp_path, torqhome=tmp_path, torqapphome=tmp_path, torqdata=tmp_path / "data",
        scripts_dir=tmp_path, orchestrator_dir=tmp_path, runtime="uqf",
    )  # fmt: skip
    housekeeping.write_housekeeping_config(paths)
    out = REPO / "scripts" / "torqconfig"
    assert housekeeping.config_path(paths).read_text() == (out / "housekeeping.csv").read_text()
    assert (
        housekeeping.schedule_path(paths).read_text()
        == (out / "housekeeping_schedule.csv").read_text()
    )


def test_housekeeping_config_check_fails_when_a_rule_changes(monkeypatch, capsys):
    from uqs.stack import housekeeping

    monkeypatch.setattr(housekeeping, "TPLOG_REPLAY_RETENTION_DAYS", 8)
    assert derive.main(["housekeeping-config", "--check"]) == 1
    err = capsys.readouterr().err
    assert "housekeeping.csv is stale" in err and "derive.py housekeeping-config" in err


# -------------------------------------------------------- environment-tables


def test_environment_tables_are_current_and_their_check_writes_nothing():
    page = derive.REPO / "docs" / "reference" / "environment.md"
    before = page.read_bytes()
    result = _run("environment-tables", "--check")
    assert result.returncode == 0, result.stderr
    assert page.read_bytes() == before


def test_environment_tables_declare_what_the_gate_documents():
    """One list: the variables the gate treats as documented are the rows the
    page renders, and every one is in the page."""
    gate = derive.load("environment_tables")._gate()
    exact, prefixes = gate.documented(derive.REPO)
    page = (derive.REPO / gate.DOC).read_text()
    for name in sorted(exact | {p + "<" for p in prefixes}):
        assert f"| `{name}" in page, name


def test_environment_tables_check_fails_on_a_hand_edit_and_on_an_unrendered_row(
    monkeypatch, tmp_path, capsys
):
    import shutil

    tables = derive.load("environment_tables")
    root = tmp_path
    for rel in ("docs/reference/environment.md", "docs/reference/environment/read.csv"):
        (root / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(derive.REPO / rel, root / rel)
    shutil.copy(
        derive.REPO / "docs/reference/environment/produced.csv",
        root / "docs/reference/environment/produced.csv",
    )
    monkeypatch.setattr(tables, "REPO", root)
    monkeypatch.setattr(derive, "REPO", root)
    assert derive.main(["environment-tables", "--check"]) == 0

    page = root / "docs/reference/environment.md"
    good = page.read_text()
    page.write_text(good.replace("| `UQF_MODE` |", "| `UQF_MODE_X` |", 1))
    assert derive.main(["environment-tables", "--check"]) == 1
    assert "derive.py environment-tables" in capsys.readouterr().err

    page.write_text(good)
    csv_file = root / "docs/reference/environment/read.csv"
    csv_file.write_text(csv_file.read_text() + "UQF_NEW,somewhere,no,nothing\n")
    assert derive.main(["environment-tables", "--check"]) == 1


def test_environment_tables_survive_the_formatter_untouched():
    """The block is fenced from panache, which would realign a padded table on
    every change; if panache is installed, it must leave the page as it is."""
    import shutil
    import subprocess

    panache = shutil.which("panache")
    if panache is None:
        pytest.skip("panache is not installed")
    page = derive.REPO / "docs" / "reference" / "environment.md"
    result = subprocess.run(
        [panache, "format", "--check", str(page)], capture_output=True, text=True, check=False
    )
    assert result.returncode == 0, result.stdout + result.stderr


def test_q_facts_renders_an_empty_dict_fact_as_a_str_map():
    """T28: no list value to say tuple, so it is dict[str, str], not dict[str, tuple]."""
    q_facts = derive.load("q_facts")
    path = next(p for p, (_, names) in q_facts.MODULES.items() if "SOURCE_TRANSPORTS" in names)
    names = q_facts.MODULES[path][1]
    facts = {n: "" for n in names} | {"SOURCE_TRANSPORTS": {}}
    assert "SOURCE_TRANSPORTS: dict[str, str] = {}" in q_facts.render(facts, path)
