"""A release artifact's format, and reading one back whole (#778).

One definition of the format, on both sides: `uqs deploy build` writes it
(uqs.deploy.build) and `uqs deploy push` reads it back (read_artifact) before
anything touches a server.

    uqf-<release>.tar.gz          the archive
    uqf-<release>.tar.gz.sha256   its checksum, `sha256sum -c` format
    uqf-<release>.manifest.json   its manifest, readable without opening it
"""

from __future__ import annotations

import hashlib
import json
import posixpath
import re
import tarfile
import zlib
from collections.abc import Iterable
from dataclasses import dataclass
from pathlib import Path

from uqs.interpreter import KDBX, loads_nested_contexts, nested_contexts_problem
from uqs.runtimes import RUNTIMES

FORMAT = 1
MANIFEST = "RELEASE_MANIFEST.json"
RELEASE_DIR = ".release"
REQUIREMENTS = f"{RELEASE_DIR}/requirements.txt"
WHEEL_DIR = f"{RELEASE_DIR}/wheels"
#: How a release is packaged (#1646): its dependencies inside it, as wheels.
PACKAGING_MODE = "offline"
#: The stdlib-only script that installs an unpacked release in place, offline.
INSTALLER = "scripts/deploy/install_release.py"
#: The host contract's tools (docs/guides/deploy.md, "The minimum host
#: contract"): what the push's own server steps run - tar and the gzip it
#: unpacks with, timeout, find, sed, python3 - and what torq.sh runs - its start
#: (awk, grep, pgrep, hostname, nohup, envsubst) and stop (lsof). Preflight
#: checks them on a push (preflight.PREFLIGHT spells the list out; a test holds
#: the two equal), and a release's manifest records them for the installer to
#: check (#1646).
HOST_TOOLS = (
    "bash", "envsubst", "tar", "gzip", "timeout", "python3", "awk", "sed", "grep",
    "pgrep", "lsof", "hostname", "nohup", "find",
)  # fmt: skip

#: The architectures a release can target, and the wheel platform tags pip
#: may take for each, newest glibc baseline first. A pure-Python wheel
#: (py3-none-any) fits every one of them.
PLATFORMS = {
    "x86_64": ("manylinux_2_28_x86_64", "manylinux_2_17_x86_64", "manylinux2014_x86_64"),
    "aarch64": ("manylinux_2_28_aarch64", "manylinux_2_17_aarch64", "manylinux2014_aarch64"),
}

#: A wheel platform tag's glibc floor: manylinux_2_28_x86_64 needs 2.28; the
#: legacy names stand for theirs (PEP 600).
MANYLINUX = re.compile(r"manylinux_(\d+)_(\d+)_")
LEGACY_MANYLINUX = {"manylinux1": (2, 5), "manylinux2010": (2, 12), "manylinux2014": (2, 17)}

#: What `uname -m` may call an architecture, by the name used here.
ARCH_ALIASES = {"amd64": "x86_64", "arm64": "aarch64"}

#: A q licence file (k4.lic, kc.lic, kx.lic): never in any artifact (#1557).
#: A licence is the server's; a bundled q is PeachQ, which needs none.
LICENCE = re.compile(r"\.lic$", re.IGNORECASE)


class ReleaseError(Exception):
    """A release that cannot be built or trusted; `stage` says where."""

    def __init__(self, stage: str, message: str) -> None:
        super().__init__(message)
        self.stage = stage


@dataclass
class Target:
    os: str
    arch: str
    python: str
    q: str | None = None  # the kdb+ the q was converted for (#861); None: as written

    @property
    def platforms(self) -> tuple[str, ...]:
        return PLATFORMS[self.arch]

    def as_dict(self) -> dict:
        return {
            "os": self.os,
            "arch": self.arch,
            "python": self.python,
            "platforms": list(self.platforms),
            **({"q": self.q} if self.q else {}),
        }


def _digest(stream) -> str:
    """The sha256 of a binary stream, read in 1 MiB chunks."""
    h = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1 << 20), b""):
        h.update(chunk)
    return h.hexdigest()


def _sha256(path: Path) -> str:
    with path.open("rb") as f:
        return _digest(f)


@dataclass
class Artifact:
    path: Path
    sha256: str
    manifest: dict
    #: whether a .sha256 sat beside the archive to check it against; an
    #: unpinned one is only deployed with --override allow-unpinned (#1557)
    pinned: bool = True

    @property
    def release(self) -> str:
        return self.manifest["release"]

    @property
    def files(self) -> list[str]:
        return sorted(self.manifest["files"])

    @property
    def app_wheel(self) -> str:
        return self.manifest["python"]["app_wheel"]


def glibc_floor(wheels: Iterable[str]) -> str | None:
    """The glibc a set of wheels needs, from their file names: each wheel needs
    the lowest floor among its platform tags, and the set the highest of those.
    None when no wheel is manylinux - a pure-Python set needs no glibc."""
    floors = []
    for name in wheels:
        tags = name.removesuffix(".whl").split("-")[-1].split(".")
        found = [(int(m[1]), int(m[2])) for t in tags if (m := MANYLINUX.match(t))]
        found += [v for t in tags for k, v in LEGACY_MANYLINUX.items() if t.startswith(f"{k}_")]
        if found:
            floors.append(min(found))
    return "{}.{}".format(*max(floors)) if floors else None


def _unsafe(name: str) -> bool:
    parts = Path(name).parts
    return name.startswith("/") or ".." in parts or not parts


@dataclass
class Checked:
    """An archive checked whole (checked_archive): its sha256, whether a
    .sha256 pinned it, its manifest, and the manifest member's own sha256."""

    sha256: str
    pinned: bool
    manifest: dict
    manifest_sha256: str


#: A release id: build's timestamp and revision. The manifest's is checked against it
#: before a path or a shell line is built from it.
RELEASE_ID = re.compile(r"\d{8}T\d{6}Z-[0-9a-f]{12}")

#: The manifest keys a push reads whole, and the type each must have: a hand-edited
#: or foreign manifest that leaves one out or changes its type failed as a
#: KeyError or a TypeError in the middle of the push (D15).
MANIFEST_SHAPE: dict[str, type] = {
    "release": str,
    "revision": str,
    "dirty": bool,
    "target": dict,
    "python": dict,
    "files": dict,
}


def read_artifact(path: Path, expected_sha256: str | None = None) -> Artifact:
    """A release artifact, checked whole (checked_archive) before anything
    trusts it, and its manifest's format and uqs wheel."""
    c = checked_archive(path, MANIFEST, expected_sha256)
    if c.manifest.get("format") != FORMAT:
        raise ReleaseError(
            "artifact", f"manifest format {c.manifest.get('format')!r}, this deploy reads {FORMAT}"
        )
    for key, kind in MANIFEST_SHAPE.items():
        if not isinstance(c.manifest.get(key), kind):
            what = "missing" if key not in c.manifest else f"not a {kind.__name__}"
            raise ReleaseError(
                "artifact",
                f"the manifest's {key!r} is {what} - was it written by `uqs deploy build`?",
            )
    if not RELEASE_ID.fullmatch(c.manifest["release"]):
        raise ReleaseError(
            "artifact", f"the manifest's release {c.manifest['release']!r} is not a release id"
        )
    if not c.manifest["python"].get("app_wheel"):
        raise ReleaseError("artifact", "the manifest names no uqs wheel")
    return Artifact(path=path, sha256=c.sha256, manifest=c.manifest, pinned=c.pinned)


def checked_archive(path: Path, manifest_name: str, expected_sha256: str | None = None) -> Checked:
    """An archive, checked whole before anything trusts it - a release's, or
    a TorQ or q runtime's (deploy/torq_runtime.py, deploy/q_runtime.py).

    The archive's sha256 must match its .sha256 file when one sits beside it
    (and `expected_sha256` when given); whether one did is `pinned`, for the
    caller's policy to judge. Every member must be a regular file
    at a relative path, listed in the manifest (`manifest_name`, a member)
    with the hash it has; nothing may be missing and nothing extra. A member
    that fails any of these is named - an archive is never half-trusted. A
    licence file (LICENCE) is refused wherever it sits, listed or not.
    """
    if path.is_dir():  # ERRMSG3-14: it exists, so "no artifact at" was false
        raise ReleaseError(
            "artifact", f"{path} is a directory, not an archive - give the .tar.gz built from it"
        )
    if not path.is_file():
        raise ReleaseError("artifact", f"no artifact at {path}")
    digest = _sha256(path)
    sidecar = Path(f"{path}.sha256")
    pinned = sidecar.is_file()
    if pinned:
        recorded = sidecar.read_text().split()[0] if sidecar.read_text().split() else ""
        if recorded != digest:
            raise ReleaseError(
                "artifact", f"{path.name} does not match {sidecar.name}: it is {digest}"
            )
    if expected_sha256 and expected_sha256 != digest:
        raise ReleaseError("artifact", f"{path.name} is {digest}, not {expected_sha256}")
    try:
        tar = tarfile.open(path, "r:gz")
    except (tarfile.TarError, OSError) as exc:
        raise ReleaseError("artifact", f"{path.name} is not a readable tar.gz: {exc}") from None
    seen: dict[str, str] = {}
    spelled: set[str] = set()  # members by their normalized name
    manifest, manifest_sha256 = None, ""
    # The whole read is inside the try: a truncated or flipped archive fails in
    # the middle of a member (EOFError, zlib.error, a tar error), long after the
    # open succeeded, and click reads an EOFError as the user pressing Ctrl-D (D15).
    try:
        with tar:
            for member in tar:
                if _unsafe(member.name):
                    raise ReleaseError("artifact", f"member {member.name!r} is not a relative path")
                if not member.isfile():
                    raise ReleaseError("artifact", f"member {member.name!r} is not a regular file")
                if LICENCE.search(member.name):
                    raise ReleaseError(
                        "artifact",
                        f"member {member.name!r} is a licence file - none is ever shipped",
                    )
                # one spelling per member: `src/./x.q` is `src/x.q`, which extraction would
                # overwrite (UQS2-7)
                name = posixpath.normpath(member.name)
                if name in spelled:
                    raise ReleaseError("artifact", f"member {member.name!r} appears twice")
                spelled.add(name)
                f = tar.extractfile(member)
                assert f is not None  # a regular file always extracts
                if member.name == manifest_name:
                    data = f.read()
                    manifest_sha256 = hashlib.sha256(data).hexdigest()
                    try:
                        manifest = json.loads(data)
                    except ValueError:
                        raise ReleaseError("artifact", f"{manifest_name} is not JSON") from None
                    continue
                seen[member.name] = _digest(f)
    except (EOFError, zlib.error, tarfile.TarError, OSError) as exc:
        raise ReleaseError(
            "artifact", f"{path.name} is not a readable tar.gz: {exc or type(exc).__name__}"
        ) from None
    if not isinstance(manifest, dict):
        raise ReleaseError("artifact", f"{path.name} carries no {manifest_name}")
    listed = manifest.get("files", {})
    if not isinstance(listed, dict):
        raise ReleaseError("artifact", f"{manifest_name}'s files is not a name -> checksum table")
    for name in sorted(set(listed) | set(seen)):
        if name not in seen:
            raise ReleaseError("artifact", f"{name} is in the manifest but not the archive")
        if name not in listed:
            raise ReleaseError("artifact", f"{name} is in the archive but not the manifest")
        if listed[name] != seen[name]:
            raise ReleaseError("artifact", f"{name} does not match its manifest checksum")
    return Checked(sha256=digest, pinned=pinned, manifest=manifest, manifest_sha256=manifest_sha256)


def release_runtime(manifest: dict) -> str:
    """The runtime a release was built for, as its manifest names it. Every
    build since #883 writes it, so a manifest that leaves it out, or names a
    runtime this uqs does not know, is refused rather than guessed (#1648)."""
    runtime = manifest.get("runtime")
    if not runtime:
        raise ReleaseError(
            "artifact",
            "the manifest names no runtime - a release from before #883 is not supported; "
            "rebuild it with `uqs deploy build`",
        )
    if runtime not in RUNTIMES:
        raise ReleaseError(
            "artifact",
            f"the manifest names runtime {runtime!r}, which this uqs does not know "
            f"(known: {', '.join(RUNTIMES)})",
        )
    return runtime


def _older(version: str, than: str) -> bool:
    """Whether kdb+ `version` is older than `than`; False when either says
    nothing comparable - no evidence, no refusal."""
    a, b = (v.strip().split(".")[:2] for v in (version, than))
    if not all(p.isdigit() for p in a + b):
        return False
    # kdb+ 4.0 prints its .z.K as "4": pad to equal width, as meets() does (#2577).
    a, b = a + ["0"] * (2 - len(a)), b + ["0"] * (2 - len(b))
    return tuple(map(int, a)) < tuple(map(int, b))


_REQUIREMENT = re.compile(r"(>=)?\s*([0-9]+(?:\.[0-9]+)*)")


def q_requirement(text: str) -> tuple[str, tuple[int, ...]]:
    """A q_version requirement (#1557): `>=4.1`, a minimum, or `4.1`, exact.
    ("min" | "exact", the version's numbers); ValueError when it is neither."""
    found = _REQUIREMENT.fullmatch(text.strip())
    if not found:
        raise ValueError(f"q_version {text!r} is neither a minimum (>=4.1) nor a version (4.1)")
    kind = "min" if found.group(1) else "exact"
    return kind, tuple(int(p) for p in found.group(2).split("."))


def meets(requirement: str, version: str) -> bool:
    """Whether the q that reported `version` (.z.K) meets `requirement`. A
    version that says nothing comparable meets nothing: it cannot be confirmed."""
    kind, want = q_requirement(requirement)
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", version.strip()):
        return False
    got = tuple(int(p) for p in version.strip().split("."))
    width = max(len(got), len(want))
    got, want = got + (0,) * (width - len(got)), want + (0,) * (width - len(want))
    return got >= want if kind == "min" else got == want


def compatible(target: dict, facts: dict[str, str], *, accept_converted: bool = False) -> list[str]:
    """Why a server cannot run a release built for `target`; empty when it can.

    `facts` are what the server reported: os (uname -s), arch (uname -m),
    glibc (getconf GNU_LIBC_VERSION), python (the major.minor uv finds
    there, or a bundled Python's), qversion (its q's .z.K) and, for a
    bundled q, qimpl. target["glibc"] is the floor the release's wheels set.
    `accept_converted` is --override accept-converted-release: a release converted for
    a newer kdb+ than the server's is then left to its smoke test (#936).
    """
    problems = []
    os_name = facts.get("os", "").lower()
    if os_name != target["os"]:
        problems.append(f"the server runs {facts.get('os') or 'an unknown OS'}, not {target['os']}")
    arch = ARCH_ALIASES.get(facts.get("arch", ""), facts.get("arch", ""))
    if arch != target["arch"]:
        problems.append(
            f"the server is {facts.get('arch') or 'an unknown architecture'}, "
            f"the release is built for {target['arch']}"
        )
    floor = target.get("glibc")
    if floor and (not facts.get("glibc") or _older(facts["glibc"], floor)):
        have = f"glibc {facts['glibc']}" if facts.get("glibc") else "not glibc"
        problems.append(
            f"the server's C library is {have}, and the release's wheels need glibc {floor} "
            "or later"
        )
    version = facts.get("qversion", "")
    # A bundled PeachQ (qimpl) runs only a runtime declared on it, whose q_tree
    # says what it loads (runtimes.Runtime): kdb+'s version rule is not its.
    kdbx = (facts.get("qimpl") or KDBX) == KDBX
    if kdbx and target.get("q") is None and loads_nested_contexts(KDBX, version) is False:
        problems.append(
            nested_contexts_problem(
                "the server's q",
                version,
                "and the release's q is as written: build it with "
                "`uqs deploy build --q-version 4.0`",
            )
        )
    converted_for = target.get("q")
    if converted_for and not accept_converted and _older(version, converted_for):
        problems.append(
            f"the server's q is kdb+ {version}, older than the kdb+ {converted_for} the "
            "release was converted for - deploy with --override accept-converted-release "
            "--reason REASON to start it once its smoke test passes there"
        )
    if facts.get("python") != target["python"]:
        problems.append(
            f"the server's uv finds Python {facts.get('python') or 'none'}, "
            f"the release's wheels are for {target['python']}"
        )
    return problems
