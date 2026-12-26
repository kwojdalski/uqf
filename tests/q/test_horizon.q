/ test_horizon.q - .qetl.job.stream.horizons: a job that evaluates each event
/ once its horizon has passed (#945).
/ .
/ A small transform of its own - each event priced at the latest reference
/ mid at or before event time + 1s - so the shell is tested apart from the
/ markouts that use it (test_stream_job.q, test_crypto_markout.q).


/ The jobs this suite defines are process-global; leave the registry as found (#1375).
.qt.qetl.job.stream.horizons.beforeNamespace_save_jobs:{[] .qt.support.save_stream_jobs[`.qt.qetl.job.stream.horizons]}
.qt.qetl.job.stream.horizons.afterNamespace_restore_jobs:{[] .qt.support.restore_stream_jobs[`.qt.qetl.job.stream.horizons]}

/ So are the horizontest_* transforms it defines: left registered, a later suite
/ scanning .qetl.transform.defined[] judges them as the tree's own (#2506).
/ Each test defines the ones it needs, guarded on whether they already exist.
.qt.qetl.job.stream.horizons.afterNamespace_drop_transforms:{[]
    t:.qetl.transform.defined[];
    .qt.support.drop_rows[`.qetl.transform.registry;t where t like "horizontest_*"];
    }

.qt.qetl.job.stream.horizons.test_the_suite_leaves_no_transform_of_its_own:{[]
    .qt.qetl.job.stream.horizons.define_transform[];
    .qt.qetl.job.stream.horizons.afterNamespace_drop_transforms[];
    t:.qetl.transform.defined[];
    .qunit.assertEquals[t where t like "horizontest_*";`symbol$();"no horizontest_* transform outlives the suite"];
    }

.qt.qetl.job.stream.horizons.t0:2026.10.09D10:00:00

.qt.qetl.job.stream.horizons.events:([] time:`timestamp$(); sym:`symbol$(); px:`float$())
.qt.qetl.job.stream.horizons.refs:([] time:`timestamp$(); sym:`symbol$(); mid:`float$())
.qt.qetl.job.stream.horizons.priced:([] sym:`symbol$(); event_time:`timestamp$(); px:`float$(); ref:`float$())

/ the as-of mid at time+1s, per event
.qt.qetl.job.stream.horizons.price:{[e;r]
    q:select sym, time:time+0D00:00:01, event_time:time, px from e;
    j:aj[`sym`time;q;`sym`time xasc r];
    select sym, event_time, px, ref:mid from j}

.qt.qetl.job.stream.horizons.define_transform:{[]
    if[`horizontest_px in .qetl.transform.defined[]; :()];
    .qetl.transform.define[`horizontest_px;`inputs`output`fn`examples!(
        `events`refs!(.qt.qetl.job.stream.horizons.events;.qt.qetl.job.stream.horizons.refs);
        .qt.qetl.job.stream.horizons.priced;
        .qt.qetl.job.stream.horizons.price;
        enlist `inputs`expected!(
            `events`refs!(([] time:enlist .qt.qetl.job.stream.horizons.t0; sym:enlist `a; px:enlist 1f);
                ([] time:.qt.qetl.job.stream.horizons.t0+0D00:00:00.5 0D00:00:05; sym:`a`a; mid:1.5 9f));
            ([] sym:enlist `a; event_time:enlist .qt.qetl.job.stream.horizons.t0; px:enlist 1f; ref:enlist 1.5)))];
    }

.qt.qetl.job.stream.horizons.decl:{[] `procname`events`reference`transform`outputs`horizon`period`ephemeral!(
    `hzt1;`hz_events;`hz_refs;`horizontest_px;enlist `hz_priced;0D00:00:01;0D00:00:01;"a test fixture")}

/ one process per job, as .qetl.job.stream.define insists
.qt.qetl.job.stream.horizons.decl_for:{[nm] @[.qt.qetl.job.stream.horizons.decl[];`procname;:;`$string[nm],"1"]}

.qt.qetl.job.stream.horizons.sent:()

/ A horizon job named nm, its publish wired to a recorder.
.qt.qetl.job.stream.horizons.job:{[nm;extra]
    .qt.qetl.job.stream.horizons.define_transform[];
    / a reference-ready job must declare expire_after (#3614); ten days, unless a test says otherwise
    .qetl.job.stream.at_horizons[nm;.qt.qetl.job.stream.horizons.decl_for[nm],(enlist[`expire_after]!enlist 10D),extra];
    `.qt.qetl.job.stream.horizons.sent set ();
    .qetl.job.stream.wire[nm;{[t;x] .qt.qetl.job.stream.horizons.sent,:enlist (t;x); count x}];
    nm}

.qt.qetl.job.stream.horizons.ns:{[nm;k] get ` sv (.qetl.job.stream.namespace nm),k}

.qt.qetl.job.stream.horizons.ev:{[s;tm] ([] time:enlist tm; sym:enlist s; px:enlist 1f)}
.qt.qetl.job.stream.horizons.rf:{[s;tms;mids] ([] time:tms; sym:(count tms)#s; mid:mids)}

/ --- declaring -----------------------------------------------------------

/ A job file loaded twice re-declares a live job (#2858): the refusal must
/ leave its pending events and its wired publish as they were.
/ The horizon is measured from event_time: a float column was accepted and
/ every event was scored the moment it arrived (#2855).
.qt.qetl.job.stream.horizons.test_an_event_time_that_is_not_a_timestamp_column_is_refused:{[t]
    .qt.qetl.job.stream.horizons.define_transform[];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_x;];.qt.qetl.job.stream.horizons.decl[],`event_time`lateness!(`px;0D);
        "*horizon job hz_x's event_time px is not a timestamp column of the events input - it is of type f*";"a float column"];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_x;];.qt.qetl.job.stream.horizons.decl[],enlist[`reference_time]!enlist `mid;
        "*horizon job hz_x's reference_time mid is not a timestamp column of the reference input - it is of type f*";"nor the reference's clock"];
    .qunit.assertFalse[`hz_x in .qetl.job.stream.defined[];"and nothing is registered"]};

/ A score that keeps no row publishes nothing (#2890): the job used to send the
/ plant an empty table every tick it scored, which the output-contract gate then
/ counted as the table published.
.qt.qetl.job.stream.horizons.test_a_score_that_keeps_no_row_publishes_nothing:{[t]
    .qt.qetl.job.stream.horizons.define_transform[];
    if[not `horizontest_none in .qetl.transform.defined[];
        .qetl.transform.define[`horizontest_none;`inputs`output`fn`examples!(
            `events`refs!(.qt.qetl.job.stream.horizons.events;.qt.qetl.job.stream.horizons.refs);
            .qt.qetl.job.stream.horizons.priced;
            {[e;r] 0#.qt.qetl.job.stream.horizons.priced};
            enlist `inputs`expected!(
                `events`refs!(.qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0];.qt.qetl.job.stream.horizons.refs);
                .qt.qetl.job.stream.horizons.priced))]];
    .qt.qetl.job.stream.horizons.job[`hz_none;enlist[`transform]!enlist `horizontest_none];
    (.qt.qetl.job.stream.horizons.ns[`hz_none;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0]];
    (.qt.qetl.job.stream.horizons.ns[`hz_none;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:05;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.ns[`hz_none;`pending];0;"the event was scored"];
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.sent;();"and nothing was sent for the empty result"]};

.qt.qetl.job.stream.horizons.test_a_refused_redeclaration_leaves_the_live_job_as_it_was:{[t]
    .qt.qetl.job.stream.horizons.job[`hz_redecl;()!()];
    (.qt.qetl.job.stream.horizons.ns[`hz_redecl;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0]];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_redecl;];.qt.qetl.job.stream.horizons.decl_for `hz_redecl;
        "*horizon job hz_redecl is already a streaming job*";"the second declaration is refused by name"];
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.ns[`hz_redecl;`pending];1;"the pending event is still there"];
    .qunit.assertEquals[(.qt.qetl.job.stream.horizons.ns[`hz_redecl;`publish])[`hz_priced;([] a:1 2)];2;"and publish still reaches what it was wired to"]};

.qt.qetl.job.stream.horizons.test_a_declaration_missing_a_key_is_refused_by_name:{[t]
    .qt.qetl.job.stream.horizons.define_transform[];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_a;];`horizon _ .qt.qetl.job.stream.horizons.decl[];
        "*horizon job hz_a is missing horizon*";"the key it lacks"]};

.qt.qetl.job.stream.horizons.test_a_one_input_transform_is_refused:{[t]
    .qt.qetl.job.stream.horizons.define_transform[];
    if[not `horizontest_one in .qetl.transform.defined[];
        .qetl.transform.define[`horizontest_one;`inputs`output`fn`examples!(
            enlist[`events]!enlist .qt.qetl.job.stream.horizons.events;.qt.qetl.job.stream.horizons.events;{[e] e};
            enlist `inputs`expected!(enlist[`events]!enlist .qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0];.qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0]))]];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_b;];@[.qt.qetl.job.stream.horizons.decl[];`transform;:;`horizontest_one];
        "*takes 1 inputs - it takes two: the events, then the reference*";"events, then reference"]};

.qt.qetl.job.stream.horizons.test_a_key_the_reference_does_not_carry_is_refused:{[t]
    .qt.qetl.job.stream.horizons.define_transform[];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_c;];.qt.qetl.job.stream.horizons.decl[],enlist[`by]!enlist `venue;
        "*by names venue, which the reference input does not carry*";"by is a reference column"]};

.qt.qetl.job.stream.horizons.test_a_refused_streaming_registration_leaves_no_horizon_job:{[t]
    .qt.qetl.job.stream.horizons.job[`hz_l;()!()];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_m;];.qt.qetl.job.stream.horizons.decl_for[`hz_l];
        "*claims procname hz_l1 which hz_l already runs*";"the streaming registry refuses it"];
    .qunit.assertFalse[`hz_m in .qetl.job.stream.horizons.defined[];"and nothing half-registered is left"]};

/ #2425: a refused shared_reference declaration used to stay a member of the shared buffer,
/ so every reference batch of the job that survived threw looking it up.
.qt.qetl.job.stream.horizons.test_a_refused_shared_registration_leaves_the_buffer_as_it_was:{[t]
    shared:enlist[`shared_reference]!enlist 1b;
    nm:.qt.qetl.job.stream.horizons.job[`hz_rx;shared];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_ry;];.qt.qetl.job.stream.horizons.decl_for[`hz_rx],shared;
        "*claims procname hz_rx1 which hz_rx already runs*";"the streaming registry refuses it"];
    .qunit.assertFalse[`hz_ry in .qetl.job.stream.horizons.shared.names `hz_refs;"not left in the shared buffer"];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;enlist .qt.qetl.job.stream.horizons.t0+0D00:00:00.5;enlist 1.5]];
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.ns[nm;`history];1;"the surviving job buffers its reference"];
    .qetl.job.stream.horizons.shared.leave nm};

.qt.qetl.job.stream.horizons.test_the_retired_publishes_key_is_refused_and_outputs_holds_exactly_one_table:{[t]
    .qt.qetl.job.stream.horizons.define_transform[];
    old:(`outputs _ .qt.qetl.job.stream.horizons.decl[]),enlist[`publishes]!enlist `hz_out;
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_x;];old;
        "*declares publishes, which is now outputs - rename the key*";"the old spelling is refused with its migration"];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_x;];@[.qt.qetl.job.stream.horizons.decl[];`outputs;:;`hz_a`hz_b];
        "*outputs must be a symbol list of exactly one table*";"a job of this kind writes one table"];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_x;];@[.qt.qetl.job.stream.horizons.decl[];`outputs;:;`hz_a];
        "*outputs must be a symbol list of exactly one table*";"an atom is not a list of one"]};

.qt.qetl.job.stream.horizons.test_an_unknown_key_is_refused:{[t]
    .qt.qetl.job.stream.horizons.define_transform[];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_d;];.qt.qetl.job.stream.horizons.decl[],enlist[`widht]!enlist 1;
        "*declares widht, which a horizon job does not take*";"a typo is not ignored"]};

.qt.qetl.job.stream.horizons.test_it_registers_a_streaming_job_with_its_edges:{[t]
    .qt.qetl.job.stream.horizons.job[`hz_e;()!()];
    d:.qetl.job.stream.def `hz_e;
    .qunit.assertEquals[d`subscribe_to;`hz_events`hz_refs;"events then reference"];
    .qunit.assertEquals[d`outputs;enlist `hz_priced;"the declared output"]};

.qt.qetl.job.stream.horizons.test_events_and_reference_must_be_distinct_tables:{[t]
    .qt.qetl.job.stream.horizons.define_transform[];
    d:.qt.qetl.job.stream.horizons.decl_for[`hz_same_input];
    d[`reference]:d`events;
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_same_input;];d;
        "*needs distinct events and reference tables*";"a batch cannot be routed to both buffers"];
    .qunit.assertFalse[`hz_same_input in .qetl.job.stream.horizons.defined[];
        "a refused declaration is not registered"]};

/ --- running --------------------------------------------------------------

.qt.qetl.job.stream.horizons.test_an_event_waits_for_its_horizon:{[t]
    nm:.qt.qetl.job.stream.horizons.job[`hz_f;()!()];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;enlist .qt.qetl.job.stream.horizons.t0;enlist 1f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:00.5;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;0;"half a second is not the horizon"];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:01;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;1;"one publish once it has passed"];
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.ns[nm;`pending];0;"and the event leaves the queue"]};

.qt.qetl.job.stream.horizons.test_keep_filters_both_tables:{[t]
    nm:.qt.qetl.job.stream.horizons.job[`hz_g;enlist[`keep]!enlist {[x] x[`sym]=`a}];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`b;.qt.qetl.job.stream.horizons.t0]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`b;enlist .qt.qetl.job.stream.horizons.t0;enlist 1f]];
    .qunit.assertEquals[(count .qt.qetl.job.stream.horizons.ns[nm;`pending];count .qt.qetl.job.stream.horizons.ns[nm;`history]);0 0;"nothing kept for b"]};

.qt.qetl.job.stream.horizons.test_a_batch_is_projected_onto_the_transform_s_columns:{[t]
    nm:.qt.qetl.job.stream.horizons.job[`hz_h;()!()];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;update extra:`x from .qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0]];
    .qunit.assertEquals[cols .qt.qetl.job.stream.horizons.ns[nm;`pending];cols .qt.qetl.job.stream.horizons.events;"the wire's extra column is not buffered"]};

.qt.qetl.job.stream.horizons.test_without_max_age_the_history_keeps_the_as_of_row_per_key:{[t]
    / an old quote for a, newer ones for a, and an old one for b; a fill
    / waiting at t0+10s must still find each key's latest row at or before it
    nm:.qt.qetl.job.stream.horizons.job[`hz_i;()!()];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:00 0D00:00:02 0D00:00:04;1 2 3f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`b;enlist .qt.qetl.job.stream.horizons.t0;enlist 7f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:01]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`b;.qt.qetl.job.stream.horizons.t0+0D00:00:10]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:05;
    h:.qt.qetl.job.stream.horizons.ns[nm;`history];
    .qunit.assertEquals[exec mid from h where sym=`a;enlist 3f;"a: only its latest row before the waiting fill"];
    .qunit.assertEquals[exec mid from h where sym=`b;enlist 7f;"b: its one row is still b's as-of answer"];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:11;
    .qunit.assertEquals[exec ref from last last .qt.qetl.job.stream.horizons.sent;enlist 7f;"so b's fill is priced as if nothing was evicted"]};

.qt.qetl.job.stream.horizons.test_an_infinite_max_age_evicts_like_no_max_age:{[t]
    / 0Wn is "as of however old" (fx_markout's spec): earliest-0Wn is the 1734 floor,
    / so taken as a bound it would evict nothing, and the history would grow for ever (#1480)
    nm:.qt.qetl.job.stream.horizons.job[`hz_inf;enlist[`max_age]!enlist 0Wn];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:00 0D00:00:02 0D00:00:04;1 2 3f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:10]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:05;
    .qunit.assertEquals[exec mid from .qt.qetl.job.stream.horizons.ns[nm;`history];enlist 3f;"only the latest row before the waiting fill is kept, as with no max_age"]};

.qt.qetl.job.stream.horizons.test_with_max_age_the_history_drops_what_is_too_old_to_count:{[t]
    nm:.qt.qetl.job.stream.horizons.job[`hz_j;enlist[`max_age]!enlist 0D00:00:02];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:00 0D00:00:09;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:10]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:05;
    .qunit.assertEquals[exec time from .qt.qetl.job.stream.horizons.ns[nm;`history];enlist .qt.qetl.job.stream.horizons.t0+0D00:00:09;"t0 is 10s before the fill, past max_age"]};

.qt.qetl.job.stream.horizons.test_the_history_is_trimmed_while_no_event_waits:{[t]
    / quotes keep arriving and no fill does: the history must not grow
    nm:.qt.qetl.job.stream.horizons.job[`hz_n;()!()];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:00 0D00:00:01 0D00:00:02;1 2 3f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:10;
    .qunit.assertEquals[exec mid from .qt.qetl.job.stream.horizons.ns[nm;`history];enlist 3f;"only a's as-of row for a fill that could still arrive"]};

.qt.qetl.job.stream.horizons.test_a_publish_that_throws_leaves_the_events_queued:{[t]
    nm:.qt.qetl.job.stream.horizons.job[`hz_k;()!()];
    .qetl.job.stream.wire[nm;{[t;x] '"plant down"}];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0]];
    .qunit.assertThrows[.qt.qetl.job.stream.horizons.ns[nm;`score_ready];.qt.qetl.job.stream.horizons.t0+0D00:00:02;"plant down";"the error is not swallowed here"];
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.ns[nm;`pending];1;"so the next tick tries it again"]};

/ --- event time, reference readiness, windows, identity, expiry (#952) -----
/ .
/ A transform whose events carry the instant they HAPPENED (source_time) and
/ an id, so the plant's receipt stamp and the event's own clock can differ.

.qt.qetl.job.stream.horizons.sevents:([] time:`timestamp$(); source_time:`timestamp$(); sym:`symbol$(); id:`symbol$(); px:`float$())
.qt.qetl.job.stream.horizons.spriced:([] sym:`symbol$(); id:`symbol$(); px:`float$(); ref:`float$())

.qt.qetl.job.stream.horizons.sprice:{[e;r]
    q:select sym, time:source_time+0D00:00:01, id, px from e;
    j:aj[`sym`time;q;`sym`time xasc r];
    select sym, id, px, ref:mid from j}

.qt.qetl.job.stream.horizons.define_src_transform:{[]
    if[`horizontest_src in .qetl.transform.defined[]; :()];
    .qetl.transform.define[`horizontest_src;`inputs`output`fn`examples!(
        `events`refs!(.qt.qetl.job.stream.horizons.sevents;.qt.qetl.job.stream.horizons.refs);
        .qt.qetl.job.stream.horizons.spriced;
        .qt.qetl.job.stream.horizons.sprice;
        enlist `inputs`expected!(
            `events`refs!(([] time:enlist .qt.qetl.job.stream.horizons.t0+0D00:00:30; source_time:enlist .qt.qetl.job.stream.horizons.t0;
                    sym:enlist `a; id:enlist `e1; px:enlist 1f);
                ([] time:.qt.qetl.job.stream.horizons.t0+0D00:00:00.5 0D00:00:05; sym:`a`a; mid:1.5 9f));
            ([] sym:enlist `a; id:enlist `e1; px:enlist 1f; ref:enlist 1.5)))];
    }

.qt.qetl.job.stream.horizons.sjob:{[nm;extra]
    .qt.qetl.job.stream.horizons.define_src_transform[];
    d:@[.qt.qetl.job.stream.horizons.decl_for[nm];`transform;:;`horizontest_src];
    / a source-stamp job must declare its lateness (#2116); an hour unless a test says otherwise
    .qetl.job.stream.at_horizons[nm;d,(`lateness`expire_after!(0D01;10D)),extra];
    `.qt.qetl.job.stream.horizons.sent set ();
    .qetl.job.stream.wire[nm;{[t;x] .qt.qetl.job.stream.horizons.sent,:enlist (t;x); count x}];
    nm}

/ an event that happened at `at`, received 30s later
.qt.qetl.job.stream.horizons.sev:{[s;at;i] ([] time:enlist at+0D00:00:30; source_time:enlist at; sym:enlist s; id:enlist i; px:enlist 1f)}

.qt.qetl.job.stream.horizons.test_compound_identities_keep_field_boundaries_on_redelivery:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_id_pending;`event_time`identity!(`source_time;`sym`id)];
    a:.qt.qetl.job.stream.horizons.sev[`$"a|b";.qt.qetl.job.stream.horizons.t0;`c];
    b:.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`$"b|c"];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;a,b];
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.ns[nm;`pending];2;"distinct tuples both wait"];
    latest:update px:2f from a;
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;latest];
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.ns[nm;`pending];b,latest;
        "redelivery replaces only its exact identity"]};

.qt.qetl.job.stream.horizons.test_completed_identity_does_not_suppress_a_different_tuple:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_id_completed;`event_time`identity!(`source_time;`sym`id)];
    a:.qt.qetl.job.stream.horizons.sev[`$"a|b";.qt.qetl.job.stream.horizons.t0;`c];
    b:.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`$"b|c"];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;a];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:02;
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;a,b];
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.ns[nm;`pending];b;
        "only the already scored tuple is suppressed"];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:03;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;2;"both events are scored"]};

.qt.qetl.job.stream.horizons.test_numeric_identity_keeps_precision_and_empty_input_shape:{[t]
    d:enlist[`identity]!enlist enlist `id;
    rows:([] id:1.000000001 1.000000002);
    .qunit.assertEquals[count distinct .qetl.job.stream.horizons.ids_of[d;rows];2;
        "display precision must not merge distinct numeric identities"];
    .qunit.assertEquals[.qetl.job.stream.horizons.ids_of[d;0#rows];`guid$();
        "no events still gives an empty guid vector"]};

.qt.qetl.job.stream.horizons.test_identities_intern_no_symbols:{[t]
    d:enlist[`identity]!enlist `venue`fill_id;
    rows:([] venue:20000#`a; fill_id:string til 20000);
    before:.Q.w[]`syms;
    ids:.qetl.job.stream.horizons.ids_of[d;rows];
    .qunit.assertEquals[(.Q.w[]`syms)-before;0;
        "an identity per event must not intern a symbol, which q never frees (#3016)"];
    .qunit.assertEquals[count distinct ids;20000;"every event keeps its own identity"];
    .qunit.assertEquals[type ids;2h;"identities are guids"]};

.qt.qetl.job.stream.horizons.test_maturity_is_measured_on_event_time_not_receipt:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_s1;enlist[`event_time]!enlist `source_time];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:00 0D00:00:01.5;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:02;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;1;"due at source_time+1s, not 30s later on receipt"]};

.qt.qetl.job.stream.horizons.test_reference_readiness_waits_for_the_reference_to_advance:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_s2;`event_time`ready_on!(`source_time;`reference)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:00 0D00:00:00.5;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D01;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;0;"an hour of wall time, but the reference stops before T+1s"];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;enlist .qt.qetl.job.stream.horizons.t0+0D00:00:01.2;enlist 3f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D01;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;1;"once it has advanced through the horizon"]};

.qt.qetl.job.stream.horizons.test_a_missing_cross_leg_holds_the_event_then_expires_it_with_the_reason:{[t]
    / the event needs keys a and b; only a is ever quoted
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_s3;`event_time`ready_on`legs`expire_after`lateness!(`source_time;`reference;{[e] (count e)#enlist `a`b};0D00:00:35;0D00:00:31)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+-0D00:00:01 0D00:00:02;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:03;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.ns[nm;`pending];1;"leg b has no reference, so it waits"];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:36;
    / #3149: given up on, it is still scored on what is held, as the backfill publishes it - the leg it lacks unavailable
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;1;"scored at expiry, not dropped"];
    gone:.qt.qetl.job.stream.horizons.ns[nm;`expired];
    .qunit.assertEquals[(count gone;count .qt.qetl.job.stream.horizons.ns[nm;`pending]);1 0;"given up on after expire_after"];
    .qunit.assertEquals[first gone`reason;`$"no reference for b";"and the diagnostic names the leg"]};

/ #2424: an event with no event_time has no horizon. A null compares below every instant,
/ so it used to be scored on the first tick - published with a null time and reference.
.qt.qetl.job.stream.horizons.test_an_event_without_an_event_time_is_expired_not_scored:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_s12;enlist[`event_time]!enlist `source_time];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;update source_time:0Np from .qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e2]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:00.1;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;0;"nothing published: no horizon has elapsed"];
    .qunit.assertEquals[exec id from .qt.qetl.job.stream.horizons.ns[nm;`pending];enlist `e2;"only the timed event waits"];
    gone:.qt.qetl.job.stream.horizons.ns[nm;`expired];
    .qunit.assertEquals[(gone`id;gone`reason);(enlist `e1;enlist `no_event_time);"the untimed one is expired, with the reason"]};

.qt.qetl.job.stream.horizons.test_a_negative_window_keeps_its_history_and_an_older_anchor:{[t]
    / the window reaches 60s back: quotes at T-60s and T-30s must survive
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_s4;`event_time`ready_on`lookback!(`source_time;`reference;0D00:01)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+-0D00:02 -0D00:01 -0D00:00:30 -0D00:00:01;1 2 3 4f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:00.5;
    kept:exec time from .qt.qetl.job.stream.horizons.ns[nm;`history];
    .qunit.assertTrue[all (.qt.qetl.job.stream.horizons.t0+-0D00:01 -0D00:00:30) in kept;"T-60s and T-30s are inside the window"];
    .qunit.assertTrue[(.qt.qetl.job.stream.horizons.t0-0D00:02) in kept;"and T-120s is a's as-of anchor before it"]};

.qt.qetl.job.stream.horizons.test_an_event_without_an_anchor_before_its_window_is_not_ready:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_s5;`event_time`ready_on`lookback!(`source_time;`reference;0D00:01)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+-0D00:00:30 0D00:00:02;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:03;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;0;"nothing at or before T-60s"]};

.qt.qetl.job.stream.horizons.test_a_redelivered_event_is_scored_once:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_s6;`event_time`identity!(`source_time;`id)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:00 0D00:00:02;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;update px:5f from .qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    .qunit.assertEquals[exec px from .qt.qetl.job.stream.horizons.ns[nm;`pending];enlist 5f;"one pending, the last delivery"];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:02;
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.ns[nm;`pending];0;"redelivered after it was scored: dropped"];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:03;
    .qunit.assertEquals[count raze last each .qt.qetl.job.stream.horizons.sent;1;"one output row, not two"]};

.qt.qetl.job.stream.horizons.test_a_scored_identity_is_forgotten_after_remember:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_s7;`event_time`identity`remember!(`source_time;`id;0D00:01)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:02;
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:02;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.ns[nm;`completed];0;"the ledger of scored ids is bounded too"]};

.qt.qetl.job.stream.horizons.test_the_completed_ledger_keeps_its_unique_attribute:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_s7u;`event_time`identity`remember!(`source_time;`id;0D00:01)];
    on:.qt.qetl.job.stream.horizons.ns[nm;`on_batch];
    on[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1],.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:10;`e2]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:02;
    .qunit.assertEquals[(count .qt.qetl.job.stream.horizons.ns[nm;`completed];attr (.qt.qetl.job.stream.horizons.ns[nm;`completed])`id);(1;`u);"scored ids are looked up, not hashed"];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:20;
    .qunit.assertEquals[(count .qt.qetl.job.stream.horizons.ns[nm;`completed];attr (.qt.qetl.job.stream.horizons.ns[nm;`completed])`id);(2;`u);"and through further inserts"];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:01:05;
    .qunit.assertEquals[(count .qt.qetl.job.stream.horizons.ns[nm;`completed];attr (.qt.qetl.job.stream.horizons.ns[nm;`completed])`id);(1;`u);"and through the rebuild that forgets the aged"];
    on[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:10;`e2]];
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.ns[nm;`pending];0;"a remembered id is still refused as a redelivery"]};

.qt.qetl.job.stream.horizons.test_a_failed_publish_remembers_nothing:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_s8;`event_time`identity!(`source_time;`id)];
    .qetl.job.stream.wire[nm;{[t;x] '"plant down"}];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    .qunit.assertThrows[.qt.qetl.job.stream.horizons.ns[nm;`score_ready];.qt.qetl.job.stream.horizons.t0+0D00:00:02;"plant down";"surfaced"];
    .qunit.assertEquals[(count .qt.qetl.job.stream.horizons.ns[nm;`pending];count .qt.qetl.job.stream.horizons.ns[nm;`completed]);1 0;
        "still queued, and not marked scored - so a retry is not suppressed"]};

.qt.qetl.job.stream.horizons.test_two_jobs_on_the_same_tables_keep_their_own_state:{[t]
    / a long and a wide job over one tape
    a:.qt.qetl.job.stream.horizons.sjob[`hz_s9;enlist[`event_time]!enlist `source_time];
    b:.qt.qetl.job.stream.horizons.sjob[`hz_s10;`event_time`identity!(`source_time;`id)];
    (.qt.qetl.job.stream.horizons.ns[a;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    .qunit.assertEquals[(count .qt.qetl.job.stream.horizons.ns[a;`pending];count .qt.qetl.job.stream.horizons.ns[b;`pending]);1 0;"a batch to one is not the other's"];
    (.qt.qetl.job.stream.horizons.ns[b;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[a;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:02;
    .qunit.assertEquals[(count .qt.qetl.job.stream.horizons.ns[a;`pending];count .qt.qetl.job.stream.horizons.ns[b;`pending]);0 1;"scoring one leaves the other queued"]};

.qt.qetl.job.stream.horizons.test_the_new_keys_are_refused_when_malformed:{[t]
    .qt.qetl.job.stream.horizons.define_src_transform[];
    d:@[.qt.qetl.job.stream.horizons.decl_for[`hz_s11];`transform`lateness;:;(`horizontest_src;0D)];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_s11;];d,enlist[`event_time]!enlist `when;
        "*events input carries no when*";"an event_time the events lack"];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_s11;];d,enlist[`ready_on]!enlist `soon;
        "*ready_on must be one of wall, reference*";"an unknown rule"];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_s11;];d,enlist[`legs]!enlist {[e] e};
        "*declares legs, which only ready_on `reference reads*";"legs without reference readiness"];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_s11;];d,enlist[`expire_after]!enlist 0D00:00:00.5;
        "*expire_after must be a timespan longer than the horizon*";"expiring before due"];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_s11;];d,enlist[`remember]!enlist 0D01;
        "*remember without identity*";"remember with nothing to remember"]};

/ --- eviction under late events and max_age (#958, #959) ------------------

.qt.qetl.job.stream.horizons.late_refs:{[] .qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:00 0D00:00:00.5 0D00:00:05 0D00:00:20;1 1.5 9 20f]}

.qt.qetl.job.stream.horizons.test_a_late_event_finds_its_reference_after_an_idle_tick:{[t]
    / received 30s after it happened; an idle tick at t0+25s must not have evicted t0's rows
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_l1;`event_time`lateness!(`source_time;0D00:01)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.late_refs[]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:25;
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:30;
    .qunit.assertEquals[exec ref from last last .qt.qetl.job.stream.horizons.sent;enlist 1.5;"the answer the full history gives"]};

.qt.qetl.job.stream.horizons.test_a_source_stamp_job_must_declare_its_lateness:{[t]
    .qt.qetl.job.stream.horizons.define_src_transform[];
    d:@[.qt.qetl.job.stream.horizons.decl_for[`hz_l2];`transform`event_time;:;(`horizontest_src;`source_time)];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_l2;];d;
        "*horizon job hz_l2 is missing lateness*";"no implicit one-hour retention"]};

.qt.qetl.job.stream.horizons.test_the_old_max_lateness_spelling_is_refused_naming_the_new_one:{[t]
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_l7;];.qt.qetl.job.stream.horizons.decl_for[`hz_l7],enlist[`max_lateness]!enlist 0D00:00:30;
        "*max_lateness, which is now lateness*";"the old key"]};

.qt.qetl.job.stream.horizons.test_a_late_event_is_not_falsely_expired_under_reference_readiness:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_l3;`event_time`ready_on`expire_after`lateness!(`source_time;`reference;0D00:01;0D00:00:30)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.late_refs[]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:25;
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:30;
    .qunit.assertEquals[(count .qt.qetl.job.stream.horizons.sent;count .qt.qetl.job.stream.horizons.ns[nm;`expired]);1 0;"scored, not given up on"]};

.qt.qetl.job.stream.horizons.test_the_lateness_bound_still_trims_the_history:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_l4;`event_time`lateness!(`source_time;0D00:00:02)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.late_refs[]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:25;
    .qunit.assertEquals[exec time from .qt.qetl.job.stream.horizons.ns[nm;`history];enlist .qt.qetl.job.stream.horizons.t0+0D00:00:20;"only the as-of row below now-horizon-lateness"]};

.qt.qetl.job.stream.horizons.test_a_receipt_time_job_has_no_lateness:{[t]
    nm:.qt.qetl.job.stream.horizons.job[`hz_l5;()!()];
    .qunit.assertEquals[(.qetl.job.stream.horizons.def nm)`lateness;0D;"event_time is `time"]};

.qt.qetl.job.stream.horizons.test_lateness_must_be_a_non_negative_timespan:{[t]
    .qt.qetl.job.stream.horizons.define_transform[];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_l6;];.qt.qetl.job.stream.horizons.decl_for[`hz_l6],enlist[`lateness]!enlist -0D00:00:01;
        "*lateness must be a timespan*";"negative"];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_l6;];.qt.qetl.job.stream.horizons.decl_for[`hz_l6],enlist[`lateness]!enlist 5;
        "*lateness must be a timespan*";"not a timespan"]};

.qt.qetl.job.stream.horizons.test_period_must_be_a_positive_timespan:{[t]
    .qt.qetl.job.stream.horizons.define_transform[];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_p6;];.qt.qetl.job.stream.horizons.decl_for[`hz_p6],enlist[`period]!enlist 0D;
        "*period must be a positive timespan*";"zero"]};

/ the anchor is at t0-2s, past max_age 1s; the reference reaches t0+1s only after a tick
.qt.qetl.job.stream.horizons.anchor_run:{[nm;tick]
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+-0D00:00:02 0D00:00:00.5;1 1.5]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0]];
    if[tick; (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:00.6];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;enlist .qt.qetl.job.stream.horizons.t0+0D00:00:01.2;enlist 3f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:02;
    exec ref from last last .qt.qetl.job.stream.horizons.sent}

.qt.qetl.job.stream.horizons.test_max_age_with_reference_readiness_keeps_the_anchor_across_a_tick:{[t]
    nm:.qt.qetl.job.stream.horizons.job[`hz_m1;`ready_on`max_age`expire_after!(`reference;0D00:00:01;0D00:01)];
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.anchor_run[nm;1b];enlist 1.5;"scored as the no-tick run is"];
    nm2:.qt.qetl.job.stream.horizons.job[`hz_m2;`ready_on`max_age`expire_after!(`reference;0D00:00:01;0D00:01)];
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.anchor_run[nm2;0b];enlist 1.5;"the control: no intermediate tick"]};

.qt.qetl.job.stream.horizons.test_max_age_without_reference_readiness_still_drops_everything_old:{[t]
    nm:.qt.qetl.job.stream.horizons.job[`hz_m3;enlist[`max_age]!enlist 0D00:00:01];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+-0D00:00:02 0D00:00:00.5;1 1.5]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:00.6;
    .qunit.assertEquals[exec time from .qt.qetl.job.stream.horizons.ns[nm;`history];enlist .qt.qetl.job.stream.horizons.t0+0D00:00:00.5;"wall readiness: unchanged"]};

/ --- the as-of row kept by eviction is the latest by reference time (#1283) ---

.qt.qetl.job.stream.horizons.trefs:([] time:`timestamp$(); source_time:`timestamp$(); sym:`symbol$(); mid:`float$())

/ each event priced at the latest mid, by the reference's own clock, at or before event time
.qt.qetl.job.stream.horizons.rtprice:{[e;r]
    q:select sym, source_time:time, event_time:time, px from e;
    j:aj[`sym`source_time;q;`sym`source_time xasc r];
    select sym, event_time, px, ref:mid from j}

.qt.qetl.job.stream.horizons.define_rt_transform:{[]
    if[`horizontest_rt in .qetl.transform.defined[]; :()];
    .qetl.transform.define[`horizontest_rt;`inputs`output`fn`examples!(
        `events`refs!(.qt.qetl.job.stream.horizons.events;.qt.qetl.job.stream.horizons.trefs);
        .qt.qetl.job.stream.horizons.priced;
        .qt.qetl.job.stream.horizons.rtprice;
        enlist `inputs`expected!(
            `events`refs!(([] time:enlist .qt.qetl.job.stream.horizons.t0; sym:enlist `a; px:enlist 1f);
                ([] time:enlist .qt.qetl.job.stream.horizons.t0; source_time:enlist .qt.qetl.job.stream.horizons.t0; sym:enlist `a; mid:enlist 1.5));
            ([] sym:enlist `a; event_time:enlist .qt.qetl.job.stream.horizons.t0; px:enlist 1f; ref:enlist 1.5)))];
    }

.qt.qetl.job.stream.horizons.rtjob:{[nm;extra]
    .qt.qetl.job.stream.horizons.define_rt_transform[];
    d:@[.qt.qetl.job.stream.horizons.decl_for[nm];`transform`reference_time;:;(`horizontest_rt;`source_time)];
    .qetl.job.stream.at_horizons[nm;d,extra];
    `.qt.qetl.job.stream.horizons.sent set ();
    .qetl.job.stream.wire[nm;{[t;x] .qt.qetl.job.stream.horizons.sent,:enlist (t;x); count x}];
    nm}

/ two quotes delivered out of source_time order: the 10:00:00 one first, a delayed 09:59:00 one second
.qt.qetl.job.stream.horizons.rt_quotes:{[] ([] time:.qt.qetl.job.stream.horizons.t0+0D00:00:01 0D00:00:02; source_time:.qt.qetl.job.stream.horizons.t0+0D00:00:00 -0D00:01:00; sym:`a`a; mid:1.1 0.9)}

.qt.qetl.job.stream.horizons.test_eviction_keeps_the_latest_reference_by_reference_time_not_arrival:{[t]
    nm:.qt.qetl.job.stream.horizons.rtjob[`hz_r1;enlist[`horizon]!enlist 0D00:00:10];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rt_quotes[]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;([] time:enlist .qt.qetl.job.stream.horizons.t0+0D00:00:30; sym:enlist `a; px:enlist 1f)];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:31;
    .qunit.assertEquals[exec source_time from .qt.qetl.job.stream.horizons.ns[nm;`history];enlist .qt.qetl.job.stream.horizons.t0;"the 10:00:00 quote, not the last-arrived 09:59:00 one"];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:41;
    .qunit.assertEquals[exec ref from last last .qt.qetl.job.stream.horizons.sent;enlist 1.1;"the answer the full history gives"]};

.qt.qetl.job.stream.horizons.test_max_age_reference_readiness_keeps_the_latest_anchor_by_reference_time:{[t]
    nm:.qt.qetl.job.stream.horizons.rtjob[`hz_r2;`horizon`ready_on`max_age`expire_after!(0D00:00:10;`reference;0D00:00:05;0D00:05)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rt_quotes[]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;([] time:enlist .qt.qetl.job.stream.horizons.t0+0D00:00:30; sym:enlist `a; px:enlist 1f)];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:31;
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;([] time:enlist .qt.qetl.job.stream.horizons.t0+0D00:00:41; source_time:enlist .qt.qetl.job.stream.horizons.t0+0D00:00:41; sym:enlist `a; mid:enlist 3f)];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:42;
    .qunit.assertEquals[exec ref from last last .qt.qetl.job.stream.horizons.sent;enlist 1.1;"the anchor is the latest quote by source_time"]};

/ --- ready_on `both, and retention per source (#1395) -----------------------
/ .
/ `wall` alone scores on the plant clock, `reference` alone on the reference's
/ own coverage. A job that must see both - the horizon has elapsed AND the
/ reference reaches it - declares `both`.

.qt.qetl.job.stream.horizons.test_both_waits_for_the_wall_even_when_the_reference_already_covers_it:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_b1;`event_time`ready_on!(`source_time;`both)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+-0D00:00:01 0D00:00:01.2;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:00.5;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;0;"covered through T+1s, but only half a second has elapsed"];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:01;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;1;"scored once the horizon has elapsed too"]};

.qt.qetl.job.stream.horizons.test_both_waits_for_the_reference_even_when_the_wall_has_elapsed:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_b2;`event_time`ready_on!(`source_time;`both)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+-0D00:00:01 0D00:00:00.5;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D01;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;0;"an hour on the wall clock, but the reference stops at T+0.5s"];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;enlist .qt.qetl.job.stream.horizons.t0+0D00:00:01.2;enlist 3f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D01;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;1;"scored once the reference has advanced through the horizon"]};

.qt.qetl.job.stream.horizons.test_both_expires_an_uncovered_event_with_the_coverage_reason:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_b3;`event_time`ready_on`expire_after`lateness!(`source_time;`both;0D00:00:35;0D00:00:31)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+-0D00:00:01 0D00:00:00.5;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:03;
    .qunit.assertEquals[(count .qt.qetl.job.stream.horizons.sent;count .qt.qetl.job.stream.horizons.ns[nm;`pending]);0 1;"waiting, not yet given up on"];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:36;
    gone:.qt.qetl.job.stream.horizons.ns[nm;`expired];
    / changed by #3102: an event given up on is scored on the reference held, as the backfill's transform would, not dropped
    twin:.qetl.transform.apply[`horizontest_src;`events`refs!(.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1];.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+-0D00:00:01 0D00:00:00.5;1 2f])];
    .qunit.assertEquals[(count gone;count .qt.qetl.job.stream.horizons.sent);1 1;"given up on, and scored once on what the reference held"];
    .qunit.assertEquals[last first .qt.qetl.job.stream.horizons.sent;twin;"the rows the transform gives for the same inputs"];
    .qunit.assertTrue[(string first gone`reason) like "reference has not reached*";
        "the wall had elapsed, so the reason is the reference's coverage"]};

.qt.qetl.job.stream.horizons.test_both_reads_legs_like_reference:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_b4;`event_time`ready_on`legs!(`source_time;`both;{[e] (count e)#enlist `a`b})];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+-0D00:00:01 0D00:00:02;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:03;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;0;"leg b has no reference"];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`b;.qt.qetl.job.stream.horizons.t0+-0D00:00:01 0D00:00:02;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:03;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;1;"both legs anchored and advanced, and the wall has elapsed"]};

.qt.qetl.job.stream.horizons.test_both_is_refused_without_a_one_column_by:{[t]
    .qt.qetl.job.stream.horizons.define_src_transform[];
    d:@[.qt.qetl.job.stream.horizons.decl_for[`hz_b5];`transform`lateness;:;(`horizontest_src;0D)];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_b5;];d,`event_time`ready_on`by!(`source_time;`both;`sym`mid);
        "*ready_on `both needs a one-column by*";"the key its legs name"]};

/ a reference quoted by two sources
.qt.qetl.job.stream.horizons.mrefs:([] time:`timestamp$(); sym:`symbol$(); venue:`symbol$(); mid:`float$())

.qt.qetl.job.stream.horizons.mprice:{[e;r]
    q:select sym, time:time+0D00:00:01, event_time:time, px from e;
    j:aj[`sym`time;q;`sym`time xasc r];
    select sym, event_time, px, ref:mid from j}

.qt.qetl.job.stream.horizons.define_ms_transform:{[]
    if[`horizontest_ms in .qetl.transform.defined[]; :()];
    .qetl.transform.define[`horizontest_ms;`inputs`output`fn`examples!(
        `events`refs!(.qt.qetl.job.stream.horizons.events;.qt.qetl.job.stream.horizons.mrefs);
        .qt.qetl.job.stream.horizons.priced;
        .qt.qetl.job.stream.horizons.mprice;
        enlist `inputs`expected!(
            `events`refs!(([] time:enlist .qt.qetl.job.stream.horizons.t0; sym:enlist `a; px:enlist 1f);
                ([] time:enlist .qt.qetl.job.stream.horizons.t0+0D00:00:00.5; sym:enlist `a; venue:enlist `s1; mid:enlist 1.5));
            ([] sym:enlist `a; event_time:enlist .qt.qetl.job.stream.horizons.t0; px:enlist 1f; ref:enlist 1.5)))];
    }

.qt.qetl.job.stream.horizons.msjob:{[nm;extra]
    .qt.qetl.job.stream.horizons.define_ms_transform[];
    d:@[.qt.qetl.job.stream.horizons.decl_for[nm];`transform;:;`horizontest_ms];
    .qetl.job.stream.at_horizons[nm;d,extra];
    `.qt.qetl.job.stream.horizons.sent set ();
    .qetl.job.stream.wire[nm;{[t;x] .qt.qetl.job.stream.horizons.sent,:enlist (t;x); count x}];
    nm}

/ source s1 last quoted a at T-8s, s2 at T-7s, then both older rows
.qt.qetl.job.stream.horizons.ms_refs:{[] ([] time:.qt.qetl.job.stream.horizons.t0+-0D00:00:10 -0D00:00:09 -0D00:00:08 -0D00:00:07; sym:4#`a; venue:`s1`s2`s1`s2; mid:1 2 3 4f)}

.qt.qetl.job.stream.horizons.test_retain_by_keeps_the_latest_pre_cutoff_row_of_every_source:{[t]
    nm:.qt.qetl.job.stream.horizons.msjob[`hz_t1;enlist[`retain_by]!enlist `sym`venue];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.ms_refs[]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:00.5;
    .qunit.assertEquals[asc exec mid from .qt.qetl.job.stream.horizons.ns[nm;`history];3 4f;"s1's T-8s book and s2's T-7s book: each source's as-of answer"]};

.qt.qetl.job.stream.horizons.test_without_retain_by_only_the_latest_row_per_key_is_kept:{[t]
    nm:.qt.qetl.job.stream.horizons.msjob[`hz_t2;()!()];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.ms_refs[]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:00.5;
    .qunit.assertEquals[exec mid from .qt.qetl.job.stream.horizons.ns[nm;`history];enlist 4f;"the control: by alone drops s1's quiet book"]};

.qt.qetl.job.stream.horizons.test_retain_by_is_refused_when_malformed:{[t]
    .qt.qetl.job.stream.horizons.define_ms_transform[];
    d:@[.qt.qetl.job.stream.horizons.decl_for[`hz_t3];`transform;:;`horizontest_ms];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_t3;];d,enlist[`retain_by]!enlist `sym`feed;
        "*retain_by names feed, which the reference input does not carry*";"a reference column"];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_t3;];d,enlist[`retain_by]!enlist enlist `venue;
        "*retain_by must include by (sym)*";"it extends by, it does not replace it"];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_t3;];d,enlist[`retain_by]!enlist 5;
        "*retain_by must be reference column names, symbols*";"symbols"]};

/ --- the quality gate (#1232) -----------------------------------------------

/ A quality gate that names the whole batch as offending when flagged, and
/ passes when not (#1232: the kind forwards check/on_fail to define).
.qt.qetl.job.stream.horizons.gate:{[flag;x] n:$[flag;1;0]; ([] check:n#`always; status:n#`bad; detail:n#enlist "flagged")}

.qt.qetl.job.stream.horizons.test_a_horizon_job_can_declare_a_check_that_withholds_a_score:{[t]
    nm:.qt.qetl.job.stream.horizons.job[`hz_chk;`check`on_fail!(.qt.qetl.job.stream.horizons.gate[1b];`hold)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;enlist .qt.qetl.job.stream.horizons.t0;enlist 1f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:01;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;0;"the failing check withheld the score"];
    .qunit.assertEquals[(.qetl.stream_health.of nm)`failed;1;"and counted it"];
    ok:.qt.qetl.job.stream.horizons.job[`hz_chk_ok;`check`on_fail!(.qt.qetl.job.stream.horizons.gate[0b];`hold)];
    (.qt.qetl.job.stream.horizons.ns[ok;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;enlist .qt.qetl.job.stream.horizons.t0;enlist 1f]];
    (.qt.qetl.job.stream.horizons.ns[ok;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0]];
    (.qt.qetl.job.stream.horizons.ns[ok;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:01;
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.sent;1;"a passing check lets it through"]};

/ --- readiness per series, and the grace that bounds it (#1523, #1524) -----------------------------

/ The declaration fields readiness reads: horizon 10s, lookback 2s, max_age 5s, lateness 30s.
.qt.qetl.job.stream.horizons.rd:{[] `by`retain_by`reference_time`horizon`lookback`max_age`lateness!(enlist `sym;`sym`venue;`time;0D00:00:10;0D00:00:02;0D00:00:05;0D00:00:30)}

.qt.qetl.job.stream.horizons.why:{[rows;now]
    d:.qt.qetl.job.stream.horizons.rd[];
    h:([] sym:count[rows]#`a; venue:rows[;0]; time:.qt.qetl.job.stream.horizons.t0+(`timespan$1e9*rows[;1]));
    first .qetl.job.stream.horizons.not_ready[d;.qetl.job.stream.horizons.reach[d;h];enlist .qt.qetl.job.stream.horizons.t0;enlist enlist `a;enlist 0Wp;.qt.qetl.job.stream.horizons.t0+(`timespan$1e9*now)]}

/ #3572: an event with alternatives is ready once its legs and ANY ONE alternative are covered
.qt.qetl.job.stream.horizons.test_an_event_is_ready_on_any_one_alternative:{[t]
    t0:.qt.qetl.job.stream.horizons.t0;
    d:.qt.qetl.job.stream.horizons.rd[],`event_time`ready_on`legs`any_of!(`time;`reference;{[p] (count p)#enlist enlist `m};{[p] (count p)#enlist (enlist `a;enlist `b)});
    p:([] time:enlist t0; sym:enlist `m);
    rows:{[t0;ks;secs] ([] sym:ks; venue:(count ks)#`s; time:t0+`timespan$1e9*secs)};
    / m anchors and reaches the horizon; a reaches it, b stops short
    h:rows[t0;`m`m`a`a`b`b;-3 11 -3 11 -3 3];
    now:t0+0D00:00:12;
    .qunit.assertEquals[.qetl.job.stream.horizons.cover[d;h;p;now];enlist "";"a reaches the horizon: any one alternative readies it"];
    .qunit.assertEquals[.qetl.job.stream.horizons.cover[(`any_of _ d),enlist[`legs]!enlist {[p] (count p)#enlist `m`a`b};h;p;now];enlist "reference has not reached the horizon for b";"as legs, b would be required every time"];
    .qunit.assertEquals[.qetl.job.stream.horizons.cover[d;rows[t0;`m`m`b`b;-3 11 -3 3];p;now];enlist "no reference for a";"no alternative covered: the first reason is given"];
    .qunit.assertEquals[.qetl.job.stream.horizons.cover[d;rows[t0;`a`a`b`b;-3 11 -3 3];p;now];enlist "no reference for m";"a leg is required whichever alternative answers"];
    ks:.qetl.job.stream.horizons.reference_for[d;h;p];
    .qunit.assertEquals[distinct ks`sym;`m`a`b;"the reference handed on holds every alternative's rows"]};

/ #3572: any_of is a function, and only alongside legs
.qt.qetl.job.stream.horizons.test_any_of_needs_legs_and_a_function:{[t]
    .qt.qetl.job.stream.horizons.define_src_transform[];
    d:@[.qt.qetl.job.stream.horizons.decl_for[`hz_any];`transform`lateness;:;(`horizontest_src;0D)];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_any;];d,`event_time`ready_on`any_of!(`source_time;`reference;{[p] p});"*alternatives to its legs - declare legs too*";"any_of without legs"]};

/ #3573: an event whose horizons are capped at its close is ready once the close and the lateness have passed, with no book at or after the close
.qt.qetl.job.stream.horizons.test_an_event_is_ready_at_its_close_without_a_book_after_it:{[t]
    t0:.qt.qetl.job.stream.horizons.t0;
    cap:t0+0D00:00:04;
    d:.qt.qetl.job.stream.horizons.rd[],`event_time`ready_on`legs`closes!(`time;`reference;{[p] (count p)#enlist enlist `a};{[p] (count p)#enlist .qt.qetl.job.stream.horizons.t0+0D00:00:04});
    p:([] time:enlist t0; sym:enlist `a);
    h:([] sym:`a`a; venue:`s`s; time:t0+`timespan$1e9*-3 3);
    .qunit.assertEquals[.qetl.job.stream.horizons.cover[d;h;p;t0+0D00:00:20];enlist "reference has not reached the horizon for a";"before the close's grace (close + 30s lateness) it waits"];
    .qunit.assertEquals[.qetl.job.stream.horizons.cover[d;h;p;t0+0D00:00:35];enlist "";"after it the closed session covers it, though no book reached the close"];
    .qunit.assertEquals[.qetl.job.stream.horizons.cover[(`closes _ d);h;p;t0+0D00:00:35];enlist "reference has not reached the horizon for a";"without a close the same books never cover the horizon"];
    .qunit.assertEquals[.qetl.job.stream.horizons.why_not_ready[d;h;p;cap];enlist "reference has not reached the horizon for a";"the wall is due at the close, not at the horizon: at the close it is the reference that is asked"];
    .qunit.assertEquals[.qetl.job.stream.horizons.why_not_ready[d,enlist[`ready_on]!enlist `both;h;p;cap-0D00:00:01];enlist "horizon has not elapsed";"and before the close it is the wall"]};

.qt.qetl.job.stream.horizons.test_readiness_needs_every_source_to_reach_the_horizon:{[t]
    / a at T+11 has passed the horizon; b's last book, T+8, is inside max_age of it and has not
    rows:((`a;-3);(`b;-3);(`a;11);(`b;8));
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.why[rows;12];"a source has not reached the horizon for a";"b is behind, whatever a has reached"];
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.why[rows,enlist (`b;11);12];"";"ready once b has passed the horizon too"];
    / #3149: a book stamped exactly at the horizon may have a second one stamped the same instant in flight
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.why[rows,enlist (`b;10);12];"a source has not reached the horizon for a";"a book exactly at the horizon covers it only from the grace"];
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.why[rows,enlist (`b;10);40];"";"and does at the grace"];
    / #2455: b's last book, T+4, is older than max_age at the horizon - but a feed lagging that far
    / still has its books from T+5 on in flight, so it is waited for too, until the grace
    lag:((`a;-3);(`b;-3);(`a;11);(`b;4));
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.why[lag;12];"a source has not reached the horizon for a";"a source further behind than max_age is waited for"];
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.why[lag;40];"";"and only until horizon + lateness"]};

.qt.qetl.job.stream.horizons.test_the_grace_after_lateness_waives_a_silent_source_and_the_lookback_reach:{[t]
    behind:((`a;-3);(`b;-3);(`a;11);(`b;8));
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.why[behind;39];"a source has not reached the horizon for a";"a second short of horizon + lateness"];
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.why[behind;40];"";"at horizon + lateness a book stamped earlier cannot still arrive"];
    / no book at or before T-2s, one at T-0.5s: the lookback reach alone
    start:((`a;-0.5);(`a;11));
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.why[start;12];"no time at or before the lookback for a";"an older book could still arrive"];
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.why[start;40];"";"waived at the grace"];
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.why[enlist (`a;11);40];"";"past the grace no anchor at all is needed: an event before the first book is scored, unavailable where no book answers, as the backfill does (#3015)"];
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.why[enlist (`a;11);12];"no time at or before the lookback for a";"before the grace an older book could still arrive"]};

/ #3516: a series' newest book is never evicted. With max_age the buffer kept one anchor per `by` key, so a
/ venue that quotes every 50s, 20s behind, lost its previous book to the trim and readiness stopped waiting for it:
/ the live markout scored without the book in flight that the backfill's as-of uses.
.qt.qetl.job.stream.horizons.test_a_slow_source_within_its_liveness_window_survives_the_trim_and_is_waited_for:{[t]
    t0:.qt.qetl.job.stream.horizons.t0;
    d:.qt.qetl.job.stream.horizons.rd[],enlist[`ready_on]!enlist `both;
    rows:((`a;-40);(`b;-42);(`c;-100);(`a;-1));
    hist:([] sym:`a`a`a`a; venue:rows[;0]; time:t0+(`timespan$1e9*rows[;1]));
    / the oldest pending event is t0: its need is lateness back, and the lookback before that
    kept:.qetl.job.stream.horizons.retain[d;hist;(t0-d`lateness)-d`lookback];
    .qunit.assertEquals[kept`venue;`a`b`c`a;"every source's newest book stays: b, past max_age, and c, long silent, too"];
    / a has since passed the horizon; b, held only because it is live, has not
    reach:.qetl.job.stream.horizons.reach[d;kept,([] sym:enlist `a; venue:enlist `a; time:enlist t0+0D00:00:11)];
    .qunit.assertEquals[first .qetl.job.stream.horizons.not_ready[d;reach;enlist t0;enlist enlist `a;enlist 0Wp;t0+0D00:00:12];
        "a source has not reached the horizon for a";"so the event waits for b, which may have a book in flight"];
    .qunit.assertEquals[first .qetl.job.stream.horizons.not_ready[d;reach;enlist t0;enlist enlist `a;enlist 0Wp;t0+0D00:00:40];
        "";"and only until horizon + lateness"];
    / a source silent for good costs its one newest row, and no event waits on it past the grace
    later:.qetl.job.stream.horizons.retain[d;hist;(t0+0D00:02:00-d`lateness)-d`lookback];
    .qunit.assertEquals[(later`venue;later`time);(`b`c`a;t0+(`timespan$1e9*-42 -100 -1));"two minutes on, one row per source: the older row of a is gone"]};

/ --- jobs of one process share one reference buffer (#2288) ------------------------------------------------

/ The reference input with a column the shared job's transform does not read, to meet a shape mismatch.
.qt.qetl.job.stream.horizons.define_wide_transform:{[]
    if[`horizontest_wide in .qetl.transform.defined[]; :()];
    wide:update extra:`float$() from .qt.qetl.job.stream.horizons.refs;
    .qetl.transform.define[`horizontest_wide;`inputs`output`fn`examples!(
        `events`refs!(.qt.qetl.job.stream.horizons.events;wide);
        .qt.qetl.job.stream.horizons.priced;
        {[e;r] .qt.qetl.job.stream.horizons.price[e;select time, sym, mid from r]};
        enlist `inputs`expected!(
            `events`refs!(([] time:enlist .qt.qetl.job.stream.horizons.t0; sym:enlist `a; px:enlist 1f);
                ([] time:.qt.qetl.job.stream.horizons.t0+0D00:00:00.5 0D00:00:05; sym:`a`a; mid:1.5 9f; extra:2#0n));
            ([] sym:enlist `a; event_time:enlist .qt.qetl.job.stream.horizons.t0; px:enlist 1f; ref:enlist 1.5)))]}

/ Two jobs reading hz_refs, shared or not, and the heap holding n reference rows adds to each.
.qt.qetl.job.stream.horizons.pair:{[shared;n]
    ex:$[shared; enlist[`shared_reference]!enlist 1b; ()!()];
    sfx:$[shared; "_s"; "_u"];
    a:.qt.qetl.job.stream.horizons.job[`$"hz_pa",sfx;ex];
    b:.qt.qetl.job.stream.horizons.job[`$"hz_pb",sfx;ex];
    big:.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+til n;n#1f];
    .Q.gc[];
    u0:(.Q.w[])`used;
    (.qt.qetl.job.stream.horizons.ns[a;`on_batch])[`hz_refs;big];
    (.qt.qetl.job.stream.horizons.ns[b;`on_batch])[`hz_refs;big];
    u1:(.Q.w[])`used;
    (u1-u0;count .qt.qetl.job.stream.horizons.ns[a;`history];count .qt.qetl.job.stream.horizons.ns[b;`history])}

.qt.qetl.job.stream.horizons.test_jobs_that_share_a_reference_hold_it_once:{[t]
    n:200000;
    apart:.qt.qetl.job.stream.horizons.pair[0b;n];
    together:.qt.qetl.job.stream.horizons.pair[1b;n];
    .qunit.assertEquals[apart 1 2;n,n;"unshared, each job holds the rows"];
    .qunit.assertEquals[together 1 2;n,n;"shared, each job still reads them all - as its own history"];
    / PeachQ's .Q.w[] counts the heap in whole blocks (v0.92: 12582848 bytes shared against 320
    / apart), so the bytes are measured on KDB-X
    if[.qetl.io.on_peachq; :.qunit.assertTrue[1b;"PeachQ's .Q.w[] does not resolve a heap delta: measured on KDB-X"]];
    .qunit.assertTrue[(together 0)<0.7*apart 0;"but the heap holds them once: ",string[together 0]," bytes against ",string apart 0]};

.qt.qetl.job.stream.horizons.test_the_first_member_to_see_a_batch_appends_it_and_the_rest_add_nothing:{[t]
    a:.qt.qetl.job.stream.horizons.job[`hz_qa;enlist[`shared_reference]!enlist 1b];
    b:.qt.qetl.job.stream.horizons.job[`hz_qb;enlist[`shared_reference]!enlist 1b];
    batch:.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+(0D00:00:01*til 3);1 2 3f];
    (.qt.qetl.job.stream.horizons.ns[b;`on_batch])[`hz_refs;batch];
    (.qt.qetl.job.stream.horizons.ns[a;`on_batch])[`hz_refs;batch];
    (.qt.qetl.job.stream.horizons.ns[b;`on_batch])[`hz_refs;batch];
    h:{.qt.qetl.job.stream.horizons.ns[x;`history]} each a,b;
    .qunit.assertEquals[(count h 0;(h 0)~h 1);(3;1b);"three rows however many members saw the batch, and the same rows in both"]};

.qt.qetl.job.stream.horizons.test_a_tick_of_one_member_keeps_what_another_still_needs:{[t]
    t0:.qt.qetl.job.stream.horizons.t0;
    ex:`shared_reference`max_age!(1b;0D00:00:30);
    a:.qt.qetl.job.stream.horizons.job[`hz_ra;ex];
    b:.qt.qetl.job.stream.horizons.job[`hz_rb;ex];
    / a's event waits for its second; b has nothing pending
    (.qt.qetl.job.stream.horizons.ns[a;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`a;t0]];
    (.qt.qetl.job.stream.horizons.ns[a;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;t0+0D00:00:00.5 0D00:01:00;1.5 9f]];
    / b ticks long after: alone it would drop everything older than its own floor
    (.qt.qetl.job.stream.horizons.ns[b;`score_ready]) t0+0D00:00:00.9;
    (.qt.qetl.job.stream.horizons.ns[b;`score_ready]) t0+0D00:00:00.9;
    kept:exec time from .qt.qetl.job.stream.horizons.ns[a;`history];
    .qunit.assertTrue[(t0+0D00:00:00.5) in kept;"the book a's pending event is priced by survives b's tick"];
    (.qt.qetl.job.stream.horizons.ns[a;`score_ready]) t0+0D00:00:01;
    .qunit.assertEquals[exec ref from last last .qt.qetl.job.stream.horizons.sent;enlist 1.5;"and a scores against it"];
    .qunit.assertEquals[.qt.qetl.job.stream.horizons.ns[a;`history]~.qt.qetl.job.stream.horizons.ns[b;`history];1b;"the members still hold one value"]};

.qt.qetl.job.stream.horizons.test_a_member_that_reads_the_table_in_another_shape_is_refused:{[t]
    .qt.qetl.job.stream.horizons.define_wide_transform[];
    .qt.qetl.job.stream.horizons.job[`hz_wa;enlist[`shared_reference]!enlist 1b];
    d:@[.qt.qetl.job.stream.horizons.decl_for[`hz_pw];`transform;:;`horizontest_wide],enlist[`shared_reference]!enlist 1b;
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_pw;];d;"*shared_reference: hz_pw reads hz_refs as time, sym, mid, extra, but hz_wa shares that buffer as time, sym, mid*";"one buffer has one shape"];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_pq;];.qt.qetl.job.stream.horizons.decl_for[`hz_pq],enlist[`shared_reference]!enlist 1;"*shared_reference must be a boolean*";"and the key is a flag"]};

/ #3102: a transform is handed the reference rows of the ready events' legs, not every sym's buffer
.qt.qetl.job.stream.horizons.test_the_transform_is_handed_only_the_ready_events_legs:{[t]
    d:`legs`by!({[e] (count e)#enlist `a`b};enlist `sym);
    h:([] time:.qt.qetl.job.stream.horizons.t0+0D00:00:01*til 5; sym:`a`z`b`z`c; mid:1 2 3 4 5f);
    ready:([] time:enlist .qt.qetl.job.stream.horizons.t0; sym:enlist `a; px:enlist 1f);
    got:.qetl.job.stream.horizons.reference_for[d;h;ready];
    .qunit.assertEquals[got`sym;`a`b;"only the legs of the ready events, in buffer order"];
    .qunit.assertEquals[.qetl.job.stream.horizons.reference_for[d;h;0#ready];0#h;"no ready event, no reference row"];
    .qunit.assertEquals[.qetl.job.stream.horizons.reference_for[enlist[`by]!enlist enlist `sym;h;ready];h;"a job declaring no legs gets the buffer whole"];
    nm:.qt.qetl.job.stream.horizons.job[`hz_legs3102;`legs`ready_on!({[e] (count e)#enlist enlist `a};`reference)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`z;.qt.qetl.job.stream.horizons.t0+-0D00:00:01 0D00:00:02;7 8f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+-0D00:00:01 0D00:00:02;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.ev[`a;.qt.qetl.job.stream.horizons.t0]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:03;
    .qunit.assertEquals[(first .qt.qetl.job.stream.horizons.sent)[1]`ref;enlist 1f;"scored against its own sym's book, as before the cut"]};

/ #3102: under ready_on both the coverage is asked only of the events the wall lets through
.qt.qetl.job.stream.horizons.test_both_asks_the_coverage_only_of_events_the_wall_lets_through:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_b6;`event_time`ready_on!(`source_time;`both)];
    d:.qetl.job.stream.horizons.def nm;
    t0:.qt.qetl.job.stream.horizons.t0;
    p:([] source_time:t0+0D00:00:00 0D00:00:10; sym:`a`a);
    / a history that coverage could not read at all: it is never read while the wall rules every event out
    junk:([] x:1 2);
    inside:t0+0D00:00:00.5;
    .qunit.assertEquals[.qetl.job.stream.horizons.why_not_ready[d;junk;1#p;inside];enlist "horizon has not elapsed";"wall first, coverage never asked"];
    .qunit.assertEquals[count .qetl.job.stream.horizons.why_not_ready[d;junk;0#p;inside];0;"nothing pending is nothing asked"];
    h:.qt.qetl.job.stream.horizons.rf[`a;t0+-0D00:00:01 0D00:00:00.5;1 2f];
    mixed:.qetl.job.stream.horizons.why_not_ready[d;h;p;t0+0D00:00:05];
    .qunit.assertEquals[(mixed 0;mixed 1);("reference has not reached the horizon for a";"horizon has not elapsed");"the event past the wall is explained by coverage, the other by the wall"]};

/ #3102: a redelivery replaces the held event whose identity it repeats, found without hashing the whole queue
.qt.qetl.job.stream.horizons.test_candidates_are_the_held_rows_matching_the_batch_on_every_identity_column:{[t]
    d:enlist[`identity]!enlist `sym`id;
    held:([] sym:`a`a`b`a; id:`x`y`x`x; px:1 2 3 4f);
    x:([] sym:enlist `a; id:enlist `x; px:enlist 9f);
    .qunit.assertEquals[.qetl.job.stream.horizons.candidates[d;held;x];0 3;"a/x twice; a/y and b/x share one column only"];
    both:([] sym:`a`b; id:`y`x; px:9 9f);
    .qunit.assertEquals[.qetl.job.stream.horizons.candidates[d;held;both];0 1 2 3;"a superset: each column's value occurs in the batch, the hash then decides"];
    .qunit.assertEquals[.qetl.job.stream.horizons.candidates[d;held;0#x];`long$();"an empty batch matches nothing"];
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_id_cand;`event_time`identity!(`source_time;`sym`id)];
    r:{[nm;at;s;i] (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[s;at;i]]}[nm;.qt.qetl.job.stream.horizons.t0];
    r[`a;`x]; r[`a;`y]; r[`b;`x];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;update px:7f from .qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`x]];
    p:.qt.qetl.job.stream.horizons.ns[nm;`pending];
    .qunit.assertEquals[(p`sym;p`id;p`px);(`a`b`a;`y`x`x;1 1 7f);"the redelivered a/x replaced the held one, the others stay in order"]};

/ --- no event lost without a reason, none holding the others back (#3149) -------------------------------

/ The source-stamped transform, except that it throws on any event with a negative px: a poison event.
.qt.qetl.job.stream.horizons.define_poison_transform:{[]
    if[`horizontest_poison in .qetl.transform.defined[]; :()];
    .qetl.transform.define[`horizontest_poison;`inputs`output`fn`examples!(
        `events`refs!(.qt.qetl.job.stream.horizons.sevents;.qt.qetl.job.stream.horizons.refs);
        .qt.qetl.job.stream.horizons.spriced;
        {[e;r] if[any 0>e`px; '"poisoned event"]; .qt.qetl.job.stream.horizons.sprice[e;r]};
        enlist `inputs`expected!(
            `events`refs!(([] time:enlist .qt.qetl.job.stream.horizons.t0+0D00:00:30; source_time:enlist .qt.qetl.job.stream.horizons.t0;
                    sym:enlist `a; id:enlist `e1; px:enlist 1f);
                ([] time:.qt.qetl.job.stream.horizons.t0+0D00:00:00.5 0D00:00:05; sym:`a`a; mid:1.5 9f));
            ([] sym:enlist `a; id:enlist `e1; px:enlist 1f; ref:enlist 1.5)))];
    }

/ A source-stamped job on the poison transform.
.qt.qetl.job.stream.horizons.pjob:{[nm;extra]
    .qt.qetl.job.stream.horizons.define_poison_transform[];
    .qt.qetl.job.stream.horizons.sjob[nm;(enlist[`transform]!enlist `horizontest_poison),extra]}

/ an event with its own px
.qt.qetl.job.stream.horizons.pev:{[i;p] update px:p from .qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;i]}

.qt.qetl.job.stream.horizons.test_an_event_the_transform_throws_on_fails_alone:{[t]
    nm:.qt.qetl.job.stream.horizons.pjob[`hz_poison1;`event_time`identity!(`source_time;`id)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:00 0D00:00:02;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.pev[`good;1f],.qt.qetl.job.stream.horizons.pev[`bad;-1f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:02;
    .qunit.assertEquals[(raze .qt.qetl.job.stream.horizons.sent[;1])`id;enlist `good;"the good event is published"];
    gone:.qt.qetl.job.stream.horizons.ns[nm;`expired];
    .qunit.assertEquals[(gone`id;gone`reason);(enlist `bad;enlist `$"transform threw");"the poison one is expired with the reason"];
    .qunit.assertEquals[(count .qt.qetl.job.stream.horizons.ns[nm;`pending];count .qt.qetl.job.stream.horizons.ns[nm;`completed]);0 1;"nothing left to block the queue; only the published one remembered"]};

.qt.qetl.job.stream.horizons.test_a_transform_throwing_on_every_event_keeps_them_until_expiry:{[t]
    nm:.qt.qetl.job.stream.horizons.pjob[`hz_poison2;`event_time`expire_after!(`source_time;0D00:00:05)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:00 0D00:00:02;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.pev[`bad;-1f]];
    .qunit.assertThrows[.qt.qetl.job.stream.horizons.ns[nm;`score_ready];.qt.qetl.job.stream.horizons.t0+0D00:00:02;"poisoned event";"a transform down for every event surfaces"];
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.ns[nm;`pending];1;"and leaves it queued for a retry"];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:06;
    .qunit.assertEquals[(count .qt.qetl.job.stream.horizons.ns[nm;`pending];(.qt.qetl.job.stream.horizons.ns[nm;`expired])`reason);(0;enlist `$"transform threw");
        "expire_after gives up on it, with the reason, and the job goes on"]};

/ #3261: under continuous inflow a down transform raises on every tick, since a fresh event is always ready; the
/ raise used to skip the expiry and the trim, so expire_after never fired and pending and history grew without bound.
.qt.qetl.job.stream.horizons.test_a_down_transform_under_inflow_still_expires_and_trims:{[t]
    nm:.qt.qetl.job.stream.horizons.pjob[`hz_poison_inflow;`event_time`expire_after!(`source_time;0D00:00:05)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:00 0D00:00:02;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.pev[`old;-1f]];
    .qunit.assertThrows[.qt.qetl.job.stream.horizons.ns[nm;`score_ready];.qt.qetl.job.stream.horizons.t0+0D00:00:02;"poisoned event";"down at the first tick"];
    fresh:update source_time:.qt.qetl.job.stream.horizons.t0+0D00:00:05, time:.qt.qetl.job.stream.horizons.t0+0D00:00:35 from .qt.qetl.job.stream.horizons.pev[`fresh;-1f];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;fresh];
    .qunit.assertThrows[.qt.qetl.job.stream.horizons.ns[nm;`score_ready];.qt.qetl.job.stream.horizons.t0+0D00:00:06;"poisoned event";"the fresh event is ready, so the tick still raises"];
    gone:.qt.qetl.job.stream.horizons.ns[nm;`expired];
    .qunit.assertEquals[(gone`id;gone`reason);(enlist `old;enlist `$"transform threw");"the event past expire_after is given up on all the same"];
    .qunit.assertEquals[exec id from .qt.qetl.job.stream.horizons.ns[nm;`pending];enlist `fresh;"only the fresh event is still queued"]};

/ #3261: a reference-ready event waits for books in flight until event_time + horizon + lateness; an expire_after inside
/ that grace gave up on events whose books could still arrive.
.qt.qetl.job.stream.horizons.test_expire_after_inside_the_reference_grace_is_refused:{[t]
    .qt.qetl.job.stream.horizons.define_transform[];
    d:.qt.qetl.job.stream.horizons.decl_for[`hz_grace],`ready_on`lateness`expire_after!(`reference;0D00:00:30;0D00:00:15);
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_grace;];d;"*expire_after must be longer than horizon + lateness*";"expiring inside the grace"];
    .qunit.assertEquals[.qetl.job.stream.at_horizons[`hz_grace;@[d;`expire_after;:;0D00:00:32]];`hz_grace;"past horizon + lateness it is accepted"]};

/ #3614: one reference-ready event that never gets its books would pin the reference history for ever
.qt.qetl.job.stream.horizons.test_a_reference_ready_job_without_expire_after_is_refused:{[t]
    .qt.qetl.job.stream.horizons.define_transform[];
    d:.qt.qetl.job.stream.horizons.decl_for[`hz_noexp];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_noexp;];d,enlist[`ready_on]!enlist `reference;"define: horizon job hz_noexp reads the reference to be ready (ready_on reference) and declares no expire_after*";"reference without expire_after"];
    .qunit.assertThrows[.qetl.job.stream.at_horizons[`hz_noexp;];d,enlist[`ready_on]!enlist `both;"define: horizon job hz_noexp reads the reference to be ready (ready_on both) and declares no expire_after*";"both without expire_after"];
    ok:d,`ready_on`lateness`expire_after!(`reference;0D00:00:30;0D00:00:32);
    .qunit.assertEquals[.qetl.job.stream.at_horizons[`hz_noexp;ok];`hz_noexp;"with expire_after it is accepted"]};

/ A check the test switches: it fails the whole batch while flagged.
.qt.qetl.job.stream.horizons.flagged:1b
.qt.qetl.job.stream.horizons.switched:{[x] .qt.qetl.job.stream.horizons.gate[.qt.qetl.job.stream.horizons.flagged;x]}

.qt.qetl.job.stream.horizons.test_a_publish_a_check_holds_keeps_the_events_queued:{[t]
    `.qt.qetl.job.stream.horizons.flagged set 1b;
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_held;`event_time`identity`check`on_fail!(`source_time;`id;.qt.qetl.job.stream.horizons.switched;`hold)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:00 0D00:00:02;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:02;
    .qunit.assertEquals[(count .qt.qetl.job.stream.horizons.sent;count .qt.qetl.job.stream.horizons.ns[nm;`pending];count .qt.qetl.job.stream.horizons.ns[nm;`completed]);0 1 0;
        "withheld, so still queued and not remembered as scored"];
    `.qt.qetl.job.stream.horizons.flagged set 0b;
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:03;
    .qunit.assertEquals[(count .qt.qetl.job.stream.horizons.sent;count .qt.qetl.job.stream.horizons.ns[nm;`pending]);1 0;"published once the check passes"]};

.qt.qetl.job.stream.horizons.test_a_publish_held_until_expiry_is_recorded_with_the_reason:{[t]
    `.qt.qetl.job.stream.horizons.flagged set 1b;
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_held2;`event_time`expire_after`check`on_fail!(`source_time;0D00:00:05;.qt.qetl.job.stream.horizons.switched;`hold)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:00 0D00:00:02;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:02;
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:06;
    `.qt.qetl.job.stream.horizons.flagged set 0b;
    .qunit.assertEquals[(count .qt.qetl.job.stream.horizons.ns[nm;`pending];(.qt.qetl.job.stream.horizons.ns[nm;`expired])`reason);(0;enlist `$"publish withheld by the job's check");
        "given up on with the reason, never silently"]};

.qt.qetl.job.stream.horizons.test_rows_the_plant_contract_refuses_fail_alone:{[t]
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_refused;`event_time`identity!(`source_time;`id)];
    / a publisher standing in for the plant's contract: it refuses any batch holding a negative px, as a returning withhold
    .qetl.job.stream.wire[nm;{[t;x] $[any 0>x`px;
        .qetl.job.stream.withhold[`hz_refused;t;x;"plant contract: px must not be negative";();count x];
        [.qt.qetl.job.stream.horizons.sent,:enlist (t;x); count x]]}];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;.qt.qetl.job.stream.horizons.t0+0D00:00:00 0D00:00:02;1 2f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.pev[`good;1f],.qt.qetl.job.stream.horizons.pev[`bad;-1f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:02;
    .qunit.assertEquals[(raze .qt.qetl.job.stream.horizons.sent[;1])`id;enlist `good;"the row the contract takes is published"];
    gone:.qt.qetl.job.stream.horizons.ns[nm;`expired];
    .qunit.assertEquals[(gone`id;gone`reason);(enlist `bad;enlist `$"plant contract refused its rows");"the refused one is expired at once, with the reason"];
    .qunit.assertEquals[(count .qt.qetl.job.stream.horizons.ns[nm;`pending];count .qt.qetl.job.stream.horizons.ns[nm;`completed]);0 1;"only the published one is remembered"]};

.qt.qetl.job.stream.horizons.test_an_event_later_than_lateness_is_expired_on_arrival:{[t]
    / sev is received 30s after it happened: later than a 10s lateness
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_late;`event_time`lateness!(`source_time;0D00:00:10)];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    .qunit.assertEquals[(count .qt.qetl.job.stream.horizons.ns[nm;`pending];(.qt.qetl.job.stream.horizons.ns[nm;`expired])`reason);(0;enlist `later_than_lateness);
        "its reference may be evicted: given up on with the reason, not scored unavailable"];
    ok:.qt.qetl.job.stream.horizons.sjob[`hz_late_ok;`event_time`lateness!(`source_time;0D00:00:30)];
    (.qt.qetl.job.stream.horizons.ns[ok;`on_batch])[`hz_events;.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1]];
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.ns[ok;`pending];1;"exactly lateness late is still on time"]};

.qt.qetl.job.stream.horizons.test_expired_reasons_name_no_instant_and_the_ledger_is_bounded:{[t]
    keep0:.qetl.job.stream.horizons.expired_keep;
    `.qetl.job.stream.horizons.expired_keep set 3;
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_bound;`event_time`ready_on`expire_after`lateness!(`source_time;`reference;0D00:00:35;0D00:00:31)];
    / a's reference never reaches any event's horizon
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_refs;.qt.qetl.job.stream.horizons.rf[`a;enlist .qt.qetl.job.stream.horizons.t0-0D00:00:01;enlist 1f]];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;raze {[i] .qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0+i*0D00:00:00.1;`$"e",string i]} each til 5];
    r:@[{[nm] (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) .qt.qetl.job.stream.horizons.t0+0D00:00:40; .qt.qetl.job.stream.horizons.ns[nm;`expired]};nm;{[e] e}];
    `.qetl.job.stream.horizons.expired_keep set keep0;
    .qunit.assertEquals[count r;3;"only the newest expired_keep rows are kept"];
    .qunit.assertEquals[distinct r`reason;enlist `$"reference has not reached the horizon for a";"one reason for all five - no instant interned per event"]};

/ #3337: a correction of an event still pending, arriving later than lateness, was expired while the stale delivery it
/ corrects was scored and published. The pending event holds its reference: the last delivery wins.
.qt.qetl.job.stream.horizons.test_a_late_redelivery_of_a_pending_event_replaces_it:{[t]
    / sev is received 30s after it happened: exactly the lateness; the correction 10s later still
    nm:.qt.qetl.job.stream.horizons.sjob[`hz_late_fix;`event_time`identity`lateness!(`source_time;`id;0D00:00:30)];
    e:.qt.qetl.job.stream.horizons.sev[`a;.qt.qetl.job.stream.horizons.t0;`e1];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;e];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;update px:5f, time:time+0D00:00:10 from e];
    .qunit.assertEquals[(exec px from .qt.qetl.job.stream.horizons.ns[nm;`pending];count .qt.qetl.job.stream.horizons.ns[nm;`expired]);(enlist 5f;0);
        "the correction replaced the pending event, and nothing expired"];
    (.qt.qetl.job.stream.horizons.ns[nm;`on_batch])[`hz_events;update id:`e2, time:time+0D00:00:10 from e];
    .qunit.assertEquals[(.qt.qetl.job.stream.horizons.ns[nm;`expired])`reason;enlist `later_than_lateness;"a late event with no pending twin is still expired"]};

/ LIVE-3: a book stamped before one its source already delivered is not seen by an event already scored; the live
/ job cannot wait for a reordering nobody bounds, so it counts and logs it. Rows of ANOTHER source, or in order, are not.
.qt.qetl.job.stream.horizons.test_a_reference_row_behind_its_own_source_is_counted_and_logged:{[t]
    nm:.qt.qetl.job.stream.horizons.msjob[`hz_reorder;enlist[`retain_by]!enlist `sym`venue];
    ob:.qt.qetl.job.stream.horizons.ns[nm;`on_batch];
    t0:.qt.qetl.job.stream.horizons.t0;
    ob[`hz_refs;([] time:t0+0D00:00:05 0D00:00:06; sym:`a`a; venue:`s1`s2; mid:1 2f)];
    r0:.qetl.metrics.total`reordered_rows;
    lines:.qt.support.captured_log[0b;{[ob;t0;u] ob[`hz_refs;([] time:t0+0D00:00:03 0D00:00:07 0D00:00:06; sym:`a`a`a; venue:`s1`s2`s2; mid:3 4 5f)]}[ob;t0]];
    .qunit.assertEquals[(.qetl.metrics.total`reordered_rows)-r0;2;"s1's 3s book behind its 5s one, and s2's 6s behind the 7s just before it"];
    .qunit.assertTrue[any {[l] l[2] like "reference rows arrived behind*"} each lines;"and the batch is logged"];
    .qunit.assertEquals[count .qt.qetl.job.stream.horizons.ns[nm;`history];5;"every row is still kept: the twin's as-of would use them"]};

/ LIVE-3 (#3569): a book that lands behind its own source's newer one after an event was scored marks that event for
/ rescore, and the twin's as-of (the transform over the books now held) differs from the live row: it is that window a
/ rebuild resolves. An event the book cannot reach is left alone.
.qt.qetl.job.stream.horizons.test_a_reordered_book_marks_the_scored_events_it_could_reach_for_rescore:{[t]
    nm:.qt.qetl.job.stream.horizons.msjob[`hz_rescore;`retain_by`identity`lookback!(`sym`venue;`sym`time;0D00:00:01)];
    ob:.qt.qetl.job.stream.horizons.ns[nm;`on_batch];
    t0:.qt.qetl.job.stream.horizons.t0;
    / e1 at t0, priced from the 1.0 book; e2 an hour later, from its own, which is there before e2's window starts
    ob[`hz_refs;([] time:(t0-0D00:00:02),(t0+0D01)-0D00:00:02; sym:2#`a; venue:2#`s1; mid:1 1f)];
    ob[`hz_events;.qt.qetl.job.stream.horizons.ev[`a;t0],.qt.qetl.job.stream.horizons.ev[`a;t0+0D01]];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) t0+0D01+0D00:00:05;
    live:exec ref from raze {x 1} each .qt.qetl.job.stream.horizons.sent;
    .qunit.assertEquals[live;1 1f;"both events were scored on the books they had"];
    .qunit.assertEquals[count .qetl.job.stream.horizons.rescore nm;0;"nothing arrived out of order: nothing is marked"];
    / stamped t0-1s, behind the hour-later book its own source already delivered
    late:([] time:enlist t0-0D00:00:01; sym:enlist `a; venue:enlist `s1; mid:enlist 3f);
    ob[`hz_refs;late];
    r:.qetl.job.stream.horizons.rescore nm;
    .qunit.assertEquals[(r`event_time;r`behind);(enlist t0;enlist t0-0D00:00:01);"e1 is marked with the book that could have priced it; the hour-later event is not"];
    twin:exec ref from .qt.qetl.job.stream.horizons.mprice[.qt.qetl.job.stream.horizons.ev[`a;t0];.qt.qetl.job.stream.horizons.ns[nm;`history]];
    .qunit.assertEquals[twin;enlist 3f;"the twin's as-of uses that book, so the live 1.0 is the row to rescore"];
    ob[`hz_refs;late];
    .qunit.assertEquals[count .qetl.job.stream.horizons.rescore nm;1;"a second arrival marks nothing twice"]};

/ The events a job defined with `extra` marks when a book of s1 stamped `off` arrives behind s1's book at t0+20s; the scored events
/ are at t0 + the seconds in `at`.
.qt.qetl.job.stream.horizons.marked:{[nm;extra;at;off]
    nm:.qt.qetl.job.stream.horizons.msjob[nm;(`retain_by`identity!(`sym`venue;`sym`time)),extra];
    ob:.qt.qetl.job.stream.horizons.ns[nm;`on_batch];
    t0:.qt.qetl.job.stream.horizons.t0;
    ob[`hz_refs;([] time:t0+-0D00:01 0D00:00:20; sym:2#`a; venue:2#`s1; mid:1 1f)];
    ob[`hz_events;raze .qt.qetl.job.stream.horizons.ev[`a] each t0+0D00:00:01*at];
    (.qt.qetl.job.stream.horizons.ns[nm;`score_ready]) t0+0D00:00:01*1+max at;
    ob[`hz_refs;([] time:enlist t0+off; sym:enlist `a; venue:enlist `s1; mid:enlist 3f)];
    `long$((exec event_time from .qetl.job.stream.horizons.rescore nm)-t0)%0D00:00:01}

/ A book prices a probe up to max_age after its stamp, and the earliest probe is lookback before the event: the band ends at lookback + max_age.
.qt.qetl.job.stream.horizons.test_a_reordered_book_reaches_events_up_to_lookback_and_max_age_after_it:{[t]
    f:.qt.qetl.job.stream.horizons.marked;
    / the horizon is 1s: the book at +5s reaches back to an event at +4s
    .qunit.assertEquals[f[`hz_reach1;`lookback`max_age!(0D00:00:02;0D00:00:05);3 4 5 12 13;0D00:00:05];4 5 12;"+4s by its horizon to +12s, 2s of lookback and 5s of max_age"];
    .qunit.assertEquals[f[`hz_reach2;enlist[`max_age]!enlist 0D;4 5 6;0D00:00:05];4 5;"a max_age of nothing: a book at the probe itself"]};

/ With no bound on the age the book answers until the next one of its series (s1's at +20s), and no further: the job does not
/ mark everything it scored since.
.qt.qetl.job.stream.horizons.test_with_no_age_limit_a_reordered_book_reaches_the_next_of_its_series:{[t]
    f:.qt.qetl.job.stream.horizons.marked;
    .qunit.assertEquals[f[`hz_reach3;()!();3 4 19 20 25;0D00:00:05];4 19;"none declared: up to s1's next book"];
    .qunit.assertEquals[f[`hz_reach4;`lookback`max_age!(0D00:00:02;0Wn);3 4 19 21 22 25;0D00:00:05];4 19 21;"0Wn is the same, and 2s of lookback reach over the next book"]};

/ The band near the ends of the timestamp range: a sum past the last timestamp wraps, and neither a null stamp nor a wrapped one may mark.
.qt.qetl.job.stream.horizons.test_the_rescore_band_does_not_wrap_at_the_ends_of_time:{[t]
    nm:.qt.qetl.job.stream.horizons.msjob[`hz_ends;`identity`lookback!(`sym`time;0D00:00:01)];
    cq:` sv (.qetl.job.stream.namespace nm),`completed;
    et:(-0Wp+0D01;2026.09.17D10:00:00;0Wp-0D01);
    mark:{[cq;et;nm;ma;tb]
        cq set ([] id:3#0Ng; at:et; event_time:et; behind:3#0Np);
        .qetl.job.stream.horizons.mark_rescore[nm;`horizon`lookback`max_age!(0D00:00:01;0D00:00:01;ma);tb;(count tb)#0Np];
        (get cq)`behind}[cq;et;nm];
    .qunit.assertEquals[mark[10D;(0Np;0Wp-0D02)];(0Np;0Np;0Wp-0D02);"the late book reaches the last event alone, and the null stamp none"];
    .qunit.assertEquals[mark[0Wn-1;enlist 2026.01.01D00:00:00];(0Np;2026.01.01D00:00:00;2026.01.01D00:00:00);"a max_age of centuries reaches every later event"]};
