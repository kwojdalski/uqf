"""An artifact by URL or GitHub release tag (#872). The network is a dict:
`opener` maps each URL to its bytes, and fails on any other."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path

import pytest

from uqs.deploy import fetch
from uqs.deploy.config import DeployError

NAME = "uqf-20261008T120000Z-0123456789ab.tar.gz"
NAME_40 = "uqf-20261008T120500Z-0123456789ab.tar.gz"
BASE = "https://github.com/acme/uqf/releases/download/v1.4.0"


@pytest.fixture(autouse=True)
def _no_enclosing_repository(monkeypatch):
    """Run git here as if from a shell, not from inside a git hook.

    `git commit` exports GIT_DIR, GIT_INDEX_FILE and friends to its hooks, and
    the pre-commit Python tests run there: every `git -C <tmp>` below would
    then act on THIS checkout - origin_repo read kwojdalski/uqf instead of the
    temporary repository's origin, and `remote add` failed. CI runs the hooks
    outside a commit, so only a local commit ever saw it."""
    import os

    for name in [n for n in os.environ if n.startswith("GIT_")]:
        monkeypatch.delenv(name)


def _web(**pages: bytes):
    seen: list[str] = []

    def opener(url: str) -> bytes:
        seen.append(url)
        if url not in pages:
            raise DeployError("artifact", f"404 {url}")
        return pages[url]

    return opener, seen


def _published(body: bytes = b"archive bytes") -> dict[str, bytes]:
    digest = hashlib.sha256(body).hexdigest()
    return {f"{BASE}/{NAME}": body, f"{BASE}/{NAME}.sha256": f"{digest}  {NAME}\n".encode()}


ASSETS = f"{fetch.API}/repos/acme/uqf/releases/assets"


def _release(*names: str) -> bytes:
    """A release as the API lists it: each asset's browser URL, and the API URL a token
    downloads a private repository's asset by."""
    every = [*names, *(f"{n}.sha256" for n in names), "notes.txt"]
    return json.dumps(
        {"assets": [{"name": n, "browser_download_url": f"{BASE}/{n}", "url": f"{ASSETS}/{i}"}
                    for i, n in enumerate(every)]}
    ).encode()  # fmt: skip


def test_a_local_path_is_used_as_it_is(tmp_path):
    local = tmp_path / NAME
    local.write_bytes(b"x")
    opener, seen = _web()
    assert fetch.resolve(str(local), opener=opener) == str(local) and seen == []


def test_a_url_downloads_the_archive_and_its_published_checksum_beside_it(tmp_path):
    opener, _ = _web(**_published())
    got = Path(fetch.resolve(f"{BASE}/{NAME}", opener=opener, cache=tmp_path))
    assert got.name == NAME and got.read_bytes() == b"archive bytes"
    assert (
        Path(f"{got}.sha256").read_text().startswith(hashlib.sha256(b"archive bytes").hexdigest())
    )


def test_a_tag_finds_its_one_artifact_through_the_api(tmp_path):
    """Both assets by their API URLs: a private repository's browser URL answers a token 404."""
    api = f"{fetch.API}/repos/acme/uqf/releases/tags/v1.4.0"
    published = _published()
    pages = {
        f"{ASSETS}/0": published[f"{BASE}/{NAME}"],
        f"{ASSETS}/1": published[f"{BASE}/{NAME}.sha256"],
    }
    opener, seen = _web(**{api: _release(NAME), **pages})
    got = fetch.resolve("v1.4.0", repo="acme/uqf", opener=opener, cache=tmp_path)
    assert Path(got).name == NAME and seen == [api, f"{ASSETS}/0", f"{ASSETS}/1"]
    assert Path(f"{got}.sha256").read_bytes() == pages[f"{ASSETS}/1"]
    assert "v1.4.0" in got, "each tag downloads into a directory of its own"


def test_a_tag_with_two_artifacts_is_refused_naming_both(tmp_path):
    api = f"{fetch.API}/repos/acme/uqf/releases/tags/v1.4.0"
    opener, _ = _web(**{api: _release(NAME, NAME_40)})
    with pytest.raises(DeployError, match=f"carries 2 artifacts.*{NAME}.*{NAME_40}"):
        fetch.resolve("v1.4.0", repo="acme/uqf", opener=opener, cache=tmp_path)


def test_a_tag_with_no_artifact_is_refused(tmp_path):
    api = f"{fetch.API}/repos/acme/uqf/releases/tags/v1.4.0"
    opener, _ = _web(**{api: _release()})
    with pytest.raises(DeployError, match="carries no uqf artifact"):
        fetch.resolve("v1.4.0", repo="acme/uqf", opener=opener, cache=tmp_path)


def test_an_api_asset_url_is_asked_for_as_bytes(monkeypatch):
    seen = []

    class Reply:
        def __enter__(self):
            return self

        def __exit__(self, *_a):
            return False

        def read(self):
            return b""

    monkeypatch.setattr(
        fetch._OPENER, "open", lambda req, timeout: seen.append(req.get_header("Accept")) or Reply()
    )
    fetch.http_get(f"{ASSETS}/7")
    fetch.http_get(f"{fetch.API}/repos/acme/uqf/releases/tags/v1")
    assert seen == ["application/octet-stream", "application/vnd.github+json"]


def test_a_tag_with_no_known_repository_says_how_to_name_one(tmp_path):
    with pytest.raises(DeployError, match="pass --release-repo OWNER/NAME"):
        fetch.resolve("v1.4.0", root=tmp_path, opener=_web()[0], cache=tmp_path)


@pytest.mark.parametrize("url", [f"http://example.com/{NAME}", f"file:///tmp/{NAME}"])
def test_only_https_is_downloaded(tmp_path, url):
    with pytest.raises(DeployError, match="only an https:// URL"):
        fetch.resolve(url, opener=_web()[0], cache=tmp_path)


def test_a_url_that_names_no_artifact_is_refused_before_downloading(tmp_path):
    opener, seen = _web()
    with pytest.raises(DeployError, match="does not name an artifact"):
        fetch.resolve(f"{BASE}/payload.sh", opener=opener, cache=tmp_path)
    assert seen == []


def test_a_downloaded_artifact_whose_checksum_does_not_match_is_refused(tmp_path):
    """And never takes the place of the whole one in the cache."""
    pages = _published()
    good = Path(fetch.resolve(f"{BASE}/{NAME}", opener=_web(**pages)[0], cache=tmp_path))
    pages[f"{BASE}/{NAME}"] = b"tampered"
    with pytest.raises(DeployError, match=f"{NAME} does not match {NAME}.sha256"):
        fetch.resolve(f"{BASE}/{NAME}", opener=_web(**pages)[0], cache=tmp_path)
    assert good.read_bytes() == b"archive bytes"


def test_a_second_push_does_not_cut_the_archive_the_first_is_copying(tmp_path):
    """Both use one cached file, and it was rewritten in place: scp read it short, or the server
    refused its checksum."""
    body = b"archive bytes" * 100_000
    opener = _web(**_published(body))[0]
    url = f"{BASE}/{NAME}"
    with Path(fetch.resolve(url, opener=opener, cache=tmp_path)).open("rb") as copying:
        sent = copying.read(1000)
        inode = Path(copying.name).stat().st_ino
        assert Path(fetch.resolve(url, opener=opener, cache=tmp_path)).stat().st_ino != inode
        assert sent + copying.read() == body
    assert sorted(p.name for p in (tmp_path / "url").iterdir()) == [NAME, f"{NAME}.sha256"]


@pytest.mark.parametrize(
    ("url", "repo"),
    [
        ("git@github.com:acme/uqf.git", "acme/uqf"),
        ("https://github.com/acme/uqf.git", "acme/uqf"),
        ("https://github.com/acme/uqf", "acme/uqf"),
        ("https://gitlab.com/acme/uqf.git", None),
    ],
)
def test_the_release_repository_defaults_to_origin(tmp_path, url, repo):
    import subprocess

    subprocess.run(["git", "init", "-q", str(tmp_path)], check=True)
    subprocess.run(["git", "-C", str(tmp_path), "remote", "add", "origin", url], check=True)
    assert fetch.origin_repo(tmp_path) == repo
