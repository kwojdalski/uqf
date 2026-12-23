/ test_compare.q - one table on two endpoints, compared (.qetl.compare,
/ src/etl/core/compare.q, #2033). (.qt.qetl.compare).
/ .
/ Each side is a FIXTURE TARGET: a function of one list standing in for a
/ gateway handle, answering the three reads compare.q makes - meta through
/ .gw.syncexec, .uqf.browse and .qetl.coverage.claims - from a table and a
/ coverage ledger it was given. So every outcome is reached the way a real
/ comparison reaches it, through .qetl.compare.run, with no process.

.qt.qetl.compare.from:2026.09.11D00:00:00.000000000
.qt.qetl.compare.to:2026.09.12D00:00:00.000000000

/ demo_deals as the plant holds it: its fixture deals, stamped on receipt. They
/ are packed into the first day: a comparison window may not be longer than 1D.
.qt.qetl.compare.deals:{[]
    d:update deal_time:.qt.qetl.compare.from+0D01*til count i from .qpipe.source.demo_deals.fixture[];
    (cols .qetl.plant.schema `demo_deals)#update time:deal_time+0D00:00:01 from d}

/ One claim covering the whole window, under source_version v1.
.qt.qetl.compare.whole:([] range_from:enlist .qt.qetl.compare.from; range_to:enlist .qt.qetl.compare.to)

/ A fixture target: `tabs` the tables it holds, `claims` its coverage. A read
/ it does not serve fails, as a gateway without the function would.
.qt.qetl.compare.target:{[tabs;claims]
    {[tabs;claims;x]
        f:first x;
        if[f~`.gw.syncexec;
            tn:x[1;1];
            :$[tn in key tabs; select c, t from 0!meta tabs tn; ()]];
        if[f~`.uqf.browse;
            rows:`time xasc tabs x 1;
            fc:x 2; fo:x 3; fv:x 4;
            keep:(rows[`time]>=fv 0) & rows[`time]<fv 1;
            keep:{[rows;k;c;o;v] k & $[o=`eq; rows[c]=v; o=`in; rows[c] in v; o=`ne; not rows[c] in v;
                o=`lt; rows[c]<v; o=`le; rows[c]<=v; o=`gt; rows[c]>v; rows[c]>=v]}[rows]/[keep;2_fc;2_fo;2_fv];
            :`rows`cap!((x 5) sublist rows where keep;x 5)];
        if[f~`.qetl.coverage.claims; :claims];
        '"fixture: no ",string f}[tabs;claims]}

/ The endpoint `run` takes for a fixture target.
.qt.qetl.compare.side:{[name;h] `name`h!(name;h)}

.qt.qetl.compare.req:{[given]
    (`range_from`range_to`filters`limit`source_version`partition`login!(
        .qt.qetl.compare.from;.qt.qetl.compare.to;();100j;`;`;"u:p")),given}

/ Compare demo_deals on two fixture targets.
.qt.qetl.compare.cmp:{[l;r;given]
    .qetl.compare.run[.qt.qetl.compare.side["local";l];.qt.qetl.compare.side["prod";r];`demo_deals;.qt.qetl.compare.req[given]]}

.qt.qetl.compare.same:{[] .qt.qetl.compare.target[enlist[`demo_deals]!enlist .qt.qetl.compare.deals[];.qt.qetl.compare.whole]}

/ --- the five outcomes ------------------------------------------------------

.qt.qetl.compare.test_a_window_longer_than_a_day_is_refused:{[t]
    s:.qt.qetl.compare.side["local";.qt.qetl.compare.same[]];
    year:enlist[`range_from]!enlist .qt.qetl.compare.to-365D;
    .qunit.assertThrows[{[s;r] .qetl.compare.run[s;s;`demo_deals;r]}[s];.qt.qetl.compare.req[year];
        "the window is longer than 1 day*";"a year of rows read as the trusted login"]};

.qt.qetl.compare.test_equal_rows_are_equal_in_the_sample_and_say_every_row_was_read:{[t]
    r:.qt.qetl.compare.cmp[.qt.qetl.compare.same[];.qt.qetl.compare.same[];()!()];
    v:first r`tables;
    .qunit.assertEquals[(r`outcome;v`outcome;v`truncated;v`read);(`equal_in_sample;`equal_in_sample;0b;5 5j);"five deals each, all read"];
    .qunit.assertEquals[v`label;"equal in the sample - every row in the window was read on both sides and compared (5 rows)";"the label says the whole window was read"];
    .qunit.assertEquals[(v`key;v`basis);(enlist `deal_id;`events);"paired on the producers' key and basis"]};

.qt.qetl.compare.test_the_receipt_time_is_not_compared:{[t]
    later:.qt.qetl.compare.target[enlist[`demo_deals]!enlist update time:time+0D00:00:00.5 from .qt.qetl.compare.deals[];.qt.qetl.compare.whole];
    .qunit.assertEquals[(first .qt.qetl.compare.cmp[.qt.qetl.compare.same[];later;()!()]`tables)`outcome;`equal_in_sample;
        "two environments receive a row at different times"]};

.qt.qetl.compare.test_a_truncated_sample_is_never_labelled_as_equality:{[t]
    v:first .qt.qetl.compare.cmp[.qt.qetl.compare.same[];.qt.qetl.compare.same[];enlist[`limit]!enlist 3j]`tables;
    .qunit.assertEquals[(v`outcome;v`truncated;v`read);(`equal_in_sample;1b;3 3j);"cut at three rows each"];
    .qunit.assertEquals[v`label;"equal in a sample cut at 3 rows per side - NOT proof the tables are equal: rows past the cut were not compared";
        "and the label says so"]};

.qt.qetl.compare.test_a_sample_exactly_at_the_limit_is_not_truncated:{[t]
    v:first .qt.qetl.compare.cmp[.qt.qetl.compare.same[];.qt.qetl.compare.same[];enlist[`limit]!enlist 5j]`tables;
    .qunit.assertEquals[(v`truncated;v`read);(0b;5 5j);"a sixth row was asked for, and there was none"]};

.qt.qetl.compare.test_a_truncated_sample_judges_only_paired_keys:{[t]
    d:.qt.qetl.compare.deals[];
    / prod's sample is cut at another place: deal 2 arrives last there
    late:.qt.qetl.compare.target[enlist[`demo_deals]!enlist update time:time+0D05 from d where deal_id=2;.qt.qetl.compare.whole];
    v:first .qt.qetl.compare.cmp[.qt.qetl.compare.same[];late;enlist[`limit]!enlist 3j]`tables;
    .qunit.assertEquals[(v`outcome;v`unpaired;count v`rows);(`equal_in_sample;2j;0);"deals 2 and 4 each in one sample only: not judged"];
    .qunit.assertTrue[v[`label] like "*(2 keys not judged: in one sample only, or with more than one row in a cut one)";"and counted in the label"]};

.qt.qetl.compare.test_a_side_read_whole_that_lacks_keys_the_cut_side_holds_differs:{[t]
    d:.qt.qetl.compare.deals[];
    empty:.qt.qetl.compare.target[enlist[`demo_deals]!enlist 0#d;.qt.qetl.compare.whole];
    v:first .qt.qetl.compare.cmp[empty;.qt.qetl.compare.same[];enlist[`limit]!enlist 3j]`tables;
    .qunit.assertEquals[(v`outcome;v`truncated;v`read);(`differs;1b;0 3j);"an empty side is not equal to a full one"];
    .qunit.assertEquals[distinct (v`rows)`kind;enlist `only_right;"the three rows the empty side lacks"];
    part:.qt.qetl.compare.target[enlist[`demo_deals]!enlist select from d where deal_id in 1 2;.qt.qetl.compare.whole];
    w:first .qt.qetl.compare.cmp[part;.qt.qetl.compare.same[];enlist[`limit]!enlist 3j]`tables;
    .qunit.assertEquals[(w`outcome;w`unpaired);(`differs;0j);"keys 1 and 2 pair; the whole side lacks deal 3"];
    .qunit.assertEquals[(w`rows)`kind;enlist `only_right;"deal 3, held by the cut side alone"]};

/ --- a table with no declared key (#2065) --------------------------------

/ Five ticks of a table no producer declares a key for, as the plant holds it.
.qt.qetl.compare.ticks:{[] ([] time:.qt.qetl.compare.from+(0D01*(1+til 5)); sym:`a`b`c`d`e; px:1 2 3 4 5f)}

.qt.qetl.compare.nokey:{[cmp;t1;t2;given]
    a:.qt.qetl.compare.target[enlist[`nokey]!enlist t1;.qt.qetl.compare.whole];
    b:.qt.qetl.compare.target[enlist[`nokey]!enlist t2;.qt.qetl.compare.whole];
    .qetl.compare.run[.qt.qetl.compare.side["local";a];.qt.qetl.compare.side["prod";b];`nokey;.qt.qetl.compare.req[given]]}

.qt.qetl.compare.test_a_truncated_keyless_table_with_every_row_changed_is_not_equal:{[t]
    t1:.qt.qetl.compare.ticks[];
    r:.qt.qetl.compare.nokey[0;t1;update px:px+100 from t1;enlist[`limit]!enlist 3j];
    v:first r`tables;
    .qunit.assertTrue[not (r`outcome) in `equal_in_sample`incomplete_coverage;"every row differs, and no sample can say it does not"];
    .qunit.assertEquals[(r`outcome;v`outcome;v`truncated);(`not_comparable;`not_comparable;1b);"named as not comparable"];
    .qunit.assertTrue[v[`label] like "not comparable - nokey declares no row key and a sample was cut at 3 rows per side*";"the label says why"];
    .qunit.assertFalse[v[`label] like "*equal*";"and never says equal"]};

.qt.qetl.compare.test_an_untruncated_keyless_table_still_compares_whole_rows:{[t]
    t1:.qt.qetl.compare.ticks[];
    same:.qt.qetl.compare.nokey[0;t1;t1;()!()];
    .qunit.assertEquals[(same`outcome;(first same`tables)`truncated);(`equal_in_sample;0b);"identical, all read"];
    diff:.qt.qetl.compare.nokey[0;t1;update px:px+100 from t1;enlist[`limit]!enlist 10j];
    .qunit.assertEquals[(diff`outcome;count (first diff`tables)`rows);(`differs;10);"each changed row is one only_left and one only_right"]};

.qt.qetl.compare.test_a_truncated_keyless_table_with_a_schema_difference_still_differs:{[t]
    t1:.qt.qetl.compare.ticks[];
    r:.qt.qetl.compare.nokey[0;t1;update venue:`x from t1;enlist[`limit]!enlist 3j];
    .qunit.assertEquals[r`outcome;`differs;"a schema difference is a finding whatever the sample"]};

.qt.qetl.compare.test_a_truncated_keyed_table_is_unchanged_by_keyless_handling:{[t]
    other:.qt.qetl.compare.target[enlist[`demo_deals]!enlist update rate:1.2 from .qt.qetl.compare.deals[] where deal_id=1;.qt.qetl.compare.whole];
    v:first .qt.qetl.compare.cmp[.qt.qetl.compare.same[];other;enlist[`limit]!enlist 3j]`tables;
    .qunit.assertEquals[(v`outcome;v`truncated;count v`rows);(`differs;1b;1);"a paired changed row is still judged"]};

.qt.qetl.compare.test_a_changed_value_differs_and_is_named_by_key:{[t]
    other:.qt.qetl.compare.target[enlist[`demo_deals]!enlist update rate:1.2 from .qt.qetl.compare.deals[] where deal_id=3;.qt.qetl.compare.whole];
    v:first .qt.qetl.compare.cmp[.qt.qetl.compare.same[];other;()!()]`tables;
    .qunit.assertEquals[(v`outcome;v`label);(`differs;"differs - rows (1 difference)");"one deal changed"];
    .qunit.assertEquals[flip value flip v`rows;enlist ("deal_id=3";`changed;"rate: 1.0847 -> 1.2");"the deal, the column, both values"]};

.qt.qetl.compare.test_a_row_on_one_side_only_is_named_with_its_side:{[t]
    fewer:.qt.qetl.compare.target[enlist[`demo_deals]!enlist select from .qt.qetl.compare.deals[] where deal_id<>4;.qt.qetl.compare.whole];
    v:first .qt.qetl.compare.cmp[.qt.qetl.compare.same[];fewer;()!()]`tables;
    .qunit.assertEquals[(v`outcome;flip value flip v`rows);(`differs;enlist ("deal_id=4";`only_left;"on local only"));"deal 4 is local's alone"]};

.qt.qetl.compare.test_a_schema_difference_differs_and_names_the_column:{[t]
    wider:.qt.qetl.compare.target[enlist[`demo_deals]!enlist update venue:`x from .qt.qetl.compare.deals[];.qt.qetl.compare.whole];
    v:first .qt.qetl.compare.cmp[.qt.qetl.compare.same[];wider;()!()]`tables;
    .qunit.assertEquals[(v`outcome;v`label);(`differs;"differs - schema (1 column)");"prod has a column local lacks"];
    .qunit.assertEquals[flip value flip v`schema;enlist (`venue;"absent";"symbol (s)");"named, with each side's type"]};

.qt.qetl.compare.test_different_published_coverage_differs:{[t]
    part:([] range_from:enlist .qt.qetl.compare.from; range_to:enlist 2026.09.11D12:00:00.000000000);
    other:.qt.qetl.compare.target[enlist[`demo_deals]!enlist .qt.qetl.compare.deals[];part];
    v:first .qt.qetl.compare.cmp[.qt.qetl.compare.same[];other;enlist[`source_version]!enlist `v1]`tables;
    .qunit.assertEquals[(v`outcome;v`label);(`differs;"differs - published coverage");"prod has not published from the 13th"];
    .qunit.assertEquals[((v`coverage)`right)`gaps;([] range_from:enlist 2026.09.11D12:00:00.000000000; range_to:enlist .qt.qetl.compare.to);"its gap, named"]};

.qt.qetl.compare.test_the_same_gaps_on_both_sides_are_incomplete_coverage:{[t]
    part:([] range_from:enlist .qt.qetl.compare.from; range_to:enlist 2026.09.11D12:00:00.000000000);
    both:.qt.qetl.compare.target[enlist[`demo_deals]!enlist .qt.qetl.compare.deals[];part];
    v:first .qt.qetl.compare.cmp[both;both;enlist[`source_version]!enlist `v1]`tables;
    .qunit.assertEquals[v`outcome;`incomplete_coverage;"neither side has published the whole window"];
    .qunit.assertEquals[v`label;"incomplete coverage - neither side has published the whole window (1 gap); the rows both have agree";"said as such"]};

.qt.qetl.compare.test_coverage_is_not_checked_without_a_source_version:{[t]
    none:.qt.qetl.compare.target[enlist[`demo_deals]!enlist .qt.qetl.compare.deals[];0#.qt.qetl.compare.whole];
    v:first .qt.qetl.compare.cmp[none;none;()!()]`tables;
    .qunit.assertEquals[(v`outcome;((v`coverage)`left)`checked);(`equal_in_sample;0b);"no ledger read, so no gap claimed"]};

.qt.qetl.compare.test_a_table_one_side_lacks_is_a_missing_table:{[t]
    bare:.qt.qetl.compare.target[(`symbol$())!();.qt.qetl.compare.whole];
    v:first .qt.qetl.compare.cmp[.qt.qetl.compare.same[];bare;()!()]`tables;
    .qunit.assertEquals[(v`outcome;v`label);(`missing_table;"missing table - demo_deals is not on prod");"prod has no demo_deals"]};

.qt.qetl.compare.test_an_endpoint_not_reached_is_unavailable_with_its_reason:{[t]
    down:`name`address`error!("prod";"";"ssh: connect to host prod refused");
    r:.qetl.compare.run[.qt.qetl.compare.side["local";.qt.qetl.compare.same[]];down;`demo_deals;.qt.qetl.compare.req[()!()]];
    v:first r`tables;
    .qunit.assertEquals[(r`outcome;v`outcome);(`endpoint_unavailable;`endpoint_unavailable);"nothing to compare with"];
    .qunit.assertEquals[v`label;"endpoint unavailable - prod: ssh: connect to host prod refused";"and why"]};

.qt.qetl.compare.test_a_gateway_that_fails_a_read_is_unavailable:{[t]
    broken:{[x] '"gw: timeout"};
    v:first .qt.qetl.compare.cmp[.qt.qetl.compare.same[];broken;()!()]`tables;
    .qunit.assertEquals[(v`outcome;v`label);(`endpoint_unavailable;"endpoint unavailable - prod: reading demo_deals's schema failed: gw: timeout");"its own message"]};

.qt.qetl.compare.test_a_closed_port_is_unavailable:{[t]
    closed:`name`address`error!("prod";"localhost:1";"");
    v:first .qetl.compare.run[.qt.qetl.compare.side["local";.qt.qetl.compare.same[]];closed;`demo_deals;.qt.qetl.compare.req[()!()]]`tables;
    .qunit.assertEquals[v`outcome;`endpoint_unavailable;"nothing listens on port 1"];
    .qunit.assertTrue[v[`label] like "endpoint unavailable - prod: could not connect to localhost:1*";"said so"]};

.qt.qetl.compare.test_the_run_reports_the_worst_outcome_of_its_tables:{[t]
    both:.qt.qetl.compare.target[`demo_deals`other!(.qt.qetl.compare.deals[];.qt.qetl.compare.deals[]);.qt.qetl.compare.whole];
    r:.qetl.compare.run[.qt.qetl.compare.side["local";both];.qt.qetl.compare.side["prod";.qt.qetl.compare.same[]];`demo_deals`other;.qt.qetl.compare.req[()!()]];
    .qunit.assertEquals[(r`outcome;r[`tables]`outcome);(`missing_table;`equal_in_sample`missing_table);"one equal, one missing"]};

/ --- filters ---------------------------------------------------------------

.qt.qetl.compare.test_a_filter_narrows_both_sides_by_a_typed_value:{[t]
    v:first .qt.qetl.compare.cmp[.qt.qetl.compare.same[];.qt.qetl.compare.same[];enlist[`filters]!enlist ("sym=EURUSD";"notional>=1000000")]`tables;
    .qunit.assertEquals[v`read;2 2j;"the EURUSD deals of a million or more"]};

.qt.qetl.compare.test_a_list_filter_is_in:{[t]
    f:.qetl.compare.parse_filter "sym=EURUSD,GBPUSD";
    .qunit.assertEquals[(f`column;f`op;f`values);(`sym;`in;("EURUSD";"GBPUSD"));"= with a list"];
    .qunit.assertEquals[.qetl.compare.parse_filter["side!=buy"]`op;`ne;"!= alone"]};

.qt.qetl.compare.test_a_filter_that_is_not_column_op_value_is_refused:{[t]
    .qunit.assertThrows[.qetl.compare.parse_filter;"sym";"filter sym: expected COLUMN OP VALUE*";"no operator"];
    .qunit.assertThrows[.qetl.compare.parse_filter;"sym!EURUSD";"filter sym!EURUSD: ! is not an operator*";"a bare !"];
    .qunit.assertThrows[.qetl.compare.parse_filter;"px<1,2";"filter px<1,2: only = and != take a list*";"a list on <"]};

.qt.qetl.compare.test_a_filter_on_a_column_the_table_lacks_or_a_mistyped_value_is_refused:{[t]
    m:([] c:`sym`px; t:"sf");
    .qunit.assertThrows[.qetl.compare.browse_filters[m];enlist .qetl.compare.parse_filter "venue=x";"filter on venue: no such column*";"no column"];
    .qunit.assertThrows[.qetl.compare.browse_filters[m];enlist .qetl.compare.parse_filter "px=abc";"filter on px: \"abc\" is not a float (f)*";"not a float"]};

/ #2472: the value a /query filter means - a timespan in nanoseconds, a
/ timestamp with its offset applied - not q's bare "N"$ / "P"$ parse.
.qt.qetl.compare.test_a_digit_timespan_is_nanoseconds:{[t]
    .qunit.assertEquals[.qetl.compare.typed["n";"1234"];0D00:00:00.000001234;"1234 ns, not 12:34"];
    .qunit.assertEquals[.qetl.compare.typed["n";"-5"];neg 0D00:00:00.000000005;"a negative count"];
    .qunit.assertEquals[.qetl.compare.typed["n";"0D00:01:00"];0D00:01:00;"a span with a D is q's"]};

/ #3389 CORED3-7: a timespan not in digits, a time, minute or second, and a
/ datetime still went through raw casts ("N"$"1.5" is 01:00:00.5, "T"$"1.5"
/ 01:00:00.500, "Z"$ drops an offset), and 0W of a short or int was accepted.
.qt.qetl.compare.test_temporal_and_integer_filters_go_through_the_coercion_rules:{[t]
    {[ty;v] .qunit.assertThrows[.qetl.compare.typed[ty];v;"\"",v,"\" is not a*";ty," ",v," is refused"]} .'
        (("n";"1.5");("n";"3600.0");("n";"0D25:00:00");("t";"1.5");("u";"1.5");("u";"09:30:15");("h";"32767");("i";"2147483647"));
    .qunit.assertEquals[.qetl.compare.typed["n";"0D01:30"];0D01:30;"a span in q's spelling is read"];
    .qunit.assertEquals[.qetl.compare.typed["t";"09:30:00.250"];09:30:00.250;"a time to the ms"];
    .qunit.assertEquals[.qetl.compare.typed["u";"09:30"];09:30;"a minute"];
    .qunit.assertEquals[.qetl.compare.typed["v";"09:30:15"];09:30:15;"a second"];
    .qunit.assertEquals[.qetl.compare.typed["z";"2026-09-15T10:00:00+02:00"];2026.09.15T08:00:00.000;"a datetime's offset applied"];
    .qunit.assertEquals[.qetl.compare.typed["h";"32766"];32766h;"the largest finite short"]};

.qt.qetl.compare.test_a_timestamp_has_its_offset_applied:{[t]
    .qunit.assertEquals[.qetl.compare.typed["p";"2026-09-13T06:00:00+02:00"];2026.09.13D04:00;"+02:00 applied"];
    .qunit.assertEquals[.qetl.compare.typed["p";"2026-09-13T06:00:00.000000001Z"];2026.09.13D06:00:00.000000001;"Z, to the ns"];
    .qunit.assertEquals[.qetl.compare.typed["p";"2026.09.13D06:00:00"];2026.09.13D06:00;"q's own spelling"]};

.qt.qetl.compare.test_a_char_value_of_more_than_one_character_is_refused:{[t]
    .qunit.assertEquals[.qetl.compare.typed["c";"A"];"A";"one character"];
    .qunit.assertThrows[.qetl.compare.typed["c"];"ABC";"\"ABC\" is not a char (c)";"never its first character"]};

/ #2872: q's "B"$ reads "true" as 0b and a boolean has no null, so flag=true
/ filtered on false; "X"$ reads "zz" as 0x00. Both must be read or refused.
.qt.qetl.compare.test_a_boolean_or_byte_filter_is_read_or_refused:{[t]
    .qunit.assertEquals[.qetl.compare.typed["b"] each ("true";"1";"false";"0");1100b;"true/1 and false/0"];
    .qunit.assertThrows[.qetl.compare.typed["b"];"maybe";"\"maybe\" is not a boolean (b)";"never false"];
    .qunit.assertThrows[.qetl.compare.typed["b"];"yes";"\"yes\" is not a boolean (b)";"only true, false, 1 or 0"];
    .qunit.assertEquals[.qetl.compare.typed["x";"ff"];0xff;"two hex digits"];
    .qunit.assertThrows[.qetl.compare.typed["x"];"zz";"\"zz\" is not a byte (x)";"never 0x00"]};

/ demo_deals with a venue column the other side does not have (#2069).
.qt.qetl.compare.with_venue:{[] update venue:`X from .qt.qetl.compare.deals[]}

/ A second table, with a venue column, held identically by both fixture sides.
.qt.qetl.compare.venues:{[]
    ([] time:.qt.qetl.compare.from+0D01:00:00 0D02:00:00; venue:`X`Y; px:1.5 2.5)}

.qt.qetl.compare.test_a_filter_column_only_one_side_has_reports_the_schema_difference:{[t]
    lhs:.qt.qetl.compare.same[];
    r:.qt.qetl.compare.target[enlist[`demo_deals]!enlist .qt.qetl.compare.with_venue[];.qt.qetl.compare.whole];
    res:.qt.qetl.compare.cmp[lhs;r;enlist[`filters]!enlist enlist "venue=X"];
    v:first res`tables;
    .qunit.assertEquals[(res`outcome;v`outcome);(`differs;`differs);"differs, not a refusal"];
    .qunit.assertEquals[v`schema;([] column:enlist `venue; left:enlist "absent"; right:enlist "symbol (s)");"the schema names venue, absent on the left"];
    .qunit.assertEquals[count v`rows;0;"rows are not compared when the filter could not apply"];
    .qunit.assertEquals[v`reasons;`left`right!("lacks the filter column venue";"");"the side that lacks it is named"];
    .qunit.assertEquals[v`label;"differs - schema (1 column); rows not compared: local lacks the filter column venue";"the label names the side"]};

.qt.qetl.compare.test_a_filter_column_one_table_lacks_does_not_stop_the_other_tables:{[t]
    ts:{[d;v] `demo_deals`demo_venues!(d;v)};
    lhs:.qt.qetl.compare.target[ts[.qt.qetl.compare.deals[];.qt.qetl.compare.venues[]];.qt.qetl.compare.whole];
    r:.qt.qetl.compare.target[ts[.qt.qetl.compare.with_venue[];.qt.qetl.compare.venues[]];.qt.qetl.compare.whole];
    res:.qetl.compare.run[.qt.qetl.compare.side["local";lhs];.qt.qetl.compare.side["prod";r];`demo_deals`demo_venues;
        .qt.qetl.compare.req[enlist[`filters]!enlist enlist "venue=X"]];
    .qunit.assertEquals[(res[`tables]`table;res[`tables]`outcome);(`demo_deals`demo_venues;`differs`equal_in_sample);"the other table is still compared, on the filtered rows"];
    .qunit.assertEquals[(res[`tables] 1)`read;1 1j;"one venue X row each side"]};

.qt.qetl.compare.test_a_filter_column_absent_on_both_sides_is_still_refused:{[t]
    run:{[x] .qt.qetl.compare.cmp[.qt.qetl.compare.same[];.qt.qetl.compare.same[];enlist[`filters]!enlist enlist "venue=X"]};
    .qunit.assertThrows[run;::;"filter on venue: no such column*";"on neither side"]};

.qt.qetl.compare.test_an_empty_window_or_no_limit_is_refused:{[t]
    s:.qt.qetl.compare.side["a";.qt.qetl.compare.same[]];
    .qunit.assertThrows[{[s;r] .qetl.compare.run[s;s;`demo_deals;r]}[s];.qt.qetl.compare.req[enlist[`range_to]!enlist .qt.qetl.compare.from];"the window must be non-empty*";"from = to"];
    .qunit.assertThrows[{[s;r] .qetl.compare.run[s;s;`demo_deals;r]}[s];.qt.qetl.compare.req[enlist[`limit]!enlist 0j];"the row limit must be positive*";"no rows"]};

/ --- the key ---------------------------------------------------------------

.qt.qetl.compare.test_a_table_no_producer_keys_is_matched_whole:{[t]
    .qunit.assertEquals[.qetl.compare.basis[`compare_no_such_table];`key`basis!(`symbol$();`events);"every column, as events"]};

/ #3195: a filter value went through q's raw casts - "J"$"--5" is 5, "F"$"1e400"
/ 0w, "D"$"05/09/2026" a guessed day and "T"$"25:00:00" a time past midnight.
.qt.qetl.compare.test_a_filter_value_is_coerced_not_cast:{[t]
    ty:.qetl.compare.typed;
    .qunit.assertThrows[ty["j"];"--5";"\"--5\" is not a long (j)";"a doubled sign"];
    .qunit.assertThrows[ty["j"];"9223372036854775807";"\"9223372036854775807\" is not a long (j)";"an overflow to 0W"];
    .qunit.assertThrows[ty["f"];"1e400";"\"1e400\" is not a float (f)";"an overflow to 0w"];
    .qunit.assertThrows[ty["e"];"1e40";"\"1e40\" is not a real (e)";"a real's overflow"];
    .qunit.assertThrows[ty["d"];"05/09/2026";"\"05/09/2026\" is not a date (d)";"a slashed date"];
    .qunit.assertThrows[ty["t"];"25:00:00";"\"25:00:00\" is not a time (t)";"an hour past 23"];
    .qunit.assertEquals[(ty["j";"-5"];ty["f";"-1.5"];ty["d";"2026-09-05"];ty["t";"23:59:59.999"]);(-5;-1.5;2026.09.05;23:59:59.999);
        "values that are what they say still read"]};

/ #3499 A22: q's own not-equal is refused as itself, not read as `<` of the value ">EURUSD" (which matched nothing).
.qt.qetl.compare.test_an_operator_it_does_not_have_is_refused_whole:{[t]
    .qunit.assertThrows[.qetl.compare.parse_filter;"sym<>EURUSD";"filter sym<>EURUSD: <> is not an operator*";"q's not-equal"];
    .qunit.assertThrows[.qetl.compare.parse_filter;"px=>1";"filter px=>1: => is not an operator*";"a reversed >="];
    .qunit.assertEquals[.qetl.compare.parse_filter["px<=1.5"]`op`values;(`le;enlist "1.5");"the two-character operators it has still read"]};

/ #3499 A06: meta says " " for a general column while the table is empty and a letter once it has rows - the same declaration.
.qt.qetl.compare.test_an_empty_general_column_is_not_a_schema_difference:{[t]
    e:([] c:`a`b`px; t:" ", " ", "f"); f:([] c:`a`b`px; t:"CF", "f"); g:([] c:`a`b`px; t:"CF", "j");
    .qunit.assertEquals[count .qetl.compare.schema_differences[e;f];0;"an unknown element type is no difference"];
    .qunit.assertEquals[count .qetl.compare.schema_differences[f;e];0;"either way round"];
    .qunit.assertEquals[(.qetl.compare.schema_differences[e;g])`column;enlist `px;"a real difference still shows"]};

/ #3499 A23: a nested column cannot be filtered on, populated or not.
.qt.qetl.compare.test_a_populated_nested_column_is_refused_as_an_empty_one_is:{[t]
    .qunit.assertThrows[.qetl.compare.typed["F";];"1.1";"a nested column cannot be filtered on";"a ladder with rows"];
    .qunit.assertThrows[.qetl.compare.typed["C";];"abc";"a nested column cannot be filtered on";"a string with rows"];
    .qunit.assertThrows[.qetl.compare.typed[" ";];"1.1";"a nested column cannot be filtered on";"empty"]};

/ Browse floats an integral column that holds an infinity (browse.q browse_infinity); compared as floats beside the other side's longs,
/ the column dropped out and a 0W against a 5 was equal_in_sample.
.qt.qetl.compare.test_an_infinity_in_an_integral_column_is_compared:{[t]
    d:.qt.qetl.compare.deals[];
    inf:.qt.qetl.compare.target[enlist[`demo_deals]!enlist update side:0W from d where deal_id=2;.qt.qetl.compare.whole];
    browsed:{[h;x] r:h x; $[(first x)~`.uqf.browse; @[r;`rows;{[t] update side:{[x] f:"f"$x; f[where x=0W]:0w; f} side from t}]; r]}[inf];
    v:first .qt.qetl.compare.cmp[browsed;.qt.qetl.compare.same[];()!()]`tables;
    .qunit.assertEquals[(v`outcome;exec kind from v`rows);(`differs;enlist `changed);"the 0W is a changed side, not equal"]};

/ A table only the HDB holds (a bounded worker's dataset) has no schema on the rdb: it was missing_table on both sides, though browse over
/ rdb and hdb reads its rows.
.qt.qetl.compare.test_a_table_only_the_hdb_holds_is_compared:{[t]
    held:.qt.qetl.compare.same[];
    hdb_only:{[h;x] $[((first x)~`.gw.syncexec) and `rdb~x 2; (); h x]}[held];
    v:first .qt.qetl.compare.cmp[hdb_only;hdb_only;()!()]`tables;
    .qunit.assertEquals[(v`outcome;v`read);(`equal_in_sample;5 5j);"the schema is read from the hdb, and the rows compared"]};

.qt.qetl.compare.test_schema_differences_reads_meta_as_it_comes:{[t]
    d:.qetl.compare.schema_differences[meta ([] a:1 2; b:1 2f);meta ([] a:1 2; b:1 2)];
    .qunit.assertEquals[d`column;enlist `b;"meta is keyed on c and still compares"]};


/ --- hunt 1220 ----------------------------------------------------------------

.qt.qetl.compare.test_a_filter_value_one_side_s_type_refuses_is_a_schema_difference:{[t]
    r:.qt.qetl.compare.target[enlist[`demo_deals]!enlist update rate:`long$rate from .qt.qetl.compare.deals[];.qt.qetl.compare.whole];
    v:first (.qt.qetl.compare.cmp[.qt.qetl.compare.same[];r;enlist[`filters]!enlist enlist "rate>=1.5"])`tables;
    .qunit.assertEquals[(v`outcome;v[`schema]`column);(`differs;enlist `rate);"the drifted type is the finding, not a refusal of the run"];
    .qunit.assertTrue[v[`label] like "*prod cannot take the filter - filter on rate: *";"the side is named"]};

.qt.qetl.compare.test_a_filter_column_neither_side_of_one_table_holds_does_not_stop_the_others:{[t]
    ts:`demo_deals`demo_venues!(.qt.qetl.compare.deals[];.qt.qetl.compare.venues[]);
    s:.qt.qetl.compare.target[ts;.qt.qetl.compare.whole];
    res:.qetl.compare.run[.qt.qetl.compare.side["local";s];.qt.qetl.compare.side["prod";s];`demo_deals`demo_venues;
        .qt.qetl.compare.req[enlist[`filters]!enlist enlist "venue=X"]];
    .qunit.assertEquals[res[`tables]`outcome;`not_comparable`equal_in_sample;"the venues are compared"];
    .qunit.assertEquals[(first res`tables)`label;"not comparable - filter on venue: no such column";"the deals say why"]};

.qt.qetl.compare.test_a_char_column_takes_a_not_equal_list:{[t]
    d:update flag:"abaab" from .qt.qetl.compare.deals[];
    fl:.qetl.compare.browse_filters[meta d;enlist .qetl.compare.parse_filter "flag!=a,b"];
    .qunit.assertEquals[fl;(`flag`flag;`ne`ne;"ab");"one != per char, each an atom: a char vector reaches browse as a guid"];
    .qunit.assertThrows[.qetl.compare.browse_filters[meta d];enlist .qetl.compare.parse_filter "flag=a,b";"filter on flag: a char column takes one value per =*";"= a list of chars cannot be said"]};

.qt.qetl.compare.test_keyless_float_noise_within_tolerance_is_equal:{[t]
    t1:.qt.qetl.compare.ticks[];
    r:.qt.qetl.compare.nokey[0;t1;update px:px+1e-12 from t1;()!()];
    .qunit.assertEquals[r`outcome;`equal_in_sample;"a float within tolerance matches, as a keyed table's would"]};

.qt.qetl.compare.test_keyless_noise_in_one_of_two_floats_is_equal_and_a_real_difference_is_not:{[t]
    l:([] time:.qt.qetl.compare.from+0D00:01*1 2; sym:`a`a; px:(1.0;1.0+1e-13); qty:5 3f);
    r:([] time:.qt.qetl.compare.from+0D00:01*1 2; sym:`a`a; px:(1.0+2e-13;1.0); qty:5 3f);
    .qunit.assertEquals[(.qt.qetl.compare.nokey[0;l;r;()!()])`outcome;`equal_in_sample;"px within tolerance, so qty pairs the rows"];
    .qunit.assertEquals[(.qt.qetl.compare.nokey[0;update px:px+1e-3 from l;l;()!()])`outcome;`differs;"px past tolerance differs"]};

{[t]
    saved:.qetl.compare.basis;
    .qetl.compare.basis:{[tbl] `key`basis!(enlist `k;`final_state)};
    tb:([] time:.qt.qetl.compare.from+0D00:01*1+til 6; k:`a`b`a`b`a`b; v:1 10 2 20 3 30f);
    lt:`time xasc tb,([] time:enlist .qt.qetl.compare.from+0D00:00:30; k:enlist `c; v:enlist 99f);
    r:.qt.qetl.compare.nokey[0;lt;tb;enlist[`limit]!enlist 4j];
    .qetl.compare.basis:saved;
    v:first r`tables;
    .qunit.assertEquals[(v`outcome;count v`rows);(`equal_in_sample;0);"b's last row in each sample is not its last row: no false change"]};

.qt.qetl.compare.test_duplicates_are_credited_to_the_side_named:{[t]
    d:.qt.qetl.compare.deals[];
    r:.qetl.compare.run[.qt.qetl.compare.side["secondary";.qt.qetl.compare.target[enlist[`demo_deals]!enlist d,1#d;.qt.qetl.compare.whole]];
        .qt.qetl.compare.side["prod";.qt.qetl.compare.same[]];`demo_deals;.qt.qetl.compare.req ()!()];
    .qunit.assertEquals[exec detail from (first r`tables)`rows where kind=`duplicated;enlist "secondary 2 time(s), prod 1";"not \"prodary\""]};

/ --- hunt 1223 ----------------------------------------------------------------

.qt.qetl.compare.test_a_keyless_table_missing_one_row_differs_by_that_row_only:{[t]
    n:100;
    lt:([] time:.qt.qetl.compare.from+0D00:00:01*til n; sym:n#`EURUSD; price:1.1+0.0001*til n; size:n#100i);
    r:(.qetl.compare.rows_compared[`nokey;("a";"b");lt;(update price:price+1e-12 from lt) _ 10;00b])`rows;
    .qunit.assertEquals[exec detail from r;enlist "a 100 time(s), b 99";"the one missing row is the only difference (a count of one key), not a shift of every pairing after it"]};

/ A sample of n distinct rows of a plant table, each column filled by its type.
.qt.qetl.compare.rows_of:{[tbl;n]
    m:exec c!t from meta .qetl.plant.schema tbl;
    fill:{[n;t] $[t="s"; n#`a`b`c`d`e; t="g"; n?0Ng; t="C"; n#enlist "x"; t in .Q.a; n#t$1+til 5; n#enlist ()]}[n];
    flip (key m)!fill each value m}

/ Every table with no declared key, with one row missing on either side, one duplicated and one side wholly empty: each
/ is compared without an error, and says what it is.
.qt.qetl.compare.test_every_keyless_plant_table_compares_one_missing_duplicated_or_empty:{[t]
    kt:.qetl.plant.names[] where {0=count .qetl.compare.basis[x]`key} each .qetl.plant.names[];
    one:{[tbl;ls;r] (.qetl.compare.rows_compared[tbl;("L";"R");ls;r;00b])`rows};
    bad:kt where not {[one;tbl]
        ls:.qt.qetl.compare.rows_of[tbl;5];
        a:one[tbl;ls;1_ls]; b:one[tbl;1_ls;ls]; c:one[tbl;ls,1#ls;ls]; d:one[tbl;ls;0#ls]; e:one[tbl;0#ls;ls];
        (`only_left~first a`kind) and (`only_right~first b`kind) and (1=count a) and (1=count b) and (`duplicated~first c`kind) and (1=count c)
            and (0<count d) and (0<count e)}[one] each kt;
    .qunit.assertEquals[bad;`symbol$();"each keyless table's differences are named"]};

.qt.qetl.compare.test_a_surplus_duplicate_is_a_duplicate_with_its_counts_not_a_missing_row:{[t]
    ls:([] s:`a`b`b`b; v:1 2 2 2j);
    d:(.qetl.compare.rows_compared[`nokey;("L";"R");ls;2#ls;00b])`rows;
    .qunit.assertEquals[(exec kind from d;exec detail from d);(enlist `duplicated;enlist "L 3 time(s), R 1");"3 on the left, 1 on the right"]};

.qt.qetl.compare.test_changed_keyless_rows_sharing_a_key_are_each_a_difference:{[t]
    n:1000;
    base:([] time:.qt.qetl.compare.from+0D00:00:01*til n; sym:n#`EURUSD; px:1.1+0.001*til n);
    chg:update px:px+?[(til n)<300;5f;0f] from base;
    d300:(.qetl.compare.rows_compared[`nokey;("L";"R");base;chg;00b])`rows;
    .qunit.assertEquals[count d300;600;"300 changed rows: one missing and one extra each"];
    all_chg:update px:px+5f from base;
    d:(.qetl.compare.rows_compared[`nokey;("L";"R");base;1_all_chg;00b])`rows;
    .qunit.assertEquals[count d;1999;"every row changed and one missing"]};

.qt.qetl.compare.test_a_key_is_one_duplicate_with_its_whole_counts:{[t]
    ls:([] f:1 1 2 5f; s:4#`a);
    rs:([] f:3 5f; s:2#`a);
    d:(.qetl.compare.rows_compared[`nokey;("L";"R");ls;rs;00b])`rows;
    .qunit.assertEquals[exec detail from d where kind=`duplicated;enlist "L 4 time(s), R 2";"one key, once, with 4 against 2"]};

.qt.qetl.compare.test_identical_large_keyless_tables_compare_in_a_blink:{[t]
    n:100000;
    big:([] time:.qt.qetl.compare.from+0D00:00:00.001*til n; sym:`$string n?100000; px:n?100f);
    t0:.z.p;
    d:(.qetl.compare.rows_compared[`nokey;("L";"R");big;big;00b])`rows;
    ms:(`long$.z.p-t0) div 1000000;
    .qunit.assertEquals[count d;0;"equal"];
    .qunit.assertTrue[ms<5000;"100k distinct keys, equal: not counted per key (took ",string[ms]," ms)"]};
