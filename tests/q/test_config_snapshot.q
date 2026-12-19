/ test_config_snapshot.q - write-once configuration snapshots
/ (src/etl/core/config_snapshot.q, .qetl.snapshot, #1999).
/ .
/ The store is held to what the issue asks of it: a new configuration is a new
/ snapshot, an id reused with different content is refused, nothing updates or
/ deletes a row, the digest is checked on every load, a result cannot name a
/ snapshot nobody persisted, and all of it survives a restart. The digest is held to a
/ reference value worked once from the rendering rules, so a change to how content is
/ rendered - which would orphan every stored snapshot - fails here by name.

.qt.qetl.snapshot.dir:"build/test-status-snapshots"

.qt.qetl.snapshot.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;.qt.qetl.snapshot.dir];
    system"mkdir -p ",.qt.qetl.snapshot.dir;
    }

.qt.qetl.snapshot.setUp_fresh:{[] .qt.support.reset_snapshots[];}

/ What a test may change, put back after each: the fold threshold and the reader a
/ test counts calls through (#3374).
.qt.qetl.snapshot.real_get_exact:.qetl.job.bounded.state.durable_get_exact
.qt.qetl.snapshot.tearDown_restore:{[]
    `.qetl.snapshot.tail_max set 256;
    `.qetl.job.bounded.state.durable_get_exact set .qt.qetl.snapshot.real_get_exact;}

/ Edit the stored rows behind the interface's back, in whichever of the store's files
/ (the base and its tail, #3374) holds them.
.qt.qetl.snapshot.edit:{[f]
    {[f;p] if[not ()~key hsym `$p; .qetl.job.bounded.state.durable_set[p;f .qetl.job.bounded.state.durable_get p]]}[f] each
        .qetl.snapshot.path[],/:("";".tail");}

/ A content with a list, a timespan list, a dictionary and a float.
.qt.qetl.snapshot.content:{[] `b`a`rates!(2;0D00:00:10 0D00:00:01;`JPY`USDT!(`a`USDJPY;1f))}

/ --- the digest and the id ---------------------------------------------------------

.qt.qetl.snapshot.test_the_digest_of_a_content_is_a_reference_value:{[t]
    c:.qt.qetl.snapshot.content[];
    / worked by hand: signed type tags, counted strings, symbols and vectors, keys in order
    text:"99:{-11:1:a=16:2:0D00:00:10.000000000,0D00:00:01.000000000;-11:1:b=-7:2;",
        "-11:5:rates=99:{-11:3:JPY=11:2:1:a,6:USDJPY;-11:4:USDT=-9:1}}";
    .qunit.assertEquals[.qetl.snapshot.render c;text;"the rendering rules"];
    .qunit.assertEquals[.qetl.snapshot.digest[`markout;c];`c64c37033bca3595990d45702ba19c38;"the md5 of the kind and the rendered content"];
    .qunit.assertEquals[.qetl.snapshot.id_of[`markout;c];`markout_c64c37033bca3595;"the id is the kind and the first 16 digits"]};

.qt.qetl.snapshot.test_configurations_that_differ_only_in_punctuation_do_not_share_a_digest:{[t]
    pairs:((`fee`venue!("1";"lmax");enlist[`fee]!enlist "1;venue=10:lmax");
        (enlist[`datasets]!enlist `fx_markout`fx_quotes;enlist[`datasets]!enlist enlist `$"fx_markout,fx_quotes");
        (enlist[`venues]!enlist `symbol$();enlist[`venues]!enlist enlist `);
        (enlist[`n]!enlist 1;enlist[`n]!enlist enlist 1);
        (enlist[`px]!enlist `float$();enlist[`px]!enlist enlist 0n));
    same:{[p] .qetl.snapshot.digest[`k;p 0]~.qetl.snapshot.digest[`k;p 1]} each pairs;
    .qunit.assertEquals[same;00000b;"a string, a symbol list, an empty list, an atom and a null each tell their configuration apart (#2421)"];
    c:pairs[1;0];
    d:pairs[1;1];
    i1:.qetl.snapshot.record[`cost;c;"first config"];
    i2:.qetl.snapshot.record[`cost;d;"second, different config"];
    .qunit.assertTrue[not i1~i2;"the second configuration is a new snapshot"];
    .qunit.assertEquals[.qetl.snapshot.content_of i2;d;"and its content is its own"]};

.qt.qetl.snapshot.test_a_row_recorded_under_the_first_rendering_still_verifies:{[t]
    c:.qt.qetl.snapshot.content[];
    / the digest the first rendering gave this content, recorded before #2421
    row:([] snapshot_id:enlist `markout_2e4f42b4125b85e9; kind:enlist `markout; digest:enlist `2e4f42b4125b85e9177f088201ddb006;
        content:enlist -8!c; created_at:enlist .z.p; actor:enlist `alice; reason:enlist "before #2421");
    .qetl.job.bounded.state.durable_set[.qetl.snapshot.path[];row];
    ![`.;();0b;enlist `etl_config_snapshots];
    .qunit.assertEquals[.qetl.snapshot.reload[];`etl_config_snapshots;"the store loads"];
    .qunit.assertEquals[.qetl.snapshot.content_of`markout_2e4f42b4125b85e9;c;"and the old snapshot resolves"]};

.qt.qetl.snapshot.test_key_order_and_console_precision_do_not_change_the_digest:{[t]
    c:.qt.qetl.snapshot.content[];
    reordered:`rates`a`b!(c`rates;c`a;c`b);
    .qunit.assertEquals[.qetl.snapshot.digest[`markout;reordered];.qetl.snapshot.digest[`markout;c];"the order a producer built the dictionary in"];
    p:first system"P";
    system"P 3";
    d:.qetl.snapshot.digest[`markout;c];
    system"P ",string p;
    .qunit.assertEquals[d;.qetl.snapshot.digest[`markout;c];"the console's float precision"]};

.qt.qetl.snapshot.test_any_changed_value_changes_the_digest_and_so_the_id:{[t]
    c:.qt.qetl.snapshot.content[];
    base:.qetl.snapshot.id_of[`markout;c];
    ids:(.qetl.snapshot.id_of[`markout;@[c;`b;:;3]];
         .qetl.snapshot.id_of[`markout;@[c;`a;:;0D00:00:10 0D00:00:02]];
         .qetl.snapshot.id_of[`markout;@[c;`rates;:;`JPY`USDT!(`a`USDJPY;1.0000001)]];
         .qetl.snapshot.id_of[`other;c]);
    .qunit.assertEquals[count distinct base,ids;5;"an integer, a horizon, a rate in its seventh digit and the kind each make another configuration"]};

.qt.qetl.snapshot.test_a_value_it_cannot_render_is_refused:{[t]
    .qunit.assertThrows[.qetl.snapshot.digest[`markout;];enlist[`f]!enlist {x};"*a snapshot holds atoms, lists, dictionaries and tables, not a value of type 100*";"a function is not configuration"];
    .qunit.assertThrows[.qetl.snapshot.digest[`markout;];1 2 3;"*content must be a dictionary of symbol to value*";"content is a dictionary"]};

/ --- write-once --------------------------------------------------------------------

.qt.qetl.snapshot.test_a_new_configuration_is_a_new_snapshot_and_the_same_one_is_not_recorded_twice:{[t]
    c:.qt.qetl.snapshot.content[];
    a:.qetl.snapshot.record_as[`markout_a;`markout;c;`alice;"first"];
    again:.qetl.snapshot.record_as[`markout_a;`markout;c;`bob;"second"];
    other:.qetl.snapshot.record[`markout;@[c;`b;:;3];"changed horizons"];
    .qunit.assertEquals[again;a;"recording the same configuration under the same id returns it"];
    s:.qetl.snapshot.list[`];
    .qunit.assertEquals[count s;2;"and adds nothing"];
    first_:first select from s where snapshot_id=`markout_a;
    .qunit.assertEquals[(first_`actor;first_`reason);(`alice;"first");"the first actor and reason stand"];
    .qunit.assertTrue[other<>a;"a changed configuration is another snapshot"];
    .qunit.assertEquals[.qetl.snapshot.content_of[a];c;"and the content comes back as it went in"]};

.qt.qetl.snapshot.test_reusing_an_id_with_different_content_is_refused_and_changes_nothing:{[t]
    c:.qt.qetl.snapshot.content[];
    .qetl.snapshot.record_as[`markout_a;`markout;c;`alice;"first"];
    before:.qetl.snapshot.audit[];
    .qunit.assertThrows[.qetl.snapshot.record_as[`markout_a;`markout;;`bob;"overwrite"];@[c;`b;:;99];
        "snapshot: markout_a already exists with a different configuration (digest *) - a snapshot is write-once; a changed configuration is a new snapshot";"the id is taken"];
    .qunit.assertEquals[.qetl.snapshot.audit[];before;"the store is byte for byte what it was"];
    .qunit.assertEquals[.qetl.snapshot.content_of[`markout_a];c;"and so is the content"]};

.qt.qetl.snapshot.test_a_snapshot_needs_a_reason_an_actor_and_an_id:{[t]
    c:.qt.qetl.snapshot.content[];
    .qunit.assertThrows[.qetl.snapshot.record_as[`markout_a;`markout;c;`alice;];"";"snapshot: a reason is required - say why this configuration was recorded";"no reason"];
    .qunit.assertThrows[.qetl.snapshot.record_as[`markout_a;`markout;c;`;];"why";"snapshot: actor must be a non-null symbol";"no actor"];
    .qunit.assertThrows[.qetl.snapshot.record_as[`;`markout;c;`alice;];"why";"snapshot: id must be a non-null symbol";"no id"];
    .qunit.assertEquals[count .qetl.snapshot.list[`];0;"nothing was recorded"]};

.qt.qetl.snapshot.test_nothing_in_the_interface_updates_or_deletes_a_snapshot:{[t]
    names:string key `.qetl.snapshot;
    risky:names where any each names like/: ("*delete*";"*update*";"*remove*";"*drop*";"*overwrite*";"*clear*";"*amend*";"*replace*");
    .qunit.assertEquals[risky;();"no function whose name says it changes or removes a snapshot"];
    lines:read0 `:src/etl/core/config_snapshot.q;
    code:" " sv lines where not (first each lines)="/";
    .qunit.assertEquals[0<count ss[code;"delete"];0b;"and the file never deletes from the store"];
    .qunit.assertEquals[0<count ss[code;"upsert"];0b;"or upserts into it: a row is only ever inserted"];
    / the stored table is assigned only by reload (what is on disk) and attach (an empty one to load into)
    .qunit.assertEquals[count ss[code;"`etl_config_snapshots set"];2;"and replaced only by those two"]};

/ --- restart and the digest on load ---------------------------------------------------

.qt.qetl.snapshot.test_snapshots_survive_a_restart:{[t]
    c:.qt.qetl.snapshot.content[];
    a:.qetl.snapshot.record[`markout;c;"before the restart"];
    / a restart: the process loses everything it held in memory
    ![`.;();0b;enlist `etl_config_snapshots];
    `.qetl.snapshot.verified set `symbol$();
    .qunit.assertEquals[.qetl.snapshot.attach[];`etl_config_snapshots;"attach loads the store"];
    .qunit.assertEquals[(.qetl.snapshot.store[])`snapshot_id;enlist a;"the snapshot is back"];
    .qunit.assertEquals[.qetl.snapshot.content_of[a];c;"with its content"];
    .qunit.assertEquals[.qetl.snapshot.require_pinned[enlist a];enlist a;"and a result naming it is publishable"]};

.qt.qetl.snapshot.test_a_changed_digest_is_refused_on_load_and_by_every_reader:{[t]
    c:.qt.qetl.snapshot.content[];
    a:.qetl.snapshot.record_as[`markout_a;`markout;c;`alice;"first"];
    b:.qetl.snapshot.record[`markout;@[c;`b;:;3];"second"];
    p:.qetl.snapshot.path[];
    s:.qetl.job.bounded.state.durable_get p;
    / someone edits the file: the first snapshot's digest no longer matches its content
    .qetl.job.bounded.state.durable_set[p;update digest:`deadbeefdeadbeefdeadbeefdeadbeef from s where snapshot_id=a];
    ![`.;();0b;enlist `etl_config_snapshots];
    `.qetl.snapshot.verified set `symbol$();
    .qunit.assertThrows[.qetl.snapshot.reload;::;"snapshot: the digest of markout_a does not match its content - the store was changed outside the interface";"load"];
    .qunit.assertThrows[.qetl.snapshot.require;a;"snapshot: the digest of markout_a does not match its content - the store was changed outside the interface";"a single read"];
    .qunit.assertThrows[.qetl.snapshot.require_pinned;enlist a;"snapshot: the digest of markout_a does not match its content - the store was changed outside the interface";"the publish guard"];
    .qunit.assertThrows[.qetl.snapshot.record[`markout;@[c;`b;:;4];];"third";"snapshot: the digest of markout_a does not match its content - the store was changed outside the interface";"and a writer will not append to a store it cannot verify"];
    audit:.qetl.snapshot.audit[];
    .qunit.assertEquals[exec snapshot_id!digest_ok from audit;(a,b)!01b;"the audit shows the damaged one without throwing"]};

/ #3341 (GROWTH3-1): every load rendered every row three times and took an md5 of each, so a store that only grows cost
/ more on each record and on each live read. A row identical to one this process verified is not rendered again, and a
/ row whose bytes were edited after it was verified is rendered, and refused, all the same.
.qt.qetl.snapshot.rendered:0
.qt.qetl.snapshot.test_a_row_verified_once_is_not_rendered_again_and_an_edit_after_is_still_refused:{[t]
    c:.qt.qetl.snapshot.content[];
    a:.qetl.snapshot.record_as[`markout_a;`markout;c;`alice;"first"];
    b:.qetl.snapshot.record[`markout;@[c;`b;:;3];"second"];
    real:.qetl.snapshot.digest_rendered;
    `.qt.qetl.snapshot.rendered set 0;
    .qetl.snapshot.digest_rendered:{[real;t] .qt.qetl.snapshot.rendered+:count t; real t}[real];
    first_ok:exec digest_ok from .qetl.snapshot.audit[];
    again:.qt.qetl.snapshot.rendered;
    p:.qetl.snapshot.path[];
    s:.qetl.job.bounded.state.durable_get p;
    .qetl.job.bounded.state.durable_set[p;update content:enlist -8!@[c;`b;:;9] from s where snapshot_id=a];
    after:exec snapshot_id!digest_ok from .qetl.snapshot.audit[];
    edited:.qt.qetl.snapshot.rendered-again;
    .qetl.snapshot.digest_rendered:real;
    .qunit.assertEquals[(first_ok;again);(11b;0);"both verified when recorded: neither is rendered again"];
    .qunit.assertEquals[(after;edited);((a,b)!01b;1);"the edited row is rendered again and fails; the other is not"]};

.qt.qetl.snapshot.test_a_store_of_another_shape_is_refused:{[t]
    .qetl.snapshot.record_as[`markout_a;`markout;.qt.qetl.snapshot.content[];`alice;"first"];
    p:.qetl.snapshot.path[];
    .qetl.job.bounded.state.durable_set[p;update extra:1 from .qetl.job.bounded.state.durable_get p];
    ![`.;();0b;enlist `etl_config_snapshots];
    .qunit.assertThrows[.qetl.snapshot.audit;::;"snapshot: etl_config_snapshots has unexpected extra";"a column this version does not know"]};

/ --- there is no latest-snapshot fallback ---------------------------------------------

.qt.qetl.snapshot.test_an_unknown_id_is_an_error_never_a_default:{[t]
    .qetl.snapshot.record[`markout;.qt.qetl.snapshot.content[];"the only one"];
    .qunit.assertThrows[.qetl.snapshot.require;`markout_nope;"snapshot: markout_nope is not recorded - a result must name the configuration that produced it; there is no default to fall back to";"unknown id, though another snapshot exists"];
    .qunit.assertThrows[.qetl.snapshot.require_many;`markout_nope`markout_other;"snapshot: markout_nope, markout_other is not recorded*";"every missing id is named"];
    .qunit.assertThrows[.qetl.snapshot.require_many;enlist `;"snapshot: a result row names no configuration (null config_id)";"a null id"]};

.qt.qetl.snapshot.test_the_publish_guard_refuses_an_unrecorded_or_null_id:{[t]
    a:.qetl.snapshot.record[`markout;.qt.qetl.snapshot.content[];"guard"];
    .qunit.assertEquals[.qetl.snapshot.require_pinned[a,a];enlist a;"a recorded id passes, once"];
    .qunit.assertThrows[.qetl.snapshot.require_pinned;a,`markout_unrecorded;"snapshot: markout_unrecorded is not recorded*";"an id nobody recorded"];
    .qunit.assertThrows[.qetl.snapshot.require_pinned;a,`;"snapshot: a result row names no configuration (null config_id)";"a null id"]};

/ --- reading ------------------------------------------------------------------------

.qt.qetl.snapshot.test_list_filters_by_kind_and_names_the_datasets_a_content_declares:{[t]
    c:.qt.qetl.snapshot.content[];
    .qetl.snapshot.record[`markout;c,enlist[`datasets]!enlist `fx_markout`fx_markout_wide;"with datasets"];
    .qetl.snapshot.record[`other;c;"no datasets"];
    snaps:.qetl.snapshot.list[`markout];
    .qunit.assertEquals[(count snaps;first snaps`datasets;first snaps`digest_ok);(1;`fx_markout`fx_markout_wide;1b);"the markout snapshot, its datasets, digest ok"];
    .qunit.assertEquals[count .qetl.snapshot.list[`];2;"all kinds"];
    .qunit.assertEquals[(exec first datasets from .qetl.snapshot.list[`] where kind=`other);`symbol$();"a content that names none lists none"]};

.qt.qetl.snapshot.test_show_gives_every_recorded_field_and_parameter:{[t]
    c:.qt.qetl.snapshot.content[];
    a:.qetl.snapshot.record_as[`markout_a;`markout;c;`alice;"why not"];
    s:.qetl.snapshot.show a;
    .qunit.assertEquals[s`field;`snapshot_id`kind`digest`created_at`actor`reason`b`a`rates;"the record's fields, then the content's keys in order"];
    f:exec field!text from s;
    .qunit.assertEquals[(f`snapshot_id;f`actor;f`reason;f`b);("markout_a";"alice";"why not";enlist "2");"as text"]};

/ #3196: an unreadable store fell back to its .bak, which lacks the latest
/ snapshot - and the next record wrote that loss over the file for good. The
/ store is read from its newest generation only, and refused when unreadable.
.qt.qetl.snapshot.test_an_unreadable_store_is_refused_not_read_from_its_bak:{[t]
    c:.qt.qetl.snapshot.content[];
    / every record folds into the base, so the base has a .bak to fall back to
    `.qetl.snapshot.tail_max set 1;
    .qetl.snapshot.record[`markout;c;"first"];
    .qetl.snapshot.record[`markout;@[c;`b;:;3];"second"];
    p:.qetl.snapshot.path[];
    (hsym `$p) 1: 0x00010203;
    `.qetl.snapshot.verified set `symbol$();
    .qunit.assertThrows[.qetl.snapshot.record[`markout;@[c;`b;:;4];];"third";"etl_config_snapshots: unreadable - restore it; its .bak is not used*";"a writer does not build on the previous generation"];
    .qunit.assertThrows[.qetl.snapshot.reload;::;"etl_config_snapshots: unreadable - restore it; its .bak is not used*";"nor does a reader"];
    .qunit.assertEquals[exec snapshot_id from get hsym `$p,".bak";(`$()),.qetl.snapshot.id_of[`markout;c];"the .bak is left as it was, for the operator"]};

/ #3262: one row whose content no longer decodes crashed the whole listing with 'badmsg.
.qt.qetl.snapshot.test_list_shows_a_damaged_row_instead_of_crashing:{[t]
    c:.qt.qetl.snapshot.content[];
    a:.qetl.snapshot.record[`markout;c,enlist[`datasets]!enlist `fx_markout;"fine"];
    b:.qetl.snapshot.record[`markout;@[c;`b;:;3];"to be damaged"];
    .qt.qetl.snapshot.edit {[b;s] update content:{[x] 0x0102} each content from s where snapshot_id=b}[b];
    lst:.qetl.snapshot.list[`];
    .qunit.assertEquals[(lst`snapshot_id;lst`digest_ok);(a,b;10b);"both listed, the damaged one not ok"];
    .qunit.assertEquals[(first first lst`datasets;count each lst`datasets);(`fx_markout;1 0);"and the damaged one names no datasets"]};

/ #3262: a real was rendered at the console precision, so its digest depended on \P.
.qt.qetl.snapshot.test_a_real_digest_does_not_depend_on_the_console_precision:{[t]
    c:`a`b!(0.1e;1.1 2.2e);
    p:system "P";
    system "P 7"; d7:.qetl.snapshot.digest[`k;c];
    system "P 15"; d15:.qetl.snapshot.digest[`k;c];
    system "P ",string p;
    .qunit.assertEquals[d7;d15;"one digest whatever \\P is"];
    .qunit.assertEquals[.qetl.snapshot.render 0.1e;"-8:0.10000000149011612";"every digit of the real"]};

/ #3319: `string` spells an infinity differently on each interpreter (KDB-X "0W", PeachQ
/ "9223372036854775807" or "2292.04.10D23:47:16.854775807"), so a configuration holding
/ one had a different id on each, and a store written on one was refused by the other.
.qt.qetl.snapshot.test_infinities_and_nulls_render_alike_on_every_interpreter:{[t]
    v:(0Wn;neg 0Wp;0W;0Ni;0Wz;neg 0Wz;0Wh;0Wd;0Wt;(0Wp;0Np;2026.01.02D00:00:00);-0W 1 2i);
    want:"0:(-16:0W;-12:-0W;-7:0W;-6:;-15:0w;-15:-0w;-5:0W;-14:0W;-19:0W;12:3:0W,,2026.01.02D00:00:00.000000000;6:3:-0W,1,2)";
    .qunit.assertEquals[.qetl.snapshot.render v;want;"an infinity is 0W or -0W, a null is empty, whatever the interpreter"];
    / the id KDB-X has always given it, and PeachQ now gives too
    .qunit.assertEquals[.qetl.snapshot.id_of[`markout;`report_ccy`max_age!(`USD;0Wn)];`markout_aa3f2933d7cae147;"a markout with max_age 0Wn"]};

/ `string 0Ng` is the zero GUID on KDB-X and empty on PeachQ: one text, so one digest, on both.
.qt.qetl.snapshot.test_a_null_guid_renders_alike_on_every_interpreter:{[t]
    .qunit.assertEquals[.qetl.snapshot.render 0Ng;"-2:00000000-0000-0000-0000-000000000000";"an atom"];
    .qunit.assertEquals[.qetl.snapshot.render 2#0Ng;"2:2:00000000-0000-0000-0000-000000000000,00000000-0000-0000-0000-000000000000";"a vector"]};

/ #3319: -0f compares equal to 0f, but rendered "-0" on KDB-X and "0" on PeachQ.
.qt.qetl.snapshot.test_negative_zero_has_the_id_of_zero:{[t]
    id:.qetl.snapshot.id_of[`x;];
    .qunit.assertEquals[id enlist[`a]!enlist neg 0f;id enlist[`a]!enlist 0f;"a float -0 is 0"];
    .qunit.assertEquals[id enlist[`a]!enlist neg 0e;id enlist[`a]!enlist 0e;"a real -0 is 0"];
    .qunit.assertEquals[id enlist[`a]!enlist 1.5,neg 0f;id enlist[`a]!enlist 1.5 0f;"and in a vector"];
    .qunit.assertEquals[.qetl.snapshot.render enlist[`a]!enlist neg 0f;"99:{-11:1:a=-9:0}";"rendered 0"]};

/ #3319: render sorted the caller's key vector in place, so a digested dictionary gained
/ `s# keys - a step dictionary on PeachQ, which answered an absent key with its
/ neighbour's value and refused an amend with 'step.
.qt.qetl.snapshot.test_digesting_leaves_the_dictionary_as_it_was:{[t]
    ds:(enlist[`a]!enlist 1;`a`c!1 2;`c`a!1 2;(`symbol$())!`long$());
    .qetl.snapshot.id_of[`k;] each ds;
    .qunit.assertEquals[attr each key each ds;4#`;"no key vector gains an attribute"];
    .qunit.assertEquals[ds[;`b];4#0N;"an absent key is null"];
    .qunit.assertEquals[{x[`b]:9; x`b} each ds;4#9;"and a key can be added"]};

/ #3319: a row recorded before then was serialised after render had sorted its keys in
/ place; read back, it must not be a step dictionary either.
.qt.qetl.snapshot.test_decoded_content_carries_no_attributes:{[t]
    c:.qetl.snapshot.decode -8!`ab`x!((`s#`a`b)!1 2;`s#1 2 3);
    .qunit.assertEquals[(attr key c;attr key c`ab;attr c`x);3#`;"no attribute at any depth"];
    .qunit.assertEquals[c[`ab]`aa;0N;"an absent key is null"];
    id:.qetl.snapshot.record[`markout;`alpha`beta!0.5 2f;"two keys"];
    r:.qetl.snapshot.content_of id;
    .qunit.assertEquals[(attr key r;r`gamma);(`;0n);"the content of a recorded snapshot answers an absent key with null"]};

/ #3319 changed how -0 and infinities render; a row recorded before it still verifies
/ on the interpreter that wrote it.
.qt.qetl.snapshot.test_a_row_recorded_before_the_interpreter_independent_rendering_still_verifies:{[t]
    c:`a`b!(neg 0f;0Wn);
    old:`$raze string md5 "markout|",.qetl.snapshot.render_by[.qetl.snapshot.styles[]`v3;c];
    id:`$"markout_",.qetl.snapshot.id_digits#string old;
    row:([] snapshot_id:enlist id; kind:enlist `markout; digest:enlist old;
        content:enlist -8!c; created_at:enlist .z.p; actor:enlist `alice; reason:enlist "before #3319");
    .qetl.job.bounded.state.durable_set[.qetl.snapshot.path[];row];
    ![`.;();0b;enlist `etl_config_snapshots];
    .qunit.assertEquals[.qetl.snapshot.reload[];`etl_config_snapshots;"the store loads"];
    .qunit.assertEquals[.qetl.snapshot.content_of id;c;"and the old snapshot resolves"]};

/ --- the base and its tail (#3374) ------------------------------------------------------

/ #3374 (GROWTH3-1): every record rewrote the whole store, so a store that only grows cost
/ more to add to each time. A record appends to the tail; the base is written only by a fold.
.qt.qetl.snapshot.test_a_record_appends_to_the_tail_and_leaves_the_base_alone:{[t]
    c:.qt.qetl.snapshot.content[];
    a:.qetl.snapshot.record[`markout;c;"first: the base"];
    p:hsym `$.qetl.snapshot.path[];
    before:read1 p;
    b:.qetl.snapshot.record[`markout;@[c;`b;:;3];"second"];
    d:.qetl.snapshot.record[`markout;@[c;`b;:;4];"third"];
    .qunit.assertEquals[read1 p;before;"the base is not rewritten"];
    .qunit.assertEquals[(get p)`snapshot_id;enlist a;"and holds the first"];
    .qunit.assertEquals[(get hsym `$.qetl.snapshot.tail_path[])`snapshot_id;b,d;"the tail holds the rest, in order"];
    .qunit.assertEquals[exec snapshot_id from .qetl.snapshot.list[`];a,b,d;"every snapshot is listed"]};

.qt.qetl.snapshot.test_the_tail_is_folded_into_the_base_at_tail_max:{[t]
    `.qetl.snapshot.tail_max set 3;
    c:.qt.qetl.snapshot.content[];
    ids:{[c;n] .qetl.snapshot.record[`markout;@[c;`b;:;n];"n"]}[c] each 1 2 3;
    tail:(get hsym `$.qetl.snapshot.tail_path[])`snapshot_id;
    d:.qetl.snapshot.record[`markout;@[c;`b;:;4];"the fold"];
    base:(get hsym `$.qetl.snapshot.path[])`snapshot_id;
    .qunit.assertEquals[tail;1_ids;"the tail held all but the first"];
    .qunit.assertEquals[base;ids,d;"the record that would fill the tail folds it into the base"];
    .qunit.assertEquals[count get hsym `$.qetl.snapshot.tail_path[];0;"and empties the tail"];
    `.qetl.snapshot.verified set `symbol$();
    ![`.;();0b;enlist `etl_config_snapshots];
    .qunit.assertEquals[.qetl.snapshot.require_pinned ids,d;ids,d;"each is still found"]};

/ A fold writes the base, then empties the tail: a crash between leaves rows in both.
.qt.qetl.snapshot.test_a_fold_stopped_before_it_emptied_the_tail_reads_each_row_once:{[t]
    c:.qt.qetl.snapshot.content[];
    a:.qetl.snapshot.record[`markout;c;"first"];
    b:.qetl.snapshot.record[`markout;@[c;`b;:;3];"second"];
    / the fold's first write, without its second
    .qetl.job.bounded.state.durable_set[.qetl.snapshot.path[];.qetl.snapshot.store[]];
    .qunit.assertEquals[.qetl.snapshot.reload[];`etl_config_snapshots;"the store loads"];
    .qunit.assertEquals[(.qetl.snapshot.store[])`snapshot_id;a,b;"each row once"];
    d:.qetl.snapshot.record[`markout;@[c;`b;:;4];"third"];
    .qunit.assertEquals[exec snapshot_id from .qetl.snapshot.list[`];a,b,d;"and the store takes the next record"]};

.qt.qetl.snapshot.test_an_edited_tail_row_is_refused_by_id:{[t]
    c:.qt.qetl.snapshot.content[];
    .qetl.snapshot.record[`markout;c;"first"];
    .qetl.snapshot.record_as[`markout_b;`markout;@[c;`b;:;3];`alice;"second"];
    .qt.qetl.snapshot.edit {[s] update digest:`deadbeefdeadbeefdeadbeefdeadbeef from s where snapshot_id=`markout_b};
    .qunit.assertThrows[.qetl.snapshot.reload;::;"snapshot: the digest of markout_b does not match its content - the store was changed outside the interface";"load"];
    .qunit.assertThrows[.qetl.snapshot.record[`markout;@[c;`b;:;4];];"third";"snapshot: the digest of markout_b does not match*";"a writer will not append to it"]};

/ An id held in the base and in the tail with different rows is only an edit.
.qt.qetl.snapshot.test_an_id_in_the_base_and_the_tail_with_different_rows_is_refused:{[t]
    c:.qt.qetl.snapshot.content[];
    a:.qetl.snapshot.record_as[`markout_a;`markout;c;`alice;"first"];
    .qetl.snapshot.record[`markout;@[c;`b;:;3];"second"];
    tp:.qetl.snapshot.tail_path[];
    .qetl.job.bounded.state.durable_set[tp;(.qetl.job.bounded.state.durable_get tp),update reason:enlist "again" from select from .qetl.snapshot.store[] where snapshot_id=a];
    .qunit.assertThrows[.qetl.snapshot.reload;::;"snapshot: the digest of markout_a does not match its content*";"refused by id"];
    .qunit.assertEquals[exec snapshot_id from .qetl.snapshot.audit[] where not digest_ok;enlist a;"its second place is not ok"]};

/ A read is incremental: an unchanged base is neither deserialised nor verified again,
/ and a changed one - whatever its size - is.
.qt.qetl.snapshot.reads:()
.qt.qetl.snapshot.test_an_unchanged_base_is_not_read_again:{[t]
    c:.qt.qetl.snapshot.content[];
    a:.qetl.snapshot.record_as[`markout_a;`markout;c;`alice;"first"];
    .qetl.snapshot.record[`markout;@[c;`b;:;3];"second"];
    .qetl.snapshot.audit[];
    `.qt.qetl.snapshot.reads set ();
    .qetl.job.bounded.state.durable_get_exact:{[real;who;path] .qt.qetl.snapshot.reads,:enlist path; real[who;path]}[.qt.qetl.snapshot.real_get_exact];
    .qetl.snapshot.record[`markout;@[c;`b;:;4];"third"];
    .qetl.snapshot.require `markout_a;
    quiet:.qt.qetl.snapshot.reads;
    `.qt.qetl.snapshot.reads set ();
    / an edit of the same size: one 32-digit digest for another
    .qt.qetl.snapshot.edit {[s] update digest:`deadbeefdeadbeefdeadbeefdeadbeef from s where snapshot_id=`markout_a};
    ok:exec snapshot_id!digest_ok from .qetl.snapshot.audit[];
    edited:.qt.qetl.snapshot.reads;
    `.qetl.job.bounded.state.durable_get_exact set .qt.qetl.snapshot.real_get_exact;
    .qunit.assertEquals[distinct quiet;enlist .qetl.snapshot.tail_path[];"only the tail is read while the base is unchanged"];
    .qunit.assertTrue[.qetl.snapshot.path[] in edited;"an edited base is read again"];
    .qunit.assertEquals[ok a;0b;"and its edit refused"]};
