"""sources.csv: what each external source connects to (#718).

One row per source - its transport, the non-secret setting that transport
opens (an HDB path, a host:port, an ODBC connection template) and, when the
setting needs a secret, the NAME of the environment variable holding it. q
reads it in `.qetl.source.read_settings` (src/etl/core/source_credentials.q);
this module reads it for uqs's own commands and the scaffold, with the same
rules, so the two refuse the same files.

WHICH FILE. TorQ's own rule, `.proc.getconfigfile`, which picks process.csv:
the first of the application layer (KDBAPPCONFIG), the service layer
(KDBSERVCONFIG) and TorQ's base (KDBCONFIG) that has the file - a whole file
at a time, no row merging. The layers come from `build_env`, the environment
every process uqs starts gets, so `.qtorq.load_source_settings` inside the
stack and `selected` here read one file. The service layer's is this tree's
scripts/torqconfig/sources.csv; the application layer's is the operator's,
gitignored, and the one `add_stub` writes.

NEVER A SECRET. A row may only name a variable; a password written inline is
refused here and in q, and `describe` reports whether a variable is set,
never its value.
"""

from __future__ import annotations

import csv
import os
from dataclasses import dataclass
from pathlib import Path

from uqs import state
from uqs.generated import q_facts
from uqs.model.qnames import credential_var
from uqs.paths import UqsError, UqsPaths, paths_for_root
from uqs.runtimes import RUNTIMES
from uqs.stack import redact
from uqs.stack.env import build_env

#: The file, in each config layer.
SETTINGS_FILE = "sources.csv"

#: Its columns, in order - exactly these (`.qetl.source.settings_cols`).
COLUMNS = ("source", "transport", "setting", "secret_env")

#: What `add_stub` writes; refused when the source connects.
STUB = "SCAFFOLDED"

#: Where a setting takes its secret (`.qetl.source.secret_placeholder`).
SECRET_PLACEHOLDER = "{secret}"

#: Keys of a key=value setting whose value is a secret (`.qetl.source.secret_keys`):
#: the ones redaction masks, so a key refused inline is also masked (#2334).
SECRET_KEYS = frozenset(redact.SECRET_KEYS)

#: The config layers, most specific first - `.proc.getconfig`'s order.
LAYER_VARS = ("KDBAPPCONFIG", "KDBSERVCONFIG", "KDBCONFIG")


#: Stands in for a "\r" inside a line while csv splits it into fields.
_CR = "\ue000"


@dataclass(frozen=True)
class Row:
    """One configured source."""

    source: str
    transport: str
    setting: str
    secret_env: str
    line: int


def layers(paths: UqsPaths, name: str = SETTINGS_FILE) -> list[Path]:
    """Where a config file - sources.csv unless `name` says otherwise - may
    be, most specific first. A runtime without a service layer (the pure
    `torq` one) has two."""
    env = build_env(paths)
    return [Path(env[var]) / name for var in LAYER_VARS if var in env]


def selected(paths: UqsPaths, name: str = SETTINGS_FILE) -> Path | None:
    """The file the stack reads: the first layer that has one, or None."""
    return next((p for p in layers(paths, name) if p.is_file()), None)


def inline_secret(transport: str, setting: str) -> bool:
    """Does `setting` carry a secret it should be referencing? Mirrors
    `.qetl.source.inline_secret`, held to the same cases
    (tests/lib/inline_secret_cases.tsv, #3305): trimmed of spaces only, as q's
    `trim` is, so a tab before {secret} leaves it not {secret} to either."""
    for pair in setting.split(";"):
        if "=" not in pair:
            continue
        key, _, value = pair.partition("=")
        if redact.is_secret_key(key.strip(" ")) and value.strip(" ") != SECRET_PLACEHOLDER:
            return True
    parts = setting.split(":")
    return transport == "ipc" and len(parts) >= 4 and parts[-1] != SECRET_PLACEHOLDER


def read(path: Path, transports: tuple[str, ...]) -> list[Row]:
    """Every row of a settings file, or an error naming the file, the line and
    what is wrong - the checks `.qetl.source.read_settings` makes."""
    who = f"source settings {path}"
    # Numbered before the blank lines go, so an error names the file's own line.
    # A byte-order mark is read past, as q's unbom does (#3244). Blank and
    # trimmed mean of spaces, as q's trim does: a tab is text to both (#3244).
    # Split on "\n" only, one trailing "\r" dropped, as q's read0 does: splitlines
    # also broke at a form feed or a lone "\r" inside a setting q accepts (#3404).
    text = [ln.removesuffix("\r") for ln in path.read_bytes().decode("utf-8-sig").split("\n")]
    lines = [(n, ln) for n, ln in enumerate(text, start=1) if ln.strip(" ")]
    if not lines:
        raise UqsError(f"{who}: empty - it needs a header, {', '.join(COLUMNS)}")
    # Split as q splits it (`"," vs`), not as csv reads it: a quoted header
    # name is a different name to q, which refuses the file (#3398).
    header = tuple(h.strip(" ") for h in lines[0][1].split(","))
    if missing := [c for c in COLUMNS if c not in header]:
        raise UqsError(f"{who}: its header lacks {', '.join(missing)}")
    if extra := [c for c in header if c not in COLUMNS]:
        raise UqsError(
            f"{who}: {', '.join(extra)} is not a column. "
            "A secret goes in an environment variable named by secret_env"
        )
    if header != COLUMNS:
        raise UqsError(f"{who}: its columns must be in the order {', '.join(COLUMNS)}")
    # Each check over every line before the next, in q's order, so a file with
    # two mistakes is refused for the same one by uqs and by the stack (#3404).
    rows: list[Row] = []
    for line, raw in lines[1:]:
        try:
            # a "\r" inside a line is text to q; csv would read it as a line break
            fields = [
                f.replace(_CR, "\r")
                for f in next(csv.reader([raw.replace("\r", _CR)], strict=True))
            ]
        except csv.Error:
            # q reads text after a closing quote into the value, quote and all.
            raise UqsError(
                f"{who}: line {line} has text after a quoted field's closing quote"
            ) from None
        fields += [""] * (len(COLUMNS) - len(fields))
        rows.append(Row(*(f.strip(" ") for f in fields[: len(COLUMNS)]), line=line))
    for row in rows:
        if not (row.source and row.transport and row.setting):
            raise UqsError(f"{who}: line {row.line} needs a source, a transport and a setting")
    for row in rows:
        if row.transport not in transports:
            raise UqsError(
                f"{who}: line {row.line}'s transport {row.transport} is not one of "
                f"{', '.join(transports)}"
            )
    held: dict[str, list[int]] = {}
    for row in rows:
        held.setdefault(row.source, []).append(row.line)
    if dup := next((s for s, at in held.items() if len(at) > 1), None):
        lines_of = ", ".join(str(n) for n in held[dup])
        raise UqsError(f"{who}: {dup} has more than one row - lines {lines_of}")
    for row in rows:
        if inline_secret(row.transport, row.setting):
            raise UqsError(
                f"{who}: line {row.line} holds a secret inline - write {SECRET_PLACEHOLDER} "
                "and name its variable in secret_env"
            )
    return rows


def problems(row: Row, path_vars: dict[str, str], environ: dict[str, str]) -> list[str]:
    """What would stop `row` resolving when its source connects - the checks
    `.qetl.source.resolve_setting` makes that need no source declaration.
    Names variables, never their values."""
    found = []
    if row.setting == STUB:
        found.append("still the SCAFFOLDED stub")
    found += _path_var_problems(row.setting, path_vars)
    # shortcut: a path's spelling only, not a bare name that is on disk (q refuses both)
    if row.transport == "odbc" and row.setting.startswith(("/", "./", "../", "~/")):
        found.append("an odbc setting is a connection string, not a filesystem path")
    uses = SECRET_PLACEHOLDER in row.setting
    if uses and not row.secret_env:
        found.append("{secret} with no secret_env")
    elif row.secret_env and not uses:
        found.append("secret_env with no {secret}")
    elif row.secret_env and not environ.get(row.secret_env):
        found.append(f"{row.secret_env} is not set")
    return found


def _path_var_problems(setting: str, path_vars: dict[str, str]) -> list[str]:
    """What `.qetl.source.expand_path_vars` would refuse in `setting`, read as
    it reads it: each `${` up to the first `}` after it. An unclosed `${`, and
    a variable whose value holds a `${` of its own, are refused there too
    (#3398)."""
    found: list[str] = []
    at = setting.find("${")
    while at >= 0:
        end = setting.find("}", at)
        if end < 0:
            found.append("an unclosed ${")
            break
        name = setting[at + 2 : end]
        if name not in path_vars:
            found.append(f"${{{name}}} is not a path it may use")
        elif not path_vars[name]:
            found.append(f"${{{name}}} is not set")
        elif "${" in path_vars[name]:
            found.append(f"${{{name}}}'s value holds a ${{ of its own")
        at = setting.find("${", end + 1)
    return found


#: `.qtorq.source_settings_path_vars`: the ${VAR}s a setting may use.
PATH_VARS = ("UQF_ROOT", "TORQDATA", "KDBHDB", "KDBWDB")


def q_load(paths: UqsPaths) -> tuple[list[str], dict[str, str]]:
    """The q that loads the selected file as the stack's processes do
    (.qetl.source.load_settings), and the PATH_VARS it expands: ([], {}) when
    there is none. For a child q that reads a source - preview, check, live
    check: without it a credential from sources.csv is not seen, and a source
    with a fixture reads that instead (STACK4-3, #3346)."""
    path = selected(paths)
    if path is None:
        return [], {}
    env = build_env(paths)
    names = "`".join(PATH_VARS)
    return [f'.qetl.source.load_settings[hsym `$"{path}";`{names}];'], {
        name: env.get(name, "") for name in PATH_VARS
    }


def describe(paths: UqsPaths, transports: tuple[str, ...]) -> tuple[Path | None, list[dict]]:
    """The selected file and, per row, where its source's credential comes
    from and what would stop it resolving - for `uqs config sources`."""
    path = selected(paths)
    if path is None:
        return None, []
    env = build_env(paths)
    path_vars = {name: env.get(name, "") for name in PATH_VARS}
    out = []
    for row in read(path, transports):
        override = bool(os.environ.get(credential_var(row.source)))
        out.append(
            {
                "source": row.source,
                "shared_by": shared_by(row.source),
                "transport": row.transport,
                "line": row.line,
                "secret_env": row.secret_env,
                "origin": credential_var(row.source) if override else f"{path.name}:{row.line}",
                "problems": problems(row, path_vars, dict(os.environ)),
            }
        )
    return path, out


def add_stub(
    paths: UqsPaths,
    source: str,
    transport: str,
    transports: tuple[str, ...],
    dry_run: bool = False,
) -> str:
    """Give `source` a SCAFFOLDED row in the application layer's file.

    That layer replaces every lower one whole, so a new application file
    starts as a copy of the file selected now - the stub never hides the
    rows the stack was reading. A source that already has a row keeps it: an
    operator's value is never overwritten. Returns what was done - or, with
    `dry_run`, what would be, writing nothing.
    """
    if transport not in transports:
        raise UqsError(f"--transport must be one of {', '.join(transports)}, not {transport!r}")
    app = layers(paths)[0]
    if dry_run:
        return _stub(paths, app, source, transport, transports, dry_run)
    # Read and written under one lock, the file replaced whole (#3244): two
    # stubs at once each wrote back what it read, and one row was lost.
    lock = app.parent / f".{SETTINGS_FILE}.lock"
    with state.locked(lock, None, lock=lock, reentrant=True):
        return _stub(paths, app, source, transport, transports, dry_run)


def _stub(
    paths: UqsPaths,
    app: Path,
    source: str,
    transport: str,
    transports: tuple[str, ...],
    dry_run: bool,
) -> str:
    """add_stub's read and write, its lock held when not `dry_run`."""
    current = selected(paths)
    rows = read(current, transports) if current else []
    if any(r.source == source for r in rows):
        return f"{source} already has a row in {current} - left as it is"
    copied = f", starting from a copy of {current}" if current and current != app else ""
    if not app.is_file() and (hidden := _hidden_elsewhere(paths, app, current)):
        raise UqsError(
            f"a new {app} would hide {', '.join(hidden)}, which another runtime reads, for "
            "every runtime: the application layer is shared - add the stub under the runtime "
            "that reads it (`--runtime`), so the new file starts from its rows"
        )
    if dry_run:
        return f"would add a {STUB} row for {source} to {app}{copied}"
    # bytes: read_text made a lone \r inside a setting a line break (hunt1220 configedit #11)
    text = current.read_bytes().decode("utf-8") if current else ",".join(COLUMNS) + "\n"
    if not text.endswith("\n"):
        text += "\n"
    state.write_atomic(app, f"{text}{source},{transport},{STUB},\n")
    return f"added a {STUB} row for {source} to {app}{copied}"


def _hidden_elsewhere(paths: UqsPaths, app: Path, current: Path | None) -> list[str]:
    """The files another runtime selects that a new `app` file, a copy of `current`,
    would hide: the application layer is every runtime's (runtimes#9)."""
    hidden = set()
    for name in RUNTIMES:
        other = paths_for_root(paths.repo_root, name)
        if name != paths.runtime and layers(other)[0] == app:
            theirs = selected(other)
            # a copy generated under its data directory (peachq-etl's converted qtree) is
            # remade from the tree's own file, so it is not one the stub hides
            if theirs is not None and theirs != current and other.torqdata not in theirs.parents:
                hidden.add(str(theirs))
    return sorted(hidden)


def shared_by(name: str) -> list[str]:
    """The sources that take `name` as their shared credential (#3488), from
    `q_facts.SOURCE_SHARED_CREDENTIALS`: a row for it configures each of them
    that has no credential of its own. Empty for a source's own row."""
    return sorted(s for s, shared in q_facts.SOURCE_SHARED_CREDENTIALS.items() if shared == name)


def declared_transport(source: str) -> str:
    """The transport q resolved for `source` - `q_facts.SOURCE_TRANSPORTS`,
    from `.qetl.source.def`, so a declaration spelled any way q accepts reads
    the same. A shared credential's name takes the transport its sources
    declare, when they agree (#3488). A source q_facts does not list (one
    added since it was generated) is refused: its transport is not Python's
    to guess."""
    if sharers := shared_by(source):
        declared = {q_facts.SOURCE_TRANSPORTS[s] for s in sharers}
        if len(declared) == 1:
            return declared.pop()
        raise UqsError(
            f"{source} is the shared credential of {', '.join(sharers)}, which declare "
            f"different transports ({', '.join(sorted(declared))}) - add its row by hand, "
            "naming the transport it is read over"
        )
    try:
        return q_facts.SOURCE_TRANSPORTS[source]
    except KeyError:
        raise UqsError(
            f"no source {source!r} among the sources q registers "
            f"({', '.join(q_facts.SOURCE_TRANSPORTS)}); a source added since "
            "`derive.py q-facts` last ran has no recorded transport - add its row to "
            "sources.csv by hand, naming the transport it declares"
        ) from None
