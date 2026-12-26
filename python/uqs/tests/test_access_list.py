"""Every process is started with an access list (stack/access_list.py): one without
takes any login and runs any q it is sent, over IPC and over HTTP."""

from __future__ import annotations

import base64
import http.client
from dataclasses import replace

import kola
import pytest

from uqs import paths as stack_paths
from uqs.model.pipelines import PIPELINES
from uqs.paths import UqsError, UqsPaths
from uqs.runtimes import RUNTIMES
from uqs.stack import access_list, attached_publisher, procs, start_lines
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
    """KDBSECURE: the site's TorQ code decides who connects. An override clearing `U`
    stands, and an application with no starter-pack list has none named."""
    monkeypatch.setenv(access_list.KDBSECURE_ENV, str(tmp_path))
    paths = overrides(rdb1="")
    rows = _rows(paths)
    assert rows["rdb1"]["U"] == ""
    assert rows["fxfeed1"]["U"] == access_list.ACCESS_LIST
    bare = [{"procname": "fxfeed1", "U": ""}]
    assert access_list.composed(replace(paths, torqapphome=tmp_path), bare) == bare
    site = attached_publisher.Auth(attached_publisher.SITE, str(tmp_path))
    listed = [rows["fxfeed1"]]
    assert attached_publisher.with_auth(listed, ["fxfeed1"], site)[0]["U"] == ""


@pytest.mark.parametrize(("text", "why"), [(None, "does not exist"), ("\n", "holds no login")])
def test_a_start_without_the_list_its_rows_name_is_refused(tmp_path, text, why):
    listed = tmp_path / access_list.STARTER_ACCESS_LIST
    listed.parent.mkdir(parents=True)
    if text is not None:
        listed.write_text(text)
    paths = replace(_paths("torq"), torqapphome=tmp_path)
    with pytest.raises(UqsError, match=why):
        access_list.refuse_missing(paths, [{"procname": "feed1", "U": access_list.ACCESS_LIST}])
    access_list.refuse_missing(paths, [{"procname": "feed1", "U": "/site/own.txt"}])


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
