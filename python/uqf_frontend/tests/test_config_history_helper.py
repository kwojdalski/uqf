"""The config push history, run against a local tree with no ssh (#2002).

Every rule remote_helper.py's PUSH HISTORY states is exercised on a real
directory: a push's before and after copies and its manifest, a create
recorded with no previous hash, a partial failure and an interrupted upload
recorded as what they were, the diff (text, binary, oversized), restore and
its round trip, a restore refused on a conflict or after pruning, retention
by count and by age, unusual names, and the history's confinement - no link
followed, and no browse, delete or upload path reaching it.
"""

from __future__ import annotations

import hashlib
import io
import json
import os
import stat
from pathlib import Path

import pytest

from uqf_frontend import remote_files, remote_helper
from uqf_frontend.models.config_push import PrunedPushOut
from uqf_frontend.remote_helper import HISTORY_DIR, MANIFEST, handle

UNUSUAL = [
    "with space.csv",
    "it's quoted",
    'double "quoted"',
    "new\nline",
    "-leading-dash",
    "zażółć gęślą jaźń.toml",
    "$(touch pwned)",
    "semi;colon",
    "back\\slash",
    "tab\there",
    ".hidden",
]


@pytest.fixture
def root(tmp_path: Path) -> Path:
    root = tmp_path / "srv" / "uqf"
    (root / "shared" / "config").mkdir(parents=True)
    (tmp_path / "outside").mkdir()
    return root


def _ask(root: Path, op: str, **fields) -> dict:
    return handle({"protocol": 1, "op": op, "root": str(root), **fields})


def _open(root: Path, push_id: str | None = None, **fields) -> str:
    push_id = push_id or remote_files.new_push_id()
    answer = _ask(root, "push_open", push_id=push_id, config_dir="shared/config", **fields)
    assert answer["ok"], answer
    return push_id


def _put(root: Path, push_id: str, path: str, data: bytes, overwrite: bool = False, **over):
    request = {"protocol": 1, "op": "upload", "root": str(root), "path": path,
               "size": len(data), "sha256": _sha(data), "overwrite": overwrite,
               "push_id": push_id, **over}  # fmt: skip
    return handle(request, io.BytesIO(data))


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _history(root: Path) -> Path:
    return root / "shared" / "config" / HISTORY_DIR


def _manifest(root: Path, push_id: str) -> dict:
    return json.loads((_history(root) / push_id / MANIFEST).read_text())


def _restore(root: Path, source: str, **over) -> dict:
    _ask(root, "push_close", push_id=source)  # a restore needs a closed push; "exists" if closed
    fields = {"restores": source, "push_id": remote_files.new_push_id(), "confirmed": True}
    return _ask(root, "restore", **{**fields, **over})


# ------------------------------------------------------------ what a push keeps


def test_a_push_opens_its_history_closed_to_other_users(root):
    push_id = _open(root, user="kw", target="box", via="frontend", file_count=2, total_bytes=9)
    assert stat.S_IMODE(_history(root).stat().st_mode) == 0o700
    assert stat.S_IMODE((_history(root) / push_id).stat().st_mode) == 0o700
    manifest = _manifest(root, push_id)
    assert manifest == {
        "version": 1, "push_id": push_id, "kind": "push", "restores": None,
        "created": manifest["created"], "closed": None, "config_dir": "shared/config",
        "held": True, "declared": {"file_count": 2, "total_bytes": 9},
        "user": "kw", "target": "box",
        "via": "frontend", "reported": [], "files": [],
    }  # fmt: skip


def test_a_manifest_an_older_release_wrote_is_read_and_written_back_as_config_dir(root):
    """A manifest stays on the server across releases: one written before
    #2107 says `destination`. It is still read, as `config_dir`, and the next
    write of it says only `config_dir`."""
    push_id = _open(root)
    path = _history(root) / push_id / MANIFEST
    old = json.loads(path.read_text())
    old["destination"] = old.pop("config_dir")
    path.write_text(json.dumps(old))
    (summary,) = _ask(root, "history_list")["pushes"]
    assert summary["config_dir"] == "shared/config" and "destination" not in summary
    assert _ask(root, "history_show", push_id=push_id)["manifest"]["config_dir"] == "shared/config"
    assert _ask(root, "push_close", push_id=push_id)["ok"]
    written = _manifest(root, push_id)
    assert written["config_dir"] == "shared/config" and "destination" not in written


def test_an_overwrite_keeps_the_previous_content_and_a_create_has_no_previous(root):
    old = root / "shared/config/sources.csv"
    old.write_bytes(b"old,secret\n")
    old.chmod(0o640)
    push_id = _open(root)
    replaced = _put(root, push_id, "shared/config/sources.csv", b"new\n", overwrite=True)
    created = _put(root, push_id, "shared/config/sub/new.csv", b"fresh\n")
    assert replaced["ok"] and created["ok"]
    assert replaced["previous_sha256"] == _sha(b"old,secret\n")
    assert replaced["previous_size"] == len(b"old,secret\n")
    assert created["previous_sha256"] is None and created["previous_size"] is None
    kept = _history(root) / push_id
    assert (kept / "before/sources.csv").read_bytes() == b"old,secret\n"
    assert stat.S_IMODE((kept / "before/sources.csv").stat().st_mode) == 0o640
    assert (kept / "after/sources.csv").read_bytes() == b"new\n"
    assert (kept / "after/sub/new.csv").read_bytes() == b"fresh\n"
    assert not (kept / "before/sub").exists()
    first, second = _manifest(root, push_id)["files"]
    assert first == {
        "path": "shared/config/sources.csv", "action": "replace", "size": 4,
        "sha256": _sha(b"new\n"), "mode": 0o640, "previous_size": 11,
        "previous_sha256": _sha(b"old,secret\n"), "previous_mode": 0o640,
        "created_dirs": [], "state": "published", "error": None, "at": first["at"],
    }  # fmt: skip
    assert second["action"] == "create" and second["previous_sha256"] is None
    assert second["created_dirs"] == ["shared/config/sub"]


def test_a_file_is_written_once_per_push(root):
    push_id = _open(root)
    assert _put(root, push_id, "shared/config/a", b"1")["ok"]
    again = _put(root, push_id, "shared/config/a", b"2", overwrite=True)
    assert again["error"] == "exists" and push_id in again["detail"]
    assert (root / "shared/config/a").read_bytes() == b"1"


def test_an_upload_names_an_open_push(root):
    answer = _put(root, remote_files.new_push_id(), "shared/config/a", b"1")
    assert answer["error"] == "not_found"
    assert not (root / "shared/config/a").exists()
    no_id = _put(root, "nope", "shared/config/a", b"1")
    assert no_id["error"] == "bad_request"
    push_id = _open(root)
    assert _ask(root, "push_close", push_id=push_id)["ok"]
    closed = _put(root, push_id, "shared/config/a", b"1")
    assert closed["error"] == "refused" and "closed" in closed["detail"]


def test_a_partial_failure_records_each_file_as_what_happened(root):
    """The second of three files is refused (it exists): the first and third
    are published, the second recorded failed with no bytes kept."""
    (root / "shared/config/b").write_bytes(b"there")
    push_id = _open(root)
    assert _put(root, push_id, "shared/config/a", b"1")["ok"]
    assert _put(root, push_id, "shared/config/b", b"2")["error"] == "exists"
    damaged = _put(root, push_id, "shared/config/c", b"3", sha256=_sha(b"other"))
    assert damaged["error"] == "incomplete"
    assert _put(root, push_id, "shared/config/d", b"4")["ok"]
    files = {e["path"].rsplit("/", 1)[1]: e for e in _manifest(root, push_id)["files"]}
    assert {k: (e["state"], e["error"]) for k, e in files.items()} == {
        "a": ("published", None),
        "b": ("failed", "exists"),
        "c": ("failed", "incomplete"),
        "d": ("published", None),
    }
    kept = _history(root) / push_id
    assert sorted(p.name for p in (kept / "after").iterdir()) == ["a", "d"]
    assert not (kept / "before").exists()
    assert (root / "shared/config/b").read_bytes() == b"there"
    shown = _ask(root, "history_show", push_id=push_id)
    assert shown["summary"]["states"] == {"published": 2, "pending": 0, "failed": 2}
    assert [e["now"] for e in shown["manifest"]["files"]] == ["after", None, None, "after"]


def test_a_failed_file_may_be_sent_again_in_the_same_push(root):
    push_id = _open(root)
    assert _put(root, push_id, "shared/config/a", b"1", sha256=_sha(b"x"))["error"] == "incomplete"
    assert _put(root, push_id, "shared/config/a", b"1")["ok"]
    (entry,) = _manifest(root, push_id)["files"]
    assert entry["state"] == "published"


def test_an_interrupted_upload_is_pending_and_show_tells_what_landed(root, monkeypatch):
    """The helper dies between publishing and recording it (landed), and
    between recording the copies and publishing (did not land): both stay
    `pending`, and show hashes the files to say which is which."""
    (root / "shared/config/kept").write_bytes(b"before")
    push_id = _open(root)
    real_write = remote_helper._write_manifest
    calls = []

    def dies_on(n):
        def write(pfd, manifest):
            calls.append(1)
            if len(calls) == n:
                raise OSError(5, "killed")
            real_write(pfd, manifest)

        return write

    # 1st write records pending; the 2nd, after publishing, never happens
    monkeypatch.setattr(remote_helper, "_write_manifest", dies_on(2))
    with pytest.raises(OSError, match="killed"):
        _put(root, push_id, "shared/config/landed", b"new")
    calls.clear()
    monkeypatch.setattr(remote_helper, "_write_manifest", real_write)

    real_replace = os.replace

    def no_publish(src, dst, *, src_dir_fd=None, dst_dir_fd=None):
        if dst == "kept":
            raise OSError(5, "killed")
        real_replace(src, dst, src_dir_fd=src_dir_fd, dst_dir_fd=dst_dir_fd)

    monkeypatch.setattr(remote_helper.os, "replace", no_publish)
    with pytest.raises(OSError, match="killed"):
        _put(root, push_id, "shared/config/kept", b"after", overwrite=True)
    monkeypatch.setattr(remote_helper.os, "replace", real_replace)

    shown = _ask(root, "history_show", push_id=push_id)
    now = {e["path"]: (e["state"], e["now"]) for e in shown["manifest"]["files"]}
    assert now == {
        "shared/config/landed": ("pending", "after"),
        "shared/config/kept": ("pending", "before"),
    }
    assert (root / "shared/config/kept").read_bytes() == b"before"
    # the restore undoes what landed, and leaves what did not alone
    _ask(root, "push_close", push_id=push_id)  # a plan needs a closed push
    plan = _ask(root, "restore", restores=push_id, dry_run=True)["plan"]
    assert {p["path"]: p["step"] for p in plan} == {
        "shared/config/landed": "delete",
        "shared/config/kept": "unchanged",
    }


def test_the_file_being_replaced_must_fit_the_history(root, monkeypatch):
    monkeypatch.setattr(remote_helper, "MAX_UPLOAD", 4)
    (root / "shared/config/big").write_bytes(b"12345")
    push_id = _open(root)
    answer = _put(root, push_id, "shared/config/big", b"1", overwrite=True)
    assert answer["error"] == "too_large" and "not replaced" in answer["detail"]
    assert (root / "shared/config/big").read_bytes() == b"12345"


def test_close_records_what_the_browser_saw_of_files_never_recorded(root):
    push_id = _open(root)
    assert _put(root, push_id, "shared/config/a", b"1")["ok"]
    reported = [{"path": "shared/config/a", "outcome": "unknown"},
                {"path": "shared/config/b", "outcome": "cancelled"}]  # fmt: skip
    manifest = _ask(root, "push_close", push_id=push_id, reported=reported)["manifest"]
    # the server's own record wins for a file it has
    assert manifest["reported"] == [{"path": "shared/config/b", "outcome": "cancelled"}]
    assert manifest["closed"]
    assert _ask(root, "push_close", push_id=push_id)["error"] == "exists"
    # a retry of the same close, its first answer lost, gets the manifest back
    again = _ask(root, "push_close", push_id=push_id, reported=reported)
    assert again["ok"] and again["manifest"] == manifest
    bad = _ask(root, "push_close", push_id=_open(root), reported=[{"path": "x", "outcome": "ok"}])
    assert bad["error"] == "bad_request"


# ------------------------------------------------------------ diff


def test_the_diff_is_text_under_the_cap_and_hashes_otherwise(root, monkeypatch):
    monkeypatch.setattr(remote_helper, "DIFF_CAP", 64)
    config = root / "shared/config"
    (config / "text.csv").write_text("a,b\n1,2\n")
    (config / "blob.bin").write_bytes(b"\x00\x01")
    (config / "big.txt").write_text("x" * 10)
    push_id = _open(root)
    _put(root, push_id, "shared/config/text.csv", b"a,b\n1,3\n", overwrite=True)
    _put(root, push_id, "shared/config/blob.bin", b"\x00\x02", overwrite=True)
    _put(root, push_id, "shared/config/big.txt", b"y" * 100, overwrite=True)
    _put(root, push_id, "shared/config/new.txt", b"no newline")
    files = {
        f["path"].rsplit("/", 1)[1]: f for f in _ask(root, "history_diff", push_id=push_id)["files"]
    }
    assert files["text.csv"]["kind"] == "text"
    assert files["text.csv"]["diff"] == (
        "--- a/shared/config/text.csv\n+++ b/shared/config/text.csv\n"
        "@@ -1,2 +1,2 @@\n a,b\n-1,2\n+1,3\n"
    )
    assert files["new.txt"]["diff"].endswith("+no newline\n\\ No newline at end of file\n")
    for name, kind in (("blob.bin", "binary"), ("big.txt", "oversized")):
        assert files[name]["kind"] == kind and files[name]["diff"] is None
        assert files[name]["previous_sha256"] and files[name]["sha256"]
    assert files["big.txt"]["size"] == 100


def test_a_diff_of_one_path_and_of_a_path_the_push_never_wrote(root):
    push_id = _open(root)
    _put(root, push_id, "shared/config/a", b"1\n")
    _put(root, push_id, "shared/config/b", b"2\n")
    one = _ask(root, "history_diff", push_id=push_id, path="shared/config/b")
    assert [f["path"] for f in one["files"]] == ["shared/config/b"]
    missing = _ask(root, "history_diff", push_id=push_id, path="shared/config/zz")
    assert missing["error"] == "not_found"


def test_a_path_spelled_another_way_names_the_file_the_upload_recorded(root):
    """The diff's `path` and a close's report were compared raw against the
    path an upload records normalised, so `shared/config//b` was "never
    written" and a report of it duplicated a recorded file (FRONTPY-4)."""
    push_id = _open(root)
    _put(root, push_id, "shared/config/b", b"2\n")
    for spelled in ("shared/config//b", "./shared/config/b"):
        one = _ask(root, "history_diff", push_id=push_id, path=spelled)
        assert [f["path"] for f in one["files"]] == ["shared/config/b"], one
    closed = _ask(
        root, "push_close", push_id=push_id,
        reported=[{"path": "shared/config//b", "outcome": "failed"}],
    )  # fmt: skip
    assert closed["manifest"]["reported"] == []


def test_a_diff_past_the_answer_cap_is_omitted_not_cut(root, monkeypatch):
    """One diff is 121 characters: the first fits a 150 cap, the second is
    omitted whole rather than cut short."""
    monkeypatch.setattr(remote_helper, "DIFF_ANSWER_CAP", 150)
    push_id = _open(root)
    _put(root, push_id, "shared/config/a", b"1\n" * 20)
    _put(root, push_id, "shared/config/b", b"2\n" * 20)
    files = _ask(root, "history_diff", push_id=push_id)["files"]
    assert len(files[0]["diff"]) == 121
    assert [f["kind"] for f in files] == ["text", "omitted"]
    assert files[1]["diff"] is None and files[1]["sha256"] == _sha(b"2\n" * 20)


def test_the_answer_cap_counts_the_bytes_printed_not_the_characters(root, monkeypatch):
    """A non-ASCII character prints JSON-escaped, six bytes: a diff of 81
    characters under a 150 cap printed past it, so a whole-push diff could
    pass MAX_ANSWER and fail outright instead of omitting (frontend2 #3)."""
    monkeypatch.setattr(remote_helper, "DIFF_ANSWER_CAP", 150)
    push_id = _open(root)
    _put(root, push_id, "shared/config/a", "\u00e9\n".encode() * 20)
    (only,) = _ask(root, "history_diff", push_id=push_id)["files"]
    assert only["kind"] == "omitted" and only["diff"] is None


def test_an_upload_whose_new_directory_another_refused_upload_removed_makes_it_again(
    root, monkeypatch
):
    """A refused upload removes the directory it made while empty - which another
    push's upload may have just opened, before its temp file was in it: that one
    crashed FileNotFoundError (review of frontend2 #2)."""
    real = remote_helper.sweep

    def sweep(fd, now=None):
        os.rmdir(root / "shared/config/new")  # the other upload's refusal, meanwhile
        monkeypatch.setattr(remote_helper, "sweep", real)
        return real(fd, now)

    (root / "shared/config/new").mkdir()
    monkeypatch.setattr(remote_helper, "sweep", sweep)
    answer = _put(root, _open(root), "shared/config/new/b.csv", b"bee")
    assert answer["ok"], answer
    assert (root / "shared/config/new/b.csv").read_bytes() == b"bee"


# ------------------------------------------------------------ restore


def test_a_restore_removes_a_created_directory_holding_several_of_the_push_files(root):
    """The directory was removed while undoing its first file, before the
    second was deleted, so it stayed behind non-empty and then empty
    (frontend2 #1)."""
    push_id = _open(root)
    for name in ("x.csv", "y.csv"):
        assert _put(root, push_id, f"shared/config/new/d1/{name}", b"1")["ok"]
    undone = _restore(root, push_id)
    assert [r["outcome"] for r in undone["results"]] == ["succeeded", "succeeded"]
    assert not (root / "shared/config/new").exists()


def test_an_upload_refused_after_making_its_directories_removes_them(root):
    """Nothing published, so nothing to restore: the directories the upload
    made must not stay behind (frontend2 #2)."""
    push_id = _open(root)
    damaged = _put(root, push_id, "shared/config/new/deep/x.csv", b"1", sha256=_sha(b"2"))
    assert damaged["error"] == "incomplete"
    assert not (root / "shared/config/new").exists()


def test_restore_round_trip_puts_every_file_back_and_deletes_what_it_created(root):
    config = root / "shared/config"
    (config / "a.csv").write_bytes(b"A0")
    (config / "a.csv").chmod(0o600)
    push_id = _open(root)
    _put(root, push_id, "shared/config/a.csv", b"A1", overwrite=True)
    _put(root, push_id, "shared/config/deep/er/b.csv", b"B1")
    _ask(root, "push_close", push_id=push_id)
    assert (config / "a.csv").read_bytes() == b"A1"

    undone = _restore(root, push_id)
    assert undone["ok"], undone
    assert [(r["step"], r["outcome"]) for r in undone["results"]] == [
        ("write", "succeeded"), ("delete", "succeeded"),
    ]  # fmt: skip
    assert (config / "a.csv").read_bytes() == b"A0"
    assert stat.S_IMODE((config / "a.csv").stat().st_mode) == 0o600
    assert not (config / "deep").exists()  # the directories it created, empty, removed
    manifest = _manifest(root, undone["push_id"])
    assert manifest["kind"] == "restore" and manifest["restores"] == push_id
    assert manifest["closed"]
    assert [(e["action"], e["state"]) for e in manifest["files"]] == [
        ("replace", "published"), ("delete", "published"),
    ]  # fmt: skip

    # a restore is a push: restoring it puts the pushed files back
    redone = _restore(root, undone["push_id"])
    assert redone["ok"], redone
    assert (config / "a.csv").read_bytes() == b"A1"
    assert (config / "deep/er/b.csv").read_bytes() == b"B1"


def test_a_restore_needs_confirming_and_a_dry_run_writes_nothing(root):
    push_id = _open(root)
    _put(root, push_id, "shared/config/a", b"1")
    unconfirmed = _restore(root, push_id, confirmed=False)
    assert unconfirmed["error"] == "refused" and "confirmation" in unconfirmed["detail"]
    before = sorted(p for p in root.rglob("*"))
    plan = _ask(root, "restore", restores=push_id, dry_run=True)
    assert plan["dry_run"] and plan["push_id"] is None and plan["results"] == []
    assert [p["step"] for p in plan["plan"]] == ["delete"]
    assert sorted(p for p in root.rglob("*")) == before


def test_a_file_changed_since_the_push_refuses_the_whole_restore(root):
    config = root / "shared/config"
    (config / "a").write_bytes(b"0")
    push_id = _open(root)
    _put(root, push_id, "shared/config/a", b"1", overwrite=True)
    _put(root, push_id, "shared/config/b", b"1")
    (config / "b").write_bytes(b"edited later")
    pushes_before = sorted(p.name for p in _history(root).iterdir())
    refused = _restore(root, push_id)
    assert refused["error"] == "conflict"
    assert '"shared/config/b"' in refused["detail"] and "nothing was written" in refused["detail"]
    assert (config / "a").read_bytes() == b"1" and (config / "b").read_bytes() == b"edited later"
    assert sorted(p.name for p in _history(root).iterdir()) == pushes_before
    plan = _ask(root, "restore", restores=push_id, dry_run=True)["plan"]
    assert [p["step"] for p in plan] == ["write", "conflict"]


def test_a_push_landing_between_a_restores_plan_and_its_write_refuses_it(root, monkeypatch):
    # #2181: restore's conflict check ran once, unlocked, then it wrote with
    # overwrite - so a push landing in between was silently overwritten.
    config = root / "shared/config"
    (config / "app.toml").write_bytes(b"v1\n")
    pushed = _open(root)
    assert _put(root, pushed, "shared/config/app.toml", b"v2\n", overwrite=True)["ok"]
    pushes_before = sorted(p.name for p in _history(root).iterdir())
    concurrent = remote_files.new_push_id()
    planned = remote_helper._plan
    calls = []

    def plan_then_a_concurrent_push(root_, manifest):
        plan = planned(root_, manifest)
        calls.append([p["step"] for p in plan])
        if len(calls) == 1:  # after restore's first look, before it writes
            _open(root, concurrent)
            assert _put(root, concurrent, "shared/config/app.toml", b"v3\n", overwrite=True)["ok"]
        return plan

    monkeypatch.setattr(remote_helper, "_plan", plan_then_a_concurrent_push)
    refused = _restore(root, pushed)
    assert refused["error"] == "conflict", refused
    assert '"shared/config/app.toml"' in refused["detail"]
    assert "nothing was written" in refused["detail"]
    assert calls == [["write"], ["conflict"]]  # looked again before writing
    assert (config / "app.toml").read_bytes() == b"v3\n"
    # the refused restore leaves no push of its own, as a refusal at the plan does
    assert sorted(p.name for p in _history(root).iterdir()) == sorted([*pushes_before, concurrent])


def test_an_uploads_publishing_step_waits_for_the_write_lock(root):
    # A restore holds WRITE_LOCK across its check and its writes; an upload
    # must not publish while it is held, or the check proves nothing (#2181).
    import fcntl
    import threading

    (root / "shared/config/a").write_bytes(b"0")
    push_id = _open(root)
    lock = os.open(_history(root) / ".lock", os.O_RDWR | os.O_CREAT, 0o600)
    answers = []
    try:
        fcntl.flock(lock, fcntl.LOCK_EX)
        uploading = threading.Thread(
            target=lambda: answers.append(
                _put(root, push_id, "shared/config/a", b"1", overwrite=True)
            )
        )
        uploading.start()
        uploading.join(timeout=0.5)
        assert uploading.is_alive() and not answers
        assert (root / "shared/config/a").read_bytes() == b"0"
    finally:
        os.close(lock)  # releases the lock
    uploading.join(timeout=10)
    assert answers and answers[0]["ok"], answers
    assert (root / "shared/config/a").read_bytes() == b"1"


class _Racing(io.BytesIO):
    """An upload's bytes, during whose arrival another push writes `dest`."""

    def __init__(self, data: bytes, dest: Path, theirs: bytes):
        super().__init__(data)
        self.dest, self.theirs, self.fired = dest, theirs, False

    def read(self, n=-1):
        if not self.fired:
            self.fired = True
            tmp = self.dest.with_name("their-temp")
            tmp.write_bytes(self.theirs)
            tmp.replace(self.dest)  # as an upload publishes: a new file
        return super().read(n)


@pytest.mark.parametrize("before", [None, b"0"], ids=["absent", "replaced"])
def test_a_file_another_push_writes_while_an_upload_arrives_is_a_conflict(root, before):
    # Whether the file existed was looked at before the bytes came; under
    # WRITE_LOCK it is looked at again, and a file that appeared or was
    # replaced meanwhile is kept and refused - never overwritten, nor
    # recorded as a create whose restore would delete it (#2981).
    dest = root / "shared/config/a"
    if before is not None:
        dest.write_bytes(before)
    push_id = _open(root)
    data = b"mine\n"
    request = {"protocol": 1, "op": "upload", "root": str(root), "path": "shared/config/a",
               "size": len(data), "sha256": _sha(data), "overwrite": True,
               "push_id": push_id}  # fmt: skip
    answer = handle(request, _Racing(data, dest, b"theirs\n"))
    assert answer["error"] == "conflict", answer
    assert "another push wrote it" in answer["detail"]
    assert dest.read_bytes() == b"theirs\n"
    (entry,) = _manifest(root, push_id)["files"]
    assert entry["state"] == "failed" and entry["error"] == "conflict"
    assert not (_history(root) / push_id / "before").exists()
    assert not (_history(root) / push_id / "after" / "a").exists()
    assert remote_files._UPLOAD_REFUSALS["conflict"] is remote_files.UploadConflict
    assert remote_files.UploadConflict.status_code == 409


def test_restoring_what_is_already_restored_is_refused(root):
    push_id = _open(root)
    _put(root, push_id, "shared/config/a", b"1")
    assert _restore(root, push_id)["ok"]
    again = _restore(root, push_id)
    assert again["error"] == "refused" and "nothing to restore" in again["detail"]


def test_a_tampered_before_copy_is_not_restored(root):
    (root / "shared/config/a").write_bytes(b"0")
    push_id = _open(root)
    _put(root, push_id, "shared/config/a", b"1", overwrite=True)
    (_history(root) / push_id / "before/a").write_bytes(b"evil")
    answer = _restore(root, push_id)
    assert answer["ok"] and answer["results"][0]["outcome"] == "failed"
    assert (root / "shared/config/a").read_bytes() == b"1"


# ------------------------------------------------------------ retention


def test_retention_keeps_the_newest_pushes_and_logs_the_pruned(root):
    ids = [f"20261104T10000{i}000Z-0000000{i}" for i in range(4)]
    for push_id in ids[:3]:
        _open(root, push_id)
    answer = _ask(root, "push_open", push_id=ids[3], config_dir="shared/config", max_kept=2)
    assert [p["push_id"] for p in answer["pruned"]] == [ids[1], ids[0]]
    assert {p["why"] for p in answer["pruned"]} == {"row_cap"}
    assert sorted(p.name for p in _history(root).iterdir() if p.is_dir()) == ids[2:]
    logged = [json.loads(line)["push_id"] for line in (_history(root) / "pruned.jsonl").open()]
    assert logged == [ids[1], ids[0]]
    listed = _ask(root, "history_list")
    assert [p["push_id"] for p in listed["pushes"]] == [ids[3], ids[2]]
    assert [p["push_id"] for p in listed["pruned"]] == [ids[0], ids[1]]


def test_retention_by_age(root):
    old = "20200101T000000000Z-00000001"
    _open(root, old)
    answer = _ask(root, "push_open", push_id=remote_files.new_push_id(),
                  config_dir="shared/config", retention_days=30)  # fmt: skip
    assert answer["pruned"] == [
        {"push_id": old, "why": "retention", "pruned_at": answer["pruned"][0]["pruned_at"]}
    ]


def test_a_restore_after_pruning_is_refused_clearly(root):
    gone = _open(root, "20261104T100000000Z-00000001")
    _put(root, gone, "shared/config/a", b"1")
    _ask(root, "push_open", push_id="20261104T100001000Z-00000002", config_dir="shared/config",
         max_kept=1)  # fmt: skip
    for op, extra in (("restore", {"dry_run": True}), ("history_show", {}), ("history_diff", {})):
        key = "restores" if op == "restore" else "push_id"
        answer = _ask(root, op, **{key: gone}, **extra)
        assert answer["error"] == "pruned", answer
        assert "pruned" in answer["detail"] and "row_cap bound" in answer["detail"]
    never = _ask(root, "history_show", push_id="20261104T100009000Z-00000009")
    assert never["error"] == "not_found"


def test_prune_leaves_alone_a_push_whose_lock_is_held(root):
    # The oldest pushes are the ones past the bound and the ones a restore
    # undoes: one whose lock is held is skipped, and pruned once free (#2981).
    import fcntl

    old = _open(root, "20261104T100000000Z-00000001")
    lock = os.open(_history(root) / old / ".lock", os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX)
        answer = _ask(root, "push_open", push_id="20261104T100001000Z-00000002",
                      config_dir="shared/config", max_kept=1)  # fmt: skip
        assert answer["pruned"] == []
        assert (_history(root) / old / MANIFEST).exists()
    finally:
        os.close(lock)
    answer = _ask(root, "push_open", push_id="20261104T100002000Z-00000003",
                  config_dir="shared/config", max_kept=1)  # fmt: skip
    assert {p["push_id"] for p in answer["pruned"]} == {old, "20261104T100001000Z-00000002"}


def test_a_push_still_open_is_not_cut_off_by_another_operators_push(root):
    """Opening a push pruned the other operator's still-open push past the row
    cap: its remaining uploads failed 'pruned' and the files it had replaced
    lost their before-copies (E01). Closed, or abandoned past the grace, it is
    pruned as ever."""
    (root / "shared/config/a").write_bytes(b"old")
    mine = _open(root, max_kept=1)
    assert _put(root, mine, "shared/config/a", b"new", overwrite=True)["ok"]
    theirs = _ask(root, "push_open", push_id=remote_files.new_push_id(),
                  config_dir="shared/config", max_kept=1)  # fmt: skip
    assert theirs["pruned"] == []
    assert _put(root, mine, "shared/config/b", b"b")["ok"]
    assert _ask(root, "push_close", push_id=mine)["ok"]
    after = _ask(root, "push_open", push_id=remote_files.new_push_id(),
                 config_dir="shared/config", max_kept=1)  # fmt: skip
    assert [p["push_id"] for p in after["pruned"]] == [mine]


def test_the_diff_splits_lines_at_newlines_only(root):
    """str.splitlines broke a line at a form feed or U+2028 and printed a
    false 'No newline at end of file' mid-file (E02)."""
    old = b'k:1\r\nv:"a\x0cb\xe2\x80\xa8z"\r\nz:2\r\n'
    new = old.replace(b"a\x0cb", b"a\x0cc")
    diff = remote_helper._unified("x.q", old, new)
    assert "No newline" not in diff
    assert "@@ -1,3 +1,3 @@" in diff
    assert '-v:"a\x0cb\u2028z"\r\n' in diff and '+v:"a\x0cc\u2028z"\r\n' in diff
    assert "\\ No newline at end of file" in remote_helper._unified("x.q", b"a", b"b")


def test_a_push_opened_during_a_restore_does_not_prune_the_push_it_restores(root, monkeypatch):
    # A restore holds its source push's lock from its first look to its last
    # write, so another operator's push_open, pruning hard, leaves it whole (#2981).
    (root / "shared/config/a").write_bytes(b"0")
    source = _open(root, "20261104T100000000Z-00000001")
    assert _put(root, source, "shared/config/a", b"1", overwrite=True)["ok"]
    planned = remote_helper._plan
    pruned = []

    def plan_then_prune(*args):
        if not pruned:
            answer = _ask(root, "push_open", push_id=remote_files.new_push_id(),
                          config_dir="shared/config", max_kept=1)  # fmt: skip
            pruned.append(answer["pruned"])
        return planned(*args)

    monkeypatch.setattr(remote_helper, "_plan", plan_then_prune)
    answer = _restore(root, source)
    assert pruned == [[]]
    assert answer["ok"] and [r["outcome"] for r in answer["results"]] == ["succeeded"], answer
    assert (root / "shared/config/a").read_bytes() == b"0"


def test_a_bound_outside_its_limits_is_refused(root):
    for over in ({"max_kept": 0}, {"retention_days": 0}, {"max_kept": remote_helper.MAX_KEEP + 1}):
        answer = _ask(root, "push_open", push_id=remote_files.new_push_id(),
                      config_dir="shared/config", **over)  # fmt: skip
        assert answer["error"] == "bad_request", over


# ------------------------------------------------------------ unusual names


@pytest.mark.parametrize("name", UNUSUAL)
def test_unusual_names_are_kept_diffed_and_restored_as_themselves(root, name):
    target = root / "shared/config" / name
    target.mkdir()
    (target / name).write_bytes(b"old\n")
    push_id = _open(root)
    path = f"shared/config/{name}/{name}"
    assert _put(root, push_id, path, b"new\n", overwrite=True)["ok"]
    assert (_history(root) / push_id / "before" / name / name).read_bytes() == b"old\n"
    (diff,) = _ask(root, "history_diff", push_id=push_id)["files"]
    assert diff["path"] == path and "-old\n+new\n" in diff["diff"]
    assert _restore(root, push_id)["ok"]
    assert (target / name).read_bytes() == b"old\n"
    assert not list(root.parent.rglob("pwned"))


# ------------------------------------------------------------ confinement


@pytest.mark.parametrize(
    "path",
    [
        "shared/config/.uqf-history",
        "shared/config/.uqf-history/x",
        "shared/config/./.uqf-history",
        "shared//config/.uqf-history/x",
        "shared/config/.UQF-History/x",
        "SHARED/Config/.uqf-history",
    ],
)
def test_no_browse_delete_or_upload_reaches_the_history(root, path):
    push_id = _open(root)
    _put(root, push_id, "shared/config/a", b"1")
    listed = _ask(root, "list", path=path)
    assert listed["error"] == "refused" and "config push history" in listed["detail"]
    deleted = _ask(root, "delete", paths=[path, f"{path}/{push_id}/{MANIFEST}"], confirmed=True)
    assert all(r["outcome"] == "failed" for r in deleted["results"])
    uploaded = _put(root, push_id, f"{path}/y", b"evil")
    assert uploaded["ok"] is False
    assert (_history(root) / push_id / MANIFEST).exists()


def test_the_history_is_listed_blocked(root):
    _open(root)
    entries = {e["name"]: e for e in _ask(root, "list", path="shared/config")["entries"]}
    assert entries[HISTORY_DIR]["blocked"] is True
    assert "History" in entries[HISTORY_DIR]["reason"]


def test_a_history_dir_that_is_a_link_is_refused_not_followed(root, tmp_path):
    outside = tmp_path / "outside"
    _history(root).symlink_to(outside)
    answer = _ask(root, "push_open", push_id=remote_files.new_push_id(),
                  config_dir="shared/config")  # fmt: skip
    assert answer["error"] == "refused" and "symbolic link" in answer["detail"]
    assert list(outside.iterdir()) == []
    assert _ask(root, "history_list")["error"] == "refused"


def test_a_link_inside_a_push_is_never_followed(root, tmp_path):
    outside = tmp_path / "outside"
    (root / "shared/config/a").write_bytes(b"secret")
    push_id = _open(root)
    (_history(root) / push_id / "before").symlink_to(outside)
    answer = _put(root, push_id, "shared/config/a", b"1", overwrite=True)
    assert answer["ok"] is False and "symbolic link" in answer["detail"]
    assert list(outside.iterdir()) == []
    assert (root / "shared/config/a").read_bytes() == b"secret"


def test_a_before_copy_swapped_for_a_link_is_not_restored(root, tmp_path):
    victim = tmp_path / "outside" / "victim"
    victim.write_bytes(b"outside")
    (root / "shared/config/a").write_bytes(b"0")
    push_id = _open(root)
    _put(root, push_id, "shared/config/a", b"1", overwrite=True)
    copy = _history(root) / push_id / "before/a"
    copy.unlink()
    copy.symlink_to(victim)
    answer = _restore(root, push_id)
    assert answer["results"][0]["outcome"] == "failed"
    assert (root / "shared/config/a").read_bytes() == b"1"


def test_a_restore_deletes_only_a_regular_file(root):
    push_id = _open(root)
    _put(root, push_id, "shared/config/a", b"1")
    (root / "shared/config/a").unlink()
    (root / "shared/config/a").mkdir()
    _ask(root, "push_close", push_id=push_id)  # a plan needs a closed push
    plan = _ask(root, "restore", restores=push_id, dry_run=True)["plan"]
    assert plan[0]["step"] == "conflict" and "not a regular file" in plan[0]["error"]
    assert _restore(root, push_id)["error"] == "conflict"
    assert (root / "shared/config/a").is_dir()


def test_a_push_goes_to_shared_config_and_nowhere_else(root):
    for destination in ("shared/data", "releases", ""):
        answer = _ask(root, "push_open", push_id=remote_files.new_push_id(),
                      config_dir=destination)  # fmt: skip
        assert answer["error"] == "unsupported", destination
    assert not _history(root).exists()


def test_a_restore_removes_no_directory_outside_shared_config(root):
    """A manifest's created_dirs is read as paths strictly below shared/config:
    an edited one naming an empty directory elsewhere removes nothing."""
    (root / "releases" / "x").mkdir(parents=True)
    push_id = _open(root)
    _put(root, push_id, "shared/config/only", b"1")
    manifest_file = _history(root) / push_id / MANIFEST
    manifest = json.loads(manifest_file.read_text())
    manifest["files"][0]["created_dirs"] = ["releases/x", "shared/config/../../releases/x"]
    manifest_file.write_text(json.dumps(manifest))
    answer = _restore(root, push_id)
    assert answer["ok"] and answer["results"][0]["outcome"] == "succeeded"
    assert not (root / "shared/config/only").exists()
    assert (root / "releases" / "x").is_dir()


def test_a_pruned_log_written_before_2111_is_read_in_todays_words(root):
    """A server's PRUNED_LOG outlives the release that wrote it: a line in the
    pre-#2111 reasons (`count`, `age`) is listed in today's (`row_cap`,
    `retention`), so the API's strict response model still reads it."""
    gone = _open(root, "20261104T100000000Z-00000001")
    _ask(root, "push_open", push_id="20261104T100001000Z-00000002", config_dir="shared/config",
         max_kept=1)  # fmt: skip
    log = _history(root) / "pruned.jsonl"
    old = [{"push_id": gone, "why": "count", "pruned_at": "2026-11-04T10:00:00Z"},
           {"push_id": "20200101T000000000Z-00000009", "why": "age",
            "pruned_at": "2026-11-04T10:00:00Z"}]  # fmt: skip
    log.write_text("".join(json.dumps(r) + "\n" for r in old), encoding="utf-8")
    listed = _ask(root, "history_list")
    assert sorted(p["why"] for p in listed["pruned"]) == ["retention", "row_cap"]
    for record in listed["pruned"]:
        PrunedPushOut.model_validate(record)


# ------------------------------------------------------------ the 2026-12-19 sweep


def test_a_restore_plan_creates_no_lock_and_survives_an_unwritable_push(root):
    push_id = _open(root)
    _put(root, push_id, "shared/config/a.csv", b"a")
    _ask(root, "push_close", push_id=push_id)
    pdir = _history(root) / push_id
    (pdir / ".lock").unlink()
    before = sorted(os.listdir(pdir))
    pdir.chmod(0o555)
    try:
        answer = _ask(root, "restore", restores=push_id, dry_run=True)
    finally:
        pdir.chmod(0o700)
    assert answer["ok"], answer
    assert sorted(os.listdir(pdir)) == before


def test_a_still_open_push_cannot_be_restored(root):
    push_id = _open(root)
    _put(root, push_id, "shared/config/a.csv", b"a")
    answer = _ask(
        root, "restore", restores=push_id, confirmed=True, push_id=remote_files.new_push_id()
    )
    assert answer["error"] == "refused" and "still open" in answer["detail"]
    assert (root / "shared/config/a.csv").exists()


def test_an_upload_is_held_to_the_push_directory_count_and_bytes(root):
    push_id = remote_files.new_push_id()
    answer = _ask(root, "push_open", push_id=push_id, config_dir="shared/config/sub",
                  file_count=1, total_bytes=3)  # fmt: skip
    assert answer["ok"], answer
    outside = _put(root, push_id, "shared/config/outside.csv", b"a")
    assert outside["error"] == "refused" and "shared/config/sub/" in outside["detail"]
    assert _put(root, push_id, "shared/config/sub/a.csv", b"abc")["ok"]
    more = _put(root, push_id, "shared/config/sub/b.csv", b"b")
    assert more["error"] == "refused" and "1 file" in more["detail"]
    other = remote_files.new_push_id()
    _ask(root, "push_open", push_id=other, config_dir="shared/config", file_count=5, total_bytes=3)
    assert _put(root, other, "shared/config/a.csv", b"ab")["ok"]
    big = _put(root, other, "shared/config/b.csv", b"cd")
    assert big["error"] == "refused" and "3 byte" in big["detail"]


def test_a_diff_path_outside_shared_config_is_a_diffs_refusal(root):
    push_id = _open(root)
    answer = _ask(root, "history_diff", push_id=push_id, path="releases/x")
    assert answer["error"] == "bad_request" and "below shared/config/" in answer["detail"]


def test_a_diff_path_refusal_gives_its_real_reason(root):
    push_id = _open(root)
    for path, text in (
        ("shared/config/../x", "'..'"),
        ("shared/config/" + "d/" * 40 + "f", "directories"),
    ):
        answer = _ask(root, "history_diff", push_id=push_id, path=path)
        assert answer["error"] == "bad_request" and text in answer["detail"], answer


def test_a_still_open_push_is_refused_at_the_plan_too(root):
    push_id = _open(root)
    _put(root, push_id, "shared/config/a.csv", b"a")
    answer = _ask(root, "restore", restores=push_id, dry_run=True)
    assert answer["error"] == "refused" and "still open" in answer["detail"]


def test_prune_leaves_a_push_being_planned_even_when_it_has_no_lock_file(root):
    """A push opened and never written to has no .lock: the plan locks its directory."""
    push_id = remote_files.new_push_id()
    _ask(root, "push_open", push_id=push_id, config_dir="shared/config")
    hfd = remote_helper._history_root(str(root))
    spfd = remote_helper._push_dir(str(root), push_id)
    try:
        assert not (root / "shared/config/.uqf-history" / push_id / ".lock").exists()
        with remote_helper._Locked(spfd, shared=True):
            assert remote_helper._try_lock(hfd, push_id) is None
        held = remote_helper._try_lock(hfd, push_id)  # free once the plan is done
        assert held is not None
        for fd in held:
            os.close(fd)
    finally:
        os.close(spfd)
        os.close(hfd)


def _age(root: Path, push_id: str, seconds: int) -> None:
    """The push as it would be `seconds` after its last file."""
    import time

    path = _history(root) / push_id / MANIFEST
    manifest = json.loads(path.read_text())
    at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - seconds))
    manifest["created"] = at
    for entry in manifest["files"]:
        entry["at"] = at
    path.write_text(json.dumps(manifest))


def test_a_push_nobody_closed_is_restored_once_idle_and_can_write_no_more(root):
    """Its browser or its uqs was killed: a restore said "close it first", and nothing
    closes it. The restore does, so the push cannot write over what was restored."""
    live = root / "shared/config/a.csv"
    live.write_text("good\n")
    push_id = _open(root)
    assert _put(root, push_id, "shared/config/a.csv", b"bad\n", overwrite=True)["ok"]
    fields = {"restores": push_id, "push_id": remote_files.new_push_id(), "confirmed": True}
    early = _ask(root, "restore", **fields)
    assert early["error"] == "refused" and "restore it in" in early["detail"]

    _age(root, push_id, remote_helper.PUSH_IDLE_SECONDS + 1)
    plan = _ask(root, "restore", restores=push_id, dry_run=True)
    assert plan["ok"] and _manifest(root, push_id)["closed"] is None, "a plan writes nothing"
    done = _ask(root, "restore", **fields)
    assert done["ok"] and live.read_text() == "good\n"
    assert _manifest(root, push_id)["closed"]
    # the push was only slow after all: it is told, and changes nothing
    late = _put(root, push_id, "shared/config/b.csv", b"late\n")
    assert late["error"] == "refused" and "is closed" in late["detail"]
    assert not (root / "shared/config/b.csv").exists()


@pytest.mark.parametrize("stamp", ["not a time", None, "2999-01-01T00:00:00Z"])
def test_a_clock_never_keeps_a_push_from_being_restored(root, stamp):
    push_id = _open(root)
    assert _put(root, push_id, "shared/config/a.csv", b"a")["ok"]
    path = _history(root) / push_id / MANIFEST
    manifest = json.loads(path.read_text())
    manifest["created"] = manifest["files"][0]["at"] = stamp
    path.write_text(json.dumps(manifest))
    assert _ask(root, "restore", restores=push_id, dry_run=True)["ok"]
