// test_coercion.q - tests for src/etl/core/coercion.q (.qetl.coerce), the shared
// text-to-type layer.
//
// The three trap classes named on issue #73 as having actually bitten the
// real sources: floats, timestamps, and symbols. Each is asserted against
// MEASURED q behaviour rather than against what one might assume - and two
// assumptions turned out to be wrong, so those are pinned here too, because
// a test that records "q already does the right thing" stops someone
// re-adding a workaround for a trap that does not exist.
//
// Load tests/lib/qunit.q, tests/lib/support.q and src/etl/core/coercion.q
// before this file.


/ --- floats: the decimal comma DELETES the value -------------------------

/ Measured: "F"$"1,0842" is 0n. So a European decimal comma does not
/ truncate to 1f, it nulls the whole value - and a null rate reads
/ downstream as "no data for this row" rather than as a parse failure
/ anyone would investigate.
.qt.qetl.coerce.test_q_itself_loses_a_comma_decimal_entirely:{[t]
    .qunit.assertEquals[null "F"$"1,0842";1b;"the trap this function exists for: q nulls the value rather than erroring"]};

.qt.qetl.coerce.test_a_comma_decimal_is_recovered:{[t]
    .qunit.assertEquals[.qetl.coerce.to_float["1,0842"];1.0842;"a European decimal separator survives"]};

.qt.qetl.coerce.test_a_plain_decimal_still_works:{[t]
    .qunit.assertEquals[.qetl.coerce.to_float["1.0842"];1.0842;"the ordinary form is unaffected"]};

/ "1,234.56" is ambiguous between a thousands separator and something
/ malformed, and no rule is safe: read as European it is 1234.56, read as a
/ thousands separator it is also 1234.56, but "1,234" alone is either 1234
/ or 1.234. Refusing beats guessing, because a wrong magnitude in an FX rate
/ is not a rounding error.
.qt.qetl.coerce.test_a_mixed_comma_and_dot_is_refused_rather_than_guessed:{[t]
    .qunit.assertEquals[null .qetl.coerce.to_float["1,234.56"];1b;"an ambiguous separator is nulled, not guessed at"]};

/ #3499 A19: the three digits are counted up to an exponent, which is no part of them.
.qt.qetl.coerce.test_a_comma_before_three_digits_and_an_exponent_is_refused:{[t]
    .qunit.assertEquals[null .qetl.coerce.to_float["1,234e5"];1b;"as ambiguous as 1,234"];
    .qunit.assertEquals[.qetl.coerce.to_float["1,5e3"];1500f;"one digit, then an exponent: a decimal comma"];
    .qunit.assertEquals[.qetl.coerce.to_float["1,2345e1"];12.345;"four digits are unambiguous"]};

.qt.qetl.coerce.test_a_comma_before_exactly_three_digits_is_refused:{[t]
    / 1234 with a thousands separator, or 1.234 with a decimal comma: either
    / reading is common, and the wrong one is 1000x off
    r:.qetl.coerce.to_float each ("1,234";"12,345";"-1,000");
    .qunit.assertEquals[all null r;1b;"ambiguous, so nulled - a counted coercion failure"]};

.qt.qetl.coerce.test_a_comma_before_other_digit_counts_is_a_decimal:{[t]
    .qunit.assertEquals[.qetl.coerce.to_float each ("1,5";"1,25";"1,0842");1.5 1.25 1.0842;"not three digits, so not a thousands group"]};

.qt.qetl.coerce.test_a_misplaced_sign_is_not_a_number:{[t]
    / "F"$"--1" is 1: every character is numeric, so the character test alone passed it
    r:(.qetl.coerce.to_float each ("--1";"1-2";"+-3")),.qetl.coerce.to_long each ("--1";"5-");
    .qunit.assertEquals[all null r;1b;"a sign only at the start or after an exponent"]};

.qt.qetl.coerce.test_a_single_digit_is_a_number:{[t]
    / "5" is a char atom, not a string - the sign check threw 'type on it
    .qunit.assertEquals[(.qetl.coerce.to_float "5";.qetl.coerce.to_long "7");(5f;7);"one character is still text to coerce"]};

.qt.qetl.coerce.test_a_sign_where_numbers_have_one_still_parses:{[t]
    .qunit.assertEquals[(.qetl.coerce.to_float each ("-1.5";"+2";"1e-5";"1E+2")),`float$.qetl.coerce.to_long "-7";-1.5 2 1e-5 100 -7f;"leading and exponent signs"]};

.qt.qetl.coerce.test_an_exponent_parses:{[t]
    .qunit.assertEquals[.qetl.coerce.to_float["1.0842e0"];1.0842;"exponent notation is a legitimate float form"]};

.qt.qetl.coerce.test_a_negative_parses:{[t]
    .qunit.assertEquals[.qetl.coerce.to_float["-0.5"];-0.5;"a negative is not malformed"]};

.qt.qetl.coerce.test_text_that_is_not_a_number_is_nulled:{[t]
    .qunit.assertEquals[null .qetl.coerce.to_float["n/a"];1b;"a non-numeric field is null rather than a partial parse"]};

/ This one records that q ALREADY does the right thing. I expected "F"$"" to
/ be 0f - a missing rate becoming a real price of zero - and it is not: it
/ is 0n. Pinned so nobody adds a workaround for a trap that does not exist.
.qt.qetl.coerce.test_q_already_maps_empty_to_null_not_zero:{[t]
    .qunit.assertEquals[null "F"$"";1b;"q maps empty to null already; this layer agrees with it rather than correcting it"]};

.qt.qetl.coerce.test_empty_is_null_not_zero:{[t]
    .qunit.assertEquals[null .qetl.coerce.to_float[""];1b;"a missing number must never read as a real zero"]};

.qt.qetl.coerce.test_whitespace_only_is_null:{[t]
    .qunit.assertEquals[null .qetl.coerce.to_float["   "];1b;"a padded empty field is still empty"]};

.qt.qetl.coerce.test_a_long_parses_and_empties_to_null:{[t]
    .qunit.assertEquals[(.qetl.coerce.to_long["1000000"];null .qetl.coerce.to_long[""]);(1000000j;1b);"the same empty rule applies to integers"]};

/ --- timestamps: the worst trap -----------------------------------------

/ Measured: "P"$"2026.09.15" silently yields midnight. Every row in a day
/ then collapses onto 00:00, intraday ordering is destroyed, and every
/ markout at a positive horizon reads the wrong quote. Nothing errors.
.qt.qetl.coerce.test_q_itself_widens_a_date_to_midnight_silently:{[t]
    .qunit.assertEquals["P"$"2026.09.15";2026.09.15D00:00:00.000000000;"the trap: a date becomes a timestamp at midnight with no complaint"]};

/ So a date-only value is REFUSED rather than widened. A caller that
/ genuinely wants midnight has to say so.
.qt.qetl.coerce.test_a_date_only_value_is_refused_not_widened:{[t]
    .qunit.assertEquals[null .qetl.coerce.to_timestamp["2026-09-15"];1b;"refusing beats destroying intraday ordering"]};

.qt.qetl.coerce.test_a_zoned_or_bare_separator_date_is_refused_like_a_date_only_one:{[t]
    r:.qetl.coerce.to_timestamp each ("2026-09-15Z";"2026-09-15z";"2026.09.15D";"2026-09-15T";"2026-09-15T+02:00";"2026-09-15 Z");
    .qunit.assertEquals[null r;111111b;"a zone suffix or a separator with no clock is still a date with no time"]};

.qt.qetl.coerce.test_a_date_only_q_format_value_is_also_refused:{[t]
    .qunit.assertEquals[null .qetl.coerce.to_timestamp["2026.09.15"];1b;"the refusal is about the missing time, not the separator style"]};

.qt.qetl.coerce.test_an_iso_timestamp_parses:{[t]
    .qunit.assertEquals[.qetl.coerce.to_timestamp["2026-09-15T09:30:00"];2026.09.15D09:30:00.000000000;"ISO is a legitimate source format"]};

.qt.qetl.coerce.test_a_q_format_timestamp_parses:{[t]
    .qunit.assertEquals[.qetl.coerce.to_timestamp["2026.09.15D09:30:00"];2026.09.15D09:30:00.000000000;"so is q's own"]};

.qt.qetl.coerce.test_sub_second_precision_survives:{[t]
    .qunit.assertEquals[.qetl.coerce.to_timestamp["2026-09-15T09:30:00.123456789"];2026.09.15D09:30:00.123456789;"nanosecond precision is not rounded away"]};

.qt.qetl.coerce.test_midnight_can_be_asked_for_explicitly:{[t]
    .qunit.assertEquals[.qetl.coerce.to_date_as_midnight["2026-09-15"];2026.09.15D00:00:00.000000000;"a caller for whom midnight is correct says so, greppably"]};

.qt.qetl.coerce.test_a_full_timestamp_is_not_a_date_at_midnight:{[t]
    / "D"$ read it as 0000.00.00 and the cast made -0Wp, which no null check catches
    r:.qetl.coerce.to_date_as_midnight each ("2026-09-15T12:00:00";"2026.09.15D12:00");
    .qunit.assertEquals[r;0N 0Np;"refused as null, not published as minus infinity"]};

.qt.qetl.coerce.test_a_zone_offset_is_applied_so_the_result_is_utc:{[t]
    r:.qetl.coerce.to_timestamp each ("2026-09-15T11:30:00+02:00";"2026-09-15T04:30:00-05:00";"2026-09-15T15:00:00+0530";"2026-09-15T12:30:00+03");
    .qunit.assertEquals[r;4#2026.09.15D09:30:00.000000000;"+02:00, -05:00, +0530 and +03 all land on the same UTC instant"]};

.qt.qetl.coerce.test_z_and_a_zero_offset_are_utc:{[t]
    r:.qetl.coerce.to_timestamp each ("2026-09-15T09:30:00Z";"2026-09-15T09:30:00+00:00";"2026-09-15T09:30:00.5-00:00");
    .qunit.assertEquals[r;2026.09.15D09:30:00 2026.09.15D09:30:00 2026.09.15D09:30:00.5;"Z, +00:00 and -00:00 change nothing"]};

.qt.qetl.coerce.test_an_offset_crosses_midnight:{[t]
    .qunit.assertEquals[.qetl.coerce.to_timestamp["2026-09-15T01:00:00+02:00"];2026.09.14D23:00:00.000000000;"the UTC date is the day before - the row belongs in that window"]};

.qt.qetl.coerce.test_an_unreadable_offset_is_null_not_ignored:{[t]
    r:.qetl.coerce.to_timestamp each ("2026-09-15T09:30:00+2";"2026-09-15T09:30:00+25:00";"2026-09-15T09:30:00+02:75";"2026-09-15T09:30:00+ab:cd");
    .qunit.assertEquals[all null r;1b;"a suffix that is there but cannot be read is a failure, not a clock read as UTC"]};

.qt.qetl.coerce.test_date_only_detection_is_exported:{[t]
    .qunit.assertEquals[.qetl.coerce.is_date_only each ("2026-09-15";"2026-09-15T09:30:00");10b;"'did the source give me a date' is answerable directly"]};

.qt.qetl.coerce.test_a_malformed_timestamp_is_null:{[t]
    .qunit.assertEquals[null .qetl.coerce.to_timestamp["not a date"];1b;"garbage is null rather than a partial parse"]};

/ "P"$ rolls an impossible hour into the next day (25:00 -> 01:00 tomorrow)
/ though it nulls an impossible minute or second. A window bound that did
/ that would silently move a backfill by a day.
.qt.qetl.coerce.test_an_impossible_hour_is_null_not_a_later_day:{[t]
    r:.qetl.coerce.to_timestamp each ("2026-09-15T25:00:00";"2026-09-15T48:00:00";"2026-09-15T99:00:00Z";"2026-09-15 25:00:00";"2026-09-15T24:30:00";"2026-09-15T25:00:00+02:00");
    .qunit.assertEquals[null r;111111b;"each is null, none a later day"]};

.qt.qetl.coerce.test_an_impossible_minute_or_second_is_still_null:{[t]
    r:.qetl.coerce.to_timestamp each ("2026-09-15T12:60:00";"2026-09-15T12:00:60");
    .qunit.assertEquals[null r;11b;"minutes and seconds were already refused"]};

/ "05/09/2026" is 5 September or 9 May; q reads it as the latter without
/ erroring, and "15/09/2026" as null. Refused for both, like "1,234".
.qt.qetl.coerce.test_a_slashed_date_is_refused_as_ambiguous:{[t]
    d:.qetl.coerce.to_date_as_midnight each ("05/09/2026";"15/09/2026";"2026/09/15");
    p:.qetl.coerce.to_timestamp each ("05/09/2026 09:30:00";"15/09/2026 09:30:00";"2026/09/15D09:30:00");
    .qunit.assertEquals[(null d;null p);(111b;111b);"no slashed date reaches a parse"]};

/ #2868: "P"$ reads digit-only text and a day-first dashed date as something
/ else, never null: epoch milliseconds "1772029800020" became 2006.03.14, and
/ "05-02-2026" 2 May while "25-02-2026" was null - the slashed date's trap.
.qt.qetl.coerce.test_digit_only_and_day_first_text_is_refused:{[t]
    r:.qetl.coerce.to_timestamp each ("1772029800020";"1694772000000";"20260915103000";"05-02-2026 14:30:00";"25-02-2026 14:30:00";"09-15-2026 10:30:00");
    .qunit.assertEquals[null r;111111b;"no epoch, compact or day/month-first text reaches a parse"]};

.qt.qetl.coerce.test_a_space_separated_iso_timestamp_still_parses:{[t]
    .qunit.assertEquals[.qetl.coerce.to_timestamp["2026-09-15 09:30:00"];2026.09.15D09:30:00.000000000;"a space is a separator"]};

.qt.qetl.coerce.test_unslashed_dates_still_parse:{[t]
    d:.qetl.coerce.to_date_as_midnight each ("2026-09-15";"2026.09.15");
    .qunit.assertEquals[d;2#2026.09.15D00:00:00.000000000;"ISO and dotted dates are unaffected"]};

.qt.qetl.coerce.test_hour_edges_still_parse:{[t]
    r:.qetl.coerce.to_timestamp each ("2026-09-15T00:00:00";"2026-09-15T23:59:59.999999999";"2026-09-15T24:00:00";"2026-09-15T24:00:00.000");
    .qunit.assertEquals[r;2026.09.15D00:00:00.000000000 2026.09.15D23:59:59.999999999 2026.09.16D00:00:00.000000000 2026.09.16D00:00:00.000000000;"00:00, the last nanosecond and ISO's 24:00:00 are accepted"]};

/ --- symbols: case is the trap, whitespace is not -----------------------

/ Measured: `$"eurusd" does NOT match `EURUSD, and that is silent - every
/ join returns zero rows and reads as "no data for that pair".
.qt.qetl.coerce.test_q_does_not_fold_case:{[t]
    .qunit.assertEquals[(`$"eurusd")~`EURUSD;0b;"the trap: a lower-case source symbol misses every join, with no error"]};

.qt.qetl.coerce.test_case_is_folded:{[t]
    .qunit.assertEquals[.qetl.coerce.to_symbol[" eurusd"];`EURUSD;"the library's convention is upper-case pairs throughout"]};

/ This records that I was WRONG about trailing whitespace: q's `$ trims it
/ already, the symbol is 6 characters, and it matches and joins correctly.
/ Pinned so the trim below is never cited as fixing a q behaviour.
.qt.qetl.coerce.test_q_already_trims_trailing_whitespace:{[t]
    padded:`$"EURUSD ";
    .qunit.assertEquals[(count string padded;padded~`EURUSD);(6;1b);"q trims on symbol construction, so whitespace is not the trap I assumed"]};

.qt.qetl.coerce.test_a_padded_symbol_still_joins:{[t]
    t1:([] sym:enlist `$"EURUSD "; v:enlist 1);
    t2:([] sym:enlist `EURUSD; w:enlist 2);
    .qunit.assertEquals[count t1 ij `sym xkey t2;1;"the join works, confirming q handled the padding"]};

.qt.qetl.coerce.test_the_trim_is_still_applied:{[t]
    .qunit.assertEquals[.qetl.coerce.to_symbol["EURUSD "];`EURUSD;"defensive rather than corrective, but consistent"]};

.qt.qetl.coerce.test_case_can_be_preserved_when_it_matters:{[t]
    .qunit.assertEquals[.qetl.coerce.to_symbol_cased[" AbC123 "];`AbC123;"an exchange order id is case-sensitive, and still gets trimmed"]};

.qt.qetl.coerce.test_an_empty_symbol_is_the_null_symbol:{[t]
    .qunit.assertEquals[.qetl.coerce.to_symbol[""];` ;"absent is distinguishable from a real value"]};

/ --- require_present and column coercion --------------------------------

/ The coercions null rather than throw, so one bad row does not abort a
/ window. But some columns cannot be null and still mean anything, and for
/ those, publishing the null is worse than failing: it puts a hole in the
/ data that every downstream consumer must remember to check for.
.qt.qetl.coerce.test_a_mandatory_null_is_refused:{[t]
    .qunit.assertError[{.qetl.coerce.require_present[`rate;x]};0n;"a trade with no rate must not be published"]};

.qt.qetl.coerce.test_a_present_value_passes_through:{[t]
    .qunit.assertEquals[.qetl.coerce.require_present[`rate;1.0842];1.0842;"a real value is returned unchanged"]};

.qt.qetl.coerce.test_the_refusal_names_the_column:{[t]
    err:@[{.qetl.coerce.require_present[`rate;x]; ""};0n;{x}];
    .qunit.assertEquals[err like "*rate*";1b;"the message names which column failed, which is all the operator needs"]};

/ A count rather than a throw, so the WORKER decides: a few bad rows in a
/ million might be tolerable and worth logging, while a column that failed
/ entirely means the format changed and the window should not be published.
.qt.qetl.coerce.test_a_column_reports_its_failure_count:{[t]
    r:.qetl.coerce.coerce_column[.qetl.coerce.to_float;("1.0842";"";"bad";"1.2631")];
    .qunit.assertEquals[r`failed;2;"the caller is told how many values failed, not just that some did"]};

.qt.qetl.coerce.test_a_wholly_failed_column_is_visible:{[t]
    r:.qetl.coerce.coerce_column[.qetl.coerce.to_timestamp;("2026-09-15";"2026-09-16")];
    .qunit.assertEquals[r`failed;2;"a date-only column fails entirely, which is how a format change announces itself"]};

.qt.qetl.coerce.test_a_clean_column_reports_no_failures:{[t]
    r:.qetl.coerce.coerce_column[.qetl.coerce.to_float;("1.0842";"1,2631")];
    .qunit.assertEquals[(r`failed;count r`values);(0;2);"a clean column costs nothing"]};

/ --- infinities: an overflow is not a value (#3152) ------------------------

/ "F"$"1e400" is 0w and "J"$"9223372036854775807" is 0W: an overflowing field
/ used to pass downstream as a real number. It is a failed coercion, counted.
.qt.qetl.coerce.test_an_overflow_to_infinity_is_null:{[t]
    .qunit.assertEquals[.qetl.coerce.to_float each ("1e400";"-1e400");0n 0n;"an infinite float is a failure, not a price"];
    .qunit.assertEquals[.qetl.coerce.to_long each ("9223372036854775807";"-9223372036854775807");0N 0N;"an infinite long is a failure, not a count"];
    .qunit.assertEquals[(.qetl.coerce.to_float "1e3";.qetl.coerce.to_long "9223372036854775806");(1000f;9223372036854775806);"a finite value at the edge still reads"]};

/ --- what "P"$ and "D"$ drop without refusing (#3195) ----------------------

/ "P"$ stops at the first character it does not expect and keeps what it read:
/ "09:30:00 EST" was 09:30 UTC, the zone name dropped, and an ISO decimal comma
/ lost its fraction. A zone NAME is refused; the comma reads as the point it means.
.qt.qetl.coerce.test_a_zone_name_is_refused_and_a_decimal_comma_read:{[t]
    .qunit.assertEquals[.qetl.coerce.to_timestamp each ("2026-09-15T09:30:00 EST";"2026-09-15T09:30:00EST";"2026-09-15 09:30:00 UTC");3#0Np;
        "a zone name is not an offset, and never silently UTC"];
    .qunit.assertEquals[.qetl.coerce.to_timestamp "2026-09-15T09:30:00,5";2026.09.15D09:30:00.5;"an ISO comma fraction keeps its half second"];
    .qunit.assertEquals[.qetl.coerce.to_timestamp "2026-09-15T09:30:00.5,5";0Np;"two decimal signs are not a clock"];
    .qunit.assertEquals[.qetl.coerce.to_timestamp "2026-09-15 09:30:00 +02:00";2026.09.15D07:30;"a spaced offset still applies"]};

/ "D"$ reads a dashed day- or month-first date month-first: "05-02-2026" was
/ 2 May and "25-02-2026" null, so the day read depended on the day of the month.
.qt.qetl.coerce.test_a_date_as_midnight_must_open_with_its_year:{[t]
    .qunit.assertEquals[.qetl.coerce.to_date_as_midnight each ("05-02-2026";"25-02-2026";"05.02.2026";"20260915");4#0Np;
        "not year-first, so refused"];
    .qunit.assertEquals[.qetl.coerce.to_date_as_midnight each ("2026-09-15";"2026.09.15");2#2026.09.15D00:00;"a year-first date still reads"]};

/ #3259: "N"$ read any number as SOME span - "3600.0" as 1D12:00, "90." as 3D18:00, "1.5" as an
/ hour and half a second - and rolled "0D25:00:00" into 1D01:00. A span is read in its own spelling.
.qt.qetl.coerce.test_a_timespan_is_read_only_in_its_own_spelling:{[t]
    .qunit.assertEquals[null .qetl.coerce.to_timespan each ("3600";"3600.0";"90.";"1.5";"0D25:00:00";"12";"1e3";"12:60";"D12";"0D12:00:00.");10#1b;
        "numbers, an hour of 25, a minute of 60 and a bare fraction point are not spans"];
    .qunit.assertEquals[.qetl.coerce.to_timespan each ("0D12:00:00";"1D";"0D12";"12:30";"12:00:00.5";" 1D06:30 ");
        0D12:00 1D00:00 0D12:00 0D12:30 0D12:00:00.5 1D06:30;"days, a clock, both, and a fraction of a second"]};

/ #3262: PeachQ's "P"$ and "D"$ read an abbreviated form as null where KDB-X read it, and KDB-X read
/ a fraction of an hour as a fraction of a second; the text is written out in full before it is read.
.qt.qetl.coerce.test_an_abbreviated_timestamp_reads_the_same_on_every_interpreter:{[t]
    f:.qetl.coerce.to_timestamp;
    .qunit.assertEquals[f each ("2026-09-15T09:30";"2026-09-15 09:30";"2026-09-15T09";"2026-09-15T0930";"2026-9-5T09:30:00";"2026.09.15D09:30");
        2026.09.15D09:30 2026.09.15D09:30 2026.09.15D09:00 2026.09.15D09:30 2026.09.05D09:30 2026.09.15D09:30;"the fields left out are zeros"];
    .qunit.assertEquals[f "2026-09-15T09:30+02:00";2026.09.15D07:30;"with a zone too"];
    .qunit.assertEquals[f "2026-09-15T09:30:00.123456789123";2026.09.15D09:30:00.123456789;"a fraction past nanoseconds is cut"];
    .qunit.assertTrue[all null f each ("2026-09-15T1";"2026-09-15T09.5";"2026-09-15T0930.5";"2026-09-15T09::00";"2026-09-15T09:30:00:00";"2026-09-15T09:30:00.");
        "a one-digit hour, a fraction of an hour or minute, an empty or fourth field, a bare point: not a clock"];
    .qunit.assertEquals[.qetl.coerce.to_date_as_midnight each ("2026-9-5";"2026.9.15");2026.09.05D00:00 2026.09.15D00:00;"a one-digit month or day"]};

/ #3341 (CORED3-1): the day count was multiplied out unchecked, so 106752D wrapped to a negative
/ span and a day count too long for "J"$ read as 0 days, leaving only the clock.
.qt.qetl.coerce.test_a_timespan_past_the_longest_span_is_refused_not_wrapped:{[t]
    .qunit.assertEquals[null .qetl.coerce.to_timespan each ("106752D";"200000D";"106751D23:59:59";"99999999999999999999D01:00");4#1b;
        "past 106751 days, past 0W, or too long to read: no span"];
    .qunit.assertEquals[.qetl.coerce.to_timespan each ("106751D";"106751D23:00");106751D 106751D23:00;"the longest spans still read"]};

/ #3088: a side is the long +1/-1 everywhere, so a source's buy/sell is mapped once, at ingest, and
/ anything else is refused by name - a side defaulted to a buy flips a position without an error.
.qt.qetl.coerce.test_a_side_is_the_librarys_long_and_anything_else_is_refused_by_name:{[t]
    .qunit.assertEquals[.qetl.coerce.to_side[`demo;`buy`SELL`sell];1 -1 -1j;"case is folded"];
    .qunit.assertEquals[.qetl.coerce.to_side[`demo;("buy";"sell")];1 -1j;"a column ODBC hands back as strings"];
    .qunit.assertEquals[.qetl.coerce.to_side[`demo;`symbol$()];`long$();"an empty column is an empty long column"];
    .qunit.assertThrows[.qetl.coerce.to_side[`demo];`buy`hold`;"demo: side must be buy or sell, not hold, ";"a spelling of the source's own, and a null"]};

.qt.qetl.coerce.test_an_instant_an_offset_moves_past_q_s_range_is_null_not_wrapped:{[t]
    / PeachQ's "P"$ reads the whole range, so the offset wrapped the instant to the other end; KDB-X's reads these as null
    .qunit.assertEquals[.qetl.coerce.to_timestamp each ("2292-04-10T20:00:00-05:00";"1707-09-22T03:00:00+05:00";"2292-04-10T23:47:16.854775807Z");3#0Np;"outside q's timestamps, never the other end"];
    .qunit.assertEquals[.qetl.coerce.to_timestamp "2026-09-15T09:30:00-05:00";2026.09.15D14:30;"an ordinary offset still applies"]};
