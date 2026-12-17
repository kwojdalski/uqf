"""`timefmt.timestamp` at the edges of datetime's range (U11)."""

from __future__ import annotations

import pytest

from uqs.timefmt import timestamp


@pytest.mark.parametrize("text", ["0001-01-01T00:00:00", "9999-12-31T23:59:59"])
def test_a_naive_time_at_the_range_edge_comes_back_unchanged_not_raised(text):
    assert (timestamp(text, naive="local") or "").startswith(text)
