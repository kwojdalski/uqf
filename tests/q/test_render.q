/ test_render.q - .qf.util: values as q text without the console-width cut.
/ Library-only, so it runs in the PeachQ-portable suites too.


.qt.qf.util.render.test_a_long_string_is_quoted_in_full:{[t]
    r:.qf.util.full 300#"a";
    .qunit.assertEquals[(count r;last r);(302;"\"");"all 300 characters and both quotes - no .. at 80"]};

.qt.qf.util.render.test_a_long_list_is_rendered_past_the_console_width:{[t]
    c:system"c"; system"c 25 80";
    r:.qf.util.full til 100;
    system"c "," " sv string c;
    .qunit.assertTrue[(count r)>200;"100 numbers, not cut at 80 columns"]};

.qt.qf.util.render.test_the_console_width_is_put_back:{[t]
    c:system"c";
    .qf.util.full til 1000;
    .qunit.assertEquals[system"c";c;"rendering leaves \\c as it found it"]};

.qt.qf.util.render.test_quoting_matches_q_on_every_byte:{[t]
    strs:{"a",x,"b"} each `char$til 256;
    .qunit.assertEquals[.qf.util.quoted each strs;-3!'strs;"escaped exactly as -3! escapes them"]};

/ A one-character string lost -3!'s leading "," and read as a char atom (#2626).
.qt.qf.util.render.test_a_one_character_string_keeps_its_comma:{[t]
    strs:(enlist "a";enlist "\n";"";"ab");
    .qunit.assertEquals[.qf.util.quoted each strs;-3!'strs;"spelt as -3! spells them"];
    .qunit.assertEquals[.qf.util.full enlist "a";",\"a\"";"and so is a full rendering"]};

/ The data-quality detail a crossed book produces - the case that lost its
/ values (#605).
.qt.qf.util.render.test_a_dq_failure_detail_carries_its_values:{[t]
    row:`time`sym`bid_prices`ask_prices!(2026.01.01D00:00:00.000000000;`EURUSD;1.1003 1.1002 1.1001 1.1000 1.0999;1.1001 1.1002 1.1003 1.1004 1.1005);
    d:.qf.util.full row;
    .qunit.assertTrue[(d like "*1.1005*") and not d like "*..";"the ask prices are there, and nothing is cut"]};

/ At q's default \P 7 two floats that differ past the seventh digit render
/ the same, so a verify mismatch read `v: 1.234568 -> 1.234568` (#2623).
.qt.qf.util.render.test_floats_are_rendered_at_full_precision:{[t]
    .qunit.assertEquals[value .qf.util.full 1.23456789 1.23456781;1.23456789 1.23456781;"the text reads back as the same floats"];
    .qunit.assertTrue[not (.qf.util.full 1.0000002)~.qf.util.full 1.0000003;"floats that differ only in the 8th digit render differently"]};

.qt.qf.util.render.test_the_float_precision_is_put_back:{[t]
    p:system"P";
    .qf.util.full 1.5;
    .qunit.assertEquals[system"P";p;"rendering leaves \\P as it found it"]};

/ #3565 QUANT-12: the text of a float reads no session setting, so it is the same under any \P and in a secondary
/ thread (peach, which refuses \P and so rendered 7 digits), and reads back as the same float.
.qt.qf.util.render.test_floats_render_the_same_under_any_precision_and_in_any_thread:{[t]
    / 0.1+0.2 needs 17 digits: 15 would read back as 0.3, a different double
    vals:(0.1+0.2;1.23456789012345678;1.2631;-0.1;1e-5;1e20;0n;0w;(1.5;0.1+0.2);`a`b!(0.1+0.2;1f);([] x:0.1+0.2 1.5));
    p:system"P";
    seven:{system"P 7"; .qf.util.full x} each vals;
    zero:{system"P 0"; .qf.util.full x} each vals;
    system"P ",string p;
    threaded:{.qf.util.full x} peach vals;
    .qunit.assertEquals[seven;zero;"\\P 7 and \\P 0 give the same text"];
    .qunit.assertEquals[threaded;zero;"and so does a thread of peach"];
    same:{(0x0 vs x)~0x0 vs y};
    .qunit.assertEquals[.qf.util.full 0.1+0.2;"0.30000000000000004";"the digits the float needs"];
    .qunit.assertTrue[same[value .qf.util.full 1.23456789012345678;1.23456789012345678];"and it reads back as the very same float"];
    .qunit.assertTrue[same[value 1_ .qf.util.full enlist 0.1+0.2;0.1+0.2];"in a list too"]};
