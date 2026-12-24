/ risk.q - position-level P&L, carry and Value-at-Risk helpers for an FX book.
/ Requires stats.q (inv_ncdf) to be loaded first for var_parametric.
/ .

\d .

/ The quantity below which a position or lot counts as flat. Under the
/ smallest unit anything here trades in - a satoshi is 1e-8 - so a quantity
/ this small is float residue from netting fractional fills, never a real
/ holding (#811, #1278). The one constant behind is_flat, shared by
/ positions.q, desk_positions.q and allocation.q (.qf.exec).
.qf.port.flat_tolerance:1e-9;

/ Whether a quantity is flat: within flat_tolerance of zero. Netting
/ fractional sizes rarely lands on an exact 0f (0.1+0.2-0.3 is 5.6e-17),
/ so an exact `=0f` test calls a closed position open.
/ A null quantity is unknown, not flat: q sorts a null below every number,
/ so a bare `tol>abs qty` reads 0n as flat and a caller would close a
/ position on it (#2380).
/ @param qty a signed quantity (atom or list)
/ @return a boolean, true where qty is not null and abs qty is under flat_tolerance
/ @eg .qf.port.is_flat[0.1+0.2-0.3] -> 1b
/ @eg .qf.port.is_flat 0n -> 0b
.qf.port.is_flat:{[qty] (not null qty) and .qf.port.flat_tolerance>abs qty};

/ The share of the quantities netted that is still float residue, not a
/ holding. flat_tolerance alone is an absolute floor, and float rounding
/ scales with the numbers netted: buying 100000000.1 and 200000000.2 and
/ selling 300000000.3 leaves -6e-8, sixty times the floor, and a closed book
/ published a break-even of -8.4e13 (#811, #3266). 1e-13 is some 450 ulps of
/ a double - room for hundreds of fills' rounding - and a tenth of a satoshi
/ on a 10,000 BTC netting.
.qf.port.flat_relative:1e-13;

/ Whether a quantity netted from quantities as large as `scale` is flat:
/ under flat_tolerance, or under flat_relative of scale, whichever is
/ larger. The test is_flat makes, for a caller that knows what was netted.
/ @param qty a signed quantity (atom or list)
/ @param scale the size of the quantities netted into qty - the larger of
/   the two sides of a netting, or the gross traded (atom or list)
/ @return a boolean, true where qty is not null and is residue at that scale
/ @eg .qf.port.is_flat_netted[(100000000.1+200000000.2)-300000000.3;300000000.3] -> 1b
/ @eg .qf.port.is_flat_netted[0.01;300000000.3] -> 0b
.qf.port.is_flat_netted:{[qty;scale]
    (not null qty) and (.qf.port.flat_tolerance|.qf.port.flat_relative*abs scale)>abs qty};

/ Money value of a 1-pip move on a given base-currency notional, in quote
/ currency.
/ @param notional position size in base currency units
/ @param pip_factor the pair's pips per unit of price - .qf.px.pip_factor pair
/   (10000 for EURUSD, 100 for USDJPY, 1000 for EURCZK, 1 for USDIDR)
/ @return the value of a 1-pip move, in quote currency
/ @eg .qf.port.pip_value[1000000;10000]  -> 100f
.qf.port.pip_value:{[notional;pip_factor] notional%pip_factor};

/ Mark-to-market P&L of a spot position, in quote currency.
/ @param notional position size in base currency units
/ @param entry_rate the rate the position was opened at
/ @param exit_rate the current/closing rate
/ @param side 1 for long base currency, -1 for short
/ @return the P&L, in quote currency
/ @throws error naming pnl when a side is not 1 or -1
/ @eg .qf.port.pnl[1000000;1.1000;1.1050;1]  -> 5000f
.qf.port.pnl:{[notional;entry_rate;exit_rate;side]
    .qf.util.require_sides[`pnl;side];
    / Promote short and int quotes before the difference and the notional product.
    if[(abs type exit_rate) in 5 6h; exit_rate:"j"$exit_rate];
    side*notional*(exit_rate-entry_rate)};

/ Forward premium/discount implied by spot vs. an outright, as a decimal
/ return: (F-S)/S. Positive means the base currency trades forward at a
/ premium (i.e. rf is below rd under CIRP).
/ @param spot spot rate
/ @param fwd outright forward rate
/ @return the decimal forward premium/discount
/ @eg .qf.port.carry_return[1.10;1.1050]  -> 0.004545455
.qf.port.carry_return:{[spot;fwd] (fwd-spot)%spot};

/ Money value of that same forward premium/discount on a given notional.
/ @param notional position size in base currency units
/ @param spot spot rate
/ @param fwd outright forward rate
/ @return the carry P&L, in quote currency
/ @eg .qf.port.carry_pnl[1000000;1.10;1.1050]  -> 5000f
.qf.port.carry_pnl:{[notional;spot;fwd]
    / Promote short and int quotes before the difference and the notional product, as pnl does.
    if[(abs type fwd) in 5 6h; fwd:"j"$fwd];
    notional*(fwd-spot)};

/ One-sided parametric (variance-covariance) VaR for a position with
/ annualised volatility vol over a horizon of t years, at a one-tailed
/ confidence level (e.g. 0.95, 0.99).
/ @param notional position size (sign ignored - VaR is a loss magnitude)
/ @param vol annualised volatility, decimal (0.10 = 10%)
/ @param t horizon, year fraction (e.g. 1%252 for one trading day)
/ @param confidence one-tailed confidence level, e.g. 0.95 or 0.99
/ @return a positive loss estimate, in the notional's currency
/ @throws error naming var_parametric when t is negative or null, notional is null, vol is
/   negative or null, or confidence is not at least 0.5 and below 1 - below
/   0.5 the quantile is a gain, and the "positive loss estimate" came back
/   negative (#3201); a negative vol did the same, and a null one returned a
/   null loss that drops out of every sum (#3266); so did a null notional (#3538)
/ @eg .qf.port.var_parametric[1000000;0.10;1%252;0.95]  -> 10361.6 (1-day 95% VaR)
.qf.port.var_parametric:{[notional;vol;t;confidence]
    .qf.util.require_year_fraction[`var_parametric;t];
    if[any null t; '"var_parametric: t is null - a horizon is a year fraction, e.g. 1%252"];
    if[any null notional; '"var_parametric: notional is null - the VaR would be null, which drops out of every sum and reads inside a limit"];
    if[any (null vol) or vol<0; '"var_parametric: vol must be a non-negative annualised volatility, e.g. 0.10"];
    if[not (confidence>=0.5) and confidence<1;
        '"var_parametric: confidence must be at least 0.5 and below 1, e.g. 0.95"];
    z_score:.qf.math.inv_ncdf[confidence];
    (abs notional)*vol*sqrt[t]*z_score};

/ Historical simulation VaR: the loss at the (1-confidence) empirical
/ percentile of a series of historical P&L outcomes.
/ .
/ THE RETURN IS NOT ALWAYS POSITIVE, and that is deliberate. It is the
/ negation of the percentile outcome, so a series whose (1-confidence)
/ percentile is a GAIN yields a negative "loss":
/ .
/   .qf.port.var_historical[100+til 200;0.95]  ->  -110
/ .
/ That series never loses money at the 5th percentile, and saying so is more
/ useful than clamping to zero, which would erase the difference between
/ "breaks even this deep in the tail" and "still makes 110". Callers
/ comparing against a risk limit get the right answer either way; callers
/ formatting it for display should expect a sign.
/ .
/ This docstring previously promised "a positive loss estimate", which the
/ function has never guaranteed (bugfinder, #182). The sentence was wrong,
/ not the arithmetic.
/ .
/ NULL OUTCOMES ARE DROPPED, not ranked. q's `asc` sorts nulls first, ahead
/ of the worst real loss, and counting them in n moved the percentile: three
/ nulls in a 100-point series overstated a 95% VaR of 45 as 48, and six or
/ more made it null - which a `var>limit` check reads as within the limit
/ (#807). A null is an outcome nobody measured (markout_at_horizons reports
/ one wherever no quote preceded the horizon), so it has no place in the
/ distribution. A series with no outcome left is refused.
/ @param pnl_series a list of historical P&L outcomes; nulls are ignored
/ @param confidence one-tailed confidence level, e.g. 0.95 or 0.99
/ @return the loss at that percentile, in the same units as pnl_series -
/   negative when the percentile outcome is a gain
/ @throws error when pnl_series holds no non-null outcome, or confidence is
/   not strictly between 0 and 1 - a 95 meant as 95% would otherwise clamp to
/   the worst outcome without a word, where var_parametric refuses it (#2431)
/ @eg .qf.port.var_historical[-100+til 200;0.95]  -> 90 (5th percentile of a 200-outcome series)
.qf.port.var_historical:{[pnl_series;confidence]
    if[not (confidence>0) and confidence<1;
        '"var_historical: confidence must be strictly between 0 and 1, e.g. 0.95"];
    outcomes:pnl_series where not null pnl_series;
    if[0=count outcomes; '"var_historical: no non-null P&L outcome to take a percentile of"];
    n:count outcomes;
    sorted:asc outcomes;
    / floor((1-confidence)*n) = n-ceiling(confidence*n). Compare the
    / confidence to the rank fraction itself: 0.07*100 rounds above 7,
    / but 7%100 is exactly the requested confidence. No fixed epsilon.
    lower_rank:floor confidence*n;
    above:0<confidence-(lower_rank%n);
    idx:n-(lower_rank+above);
    neg sorted idx};

\d .
