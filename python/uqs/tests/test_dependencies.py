"""The process dependency graph, and the warnings derived from it (#290)."""

from __future__ import annotations

from dataclasses import replace
from pathlib import Path

from uqs.model import dependencies, profiles
from uqs.model.registry import PIPELINES
from uqs.model.schemas import _DEFINITION
from uqs.paths import TABLES_FILE, paths_for_root, repo_root
from uqs.stack import deployment

#: Every pipeline by procname, for the tests that look one up.
BY_NAME = {p.procname: p for p in PIPELINES}


def test_every_declared_input_has_a_named_source():
    """No input table may be a dead end.

    A process subscribing to a table with neither a declared producer nor
    a connector that produces it is one that can never receive anything, and
    nothing else in the tree would say so - the subscription itself
    succeeds, because the table is defined on the plant either way.
    """
    # Checked against the declarations themselves, not only against the
    # derived listing: a listing that dropped the unfed rows would pass a
    # check made only on what it kept.
    producers = dependencies.producers_by_table()
    external = dependencies.external_producers(Path(__file__).resolve().parents[3])
    needs = {
        (process, table)
        for process, tables in dependencies.inputs_by_process().items()
        for table in tables
    }
    assert needs, "no process declares an input, so this proves nothing"
    for process, table in sorted(needs):
        assert producers.get(table) or table in external, (
            f"{process} subscribes to {table!r}, which nothing "
            "publishes and no external source claims"
        )
    rows = dependencies.dependency_rows()
    assert {(row["process"], row["needs"]) for row in rows} == needs, (
        "the listing behind `uqs graph --upstream --offline` must show every "
        "declared input, the unfed ones included"
    )
    for row in rows:
        assert row["published_by"].value, (
            f"{row['process']} subscribes to {row['needs']!r}, which nothing "
            "publishes and no external source claims"
        )


def test_an_unfed_input_is_listed_rather_than_dropped():
    """The listing is what an operator reads to find a dead end, so an input
    nothing publishes must appear in it - as "nothing declares" - and not be
    left out. The tree has no such input today, which is why the check above
    cannot see a listing that drops one: this one invents it."""
    orphan = replace(
        BY_NAME["cross1"],
        procname="orphan1",
        subscribe_to=("no_such_table_anywhere",),
        publishes=(),
    )
    rows = dependencies.dependency_rows([*PIPELINES, orphan])
    mine = [row for row in rows if row["process"] == "orphan1"]
    assert [row["needs"] for row in mine] == ["no_such_table_anywhere"]
    assert mine[0]["published_by"].value == []
    assert str(mine[0]["published_by"]) == dependencies.NOTHING_DECLARES


def test_every_produced_table_is_one_the_tree_or_a_bundle_defines():
    """The other direction, so what the connectors produce cannot rot (#1776).

    A connector's `produces` names a table the stack's tables define, or one
    its sidecar bundle's tables.q does. Subscription is not required: the list
    is derived, so it includes tables nothing subscribes to - crypto_sim_fills,
    paper fills nothing in the tree reads - and a `produces` naming a table no
    file defines would silently excuse whatever later takes that name.
    """
    root = Path(__file__).resolve().parents[3]
    defined = set(_DEFINITION.findall((root / TABLES_FILE).read_text()))
    for tables in sorted((root / "sidecars").glob("*/tables.q")):
        defined |= set(_DEFINITION.findall(tables.read_text()))
    produced = dependencies.external_producers(root)
    assert produced, "the tree's own connectors produce tables"
    undefined = sorted(set(produced) - defined)
    assert not undefined, f"connectors produce tables no tables file defines: {undefined}"


def test_a_consumer_started_alone_is_warned_about():
    """The case that prompted this.

    `uqs start superbook1` brings up a process that subscribes to
    `market_data` successfully, heartbeats, reports `up`, and receives
    nothing - because marketdata1 is not running and nothing said so.
    """
    warnings = dependencies.unfed_inputs("superbook1", running=set())
    assert len(warnings) == 1, warnings
    assert "market_data" in warnings[0]
    assert "marketdata1" in warnings[0]


def test_starting_a_whole_chain_at_once_is_silent():
    """Processes named in the same invocation count as present.

    Otherwise the recommended command for the direct-arbitrage chain would
    warn about two of the three processes it is itself starting, and a
    warning that fires on correct usage trains the reader to ignore it.
    """
    chain = {"marketdata1", "superbook1", "arbitrage1"}
    running = chain | {"fxfeed1", "fxorderbookfeed1"}
    for procname in sorted(chain):
        # marketdata1 also reads crypto_book, whose normal source is outside
        # the stack: that note is context (see the test below), not a fault.
        faults = [w for w in dependencies.unfed_inputs(procname, running) if "unless" not in w]
        assert faults == [], faults


def test_an_external_source_is_context_not_a_fault():
    """crypto_book has a declared producer AND an external one.

    cryptomock1 is off by default precisely so it does not interleave with
    cryptorust's recorder, which is the normal source; booklevelsmock1 likewise
    for book_levels and a site's LP gateway (#3581). Reporting marketdata1
    as broken on every healthy stack would be a warning that is usually wrong.
    """
    running = {"fxfeed1", "fxorderbookfeed1", "marketdata1"}
    warnings = dependencies.unfed_inputs("marketdata1", running=running)
    assert [w.split("`")[1] for w in warnings] == ["crypto_book", "book_levels"]
    assert "cryptorust" in warnings[0]
    assert "LP book gateway" in warnings[1]
    assert all("unless" in w for w in warnings)


def test_only_running_processes_are_reported_as_starved():
    """A stopped consumer with a stopped producer is a stopped chain, not a
    fault. Only a process that is up while receiving nothing is worth a
    line, because that is the state with no other symptom."""
    assert dependencies.starved_processes(running=set()) == {}
    starved = dependencies.starved_processes(running={"superbook1"})
    assert set(starved) == {"superbook1"}


def test_what_the_profile_leaves_unfed_on_purpose_is_no_starvation():
    """X02: a crypto stack's normalizers read FX tables its profile leaves out on
    purpose, and were called idle and told to start the FX feeds."""
    members = set(profiles.resolve(["crypto"]))
    assert set(dependencies.starved_processes(members)) == {"executions1", "marketdata1"}
    unfed = profiles.unfed_inputs(["crypto"])
    assert dependencies.starved_processes(members, unfed=unfed) == {}
    assert "marketdata1" in dependencies.starved_processes({"marketdata1"}), "unless exempted"


def test_a_deployment_that_holds_the_profile_leaves_its_inputs_unfed(monkeypatch):
    paths = paths_for_root(repo_root())
    crypto = profiles.resolve(["crypto"])
    monkeypatch.setattr(deployment, "members", lambda p: crypto)
    assert deployment.left_unfed(paths) == profiles.unfed_inputs(["crypto"])
    monkeypatch.setattr(deployment, "members", lambda p: (*crypto, "fxfeed1", "fxorderbookfeed1"))
    assert ("marketdata1", "quote") not in deployment.left_unfed(paths), "its feed is deployed"
    monkeypatch.setattr(deployment, "members", lambda p: profiles.resolve(["essential"]))
    assert deployment.left_unfed(paths) == frozenset()
    monkeypatch.setattr(deployment, "members", lambda p: None)
    assert deployment.left_unfed(paths) == frozenset()


def test_the_start_advice_is_scoped_to_the_runtime_it_was_given_under(monkeypatch):
    """V02: `uqs start fxfeed1` pasted bare starts the default runtime's feed."""
    monkeypatch.setenv("UQS_RUNTIME", "crypto")
    lines = dependencies.unfed_inputs("superbook1", running=set())
    assert lines and all("`uqs --runtime crypto start " in line for line in lines)


def test_the_start_advice_names_the_base_port_it_was_given():
    """Health #8: `uqs status --base-port N` advised a bare `uqs start`, which
    reaches the runtime's own port, not the stack it was about."""
    (line,) = dependencies.unfed_inputs("superbook1", running=set(), base_port=17123)
    assert "start marketdata1 --base-port 17123`" in line


def test_feeding_is_judged_by_the_runtimes_own_processes():
    """Health #9: the fx runtime has no cryptomock1, so marketdata1's crypto_book
    was advised `uqs start cryptomock1` - a process fx cannot start - rather than
    named as coming from outside the stack."""
    fx = deployment.pipelines(paths_for_root(repo_root(), "fx"))
    running = {"fxfeed1", "fxorderbookfeed1", "marketdata1"}
    (crypto_book,) = [
        w for w in dependencies.unfed_inputs("marketdata1", running, fx) if "`crypto_book`" in w
    ]
    assert "start cryptomock1" not in crypto_book and "no process in this stack" in crypto_book
    assert "start cryptomock1" in " ".join(dependencies.unfed_inputs("marketdata1", running))


def test_a_dynamic_subscriber_declares_no_inputs_to_check():
    """tap1 chooses its tables at runtime from -tables, so there is no fixed
    edge to check and it must not be reported as depending on nothing."""
    assert "tap1" not in dependencies.inputs_by_process()
    assert dependencies.unfed_inputs("tap1", running=set()) == []


def test_the_graph_is_the_one_the_generated_schema_is_built_from():
    """Producers come from the same `_publishers` that generates database.q.

    Two derivations of "who publishes what" could disagree, and then the
    warning would describe a different system from the one running.
    """
    invented = replace(
        BY_NAME["cross1"],
        procname="ghost1",
        subscribe_to=(),
        publishes=("market_data",),
    )
    producers = dependencies.producers_by_table([*PIPELINES, invented])
    assert producers["market_data"] == {"marketdata1", "ghost1"}


def test_outputs_resolve_the_same_way_the_generated_schema_does():
    """A pipeline's outputs are its explicit `publishes` if it declares one,
    otherwise its single `table` - the rule `_publishers` applies. Two
    derivations of "what does this publish" could disagree, and then the
    summary's Outputs column would describe a different system from the one
    whose tables the plant defines."""
    outputs = dependencies.outputs_by_process()
    assert outputs["cryptomock1"] == ("crypto_book", "crypto_trades", "crypto_public_trades")
    assert outputs["fxfeed1"] == ("quote",)


def test_depends_on_names_processes_not_tables():
    """`inputs_by_process` answers "what table does this need"; this answers
    "who do I have to start to get it", which is the question behind every
    `up, but idle` process."""
    depends = dependencies.depends_on_by_process()
    assert "executions1" in depends["posbook1"]
    assert "marketdata1" in depends["posbook1"]
    assert "executions" not in depends["posbook1"], "processes, not tables"


def test_a_table_produced_outside_the_process_list_is_named_as_external():
    """ "nothing in this list provides it" and "nothing provides it" are
    different facts, and only one of them is a problem. Dropping the edge
    would report kafka_flow1 as depending on nothing but the q feed."""
    depends = dependencies.depends_on_by_process()
    assert any("external" in d for d in depends["kafka_flow1"])


def test_a_process_is_never_its_own_dependency():
    """A normalizer republishes onto tables it also reads from, so a naive
    lookup makes it depend on itself - which reads as a cycle the operator
    has to resolve, and there is nothing to resolve."""
    for procname, sources in dependencies.depends_on_by_process().items():
        assert procname not in sources


def test_every_backfill_shows_what_it_reads_writes_and_needs():
    """A backfill has no tickerplant edge, so before its worker's own
    declaration was read its summary row was all dashes."""
    edges = dependencies.worker_edges()
    backfills = {p.procname for p in PIPELINES if p.worker is not None}
    assert set(edges) == backfills
    for procname, (reads, writes, needs) in edges.items():
        assert reads and writes and needs, f"{procname} has an empty edge: {edges[procname]}"


def test_a_backfill_names_its_source_as_external_and_its_dataset_as_output():
    pipeline = BY_NAME["upstream_backfill1"]
    reads, writes, needs = dependencies.worker_edges([pipeline])["upstream_backfill1"]
    assert reads == ("upstream_trades (source)",)
    assert writes == ("imported_trades",)
    assert needs == ("(upstream_trades: external)",)


def test_a_backfills_source_never_makes_it_look_starved():
    """Its source is outside the stack - nothing in the process list could
    publish it - so it is not a tickerplant input to warn about."""
    backfills = [p.procname for p in PIPELINES if p.worker is not None]
    assert not set(backfills) & set(dependencies.inputs_by_process())
    assert dependencies.starved_processes(backfills) == {}
