// test_every_worker_runs.q - every declared bounded worker, driven end to end
// on its own fixture (.qt.qpipe.worker_runs).
//
// WHY THIS FILE EXISTS. coverage_baseline.txt carried eighteen `.qpipe.job` names -
// the largest single cluster in it - under the heading that the two workers
// concerned reach "a real database, a real ODBC driver". They do not. A source
// takes the FIXTURE path whenever no credential is set, which is exactly what
// `.qetl.source.has_credentials` decides and what `fetch_window` branches on: a null
// handle reads the fixture. Both workers run to `completed` on it.
//
// So the gap was never external. demo_deals_backfill and demo_events_backfill
// each had a hand-written lifecycle test; eq_orderbook_backfill and
// upstream_trades_backfill had none, and the baseline recorded a reason that
// was not the real one.
//
// GENERIC ON PURPOSE. This drives every worker the tree declares rather than
// naming any, so the fifth worker is covered the day its file lands. Nothing
// here is worker-specific: the window comes from the source's own fixture, the
// target shape from the transform's declared output, and the credential is
// cleared by the source's own variable name.
//
// WHAT IT DOES NOT PROVE. Anything about a real source's schema - the fixtures
// are synthetic by design, and only `.qetl.source.validate_live` against the real
// thing settles that. What it proves is that the FRAMEWORK carries each
// declared worker from init to completed: contract, windowing, transform,
// publication, coverage and cursor.
//
// Load src/init.q, src/etl/init.q, tests/lib/qunit.q and tests/lib/support.q
// before this file.


.qt.qpipe.worker_runs.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

/ Every worker the tree declares, from its file rather than from the registry:
/ the tests register fixture workers into `.qetl.job.bounded.state` at run time, and those
/ have no declaration, no transform and nothing to drive.
.qt.qpipe.worker_runs.workers:{[] .qt.support.etl_declaration_names["src/etl/workers"]}

/ Put one worker in a state where a run can start, and return its spec.
/ .
/ Every step is derived, so adding a worker needs no edit here:
/ .
/   the credential is cleared through the SOURCE's own variable name, which
/   is what selects the fixture path (a set credential would try to connect)
/   the target table is the TRANSFORM's declared output shape, not the
/   fixture's - a transform that reshapes (upstream_trades_to_local) would
/   otherwise publish into a table of the wrong shape and throw `mismatch
/   the window is the fixture's own span, widened by one worker width so the
/   last row falls inside a window rather than on its boundary
/ The run spec a worker reports after init: the spec asked for, its release tagged as the
/ run tags it - with the worker's output revision when it declares one (#1097) and as the
/ fixture's when its source has no credential (#1082).
.qt.qpipe.worker_runs.expected:{[w;spec]
    @[spec;`source_version;.qetl.job.bounded.runtime.run_version[.qetl.job.bounded.def w;]]}

.qt.qpipe.worker_runs.prepare:{[w]
    cfg:.qetl.job.bounded.def w;
    src:.qetl.source.def cfg`source;
    setenv[`$.qetl.source.credential_var cfg`source;""];
    .qetl.job.bounded.state.release_lock w;
    .qetl.job.bounded.state.clear_checkpoint w;
    (cfg`dataset) set 0#(.qetl.transform.def[cfg`transform])`output;
    / The primary input's rows: a source with supporting inputs returns them
    / all from its fixture as a dict of name -> table (#617).
    ts:(.qetl.source.primary[cfg`source;(src`fixture)[]]) src`time_column;
    lo:min ts; hi:(max ts)+cfg`width;
    / A bar-building worker declares align and refuses a range off its grain (#1303).
    if[not null a:cfg`align; n:"j"$a; lo:lo-`timespan$("j"$lo) mod n; hi:hi+`timespan$(neg "j"$hi) mod n];
    `source_version`range_from`range_to!(`wrunv1;lo;hi)}

/ Call one of a worker's stamped methods.
.qt.qpipe.worker_runs.call:{[w;nm] (` sv (.qetl.job.bounded.worker_root,w),nm)}

.qt.qpipe.worker_runs.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_MODE;""];
    }

.qt.qpipe.worker_runs.tearDown_release:{[] {.qt.qpipe.worker_runs.call[x;`cleanup][]} each .qt.qpipe.worker_runs.workers[];}

.qt.qpipe.worker_runs.test_the_scan_found_the_workers:{[t]
    / Without this, every assertion below passes over an empty list.
    .qunit.assertTrue[1<count .qt.qpipe.worker_runs.workers[];
        "more than one worker is declared - otherwise this file proves nothing"]};

.qt.qpipe.worker_runs.test_every_worker_runs_to_completion_on_its_fixture:{[t]
    / The test the baseline was standing in for. Each worker goes init -> run
    / and must finish `completed`, having published at least one row: a run
    / that completed zero windows would satisfy a weaker assertion while
    / proving the lifecycle never started.
    results:{[w]
        spec:.qt.qpipe.worker_runs.prepare[w];
        .qt.qpipe.worker_runs.call[w;`init][spec];
        r:.qt.qpipe.worker_runs.call[w;`run][];
        (w;r`state;0<r`windows_completed;0<r`rows_published)} each .qt.qpipe.worker_runs.workers[];
    bad:results where not {[r] (r[1]=`completed) and r[2] and r 3} each results;
    .qunit.assertEquals[count bad;0;
        "every declared worker completes on its fixture, with windows and rows"]};

.qt.qpipe.worker_runs.test_every_worker_reports_its_spec_after_init:{[t]
    / `spec` reads the state `init` wrote, so it is the cheapest end-to-end
    / check that the two agree - and it enters the stamped delegator, which a
    / structural test cannot.
    bad:{[w]
        spec:.qt.qpipe.worker_runs.prepare[w];
        .qt.qpipe.worker_runs.call[w;`init][spec];
        $[(.qt.qpipe.worker_runs.call[w;`spec][])~.qt.qpipe.worker_runs.expected[w;spec]; (); enlist w]} each .qt.qpipe.worker_runs.workers[];
    .qunit.assertEquals[count raze bad;0;
        "each worker's spec reads back exactly the run spec init was given"]};

.qt.qpipe.worker_runs.test_a_second_run_is_idle_for_every_worker:{[t]
    / Coverage is recorded, so a repeat of the same range has nothing to do.
    / This is retry-safety stated once for every worker rather than per worker.
    bad:{[w]
        spec:.qt.qpipe.worker_runs.prepare[w];
        .qt.qpipe.worker_runs.call[w;`init][spec];
        .qt.qpipe.worker_runs.call[w;`run][];
        .qt.qpipe.worker_runs.call[w;`cleanup][];
        .qt.qpipe.worker_runs.call[w;`init][spec];
        r:.qt.qpipe.worker_runs.call[w;`run][];
        $[0=r`windows_completed; (); enlist (w;r`windows_completed)]} each .qt.qpipe.worker_runs.workers[];
    .qunit.assertEquals[count raze bad;0;
        "a repeated range is fully covered, so the second run does no windows"]};

.qt.qpipe.worker_runs.test_a_dry_run_publishes_nothing_for_every_worker:{[t]
    / Dry run: fetch and transform happen, publication does not. Asserted for
    / every worker, because the flag is read by the shell and a worker that
    / overrode `publish` could ignore it.
    setenv[`UQF_DRY_RUN;"true"];
    bad:{[w]
        cfg:.qetl.job.bounded.def w;
        spec:.qt.qpipe.worker_runs.prepare[w];
        .qt.qpipe.worker_runs.call[w;`init][spec];
        .qt.qpipe.worker_runs.call[w;`run][];
        $[0=count value cfg`dataset; (); enlist (w;count value cfg`dataset)]
        } each .qt.qpipe.worker_runs.workers[];
    setenv[`UQF_DRY_RUN;""];
    .qunit.assertEquals[count raze bad;0;
        "a dry run leaves every worker's target empty"]};

/ Everything durable a run can change, as one comparable value: each file
/ under the status dir by size (the coverage ledger, etl_runs, etl_run_meta,
/ checkpoints), the in-memory ledgers by row count, and the worker's target.
/ Lock files and the per-run Airflow status files are left out - every mode
/ takes and releases the lock, and the status file is how a caller hears the
/ dry run itself finished. That file is asserted on its own, below.
.qt.qpipe.worker_runs.durable:{[w]
    dir:.qetl.job.bounded.state.lock_dir[];
    fs:key hsym `$dir;
    fs:fs where not (fs like "*.lock") or fs like "airflow_status_*";
    sizes:{[dir;f] hcount hsym `$dir,"/",string f}[dir] each fs;
    tabs:`etl_coverage`etl_runs`etl_run_meta;
    rows:{$[x in tables `.; count value x; -1]} each tabs;
    (fs!sizes;tabs!rows;count value (.qetl.job.bounded.def w)`dataset)}

/ THE GUARD AGAINST A DRY RUN THAT IS NOT DRY. Rather than listing what a dry
/ run must not touch - the list that used to leak, because the run ledger,
/ the facts and the store's finish never reached it - this compares
/ everything durable before and after a full run, for every worker. A new
/ write anywhere in the run path fails it, whoever adds it.
.qt.qpipe.worker_runs.test_a_dry_run_leaves_everything_durable_as_it_was:{[t]
    / Attached first, so a run that wrote etl_runs would show up as rows.
    .qetl.run.attach[];
    setenv[`UQF_MODE;"dry_run"];
    bad:{[w]
        spec:.qt.qpipe.worker_runs.prepare[w];
        before:.qt.qpipe.worker_runs.durable[w];
        .qt.qpipe.worker_runs.call[w;`init][spec];
        r:.qt.qpipe.worker_runs.call[w;`run][];
        after:.qt.qpipe.worker_runs.durable[w];
        st:.qt.qpipe.worker_runs.status[w];
        $[(before~after) and (r[`windows_completed]>0) and `completed~st`state; (); enlist (w;before;after;st`state)]
        } each .qt.qpipe.worker_runs.workers[];
    setenv[`UQF_MODE;""];
    .qunit.assertEquals[count raze bad;0;
        "a dry run of every worker fetches and transforms, and leaves every ledger, checkpoint and target as it found them"]};

/ validate and plan never open the source or touch anything durable, and the
/ plan is the run: the windows plan names are the windows a run then
/ completes, and once they are covered the plan is empty.
.qt.qpipe.worker_runs.test_validate_and_plan_touch_nothing_and_plan_what_a_run_does:{[t]
    .qetl.run.attach[];
    bad:{[w]
        spec:.qt.qpipe.worker_runs.prepare[w];
        before:.qt.qpipe.worker_runs.durable[w];
        v:.qetl.job.bounded.validate[w;spec];
        p:.qetl.job.bounded.plan_only[w;spec];
        after:.qt.qpipe.worker_runs.durable[w];
        .qt.qpipe.worker_runs.call[w;`init][spec];
        r:.qt.qpipe.worker_runs.call[w;`run][];
        .qt.qpipe.worker_runs.call[w;`cleanup][];
        again:.qetl.job.bounded.plan_only[w;spec];
        ok:(before~after) and (`validated~v`state) and (`planned~p`state) and
            (p[`planned]=r`windows_completed) and (0<p`planned) and 0=again`planned;
        $[ok; (); enlist (w;v`state;p`planned;r`windows_completed;again`planned)]
        } each .qt.qpipe.worker_runs.workers[];
    .qunit.assertEquals[count raze bad;0;
        "validate and plan write nothing, and plan names exactly the windows a run completes"]};

/ The status file Airflow's sensor polls, as the run left it.
.qt.qpipe.worker_runs.status:{[w]
    path:.qetl.status.status_dir[],"/airflow_status_",string[.qetl.job.bounded.instance w],".txt";
    d:.j.k first read0 hsym `$path;
    @[d;`state;`$]}

/ A real run reports how it ended, in the file an orchestrator reads: the
/ only writer used to be a failure path nothing on the live path called, so
/ Airflow's sensor waited on a file no worker wrote.
.qt.qpipe.worker_runs.test_a_run_reports_completed_then_idle_in_the_status_file:{[t]
    bad:{[w]
        spec:.qt.qpipe.worker_runs.prepare[w];
        .qt.qpipe.worker_runs.call[w;`init][spec];
        .qt.qpipe.worker_runs.call[w;`run][];
        first_run:.qt.qpipe.worker_runs.status[w];
        .qt.qpipe.worker_runs.call[w;`init][spec];
        .qt.qpipe.worker_runs.call[w;`run][];
        second:.qt.qpipe.worker_runs.status[w];
        ok:(`completed~first_run`state) and (0<first_run`rows_published) and `idle~second`state;
        $[ok; (); enlist (w;first_run`state;second`state)]} each .qt.qpipe.worker_runs.workers[];
    .qunit.assertEquals[count raze bad;0;"each worker's status file reads completed, then idle for a covered range"]};

/ A run killed mid-way leaves `running` in the file, and .qetl.status refuses
/ running -> starting. The next run records the dead one as failed, then
/ starts, rather than refusing to start at all.
.qt.qpipe.worker_runs.test_a_run_after_a_crash_records_the_crash_then_starts:{[t]
    w:first .qt.qpipe.worker_runs.workers[];
    spec:.qt.qpipe.worker_runs.prepare[w];
    / Whatever an earlier test left, `failed is always writable and may be
    / followed by `starting - so this sets up the crash from any state.
    .qetl.status.write_status[w;.qetl.job.bounded.instance w;`failed;spec;
        `cursor`rows_published`windows_completed!(0Np;0;0);"earlier test"];
    .qetl.status.write_status[w;.qetl.job.bounded.instance w;`starting;spec;
        `cursor`rows_published`windows_completed!(0Np;0;0);""];
    .qetl.status.write_status[w;.qetl.job.bounded.instance w;`running;spec;
        `cursor`rows_published`windows_completed!(0Np;0;0);""];
    .qt.qpipe.worker_runs.call[w;`init][spec];
    .qunit.assertEquals[(.qt.qpipe.worker_runs.status[w])`state;`starting;"the new run starts after the orphaned one is recorded as failed"]};

/ A run that throws reports `failed` with the error, so the sensor fails the
/ task instead of waiting for it.
.qt.qpipe.worker_runs.test_a_run_that_throws_reports_failed_with_its_error:{[t]
    w:first .qt.qpipe.worker_runs.workers[];
    spec:.qt.qpipe.worker_runs.prepare[w];
    .qt.qpipe.worker_runs.call[w;`init][spec];
    ns:.qetl.job.bounded.def[w]`ns;
    saved:value ` sv ns,`plan;
    (` sv ns,`plan) set {[cursor] '"boom in plan"};
    r:@[{.qt.qpipe.worker_runs.call[x;`run][]};w;{x}];
    (` sv ns,`plan) set saved;
    st:.qt.qpipe.worker_runs.status[w];
    .qunit.assertEquals[(r;st`state;st`error);("boom in plan";`failed;"boom in plan");"the throw is re-raised and recorded"]};

.qt.qpipe.worker_runs.test_every_worker_checkpoints_through_its_own_delegator:{[t]
    / `run` reaches the shell's checkpoint directly, so the stamped
    / `.qpipe.job.<w>.checkpoint` is only entered when a caller uses it - which is
    / why it stays uncovered by the lifecycle test above. Calling it is also
    / the only way to prove the delegator writes where the shell reads.
    bad:{[w]
        spec:.qt.qpipe.worker_runs.prepare[w];
        .qt.qpipe.worker_runs.call[w;`init][spec];
        cursor:spec`range_from;
        .qt.qpipe.worker_runs.call[w;`checkpoint][cursor];
        $[cursor~.qetl.job.bounded.state.load_checkpoint[w;.qt.qpipe.worker_runs.expected[w;spec]]; (); enlist w]} each .qt.qpipe.worker_runs.workers[];
    .qunit.assertEquals[count raze bad;0;
        "the cursor written through each delegator is the cursor the shell stores"]};

/ --- one home for a plant table's shape (#1360) ---------------------------

/ The columns and types of a table, as one comparable value: name and meta
/ type character, in order. Attributes are the plant's and the RDB's business
/ (.qetl.plant.shape strips them), so they are not compared.
/ @param t a table
/ @return a table of column and type
.qt.qpipe.worker_runs.signature:{[t] select c, t from meta t}

/ How a transform output departs from the plant table it writes.
/ .
/ The plant has two conventions for a job's output, and a worker may follow
/ either: `shape` (a writer that keeps `time` - the hdb_* bar
/ workers) or `published` (the plant table minus `time`, which the HDB writer
/ sets from the source's clock). Anything else is a hand-written copy that
/ will not follow the plant when a column is added, retyped or reordered.
/ @param output a transform's declared output table
/ @param dataset the plant table the worker writes
/ @return a short description of the departure, or an empty string when the output is either plant shape
.qt.qpipe.worker_runs.departure:{[output;dataset]
    sig:.qt.qpipe.worker_runs.signature[output];
    $[(sig~.qt.qpipe.worker_runs.signature[.qetl.plant.shape dataset]) or sig~.qt.qpipe.worker_runs.signature[.qetl.plant.published dataset];
      "";
      string[dataset]," output is ",(", " sv string cols output),
        " - neither .qetl.plant.shape nor .qetl.plant.published of it"]}

/ The workers whose dataset is a plant table, with their departure from it.
/ @return a list of strings, one per worker whose output is a hand-written copy
.qt.qpipe.worker_runs.departures:{[]
    r:{[w]
        cfg:.qetl.job.bounded.def w;
        $[cfg[`dataset] in .qetl.plant.names[];
          $[0<count d:.qt.qpipe.worker_runs.departure[(.qetl.transform.def[cfg`transform])`output;cfg`dataset]; (string w),": ",d; ""];
          ""]} each .qt.qpipe.worker_runs.workers[];
    r where 0<count each r}

/ The source lines of every .q file under src/etl, comments dropped.
/ @return a dictionary of file path -> its code lines
.qt.qpipe.worker_runs.etl_code:{[]
    fs:raze {[d] (d,"/"),/:string[f] where (string f:key hsym `$d) like "*.q"} each ("src/etl/transforms";"src/etl/workers";"src/etl/sources");
    fs!{[f] ls:read0 hsym `$f; ls where not "/"=first each ls} each fs}

/ The text of the output argument of a transform's declaration: the second item of
/ define's `inputs`output`fn`examples list, or passthrough's third argument. Comment
/ lines are dropped and the statement's lines joined, then split on the semicolons at
/ the argument list's own depth, outside strings.
/ @param ls the code lines of the file that declares it
/ @param i the index of the line the declaration starts on
/ @return a string, empty when the declaration cannot be read
.qt.qpipe.worker_runs.output_arg:{[ls;i]
    body:ls i+til 60&(count ls)-i;
    body:body where not "/"=first each ltrim each body;
    txt:" " sv body;
    / no bracket in a pattern: `like` and `ss` read [ ] as a character class
    pass:txt like "*.qetl.transform.passthrough*";
    named:first ss[txt;"passthrough"];
    start:$[pass; 1+named+first where "["=named _ txt; 2+first ss[txt;"!("]];
    if[null start; :""];
    txt:start _ txt;
    quoted:1=(sums txt="\"") mod 2;
    / the brackets as character codes: a closing brace in a string ends a multi-line definition at load
    depth:sums (not quoted)*(txt in "c"$40 91 123)-txt in "c"$41 93 125;
    / the list ends where the depth first drops below its own; split it at its own semicolons
    stop:first (where depth<0),count txt;
    semis:where (stop#not quoted) and (stop#depth=0) and (stop#txt)=";";
    args:"\001" vs @[stop#txt;semis;:;"\001"];
    k:$[pass; 2; 1];
    $[k<count args; trim (k _ args) 0; ""]}

/ The output argument with a name followed to its definition in the same file: a source
/ binds its output once (`.qpipe.transform.x.book:.qetl.plant.shape `x`) and declares
/ the transform with that name. One step, the name a whole dotted identifier.
/ @param ls the code lines of the file that declares it
/ @param o the output argument's text, as output_arg returns it
/ @return the definition's right-hand side, or o when it is not a name defined there
.qt.qpipe.worker_runs.resolved_output:{[ls;o]
    if[(0=count o) or not all o in .Q.an,"."; :o];
    at:where ls like o,":*";
    $[count at; trim (1+count o)_ls first at; o]}

/ The workers whose dataset is a plant table but whose transform's declared
/ OUTPUT does not ask .qetl.plant for a shape. Equal today is not derived: a
/ hand-written copy matches the plant until the day the plant moves, and the
/ structural check above cannot see it before then. The output argument is read,
/ not the file (#3270): a file that named .qetl.plant anywhere - an input, a
/ fixture - passed with a hand-written output.
/ @return a list of strings, one per worker whose transform does not derive its output
.qt.qpipe.worker_runs.underived:{[]
    code:.qt.qpipe.worker_runs.etl_code[];
    r:{[code;w]
        cfg:.qetl.job.bounded.def w;
        if[not cfg[`dataset] in .qetl.plant.names[]; :""];
        / No bracket in the pattern: `like` reads [ ] as a character class.
        decl:"*`",string[cfg`transform],";*";
        at:{[decl;ls] where (ls like decl) and ((ls like "*define*") or ls like "*passthrough*")}[decl] each code;
        homes:where 0<count each at;
        outs:{[code;at;f] .qt.qpipe.worker_runs.resolved_output[code f;.qt.qpipe.worker_runs.output_arg[code f;first at f]]}[code;at] each homes;
        derives:{[o] (o like ".qetl.plant.shape*") or o like ".qetl.plant.published*"} each outs;
        $[(0=count homes) or all derives; ""; (string w),": ",string[cfg`transform]," is declared in ",(", " sv homes)," with output ",(" | " sv outs),", not .qetl.plant.shape or .qetl.plant.published"]}[code] each .qt.qpipe.worker_runs.workers[];
    r where 0<count each r}

.qt.qpipe.worker_runs.test_the_derivation_check_reads_the_output_argument_not_the_file:{[t]
    / An input taken from the plant and a hand-written output: the file names .qetl.plant, the output does not (#3270).
    copied:(".qetl.transform.define[`synthetic_copy;`inputs`output`fn`examples!(";
        "    enlist[`batch]!enlist .qetl.plant.columns[`trades;`sym`price];";
        "    / a hand-copied output (";
        "    ([] sym:`symbol$(); price:`float$());";
        "    {[batch] batch};";
        "    ())];");
    .qunit.assertEquals[.qt.qpipe.worker_runs.output_arg[copied;0];"([] sym:`symbol$(); price:`float$())";"define: the second item of the list"];
    passed:enlist ".qetl.transform.passthrough[`synthetic_pass;`batch;.qetl.plant.published `trades;.qt.fixture.rows[]];";
    .qunit.assertEquals[.qt.qpipe.worker_runs.output_arg[passed;0];".qetl.plant.published `trades";"passthrough: the third argument"];
    / a sidecar bundle's source binds the output to a name first (#3270)
    bound:(".qpipe.transform.synthetic.book:.qetl.plant.shape `trades";"x:1");
    .qunit.assertEquals[.qt.qpipe.worker_runs.resolved_output[bound;".qpipe.transform.synthetic.book"];".qetl.plant.shape `trades";"a name is followed to its definition"];
    .qunit.assertEquals[.qt.qpipe.worker_runs.resolved_output[bound;".qpipe.transform.other.book"];".qpipe.transform.other.book";"a name defined elsewhere is left as it is, and judged so"]};

.qt.qpipe.worker_runs.test_a_plant_table_worker_derives_its_output_from_the_plant:{[t]
    .qunit.assertEquals[.qt.qpipe.worker_runs.underived[];();
        "declare the transform's output with .qetl.plant.shape or .qetl.plant.published, not a copy"]};

.qt.qpipe.worker_runs.test_a_workers_output_is_its_plant_tables_shape:{[t]
    / `prepare` takes the target shape from the transform's declared output,
    / which is only as good as its source. Three transforms hand-copied the plant schema
    / (#1360) and each would have kept writing the old shape into HDB
    / partitions after a column moved in plant_tables.q.
    .qunit.assertEquals[.qt.qpipe.worker_runs.departures[];();
        "derive the output with .qetl.plant.shape or .qetl.plant.published"]};

.qt.qpipe.worker_runs.test_a_hand_copied_output_is_a_departure:{[t]
    / The gate must be able to fail: each way a copy drifts.
    base:.qetl.plant.published `crypto_markout;
    .qunit.assertEquals[.qt.qpipe.worker_runs.departure[base;`crypto_markout];"";"the derived output agrees"];
    .qunit.assertEquals[.qt.qpipe.worker_runs.departure[.qetl.plant.shape `crypto_book_1s;`crypto_book_1s];"";"the time-keeping convention agrees"];
    retyped:update markout_bps:`long$() from base;
    reordered:(reverse cols base)#base;
    extra:update added:`long$() from base;
    dropped:(cols[base] except `ref_t1)#base;
    found:.qt.qpipe.worker_runs.departure[;`crypto_markout] each (retyped;reordered;extra;dropped);
    .qunit.assertTrue[all 0<count each found;"a retyped, reordered, extended or shortened copy is each refused"];
    .qunit.assertTrue[(first found) like "crypto_markout output is *";"and the message names the table"]};
