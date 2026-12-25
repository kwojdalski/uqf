/ test_fix.q - the FIX tag=value parser and the drop-copy dialect (.qt.qetl.fix, #3091).
/ .
/ Three claims, each of which fails silently if it is wrong. The parser accepts a message only if its
/ BodyLength and CheckSum are right: a message that is not is refused BY NAME, and nothing is
/ made up for it. The dialect reads only the tags it maps, so an absent tag is a null cell and never a
/ default. And the dialect is DATA: a second venue's parent-order tag is a declaration, not code.
/ .
/ Messages are built with .qetl.fix.build and .qetl.fix.encode and read back with the independent
/ parse and row, so a round trip is a real check of the pair; the checksums of the refusals are
/ made wrong by one rather than copied, so no test depends on a literal that happened to be right.

/ A reference ExecutionReport: a part fill of a buy, with every column the dialect maps.
.qt.qetl.fix.event:{[]
    `source_time`sending_time`venue`sym`order_id`cl_ord_id`orig_cl_ord_id`parent_id`exec_id`exec_type`ord_status`side`order_qty`price`last_qty`last_px`cum_qty`leaves_qty`avg_px`fee`fee_ccy`text!(
        2026.10.09D10:00:00.123000000;2026.10.09D10:00:00.124000000;`xsim;`BTC;"V1";"C2";"C1";"P7";"E9";`partial_fill;`partially_filled;1j;
        0.5;62000.5;0.25;62000.25;0.25;0.25;62000.25;3.875;`USDT;"filled in part")}

/ The type character of each column of an order_events row, from the plant table itself.
.qt.qetl.fix.types:{[]
    m:exec c!t from meta .qetl.plant.published `order_events;
    ty:{$[x=" "; "C"; x]} each m;
    cs:key .qt.qetl.fix.event[];
    cs!ty cs}

/ The message of the reference event.
.qt.qetl.fix.message:{[] .qetl.fix.encode[`fix;"|";.qt.qetl.fix.event[]]}

/ The same message with its checksum one off: right length, wrong sum.
.qt.qetl.fix.wrong_sum:{[m]
    cs:"J"$3#3_-7#m;
    (-7_m),"10=",.qetl.fix.three[(cs+1) mod 256],"|"}

/ A message with the reference's fields, any of them changed: tag -> text. Built, so its length and sum are right.
.qt.qetl.fix.build_with:{[changes]
    base:35 17 11 37 54 150 39 55 60 38 44 32 31 14 151 6!("8";"E9";"C2";"V1";"1";"1";"1";"BTC";"20261009-10:00:00.123";"0.5";"62000.5";"0.25";"62000.25";"0.25";"0.25";"62000.25");
    d:base,changes;
    .qetl.fix.build["|";"FIX.4.4";key d;value d]}

.qt.qetl.fix.counts_saved:()
.qt.qetl.fix.setUp_counts:{[] `.qt.qetl.fix.counts_saved set .qetl.fix.counts; `.qetl.fix.counts set (`symbol$())!`long$();}
.qt.qetl.fix.tearDown_counts:{[]
    `.qetl.fix.counts set .qt.qetl.fix.counts_saved;
    `.qetl.fix.dialects set (enlist `fix)#.qetl.fix.dialects;
    `.qetl.kafka.decoders set (`json`fix)#.qetl.kafka.decoders;
    }

/ --- the parser ------------------------------------------------------------

.qt.qetl.fix.test_a_message_round_trips_through_the_dialect:{[t]
    r:.qetl.fix.row[`fix;.qt.qetl.fix.types[];.qt.qetl.fix.message[]];
    .qunit.assertEquals[r;value .qt.qetl.fix.event[];"every column comes back as it went in"]};

.qt.qetl.fix.test_soh_and_pipe_separated_messages_are_the_same_message:{[t]
    m:.qt.qetl.fix.message[];
    s:.qetl.fix.encode[`fix;.qetl.fix.soh;.qt.qetl.fix.event[]];
    .qunit.assertEquals[.qetl.fix.parse m;.qetl.fix.parse s;"the pipe form is the SOH form with a visible separator"];
    .qunit.assertTrue[(.qetl.fix.soh in s) and not "|" in s;"the SOH message holds SOH and no pipe"];
    .qunit.assertEquals[last s;.qetl.fix.soh;"every field, the last too, is ended by the separator"]};

.qt.qetl.fix.test_a_pipe_in_text_survives_an_soh_message:{[t]
    e:@[.qt.qetl.fix.event[];`text;:;"a|b"];
    s:.qetl.fix.encode[`fix;.qetl.fix.soh;e];
    .qunit.assertEquals[.qetl.fix.parse[s] 58;"a|b";"an SOH message is never split at a pipe"]};

.qt.qetl.fix.test_a_known_message_has_the_reference_checksum_and_length:{[t]
    / 8=A|9=5|35=0|10=nnn| : the body "35=0|" is 5 bytes; the sum is taken with the separators as SOH
    m:.qetl.fix.build["|";"A";enlist 35j;enlist "0"];
    .qunit.assertEquals[m;"8=A|9=5|35=0|10=",.qetl.fix.three[(sum "j"$"8=A\0019=5\00135=0\001") mod 256],"|";"BodyLength and CheckSum by the definition"];
    .qunit.assertEquals[(.qetl.fix.parse m) 9;enlist "5";"the length it carries"]};

.qt.qetl.fix.test_a_bad_checksum_is_refused_by_name:{[t]
    .qunit.assertThrows[.qetl.fix.parse;.qt.qetl.fix.wrong_sum .qt.qetl.fix.message[];"fix: bad_checksum: *";"one off is refused"];
    .qunit.assertThrows[.qetl.fix.parse;ssr[.qt.qetl.fix.message[];"|10=";"|10=x"];"fix: bad_checksum: *three digits";"a checksum that is not three digits is refused"]};

.qt.qetl.fix.test_a_bad_body_length_is_refused_by_name:{[t]
    m:.qt.qetl.fix.message[];
    bl:(.qetl.fix.parse m) 9;
    .qunit.assertThrows[.qetl.fix.parse;ssr[m;"|9=",bl,"|";"|9=",string[1+"J"$bl],"|"];"fix: bad_body_length: *";"a length one too long is refused"];
    .qunit.assertThrows[.qetl.fix.parse;ssr[m;"|9=",bl,"|";"|9=",string[-1+"J"$bl],"|"];"fix: bad_body_length: *";"a length one too short is refused"]};

.qt.qetl.fix.test_a_truncated_message_is_refused:{[t]
    m:.qt.qetl.fix.message[];
    .qunit.assertThrows[.qetl.fix.parse;(count[m]-20)#m;"fix: missing_tag: CheckSum*";"a message cut off before its trailer is refused"]};

.qt.qetl.fix.test_a_malformed_message_is_refused_by_name_not_guessed_at:{[t]
    p:.qetl.fix.parse;
    .qunit.assertThrows[p;"";"fix: empty_message: *";"nothing"];
    .qunit.assertThrows[p;`notastring;"fix: not_text: *";"not text"];
    .qunit.assertThrows[p;"8=FIX.4.4|9=5|garbage|10=000|";"fix: malformed_field: no tag=value*";"a field with no ="];
    .qunit.assertThrows[p;"8=FIX.4.4|9=5|x=1|10=000|";"fix: malformed_field: the tag of*";"a tag that is not a number"];
    .qunit.assertThrows[p;"8=FIX.4.4||9=5|10=000|";"fix: malformed_field: an empty field*";"two separators in a row"];
    .qunit.assertThrows[p;"8=FIX.4.4|9=10|35=8|35=8|10=000|";"fix: duplicate_tag: tag 35*";"a repeated tag"];
    .qunit.assertThrows[p;"9=5|8=FIX.4.4|35=8|10=000|";"fix: missing_tag: BeginString*";"8 not first"];
    .qunit.assertThrows[p;"8=FIX.4.4|35=8|9=5|10=000|";"fix: missing_tag: BodyLength*";"9 not second"];
    .qunit.assertThrows[p;"8=FIX.4.4|9=5|10=000|35=8|";"fix: missing_tag: CheckSum*";"10 not last"];
    .qunit.assertThrows[p;.qetl.fix.build["|";"FIX.4.4";enlist 55j;enlist "BTC"];"fix: missing_tag: MsgType*";"no 35"]};

.qt.qetl.fix.test_a_refusal_names_itself:{[t]
    .qunit.assertEquals[.qetl.fix.refusal_name .qetl.fix.refusal[`bad_checksum;"x"];`bad_checksum;"the name is the second word"];
    .qunit.assertEquals[.qetl.fix.refusal_name "'type";`other;"an error that is not a refusal is other"];
    .qunit.assertEquals[.qetl.fix.refusal_name `type;`other;"and so is a non-string"]};

/ --- the dialect -----------------------------------------------------------

.qt.qetl.fix.test_a_required_tag_that_is_missing_is_refused:{[t]
    e:.qt.qetl.fix.event[];
    m:.qetl.fix.encode[`fix;"|";(enlist `exec_id) _ e];
    .qunit.assertThrows[{.qetl.fix.row[`fix;.qt.qetl.fix.types[];x]};m;"fix: missing_required: no value for exec_id (17)";"an ExecID is required"];
    m2:.qetl.fix.encode[`fix;"|";(`exec_id`side) _ e];
    .qunit.assertThrows[{.qetl.fix.row[`fix;.qt.qetl.fix.types[];x]};m2;"fix: missing_required: no value for exec_id (17), side (54)";"every missing tag is named together"]};

.qt.qetl.fix.test_only_an_execution_report_is_read:{[t]
    m:.qetl.fix.build["|";"FIX.4.4";35 55j;("D";"BTC")];
    .qunit.assertThrows[{.qetl.fix.row[`fix;.qt.qetl.fix.types[];x]};m;"fix: not_execution_report: MsgType (35) is D*";"a new-order message is not read as a report"]};

.qt.qetl.fix.test_an_absent_optional_tag_is_a_null_never_a_default:{[t]
    e:(`price`last_qty`last_px`text`fee_ccy`orig_cl_ord_id`parent_id) _ .qt.qetl.fix.event[];
    r:.qetl.fix.row[`fix;.qt.qetl.fix.types[];.qetl.fix.encode[`fix;"|";e]];
    d:(key .qt.qetl.fix.types[])!r;
    .qunit.assertTrue[all null (d`price;d`last_qty;d`last_px);"absent numbers are null, not zero"];
    .qunit.assertEquals[(d`text;d`orig_cl_ord_id;d`parent_id);(("";"";""));"absent strings are empty"]};

.qt.qetl.fix.test_a_value_that_is_not_what_its_column_holds_is_refused:{[t]
    f:{.qetl.fix.row[`fix;.qt.qetl.fix.types[];x]};
    b:.qt.qetl.fix.build_with;
    .qunit.assertThrows[f;b[(enlist 150)!enlist "Z"];"fix: bad_value: tag 150=Z is not one of*";"an ExecType the dialect does not know"];
    .qunit.assertThrows[f;b[(enlist 54)!enlist "9"];"fix: bad_value: tag 54=9 is not one of*";"a Side it does not know"];
    .qunit.assertThrows[f;b[(enlist 38)!enlist "lots"];"fix: bad_value: tag 38=lots is not a finite number";"a quantity that is not a number"];
    .qunit.assertThrows[f;b[(enlist 60)!enlist "yesterday"];"fix: bad_value: tag 60=yesterday is not a UTCTimestamp*";"a time that is not a UTCTimestamp"]};

.qt.qetl.fix.test_the_dialect_maps_exactly_the_columns_of_order_events:{[t]
    payload:(cols .qetl.plant.published `order_events) except .qetl.kafka.coordinates,.qetl.kafka.receipt;
    .qunit.assertEquals[asc key (.qetl.fix.dialect.get `fix)`tags;asc payload;"every payload column has a tag and no tag has no column"]};

.qt.qetl.fix.test_every_exec_type_status_and_side_maps_to_the_plants_words:{[t]
    d:.qetl.fix.dialect.get `fix;
    .qunit.assertEquals[asc key d`exec_types;asc `$'"0123456789ABCDEFGHI";"every FIX 4.4 ExecType, and 4.2's 1 and 2"];
    .qunit.assertEquals[asc key d`statuses;asc `$'"0123456789ABCDE";"every FIX 4.4 OrdStatus"];
    .qunit.assertEquals[asc value d`sides;-1 1j;"sides are +1 and -1"]};

.qt.qetl.fix.test_a_fill_during_a_pending_replace_and_a_bust_decode:{[t]
    sch:`exec_type`ord_status!"ss";
    m:{[x;o] .qetl.fix.build["|";"FIX.4.4";35 17 11 37 54 150 39 55 60;("8";"E1";"C1";"V1";"1";x;o;"BTC";"20261009-10:00:00")]};
    .qunit.assertEquals[.qetl.fix.row[`fix;sch;m["F";"E"]];(`trade;`pending_replace);"150=F 39=E is a fill, not a bad value"];
    .qunit.assertEquals[.qetl.fix.row[`fix;sch;m["H";"1"]];(`trade_cancel;`partially_filled);"150=H is a bust"];
    .qunit.assertEquals[.qetl.fix.row[`fix;sch;m["3";"3"]];(`done_for_day;`done_for_day);"done for day"]};

.qt.qetl.fix.test_a_second_dialect_is_a_declaration_not_code:{[t]
    base:.qetl.fix.dialect.get `fix;
    .qetl.fix.dialect.define[`fix_b;`tags`parent_tag`msg_type`required`exec_types`statuses`sides!(
        (key[base`tags] except `parent_id)#base`tags;9000;base`msg_type;base`required;base`exec_types;base`statuses;base`sides)];
    m:.qetl.fix.build["|";"FIX.4.4";35 17 11 37 54 150 39 55 60 583 9000;("8";"E1";"C1";"V1";"1";"F";"2";"BTC";"20261009-10:00:00";"wrong";"right")];
    sch:(enlist `parent_id)!enlist "C";
    .qunit.assertEquals[.qetl.fix.row[`fix;sch;m];enlist "wrong";"the default dialect reads tag 583"];
    .qunit.assertEquals[.qetl.fix.row[`fix_b;sch;m];enlist "right";"the second reads tag 9000, and nothing else changed"];
    .qunit.assertTrue[`fix_b in key .qetl.kafka.decoders;"a dialect is a Kafka wire format of its own name"]};

.qt.qetl.fix.test_a_dialect_declaration_is_checked:{[t]
    base:.qetl.fix.dialect.get `fix;
    .qunit.assertThrows[{.qetl.fix.dialect.define[`fix_c;x]};(enlist `tags)!enlist base`tags;"define: FIX dialect fix_c is missing*";"a declaration with keys missing"];
    .qunit.assertThrows[{.qetl.fix.dialect.define[`fix_c;x]};base,(enlist `extra)!enlist 1;"define: FIX dialect fix_c declares extra, which a FIX dialect does not take*";"an unknown key"];
    .qunit.assertThrows[{.qetl.fix.dialect.define[`fix_c;x]};@[base;`required;:;`sym`nope];"define: FIX dialect fix_c requires nope, which have no tag";"a required column no tag maps"];
    .qunit.assertThrows[{.qetl.fix.row[`fix;(enlist `bogus)!enlist "C";"x"]};::;"fix: dialect fix maps no tag for column(s) bogus";"a column the dialect does not map"]};

/ --- what the decoder counts and logs ------------------------------------

/ Decode a message with a bad checksum twice, each refusal caught.
.qt.qetl.fix.refuse_twice:{[]
    bad:.qt.qetl.fix.wrong_sum .qt.qetl.fix.message[];
    {@[.qetl.fix.decode[`fix;.qt.qetl.fix.types[]];x;{[e] ::}]} each 2#enlist bad;
    }

.qt.qetl.fix.test_the_decoder_counts_what_it_accepts_and_what_it_refuses:{[t]
    sch:.qt.qetl.fix.types[];
    ok:.qt.qetl.fix.message[];
    bad:.qt.qetl.fix.wrong_sum ok;
    r:.qetl.fix.decode[`fix;sch;ok];
    .qunit.assertEquals[r;value .qt.qetl.fix.event[];"an accepted message is decoded"];
    lines:.qt.support.captured_log[0b;.qt.qetl.fix.refuse_twice];
    .qunit.assertEquals[.qetl.fix.counts;`accepted`bad_checksum!1 2j;"one accepted, two refused by name"];
    .qunit.assertEquals[count lines;2;"each refusal is logged once"];
    .qunit.assertEquals[(first lines)0;`WARNING;"at WARNING"];
    .qunit.assertThrows[.qetl.fix.decode[`fix;sch;];bad;"fix: bad_checksum: *";"and the refusal is raised again for the ingest to dead-letter"]};

/ --- what the raw casts let through (#3195) --------------------------------

/ "N"$"25:00:00" is a day and an hour: the row rolled into the next day.
.qt.qetl.fix.test_an_hour_past_23_is_refused:{[t]
    f:.qetl.fix.timestamp[60];
    .qunit.assertThrows[f;"20261001-25:00:00";"fix: bad_value: tag 60=20261001-25:00:00 is not a UTCTimestamp*";"hour 25"];
    .qunit.assertThrows[f;"20261001-24:00:00";"fix: bad_value: tag 60=20261001-24:00:00 is not a UTCTimestamp*";"hour 24"];
    .qunit.assertEquals[f "20261001-23:59:59.999";2026.10.01D23:59:59.999;"the last millisecond of a day reads"]};

/ "J"$"--5" is 5, "F"$"0x10" 16: FIX numbers have no doubled sign, plus, exponent or hex.
.qt.qetl.fix.test_a_number_is_read_by_the_fix_grammar_not_qs_casts:{[t]
    j:.qetl.fix.value[.qetl.fix.dialect.get `fix;`order_qty;"j";38];
    fl:.qetl.fix.value[.qetl.fix.dialect.get `fix;`price;"f";44];
    .qunit.assertThrows[j;"--5";"fix: bad_value: tag 38=--5 is not a whole number";"a doubled sign"];
    .qunit.assertThrows[j;"+-3";"fix: bad_value: tag 38=+-3 is not a whole number";"a plus"];
    .qunit.assertThrows[j;"9223372036854775807";"fix: bad_value: tag 38=9223372036854775807 is not a whole number";"an overflow to 0W"];
    .qunit.assertThrows[fl;"0x10";"fix: bad_value: tag 44=0x10 is not a finite number";"hex"];
    .qunit.assertThrows[fl;"--5";"fix: bad_value: tag 44=--5 is not a finite number";"a doubled sign"];
    .qunit.assertEquals[(j "-5";fl "-62000.5";fl "5.");(-5;-62000.5;5f);"FIX's own numbers read"]};

/ An exec_type the dialect does not map was written as an empty tag 150.
.qt.qetl.fix.test_encoding_a_value_the_dialect_does_not_map_is_refused:{[t]
    .qunit.assertThrows[.qetl.fix.encode[`fix;"|"];`sym`side`exec_type!(`BTC;1j;`bogus);"fix: exec_type `bogus is not one of `new*";"an unmapped exec_type"]};

/ A message cut right after its checksum's digits is not known to be whole.
.qt.qetl.fix.test_a_message_must_end_with_its_separator:{[t]
    m:.qt.qetl.fix.message[];
    .qunit.assertThrows[.qetl.fix.parse;-1_m;"fix: malformed_field: the message does not end with its separator*";"no separator after 10="]};

/ A parent_tag of 11 made parent_id a copy of cl_ord_id.
.qt.qetl.fix.test_two_columns_on_one_tag_are_refused:{[t]
    base:.qetl.fix.dialect.get `fix;
    d:@[base;`tags;:;(key[base`tags] except `parent_id)#base`tags];
    .qunit.assertThrows[{.qetl.fix.dialect.define[`fix_d;x]};@[d;`parent_tag;:;11];
        "define: FIX dialect fix_d maps cl_ord_id, parent_id to tag 11 - each column needs its own tag";"parent_tag on cl_ord_id's tag"]};

/ --- the second hunt (#3262) ------------------------------------------------

/ Ten decimals wrote 4e-11 as 0 and cut a small price's digits; .Q.f wrote 9e5 and up with an exponent.
.qt.qetl.fix.test_a_float_is_written_exactly_and_without_an_exponent:{[t]
    xs:4e-11 1.23456789012345e-6 0.1 9e5 123456789.123 1e20 -2.5 0.30000000000000004;
    txt:.qetl.fix.number each xs;
    .qunit.assertEquals[txt 0 1 3 5;("0.00000000004";"0.00000123456789012345";"900000";"100000000000000000000");"no exponent, every digit"];
    .qunit.assertTrue[all 0f=xs-"F"$txt;"each reads back as the very same float"];
    r:`source_time`sym`order_id`cl_ord_id`exec_id`exec_type`ord_status`side`price`last_px!(2026.10.09D10:00:00.123;`SHIB;"V1";"C1";"E1";`new;`new;1j;4e-11;1.23456789012345e-6);
    back:.qetl.fix.row[`fix;`price`last_px!"ff";.qetl.fix.encode[`fix;"|";r]];
    .qunit.assertTrue[all 0f=(4e-11;1.23456789012345e-6)-back;"and a message round-trips them"];
    .qunit.assertThrows[.qetl.fix.number;0w;"fix: 0w is not a finite number";"infinity"];
    .qunit.assertThrows[.qetl.fix.number;1e-300;"fix: 1e-300 cannot be written as a FIX Float";"a text too long to read back"]};

/ A value holding the separator ended its field early: the message could not be decoded.
.qt.qetl.fix.test_a_value_holding_the_separator_is_refused:{[t]
    r:@[.qt.qetl.fix.event[];`text;:;"a|b"];
    .qunit.assertThrows[.qetl.fix.encode[`fix;"|"];r;"fix: text holds the separator or SOH*";"a pipe in a pipe message"];
    .qunit.assertThrows[.qetl.fix.encode[`fix;.qetl.fix.soh];@[r;`text;:;"a",.qetl.fix.soh,"b"];"fix: text holds the separator or SOH*";"an SOH in an SOH message"];
    .qunit.assertEquals[.qetl.fix.row[`fix;(enlist `text)!enlist "C";.qetl.fix.encode[`fix;.qetl.fix.soh;r]];enlist "a|b";"a pipe in an SOH message is fine"]};

/ A dialect named json replaced the JSON decoder of every topic.
.qt.qetl.fix.test_a_dialect_cannot_take_another_wire_formats_name:{[t]
    .qunit.assertThrows[.qetl.fix.dialect.define[`json];.qetl.fix.dialect.get `fix;"define: FIX dialect json would replace the json wire format's decoder*";"json"];
    .qunit.assertEquals[.qetl.kafka.decoders`json;.qetl.kafka.decode_json;"the JSON decoder is untouched"]};

/ A programming error that starts with "fix: " was counted as a refusal named by its sentence.
.qt.qetl.fix.test_an_error_that_is_not_a_refusal_is_named_other:{[t]
    .qunit.assertEquals[.qetl.fix.refusal_name each ("fix: bad_value: tag 44=x";"fix: dialect fix maps no tag for column(s) x";"type");`bad_value`other`other;"only a listed refusal is a name"]};

/ KDB-X's "N"$ took any separator between the minutes and seconds.
.qt.qetl.fix.test_a_timestamp_is_checked_character_by_character:{[t]
    f:.qetl.fix.timestamp[60];
    .qunit.assertThrows[f;"20261001-10:00-30";"fix: bad_value: tag 60=20261001-10:00-30 is not a UTCTimestamp*";"a minus before the seconds"];
    .qunit.assertThrows[f;"20261001-10.00.00";"fix: bad_value: tag 60=20261001-10.00.00 is not a UTCTimestamp*";"points"];
    .qunit.assertThrows[f;"20261001-10:00:00,123";"fix: bad_value: tag 60=20261001-10:00:00,123 is not a UTCTimestamp*";"a comma before the fraction"];
    .qunit.assertThrows[f;"20261001-10:00:00.12a";"fix: bad_value: tag 60=20261001-10:00:00.12a is not a UTCTimestamp*";"a letter in the fraction"];
    .qunit.assertEquals[f "20261001-10:00:00.123456";2026.10.01D10:00:00.123456;"microseconds read"]};

/ #3404 CORED3-3: an infinity is refused by name; a real and an int are written like a float and a long.
.qt.qetl.fix.test_infinities_are_refused_and_reals_and_ints_are_written:{[t]
    e:.qetl.fix.encode[`fix;"|"];
    .qunit.assertThrows[e;`source_time`sym!(0Wp;`BTC);"fix: source_time 0Wp is not a finite timestamp";"an infinite timestamp"];
    .qunit.assertThrows[e;`sym`cum_qty!(`BTC;0Wj);"fix: cum_qty 0W is not a finite integer";"an infinite long"];
    .qunit.assertThrows[e;`sym`cum_qty!(`BTC;-0Wi);"fix: cum_qty -0Wi is not a finite integer";"an infinite int"];
    .qunit.assertEquals[e `sym`price!(`BTC;0.1e);e `sym`price!(`BTC;0.1);"a real by its own shortest text"];
    .qunit.assertEquals[e `sym`price!(`BTC;2i);e `sym`price!(`BTC;2j);"an int as a long"]};

/ #3404 CORED3-4: parse reads SOH or a pipe only, so build refuses any other separator.
.qt.qetl.fix.test_a_separator_other_than_soh_or_a_pipe_is_refused:{[t]
    .qunit.assertThrows[{.qetl.fix.encode[`fix;",";`sym`side!(`BTC;1j)]};::;"fix: the separator must be SOH or \"|\", not \",\"";"encode"];
    .qunit.assertThrows[{.qetl.fix.build[",";"FIX.4.4";enlist 35j;enlist "8"]};::;"fix: the separator must be SOH or*";"build"]};

/ #3404 CORED3-5: a tag or BodyLength is plain digits - no sign, no leading zero.
.qt.qetl.fix.test_a_tag_or_body_length_with_a_sign_or_leading_zero_is_refused:{[t]
    fixup:{[len;body] pre:"8=FIX.4.4|9=",len,"|"; pre,body,"10=",.qetl.fix.three[.qetl.fix.checksum .qetl.fix.wire[pre,body;"|"]],"|"};
    body:"35=8|055=BTC|+54=1|";
    .qunit.assertThrows[.qetl.fix.parse;fixup[string count body;body];"fix: malformed_field: the tag of \"055=BTC\" is not a number*";"a leading zero"];
    body:"35=8|55=BTC|+54=1|";
    .qunit.assertThrows[.qetl.fix.parse;fixup[string count body;body];"fix: malformed_field: the tag of \"+54=1\" is not a number*";"a sign"];
    body:"35=8|55=BTC|54=1|";
    .qunit.assertThrows[.qetl.fix.parse;fixup["+",string count body;body];"fix: bad_body_length: 9=+17*";"a signed BodyLength"];
    .qunit.assertEquals[(.qetl.fix.parse fixup[string count body;body]) 55;"BTC";"the plain message still parses"]};

/ #3389 CORED3-2: parent_tag 10 decoded the checksum into parent_id, and 9 the
/ body length; encode then wrote a second 10= that decode refuses.
.qt.qetl.fix.test_a_header_or_trailer_tag_is_refused:{[t]
    base:.qetl.fix.dialect.get `fix;
    d:@[base;`tags;:;(key[base`tags] except `parent_id)#base`tags];
    {[d;tag] .qunit.assertThrows[{.qetl.fix.dialect.define[`fix_h;x]};@[d;`parent_tag;:;tag];
        "define: FIX dialect fix_h maps parent_id to a FIX header or trailer tag (8, 9, 10, 35) - use a body tag";
        "parent_tag ",string tag]}[d] each 8 9 10 35;
    .qunit.assertThrows[{.qetl.fix.dialect.define[`fix_h;x]};@[d;`tags;,;(enlist `sym)!enlist 35];
        "define: FIX dialect fix_h maps sym to a FIX header or trailer tag*";"a column's own tag"];
    .qunit.assertFalse[`fix_h in key .qetl.fix.dialects;"and nothing is registered"]};

/ hunt 1225 #7: a symbol ends at a NUL, so BTC\000USD was published as BTC. What costs nobody anything is still read:
/ NULs and blanks after the text are padding, and a blank or cut field that no one requires is null.
.qt.qetl.fix.required_text:52 55 37 11 17 150 39 54!("20261009-10:00:00";"BTC";"V1";"C1";"E1";enlist "0";enlist "0";enlist "1")

/ A framed message of the required tags with some replaced or added.
.qt.qetl.fix.framed:{[tags]
    d:(.qt.qetl.fix.required_text,(enlist 60)!enlist "20261009-10:00:00"),tags;
    body:"35=8|",raze {string[x],"=",y,"|"}'[key d;value d];
    pre:"8=FIX.4.4|9=",string[count body],"|";
    (pre,body,"10=",.qetl.fix.three[.qetl.fix.checksum .qetl.fix.wire[pre,body;"|"]],"|")}

.qt.qetl.fix.symbols:`sym`order_id`cl_ord_id`exec_id`exec_type`ord_status`side`venue`fee_ccy`orig_cl_ord_id`parent_id

.qt.qetl.fix.symbols_of:{[tags] .qt.qetl.fix.symbols!.qetl.fix.row[`fix;.qt.qetl.fix.symbols!"ssssssjssss";.qt.qetl.fix.framed tags]}

.qt.qetl.fix.test_a_padded_or_blank_optional_tag_does_not_cost_the_message:{[t]
    f:{[c;tag;text] .qt.qetl.fix.symbols_of[(enlist tag)!enlist text] c};
    got:(f[`fee_ccy;479;enlist " "];f[`venue;207;"  "];f[`fee_ccy;479;"USD\000"];f[`venue;207;"XLON\000\000\000"];f[`sym;55;"BTC\000\000"];f[`side;54;"2\000"];f[`fee_ccy;479;"EUR\000USD"]);
    .qunit.assertEquals[got;(`;`;`USD;`XLON;`BTC;-1j;`);"padding goes, a blank optional field is null, and so is one a NUL would cut short"]};

.qt.qetl.fix.test_a_required_tag_a_nul_would_cut_short_or_only_blanks_is_refused:{[t]
    f:{[tag;text] .qt.qetl.fix.symbols_of (enlist tag)!enlist text};
    .qunit.assertThrows[f[55];"EUR\000USD";"fix: bad_value: tag 55=EUR?USD holds a NUL character";"a NUL inside"];
    .qunit.assertThrows[f[54];"1\0002";"fix: bad_value: tag 54=1?2 holds a NUL character";"and in a mapped code, which was read as 1"];
    .qunit.assertThrows[f[37];"  ";"fix: bad_value: tag 37=*is blank";"only blanks"];
    .qunit.assertThrows[f[37];"\000";"fix: bad_value: tag 37=*is blank";"only a NUL"];
    spec:@[.qetl.fix.dialect.get `fix;`required;except;`side];
    .qunit.assertEquals[.qetl.fix.value[spec;`side;"j";54] each ("  ";"1\0002");0N 0N;"a mapped code no one requires is null"]};

/ Every message without a NUL inside a value reads as it did: each symbol as `$ of its text.
.qt.qetl.fix.test_random_padding_never_changes_or_refuses_a_message:{[t]
    system "S 1225";
    one:{[i]
        req:55 37 11 17!{[x] (rand[3]#" "),x,rand[4]?" \000"} each ("BTC";"V 1";"C1";"E1");
        opt:207 479 41 583!{[x] (rand[3]#" "),(count[x]*rand 2)#x} each ("XLON";"USD";"O1";"P1");
        opt:opt,'{[x] rand[4]?" \000"} each opt;
        opt:(where 0<count each opt)#opt;
        got:@[.qt.qetl.fix.symbols_of;req,opt;{x}];
        want:`sym`order_id`cl_ord_id`exec_id`venue`fee_ccy`orig_cl_ord_id`parent_id!`$((req,opt) 55 37 11 17),{[o;x] $[x in key o; o x; ""]}[opt] each 207 479 41 583;
        $[99h=type got; want~key[want]#got; 0b]};
    .qunit.assertTrue[all one each til 500;"none refused, none read otherwise"]};
