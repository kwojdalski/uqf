// test_torq_dataaccess.q - TorQ's data-access code as this tree corrects it
// (.qt.qtorq.dataaccess), scripts/torqcode/handlers/dataaccess.q: the filters
// a tier applies, and the vendored text the corrections were written against.

/ TorQ's own files, loaded as .dataaccess.init loads them, and their text before the handler corrects it.
.qt.qtorq.dataaccess.load:{[dir]
    system each "l lib/torq/code/dataaccess/",/:("extractqueryparams.q";"queryorder.q");
    .schema.validfuncs:.schema.returnone:`sum`max;
    .schema.allowedops:(=;in;not);
    .schema.allowednot:(within;in);
    `.qt.qtorq.dataaccess.vendored set (string each (.queryorder.reorderbyattr;.queryorder.splitquerybysym;.eqp.extracteachaggregation))}

/ Start as torq.q does: the handler is loaded over TorQ's init, which then runs. The stand-ins go again.
.qt.qtorq.dataaccess.start:{[]
    `.uqf.dataaccess_corrected set 0b;
    `.uqf.init_wrapped set 0b;
    had:key `.proc;
    was:@[value;`.proc.loaddir;(::)];
    `.proc.loaddir set .qt.qtorq.dataaccess.load;
    `.dataaccess.init set {[p] `.qt.qtorq.dataaccess.inited set (p;.uqf.dataaccess_corrected)};
    system "l scripts/torqcode/handlers/dataaccess.q";
    .dataaccess.init `props;
    $[`loaddir in had; `.proc.loaddir set was; ![`.proc;();0b;enlist `loaddir]];
    ![`.dataaccess;();0b;enlist `init];
    if[not `gettableproperty in key `.checkinputs; `.checkinputs.gettableproperty set {[d;p] d[`tableproperties;p]}];}
.qt.qtorq.dataaccess.start[]

.qt.qtorq.dataaccess.test_the_corrections_are_in_place_before_torqs_init_finishes:{[t]
    .qunit.assertEquals[.qt.qtorq.dataaccess.inited;(`props;1b);"init is run with its argument, the code already corrected"]};

/ The corrections replace or wrap these three functions of a vendored tree. A new TorQ that changes one must be read
/ again: the fix may be upstream, or the function may do something the replacement does not.
.qt.qtorq.dataaccess.test_the_vendored_functions_are_the_ones_the_corrections_were_written_against:{[t]
    .qunit.assertEquals[md5 each .qt.qtorq.dataaccess.vendored;(0xb88cd2e446260782f133335f88baa9ff;0xd2acfb2ea86c1e0de247f031564724a9;0x59a7f324ff15a3f1398adc4e4240ec88);
        "lib/torq's reorderbyattr, splitquerybysym or extracteachaggregation changed: read scripts/torqcode/handlers/dataaccess.q against it"]};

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
