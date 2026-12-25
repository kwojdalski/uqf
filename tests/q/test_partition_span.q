/ test_partition_span.q - the date partitions a window can be read from (.qetl.io.partition_span, #3550).
/ .
/ The helper, then every source that sends it: the same rows as the blanket day either side it replaced, on a synthetic HDB with
/ rows on both sides of a roll, under UTC midnight and under a shifted roll; and the partitions a real on-disk HDB written under
/ a shifted calendar holds.

system "l scripts/jobs/attached_lib.q";

.qt.qetl.io.partition_span.roll22:"off=-7200000000000,adj=0"
.qt.qetl.io.partition_span.ny17:"off=",string[`long$neg 0D07:00],",adj=",string[`long$neg 0D05:00],",zone=America/New_York"

/ Run f[x] with the calendar `cal` in force (or none, ""), UTC midnight put back whatever happens.
.qt.qetl.io.partition_span.under:{[cal;f;x]
    .qetl.io.use_calendar cal;
    r:@[{(1b;x[y])}[f];x;{(0b;x)}];
    .qetl.io.use_calendar "";
    if[not first r; 'last r];
    last r}

/ --- the span a window maps to ----------------------------------------------------------------------------------------

.qt.qetl.io.partition_span.test_a_window_inside_one_day_maps_to_one_date:{[t]
    .qunit.assertEquals[.qetl.io.partition_span[2026.01.02D10:00;2026.01.02D11:00];2026.01.02 2026.01.02;"one date"]};

.qt.qetl.io.partition_span.test_an_exclusive_end_on_a_roll_does_not_reach_the_next_date:{[t]
    .qunit.assertEquals[.qetl.io.partition_span[2026.01.02D10:00;2026.01.03D00:00];2026.01.02 2026.01.02;"the roll itself is not in [lo;hi)"];
    .qunit.assertEquals[.qetl.io.partition_span[2026.01.02D10:00;2026.01.03D00:00:00.000000001];2026.01.02 2026.01.03;"one nanosecond later it is"]};

.qt.qetl.io.partition_span.test_a_shifted_roll_files_an_instant_by_the_calendar_not_utc:{[t]
    f:{[] (.qetl.io.partition_span[2026.03.10D22:30;2026.03.10D22:31];
        .qetl.io.partition_span[2026.03.10D21:58;2026.03.10D21:59];
        .qetl.io.partition_span[2026.03.10D21:59;2026.03.10D22:00];
        .qetl.io.partition_span[2026.03.10D21:59;2026.03.10D22:01])};
    r:.qt.qetl.io.partition_span.under[.qt.qetl.io.partition_span.roll22;f;::];
    .qunit.assertEquals[r 0;2026.03.11 2026.03.11;"22:30 UTC on the 10th is the 11th"];
    .qunit.assertEquals[r 1;2026.03.10 2026.03.10;"21:59 is still the 10th"];
    .qunit.assertEquals[r 2;2026.03.10 2026.03.10;"a window ending exactly at the roll stays before it"];
    .qunit.assertEquals[r 3;2026.03.10 2026.03.11;"and one that crosses it takes both"];
    .qunit.assertEquals[.qetl.io.partition_span[2026.03.10D22:30;2026.03.10D22:31];2026.03.10 2026.03.10;"UTC again once the calendar is put back"]};

.qt.qetl.io.partition_span.test_a_roll_that_moves_with_daylight_saving_is_followed:{[t]
    f:{[] (.qetl.io.partition_span[2026.07.15D20:30;2026.07.15D21:30];
        .qetl.io.partition_span[2026.01.15D21:30;2026.01.15D22:30];
        .qetl.io.partition_span[2026.07.15D21:00;2026.07.15D21:01];
        .qetl.io.partition_span[2026.01.15D21:00;2026.01.15D21:01];
        .qetl.io.partition_span[2026.03.08D21:30;2026.03.08D22:30];
        .qetl.io.partition_span[2026.11.01D20:30;2026.11.01D22:30])};
    r:.qt.qetl.io.partition_span.under[.qt.qetl.io.partition_span.ny17;f;::];
    .qunit.assertEquals[r 0;2026.07.15 2026.07.16;"July rolls at 21:00 UTC (EDT)"];
    .qunit.assertEquals[r 1;2026.01.15 2026.01.16;"January rolls at 22:00 UTC (EST)"];
    .qunit.assertEquals[r 2;2026.07.16 2026.07.16;"21:00 UTC in July is the roll: the next date"];
    .qunit.assertEquals[r 3;2026.01.15 2026.01.15;"and in January it is an hour before it"];
    .qunit.assertEquals[r 4;2026.03.08 2026.03.09;"the roll on the day the clocks change"];
    .qunit.assertEquals[r 5;2026.11.01 2026.11.02;"and on the day they change back"]};

.qt.qetl.io.partition_span.test_an_empty_or_inverted_window_reads_no_partition_not_all:{[t]
    sample:2026.01.01+til 30;
    wins:((2026.01.02D10:00;2026.01.02D10:00);(2026.01.02D11:00;2026.01.02D10:00);(2026.01.05D00:00;2026.01.02D00:00));
    spans:{[wins;i] .qetl.io.partition_span[wins[i] 0;wins[i] 1]}[wins] each til 3;
    .qunit.assertEquals[distinct spans;enlist (0Wd;-0Wd);"the same pair for every empty window"];
    .qunit.assertFalse[any sample within first spans;"no date is within it"];
    .qt.qetl.io.partition_span.set_table[`pspan_t;([] date:2026.01.02 2026.01.03; time:2026.01.02D10:00 2026.01.03D10:00)];
    .qunit.assertEquals[count .qetl.io.hdb_dates[`pspan_t;`time;2026.01.02D10:00;2026.01.02D10:00;first spans];0;"hdb_dates keeps no date of an empty window"];
    .qt.qetl.io.partition_span.drop_table[`pspan_t]};

.qt.qetl.io.partition_span.test_an_empty_window_reads_no_rows_from_a_source:{[t]
    had:.qt.qetl.io.partition_span.stash `executions;
    `executions set update date:`date$source_time from .qpipe.source.hdb_executions.fixture[];
    h:{[msg] value msg};
    r:@[{.qpipe.source.hdb_executions.query[x;2026.10.09D10:00;2026.10.09D10:00]};h;{[e] e}];
    .qt.qetl.io.partition_span.restore[`executions;had];
    .qunit.assertEquals[count r;0;"a zero-width window reads nothing, and not every partition"]};

.qt.qetl.io.partition_span.test_null_infinite_and_ill_typed_bounds_are_refused:{[t]
    lo:2026.01.02D10:00;
    m:"partition_span: a window needs two finite bounds - an unbounded read is refused";
    {[m;a] .qunit.assertThrows[{.qetl.io.partition_span[x 0;x 1]};a;m;"refused with the message, not widened"]}[m] each ((0Np;lo);(lo;0Np);(-0Wp;lo);(lo;0Wp));
    .qunit.assertThrows[{.qetl.io.partition_span[x 0;x 1]};(2026.01.02;lo);"partition_span: the bounds are timestamps";"a date is not a bound"]};

.qt.qetl.io.partition_span.test_a_multi_day_window_is_contiguous_and_missing_partitions_are_harmless:{[t]
    s:.qetl.io.partition_span[2026.01.02D10:00;2026.01.07D10:00];
    .qunit.assertEquals[s;2026.01.02 2026.01.07;"first to last day"];
    / a weekend and a holiday absent from the HDB: the dates it holds within the span are those it has
    held:2026.01.01 2026.01.02 2026.01.05 2026.01.06 2026.01.07 2026.01.08;
    .qunit.assertEquals[held where held within s;2026.01.02 2026.01.05 2026.01.06 2026.01.07;"no error, no row from a partition that is not there"]};

.qt.qetl.io.partition_span.test_a_widened_reader_resolves_partitions_from_its_widened_bounds:{[t]
    / a reader that looks back (reads [range_from - reach; range_to)) resolves from what it sends
    anchor:2026.01.05D00:10;
    reach:0D01:00;
    .qunit.assertEquals[first .qetl.io.partition_span[anchor-reach;anchor+0D01];`date$anchor-reach;"the look-back's first day is the first date"];
    .qunit.assertTrue[(first .qetl.io.partition_span[anchor-reach;anchor+0D01])<first .qetl.io.partition_span[anchor;anchor+0D01];"earlier than the unwidened window's"]};

/ --- the neighbors: kept only when their own range reaches into the window ----------------------------------------------

/ A table held in the root for a test of hdb_dates (a partitioned select's `date` column, in memory).
.qt.qetl.io.partition_span.set_table:{[name;t] name set t}

/ A global a test sets, put back as it was (or removed) so no other suite sees it.
.qt.qetl.io.partition_span.stash:{[name] $[name in key `.; (1b;get name); (0b;::)]}
.qt.qetl.io.partition_span.restore:{[name;had] $[first had; name set last had; ![`.;();0b;enlist name]]}
.qt.qetl.io.partition_span.drop_table:{[name] ![`.;();0b;enlist name]}

/ A table of three dates, each holding one `time`: the middle date's is the window's; the others' are `before` and `after`.
.qt.qetl.io.partition_span.three:{[before;after] ([] date:2026.01.01 2026.01.02 2026.01.03; time:(before;2026.01.02D12:00;after))}

.qt.qetl.io.partition_span.dates_of:{[t;lo;hi]
    .qt.qetl.io.partition_span.set_table[`pspan_t;t];
    r:.qetl.io.hdb_dates[`pspan_t;`time;lo;hi;.qetl.io.partition_span[lo;hi]];
    .qt.qetl.io.partition_span.drop_table[`pspan_t];
    r}

.qt.qetl.io.partition_span.test_a_window_inside_one_day_reads_one_partition_when_the_neighbors_are_outside:{[t]
    d:.qt.qetl.io.partition_span.dates_of[.qt.qetl.io.partition_span.three[2026.01.01D23:59:59;2026.01.03D00:00:01];2026.01.02D10:00;2026.01.02D13:00];
    .qunit.assertEquals[d;enlist 2026.01.02;"neither neighbor reaches into the window: one date, where the blanket day read three"]};

.qt.qetl.io.partition_span.test_a_lower_bound_crossing_adds_the_previous_partition_once:{[t]
    / the previous date holds a row the venue stamped inside the window (the plant filed it a day early: a negative lag)
    d:.qt.qetl.io.partition_span.dates_of[.qt.qetl.io.partition_span.three[2026.01.02D10:30;2026.01.03D00:00:01];2026.01.02D10:00;2026.01.02D13:00];
    .qunit.assertEquals[d;2026.01.01 2026.01.02;"the previous partition, exactly once"]};

.qt.qetl.io.partition_span.test_an_upper_bound_crossing_adds_the_next_partition_once:{[t]
    / the next date holds a row the venue stamped inside the window (the plant filed it later: a positive lag)
    d:.qt.qetl.io.partition_span.dates_of[.qt.qetl.io.partition_span.three[2026.01.01D23:59:59;2026.01.02D12:30];2026.01.02D10:00;2026.01.02D13:00];
    .qunit.assertEquals[d;2026.01.02 2026.01.03;"the next partition, exactly once"];
    both:.qt.qetl.io.partition_span.dates_of[.qt.qetl.io.partition_span.three[2026.01.02D10:30;2026.01.02D12:30];2026.01.02D10:00;2026.01.02D13:00];
    .qunit.assertEquals[both;2026.01.01 2026.01.02 2026.01.03;"and both together, each once"]};

.qt.qetl.io.partition_span.test_a_row_just_inside_the_window_keeps_a_neighbor_and_just_outside_drops_it:{[t]
    lo:2026.01.02D10:00;
    hi:2026.01.02D13:00;
    f:{[lo;hi;before;after] count .qt.qetl.io.partition_span.dates_of[.qt.qetl.io.partition_span.three[before;after];lo;hi]};
    .qunit.assertEquals[f[lo;hi;lo;2026.01.03D00:00];2;"a previous-day row exactly at lo is in the window: its date and the interior"];
    .qunit.assertEquals[f[lo;hi;lo-1;2026.01.03D00:00];1;"a nanosecond before lo it is not: the interior alone"];
    .qunit.assertEquals[f[lo;hi;2026.01.01D00:00;hi-1];2;"a next-day row at hi-1 is in the window: read"];
    .qunit.assertEquals[f[lo;hi;2026.01.01D00:00;hi];1;"and at hi, the exclusive end, it is not"]};

.qt.qetl.io.partition_span.test_nulls_and_a_table_absent_from_a_partition_keep_no_neighbor:{[t]
    t1:([] date:2026.01.01 2026.01.01 2026.01.02 2026.01.03; time:(0Np;0Np;2026.01.02D12:00;0Np));
    .qunit.assertEquals[.qt.qetl.io.partition_span.dates_of[t1;2026.01.02D10:00;2026.01.02D13:00];enlist 2026.01.02;"a neighbor of null filter values holds no matching row"];
    / the neighbors hold no row at all: the table is absent there
    t2:([] date:enlist 2026.01.02; time:enlist 2026.01.02D12:00);
    .qunit.assertEquals[.qt.qetl.io.partition_span.dates_of[t2;2026.01.02D10:00;2026.01.02D13:00];enlist 2026.01.02;"no row in a neighbor, no neighbor"];
    / and a table the HDB does not hold: the interior is kept for the query to answer as it would
    .qunit.assertEquals[.qetl.io.hdb_dates[`nosuchtable;`time;2026.01.02D10:00;2026.01.02D13:00;2026.01.02 2026.01.02];enlist 2026.01.02;"trapped, not thrown"]};

.qt.qetl.io.partition_span.test_the_interior_of_a_multi_day_window_is_always_kept:{[t]
    t1:([] date:2026.01.01+til 6; time:2026.01.01D00:00:00+0D01*til 6);
    .qt.qetl.io.partition_span.set_table[`pspan_t;t1];
    r:.qetl.io.hdb_dates[`pspan_t;`time;2026.01.02D10:00;2026.01.05D10:00;.qetl.io.partition_span[2026.01.02D10:00;2026.01.05D10:00]];
    .qt.qetl.io.partition_span.drop_table[`pspan_t];
    .qunit.assertEquals[r;2026.01.02 2026.01.03 2026.01.04 2026.01.05;"every date the span names, though midnight rows are before lo; neighbors out"]};

.qt.qetl.io.partition_span.test_a_lag_beyond_one_day_is_not_found:{[t]
    / the limit the blanket day shared: a row two partitions from where its filter time puts it
    t1:([] date:2026.01.04; time:enlist 2026.01.02D11:00);
    .qunit.assertEquals[.qt.qetl.io.partition_span.dates_of[t1;2026.01.02D10:00;2026.01.02D13:00];enlist 2026.01.02;"not in the span or a neighbor: not read"]};

.qt.qetl.io.partition_span.test_a_trace_still_shows_the_window_and_the_span:{[t]
    orig:.qetl.query.run;
    `.qetl.query.run set {[spec;f] `.qt.qetl.io.partition_span.spec set spec; 0};
    .qetl.source.ipc_span[{[m] 0};{[a;b;s;p] 0};2026.01.02D10:00;2026.01.02D11:00];
    `.qetl.query.run set orig;
    sh:.qt.qetl.io.partition_span.spec`shown;
    .qunit.assertEquals[sh;`range_from`range_to`span!(2026.01.02D10:00;2026.01.02D11:00;2026.01.02 2026.01.02);"range_from and range_to are logged, and so is the span"];
    .qunit.assertEquals[3#.qt.qetl.io.partition_span.spec`args;(2026.01.02D10:00;2026.01.02D11:00;2026.01.02 2026.01.02);"the HDB is sent the dates as an argument"];
    .qunit.assertTrue[100h=type last .qt.qetl.io.partition_span.spec`args;"and the pruning lambda, which names nothing of this tree's"]};

.qt.qetl.io.partition_span.test_a_logged_query_renders_with_the_pruning_lambda_among_its_arguments:{[t]
    .qetl.log.queries 1b;
    r:@[{(1b;.qt.support.captured_log[0b;x])};{.qetl.source.ipc_span[{value x};{[a;b;s;p] ([] x:s)};2026.01.02D10:00;2026.01.02D11:00]};{[e] (0b;e)}];
    .qetl.log.queries 0b;
    .qunit.assertTrue[first r;"the line is logged, not thrown over a lambda argument"];
    .qunit.assertEquals[count last r;1;"one line"]};

.qt.qetl.io.partition_span.test_the_pruning_lambda_names_no_global_of_this_tree:{[t]
    / it is sent to an HDB that runs plain q: nothing of .qetl may appear in its text, nor in the lambda it builds inside
    txt:string .qetl.io.hdb_dates;
    .qunit.assertFalse[any txt like "*.qetl*";"a self-contained lambda"]};

/ --- every row just inside the window is read, whatever the lag -----------------------------------------------------------

.qt.qetl.io.partition_span.test_rows_filed_a_day_either_side_of_their_filter_time_are_read:{[t]
    lo:2026.01.02D00:10;
    hi:2026.01.02D23:50;
    row:{[st;d;id] `date`source_time`sym`venue`fill_id`size`price!(d;st;`EURUSD;`a;id;1f;1f)};
    / f1: stamped late in the window, filed a day on (positive lag a day); f2: stamped early, filed the day before (negative lag);
    / f3: stamped in the window and filed with it; f4: stamped outside the window, filed inside it (not a match)
    tbl:(row[hi-1;2026.01.03;`f1];row[lo;2026.01.01;`f2];row[2026.01.02D12:00;2026.01.02;`f3];row[2026.01.03D12:00;2026.01.02;`f4]);
    had:.qt.qetl.io.partition_span.stash `executions;
    `executions set tbl;
    r:.qpipe.source.hdb_executions.query[{[m] value m};lo;hi];
    .qt.qetl.io.partition_span.restore[`executions;had];
    .qunit.assertEquals[asc r`fill_id;`f1`f2`f3;"the rows are the window's, from the dates either side that hold them"]};

/ --- every sending source: the rows the blanket day returned ------------------------------------------------------------

/ The blanket buffer these sources sent before: every date from a day before the window's UTC dates to a day after (hdb_dates' stand-in).
.qt.qetl.io.partition_span.blanket:{[tbl;col;lo;hi;span] d:(-1 1)+`date$(lo;hi-1); d[0]+til 1+d[1]-d 0}

/ Shift every timestamp of a source's fixture so its median row is `lead` after `roll`, and file each row under the date the calendar
/ in force gives its plant time: `time where the table has one, else source_time with a lag of -30s, 0 and +30s in turn (the plant stamps before, with and after the venue).
.qt.qetl.io.partition_span.hdb_table:{[name;roll;lead]
    fx:(.qetl.source.def name)[`fixture][];
    / a source with a supporting input answers a dictionary of tables: its primary one is the table it reads
    fx:$[99h=type fx; fx (.qetl.source.def name)`table_name; fx];
    tc:(.qetl.source.def name)`time_column;
    mid:(asc fx tc) (count fx) div 2;
    d:(roll+lead)-mid;
    shift:{[d;t;c] ![t;();0b;enlist[c]!enlist (+;c;d)]}[d];
    fx:shift/[fx;cols[fx] where 12h=type each value flip fx];
    fx:$[`time in cols fx; fx; update time:source_time+0D00:00:30*-1 0 1 (til count fx) mod 3 from fx];
    update date:.qetl.io.scoped_day_of time from fx}

/ The source, and the table its query reads on the HDB.
.qt.qetl.io.partition_span.cases:`hdb_crypto_book`hdb_executions`hdb_flow_segment_stats`hdb_ended_orders`hdb_order_stamps`hdb_order_events`hdb_orders`upstream_trades`hdb_dropcopy_message!`crypto_book`executions`flow_segment`order_lifecycle`order_events`order_events`orders`trade`kafka_message

/ A source's query over each window, against a stand-in HDB handle.
.qt.qetl.io.partition_span.read_all:{[q;wins] {[q;w] q[{[m] value m};w 0;w 1]}[q] each wins}

.qt.qetl.io.partition_span.rows_of:{[r] $[99h=type r; sum count each r; count r]}

/ What a source reads over a window split at the roll, with the helper and with the blanket day it replaced.
/ @return name, whether they are the same rows, the rows read in each window, and the dates the rows are filed under
.qt.qetl.io.partition_span.compare:{[name;roll]
    tn:.qt.qetl.io.partition_span.cases name;
    tbl:.qt.qetl.io.partition_span.hdb_table[name;roll;0D00:00:00];
    had:.qt.qetl.io.partition_span.stash tn;
    tn set tbl;
    tc:(.qetl.source.def name)`time_column;
    lo:(min tbl tc)-0D00:01;
    hi:1+max tbl tc;
    wins:((lo;hi);(lo;roll);(roll;hi));
    q:(.qetl.source.def name)`query;
    now:@[.qt.qetl.io.partition_span.read_all[q;];wins;{`threw,enlist x}];
    saved:.qetl.io.hdb_dates;
    `.qetl.io.hdb_dates set .qt.qetl.io.partition_span.blanket;
    then:@[.qt.qetl.io.partition_span.read_all[q;];wins;{`threw,enlist x}];
    `.qetl.io.hdb_dates set saved;
    .qt.qetl.io.partition_span.restore[tn;had];
    `name`same`rows`dates!(name;now~then;.qt.qetl.io.partition_span.rows_of each now;count distinct tbl`date)}

.qt.qetl.io.partition_span.check_all:{[roll]
    c:.qt.qetl.io.partition_span.compare[;roll] each key .qt.qetl.io.partition_span.cases;
    t:c;
    .qunit.assertEquals[t`same;(count t)#1b;"every source reads the rows the blanket day read"];
    .qunit.assertTrue[all 0<first each t`rows;"and each read is not empty, so the comparison says something"];
    / rows on both sides of the roll; one fixture stamps every row alike, so it has one side only
    .qunit.assertEquals[t[`name] where 1=t`dates;enlist `hdb_ended_orders;"rows are filed on both sides of the roll"];
    / a source with a supporting input also answers its look-back, so only the others split into halves that sum
    single:t where not t[`name] in `hdb_order_events`hdb_orders;
    .qunit.assertEquals[single[`rows][;0];single[`rows][;1]+single[`rows][;2];"the halves hold the whole window's rows: nothing lost at the roll"]};

.qt.qetl.io.partition_span.test_every_source_reads_the_same_rows_as_the_blanket_day_at_a_utc_roll:{[t]
    .qt.qetl.io.partition_span.check_all[2026.10.10D00:00]};

.qt.qetl.io.partition_span.test_every_source_reads_the_same_rows_as_the_blanket_day_at_a_shifted_roll:{[t]
    .qt.qetl.io.partition_span.under[.qt.qetl.io.partition_span.roll22;{.qt.qetl.io.partition_span.check_all[2026.10.09D22:00]};::]};

.qt.qetl.io.partition_span.test_the_bars_of_the_fills_are_the_same_either_way:{[t]
    / downstream of the source: the bars the hdb_exec_bars transform cuts from what each read returns
    roll:2026.10.10D00:00;
    tbl:.qt.qetl.io.partition_span.hdb_table[`hdb_executions;roll;0D00:00:15];
    had:.qt.qetl.io.partition_span.stash `executions;
    `executions set tbl;
    lo:(min tbl`source_time)-0D00:01;
    hi:1+max tbl`source_time;
    bars:{[lo;hi] r:.qpipe.source.hdb_executions.query[{[m] value m};lo;hi];
        .qetl.transform.apply[`hdb_exec_bars;enlist[`executions]!enlist r]};
    now:bars[lo;hi];
    saved:.qetl.io.hdb_dates;
    `.qetl.io.hdb_dates set .qt.qetl.io.partition_span.blanket;
    then:@[bars[lo;];hi;{`threw,enlist x}];
    `.qetl.io.hdb_dates set saved;
    .qt.qetl.io.partition_span.restore[`executions;had];
    .qunit.assertTrue[0<count now;"there are bars"];
    .qunit.assertEquals[now;then;"the same bars, column for column"]};

/ --- the partitions a real HDB written under a shifted calendar holds --------------------------------------------------------

/ Every ten minutes from `start` for `n` days, written through the scoped writer under `cal`; returns the root.
.qt.qetl.io.partition_span.disk:{[cal;start;n]
    root:`$":",first system"mktemp -d";
    bounds:`max_date`deadline`destination`calendar!(2026.12.01;2099.01.01D00:00:00.000000000;`dest_test;cal);
    m:.qetl.io.hdb_scoped[root;`time;bounds];
    ts:start+0D00:10*til n*144;
    b:([] time:ts; sym:(count ts)#`EURUSD; notional:(count ts)#1f);
    .[{[m;b] m[`write][`iodeals;b]};(m;b);{[e] .qetl.io.use_calendar ""; 'e}];
    .qetl.io.use_calendar "";
    `.qetl.io.touched set 0#.qetl.io.touched;
    root}

/ The dates of a table's partitions that hold a row with time in [lo;hi), read from the files.
.qt.qetl.io.partition_span.disk_dates:{[root;lo;hi]
    ds:"D"$string key root;
    ds:asc ds where not null ds;
    t:{[root;d] get hsym `$(string root),"/",string[d],"/iodeals/time"}[root] each ds;
    ds where {[lo;hi;t] any (t>=lo) and t<hi}[lo;hi] each t}

.qt.qetl.io.partition_span.disk_windows:{[cal;start;n]
    root:.qt.qetl.io.partition_span.disk[cal;start;n];
    held:"D"$string key root;
    held:asc held where not null held;
    starts:start+0D01*til n;
    wins:raze {[s] s+0D00:00 0D00:30 0D17:00 0D21:00 0D21:30 0D22:00 0D23:30}'[starts];
    res:{[cal;root;held;lo]
        hi:lo+0D01;
        got:.qt.qetl.io.partition_span.under[cal;{[w] .qetl.io.partition_span[w 0;w 1]};(lo;hi)];
        rows:.qt.qetl.io.partition_span.disk_dates[root;lo;hi];
        (held where held within got;rows)}[cal;root;held] each wins;
    res}

.qt.qetl.io.partition_span.test_a_22_00_utc_roll_resolves_the_partitions_a_written_hdb_holds:{[t]
    r:.qt.qetl.io.partition_span.disk_windows[.qt.qetl.io.partition_span.roll22;2026.03.05D00:00;5];
    .qunit.assertEquals[count each r;(count r)#2;"each window yields its resolved and its on-disk partitions"];
    .qunit.assertEquals[r[;0];r[;1];"the span names exactly the partitions that hold the window's rows, on every window"];
    .qunit.assertTrue[any 1<count each r[;0];"including windows over a roll, which take two"]};

.qt.qetl.io.partition_span.test_a_new_york_17_00_roll_resolves_the_partitions_a_written_hdb_holds_across_dst:{[t]
    / the clocks change on 2026.03.08 and 2026.11.01; the roll moves an hour with them
    spring:.qt.qetl.io.partition_span.disk_windows[.qt.qetl.io.partition_span.ny17;2026.03.06D00:00;5];
    autumn:.qt.qetl.io.partition_span.disk_windows[.qt.qetl.io.partition_span.ny17;2026.10.30D00:00;5];
    .qunit.assertEquals[spring[;0];spring[;1];"the roll of the day the clocks go forward"];
    .qunit.assertEquals[autumn[;0];autumn[;1];"and of the day they go back"];
    .qunit.assertTrue[any 1<count each spring[;0];"windows over a roll take two partitions"]};

.qt.qetl.io.partition_span.test_the_local_and_ipc_paths_read_the_same_rows_from_a_written_hdb:{[t]
    / the local transport reads the files (a day either side, its own declared buffer); the IPC path reads the dates the helper
    / maps and prunes: over the window that crosses the shifted roll, the same rows
    root:.qt.qetl.io.partition_span.disk[.qt.qetl.io.partition_span.roll22;2026.03.05D00:00;3];
    lo:2026.03.06D21:30;
    hi:2026.03.06D22:30;
    local:.qetl.source.local_read[root;`table`columns`time`date_skew!(`iodeals;enlist `time;`time;1);lo;hi];
    ts:2026.03.05D00:00+0D00:10*til 3*144;
    mem:.qt.qetl.io.partition_span.under[.qt.qetl.io.partition_span.roll22;{[ts] update date:.qetl.io.scoped_day_of time from ([] time:ts)};ts];
    `iodeals set mem;
    f:{[from_ts;to_ts;span;prune] ds:prune[`iodeals;`time;from_ts;to_ts;span]; `time xasc select time from iodeals where date in ds, time>=from_ts, time<to_ts};
    ipc:.qt.qetl.io.partition_span.under[.qt.qetl.io.partition_span.roll22;{[w] .qetl.source.ipc_span[{[m] value m};w 0;w 1;w 2]};(f;lo;hi)];
    ![`.;();0b;enlist `iodeals];
    .qunit.assertEquals[count local;6;"six ten-minute rows in the hour"];
    .qunit.assertEquals[ipc`time;local`time;"the same rows whichever transport serves them"]};

/ --- a neighbor partition that cannot be read fails the window; it is never dropped as empty ----------------------------------

/ hdb_dates over a real HDB of three dates, in a q of its own (it loads the HDB), after `damage` has run there: the dates it kept, or the error's text.
.qt.qetl.io.partition_span.on_disk:{[damage]
    d:first system "mktemp -d";
    (hsym `$d,"/t.q") 0: (
        "\\l src/init.q"; "\\l src/etl/init.q"; "d:\"",d,"/hdb\"; r:hsym `$d;";
        "mk:{[r;dt;st] (` sv r,(`$string dt),`orders,`) set .Q.en[r] ([] time:count[st]#dt+0D12; source_time:st; sym:count[st]#`A)};";
        "mk[r;2026.01.01;2026.01.01D10 2026.01.01D11]; mk[r;2026.01.02;2026.01.01D23:59:59 2026.01.02D10]; mk[r;2026.01.03;enlist 2026.01.03D10];";
        "system \"l \",d;";
        damage;
        "lo:2026.01.01D00; hi:2026.01.02D00; sp:.qetl.io.partition_span[lo;hi];";
        "-1 .Q.s1 @[{.qetl.io.hdb_dates[`orders;`source_time;x;y;z]}[lo;hi];sp;{\"ERR \",x}]; exit 0");
    out:system "exec ",(first .z.X)," ",d,"/t.q -q </dev/null 2>&1";
    system "chmod -R u+rwX ",d,"; command rm -rf ",d;
    $[10h=type out; out; last out]}

/ The same HDB served by a q started with -u and called over IPC as ipc_span does: there `system`, and any path outside the root, are
/ refused to a client ('access), so a neighbor's absence must be settled without them.
.qt.qetl.io.partition_span.on_disk_served:{[damage]
    d:first system "mktemp -d";
    (hsym `$d,"/t.q") 0: (
        "\\l src/init.q"; "\\l src/etl/init.q"; "d:\"",d,"/hdb\"; r:hsym `$d;";
        "mk:{[r;dt;st] (` sv r,(`$string dt),`orders,`) set .Q.en[r] ([] time:count[st]#dt+0D12; source_time:st; sym:count[st]#`A)};";
        "mk[r;2026.01.01;2026.01.01D10 2026.01.01D11]; mk[r;2026.01.02;2026.01.01D23:59:59 2026.01.02D10]; mk[r;2026.01.03;enlist 2026.01.03D10];";
        "system \"l \",d;";
        damage;
        "(hsym `$d,\".users\") 0: enlist \"u:5ebe2294ecd0e0f08eab7690d2a6ee69\"; port:36000+rand 900; while[not ()~key hsym `$\"/tmp/kx.\",string port; port:36000+rand 900];";
        "pid:first system \"sh -c 'exec ",(first .z.X)," \",d,\" -p \",string[port],\" -u \",d,\".users -q </dev/null >/dev/null 2>&1 & echo $!'\";";
        "h:0N; n:0; while[(null h) and n<50; h:@[hopen;`$\"::\",string[port],\":u:secret\";{0N}]; n+:1; if[null h; system \"sleep 0.2\"]];";
        "lo:2026.01.01D00; hi:2026.01.02D00; sp:.qetl.io.partition_span[lo;hi];";
        "out:@[{x (.qetl.io.hdb_dates;`orders;`source_time;lo;hi;sp)};h;{\"ERR \",x}];";
        "-1 .Q.s1 out; @[system;\"kill \",pid,\" 2>/dev/null; sleep 0.3; rm -f /tmp/kx.\",string port;{[e] ::}]; exit 0");
    out:system "exec ",(first .z.X)," ",d,"/t.q -q </dev/null 2>&1";
    system "chmod -R u+rwX ",d,"; command rm -rf ",d;
    $[10h=type out; out; last out]}

.qt.qetl.io.partition_span.test_an_unreadable_neighbor_fails_the_window_and_an_absent_one_holds_no_row:{[t]
    p:.qt.qetl.io.partition_span.on_disk;
    .qunit.assertEquals[p["x:1;"];"2026.01.01 2026.01.02";"healthy: the neighbor holding a row inside the window is kept"];
    r:p["system \"chmod 000 \",d,\"/2026.01.02/orders/source_time\";"];
    .qunit.assertTrue[(0<count ss[r;"ERR"]) and 0<count ss[r;"Permission denied"];"an unreadable neighbor is the window's error, not a short read: ",r];
    r:p["system \"mv \",d,\"/2026.01.02/orders \",d,\".gone\";"];
    .qunit.assertEquals[r;",2026.01.01";"a table absent from the neighbor holds no row"];
    / the source HDB may refuse `system` to a client (q -u): the absence is settled without it, not refused with a bare 'access
    gone:"system \"mv \",d,\"/2026.01.02/orders \",d,\".gone\";";
    .qunit.assertEquals[.qt.qetl.io.partition_span.on_disk_served[gone];",2026.01.01";"over IPC to a -u server too"];
    .qunit.assertEquals[.qt.qetl.io.partition_span.on_disk_served["x:1;"];"2026.01.01 2026.01.02";"and a healthy neighbor"]};
