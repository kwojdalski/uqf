// test_schema.q - tests for src/foundation/schema.q (.qf.util). Load
// src/foundation/schema.q, tests/lib/qunit.q and tests/lib/support.q before
// this file.


/ The passing case returns generic null rather than the table, so a caller
/ cannot accidentally use it as a filter and get a silently different table.
.qt.qf.util.schema.test_a_table_with_every_required_column_passes:{[t]
    tbl:([] sym:enlist `EURUSD; time:enlist 2026.01.01D00:00:00.000000000; mid:enlist 1.1);
    .qunit.assertEquals[.qf.util.require_cols[`f;`quotes;tbl;`sym`time`mid];(::);"present columns return generic null"]};

/ The message is the whole point of #418: one wording, carrying the caller's
/ name, the table's role and every missing column - not just the first.
.qt.qf.util.schema.test_the_message_names_the_caller_the_table_and_every_missing_column:{[t]
    tbl:([] sym:enlist `EURUSD);
    .qunit.assertThrows[{.qf.util.require_cols[`markout_at_horizons;`trades;x;`sym`time`side]};tbl;
        "markout_at_horizons: trades is missing required column(s) time, side";
        "one wording, caller and table named, both missing columns listed in order"]};

/ A single symbol is a legal req - several call sites build theirs from a
/ variable that is an atom when one column is asked for.
.qt.qf.util.schema.test_a_single_required_column_may_be_an_atom:{[t]
    .qunit.assertThrows[{.qf.util.require_cols[`f;`t;x;`b]};([] a:1 2);
        "f: t is missing required column(s) b";"an atom req behaves as a one-element vector"];
    .qunit.assertEquals[.qf.util.require_cols[`f;`t;([] a:1 2);`a];(::);"and passes when present"]};

/ Membership only, deliberately: the thirteen sites this replaced checked
/ membership and nothing else, so a wrong TYPE must still pass here.
.qt.qf.util.schema.test_a_present_column_of_the_wrong_type_passes:{[t]
    .qunit.assertEquals[.qf.util.require_cols[`f;`t;([] sym:enlist "EURUSD");enlist `sym];(::);
        "a char column named sym satisfies a required `sym - this checks names, not types"]};

/ A keyed table's key columns count as present. measure passes an unkeyed
/ copy today, but nothing in the contract says a caller must.
.qt.qf.util.schema.test_a_keyed_tables_key_columns_count_as_present:{[t]
    .qunit.assertEquals[.qf.util.require_cols[`f;`book;([sym:enlist `EURUSD] qty:enlist 1.0);`sym`qty];(::);
        "cols on a keyed table includes its key"]};

/ The shared param checks (#3125): every message names the family and the measure the caller called.
.qt.qf.util.schema.test_the_param_checks_refuse_by_family_measure_and_param_name:{[t]
    q:`n`s`c`t!(0n;`a;`x;5);
    .qunit.assertEquals[.qf.util.param_positive[`vol;`m;enlist[`n]!enlist 2;`n];2f;"a positive number, as a float"];
    .qunit.assertThrows[{[q] .qf.util.param_positive[`vol;`m;q;`n]};q;"vol_m: param n must be a positive number (a null is refused)";"a null"];
    .qunit.assertThrows[{[q] .qf.util.param_positive[`vol;`m;q;`s]};q;"vol_m: param s must be a positive number (a null is refused)";"a symbol"];
    .qunit.assertThrows[{[q] .qf.util.param_at_least[`vol;`m;q;`t;6]};q;"vol_m: param t must be at least 6";"below the least"];
    .qunit.assertThrows[{[q] .qf.util.param_at_least[`vol;`m;q;`n;1]};q;"vol_m: param n must be at least 1";"a null is below every least"];
    .qunit.assertThrows[{[q] .qf.util.param_whole[`vol;`m;enlist[`h]!enlist 1.5;`h;1]};q;"vol_m: param h must be a whole number, at least 1";"a fraction"];
    .qunit.assertEquals[.qf.util.param_whole[`vol;`m;enlist[`h]!enlist 3f;`h;1];3f;"an integral float is whole"];
    .qunit.assertThrows[{[q] .qf.util.param_span[`vol;`m;q;`t]};q;"vol_m: param t must be a positive timespan";"a number is not a timespan"];
    .qunit.assertThrows[{[q] .qf.util.param_choice[`vol;`m;q;`c;`a`b]};q;"vol_m: param c must be one of a, b";"outside the closed list"];
    .qunit.assertEquals[.qf.util.param_choice[`vol;`m;q;`s;`a`b];`a;"inside it"];
    .qunit.assertThrows[{[q] .qf.util.param_choice[`bench;`m;q;`n;`a`b]};q;"bench_m: param n must be one of a, b";"a null is in no closed list, and the family prefix is the caller's"];
    .qunit.assertThrows[{[q] .qf.util.param_choice[`vol;`m;enlist[`c]!enlist `a`b;`c;`a`b]};q;"vol_m: param c must be one of a, b";"a list of symbols is not one symbol"];
    .qunit.assertThrows[{[q] .qf.util.param_span[`bench;`m;enlist[`t]!enlist 0D;`t]};q;"bench_m: param t must be a positive timespan";"zero is not positive"];
    .qunit.assertThrows[{[q] .qf.util.param_span[`vol;`m;q;`step]};enlist[`step]!enlist 0Wn;"vol_m: param step must be finite";"an infinite span"];
    .qunit.assertEquals[.qf.util.param_span[`vol;`m;enlist[`max_age]!enlist 0Wn;`max_age];0Wn;"max_age takes 0Wn, for no limit"];
    .qunit.assertEquals[.qf.util.param_span[`bench;`m;enlist[`window]!enlist 0Wn;`window];0Wn;"a benchmark's window takes 0Wn, for no limit"];
    .qunit.assertEquals[.qf.util.param_span[`bench;`m;enlist[`open_within]!enlist 0Wn;`open_within];0Wn;"so does its open_within"];
    .qunit.assertThrows[{[q] .qf.util.param_span[`vol;`m;q;`window]};enlist[`window]!enlist 0Wn;"vol_m: param window must be finite";"a volatility window does not"];
    .qunit.assertEquals[.qf.util.param_positive[`bench;`m;enlist[`n]!enlist 3;`n];3f;"a benchmark's positive param is a float too"]};

/ The type rule of a family whose params are scalars: a numeric default takes any numeric atom, a typed atom default
/ only its own type, and a default that is not an atom anything, so the measure refuses it in its own words.
.qt.qf.util.schema.test_param_type_ok_matches_the_type_of_the_default:{[t]
    .qunit.assertTrue[.qf.util.param_type_ok[0n;5];"a long for a float default"];
    .qunit.assertFalse[.qf.util.param_type_ok[0n;1 2f];"a vector is not a numeric atom"];
    .qunit.assertFalse[.qf.util.param_type_ok[0D00:00:01;1f];"a number is not a timespan"];
    .qunit.assertFalse[.qf.util.param_type_ok[`a;`a`b];"a symbol list is not a symbol"];
    .qunit.assertTrue[.qf.util.param_type_ok[`a;`b];"a symbol for a symbol"];
    .qunit.assertTrue[.qf.util.param_type_ok[()!();1 2f];"a dictionary default takes anything"];
    .qunit.assertTrue[.qf.util.param_type_ok[();`x];"a general-list default takes anything"]};

/ #3201: an infinity passes a comparison, so param_positive and param_at_least took 0w and param_whole took 0W while
/ refusing 0w. Every one refuses an infinity of any numeric type, by name.
.qt.qf.util.schema.test_the_param_checks_refuse_an_infinity:{[t]
    {[v] .qunit.assertThrows[{[v] .qf.util.param_positive[`vol;`m;enlist[`n]!enlist v;`n]};v;"vol_m: param n must be finite";"param_positive ",.Q.s1 v]} each (0w;0W;0Wi;0we);
    {[v] .qunit.assertThrows[{[v] .qf.util.param_at_least[`vol;`m;enlist[`n]!enlist v;`n;1]};v;"vol_m: param n must be finite";"param_at_least ",.Q.s1 v]} each (0w;0W);
    {[v] .qunit.assertThrows[{[v] .qf.util.param_whole[`lob;`obi;enlist[`levels]!enlist v;`levels;1]};v;"lob_obi: param levels must be finite";"param_whole ",.Q.s1 v]} each (0w;0W;0Wi);
    .qunit.assertEquals[.qf.util.param_whole[`lob;`obi;enlist[`levels]!enlist 3;`levels;1];3;"a finite whole number still passes"]};

/ The one whole-number rule (#3430): param_whole and the market-data checks ask it.
.qt.qf.util.schema.test_is_whole_takes_an_integral_float_and_refuses_a_fraction_a_null_or_an_infinity:{[t]
    .qunit.assertEquals[.qf.util.is_whole[;1] each (3;3f;3i;3h;1);11111b;"a whole number of any numeric type, an integral float too"];
    .qunit.assertEquals[.qf.util.is_whole[;1] each (2.5;0;0n;0N;0W;0w;-0w;`a;"3");000000000b;"a fraction, below least, a null, an infinity or a non-number is not"];
    .qunit.assertTrue[.qf.util.is_whole[0;0];"least is inclusive"];
    .qunit.assertEquals[.qf.util.param_whole[`vol;`ewma;enlist[`horizon]!enlist 3f;`horizon;1];3f;"param_whole is that rule"]};
