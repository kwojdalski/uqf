"""`uqs target config push` (#2786): the queue the browser's checks make, the
bounds copied from it, urllib's reading of an answer, and --json's refusal.

The push itself, against the frontend's real app, is tested where fastapi is
installed: python/uqf_frontend/tests/test_config_push_cli.py.
"""

from __future__ import annotations

import http.server
import json
import re
import socket
import threading
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqf_frontend import remote_helper
from uqs.cli import app
from uqs.cli.target import target_config_push
from uqs.deploy import portal_files, portal_http, portal_push
from uqs.paths import UqsError

SERVICES_TS = Path(__file__).resolve().parents[3] / "web" / "src" / "api" / "services.ts"
CLIENT_TS = SERVICES_TS.parent / "client.ts"


@pytest.fixture
def logged():
    from loguru import logger

    lines: list[str] = []
    sink = logger.add(lambda m: lines.append(str(m)), level="WARNING", format="{message}")
    yield lines
    logger.remove(sink)


def test_json_without_yes_is_refused_and_sends_nothing(tmp_path, monkeypatch):
    sent: list[str] = []
    monkeypatch.setattr(target_config_push, "SEND", lambda method, url, *a: sent.append(url))
    monkeypatch.setenv(portal_push.TOKEN_ENV, "t")
    (tmp_path / "a.csv").write_bytes(b"a\n")
    argv = ["target", "config", "push", "box", str(tmp_path / "a.csv"), "--json"]
    monkeypatch.setattr("sys.argv", ["uqs", *argv])  # json_requested reads it
    result = CliRunner().invoke(app, argv, input="y\n")
    assert result.exit_code == 1
    doc = json.loads(result.stdout)
    assert doc["ok"] is False and "--yes" in doc["error"]
    assert sent == []


@pytest.mark.parametrize("code", [0, 3, 4, 5])
def test_the_documents_ok_tracks_its_exit_code(capsys, code):
    """#3088 item 34: the push's document had no `ok`, the verdict every other one carries."""
    target_config_push._report({"push_id": "p"}, [], code, as_json=True)
    doc = json.loads(capsys.readouterr().out)
    assert (doc["ok"], doc["exit_code"]) == (code == 0, code)


def test_a_dry_run_ends_with_the_code_the_real_run_would(tmp_path, monkeypatch):
    """A dry run said ok, exit 0, though a file it found invalid makes the real run
    exit 3 (#3396 CLIB3-3)."""
    targets = json.dumps({"targets": [{"target": "box", "dest": "/opt/u"}]}).encode()
    monkeypatch.setattr(target_config_push, "SEND",
                        lambda *a: portal_push.Reply(200, targets))  # fmt: skip
    (tmp_path / "a.csv").write_bytes(b"a\n")
    f = str(tmp_path / "a.csv")
    argv = ["target", "config", "push", "box", f, f, "--dry-run", "--json"]
    monkeypatch.setattr("sys.argv", ["uqs", *argv])
    result = CliRunner().invoke(app, argv)
    doc = json.loads(result.stdout)
    assert (result.exit_code, doc["ok"], doc["exit_code"]) == (3, False, 3)
    assert [f["outcome"] for f in doc["files"]] == ["queued", "invalid"]
    argv = ["target", "config", "push", "box", f, "--dry-run", "--json"]
    monkeypatch.setattr("sys.argv", ["uqs", *argv])
    result = CliRunner().invoke(app, argv)
    assert (result.exit_code, json.loads(result.stdout)["ok"]) == (0, True)


def test_a_dry_run_sends_no_token(tmp_path, monkeypatch):
    """The preview, which an MCP client runs unasked, sent the write token to whatever
    --api named."""
    sent: list[tuple[str, dict[str, str]]] = []

    def send(method, url, headers, *_a):
        sent.append((method, headers))
        return portal_push.Reply(200, b'{"targets": [{"target": "box", "dest": "/opt/u"}]}')

    monkeypatch.setattr(target_config_push, "SEND", send)
    monkeypatch.setenv(portal_push.TOKEN_ENV, "faketoken")
    (tmp_path / "a.csv").write_bytes(b"a\n")
    argv = ["target", "config", "push", "box", str(tmp_path / "a.csv"), "--dry-run"]
    assert CliRunner().invoke(app, argv).exit_code == 0
    assert [method for method, _ in sent] == ["GET"]
    assert "faketoken" not in str(sent)


def test_without_the_token_nothing_is_sent(tmp_path, monkeypatch, logged):
    sent: list[str] = []
    monkeypatch.setattr(target_config_push, "SEND", lambda method, url, *a: sent.append(url))
    monkeypatch.delenv(portal_push.TOKEN_ENV, raising=False)
    (tmp_path / "a.csv").write_bytes(b"a\n")
    argv = ["target", "config", "push", "box", str(tmp_path / "a.csv"), "--yes"]
    result = CliRunner().invoke(app, argv)
    assert result.exit_code == 1
    assert any(f"set {portal_push.TOKEN_ENV}" in line for line in logged)
    assert sent == []


# ------------------------------------------------------------ the queue, as the browser checks it


def test_a_queue_past_the_browsers_bounds_is_refused_whole(tmp_path):
    files = []
    for n in range(portal_push.MAX_FILES + 1):
        (tmp_path / f"f{n}").write_bytes(b"")
        files.append((tmp_path / f"f{n}", f"f{n}", ""))
    with pytest.raises(UqsError, match="at most 500 files; this would make 501"):
        portal_push.queue(files, "shared/config")


def test_a_path_queued_twice_is_invalid_the_second_time(tmp_path):
    (tmp_path / "a").mkdir()
    (tmp_path / "a" / "x").write_bytes(b"1")
    (tmp_path / "x").write_bytes(b"2")
    picked = portal_files.expand([tmp_path / "x", tmp_path / "a" / "x"])
    items = portal_push.queue(picked, "shared/config")
    assert [(i.outcome, i.message) for i in items] == [
        ("queued", ""),
        ("invalid", "already queued"),
    ]


def test_links_in_a_folder_are_sent_with_their_target_shown_or_refused_by_name(tmp_path):
    """Links to folders were left out in silence, one to a file elsewhere was sent as if it were
    the folder's own, and a folder named by a link was pushed under another name."""
    folder, outside = tmp_path / "v12", tmp_path / "shared"
    (folder / "sub").mkdir(parents=True)
    outside.mkdir()
    (folder / "sub" / "a.csv").write_bytes(b"x")
    (outside / "limits.csv").write_bytes(b"yy")
    for link, to in {
        "alias.csv": "sub/a.csv", "limits.csv": "../shared/limits.csv", "again": "sub",
        "gone.csv": "nowhere.csv", "common": outside, "loop": ".", "self": "self",
    }.items():  # fmt: skip
        (folder / link).symlink_to(to)
    (folder / "sub" / "up").symlink_to(folder)
    (tmp_path / "live").symlink_to(folder)
    items = portal_push.queue(portal_files.expand([tmp_path / "live"]), "shared/config")
    said = {i.path.removeprefix("shared/config/live/"): i for i in items}
    assert {k: (i.link, i.size) for k, i in said.items() if i.outcome == "queued"} == {
        "alias.csv": ("sub/a.csv", 1), "limits.csv": ("../shared/limits.csv", 2),
        "again/a.csv": ("", 1), "sub/a.csv": ("", 1),
    }  # fmt: skip
    refused = {k: i.message for k, i in said.items() if i.outcome == "invalid"}
    assert sorted(refused) == ["again/up", "common", "gone.csv", "loop", "self", "sub/up"]
    assert "outside this one" in refused["common"] and "does not exist" in refused["gone.csv"]
    assert "a folder it is in" in refused["loop"] and "a folder it is in" in refused["sub/up"]


def test_a_folder_that_cannot_be_read_is_named_not_a_traceback(tmp_path):
    (tmp_path / "v12" / "private").mkdir(parents=True)
    (tmp_path / "v12" / "a.csv").write_bytes(b"x")
    (tmp_path / "v12" / "private").chmod(0)
    try:
        items = portal_push.queue(portal_files.expand([tmp_path / "v12"]), "shared/config")
    finally:
        (tmp_path / "v12" / "private").chmod(0o755)
    assert [(i.outcome, i.relative) for i in items] == [
        ("queued", "v12/a.csv"), ("invalid", "v12/private"),
    ]  # fmt: skip
    assert "cannot be read: Permission denied" in items[1].message


def test_a_link_is_inside_the_folder_however_its_case_is_spelled(tmp_path):
    folder = tmp_path / "Configs"
    (folder / "sub").mkdir(parents=True)
    (folder / "sub" / "a.csv").write_bytes(b"x")
    if not (tmp_path / "CONFIGS").exists():
        pytest.skip("a file system that tells cases apart")
    (folder / "again").symlink_to(tmp_path / "CONFIGS" / "SUB")
    items = portal_push.queue(portal_files.expand([folder]), "shared/config")
    assert [(i.outcome, i.relative) for i in items] == [
        ("queued", "Configs/again/a.csv"), ("queued", "Configs/sub/a.csv"),
    ]  # fmt: skip


def test_into_may_not_leave_shared_config(tmp_path):
    (tmp_path / "x").write_bytes(b"1")
    picked = portal_files.expand([tmp_path / "x"])
    (item,) = portal_push.queue(picked, portal_push.config_dir("../../etc"))
    assert item.outcome == "invalid" and "'..'" in item.message


def _ts_const(path: Path, name: str) -> str:
    match = re.search(rf"export const {name} = (.+?);", path.read_text())
    assert match, f"{name} is not in {path}"
    return match.group(1)


def test_the_bounds_are_the_browsers():
    """The browser's own queue bounds and timeouts, copied: held equal here."""

    def number(path: Path, name: str) -> int:
        expr = _ts_const(path, name)
        assert re.fullmatch(r"[\d\s*]+", expr), expr
        return eval(expr)  # noqa: S307 - digits and * only

    assert number(SERVICES_TS, "UPLOAD_MAX_FILES") == portal_push.MAX_FILES
    assert portal_push.MAX_FILES == remote_helper.MAX_PUSH_FILES
    assert number(SERVICES_TS, "UPLOAD_MAX_TOTAL_BYTES") == portal_push.MAX_TOTAL_BYTES
    assert number(SERVICES_TS, "UPLOAD_TIMEOUT_MS") == portal_push.UPLOAD_TIMEOUT * 1000
    assert number(CLIENT_TS, "DEFAULT_REQUEST_TIMEOUT_MS") == portal_push.REQUEST_TIMEOUT * 1000


# ------------------------------------------------------------ urllib, against a real socket


class _Answer(http.server.BaseHTTPRequestHandler):
    def do_PUT(self):  # noqa: N802 - http.server's name
        self.rfile.read(int(self.headers["Content-Length"]))
        body = json.dumps({"error": "AlreadyExists", "detail": "exists", "transient": False})
        self.send_response(409)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body.encode())

    def log_message(self, format, *args):  # noqa: A002 - the stdlib's name
        pass


def test_urllib_reads_an_error_answer_and_a_refused_connection_is_lost():
    server = http.server.HTTPServer(("127.0.0.1", 0), _Answer)
    thread = threading.Thread(target=server.handle_request, daemon=True)
    thread.start()
    url = f"http://127.0.0.1:{server.server_port}/x"
    reply = portal_http.urllib_send("PUT", url, {}, b"bytes", 5.0)
    thread.join(5)
    server.server_close()
    assert reply.status == 409 and reply.payload["detail"] == "exists"
    with pytest.raises(portal_http.Lost):
        portal_http.urllib_send("PUT", url, {}, b"bytes", 5.0)


def test_an_error_answer_cut_mid_body_is_lost():
    """It raised IncompleteRead out of the push, and cancelled every later file."""
    api = socket.create_server(("127.0.0.1", 0))

    def answer():
        conn, _ = api.accept()
        with conn:
            asked = b""
            while not asked.endswith(b"\r\n\r\nb"):
                asked += conn.recv(65536)
            conn.sendall(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 500\r\n\r\npartial")

    threading.Thread(target=answer, daemon=True).start()
    with api, pytest.raises(portal_http.Lost, match="IncompleteRead"):
        portal_http.urllib_send("PUT", f"http://127.0.0.1:{api.getsockname()[1]}/x", {}, b"b", 5.0)


def test_a_redirect_to_another_origin_is_not_followed_and_gets_no_token():
    """The write token goes only to the --api given: a redirect (an auth
    proxy, a moved service) is reported, never followed (J03)."""
    seen: list[str | None] = []

    class Target(http.server.BaseHTTPRequestHandler):
        def do_GET(self):  # noqa: N802 - http.server's name
            seen.append(self.headers.get("Authorization"))
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"{}")

        def log_message(self, format, *args):  # noqa: A002 - the stdlib's name
            pass

    other = http.server.HTTPServer(("127.0.0.1", 0), Target)

    class Redirect(Target):
        def do_GET(self):  # noqa: N802 - http.server's name
            self.send_response(302)
            self.send_header("Location", f"http://127.0.0.1:{other.server_port}/login")
            self.end_headers()

    api = http.server.HTTPServer(("127.0.0.1", 0), Redirect)
    for server in (api, other):
        threading.Thread(target=server.handle_request, daemon=True).start()
    headers = {"Authorization": "Bearer faketoken"}
    reply = portal_http.urllib_send(
        "GET", f"http://127.0.0.1:{api.server_port}/services", headers, None, 5.0
    )
    api.server_close()
    other.server_close()
    assert reply.status == 302 and "not followed" in reply.payload["detail"]
    assert f":{other.server_port}/login" in reply.payload["detail"]
    assert seen == [], "the other origin must not be reached at all"


@pytest.mark.parametrize(
    ("status", "error", "outcome"),
    [
        (500, "InternalError", "unknown"),
        (504, "UploadOutcomeUncertain", "unknown"),
        (502, "UploadIncomplete", "failed"),
        (409, "UploadExists", "refused"),
    ],
)
def test_an_unforeseen_500_leaves_the_upload_unknown(tmp_path, status, error, outcome):
    # A 500 is a failure the API did not foresee: it may have come after the
    # write, and the server's audit records it `unknown` (#3186).
    local = tmp_path / "a.csv"
    local.write_bytes(b"x\n")
    body = json.dumps({"error": error, "detail": "d", "transient": False}).encode()
    portal = portal_push.Portal(
        "http://api", "t", None, send=lambda *_: portal_http.Reply(status, body)
    )
    item = portal_push.Item(local, "a.csv", 2, path="shared/config/a.csv")
    portal.upload("box", item, False, "20261205T120000000Z-0123abcd")
    assert (item.outcome, item.http_status, item.error) == (outcome, status, error)


def _pushing(tmp_path, put):
    """A portal whose open and close answer, recording each request, and whose
    PUT is `put`: with two queued files."""
    calls: list[str] = []

    def send(method, url, headers, body, timeout):
        calls.append(f"{method} {url.split('?')[0]}")
        if method == "PUT":
            return put()
        if url.endswith("/pushes"):
            return portal_http.Reply(200, json.dumps({"push_id": "p1", "dest": "/d"}).encode())
        return portal_http.Reply(200, b"{}")

    local = tmp_path / "a.csv"
    local.write_bytes(b"x\n")
    items = [portal_push.Item(local, n, 2, path=f"shared/config/{n}") for n in ("a.csv", "b.csv")]
    return portal_push.Portal("http://api", "t", None, send=send), items, calls


def test_a_push_is_closed_when_an_upload_raises_something_unforeseen(tmp_path):
    """#3392 (DEPLOY3-7): only a KeyboardInterrupt in flight was caught, so a
    dropped connection escaped run() and the opened push was never closed."""
    import http.client

    def put():
        raise http.client.IncompleteRead(b"", 10)

    portal, items, calls = _pushing(tmp_path, put)
    with pytest.raises(http.client.IncompleteRead):
        portal_push.run(portal, "box", "shared/config", items, False)
    assert calls[-1].endswith("/pushes/p1/close")
    assert [i.outcome for i in items] == ["unknown", "cancelled"]


def test_a_ctrl_c_between_files_cancels_the_rest_and_closes_the_push(tmp_path):
    def done(item):
        raise KeyboardInterrupt

    ok = portal_http.Reply(200, json.dumps({"sha256": "x"}).encode())
    portal, items, calls = _pushing(tmp_path, lambda: ok)
    result = portal_push.run(portal, "box", "shared/config", items, False, done=done)
    assert result.interrupted and calls[-1].endswith("/pushes/p1/close")
    assert [i.outcome for i in items] == ["succeeded", "cancelled"]
