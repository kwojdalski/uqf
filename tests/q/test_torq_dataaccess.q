// test_torq_dataaccess.q - TorQ's data-access code as this tree corrects it
// (.qt.qtorq.dataaccess), scripts/torqcode/handlers/dataaccess.q: the filters
// a tier applies, and the vendored text the corrections were written against.

/ TorQ's own files, loaded as .dataaccess.init loads them, and their text before the handler corrects it.
.qt.qtorq.dataaccess.load:{[dir]
    system each "l lib/torq/code/dataaccess/",/:("extractqueryparams.q";"queryorder.q";"customfuncs.q";"getdata.q");
    .schema.validfuncs:.schema.returnone:`sum`max;
    .schema.allowedops:(=;in;not);
    .schema.allowednot:(within;in);
    `.qt.qtorq.dataaccess.vendored set (string each (.queryorder.reorderbyattr;.queryorder.splitquerybysym;.eqp.extracteachaggregation;getdata;.dacustomfuncs.partitionrange))}

/ Start as torq.q does: the handler is loaded over TorQ's init, which then runs. The stand-ins go again.
.qt.qtorq.dataaccess.start:{[]
    `.uqf.init_wrapped set 0b;
    had:key `.proc;
    was:@[value;`.proc.loaddir;(::)];
    `.proc.loaddir set .qt.qtorq.dataaccess.load;
    `.dataaccess.init set {[p] `.qt.qtorq.dataaccess.inited set (p;.queryorder.reorderbyattr~.uqf.attribute_first)};
    system "l scripts/torqcode/handlers/dataaccess.q";
    .dataaccess.init `props;
    $[`loaddir in had; `.proc.loaddir set was; ![`.proc;();0b;enlist `loaddir]];
    ![`.dataaccess;();0b;enlist `init];
    if[not `gettableproperty in key `.checkinputs; `.checkinputs.gettableproperty set {[d;p] d[`tableproperties;p]}];
    if[not `getdefaulttime in key `.checkinputs; `.checkinputs.getdefaulttime set {[d] d`timecolumn}];}
.qt.qtorq.dataaccess.start[]

/ f x with the plant rolling `offset after midnight, and with .rdb.rdbpartition holding `held, all put back.
.qt.qtorq.dataaccess.rolling:{[offset;held;f;x]
    names:`.eodtime.rolltimeoffset`.eodtime.rolltimezone`.eodtime.datatimezone`.rdb.rdbpartition;
    was:{@[value;x;(::)]} each names;
    set'[names;(offset;`GMT;`GMT;held)];
    r:@[f;x;{(`threw;x)}];
    {[n;v] $[(::)~v; ![`$"." sv -1_"." vs string n;();0b;enlist `$last "." vs string n]; n set v]}'[names;was];
    r}

/ A stack that rolls at 17:00 files its evening under the next date; one that rolls at 05:00, its night under the last.
.qt.qtorq.dataaccess.test_a_row_is_filed_under_the_plants_day:{[t]
    ts:2026.01.01D16:59:59.999999999 2026.01.01D17:00 2026.01.02D04:59:59.999999999 2026.01.02D05:00;
    day:.qt.qtorq.dataaccess.rolling[;();.uqf.plant_day;ts];
    .qunit.assertEquals[day 0D;2026.01.01 2026.01.01 2026.01.02 2026.01.02;"midnight"];
    .qunit.assertEquals[day -0D07;2026.01.01 2026.01.02 2026.01.02 2026.01.02;"17:00, the date that starts then"];
    .qunit.assertEquals[day 0D05;2026.01.01 2026.01.01 2026.01.01 2026.01.02;"05:00, the date that ends then"];
    start:.qt.qtorq.dataaccess.rolling[;();.uqf.plant_day_start;2026.01.02];
    .qunit.assertEquals[start each (0D;-0D07;0D05);2026.01.02D00:00 2026.01.01D17:00 2026.01.02D05:00;"where the day starts"]};

/ From the roll until the WDB's reload .rdb.rdbpartition holds two dates, which TorQ's update took as the date column: 'length.
.qt.qtorq.dataaccess.test_an_rdbs_rows_carry_their_own_date_while_it_holds_two:{[t]
    / getdata.q's own update, on rows of both days
    add:{[q] q:$[`rdb in key q; q`rdb; q]; if[q`fail; '"boom"]; ![([] time:2026.01.01D22:00 2026.01.01D23:00 2026.01.02D01:00; x:1 2 3);();0b;enlist[`date]!(), .rdb.rdbpartition]};
    ask:{[add;q] r:.uqf.rdb_getdata[add;q]; (r;.rdb.rdbpartition)}[add];
    q:`tablename`timecolumn`fail!(`qt_none;`time;0b);
    r:.qt.qtorq.dataaccess.rolling[0D;2026.01.01 2026.01.02;ask;q];
    .qunit.assertEquals[(r 0)`date;2026.01.01 2026.01.01 2026.01.02;"each row its own"];
    .qunit.assertEquals[r 1;2026.01.01 2026.01.02;"what the rdb holds is as it was"];
    / a WDB killed in its save never tells the rdb to drop its day, which it then holds after the next end of day too
    r:.qt.qtorq.dataaccess.rolling[0D;2025.12.31 2026.01.01 2026.01.02;ask;q];
    .qunit.assertEquals[(r 0)`date;2026.01.01 2026.01.01 2026.01.02;"however many dates it still holds"];
    r:.qt.qtorq.dataaccess.rolling[-0D01;2026.01.01 2026.01.02;ask;enlist[`rdb]!enlist q];
    .qunit.assertEquals[(r 0)`date;2026.01.01 2026.01.02 2026.01.02;"the plant's day where it rolls at 23:00, of a request split by tier"];
    r:.qt.qtorq.dataaccess.rolling[0D;2026.01.01 2026.01.02;{[ask;q] e:@[ask;q;{x}]; (e;.rdb.rdbpartition)}[ask];@[q;`fail;:;1b]];
    .qunit.assertEquals[r;("boom";2026.01.01 2026.01.02);"an error goes on, and leaves it as it was too"]};

.qt.qtorq.dataaccess.test_an_hdb_reads_the_partitions_of_the_plants_days:{[t]
    was:@[value;`.Q.pf;(::)];
    `.Q.pf set `date;
    ask:{[w] .dacustomfuncs.partitionrange[`t;w;`hdb;`time]};
    r:.qt.qtorq.dataaccess.rolling[;();ask;] ./: ((0D;2026.01.01D18:00 2026.01.02D01:00);(-0D07;2026.01.01D18:00 2026.01.01D19:00);(-0D07;2026.01.01 2026.01.01));
    $[(::)~was; ![`.Q;();0b;enlist `pf]; `.Q.pf set was];
    .qunit.assertEquals[r;(2026.01.01 2026.01.02;2026.01.02 2026.01.02;2026.01.01 2026.01.02);"the calendar's at midnight; the next date's after 17:00; both for a date"]};

.qt.qtorq.dataaccess.test_the_corrections_are_in_place_before_torqs_init_finishes:{[t]
    .qunit.assertEquals[.qt.qtorq.dataaccess.inited;(`props;1b);"init is run with its argument, the code already corrected"]};

/ The corrections replace or wrap these functions of a vendored tree. A new TorQ that changes one must be read
/ again: the fix may be upstream, or the function may do something the replacement does not.
.qt.qtorq.dataaccess.test_the_vendored_functions_are_the_ones_the_corrections_were_written_against:{[t]
    .qunit.assertEquals[md5 each .qt.qtorq.dataaccess.vendored;(0xb88cd2e446260782f133335f88baa9ff;0xd2acfb2ea86c1e0de247f031564724a9;0x59a7f324ff15a3f1398adc4e4240ec88;0xb79fbfac6f7cbbe048503b5170362e06;0x86b7d28fb48dc60ff0e82a32b0ab1d9f);
        "lib/torq's reorderbyattr, splitquerybysym, extracteachaggregation, getdata or partitionrange changed: read scripts/torqcode/handlers/dataaccess.q against it"]};

/ `cov` in a timebar is a covariance and three counts and means on each tier, all of which a timebar must allow.
.qt.qtorq.dataaccess.test_a_timebar_takes_every_part_a_tier_is_asked_for:{[t]
    .qunit.assertTrue[all (key .uqf.tier_aggregates) in .schema.returnone;"one value a bucket each"]};

.qt.qtorq.dataaccess.deals:([] time:2026.01.01D00:00+0D01*til 6; sym:`AUD`EUR`EURUSD`EURUSD`EUZ`USD; px:1 2 3 4 5 6f)

/ The rows a tier answers for a request's filters (instruments, or () for none), by the hour of their time.
.qt.qtorq.dataaccess.rows:{[instruments;filters]
    `qt_dataaccess_deals set .qt.qtorq.dataaccess.deals;
    qp:`tablename`tableproperties`timefilter!(`qt_dataaccess_deals;`attributecolumn`instrumentcolumn!`sym`sym;enlist (within;`time;2026.01.01D00:00 2026.01.01D05:00));
    if[count instruments; qp[`instrumentfilter]:enlist (in;`sym;enlist instruments)];
    qp:.eqp.extractfilters[enlist[`filters]!enlist filters;qp];
    r:?[qt_dataaccess_deals;.queryorder.getwhere qp;0b;()];
    ![`.;();0b;enlist `qt_dataaccess_deals];
    `hh$r`time}

/ The second condition on sym was dropped: every sym from EUR on came back.
.qt.qtorq.dataaccess.test_every_condition_on_the_attribute_column_is_applied:{[t]
    f:.qt.qtorq.dataaccess.rows[()];
    .qunit.assertEquals[f enlist[`sym]!enlist ((>=;`EUR);(<;`EUZ));1 2 3i;"two on sym"];
    .qunit.assertEquals[f enlist[`sym]!enlist ((>;`AUD);(<;`USD);(not;in;`EUR`EUZ));2 3i;"three on sym"];
    .qunit.assertEquals[f `sym`time!(((>=;`EUR);(<;`EUZ));enlist (>=;2026.01.01D02:00));2 3i;"two on sym, one on time"];
    .qunit.assertEquals[f `time`sym`px!(((>;2026.01.01D01:00);(<;2026.01.01D05:00));((>=;`EUR);(<;`USD));enlist (<;5f));2 3i;"two, two and one"];
    .qunit.assertEquals[f enlist[`px]!enlist ((>;2f);(<;5f));2 3i;"none on sym"];
    .qunit.assertEquals[.qt.qtorq.dataaccess.rows[`EUR`EURUSD`USD;enlist[`sym]!enlist ((>;`EUR);(<;`USD))];2 3i;"instruments and two on sym"]};

.qt.qtorq.dataaccess.test_the_attribute_columns_conditions_come_first:{[t]
    c:((within;`time;0 1);(>=;`sym;1);(<;`px;5);(<;`sym;2));
    .qunit.assertEquals[.uqf.clauses_first[`sym;c];c 1 3 0 2;"sym's first, so its attribute serves the read, each once"]};

/ Grouped by sym, a request is run once per value of its `sym in`: with two of them the values were written at one position.
.qt.qtorq.dataaccess.test_two_in_lists_on_sym_grouped_by_sym_are_both_applied:{[t]
    q:(?;.qt.qtorq.dataaccess.deals;((in;`sym;enlist `EUR`EURUSD);(in;`sym;enlist `EURUSD`USD));(enlist `sym)!enlist `sym;(enlist `n)!enlist (count;`i));
    .qunit.assertEquals[raze value each .queryorder.splitquerybysym q;([sym:enlist `EURUSD] n:enlist 2);"the syms in both lists"];
    one:@[q;2;1#];
    .qunit.assertEquals[count .queryorder.splitquerybysym one;2;"one list is still split, a query a sym"]};

/ Each value is looked up among its neighbors in the sorted list, not compared with all of it: 1000 values over 2M rows held 2.3 GB.
/ The values sit within a few tolerances (2 xexp -43) of each other, so a neighbor missed by one shows.
.qt.qtorq.dataaccess.test_like_eq_is_any_of_equals_without_a_row_per_value:{[t]
    plain:{[c;v] (count[c]#0b)|any c=/:v};
    near:{[n] (n?1.13 1.130000000001 0 -3.7 5e10 1e300)*1+1e-14*n?-45 -24 -23 -22 -12 -11 -1 0 1 11 12 22 23 24 45};
    odd:0n 0w -0w 0f;
    c:near[3000],odd;
    / lists with and without a null, an infinity and any value at all
    lists:(near 200;near[40],odd;near 1;enlist 0n;0w -0w;`float$();`real$near 20);
    .qunit.assertEquals[.uqf.like_eq[c] each lists;plain[c] each lists;"the same rows as = finds, value by value"];
    .qunit.assertEquals[.uqf.like_eq[`real$c] each lists;plain[`real$c] each lists;"on a real column too"];
    .qunit.assertEquals[.uqf.like_eq[`float$();1 2f];`boolean$();"no rows"];
    used:last system "ts .uqf.like_eq[100000?1f;1000?1f]";
    .qunit.assertTrue[used<20000000;"a hundred thousand rows by a thousand values in under 20 MB, not 100: ",string used]};
