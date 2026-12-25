"""Every `--dry-run` changes nothing, and says so the same way (#1880).

`start --dry-run` used to bootstrap the data directory - 30 MB of process.csv,
database.q, access lists and HDB columns - because the start lines came from
`torq.sh print`, which ran after `bootstrap()`. `uqs --target prod start
--dry-run` then ran that on a server without asking, because --target treats
any dry run as harmless (cli/common/target_confirm.py). Each dry run had its own last
line too, or none.

So this walks every command that may change state and takes `--dry-run`, runs
it in a copy of the repository against an empty data root and HOME
(dry_run_support), and holds it to both promises: no file under any of the
three is created, removed or modified, and a dry run that succeeds ends with
`safety.dry_run_note()`. A refusal changes nothing either, but it proves
nothing about the code past it - a write placed after an early refusal would
pass - so the arguments are chosen to get as far into each dry run as a
fixture can, and a case may refuse only as REFUSES says: with the reason it
names, where nothing in a sandbox gets further (#3205).

A new command that changes state and takes --dry-run fails
`test_every_dry_run_is_walked` until it has a case here.
"""

from __future__ import annotations

import shutil
import tempfile
from collections.abc import Callable
from dataclasses import dataclass
from functools import cache
from pathlib import Path

import pytest
from dry_run_support import Sandbox, changes, copy_repo, snapshot
from rich.text import Text
from test_cli_conventions import LEAVES

from uqs.cli.common.safety import Effect, dry_run_note, nothing_to_do_note
from uqs.cli.common.target_confirm import changes_the_server, effect_of, trait_of

pytestmark = pytest.mark.xdist_group("dry_run_tree")

NOTE = Text.from_markup(dry_run_note()).plain
#: The note of a command whose dry run is its default: "... Run it again with --apply".
APPLY_NOTE = Text.from_markup(dry_run_note("with --apply")).plain.rstrip(".")
#: The note of a dry run whose plan is empty, which has nothing to run again (ERRMSG3-6).
NOTHING_NOTE = Text.from_markup(nothing_to_do_note()).plain

#: The commands whose dry run starts a process - the worker, to fetch and
#: transform every window (#1732) - so `uqs --target` asks before it:
#: those marked `dry_run_starts` (cli/common/safety.py, #1893). It no
#: longer bootstraps the data directory to do so (#1902): here, on an empty
#: data root, it refuses and changes nothing, like every other case.
STARTS_A_PROCESS = {path for path, cmd in LEAVES.items() if trait_of(cmd.command, "dry_run_starts")}

#: Whose dry run prints its report as the JSON document a program reads: deploy
#: keeps stdout for that, so the note is stderr's last line instead (#1902).
JSON_REPORT = {"deploy prune", "deploy rollback"}


def _uqs(*args: str) -> Callable[[Sandbox], None]:
    def run(sb: Sandbox) -> None:
        done = sb.uqs(*args)
        assert done.returncode == 0, (args, done.stdout, done.stderr)

    return run


def _hdb(runtime_dir: str) -> Callable[[Sandbox], None]:
    """A data directory holding the starter pack's sample HDB."""

    def run(sb: Sandbox) -> None:
        shutil.copytree(
            sb.repo / "lib" / "torq-finance-starter-pack" / "hdb", sb.data / runtime_dir / "hdb"
        )

    return run


def _status(sb: Sandbox) -> None:
    (sb.data / "uqs" / "status").mkdir(parents=True)


def _targets(sb: Sandbox) -> None:
    """Two targets: the file refuses a removal that would leave it empty."""
    _uqs("target", "add", "t0", "--ssh", "u@h", "--dest", "/opt/w")(sb)
    _uqs("target", "add", "t1", "--ssh", "u@h", "--dest", "/opt/x", "--label", "tier=uat")(sb)


def _git_checkout(sb: Sandbox) -> None:
    """The copy as a git checkout of one commit: a release names its revision (#3229)."""
    import subprocess

    ident = ["-c", "user.name=dry-run", "-c", "user.email=dry-run@example.invalid"]
    # Background maintenance makes and removes .git/objects/maintenance.lock mid-snapshot.
    for args in (
        ["init", "-q"],
        ["config", "gc.auto", "0"],
        ["config", "maintenance.auto", "false"],
        ["add", "-A"],
        [*ident, "commit", "-q", "-m", "the copy"],
    ):
        subprocess.run(["git", *args], cwd=sb.repo, check=True, capture_output=True)


def _target_nowhere(sb: Sandbox) -> None:
    """One target, t1, on a host that does not resolve: its commands get as far as ssh."""
    _uqs("target", "add", "t1", "--ssh", f"u@{NOWHERE}", "--dest", "/opt/x")(sb)


def _odbc_home(sb: Sandbox) -> None:
    """A private ODBC home under HOME with two versions installed, the newer
    current, and an approved package for this machine beside it."""
    import hashlib

    from uqs.stack import odbc_home

    home = sb.home / "odbc"
    for version in ("drv-1", "drv-2"):
        (home / "versions" / version).mkdir(parents=True)
    (home / "previous").symlink_to("versions/drv-1")
    (home / "current").symlink_to("versions/drv-2")
    package = sb.home / "drv-3.tar.gz"
    package.write_bytes(b"an approved package")
    digest = hashlib.sha256(package.read_bytes()).hexdigest()
    (home / odbc_home.APPROVED).write_text(
        f"name,version,platform,sha256\ndrv,3,{odbc_home.host_platform()},{digest}\n"
    )
    (sb.home / "qhome").mkdir()


def _preset(sb: Sandbox) -> None:
    """One saved preset, under the sandbox's data root (#3491)."""
    _uqs("preset", "add", "p1", "--", "job", "list")(sb)


def _cron_entry(sb: Sandbox) -> None:
    """One saved `uqs cron` entry, under the sandbox's data root."""
    _uqs("cron", "add", "e1", "--cron", "0 6 * * *", "--", "job", "run", "demo_deals_feed",
         "--once")(sb)  # fmt: skip


@dataclass(frozen=True)
class Case:
    command: str
    args: tuple[str, ...]
    #: what the sandbox holds first; run before the "before" snapshot
    setup: Callable[[Sandbox], None] | None = None
    #: the setup writes into the repository, so it gets a copy of its own
    own_copy: bool = False
    #: root options, before the command
    root: tuple[str, ...] = ()
    #: after --dry-run: what follows a `--` the command passes on
    after: tuple[str, ...] = ()

    @property
    def dry_by_default(self) -> bool:
        """Writes only with --apply (#1854): its dry run is the command alone."""
        return self.command in _dry_by_default_commands()

    @property
    def argv(self) -> list[str]:
        dry = [] if self.dry_by_default else ["--dry-run"]
        return [*self.root, *self.command.split(), *self.args, *dry, *self.after]

    def argv_in(self, sb: Sandbox) -> list[str]:
        """argv with `{home}` naming the sandbox's HOME, for a file a setup put there."""
        return [a.replace("{home}", str(sb.home)) for a in self.argv]


NOWHERE = "nosuchhost.invalid"
#: A base port no stack listens on. `data compress` asks housekeeping1 what a run
#: would do, and without this it asks whichever stack this machine is running: the
#: answer then describes the sandbox's HDB through someone else's process.
NO_STACK = ("--base-port", "39000")

CASES = [
    Case("start", ("rdb1",)),
    Case("start", ()),
    Case("restart", ("rdb1",)),
    Case("stop", ("rdb1",)),
    Case("clean", ()),
    Case("clean", (), _hdb("uqs")),
    Case("config set", ("rdb1", "localtime=0")),
    Case(
        "config unset",
        ("rdb1", "localtime"),
        _uqs("config", "set", "rdb1", "localtime=0"),
        own_copy=True,
    ),  # fmt: skip
    Case("config sources stub", ("demo_deals",)),
    # `--dry-run` lands after `--`, in the scheduled command, which add refuses
    Case(
        "cron add", ("e1", "--cron", "0 6 * * *", "--", "job", "run", "demo_deals_feed", "--once")
    ),  # fmt: skip
    # and before it, where it is add's own
    Case(
        "cron add",
        ("e1", "--cron", "0 6 * * *"),
        after=("--", "job", "run", "demo_deals_feed", "--once"),
    ),  # fmt: skip
    Case("cron install", (), _cron_entry),
    Case("cron remove", ("e1",), _cron_entry),
    Case("cron run", ("e1",), _cron_entry),
    Case("exec", ()),  # a verb after it would make `--target` ask: the words do not parse
    Case("preset add", ("p1",), after=("--", "job", "list")),
    Case("preset remove", ("p1",), _preset),
    Case("preset run", ("p1",), _preset),
    Case("connector start", ("kafka",)),
    Case("connector stop", ("kafka",)),
    Case("connector restart", ("kafka",)),
    Case(
        "data migrate", ("--table", "quote", "--date", "2015-01-07", "--cast", "bid"), _hdb("uqs")
    ),
    # the --apply commands' defaults (#2235): each a dry run
    Case("data check", (), _hdb("uqs")),
    Case("data alter", ("--table", "quote", "--rename", "bid:bid2"), _hdb("uqs")),
    Case("data sym compact", (), _hdb("uqs")),
    Case("data compress", NO_STACK, _hdb("uqs")),
    # every input named, so no running plant is asked and the plan is printed
    Case(
        "data replay",
        (
            "--tplogdir",
            "lib/torq/tests/merge/tplogreplay/testlogs",
            "--schema-file",
            "lib/torq-finance-starter-pack/database.q",
            "--hdb",
            "lib/torq-finance-starter-pack/hdb",
            *NO_STACK,
        ),
    ),  # fmt: skip
    Case("data seed", ("--from-runtime", "torq", "--date", "2015-01-07"), _hdb("uqs-torq")),
    Case(
        "data sample",
        ("--into-hdb", "/tmp/uqs-dry-run-2812", "--date", "2015-01-07", "--table", "quote"),
        _hdb("uqs"),
    ),
    Case("deploy build", (), _git_checkout, own_copy=True),
    Case("deploy component build", ("torq",)),
    Case("deploy prune", ("--keep", "1", "--ssh", NOWHERE, "--dest", "/opt/x")),
    Case(
        "deploy push",
        ("nosuch.tar.gz", "--ssh", NOWHERE, "--dest", "/opt/x", "--profile", "essential"),
    ),  # fmt: skip
    Case("deploy rollback", ("--ssh", NOWHERE, "--dest", "/opt/x")),
    Case("job backfill", ("demo_deals_backfill", "--source-version", "v1", "--date", "2026-09-13")),
    Case("job attachment add", ("a1", "demo_deals_feed", *NO_STACK)),
    Case("job run", ("demo_deals_feed", "--once")),
    Case("job attachment remove", ("nosuch",)),
    Case("job attachment contract approve", ("nosuch.json", "--attachment", "nosuch")),
    Case("job checkpoint remove", ("demo_deals_backfill",)),
    Case("job install", ("sidecars/kafka_example",)),
    Case("job new", ("probe_job",)),
    Case(
        "job receiver start",
        ("--attachment", "nosuch", "--listen-port", "7999", "--contract", "c1"),
    ),
    Case("job receiver stop", ("--attachment", "nosuch")),
    Case(
        "job receiver import",
        ("--attachment", "nosuch", "--contract", "c1", "--spool", "{home}/spool"),
    ),
    Case("job remove", ("probe_job",), _uqs("job", "new", "probe_job"), own_copy=True),
    Case("job runs upgrade", (), _status),
    Case("job runs stop", ("demo_deals_backfill", "--attachment", "nosuch")),
    Case("table apply", ("--table", "quote", "--experimental", *NO_STACK)),
    Case("runtime prepare", ()),
    Case("runtime prepare", (), root=("--runtime", "crypto")),
    Case(
        "setup odbc install",
        ("{home}/drv-3.tar.gz", "--odbc-home", "{home}/odbc", "--q-home", "{home}/qhome"),
        _odbc_home,
    ),  # fmt: skip
    Case("setup odbc rollback", ("--odbc-home", "{home}/odbc"), _odbc_home),
    Case("target add", ("t1", "--ssh", "u@h", "--dest", "/opt/x")),
    Case("target adopt", ("t1", "--ssh", NOWHERE, "--dest", "/opt/x")),
    Case(
        "target config restore",
        ("t1", "20261104T000000000Z-00000000"),
        _target_nowhere,
        own_copy=True,
    ),  # fmt: skip
    Case(
        "target config push",
        ("t1", "README.md", "--api", f"http://{NOWHERE}"),
        _target_nowhere,
        own_copy=True,
    ),  # fmt: skip
    Case("target edit", ()),
    Case("target remove", ("t1",), _targets, own_copy=True),
    Case("target rename", ("t1", "t2"), _targets, own_copy=True),
    Case("target revert", ("last",), _targets, own_copy=True),
    Case("target set", ("t1", "dest=/opt/y"), _targets, own_copy=True),
    Case("target unset", ("t1", "labels.tier"), _targets, own_copy=True),
]


#: The cases that refuse, by id, each with text its refusal must carry. Every
#: other case must succeed. Each is here because what lies past the refusal is
#: something a sandbox cannot hold: a server over ssh, a running stack, a saved
#: attachment, a built release.
REFUSES: dict[str, str] = {
    # --dry-run after `--` belongs to the scheduled command, which add refuses
    "cron add e1 --cron 0 6 * * * -- job run demo_deals_feed --once":
        "--dry-run is not for a scheduled command",
    # a check exits 1 on what it finds: the sample HDB lacks this tree's tables
    "data check": "partition(s) are missing declared tables",
    # TorQ's .cmp runs in housekeeping1, which no sandbox runs
    "data compress --base-port 39000": "housekeeping1 (port 39011) is not answering",
    # past inspection.refuse_push (#2032): no release is built here
    "deploy push nosuch.tar.gz --ssh nosuchhost.invalid --dest /opt/x --profile essential":
        "FAILED at artifact: no artifact at nosuch.tar.gz",
    # the deploy lock is read over ssh first
    "deploy prune --keep 1 --ssh nosuchhost.invalid --dest /opt/x": "FAILED at lock",
    "deploy rollback --ssh nosuchhost.invalid --dest /opt/x": "FAILED at lock",
    "target adopt t1 --ssh nosuchhost.invalid --dest /opt/x": "could not reach target t1",
    "target config restore t1 20261104T000000000Z-00000000": "could not reach target t1",
    "target config push t1 README.md --api http://nosuchhost.invalid": "did not answer",
    # the plan asks the plant first, and no stack answers on this port
    "table apply --table quote --experimental --base-port 39000": "did not answer",
    # a backfill rehearses against a bootstrapped, running fleet
    "job backfill demo_deals_backfill --source-version v1 --date 2026-09-13":
        "is not bootstrapped, and a rehearsal writes nothing to set it up",
    # the whole plan is printed; the target stack's discovery does not answer
    "job attachment add a1 demo_deals_feed --base-port 39000":
        "blocked: attaching would refuse this stack",
    # an attachment is saved only by an add that reached a running stack
    "job attachment remove nosuch": "no attachment 'nosuch'",
    "job attachment contract approve nosuch.json --attachment nosuch":
        "cannot read nosuch.json",
    "job receiver start --attachment nosuch --listen-port 7999 --contract c1":
        "no attachment 'nosuch'",
    "job receiver stop --attachment nosuch": "no attachment 'nosuch'",
    "job receiver import --attachment nosuch --contract c1 --spool {home}/spool":
        "no attachment 'nosuch'",
    "job runs stop demo_deals_backfill --attachment nosuch":
        "demo_deals_backfill has no running backfill into nosuch",
}  # fmt: skip


def _id(case: Case) -> str:
    # --dry-run is named only where it is not last: two cases differ by its place
    placed = ("--dry-run", *case.after) if case.after else ()
    return " ".join([*case.root, case.command, *case.args, *placed])


@cache
def _dry_by_default_commands() -> frozenset[str]:
    """The commands that write only with --apply (#1854): changes-state, and
    confirms-on-server - `data replay` and `data seed` wrote by default until
    #2235, so each --apply command's default is walked here, whatever its mark."""
    return frozenset(
        path
        for path, c in LEAVES.items()
        if c.option("--apply") is not None and effect_of(c.command) is not Effect.READ_ONLY
    )


def _dry_run_commands() -> set[str]:
    return {
        path
        for path, c in LEAVES.items()
        if c.option("--dry-run") is not None and effect_of(c.command) is Effect.CHANGES_STATE
    } | _dry_by_default_commands()


def test_every_dry_run_is_walked():
    walked = {c.command for c in CASES}
    missing = _dry_run_commands() - walked
    stale = walked - _dry_run_commands()
    assert not missing, f"give each a Case: {sorted(missing)}"
    assert not stale, f"no longer a changes-state command with --dry-run: {sorted(stale)}"


def test_every_listed_refusal_is_a_case():
    assert set(REFUSES) <= {_id(c) for c in CASES}, set(REFUSES) - {_id(c) for c in CASES}


@pytest.fixture(scope="session")
def shared_repo(tmp_path_factory) -> Path:
    return copy_repo(tmp_path_factory.mktemp("dry-run-repo") / "repo")


@cache
def _outcome(case: Case, shared: Path) -> tuple[int, str, str, list[str]]:
    """Run `case` once (both tests read it): its exit code, stdout, stderr
    and every change it made."""
    root = Path(tempfile.mkdtemp(prefix="dry-run-"))
    repo = copy_repo(root / "repo") if case.own_copy else shared
    (root / "data").mkdir()
    (root / "home").mkdir()
    sb = Sandbox(repo, root / "data", root / "home")
    if case.setup is not None:
        case.setup(sb)
    before = snapshot(*sb.roots)
    done = sb.uqs(*case.argv_in(sb))
    found = changes(before, snapshot(*sb.roots))
    shutil.rmtree(root, ignore_errors=True)
    return done.returncode, done.stdout, done.stderr, found


@pytest.mark.parametrize("case", CASES, ids=_id)
def test_a_dry_run_changes_nothing(case, shared_repo):
    code, out, err, found = _outcome(case, shared_repo)
    assert not found, (
        f"`uqs {' '.join(case.argv)}` (exit {code}) changed {len(found)} path(s):\n"
        + "\n".join(found[:20])
        + f"\n--- stdout\n{out[-2000:]}\n--- stderr\n{err[-2000:]}"
    )


@pytest.mark.parametrize("case", CASES, ids=_id)
@pytest.mark.needs_kx_os
def test_a_dry_run_ends_with_the_note(case, shared_repo):
    code, out, err, _ = _outcome(case, shared_repo)
    refusal = REFUSES.get(_id(case))
    if code != 0:
        # a refusal changes nothing, and so proves nothing about what lies past it
        assert refusal is not None, (
            f"`uqs {' '.join(case.argv)}` refused (exit {code}) - give it arguments that get "
            f"further, or list it in REFUSES with why:\n--- stdout\n{out[-2000:]}\n"
            f"--- stderr\n{err[-2000:]}"
        )
        assert refusal in out + err, (
            f"refused, but not as REFUSES says:\n{out[-2000:]}{err[-2000:]}"
        )
        return
    assert refusal is None, f"`uqs {' '.join(case.argv)}` no longer refuses: drop it from REFUSES"
    if case.command in JSON_REPORT:
        lines = [line.rstrip() for line in err.splitlines() if line.strip()]
        assert lines and lines[-1] == NOTE, f"stderr:\n{err}"
        return
    lines = [line.rstrip() for line in out.splitlines() if line.strip()]
    if case.dry_by_default:  # its note names --apply, how to act on it (#1854)
        assert lines and lines[-1].startswith(APPLY_NOTE), f"stdout:\n{out}\n--- stderr\n{err}"
        return
    assert lines and lines[-1] in (NOTE, NOTHING_NOTE), f"stdout:\n{out}\n--- stderr\n{err[-2000:]}"


@pytest.mark.parametrize("case", CASES, ids=_id)
def test_target_sends_a_dry_run_unasked_only_once_it_is_walked_here(case):
    """`uqs --target` sends a dry run without asking (cli/common/target_confirm.py):
    sound only for a dry run this file shows writes nothing. A backfill's
    still starts a process, so it asks."""
    assert changes_the_server(case.argv) is (case.command in STARTS_A_PROCESS)
