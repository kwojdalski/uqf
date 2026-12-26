/ test_verify_compare.q - do the producers return the same rows? (.qetl.verify,
/ src/etl/core/verify_compare.q, #1851). (.qt.qetl.verify.compare).
/ .
/ The rule under test: rows are paired by business key and compared by value and
/ multiplicity, and equal counts never pass on their own.

.qt.qetl.verify.compare.d:{[n] 2026.09.10D00:00:00.000000000+(n*1D)}

.qt.qetl.verify.compare.rogue:`vcmp_rogue

.qt.qetl.verify.compare.forget:{[]
    `.qetl.job.stream.jobs set (enlist .qt.qetl.verify.compare.rogue) _ .qetl.job.stream.jobs;
    `.qetl.job.stream.procnames set (enlist `vcmp_rogue1) _ .qetl.job.stream.procnames;
    .qetl.job.continuous.clear_cursor each `demo_deals_feed`vcmp_rogue;
    `.qetl.plant.equivalence_of set (enlist `demo_deals)!enlist `events;}

.qt.qetl.verify.compare.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";}

.qt.qetl.verify.compare.setUp_fresh:{[] .qt.qetl.verify.compare.forget[];}
.qt.qetl.verify.compare.tearDown_forget:{[] .qt.qetl.verify.compare.forget[];}

/ A third producer of demo_deals whose rows are the fixture's, changed by `shape`.
.qt.qetl.verify.compare.declare_rogue:{[shape]
    .qetl.job.stream.define[.qt.qetl.verify.compare.rogue;`procname`subscribe_to`outputs`period`poll!(
        `vcmp_rogue1;`symbol$();enlist `demo_deals;0D00:00:01;
        `fetch`normalize`next_cursor`source!(
            {[shape;c] shape select from .qpipe.source.demo_deals.fixture[] where deal_time>c}[shape];
            {[p] (cols .qetl.plant.published `demo_deals)#p};{[p] last p`deal_time};`demo_deals))]}

.qt.qetl.verify.compare.against_rogue:{[shape]
    .qt.qetl.verify.compare.declare_rogue shape;
    c:.qetl.verify.capture[`demo_deals;.qt.qetl.verify.compare.d 1;.qt.qetl.verify.compare.d 4];
    .qetl.verify.cross_mode[`demo_deals;c]}

/ --- compare_rows ----------------------------------------------------------

.qt.qetl.verify.compare.test_noise_in_one_float_does_not_reorder_rows_that_differ_in_another:{[t]
    a:([] k:`a`a; f:(1.0;1.0+2e-12); g:9 1f);
    b:([] k:`a`a; f:(1.0+3e-12;1.0); g:9 1f);
    .qunit.assertEquals[count .qetl.verify.compare_rows[a;b;enlist `k;`symbol$();`events];0;"f is equal within tolerance on every row, so g decides the order"];
    .qunit.assertEquals[(.qetl.verify.compare_rows[a;update f:f+1e-3 from b;enlist `k;`symbol$();`events])`kind;`changed`changed;"a difference past tolerance is still one"]};

.qt.qetl.verify.compare.test_a_tie_on_a_float_survives_noise_at_any_grid_boundary:{[t]
    a:([] k:1 1j; px:2#1.0000000005; qty:1 2f);
    b:([] k:1 1j; px:1.0000000005+2e-16 -2e-16; qty:1 2f);
    .qunit.assertEquals[count .qetl.verify.compare_rows[a;b;enlist `k;`symbol$();`events];0;"two rows tied on a float pair by their other columns whichever side of a bucket edge the noise puts them"]};

.qt.qetl.verify.compare.test_an_empty_side_is_a_difference_not_a_length_error:{[t]
    r:.qetl.verify.compare_rows[([] k:`long$(); px:`float$());([] k:1 2j; px:1 2f);enlist `k;`symbol$();`events];
    .qunit.assertEquals[r`kind;`extra`extra;"every row of the other side is extra"]};

.qt.qetl.verify.compare.test_a_chain_of_values_within_tolerance_does_not_pair_wrongly:{[t]
    k:enlist `k;
    a:([] k:3#1j; px:0 1.8e-9 0.9e-9);
    b:([] k:3#1j; px:0.9e-9 0 1.8e-9);
    .qunit.assertEquals[count .qetl.verify.compare_rows[a;b;k;`symbol$();`events];0;"values 0.9e-9 apart, shuffled, are equal as sets"];
    system "S 7";
    v:0.6e-9*til 200;
    a:([] k:200#1j; px:v);
    b:([] k:200#1j; px:neg[200]?v);
    .qunit.assertEquals[count .qetl.verify.compare_rows[a;b;k;`symbol$();`events];0;"a long chain, shuffled"];
    c:([] k:2#1j; px:2 5f);
    d:([] k:2#1j; px:2.1 5f);
    .qunit.assertEquals[count .qetl.verify.compare_rows[c;d;k;`symbol$();`events];1;"a real difference is still one"]};

.qt.qetl.verify.compare.test_a_changed_real_is_told_apart_in_the_detail:{[t]
    d:(.qetl.verify.compare_rows[([] k:1 2j; v:1 2e);([] k:1 2j; v:1.0000001 2e);enlist `k;`symbol$();`events])`detail;
    .qunit.assertEquals[d;enlist "v: 1e -> 1.0000001e";"both sides spelt in full"]};

{[t]
    a:([] k:`a`a; f:(1.0;1.0+2e-12); b:9 1j);
    b:([] k:`a`a; f:(1.0+3e-12;1.0); b:9 1j);
    .qunit.assertEquals[count .qetl.verify.compare_rows[a;b;enlist `k;`symbol$();`events];0;"floats within tolerance sort after b, so each row pairs with its own"]};

.qt.qetl.verify.compare.a:([] k:1 2 3 3j; v:1 2 3 3j; w:1.5 2 3 3f)

.qt.qetl.verify.compare.test_identical_rows_in_another_order_are_equal_as_events:{[t]
    b:reverse .qt.qetl.verify.compare.a;
    .qunit.assertEquals[count .qetl.verify.compare_rows[.qt.qetl.verify.compare.a;b;enlist `k;`symbol$();`events];0;"order is not a value"]};

.qt.qetl.verify.compare.test_missing_extra_changed_and_duplicated_are_each_detected:{[t]
    b:([] k:1 2 4 3 3 3j; v:1 9 4 3 3 3j; w:1.5 2 4 3 3 3f);
    r:.qetl.verify.compare_rows[.qt.qetl.verify.compare.a;b;enlist `k;`symbol$();`events];
    .qunit.assertEquals[(r`rowkey;r`kind;r`detail);
        (("k=4";"k=3";"k=2");`extra`duplicated`changed;("in the second producer only";"first producer 2 time(s), second 3";"v: 2 -> 9"));
        "each named by key, with what differs"];
    m:.qetl.verify.compare_rows[b;.qt.qetl.verify.compare.a;enlist `k;`symbol$();`events];
    .qunit.assertTrue[`missing in m`kind;"and a row only the reference holds is missing"]};

.qt.qetl.verify.compare.test_equal_counts_with_different_keys_do_not_pass:{[t]
    b:([] k:1 2 7 7j; v:1 2 3 3j; w:1.5 2 3 3f);
    r:.qetl.verify.compare_rows[.qt.qetl.verify.compare.a;b;enlist `k;`symbol$();`events];
    .qunit.assertEquals[(count .qt.qetl.verify.compare.a)=count b;1b;"four rows each"];
    .qunit.assertEquals[(r`rowkey;r`kind);(("k=3";"k=7");`missing`extra);"and not one pair of the last two"]};

.qt.qetl.verify.compare.test_a_destination_generated_column_is_left_out:{[t]
    a:([] k:1 2j; time:2026.01.01D00:00:00 2026.01.01D00:00:01; v:1 2j);
    b:([] k:1 2j; time:2026.05.05D00:00:00 2026.05.05D00:00:01; v:1 2j);
    .qunit.assertEquals[count .qetl.verify.compare_rows[a;b;enlist `k;`symbol$();`events];2;"stamped differently, they differ"];
    .qunit.assertEquals[count .qetl.verify.compare_rows[a;b;enlist `k;enlist `time;`events];0;"left out, they are equal"]};

.qt.qetl.verify.compare.test_floats_compare_within_the_transform_tolerance:{[t]
    a:([] k:enlist 1j; x:enlist 1.0f);
    .qunit.assertEquals[count .qetl.verify.compare_rows[a;([] k:enlist 1j; x:enlist 1.0000000000001f);enlist `k;`symbol$();`events];0;"rounding noise"];
    .qunit.assertEquals[count .qetl.verify.compare_rows[a;([] k:enlist 1j; x:enlist 1.001f);enlist `k;`symbol$();`events];1;"a real difference"]};

.qt.qetl.verify.compare.test_final_state_compares_only_the_last_row_per_key:{[t]
    a:([] k:1 1 2j; v:1 5 2j);
    b:([] k:1 2j; v:5 2j);
    .qunit.assertEquals[count .qetl.verify.compare_rows[a;b;enlist `k;`symbol$();`final_state];0;"the earlier revision is not compared"];
    .qunit.assertEquals[.qetl.verify.compare_rows[a;b;enlist `k;`symbol$();`revisions]`kind;`duplicated`changed;
        "revisions compare the whole sequence: one fewer, and the first is not the same"]};

.qt.qetl.verify.compare.test_a_composite_key_pairs_on_every_column:{[t]
    a:([] k:1 1j; s:`a`b; v:1 2j);
    b:([] k:1 1j; s:`a`b; v:1 3j);
    r:.qetl.verify.compare_rows[a;b;`k`s;`symbol$();`events];
    .qunit.assertEquals[(r`rowkey;r`detail);(enlist "k=1, s=`b";enlist "v: 2 -> 3");"the row keyed (1;b) changed"]};

/ #3262: PeachQ's ij on a guid key misaligned the pairs - a reordered producer read as changed rows.
.qt.qetl.verify.compare.test_guid_keys_in_another_order_pair_correctly:{[t]
    g:"G"$("11111111-1111-1111-1111-111111111111";"22222222-2222-2222-2222-222222222222";"33333333-3333-3333-3333-333333333333");
    a:([] k:g; v:1 2 3j);
    r:.qetl.verify.compare_rows[a;([] k:g 2 0 1; v:30 1 2j);enlist `k;`symbol$();`events];
    .qunit.assertEquals[(r`kind;r`detail);(enlist `changed;enlist "v: 3 -> 30");"only the third key changed"];
    d:.qetl.verify.compare_rows[a;([] k:g 2 0 1 0; v:30 1 2 1j);enlist `k;`symbol$();`revisions];
    .qunit.assertEquals[(d`kind;d`rowkey);(`duplicated`changed;("k=11111111-1111-1111-1111-111111111111";"k=33333333-3333-3333-3333-333333333333"));"only the first key is duplicated"]};

/ --- cross_mode over a capture -------------------------------------------

.qt.qetl.verify.compare.test_the_demo_deals_pair_passes_on_the_same_window:{[t]
    c:.qetl.verify.capture[`demo_deals;.qt.qetl.verify.compare.d 1;.qt.qetl.verify.compare.d 4];
    r:.qetl.verify.cross_mode[`demo_deals;c];
    .qunit.assertEquals[(r`status;count r`findings);(`PASS;0);"the feed and the backfill agree"];
    .qunit.assertEquals[r`basis;"events on deal_id; compared deal_id, deal_time, sym, side, notional, rate; left out, generated by the destination: time; reference demo_deals_feed";
        "the basis says what was paired and what was left out"]};

.qt.qetl.verify.compare.test_same_counts_but_a_different_row_fails:{[t]
    r:.qt.qetl.verify.compare.against_rogue {[p] update deal_id:99 from p where deal_id=3};
    .qunit.assertEquals[r`status;`FAIL;"three rows each, and one is not the same deal"];
    .qunit.assertEquals[(r`findings)`kind;`missing`extra;"deal 3 is missing and deal 99 is extra"];
    .qunit.assertEquals[(r`findings)`producer;`vcmp_rogue`vcmp_rogue;"and the finding names the producer"]};

.qt.qetl.verify.compare.test_a_changed_value_fails_naming_the_column:{[t]
    r:.qt.qetl.verify.compare.against_rogue {[p] update rate:rate+0.5 from p where deal_id=2};
    .qunit.assertEquals[(r`status;(r`findings)`kind;(r`findings)`rowkey);(`FAIL;enlist `changed;enlist "deal_id=2");"one changed finding, keyed by deal 2"];
    .qunit.assertTrue[((first (r`findings)`detail) like "rate: 1.2631 -> 1.7631*");"the two values"]};

.qt.qetl.verify.compare.test_a_duplicated_row_fails:{[t]
    r:.qt.qetl.verify.compare.against_rogue {[p] (1#p),p};
    .qunit.assertEquals[(r`status;(r`findings)`kind;first (r`findings)`detail);(`FAIL;enlist `duplicated;"first producer 1 time(s), second 2");"one duplicated finding, counting each side"]};

/ #3262: a producer that declares no key was counted as one declaring a different key, so the pair was never compared.
.qt.qetl.verify.compare.test_a_keyless_producer_does_not_disagree_with_a_keyed_one:{[t]
    c:.qetl.verify.capture[`demo_deals;.qt.qetl.verify.compare.d 1;.qt.qetl.verify.compare.d 4];
    p:c`producers;
    c[`producers]:@[p;`key_cols;:;(1#p`key_cols),(-1+count p)#enlist `symbol$()];
    r:.qetl.verify.cross_mode[`demo_deals;c];
    .qunit.assertEquals[(r`status;r`reason);(`PASS;"");"compared on the one declared key"]};

.qt.qetl.verify.compare.test_an_empty_window_is_unverified_not_a_pass:{[t]
    c:.qetl.verify.capture[`demo_deals;2027.01.01D00:00:00;2027.01.02D00:00:00];
    r:.qetl.verify.cross_mode[`demo_deals;c];
    .qunit.assertEquals[(r`status;r`reason);(`UNVERIFIED;"empty sample - no producer returned a row in the window");"nothing was compared"]};

.qt.qetl.verify.compare.test_one_producer_is_unverified_with_the_reason:{[t]
    p:.qetl.verify.producers `demo_deals;
    one:(`producers`captures)!(1#p;()!());
    r:.qetl.verify.cross_mode[`demo_deals;one];
    .qunit.assertEquals[(r`status;r`reason);(`UNVERIFIED;"one producer (demo_deals_feed) - there is nothing to compare it with");"not a failure"]};

.qt.qetl.verify.compare.test_an_undeclared_basis_is_unverified:{[t]
    `.qetl.plant.equivalence_of set (`symbol$())!`symbol$();
    c:.qetl.verify.capture[`demo_deals;.qt.qetl.verify.compare.d 1;.qt.qetl.verify.compare.d 4];
    r:.qetl.verify.cross_mode[`demo_deals;c];
    .qunit.assertEquals[r`status;`UNVERIFIED;"a shared schema does not say what 'the same' means"];
    .qunit.assertTrue[(r`reason) like "equivalence basis undeclared*";"and the reason says so"]};

.qt.qetl.verify.compare.test_a_failed_capture_is_unverified_with_its_error:{[t]
    .qt.qetl.verify.compare.declare_rogue {[p] '"source unreachable"};
    c:.qetl.verify.capture[`demo_deals;.qt.qetl.verify.compare.d 1;.qt.qetl.verify.compare.d 4];
    r:.qetl.verify.cross_mode[`demo_deals;c];
    .qunit.assertEquals[(r`status;r`reason);(`UNVERIFIED;"capture of vcmp_rogue failed: source unreachable");"nothing can pass on rows that were not read"]};

/ A bounded capture whose window failed its check leaves `rows unset (#2401). It
/ was read as a producer that returned no rows: FAIL, every reference row
/ "missing" - deals 1 and 3 included - and the failure itself never named.
.qt.qetl.verify.compare.test_a_bounded_capture_with_a_failed_window_is_unverified:{[t]
    w:`demo_deals_backfill;
    keep:.qetl.job.bounded.worker_cfg w;
    chk:{[b] $[2 in b`deal_id; ([] check:enlist `bad_rate; status:enlist `fail; detail:enlist "rate"); .qetl.job.bounded.no_failures[]]};
    .qetl.job.bounded.worker_cfg[w]:@[keep;`check;:;chk];
    r:@[{c:.qetl.verify.capture[`demo_deals;.qt.qetl.verify.compare.d[1];.qt.qetl.verify.compare.d[4]]; .qetl.verify.cross_mode[`demo_deals;c]};::;{[e] e}];
    .qetl.job.bounded.worker_cfg[w]:keep;
    .qunit.assertEquals[(r`status;count r`findings);(`UNVERIFIED;0);"a failed capture is no sample, and no row is missing"];
    .qunit.assertTrue[(r`reason) like "capture of demo_deals_backfill failed 1 window(s): window failed data quality*";
        "the reason names the producer and its failed window"]};

.qt.qetl.verify.compare.test_equivalence_refuses_a_word_that_is_not_a_basis:{[t]
    .qunit.assertThrows[{.qetl.plant.equivalence[`demo_deals;`whatever]};::;"equivalence: demo_deals's basis `whatever is none of events, revisions, final_state";"named"]};

.qt.qetl.verify.compare.test_a_table_declares_its_basis_once:{[t]
    .qunit.assertThrows[{.qetl.plant.equivalence[`demo_deals;`events]};::;"equivalence: demo_deals already declares a basis";"a second declaration is refused"];
    .qunit.assertEquals[(.qetl.verify.basis `demo_deals;.qetl.verify.basis `no_such_table);(`events;`);"read back, null where none"]};

/ Rows pair by the same rule their cells are judged by, so small values of two rows are not one cluster.
.qt.qetl.verify.compare.test_small_floats_are_clustered_and_judged_by_their_size:{[t]
    .qunit.assertEquals[.qetl.verify.cluster_floor 4e-10 1e-10 1.0000000001e-10 0n 0w 0w;4e-10 1e-10 1e-10 0n 0w 0w;"four apart is another value, a last digit is not"];
    .qunit.assertEquals[.qetl.verify.cluster_floor 22345679.1 22345679.099999996;2#22345679.099999996;"a sum in another order"];
    a:([] k:1 1; v:1e-10 4e-10; w:5 6);
    .qunit.assertEquals[count .qetl.verify.compare_rows[a;reverse a;enlist `k;`symbol$();`events];0;"the same rows in another order"];
    d:.qetl.verify.compare_rows[a;update v:4*v from a;enlist `k;`symbol$();`events];
    .qunit.assertEquals[d`kind;`changed`changed;"and four times over, each changed"]};
