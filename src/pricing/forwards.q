/ forwards.q - FX forward/swap points via covered interest rate parity
/ (CIRP), and rate/cross-rate helpers used on an eFX forwards desk.
/ .
/ Currency pair convention: a rate quoted BASE/QUOTE means 1 unit of BASE
/ buys `rate` units of QUOTE (e.g. EURUSD 1.1000 -> 1 EUR = 1.10 USD).
/ rd is the QUOTE currency's interest rate, rf the BASE currency's.

\d .

/ Outright forward rate under simple-interest CIRP: F = S*(1+rd*t)/(1+rf*t)
/ .
/ One t serves both currencies, which is right only when they share a day
/ count. Where they do not - GBPUSD accrues GBP on ACT/365 and USD on ACT/360 -
/ pass each currency's own year fraction to fwd_simple_dcf instead: one t
/ mispriced a 1y GBPUSD outright by 8.4 pips (#3154).
/ @param spot spot rate, BASE/QUOTE
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param t year fraction to the forward date, both currencies
/ @return the outright forward rate
/ @throws error naming fwd_simple when t is negative
/ @eg .qf.px.fwd_simple[1.10;0.05;0.02;1]  -> 1.132353
.qf.px.fwd_simple:{[spot;rd;rf;t] .qf.util.require_year_fraction[`fwd_simple;t]; .qf.px.fwd_simple_dcf[spot;rd;rf;t;t]};

/ Outright forward rate under simple-interest CIRP with a year fraction per
/ currency: F = S*(1+rd*td)/(1+rf*tf). Each rate accrues on its own
/ currency's day count to the same value date - td on the quote currency's
/ (ACT/360 for USD, EUR, CHF), tf on the base currency's (ACT/365 for GBP,
/ JPY, CAD, AUD, NZD, HKD, SGD - JPY's TONA and TIBOR accrue on ACT/365F).
/ @param spot spot rate, BASE/QUOTE
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param td year fraction to the forward date on the quote currency's day count
/ @param tf year fraction to the forward date on the base currency's day count
/ @return the outright forward rate
/ @throws error naming fwd_simple_dcf when td or tf is negative
/ @eg .qf.px.fwd_simple_dcf[1.27;0.05;0.05;365%360;1]  -> 1.27084
.qf.px.fwd_simple_dcf:{[spot;rd;rf;td;tf]
    .qf.util.require_year_fraction[`fwd_simple_dcf;td];
    .qf.util.require_year_fraction[`fwd_simple_dcf;tf];
    spot*.qf.px.growth_simple[rd;td]%.qf.px.growth_simple[rf;tf]};

/ Outright forward rate under continuous-compounding CIRP: F = S*exp((rd-rf)*t)
/ @param spot spot rate, BASE/QUOTE
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param t year fraction to the forward date
/ @return the outright forward rate
/ @throws error naming fwd_cont when t is negative
/ @eg .qf.px.fwd_cont[1.10;0.05;0.02;1]  -> 1.1335
.qf.px.fwd_cont:{[spot;rd;rf;t] .qf.util.require_year_fraction[`fwd_cont;t]; spot*.qf.px.growth_cont[rd-rf;t]};

/ Forward points = (F-S) scaled into pips.
/ @param spot spot rate
/ @param fwd outright forward rate
/ @param pip_factor the pair's pips per unit of price - .qf.px.pip_factor pair
/   (10000 for EURUSD, 100 for USDJPY, 1000 for EURCZK, 1 for USDIDR)
/ @return the forward points, in pips
/ @eg .qf.px.fwd_points[1.10;1.132353;10000]  -> 323.53
.qf.px.fwd_points:{[spot;fwd;pip_factor] pip_factor*(fwd-spot)};

/ Recover the outright from spot plus forward points.
/ @param spot spot rate
/ @param points forward points, in pips
/ @param pip_factor the pair's pips per unit of price - .qf.px.pip_factor pair
/   (10000 for EURUSD, 100 for USDJPY, 1000 for EURCZK, 1 for USDIDR)
/ @return the outright forward rate
/ @eg .qf.px.points_to_outright[1.10;323.53;10000]  -> 1.132353
.qf.px.points_to_outright:{[spot;points;pip_factor] spot+(points%pip_factor)};

/ Back out the implied foreign (base currency) rate from an observed
/ outright, given the domestic (quote currency) rate - simple CIRP inverse.
/ @param spot spot rate
/ @param fwd observed outright forward rate
/ @param rd domestic (quote currency) decimal annual rate
/ @param t year fraction to the forward date
/ @return the implied foreign (base currency) decimal annual rate
/ @throws error naming implied_foreign_rate when t is not positive - at t=0
/   the forward is spot, implies no rate, and returned an infinity (#3266)
/ @eg .qf.px.implied_foreign_rate[1.10;1.132353;0.05;1]  -> 0.01999995
/   (0.02 to the eye; the residual is the rounding in the 1.132353 input,
/   and documenting 0.02 overstated what the function returns)
.qf.px.implied_foreign_rate:{[spot;fwd;rd;t]
    .qf.util.require_year_fraction[`implied_foreign_rate;t];
    if[any t=0; '"implied_foreign_rate: t must be positive - at t=0 the forward is spot and implies no rate"];
    .qf.px.implied_foreign_rate_dcf[spot;fwd;rd;t;t]};

/ implied_foreign_rate with a year fraction per currency, the inverse of
/ fwd_simple_dcf: rf = (S*(1+rd*td)/F - 1)/tf.
/ @param spot spot rate
/ @param fwd observed outright forward rate
/ @param rd domestic (quote currency) decimal annual rate
/ @param td year fraction to the forward date on the quote currency's day count
/ @param tf year fraction to the forward date on the base currency's day count
/ @return the implied foreign (base currency) decimal annual rate
/ @throws error naming implied_foreign_rate_dcf when td is negative or tf is
/   not positive - the rate is divided by tf
/ @eg .qf.px.implied_foreign_rate_dcf[1.27;.qf.px.fwd_simple_dcf[1.27;0.05;0.04;365%360;1];0.05;365%360;1]  -> 0.04
.qf.px.implied_foreign_rate_dcf:{[spot;fwd;rd;td;tf]
    .qf.util.require_year_fraction[`implied_foreign_rate_dcf;td];
    .qf.util.require_year_fraction[`implied_foreign_rate_dcf;tf];
    if[any tf=0; '"implied_foreign_rate_dcf: tf must be positive - at t=0 the forward is spot and implies no rate"];
    scaled_spot:spot*.qf.px.growth_simple[rd;td];
    ratio:scaled_spot%fwd;
    (ratio-1)%tf};

/ Back out the implied domestic (quote currency) rate from an observed
/ outright, given the foreign (base currency) rate - simple CIRP inverse.
/ @param spot spot rate
/ @param fwd observed outright forward rate
/ @param rf foreign (base currency) decimal annual rate
/ @param t year fraction to the forward date
/ @return the implied domestic (quote currency) decimal annual rate
/ @throws error naming implied_domestic_rate when t is not positive - at t=0
/   the forward is spot, implies no rate, and returned an infinity (#3266)
/ @eg .qf.px.implied_domestic_rate[1.10;1.132353;0.02;1]  -> 0.05000005
/   (0.05 to the eye - same rounding residual as implied_foreign_rate)
.qf.px.implied_domestic_rate:{[spot;fwd;rf;t]
    .qf.util.require_year_fraction[`implied_domestic_rate;t];
    if[any t=0; '"implied_domestic_rate: t must be positive - at t=0 the forward is spot and implies no rate"];
    .qf.px.implied_domestic_rate_dcf[spot;fwd;rf;t;t]};

/ implied_domestic_rate with a year fraction per currency, the inverse of
/ fwd_simple_dcf: rd = ((F/S)*(1+rf*tf) - 1)/td.
/ @param spot spot rate
/ @param fwd observed outright forward rate
/ @param rf foreign (base currency) decimal annual rate
/ @param td year fraction to the forward date on the quote currency's day count
/ @param tf year fraction to the forward date on the base currency's day count
/ @return the implied domestic (quote currency) decimal annual rate
/ @throws error naming implied_domestic_rate_dcf when tf is negative or td is
/   not positive - the rate is divided by td
/ @eg .qf.px.implied_domestic_rate_dcf[1.27;.qf.px.fwd_simple_dcf[1.27;0.05;0.04;365%360;1];0.04;365%360;1]  -> 0.05
.qf.px.implied_domestic_rate_dcf:{[spot;fwd;rf;td;tf]
    .qf.util.require_year_fraction[`implied_domestic_rate_dcf;td];
    .qf.util.require_year_fraction[`implied_domestic_rate_dcf;tf];
    if[any td=0; '"implied_domestic_rate_dcf: td must be positive - at t=0 the forward is spot and implies no rate"];
    ratio:(fwd%spot)*.qf.px.growth_simple[rf;tf];
    (ratio-1)%td};

/ Triangulate a cross rate: A/B * B/C = A/C.
/ @param ab_rate rate for A/B
/ @param bc_rate rate for B/C
/ @return the implied rate for A/C
/ @eg .qf.px.cross_rate[1.10;150]  -> 165f (EURUSD * USDJPY -> EURJPY)
.qf.px.cross_rate:{[ab_rate;bc_rate]
    / Promote short and int rates before the product (32-bit overflow), as pnl does.
    if[(abs type ab_rate) in 5 6h; ab_rate:"j"$ab_rate];
    ab_rate*bc_rate};

/ Invert a quote convention: BASE/QUOTE -> QUOTE/BASE.
/ @param rate a rate quoted BASE/QUOTE
/ @return the same rate quoted QUOTE/BASE
/ @eg .qf.px.invert_rate 2f  -> 0.5
.qf.px.invert_rate:{[rate] 1%rate};

/ Cross rate via a shared base currency: given two pairs both quoted
/ A/X and A/Y (e.g. EURPLN and EURUSD both quoted against EUR), returns
/ the Y/X cross rate - the common eFX pattern of computing e.g. USDPLN
/ from EURPLN and EURUSD as EURPLN * (1/EURUSD). Simply cross_rate composed
/ with invert_rate; kept as its own named function because "invert the
/ second one, not the first" is exactly the kind of thing that's easy to
/ get backwards at the desk.
/ @param rate_ax rate for A/X (the shared base A over the first quote currency X)
/ @param rate_ay rate for A/Y (the shared base A over the second quote currency Y)
/ @return the implied rate for Y/X
/ @eg .qf.px.cross_rate_shared_base[4.30;1.075]  -> 4f (EURPLN, EURUSD -> USDPLN)
.qf.px.cross_rate_shared_base:{[rate_ax;rate_ay] .qf.px.cross_rate[rate_ax;.qf.px.invert_rate[rate_ay]]};

/ ---------------------------------------------------- BROKEN-DATE FORWARDS
/ .
/ A value date between two quoted tenors is priced by interpolating forward
/ POINTS linearly in actual days between the two bracketing curve nodes, then
/ adding them to spot. The result names the nodes and their weights, so a
/ dealer can see exactly what produced the price. Settlement-date adjustment
/ is the caller's (.qf.px.forward_date): an already valid value date prices
/ with no calendar.

/ The extrapolation policies forward_at_date accepts beyond the curve's ends.
/ `none refuses; `flat holds the end node's points; `linear extends the
/ end segment's slope.
.qf.px.extrapolations:`none`flat`linear

/ Private: refuse a curve that is not a table of strictly increasing
/ value_date with forward_points.
/ @private
.qf.px.require_curve:{[curve]
    if[not 98h=type curve; '"forward_at_date: curve must be a table of value_date and forward_points"];
    if[count missing:(`value_date`forward_points) except cols curve;
        '"forward_at_date: curve is missing ",", " sv string missing];
    if[2>count curve; '"forward_at_date: curve needs at least two nodes"];
    dates:curve`value_date;
    / a null sorts first, so it passed for the earliest node (#3266)
    if[any null dates; '"forward_at_date: curve has a null value_date"];
    if[(count dates)<>count distinct dates; '"forward_at_date: curve has duplicate value dates"];
    if[not dates~asc dates; '"forward_at_date: curve must be sorted by value_date"];
    }

/ forward_at_date's options and their defaults.
.qf.px.forward_at_date_defaults:(enlist `extrapolation)!enlist `none

/ The forward for a value date between curve nodes, by linear interpolation
/ of forward points in actual days.
/ .
/ A value date on a node reproduces that node exactly (weights 1 and 0). One
/ outside the curve is refused unless opts`extrapolation names a policy.
/ Points are in pips: outright = spot + points%pip_factor.
/ @param spot the spot rate, BASE/QUOTE
/ @param curve table value_date (sorted, distinct), forward_points (pips)
/ @param value_date the date to price - a timestamp counts as its date
/ @param pip_factor the pair's pips per unit of price - .qf.px.pip_factor pair
/   (10000 for EURUSD, 100 for USDJPY, 1000 for EURCZK, 1 for USDIDR)
/ @param opts (::) for the defaults, or a dict with `extrapolation, one of
/   `none`flat`linear (default `none); an unknown key is refused
/ @return dict value_date, points, outright, lower, upper (the bracketing
/   node dates), lower_weight, upper_weight, extrapolated
/ @throws error for a malformed curve, a null or duplicate date, an unknown
/   option, a null value_date, or a date outside the curve under the `none policy
/ @eg (.qf.px.forward_at_date[1.10;([] value_date:2026.10.01 2026.10.11; forward_points:10 30f);2026.10.06;10000;::])`outright  -> 1.102
.qf.px.forward_at_date:{[spot;curve;value_date;pip_factor;opts]
    .qf.px.require_curve curve;
    policy:(.qf.util.resolve_opts[`forward_at_date;opts;.qf.px.forward_at_date_defaults])`extrapolation;
    if[not policy in .qf.px.extrapolations;
        '"forward_at_date: extrapolation must be one of ",(", " sv string .qf.px.extrapolations),", got ",string policy];
    / a null date is below every node: it priced as the first node, flagged
    / extrapolated, under every policy but `none (#3266)
    / a timestamp counts as its date, as calendar.q's require_date has it -
    / compared raw it threw 'type mid-curve and called the last node's day
    / outside the curve (#3388)
    if[(type value_date) in -12 -15h; value_date:`date$value_date];
    if[null value_date; '"forward_at_date: value_date is null"];
    dates:curve`value_date;
    pts:`float$curve`forward_points;
    outside:(value_date<first dates) or value_date>last dates;
    if[outside and policy=`none;
        '"forward_at_date: ",string[value_date]," is outside the curve [",string[first dates],"; ",
         string[last dates],"] - pass opts`extrapolation (`flat or `linear) to price it"];
    / the segment: the node at or before the date, and the one after it -
    / clamped to the end segments, which is where extrapolation draws from
    i:0|(count[dates]-2)&dates bin value_date;
    lower_date:dates i;
    upper_date:dates i+1;
    span:`float$upper_date-lower_date;
    raw_weight:(`float$value_date-lower_date)%span;
    upper_weight:$[outside and policy=`flat; `float$value_date>last dates; raw_weight];
    lower_weight:1-upper_weight;
    lower_part:lower_weight*pts i;
    upper_part:upper_weight*(pts i+1);
    points:lower_part+upper_part;
    / on a node exactly, report that node alone
    on_node:value_date in dates;
    if[on_node;
        j:dates?value_date;
        lower_date:dates j; upper_date:dates j;
        lower_weight:1f; upper_weight:0f;
        points:pts j];
    `value_date`points`outright`lower`upper`lower_weight`upper_weight`extrapolated!(
        value_date;points;.qf.px.points_to_outright[spot;points;pip_factor];
        lower_date;upper_date;lower_weight;upper_weight;outside)}

/ ------------------------------------------------------------- FX SWAPS
/ .
/ A swap is two forwards in opposite directions on one notional of BASE:
/ near_side buys (1) or sells (-1) base at near_rate on near_date, and the
/ far leg does the opposite at far_rate on far_date.
/ .
/ SIGNS. A cash flow is positive when received. Base flows are side*notional;
/ quote flows are neg side*notional*rate. PV is in the QUOTE currency.

/ What a swap's terms must carry.
.qf.px.swap_keys:`pair`notional`near_date`far_date`near_rate`far_rate`near_side

/ Private: refuse malformed swap terms.
/ @private
.qf.px.require_swap:{[swap]
    if[not 99h=type swap; '"swap: terms must be a dictionary of ",", " sv string .qf.px.swap_keys];
    if[count missing:.qf.px.swap_keys where not .qf.px.swap_keys in key swap;
        '"swap: terms are missing ",", " sv string missing];
    if[not $[(type swap`near_side) in -6 -7h; (swap`near_side) in -1 1; 0b]; '"swap: near_side must be 1 (buy base) or -1 (sell base)"];
    / a null date is before every date: a null near leg passed as before
    / far_date and was then "settled" and dropped from the PV (#3266)
    if[any null swap`near_date`far_date; '"swap: near_date and far_date must not be null"];
    if[not (swap`far_date)>swap`near_date; '"swap: far_date must be after near_date"];
    if[not 0<swap`notional; '"swap: notional must be positive - direction is near_side's"];
    }

/ The four dated cash flows of an FX swap, in both currencies.
/ @param swap dict pair, notional (base units, positive), near_date,
/   far_date, near_rate, far_rate, near_side (1 buys base on the near leg)
/ @return table leg (`near`far), date, ccy, amount - received positive
/ @throws error naming malformed terms
/ @eg exec amount from .qf.px.swap_cashflows .qf.px.mock_swap  -> 1000000 -1100000 -1000000 1110000f
.qf.px.swap_cashflows:{[swap]
    .qf.px.require_swap swap;
    legs:.qf.px.ccy_pair_legs swap`pair;
    sides:(swap`near_side;neg swap`near_side);
    rates:swap`near_rate`far_rate;
    base_amounts:sides*`float$swap`notional;
    quote_amounts:neg base_amounts*rates;
    ([] leg:`near`near`far`far;
        date:(swap`near_date;swap`near_date;swap`far_date;swap`far_date);
        ccy:(legs`base;legs`quote;legs`base;legs`quote);
        amount:(base_amounts 0;quote_amounts 0;base_amounts 1;quote_amounts 1))}

/ Private: one leg's PV in the quote currency: side*notional*(F-K)*DF, the
/ quote-currency value of the forward at its mark. Under covered interest
/ parity this is the base flow at the base discount factor plus the quote
/ flow at the quote one; this is the one place either is computed.
/ @private
.qf.px.leg_pv:{[side;notional;mark;contracted;df]
    edge:mark-contracted;
    per_unit:side*edge;
    undiscounted:per_unit*notional;
    undiscounted*df}

/ swap_value's options and their defaults.
.qf.px.swap_value_defaults:(enlist `bump_pips)!enlist 1

/ Value an FX swap: each leg's PV, the total, the market and contracted swap
/ points, and each leg's sensitivity to its forward.
/ .
/ A leg whose date is before the valuation date has settled: it is worth 0
/ and named in `settled. One settling ON the valuation date still counts.
/ Sensitivities bump each leg's mark forward by opts`bump_pips through
/ leg_pv, the same primitive the PV uses.
/ @param swap the terms, as swap_cashflows takes them
/ @param market dict near_fwd, far_fwd (mark outrights for the two dates)
/   and near_df, far_df (quote-currency discount factors to them)
/ @param valuation_date the date the swap is valued on - a timestamp counts as its date
/ @param pip_factor the pair's pips per unit of price (10000 for EURUSD, 100 for USDJPY,
/   1000 for EURCZK, 1 for USDIDR); null is the swap's own pair's .qf.px.pip_factor
/ @param opts (::) for the defaults, or a dict with bump_pips (default 1); an
/   unknown key is refused
/ @return dict near_pv, far_pv, pv (quote currency), market_points,
/   contract_points (pips), settled (legs), near_pv01, far_pv01 (PV change
/   for bump_pips on that leg's mark)
/ @throws error naming malformed terms, market data, an unknown option or a
/   null valuation_date
/ @eg (.qf.px.swap_value[.qf.px.mock_swap;.qf.px.mock_swap_market;2026.09.18;10000;::])`pv  -> -1976.08
.qf.px.swap_value:{[swap;market;valuation_date;pip_factor;opts]
    .qf.px.require_swap swap;
    if[null pip_factor; pip_factor:`float$.qf.px.pip_factor swap`pair];
    if[not (pip_factor>0) and pip_factor<0w; '"swap_value: pip_factor must be positive and finite - leave it null for the pair's own .qf.px.pip_factor"];
    need:`near_fwd`far_fwd`near_df`far_df;
    if[not 99h=type market; '"swap_value: market must be a dictionary of ",", " sv string need];
    if[count missing:need where not need in key market;
        '"swap_value: market is missing ",", " sv string missing];
    bump:(.qf.util.resolve_opts[`swap_value;opts;.qf.px.swap_value_defaults])`bump_pips;
    / a null valuation date is before every leg, so a settled swap read live
    if[null valuation_date; '"swap_value: valuation_date is null"];
    / as a date: a timestamp later in the day put a leg settling that day
    / before it, and dropped a leg that still counts (#3388)
    if[(type valuation_date) in -12 -15h; valuation_date:`date$valuation_date];
    notional:`float$swap`notional;
    near_side:swap`near_side;
    far_side:neg near_side;
    near_live:not (swap`near_date)<valuation_date;
    far_live:not (swap`far_date)<valuation_date;
    near_pv:$[near_live; .qf.px.leg_pv[near_side;notional;market`near_fwd;swap`near_rate;market`near_df]; 0f];
    far_pv:$[far_live; .qf.px.leg_pv[far_side;notional;market`far_fwd;swap`far_rate;market`far_df]; 0f];
    shift:bump%pip_factor;
    near_bumped:$[near_live; .qf.px.leg_pv[near_side;notional;shift+market`near_fwd;swap`near_rate;market`near_df]; 0f];
    far_bumped:$[far_live; .qf.px.leg_pv[far_side;notional;shift+market`far_fwd;swap`far_rate;market`far_df]; 0f];
    market_gap:(market`far_fwd)-market`near_fwd;
    contract_gap:(swap`far_rate)-swap`near_rate;
    `near_pv`far_pv`pv`market_points`contract_points`settled`near_pv01`far_pv01!(
        near_pv;far_pv;near_pv+far_pv;pip_factor*market_gap;pip_factor*contract_gap;
        `near`far where not (near_live;far_live);near_bumped-near_pv;far_bumped-far_pv)}

/ ---------------------------------------------- QUOTE CONVENTION CONVERSION
/ .
/ A batch of quotes moved from one pair convention to its inverse (EURUSD to
/ USDEUR), composing the primitives above: invert_book's side swap for scalar
/ bid/ask, .qf.mkt.invert_book_depth's size rescaling for ladders, and for forward
/ points a trip through the OUTRIGHT - 1/F minus 1/S, in the target's pips -
/ never a negation of the source points, which is wrong whenever F is not S.

/ Convert a table of quotes to target pair conventions.
/ .
/ Columns converted when present: bid, ask (with bid_size, ask_size in the
/ source base currency); bid_prices, bid_sizes, ask_prices, ask_sizes
/ (ladders, best first); spot, alone or with fwd_points. A row whose sym's
/ target is itself passes unchanged. Every row gains source_sym and inverted.
/ .
/ A `mid` column is refused when any row inverts: 1%mid is not the mid of
/ the inverted book, and passing it through unconverted labelled a USDEUR
/ row with EURUSD's price, which is what `spot` without `fwd_points` used to
/ do too (#806). Recompute it from the converted bid and ask. Any other
/ float column (a last_price, a vwap) is refused on an inverted row for the
/ same reason.
/ @param quotes table with sym and the columns above
/ @param target_conventions dict source pair -> target pair: itself, or its
/   inverse (legs swapped), each in any spelling normalize_ccy_pair accepts;
/   a row takes the target's sym as given
/ @param pip_factors dict pair -> pip factor, for every source and target pair
/   when the table carries fwd_points; (::) when it does not
/ @return the table in target conventions, with source_sym and inverted
/ @throws error for a sym with no target, a target that is neither the pair
/   nor its inverse, half a size pair, points without spot, a mid column or
/   any other unconverted float column on an inverted row, a lone bid or ask, sizes without both prices or part of
/   the four ladder columns on an inverted row, or a missing pip factor
/ @eg raze value exec bid,ask from .qf.px.convert_quotes[([] sym:enlist `EURUSD; bid:enlist 2f; ask:enlist 2.5);(enlist `EURUSD)!enlist `USDEUR;::]  -> 0.4 0.5
.qf.px.convert_quotes:{[quotes;target_conventions;pip_factors]
    if[not 98h=type quotes; '"convert_quotes: quotes must be an unkeyed table with a sym column"];
    if[not `sym in cols quotes; '"convert_quotes: quotes must have a sym column"];
    if[not 99h=type target_conventions; '"convert_quotes: target_conventions must be a dictionary of source pair -> target pair"];
    c:cols quotes;
    if[1=sum `bid_size`ask_size in c; '"convert_quotes: bid_size and ask_size come together - one alone is ambiguous"];
    if[(`fwd_points in c) and not `spot in c; '"convert_quotes: fwd_points need a spot column - points convert through the outright"];
    srcs:distinct quotes`sym;
    if[count missing:srcs where not srcs in key target_conventions;
        '"convert_quotes: no target convention for ",", " sv string missing];
    targets:target_conventions srcs;
    / Compared normalised, as leg_inverts is (#1110): raw, EUR/USD was neither
    / EURUSD nor USD/EUR (#2387). A target that is no pair normalises to a
    / null, so it reaches the refusal that names it.
    flips:{[s;t] ns:.qf.px.normalize_ccy_pair s; nt:@[.qf.px.normalize_ccy_pair;t;{[e] `}];
        $[ns=nt; 0b; nt=.qf.px.inverse_pair[ns]; 1b;
        '"convert_quotes: ",string[t]," is neither ",string[s]," nor its inverse"]}'[srcs;targets];
    if[`fwd_points in c;
        if[not 99h=type pip_factors; '"convert_quotes: fwd_points need pip_factors - a dict of pip factor per pair"];
        pf:pip_factors;
        if[count gone:(distinct srcs,targets) where not (distinct srcs,targets) in key pf;
            '"convert_quotes: no pip factor for ",", " sv string gone]];
    if[(`mid in c) and any flips;
        '"convert_quotes: mid has no rule for an inverted pair - drop it, or recompute it from the converted bid and ask"];
    / Any other price-like column would pass unconverted under the inverted
    / sym, as mid did (#806): a last_price or vwap is refused the same way.
    converted:`sym`bid`ask`bid_size`ask_size`bid_prices`bid_sizes`ask_prices`ask_sizes`spot`fwd_points;
    if[any flips;
        loose:c where (not c in converted) and (type each quotes c) in 8 9h;
        if[count loose;
            '"convert_quotes: no rule inverts column(s) ",(", " sv string loose)," on an inverted pair - drop them, or convert them before"]];
    / The price groups below convert only whole, so on an inverted row a part
    / of one would keep the source pair's price under the target's name, as
    / mid did (#806, #2386).
    if[any flips;
        if[1=sum `bid`ask in c; '"convert_quotes: bid and ask come together on an inverted row - one alone has no inverse"];
        if[(`bid_size in c) and not all `bid`ask in c; '"convert_quotes: bid_size and ask_size need bid and ask on an inverted row"];
        ladders:`bid_prices`bid_sizes`ask_prices`ask_sizes;
        if[(count part:ladders where ladders in c) within 1 3;
            '"convert_quotes: ladders come as all of ",(", " sv string ladders)," on an inverted row, got ",", " sv string part]];
    flip_of:srcs!flips;
    target_of:srcs!targets;
    / dict amends, not qSQL: a quotes column named flip_of or target_of would shadow the lookups there
    out:flip @[flip quotes;`source_sym`inverted;:;(quotes`sym;flip_of quotes`sym)];
    out:flip @[flip out;`sym;target_of];
    if[not any flips; :out];
    w:where out`inverted;
    / the amends below write floats: a long size or a real price column takes them as float, not as its own type
    scalars:`bid`ask`bid_size`ask_size`spot`fwd_points inter c;
    if[count scalars; out:![out;();0b;scalars!{(`float$;x)} each scalars]];
    if[all `bid`ask in c;
        old_bid:out[w;`bid]; old_ask:out[w;`ask];
        out:.[out;(w;`bid);:;1%old_ask];
        out:.[out;(w;`ask);:;1%old_bid];
        if[`bid_size in c;
            old_bid_size:out[w;`bid_size]; old_ask_size:out[w;`ask_size];
            out:.[out;(w;`bid_size);:;old_ask_size*old_ask];
            out:.[out;(w;`ask_size);:;old_bid_size*old_bid]]];
    if[all `bid_prices`bid_sizes`ask_prices`ask_sizes in c;
        new_bids:.qf.mkt.invert_book_depth'[out[w;`ask_prices];out[w;`ask_sizes]];
        new_asks:.qf.mkt.invert_book_depth'[out[w;`bid_prices];out[w;`bid_sizes]];
        out:.[out;(w;`bid_prices);:;new_bids[;0]];
        out:.[out;(w;`bid_sizes);:;new_bids[;1]];
        out:.[out;(w;`ask_prices);:;new_asks[;0]];
        out:.[out;(w;`ask_sizes);:;new_asks[;1]]];
    / spot inverts whether or not points ride on it. The points need the
    / source spot, so it is read once, before either column changes.
    if[`spot in c; old_spot:out[w;`spot]];
    if[`fwd_points in c;
        src_pf:pf out[w;`source_sym];
        tgt_pf:pf out[w;`sym];
        outright:.qf.px.points_to_outright'[old_spot;out[w;`fwd_points];src_pf];
        out:.[out;(w;`fwd_points);:;.qf.px.fwd_points'[1%old_spot;1%outright;tgt_pf]]];
    if[`spot in c; out:.[out;(w;`spot);:;1%old_spot]];
    out}

/ The inverse of a pair: its legs swapped.
/ @param pair a pair in any format .qf.px.normalize_ccy_pair accepts
/ @return the inverse pair symbol
/ @eg .qf.px.inverse_pair `EURUSD  -> `USDEUR
.qf.px.inverse_pair:{[pair] legs:.qf.px.ccy_pair_legs pair; .qf.px.ccy_pair_symbol[legs`quote;legs`base]}

/ -------------------------------------------------------------- MOCK DATA
/ .
/ ILLUSTRATIVE ONLY - sample inputs for the broken-date, swap and conversion
/ functions above, so they can be tried and their examples run. Not market
/ data: a desk passes its own curve, marks and quotes.

/ A sample EURUSD forward-points curve by value date. MOCK DATA.
.qf.px.mock_fwd_curve:([] value_date:2026.09.29 2026.10.22 2026.11.23 2026.12.22 2027.03.22 2027.09.22;
    forward_points:4.1 16.8 33.5 49.2 97.6 198.4)

/ A sample EURUSD swap: buy EUR 1m at 1.10 on the near date, sell at 1.11 on
/ the far date. MOCK DATA.
.qf.px.mock_swap:`pair`notional`near_date`far_date`near_rate`far_rate`near_side!(
    `EURUSD;1000000;2026.09.22;2026.12.22;1.10;1.11;1)

/ Sample marks and quote-currency discount factors for mock_swap's dates. MOCK DATA.
.qf.px.mock_swap_market:`near_fwd`far_fwd`near_df`far_df!(1.1004;1.1124;0.9998;0.99)

/ A sample batch of quotes to convert: scalar top of book and a forward. MOCK DATA.
.qf.px.mock_quotes:([] sym:`EURUSD`USDJPY; bid:1.0998 148.21; ask:1.1002 148.24;
    bid_size:1000000 2000000f; ask_size:1500000 1000000f; spot:1.1 148.22; fwd_points:16.8 -45.3)

\d .
