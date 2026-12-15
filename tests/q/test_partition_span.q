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

/ --- the helper -----------------------------------------------------------------------------------------------------

.qt.qetl.io.partition_span.test_a_window_inside_one_day_reads_one_partition:{[t]
    .qunit.assertEquals[.qetl.io.partition_span[2026.01.02D10:00;2026.01.02D11:00;0D];2026.01.02 2026.01.02;"no skew"];
    .qunit.assertEquals[.qetl.io.partition_span[2026.01.02D10:00;2026.01.02D11:00;.qetl.io.venue_skew];2026.01.02 2026.01.02;"more than the skew from either roll"]};

.qt.qetl.io.partition_span.test_an_exclusive_end_on_a_roll_does_not_pull_in_the_next_partition:{[t]
    .qunit.assertEquals[.qetl.io.partition_span[2026.01.02D10:00;2026.01.03D00:00;0D];2026.01.02 2026.01.02;"the roll itself is not in [lo;hi)"];
    .qunit.assertEquals[.qetl.io.partition_span[2026.01.02D10:00;2026.01.03D00:00:00.000000001;0D];2026.01.02 2026.01.03;"one nanosecond later it is"]};

.qt.qetl.io.partition_span.test_a_bound_within_the_skew_of_a_roll_adds_that_neighbor_once:{[t]
    s:0D00:30;
    below:.qetl.io.partition_span[2026.01.02D00:20;2026.01.02D12:00;s];
    above:.qetl.io.partition_span[2026.01.02D12:00;2026.01.02D23:40;s];
    across:.qetl.io.partition_span[2026.01.02D00:20;2026.01.02D23:40;s];
    .qunit.assertEquals[below;2026.01.01 2026.01.02;"a lower bound crossing adds the previous partition, and only it"];
    .qunit.assertEquals[above;2026.01.02 2026.01.03;"an upper bound crossing adds the next, and only it"];
    .qunit.assertEquals[across;2026.01.01 2026.01.03;"both on one window"];
    .qunit.assertEquals[1+(last each (below;above;across))-first each (below;above;across);2 2 3;"each neighbor exactly once: the span is 2, 2 and 3 partitions"];
    / the skew is inclusive: a bound exactly skew from the roll reaches it, one nanosecond further than that does not
    .qunit.assertEquals[.qetl.io.partition_span[2026.01.02D00:30;2026.01.02D12:00;s];2026.01.02 2026.01.02;"lo-skew is the roll itself: the day, not the one before"];
    .qunit.assertEquals[.qetl.io.partition_span[2026.01.02D00:29:59.999999999;2026.01.02D12:00;s];2026.01.01 2026.01.02;"a nanosecond closer reaches the previous day"]};

.qt.qetl.io.partition_span.test_a_shifted_roll_files_an_instant_by_the_calendar_not_utc:{[t]
    f:{[] (.qetl.io.partition_span[2026.03.10D22:30;2026.03.10D22:31;0D];
        .qetl.io.partition_span[2026.03.10D21:58;2026.03.10D21:59;0D];
        .qetl.io.partition_span[2026.03.10D21:59;2026.03.10D22:00;0D];
        .qetl.io.partition_span[2026.03.10D21:59;2026.03.10D22:01;0D])};
    r:.qt.qetl.io.partition_span.under[.qt.qetl.io.partition_span.roll22;f;::];
    .qunit.assertEquals[r 0;2026.03.11 2026.03.11;"22:30 UTC on the 10th is the 11th"];
    .qunit.assertEquals[r 1;2026.03.10 2026.03.10;"21:59 is still the 10th"];
    .qunit.assertEquals[r 2;2026.03.10 2026.03.10;"a window ending exactly at the roll stays before it"];
    .qunit.assertEquals[r 3;2026.03.10 2026.03.11;"and one that crosses it takes both"];
    .qunit.assertEquals[.qetl.io.partition_span[2026.03.10D22:30;2026.03.10D22:31;0D];2026.03.10 2026.03.10;"UTC again once the calendar is put back"]};

.qt.qetl.io.partition_span.test_a_roll_that_moves_with_daylight_saving_is_followed:{[t]
    f:{[] (.qetl.io.partition_span[2026.07.15D20:30;2026.07.15D21:30;0D];
        .qetl.io.partition_span[2026.01.15D21:30;2026.01.15D22:30;0D];
        .qetl.io.partition_span[2026.07.15D21:00;2026.07.15D21:01;0D];
        .qetl.io.partition_span[2026.01.15D21:00;2026.01.15D21:01;0D];
        .qetl.io.partition_span[2026.03.08D21:30;2026.03.08D22:30;0D];
        .qetl.io.partition_span[2026.11.01D20:30;2026.11.01D22:30;0D])};
    r:.qt.qetl.io.partition_span.under[.qt.qetl.io.partition_span.ny17;f;::];
    .qunit.assertEquals[r 0;2026.07.15 2026.07.16;"July rolls at 21:00 UTC (EDT)"];
    .qunit.assertEquals[r 1;2026.01.15 2026.01.16;"January rolls at 22:00 UTC (EST)"];
    .qunit.assertEquals[r 2;2026.07.16 2026.07.16;"21:00 UTC in July is the roll: the next date"];
    .qunit.assertEquals[r 3;2026.01.15 2026.01.15;"and in January it is an hour before it"];
    .qunit.assertEquals[r 4;2026.03.08 2026.03.09;"the roll on the day the clocks change"];
    .qunit.assertEquals[r 5;2026.11.01 2026.11.02;"and on the day they change back"]};

.qt.qetl.io.partition_span.test_an_empty_or_inverted_window_reads_no_partition_not_all:{[t]
    sample:2026.01.01+til 30;
    skews:(0D;.qetl.io.venue_skew;1D);
    wins:((2026.01.02D10:00;2026.01.02D10:00);(2026.01.02D11:00;2026.01.02D10:00);(2026.01.05D00:00;2026.01.02D00:00));
    spans:{[wins;skews;i] .qetl.io.partition_span[wins[i div 3] 0;wins[i div 3] 1;skews i mod 3]}[wins;skews] each til 9;
    .qunit.assertEquals[distinct spans;enlist (0Wd;-0Wd);"the same pair for every empty window and skew"];
    .qunit.assertFalse[any sample within first spans;"no date is within it"]};

.qt.qetl.io.partition_span.test_an_empty_window_reads_no_rows_from_a_source:{[t]
    tbl:update date:`date$source_time from .qpipe.source.hdb_executions.fixture[];
    `executions set tbl;
    h:{[msg] value msg};
    r:@[{.qpipe.source.hdb_executions.query[x;2026.10.09D10:00;2026.10.09D10:00]};h;{[e] e}];
    ![`.;();0b;enlist `executions];
    .qunit.assertEquals[count r;0;"a zero-width window reads nothing, and not every partition"]};

.qt.qetl.io.partition_span.test_null_infinite_and_ill_typed_arguments_are_refused:{[t]
    lo:2026.01.02D10:00;
    m:"partition_span: a window needs two finite bounds - an unbounded read is refused";
    {[m;f;a] .qunit.assertThrows[f;a;m;"refused with the message, not widened"]}[m;{.qetl.io.partition_span[x 0;x 1;x 2]}] each ((0Np;lo;0D);(lo;0Np;0D);(-0Wp;lo;0D);(lo;0Wp;0D));
    .qunit.assertThrows[{.qetl.io.partition_span[x 0;x 1;x 2]};(2026.01.02;lo;0D);"partition_span: the bounds are timestamps";"a date is not a bound"];
    .qunit.assertThrows[{.qetl.io.partition_span[x 0;x 1;x 2]};(lo;lo+0D01;-0D01);"partition_span: the skew is a non-negative timespan, 0D for none";"a negative skew"];
    .qunit.assertThrows[{.qetl.io.partition_span[x 0;x 1;x 2]};(lo;lo+0D01;0Nn);"partition_span: the skew is a non-negative timespan, 0D for none";"a null skew"]};

.qt.qetl.io.partition_span.test_a_multi_day_window_is_contiguous_and_missing_partitions_are_harmless:{[t]
    s:.qetl.io.partition_span[2026.01.02D10:00;2026.01.07D10:00;0D];
    .qunit.assertEquals[s;2026.01.02 2026.01.07;"first to last day"];
    / a weekend and a holiday absent from the HDB: the dates it holds within the span are those it has
    held:2026.01.01 2026.01.02 2026.01.05 2026.01.06 2026.01.07 2026.01.08;
    .qunit.assertEquals[held where held within s;2026.01.02 2026.01.05 2026.01.06 2026.01.07;"no error, no row from a partition that is not there"]};

.qt.qetl.io.partition_span.test_a_widened_reader_resolves_partitions_from_its_widened_bounds:{[t]
    / hdb_vol_book reads [range_from - reach; range_to), and hdb_order_events a look-back window: the span follows what is sent
    anchor:2026.01.05D00:10;
    reach:.qpipe.source.hdb_vol_book.reach[];
    .qunit.assertEquals[first .qetl.io.partition_span[anchor-reach;anchor+0D01;0D];`date$anchor-reach;"the look-back's first day is the first partition"];
    .qunit.assertTrue[(first .qetl.io.partition_span[anchor-reach;anchor+0D01;0D])<first .qetl.io.partition_span[anchor;anchor+0D01;0D];"earlier than the unwidened window's"]};

.qt.qetl.io.partition_span.test_the_default_venue_skew_is_an_hour:{[t]
    .qunit.assertEquals[.qetl.io.venue_skew;0D01:00:00.000000000;"the one shared default"];
    .qunit.assertEquals[(.qpipe.source.hdb_executions.skew;.qpipe.source.hdb_flow_segment_stats.skew);(.qetl.io.venue_skew;1D);"a source states its own, overriding where its rows are later"]};

.qt.qetl.io.partition_span.test_a_trace_still_shows_the_window_and_the_span:{[t]
    orig:.qetl.query.run;
    `.qetl.query.run set {[spec;f] `.qt.qetl.io.partition_span.spec set spec; 0};
    .qetl.source.ipc_span[{[m] 0};{[a;b;s] 0};2026.01.02D10:00;2026.01.02D11:00;0D];
    `.qetl.query.run set orig;
    sh:.qt.qetl.io.partition_span.spec`shown;
    .qunit.assertEquals[sh;`range_from`range_to`span!(2026.01.02D10:00;2026.01.02D11:00;2026.01.02 2026.01.02);"range_from and range_to are logged, and so is the span"];
    .qunit.assertEquals[.qt.qetl.io.partition_span.spec`args;(2026.01.02D10:00;2026.01.02D11:00;2026.01.02 2026.01.02);"and the HDB is sent the dates as an argument"]};

/ --- a row just inside the skew is read; one beyond it is the one way data is lost ---------------------------------------

.qt.qetl.io.partition_span.test_a_row_just_inside_the_skew_is_read_and_one_beyond_it_is_not:{[t]
    / the venue stamped the row the instant before the window's end; the plant stamped it `skew` later, a day on
    lo:2026.01.02D20:00;
    hi:2026.01.02D23:30;
    s:.qpipe.source.hdb_executions.skew;
    st:hi-1;
    row:{[st;d;id] `date`source_time`sym`venue`fill_id`size`price!(d;st;`EURUSD;`a;id;1f;1f)};
    / f1 is filed exactly skew after its venue stamp (the next partition); f2 a partition further out
    tbl:(row[st;`date$st+s;`f1];row[st;2026.01.04;`f2]);
    `executions set tbl;
    r:.qpipe.source.hdb_executions.query[{[m] value m};lo;hi];
    ![`.;();0b;enlist `executions];
    .qunit.assertEquals[.qetl.io.partition_span[lo;hi;s];2026.01.02 2026.01.03;"the span reaches the partition the plant filed it under"];
    .qunit.assertEquals[r`fill_id;enlist `f1;"the row filed exactly skew after its venue stamp is read"];
    .qunit.assertTrue[not 2026.01.04 within .qetl.io.partition_span[lo;hi;s];"a row filed beyond the skew is outside the span, never read: the one way a skewed read drops data"]};

/ --- every sending source: the rows the blanket day returned ------------------------------------------------------------

/ The blanket buffer these sources sent before: a day either side of the UTC dates.
.qt.qetl.io.partition_span.blanket:{[lo;hi;skew] (-1 1)+`date$(lo;hi-1)}

/ Shift every timestamp of a source's fixture so its median row is `lead` after `roll`, and file each row under the date the calendar
/ in force gives its plant time: `time where the table has one, else source_time, half a minute later on every second row (the venue stamps first).
.qt.qetl.io.partition_span.hdb_table:{[name;roll;lead]
    fx:(.qetl.source.def name)[`fixture][];
    / a source with a supporting input answers a dictionary of tables: its primary one is the table it reads
    fx:$[99h=type fx; fx (.qetl.source.def name)`table_name; fx];
    tc:(.qetl.source.def name)`time_column;
    mid:(asc fx tc) (count fx) div 2;
    d:(roll+lead)-mid;
    shift:{[d;t;c] ![t;();0b;enlist[c]!enlist (+;c;d)]}[d];
    fx:shift/[fx;cols[fx] where 12h=type each value flip fx];
    fx:$[`time in cols fx; fx; update time:source_time+0D00:00:30*(til count fx) mod 2 from fx];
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
    tn set tbl;
    tc:(.qetl.source.def name)`time_column;
    lo:(min tbl tc)-0D00:01;
    hi:1+max tbl tc;
    wins:((lo;hi);(lo;roll);(roll;hi));
    q:(.qetl.source.def name)`query;
    now:@[.qt.qetl.io.partition_span.read_all[q;];wins;{`threw,enlist x}];
    saved:.qetl.io.partition_span;
    `.qetl.io.partition_span set .qt.qetl.io.partition_span.blanket;
    then:@[.qt.qetl.io.partition_span.read_all[q;];wins;{`threw,enlist x}];
    `.qetl.io.partition_span set saved;
    ![`.;();0b;enlist tn];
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
    `executions set tbl;
    lo:(min tbl`source_time)-0D00:01;
    hi:1+max tbl`source_time;
    bars:{[lo;hi] r:.qpipe.source.hdb_executions.query[{[m] value m};lo;hi];
        .qetl.transform.apply[`hdb_exec_bars;enlist[`executions]!enlist r]};
    now:bars[lo;hi];
    saved:.qetl.io.partition_span;
    `.qetl.io.partition_span set .qt.qetl.io.partition_span.blanket;
    then:@[bars[lo;];hi;{`threw,enlist x}];
    `.qetl.io.partition_span set saved;
    ![`.;();0b;enlist `executions];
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
        got:.qt.qetl.io.partition_span.under[cal;{[w] .qetl.io.partition_span[w 0;w 1;0D]};(lo;hi)];
        rows:.qt.qetl.io.partition_span.disk_dates[root;lo;hi];
        (held where held within got;rows)}[cal;root;held] each wins;
    res}

.qt.qetl.io.partition_span.test_a_22_00_utc_roll_resolves_the_partitions_a_written_hdb_holds:{[t]
    r:.qt.qetl.io.partition_span.disk_windows[.qt.qetl.io.partition_span.roll22;2026.03.05D00:00;5];
    .qunit.assertEquals[first each r;first each r;"shape"];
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
    / the local transport reads the files (a day of skew either side, its own declared buffer); the IPC path reads the dates the helper
    / names: over the window that crosses the shifted roll, the same rows
    root:.qt.qetl.io.partition_span.disk[.qt.qetl.io.partition_span.roll22;2026.03.05D00:00;3];
    lo:2026.03.06D21:30;
    hi:2026.03.06D22:30;
    local:.qetl.source.local_read[root;`table`columns`time`date_skew!(`iodeals;enlist `time;`time;1);lo;hi];
    ts:2026.03.05D00:00+0D00:10*til 3*144;
    mem:.qt.qetl.io.partition_span.under[.qt.qetl.io.partition_span.roll22;{[ts] update date:.qetl.io.scoped_day_of time from ([] time:ts)};ts];
    `iodeals set mem;
    f:{[from_ts;to_ts;span] `time xasc select time from iodeals where date within span, time>=from_ts, time<to_ts};
    ipc:.qt.qetl.io.partition_span.under[.qt.qetl.io.partition_span.roll22;{[w] .qetl.source.ipc_span[{[m] value m};w 0;w 1;w 2;0D]};(f;lo;hi)];
    ![`.;();0b;enlist `iodeals];
    .qunit.assertEquals[count local;6;"six ten-minute rows in the hour"];
    .qunit.assertEquals[ipc`time;local`time;"the same rows whichever transport serves them"]};
