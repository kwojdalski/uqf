"""A rollback writes the target's previous_release record before `current` moves."""

from __future__ import annotations

from test_deploy_rollback import OLD, _roll, _server


def test_the_previous_release_is_recorded_before_current_moves():
    remote = _server()
    code, _ = _roll(remote)
    assert code == 0
    assert remote.index("rolled_back_from") < remote.index(f"ln -sfn releases/{OLD}")
