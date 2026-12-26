// test_stream_delivery.q - what a polling feed's tick does about a page that
// may or may not have reached the plant, and the acknowledgement it can ask
// for (src/etl/core/stream_delivery.q, #1651) (.qt.qetl.job.stream.delivery).
//
// The publish is a recorder, the reader and the logged count are functions:
// what is asserted is what the tick sends, what it saves and what it leaves
// behind on disk - the in-flight marker above all.


.qt.qetl.job.stream.delivery.d:{[n] 2026.09.10D00:00:00.000000000+(n*1D)}

/ The upstream the test feed polls: three rows, one a day, keyed by id.
.qt.qetl.job.stream.delivery.upstream:([] ts:.qt.qetl.job.stream.delivery.d[1 2 3]; id:`a`b`c; v:1.5 2.5 3.5)

/ What the feed published, row by row.
.qt.qetl.job.stream.delivery.sent:([] tbl:`symbol$(); id:`symbol$())

.qt.qetl.job.stream.delivery.record:{[t;rows] `.qt.qetl.job.stream.delivery.sent insert (count[rows]#t;rows`id); count rows}

.qt.qetl.job.stream.delivery.after:{[cursor] select from .qt.qetl.job.stream.delivery.upstream where ts>cursor}

/ A polling feed over `upstream`, with `extra` added to its poll.
.qt.qetl.job.stream.delivery.declare:{[extra]
    .qetl.job.stream.define[`sdt_feed;`procname`subscribe_to`outputs`period`poll!(
        `sdt_feed1;`symbol$();enlist `sdt_out;0D00:00:01;
        (`fetch`normalize`next_cursor!(.qt.qetl.job.stream.delivery.after;{[page] select ts, id, v from page};{[page] last page`ts})),extra)];
    (` sv .qetl.job.stream.namespace[`sdt_feed],`publish) set .qt.qetl.job.stream.delivery.record;
    `sdt_feed}

/ A publish that throws, as one would whose tickerplant went away mid-page.
.qt.qetl.job.stream.delivery.break_publish:{[] (` sv .qetl.job.stream.namespace[`sdt_feed],`publish) set {[t;rows] '"plant gone"};}
.qt.qetl.job.stream.delivery.mend_publish:{[] (` sv .qetl.job.stream.namespace[`sdt_feed],`publish) set .qt.qetl.job.stream.delivery.record;}

.qt.qetl.job.stream.delivery.forget:{[]
    `.qetl.job.stream.jobs set (enlist `sdt_feed) _ .qetl.job.stream.jobs;
    `.qetl.job.stream.procnames set (enlist `sdt_feed1) _ .qetl.job.stream.procnames;
    .qetl.job.stream.delivery.unwire `sdt_feed;
    .qetl.job.stream.delivery.unmark `sdt_feed;
    delete from `.qetl.stream_health.doubts where job=`sdt_feed;
    .qetl.job.continuous.clear_cursor `sdt_feed;}

.qt.qetl.job.stream.delivery.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

.qt.qetl.job.stream.delivery.setUp_fresh:{[]
    .qt.qetl.job.stream.delivery.forget[];
    `.qt.qetl.job.stream.delivery.sent set 0#.qt.qetl.job.stream.delivery.sent;
    }

.qt.qetl.job.stream.delivery.tearDown_forget:{[] .qt.qetl.job.stream.delivery.forget[];}

/ A page left in doubt: the first tick's publish throws after the marker is
/ written, so the cursor never moves.
.qt.qetl.job.stream.delivery.leave_in_doubt:{[]
    .qt.qetl.job.stream.delivery.break_publish[];
    @[.qetl.job.stream.tick;`sdt_feed;::];
    .qt.qetl.job.stream.delivery.mend_publish[];}

.qt.qetl.job.stream.delivery.warned:{[lines] lines[;2] where `WARNING=lines[;0]}

/ --- the marker ------------------------------------------------------------

.qt.qetl.job.stream.delivery.test_a_published_page_leaves_no_marker:{[t]
    .qt.qetl.job.stream.delivery.declare ()!();
    .qetl.job.stream.tick `sdt_feed;
    .qunit.assertEquals[(.qetl.job.stream.delivery.marker`sdt_feed;.qetl.job.continuous.load_cursor`sdt_feed);
        ((::);.qt.qetl.job.stream.delivery.d[3]);"the cursor is saved and the marker removed"]};

.qt.qetl.job.stream.delivery.test_a_failed_publish_leaves_the_page_marked_in_doubt:{[t]
    .qt.qetl.job.stream.delivery.declare ()!();
    .qt.qetl.job.stream.delivery.break_publish[];
    .qunit.assertThrows[{.qetl.job.stream.tick `sdt_feed};::;"plant gone";"the publish's own error"];
    m:.qetl.job.stream.delivery.marker`sdt_feed;
    .qunit.assertEquals[(null m`from;m`to;m`rows);(1b;.qt.qetl.job.stream.delivery.d[3];3);
        "from the cursor it had (none), to the one it proposed, with the page's rows"];
    .qunit.assertTrue[null .qetl.job.continuous.load_cursor`sdt_feed;"and the cursor did not move"]};

/ The save happened and the removal did not: nothing is in doubt.
.qt.qetl.job.stream.delivery.test_a_marker_whose_page_was_saved_is_cleared_not_doubted:{[t]
    .qt.qetl.job.stream.delivery.declare ()!();
    .qetl.job.continuous.save_cursor[`sdt_feed;.qt.qetl.job.stream.delivery.d[1]];
    .qetl.job.stream.delivery.mark[`sdt_feed;0Np;.qt.qetl.job.stream.delivery.d[1];1];
    lines:.qt.support.captured_log[0b] {.qetl.job.stream.tick `sdt_feed};
    .qunit.assertEquals[(exec id from .qt.qetl.job.stream.delivery.sent;(.qetl.stream_health.doubts_of`sdt_feed)`duplicated);(`b`c;0);
        "the page after the saved cursor is published once, and no doubt counted"];
    .qunit.assertFalse[any .qt.qetl.job.stream.delivery.warned[lines] like "in-doubt*";"nor logged"];
    .qunit.assertEquals[.qetl.job.stream.delivery.marker`sdt_feed;(::);"the stale marker is gone"]};

/ --- an in-doubt page without a row key ----------------------------------

.qt.qetl.job.stream.delivery.test_without_a_row_key_the_page_is_sent_again_and_flagged:{[t]
    .qt.qetl.job.stream.delivery.declare ()!();
    .qt.qetl.job.stream.delivery.leave_in_doubt[];
    lines:.qt.support.captured_log[0b] {.qetl.job.stream.tick `sdt_feed};
    .qunit.assertEquals[exec id from .qt.qetl.job.stream.delivery.sent;`a`b`c;"the whole page, as before"];
    w:first lines where lines[;2]~\:"in-doubt page published again - possibly duplicated";
    .qunit.assertEquals[(w[3]`to;w[3]`rows;w[3]`reason);(.qt.qetl.job.stream.delivery.d[3];3;"the job declares no poll row_key");
        "logged with the cursor range it covers, and why it could not be resolved"];
    .qunit.assertEquals[(.qetl.stream_health.doubts_of`sdt_feed)`duplicated`duplicated_rows`resolved;1 3 0;
        "counted in the job's health"];
    .qunit.assertEquals[(.qetl.job.continuous.load_cursor`sdt_feed;.qetl.job.stream.delivery.marker`sdt_feed);
        (.qt.qetl.job.stream.delivery.d[3];::);"then saved, and no longer in doubt"]};

.qt.qetl.job.stream.delivery.test_a_row_key_with_no_reader_wired_is_flagged_not_resolved:{[t]
    .qt.qetl.job.stream.delivery.declare enlist[`row_key]!enlist `id;
    .qt.qetl.job.stream.delivery.leave_in_doubt[];
    lines:.qt.support.captured_log[0b] {.qetl.job.stream.tick `sdt_feed};
    w:first lines where lines[;2]~\:"in-doubt page published again - possibly duplicated";
    .qunit.assertEquals[(count .qt.qetl.job.stream.delivery.sent;w[3]`reason);(3;"no reader of the published tables is wired");
        "a key alone cannot say what landed - the reader can"]};

.qt.qetl.job.stream.delivery.test_the_health_file_reports_possibly_duplicated_pages:{[t]
    .qt.qetl.job.stream.delivery.declare ()!();
    .qt.qetl.job.stream.delivery.leave_in_doubt[];
    .qetl.job.stream.tick `sdt_feed;
    got:.j.k first read0 hsym `$.qetl.stream_health.write[`sdt_feed;0b];
    .qunit.assertEquals[got`possibly_duplicated_pages`possibly_duplicated_rows;1 3f;"what uqs reads, without q"]};

/ --- an in-doubt page resolved by its row key -----------------------------

/ A reader holding `held`: which of the asked keys it has.
.qt.qetl.job.stream.delivery.reader:{[held] {[held;t;k] (k`id) in held}[held]}

.qt.qetl.job.stream.delivery.test_a_row_key_and_a_reader_publish_only_the_absent_rows:{[t]
    .qt.qetl.job.stream.delivery.declare enlist[`row_key]!enlist `id;
    .qetl.job.stream.delivery.wire[`sdt_feed;enlist[`present]!enlist .qt.qetl.job.stream.delivery.reader`a`b];
    .qt.qetl.job.stream.delivery.leave_in_doubt[];
    lines:.qt.support.captured_log[0b] {.qetl.job.stream.tick `sdt_feed};
    .qunit.assertEquals[exec id from .qt.qetl.job.stream.delivery.sent;enlist `c;"a and b reached the plant before; only c is sent"];
    w:first lines where lines[;2]~\:"in-doubt page resolved by row key";
    .qunit.assertEquals[w[3]`fetched`already_published`publishing;3 2 1;"logged with what it left out"];
    .qunit.assertEquals[(.qetl.stream_health.doubts_of`sdt_feed)`duplicated`resolved`resolved_rows;0 1 2;"counted as resolved, not duplicated"];
    .qunit.assertEquals[.qetl.job.continuous.load_cursor`sdt_feed;.qt.qetl.job.stream.delivery.d[3];"and the cursor moves past the page"]};

.qt.qetl.job.stream.delivery.test_the_reader_is_asked_only_about_a_page_in_doubt:{[t]
    .qt.qetl.job.stream.delivery.declare enlist[`row_key]!enlist `id;
    .qetl.job.stream.delivery.wire[`sdt_feed;enlist[`present]!enlist {[t;k] '"the reader must not be asked"}];
    .qetl.job.stream.tick `sdt_feed;
    .qunit.assertEquals[count .qt.qetl.job.stream.delivery.sent;3;"a page with no marker before it is published without a lookup"]};

.qt.qetl.job.stream.delivery.test_a_reader_that_answers_the_wrong_shape_publishes_nothing:{[t]
    .qt.qetl.job.stream.delivery.declare enlist[`row_key]!enlist `id;
    .qetl.job.stream.delivery.wire[`sdt_feed;enlist[`present]!enlist {[t;k] 1b}];
    .qt.qetl.job.stream.delivery.leave_in_doubt[];
    .qunit.assertThrows[{.qetl.job.stream.tick `sdt_feed};::;"tick: the reader of sdt_out must answer one boolean per key row*";
        "a reader that cannot say row by row cannot resolve anything"];
    .qunit.assertEquals[(count .qt.qetl.job.stream.delivery.sent;null .qetl.job.continuous.load_cursor`sdt_feed;
        (.qetl.job.stream.delivery.marker`sdt_feed)`to);(0;1b;.qt.qetl.job.stream.delivery.d[3]);
        "nothing sent, the cursor where it was, the page still in doubt"]};

.qt.qetl.job.stream.delivery.test_a_reader_that_throws_publishes_nothing:{[t]
    .qt.qetl.job.stream.delivery.declare enlist[`row_key]!enlist `id;
    .qetl.job.stream.delivery.wire[`sdt_feed;enlist[`present]!enlist {[t;k] '"no rdb"}];
    .qt.qetl.job.stream.delivery.leave_in_doubt[];
    .qunit.assertThrows[{.qetl.job.stream.tick `sdt_feed};::;"no rdb";"the reader's own error"];
    .qunit.assertEquals[count .qt.qetl.job.stream.delivery.sent;0;"and no row is sent on a guess"]};

/ --- the acknowledgement ---------------------------------------------------

/ A plant whose logged count moves by `step` rows per publish.
.qt.qetl.job.stream.delivery.count:0
.qt.qetl.job.stream.delivery.counting:{[step]
    `.qt.qetl.job.stream.delivery.count set 0;
    (` sv .qetl.job.stream.namespace[`sdt_feed],`publish) set {[step;t;rows]
        .qt.qetl.job.stream.delivery.record[t;rows];
        `.qt.qetl.job.stream.delivery.count set .qt.qetl.job.stream.delivery.count+(step*count rows);
        count rows}[step];
    .qetl.job.stream.delivery.wire[`sdt_feed;enlist[`logged]!enlist {[t] .qt.qetl.job.stream.delivery.count}];}

.qt.qetl.job.stream.delivery.test_an_acknowledged_publish_moves_the_cursor:{[t]
    .qt.qetl.job.stream.delivery.declare enlist[`ack]!enlist 1b;
    .qt.qetl.job.stream.delivery.counting[1];
    r:.qetl.job.stream.tick `sdt_feed;
    .qunit.assertEquals[(r`state;.qetl.job.continuous.load_cursor`sdt_feed);(`published;.qt.qetl.job.stream.delivery.d[3]);
        "the plant counted every row, so the page is acknowledged"]};

.qt.qetl.job.stream.delivery.test_a_publish_the_plant_did_not_count_does_not_move_the_cursor:{[t]
    .qt.qetl.job.stream.delivery.declare enlist[`ack]!enlist 1b;
    .qt.qetl.job.stream.delivery.counting[0];
    .qunit.assertThrows[{.qetl.job.stream.tick `sdt_feed};::;
        "tick: sdt_feed's publish of 3 row(s) onto sdt_out was not acknowledged - the tickerplant's logged count went from 0 to 0*";
        "the error says what was sent and what the plant counted"];
    .qunit.assertEquals[(null .qetl.job.continuous.load_cursor`sdt_feed;(.qetl.job.stream.delivery.marker`sdt_feed)`rows);(1b;3);
        "treated as failed: the cursor stays and the page is in doubt"]};

.qt.qetl.job.stream.delivery.test_a_publish_across_the_plants_end_of_day_is_acknowledged:{[t]
    .qt.qetl.job.stream.delivery.declare enlist[`ack]!enlist 1b;
    .qt.qetl.job.stream.delivery.counting[1];
    / mid-day, 1000 rows logged; the publish lands just after the roll, which resets the counter (stplog init)
    `.qt.qetl.job.stream.delivery.count set 1000;
    (` sv .qetl.job.stream.namespace[`sdt_feed],`publish) set {[t;rows]
        .qt.qetl.job.stream.delivery.record[t;rows];
        `.qt.qetl.job.stream.delivery.count set count rows;
        count rows};
    r:.qetl.job.stream.tick `sdt_feed;
    .qunit.assertEquals[(r`state;.qetl.job.continuous.load_cursor`sdt_feed);(`published;.qt.qetl.job.stream.delivery.d[3]);
        "the new day's log counted every row, so the page is acknowledged"]};

.qt.qetl.job.stream.delivery.test_a_reset_count_short_of_the_rows_is_not_acknowledged:{[t]
    .qt.qetl.job.stream.delivery.declare enlist[`ack]!enlist 1b;
    .qt.qetl.job.stream.delivery.counting[1];
    `.qt.qetl.job.stream.delivery.count set 1000;
    (` sv .qetl.job.stream.namespace[`sdt_feed],`publish) set {[t;rows]
        .qt.qetl.job.stream.delivery.record[t;rows];
        `.qt.qetl.job.stream.delivery.count set 1;
        count rows};
    .qunit.assertThrows[{.qetl.job.stream.tick `sdt_feed};::;
        "tick: sdt_feed's publish of 3 row(s) onto sdt_out was not acknowledged - the tickerplant's logged count went from 1000 to 1*";
        "a reset counter holding fewer rows than were sent confirms nothing"]};

.qt.qetl.job.stream.delivery.test_a_new_day_counting_past_yesterday_is_acknowledged:{[t]
    / the plant's day changed during the publish; its new count (2) is not below yesterday's (1)
    .qt.qetl.job.stream.delivery.declare enlist[`ack]!enlist 1b;
    `.qt.qetl.job.stream.delivery.day set 2026.12.19;
    `.qt.qetl.job.stream.delivery.count set 1;
    (` sv .qetl.job.stream.namespace[`sdt_feed],`publish) set {[t;rows]
        .qt.qetl.job.stream.delivery.record[t;rows];
        `.qt.qetl.job.stream.delivery.day set 2026.12.20;
        `.qt.qetl.job.stream.delivery.count set 3;
        count rows};
    .qetl.job.stream.delivery.wire[`sdt_feed;enlist[`logged]!enlist {[t] (.qt.qetl.job.stream.delivery.day;.qt.qetl.job.stream.delivery.count)}];
    r:.qetl.job.stream.tick `sdt_feed;
    .qunit.assertEquals[r`state;`published;"the new day's log holds every row, so the page is acknowledged"]};

.qt.qetl.job.stream.delivery.test_ack_without_a_logged_count_publishes_nothing:{[t]
    .qt.qetl.job.stream.delivery.declare enlist[`ack]!enlist 1b;
    .qunit.assertThrows[{.qetl.job.stream.tick `sdt_feed};::;"*declares poll ack, but its runner wires no logged count*";
        "an acknowledgement asked for and impossible to give is refused"];
    .qunit.assertEquals[count .qt.qetl.job.stream.delivery.sent;0;"before anything is sent"]};

.qt.qetl.job.stream.delivery.test_without_ack_the_logged_count_is_never_asked:{[t]
    .qt.qetl.job.stream.delivery.declare ()!();
    .qetl.job.stream.delivery.wire[`sdt_feed;enlist[`logged]!enlist {[t] '"the plant must not be asked"}];
    r:.qetl.job.stream.tick `sdt_feed;
    .qunit.assertEquals[r`state;`published;"behaviour unchanged when ack is not declared"]};

/ --- a page the publish check holds (#2312) ---------------------------------

/ Whether the feed's check fails every row - the switch a test flips to mend it.
.qt.qetl.job.stream.delivery.holding:1b

.qt.qetl.job.stream.delivery.hold_check:{[x]
    n:$[.qt.qetl.job.stream.delivery.holding; 1; 0];
    ([] check:n#`held; status:n#`bad; detail:n#enlist "held")}

/ The feed, with a check under `hold, wired the way the runner wires it.
.qt.qetl.job.stream.delivery.declare_held:{[]
    .qetl.job.stream.define[`sdt_feed;`procname`subscribe_to`outputs`period`poll`check`on_fail!(
        `sdt_feed1;`symbol$();enlist `sdt_out;0D00:00:01;
        `fetch`normalize`next_cursor!(.qt.qetl.job.stream.delivery.after;{[page] select ts, id, v from page};{[page] last page`ts});
        .qt.qetl.job.stream.delivery.hold_check;`hold)];
    .qetl.job.stream.wire[`sdt_feed;.qt.qetl.job.stream.delivery.record];
    `sdt_feed}

/ A held batch returns normally, so only the tick can keep the cursor from
/ moving past rows that never reached the plant.
.qt.qetl.job.stream.delivery.test_a_page_the_check_holds_keeps_its_cursor_and_leaves_no_doubt:{[t]
    `.qt.qetl.job.stream.delivery.holding set 1b;
    .qt.qetl.job.stream.delivery.declare_held[];
    .qunit.assertThrows[{.qetl.job.stream.tick `sdt_feed};::;"tick: sdt_feed's page was held by its publish check*";
        "a hold is a failed tick, not a published one"];
    .qunit.assertEquals[(count .qt.qetl.job.stream.delivery.sent;null .qetl.job.continuous.load_cursor`sdt_feed;
        .qetl.job.stream.delivery.marker`sdt_feed);(0;1b;::);
        "nothing sent, the cursor where it was, and no marker: a page held whole reached the plant nowhere"];
    `.qt.qetl.job.stream.delivery.holding set 0b;
    .qetl.job.stream.tick `sdt_feed;
    .qunit.assertEquals[(exec id from .qt.qetl.job.stream.delivery.sent;.qetl.job.continuous.load_cursor`sdt_feed);
        (`a`b`c;.qt.qetl.job.stream.delivery.d[3]);"once the check passes, the held page is published and the cursor moves"];
    .qunit.assertEquals[exec sum duplicated from .qetl.stream_health.doubts where job=`sdt_feed;0;
        "and it is not counted possibly duplicated (#3197)"]};

/ A page held while an earlier one is still in doubt keeps that doubt: the
/ earlier page may have landed, and the hold says nothing about it.
.qt.qetl.job.stream.delivery.test_a_held_page_keeps_an_earlier_doubt:{[t]
    .qt.qetl.job.stream.delivery.declare_held[];
    `.qt.qetl.job.stream.delivery.holding set 0b;
    .qt.qetl.job.stream.delivery.leave_in_doubt[];
    .qetl.job.stream.wire[`sdt_feed;.qt.qetl.job.stream.delivery.record];
    `.qt.qetl.job.stream.delivery.holding set 1b;
    .qunit.assertThrows[{.qetl.job.stream.tick `sdt_feed};::;"tick: sdt_feed's page was held by its publish check*";
        "the second tick is held"];
    `.qt.qetl.job.stream.delivery.holding set 0b;
    .qunit.assertEquals[(.qetl.job.stream.delivery.marker`sdt_feed)`to;.qt.qetl.job.stream.delivery.d[3];
        "the earlier page's marker is still there"]};

/ --- a page `drop withholds whole (#3337) -----------------------------------

/ A check that throws while `holding` is set, as one whose limits file is not loaded.
.qt.qetl.job.stream.delivery.throwing_check:{[x]
    if[.qt.qetl.job.stream.delivery.holding; '"limits file not loaded"];
    ([] check:`symbol$(); status:`symbol$(); detail:())}

/ The feed under `drop, with the check `chk`.
.qt.qetl.job.stream.delivery.declare_drop:{[chk]
    .qetl.job.stream.define[`sdt_feed;`procname`subscribe_to`outputs`period`poll`check`on_fail!(
        `sdt_feed1;`symbol$();enlist `sdt_out;0D00:00:01;
        `fetch`normalize`next_cursor!(.qt.qetl.job.stream.delivery.after;{[page] select ts, id, v from page};{[page] last page`ts});
        chk;`drop)];
    .qetl.job.stream.wire[`sdt_feed;.qt.qetl.job.stream.delivery.record];
    `sdt_feed}

/ A check that throws withholds the page whole under `drop too: saving the cursor
/ past it would lose rows nobody chose to drop.
.qt.qetl.job.stream.delivery.test_a_page_drop_withholds_whole_keeps_its_cursor:{[t]
    `.qt.qetl.job.stream.delivery.holding set 1b;
    .qt.qetl.job.stream.delivery.declare_drop .qt.qetl.job.stream.delivery.throwing_check;
    .qunit.assertThrows[{.qetl.job.stream.tick `sdt_feed};::;"tick: sdt_feed's page was held by its publish check*";
        "a page withheld whole is a failed tick, not a published one"];
    .qunit.assertEquals[(count .qt.qetl.job.stream.delivery.sent;null .qetl.job.continuous.load_cursor`sdt_feed);(0;1b);
        "nothing sent and the cursor where it was"];
    `.qt.qetl.job.stream.delivery.holding set 0b;
    r:.qetl.job.stream.tick `sdt_feed;
    .qunit.assertEquals[(r`rows;exec id from .qt.qetl.job.stream.delivery.sent);(3;`a`b`c);
        "once the check works, the page is published"]};

/ Only the last withhold of a tick was judged: a check that threw on the first table, then named a row of the second, had
/ the cursor saved past the first table's rows. Held as `hold holds a page of several tables: the cursor stays, and the
/ marker with it, as the second table's rows did land and are sent again with the page.
.qt.qetl.job.stream.delivery.test_a_table_withheld_whole_holds_the_page_whatever_the_next_one_does:{[t]
    `.qt.qetl.job.stream.delivery.holding set 1b;
    .qetl.job.stream.define[`sdt_feed;`procname`subscribe_to`outputs`period`poll`check`on_fail!(
        `sdt_feed1;`symbol$();`sdt_out`sdt_out2;0D00:00:01;
        `fetch`normalize`next_cursor!(.qt.qetl.job.stream.delivery.after;{[page] `sdt_out`sdt_out2!(select ts, id, v from page;select ts, id, w:v from page)};{[page] last page`ts});
        {[x] if[(`v in cols x) and .qt.qetl.job.stream.delivery.holding; '"limits file not loaded"];
            $[`w in cols x; ([] check:enlist `bad; status:enlist `bad; detail:enlist "bad"; row:enlist 1); ([] check:`symbol$(); status:`symbol$(); detail:())]};
        `drop)];
    `.qt.qetl.job.stream.delivery.two set ();
    .qetl.job.stream.wire[`sdt_feed;{[t;x] `.qt.qetl.job.stream.delivery.two set .qt.qetl.job.stream.delivery.two,enlist (t;count x); count x}];
    .qunit.assertThrows[{.qetl.job.stream.tick `sdt_feed};::;"tick: sdt_feed's page was held by its publish check*";"the first table was withheld whole"];
    .qunit.assertEquals[(null .qetl.job.continuous.load_cursor`sdt_feed;.qt.qetl.job.stream.delivery.two);(1b;enlist (`sdt_out2;2));"the cursor stays, though the second table went"];
    .qunit.assertEquals[(.qetl.job.stream.delivery.marker`sdt_feed)`to;.qt.qetl.job.stream.delivery.d[3];"and the page is in doubt: part of it landed"];
    `.qt.qetl.job.stream.delivery.holding set 0b;
    `.qt.qetl.job.stream.delivery.two set ();
    r:.qetl.job.stream.tick `sdt_feed;
    .qunit.assertEquals[(r`rows;.qt.qetl.job.stream.delivery.two);(5;((`sdt_out;3);(`sdt_out2;2)));"once the check works the page is sent whole"]};
.qt.qetl.job.stream.delivery.two:()

/ A `drop check that names a row withholds just that row - the job's declared
/ loss - and the tick reports the rows it sent.
.qt.qetl.job.stream.delivery.test_a_row_drop_withholds_is_not_counted_published:{[t]
    .qt.qetl.job.stream.delivery.declare_drop {[x] ([] check:enlist `bad; status:enlist `bad; detail:enlist "bad"; row:enlist 1)};
    r:.qetl.job.stream.tick `sdt_feed;
    .qunit.assertEquals[(r`rows;exec id from .qt.qetl.job.stream.delivery.sent;.qetl.job.continuous.load_cursor`sdt_feed);
        (2;`a`c;.qt.qetl.job.stream.delivery.d[3]);"two rows sent, the cursor moves past the dropped one"]};

/ --- what define and wire refuse -------------------------------------------

.qt.qetl.job.stream.delivery.test_define_refuses_a_row_key_with_time:{[t]
    .qunit.assertThrows[.qt.qetl.job.stream.delivery.declare;enlist[`row_key]!enlist `ts`time;
        "define: sdt_feed's poll row_key includes time*";"the plant stamps its own time"]};

.qt.qetl.job.stream.delivery.test_define_refuses_a_row_key_that_is_not_symbols:{[t]
    .qunit.assertThrows[.qt.qetl.job.stream.delivery.declare;enlist[`row_key]!enlist "id";
        "define: sdt_feed's poll row_key must be a symbol or symbols*";"a string is not a column name"]};

.qt.qetl.job.stream.delivery.test_define_refuses_a_row_key_the_plant_table_lacks:{[t]
    .qunit.assertThrows[{.qetl.job.stream.define[`sdt_feed;`procname`subscribe_to`outputs`period`poll!(
            `sdt_feed1;`symbol$();enlist `mkt_orderbook;0D00:00:01;
            `fetch`normalize`next_cursor`row_key!(.qt.qetl.job.stream.delivery.after;{[p] p};{[p] last p`ts};`nosuch))]};::;
        "define: sdt_feed's poll row_key nosuch is not in the columns of mkt_orderbook";
        "a key the published table cannot hold can never match"]};

.qt.qetl.job.stream.delivery.test_define_refuses_an_ack_that_is_not_a_boolean:{[t]
    .qunit.assertThrows[.qt.qetl.job.stream.delivery.declare;enlist[`ack]!enlist 1;
        "define: sdt_feed's poll ack must be a boolean*";"1b, not 1"]};

.qt.qetl.job.stream.delivery.test_wire_refuses_a_hook_it_does_not_know:{[t]
    .qunit.assertThrows[{.qetl.job.stream.delivery.wire[`sdt_feed;enlist[`confirm]!enlist {x}]};::;
        "delivery.wire: sdt_feed declares confirm, which a delivery hook set does not take - the keys are *";"named"]};

/ #3261: last_range was a symbol built from each page's cursors, so every in-doubt page interned one for the life of
/ the process. It is text, as last_error is (#3197).
.qt.qetl.job.stream.delivery.test_the_last_in_doubt_range_is_text_not_a_symbol:{[t]
    .qetl.stream_health.record_doubt[`sdt_range;0b;5;`from`to!(2026.10.09D10:00:00;2026.10.09D10:00:01)];
    r:(.qetl.stream_health.doubts_of`sdt_range)`last_range;
    delete from `.qetl.stream_health.doubts where job=`sdt_range;
    .qunit.assertEquals[r;"2026.10.09D10:00:00.000000000 -> 2026.10.09D10:00:01.000000000";"the range, as a string"]};
