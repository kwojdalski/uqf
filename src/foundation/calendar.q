/ calendar.q - FX settlement calendars: which dates a currency pair can
/ settle on, the spot date a trade date settles to, and the value date a
/ tenor lands on (.qf.px).
/ .
/ SEPARATE FROM daycount.q ON PURPOSE. daycount.q turns two dates into a year
/ fraction; it cannot say whether a date is tradable. This module decides the
/ dates; daycount.q then prices the gap between them.
/ .
/ NO HOLIDAY DATABASE IS EMBEDDED. Holidays change every year and differ by
/ provider, so every function takes the caller's `calendars` - a dictionary of
/ currency -> holiday dates - and `conventions` - a dictionary of pair ->
/ its spot lag, roll rule, end-of-month policy and weekend. A pair or a
/ currency missing from them is REFUSED rather than assumed T+2 with no
/ holidays: a settlement date computed from a guess is wrong silently.
/ .
/ A JOINT BUSINESS DAY is one that is not a weekend day and is a holiday in
/ neither currency of the pair. Holiday order and duplicates never matter:
/ membership is tested with `in`.
/ .
/ Weekend days are symbols - `sat`sun`mon`tue`wed`thu`fri - mapped from q's
/ `date mod 7`, which is 0 on a Saturday (2000.01.01 was one).
/ .
/ mock_calendars and mock_conventions at the bottom are ILLUSTRATIVE sample
/ data, for examples and for trying the functions out. They are not an
/ authoritative holiday list and must not settle a real trade.
/ .
/ NOTE ON q ARITHMETIC: no operator precedence (right to left), so mixed
/ arithmetic below goes through named intermediates.

\d .

/ The weekday symbols, indexed by `date mod 7` (0 is Saturday).
.qf.px.weekdays:`sat`sun`mon`tue`wed`thu`fri

/ The roll conventions `adjust` accepts.
.qf.px.rolls:`none`following`preceding`modified_following

/ What a pair's conventions must carry.
.qf.px.convention_keys:`spot_lag`roll`eom`weekend

/ What a pair's conventions may carry, and the default when they do not.
/ settle_via is the vehicle currency settlement clears through (#1024): a
/ value date must be a business day in it too, while the spot lag counts on
/ the pair's other currencies only. USD for FX, so a cross (EURGBP) avoids a
/ USD holiday and EURUSD's T+1 is not pushed out by one. ` (null) for none:
/ count and settle on the pair's own two currencies.
.qf.px.convention_defaults:enlist[`settle_via]!enlist `USD

/ The weekday of a date, as a symbol.
/ @param d a date, or a list of dates - a timestamp or datetime counts as its
/   date: cast first, since `long$ of a timestamp is nanoseconds (#2559)
/ @return `sat`sun`mon`tue`wed`thu`fri - one per date for a list
/ @eg .qf.px.weekday 2026.09.18  -> `fri
.qf.px.weekday:{[d] .qf.px.weekdays (`long$`date$d) mod 7}

/ Private: the holidays of `ccys`, refusing a currency the calendars lack.
/ @param ccys the currencies, a symbol list or one symbol - `ccys where` of an
/   atom was a bare 'type (#3266)
/ @param calendars dict currency -> holiday dates
/ @return every holiday date of every currency, as one list
/ @private
.qf.px.holidays_of:{[ccys;calendars]
    ccys:(),ccys;
    if[not 99h=type calendars; '"calendar: calendars must be a dictionary of currency -> holiday dates"];
    if[count missing:ccys where not ccys in key calendars;
        '"calendar: no holiday calendar for ",(", " sv string missing)," - supply one, even an empty list, rather than assume none"];
    raze {[days] `date$days} each calendars ccys}

/ Is `d` a joint business day for `ccys`: not a weekend day, and a holiday
/ in none of them?
/ A null date is no day at all, so not a business day: the weekday of a null
/ is no weekend day and a null is no holiday, which called it one (#3201).
/ @param d a date, or a list of dates - a timestamp counts as its date, as in
/   weekday: `in` against the holiday dates was 'type for one (#3201)
/ @param ccys the currencies, e.g. `EUR`USD
/ @param calendars dict currency -> holiday dates
/ @param weekend the weekend days, e.g. `sat`sun
/ @return 1b for a business day - one per date for a list, 0b for a null
/ @eg .qf.px.is_business_day[2026.09.21;`EUR`USD;`EUR`USD!(();());`sat`sun]  -> 1b
/ @eg .qf.px.is_business_day[0Nd;`EUR`USD;`EUR`USD!(();());`sat`sun]  -> 0b
.qf.px.is_business_day:{[d;ccys;calendars;weekend]
    d:`date$d;
    off:.qf.px.holidays_of[ccys;calendars];
    (not null d) and (not (.qf.px.weekday[d]) in weekend) and not d in off}

/ Private: a date argument as a date - a timestamp counts as its date - refused
/ by name when null: a null has no business day to find, and the ten-year search
/ reported one as a calendar with none (#3201).
/ @param fn the calling function's name, for the message
/ @param d the date
/ @return d as a date
/ @throws error naming fn when d is null
/ @private
.qf.px.require_date:{[fn;d]
    d:.qf.px.finite_date[fn;d];
    if[null d; '(string fn),": the date is null - a null has no business day"];
    d}

/ Private: the first date at or after `d`, moving by `step` days, that `good`
/ accepts - refused by name rather than searched for forever (#2447). The
/ search stops at ten years: no real calendar goes that long without a
/ business day, so only a weekend of all seven days or holidays covering
/ every date reach the limit.
/ @param fn the calling function's name, for the message
/ @param d the date to start from, itself a candidate
/ @param step 1 to search forward, -1 back
/ @param good a business-day test, date -> boolean
/ @param ccys the currencies, for the message
/ @return the business day found
/ @throws error when none lies within ten years (3660 days)
/ @private
.qf.px.seek_business_day:{[fn;d;step;good;ccys]
    limit:3660;
    at:d;
    tried:0;
    while[(not good at) and tried<limit;
        at+:step;
        tried+:1];
    if[not good at;
        '"" sv (fn;": no business day in ";", " sv string (),ccys;" within ";string limit;
            " days of ";string d;" - the weekend and holidays leave none")];
    at}

/ Roll `d` onto a joint business day.
/ .
/ `none` leaves it; `following` moves forward to the next business day;
/ `preceding` back to the previous one; `modified_following` moves forward
/ unless that crosses into the next month, in which case it moves back.
/ @param d the date to adjust
/ @param roll one of `none`following`preceding`modified_following
/ @param ccys the currencies whose holidays count
/ @param calendars dict currency -> holiday dates
/ @param weekend the weekend days, e.g. `sat`sun
/ @return the adjusted date
/ @throws error naming an unknown roll, a null date, or the currencies when
/   no business day lies within ten years (#2447)
/ @eg .qf.px.adjust[2026.05.31;`modified_following;`EUR`USD;`EUR`USD!(();());`sat`sun]  -> 2026.05.29
.qf.px.adjust:{[d;roll;ccys;calendars;weekend]
    d:.qf.px.require_date[`adjust;d];
    if[not roll in .qf.px.rolls; '"adjust: roll must be one of ",(", " sv string .qf.px.rolls),", got ",string roll];
    if[roll=`none; :d];
    good:.qf.px.is_business_day[;ccys;calendars;weekend];
    step:$[roll=`preceding; -1; 1];
    moved:.qf.px.seek_business_day["adjust";d;step;good;ccys];
    if[(roll=`modified_following) and not (`month$moved)=`month$d;
        moved:.qf.px.seek_business_day["adjust";d;-1;good;ccys]];
    moved}

/ Add `n` joint business days to `d`: each day after `d` that is a business
/ day counts one. `d` itself need not be a business day.
/ @param d the start date
/ @param n business days to add, a non-negative whole number - a fraction
/   was rounded and a null read as negative (#3266)
/ @param ccys the currencies whose holidays count
/ @param calendars dict currency -> holiday dates
/ @param weekend the weekend days
/ @return the date `n` business days after `d`
/ @throws error on a null date, an n that is null, negative or not a whole
/   number, or naming the currencies when no business day lies within ten
/   years (#2447), or an n over 36500
/ @eg .qf.px.add_business_days[2026.09.18;2;`EUR`USD;`EUR`USD!(();());`sat`sun]  -> 2026.09.22
.qf.px.add_business_days:{[d;n;ccys;calendars;weekend]
    d:.qf.px.require_date[`add_business_days;d];
    if[not $[(type n) within -9 -5h; (not null n) and n=floor n; 0b];
        '"add_business_days: n must be a whole number of days, got ",.Q.s1 n];
    if[n<0; '"add_business_days: n must not be negative"];
    / one step per day: 0W passed the checks above and never returned (#3538)
    if[n>36500; '"add_business_days: n must not exceed 36500 business days (about a century), got ",string n];
    good:.qf.px.is_business_day[;ccys;calendars;weekend];
    left:n;
    at:d;
    while[left>0;
        at:.qf.px.seek_business_day["add_business_days";at+1;1;good;ccys];
        left-:1];
    at}

/ Add `n` months to a date, keeping the day of the month where the target
/ month has it and taking that month's last day where it does not.
/ @param d a date
/ @param n months to add (negative subtracts)
/ @return the date `n` months on
/ @throws error when n is not a whole number (a float month count gave a nonsense date, #3538)
/ @eg .qf.px.add_months[2028.01.31;1]  -> 2028.02.29
.qf.px.add_months:{[d;n]
    if[not (abs type n) in 5 6 7 8 9h; '"add_months: n must be a whole number of months, got ",.Q.s1 n];
    if[not all (not null n) and n=floor n; '"add_months: n must be a whole number of months, got ",.Q.s1 n];
    n:"j"$n;
    target:(`month$.qf.px.finite_date[`add_months;d])+n;
    month_start:`date$target;
    month_days:(`date$target+1)-month_start;
    day:(`dd$d)&month_days;
    month_start+(day-1)}

/ The last joint business day of `d`'s month.
/ @param d any date in the month
/ @param ccys the currencies
/ @param calendars dict currency -> holiday dates
/ @param weekend the weekend days
/ @return that month's last business day
/ @eg .qf.px.month_end_business_day[2026.05.10;`EUR`USD;`EUR`USD!(();());`sat`sun]  -> 2026.05.29
.qf.px.month_end_business_day:{[d;ccys;calendars;weekend]
    last_day:(`date$1+`month$.qf.px.finite_date[`month_end_business_day;d])-1;
    .qf.px.adjust[last_day;`preceding;ccys;calendars;weekend]}

/ Private: a pair's two currencies and its conventions, refusing what is
/ missing or malformed - and the two calendar sets every date function uses,
/ derived here once so no function decides them for itself (#1024):
/ count_ccys, what the spot lag counts business days on, and settle_ccys,
/ what a value date must be a business day in. The weekend is taken with
/ (),: a one-day weekend may be an atom, and indexing one was 'type. One of
/ every day is refused: it leaves no business day, and adjust and
/ add_business_days would search for one forever (#2390).
/ @return dict pair, ccys, spot_lag, roll, eom, weekend, settle_via,
/   count_ccys, settle_ccys
/ @private
.qf.px.pair_terms:{[pair;conventions]
    if[not 99h=type conventions; '"calendar: conventions must be a dictionary of pair -> conventions"];
    p:.qf.px.normalize_ccy_pair pair;
    if[not p in key conventions;
        '"calendar: no conventions for ",string[p]," - supply spot_lag, roll, eom and weekend rather than assume T+2"];
    c:conventions p;
    if[not 99h=type c; '"calendar: ",string[p],"'s conventions must be a dictionary"];
    if[count missing:.qf.px.convention_keys where not .qf.px.convention_keys in key c;
        '"calendar: ",string[p],"'s conventions are missing ",", " sv string missing];
    if[not $[-7h=type c`spot_lag; c[`spot_lag] within 0 5; 0b]; '"calendar: ",string[p],"'s spot_lag must be a long from 0 to 5"];
    / A misspelt roll settled spot and month-end forwards anyway - only adjust
    / refused it, and those paths do not reach it with c`roll (#2556).
    if[not $[-11h=type c`roll; c[`roll] in .qf.px.rolls; 0b];
        '"calendar: ",string[p],"'s roll must be one of ",(", " sv string .qf.px.rolls),", got ",.Q.s1 c`roll];
    if[not -1h=type c`eom; '"calendar: ",string[p],"'s eom must be a boolean, got ",.Q.s1 c`eom];
    wk:(),c`weekend;
    if[count bad:wk where not wk in .qf.px.weekdays;
        '"calendar: ",string[p],"'s weekend has unknown day(s) ",", " sv string bad];
    if[all .qf.px.weekdays in wk; '"calendar: ",string[p],"'s weekend leaves no business day"];
    c:.qf.px.convention_defaults,c;
    via:c`settle_via;
    if[not -11h=type via; '"calendar: ",string[p],"'s settle_via must be a currency symbol, or ` for none"];
    legs:.qf.px.ccy_pair_legs p;
    ccys:legs`base`quote;
    / a pair whose legs are both the vehicle cannot exist; one that has it
    / counts on its other leg, a cross on both
    count_ccys:$[null via; ccys; ccys except via];
    settle_ccys:$[null via; ccys; distinct ccys,via];
    `pair`ccys`spot_lag`roll`eom`weekend`settle_via`count_ccys`settle_ccys!(
        p;ccys;c`spot_lag;c`roll;c`eom;wk;via;count_ccys;settle_ccys)}

/ The spot date a trade date settles on, and why.
/ .
/ Spot is `spot_lag` business days after the trade date, counted on the
/ pair's currencies other than its settle_via (USD by default): a USD
/ holiday on an intermediate day (T+1 of a T+2 pair) does not push spot out
/ (#997). Spot itself must be a business day in both currencies and in
/ settle_via, so a cross (EURGBP) also needs the USD calendar (#1024). A T+0 trade dated on a weekend or a holiday settles on the next
/ business day, never before the trade. The result names the lag, the
/ calendars used and every non-business day skipped over on the way.
/ @param trade_date the trade date, a date; a null is refused, and so is a timestamp (#3342 QUANT3-1): FX trade dates roll at
/   17:00 New York, so a trade at 22:30 UTC on a Friday, or at the Sunday-evening open, is Monday's - its UTC calendar date
/   is not its trade date, and taking it as one gave a spot a business day early. Roll the instant to its trade date first.
/ @param pair the currency pair, e.g. `EURUSD
/ @param calendars dict currency -> holiday dates; both currencies, and settle_via's, required
/ @param conventions dict pair -> `spot_lag`roll`eom`weekend!(...), optionally `settle_via
/ @return dict date, trade_date, pair, spot_lag, calendars, skipped - the
/   days passed over between the trade date and spot: non-business days on
/   the counted currencies while counting the lag, then days that are not
/   business days on `calendars` which spot rolled past
/ @throws error naming a missing calendar, pair or convention, a null trade date, or a timestamp given as one
/ @eg (.qf.px.spot_date[2026.09.18;`EURUSD;.qf.px.mock_calendars;.qf.px.mock_conventions])`date  -> 2026.09.22
/ @eg .qf.px.spot_date[2026.09.18D22:30;`EURUSD;.qf.px.mock_calendars;.qf.px.mock_conventions]  -> throws
.qf.px.spot_date:{[trade_date;pair;calendars;conventions]
    if[(abs type trade_date) in 12 15h;
        '"spot_date: takes a trade date, not a timestamp - FX trade dates roll at 17:00 New York, so an instant's calendar date is not its trade date"];
    trade_date:.qf.px.require_date[`spot_date;trade_date];
    c:.qf.px.pair_terms[pair;conventions];
    settle_ccys:c`settle_ccys;
    / count on count_ccys; settle_via matters only on the spot date itself
    counted:.qf.px.add_business_days[trade_date;c`spot_lag;c`count_ccys;calendars;c`weekend];
    / Roll forward onto a joint business day (settle_via included). This also covers
    / T+0, where nothing is counted and a weekend or holiday trade date would
    / be its own spot. Never back - spot does not settle before the trade.
    settle:.qf.px.adjust[counted;`following;settle_ccys;calendars;c`weekend];
    / What was skipped is judged on the calendars that decided it (#2554):
    / while counting the lag, count_ccys - a USD holiday on T+1 of EURUSD
    / was counted as a business day, so it was not skipped; from the counted
    / date to spot, settle_ccys, the days spot rolled past.
    counting:trade_date+1+til 0|counted-trade_date;
    rolling:(counted+til 0|settle-counted) except trade_date;
    skipped:(counting where not .qf.px.is_business_day[counting;c`count_ccys;calendars;c`weekend]),
        rolling where not .qf.px.is_business_day[rolling;settle_ccys;calendars;c`weekend];
    `date`trade_date`pair`spot_lag`calendars`skipped!(settle;trade_date;c`pair;c`spot_lag;settle_ccys;skipped)}

/ Private: a tenor symbol such as `3D`1W`2M`1Y as (count;unit).
/ @private
.qf.px.tenor_parts:{[tenor]
    s:string tenor;
    unit:last s;
    n:"J"$-1_s;
    if[(null n) or (n<1) or not unit in "DWMY";
        '"forward_date: tenor must be a count and one of D W M Y, e.g. `1W or `3M - got ",s];
    (n;unit)}

/ The value date a tenor from spot lands on, and why.
/ .
/ D and W tenors add calendar days (W = 7 days), M and Y tenors add months
/ (Y = 12). The unadjusted date is then rolled by the pair's convention. With
/ `eom` on, a spot date that is the last business day of its month maps a
/ month tenor to the last business day of the target month. A date rather
/ than a tenor is taken as an explicit value date and only rolled. Every
/ roll and month end is on the pair's settle_ccys, as spot_date's is, so a
/ cross's value date avoids a USD holiday too (#1023).
/ @param spot_date the spot date the tenor runs from - a timestamp counts as its date
/ @param tenor a tenor symbol (`1W`3M`1Y) or an explicit value date (a timestamp counts as its date)
/ @param pair the currency pair
/ @param calendars dict currency -> holiday dates; both currencies, and settle_via's
/ @param conventions dict pair -> `spot_lag`roll`eom`weekend!(...), optionally `settle_via
/ @return dict date, spot_date, tenor, unadjusted, roll, eom_applied, calendars
/ @throws error naming a missing calendar, pair or convention, a bad tenor,
/   or a null spot_date
/ @eg (.qf.px.forward_date[2026.09.22;`1M;`EURUSD;.qf.px.mock_calendars;.qf.px.mock_conventions])`date  -> 2026.10.22
.qf.px.forward_date:{[spot_date;tenor;pair;calendars;conventions]
    / As a date, not as given: a timestamp spot added a D or W tenor in
    / nanoseconds, so 1W settled on the spot date itself (#3266).
    spot_date:.qf.px.require_date[`forward_date;spot_date];
    c:.qf.px.pair_terms[pair;conventions];
    / an explicit value date given as a timestamp counts as its date (#3388)
    if[(type tenor) in -12 -15h; tenor:`date$tenor];
    explicit:-14h=type tenor;
    parts:$[explicit; (0;"V"); .qf.px.tenor_parts[tenor]];
    n:parts 0;
    unit:parts 1;
    unadjusted:$[explicit; tenor;
        unit="D"; spot_date+n;
        unit="W"; spot_date+(7*n);
        unit="M"; .qf.px.add_months[spot_date;n];
        .qf.px.add_months[spot_date;12*n]];
    month_tenor:unit in "MY";
    sc:c`settle_ccys;
    at_month_end:spot_date=.qf.px.month_end_business_day[spot_date;sc;calendars;c`weekend];
    eom_applied:(c`eom) and month_tenor and at_month_end;
    settle:$[eom_applied;
        .qf.px.month_end_business_day[unadjusted;sc;calendars;c`weekend];
        .qf.px.adjust[unadjusted;c`roll;sc;calendars;c`weekend]];
    `date`spot_date`tenor`unadjusted`roll`eom_applied`calendars!(
        settle;spot_date;tenor;unadjusted;c`roll;eom_applied;sc)}

/ ------------------------------------------------------------- MOCK DATA
/ .
/ ILLUSTRATIVE ONLY - a handful of 2026 dates shaped like each currency's
/ holidays, and common-looking conventions, so the functions above can be
/ tried and their examples run. Not an authoritative calendar: a real desk
/ loads its provider's holidays and passes them in.

/ Sample holidays: currency -> dates. MOCK DATA.
.qf.px.mock_calendars:`EUR`USD`GBP`JPY`CAD!(
    2026.01.01 2026.04.03 2026.04.06 2026.05.01 2026.12.25 2026.12.26;
    2026.01.01 2026.01.19 2026.05.25 2026.07.03 2026.09.07 2026.11.26 2026.12.25;
    2026.01.01 2026.04.03 2026.04.06 2026.05.04 2026.08.31 2026.12.25 2026.12.28;
    2026.01.01 2026.01.02 2026.01.12 2026.05.04 2026.05.05 2026.09.21 2026.11.23;
    2026.01.01 2026.07.01 2026.09.07 2026.10.12 2026.12.25)

/ Sample conventions: pair -> spot lag, roll, end-of-month and weekend. MOCK DATA.
.qf.px.mock_conventions:`EURUSD`GBPUSD`USDJPY`USDCAD`EURGBP!(
    `spot_lag`roll`eom`weekend!(2;`modified_following;1b;`sat`sun);
    `spot_lag`roll`eom`weekend!(2;`modified_following;1b;`sat`sun);
    `spot_lag`roll`eom`weekend!(2;`modified_following;1b;`sat`sun);
    `spot_lag`roll`eom`weekend!(1;`modified_following;1b;`sat`sun);
    `spot_lag`roll`eom`weekend!(2;`modified_following;1b;`sat`sun))

\d .
