"""Fixes of the second hunt's `stack` batch (#3508)."""

from __future__ import annotations

import re

from uqs import paths as stack_paths


def _section(text: str, name: str) -> str:
    return text.split(f"\\d .{name}", 1)[1].split("\n\\d ", 1)[0]


def test_the_stacks_subscribers_resubscribe_to_a_restarted_tickerplant():
    """L03: TorQ's own settings turn AUTORECONNECT off, so after `uqs restart stp1`
    rdb1 and wdb1 stayed unsubscribed for good while `uqs status` showed them up.
    uqf's settings, loaded after TorQ's into every process, turn it on."""
    paths = stack_paths.default_paths()
    torq = (paths.torqhome / "config" / "settings" / "default.q").read_text()
    assert re.search(r"(?m)^AUTORECONNECT:0b", _section(torq, "sub")), (
        "TorQ no longer turns AUTORECONNECT off - the uqf setting may be redundant"
    )
    ours = (paths.repo_root / "scripts" / "torqconfig" / "settings" / "default.q").read_text()
    assert re.search(r"(?m)^AUTORECONNECT:1b", _section(ours, "sub"))
