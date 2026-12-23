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

/ #3565 QUANT-12: the text of a float reads no session setting, so it is the same under any \P, and reads back as the
/ same float: 0.1+0.2 needs 17 digits, where 15 would read back as 0.3, a different double.
.qt.qf.util.render.floats:{[] (0.1+0.2;1.23456789012345678;1.2631;-0.1;1e-5;1e20;0n;0w;1.5 0.1+0.2;(1.5;0.1+0.2);`a`b!(0.1+0.2;1f))}

.qt.qf.util.render.test_floats_render_the_same_under_any_precision:{[t]
    vals:.qt.qf.util.render.floats[],enlist ([] x:0.1+0.2 1.5);
    p:system"P";
    seven:{system"P 7"; .qf.util.full x} each vals;
    zero:{system"P 0"; .qf.util.full x} each vals;
    system"P ",string p;
    .qunit.assertEquals[seven;zero;"\\P 7 and \\P 0 give the same text"];
    same:{(0x0 vs x)~0x0 vs y};
    .qunit.assertEquals[.qf.util.full 0.1+0.2;"0.30000000000000004";"the digits the float needs"];
    .qunit.assertTrue[same[value .qf.util.full 1.23456789012345678;1.23456789012345678];"and it reads back as the very same float"];
    .qunit.assertTrue[same[first value .qf.util.full enlist 0.1+0.2;0.1+0.2];"in a list too"]};

/ A child q with secondary threads (-s 2), which refuses \P and \c, renders the same values in a peach, through both
/ .qf.util.full and the log layer's field renderer; the text must equal this thread's, byte for byte.
.qt.qf.util.render.test_a_secondary_thread_renders_floats_as_the_main_one_does:{[t]
    dir:first system "mktemp -d";
    f:dir,"/child.q";
    (hsym `$f) 0: (
        "\\l src/foundation/render.q";
        "\\l src/etl/core/log.q";
        "vals:",.qf.util.full .qt.qf.util.render.floats[];
        "r:{(.qf.util.full x;.qetl.log.value1 x)} peach vals;";
        "-1 each raze r;";
        "exit 0");
    out:system "(",(first .z.X)," ",f," -s 2 -q </dev/null 2>&1)";
    system "rm -rf ",dir;
    vals:.qt.qf.util.render.floats[];
    want:raze {(.qf.util.full x;.qetl.log.value1 x)} each vals;
    .qunit.assertEquals[out;want;"a peach thread's text is the main thread's, for the library and for the log layer"]};

.qt.qf.util.render.test_one_item_vectors_reals_and_negative_zero_read_back_as_themselves:{[t]
    same:{(0x0 vs x)~0x0 vs y};
    vals:(([] a:enlist 1.5);`a`b!(enlist 1.5;2f);enlist enlist 1.5;1.0000001 2e;enlist 1.0000001e;1.0000001e;`real$0w;1.0000001 0N 2e;0 1.5);
    back:{value .qf.util.full x} each vals;
    .qunit.assertTrue[all vals~'back;"each reads back as the value it was, including the one-item float vectors in a list, dictionary and table"];
    .qunit.assertTrue[same[value .qf.util.full[-0f];-0f];"negative zero keeps its sign"];
    .qunit.assertTrue[not (.qf.util.full 1.0000001e)~.qf.util.full 1e;"two reals that differ are told apart"];
    .qunit.assertTrue[(1%value .qf.util.full[-0f,0f])~1%-0f,0f;"and a zero among floats does not throw"]};

.qt.qf.util.render.test_a_denormal_float_reads_back_as_the_same_float:{[t]
    xs:"F"$("5e-324";"1e-310";"-1e-320";"2.5e-315");
    .qunit.assertEquals[.qf.util.float_text each xs;("5e-324";"1e-310";"-1e-320";"2.5e-315");"shortest text, not 0"];
    .qunit.assertEquals[(0x0 vs/:"F"$.qf.util.float_text each xs);0x0 vs/:xs;"the same bits"];
    .qunit.assertEquals[.qf.util.float_text 0f;"0";"zero stays zero"]};
