"""UQS2-1: PREFLIGHT's df step reads Available when the filesystem name has a space."""

from __future__ import annotations

import subprocess

from uqs.deploy.preflight import PREFLIGHT


def _disk(tmp_path, df_output):
    (tmp_path / "bin").mkdir()
    fake = tmp_path / "bin" / "df"
    fake.write_text(f"#!/bin/sh\ncat <<'EOF'\n{df_output}\nEOF\n")
    fake.chmod(0o755)
    body = PREFLIGHT[PREFLIGHT.index("disk() {") : PREFLIGHT.index('if [ -L "$current" ]')]
    script = f'PATH="{tmp_path}/bin:$PATH"\ndest={tmp_path}\ndata={tmp_path}\n' + (
        'fail() { echo "$*" >&2; exit 1; }\n' + body
    )
    return subprocess.run(["bash", "-c", script], capture_output=True, text=True, check=False)


def test_a_filesystem_name_with_a_space_still_reads_available(tmp_path):
    out = _disk(
        tmp_path,
        "Filesystem 1024-blocks Used Available Capacity Mounted on\n"
        "my disk 1000 990 10 99% /mnt/big disk",
    )
    assert out.returncode == 0, out.stderr
    assert out.stdout.splitlines()[0] == "disk_dest=10 /mnt/big disk"
