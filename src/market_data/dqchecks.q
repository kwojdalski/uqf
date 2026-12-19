/ dqchecks.q - data-quality checks on market data: can the quotes table
/ itself be trusted? Each check returns one row per (entity, check) with a
/ status column, sorted so whatever needs attention sorts first, and
/ summarize_checks folds any number of them into one "what needs attention"
/ report. The same report-a-table-of-breaks shape as positions.q's
/ reconcile_trades.
/ .
/ DATA QUALITY ONLY. A limit a desk sets on its own activity - a position,
/ a currency exposure, a reject rate - is business logic, and belongs to
/ limits.q (.qf.port). These checks ask whether the data is fit to use, not
/ whether the desk is inside its limits. The position, exposure and
/ reject-ratio limit checks that used to live here, on a limit engine of
/ their own, are now ordinary .qf.port metrics (#412): two engines had
/ given different answers to the same question - one reported a missing
/ limit as a gap, the other left it unpoliced.
/ .
/ Every other module in this library throws immediately on a bad input
/ (require_depth_quotes, ccy_pair_symbol's length checks, ...). This one
/ never throws for a finding - a crossed book, a stale quote - since the
/ whole point is to surface many problems in one report rather than stop
/ at the first. It still throws for genuinely malformed input (a quotes
/ table missing required columns), same as everywhere else.
/ .
/ Requires book.q (top_sides, for check_market_data_quality) and
/ foundation/schema.q (.qf.util.require_depth_quotes) to be loaded first.

\d .

/ Per-row market data sanity, built on book.q's top_sides (the one top-of-book
/ rule; the spread and mid of those tops are computed in grade_tops, which
/ market_data's publish check shares) - a negative spread means the
/ book is crossed (bid strictly above the ask - a locked book, bid = ask,
/ is not - a genuine data error, not just a quality concern; the rule is
/ .qf.mkt.crossed_top's, shared with the backfill gates, #1176), a spread wider than max_spread_bps is flagged
/ separately (thin/stale liquidity or a bad print, not necessarily wrong,
/ but worth a human's attention) so the two very different severities
/ don't collapse into one generic "bad" bucket.
/ .
/ A side whose best level is not usable (.qf.mkt.level_ok: a zero, negative,
/ null or infinite price) is ABSENT too, so a zero or negative ask is
/ `one_sided - flagged, not ok (#1200); all statuses and spread_bps come from
/ the same .qf.mkt.top_sides tops, with null spread_bps for such a row.
/ A side nobody quoted is ABSENT, not wrong: its spread is null, and a null
/ is neither crossed nor wide - it is `one_sided. Written the obvious way,
/ `spreads<0` called it crossed, because q orders a null below every number,
/ so a quote with an ask and no bid read as a data error (#546). .qf.mkt.crossed_top
/ owns that guard now, for every path that decides a crossed book.
/ @param quotes table `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes
/   (see schema.q's .qf.util.require_depth_quotes) - any row order, needn't be sorted
/ @param max_spread_bps a spread at or below this many bps is `ok; above
/   it (and non-negative) is `wide
/ @return a table time/sym/spread_bps/status (`ok`, `crossed`, `wide`, or
/   `one_sided` when a side is unquoted and the spread is null), sorted
/   status-ascending (`crossed`, `ok`, `one_sided`, `wide` - alphabetical,
/   not a severity ranking; `crossed` rows are the most urgent, so they land
/   first, which is what matters)
/ @throws error if quotes is missing a required column, or max_spread_bps is null
/ @eg .qf.mkt.check_market_data_quality[quotes;5]
.qf.mkt.check_market_data_quality:{[quotes;max_spread_bps]
    .qf.util.require_depth_quotes[`check_market_data_quality;quotes];
    / a keyed table passed the column check, then `quotes`time` read the key column: bare 'length (#3538)
    quotes:0!quotes;
    / null sorts below every spread, so a null threshold called every quoted row wide (#2625)
    if[any null max_spread_bps; '"check_market_data_quality: max_spread_bps is null - every quoted row would read `wide"];
    / ONE extraction of the top for every status (#1200): a side whose level 0
    / is not level_ok (zero, negative, null, infinite) is absent, so it is
    / one_sided - never ok, and never judged wide or crossed from a number
    / the rest of the library refuses to call a price.
    depth:quotes`bid_prices`bid_sizes`ask_prices`ask_sizes;
    book:`bid_prices`bid_sizes`ask_prices`ask_sizes!depth;
    t:.qf.mkt.top_sides flip book;
    .qf.mkt.grade_tops[quotes;t`bid;t`ask;max_spread_bps]};

/ The status of each quote from tops the caller already holds: the grading
/ half of check_market_data_quality, for a caller that has each book's level-0
/ bid and ask in hand (market_data's publish check has the flat columns the
/ mapping just wrote, so it does not extract them a second time). bid0 and ask0
/ must be .qf.mkt.top_sides' tops: a side that is no price is null.
/ @param quotes table with `time`sym (any row order)
/ @param bid0 each quote's best bid, null when that side is absent
/ @param ask0 each quote's best ask, null when that side is absent
/ @param max_spread_bps a spread at or below this many bps is `ok; above it (and non-negative) is `wide
/ @return as check_market_data_quality: time/sym/spread_bps/status, sorted status-ascending
/ @eg .qf.mkt.grade_tops[([] time:2#2026.01.01D00:00:00; sym:2#`EURUSD);1.1 1.2;1.2 1.1;5]`status  ->  `crossed`wide
.qf.mkt.grade_tops:{[quotes;bid0;ask0;max_spread_bps]
    quotes:0!quotes;
    one_sided:(null bid0) | null ask0;
    mid:0.5*(bid0+ask0);
    spreads:10000*(ask0-bid0)%mid;
    / boolean-indexed status vector rather than a nested $[cond;a;b].
    / KDB-X supports a vector cond, so this is now a style choice rather
    / than a requirement - kept because `crossed`ok`wide idx is the same
    / index-a-status-vector idiom check_stale_quotes/reconcile_trades
    / already use for the 2-way case, generalized to 3 statuses via a
    / 0/1/2 index built from ordinary boolean arithmetic instead of $.
    is_crossed:(not one_sided) & bid0>ask0;
    is_wide:spreads>max_spread_bps;
    / 0 crossed, 1 ok, 2 wide - and 3 one_sided, which overrides: a null
    / spread is never crossed (guarded above) or wide (null>x is false).
    idx:((1-is_crossed)*(1+is_wide)*not one_sided)+(3*one_sided);
    result:([] time:quotes`time; sym:quotes`sym; spread_bps:spreads);
    result:update status:`crossed`ok`wide`one_sided idx from result;
    `status xasc result};

/ Per-sym staleness: how long ago was the last quote at or before as_of,
/ for every sym currently present in quotes? Scoped to syms quotes
/ actually has at least one row for - detecting a sym that should be
/ quoting but never ticks at all needs live process/feed monitoring (see
/ lib/torq/code/dqc/tableticking.q for that different, complementary
/ concern), which this pure-function library has no way to observe.
/ @param quotes table `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes -
/   any row order, needn't be sorted
/ @param as_of only consider quotes at or before this time
/ @param max_age a gap at or below this is `ok; above it is `stale
/ @return a table sym/last_ts/age/status (`ok` or `stale`), sorted
/   status-ascending (`stale` sorts before `ok`). A sym with rows but no
/   timed quote at or before as_of (all null or all after it) is `stale`, with null
/   last_ts and age (#1277)
/ @throws error if quotes is missing a required column, max_age is null, or as_of is null
/ @eg .qf.mkt.check_stale_quotes[quotes;.z.p;0D00:00:05]
.qf.mkt.check_stale_quotes:{[quotes;as_of;max_age]
    .qf.util.require_depth_quotes[`check_stale_quotes;quotes];
    / a keyed latest-quote-per-sym table is the natural input; as check_market_data_quality, unkey it (#3538)
    quotes:0!quotes;
    / as max_spread_bps above: a null max_age called every timed sym stale (#2625)
    if[any null max_age; '"check_stale_quotes: max_age is null - every sym would read `stale"];
    / a null as_of is the smallest time: no quote is at or before it, so the report came back empty - an all-clear (#3200)
    if[any null as_of; '"check_stale_quotes: as_of is null - no quote is at or before it, and an empty report reads as all clear"];
    / by before from, where after from - the canonical qSQL clause order,
    / kept because a reordered clause reads as a typo to anyone scanning it.
    / Compared through a local, never `where time<=as_of`: this tree's
    / derived tables (superbook, arbitrage) carry an `as_of` column, and
    / inside a where clause the column shadows the parameter - every row
    / would be compared with its own as_of instead of the cutoff.
    cutoff:as_of;
    / `max`, not `last`: the latest quote time whatever the row order. `last`
    / read the time of the last ROW, so a merged feed or an RDB+HDB union
    / out of order called a sym stale that had quoted seconds ago (#589).
    / A null time is not a quote time: it passes `time<=cutoff` (null sorts
    / below everything), and a sym with only null times would get last_ts
    / -0Wp and an age that overflows negative, reading `ok (#1277). So null
    / rows are excluded here, and a sym whose rows are ALL untimed is added
    / back with a null last_ts, which is `stale: no timed quote at or before
    / the cutoff.
    / functional form, the cutoff spliced in: a quotes column named cutoff would shadow the local in a select (#3200)
    latest:?[quotes;((not;(null;`time));(<=;`time;cutoff));(enlist `sym)!enlist `sym;(enlist `last_ts)!enlist (max;`time)];
    / every other sym has no timed quote at or before the cutoff - all untimed, or all after it - so it is stale (#3538)
    untimed:(distinct quotes`sym) except exec sym from latest;
    result:([] sym:(exec sym from latest),untimed; last_ts:(exec last_ts from latest),(count untimed)#0Np);
    result:update age:cutoff-last_ts from result;
    / a null age (no timed quote) is stale; null>max_age is false, so say so.
    result:update status:`ok`stale (null last_ts) | age>max_age from result;
    / xdesc: `stale` before `ok`, as documented - xasc sorted them alphabetically.
    `status xdesc result};

/ Flattens a list of already-run check tables (any of the above, or a
/ caller's own) into one "what needs attention" report - every row whose
/ status isn't `ok, human-readable, across however many different checks
/ were run. Deliberately doesn't try to normalize the different checks'
/ columns into one shared shape (a stale quote's age isn't comparable to a
/ crossed book's spread_bps) - detail is a rendered string of the whole
/ offending row instead, so nothing about why it triggered is lost.
/ @param named_checks a list of (check_name;check_table) pairs - each
/   check_table must have a `status` column, whatever else it has is
/   folded into detail as-is
/ @return a table check/status/detail, one row per non-`ok row across
/   every check supplied, in the order given; detail is a list of strings
/   whether or not any row needs attention, so a clean report and a dirty
/   one append to the same log (an empty one used to carry a char-vector
/   detail, and upserting a dirty report into it failed 'type, #3200)
/ @throws error if named_checks is not a list of (symbol; table) pairs
/ @eg .qf.mkt.summarize_checks[((`stale;.qf.mkt.check_stale_quotes[quotes;.z.p;0D00:00:05]);(`spread;.qf.mkt.check_market_data_quality[quotes;5]))]
.qf.mkt.summarize_checks:{[named_checks]
    / a single pair passed bare, not enlisted, read its name as a check table and failed with a bare 'stale
    paired:$[0h=type named_checks; all {[pair] $[2=count pair; (-11h=type pair 0) and .Q.qt pair 1; 0b]} each named_checks; 0b];
    if[not paired; '"summarize_checks: named_checks must be a list of (check_name;check_table) pairs - enlist a single pair"];
    empty:([] check:`symbol$(); status:`symbol$(); detail:());
    rows:empty,raze {[empty;pair]
        / a keyed check table (a check by sym) is unkeyed first: its rows failed the select with 'length (#3265)
        check_name:pair 0; t:0!pair 1;
        bad:select from t where status<>`ok;
        if[0=count bad; :empty];
        ([] check:count[bad]#check_name; status:bad`status; detail:.qf.util.full each bad)
    }[empty] each named_checks;
    rows};

\d .
