from __future__ import annotations

import csv
from pathlib import Path

import pytest

from uqf_frontend.config import Settings
from uqf_frontend.stack import DEFAULT_BASE_PORT, GATEWAY_PORT_OFFSET

UQF_ROOT = Path(__file__).resolve().parents[3]

#: The vendored process table the stack's gateway1 row comes from. uqs copies
#: it into the data directory and overlays it, but never moves gateway1.
VENDORED_PROCESS_CSV = UQF_ROOT / "lib" / "torq-finance-starter-pack" / "appconfig" / "process.csv"


def test_defaults_point_at_the_local_gateway():
    s = Settings()
    assert s.host == "localhost"
    assert s.max_rows > 0


def test_the_default_port_is_the_gateways_not_another_processes():
    """THE regression. The default was 6052, which is rdb1 - so every
    routed query and every ops view failed against a stack started with
    defaults, while /health reported up. Stated against process.csv's own
    arithmetic rather than the literal 6057, so a base-port change cannot
    make this test agree with a wrong answer.
    """
    s = Settings()
    assert s.port == s.base_port + GATEWAY_PORT_OFFSET
    assert s.port == 6057


def test_the_gateway_offset_is_the_one_process_csv_declares():
    """GATEWAY_PORT_OFFSET restates `{KDBBASEPORT}+7` from the vendored
    process.csv. The test above checks the arithmetic against itself; this one
    checks the 7 against the row, so a vendor upgrade that moved gateway1 fails
    here instead of sending every routed query to whatever took port 6057.
    """
    with VENDORED_PROCESS_CSV.open(newline="") as f:
        rows = {r["procname"]: r for r in csv.DictReader(f)}
    assert rows["gateway1"]["port"] == f"{{KDBBASEPORT}}+{GATEWAY_PORT_OFFSET}"


def test_the_default_base_port_is_the_one_uqs_starts_the_stack_on():
    """Two packages, one base port. The frontend does not import uqs at
    module level, so the number is written in both; this is what keeps them
    the same."""
    from uqs.model.registry import DEFAULT_BASE_PORT as UQS_BASE_PORT

    assert DEFAULT_BASE_PORT == UQS_BASE_PORT


def test_env_overrides_are_read(monkeypatch):
    monkeypatch.setenv("UQF_FRONTEND_MAX_ROWS", "250")
    assert Settings.from_env().max_rows == 250


def test_a_malformed_numeric_setting_fails_loudly(monkeypatch):
    """Refuse to start rather than start misconfigured - the posture the q side
    takes on the q side.
    """
    monkeypatch.setenv("UQF_FRONTEND_MAX_ROWS", "not-a-number")
    with pytest.raises(ValueError, match="must be an integer"):
        Settings.from_env()


@pytest.mark.parametrize(
    ("var", "raw"),
    [
        ("UQF_FRONTEND_TIMEOUT_SECONDS", "-1"),
        ("UQF_FRONTEND_CAPTURE_INTERVAL_SECONDS", "0"),
    ],
)
def test_an_out_of_range_timeout_or_capture_interval_is_refused_by_name(monkeypatch, var, raw):
    """A negative timeout failed every gateway call later as an unsigned
    conversion (served as transient, so the browser polled forever), and a
    zero interval failed inside create_app naming no variable."""
    monkeypatch.setenv(var, raw)
    with pytest.raises(ValueError, match=f"{var} must be .*, got {raw}$"):
        Settings.from_env()


def test_a_zero_timeout_still_means_wait_forever(monkeypatch):
    monkeypatch.setenv("UQF_FRONTEND_TIMEOUT_SECONDS", "0")
    assert Settings.from_env().timeout == 0


@pytest.mark.parametrize(
    ("var", "raw", "said"),
    [
        ("UQF_FRONTEND_ACTIVITY_RETENTION_DAYS", "5000", "must be 1 to 3,650, got 5000"),
        ("UQF_FRONTEND_ACTIVITY_MAX_KEPT", "0", "must be 1 to 10,000,000, got 0"),
        (
            "UQF_FRONTEND_ACTIVITY_INTERACTIONS_MAX_KEPT",
            "20000000",
            "must be 1 to 10,000,000, got 20000000",
        ),
        ("UQF_FRONTEND_ACTIVITY_DEBUG_RETENTION_DAYS", "-1", "must be 1 to 3,650, got -1"),
        ("UQF_FRONTEND_MAX_ROWS", "0", "must be at least 1, got 0"),
    ],
)
def test_a_bound_the_server_could_not_serve_refuses_to_start_naming_it(monkeypatch, var, raw, said):
    """An activity bound past what the Settings view's form allows started the
    server and then failed every GET /settings with a 500; max_rows=0 failed
    building a route, naming no variable (FRONTPY-1). Refused at startup,
    by name."""
    monkeypatch.setenv(var, raw)
    with pytest.raises(ValueError, match=f"{var} {said}"):
        Settings.from_env()


@pytest.mark.parametrize(
    "kw",
    [
        {"inspection_mode": True, "inspection_user": "ro"},
        {"user": "svc"},
    ],
)
def test_a_login_without_a_password_still_reaches_uqs(kw):
    """A login with no password is the one the gateway connection uses; uqs
    used to get none, and so logged /compare and the tunnel check in as its
    own admin/admin (FRONTPY-17)."""
    settings = Settings(**kw)
    user = kw.get("inspection_user") or kw["user"]
    assert settings.uqs_login == {"user": user, "passwd": ""}
    assert Settings().uqs_login == {}


def test_empty_env_value_falls_back_to_the_default(monkeypatch):
    monkeypatch.setenv("UQF_FRONTEND_TIMEOUT_SECONDS", "")
    assert Settings.from_env().timeout == Settings().timeout


def test_credentials_are_not_in_the_default_settings():
    """Credentials come from the server environment, never a default
    baked into the package.
    """
    s = Settings()
    assert s.user == "" and s.passwd == ""


# ------------------------------------------------- the write switch


def test_writes_are_off_when_the_variable_is_unset(monkeypatch):
    """The security default. A deployment that was never configured cannot
    be made to change anything."""
    monkeypatch.delenv("UQF_FRONTEND_ENABLE_WRITES", raising=False)
    assert Settings.from_env().enable_writes is False


@pytest.mark.parametrize("raw", ["1", "true", "TRUE", "yes", "on", " True "])
def test_the_recognised_truthy_spellings_enable_writes(monkeypatch, raw):
    monkeypatch.setenv("UQF_FRONTEND_ENABLE_WRITES", raw)
    assert Settings.from_env().enable_writes is True


@pytest.mark.parametrize("raw", ["0", "false", "no", "off", ""])
def test_the_recognised_falsy_spellings_leave_writes_off(monkeypatch, raw):
    monkeypatch.setenv("UQF_FRONTEND_ENABLE_WRITES", raw)
    assert Settings.from_env().enable_writes is False


def test_an_unrecognised_value_refuses_to_start(monkeypatch):
    """`ENABLE_WRITES=fasle` typed at 2am must not read as "writes are off,
    all is well". For a security switch, silently defaulting is the wrong
    failure - the value is quoted back and the server does not start."""
    monkeypatch.setenv("UQF_FRONTEND_ENABLE_WRITES", "fasle")
    with pytest.raises(ValueError, match="fasle"):
        Settings.from_env()


def test_the_write_token_and_allowed_hosts_come_from_the_environment(monkeypatch):
    monkeypatch.setenv("UQF_FRONTEND_WRITE_TOKEN", "tok")
    monkeypatch.setenv("UQF_FRONTEND_ALLOWED_HOSTS", " Desk.Local , 10.0.0.5 ,")
    s = Settings.from_env()
    assert s.write_token == "tok"
    assert s.allowed_hosts == ("desk.local", "10.0.0.5")


def test_an_allowed_host_with_a_port_or_brackets_matches_its_host_header(monkeypatch):
    """FRONTPY3-5: the Host header is compared without its port or brackets,
    and the entries were kept whole - so `uqf.internal:8000` and `[::1]` could
    never match, and every request was refused."""
    from uqf_frontend.write_guard import host_refusal

    monkeypatch.setenv("UQF_FRONTEND_ALLOWED_HOSTS", "uqf.internal:8000, [::1], [::2]:8000")
    s = Settings.from_env()
    assert s.allowed_hosts == ("uqf.internal", "::1", "::2")
    for header in ("uqf.internal:8000", "uqf.internal", "[::1]:8000", "[::2]"):
        assert host_refusal(s, header) is None, header


def test_no_write_token_by_default_and_loopback_hosts(monkeypatch):
    """No secret baked into the package, for the same reason as `user`."""
    monkeypatch.delenv("UQF_FRONTEND_WRITE_TOKEN", raising=False)
    monkeypatch.delenv("UQF_FRONTEND_ALLOWED_HOSTS", raising=False)
    s = Settings.from_env()
    assert s.write_token == ""
    assert s.allowed_hosts == ("localhost", "127.0.0.1", "::1")


def test_the_capture_retention_is_read_and_bounded(monkeypatch):
    """GROWTH3-12: the usage archive's rotated days kept, 30 unless set."""
    import pytest

    from uqf_frontend.config import Settings

    monkeypatch.delenv("UQF_FRONTEND_CAPTURE_RETENTION_DAYS", raising=False)
    assert Settings.from_env().capture_retention_days == 30
    monkeypatch.setenv("UQF_FRONTEND_CAPTURE_RETENTION_DAYS", "3")
    assert Settings.from_env().capture_retention_days == 3
    monkeypatch.setenv("UQF_FRONTEND_CAPTURE_RETENTION_DAYS", "0")
    with pytest.raises(ValueError, match="UQF_FRONTEND_CAPTURE_RETENTION_DAYS must be 1 to 3650"):
        Settings.from_env()
