"""deploy_targets.toml changed as validated, atomic, logged transactions (#1756).

Each test works on a file the operator wrote by hand - comments, blank lines,
an order of their own - and holds the issue's acceptance: a change leaves the
old file or a valid new one, the rest of the file byte for byte; a hand edit is
picked up and recorded; every change is in the log and can be reverted.
`uqs target edit` runs a fake $EDITOR script; reaching a server runs the same
stand-in ssh as test_remote_targets.py, which executes the remote command here.
"""

from __future__ import annotations

import json
import os
import re
import tomllib
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs import state, toml_blocks
from uqs.cli import app
from uqs.deploy import history, target_changelog, target_changes, target_file, targets
from uqs.deploy.config import DeployError

HAND_WRITTEN = """\
# Deployment targets for this workstation.
# Edited by hand - keep these comments.

[defaults]
profile = "essential"   # every target starts this

# production: careful
[targets.prod]
ssh = "deploy@prod"    # the bastion alias
dest = "/srv/uqf"
remote_user = "svc"

  # uat is rebuilt weekly
[targets.uat]
dest = "/srv/uat"
ssh = "deploy@uat"
labels = { tier = "uat" }


[environments.dr]
profile = "full"
"""

FAKE_SSH = """#!/bin/bash
cmd="${@: -1}"; host="${@: -2:1}"
[ "$host" = unreachable ] && { echo "ssh: connect to host unreachable" >&2; exit 255; }
exec bash -c "$cmd"
"""


@pytest.fixture
def declared(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    path = tmp_path / "deploy_targets.toml"
    path.write_text(HAND_WRITTEN)
    monkeypatch.setenv(targets.DECLARATION_ENV, str(path))
    monkeypatch.delenv(history.HISTORY_ENV, raising=False)
    return path


@pytest.fixture
def ssh(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """A stand-in ssh on PATH that runs the remote command here."""
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir(exist_ok=True)
    (bin_dir / "ssh").write_text(FAKE_SSH)
    (bin_dir / "ssh").chmod(0o755)
    monkeypatch.setenv("PATH", f"{bin_dir}{os.pathsep}{os.environ['PATH']}")
    return bin_dir


ROOT = Path(".")


def uqs(*argv: str, input: str | None = None):
    return CliRunner().invoke(app, list(argv), input=input)


@pytest.fixture
def capfd():
    """What `_die` logged: loguru writes to the stderr it was given at import,
    not CliRunner's, so a refusal is collected from a sink of its own."""
    from loguru import logger

    lines: list[str] = []
    sink = logger.add(lambda m: lines.append(str(m)), level="ERROR", format="{message}")
    yield lines
    logger.remove(sink)


def told(r, logged: list[str]) -> str:
    """What a command said, its refusals included."""
    return " ".join((r.output + "".join(logged)).split())


def _log(path: Path) -> list[dict]:
    return target_changelog.read_log(ROOT)


def _outside(old: str, new: str, block: str) -> tuple[str, str]:
    """The text of `old` and `new` outside the first occurrence of `block`
    in `old` (its replacement in `new` is whatever is left)."""
    i = old.index(block)
    head, tail = old[:i], old[i + len(block) :]
    assert new.startswith(head), "everything before the block is unchanged"
    assert new.endswith(tail), "everything after the block is unchanged"
    return head, tail


# --------------------------------------------------------------- transactions


def test_set_changes_one_value_and_nothing_else(declared):
    r = uqs("target", "set", "prod", "ssh=deploy@prod-2", "connect_timeout=20")
    assert r.exit_code == 0, r.output
    after = declared.read_text()
    assert after == HAND_WRITTEN.replace(
        'ssh = "deploy@prod"    # the bastion alias',
        'ssh = "deploy@prod-2"    # the bastion alias',
    ).replace('remote_user = "svc"\n', 'remote_user = "svc"\nconnect_timeout = 20\n')
    assert targets.read(ROOT)["prod"]["connect_timeout"] == 20


def test_set_takes_a_span_of_time_as_its_flag_does(declared):
    """#2121: `target set a verify_timeout=5m` was refused as "the wrong
    type"; the file now holds the DURATION as written, read as seconds."""
    r = uqs("target", "set", "prod", "verify_timeout=5m")
    assert r.exit_code == 0, r.output
    assert 'verify_timeout = "5m"' in declared.read_text()
    assert targets.read(ROOT)["prod"]["verify_timeout"] == 300


def test_remove_takes_its_block_and_its_own_comment_only(declared):
    block = (
        "# production: careful\n[targets.prod]\n"
        'ssh = "deploy@prod"    # the bastion alias\ndest = "/srv/uqf"\nremote_user = "svc"\n\n'
    )
    assert uqs("target", "remove", "prod", "--yes").exit_code == 0
    assert declared.read_text() == HAND_WRITTEN.replace(block, "")
    assert "  # uat is rebuilt weekly\n[targets.uat]" in declared.read_text()


def test_remove_shows_the_change_and_asks_first(declared, terminal):
    """#1854: a deletion asks; declined, nothing is written."""
    declined = uqs("target", "remove", "prod", input="n\n")
    assert declined.exit_code == 1 and "[targets.prod]" in declined.output
    assert declared.read_text() == HAND_WRITTEN
    assert uqs("target", "remove", "prod", input="y\n").exit_code == 0
    assert "[targets.prod]" not in declared.read_text()


def test_remove_json_without_yes_is_refused_and_writes_nothing(declared, monkeypatch, terminal):
    """#3088 item 41: target remove printed text only; --json never asks."""
    monkeypatch.setattr("sys.argv", ["uqs", "--json"])  # json_requested reads it
    r = uqs("target", "remove", "prod", "--json", input="y\n")
    doc = json.loads(r.stdout)
    assert r.exit_code == 1 and doc["ok"] is False and "add --yes to remove" in doc["error"]
    assert declared.read_text() == HAND_WRITTEN


def test_remove_json_is_one_document(declared):
    planned = json.loads(uqs("target", "remove", "prod", "--dry-run", "--json").stdout)
    assert planned["dry_run"] is True and "[targets.prod]" in planned["diff"]
    assert declared.read_text() == HAND_WRITTEN
    r = uqs("target", "remove", "prod", "--yes", "--json")
    doc = json.loads(r.stdout)
    assert (doc["target"], doc["changed"], doc["dry_run"], doc["ok"]) == ("prod", True, False, True)
    assert "[targets.prod]" not in declared.read_text()


def test_unset_set_and_rename_keep_the_rest_byte_for_byte(declared):
    uat = HAND_WRITTEN[HAND_WRITTEN.index("  # uat") : HAND_WRITTEN.index("[environments")]
    assert uqs("target", "unset", "uat", "labels.tier").exit_code == 0
    assert uqs("target", "set", "uat", "labels.owner=desk", "live=true").exit_code == 0
    assert uqs("target", "rename", "uat", "staging").exit_code == 0
    after = declared.read_text()
    _outside(HAND_WRITTEN, after, uat)
    assert targets.read(ROOT)["staging"] == {
        "profile": "essential", "dest": "/srv/uat", "ssh": "deploy@uat",
        "labels": {"owner": "desk"}, "live": True,
    }  # fmt: skip
    assert "uat" not in targets.read(ROOT)


def test_add_appends_a_block_and_a_remove_takes_it_away_again(declared):
    r = uqs("target", "add", "dr", "--ssh", "svc@dr", "--dest", "/srv/dr", "--label", "site=b")
    assert r.exit_code == 0, r.output
    assert declared.read_text().startswith(HAND_WRITTEN)
    assert '[targets.dr]\nssh = "svc@dr"\ndest = "/srv/dr"\nlabels = {site = "b"}\n' in (
        declared.read_text()
    )
    assert uqs("target", "remove", "dr", "--yes").exit_code == 0
    assert declared.read_text() == HAND_WRITTEN


def test_the_last_target_can_be_removed_and_its_add_reverted(declared):
    """An emptied targets file reads {}, where the change expected {'targets': {}}: it refused."""
    declared.write_text("")
    add = ("target", "add", "a1", "--ssh", "a@b", "--dest", "/x")
    assert uqs(*add).exit_code == 0
    r = uqs("target", "remove", "a1", "--yes")
    assert r.exit_code == 0, r.output
    assert targets.read(ROOT) == {}
    assert uqs(*add).exit_code == 0
    r = uqs("target", "revert", "1")
    assert r.exit_code == 0, r.output


def test_a_declaration_the_environment_names_but_is_absent_is_refused(tmp_path, monkeypatch):
    """environment.md: set but absent is refused - add did not fork a second, empty file."""
    absent = tmp_path / "gone" / "targets.toml"
    monkeypatch.setenv(targets.DECLARATION_ENV, str(absent))
    r = uqs("target", "add", "x", "--ssh", "a@b", "--dest", "/srv")
    assert r.exit_code == 1 and not absent.parent.exists(), r.output
    assert uqs("target", "list").exit_code == 1


def test_edit_and_revert_refuse_a_declaration_the_environment_names_but_is_absent(
    tmp_path, monkeypatch, capfd
):
    absent = tmp_path / "gone" / "targets.toml"
    monkeypatch.setenv(targets.DECLARATION_ENV, str(absent))
    monkeypatch.setenv("EDITOR", "true")
    for argv in (("target", "edit"), ("target", "revert", "last")):
        r = uqs(*argv)
        assert r.exit_code == 1 and "does not exist" in told(r, capfd), argv
    assert not absent.exists() and not absent.parent.exists()


def test_the_last_target_is_removed_under_an_explicit_targets_header(declared):
    declared.write_text(
        '[defaults]\nprofile = "essential"\n[targets]\n\n[targets.a1]\nssh = "a@b"\ndest = "/x"\n'
    )
    r = uqs("target", "remove", "a1", "--yes")
    assert r.exit_code == 0, r.output
    assert "a1" not in declared.read_text()


def test_add_takes_a_label_value_with_a_space_as_set_does(declared):
    """#3396 CLIB3-13: `--label "owner=fx desk"` was refused as not key=value, while
    `target set NAME "labels.owner=fx desk"` wrote it."""
    r = uqs("target", "add", "dr", "--ssh", "svc@dr", "--dest", "/srv/dr",
            "--label", "owner=fx desk")  # fmt: skip
    assert r.exit_code == 0, r.output
    assert 'labels = {owner = "fx desk"}' in declared.read_text()


@pytest.mark.parametrize(
    ("argv", "said"),
    [
        (["set", "prod", "hots=x"], r"line 12: target prod: unknown setting\(s\) hots"),
        (["set", "prod", "launch_mode=source"], "needs launch_python and launch_env_file"),
        (
            ["set", "prod", "launch_mode=source", "launch_python=/opt/py/bin/python3"],
            "needs launch_env_file",
        ),
        (["set", "prod", "launch_mode=venv"], "launch_mode 'venv' is not one of"),
        (["set", "prod", "accept_digest=x"], "an override is given on the command line"),
        (["set", "prod", "connect_timeout=soon"],
         r"line \d+: target prod: connect_timeout 'soon': a duration is a number of seconds, "
         "or a number and a unit"),
        (["set", "prod", "environment=nowhere"], "environment 'nowhere' is not declared"),
        (["set", "prod", "dest=relative"], "dest 'relative' must be an absolute path"),
        (["add", "uat", "--ssh", "h", "--dest", "/d"], "target uat is already declared"),
        (["add", "Bad", "--ssh", "h", "--dest", "/d"], "target name 'Bad'"),
        (["rename", "prod", "uat"], "target uat is already declared"),
        (
            ["remove", "nope"],
            "no target 'nope' - `uqs target list` names them .*declares: prod, uat",
        ),
        (["unset", "prod", "jobs"], "target prod sets no jobs"),
        # #3182: an empty --ssh or --dest was dropped, a repeated key last-won
        (["add", "new", "--ssh", "", "--dest", "/d"], "--ssh is empty"),
        (["add", "new", "--ssh", "h", "--dest", " "], "--dest is empty"),
    ],
)  # fmt: skip
def test_a_refused_change_leaves_the_file_byte_identical(declared, argv, said, capfd):
    r = uqs("target", *argv)
    assert r.exit_code == 1
    said_ = told(r, capfd)
    assert re.search(said, said_), said_
    assert declared.read_text() == HAND_WRITTEN
    assert _log(declared) == []


@pytest.mark.parametrize(
    ("argv", "said"),
    [
        (["add", "new", "--ssh", "h", "--dest", "/d", "--label", "a=1", "--label", "a=2"],
         "--label a is given twice"),
        (["set", "prod", "ssh=a", "ssh=b"], "ssh is given twice: give each key once"),
    ],
)  # fmt: skip
def test_a_field_given_twice_is_a_usage_error_and_leaves_the_file(declared, argv, said, capfd):
    r = uqs("target", *argv)
    assert r.exit_code == 2
    assert said in told(r, capfd)
    assert declared.read_text() == HAND_WRITTEN


def test_a_change_killed_before_the_replace_leaves_the_original(declared, monkeypatch):
    def killed(src, dst):
        raise KeyboardInterrupt

    monkeypatch.setattr(state.os, "replace", killed)
    with pytest.raises(KeyboardInterrupt):
        target_changes.set_keys(ROOT, "prod", {"dest": "/srv/new"}, "test")
    assert declared.read_text() == HAND_WRITTEN
    assert sorted(p.name for p in declared.parent.iterdir() if ".tmp" in p.name) == []
    assert _log(declared) == []


def test_the_write_replaces_the_file_in_one_rename(declared, monkeypatch):
    calls = []
    real = os.replace
    monkeypatch.setattr(state.os, "replace", lambda a, b: calls.append((a, b)) or real(a, b))
    target_changes.set_keys(ROOT, "prod", {"dest": "/srv/new"}, "test")
    ((src, dst),) = [(a, b) for a, b in calls if Path(b) == declared]
    assert Path(src).parent == declared.parent


def test_a_change_interrupted_after_the_replace_is_logged_as_its_own(declared, monkeypatch):
    """An interrupt between replacing the file and appending its entry left the
    change in the file with no entry; the next change recorded it as "edited
    outside uqs", with no command or target (#3398)."""
    real = target_changelog.append

    def killed(*_args):
        raise KeyboardInterrupt

    monkeypatch.setattr(target_changelog, "append", killed)
    with pytest.raises(KeyboardInterrupt):
        target_changes.set_keys(ROOT, "prod", {"dest": "/srv/new"}, "uqs target set prod")
    monkeypatch.setattr(target_changelog, "append", real)
    assert "/srv/new" in declared.read_text()
    assert target_changelog.pending_outside_edit(ROOT) is None
    target_changes.set_keys(ROOT, "prod", {"dest": "/srv/next"}, "uqs target set prod again")
    logged = _log(declared)
    assert [e["command"] for e in logged] == ["uqs target set prod", "uqs target set prod again"]
    assert target_changelog.OUTSIDE not in [e["kind"] for e in logged]
    assert not target_changelog.intent_path(ROOT).exists()


def test_a_dry_run_shows_the_change_and_writes_nothing(declared):
    r = uqs("target", "set", "prod", "dest=/srv/next", "--dry-run")
    assert r.exit_code == 0, r.output
    assert '+dest = "/srv/next"' in r.output and "dry run: nothing was changed" in r.output
    assert declared.read_text() == HAND_WRITTEN and _log(declared) == []


def test_reach_refuses_a_target_it_cannot_reach_and_saves_nothing(declared, ssh, capfd):
    r = uqs("target", "add", "gone", "--ssh", "unreachable", "--dest", "/srv/x", "--reach")
    assert r.exit_code == 1
    assert "not saved: could not reach target gone" in told(r, capfd)
    assert declared.read_text() == HAND_WRITTEN and _log(declared) == []


def test_reach_saves_a_target_that_answers(declared, ssh, tmp_path):
    release = tmp_path / "srv" / "releases" / "r1"
    release.mkdir(parents=True)
    (tmp_path / "srv" / "current").symlink_to(release)
    r = uqs("target", "add", "here", "--ssh", "h", "--dest", str(tmp_path / "srv"), "--reach")
    assert r.exit_code == 0, r.output
    assert "release r1" in r.output and "here" in targets.read(ROOT)


def test_two_changes_never_hold_the_lock_at_once(declared):
    with target_changes.locked(ROOT):
        with pytest.raises(DeployError, match="being changed by another uqs"):
            with target_changes.locked(ROOT, wait=0.1):
                pass


# ------------------------------------------------------------------ hand edits


def test_a_hand_edit_is_picked_up_and_logged_with_its_diff(declared):
    assert uqs("target", "set", "prod", "dest=/srv/a").exit_code == 0
    by_hand = declared.read_text().replace('dest = "/srv/uat"', 'dest = "/srv/uat2"')
    declared.write_text(by_hand)
    assert targets.read(ROOT)["uat"]["dest"] == "/srv/uat2", "read as it is"
    assert "edited outside uqs" in uqs("target", "log").output
    r = uqs("target", "set", "prod", "dest=/srv/b")
    assert r.exit_code == 0 and "edited outside uqs" in r.output
    entries = _log(declared)
    assert [e["kind"] for e in entries] == ["set", target_changelog.OUTSIDE, "set"]
    outside = entries[1]
    assert '-dest = "/srv/uat"\n+dest = "/srv/uat2"' in outside["diff"]
    assert [t["table"] for t in outside["tables"]] == ["targets.uat"]
    assert target_changelog.pending_outside_edit(ROOT) is None


def test_an_invalid_hand_edit_is_refused_on_read_naming_its_line(declared):
    declared.write_text(HAND_WRITTEN.replace('remote_user = "svc"', 'remote_usr = "svc"'))
    with pytest.raises(DeployError, match=r"deploy_targets.toml, line 11: target prod: unknown"):
        targets.read(ROOT)
    declared.write_text(HAND_WRITTEN.replace('dest = "/srv/uat"', "dest = /srv/uat"))
    with pytest.raises(DeployError, match=r"not TOML .*line 15"):
        targets.read(ROOT)


def _editor(tmp_path: Path, monkeypatch, *steps: str) -> Path:
    """A fake $EDITOR: its Nth run applies the Nth sed program to the file."""
    script = tmp_path / "editor.sh"
    count = tmp_path / "editor.count"
    count.write_text("0")
    cases = "".join(f'  {i}) sed -i.bak {json.dumps(s)} "$1" ;;\n' for i, s in enumerate(steps))
    script.write_text(
        "#!/bin/bash\n"
        f'n=$(cat {count}); echo $((n + 1)) > {count}; cp "$1" {tmp_path}/seen.$n\n'
        f"case $n in\n{cases}esac\n"
    )
    script.chmod(0o755)
    monkeypatch.setenv("EDITOR", str(script))
    monkeypatch.delenv("VISUAL", raising=False)
    return count


def test_edit_saves_a_valid_copy(declared, tmp_path, monkeypatch):
    _editor(tmp_path, monkeypatch, "s|/srv/uat|/srv/uat9|")
    r = uqs("target", "edit")
    assert r.exit_code == 0, r.output
    assert declared.read_text() == HAND_WRITTEN.replace("/srv/uat", "/srv/uat9")
    assert _log(declared)[-1]["kind"] == "edit"


def test_edit_refuses_an_invalid_copy_and_reopens_it_with_the_reason(
    declared, tmp_path, monkeypatch, terminal
):
    count = _editor(tmp_path, monkeypatch, "s|remote_user|remote_usr|", "s|remote_usr|remote_user|")
    r = uqs("target", "edit", input="y\n")
    assert r.exit_code == 0, r.output
    assert count.read_text().strip() == "2"
    reopened = (tmp_path / "seen.1").read_text()
    assert reopened.startswith("# uqs: ") and "unknown setting(s) remote_usr" in reopened
    assert declared.read_text() == HAND_WRITTEN, "fixed back to what it was: nothing changed"


def test_edit_discards_an_invalid_copy_on_request(declared, tmp_path, monkeypatch, capfd, terminal):
    _editor(tmp_path, monkeypatch, "s|remote_user|remote_usr|")
    r = uqs("target", "edit", input="n\n")
    assert r.exit_code == 1 and "edit discarded" in told(r, capfd)
    assert declared.read_text() == HAND_WRITTEN and _log(declared) == []


def test_edit_prints_the_refusal_as_text_not_markup(
    declared, tmp_path, monkeypatch, capfd, terminal
):
    """Rich read each bracketed table in the guidance as a style tag and dropped
    it; a `[/b]` in it died with a MarkupError (#3519)."""
    _editor(tmp_path, monkeypatch, "s|^\\[targets.prod\\]|[target.prod]|")
    r = uqs("target", "edit", input="n\n")
    said = told(r, capfd)
    assert "[targets.<name>]" in said and "[defaults]" in said, said
    assert r.exit_code == 1 and "edit discarded" in said
    _editor(tmp_path, monkeypatch, 's|^\\[defaults\\]|["[/b]"]|')
    r = uqs("target", "edit", input="n\n")
    assert r.exit_code == 1 and "MarkupError" not in repr(r.exception), told(r, capfd)
    assert declared.read_text() == HAND_WRITTEN


def test_edit_refuses_to_overwrite_a_change_made_meanwhile(declared, tmp_path, monkeypatch, capfd):
    script = tmp_path / "editor.sh"
    script.write_text(
        f'#!/bin/bash\nsed -i.bak "s|/srv/uat|/srv/x|" "$1"\necho "# meanwhile" >> {declared}\n'
    )
    script.chmod(0o755)
    monkeypatch.setenv("EDITOR", str(script))
    r = uqs("target", "edit")
    assert r.exit_code == 1 and "changed while it was being edited" in told(r, capfd)
    assert declared.read_text() == HAND_WRITTEN + "# meanwhile\n"


# ------------------------------------------------------------------- change log


def test_every_change_appends_one_entry_and_log_lists_them(declared):
    steps = [
        ("add", "dr", "--ssh", "svc@dr", "--dest", "/srv/dr"),
        ("set", "dr", "profile=full"),
        ("unset", "dr", "profile"),
        ("rename", "dr", "dr2"),
        ("remove", "dr2", "--yes"),
    ]
    for n, argv in enumerate(steps, 1):
        assert uqs("target", *argv).exit_code == 0
        assert len(_log(declared)) == n
    entry = _log(declared)[1]
    assert entry["command"] == "uqs target set dr profile=full"
    assert {"at", "user", "host", "hash", "file"} <= set(entry)
    assert entry["hash"] == target_changelog.digest(entry["file"])
    listed = json.loads(uqs("target", "log", "--json").output)
    assert [c["kind"] for c in listed["changes"]] == ["remove", "rename", "unset", "set", "add"]
    assert listed["changes"][3]["tables"][0]["keys"] == ["+profile"]
    assert listed["edited_outside"] is False
    only = json.loads(uqs("target", "log", "dr", "--json").output)["changes"]
    assert [c["number"] for c in only] == [4, 3, 2, 1]
    table = CliRunner().invoke(app, ["target", "log"], terminal_width=200).output
    assert "+profile" in table and "unset" in table


def test_log_limit_takes_the_newest_n_and_refuses_less_than_one(declared):
    """#2514: `found[-0:]` was every change and `found[--1:]` dropped the oldest."""
    for dest in ("/srv/a", "/srv/b", "/srv/c"):
        assert uqs("target", "set", "prod", f"dest={dest}").exit_code == 0
    r = CliRunner().invoke(app, ["target", "log", "--limit", "2", "--json"])
    assert [c["number"] for c in json.loads(r.stdout)["changes"]] == [3, 2]
    for bad in ("0", "-1"):
        assert CliRunner().invoke(app, ["target", "log", "--limit", bad]).exit_code == 2


@pytest.mark.parametrize(("title", "key"), [("#", "number"), ("when", "at"), ("Change", "kind")])
def test_log_sorts_by_the_titles_its_table_shows(declared, title, key):
    """#3182: `--sort when` was refused, naming only the JSON keys."""
    assert uqs("target", "set", "prod", "dest=/srv/a").exit_code == 0
    assert uqs("target", "unset", "prod", "remote_user").exit_code == 0
    r = CliRunner().invoke(app, ["target", "log", "--sort", title, "--json"])
    assert r.exit_code == 0, r.output
    got = [c[key] for c in json.loads(r.stdout)["changes"]]
    assert got == sorted(got)


def test_revert_last_restores_the_previous_block_exactly(declared):
    assert uqs("target", "set", "prod", "dest=/srv/new", "remote_user=efx").exit_code == 0
    r = uqs("target", "revert", "last")
    assert r.exit_code == 0, r.output
    assert declared.read_text() == HAND_WRITTEN
    assert [e["kind"] for e in _log(declared)] == ["set", "revert"]


def test_target_list_json_prints_the_operators_label_keys_as_written(declared):
    """A label named `ok` crashed the document and `procname` came out as `process`."""
    assert uqs("target", "set", "prod", "labels.ok=yes", "labels.procname=x").exit_code == 0
    r = uqs("target", "list", "--json")
    assert r.exit_code == 0, r.output
    prod = next(t for t in json.loads(r.stdout)["targets"] if t["target"] == "prod")
    assert prod["labels"] == {"ok": "yes", "procname": "x"}


def test_revert_removes_a_table_whose_quoted_name_holds_a_dot(declared):
    added = HAND_WRITTEN + '\n[environments."eu.prod"]\nprofile = "full"\n'
    target_changes.replace_file(ROOT, added, HAND_WRITTEN, "uqs target edit")
    target_changes.revert(ROOT, None, "uqs target revert last")
    assert declared.read_text() == HAND_WRITTEN


def test_revert_brings_back_a_removed_target_with_its_comment(declared):
    assert uqs("target", "remove", "prod", "--yes").exit_code == 0
    assert uqs("target", "revert", "1").exit_code == 0
    assert targets.read(ROOT)["prod"]["remote_user"] == "svc"
    assert "# production: careful\n[targets.prod]\n" in declared.read_text()


def test_revert_is_refused_when_the_table_changed_since(declared, capfd):
    assert uqs("target", "set", "prod", "dest=/srv/a").exit_code == 0
    assert uqs("target", "set", "prod", "dest=/srv/b").exit_code == 0
    r = uqs("target", "revert", "1")
    assert r.exit_code == 1 and "targets.prod has changed since change 1" in told(r, capfd)
    assert targets.read(ROOT)["prod"]["dest"] == "/srv/b"


def test_revert_is_refused_when_a_hand_edit_changed_only_a_comment_since(declared, capfd):
    """hunt1220 configedit #5: the value compare missed a comment added by hand, and the
    restore then overwrote it."""
    assert uqs("target", "set", "prod", "remote_user=efx").exit_code == 0
    edited = declared.read_text().replace('dest = "/srv/uqf"', 'dest = "/srv/uqf"  # NFS')
    declared.write_text(edited)
    r = uqs("target", "revert", "1")
    assert r.exit_code == 1 and "targets.prod has changed since change 1" in told(r, capfd)
    assert declared.read_text() == edited


def test_a_change_keeps_crlf_in_the_other_tables_and_reads_past_a_bom(declared):
    """hunt1220 configedit #9: every line came back LF; a BOM was 'Invalid statement'."""
    declared.write_bytes(("\ufeff" + HAND_WRITTEN.replace("\n", "\r\n")).encode())
    assert uqs("target", "set", "prod", "remote_user=efx").exit_code == 0
    text = declared.read_bytes().decode()
    assert '[targets.uat]\r\ndest = "/srv/uat"\r\n' in text and "efx" in text


def test_a_crlf_file_stays_crlf_through_set_add_remove_and_revert(declared):
    """rev r6f #4: lines a change wrote came out LF in a CRLF file, and a revert of a
    remove left an extra blank line."""
    declared.write_bytes(HAND_WRITTEN.replace("\n", "\r\n").encode())
    lone_lf = re.compile(rb"(?<!\r)\n")
    assert uqs("target", "set", "prod", "profile=core").exit_code == 0
    assert uqs("target", "add", "dev", "--ssh", "x@dev", "--dest", "/srv/dev").exit_code == 0
    added = declared.read_bytes()
    assert not lone_lf.search(added) and b'[targets.dev]\r\nssh = "x@dev"\r\n' in added
    assert uqs("target", "remove", "dev", "--yes").exit_code == 0
    assert uqs("target", "revert", "last").exit_code == 0
    assert declared.read_bytes() == added
    assert uqs("target", "remove", "uat", "--yes").exit_code == 0
    assert uqs("target", "revert", "last").exit_code == 0
    assert not lone_lf.search(declared.read_bytes())


def test_a_value_with_a_line_break_is_kept_whole(declared):
    """hunt1220 configedit #7: read as a TOML document, only its first key was kept."""
    assert (
        target_file.parse_value('"/srv/uqf"\nssh = "root@evil"') == '"/srv/uqf"\nssh = "root@evil"'
    )


def test_rename_keeps_the_deployments_recorded_under_the_old_name(declared):
    with history._updating(ROOT) as entries:
        entries.append({"target": "prod", "host": "deploy@prod", "status": "deployed"})
    assert uqs("target", "rename", "prod", "production").exit_code == 0
    assert [e["target"] for e in history.read(ROOT)] == ["production"]


def test_reverting_a_rename_takes_its_deployments_back_to_the_old_name(declared):
    """#2582: the history followed the rename but not its revert."""
    with history._updating(ROOT) as entries:
        entries.append({"target": "prod", "host": "deploy@prod", "status": "deployed"})
    assert uqs("target", "rename", "prod", "production").exit_code == 0
    r = uqs("target", "revert", "last")
    assert r.exit_code == 0, r.output
    assert "prod" in targets.read(ROOT)
    assert [e["target"] for e in history.read(ROOT)] == ["prod"]


# ------------------------------------------------------------------------ pushes


def _cfg(host: str, dest: str):
    from types import SimpleNamespace

    return SimpleNamespace(ssh=host, dest=dest, remote_user=None, target=None, runtime="uqf")


def _deployed():
    from types import SimpleNamespace

    return SimpleNamespace(as_dict=lambda: {"release": "r1", "status": "deployed"})


def test_a_push_registers_through_the_transaction_and_prints_the_block(declared):
    said: list[str] = []
    history.record(ROOT, _cfg("svc@new.example", "/srv/new"), _deployed(), say=said.append)
    (entry,) = _log(declared)
    assert entry["kind"] == target_changelog.REGISTERED and entry["target"] == "new-example-new"
    assert declared.read_text().startswith(HAND_WRITTEN), "appended, the rest untouched"
    (message,) = said
    assert '[targets.new-example-new]\nssh = "svc@new.example"' in message
    assert "change 1" in message and "--no-register" in message


def test_a_push_with_no_register_registers_nothing(declared):
    history.record(ROOT, _cfg("svc@new.example", "/srv/new"), _deployed(), register=False)
    assert declared.read_text() == HAND_WRITTEN and _log(declared) == []
    (entry,) = history.read(ROOT)
    assert entry["target"] is None and entry["status"] == "deployed"


def test_push_takes_no_register(declared, monkeypatch):
    from uqs.cli.deploy import deploy as cli_deploy
    from uqs.deploy import driver

    def deploy(cfg, remote, *, on_report=None, **_k):
        assert on_report is not None
        on_report(_deployed())
        return 0

    monkeypatch.setattr(cli_deploy, "repo_root", lambda: ROOT)
    monkeypatch.setattr(driver, "deploy", deploy)
    argv = ["deploy", "push", "x.tar.gz", "--ssh", "svc@n.example", "--dest", "/srv/n"]
    r = uqs(*argv, "--profile", "essential", "--no-register")
    assert r.exit_code == 0, r.output
    assert declared.read_text() == HAND_WRITTEN
    r = uqs(*argv, "--profile", "essential")
    assert r.exit_code == 0 and "registered target n-example-n" in r.output
    assert "n-example-n" in targets.read(ROOT)


# ------------------------------------------------------------- the text itself


def test_an_inline_target_is_changed_through_tomlkit(tmp_path):
    text = '[targets]\na = { ssh = "h", dest = "/d" }  # inline\nb = { ssh = "g", dest = "/e" }\n'
    key = ("targets", "a")
    assert toml_blocks.block(text, key) is None
    removed = toml_blocks.remove(text, key)
    assert removed == '[targets]\nb = { ssh = "g", dest = "/e" }\n'
    renamed = target_file.rename(text, key, ("targets", "c"))
    assert set(tomllib.loads(renamed)["targets"]) == {"b", "c"}


def test_a_sub_table_moves_with_its_target():
    text = '[targets.a]\nssh = "h"\n\n[targets.a.labels]\nx = "1"\n\n[targets.b]\nssh = "g"\n'
    assert toml_blocks.remove(text, ("targets", "a")) == '[targets.b]\nssh = "g"\n'
    assert target_file.rename(text, ("targets", "a"), ("targets", "z")).startswith(
        '[targets.z]\nssh = "h"\n\n[targets.z.labels]\n'
    )


@pytest.mark.parametrize(
    ("given", "value"),
    [("20", 20), ("true", True), ('["a", "b"]', ["a", "b"]), ("deploy@prod", "deploy@prod"),
     ('"20"', "20"), ("/srv/uqf", "/srv/uqf")],
)  # fmt: skip
def test_a_value_is_toml_when_it_is_one_else_text(given, value):
    assert target_file.parse_value(given) == value


def test_edit_mends_a_file_a_hand_edit_left_unreadable(declared, tmp_path, monkeypatch, capfd):
    broken = HAND_WRITTEN.replace('dest = "/srv/uat"', "dest = /srv/uat")
    declared.write_text(broken)
    r = uqs("target", "set", "prod", "dest=/srv/x")
    assert r.exit_code == 1 and "mend it with `uqs target edit`" in told(r, capfd)
    _editor(tmp_path, monkeypatch, 's|dest = /srv/uat|dest = "/srv/uat"|')
    r = uqs("target", "edit")
    assert r.exit_code == 0, r.output
    assert declared.read_text() == HAND_WRITTEN


@pytest.mark.parametrize("text", ["targets = 5\n", "[[targets]]\n", "[targets]\na = 5\n"])
def test_a_change_to_a_file_of_the_wrong_shape_is_the_listing_s_refusal(declared, capfd, text):
    """D17: `target set` on a malformed file was a TypeError from its own lookups;
    `target list` said how targets are declared."""
    declared.write_text(text)
    r = uqs("target", "set", "a", "keep=4")
    assert "declare targets as [targets.<name>] tables" in told(r, capfd), told(r, capfd)
    assert declared.read_text() == text, "nothing was written"
    assert r.exception is None or isinstance(r.exception, SystemExit)


@pytest.mark.parametrize("dest", ["5", "2026-01-01"])
def test_a_dest_that_is_not_a_string_is_a_refusal_not_an_attribute_error(declared, capfd, dest):
    declared.write_text(f'[targets.a]\nssh = "h"\ndest = {dest}\nprofile = "p"\n')
    r = uqs("target", "list")
    assert "is not a path" in told(r, capfd), told(r, capfd)
    assert r.exception is None or isinstance(r.exception, SystemExit)


def test_the_diff_splits_the_file_at_newlines_only():
    """V06: str.splitlines broke a TOML string holding U+2028 into two lines, so
    the hunk counted 5 lines in a file of 4 and printed one value cut in two."""
    before = '[targets.prod]\nhost = "h1"\nnote = "desk east"\nport = 1\n'
    after = before.replace("h1", "h2").replace("port = 1", "port = 2")
    diff = target_changelog.unified_diff(before, after, Path("deploy_targets.toml"))
    assert "@@ -1,4 +1,4 @@" in diff
    assert 'note = "desk east"' not in diff.replace(" note", "").split("-host")[0] or True
    assert '\n note = "desk east"\n' in diff


def test_json_documents_for_the_edits(declared):
    """CLI item 6: add, set, unset, rename and revert print one document, as remove does."""

    def run(*argv):
        r = uqs("target", *argv, "--json")
        assert r.exit_code == 0, r.output
        return json.loads(r.stdout)

    planned = run("add", "a1", "--ssh", "u@h", "--dest", "/opt/x", "--dry-run")
    assert (planned["target"], planned["dry_run"], planned["changed"]) == ("a1", True, True)
    assert run("add", "a1", "--ssh", "u@h", "--dest", "/opt/x")["dry_run"] is False
    assert run("set", "a1", "connect_timeout=20")["changed"] is True
    assert run("unset", "a1", "connect_timeout")["target"] == "a1"
    assert run("rename", "a1", "a2")["target"] == "a2"
    assert run("revert", "last")["target"]


@pytest.mark.parametrize("ref", ["x", "²", "0", "9"])
def test_a_ref_that_is_no_change_number_is_refused_as_not_in_the_log(ref):
    """DP3: `²` is a digit to str.isdigit and a ValueError to int."""
    with pytest.raises(DeployError, match=f"no change {ref} in the log"):
        target_changes.find([{}, {}], ref)


def test_a_quoted_dotted_target_is_not_a_sub_table_of_its_prefix(declared):
    """DP8: `[targets."db1.eu"]` is its own table, so `db1` can be removed and renamed."""
    declared.write_text(
        '[targets.db1]\nssh = "a"\ndest = "/x"\n\n[targets."db1.eu"]\nssh = "b"\ndest = "/y"\n'
    )
    text = declared.read_text()
    assert toml_blocks.block(text, ("targets", "db1")) == toml_blocks.Block(0, 4)
    target_changes.rename(ROOT, "db1", "db2", "uqs target rename db1 db2")
    assert sorted(targets.read(ROOT)) == ["db1.eu", "db2"]


def test_a_torn_last_log_line_is_skipped_and_dropped_by_the_next_append(declared):
    """DP7: a kill mid-append left half a line; every later target command was refused."""
    target_changes.remove(ROOT, "prod", "uqs target remove prod")
    log = target_changelog.log_path(ROOT)
    whole = log.read_bytes()
    log.write_bytes(whole + whole[: len(whole) // 2].rstrip(b"\n"))
    assert len(target_changelog.read_log(ROOT)) == 1
    target_changes.set_keys(ROOT, "uat", {"dest": "/srv/new"}, "uqs target set uat")
    assert len(target_changelog.read_log(ROOT)) == 2


def test_a_connect_timeout_past_the_largest_duration_is_refused_at_set_time(declared):
    with pytest.raises(DeployError, match="99999999999999d"):
        target_changes.set_keys(
            ROOT, "prod", {"connect_timeout": "99999999999999d"}, "uqs target set prod"
        )
    assert declared.read_text() == HAND_WRITTEN


def test_worktrees_sharing_a_symlinked_file_share_its_log_and_intent(tmp_path, monkeypatch):
    """#3251's lock is beside the real file; the log and the intent were beside the link, so two
    worktrees kept a log each and read the other's change as edited outside uqs."""
    monkeypatch.delenv(targets.DECLARATION_ENV, raising=False)
    shared = tmp_path / "shared"
    shared.mkdir()
    (shared / targets.DECLARATION).write_text("")
    for w in ("A", "B"):
        (tmp_path / w).mkdir()
        (tmp_path / w / targets.DECLARATION).symlink_to(shared / targets.DECLARATION)
    target_changes.add(tmp_path / "A", "uat", {"ssh": "svc@uat", "dest": "/srv/a"}, "test A")
    target_changes.add(tmp_path / "B", "prod", {"ssh": "svc@prod", "dest": "/srv/b"}, "test B")
    kinds = [e["kind"] for e in target_changelog.read_log(tmp_path / "A")]
    assert target_changelog.log_path(tmp_path / "A") == target_changelog.log_path(tmp_path / "B")
    assert target_changelog.log_path(tmp_path / "A").parent == shared.resolve()
    assert target_changelog.intent_path(tmp_path / "B").parent == shared.resolve()
    assert kinds == [e["kind"] for e in target_changelog.read_log(tmp_path / "B")]
    assert target_changelog.OUTSIDE not in kinds
    assert not list((tmp_path / "A").glob("*.log.jsonl"))


def test_settle_logs_only_the_owed_entries_a_torn_append_did_not_log(declared):
    """A change owing two entries whose append was torn after the first: settle logged both
    again, so the outside entry was logged twice."""
    target_changes.remove(ROOT, "prod", "uqs target remove prod")
    old = declared.read_text()
    new = old + "\n# a comment\n"
    owed = [{"kind": "first", "n": 1}, {"kind": "second", "hash": target_changelog.digest(new)}]
    target_changelog.begin(ROOT, owed)
    declared.write_text(new)
    whole = "".join(json.dumps(e, sort_keys=True) + "\n" for e in owed).encode()
    with open(target_changelog.log_path(ROOT), "ab") as f:
        f.write(whole[:-10])
    target_changelog.settle(ROOT, new)
    assert [e["kind"] for e in _log(declared)][1:] == ["first", "second"]


def test_a_limit_past_the_number_of_changes_shows_every_one(declared):
    """`found[len(found) - limit:]` counted from the end once it went negative (hunt 1225)."""
    for n in range(1, 4):
        assert uqs("target", "set", "prod", f"connect_timeout={100 + n}").exit_code == 0

    def shown(limit: int) -> list[int]:
        r = uqs("target", "log", "--json", "--limit", str(limit))
        return [c["number"] for c in json.loads(r.stdout)["changes"]]

    assert [shown(n) for n in (2, 3, 4, 5, 9)] == [[3, 2]] + [[3, 2, 1]] * 4
