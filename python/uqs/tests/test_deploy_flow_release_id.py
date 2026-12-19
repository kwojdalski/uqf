"""A manifest's release is checked against the release-id shape before a path or a
shell line is built from it (a hand-made artifact named it `../../victim`)."""

from __future__ import annotations

import hashlib
import io
import json
import tarfile
from pathlib import Path

import pytest
from test_deploy import _artifact

from uqs.deploy import artifact


def forge(good: Path, rid: str) -> Path:
    """`good` with its manifest's release changed to `rid`, re-pinned by a .sha256."""
    evil = good.with_name("uqf-evil.tar.gz")
    with tarfile.open(good) as src, tarfile.open(evil, "w:gz") as dst:
        for m in src:
            data = (src.extractfile(m) or io.BytesIO()).read()
            if m.name == artifact.MANIFEST:
                data = json.dumps({**json.loads(data), "release": rid}).encode()
                m.size = len(data)
            dst.addfile(m, io.BytesIO(data))
    Path(f"{evil}.sha256").write_text(hashlib.sha256(evil.read_bytes()).hexdigest() + "  x\n")
    return evil


@pytest.mark.parametrize("rid", ["../../victim", "a b", "x;rm", "$(id)", ""])
def test_a_manifest_release_that_is_not_a_release_id_is_refused(tmp_path, rid):
    with pytest.raises(artifact.ReleaseError, match="not a release id"):
        artifact.read_artifact(forge(_artifact(tmp_path), rid))
