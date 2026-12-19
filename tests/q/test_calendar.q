// test_calendar.q - tests for src/foundation/calendar.q (.qf.px): weekdays,
// business-day rolls, spot dates and tenor value dates. Load src/init.q,
// tests/lib/qunit.q and tests/lib/support.q before this file.


/ No holidays in either currency: weekends alone decide.
.qt.qf.px.calendar.no_holidays:{[] `EUR`USD!(`date$();`date$())}

/ A calendar with Monday 2026.09.21 a holiday in `ccy` only.
.qt.qf.px.calendar.monday_off:{[ccy] @[.qt.qf.px.calendar.no_holidays[];ccy;:;enlist 2026.09.21]}

/ T+2 sat/sun conventions for EURUSD with a given roll.
.qt.qf.px.calendar.conventions:{[lag] (enlist `EURUSD)!enlist `spot_lag`roll`eom`weekend!(lag;`modified_following;1b;`sat`sun)}

.qt.qf.px.calendar.test_t0_from_a_weekend_settles_on_the_next_business_day:{[t]
    / #775: Saturday 2026.09.19 is not a spot date.
    r:.qf.px.spot_date[2026.09.19;`EURUSD;.qt.qf.px.calendar.no_holidays[];.qt.qf.px.calendar.conventions[0]];
    .qunit.assertEquals[r`date;2026.09.21;"Saturday's T+0 settles Monday"];
    .qunit.assertEquals[r`skipped;enlist 2026.09.20;"Sunday is passed over on the way"]};

.qt.qf.px.calendar.test_t0_from_a_holiday_settles_past_it:{[t]
    / Monday 2026.09.21 off in USD: T+0 on it, and T+0 from the Saturday before.
    .qunit.assertEquals[.qf.px.spot_date[2026.09.21;`EURUSD;.qt.qf.px.calendar.monday_off[`USD];.qt.qf.px.calendar.conventions[0]]`date;2026.09.22;
        "a USD holiday is not a EURUSD spot date"];
    .qunit.assertEquals[.qf.px.spot_date[2026.09.19;`EURUSD;.qt.qf.px.calendar.monday_off[`EUR];.qt.qf.px.calendar.conventions[0]]`date;2026.09.22;
        "nor a EUR one, after a weekend"]};

.qt.qf.px.calendar.test_t0_on_a_business_day_is_the_trade_date:{[t]
    .qunit.assertEquals[.qf.px.spot_date[2026.09.18;`EURUSD;.qt.qf.px.calendar.no_holidays[];.qt.qf.px.calendar.conventions[0]]`date;2026.09.18;
        "a Friday's T+0 is the Friday"]};

.qt.qf.px.calendar.test_weekday_maps_date_mod_7:{[t]
    .qunit.assertEquals[.qf.px.weekday 2026.09.18 2026.09.19 2026.09.20 2026.09.21;`fri`sat`sun`mon;"Fri, Sat, Sun, Mon"]};

.qt.qf.px.calendar.test_weekday_of_a_timestamp_is_its_dates:{[t]
    / `long$ of a timestamp is nanoseconds: a Friday noon read `tue (#2559).
    .qunit.assertEquals[.qf.px.weekday 2026.09.18D12:00 2026.09.19D00:00;`fri`sat;"a timestamp's weekday is its date's"]};

.qt.qf.px.calendar.test_friday_trade_settles_tuesday:{[t]
    r:.qf.px.spot_date[2026.09.18;`EURUSD;.qt.qf.px.calendar.no_holidays[];.qt.qf.px.calendar.conventions[2]];
    .qunit.assertEquals[r`date;2026.09.22;"Fri T+2 skips the weekend"];
    .qunit.assertEquals[r`skipped;2026.09.19 2026.09.20;"the weekend is named"]};

.qt.qf.px.calendar.test_a_monday_holiday_in_the_non_usd_currency_moves_spot_to_wednesday:{[t]
    eur:.qf.px.spot_date[2026.09.18;`EURUSD;.qt.qf.px.calendar.monday_off[`EUR];.qt.qf.px.calendar.conventions[2]];
    .qunit.assertEquals[eur`date;2026.09.23;"a EUR holiday on T+1 is not counted"];
    .qunit.assertEquals[eur`skipped;2026.09.19 2026.09.20 2026.09.21;"the holiday is named"]};

/ #997: a USD holiday on T+1 does not push a non-USD pair's spot out.
.qt.qf.px.calendar.test_a_usd_holiday_on_t_plus_1_does_not_move_spot:{[t]
    usd:.qf.px.spot_date[2026.09.18;`EURUSD;.qt.qf.px.calendar.monday_off[`USD];.qt.qf.px.calendar.conventions[2]];
    .qunit.assertEquals[usd`date;2026.09.22;"Fri T+2 counts Mon (EUR open) and Tue"];
    / the issue's example, on the module's own mock data (Labor Day 2026.09.07)
    .qunit.assertEquals[.qf.px.spot_date[2026.09.04;`EURUSD;.qf.px.mock_calendars;.qf.px.mock_conventions]`date;2026.09.08;
        "EURUSD before Labor Day spots Tuesday"];
    .qunit.assertEquals[.qf.px.spot_date[2026.09.04;`GBPUSD;.qf.px.mock_calendars;.qf.px.mock_conventions]`date;2026.09.08;
        "GBPUSD likewise"]};

/ A USD holiday on the value date itself still rolls it.
.qt.qf.px.calendar.test_a_usd_holiday_on_the_value_date_still_rolls:{[t]
    / Thu 2026.09.17 T+2 lands on Mon 21 (Fri 18 is T+1), USD off Monday
    .qunit.assertEquals[.qf.px.spot_date[2026.09.17;`EURUSD;.qt.qf.px.calendar.monday_off[`USD];.qt.qf.px.calendar.conventions[2]]`date;2026.09.22;
        "counted Monday is a USD holiday: roll to Tuesday"];
    .qunit.assertEquals[.qf.px.spot_date[2026.09.03;`EURUSD;.qf.px.mock_calendars;.qf.px.mock_conventions]`date;2026.09.08;
        "Thu before Labor Day: T+2 is Mon 7 (USD off), rolls to Tue 8"]};

.qt.qf.px.calendar.test_usdcad_t_plus_1_with_a_usd_holiday_on_the_value_date_rolls:{[t]
    / mock: USD and CAD both off 2026.09.07
    .qunit.assertEquals[.qf.px.spot_date[2026.09.04;`USDCAD;.qf.px.mock_calendars;.qf.px.mock_conventions]`date;2026.09.08;
        "T+1 on the joint holiday rolls to Tuesday"];
    / USD-only holiday on the T+1 date: CAD counts it, USD rolls it
    cal:`USD`CAD!(enlist 2026.09.21;`date$());
    conv:(enlist `USDCAD)!enlist `spot_lag`roll`eom`weekend!(1;`modified_following;1b;`sat`sun);
    .qunit.assertEquals[.qf.px.spot_date[2026.09.18;`USDCAD;cal;conv]`date;2026.09.22;
        "T+1 is a USD holiday: spot rolls to Tuesday"]};

.qt.qf.px.calendar.test_a_cross_needs_usd_on_the_spot_date_not_in_between:{[t]
    / EURGBP Fri 2026.09.04: T+2 over EUR/GBP is Tue 8 (Mon 7 open for both)
    .qunit.assertEquals[.qf.px.spot_date[2026.09.04;`EURGBP;.qf.px.mock_calendars;.qf.px.mock_conventions]`date;2026.09.08;
        "USD holiday on T+1 is not counted for a cross"];
    / Thu 2026.09.03: counted T+2 is Mon 7, a USD holiday, so spot rolls to Tue 8
    .qunit.assertEquals[.qf.px.spot_date[2026.09.03;`EURGBP;.qf.px.mock_calendars;.qf.px.mock_conventions]`date;2026.09.08;
        "a USD holiday on a cross's spot date is avoided"];
    cal:`EUR`GBP!(`date$();`date$());
    conv:(enlist `EURGBP)!enlist `spot_lag`roll`eom`weekend!(2;`modified_following;1b;`sat`sun);
    .qunit.assertThrows[.qf.px.spot_date[2026.09.03;`EURGBP;;conv];cal;
        "calendar: no holiday calendar for USD*";"a cross refuses a missing USD calendar"]};

.qt.qf.px.calendar.test_spot_lag_is_the_pairs:{[t]
    .qunit.assertEquals[.qf.px.spot_date[2026.09.18;`EURUSD;.qt.qf.px.calendar.no_holidays[];.qt.qf.px.calendar.conventions[1]]`date;2026.09.21;"T+1 from Friday is Monday"];
    .qunit.assertEquals[.qf.px.spot_date[2026.09.16;`EURUSD;.qt.qf.px.calendar.no_holidays[];.qt.qf.px.calendar.conventions[2]]`date;2026.09.18;"T+2 from Wednesday is Friday"]};

.qt.qf.px.calendar.test_holiday_order_and_duplicates_do_not_matter:{[t]
    tidy:`EUR`USD!(2026.09.21 2026.09.22;`date$());
    messy:`EUR`USD!(2026.09.22 2026.09.21 2026.09.22 2026.09.21;`date$());
    .qunit.assertEquals[.qf.px.spot_date[2026.09.18;`EURUSD;messy;.qt.qf.px.calendar.conventions[2]];
        .qf.px.spot_date[2026.09.18;`EURUSD;tidy;.qt.qf.px.calendar.conventions[2]];"same spot, same skipped days"]};

.qt.qf.px.calendar.test_modified_following_rolls_back_across_month_end:{[t]
    .qunit.assertEquals[.qf.px.adjust[2026.05.31;`modified_following;`EUR`USD;.qt.qf.px.calendar.no_holidays[];`sat`sun];2026.05.29;
        "Sunday 31 May rolls back to Friday 29"]};

.qt.qf.px.calendar.test_each_roll_rule:{[t]
    f:.qf.px.adjust[2026.05.30;;`EUR`USD;.qt.qf.px.calendar.no_holidays[];`sat`sun];
    .qunit.assertEquals[f each `none`following`preceding`modified_following;2026.05.30 2026.06.01 2026.05.29 2026.05.29;
        "Saturday 30 May under each rule"]};

.qt.qf.px.calendar.test_a_business_day_is_left_alone:{[t]
    f:.qf.px.adjust[2026.09.22;;`EUR`USD;.qt.qf.px.calendar.no_holidays[];`sat`sun];
    .qunit.assertEquals[f each `following`preceding`modified_following;3#2026.09.22;"no roll needed"]};

.qt.qf.px.calendar.test_an_unknown_roll_is_refused:{[t]
    .qunit.assertThrows[.qf.px.adjust[2026.05.30;;`EUR`USD;.qt.qf.px.calendar.no_holidays[];`sat`sun];`nearest;
        "adjust: roll must be one of*nearest";"named, with the rules it accepts"]};

/ #2447: EUR holidays on every date for ~10 years either side of 2026.09.17.
/ Finite on purpose, so code without a bounded search still terminates (it
/ returns a date past the blanket) and these tests fail rather than hang.
.qt.qf.px.calendar.blanket:{[] `EUR`USD!(2026.09.17+(til 7401)-3700;`date$())}

.qt.qf.px.calendar.test_holidays_on_every_date_are_refused_not_searched_forever:{[t]
    cal:.qt.qf.px.calendar.blanket[];
    f:.qf.px.adjust[2026.09.17;;`EUR`USD;cal;`sat`sun];
    .qunit.assertThrows[f;`following;"adjust: no business day in EUR, USD within 3660 days of 2026.09.17*";"following names the currencies"];
    .qunit.assertThrows[f;`preceding;"adjust: no business day in EUR, USD within 3660 days of 2026.09.17*";"preceding too"];
    .qunit.assertThrows[f;`modified_following;"adjust: no business day*";"and modified_following"];
    .qunit.assertThrows[.qf.px.add_business_days[2026.09.17;;`EUR`USD;cal;`sat`sun];1;
        "add_business_days: no business day in EUR, USD within 3660 days of 2026.09.18*";"a count names where it got stuck"]};

.qt.qf.px.calendar.test_a_seven_day_weekend_is_refused_not_searched_forever:{[t]
    / guard: an unbounded search would loop forever on this case, so only
    / run it once the finite blanket above proves the search is bounded
    bounded:10h=type @[.qf.px.add_business_days[2026.09.17;1;`EUR`USD;.qt.qf.px.calendar.blanket[];];`sat`sun;{[e] e}];
    .qunit.assertTrue[bounded;"the business-day search is bounded"];
    if[not bounded; :()];
    .qunit.assertThrows[.qf.px.adjust[2026.09.17;`following;`EUR`USD;.qt.qf.px.calendar.no_holidays[];];.qf.px.weekdays;
        "adjust: no business day in EUR, USD*";"adjust refuses"];
    .qunit.assertThrows[.qf.px.add_business_days[2026.09.17;2;`EUR`USD;.qt.qf.px.calendar.no_holidays[];];.qf.px.weekdays;
        "add_business_days: no business day in EUR, USD*";"add_business_days refuses"];
    .qunit.assertThrows[.qf.px.month_end_business_day[2026.09.17;`EUR`USD;.qt.qf.px.calendar.no_holidays[];];.qf.px.weekdays;
        "adjust: no business day in EUR, USD*";"month end, through adjust, refuses"]};

.qt.qf.px.calendar.test_add_months_clamps_to_month_end_and_leap_day:{[t]
    .qunit.assertEquals[.qf.px.add_months[2028.01.31;1];2028.02.29;"Jan 31 + 1M in a leap year"];
    .qunit.assertEquals[.qf.px.add_months[2027.01.31;1];2027.02.28;"Jan 31 + 1M otherwise"];
    .qunit.assertEquals[.qf.px.add_months[2028.02.29;12];2029.02.28;"a leap day + 1Y"];
    .qunit.assertEquals[.qf.px.add_months[2026.03.15;-2];2026.01.15;"negative months subtract"]};

.qt.qf.px.calendar.test_forward_date_month_tenor:{[t]
    r:.qf.px.forward_date[2026.09.22;`1M;`EURUSD;.qt.qf.px.calendar.no_holidays[];.qt.qf.px.calendar.conventions[2]];
    .qunit.assertEquals[r`date;2026.10.22;"1M from 22 Sep"];
    .qunit.assertEquals[r`eom_applied;0b;"22 Sep is not month end"]};

.qt.qf.px.calendar.test_forward_date_day_and_week_tenors_add_calendar_days:{[t]
    f:{[tenor] .qf.px.forward_date[2026.09.22;tenor;`EURUSD;.qt.qf.px.calendar.no_holidays[];.qt.qf.px.calendar.conventions[2]]`date};
    .qunit.assertEquals[f each `1D`1W`2W;2026.09.23 2026.09.29 2026.10.06;"days and weeks"]};

.qt.qf.px.calendar.test_forward_date_end_of_month_rule:{[t]
    r:.qf.px.forward_date[2026.04.30;`1M;`EURUSD;.qt.qf.px.calendar.no_holidays[];.qt.qf.px.calendar.conventions[2]];
    .qunit.assertEquals[r`date;2026.05.29;"month-end spot maps to the target month's last business day"];
    .qunit.assertEquals[r`eom_applied;1b;"and says so"]};

/ #1023: a cross's tenor clears USD as its spot does. EURGBP 1M from Wed
/ 2026.06.03 lands on Fri 2026.07.03, a USD holiday in the mock calendars.
.qt.qf.px.calendar.test_forward_date_on_a_cross_avoids_a_usd_holiday:{[t]
    r:.qf.px.forward_date[2026.06.03;`1M;`EURGBP;.qf.px.mock_calendars;.qf.px.mock_conventions];
    .qunit.assertEquals[r`unadjusted;2026.07.03;"the tenor lands on the USD holiday"];
    .qunit.assertEquals[r`date;2026.07.06;"and rolls past it, as EURUSD's does"];
    .qunit.assertEquals[r`calendars;`EUR`GBP`USD;"on the pair's currencies and USD"]};

/ #1024: the vehicle currency is a convention, not code. ` (null) for none:
/ the pair's own two currencies count and settle, as before #997.
.qt.qf.px.calendar.test_settle_via_is_the_pairs_convention:{[t]
    none:(enlist `EURGBP)!enlist `spot_lag`roll`eom`weekend`settle_via!(2;`modified_following;1b;`sat`sun;`);
    cal:`EUR`GBP!(`date$();`date$());
    .qunit.assertEquals[.qf.px.forward_date[2026.06.03;`1M;`EURGBP;cal;none]`date;2026.07.03;
        "with no vehicle a USD holiday is not consulted, and USD's calendar is not needed"];
    .qunit.assertEquals[.qf.px.spot_date[2026.09.03;`EURGBP;cal;none]`date;2026.09.07;
        "nor on the spot date"];
    eur:(enlist `GBPUSD)!enlist `spot_lag`roll`eom`weekend`settle_via!(2;`modified_following;1b;`sat`sun;`EUR);
    cal:`EUR`GBP`USD!(enlist 2026.09.22;`date$();`date$());
    .qunit.assertEquals[.qf.px.spot_date[2026.09.18;`GBPUSD;cal;eur]`date;2026.09.23;
        "a vehicle other than USD is cleared on the spot date instead"]};

.qt.qf.px.calendar.test_a_settle_via_that_is_not_a_symbol_is_refused:{[t]
    bad:(enlist `EURGBP)!enlist `spot_lag`roll`eom`weekend`settle_via!(2;`modified_following;1b;`sat`sun;"USD");
    .qunit.assertThrows[.qf.px.spot_date[2026.09.03;`EURGBP;.qf.px.mock_calendars;];bad;
        "calendar: EURGBP's settle_via must be a currency symbol*";"names the pair and the key"]};

.qt.qf.px.calendar.test_forward_date_rolls_an_explicit_value_date:{[t]
    .qunit.assertEquals[.qf.px.forward_date[2026.09.22;2026.10.04;`EURUSD;.qt.qf.px.calendar.no_holidays[];.qt.qf.px.calendar.conventions[2]]`date;2026.10.05;
        "a Sunday value date rolls to Monday"]};

.qt.qf.px.calendar.test_a_bad_tenor_is_refused:{[t]
    .qunit.assertThrows[.qf.px.forward_date[2026.09.22;;`EURUSD;.qt.qf.px.calendar.no_holidays[];.qt.qf.px.calendar.conventions[2]];`3Q;
        "forward_date: tenor must be*3Q";"names the tenor"]};

.qt.qf.px.calendar.test_a_missing_pair_is_refused:{[t]
    .qunit.assertThrows[.qf.px.spot_date[2026.09.18;;.qt.qf.px.calendar.no_holidays[];.qt.qf.px.calendar.conventions[2]];`AUDUSD;"*AUDUSD*";"names the pair"]};

.qt.qf.px.calendar.test_a_missing_calendar_is_refused:{[t]
    .qunit.assertThrows[.qf.px.spot_date[2026.09.18;`EURUSD;;.qt.qf.px.calendar.conventions[2]];(enlist `EUR)!enlist `date$();
        "calendar: no holiday calendar for USD*";"never assumes a currency has no holidays"]};

.qt.qf.px.calendar.test_mock_data_spot_skips_the_mock_jpy_holiday:{[t]
    .qunit.assertEquals[.qf.px.spot_date[2026.09.18;`USDJPY;.qf.px.mock_calendars;.qf.px.mock_conventions]`date;2026.09.23;
        "mock JPY has 21 Sep off"];
    .qunit.assertEquals[.qf.px.spot_date[2026.09.18;`EURUSD;.qf.px.mock_calendars;.qf.px.mock_conventions]`date;2026.09.22;
        "mock EUR and USD do not"]};

/ T+0 from a weekend or a holiday rolled forward (#775): with a lag of 0 no
/ day is counted, and the trade date used to come back as its own spot.
.qt.qf.px.calendar.test_t_plus_0_from_a_weekend_or_holiday_rolls_forward:{[t]
    sat:.qf.px.spot_date[2026.09.19;`EURUSD;.qt.qf.px.calendar.no_holidays[];.qt.qf.px.calendar.conventions[0]];
    hol:.qf.px.spot_date[2026.09.21;`EURUSD;.qt.qf.px.calendar.monday_off[`USD];.qt.qf.px.calendar.conventions[0]];
    biz:.qf.px.spot_date[2026.09.22;`EURUSD;.qt.qf.px.calendar.no_holidays[];.qt.qf.px.calendar.conventions[0]];
    .qunit.assertEquals[(sat`date;hol`date;biz`date);2026.09.21 2026.09.22 2026.09.22;
        "Saturday to Monday, a USD holiday Monday to Tuesday, a business day stays put"]};

/ #2390: a one-day weekend atom indexed an atom ('type), and a weekend of all
/ seven days was accepted, leaving adjust and add_business_days to loop forever.
.qt.qf.px.calendar.test_weekend_atom_and_all_days:{[t]
    c:.qf.px.mock_conventions;
    c[`EURUSD;`weekend]:`fri;
    .qunit.assertEquals[.qf.px.spot_date[2026.09.17;`EURUSD;.qf.px.mock_calendars;c]`date;2026.09.20;"a one-day weekend atom is accepted"];
    c[`EURUSD;`weekend]:.qf.px.weekdays;
    .qunit.assertThrows[.qf.px.spot_date[2026.09.17;`EURUSD;.qf.px.mock_calendars;];c;
        "calendar: EURUSD's weekend leaves no business day";"a seven-day weekend is refused, not looped on"]};

/ A misspelt roll settled spot (always rolling following) and a month-end
/ forward, which even reported the bad roll back (#2556).
.qt.qf.px.calendar.test_an_unknown_roll_or_a_non_boolean_eom_is_refused:{[t]
    bad_roll:(enlist `EURUSD)!enlist `spot_lag`roll`eom`weekend!(2;`modfollowing;1b;`sat`sun);
    .qunit.assertThrows[.qf.px.spot_date[2026.09.18;`EURUSD;.qt.qf.px.calendar.no_holidays[];];bad_roll;
        "calendar: EURUSD's roll must be one of none, following, preceding, modified_following, got `modfollowing";"spot_date refuses the roll"];
    .qunit.assertThrows[.qf.px.forward_date[2026.04.30;`1M;`EURUSD;.qt.qf.px.calendar.no_holidays[];];bad_roll;
        "calendar: EURUSD's roll must be one of*";"so does a month-end forward"];
    bad_eom:(enlist `EURUSD)!enlist `spot_lag`roll`eom`weekend!(2;`following;`yes;`sat`sun);
    .qunit.assertThrows[.qf.px.forward_date[2026.04.30;`1M;`EURUSD;.qt.qf.px.calendar.no_holidays[];];bad_eom;
        "calendar: EURUSD's eom must be a boolean, got `yes";"an eom that is not a boolean is named, not a bare 'type"]};

/ EURUSD counts its lag on EUR, so Labor Day (USD, Mon 2026.09.07) was T+1
/ for a Friday trade - counted, not skipped - yet `skipped` named it (#2554).
.qt.qf.px.calendar.test_skipped_names_only_days_the_count_or_the_roll_passed_over:{[t]
    r:.qf.px.spot_date[2026.09.04;`EURUSD;.qf.px.mock_calendars;.qf.px.mock_conventions];
    .qunit.assertEquals[r`date;2026.09.08;"T+1 is Labor Day, counted on EUR; T+2 is Tuesday"];
    .qunit.assertEquals[r`skipped;2026.09.05 2026.09.06;"only the weekend: Labor Day was T+1"];
    / Thu 2026.09.03: the counted T+2 is Labor Day, and spot rolls past it
    r:.qf.px.spot_date[2026.09.03;`EURUSD;.qf.px.mock_calendars;.qf.px.mock_conventions];
    .qunit.assertEquals[r`date;2026.09.08;"Labor Day is no spot date"];
    .qunit.assertEquals[r`skipped;2026.09.05 2026.09.06 2026.09.07;"the weekend, then the spot date rolled past"]};

/ #3201: a null date read as a business day (no weekend, no holiday), and a timestamp was 'type in is_business_day,
/ adjust and spot_date though weekday took one.
.qt.qf.px.calendar.test_a_null_date_is_not_a_business_day_and_is_refused_where_a_date_is_sought:{[t]
    .qunit.assertFalse[.qf.px.is_business_day[0Nd;`EUR`USD;.qf.px.mock_calendars;`sat`sun];"a null is no day"];
    .qunit.assertThrows[.qf.px.spot_date[;`EURUSD;.qf.px.mock_calendars;.qf.px.mock_conventions];0Nd;
        "spot_date: the date is null - a null has no business day";"spot_date"];
    .qunit.assertThrows[.qf.px.adjust[;`following;`EUR`USD;.qf.px.mock_calendars;`sat`sun];0Nd;
        "adjust: the date is null - a null has no business day";"adjust"]};

.qt.qf.px.calendar.test_a_timestamp_counts_as_its_date:{[t]
    .qunit.assertFalse[.qf.px.is_business_day[2026.12.25D10:00;`EUR`USD;.qf.px.mock_calendars;`sat`sun];"Christmas, at 10am"];
    .qunit.assertEquals[.qf.px.adjust[2026.12.25D10:00;`following;`EUR`USD;.qf.px.mock_calendars;`sat`sun];2026.12.28;"rolled as its date"];
    .qunit.assertEquals[.qf.px.forward_date[2026.09.22D10:00;`1M;`EURUSD;.qf.px.mock_calendars;.qf.px.mock_conventions]`date;2026.10.22;"a forward from a timestamp spot"]};

/ #3342 QUANT3-1: FX trade dates roll at 17:00 New York. A trade at Fri 22:30 UTC, or at the Sunday-evening open, is Monday's, and casting the
/ instant to its UTC date gave a spot a business day early. spot_date takes a trade date and refuses an instant by name.
.qt.qf.px.calendar.test_spot_date_refuses_a_timestamp_for_its_trade_date:{[t]
    msg:"spot_date: takes a trade date, not a timestamp - FX trade dates roll at 17:00 New York*";
    sd:.qf.px.spot_date[;`EURUSD;.qf.px.mock_calendars;.qf.px.mock_conventions];
    .qunit.assertThrows[sd;2026.09.18D22:30;msg;"Friday after the roll: Monday's trade, not Friday's"];
    .qunit.assertThrows[sd;2026.09.20D22:00;msg;"the Sunday-evening open: Monday's trade, not Sunday's"];
    .qunit.assertThrows[sd;2026.09.18T22:30;msg;"a datetime too"];
    .qunit.assertEquals[(sd 2026.09.21)`date;2026.09.23;"Monday's trade date settles on Wednesday"]};

/ #3266: a timestamp spot added D and W tenors in nanoseconds, so 1W settled
/ on the spot date itself. The spot counts as its date, as everywhere else here.
.qt.qf.px.calendar.test_forward_date_from_a_timestamp_spot_counts_days:{[t]
    f:{[tenor] .qf.px.forward_date[2026.09.22D10:00:00;tenor;`EURUSD;.qt.qf.px.calendar.no_holidays[];.qt.qf.px.calendar.conventions[2]]`date};
    .qunit.assertEquals[f each `1D`1W`1M;2026.09.23 2026.09.29 2026.10.22;"days, weeks and months from the spot's date"];
    .qunit.assertThrows[.qf.px.forward_date[;`1W;`EURUSD;.qt.qf.px.calendar.no_holidays[];.qt.qf.px.calendar.conventions[2]];0Nd;
        "forward_date: the date is null*";"a null spot is refused by name"]};

/ #3266: one currency as an atom was a bare 'type from the calendar lookup.
.qt.qf.px.calendar.test_a_single_currency_need_not_be_enlisted:{[t]
    cal:`EUR`USD!(enlist 2026.12.25;`date$());
    .qunit.assertFalse[.qf.px.is_business_day[2026.12.25;`EUR;cal;`sat`sun];"a EUR holiday, asked of EUR alone"];
    .qunit.assertEquals[.qf.px.adjust[2026.12.25;`following;`EUR;cal;`sat`sun];2026.12.28;"rolled past it"];
    .qunit.assertThrows[.qf.px.is_business_day[2026.12.25;;cal;`sat`sun];`XXX;"calendar: no holiday calendar for XXX*";"a missing one is still named"]};

/ #3266: a fractional n was rounded and a null n read as negative.
.qt.qf.px.calendar.test_add_business_days_takes_whole_days_only:{[t]
    f:.qf.px.add_business_days[2026.09.18;;`EUR`USD;.qt.qf.px.calendar.no_holidays[];`sat`sun];
    .qunit.assertThrows[f;1.5;"add_business_days: n must be a whole number of days, got 1.5";"a fraction"];
    .qunit.assertThrows[f;0N;"add_business_days: n must be a whole number of days, got 0N";"a null"];
    .qunit.assertThrows[f;`2;"add_business_days: n must be a whole number of days*";"not a number"];
    .qunit.assertEquals[f each (2;2f;2i);3#2026.09.22;"a whole number of any numeric type counts"]};

/ An explicit value date given as a timestamp is rolled as that date, not
/ refused as a malformed tenor (#3388 QUANT3-3).
.qt.qf.px.calendar.test_forward_date_takes_a_timestamp_explicit_value_date:{[t]
    r:.qf.px.forward_date[2026.09.22;2026.10.23D00:00;`EURUSD;.qf.px.mock_calendars;.qf.px.mock_conventions];
    e:.qf.px.forward_date[2026.09.22;2026.10.23;`EURUSD;.qf.px.mock_calendars;.qf.px.mock_conventions];
    .qunit.assertEquals[r`date; e`date; "the timestamp is its date"]};

/ #3538 QL-5: a float month count gave a nonsense date (2000.10.16); QL-6: n:0W never returned.
.qt.qf.px.calendar.test_add_months_takes_whole_months_only:{[t]
    .qunit.assertEquals[.qf.px.add_months[2024.01.31;1];2024.02.29;"2024 is a leap year: Jan 31 + 1 month is Feb 29"];
    .qunit.assertEquals[.qf.px.add_months[2024.01.31;1.0];2024.02.29;"a whole float is the same month count"];
    .qunit.assertThrows[.qf.px.add_months[2024.01.31;];1.5;"add_months: n must be a whole number of months*";"half a month"];
    .qunit.assertThrows[.qf.px.add_months[2024.01.31;];0n;"add_months: n must be a whole number of months*";"a null count"]};

.qt.qf.px.calendar.test_add_business_days_refuses_an_unreachable_count:{[t]
    .qunit.assertThrows[.qf.px.add_business_days[2026.09.17;;`EUR`USD;.qt.qf.px.calendar.no_holidays[];`sat`sun];0W;"add_business_days: n must not exceed 36500*";"infinity would loop forever"]};

/ An infinite date read 0Nd on KDB-X and 0000.00.00 on PeachQ: refused by name on both.
.qt.qf.px.calendar.test_an_infinite_date_is_refused:{[t]
    .qunit.assertThrows[{[a] .qf.px.add_months[a 0;a 1]};(0Wd;1);"add_months: an infinite date*";"add_months"];
    .qunit.assertThrows[{[a] .qf.px.month_end_business_day[a 0;a 1;a 2;a 3]};(0Wd;`EUR`USD;.qt.qf.px.calendar.no_holidays[];`sat`sun);"month_end_business_day: an infinite date*";"month_end_business_day"]}
