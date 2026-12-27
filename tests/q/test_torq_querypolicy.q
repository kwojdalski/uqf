// test_torq_querypolicy.q - per-table query policies on the gateway's
// data-access API (.qt.qtorq.querypolicy), scripts/torqcode/gateway/querypolicy.q, and
// the access-list reader in scripts/torqcode/handlers/pmusers.q.
//
// TorQ's process is not loaded here: its gateway data-access functions are
// (the routing and the per-tier split the policy wraps), and the two steps
// the policy wraps are stood in for before the file loads: checkinputs
// passes a request through, and autojoin razes. That is enough to see the
// wrapping take effect - the checks themselves are pure functions of a
// policy and a request.

\l lib/torq/code/gateway/dataaccess.q
.checkinputs.checkinputs:{[dict] dict}
.dataaccess.autojoin:{[options] raze}
\l scripts/torqcode/common/querypolicy_file.q
\l scripts/torqcode/gateway/querypolicy.q
\l scripts/torqcode/gateway/browse.q
\l scripts/torqcode/handlers/pmusers.q
\l lib/torq/code/dataaccess/extractqueryparams.q
\l lib/torq/code/dataaccess/queryorder.q
\l scripts/torqcode/handlers/dataaccess.q
.uqf.correct_dataaccess[]
/ the plant rolls at midnight GMT, as shipped (TorQ's common/eodtime.q)
if[not `rolltimeoffset in key `.eodtime; .eodtime.rolltimeoffset:0D; .eodtime.rolltimezone:.eodtime.datatimezone:`GMT]
/ and again as its tests begin: a suite that ran before may have left another plant's roll
.qt.qtorq.querypolicy.beforeNamespace_roll:{[] `.eodtime.rolltimeoffset`.eodtime.rolltimezone`.eodtime.datatimezone set' (0D;`GMT;`GMT);}


.qt.qtorq.querypolicy.shipped:.checkinputs.readquerypolicy `:scripts/torqconfig/dataaccess/querypolicy.csv
.qt.qtorq.querypolicy.caps:.checkinputs.policyceiling
.qt.qtorq.querypolicy.none:`symbol$()

/ The shipped policy for a table, as an ordinary caller gets it.
.qt.qtorq.querypolicy.policy:{[t] .checkinputs.resolvepolicy[.qt.qtorq.querypolicy.shipped;.qt.qtorq.querypolicy.caps;t;.qt.qtorq.querypolicy.none]}

/ A request for the last half hour of EURUSD's book: within every policy.
.qt.qtorq.querypolicy.book:`tablename`starttime`endtime`instruments!(`mkt_orderbook;2026.01.01D00:00;2026.01.01D00:30;`EURUSD)

/ checkrequest's refusal for a request, or `passed.
.qt.qtorq.querypolicy.refusal:{[p;d] @[{.checkinputs.checkrequest[x;`sym;y];`passed}[p];d;{x}]}

.qt.qtorq.querypolicy.test_every_exposed_table_has_a_policy_for_ordinary_callers:{[t]
    .qunit.assertEquals[asc exec tablename from .qt.qtorq.querypolicy.shipped where null role;`crypto_markout`duckdb_deals`last_value`mkt_orderbook;
        "the four tables the gateway exposes, each with a default row - crypto_markout for the rts subscriber's snapshot (#984)"]};

.qt.qtorq.querypolicy.test_a_table_without_a_policy_is_refused_with_how_to_get_one:{[t]
    .qunit.assertThrows[.checkinputs.resolvepolicy[.qt.qtorq.querypolicy.shipped;.qt.qtorq.querypolicy.caps;;.qt.qtorq.querypolicy.none];`trades;
        "querypolicy: trades has no query policy - it cannot be read through getdata*";
        "no row, no access"]};

.qt.qtorq.querypolicy.test_a_role_exception_widens_the_range_and_the_result:{[t]
    p:.checkinputs.resolvepolicy[.qt.qtorq.querypolicy.shipped;.qt.qtorq.querypolicy.caps;`mkt_orderbook;enlist`quant];
    .qunit.assertEquals[p`maxrange`maxrows;(1D;1000000);"quant's row, not the default's"]};

.qt.qtorq.querypolicy.test_a_role_exception_never_exceeds_the_ceiling:{[t]
    small:`maxrange`maxrows`maxbytes`timeout!(0D02;1000;1000000;0D00:01);
    p:.checkinputs.resolvepolicy[.qt.qtorq.querypolicy.shipped;small;`mkt_orderbook;enlist`quant];
    .qunit.assertEquals[p`maxrange`maxrows`maxbytes`timeout;value small;"each field capped"]};

.qt.qtorq.querypolicy.test_a_role_without_an_exception_gets_the_default_row:{[t]
    .qunit.assertEquals[.checkinputs.resolvepolicy[.qt.qtorq.querypolicy.shipped;.qt.qtorq.querypolicy.caps;`mkt_orderbook;enlist`analyst]`maxrange;0D01;
        "analyst has no mkt_orderbook row of its own"]};

.qt.qtorq.querypolicy.test_a_request_within_the_policy_passes_with_its_timeout_capped:{[t]
    d:.checkinputs.checkrequest[.qt.qtorq.querypolicy.policy`mkt_orderbook;`sym;.qt.qtorq.querypolicy.book,enlist[`timeout]!enlist 0D01];
    .qunit.assertEquals[d`timeout;0D00:00:30;"the policy's timeout, not the caller's hour"];
    .qunit.assertEquals[d`querypolicy;`tablename`maxrows`maxbytes!(`mkt_orderbook;50000;16000000);
        "the limits the merge is checked against"]};

.qt.qtorq.querypolicy.test_a_range_past_the_policy_is_refused_with_how_far:{[t]
    .qunit.assertThrows[.checkinputs.checkrequest[.qt.qtorq.querypolicy.policy`mkt_orderbook;`sym;];@[.qt.qtorq.querypolicy.book;`endtime;:;2026.01.01D02:00];
        "querypolicy: mkt_orderbook allows at most 0D01:00:00.000000000 per request and this one covers 0D02:00:00.000000000*";
        "two hours against one"]};

.qt.qtorq.querypolicy.test_a_null_or_infinite_bound_is_refused:{[t]
    / TorQ's own checks pass these, and getdata reads them as the whole history (#2443)
    {[d] .qunit.assertThrows[.checkinputs.checkrequest[.qt.qtorq.querypolicy.policy`mkt_orderbook;`sym;];d;
        "querypolicy: mkt_orderbook needs a finite starttime and endtime*";"an unbounded request is past any maxrange"]} each
        (@[.qt.qtorq.querypolicy.book;`starttime;:;0Np];
         @[.qt.qtorq.querypolicy.book;`starttime;:;-0Wp];
         .qt.qtorq.querypolicy.book,`starttime`endtime!(0Nd;2026.01.02);
         .qt.qtorq.querypolicy.book,`starttime`endtime!(2026.01.02;0Wd));}

.qt.qtorq.querypolicy.test_a_date_end_counts_the_whole_day:{[t]
    .qunit.assertEquals[.checkinputs.requestspan[2026.01.01;2026.01.01];1D;"one date is one day, not none"];
    .qunit.assertThrows[.checkinputs.checkrequest[.qt.qtorq.querypolicy.policy`mkt_orderbook;`sym;];.qt.qtorq.querypolicy.book,`starttime`endtime!2#2026.01.01;
        "querypolicy: mkt_orderbook allows at most 0D01:00:00.000000000 per request and this one covers 1D00:00:00.000000000*";
        "a day of book is past the hour"]};

.qt.qtorq.querypolicy.test_a_missing_required_filter_is_refused_naming_it:{[t]
    .qunit.assertThrows[.checkinputs.checkrequest[.qt.qtorq.querypolicy.policy`mkt_orderbook;`sym;];`instruments _ .qt.qtorq.querypolicy.book;
        "querypolicy: mkt_orderbook needs a filter on sym - pass instruments*";"no sym, no rows"]};

.qt.qtorq.querypolicy.test_instruments_or_a_filter_satisfies_the_required_filter:{[t]
    viafilter:(`instruments _ .qt.qtorq.querypolicy.book),enlist[`filters]!enlist enlist[`sym]!enlist(=;`EURUSD);
    .qunit.assertEquals[.qt.qtorq.querypolicy.refusal[.qt.qtorq.querypolicy.policy`mkt_orderbook] each (.qt.qtorq.querypolicy.book;viafilter);`passed`passed;"either names sym"]};

/ #1254: a required filter keeps a request to the values it names, so only =
/ or in satisfies it - as .uqf.browse spells them (browse_pair) and as a
/ getdata caller sends one bare pair.
.qt.qtorq.querypolicy.symfilter:{[pairs] (`instruments _ .qt.qtorq.querypolicy.book),enlist[`filters]!enlist enlist[`sym]!enlist pairs}

.qt.qtorq.querypolicy.test_eq_and_in_on_a_required_column_pass:{[t]
    r:.qt.qtorq.querypolicy.refusal[.qt.qtorq.querypolicy.policy`mkt_orderbook] each .qt.qtorq.querypolicy.symfilter each (
        enlist .uqf.browse_pair[`eq;`EURUSD];enlist .uqf.browse_pair[`in;`EURUSD`GBPUSD];(in;`EURUSD`GBPUSD));
    .qunit.assertEquals[r;`passed`passed`passed;"each keeps sym to the pairs it names"]};

.qt.qtorq.querypolicy.test_ne_gt_and_not_in_on_a_required_column_are_refused_naming_it:{[t]
    f:.qt.qtorq.querypolicy.symfilter each (enlist .uqf.browse_pair[`ne;`ZZZ];enlist .uqf.browse_pair[`gt;`];enlist (not;in;`ZZZ`YYY));
    {[d] .qunit.assertThrows[.checkinputs.checkrequest[.qt.qtorq.querypolicy.policy`mkt_orderbook;`sym;];d;
        "querypolicy: mkt_orderbook needs sym narrowed with = or in - a not, <, >, within or like condition*";
        "names sym and still reads every pair"]} each f};

.qt.qtorq.querypolicy.test_ne_beside_eq_on_a_required_column_passes:{[t]
    .qunit.assertEquals[.qt.qtorq.querypolicy.refusal[.qt.qtorq.querypolicy.policy`mkt_orderbook] .qt.qtorq.querypolicy.symfilter .uqf.browse_pair'[`eq`ne;`EURUSD`GBPUSD];`passed;
        "the eq already narrows it"]};

/ #1329: the frontend sends a timespan as a one-item timespan vector, the
/ only form kola gives nanoseconds; browse_pair compares with the atom, or
/ with the vector for in, so 1234 ns is 1234 ns.
.qt.qtorq.querypolicy.test_a_timespan_value_is_compared_to_the_nanosecond:{[t]
    s:"n"$1000 1234 1500;
    one:.uqf.browse_pair[`eq;enlist 0D00:00:00.000001234];
    many:.uqf.browse_pair[`in;(enlist 0D00:00:00.000001234;enlist 0D00:00:00.0000015)];
    .qunit.assertEquals[(one[0][s;one 1];many[0][s;many 1]);(010b;011b);"an atom for eq, a vector for in"]};

/ #1371: a timestamp crosses kola the same way, for the same reason - a
/ Python datetime stops at the microsecond - so a `.z.p` stamp is compared
/ to the nanosecond.
.qt.qtorq.querypolicy.test_a_timestamp_value_is_compared_to_the_nanosecond:{[t]
    p:2026.10.14D10:00:00.000001+0 1234 1999;
    one:.uqf.browse_pair[`eq;enlist 2026.10.14D10:00:00.000002234];
    many:.uqf.browse_pair[`in;(enlist 2026.10.14D10:00:00.000002234;enlist 2026.10.14D10:00:00.000002999)];
    .qunit.assertEquals[(one[0][p;one 1];many[0][p;many 1]);(010b;011b);"an atom for eq, a vector for in"]};

.qt.qtorq.querypolicy.test_a_timestamp_bound_sent_as_a_vector_sets_an_atom_window:{[t]
    w:.uqf.browse_window[`time`time;`ge`lt;(enlist 2026.10.14D10:00:00.000001234;enlist 2026.10.14D10:00:00.000001999);1D;2026.10.15D00:00];
    .qunit.assertEquals[w;2026.10.14D10:00:00.000001234 2026.10.14D10:00:00.000001999;"the bounds to the nanosecond, as atoms"]};

/ #1330: kola makes 0W and -0W null, so a column holding one goes as floats,
/ where 0w and -0w survive; every other column is left exactly as it was.
.qt.qtorq.querypolicy.test_an_integral_infinity_goes_as_a_float_one:{[t]
    r:.uqf.browse_infinite ([] l:1 0W -0W 0N; i:"i"$1 0W 2 3; j:1 2 3 4; f:1.5 0w 2 3);
    .qunit.assertEquals[(r`l;r`i;r`j;r`f);(1 0w -0w 0n;1 0w 2 3f;1 2 3 4;1.5 0w 2 3);"0W as 0w, a column without one untouched"]};

/ A time, second or minute column kola would clamp to one day goes as timespans; one that fits is left.
.qt.qtorq.querypolicy.test_a_time_column_kola_would_clamp_goes_as_timespans:{[t]
    r:.uqf.browse_infinite ([] t:(09:00:00.000;25:00:00.000;0Wt); u:(09:30;0Wu;25:00); ok:09:00:00.000 10:00:00.000 11:00:00.000);
    .qunit.assertEquals[r`t;0D09:00:00 1D01:00:00 0Wn;"a time past a day, and 0Wt, go as timespans"];
    .qunit.assertEquals[(r`u)1;0Wn;"0Wu is the timespan infinity"];
    .qunit.assertEquals[r`ok;09:00:00.000 10:00:00.000 11:00:00.000;"a time within a day is untouched"];
    .qunit.assertEquals[(.uqf.browse_infinite ([] t:enlist -00:00:01.000))`t;enlist -0D00:00:01;"a negative time is a timespan"]};

/ A byte that is not UTF-8 aborts kola's process: it is read back as U+FFFD, valid text is kept.
.qt.qtorq.querypolicy.test_a_string_with_a_byte_that_is_not_utf8_is_made_valid:{[t]
    bad:"\377a\303";
    r:.uqf.browse_infinite ([] s:(bad;"ok \303\251";""); c:"a\377b");
    .qunit.assertEquals[(r`s) 0;"\357\277\275a\357\277\275";"each bad byte one U+FFFD"];
    .qunit.assertEquals[(r`s) 1;"ok \303\251";"valid UTF-8 kept"];
    .qunit.assertEquals[r`c;"a?b";"a char column holds one byte a row: ? for a non-ASCII one"]};

/ kola aborts the process on a general list whose first item is a symbol vector and whose
/ later ones are not: held at every depth, in a column's cell and in a list in a list.
.qt.qtorq.querypolicy.test_a_symbol_first_list_goes_as_strings_at_any_depth:{[t]
    r:.uqf.browse_infinite ([] b:(`x`y;`z); n:1 2);
    .qunit.assertEquals[r`b;((enlist "x";enlist "y");enlist "z");"a symbol atom after a symbol vector goes as a string too"];
    .qunit.assertEquals[(r`n);1 2;"another column is untouched"];
    .qunit.assertEquals[.uqf.browse_infinity ((`x`y;1);2);(((enlist "x";enlist "y");1);2);"a list in a list is held to it"];
    .qunit.assertEquals[.uqf.browse_infinity (`x`y;`z`w);(`x`y;`z`w);"a list of nothing but symbol vectors is one kola reads"]};

.qt.qtorq.querypolicy.test_instruments_satisfies_a_required_column_whatever_else_filters_it:{[t]
    d:.qt.qtorq.querypolicy.book,enlist[`filters]!enlist enlist[`sym]!enlist enlist .uqf.browse_pair[`ne;`ZZZ];
    .qunit.assertEquals[.qt.qtorq.querypolicy.refusal[.qt.qtorq.querypolicy.policy`mkt_orderbook] d;`passed;"instruments names the pair"]};

.qt.qtorq.querypolicy.test_a_comparison_on_a_column_no_policy_requires_is_unaffected:{[t]
    d:.qt.qtorq.querypolicy.book,enlist[`filters]!enlist `sym`bid!(enlist .uqf.browse_pair[`eq;`EURUSD];enlist .uqf.browse_pair[`gt;1.08]);
    p:.qt.qtorq.querypolicy.policy`crypto_markout;
    e:`tablename`starttime`endtime`filters!(`crypto_markout;2026.01.01D00:00;2026.01.01D01:00;
        enlist[`sym]!enlist enlist .uqf.browse_pair[`ne;`ZZZ]);
    .qunit.assertEquals[(.qt.qtorq.querypolicy.refusal[.qt.qtorq.querypolicy.policy`mkt_orderbook] d;.qt.qtorq.querypolicy.refusal[p] e);`passed`passed;"only required columns must narrow"]};

.qt.qtorq.querypolicy.test_an_empty_instruments_list_does_not_count_as_a_filter:{[t]
    .qunit.assertThrows[.checkinputs.checkrequest[.qt.qtorq.querypolicy.policy`mkt_orderbook;`sym;];@[.qt.qtorq.querypolicy.book;`instruments;:;.qt.qtorq.querypolicy.none];
        "querypolicy: mkt_orderbook needs a filter on sym*";"an empty list filters nothing"]};

.qt.qtorq.querypolicy.test_an_aggregate_on_a_raw_only_table_is_refused:{[t]
    agg:.qt.qtorq.querypolicy.book,enlist[`aggregations]!enlist enlist[`count]!enlist`sym;
    .qunit.assertThrows[.checkinputs.checkrequest[.qt.qtorq.querypolicy.policy`mkt_orderbook;`sym;];agg;
        "querypolicy: mkt_orderbook allows raw and this request is aggregate - drop aggregations*";"raw only"]};

.qt.qtorq.querypolicy.test_a_raw_read_on_an_aggregate_only_table_is_refused:{[t]
    p:@[.qt.qtorq.querypolicy.policy`crypto_markout;`operations;:;enlist`aggregate];
    d:`tablename`starttime`endtime!(`crypto_markout;2026.01.01D00:00;2026.01.01D01:00);
    .qunit.assertThrows[.checkinputs.checkrequest[p;`sym;];d;
        "querypolicy: crypto_markout allows aggregate and this request is raw - send aggregations*";"aggregates only"]};

.qt.qtorq.querypolicy.test_only_approved_aggregation_functions_pass_where_a_policy_lists_them:{[t]
    p:@[.qt.qtorq.querypolicy.policy`crypto_markout;`functions;:;`avg`count];
    d:`tablename`starttime`endtime`aggregations!(`crypto_markout;2026.01.01D00:00;2026.01.01D01:00;`avg`max!`markout_bps`markout_bps);
    .qunit.assertThrows[.checkinputs.checkrequest[p;`sym;];d;
        "querypolicy: crypto_markout allows the aggregations avg, count - not max";"max is not on the list"];
    .qunit.assertEquals[.qt.qtorq.querypolicy.refusal[p;@[d;`aggregations;:;enlist[`avg]!enlist`markout_bps]];`passed;"avg is"]};

.qt.qtorq.querypolicy.test_a_filter_value_that_is_an_expression_is_refused_before_it_runs:{[t]
    `.qt.qtorq.querypolicy.ran set 0b;
    run:{`.qt.qtorq.querypolicy.ran set 1b; `EURUSD};
    msg:"querypolicy: mkt_orderbook's filter on sym holds an expression, not a value*";
    eq:.qt.qtorq.querypolicy.book,enlist[`filters]!enlist enlist[`sym]!enlist enlist (=;(run;0));
    .qunit.assertThrows[.checkinputs.checkrequest[.qt.qtorq.querypolicy.policy`mkt_orderbook;`sym;];eq;msg;"(=;(lambda;arg)) narrows nothing"];
    ne:@[eq;`filters;:;enlist[`sym]!enlist enlist (not;in;enlist (run;0))];
    .qunit.assertThrows[.checkinputs.checkrequest[.qt.qtorq.querypolicy.policy`mkt_orderbook;`sym;];ne;msg;"nor inside a not form"];
    .qunit.assertFalse[.qt.qtorq.querypolicy.ran;"refused before anything ran"];
    ok:@[eq;`filters;:;`sym`px!((=;`EURUSD);(within;1.08 1.09))];
    .qunit.assertEquals[.qt.qtorq.querypolicy.refusal[.qt.qtorq.querypolicy.policy`mkt_orderbook;ok];`passed;"atoms and typed lists are values"]};

.qt.qtorq.querypolicy.test_grouping_without_aggregations_is_a_raw_read:{[t]
    p:@[.qt.qtorq.querypolicy.policy`crypto_markout;`operations;:;enlist`aggregate];
    d:`tablename`starttime`endtime`grouping!(`crypto_markout;2026.01.01D00:00;2026.01.01D01:00;`time);
    .qunit.assertThrows[.checkinputs.checkrequest[p;`sym;];d;
        "querypolicy: crypto_markout allows aggregate and this request is raw*";"select cols by time returns every row"]};

.qt.qtorq.querypolicy.test_aggregating_per_row_index_is_a_raw_read:{[t]
    p:@[.qt.qtorq.querypolicy.policy`crypto_markout;`operations;:;enlist`aggregate];
    d:`tablename`starttime`endtime`grouping`aggregations!(`crypto_markout;2026.01.01D00:00;2026.01.01D01:00;`i;`last`last!(`sym;`markout_bps));
    .qunit.assertThrows[.checkinputs.checkrequest[p;`sym;];d;
        "querypolicy: crypto_markout allows aggregate and this request is raw*";"select last.. by i returns every row"]};

.qt.qtorq.querypolicy.test_browse_refuses_a_value_that_is_not_data:{[t]
    .qunit.assertThrows[.uqf.browse_value;({1};0);"browse: a filter value is an atom or a list of one type*";"a lambda and its argument"]};

.qt.qtorq.querypolicy.test_a_parameter_the_policy_cannot_see_into_is_refused:{[t]
    .qunit.assertThrows[.checkinputs.checkprohibited;.qt.qtorq.querypolicy.book,enlist[`postprocessing]!enlist{x};
        "querypolicy: postprocessing not allowed for your role - a postprocessing lambda runs arbitrary q*";"a lambda"];
    .qunit.assertThrows[.checkinputs.checkprohibited;enlist[`sqlquery]!enlist"select from trade";
        "querypolicy: sqlquery not allowed for your role*";"SQL skips the checks"]};

.qt.qtorq.querypolicy.test_a_result_over_the_row_limit_is_refused:{[t]
    .qunit.assertThrows[.dataaccess.checkresponsesize[`tablename`maxrows`maxbytes!(`mkt_orderbook;2;1000000)];([]a:til 3);
        "querypolicy: mkt_orderbook returns at most 2 rows and this result has 3*";"three rows against two"]};

.qt.qtorq.querypolicy.test_a_result_over_the_byte_limit_is_refused:{[t]
    .qunit.assertThrows[.dataaccess.checkresponsesize[`tablename`maxrows`maxbytes!(`mkt_orderbook;1000;100)];([]a:til 100);
        "querypolicy: mkt_orderbook returns at most 100 bytes and this result is*";"800 bytes of longs"]};

.qt.qtorq.querypolicy.test_a_result_within_the_limits_is_returned_unchanged:{[t]
    r:([]a:til 3);
    .qunit.assertEquals[.dataaccess.checkresponsesize[`tablename`maxrows`maxbytes!(`x;3;1000000);r];r;"as merged"]};

.qt.qtorq.querypolicy.test_a_policy_file_allowing_an_unknown_operation_is_refused:{[t]
    f:hsym `$"/tmp/qpoltest_policy_",string[.z.i],".csv";
    f 0:("tablename,role,maxrange,requiredfilters,operations,functions,maxrows,maxbytes,timeout,basis";
        "trades,,0D01:00:00,,raw|everything,,10,10,0D00:00:30,x");
    .qunit.assertThrows[.checkinputs.readquerypolicy;f;
        "querypolicy: trades - operations must be one or more of raw|aggregate";"a typo must not widen access"]};

.qt.qtorq.querypolicy.test_a_policy_file_with_a_missing_limit_is_refused:{[t]
    f:hsym `$"/tmp/qpoltest_policy_",string[.z.i],".csv";
    f 0:("tablename,role,maxrange,requiredfilters,operations,functions,maxrows,maxbytes,timeout,basis";
        "trades,,0D01:00:00,,raw,,,10,0D00:00:30,x");
    .qunit.assertThrows[.checkinputs.readquerypolicy;f;
        "querypolicy: trades - maxrange, maxrows, maxbytes and timeout must all be set and positive";
        "a blank limit is not an unlimited one"]};

/ A bare number was 30 hours on KDB-X and null on PeachQ: no unit, no policy, on both.
.qt.qtorq.querypolicy.test_a_timespan_limit_without_a_unit_is_refused:{[t]
    f:hsym `$"/tmp/qpoltest_policy_",string[.z.i],".csv";
    f 0:("tablename,role,maxrange,requiredfilters,operations,functions,maxrows,maxbytes,timeout,basis";
        "trades,,30,,raw,,10,10,30,x");
    .qunit.assertThrows[.checkinputs.readquerypolicy;f;
        "querypolicy: trades - maxrange, maxrows, maxbytes and timeout must all be set and positive";
        "a bare number is no timespan"]};

/ "N" parses 01:00:00 and 0D01:00 alike on both engines: they are timespans, not bare numbers.
.qt.qtorq.querypolicy.test_a_timespan_limit_without_its_D_is_read:{[t]
    f:hsym `$"/tmp/qpoltest_policy_",string[.z.i],".csv";
    f 0:("tablename,role,maxrange,requiredfilters,operations,functions,maxrows,maxbytes,timeout,basis";
        "trades,,01:00:00,,raw,,10,10,0D00:30,x");
    r:.checkinputs.readquerypolicy f;
    .qunit.assertEquals[(exec first maxrange from r;exec first timeout from r);(0D01:00:00;0D00:30:00);"both forms are timespans"]};

.qt.qtorq.querypolicy.test_a_blank_line_in_the_policy_file_is_not_a_row:{[t]
    f:hsym `$"/tmp/qpoltest_policy_",string[.z.i],".csv";
    f 0:("tablename,role,maxrange,requiredfilters,operations,functions,maxrows,maxbytes,timeout,basis";
        "trades,,0D01:00:00,,raw,,10,10,0D00:00:30,x";"");
    .qunit.assertEquals[exec tablename from .checkinputs.readquerypolicy f;enlist`trades;"the one row, the file still loads"]};

.qt.qtorq.querypolicy.test_a_request_naming_another_instrument_column_is_refused:{[t]
    / TorQ filters instruments on the table's own column, so a request's
    / instrumentcolumn must not satisfy a required filter on another (#2593).
    d:.qt.qtorq.querypolicy.book,enlist[`instrumentcolumn]!enlist`sym;
    .qunit.assertThrows[.checkinputs.checkcolumns[`book;`time];d;
        "querypolicy: mkt_orderbook filters instruments on book - drop instrumentcolumn";"not the column TorQ filters"];
    .qunit.assertEquals[.checkinputs.checkcolumns[`sym;`time;d];d;"the table's own column passes"]};

.qt.qtorq.querypolicy.test_a_request_naming_another_time_column_is_refused:{[t]
    / maxrange bounds the primary time column: `date reads whole days, so a
    / 1 ns window would return the pair's entire day (#2589).
    d:@[.qt.qtorq.querypolicy.book;`endtime;:;2026.01.01D00:00:00.000000001];
    .qunit.assertThrows[.checkinputs.checkcolumns[`sym;`time];d,enlist[`timecolumn]!enlist`date;
        "querypolicy: mkt_orderbook bounds starttime/endtime on time - drop timecolumn";"a whole day for a nanosecond"];
    .qunit.assertThrows[.checkinputs.checkcolumns[`sym;`time];d,enlist[`timecolumn]!enlist`source_time;
        "querypolicy: mkt_orderbook bounds starttime/endtime on time - drop timecolumn";"a column no policy considered"];
    e:d,enlist[`timecolumn]!enlist`time;
    .qunit.assertEquals[.checkinputs.checkcolumns[`sym;`time;e];e;"its own time column passes"]};

.qt.qtorq.querypolicy.test_the_wrapped_checkinputs_holds_an_ordinary_caller_to_the_policy:{[t]
    was:.checkinputs.callerroles;held:.checkinputs.querypolicies;
    .checkinputs.callerroles:{[] `symbol$()};.checkinputs.querypolicies:.qt.qtorq.querypolicy.shipped;
    got:@[.checkinputs.checkinputs;@[.qt.qtorq.querypolicy.book;`endtime;:;2026.01.01D02:00];{x}];
    .checkinputs.callerroles:was;.checkinputs.querypolicies:held;
    .qunit.assertTrue[got like "querypolicy: mkt_orderbook allows at most*";"refused through TorQ's own entry point"]};

.qt.qtorq.querypolicy.test_the_wrapped_checkinputs_lets_a_trusted_role_through:{[t]
    was:.checkinputs.callerroles;held:.checkinputs.querypolicies;
    .checkinputs.callerroles:{[] enlist`admin};.checkinputs.querypolicies:.qt.qtorq.querypolicy.shipped;
    got:.checkinputs.checkinputs @[.qt.qtorq.querypolicy.book;`endtime;:;2026.01.01D02:00];
    .checkinputs.callerroles:was;.checkinputs.querypolicies:held;
    .qunit.assertEquals[got`endtime;2026.01.01D02:00;"admin can run raw q anyway"]};

.qt.qtorq.querypolicy.test_the_wrapped_autojoin_checks_the_merged_result:{[t]
    j:.dataaccess.autojoin enlist[`querypolicy]!enlist`tablename`maxrows`maxbytes!(`x;2;1000000);
    .qunit.assertThrows[j;(([]a:til 2);([]a:til 2));"querypolicy: x returns at most 2 rows and this result has 4*";
        "two backends' rows, merged, then counted"]};

.qt.qtorq.querypolicy.test_access_list_logins_are_read_as_user_and_password:{[t]
    logins:.pm.accesslogins hsym`$"lib/torq-finance-starter-pack/appconfig/passwords/accesslist.txt";
    .qunit.assertTrue[any logins~\:(`admin;"admin");"admin's own password, which .pm checks against"]};

.qt.qtorq.querypolicy.test_an_access_list_line_without_a_colon_is_refused:{[t]
    f:`:/tmp/uqf_pmusers_accesslist.txt;
    f 0: ("admin:secret";"orphan");
    r:@[.pm.accesslogins;f;{"ERR ",x}];
    hdel f;
    .qunit.assertEquals[r;"ERR pmusers: access list entry 2 has no user, : or password - refused, it would be a user with an empty password";"a user with no password is not made administrator"]};

.qt.qtorq.querypolicy.test_an_access_list_line_with_an_empty_password_is_refused:{[t]
    f:`:/tmp/uqf_pmusers_accesslist2.txt;
    f 0: ("admin:secret";"bob:");
    r:@[.pm.accesslogins;f;{"ERR ",x}];
    hdel f;
    .qunit.assertEquals[r;"ERR pmusers: access list entry 2 has no user, : or password - refused, it would be a user with an empty password";"bob: is no administrator"]};

.qt.qtorq.querypolicy.test_the_ordinary_users_hold_only_ordinary_roles:{[t]
    u:.pm.policylogins `:scripts/torqconfig/permissions/gateway_users.csv;
    .qunit.assertEquals[exec role from u;`analyst`quant`browser`analyst;"never admin or administrator - rts, the real-time subscriber (#984), is an analyst"]};


/ .pm as the gateway has it when pmusers.q runs: TorQ's permissions.q and
/ default.q, then the gateway's roles. Reloading permissions.q empties its
/ tables, so each test starts from default.q alone.
.qt.qtorq.querypolicy.pmfresh:{[]
    system "l lib/torq/code/handlers/permissions.q";
    system "l lib/torq/config/permissions/default.q";
    system "l scripts/torqconfig/permissions/gateway.q"}

/ A users file with these lines, read the way pmusers.q reads it.
.qt.qtorq.querypolicy.usersfile:{[lines]
    f:hsym `$"/tmp/qpoltest_users_",string[.z.i],".csv";
    f 0:enlist["user,password,role"],lines;
    .pm.policylogins f}

.qt.qtorq.querypolicy.rolesof:{[u] asc exec role from .pm.userrole where user=u}

.qt.qtorq.querypolicy.test_an_ordinary_user_named_like_a_default_user_gets_only_its_own_role:{[t]
    .qt.qtorq.querypolicy.pmfresh[];
    .pm.setupusers[();.qt.qtorq.querypolicy.usersfile("admin,secret,analyst";"feed,secret,browser")];
    .qunit.assertEquals[.qt.qtorq.querypolicy.rolesof each `admin`feed;(enlist`analyst;enlist`browser);
        "not default.q's admin or systemuser"];
    .qunit.assertEquals[exec groupname from .pm.usergroup where user in `admin`feed;`symbol$();"nor its groups"];
    .qunit.assertFalse[.pm.fchk[`feed;`exit;()];"feed may not stop the gateway"]};

.qt.qtorq.querypolicy.test_a_blank_line_in_the_users_file_is_not_a_user:{[t]
    .qt.qtorq.querypolicy.pmfresh[];
    .pm.setupusers[();.qt.qtorq.querypolicy.usersfile("analyst,analyst,analyst";"";"browser,browser,browser")];
    .qunit.assertEquals[.qt.qtorq.querypolicy.rolesof each `analyst`browser;(enlist`analyst;enlist`browser);"both rows"];
    .qunit.assertTrue[`administrator in .qt.qtorq.querypolicy.rolesof`;"backend replies still pass"]};

.qt.qtorq.querypolicy.test_an_unknown_role_refuses_the_users_file_before_adding_anyone:{[t]
    .qt.qtorq.querypolicy.pmfresh[];
    p:.qt.qtorq.querypolicy.usersfile("analyst,analyst,analyst";"quant,quant,quants");
    .qunit.assertThrows[.pm.setupusers[()];p;"pmusers: no such role - quant (quants)";"naming the row"];
    .qunit.assertEquals[.qt.qtorq.querypolicy.rolesof`analyst;`symbol$();"nobody is half set up"];
    .qunit.assertTrue[all `administrator in/: .qt.qtorq.querypolicy.rolesof each (`;.z.u);"backend replies still pass"]};

/ --- the browser (#889) ----------------------------------------------------

/ A catalog with one unbounded table and one that has a policy row too.
.qt.qtorq.querypolicy.unbounded:`config_change`mkt_orderbook!("a few rows a day";"never used: it has a row")

/ Run f with `name` set to v, then put back whatever was there - or nothing.
.qt.qtorq.querypolicy.with_global:{[name;v;f]
    had:@[{(1b;get x)};name;{[e] (0b;::)}];
    name set v;
    r:@[f;::;{[e] (`failed;e)}];
    $[had 0; name set had 1; ![` sv -1_` vs name;();0b;enlist last ` vs name]];
    if[(2=count r) and `failed~first r; 'last r];
    r}

.qt.qtorq.querypolicy.test_an_unbounded_table_gets_a_row_cap_for_the_browser_alone:{[t]
    u:0!.qt.qtorq.querypolicy.with_global[`.qcat.unbounded;.qt.qtorq.querypolicy.unbounded;{[x] .checkinputs.unboundedpolicies .qt.qtorq.querypolicy.shipped}];
    .qunit.assertEquals[exec tablename from u;enlist `config_change;"mkt_orderbook keeps its real row"];
    p:.checkinputs.resolvepolicy[.qt.qtorq.querypolicy.shipped,2!u;.qt.qtorq.querypolicy.caps;`config_change;enlist`browser];
    .qunit.assertEquals[p`maxrows`requiredfilters;(.checkinputs.browsermaxrows;`symbol$());
        "a row cap, no required filter"];
    .qunit.assertThrows[.checkinputs.resolvepolicy[.qt.qtorq.querypolicy.shipped,2!u;.qt.qtorq.querypolicy.caps;`config_change;];enlist`analyst;
        "querypolicy: config_change has no query policy for your role*";"another role still has none"]};

.qt.qtorq.querypolicy.test_the_synthetic_unbounded_policy_reads_one_day:{[t]
    u:.qt.qtorq.querypolicy.with_global[`.qcat.unbounded;.qt.qtorq.querypolicy.unbounded;{[x] .checkinputs.unboundedpolicies .qt.qtorq.querypolicy.shipped}];
    .qunit.assertEquals[exec maxrange from u;enlist 1D;"a day, not the ceiling"];
    .qt.qtorq.querypolicy.browse_with[first u;{[] .uqf.browse[`config_change;`symbol$();`symbol$();();10;enlist `rdb]}];
    a:.qt.qtorq.querypolicy.asked;
    .qunit.assertEquals[a[`endtime]-a`starttime;1D;"the built request reads one day"]};

.qt.qtorq.querypolicy.test_a_table_with_a_policy_holds_the_browser_to_it:{[t]
    p:.qt.qtorq.querypolicy.with_global[`.qcat.unbounded;.qt.qtorq.querypolicy.unbounded;{[x]
        ps:.qt.qtorq.querypolicy.shipped,.checkinputs.unboundedpolicies .qt.qtorq.querypolicy.shipped;
        .checkinputs.resolvepolicy[ps;.qt.qtorq.querypolicy.caps;`mkt_orderbook;enlist`browser]}];
    .qunit.assertEquals[p`maxrange`requiredfilters;(0D01;enlist`sym);"the file's row, an hour and a sym filter"]};

/ What .uqf.browse asked getdata for.
.qt.qtorq.querypolicy.asked:()

.qt.qtorq.querypolicy.browse_with:{[pol;f]
    `.qt.qtorq.querypolicy.asked set ();
    .qt.qtorq.querypolicy.with_global[`.checkinputs.querypolicyfor;{[p;t] p}[pol];{[f;x]
        .qt.qtorq.querypolicy.with_global[`.dataaccess.getdata;{[d] `.qt.qtorq.querypolicy.asked set d; ([] n:enlist 1)};{[f;x] f[]}[f]]}[f]]}

.qt.qtorq.querypolicy.test_browse_turns_the_browsers_filters_into_getdata_filters:{[t]
    .qt.qtorq.querypolicy.browse_with[.checkinputs.policyceiling;
        {[] .uqf.browse[`mkt_orderbook;`sym`px`sym;`eq`gt`ne;(`EURUSD;1.08;`GBPUSD);500;`rdb`hdb]}];
    f:.qt.qtorq.querypolicy.asked`filters;
    .qunit.assertEquals[key f;`sym`px;"one entry per column"];
    .qunit.assertEquals[f`px;enlist (>;1.08);"an operator name, as getdata's function"];
    .qunit.assertEquals[f`sym;((=;`EURUSD);(not;in;enlist `GBPUSD));"ne is not in"];
    .qunit.assertEquals[.qt.qtorq.querypolicy.asked`sublist`procs;(500;`rdb`hdb);"the row cap and the tiers"]};

.qt.qtorq.querypolicy.test_browse_never_asks_for_more_rows_than_the_policy_allows:{[t]
    / #928: a frontend whose max_rows is above the policy's cap is truncated
    / to the cap, not refused by checkresponsesize after the read.
    .qt.qtorq.querypolicy.browse_with[`maxrange`maxrows!(1D;10);{[] .uqf.browse[`config_change;`symbol$();`symbol$();();50000;enlist `rdb]}];
    .qunit.assertEquals[.qt.qtorq.querypolicy.asked`sublist;10;"the policy's maxrows, not the 50000 asked for"]};

.qt.qtorq.querypolicy.test_browse_returns_the_rows_and_the_cap_it_read_under:{[t]
    / #1255: the caller compares what came back against this cap, so a cut
    / the policy made is not mistaken for a complete result.
    r:.qt.qtorq.querypolicy.browse_with[`maxrange`maxrows!(1D;10);{[] .uqf.browse[`config_change;`symbol$();`symbol$();();50000;enlist `rdb]}];
    .qunit.assertTrue[all `rows`cap in key r;"rows and cap"];
    .qunit.assertEquals[r`cap;10;"the policy's maxrows, not the 50000 asked for"]};

/ With no start the window is the policy's, and the answer looked complete: a table whose rows are older came back empty.
.qt.qtorq.querypolicy.since:{[c;o;v;oldest]
    was:.dataaccess.partdict;
    `.dataaccess.partdict set {[d;x] d}[oldest];
    r:.qt.qtorq.querypolicy.browse_with[`maxrange`maxrows!(1D;10);{[c;o;v;unused] .uqf.browse[`executions;c;o;v;10;`rdb`hdb]}[c;o;v]];
    `.dataaccess.partdict set was;
    r}
.qt.qtorq.querypolicy.test_browse_says_where_its_window_started_when_older_dates_are_held:{[t]
    held:`hdb`rdb!(.z.d-9 1;2#.z.d);
    r:.qt.qtorq.querypolicy.since[`symbol$();`symbol$();();held];
    .qunit.assertEquals[r`since;.qt.qtorq.querypolicy.asked`starttime;"the start getdata was given"];
    r:.qt.qtorq.querypolicy.since[enlist `time;enlist `lt;enlist .z.p-2D;held];
    .qunit.assertEquals[r`since;.qt.qtorq.querypolicy.asked`starttime;"an end alone gives no start"];
    r:.qt.qtorq.querypolicy.since[enlist `time;enlist `ge;enlist .z.p-0D01;held];
    .qunit.assertFalse[`since in key r;"the caller's own start cuts nothing"];
    r:.qt.qtorq.querypolicy.since[`symbol$();`symbol$();();enlist[`rdb]!enlist 2#.z.d];
    .qunit.assertFalse[`since in key r;"nothing older is held"]};

/ 1.13 typed, 1.1300000000000001 stored: `=` finds it, and q's `in` does not.
.qt.qtorq.querypolicy.test_a_floats_in_and_ne_agree_with_its_eq:{[t]
    px:1.1 1.13 1.2+0 2.220446e-016 0;
    .qunit.assertTrue[not px[1] in 1.13;"the stored value is not the typed one"];
    hit:{[px;o;v] p:.uqf.browse_pair[o;v]; $[(not)~p 0; not p[1][px;p 2]; p[0][px;p 1]]}[px];
    .qunit.assertEquals[hit[`eq;1.13];010b;"eq"];
    .qunit.assertEquals[hit[`in;1.13 1.2];011b;"in finds what eq finds"];
    .qunit.assertEquals[hit[`ne;1.13];101b;"ne is the rest"];
    .qunit.assertEquals[hit[`in;`float$()];000b;"in nothing"];
    .qunit.assertEquals[.uqf.browse_pair[`in;`a`b];(in;`a`b);"other types keep q's in, which an attribute serves"]};

.qt.qtorq.querypolicy.test_browse_reads_the_latest_window_the_policy_allows:{[t]
    .qt.qtorq.querypolicy.browse_with[`maxrange`maxrows!(0D01;10);{[] .uqf.browse[`mkt_orderbook;enlist `sym;enlist `eq;enlist `EURUSD;10;enlist `rdb]}];
    .qunit.assertEquals[(.qt.qtorq.querypolicy.asked`endtime)-.qt.qtorq.querypolicy.asked`starttime;0D01;"an hour, ending now"]};

.qt.qtorq.querypolicy.test_a_lower_bound_past_now_is_an_empty_window_not_an_inverted_one:{[t]
    w:.uqf.browse_window[enlist `time;enlist `ge;enlist 2026.12.20D;1D;2026.12.19D03:00];
    .qunit.assertTrue[w[0]<=w[1];"a window TorQ's order check accepts: start not after end"]};

.qt.qtorq.querypolicy.test_browse_takes_its_window_from_the_browsers_time_bounds:{[t]
    w:.uqf.browse_window[`time`time;`ge`lt;(2026.01.01D10:00;2026.01.01D11:00);1D;2026.01.02D00:00];
    .qunit.assertEquals[w;2026.01.01D10:00 2026.01.01D11:00;"the bounds given, not the policy's span"]};

/ #2055: getdata reads its window CLOSED at both ends, so the browser's contract
/ rests on the `time` filters that travel with it. Rows at a, at b (three of
/ them, sharing the instant) and at c, read as getdata reads - `within` - then
/ filtered as browse_pair sends: [a;b) and [b;c) return b's rows exactly once,
/ neither returns c's, and together they are [a;c). Run at ms, us and ns
/ alignment, so no bound is a tick away from the event.
.qt.qtorq.querypolicy.read_as_getdata:{[ts;lo;hi]
    w:.uqf.browse_window[`time`time;`ge`lt;(lo;hi);1D;2026.01.02D00:00];
    in_closed:ts within w;
    pg:.uqf.browse_pair[`ge;lo];
    pl:.uqf.browse_pair[`lt;hi];
    in_closed and (pg[0][ts;pg 1]) and pl[0][ts;pl 1]}

.qt.qtorq.querypolicy.check_adjacent:{[u]
    b:2026.01.02D00:00:00.000000000;
    a:b-u; c:b+u;
    ts:a,b,b,b,c;
    left:ts where .qt.qtorq.querypolicy.read_as_getdata[ts;a;b];
    right:ts where .qt.qtorq.querypolicy.read_as_getdata[ts;b;c];
    whole:ts where .qt.qtorq.querypolicy.read_as_getdata[ts;a;c];
    .qunit.assertEquals[left;enlist a;"[a;b) has a and none of b's rows, at ",string u];
    .qunit.assertEquals[right;3#b;"[b;c) has all three rows at b and not c's, at ",string u];
    .qunit.assertEquals[left,right;whole;"the two requests concatenate to the combined one, at ",string u]}

.qt.qtorq.querypolicy.test_adjacent_browser_windows_compose_and_the_shared_instant_comes_back_once:{[t]
    .qt.qtorq.querypolicy.check_adjacent each 0D00:00:00.001000000 0D00:00:00.000001000 0D00:00:00.000000001;
    }

/ #2034: `time in [...]` bounds the window, from the earliest instant to the
/ latest. It used to find no bound and read "the latest maxrange ending now",
/ so instants older than that came back as a complete-looking empty result.
/ The frontend sends each instant as a one-item timestamp vector (#1371).
.qt.qtorq.querypolicy.test_browse_takes_its_window_from_a_time_in_list:{[t]
    asked:2026.10.02D10:00 2026.10.01D10:00;
    w:.uqf.browse_window[enlist `time;enlist `in;enlist enlist each asked;1D;2026.11.04D00:00];
    .qunit.assertEquals[w;asc asked;"the earliest instant to the latest, not the policy's latest span"]};

/ #3588: a timestamp typed to the millisecond reaches q as `within` its two inclusive bounds (queries._cut_stamp):
/ it bounds the window the same way, and `notwithin` is `not within`.
.qt.qtorq.querypolicy.test_browse_reads_a_cut_timestamp_as_a_within_interval:{[t]
    lo:2026.10.02D10:00:00.123000000;
    hi:2026.10.02D10:00:00.123999999;
    v:(enlist lo;enlist hi);
    .qunit.assertEquals[.uqf.browse_window[enlist `time;enlist `within;enlist v;1D;2026.11.04D00:00];(lo;hi);"the window is the interval"];
    .qunit.assertEquals[.uqf.browse_pair[`within;v];(within;lo,hi);"within the two bounds"];
    .qunit.assertEquals[.uqf.browse_pair[`notwithin;v];(not;within;lo,hi);"not within them"];
    .qunit.assertEquals[.uqf.browse_window[enlist `time;enlist `notwithin;enlist v;1D;2026.11.04D00:00];(2026.11.03D00:00;2026.11.04D00:00);"its complement bounds nothing"]};

/ E05: a `date` filter - the one filter a table only the HDB holds has - chose no
/ window, so an older date read "the latest span ending now" and found nothing.
.qt.qtorq.querypolicy.test_browse_takes_its_window_from_a_date_condition:{[t]
    now:2026.12.11D16:00;
    .qunit.assertEquals[.uqf.browse_window[enlist `date;enlist `eq;enlist 2026.01.02;1D;now];2026.01.02D 2026.01.03D;
        "date eq d reads the day"];
    .qunit.assertEquals[.uqf.browse_window[`date`date;`ge`lt;(2026.01.02;2026.01.05);1D;now];2026.01.02D 2026.01.05D;
        "[d1; d2) is d1's midnight to d2's"];
    .qunit.assertEquals[.uqf.browse_window[`date`date;`gt`le;(2026.01.02;2026.01.05);1D;now];2026.01.03D 2026.01.06D;
        "gt starts after the day, le includes it"];
    .qunit.assertEquals[.uqf.browse_window[enlist `date;enlist `in;enlist 2026.01.02 2026.01.09;1D;now];2026.01.02D 2026.01.10D;
        "an in list is its first day to the end of its last"];
    .qunit.assertEquals[.uqf.browse_window[`date`time;`eq`ge;(2026.01.02;2026.01.02D10:00);1D;now];2026.01.02D10:00 2026.01.03D;
        "a time bound narrows the day"];
    .qunit.assertEquals[.uqf.browse_window[enlist `date;enlist `ne;enlist 2026.01.02;1D;now];(now-1D;now);
        "ne bounds nothing, so the policy's latest span stands"]};

.qt.qtorq.querypolicy.test_browse_hands_getdata_the_window_of_a_date_filter:{[t]
    .qt.qtorq.querypolicy.browse_with[`maxrange`maxrows!(1D;10);
        {[] .uqf.browse[`trades_copy;enlist `date;enlist `eq;enlist 2026.01.02;100;enlist `hdb]}];
    d:.qt.qtorq.querypolicy.asked;
    .qunit.assertEquals[d`starttime`endtime;2026.01.02D 2026.01.03D;"getdata reads the day asked, not the latest span"]};

.qt.qtorq.querypolicy.test_browse_hands_getdata_a_window_covering_every_time_in_instant:{[t]
    .qt.qtorq.querypolicy.browse_with[`maxrange`maxrows!(1D;10);
        {[] .uqf.browse[`crypto_markout;enlist `time;enlist `in;enlist enlist each 2026.10.01D10:00 2026.10.01D12:00;1000;`rdb`hdb]}];
    d:.qt.qtorq.querypolicy.asked;
    .qunit.assertEquals[d`starttime`endtime;2026.10.01D10:00 2026.10.01D12:00;"getdata's window holds both instants"]};

/ A list spanning more than maxrange is held to the policy like any other
/ window: refused with the policy's own words, not answered with nothing.
.qt.qtorq.querypolicy.test_a_time_in_list_wider_than_maxrange_is_refused_by_the_policy:{[t]
    w:.uqf.browse_window[enlist `time;enlist `in;enlist enlist each 2026.10.01D10:00 2026.10.03D10:00;1D;2026.11.04D00:00];
    req:`tablename`starttime`endtime`instruments!(`mkt_orderbook;w 0;w 1;`EURUSD);
    .qunit.assertThrows[.checkinputs.checkrequest[.qt.qtorq.querypolicy.policy`mkt_orderbook;`sym];req;
        "*per request and this one covers 2D00:00:00.000000000*";"the policy's refusal, naming the span"]};

.qt.qtorq.querypolicy.test_browse_refuses_an_unknown_operator:{[t]
    .qunit.assertThrows[{.uqf.browse[`t;enlist `sym;enlist `like;enlist "E*";10;enlist `rdb]};::;
        "uqf.browse: unknown operator like";"named, not run"]};

/ #1042: the frontend sends a guid as a char vector (kola cannot encode a
/ Python uuid, and a str would be a symbol). The filter getdata gets must hold
/ a guid, or the read fails with 'type. Applied here to an etl_coverage-shaped
/ table through TorQ's own extractfilters, the step getdata takes.
.qt.qtorq.querypolicy.coverage:([] run_id:"G"$("8c6b8b64-6815-6084-0a3e-178401251b68";"0a3e1784-0125-1b68-8c6b-8b6468156084";"11111111-2222-3333-4444-555555555555"); dataset:`a`b`c)

.qt.qtorq.querypolicy.filtered:{[f] ?[.qt.qtorq.querypolicy.coverage;.eqp.extractfilters[enlist[`filters]!enlist f;.eqp.queryparams]`filters;0b;()]}

.qt.qtorq.querypolicy.test_browse_filters_etl_coverage_on_a_guid_run_id:{[t]
    .qt.qtorq.querypolicy.browse_with[.checkinputs.policyceiling;
        {[] .uqf.browse[`etl_coverage;enlist `run_id;enlist `eq;enlist "8c6b8b64-6815-6084-0a3e-178401251b68";10;enlist `rdb]}];
    .qunit.assertEquals[type last first .qt.qtorq.querypolicy.asked[`filters]`run_id;-2h;"a guid, not the chars it was sent as"];
    r:.qt.qtorq.querypolicy.filtered .qt.qtorq.querypolicy.asked`filters; .qunit.assertEquals[r`dataset;enlist `a;"the one run asked for"]};

.qt.qtorq.querypolicy.test_browse_filters_etl_coverage_on_a_list_of_guid_run_ids:{[t]
    .qt.qtorq.querypolicy.browse_with[.checkinputs.policyceiling;{[] ids:("8c6b8b64-6815-6084-0a3e-178401251b68";"11111111-2222-3333-4444-555555555555");
        .uqf.browse[`etl_coverage;`run_id`run_id;`in`ne;(ids;last ids);10;enlist `rdb]}];
    r:.qt.qtorq.querypolicy.filtered .qt.qtorq.querypolicy.asked`filters; .qunit.assertEquals[r`dataset;enlist `a;"in, then ne, both on guids"]};

.qt.qtorq.querypolicy.test_a_symbol_value_on_a_guid_column_is_the_type_error_1042_fixed:{[t]
    .qunit.assertThrows[{.qt.qtorq.querypolicy.filtered enlist[`run_id]!enlist enlist (=;`$"8c6b8b64-6815-6084-0a3e-178401251b68")};::;
        "type";"why the value must be parsed"]};

/ #1391: the frontend sends an `in` list for a short column as a short
/ vector - KDB-X refuses `1 2h in 1 2j` with 'type, so the longs it sent
/ before failed every such read. browse must hand the vector to getdata as
/ it came, for the filter to match the column by its own type.
.qt.qtorq.querypolicy.lots:([] lots:1 2 3h; dataset:`a`b`c)

.qt.qtorq.querypolicy.test_browse_filters_a_short_column_on_a_short_in_list:{[t]
    .qt.qtorq.querypolicy.browse_with[.checkinputs.policyceiling;{[] .uqf.browse[`lots;`lots`lots;`in`ne;(1 3h;3j);10;enlist `rdb]}];
    f:.qt.qtorq.querypolicy.asked`filters;
    .qunit.assertEquals[first f`lots;(in;1 3h);"the short vector, not widened"];
    r:?[.qt.qtorq.querypolicy.lots;.eqp.extractfilters[enlist[`filters]!enlist f;.eqp.queryparams]`filters;0b;()];
    .qunit.assertEquals[r`dataset;enlist `a;"in on shorts, then ne with a long atom"]};

.qt.qtorq.querypolicy.test_under_site_auth_pmusers_leaves_the_sites_pm_alone:{[t]
    / #1847: on a site whose .pm is its own (UQF_SITE_AUTH), pmusers.q neither
    / reads a starter-pack access list - there is none - nor reassigns roles.
    / Without the guard this load reads KDBAPPCONFIG's accesslist and fails.
    had:`enabled in key `.pm;
    was:@[value;`.pm.enabled;0b];
    .pm.enabled:1b;
    setenv[`UQF_SITE_AUTH;enlist"1"];
    loaded:@[{system x;`loaded};"l scripts/torqcode/handlers/pmusers.q";{[e] `$e}];
    setenv[`UQF_SITE_AUTH;""];
    $[had;.pm.enabled:was;delete enabled from `.pm];
    .qunit.assertEquals[loaded;`loaded;"the site's .pm users are left as they are"]};


/ FE-5: a long past 2^53 beside an infinity cannot be cast to float (it rounds) or sent as a
/ mixed list (kola cannot decode one as a table column): the read is refused, naming why.
.qt.qtorq.querypolicy.test_a_long_id_past_2_53_beside_an_infinity_is_refused:{[t]
    .qunit.assertThrows[.uqf.browse_infinite;([] order_id:9007199254740993 9007199254740995 0W; px:1.1 1.2 1.3);"*past 2^53*";"a column kola cannot carry is refused"];
    r:.uqf.browse_infinite ([] order_id:9007199254740993 9007199254740995 5; px:1.1 1.2 1.3);
    .qunit.assertEquals[r`order_id;9007199254740993 9007199254740995 5;"no infinity: untouched"];
    r:.uqf.browse_infinite ([] order_id:7 0W; px:1.1 1.2);
    .qunit.assertEquals[r`order_id;7 0w;"a small long beside an infinity is still cast"]};


/ #1: a granted call's arguments are data. TorQ checks only the head of a string query and
/ then values the whole string, so the old {1b} paramchecks let a nested lambda run.
.qt.qtorq.querypolicy.pmnames:`.uqf.browse`.dataaccess.getdata`.checkinputs.querypolicyfor

/ .pm on, with stand-ins for the three granted calls and a browser and an analyst; pmrestore puts
/ everything back, as other tests in this file read the real .uqf.browse.
.qt.qtorq.querypolicy.pmstubs:{[]
    n:.qt.qtorq.querypolicy.pmnames where {@[{get x;1b};x;0b]} each .qt.qtorq.querypolicy.pmnames;
    `.qt.qtorq.querypolicy.saved set n!get each n;
    .qt.qtorq.querypolicy.pmfresh[];
    .pm.enabled:1b;
    `.uqf.browse set {[t;fc;fo;fv;lim;procs] `browsed};
    `.dataaccess.getdata set {[d] `gotdata};
    `.checkinputs.querypolicyfor set {[t] `pol};
    .pm.adduser[`browser;`local;`md5;md5 "browser"]; .pm.assignrole[`browser;`browser];
    .pm.adduser[`analyst;`local;`md5;md5 "analyst"]; .pm.assignrole[`analyst;`analyst];
    `.qt.qtorq.querypolicy.pwned set 0b}

.qt.qtorq.querypolicy.pmrestore:{[]
    .pm.enabled:0b;
    {$[x in key .qt.qtorq.querypolicy.saved; x set .qt.qtorq.querypolicy.saved x; ![` sv -1_` vs x;();0b;enlist last ` vs x]]} each .qt.qtorq.querypolicy.pmnames;
    .qt.qtorq.querypolicy.pmfresh[]}

.qt.qtorq.querypolicy.test_a_string_query_with_a_nested_expression_is_refused_for_every_ordinary_role:{[t]
    .qt.qtorq.querypolicy.pmstubs[];
    p:"*constants only*";
    .qunit.assertThrows[.pm.requ[`browser;];".uqf.browse[`t;();();();{`.qt.qtorq.querypolicy.pwned set 1b;10}[];`rdb]";p;"browser, lambda"];
    .qunit.assertThrows[.pm.requ[`analyst;];".dataaccess.getdata[(`.qt.qtorq.querypolicy.pwned set 1b;`tablename`x!(`a;1))1]";p;"analyst, expression"];
    .qunit.assertThrows[.pm.requ[`analyst;];".checkinputs.querypolicyfor[get`.pm.user]";p;"a variable reference"];
    .qunit.assertThrows[.pm.requ[`analyst;];".checkinputs.querypolicyfor[.pm.fchk[`a;`b;()]]";p;"a call"];
    .qunit.assertFalse[.qt.qtorq.querypolicy.pwned;"nothing ran"];
    .qt.qtorq.querypolicy.pmrestore[]};

/ A query whose head is not a name skipped the guard and TorQ ran it as the caller.
.qt.qtorq.querypolicy.test_a_query_that_does_not_start_with_a_named_call_is_refused_for_an_ordinary_role:{[t]
    .qt.qtorq.querypolicy.pmstubs[];
    p:"pm: this role may only call a named function*";
    s:{[p;u;q] .qunit.assertThrows[.pm.requ[u;];q;p;"refused before it runs: ",-3!q]}[p];
    s[`browser;] each ("{`.qt.qtorq.querypolicy.pwned set 1b}[]";"{`.qt.qtorq.querypolicy.pwned set 1b}[`x]";
        "@[{`.qt.qtorq.querypolicy.pwned set 1b};::]";"(`.qt.qtorq.querypolicy.pwned set 1b;.checkinputs.querypolicyfor[`t])";
        ".checkinputs.querypolicyfor[`t];`.qt.qtorq.querypolicy.pwned set 1b";"`.qt.qtorq.querypolicy.pwned set 1b";
        ({`.qt.qtorq.querypolicy.pwned set 1b};::);({`.qt.qtorq.querypolicy.pwned set 1b};`x));
    s[`analyst;] each ("{exec password from get`.pm.user}[]";"select from .pm.user";"@[{1};::]");
    .qunit.assertFalse[.qt.qtorq.querypolicy.pwned;"nothing ran"];
    .qt.qtorq.querypolicy.pmrestore[]};

/ A process login (systemuser only, as under UQF_SITE_AUTH) hands the gateway backend replies.
.qt.qtorq.querypolicy.test_a_systemuser_login_may_send_a_reply_with_file_symbols_and_an_ordinary_one_may_not:{[t]
    .qt.qtorq.querypolicy.pmstubs[];
    `.gw.addserverresult set {[q;r] `stored};
    .pm.grantfunction[`.gw.addserverresult;`systemuser;{1b}];
    .pm.adduser[`proc;`local;`md5;md5 "proc"]; .pm.assignrole[`proc;`systemuser];
    a:(".gw.addserverresult";1;([] s:`:x`y;v:1 2;c:("ab";"cd")));
    .qunit.assertEquals[.pm.requ[`proc;a];`stored;"a reply with a :-leading symbol cell and strings"];
    .qunit.assertThrows[.pm.requ[`browser;];a;"pm: a query for this role carries constants only*";"an ordinary role is still held to the guard"];
    ![`.gw;();0b;enlist`addserverresult];
    .qt.qtorq.querypolicy.pmrestore[]};

.qt.qtorq.querypolicy.test_a_value_call_with_a_function_argument_is_refused:{[t]
    .qt.qtorq.querypolicy.pmstubs[];
    .qunit.assertThrows[.pm.requ[`browser;];(".uqf.browse";`t;`time;`ge;(2026.01.01D00:00;`EURUSD);100;{1});"pm: a query for this role carries constants only*";"a lambda among the arguments"];
    .qunit.assertThrows[.pm.requ[`analyst;];(".dataaccess.getdata";`tablename`f!(`a;{1}));"pm: a query for this role carries constants only*";"a lambda in getdata's dictionary"];
    .qt.qtorq.querypolicy.pmrestore[]};

.qt.qtorq.querypolicy.test_the_frontends_data_calls_still_pass:{[t]
    .qt.qtorq.querypolicy.pmstubs[];
    a:(".uqf.browse";`t;`time`sym;`ge`eq;(2026.01.01D00:00;`EURUSD);100;`rdb`hdb);
    .qunit.assertEquals[.pm.requ[`browser;a];`browsed;"browse, mixed filter values"];
    .qunit.assertEquals[.pm.requ[`browser;(".checkinputs.querypolicyfor";`t)];`pol;"the policy"];
    d:`tablename`starttime`endtime`filters`aggregations`procs!(`t;2026.01.01D00:00;2026.01.01D01:00;enlist[`sym]!enlist enlist((=);`EURUSD);enlist[`last]!enlist`px;`rdb);
    .qunit.assertEquals[.pm.requ[`analyst;(".dataaccess.getdata";d)];`gotdata;"getdata's dictionary"];
    .qunit.assertEquals[.pm.requ[`browser;".uqf.browse[`t;`a`b;`eq`ge;();5;`rdb]"];`browsed;"a string of constants"];
    .qt.qtorq.querypolicy.pmrestore[]};

/ #2: checkinputs.csv names .checkinputs.checkprocs for `procs`, and TorQ defines it nowhere, so every
/ read .uqf.browse sent (it always carries procs) threw '.checkinputs.checkprocs.
.qt.qtorq.querypolicy.test_a_request_with_procs_passes_the_checkprocs_check_TorQ_names:{[t]
    ct:{[v;d;p] if[not (type d p) in v; '"type"]; d};
    r:.qt.qtorq.querypolicy.with_global[`.checkinputs.checktype;ct;{[x]
        .qt.qtorq.querypolicy.with_global[`.gw.servers;.qt.qtorq.querypolicy.tiers;{[x]
            d:`tablename`starttime`endtime`procs!(`mkt_orderbook;2026.01.01D23:00;2026.01.02D01:00;`rdb`hdb);
            (.checkinputs.checkprocs[d;`procs]~@[d;`procs;reverse];
             .[.checkinputs.checkprocs;(@[d;`procs;:;`nope];`procs);{x}];
             .[.checkinputs.checkprocs;(@[d;`procs;:;"rdb"];`procs);{x}])}]}];
    .qunit.assertTrue[r 0;"rdb and hdb are the gateway's own tiers, and both hold the window: kept, oldest dates first"];
    .qunit.assertEquals[r 1;"checkprocs: no such server type nope";"an unknown tier is refused by name"];
    .qunit.assertEquals[r 2;"type";"not a symbol"]}

/ #3: getdata defers the client's reply (-30!) and sends what the join function returns, so
/ .uqf.browse's own return value is discarded: the wrapped autojoin builds the browser's reply.
/ For every read .uqf.browse sends, the trusted login's too (uqs data diff and POST /compare
/ read as admin), which no policy check marks.
.qt.qtorq.querypolicy.test_the_browsers_reply_is_built_by_the_join_not_by_browse:{[t]
    lim:`tablename`maxrows`maxbytes!(`x;10;1000000);
    tab:([] a:1 2; n:5 0W);
    / what the gateway sends the client: the join function's result over the backends' results,
    / the join built while .uqf.browse calls getdata
    sent:{[b;o;res] .uqf.browsing:b; j:.dataaccess.autojoin o; .uqf.browsing:0b; j res};
    b:sent[1b;`querypolicy`sublist!(lim;7);enlist tab];
    .qunit.assertEquals[key b;`rows`cap;"a dictionary, not a bare table"];
    .qunit.assertEquals[b`cap;7;"the cap the read ran under"];
    .qunit.assertEquals[(b`rows)`n;5 0w;"the infinity survives kola"];
    .qunit.assertEquals[key sent[1b;enlist[`sublist]!enlist 7;enlist tab];`rows`cap;"a trusted caller of browse, unchecked by a policy, gets the same reply"];
    o:sent[0b;enlist[`querypolicy]!enlist lim;enlist tab];
    .qunit.assertEquals[o;tab;"any other caller still gets the table"]};

.qt.qtorq.querypolicy.test_browse_is_unmarked_after_a_read_that_failed:{[t]
    .qt.qtorq.querypolicy.with_global[`.dataaccess.getdata;{[d] '"refused"};{[x]
        @[.uqf.browse[`config_change;`symbol$();`symbol$();();7;];enlist `rdb;{x}]}];
    .qunit.assertFalse[.uqf.browsing;"the next getdata, from anyone, is not built as a browse reply"]};

.qt.qtorq.querypolicy.test_browse_passes_on_a_reply_getdata_already_built:{[t]
    reply:`rows`cap!(([] a:1 2);7);
    r:.qt.qtorq.querypolicy.with_global[`.dataaccess.getdata;{[r;req] r}[reply];{[x] .uqf.browse[`config_change;`symbol$();`symbol$();();7;enlist `rdb]}];
    .qunit.assertEquals[r;reply;"not wrapped twice"]};

/ #4 and #5: an aggregate-only policy is not bypassed by a bucket finer than the data, or by an
/ aggregation that returns a column as one row.
.qt.qtorq.querypolicy.aggonly:{[]
    @[.qt.qtorq.querypolicy.policy`crypto_markout;`operations;:;enlist`aggregate]}

.qt.qtorq.querypolicy.markout:`tablename`starttime`endtime!(`crypto_markout;2026.01.01D00:00;2026.01.01D01:00)

.qt.qtorq.querypolicy.test_a_timebar_finer_than_the_minimum_is_refused_for_an_aggregate_only_policy:{[t]
    / TorQ's map (lib/torq/code/dataaccess/schema.q), which the tests do not load
    tb:`nanosecond`microsecond`second`minute!1 1000 1000000000 60000000000;
    .qt.qtorq.querypolicy.with_global[`.schema.timebarmap;tb;{[x]
        a:enlist[`last]!enlist`px`size;
        d:.qt.qtorq.querypolicy.markout,`aggregations`timebar!(a;(1;`nanosecond;`time));
        p:.qt.qtorq.querypolicy.aggonly[];
        .qunit.assertThrows[.checkinputs.checkrequest[p;`sym;];d;"*finer than 0D00:00:01*";"1ns"];
        .qunit.assertThrows[.checkinputs.checkrequest[p;`sym;];@[d;`timebar;:;(500;`microsecond;`time)];"*finer than*";"500us"];
        .qunit.assertEquals[.qt.qtorq.querypolicy.refusal[p;@[d;`timebar;:;(1;`second;`time)]];`passed;"a second is the minimum"];
        .qunit.assertEquals[.qt.qtorq.querypolicy.refusal[p;@[d;`timebar;:;(5;`minute;`time)]];`passed;"a minute"];
        / a policy that allows raw loses nothing to a fine bucket
        .qunit.assertEquals[.qt.qtorq.querypolicy.refusal[.qt.qtorq.querypolicy.policy`crypto_markout;d];`passed;"raw allowed: nothing to protect"]}]}

.qt.qtorq.querypolicy.test_a_distinct_aggregation_is_a_raw_read_for_an_aggregate_only_policy:{[t]
    p:.qt.qtorq.querypolicy.aggonly[];
    d:.qt.qtorq.querypolicy.markout,enlist[`aggregations]!enlist enlist[`distinct]!enlist`px;
    .qunit.assertThrows[.checkinputs.checkrequest[p;`sym;];d;"*allows aggregate and this request is raw*";"distinct returns a column"];
    ok:.qt.qtorq.querypolicy.markout,enlist[`aggregations]!enlist enlist[`last]!enlist`px;
    .qunit.assertEquals[.qt.qtorq.querypolicy.refusal[p;ok];`passed;"last is still an aggregate"]}

/ --- the per-tier split (TorQ's routing under the policy) -----------------

/ A gateway's tiers: the rdb holds today, the hdb half a year to yesterday and a dataset only it has.
.qt.qtorq.querypolicy.tiers:([] servertype:`rdb`hdb;
    attributes:(`tables`partition!(enlist`mkt_orderbook;enlist 2026.01.02);`tables`partition!(`mkt_orderbook`wd;2025.06.01+til 215)))
.qt.qtorq.querypolicy.today:`tablename`starttime`endtime!(`mkt_orderbook;2026.01.02D11:00;2026.01.02D12:00)

/ What getdata sends each tier for a request naming procs: checkprocs, then the split.
.qt.qtorq.querypolicy.legs:{[d]
    ct:{[v;d;p] if[not (type d p) in v; '"type"]; d};
    .qt.qtorq.querypolicy.with_global[`.checkinputs.checktype;ct;{[d;x]
        .qt.qtorq.querypolicy.with_global[`.gw.servers;.qt.qtorq.querypolicy.tiers;{[d;x]
            d:.checkinputs.checkprocs[d;`procs];
            (d`procs;.dataaccess.adjustqueries[d;.dataaccess.partdict d])}[d]]}[d]]}

.qt.qtorq.querypolicy.test_each_tier_reads_only_the_window_the_policy_checked:{[t]
    / across midnight, both tiers hold part of it
    d:`tablename`starttime`endtime`procs!(`mkt_orderbook;2026.01.01D23:00;2026.01.02D01:00;`rdb`hdb);
    lt:last .qt.qtorq.querypolicy.legs d;
    .qunit.assertEquals[lt[`hdb]`starttime`endtime;2026.01.01D23:00 2026.01.01D23:59:59.999999999;"the hdb from the asked start, not its first partition"];
    .qunit.assertEquals[lt[`rdb]`starttime`endtime;2026.01.02D00:00 2026.01.02D01:00;"the rdb from its midnight to the asked end"];
    dd:@[d;`starttime`endtime;:;2026.01.01 2026.01.02];
    ld:last .qt.qtorq.querypolicy.legs dd;
    .qunit.assertEquals[ld[`hdb]`starttime`endtime;2026.01.01D00:00 2026.01.01D23:59:59.999999999;"date bounds: the hdb reads the asked days it alone holds, not its history"];
    .qunit.assertEquals[ld[`rdb]`starttime`endtime;2026.01.02D00:00 2026.01.02D23:59:59.999999999;"and the rdb the rest"];
    / review: a datetime window was never clipped, and the hdb read its whole history
    lz:last .qt.qtorq.querypolicy.legs @[d;`starttime`endtime;:;2026.01.01T23:00 2026.01.02T01:00];
    .qunit.assertEquals[lz[`hdb]`starttime`endtime;2026.01.01D23:00 2026.01.01D23:59:59.999999999;"datetime bounds: the hdb reads its part of the asked window, not its history"]};

/ Both tiers stay named - the rdb adds `date` to its rows only when read beside another tier, so
/ dropping the hdb would change the reply's columns - and the hdb's leg reads an instant no
/ table holds a row at.
.qt.qtorq.querypolicy.test_a_window_on_one_tier_reads_nothing_from_the_other:{[t]
    r:.qt.qtorq.querypolicy.legs .qt.qtorq.querypolicy.today,enlist[`procs]!enlist`rdb`hdb;
    .qunit.assertEquals[r 0;`hdb`rdb;"both tiers named, oldest dates first whatever the order asked"];
    .qunit.assertEquals[(r 1)[`rdb]`starttime`endtime;2026.01.02D11:00 2026.01.02D12:00;"the rdb reads the window asked"];
    .qunit.assertEquals[(r 1)[`hdb]`starttime`endtime;2#1800.01.01D00:00;"the hdb an instant nothing is stamped at"]};

/ The hand-over at the end of a day: the rdb holds the day that ended beside the new one until it reloads, the hdb gets it
/ before that. Whatever each holds, every instant of a window is in exactly one leg, on a tier that has its rows.
.qt.qtorq.querypolicy.handover:{[hdb_to;rdb_dates;window]
    tiers:([] servertype:`rdb`hdb;
        attributes:(`tables`partition!(enlist`mkt_orderbook;rdb_dates);`tables`partition!(enlist`mkt_orderbook;2025.12.01+til 1+hdb_to-2025.12.01)));
    d:`tablename`starttime`endtime`procs!(`mkt_orderbook;window 0;window 1;`rdb`hdb);
    lt:.qt.qtorq.querypolicy.with_global[`.gw.servers;tiers;{[d;u] .dataaccess.adjustqueries[d;.dataaccess.partdict d]}[d]];
    raze {x`starttime`endtime} each lt `hdb`rdb}
.qt.qtorq.querypolicy.test_a_row_is_read_once_at_every_moment_of_the_end_of_day:{[t]
    two:2026.01.01 2026.01.02;
    w:2026.01.01D22:00 2026.01.02D02:00;
    eve:2026.01.01D22:00 2026.01.01D23:59:59.999999999;
    morn:2026.01.02D00:00 2026.01.02D02:00;
    none:2#1800.01.01D00:00;
    .qunit.assertEquals[.qt.qtorq.querypolicy.handover[2025.12.31;enlist 2026.01.01;w];none,w;"before the roll: the rdb"];
    .qunit.assertEquals[.qt.qtorq.querypolicy.handover[2025.12.31;two;w];none,w;"rolled, not yet written: the rdb still"];
    .qunit.assertEquals[.qt.qtorq.querypolicy.handover[2026.01.01;two;w];eve,morn;"the hdb has the day, the rdb not dropped it: one of them"];
    .qunit.assertEquals[.qt.qtorq.querypolicy.handover[2026.01.01;enlist 2026.01.02;w];eve,morn;"dropped"];
    .qunit.assertEquals[.qt.qtorq.querypolicy.handover[2026.01.01;two;2026.01.01 2026.01.01];2026.01.01D00:00 2026.01.01D23:59:59.999999999,none;"a window of dates, both holding it"]};

/ A request that arrives while the WDB's reload runs was held by TorQ and run as it was split before: the day that ended was on
/ neither side, and nothing said so.
.qt.qtorq.querypolicy.test_the_day_that_ended_is_refused_while_it_is_being_saved:{[t]
    ask:{[eod;procs;w]
        d:`tablename`starttime`endtime!(`mkt_orderbook;w 0;w 1);
        part:`hdb`rdb!(2025.12.01 2025.12.31;2026.01.01 2026.01.02);
        .qt.qtorq.querypolicy.with_global[`.gw.eod;eod;{[d;procs;part;u]
            @[{[d;procs;part] if[not count procs; :.dataaccess.attributesrouting[d;part]]; .dataaccess.adjustqueries[d,enlist[`procs]!enlist procs;part]; procs}[d;;part];procs;{x}]}[d;procs;part]]};
    said:"querypolicy: mkt_orderbook - unable to query multiple servers during eod reload: 2026.01.01 is being saved, ask again in a moment";
    both:`hdb`rdb;
    .qunit.assertEquals[ask[1b;both;2025.12.31 2026.01.02];said;"both tiers, by dates"];
    .qunit.assertEquals[ask[1b;both;2026.01.01D22:00 2026.01.02D02:00];said;"by instants"];
    .qunit.assertEquals[ask[1b;();2026.01.01D01:00 2026.01.01D05:00];said;"no tiers named, routed to the rdb, which may have dropped it"];
    .qunit.assertEquals[ask[1b;();2025.12.30 2025.12.31];enlist `hdb;"a window without that day is routed as ever"];
    .qunit.assertEquals[ask[1b;();2026.01.02D01:00 2026.01.02D05:00];enlist `rdb;"and the new day"];
    .qunit.assertEquals[ask[0b;();2025.12.31 2026.01.02];both;"no reload: nothing is refused"]};

/ A stack that rolls at 17:00 holds the evening under the next date, on the rdb.
.qt.qtorq.querypolicy.test_the_tiers_split_where_the_plant_rolls:{[t]
    r:.qt.qtorq.querypolicy.with_global[`.eodtime.rolltimeoffset;-0D07;{[u]
        (.qt.qtorq.querypolicy.handover[2026.01.01;enlist 2026.01.02;2026.01.01D16:00 2026.01.01D20:00];
         .dataaccess.attributesrouting[`tablename`starttime`endtime!(`mkt_orderbook;2026.01.01D18:00;2026.01.01D20:00);`hdb`rdb!(2025.12.01 2026.01.01;2026.01.02 2026.01.02)])}];
    .qunit.assertEquals[r 0;2026.01.01D16:00 2026.01.01D16:59:59.999999999 2026.01.01D17:00 2026.01.01D20:00;"split at the roll, not at midnight"];
    .qunit.assertEquals[(),r 1;enlist `rdb;"an evening is routed to the tier that holds it"]};

/ TorQ read a date's end as the next midnight, inclusive: a row stamped on it was in both days' reads.
.qt.qtorq.querypolicy.test_a_date_ends_before_the_next_midnight_on_one_tier_too:{[t]
    d:`tablename`starttime`endtime`procs!(`mkt_orderbook;2025.12.30;2025.12.31;enlist `hdb);
    .qunit.assertEquals[(last .qt.qtorq.querypolicy.legs d)`starttime`endtime;2025.12.30D00:00 2025.12.31D23:59:59.999999999;"the days asked, whole"]};

.qt.qtorq.querypolicy.test_a_table_only_the_hdb_holds_is_read_from_the_hdb:{[t]
    d:`tablename`starttime`endtime`procs!(`wd;2026.01.01D12:00;2026.01.02D12:00;`rdb`hdb);
    r:.qt.qtorq.querypolicy.legs d;
    .qunit.assertEquals[r 0;enlist`hdb;"the rdb does not hold it"];
    .qunit.assertEquals[(r 1)`tablename`starttime`endtime;(`wd;2026.01.01D12:00;2026.01.02D12:00);"asked over the window as sent"];
    .qunit.assertThrows[.qt.qtorq.querypolicy.legs;@[d;`tablename`procs;:;(`wd;`rdb)];"checkprocs: wd is on none of rdb";"a tier list without it is refused by name"]};

/ An aggregate over two tiers as getdata runs it: TorQ's mapreduce says what each tier is asked, each
/ answers from its own rows, and mapreduceres reduces the answers.
.qt.qtorq.querypolicy.older:([] sym:`EURUSD`EURUSD`USDJPY; px:1 0n 3f; size:10 20 30f)
.qt.qtorq.querypolicy.newer:([] sym:`EURUSD`EURUSD`USDJPY; px:5 7 0n; size:1 2 3f)
.qt.qtorq.querypolicy.over_tiers:{[aggs;grouping;tiers]
    o:`tablename`procs`aggregations`postprocessing`sublist!(`t;`hdb`rdb;aggs;{x};0W);
    if[count grouping; o[`grouping]:grouping];
    parts:.dataaccess.mapreduce[aggs;$[count grouping;grouping;`]];
    tree:(!). flip {[p] .eqp.extracteachaggregation[p 0;p 1;`time]} each flip (key parts;raze value parts);
    by1:$[count grouping;(enlist grouping)!enlist grouping;0b];
    .dataaccess.mapreduceres[o;{[b;c;t] ?[t;();b;c]}[by1;tree] each tiers]}
.qt.qtorq.querypolicy.by_sym:{[aggs] .qt.qtorq.querypolicy.over_tiers[aggs;`sym;(.qt.qtorq.querypolicy.older;.qt.qtorq.querypolicy.newer)]}
.qt.qtorq.querypolicy.near:{[got;want;msg] .qunit.assertTrue[all 1e-12>abs got-want;msg,": ",-3!got]}

/ EURUSD's px are 1, 5 and 7 (one null): mean 13/3, variance 25-(13/3)^2 = 56/9. Counting the null gave 3.25.
.qt.qtorq.querypolicy.test_a_mean_and_a_variance_over_two_tiers_leave_out_nulls:{[t]
    r:.qt.qtorq.querypolicy.by_sym[`avg`var`dev!3#`px];
    .qunit.assertEquals[cols r;`sym`avgPx`varPx`devPx;"the columns one tier answers with"];
    .qt.qtorq.querypolicy.near[r[`EURUSD]`avgPx`varPx`devPx;(13%3;56%9;sqrt 56%9);"EURUSD"];
    .qt.qtorq.querypolicy.near[r[`USDJPY]`avgPx`varPx`devPx;3 0 0f;"USDJPY, null on one tier"]};

/ The rows with both: size 10 1 2, px 1 5 7. wavg (10+5+14)/13; covariance 29/3-169/9 = -82/9; size's variance 35-169/9 = 146/9.
.qt.qtorq.querypolicy.test_a_two_column_aggregate_over_two_tiers_reads_the_rows_that_have_both:{[t]
    r:.qt.qtorq.querypolicy.by_sym[`wavg`cov`cor!3#enlist enlist `size`px];
    .qunit.assertEquals[cols r;`sym`wavgSizePx`covSizePx`corSizePx;"the columns one tier answers with"];
    .qt.qtorq.querypolicy.near[r[`EURUSD]`wavgSizePx`covSizePx`corSizePx;(29%13;-82%9;-82%sqrt 146*56);"EURUSD"];
    .qunit.assertThrows[.qt.qtorq.querypolicy.by_sym;enlist[`wavg]!enlist `size`px;"aggregations: wavg takes pairs of columns*";"columns that are not a pair are refused by name"]};

.qt.qtorq.querypolicy.test_first_and_last_are_the_oldest_and_newest_row_held:{[t]
    r:.qt.qtorq.querypolicy.by_sym[`first`last!2#`size];
    .qunit.assertEquals[r[`EURUSD]`firstSize`lastSize;10 2f;"yesterday's first, today's last"];
    none:0#.qt.qtorq.querypolicy.newer;
    r:.qt.qtorq.querypolicy.over_tiers[`first`last!2#`size;();(.qt.qtorq.querypolicy.older;none)];
    .qunit.assertEquals[first each value flip r;10 30f;"a tier with no rows has no last row to give"];
    r:.qt.qtorq.querypolicy.over_tiers[`first`last!2#`size;();(none;.qt.qtorq.querypolicy.newer)];
    .qunit.assertEquals[first each value flip r;1 3f;"nor a first one"]};

/ A median cannot be made from two tiers' medians, and razing their keyed answers gave today's alone - of every aggregate asked with it.
.qt.qtorq.querypolicy.test_an_aggregate_two_tiers_cannot_combine_is_refused_by_name:{[t]
    o:`tablename`procs`aggregations`grouping`postprocessing`sublist!(`deals;`hdb`rdb;`sum`med!2#`size;`sym;{x};0W);
    a:([sym:`a`b] sumSize:30 5f; medSize:15 5f);
    b:([sym:enlist `a] sumSize:enlist 3f; medSize:enlist 1.5);
    msg:"querypolicy: deals cannot join med over hdb and rdb - *";
    .qunit.assertThrows[.dataaccess.razeresults[o];(a;b);msg;"a group on both tiers"];
    .qunit.assertEquals[.dataaccess.razeresults[o;(a;([sym:enlist `c] sumSize:enlist 3f; medSize:enlist 1.5))]`c;`sumSize`medSize!3 1.5;"groups each on one tier are right as they are"];
    f:(`aggregations _ o),enlist[`freeformcolumn]!enlist "med size";
    .qunit.assertThrows[.dataaccess.razeresults[f];(a;b);"querypolicy: deals cannot join this aggregate over hdb and rdb - each tier holds only its own days' share of a group; ask for it with aggregations, group*";"a select clause's own aggregate"];
    g:`aggregations _ o;
    .qunit.assertEquals[.dataaccess.razeresults[g;(a;b)][`a]`sumSize;3f;"a grouping alone is each group's last row: the newer tier's"]};

/ Ungrouped, a tier with no row of the window still answers one, a null: with yesterday asked of both tiers `med` was refused.
.qt.qtorq.querypolicy.test_a_median_one_tier_alone_has_rows_for_is_that_tiers:{[t]
    o:`tablename`procs`aggregations`starttime`endtime!(`deals;`hdb`rdb;`med`max!`px`size;2026.01.01D00:00;2026.01.01D01:00);
    legs:.dataaccess.askrows[o;`hdb`rdb!(o;o)];
    .qunit.assertEquals[legs[`rdb]`aggregations;`med`max`tierrows!(`px;`size;enlist `px);"each tier is asked how many rows it answers from"];
    ans:{[m;s;n] ([] medPx:enlist m; maxSize:enlist s; tierrowsPx:enlist n)};
    j:.dataaccess.razeresults[o,`postprocessing`sublist!({x};0W)];
    .qunit.assertEquals[j (ans[2.5;20f;4];ans[0n;-0w;0]);([] medPx:enlist 2.5; maxSize:enlist 20f);"the hdb's, the rdb holding nothing"];
    .qunit.assertEquals[j (ans[0n;-0w;0];ans[0n;-0w;0]);([] medPx:enlist 0n; maxSize:enlist -0w);"nothing on either: one null"];
    .qunit.assertThrows[j;(ans[2.5;20f;4];ans[1.5;9f;2]);"querypolicy: deals cannot join med over hdb and rdb*";"rows on both: refused"];
    .qunit.assertEquals[.dataaccess.askrows[@[o;`aggregations;:;`max`min!`px`px];`hdb`rdb!(o;o)];`hdb`rdb!(o;o);"nothing is added to what can be reduced"]};

.qt.qtorq.querypolicy.test_a_capped_read_on_two_tiers_is_a_slice_in_time_order:{[t]
    hdb:([] time:2026.01.01D20:00+0D01*til 4; x:til 4);
    rdb:([] time:2026.01.02D00:00+0D01*til 4; x:10+til 4);
    o:`tablename`procs`sublist`postprocessing`mapreduce!(`t;`rdb`hdb;5;{x};0b);
    r:.dataaccess.razeresults[o;(rdb;hdb)];
    .qunit.assertEquals[r`x;0 1 2 3 10;"the first five in time, not today's then the hdb's oldest"]};

/ A live schema change: the RDB has a column the HDB's tables do not (yet). raze of the two is a list of dictionaries (type 0h), not a table.
.qt.qtorq.querypolicy.test_tiers_of_different_widths_merge_as_a_table_with_nulls:{[t]
    hdb:([] time:2026.01.01D20:00+0D01*til 2; x:til 2);
    rdb:([] time:2026.01.02D00:00+0D01*til 2; x:10+til 2; venue:`a`b);
    o:`tablename`procs`sublist`postprocessing`mapreduce!(`t;`rdb`hdb;0W;{x};0b);
    r:.dataaccess.razeresults[o;(rdb;hdb)];
    .qunit.assertEquals[type r;98h;"a table, not a list of dictionaries"];
    .qunit.assertEquals[cols r;`time`x`venue;"every column of either tier"];
    .qunit.assertEquals[r`x;0 1 10 11;"every row, in time order"];
    .qunit.assertEquals[r`venue;(2#`),`a`b;"nulls where a tier lacks the column"]};

.qt.qtorq.querypolicy.test_tiers_of_the_same_columns_are_razed_as_before:{[t]
    a:([] time:2026.01.01D20:00+0D01*til 2; x:til 2);
    b:([] time:2026.01.02D00:00+0D01*til 2; x:10+til 2);
    .qunit.assertEquals[.uqf.tiermerge (b;a);raze (b;a);"no uj where none is needed"]};

/ A tier that answered NO rows adds no columns and reorders nothing, however different its columns.
.qt.qtorq.querypolicy.test_an_empty_tier_with_other_columns_is_dropped_before_the_merge:{[t]
    a:([] time:2026.01.01D20:00+0D01*til 2; x:til 2);
    empty:([] time:`timestamp$(); x:`long$(); venue:`symbol$());
    .qunit.assertEquals[.uqf.tiermerge (a;empty);a;"the rows of the tier that has some, as they were"];
    .qunit.assertEquals[.uqf.tiermerge (empty;a);a;"whichever order the tiers came in"]};

/ Every tier empty, with different columns: still a table (raze of tables with other columns is a list of dictionaries, or () on KDB-X).
.qt.qtorq.querypolicy.test_tiers_that_are_all_empty_still_merge_to_a_table:{[t]
    a:([] time:`timestamp$(); x:`long$());
    b:([] time:`timestamp$(); x:`long$(); venue:`symbol$());
    .qunit.assertEquals[(type r;cols r:.uqf.tiermerge (a;b));(98h;`time`x`venue);"a table with the union of the columns"]};

/ A grouping query with no aggregates answers keyed tables: with different columns raze made a dictionary of dictionaries, not a table.
.qt.qtorq.querypolicy.test_keyed_tiers_with_different_columns_merge_to_a_keyed_table:{[t]
    a:([sym:`a`b] px:1 2f; venue:`x`y);
    b:([sym:enlist `c] px:enlist 3f);
    r:.uqf.tiermerge (a;b);
    .qunit.assertEquals[(type r;cols r;key r);(99h;`sym`px`venue;([] sym:`a`b`c));"a keyed table with the union of the columns, every key"];
    .qunit.assertEquals[(0!r)`venue;`x`y`;"nulls where a tier had no such column"]};

/ With the same columns the answers join as they always did - whatever raze does with them on this q, an error included: dictionaries, keyed tiers whose keys
/ differ in type, values that differ in type.
.qt.qtorq.querypolicy.test_answers_that_raze_still_raze_and_do_not_go_through_uj:{[t]
    same:{[x] .[.uqf.tiermerge;enlist x;{`err}]~.[raze;enlist x;{`err}]};
    .qunit.assertTrue[same (`a`b!1 2;`c`d!3 4);"two dictionaries"];
    .qunit.assertTrue[same (([sym:`a`b] px:1 2f);([sym:enlist `c] px:enlist 3f));"keyed tiers with the same columns"];
    .qunit.assertTrue[same (([k:1 2i] px:1 2f);([k:enlist 3j] px:enlist 3f));"keys of int and long"];
    .qunit.assertTrue[same (([k:1 2j] px:1 2f);([k:enlist 3j] px:enlist 3j));"values of float and long"];
    / keyed answers whose columns differ AND whose keys cannot union: raze, not a new error
    w:(([k:1 2i] px:1 2f; v:`a`b);([k:enlist `c] px:enlist 3f));
    .qunit.assertTrue[same w;"a uj that cannot is raze"]};

/ hunt 1224 #12: a backend's error text with a byte that is not UTF-8 aborts kola, so the gateway's reply is made valid.
.qt.qtorq.querypolicy.test_a_gateway_error_reply_is_valid_utf8_and_a_result_is_left_alone:{[t]
    `.qt.qtorq.querypolicy.sent set ();
    `.gw.sendclientreply set {[q;r;s] `.qt.qtorq.querypolicy.sent set .qt.qtorq.querypolicy.sent,enlist (r;s)};
    `.proc.addinitlist set {[x] `.qt.qtorq.querypolicy.queued set x};
    / the logging functions default.q wraps, as torq.q defines them
    `.lg.format set {[l;p;pr;i;m] ""};
    `.lg.publish set {[l;p;pr;i;m] ::};
    `.lg.outmap set `ERR`INF!2 1;
    system "l scripts/torqconfig/settings/default.q";
    system "l scripts/torqcode/gateway/errors.q";
    value .qt.qtorq.querypolicy.queued;
    .gw.sendclientreply[1;"error: caf\351";0b];
    .gw.sendclientreply[1;"caf\351";1b];
    .gw.sendclientreply[1;1 2 3;0b];
    r:.qt.qtorq.querypolicy.sent;
    ![`.gw;();0b;`sendclientreply`uqf_valid_errors];
    ![`.proc;();0b;enlist `addinitlist];
    ![`.lg;();0b;`format`publish`outmap`uqf_names`uqf_level`torq_level`uqf_utf8];
    ![`.sub;();0b;enlist `AUTORECONNECT];
    .qunit.assertEquals[r;(("error: caf\357\277\275";0b);("caf\351";1b);(1 2 3;0b));"an error text is valid; a result, and an error that is not text, are as they were"]};
