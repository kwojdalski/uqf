"""The q declarations the process registry is DERIVED from.

Every streaming job (`.qetl.job.stream.define`, `.qetl.job.stream.normalize`,
`.qetl.job.stream.at_horizons` under
src/etl/streaming/) and every bounded worker (`.qetl.job.bounded.define` under
src/etl/workers/) already declares, in q, the process that runs it and the
tables it reads and writes - and registers itself on load, so a declaration
and its implementation cannot drift. The registry used to restate all of that
as a hand-kept Python list, which meant every new job was two edits and the
two could disagree. This reads the q instead, so a job file is the whole
registration.

The deployment facts q has no other use for ride on the same declaration as
optional keys, validated by the q function that takes them:

    start_with_all   1b to start with the stack; absent means on demand. Streaming
                jobs only: a bounded worker never starts with the stack.
    note        why the process is deployed the way it is, for processes.md.
    procname    a job's process; defaults to `<job>1` in both shells, as in q (#2115).
    q           the q interpreters it runs on, e.g. "kdbx>=4.1 peachq"; absent
                means every q (model/q_support.py, #2747).

READ AS TEXT, never by running q. Nothing in this package may need a q
interpreter to know which processes exist. So this is a small parser for the
one shape these calls take - `.fn[`name; `k`k!(v; v; ...)];` - that honours
q strings and brackets, because a note is prose and prose contains `;`.
"""

from __future__ import annotations

import re
from dataclasses import dataclass, replace
from pathlib import Path

from uqs.model import q_support
from uqs.model.kinds import DECLARATION_VERBS
from uqs.model.pipeline import PipelineKind
from uqs.model.q_source import call_body, split_top_level, string_literal, strip_q_comments
from uqs.paths import STREAM_DIR, WORKER_DIR, UqsError

#: The calls a job or worker declares itself with (model/kinds.py), and the start of one.
_CALL_RE = re.compile(
    r"\.(" + "|".join(re.escape(v) for v in DECLARATION_VERBS) + r")\[\s*`([a-zA-Z_][a-zA-Z0-9_]*)"
)


@dataclass(frozen=True)
class Declaration:
    """One job or worker, as its q file declares it."""

    name: str  # the job (.qpipe.job.<name>) or worker (.qpipe.job.<name>)
    procname: str
    kind: PipelineKind
    subscribe_to: tuple[str, ...]
    publishes: tuple[str, ...]
    start_with_all: bool
    note: str
    path: Path
    #: A bounded worker's `source` - where it reads, outside the stack - and
    #: `dataset`, the one table its `outputs` names - the table it writes. Empty for
    #: a streaming job, whose edges are its tickerplant subscriptions and its
    #: `outputs` (kept here as `publishes`: the tables it publishes) instead.
    source: str = ""
    dataset: str = ""
    #: A bounded worker's declared default source_version, "" when it declares
    #: none and a run must name one.
    source_version: str = ""
    #: The registered transform the job or worker declares it applies, "" when
    #: it declares none. A streaming job's is what its twin applies (#884).
    transform: str = ""
    #: The q interpreters it runs on (its `q` key, #2747); empty for every q.
    q: tuple[q_support.Term, ...] = ()
    #: A bounded worker's `twin_of` (the streaming job it repairs) and `reads` (the
    #: tables it reads from the HDB): what puts it in a runtime of one profile (#3032).
    twin_of: str = ""
    reads: tuple[str, ...] = ()

    @property
    def worker(self) -> str | None:
        return self.name if self.kind is PipelineKind.BACKFILL else None


#: The markout jobs' constructor (src/etl/transforms/markout_job.q): it takes (key; value) pairs.
_PAIRS_CALL = ".qpipe.transform.markout_job.decl["


def pair_fields(expr: str) -> dict[str, str]:
    """A markout job's `decl[`name; ((`k;v); (`k;v))]` as {key: value text}.

    Read from the pairs, not from two parallel lists, because that is what the q
    constructor takes: a value is read beside the key it is for, as q reads it."""
    args = split_top_level(call_body(expr, expr.index("[")))
    if len(args) != 2 or not args[1].strip().startswith("("):
        raise UqsError(
            f"markout_job.decl takes a name and a list of (key; value) pairs: {expr[:60]!r}"
        )
    fields: dict[str, str] = {}
    for pair in split_top_level(args[1].strip()[1:-1]):
        pair = pair.strip()
        parts = split_top_level(pair[1:-1]) if pair.startswith("(") else []
        if len(parts) != 2 or not parts[0].strip().startswith("`"):
            raise UqsError(f"markout_job.decl: not a (`key; value) pair: {pair[:60]!r}")
        fields[parts[0].strip().lstrip("`")] = parts[1].strip()
    return fields


def dictionary_fields(expr: str) -> dict[str, str]:
    """A q `` `k`k!(v; v) `` literal as {key: value text}, in declared order.

    A markout job's `decl[`name; pairs]` is read by `pair_fields`.

    Whitespace, including a newline, may sit between `!` and `(` - the worker
    files put one there - and values may be strings or nested dictionaries.
    """
    return literal_fields(expr) or {}


#: The keys of a literal dictionary: symbols and nothing else.
_LITERAL_KEYS = re.compile(r"(?:`\w+)+")


def literal_fields(expr: str) -> dict[str, str] | None:
    """`expr` as {key: value text} when it is the one shape this reads - a
    literal `` `k`k!(v; v) `` with as many values as keys, or a markout job's
    pairs - else None: a name, a join onto a base dictionary, or a count
    mismatch, which q may well load but which text cannot be read as."""
    if expr.strip().startswith(_PAIRS_CALL):
        return pair_fields(expr.strip())
    keys_text, bang, values_text = expr.partition("!")
    keys_text, values_text = re.sub(r"\s+", "", keys_text), values_text.strip()
    if not (bang and _LITERAL_KEYS.fullmatch(keys_text)):
        return None
    if not (values_text.startswith("(") and values_text.endswith(")")):
        return None
    keys = [k for k in keys_text.split("`") if k]
    values = split_top_level(values_text[1:-1])
    if len(keys) != len(values):
        return None
    return dict(zip(keys, values, strict=True))


def symbols(value: str) -> tuple[str, ...]:
    """A symbol value: `` `a`b ``, `` enlist `a ``, `` enlist[`a] ``, `` (enlist `a) ``,
    `` (),`a ``, `` (`a;`b) ``, `` `a,`b `` or an empty `` `symbol$() ``, `` `$() `` or
    `` 0#`a ``; any other cast or take is refused, never read as a name.

    Each spelling q reads as the same symbol list reads as the same tuple: the
    word `enlist` and the brackets, parentheses, `;` and `,` around the symbols
    are punctuation, not part of a name. Read as text it once came back as
    `(enlist` and `a)`, or as `a;` and `b)`.
    """
    compact = re.sub(r"\s+", "", value)
    # Every empty spelling: `symbol$(), `$() (q casts to symbol either way) and
    # a take of none, 0#... - read as the symbols `$` and `0#` until MODSCAF-8.
    if "symbol$()" in compact or compact in ("()", "`$()") or compact.startswith("0#"):
        return ()
    bare = re.sub(r"(?<![`\w.])enlist\b", "", value)
    bare = re.sub(r"[()\[\];,\s]", "", bare)
    parts = tuple(part for part in bare.split("`") if part)
    if any(re.search(r"[$#]", part) for part in parts):
        raise UqsError(
            f"{value!r} is not a symbol list this can read: write it as a literal - "
            "`a`b, enlist `a, or `symbol$() for none"
        )
    return parts


#: The declaration keys `outputs` replaced (#2102), with the migration each one
#: is refused with. A bounded worker used to say `dataset` (one table, as an
#: atom) and a streaming job `publishes` (a list); both now say `outputs`, a
#: symbol list. There is no alias: the q refuses the old key at load, and this
#: refuses it where a file is merely READ, so a stale declaration is named
#: rather than read as one that produces nothing.
RETIRED_OUTPUT_KEYS = {
    "dataset": "`dataset` is now `outputs`: rename the key and enlist the value "
    "(`outputs: enlist `<dataset>`); a bounded worker's outputs hold exactly one dataset",
    "publishes": "`publishes` is now `outputs`: rename the key; the value is unchanged "
    "(the symbol list of tables the job publishes)",
}


def declared_outputs(fields: dict[str, str], where: str = "declaration") -> tuple[str, ...]:
    """The datasets a declaration produces, from its `outputs` key.

    One key for both job types; what the job TYPE does with them differs - a
    bounded worker's one output is the dataset coverage and replacement are
    keyed on, a streaming job's are the tables it publishes onto the
    tickerplant. Refuses a retired key (`RETIRED_OUTPUT_KEYS`) with its
    migration.
    """
    for key, migration in RETIRED_OUTPUT_KEYS.items():
        if key in fields:
            raise UqsError(f"{where}: {migration}")
    return symbols(fields.get("outputs", ""))


def _boolean(value: str, where: str) -> bool:
    if value not in ("1b", "0b"):
        raise UqsError(f"{where}: start_with_all must be 1b or 0b, not {value!r}")
    return value == "1b"


def _declaration(fn: str, name: str, fields: dict[str, str], path: Path) -> Declaration:
    declared = _declared(fn, name, fields, path)
    if "q" not in fields:
        return declared
    where = f"{path.name}: {name}"
    try:
        q = q_support.parse(string_literal(fields["q"], where, "q"), f"{where}'s q")
    except ValueError as exc:
        raise UqsError(str(exc)) from None
    return replace(declared, q=q)


def _declared(fn: str, name: str, fields: dict[str, str], path: Path) -> Declaration:
    where = f"{path.name}: {name}"
    note = string_literal(fields["note"], where) if "note" in fields else ""
    if fn == "qetl.job.bounded.define":
        if "start_with_all" in fields:
            raise UqsError(f"{where}: a bounded worker never starts with the stack")
        proc = symbols(fields["procname"]) if "procname" in fields else (f"{name}1",)
        if not proc:
            raise UqsError(f"{where}: declares an empty procname")
        source = symbols(fields.get("source", ""))
        dataset = declared_outputs(fields, where)
        version = symbols(fields.get("source_version", ""))
        transform = symbols(fields.get("transform", ""))
        twin = symbols(fields.get("twin_of", ""))
        return Declaration(
            name,
            proc[0],
            PipelineKind.BACKFILL,
            (),
            (),
            False,
            note,
            path,
            source=source[0] if source else "",
            dataset=dataset[0] if dataset else "",
            source_version=version[0] if version else "",
            transform=transform[0] if transform else "",
            twin_of=twin[0] if twin else "",
            reads=symbols(fields.get("reads", "")),
        )
    proc = symbols(fields["procname"]) if "procname" in fields else (f"{name}1",)
    if not proc:
        raise UqsError(f"{where}: declares an empty procname")
    start_with_all = (
        _boolean(fields["start_with_all"], where) if "start_with_all" in fields else False
    )
    if fn == "qetl.job.stream.normalize":
        subscribe_to = symbols(fields.get("input", "").split("!", 1)[0])
        return Declaration(
            name,
            proc[0],
            PipelineKind.NORMALIZER,
            subscribe_to,
            (name,),
            start_with_all,
            note,
            path,
        )
    if fn in ("qetl.job.stream.at_bars", "qetl.job.stream.at_rolling"):
        # A bars job (#946) subscribes to its events and publishes its bars; a
        # rolling job (#1224) likewise publishes its statistic.
        transform = symbols(fields.get("transform", ""))
        return Declaration(
            name,
            proc[0],
            PipelineKind.ETL,
            symbols(fields.get("events", "")),
            declared_outputs(fields, where),
            start_with_all,
            note,
            path,
            transform=transform[0] if transform else "",
        )
    if fn == "qetl.job.stream.at_horizons":
        # A horizon job (#945) subscribes to its events and its reference,
        # and publishes what its transform scores.
        transform = symbols(fields.get("transform", ""))
        return Declaration(
            name,
            proc[0],
            PipelineKind.ETL,
            symbols(fields.get("events", "")) + symbols(fields.get("reference", "")),
            declared_outputs(fields, where),
            start_with_all,
            note,
            path,
            transform=transform[0] if transform else "",
        )
    subscribe_to = symbols(fields.get("subscribe_to", ""))
    kind = PipelineKind.ETL if subscribe_to else PipelineKind.FEED
    publishes = declared_outputs(fields, where)
    transform = symbols(fields.get("transform", ""))
    return Declaration(
        name,
        proc[0],
        kind,
        subscribe_to,
        publishes,
        start_with_all,
        note,
        path,
        transform=transform[0] if transform else "",
    )


def declaration_calls(source: str) -> list[tuple[str, str, dict[str, str]]]:
    """Every declaration call in q `source`, as (function, name, {key: value
    text}) - the raw fields, for a caller that needs one this module does not
    model, such as a worker's `partition`."""
    source = strip_q_comments(source)
    found = []
    for match in _CALL_RE.finditer(source):
        body = call_body(source, source.index("[", match.start()))
        parts = split_top_level(body)
        fields = literal_fields(parts[1]) if len(parts) > 1 else {}
        if fields is None:
            # Read as declaring nothing, it became a process with no inputs while q
            # loaded a job that subscribes (#2850): refused, as a non-literal
            # start_with_all already is.
            raise UqsError(
                f"{match.group(2)}: its declaration must be a literal `key`key!(value;value) "
                f"dictionary with a value per key, the one shape read without q - not "
                f"{parts[1].strip()[:60]!r}"
            )
        found.append((match.group(1), match.group(2), fields))
    return found


#: A reaction's registration. Positional rather than a dictionary - dataset
#: first, then the reaction's name - which is why it is not a `_CALL_RE` shape.
#: `on_worker[dataset;worker;spec_fn]` has the same two first: its reaction is
#: named by the worker it runs (src/etl/core/react.q), and was missed (#2848).
_REACTION_RE = re.compile(r"\.qetl\.reaction\.(on|on_writing|on_worker)\[")


@dataclass(frozen=True)
class Reaction:
    """One `.qetl.reaction.on`/`on_writing`/`on_worker` registration, as its q file makes it.

    NOT a Declaration: a reaction has no process of its own - it runs inside
    whichever process publishes `dataset` - so it must never reach the process
    registry. It is read for `uqs job list` and `uqs job remove` alone.
    """

    name: str
    dataset: str
    #: What `on_writing` claims the handler's outputs are; empty for `on`.
    outputs: tuple[str, ...]
    #: The bounded worker an `on_worker` reaction runs, which is also its
    #: name; empty for the others. Its declaration is in the worker's file.
    worker: str = ""


def reaction_calls(source: str) -> list[Reaction]:
    """Every reaction q `source` registers, in order."""
    source = strip_q_comments(source)
    found = []
    for match in _REACTION_RE.finditer(source):
        parts = split_top_level(call_body(source, match.end() - 1))
        if len(parts) < 3:
            continue
        dataset, name = symbols(parts[0]), symbols(parts[1])
        if len(dataset) != 1 or len(name) != 1:
            continue
        outputs = symbols(parts[2]) if match.group(1) == "on_writing" else ()
        worker = name[0] if match.group(1) == "on_worker" else ""
        found.append(Reaction(name[0], dataset[0], outputs, worker))
    return found


def read_file_text(source: str, path: Path) -> list[Declaration]:
    """Every declaration q `source` makes, as if read from `path`."""
    try:
        calls = declaration_calls(source)
    except UqsError as exc:
        raise UqsError(f"{path.name}: {exc}") from None
    return [_declaration(fn, name, fields, path) for fn, name, fields in calls]


def read_file(path: Path) -> list[Declaration]:
    """Every declaration one q file makes, in the order it makes them."""
    return read_file_text(path.read_text(), path)


def declaration_paths(directory: Path) -> list[Path]:
    """The `.q` files under `directory` that q's full load reads, in filename
    order: `.qetl.load.dir_files`'s rule (src/etl/core/declaration_load.q).
    A name starting with "." or "#" is skipped - an editor's lock (`.#job.q`,
    a dangling link) or a hidden copy - which pathlib's `*.q` matches and q
    never loads: a lock crashed plan generation and a hidden copy made a job
    "declared by both" (#3324). Every Python reader of the declaration
    directories lists them through this, so it reads what q loads."""
    return [p for p in sorted(directory.glob("*.q")) if p.name[0] not in ".#"]


def read_declarations(repo_root: Path) -> list[Declaration]:
    """Every job and worker the tree declares, streaming jobs first, each
    directory in filename order - the order src/etl/init.q loads them in."""
    found: list[Declaration] = []
    for directory in (STREAM_DIR, WORKER_DIR):
        for path in declaration_paths(repo_root / directory):
            found.extend(read_file(path))
    return found
