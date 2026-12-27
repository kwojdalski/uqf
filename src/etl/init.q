/ etl/init.q - loads the ETL tree in dependency order. One list, used by both
/ a running process and the test suite.
/ .
/ Why this file exists: until it did, nothing loaded the ETL tree as a whole.
/ Each worker was loaded piecemeal and tests/run_tests.q held the only
/ complete, correctly-ordered list anywhere in the repository. So .qetl.dag's job
/ graph - the whole point of which is that a q PROCESS can order and draw its
/ own DAG - existed only inside the test suite. A capability that works only
/ under the test runner is not a capability.
/ .
/ It also removes a duplicate. run_tests.q keeps two hardcoded lists (the
/ files it loads and the nsList of namespaces it runs), and forgetting the
/ second means tests silently never run. This takes the ETL half of the first
/ list out of that file, so there is one place to add an ETL module.
/ .
/ THE ORDER IS LOAD-BEARING, and not obvious from the filenames:
/ .
/   materialisation before worker_runtime - .qetl.job.bounded.runtime.remaining calls .qetl.coverage
/   dag         before  pipeline_dag     - the generated bridge defines
/                                          .qetl.dag.register_pipelines, which
/                                          calls .qetl.dag.register
/   core        before  sources/workers  - a declaration registers itself on
/                                          load, so the registry it registers
/                                          into has to exist
/ .
/ run.q sits after materialisation.q by READABILITY, not by necessity:
/ .qetl.run.record
/ calls .qetl.coverage.require_interval and .qetl.coverage.stage_completion reads
/ .qetl.run.current[], so the two reference each other and q's call-time binding
/ resolves both whichever order they load in. Both calls are additionally
/ protected, because several minimal loaders pull in materialisation.q without the
/ rest of the tree and a missing .qetl.run must degrade to an unattributed
/ materialisation rather than an error.
/ .
/ NOT every loader should use this file. tests/q/try_acquire.q,
/ read_checkpoint.q, run_backfill_process.q and smoke_external_metadata.q
/ deliberately load a minimal subset - they are small scripts run as CHILD
/ processes to prove one thing (a lock is exclusive; a real source's metadata
/ matches its declaration), and pulling in the whole tree would be slower and,
/ for the smoke script, wrong: it runs outside a worker on purpose, which is
/ why it reads getenv rather than .qetl.cfg. Those are minimal by intent, not
/ oversights to tidy into full loads.
/ .
/ Assumes src/init.q has already been loaded: the ETL tree uses the library's
/ own namespaces. Run from the repository root, like every other loader here.

\l src/etl/core/process_name.q
\l src/etl/core/status.q
\l src/etl/core/backfill_state.q
\l src/etl/core/backfill_checkpoint.q
\l src/etl/core/lock_wait.q
\l src/etl/core/bounded_contract.q
\l src/etl/core/log.q
\l src/etl/core/metrics.q
\l src/etl/core/metrics_progress.q
\l src/etl/core/append_log.q
\l src/etl/core/query_log.q
\l src/etl/core/coercion.q
\l src/etl/core/declared.q
\l src/etl/core/venue_market.q
\l src/etl/core/intervals.q
\l src/etl/core/materialisation.q
\l src/etl/core/materialisation_versions.q
\l src/etl/core/mapped_books.q
\l src/etl/core/mapped_depth.q
\l src/etl/core/mapped_pointers.q
\l src/etl/core/mapped_windows.q
\l src/etl/core/reference_variant.q
\l src/etl/core/reference_library.q
\l src/etl/core/reference_consolidated.q
\l src/etl/core/reference_persistent.q
\l src/etl/core/variant_run.q
\l src/etl/core/reference_policy.q
\l src/etl/core/refprice.q
\l src/etl/core/compression.q
\l src/etl/core/run.q
\l src/etl/core/config_snapshot.q
\l src/etl/core/io_fill.q
\l src/etl/core/io_manager.q
\l src/etl/core/io_hdb_whole.q
\l src/etl/core/io_hdb.q
\l src/etl/core/io_hdb_staging.q
\l src/etl/core/io_hdb_held.q
\l src/etl/core/io_hdb_window.q
\l src/etl/core/io_hdb_claims.q
\l src/etl/core/io_hdb_stream.q
\l src/etl/core/hdb_history.q
\l src/etl/core/io_hdb_eod.q
\l src/etl/core/io_hdb_scoped.q
\l src/etl/core/io_remote.q
\l src/etl/core/io_remote_chunks.q
\l src/etl/core/io_remote_spool.q
\l src/etl/core/io_remote_contract.q
/ odbc.q only defines .odbc; odbc.so is bound on first use (.odbc.bind), so it
/ loads on any interpreter and singlestore_odbc.q needs no load of its own.
\l src/etl/core/odbc.q
\l src/etl/core/singlestore_odbc.q
\l src/etl/core/heartbeat.q
\l src/etl/core/dag.q
\l src/etl/core/react.q
\l src/etl/core/react_outcomes.q
\l src/etl/core/react_replay.q
\l src/etl/generated/pipeline_dag.q
\l src/etl/core/declaration_load.q
\l src/etl/generated/load_plan.q
\l src/etl/generated/ipc_far_side.q
/ The declared reference variants (#2289): every .q file under src/etl/core/variants registers variants on load. Globbed like
/ the declaration directories below, so adding a variant means adding a file and nothing else - but loaded here, with the
/ core, because a spec names a variant and the transforms that check the name load before the declarations.
.qetl.load.one each .qetl.load.dir_files "src/etl/core/variants";
/ Flow segmentation (#3014), whole, from its one loader (#3042): its core, the invented flow its examples use and the shipped
/ segmentations. A leaf - nothing else calls it - so removing it starts with this line; segment.q says the rest.
\l src/etl/core/segment.q
\l src/etl/core/worker_config.q
\l src/etl/core/window_order.q
\l src/etl/core/run_settings.q
\l src/etl/core/bounded_conflict.q
\l src/etl/core/worker_runtime.q
\l src/etl/core/worker_authority.q
\l src/etl/core/worker_dependencies.q
\l src/etl/core/continuous_state.q
\l src/etl/core/transform.q
\l src/etl/core/source_contract.q
\l src/etl/core/source_transports.q
\l src/etl/core/source_registry.q
\l src/etl/core/source_validation.q
\l src/etl/core/source_credentials.q
\l src/etl/core/source_zones.q
\l src/etl/core/source_local_hdb.q
\l src/etl/core/stranded_fills.q
/ unparse is vendored and optional: a release carries no lib/, and a tree
/ without it renders every query as a parse tree (qsql_text.q). It is loaded here
/ because this plan is what knows the repository root; a declaration loading it
/ itself would be reading the working directory (#2653).
if[not ()~key `:lib/unparse/unparse.q; system "l lib/unparse/unparse.q"];
\l src/etl/core/qsql_text.q
\l src/etl/core/source_fetch.q
\l src/etl/core/partition_span.q
\l src/etl/core/source_hdb_read.q
\l src/etl/core/source_csv.q
\l src/etl/core/source_fills.q
\l src/etl/core/source_batch_read.q
\l src/etl/core/live_check.q
\l src/etl/core/bounded_connect.q
\l src/etl/core/bounded_ready.q
\l src/etl/core/job_facts.q
\l src/etl/core/bounded_define.q
\l src/etl/core/bounded_worker.q
\l src/etl/core/bounded_window.q
\l src/etl/core/bounded_run_ledger.q
\l src/etl/core/bounded_pin.q
\l src/etl/core/bounded_stop.q
\l src/etl/core/bounded_metrics.q
\l src/etl/core/bounded_outputs.q
\l src/etl/core/twin.q
\l src/etl/core/bounded_batching.q
\l src/etl/core/bounded_batch_read.q
\l src/etl/core/bounded_flags.q
\l src/etl/core/bounded_days.q
\l src/etl/core/bounded_empty.q
\l src/etl/core/once.q
\l src/etl/core/bounded_once.q
\l src/etl/core/stream_health.q
\l src/etl/core/uptime.q
\l src/etl/core/retention.q
\l src/etl/core/stream_serial.q
\l src/etl/core/stream_rows.q
\l src/etl/core/stream_job.q
\l src/etl/core/stream_buffer.q
\l src/etl/core/stream_carry.q
\l src/etl/core/stream_hdb.q
\l src/etl/core/stream_defaults.q
\l src/etl/core/stream_replay_guard.q
\l src/etl/core/stream_outputs.q
\l src/etl/core/stream_registries.q
\l src/etl/core/stream_carry_recovery.q
\l src/etl/core/stream_delivery.q
\l src/etl/core/stream_poll.q
\l src/etl/core/stream_once.q
\l src/etl/core/webhook.q
\l src/etl/core/config_audit.q
\l src/etl/core/normalizer.q
\l src/etl/core/normalizer_rebuild.q
\l src/etl/core/kafka_topics.q
\l src/etl/core/fix.q
\l src/etl/core/fix_dialect.q
\l src/etl/core/kafka_ingest.q
\l src/etl/core/kafka_diagnostics.q
\l src/etl/core/kafka_decoder.q
\l src/etl/core/horizon.q
\l src/etl/core/horizon_reference.q
\l src/etl/core/horizon_shared.q
\l src/etl/core/bars.q
\l src/etl/core/rolling.q
\l src/etl/core/enrich.q
\l src/etl/core/log_tail.q
\l src/etl/core/tick.q
\l src/etl/core/verify_schema.q
\l src/etl/core/verify_capture.q
\l src/etl/core/verify_snapshot.q
\l src/etl/core/verify_compare.q
\l src/etl/core/verify_complete.q
\l src/etl/core/verify_behaviour.q
\l src/etl/core/verify_behaviour_bounded.q
\l src/etl/core/verify_report.q
\l src/etl/core/compare.q
/ Every plant table's schema, before any job that publishes or reads one: the
/ .qetl.plant API first, since the declarations call it (#2503).
\l src/etl/plant_registry.q
\l src/etl/plant_tables.q
/ An attachment's tables in the pack's schema file, after the tree's own (#2801).
.qetl.plant.adopt_attached .qetl.plant.vendored_path;

/ How the HDB's tables are compressed, declared against the plant just loaded.
\l src/etl/compression_policy.q

/ The invented market the demo's feeds publish and its jobs consume. Before
/ the core declarations, because a job filters on .qf.demo.pairs.
\l src/etl/synthetic_market.q

/ Declarations last. Each registers itself on load, so that a declaration and
/ its implementation cannot drift - there is no way to have one without the
/ other.
/ .
/ GLOBBED, not listed. Every .q file in these directories is loaded, so
/ adding a source, a worker, a streaming job or a reaction means adding the file and
/ nothing else. What this replaced was twenty-six \l lines - a hand-kept copy
/ of `ls`, which had to be edited in the right place and whose failure mode
/ was a file nobody loaded.
/ .
/ Shared transforms load after sources and before either job family.
/ The DIRECTORY order is load-bearing: .qetl.job.bounded.define looks its source up at
/ define time, so a worker whose source has not loaded aborts with a bare
/ `.qpipe.source.<name> from inside a declaration that looks fine.
/ .
/ Within a directory the order is alphabetical, and a file that depends on
/ another in it at load time must say so in .qetl.load.after below (#3155) -
/ the shared markout transforms do; a gate loads the tree with every other
/ tie broken in reverse, so leaning on the alphabet instead fails. A declaration that needs a
/ table's schema takes it from .qetl.plant, which loaded above - never from a
/ peer job's namespace. superbook.q and cross_arbitrage.q once read
/ .qpipe.job.market_data and .qpipe.job.superbook here, which made this
/ function take a hand-kept list of files to load first (#731).

/ SELECTIVE when the process says what it runs (#902): a process that sets
/ .qetl.load.only before loading this file - its procname, or job names -
/ loads only those declarations and what they reach, so a job whose table this
/ deployment's schema lacks cannot stop an unrelated process starting. See
/ src/etl/core/declaration_load.q. The order is the same either way; a
/ selected load is this one with files left out.
/ .
/ Reactions last: a reaction names the dataset it watches, which a worker above
/ fills. Unlike the four directories above, this one may be absent or hold no q
/ at all - a tree need have no reactions, and `uqs job remove` of the last one
/ leaves the directory empty - so it is loaded only when there is something to
/ load, rather than throwing the way an empty sources/ rightly does.
/ .
/ The few files that DO read a peer at load time say so here (#3155), rather
/ than leaning on the alphabet: each file, then the peers in its own
/ directory that must load before it. .qetl.load.sort honours this and breaks
/ every other tie alphabetically; tests/q/run_declaration_load_order.q breaks
/ them in reverse, so a load-time read of a peer missing here fails the suite.
/ (Documented where it is declared: src/etl/core/declaration_load.q.)

.qetl.load.after:{[pairs] d:"src/etl/transforms/"; (`$d,/:pairs[;0])!{[d;p] `$d,/:p}[d] each pairs[;1]} (
    ("markout_core.q";enlist "config_markout.q");
    ("markout_variants.q";enlist "markout_core.q");
    ("fx_markout.q";("config_markout.q";"fx_domain.q"));
    ("fx_markout_outputs.q";enlist "fx_markout.q");
    ("eq_markout_outputs.q";("config_markout.q";"eq_domain.q"));
    ("crypto_markout_outputs.q";("config_markout.q";"crypto_markout.q"));
    ("crypto_trade_markout_outputs.q";enlist "crypto_markout_outputs.q"));
.qetl.load.declarations "src/etl/",/:("sources";"transforms";"workers";"streaming";"reactions");
/ .
/ Then the graph those declarations form must be acyclic (#1090): the check is
/ here, at load, because nothing else in a running process asks for an order.
.qetl.dag.check_acyclic[];
/ And every declared twin must name a streaming job that loaded (#2103): a typo in
/ twin_of would otherwise never be checked. A partial load (.qetl.load.only) lacks
/ jobs on purpose, so only the full one asks.
if[0=count `only`only_sources inter key `.qetl.load; .qetl.twin.require_resolved[]];
