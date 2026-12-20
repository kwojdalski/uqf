"""UQS-5 to UQS-8: a secret in a `=>` or `:=` assignment, a URL password holding
`@`, an IPC password holding `,` and a `--password VALUE` flag are all masked whole."""

from __future__ import annotations

import pytest

from uqs.stack.redact import redact


@pytest.mark.parametrize(
    ("text", "secret"),
    [
        ('{"password" => "hunter2"}', "hunter2"),
        ("password := hunter2", "hunter2"),
        ("postgres://u:p@ss@host/db", "p@ss"),
        ("postgres://u:p@ss@host/db", "ss@host"),
        ("conn host:5010:user:pa,ss and more", "pa,ss"),
        ("conn host:5010:user:pa,ss and more", ",ss"),
        ("run --password hunter2 now", "hunter2"),
        ("run --api-key hunter2", "hunter2"),
        ('run --token "hunter 2"', "hunter"),
    ],
)
def test_no_part_of_the_secret_survives(text, secret):
    assert secret not in redact(text)
    assert "<redacted>" in redact(text)


def test_a_url_password_with_no_user_is_masked_as_q_masks_it():
    """redis://:secret@host: .qetl.source.redact masks it, so this rule must too."""
    out = redact("connect redis://:s3cret@cache:6379/0 failed")
    assert out == "connect redis://:<redacted>@cache:6379/0 failed"


def test_a_list_of_addresses_keeps_each_address():
    out = redact("a:1:u:p1,b:2:u:p2")
    assert "p1" not in out and "p2" not in out and out.count("<redacted>") == 2


def test_a_flag_without_a_secret_name_is_left_alone():
    assert redact("run --port 5010 --name hunter2") == "run --port 5010 --name hunter2"
