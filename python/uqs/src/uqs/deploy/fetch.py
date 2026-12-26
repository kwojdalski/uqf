"""A release artifact by URL or by GitHub release tag, for `uqs deploy push` (#872).

.github/workflows/release.yml builds artifacts in CI, after the same checks
as every push, and attaches each one's .tar.gz, .sha256 and .manifest.json to
a GitHub Release. So a server runs exactly what CI built and tested, never
something built on whichever laptop ran `uqs deploy build`.

`push` takes, as its ARTIFACT:

  - a local path, as before;
  - a URL to the .tar.gz: it and the .sha256 beside it are downloaded;
  - a release tag, e.g. v1.4.0: the release's assets are listed through the
    GitHub API (--release-repo, else this checkout's origin) and its one
    artifact downloaded - or, when it carries more than one (the plain and
    the --q-version 4.0 build), refused naming each, to be given by URL.

Downloads land in a cache directory of their own, whole and matching the
published .sha256 or not at all, and the archive is then checked exactly as a
local one is (deploy.artifact.read_artifact): against the .sha256 beside it,
and every member against the manifest, before preflight. A
token in GH_TOKEN or GITHUB_TOKEN is sent for a private repository, and never
printed.
"""

from __future__ import annotations

import hashlib
import http.client
import json
import os
import re
import subprocess
import urllib.request
from collections.abc import Callable
from pathlib import Path
from urllib.parse import urlparse

from uqs import state
from uqs.deploy.config import DeployError
from uqs.logger import get_logger

log = get_logger()

#: How an artifact's archive is named on a release.
ARCHIVE = re.compile(r"uqf-[0-9TZ]+-[0-9a-f]{12}\.tar\.gz")
#: A git tag, as `push` reads one: not a path and not a URL.
TAG = re.compile(r"[A-Za-z0-9][A-Za-z0-9._/-]*")
#: owner/name on GitHub, as --release-repo takes it.
REPO = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
API = "https://api.github.com"
#: A release asset's API URL: the one a token can download a PRIVATE repository's asset by
#: (asked for as application/octet-stream); its browser_download_url answers a token 404.
ASSET = re.compile(r"/repos/[^/]+/[^/]+/releases/assets/\d+")
TIMEOUT = 60

#: url -> bytes. urllib by default; a test passes its own.
Opener = Callable[[str], bytes]


def _cache() -> Path:
    base = os.environ.get("XDG_CACHE_HOME") or str(Path.home() / ".cache")
    return Path(base) / "uqf" / "releases"


def _token() -> str | None:
    return os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")


class _DropAuthOnHostChange(urllib.request.HTTPRedirectHandler):
    """Follow a redirect, without the token when it leaves the host (#1656), and
    never from https to anything else.

    urllib copies every header but the content ones to the redirected request,
    Authorization included, whatever its host: a release asset's download
    redirects to a separate asset host, which must not be handed GH_TOKEN."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):  # noqa: PLR0913
        # off https, the token and the archive (and the .sha256 it is checked by) go in clear
        if urlparse(req.full_url).scheme == "https" and urlparse(newurl).scheme != "https":
            raise DeployError(
                "artifact", f"{req.full_url} redirects to {newurl}, which is not https"
            )
        new = super().redirect_request(req, fp, code, msg, headers, newurl)
        if new is not None and urlparse(newurl).netloc != urlparse(req.full_url).netloc:
            new.remove_header("Authorization")
        return new


_OPENER = urllib.request.build_opener(_DropAuthOnHostChange)


#: The hosts GH_TOKEN is sent to: GitHub's own, by exact name (#2580).
TOKEN_HOSTS = frozenset({"api.github.com", "github.com"})


def http_get(url: str) -> bytes:
    headers = {"User-Agent": "uqs-deploy"}
    parsed = urlparse(url)
    if parsed.hostname == "api.github.com":
        binary = ASSET.fullmatch(parsed.path)
        headers["Accept"] = "application/octet-stream" if binary else "application/vnd.github+json"
    token = _token()
    # by parsed host, never by prefix: https://api.github.com.example.net/
    # starts with API too
    if token and parsed.scheme == "https" and parsed.hostname in TOKEN_HOSTS:
        headers["Authorization"] = f"Bearer {token}"
    try:
        with _OPENER.open(urllib.request.Request(url, headers=headers), timeout=TIMEOUT) as r:  # noqa: S310 - https only, checked by the caller
            return r.read()
    except (OSError, http.client.HTTPException) as exc:  # IncompleteRead: dropped mid-body
        raise DeployError("artifact", f"could not download {url}: {exc}") from None


def origin_repo(root: Path) -> str | None:
    """owner/name of this checkout's origin on GitHub, or None."""
    try:
        url = subprocess.run(
            ["git", "-C", str(root), "config", "--get", "remote.origin.url"],
            capture_output=True, text=True, errors="replace", check=False, timeout=10,
        ).stdout.strip()  # fmt: skip
    except OSError, subprocess.TimeoutExpired:
        return None
    found = re.search(r"github\.com[:/]([^/]+/[^/]+?)(?:\.git)?$", url)
    return found.group(1) if found else None


def _download(url: str, opener: Opener, dest: Path, assets: tuple[str, str] | None = None) -> Path:
    """`url`'s archive and its .sha256 into `dest`; `assets`, for a release tag, is the
    archive's name and its .sha256's URL, which an API asset URL does not spell."""
    name, sha = assets or (url.rsplit("/", 1)[-1], f"{url}.sha256")
    if not ARCHIVE.fullmatch(name):
        raise DeployError("artifact", f"{url} does not name an artifact (uqf-<release>.tar.gz)")
    dest.mkdir(parents=True, exist_ok=True)
    archive = dest / name
    # read whole, checked and renamed in: another push may be copying the cached one to its server
    body, published = opener(url), opener(sha)
    digest = hashlib.sha256(body).hexdigest()
    if published.decode(errors="replace").split()[:1] != [digest]:
        raise DeployError("artifact", f"{name} does not match {name}.sha256: it is {digest}")
    state.write_atomic(archive, body)
    # the published checksum, beside the archive, where read_artifact checks it again
    state.write_atomic(f"{archive}.sha256", published)
    log.info("downloaded {} and its .sha256 into {}", name, dest)
    return archive


def _tag_assets(tag: str, repo: str, opener: Opener) -> tuple[str, str, str]:
    """The release's one archive: its name, its API URL and its .sha256's API URL."""
    try:
        body = json.loads(opener(f"{API}/repos/{repo}/releases/tags/{tag}"))
        found = {a["name"]: a for a in body.get("assets", [])}
        urls = [a["browser_download_url"] for n, a in found.items() if ARCHIVE.fullmatch(n)]
    except ValueError, AttributeError, KeyError, TypeError:
        # a proxy's HTML page, a JSON array, an asset with no download URL
        raise DeployError(
            "artifact", f"release {tag}: GitHub answered something that is not a release"
        ) from None
    if not urls:
        raise DeployError("artifact", f"release {tag} of {repo} carries no uqf artifact")
    if len(urls) > 1:
        raise DeployError(
            "artifact",
            f"release {tag} of {repo} carries {len(urls)} artifacts - give the one to deploy "
            "by URL: " + ", ".join(urls),
        )
    name = urls[0].rsplit("/", 1)[-1]
    if f"{name}.sha256" not in found:
        raise DeployError(
            "artifact", f"release {tag} of {repo} carries {name} but no {name}.sha256"
        )
    try:
        return name, found[name]["url"], found[f"{name}.sha256"]["url"]
    except KeyError, TypeError:
        raise DeployError("artifact", f"release {tag}: an asset with no API URL") from None


def resolve(
    artifact: str,
    *,
    repo: str | None = None,
    root: Path | None = None,
    opener: Opener = http_get,
    cache: Path | None = None,
) -> str:
    """A local path to `artifact`: as given when it is one, else downloaded
    from a URL or a release tag. The download is checked by load_artifact."""
    if Path(artifact).exists():
        return artifact
    cache = cache or _cache()
    if artifact.startswith("https://"):
        return str(_download(artifact, opener, cache / "url"))
    if artifact.startswith(("http://", "file:", "ftp:")):
        raise DeployError("artifact", f"{artifact}: only an https:// URL is downloaded")
    if artifact.endswith(".tar.gz") or not TAG.fullmatch(artifact):
        raise DeployError("artifact", f"no artifact at {artifact}")
    repo = repo or (origin_repo(root) if root else None)
    if not repo or not REPO.fullmatch(repo):
        raise DeployError(
            "artifact",
            f"{artifact} is not a file, so it is read as a release tag - but no GitHub "
            "repository is known: pass --release-repo OWNER/NAME",
        )
    name, url, sha = _tag_assets(artifact, repo, opener)
    where = cache / re.sub(r"[^A-Za-z0-9._-]", "_", artifact)
    return str(_download(url, opener, where, (name, sha)))
