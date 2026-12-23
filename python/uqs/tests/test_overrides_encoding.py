"""A hand edit's non-UTF-8 byte in an override file is refused by file, not a traceback."""

import pytest

from uqs.paths import UqsError
from uqs.stack import overrides


def test_a_non_utf8_byte_is_refused_naming_the_file(tmp_path):
    path = tmp_path / "ov.csv"
    path.write_bytes(b"procname,field,value\nstp1,extras,-x caf\xe9\n")
    with pytest.raises(UqsError, match=r"ov\.csv: not UTF-8"):
        overrides.read_file(path)
