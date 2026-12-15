/ test_numeric_assertions.q - numeric comparisons must not hide missing results.

.qt.harness.approx.test_one_null_never_matches_a_number:{[t]
    .qunit.assertFalse[.qt.support.approx[1e-9;0n;42f];"a missing result is not approximately 42"];
    .qunit.assertFalse[.qt.support.approx[1e-9;42f;0n];"a finite result is not an expected null"]};

.qt.harness.approx.test_null_positions_in_vectors_must_match:{[t]
    .qunit.assertFalse[.qt.support.approx[1e-9;1f,0n;1 42f];"one missing element fails the comparison"];
    .qunit.assertFalse[.qt.support.approx[1e-9;0n,1f;1f,0n];"missing elements in different positions do not match"];
    .qunit.assertTrue[.qt.support.approx[1e-9;0n,1f;0n,1.0000000001];"matching explicit nulls and close finite values pass"]};

.qt.harness.approx.test_finite_values_still_obey_the_tolerance:{[t]
    .qunit.assertTrue[.qt.support.approx[0.001;1f;1.0001];"inside tolerance"];
    .qunit.assertFalse[.qt.support.approx[0.001;1f;1.01];"outside tolerance"];
    .qunit.assertTrue[.qt.support.approx[0.001;1 2f;1.0001 2.0001];"finite vectors are compared element by element"]};

.qt.harness.approx.test_matching_explicit_nulls_and_empty_vectors_remain_supported:{[t]
    .qunit.assertTrue[.qt.support.approx[1e-9;0n;0n];"an explicitly expected null matches"];
    .qunit.assertTrue[.qt.support.approx[1e-9;`float$();`float$()];"two empty vectors match"]};

/ --- shapes must match (#3193) -------------------------------------------------
/ `all` over an empty list is 1b and an atom broadcasts against a vector, so an
/ empty result once passed as "approximately 5" and three values as one.

.qt.harness.approx.test_an_empty_result_is_not_approximately_a_number:{[t]
    .qunit.assertFalse[.qt.support.approx[1e-9;`float$();5f];"an empty result against an atom"];
    .qunit.assertFalse[.qt.support.approx[1e-9;`float$();1 2f];"an empty result against two values"]};

.qt.harness.approx.test_an_atom_and_a_vector_never_match:{[t]
    .qunit.assertFalse[.qt.support.approx[1e-9;5 5 5f;5f];"three values are not one"];
    .qunit.assertFalse[.qt.support.approx[1e-9;5f;5 5 5f];"nor one three"];
    .qunit.assertFalse[.qt.support.approx[1e-9;enlist 5f;5f];"a one-item list is not an atom"]};

.qt.harness.approx.test_an_overflowing_difference_never_passes_a_tolerance:{[t]
    / #3542 GEN-3: 0Wj-(-1) wraps to null, which passed any tolerance; 0Wj-(-0Wj) wraps to -2
    .qunit.assertFalse[.qt.support.approx[0;0Wj;-1];"a null difference is not within 0"];
    .qunit.assertFalse[.qt.support.approx[5;0Wj;-0Wj];"nor is a wrapped small one within 5"];
    .qunit.assertTrue[.qt.support.approx[0;0Wj;0Wj];"equal extremes still match"];
    .qunit.assertFalse[.qt.support.approx[-1;1f;1f+1e-12];"a negative tolerance admits nothing but equality"]};

.qt.harness.approx.test_equal_nested_lists_and_tables_pass_and_unequal_ones_fail:{[t]
    / #3542 GEN-8: these errored with type
    .qunit.assertTrue[.qt.support.approx[1e-9;(1 2f;3 4f);(1 2f;3 4f)];"nested lists"];
    .qunit.assertTrue[.qt.support.approx[1e-9;(1f;`a);(1f;`a)];"a mixed list"];
    .qunit.assertTrue[.qt.support.approx[1e-9;`a`b;`a`b];"symbols"];
    .qunit.assertTrue[.qt.support.approx[1e-9;([k:1 2] v:3 4f);([k:1 2] v:3 4f)];"a keyed table"];
    .qunit.assertTrue[.qt.support.approx[0.01;([] a:1 2f);([] a:1.001 2f)];"a table, within tolerance"];
    .qunit.assertFalse[.qt.support.approx[1e-9;(1 2f;3 4f);(1 2f;3 5f)];"a nested list that differs"];
    .qunit.assertFalse[.qt.support.approx[1e-9;(1f;`a);(1f;`b)];"a mixed list that differs"];
    .qunit.assertFalse[.qt.support.approx[1e-9;([k:1 2] v:3 4f);([k:1 2] v:3 5f)];"a keyed table that differs"];
    .qunit.assertFalse[.qt.support.approx[1e-9;`a;1f];"a symbol is not a number"]};

.qt.harness.approx.test_vectors_of_different_lengths_never_match:{[t]
    .qunit.assertFalse[.qt.support.approx[1e-9;1 2f;1 2 3f];"two values against three"]};

.qt.harness.approx.test_dictionaries_match_only_on_the_same_keys:{[t]
    .qunit.assertTrue[.qt.support.approx[1e-9;`a`b!1 2f;`a`b!1 2.0000000001];"the same keys, close values"];
    .qunit.assertFalse[.qt.support.approx[1e-9;`a`b!1 2f;`x`y!1 2f];"other keys"]};

.qt.harness.approx.test_assert_approx_fails_on_a_shape_mismatch:{[t]
    r:@[{.qt.support.assertApprox[`float$();5f;1e-9;"nested"]; `passed};::;{[e] `$e}];
    .qunit.failFlag:0b;
    .qunit.assertEquals[r;`assertThatFAIL;"assertApprox refuses an empty result against an atom"]};

/ --- assertEquals is match (#3193, DEVSCR-5) ------------------------------------
/ The vendored assertEquals compared tables by column names in any order and
/ `all/[a=e]`, so a long column equalled a float one. support.q makes it `~`.

/ Whether assertEquals passes, failing nothing: the failure flag a failed
/ assertion sets is cleared again, so the test's own assertions still run.
.qt.harness.approx.equals_passes:{[a;e]
    r:@[{[a;e] .qunit.assertEquals[a;e;"nested"]; 1b}[a];e;{[x] 0b}];
    .qunit.failFlag:0b;
    r}

.qt.harness.approx.test_assert_equals_holds_column_types:{[t]
    .qunit.assertFalse[.qt.harness.approx.equals_passes[([] a:1 2 3);([] a:1 2 3f)];"a long column is not a float one"];
    .qunit.assertFalse[.qt.harness.approx.equals_passes[([] a:10b);([] a:1 0)];"nor a boolean a long one"]};

.qt.harness.approx.test_assert_equals_holds_column_order:{[t]
    .qunit.assertFalse[.qt.harness.approx.equals_passes[([] a:1 2; b:`x`y);([] b:`x`y; a:1 2)];"the same columns in another order"]};

.qt.harness.approx.test_assert_equals_still_passes_equal_tables_with_nulls:{[t]
    .qunit.assertTrue[.qt.harness.approx.equals_passes[([] a:1 0n);([] a:1 0n)];"equal tables, nulls included"];
    .qunit.assertTrue[.qt.harness.approx.equals_passes[1 2 3;1 2 3];"and equal vectors"]};
