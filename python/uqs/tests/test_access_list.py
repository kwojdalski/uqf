"""Every process is started with an access list (stack/access_list.py): one without
takes any login and runs any q it is sent, over IPC and over HTTP."""

from __future__ import annotations

import base64
import csv
import hashlib
import http.client
import shutil
from dataclasses import replace

import kola
import pytest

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
    access_check.refuse_unfit(_site(tmp_path), "all")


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


def test_a_start_that_would_lock_out_the_stacks_own_logins_is_refused(tmp_path):
    """The stale starter list went to every process of a site with its own passwords/, and
    no data flowed. Asked before anything stops: refuse_start, not bootstrap."""
    paths = _site(tmp_path)
    with pytest.raises(UqsError) as refused:
        access_check.refuse_unfit(paths, "discovery1 stp1 feed1")
    said = str(refused.value)
    assert "discovery1 connects as discovery (appconfig/passwords/discovery.txt) to stp1" in said
    assert "site-secret" not in said
    for way_out in ("Put each login in that file", "export KDBSECURE", "uqs config set PROC U="):
        assert way_out in said
    listed = paths.torqapphome / access_list.STARTER_ACCESS_LIST
    known = {r["proctype"] for r in procs.effective_process_rows(paths)}
    with listed.open("a") as f:
        f.writelines(f"{name}:{hashlib.md5(b'site-secret').hexdigest()}\n" for name in known)
    access_check.refuse_unfit(paths, "discovery1 stp1 feed1")


def test_a_start_asks_about_the_lists_before_it_stops_anything(tmp_path, monkeypatch):
    monkeypatch.setattr(start_policy.occupancy, "refuse_if_taken", lambda *_: None)
    monkeypatch.setattr(start_policy.qtree, "refuse_unloadable", lambda *_: None)
    with pytest.raises(UqsError, match="the stack's own connections would be refused"):
        start_policy.refuse_start(_site(tmp_path), ["restart", "stp1"], None)


@pytest.mark.parametrize("runtime", sorted(RUNTIMES))
def test_the_starter_packs_own_stack_starts(runtime):
    paths = _paths(runtime)
    access_check.refuse_unfit(paths, "all")
    access_check.refuse_unfit(paths, " ".join(_rows(paths)))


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
        access_check.refuse_unfit(paths, "fxfeed1")
    access_check.refuse_unfit(paths, "fxtradesfeed1")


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
        access_check.refuse_unfit(paths, "feed1")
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
