"""Every process is started with an access list (stack/access_list.py): one without
takes any login and runs any q it is sent, over IPC and over HTTP."""

from __future__ import annotations

import base64
import csv
import hashlib
import http.client
import shutil
from dataclasses import replace
from pathlib import Path

import kola
import pytest
from loguru import logger

from uqs import paths as stack_paths
from uqs.model.pipelines import PIPELINES
from uqs.paths import UqsError, UqsPaths
from uqs.runtimes import RUNTIMES
from uqs.stack import access_check, access_list, procs, start_lines, start_policy
from uqs.stack import overrides as override_files


@pytest.fixture(autouse=True)
def no_site(monkeypatch):
    monkeypatch.delenv(access_list.KDBSECURE_ENV, raising=False)


def _paths(runtime: str = "uqf", **changes) -> UqsPaths:
    return replace(stack_paths.paths_for_root(stack_paths.repo_root(), runtime), **changes)


def _rows(paths: UqsPaths) -> dict[str, dict[str, str]]:
    return {r["procname"]: r for r in procs.effective_process_rows(paths)}


@pytest.fixture
def overrides(tmp_path):
    """Paths whose host override file is a test's own, and a writer of it."""
    paths = _paths(orchestrator_dir=tmp_path)

    def write(**rows: str) -> UqsPaths:
        override_files.write_file(paths.overrides_path, {p: {"U": u} for p, u in rows.items()})
        return paths

    return write


@pytest.mark.parametrize("runtime", sorted(RUNTIMES))
def test_no_process_of_any_runtime_comes_up_without_an_access_list(runtime):
    rows = _rows(_paths(runtime))
    assert [name for name, row in rows.items() if not row["U"]] == []
    # the vendored rows that ship without one, and a feed where the runtime has them
    default = {"monitor1", "sortworker1", "killtick", "tpreplay1", "feed1"} & set(rows)
    assert {rows[name]["U"] for name in default} == {access_list.ACCESS_LIST}


def test_every_start_line_names_its_access_list():
    paths = _paths()
    lines = start_lines.plan(paths, " ".join(_rows(paths)))
    assert len(lines) > len(PIPELINES)
    assert [ln.procname for ln in lines if " -U /" not in ln.line] == []


def test_an_override_may_name_another_list_but_not_open_the_process(overrides):
    rows = _rows(overrides(fxfeed1="/site/feeds.txt", monitor1="", rdb1=""))
    assert rows["fxfeed1"]["U"] == "/site/feeds.txt"
    assert rows["monitor1"]["U"] == rows["rdb1"]["U"] == access_list.ACCESS_LIST


def test_config_set_refuses_to_clear_an_access_list(overrides):
    paths = overrides()
    with pytest.raises(UqsError, match=r"fxfeed1\.U cannot be empty: q would take any login"):
        procs.set_process_config(paths, "fxfeed1", "U", "")
    procs.set_process_config(paths, "fxfeed1", "U", "/site/feeds.txt")
    assert _rows(paths)["fxfeed1"]["U"] == "/site/feeds.txt"


def test_a_site_that_authenticates_its_own_way_keeps_its_rows(overrides, tmp_path, monkeypatch):
    """KDBSECURE: the site's TorQ code decides who connects, whatever file its application
    still holds: an empty `U` stays empty, and nothing is refused over it."""
    monkeypatch.setenv(access_list.KDBSECURE_ENV, str(tmp_path))
    paths = overrides(rdb1="")
    rows = _rows(paths)
    assert [rows[name]["U"] for name in ("rdb1", "fxfeed1", "monitor1")] == ["", "", ""]
    assert rows["metrics1"]["U"] == access_list.ACCESS_LIST, "a row that names one keeps it"
    procs.set_process_config(paths, "fxfeed1", "U", "")
    access_check.refuse_open(_site(tmp_path), "all")


def _site(tmp_path) -> UqsPaths:
    """A site's TorQ application: no row names a list, each proctype has a login of its
    own, and the starter pack's accesslist.txt lies where it shipped (hunt1225 rev-r35)."""
    paths = _paths("torq", orchestrator_dir=tmp_path / "none", torqapphome=tmp_path / "app")
    shutil.copytree(stack_paths.default_paths().torqapphome / "appconfig",
                    paths.torqapphome / "appconfig")  # fmt: skip
    vendored = paths.torqapphome / "appconfig" / "process.csv"
    with vendored.open(newline="", encoding="utf-8-sig") as f:
        rows = [{**row, "U": ""} for row in csv.DictReader(f)]
    with vendored.open("w", newline="") as f:
        writer = csv.DictWriter(f, rows[0])
        writer.writeheader()
        writer.writerows(rows)
    for row in rows:
        own = vendored.parent / "passwords" / f"{row['proctype']}.txt"
        own.write_text(f"{row['proctype']}:site-secret\n")
    return paths


@pytest.fixture
def said():
    """Every warning logged."""
    lines: list[str] = []
    sink = logger.add(lambda m: lines.append(str(m)), level="WARNING", format="{message}")
    yield lines
    logger.remove(sink)


def _listed(paths: UqsPaths) -> Path:
    return paths.torqapphome / access_list.STARTER_ACCESS_LIST


def test_a_start_whose_own_logins_are_not_on_the_list_is_warned_of(tmp_path, said, monkeypatch):
    """The stale starter list went to every process of a site with its own passwords/, and
    no data flowed. The files are a guess at what connects, so the start goes on."""
    monkeypatch.setattr(start_policy.occupancy, "refuse_if_taken", lambda *_: None)
    monkeypatch.setattr(start_policy.qtree, "refuse_unloadable", lambda *_: None)
    paths = _site(tmp_path)
    start_policy.refuse_start(paths, ["restart", "discovery1", "stp1", "feed1"], None)
    (line,) = said
    own = paths.torqapphome / "appconfig" / "passwords" / "discovery.txt"
    assert f"discovery1 as discovery to stp1, feed1 (read from {own})" in line
    assert "site-secret" not in line and "discovery:pass" not in line
    for part in ("data may not flow", "export KDBSECURE", "uqs config set PROC U="):
        assert part in line
    known = {r["proctype"] for r in procs.effective_process_rows(paths)}
    stored = hashlib.md5(b"site-secret").hexdigest().upper()  # q takes a hash in any case
    _listed(paths).write_bytes(b"caf\xe9:x\n" + "".join(f"{n}:{stored}\n" for n in known).encode())
    access_check.warn(paths, "discovery1 stp1 feed1")
    assert len(said) == 1, said
    _listed(paths).write_text("".join(f"{n}:site-secret \n" for n in known))
    access_check.warn(paths, "discovery1 stp1 feed1")
    assert len(said) == 2, "q takes a trailing blank as part of the password"


def test_a_login_only_torqs_own_file_gives_is_a_weaker_hint(tmp_path, said):
    paths = _site(tmp_path)
    (paths.torqapphome / "appconfig" / "passwords" / "discovery.txt").unlink()
    _listed(paths).write_text("admin:admin\n")
    access_check.warn(paths, "discovery1 feed1")
    assert "discovery.txt, which TorQ ships and the site may not use)" in said[0]


def test_a_login_from_the_sites_service_layer_is_read(tmp_path, said, monkeypatch):
    paths = _site(tmp_path)
    for own in (paths.torqapphome / "appconfig" / "passwords").glob("*.txt"):
        own.unlink()
    (tmp_path / "serv" / "passwords").mkdir(parents=True)
    (tmp_path / "serv" / "passwords" / "default.txt").write_text("svc:pw\n")
    monkeypatch.setenv("KDBSERVCONFIG", str(tmp_path / "serv"))
    _listed(paths).write_text("svc:pw\n")
    access_check.warn(paths, "all")
    assert said == []


@pytest.mark.parametrize("runtime", sorted(RUNTIMES))
def test_the_starter_packs_own_stack_starts_without_a_word(runtime, said):
    paths = _paths(runtime)
    for asked in ("all", " ".join(_rows(paths))):
        access_check.refuse_open(paths, asked)
        access_check.warn(paths, asked)
    assert [line for line in said if "does not hold" in line] == []


def test_a_kdbsecure_that_is_no_directory_is_refused(tmp_path, monkeypatch):
    """`KDBSECURE=0` opened every process whose `U` is empty."""
    monkeypatch.setenv(access_list.KDBSECURE_ENV, "0")
    with pytest.raises(UqsError, match="KDBSECURE='0' is not a directory"):
        access_check.refuse_open(_site(tmp_path), "all")


@pytest.mark.parametrize("flag", ["-u", "-U"])
def test_a_row_whose_extras_name_a_list_gets_no_second(tmp_path, flag):
    """KDB-X exits on two."""
    paths = _extras(tmp_path, f"-x 1 {flag} /site/own.txt")
    assert _rows(paths)["fxfeed1"]["U"] == ""
    (line,) = start_lines.plan(paths, "fxfeed1")
    assert line.line.count(" -U ") + line.line.count(" -u ") == 1
    assert _rows(_extras(tmp_path, "-user x"))["fxfeed1"]["U"] == access_list.ACCESS_LIST


@pytest.mark.parametrize("extras", ["-u 1", "-U", "-u -x 1"])
def test_a_flag_that_names_no_list_is_refused(tmp_path, extras):
    paths = _extras(tmp_path, extras)
    with pytest.raises(UqsError, match="fxfeed1 is given -u or -U with no file of logins"):
        access_check.refuse_open(paths, "fxfeed1")
    access_check.refuse_open(paths, "fxtradesfeed1")


def _extras(tmp_path, extras: str) -> UqsPaths:
    paths = _paths(orchestrator_dir=tmp_path)
    override_files.write_file(paths.overrides_path, {"fxfeed1": {"extras": extras}})
    return paths


@pytest.mark.parametrize(("text", "why"), [(None, "does not exist"), ("\n", "holds no login")])
def test_a_start_without_the_list_its_rows_name_is_refused(tmp_path, text, why):
    paths = _site(tmp_path)
    listed = paths.torqapphome / access_list.STARTER_ACCESS_LIST
    listed.unlink() if text is None else listed.write_text(text)
    with pytest.raises(UqsError, match=why) as refused:
        access_check.refuse_open(paths, "feed1")
    assert "KDBSECURE" in str(refused.value) and "uqs config set PROC U=" in str(refused.value)


# ------------------------------------------------------------- against a real q


def _http(port: int, login: str = "") -> int:
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
    auth = {"Authorization": "Basic " + base64.b64encode(login.encode()).decode()} if login else {}
    try:
        conn.request("GET", "/?1+1", headers={"Host": "evil.example", **auth})
        return conn.getresponse().status
    finally:
        conn.close()


def test_a_process_started_with_the_list_refuses_a_stranger_and_takes_the_fleet(start_q):
    """What a sort worker's own `-U` does, on the q the suite runs: no login, an ordinary
    gateway user and a foreign page's GET are refused; the logins that do connect -
    uqs's, discovery's, monitor1's, sort1's - are not."""
    listed = procs.get_process_config(_paths(), "sortworker1")["U"]

    def login(user: str, password: str) -> bool:
        conn = kola.Q("127.0.0.1", port, user=user, passwd=password)
        try:
            conn.connect()
        except Exception:  # noqa: BLE001 - kola's own refusal
            return False
        try:
            return conn.sync("1+1") == 2
        finally:
            conn.disconnect()

    with start_q("-U", listed) as port:
        fleet = (("admin", "admin"), ("discovery", "pass"), ("monitor", "pass"), ("sort", "pass"))
        assert [user for user, password in fleet if not login(user, password)] == []
        strangers = (("", ""), ("analyst", "analyst"), ("nobody", "wrong"))
        assert [user for user, password in strangers if login(user, password)] == []
        assert (_http(port), _http(port, "admin:admin")) == (401, 200)
