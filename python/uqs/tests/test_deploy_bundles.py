"""`uqs deploy push --jobs/--live` and `uqs deploy check`'s bundle checks (#800),
with no server: a fake remote answers each script by a marker it contains.
"""

from __future__ import annotations

import io
import json
import os
import random
import subprocess
import sys
from pathlib import Path

import deploy_support as capture
import pytest
from typer.main import get_group

from uqs.cli.deploy import deploy_policy
from uqs.cli.deploy.deploy import deploy_app
from uqs.cli.deploy.deploy_connection import config_options
from uqs.deploy import artifact, payload, verify
from uqs.deploy import build as release_build
from uqs.deploy.config import Config, DeployError, make_config
from uqs.deploy.selection import Selection, verify_command

ROOT = Path(__file__).resolve().parents[3]


_CLI = get_group(deploy_app)


def parse_args(argv: list[str]) -> Config:
    """The Config `uqs deploy push` makes of `argv`: parsed by the command's
    own options, checked by the make_config it calls."""
    params = _CLI.commands["push"].make_context("push", list(argv)).params
    # TARGETs (and the old --target) are resolved by targets.configs, not make_config
    params.pop("target", None)
    params.pop("target_names", None)
    params |= deploy_policy.bypasses(params.pop("override"), params.pop("reason"))
    # an option left unset (None) takes make_config's default, as push does (#1892)
    return make_config(**{k: v for k, v in config_options(params).items() if v is not None})


ARGS = ["--ssh", "uqf-server", "--dest", "/opt/uqf", "--profile", "essential"]
SERVER = "os=Linux\narch=x86_64\npython=3.14\nqhome=/opt/kx\nqcmd=/opt/kx/bin/q\ndata=present\n"

BUNDLES = {
    "piggybank": {
        "version": "1.4.0",
        "revision": {"commit": "feedfacecafebeef0000", "dirty": False},
        "tables": ["piggy_tape"],
        "jobs": [
            {"kind": "source", "file": "piggy.q"},
            {"kind": "worker", "name": "piggy_backfill", "procname": "piggy_backfill1"},
            {
                "kind": "streaming",
                "name": "piggy_spread",
                "procname": "piggy_spread1",
                "needs": ["fxfeed1", "piggy_spread1"],
            },
        ],
    },
    "marketwarehouse": {
        "version": "0.9.1",
        "revision": None,
        "tables": ["mw_quote"],
        "jobs": [
            {
                "kind": "streaming",
                "name": "mw_quotes",
                "procname": "mw_quotes1",
                "needs": ["mw_quotes1"],
            }
        ],
    },
}


def _done(stdout: str = "", rc: int = 0, stderr: str = "") -> subprocess.CompletedProcess:
    return subprocess.CompletedProcess([], rc, stdout=stdout, stderr=stderr)


class FakeRemote:
    def __init__(self, rules: dict[str, subprocess.CompletedProcess]):
        self.rules = rules
        self.scripts: list[tuple[str, str]] = []

    def run(self, script: str, timeout: int, stage: str, as_login: bool = False):
        self.scripts.append((stage, script))
        for marker, result in self.rules.items():
            if marker in script:
                return result
        return capture.profile_answer(script) or _done()

    def put(self, local: Path, remote_path: str, timeout: int, stage: str) -> None:
        pass

    def stage(self, name: str) -> list[str]:
        return [s for st, s in self.scripts if st == name]


def _verified(passed: bool, reason: str = "") -> subprocess.CompletedProcess:
    body = {"passed": passed, "reason": reason, "processes": [{"process": "rdb1", "ok": passed}]}
    marker = verify.OK_MARKER if passed else verify.FAILED_MARKER
    return _done(json.dumps(body) + "\n" + marker + "\n", rc=0 if passed else 1)


def _artifact(tmp_path: Path, bundles: dict | None = BUNDLES) -> Path:
    root = tmp_path / "tree"
    files = ["pyproject.toml", "src/init.q"]
    for f in files:
        (root / f).parent.mkdir(parents=True, exist_ok=True)
        (root / f).write_text(f"content of {f}\n")
    py = tmp_path / "py"
    (py / "wheels").mkdir(parents=True)
    (py / "requirements.txt").write_text("rich==15.0.0 --hash=sha256:00\n")
    (py / "wheels" / "uqs-0.1.0-py3-none-any.whl").write_bytes(b"uqs")
    art = release_build.build_artifact(
        root,
        tmp_path / "dist",
        rid="20261007T000000Z-0123456789ab",
        rev="0123456789abcdef",
        dirty=False,
        files=files,
        target=artifact.Target(os="linux", arch="x86_64", python="3.14"),
        python_dir=py,
        bundles=bundles,
    )
    return art.path


_HEALTHY = {
    "uv python find": _done(SERVER),
    "deploy/smoke.q": _done("DEPLOY_SMOKE_OK\n"),
    # a server with no HDB yet: nothing for the release's `uqs data check` to judge (#870)
    "uqs data check": _done('{"hdb": "/data/hdb", "present": false}\n'),
    "--ports-free": _done(json.dumps({"busy": {}}) + "\n" + verify.OK_MARKER + "\n"),
    "uqs deploy verify --profile": _verified(True),
}


def _deploy(tmp_path, *args, rules=None, bundles=BUNDLES):
    # the test's own rules first: the first marker a script contains decides
    merged = dict(rules or {})
    for marker, result in _HEALTHY.items():
        merged.setdefault(marker, result)
    remote = FakeRemote(merged)
    out = io.StringIO()
    cfg = parse_args([str(_artifact(tmp_path, bundles)), *ARGS, *args])
    code = capture.deploy(cfg, remote, out=out)
    return code, remote, out.getvalue()


# ------------------------------------------------------------- selection


def test_no_job_is_started_unless_selected(tmp_path):
    code, remote, out = _deploy(tmp_path)
    assert code == 0
    (start,) = remote.stage("start")
    assert start.rstrip().endswith(".venv/bin/uqs start --profile essential")
    report = json.loads(out)
    assert report["jobs"] == [] and report["extra_processes"] == []
    assert set(report["bundles"]) == {"piggybank", "marketwarehouse"}


def test_selected_jobs_start_with_their_dependency_closure(tmp_path):
    code, remote, out = _deploy(tmp_path, "--jobs", "piggy_spread,mw_quotes")
    assert code == 0
    (start,) = remote.stage("start")
    assert "uqs start --profile essential piggy_spread1 fxfeed1 mw_quotes1" in start
    (ports,) = remote.stage("ports")
    assert "--ports-free --proc piggy_spread1 --proc fxfeed1 --proc mw_quotes1" in ports
    assert "--ports-free --procs piggy_spread1,fxfeed1,mw_quotes1" in ports  # an older release
    (check,) = remote.stage("verify")
    assert "--proc piggy_spread1 --proc fxfeed1 --proc mw_quotes1" in check
    assert "--procs piggy_spread1,fxfeed1,mw_quotes1" in check
    assert "--table mw_quote --table piggy_tape" in check
    assert "--tables mw_quote,piggy_tape" in check  # an older release
    report = json.loads(out)
    assert report["jobs"] == ["piggy_spread", "mw_quotes"]
    assert report["extra_processes"] == ["piggy_spread1", "fxfeed1", "mw_quotes1"]


def test_a_worker_is_never_run_by_a_deployment(tmp_path):
    with pytest.raises(DeployError, match="bounded worker.*uqs job backfill piggy_backfill"):
        _deploy(tmp_path, "--jobs", "piggy_backfill")


def test_an_unknown_job_is_refused_naming_the_choices(tmp_path):
    with pytest.raises(DeployError, match="mw_quotes, piggy_spread"):
        _deploy(tmp_path, "--jobs", "piggy_typo")


def test_jobs_need_an_artifact_with_bundles(tmp_path):
    with pytest.raises(DeployError, match="carries no bundle"):
        _deploy(tmp_path, "--jobs", "piggy_spread", bundles=None)


def test_an_artifact_without_bundles_deploys_as_before(tmp_path):
    code, remote, out = _deploy(tmp_path, bundles=None)
    assert code == 0
    (check,) = remote.stage("verify")
    assert "--proc" not in check and "--tables" not in check and "--live" not in check
    assert json.loads(out)["bundles"] == {}


def test_a_bad_job_name_is_refused():
    with pytest.raises(DeployError, match="not a job name"):
        parse_args(["a", *ARGS, "--jobs", "x;rm -rf /"])


def test_the_dry_run_reports_the_resolved_processes(tmp_path):
    code, remote, out = _deploy(tmp_path, "--dry-run", "--jobs", "piggy_spread")
    assert code == 0 and [st for st, _ in remote.scripts] == ["preflight"]
    assert "bundle: piggybank 1.4.0 (feedfacecafe)" in out
    assert "bundle: marketwarehouse 0.9.1 (no revision)" in out
    assert "jobs: piggy_spread -> beside the profile: piggy_spread1 fxfeed1" in out
    assert "workers installed, never run: piggy_backfill" in out
    assert "uqs start --profile essential piggy_spread1 fxfeed1" in out


# ------------------------------------------------------------------ live


def test_live_requires_live_sources_on_the_server_and_in_verification(tmp_path):
    code, remote, _ = _deploy(tmp_path, "--live")
    assert code == 0
    (prepare,) = remote.stage("prepare")
    assert "export UQF_LIVE_SOURCES_REQUIRED=1" in prepare
    (check,) = remote.stage("verify")
    assert check.rstrip().endswith(" --live; fi")


def test_without_live_nothing_is_required(tmp_path):
    _, remote, _ = _deploy(tmp_path)
    (prepare,) = remote.stage("prepare")
    assert "UQF_LIVE_SOURCES_REQUIRED" not in prepare


# -------------------------------------------------------------- rollback


def test_a_failed_upgrade_restores_the_previous_sidecar_processes(tmp_path):
    previous = json.dumps(
        {
            "profile": "fx",
            "processes": [{"process": "rdb1"}, {"process": "piggy_spread1"}],
            "extra_processes": ["piggy_spread1"],
        }
    )
    rules = {
        "uv python find": _done(SERVER + "current=OLD\n"),
        "deploy-report.json\n": _done(previous),
        "readlink": _done("current=OLD\n"),
        "uqs deploy verify --profile essential": _verified(False, "no answer from mw_quotes1"),
        "uqs deploy verify --profile fx": _verified(True),
    }
    code, remote, out = _deploy(tmp_path, "--restart", "--jobs", "mw_quotes", rules=rules)
    assert code == 1
    rollback = remote.stage("rollback")
    assert any("uqs start --profile fx piggy_spread1" in s for s in rollback)
    assert any("--profile fx" in s and "--proc piggy_spread1" in s for s in rollback)
    assert "restarted and verified release OLD" in json.loads(out)["rollback"]


# ---------------------------------------------------------- the verifier


def _query(answers):
    def query(expr, port):
        for key, value in answers.items():
            if key in expr:
                return value(port) if callable(value) else value
        raise AssertionError(expr)

    return query


def _answers(missing="`symbol$()", live=True):
    names = {6000: "stp1", 6001: "piggy_spread1"}
    return {
        verify.IDENTITY_EXPR: lambda port: names[port],
        "fwd_simple": verify.LIBRARY_EXPECTED,
        "verify_all": True,
        "live_required": live,
        "except tables[]": missing,
    }


def test_the_verifier_checks_bundle_tables_on_the_plant():
    expected = {"stp1": 6000, "piggy_spread1": 6001}
    passed, _, why = verify.verify(
        expected, {"piggy_spread1"}, _query(_answers()), 1, tables=["piggy_tape"]
    )
    assert passed, why
    passed, _, why = verify.verify(
        expected, {"piggy_spread1"}, _query(_answers(missing=",`piggy_tape")), 1,
        tables=["piggy_tape"],
    )  # fmt: skip
    assert not passed and "piggy_tape" in why


def test_tables_without_the_plant_started_fail():
    passed, _, why = verify.verify(
        {"piggy_spread1": 6001}, {"piggy_spread1"}, _query(_answers()), 1, tables=["t"]
    )
    assert not passed and "stp1" in why


def test_live_verification_fails_a_process_that_would_read_a_fixture():
    expected = {"piggy_spread1": 6001}
    passed, results, _ = verify.verify(
        expected, {"piggy_spread1"}, _query(_answers(live=False)), 1, live=True
    )
    assert not passed and "live-sources" in results[0].error
    passed, _, why = verify.verify(expected, {"piggy_spread1"}, _query(_answers()), 1, live=True)
    assert passed, why


def test_the_missing_tables_query_is_a_symbol_list():
    assert verify.missing_tables_expr(["a", "b"]) == "-3!((),`a`b) except tables[]"
    assert verify.missing_tables("`symbol$()") == ""
    assert verify.missing_tables(",`b") == ",`b"


# --------------------------------------------------------------- secrets


def test_server_secrets_are_sourced_never_shipped_and_must_be_private(tmp_path):
    _, remote, _ = _deploy(tmp_path, "--live")
    (prepare,) = remote.stage("prepare")
    secrets = "/opt/uqf/shared/config/secrets.env"
    # deploy.env loads them on the server, exporting each for the processes
    assert f"if [ -f {secrets} ]; then _uqf_env=$(python3 -c " in prepare
    # a file others may read is refused before anything runs
    assert f"find -L {secrets} -perm /077" in prepare
    # sources.csv is the server's, linked in like gateway_users.csv
    assert "/opt/uqf/shared/config/scripts/torqconfig/sources.csv" in prepare
    # and so are its process.csv values, such as a site column's (#1191)
    assert "/opt/uqf/shared/config/python/uqs/process_overrides.csv" in prepare


def _secrets_line(tmp_path) -> str:
    _, remote, _ = _deploy(tmp_path, "--live")
    (prepare,) = remote.stage("prepare")
    secrets = "/opt/uqf/shared/config/secrets.env"
    start = prepare.index(f"if [ -f {secrets} ]; then _uqf_env=")
    return prepare[start : prepare.index("; fi\n", start) + 4]


def _read_secrets(tmp_path, text: str, *names: str) -> subprocess.CompletedProcess:
    """deploy.env's secrets line, sourced as the remote steps do (set -euo pipefail)."""
    mine = tmp_path / "secrets.env"
    mine.write_text(text)
    line = _secrets_line(tmp_path).replace("/opt/uqf/shared/config/secrets.env", str(mine))
    (tmp_path / "env.sh").write_text(line + "\n")
    shown = " ".join(f'"${{{n}-unset}}"' for n in names)
    script = f'set -euo pipefail; . "{tmp_path}/env.sh"; printf "%s|" {shown}'
    return subprocess.run(["bash", "-c", script], capture_output=True, text=True)


def test_secrets_env_is_read_as_data_never_run_as_shell(tmp_path):
    """A credential holding `$$`, a backtick or a space reached the processes rewritten:
    deploy.env sourced secrets.env as shell, which expanded, ran and split it."""
    text = (
        "# a comment\n"
        "\n"
        "  # an indented comment\n"
        "A='svc:pa$$w0rd'\n"
        "B='correct horse & `id -un`'\n"
        "C=x=y\n"
        "export D=exported\n"
        "   E=indented   \n"
        'F="feed:pw"\n'
        "G='single $quoted'\n"
        "H=value # a comment\n"
        'I="quoted # kept" # dropped\n'
        "J=pa#ss\n"
        """L="it's"\n"""
        "M='CORP\\svc'\n"
        "K="
    )
    done = _read_secrets(tmp_path, text, *"ABCDEFGHIJKLM")
    assert done.returncode == 0, done.stderr
    assert done.stdout.split("|")[:-1] == [
        "svc:pa$$w0rd", "correct horse & `id -un`", "x=y", "exported", "indented",
        "feed:pw", "single $quoted", "value", "quoted # kept", "pa#ss", "", "it's", "CORP\\svc",
    ]  # fmt: skip


@pytest.mark.parametrize(
    "line, why",
    [("not an assignment", "line 2: not a NAME=VALUE line"),
     ('A="unclosed', "line 2: A's value does not read the same"),
     ("A='x' trailing", "line 2: A's value does not read the same")],
)  # fmt: skip
def test_a_secrets_line_that_is_not_name_value_is_refused_by_number(tmp_path, line, why):
    done = _read_secrets(tmp_path, f"OK=1\n{line}\n", "OK")
    assert done.returncode != 0 and why in done.stderr, done.stderr
    assert "unclosed" not in done.stderr and "trailing" not in done.stderr, "no value shown"
    (tmp_path / "again").mkdir()
    _, remote, _ = _deploy(tmp_path / "again", "--live")
    (prepare,) = remote.stage("prepare")
    assert "secrets.env check >/dev/null || exit 1; fi" in prepare, "prepare refuses it first"


def test_overrides_config_set_wrote_into_the_current_release_survive_the_next_push(tmp_path):
    """#3353: `uqs --target T config set` before shared/config held the file
    wrote it into the current release, and the next push installed a release
    without it - a site column such as taskset_no gone without a word. prepare
    seeds shared/config from it; a file the new release ships is never seeded."""
    from uqs.deploy.config import shared_config_lines

    dest = tmp_path / "uqf"
    old, new = dest / "releases" / "A", dest / "releases" / "B"
    overrides, sources = "python/uqs/process_overrides.csv", "scripts/torqconfig/sources.csv"
    for rel in (overrides, sources):
        (old / rel).parent.mkdir(parents=True, exist_ok=True)
        (old / rel).write_text(f"site's own {rel}\n")
    (new / sources).parent.mkdir(parents=True)
    (new / sources).write_text("shipped\n")
    (dest / "current").symlink_to(old)
    shared = dest / "shared" / "config"
    lines = shared_config_lines(str(shared), str(dest / "current"))
    subprocess.run(["bash", "-ec", "\n".join(lines)], cwd=new, check=True)
    assert (new / overrides).is_symlink() and (shared / overrides).is_file()
    assert (new / overrides).read_text() == f"site's own {overrides}\n"
    assert not (shared / sources).exists() and (new / sources).read_text() == "shipped\n"
    # once seeded, shared/config is the copy every later release links
    (shared / overrides).write_text("edited through the link\n")
    (dest / "current").unlink()
    (dest / "current").symlink_to(new)
    third = dest / "releases" / "C"
    third.mkdir()
    subprocess.run(["bash", "-ec", "\n".join(lines)], cwd=third, check=True)
    assert (third / overrides).read_text() == "edited through the link\n"


def test_an_env_file_in_a_bundle_never_reaches_an_artifact():
    assert payload.is_excluded("src/etl/streaming/.env")
    assert payload.is_excluded("python/uqs/.env.local")
    assert payload.is_excluded("scripts/torqconfig/secrets.env")
    assert payload.is_excluded("python/uqs/process_overrides.csv")


def test_a_release_verifies_itself_with_uqs_deploy_check_or_verify():
    """#1648: a release from before #835 (scripts/deploy_verify.py) is no
    longer asked for. #1733: `deploy check`, or `deploy verify` on a release
    from before it - a rollback's target. #1857: `--verify-timeout` and one
    `--proc` per process on a release whose --help shows them, else the
    `--deadline` and comma-joined `--procs` an older one takes."""
    sel = Selection(processes=["piggy_spread1", "fxfeed1"], tables=["piggy_tape"])
    command = verify_command("fx", sel, True, timeout=60)
    new = (
        "--profile fx --verify-timeout 60 --proc piggy_spread1 --proc fxfeed1 "
        "--table piggy_tape --live"
    )
    old = "--profile fx --deadline 60 --procs piggy_spread1,fxfeed1 --tables piggy_tape --live"
    assert command == (
        "if uqs_help=$(.venv/bin/uqs deploy check --help 2>/dev/null); "
        'then case "$uqs_help" in '
        f"*'--table '*) .venv/bin/uqs deploy check {new} ;; "
        f"*) .venv/bin/uqs deploy check {old} ;; esac; "
        f"else .venv/bin/uqs deploy verify {old}; fi"
    )
    assert "deploy_verify.py" not in command


#: A fake release's `.venv/bin/uqs`: `--help` prints its `help` text and then
#: enough more that a reader leaving early breaks the pipe, and any other call
#: prints its own argv, so the test sees which branch the script ran.
_FAKE_UQS = """#!/usr/bin/env bash
if [ "$2" = "check" ] && [ "$3" = "--help" ]; then
  [ -n "$HAS_CHECK" ] || exit 2
  printf '%s\\n' "$HELP"
  head -c 1048576 /dev/zero | tr '\\0' 'x'
  echo
  exit 0
fi
echo "RAN $*"
"""


@pytest.mark.parametrize(
    ("help_text", "has_check", "ran"),
    [
        (" --proc TEXT  --table TEXT  --verify-timeout INTEGER", "1", "--verify-timeout 60 --proc"),
        (" --procs TEXT  --tables TEXT  --deadline INTEGER", "1", "check --profile fx --deadline"),
        ("", "", "verify --profile fx --deadline"),
    ],
)
def test_the_verify_command_picks_the_release_spelling_under_pipefail(
    tmp_path, help_text, has_check, ran
):
    """#3322: the script runs under `set -euo pipefail`. Piping --help to
    `grep -q` broke the pipe once grep matched, so a current release was sent
    the removed `--deadline`. The real command, run by bash against a fake
    release whose help is long, takes the branch its help names."""
    uqs = tmp_path / ".venv" / "bin" / "uqs"
    uqs.parent.mkdir(parents=True)
    uqs.write_text(_FAKE_UQS)
    uqs.chmod(0o755)
    command = verify_command("fx", Selection(processes=["tap1"]), False, timeout=60)
    r = subprocess.run(
        ["bash", "-c", "set -euo pipefail\n" + command],
        cwd=tmp_path,
        env={"PATH": "/usr/bin:/bin", "HELP": help_text, "HAS_CHECK": has_check},
        capture_output=True,
        text=True,
        timeout=60,
    )
    assert r.returncode == 0, r.stderr
    assert r.stdout.startswith("RAN "), r.stdout[:200]
    assert ran in r.stdout


#: The reader a release installed before this one has in its deploy.env: quotes only
#: around the whole value, everything else as it stands.
LITERAL_READER = r"""
import re, shlex, sys
assign = re.compile(r"(?:export[ \t]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)")
out = []
with open(sys.argv[1], encoding="utf-8") as fh:
    for raw in fh:
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        name, value = assign.fullmatch(line).groups()
        if value[:1] in ("'", '"'):
            end = value.find(value[0], 1)
            rest = value[end + 1:].strip() if end > 0 else ""
            if end < 0 or (rest and not rest.startswith("#")):
                sys.exit(1)
            value = value[1:end]
        else:
            value = re.sub(r"\s+#.*$", "", value).rstrip()
        out.append("export %s=%s" % (name, shlex.quote(value)))
print("\n".join(out))
"""


def _three_readings(
    tmp_path, lines: list[str]
) -> list[tuple[bytes | None, bytes | None, bytes | None, str]]:
    """Each line, read by an installed release, by a shell and by this program: the value
    of A, or None where it is refused or the shell complains; then what this one said."""
    from uqs.deploy.secrets_env import CHECK, SECRETS_PY

    found = []
    env = {"PATH": "/nonexistent", "HOME": "/home/svc", "LC_ALL": "en_US.UTF-8"}
    for line in lines:
        (tmp_path / "s").write_text(line + "\n")
        by_program = []
        for program in (LITERAL_READER, SECRETS_PY):
            out = subprocess.run([sys.executable, "-c", program, str(tmp_path / "s"), CHECK],
                                 capture_output=True)  # fmt: skip
            script = out.stdout + b'\nprintf %s "$A"'
            value = subprocess.run(["/bin/bash", "-c", script], capture_output=True)
            by_program.append(value.stdout if out.returncode == 0 else None)
            said = out.stderr.decode()
        sourced = subprocess.run(["/bin/bash", "-c", '. "$1"; printf %s "$A"', "_",
                                  str(tmp_path / "s")], env=env, cwd=tmp_path,
                                 capture_output=True)  # fmt: skip
        ran = sourced.returncode == 0 and not sourced.stderr
        found.append((by_program[0], sourced.stdout if ran else None, by_program[1], said))
    return found


def test_a_value_the_installed_readers_give_differently_is_refused(tmp_path):
    """A secrets.env right for one release was a wrong password for the next, unsaid: so
    what this one reads, a shell and an installed release both read the same."""
    known = [
        r"A=CORP\svc:pw", 'A=pa"ss"wd', r'A="x\\y"', r'A="p\$x"', r"A=p\$x", r"A=a\ b", "A=$HOME/x",
        "A=a B=2", "A=a;", "A=a;B=2", "A=~/x", "A=a:~", "A='it'\\''s'", "A=`x`", 'A="$HOME"',
        "A=a>b", 'export A="a" B=2', "A=$'x'", "A=pa$$wd",
    ]  # fmt: skip
    r = random.Random(1225)
    alphabet = ["a", "b", "x", "\\", "$", "`", "'", '"', " ", "#", ";", "~", "=", "!", "*", "é",
                "%", "&", "|", "(", "{", ",", "}", ">", "<", "/", ":", "[", "-", "\t"]  # fmt: skip
    lines = []
    for _ in range(150):
        value = "".join(r.choice(alphabet) for _ in range(r.randint(1, 6)))
        around = r.choice(["", "", "'", '"'])
        lines.append(
            f"{r.choice(['', 'export '])}A={around}{value}{around}{r.choice(['', ' # c'])}"
        )
    readings = _three_readings(tmp_path, known + lines)
    for line, (literal, shell, ours, said) in zip(known + lines, readings, strict=True):
        if ours is None:
            assert "line 1: A's value" in said, (line, said)
            assert line.split("A=", 1)[1] not in said.split("line 1: ")[1] or len(line) < 9
            assert literal != shell or shell is None, line
        else:
            assert ours == literal == shell, line
    assert all(ours is None for _, _, ours, _ in readings[: len(known)])
    assert sum(ours is not None for _, _, ours, _ in readings) > 25, "and the rest still works"


def test_a_line_edited_after_the_push_never_stops_the_release_s_commands(tmp_path):
    """deploy.env refused it, so `uqs --target` could not even stop the release. It reads
    what the installed reader before it did, and warns."""
    warned = {r"A=CORP\svc": r"CORP\svc", "A=a$b": "a$b", "A=two words": "two words",
              "A=x;y": "x;y", 'A=pa"ss"wd': 'pa"ss"wd'}  # fmt: skip
    for i, (line, value) in enumerate({**warned, "A='good'": "good"}.items()):
        (here := tmp_path / str(i)).mkdir()
        done = _read_secrets(here, f"OK=1\n{line}\n", "A")
        assert (done.returncode, done.stdout) == (0, value + "|"), (line, done.stderr)
        assert ("line 2: warning, read as it stands: A's value" in done.stderr) is (line in warned)
        assert value not in done.stderr
    unread = _read_secrets(tmp_path, 'A="unclosed\n', "A")
    assert unread.returncode != 0 and "unclosed" not in unread.stderr


def test_deploy_env_reads_any_line_as_the_installed_reader_does(tmp_path):
    from uqs.deploy.secrets_env import SECRETS_PY

    r = random.Random(7)
    lines = ["A=" + "".join(r.choice("ab\\$`'\" #;~=&|(") for _ in range(6)) for _ in range(150)]
    for line in lines:
        (tmp_path / "s").write_text(line + "\n")
        old, new = (
            subprocess.run([sys.executable, "-c", program, str(tmp_path / "s")],
                           capture_output=True, text=True)
            for program in (LITERAL_READER, SECRETS_PY)
        )  # fmt: skip
        assert (old.returncode, old.stdout) == (new.returncode, new.stdout), (line, new.stderr)


def test_a_secret_every_release_reads_the_same_is_read(tmp_path):
    spelled = ["A=plain-1.2_3/x:y=z@h%+,", "A='CORP\\\\svc'", "A='p$x `y` \"z\" ;&|'",
               """A="it's" # c""", 'A="two words"', "export A=x", "A=",
               "A='~/x'", "A=~nosuchuser:x", "A=a$", "A=100%*?"]  # fmt: skip
    for line, (literal, shell, ours, said) in zip(
        spelled, _three_readings(tmp_path, spelled), strict=True
    ):
        assert ours is not None and ours == literal == shell, (line, said)


@pytest.mark.parametrize("locale", ["C", "en_US.ISO8859-1", "en_US.UTF-8"])
def test_a_secret_s_bytes_reach_the_processes_in_any_locale(tmp_path, monkeypatch, locale):
    """python3 wrote them in the locale's encoding, or died on them."""
    from uqs.deploy.secrets_env import SECRETS_PY

    value = b"p\xc3\xa0\xe9\xa0z"  # UTF-8, then bytes that are not
    (tmp_path / "s").write_bytes(b"A=" + value + b"\n")
    script = 'o=$(python3 -c "$1" "$2") && eval "$o" && printf %s "$A"'
    done = subprocess.run(["bash", "-c", script, "_", SECRETS_PY, str(tmp_path / "s")],
                          capture_output=True, env={**os.environ, "LC_ALL": locale})  # fmt: skip
    assert (done.returncode, done.stdout) == (0, value), done.stderr
