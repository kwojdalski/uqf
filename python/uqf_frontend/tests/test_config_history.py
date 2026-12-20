"""Config pushes through the API: one push id, server-side history, diff and
restore (#2002).

ssh is the byte-clean loopback test_remote_upload.py uses: the remote
command runs with a local shell, so the real quoting, bootstrap and helper
act on a temporary deployment. The audit is read back from the activity
database and from every export format at every level, and searched for the
files' bytes.
"""

from __future__ import annotations

import base64
import hashlib
import secrets
import sqlite3
import subprocess
import sys
import typing
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from uqf_frontend import remote_helper
from uqf_frontend.app import create_app
from uqf_frontend.config import Settings
from uqf_frontend.gateway import FakeGateway
from uqs import activity_log

TOKEN = secrets.token_hex(32)
RELEASE = "20261101T090000000Z-abc1234"
#: What the deployed file held, what the push writes: neither may reach the
#: activity store or an export.
OLD_SECRET = b"password=OLD-SECRET-41c2\n"
NEW_SECRET = b"password=NEW-SECRET-9e7d\n"


class Loopback:
    """sshd, locally, carrying stdin the way ssh does; `after` may change
    what the caller is told once the command has run."""

    def __init__(self, after=None):
        self.calls: list[list[str]] = []
        self.after = after

    def __call__(self, argv, **kwargs):
        self.calls.append(list(argv))
        assert argv[0] == "ssh"
        done = subprocess.run(
            ["/bin/sh", "-c", argv[-1]], input=kwargs["input"], capture_output=True,
            text=kwargs.get("text", False), timeout=kwargs["timeout"], check=False,
        )  # fmt: skip
        return self.after(argv, done) if self.after else done


@pytest.fixture
def served(tmp_path, monkeypatch) -> Path:
    dest = tmp_path / "srv" / "uqf"
    rel = dest / "releases" / RELEASE
    (rel / ".venv" / "bin").mkdir(parents=True)
    (rel / ".venv" / "bin" / "python").symlink_to(sys.executable)
    (dest / "current").symlink_to(f"releases/{RELEASE}")
    (dest / "shared" / "config").mkdir(parents=True)
    (dest / "shared" / "config" / "app.env").write_bytes(OLD_SECRET)
    registry = tmp_path / "deploy_targets.toml"
    registry.write_text(f'[targets.box]\nssh = "ops@box"\ndest = "{dest}"\n')
    monkeypatch.setenv("UQS_DEPLOY_TARGETS", str(registry))
    monkeypatch.setenv("UQS_DEPLOY_HISTORY", str(tmp_path / "deploy_history.json"))
    return dest


def _client(runner, tmp_path: Path, writes: bool = True, **settings) -> TestClient:
    config = (
        Settings(enable_writes=True, write_token=TOKEN,
                 activity_db=tmp_path / "activity.sqlite3", **settings)
        if writes else Settings(activity_db=tmp_path / "activity.sqlite3")
    )  # fmt: skip
    return TestClient(
        create_app(gateway=FakeGateway(), settings=config, remote_runner=runner),
        base_url="http://localhost",
        headers={"Authorization": f"Bearer {TOKEN}", "x-uqf-user": "kw"},
    )


def _use(c: TestClient, runner) -> None:
    """Swap the ssh the app runs, mid-test."""
    typing.cast(typing.Any, c.app).state.remote_runner = runner


def _open(c: TestClient, files: int = 2, total: int = 50) -> str:
    body = {"config_dir": "shared/config", "file_count": files, "total_bytes": total,
            "confirmed": True}  # fmt: skip
    resp = c.post("/services/box/config/pushes", json=body)
    assert resp.status_code == 200, resp.text
    return resp.json()["push_id"]


def test_the_old_destination_key_is_refused_naming_config_dir(served, tmp_path):
    """`destination` sat beside `dest`, the deployment root it is under
    (#2107): a body that still sends it is told the new name, not a bare 422."""
    c = _client(Loopback(), tmp_path)
    body = {"destination": "shared/config", "file_count": 1, "total_bytes": 1}
    resp = c.post("/services/box/config/pushes", json=body)
    assert resp.status_code == 422
    assert "`destination` is now `config_dir`" in resp.text


def _upload(c: TestClient, push: str, path: str, data: bytes, overwrite: bool = False):
    params = {"path": path, "push_id": push, "overwrite": str(overwrite).lower()}
    return c.put("/services/box/files", params=params, content=data)


def _rows(c: TestClient, **filters) -> list[dict]:
    return c.get("/activity", params={"source": "server", **filters}).json()["events"]


def _by_action(c: TestClient) -> dict[str, list[dict]]:
    out: dict[str, list[dict]] = {}
    for row in _rows(c):
        out.setdefault(row["action"], []).append(row)
    return out


# ------------------------------------------------------------ one push, one id


def test_a_push_has_one_id_on_every_row_and_a_summary(served, tmp_path):
    c = _client(Loopback(), tmp_path)
    push = _open(c)
    replaced = _upload(c, push, "shared/config/app.env", NEW_SECRET, overwrite=True)
    created = _upload(c, push, "shared/config/sub/new.csv", b"a,b\n")
    assert replaced.status_code == created.status_code == 200
    assert replaced.json()["previous_sha256"] == hashlib.sha256(OLD_SECRET).hexdigest()
    assert created.json()["previous_sha256"] is None
    closed = c.post(f"/services/box/config/pushes/{push}/close", json={"reported": []})
    assert closed.status_code == 200, closed.text
    assert closed.json()["summary"]["states"] == {"published": 2, "pending": 0, "failed": 0}

    rows = _by_action(c)
    (opened,) = rows["config.push.open"]
    assert opened["detail"]["push_id"] == push and opened["outcome"] == "succeeded"
    uploads = {r["detail"]["path"]: r for r in rows["files.upload"]}
    assert {r["detail"]["push_id"] for r in uploads.values()} == {push}
    assert uploads["shared/config/app.env"]["detail"]["previous_sha256"] == (
        hashlib.sha256(OLD_SECRET).hexdigest()
    )
    assert uploads["shared/config/sub/new.csv"]["detail"]["previous_sha256"] is None
    (summary,) = rows["config.push"]
    assert summary["target"] == "box" and summary["outcome"] == "succeeded"
    assert summary["detail"] == {
        "push_id": push, "config_dir": "shared/config", "file_count": 2,
        "total_bytes": len(NEW_SECRET) + 4,
        # the x-uqf-user header is a claim, and the row says so (#2045)
        "identity_source": "claimed",
    }  # fmt: skip
    assert summary["items"] == [
        {"subject": "shared/config/app.env", "outcome": "succeeded"},
        {"subject": "shared/config/sub/new.csv", "outcome": "succeeded"},
    ]


def test_an_upload_must_name_its_push(served, tmp_path):
    runner = Loopback()
    c = _client(runner, tmp_path)
    missing = c.put("/services/box/files", params={"path": "shared/config/x"},
                    content=b"x")  # fmt: skip
    assert missing.status_code == 422
    malformed = _upload(c, "not-a-push", "shared/config/x", b"x")
    assert malformed.status_code == 422
    unknown = _upload(c, "20261104T000000000Z-00000000", "shared/config/x", b"x")
    assert unknown.status_code == 404 and "no push" in unknown.json()["detail"]
    assert not (served / "shared/config/x").exists()
    assert len(runner.calls) == 1  # the two malformed requests never reached ssh


def test_history_list_show_and_diff(served, tmp_path):
    c = _client(Loopback(), tmp_path)
    push = _open(c)
    _upload(c, push, "shared/config/app.env", NEW_SECRET, overwrite=True)
    c.post(f"/services/box/config/pushes/{push}/close", json={"reported": []})
    listed = c.get("/services/box/config/pushes").json()
    assert [p["push_id"] for p in listed["pushes"]] == [push]
    assert listed["pushes"][0]["user"] == "claimed:kw" and listed["pushes"][0]["via"] == "frontend"
    shown = c.get(f"/services/box/config/pushes/{push}").json()
    (entry,) = shown["push"]["files"]
    assert entry["action"] == "replace" and entry["now"] == "after"
    assert entry["previous_sha256"] == hashlib.sha256(OLD_SECRET).hexdigest()
    diff = c.get(f"/services/box/config/pushes/{push}/diff",
                 params={"path": "shared/config/app.env"}).json()  # fmt: skip
    (one,) = diff["files"]
    assert one["kind"] == "text"
    assert f"-{OLD_SECRET.decode()}+{NEW_SECRET.decode()}" in one["diff"]
    assert diff["diff_cap"] == remote_helper.DIFF_CAP


# ------------------------------------------------------------ failures


def test_a_partial_failure_is_consistent_in_history_and_audit(served, tmp_path):
    """The second file exists and replacing it was not asked: refused, the
    others land; the summary says each, and failed overall."""
    (served / "shared/config/b").write_bytes(b"there")
    c = _client(Loopback(), tmp_path)
    push = _open(c, files=3)
    assert _upload(c, push, "shared/config/a", b"1").status_code == 200
    assert _upload(c, push, "shared/config/b", b"2").status_code == 409
    assert _upload(c, push, "shared/config/c", b"3").status_code == 200
    closed = c.post(f"/services/box/config/pushes/{push}/close", json={"reported": []}).json()
    assert [(f["path"], f["state"]) for f in closed["push"]["files"]] == [
        ("shared/config/a", "published"), ("shared/config/b", "failed"),
        ("shared/config/c", "published"),
    ]  # fmt: skip
    (summary,) = _by_action(c)["config.push"]
    assert summary["outcome"] == "failed"
    assert [i["outcome"] for i in summary["items"]] == ["succeeded", "refused", "succeeded"]


def test_an_interrupted_push_is_never_retried_and_history_shows_what_landed(served, tmp_path):
    """The first upload lands, then the connection drops before its answer
    (uncertain); the second times out before it is sent (uncertain). Neither
    is retried; history shows the first landed and the second did not."""

    def dropped(argv, done):
        return subprocess.CompletedProcess(argv, 255, b"", b"Connection reset")

    sent: list[list[str]] = []

    def never_sent(argv, **kwargs):
        sent.append(argv)
        raise subprocess.TimeoutExpired(argv, kwargs["timeout"])

    c = _client(Loopback(), tmp_path)
    push = _open(c)
    dropping = Loopback(after=dropped)
    _use(c, dropping)
    first = _upload(c, push, "shared/config/landed", b"1")
    assert first.status_code == 504 and first.json()["error"] == "UploadOutcomeUncertain"
    assert len(dropping.calls) == 1
    _use(c, never_sent)
    second = _upload(c, push, "shared/config/lost", b"2")
    assert second.status_code == 504 and len(sent) == 1
    _use(c, Loopback())
    reported = [{"path": "shared/config/landed", "outcome": "unknown"},
                {"path": "shared/config/lost", "outcome": "unknown"}]  # fmt: skip
    closed = c.post(f"/services/box/config/pushes/{push}/close", json={"reported": reported})
    assert closed.status_code == 200, closed.text
    shown = c.get(f"/services/box/config/pushes/{push}").json()["push"]
    assert [(f["path"], f["state"], f["now"]) for f in shown["files"]] == [
        ("shared/config/landed", "published", "after"),
    ]
    assert shown["reported"] == [{"path": "shared/config/lost", "outcome": "unknown"}]
    assert not (served / "shared/config/lost").exists()
    rows = _by_action(c)
    assert {r["outcome"] for r in rows["files.upload"]} == {"unknown"}
    (summary,) = rows["config.push"]
    assert summary["outcome"] == "unknown"
    assert summary["items"] == [
        {"subject": "shared/config/landed", "outcome": "succeeded"},
        {"subject": "shared/config/lost", "outcome": "unknown"},
    ]


# ------------------------------------------------------------ restore


def test_restore_round_trip_is_a_confirmed_audited_push(served, tmp_path):
    c = _client(Loopback(), tmp_path)
    push = _open(c)
    _upload(c, push, "shared/config/app.env", NEW_SECRET, overwrite=True)
    _upload(c, push, "shared/config/new/x.csv", b"x")
    c.post(f"/services/box/config/pushes/{push}/close", json={"reported": []})
    plan = c.get(f"/services/box/config/pushes/{push}/restore").json()
    assert plan["dry_run"] and [p["step"] for p in plan["plan"]] == ["write", "delete"]
    assert (served / "shared/config/app.env").read_bytes() == NEW_SECRET  # nothing written yet
    unconfirmed = c.post(f"/services/box/config/pushes/{push}/restore", json={"confirmed": False})
    assert unconfirmed.status_code == 422
    resp = c.post(f"/services/box/config/pushes/{push}/restore", json={"confirmed": True})
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["push_id"] and body["push_id"] != push
    assert (served / "shared/config/app.env").read_bytes() == OLD_SECRET
    assert not (served / "shared/config/new").exists()
    rows = _by_action(c)
    restored = [r for r in rows["config.restore"] if r["outcome"] == "succeeded"]
    (row,) = restored
    assert row["detail"]["restores"] == push and row["detail"]["push_id"] == body["push_id"]
    assert row["items"] == [
        {"subject": "shared/config/app.env", "outcome": "succeeded"},
        {"subject": "shared/config/new/x.csv", "outcome": "succeeded"},
    ]
    listed = c.get("/services/box/config/pushes").json()["pushes"]
    assert listed[0]["kind"] == "restore" and listed[0]["restores"] == push


def test_a_conflicting_restore_writes_nothing_and_is_refused(served, tmp_path):
    c = _client(Loopback(), tmp_path)
    push = _open(c)
    _upload(c, push, "shared/config/app.env", NEW_SECRET, overwrite=True)
    (served / "shared/config/app.env").write_bytes(b"edited by hand")
    c.post(f"/services/box/config/pushes/{push}/close", json={"reported": []})
    resp = c.post(f"/services/box/config/pushes/{push}/restore", json={"confirmed": True})
    assert resp.status_code == 409 and resp.json()["error"] == "RestoreConflict"
    assert (served / "shared/config/app.env").read_bytes() == b"edited by hand"
    (row,) = _by_action(c)["config.restore"]
    assert row["outcome"] == "refused"


def test_a_lost_restore_answer_is_uncertain_and_not_retried(served, tmp_path):
    c = _client(Loopback(), tmp_path)
    push = _open(c)
    _upload(c, push, "shared/config/x", b"x")
    c.post(f"/services/box/config/pushes/{push}/close", json={"reported": []})

    def lost(argv, done):
        return subprocess.CompletedProcess(argv, 0, "", "")

    runner = Loopback(after=lost)
    _use(c, runner)
    resp = c.post(f"/services/box/config/pushes/{push}/restore", json={"confirmed": True})
    assert resp.status_code == 504 and resp.json()["error"] == "RestoreOutcomeUncertain"
    assert "nothing is retried" in resp.json()["detail"]
    assert len(runner.calls) == 1
    assert not (served / "shared/config/x").exists()  # it did run: history will say so
    (row,) = _by_action(c)["config.restore"]
    assert row["outcome"] == "unknown"


def test_a_restore_after_pruning_is_refused_clearly(served, tmp_path):
    c = _client(Loopback(), tmp_path, config_history_max_kept=1)
    gone = _open(c)
    _upload(c, gone, "shared/config/x", b"x")
    # closed: a push still open is in use, and is not pruned (E01)
    c.post(f"/services/box/config/pushes/{gone}/close", json={"reported": []})
    newer = _open(c)
    resp = c.post(f"/services/box/config/pushes/{gone}/restore", json={"confirmed": True})
    assert resp.status_code == 410 and resp.json()["error"] == "HistoryPruned"
    assert "pruned" in resp.json()["detail"] and "can no longer be" in resp.json()["detail"]
    assert c.get(f"/services/box/config/pushes/{gone}").status_code == 410
    # pruning is audited: which push, by the open that pruned it
    (pruned,) = _by_action(c)["config.history.prune"]
    assert pruned["items"] == [{"subject": gone, "outcome": "succeeded"}]
    assert pruned["detail"] == {"pruned_count": 1}
    opens = _by_action(c)["config.push.open"]
    assert [o["detail"]["pruned_count"] for o in opens if o["detail"]["push_id"] == newer] == [1]


# ------------------------------------------------------------ confinement and gates


@pytest.mark.parametrize("path", ["shared/config/.uqf-history", "shared/config/.UQF-HISTORY/x"])
def test_the_history_is_not_reachable_through_the_file_routes(served, tmp_path, path):
    runner = Loopback()
    c = _client(runner, tmp_path)
    push = _open(c)
    calls = len(runner.calls)
    assert c.get("/services/box/files", params={"path": path}).status_code == 422
    deleted = c.request("DELETE", "/services/box/files", json={"paths": [path], "confirmed": True})
    assert deleted.status_code == 422
    assert _upload(c, push, f"{path}/y", b"evil").status_code == 422
    assert len(runner.calls) == calls  # each refused before ssh
    listing = c.get("/services/box/files", params={"path": "shared/config"}).json()
    (history,) = [e for e in listing["entries"] if e["name"] == ".uqf-history"]
    assert history["blocked"] is True


def test_the_history_needs_remote_operations(served, tmp_path):
    c = _client(Loopback(), tmp_path, writes=False)
    pushes = "/services/box/config/pushes"
    assert c.get(pushes).status_code == 403
    assert c.get(f"{pushes}/20261104T000000000Z-00000000").status_code == 403
    body = {"config_dir": "shared/config", "file_count": 1, "total_bytes": 1, "confirmed": True}
    assert c.post(pushes, json=body).status_code == 403
    assert c.get("/services/box/config/pushes/bad-id").status_code in (403, 422)


# ------------------------------------------------------------ no bytes in the audit


def test_no_file_bytes_reach_the_activity_store_or_any_export(served, tmp_path):
    """Every push action - open, overwrite, create, close, list, show, diff,
    plan, restore, prune - then the database file and every export format at
    every level, searched for the files' bytes, raw and base64."""
    c = _client(Loopback(), tmp_path, config_history_max_kept=2)
    push = _open(c)
    _upload(c, push, "shared/config/app.env", NEW_SECRET, overwrite=True)
    _upload(c, push, "shared/config/more.env", NEW_SECRET)
    c.post(f"/services/box/config/pushes/{push}/close", json={"reported": []})
    c.get("/services/box/config/pushes")
    c.get(f"/services/box/config/pushes/{push}")
    c.get(f"/services/box/config/pushes/{push}/diff")
    c.get(f"/services/box/config/pushes/{push}/restore")
    assert c.post(f"/services/box/config/pushes/{push}/restore",
                  json={"confirmed": True}).status_code == 200  # fmt: skip
    _open(c)  # prunes the oldest
    secrets_ = [OLD_SECRET.strip(), NEW_SECRET.strip()]
    needles = [s.decode() for s in secrets_] + [base64.b64encode(s).decode() for s in secrets_]
    needles += [s.decode().split("=")[1] for s in secrets_]
    db = tmp_path / "activity.sqlite3"
    raw = b"".join(p.read_bytes() for p in tmp_path.glob("activity.sqlite3*"))
    with sqlite3.connect(db) as conn:
        dump = "\n".join(conn.iterdump())
    exports = [
        c.get("/activity/export", params={"format": fmt, **({"level": lvl} if lvl else {})}).text
        for fmt in activity_log.EXPORT_FORMATS
        for lvl in (None, *activity_log.LEVELS)
    ]
    assert any("config.push" in e for e in exports)
    for needle in needles:
        assert needle.encode() not in raw, needle
        assert needle not in dump, needle
        for text in exports:
            assert needle not in text, needle


def test_every_push_history_call_waits_less_than_the_browser(served, tmp_path):
    """A fixed 120 s let a history read or a restore outlast the browser's
    45 s: the view said "unavailable" while it was still running, inviting a
    second click (FRONTPY-11). Each call's ssh budget is inside the
    browser's own wait."""
    waits: list[int] = []

    def timed(argv, **kwargs):
        waits.append(kwargs["timeout"])
        return Loopback()(argv, **kwargs)

    c = _client(timed, tmp_path)
    push = _open(c)
    _upload(c, push, "shared/config/x", b"x")
    del waits[1:]  # the upload's own budget is longer, and so is the browser's for it
    c.post(f"/services/box/config/pushes/{push}/close", json={"reported": []})
    c.get("/services/box/config/pushes")
    c.get(f"/services/box/config/pushes/{push}")
    c.get(f"/services/box/config/pushes/{push}/diff")
    c.get(f"/services/box/config/pushes/{push}/restore")
    budget = c.get("/health").json()["request_timeout_seconds"]
    assert len(waits) == 6
    assert max(waits) < budget, (waits, budget)


@pytest.mark.parametrize("step", ["open", "close"])
def test_a_lost_push_open_or_close_answer_is_uncertain_not_a_retryable_read(served, tmp_path, step):
    """Opening prunes old pushes and closing writes the manifest, yet a lost
    answer was a transient RemoteTimedOut the browser could retry
    (FRONT3-11). It is PushOutcomeUncertain, never transient."""

    def lost(argv, done):
        return subprocess.CompletedProcess(argv, 0, "", "")

    c = _client(Loopback(), tmp_path)
    if step == "open":
        _use(c, Loopback(after=lost))
        body = {"config_dir": "shared/config", "file_count": 1, "total_bytes": 1,
                "confirmed": True}  # fmt: skip
        resp = c.post("/services/box/config/pushes", json=body)
    else:
        push = _open(c)
        _use(c, Loopback(after=lost))
        resp = c.post(f"/services/box/config/pushes/{push}/close", json={"reported": []})
    assert resp.status_code == 504, resp.text
    assert resp.json()["error"] == "PushOutcomeUncertain"
    assert resp.json()["transient"] is False


def test_a_push_to_a_directory_outside_the_name_charset_is_audited_with_it(served, tmp_path):
    """config_dir was held to the name charset, so a push to a directory with
    `=` or `(` in it was audited with no config_dir at all (FRONT3-3)."""
    c = _client(Loopback(), tmp_path)
    body = {"config_dir": "shared/config/a=b (1)", "file_count": 1, "total_bytes": 1,
            "confirmed": True}  # fmt: skip
    resp = c.post("/services/box/config/pushes", json=body)
    assert resp.status_code == 200, resp.text
    (row,) = _by_action(c)["config.push.open"]
    assert row["detail"]["config_dir"] == "shared/config/a=b (1)"


def test_a_retried_close_whose_first_answer_was_lost_records_the_summary(served, tmp_path):
    """The close ran but its answer was lost; the retry was refused "closed
    already", so the config.push summary was never recorded (frontend2 #7)."""

    def lost(argv, done):
        return subprocess.CompletedProcess(argv, 0, "", "")

    c = _client(Loopback(), tmp_path)
    push = _open(c, files=1)
    assert _upload(c, push, "shared/config/x", b"x").status_code == 200
    _use(c, Loopback(after=lost))
    close = f"/services/box/config/pushes/{push}/close"
    assert c.post(close, json={"reported": []}).status_code == 504
    _use(c, Loopback())
    again = c.post(close, json={"reported": []})
    assert again.status_code == 200, again.text
    rows = sorted(_by_action(c)["config.push"], key=lambda r: r["outcome"])
    assert [r["outcome"] for r in rows] == ["succeeded", "unknown"]
    assert rows[0]["detail"]["file_count"] == 1


def test_a_path_spelled_another_way_is_audited_as_the_file_written(served, tmp_path):
    """The audit kept the path as typed, the server and the config.push row
    the normalized one: one file was two subjects (frontend2 #4)."""
    (served / "shared/config/b.csv").write_bytes(b"b")
    c = _client(Loopback(), tmp_path)
    body = {"config_dir": "./shared//config/", "file_count": 1, "total_bytes": 1,
            "confirmed": True}  # fmt: skip
    push = c.post("/services/box/config/pushes", json=body).json()["push_id"]
    assert _upload(c, push, "./shared/config//a.csv", b"a").status_code == 200
    payload = {"paths": ["shared//config/./b.csv"], "confirmed": True}
    assert c.request("DELETE", "/services/box/files", json=payload).status_code == 200
    rows = _by_action(c)
    assert rows["config.push.open"][0]["detail"]["config_dir"] == "shared/config"
    assert rows["files.upload"][0]["detail"]["path"] == "shared/config/a.csv"
    assert rows["files.delete"][0]["items"] == [
        {"subject": "shared/config/b.csv", "outcome": "succeeded"}
    ]


def test_a_delete_or_open_that_certainly_changed_nothing_is_not_audited_unknown(served, tmp_path):
    """No ssh to run, or no release to run the helper in, deleted and opened
    nothing, yet both were audited `unknown` (frontend2 #8)."""

    def no_ssh(argv, **kwargs):
        raise FileNotFoundError("ssh")

    c = _client(no_ssh, tmp_path)
    body = {"config_dir": "shared/config", "file_count": 1, "total_bytes": 1, "confirmed": True}
    payload = {"paths": ["shared/config/app.env"], "confirmed": True}
    assert c.post("/services/box/config/pushes", json=body).status_code == 502
    assert c.request("DELETE", "/services/box/files", json=payload).status_code == 502
    _use(c, Loopback())
    (served / "current").unlink()
    assert c.post("/services/box/config/pushes", json=body).status_code == 409
    assert c.request("DELETE", "/services/box/files", json=payload).status_code == 409
    rows = _by_action(c)
    for action in ("config.push.open", "files.delete"):
        assert sorted(r["outcome"] for r in rows[action]) == ["failed", "refused"], action


def test_a_close_repeated_after_its_summary_was_recorded_records_it_once(served, tmp_path):
    """A double click closed the push twice, both answered: the idempotent
    close wrote a second `config.push` succeeded summary (review of
    frontend2 #7). The repeat is `accepted`, with no summary."""
    c = _client(Loopback(), tmp_path)
    push = _open(c, files=1)
    assert _upload(c, push, "shared/config/x", b"x").status_code == 200
    close = f"/services/box/config/pushes/{push}/close"
    assert c.post(close, json={"reported": []}).status_code == 200
    assert c.post(close, json={"reported": []}).status_code == 200
    rows = sorted(_by_action(c)["config.push"], key=lambda r: r["outcome"])
    assert [r["outcome"] for r in rows] == ["accepted", "succeeded"]
    assert rows[0]["items"] == [] and "file_count" not in rows[0]["detail"]
    assert rows[1]["detail"]["file_count"] == 1
