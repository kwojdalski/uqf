/ options.q - Garman-Kohlhagen pricing for European FX vanilla options.
/ .
/ s = spot, k = strike, rd = domestic (quote-currency) risk-free rate,
/ rf = foreign (base-currency) risk-free rate, sigma = volatility (decimal,
/ e.g. 0.10 = 10%), t = year fraction to expiry. Setting rf=0 reduces the
/ model to plain Black-Scholes. One t serves the volatility AND the forward and
/ discounting, so delivery is taken to be at expiry; gk_price_delivered prices
/ an option delivered a spot lag after expiry (#3154 QUANT-13), and
/ gk_delta/gamma/vega/vanna/volga_delivered and implied_vol_delivered are its
/ greeks and implied vol (#3564). Theta and rho are not given in the delivered
/ form: with two clocks (expiry and delivery) what they differentiate is a
/ decision nobody has made.
/ .
/ Requires stats.q (ncdf/npdf) and rates.q (df_cont) to be loaded first.

\d .

/ Private: (d1;d2) computed together so callers never duplicate the
/ underlying arithmetic (see src/foundation/stats.q for why that matters in q).
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @return (d1;d2)
/ @throws options: t must be >= 0 - when any year fraction is negative
/ @throws options: sigma must be >= 0 - when any volatility is negative: a
/   negative sigma priced the call as minus the put at +sigma
/ @eg .qf.px.d1_d2[1.10;1.12;0.045;0.02;0.10;0.75]  -> 0.05174784 -0.0348547
/ Zero variance (sigma*sqrt t = 0): d1 is +/-infinity off the forward, which
/ makes the price intrinsic. Exactly at the forward the numerator is 0 too,
/ and 0%0 would be null; the limit DFd*max(F-K,0) = 0 needs d1=0 there, so
/ d1=d2=0. Delta is then half the foreign discount factor (call; the put
/ is the call less it), vega and rho are 0, and gamma, vanna, volga and
/ theta keep the 0%0 / x%0 results they already give at t=0 off the forward.
/ @private
.qf.px.d1_d2:{[s;k;rd;rf;sigma;t]
    .qf.util.require_year_fraction[`options;t];
    / sigma enters d1 squared and as sigma*sqrt t: a negative one swapped the
    / signs of d1 and d2 and priced the call as minus the +sigma put. A null
    / is left to price null, as every other null input does.
    if[any (sigma<0)&not null sigma; '"options: sigma must be >= 0"];
    log_moneyness:log[s%k];
    variance_adj:0.5*sigma*sigma;
    drift_rate:(rd-rf)+variance_adj;
    drift_term:drift_rate*t;
    vol_sqrt_t:sigma*sqrt[t];
    numer:log_moneyness+drift_term;
    / At zero variance log(S/K) and the carry can cancel only approximately.
    / Compare K with the forward itself before choosing the half-delta limit.
    if[any vol_sqrt_t=0;
        at_forward:k=s*.qf.px.growth_cont[rd-rf;t];
        numer:?[(vol_sqrt_t=0)&at_forward;0f;numer]];
    d1v:?[(vol_sqrt_t=0)&numer=0;0f;numer%vol_sqrt_t];
    d2v:d1v-vol_sqrt_t;
    (d1v;d2v)};

/ The Garman-Kohlhagen d1 term.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @return the Garman-Kohlhagen d1 term
/ @eg .qf.px.d1[1.10;1.12;0.045;0.02;0.10;0.75]  -> 0.05174784
.qf.px.d1:{[s;k;rd;rf;sigma;t] first .qf.px.d1_d2[s;k;rd;rf;sigma;t]};

/ The Garman-Kohlhagen d2 term.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @return the Garman-Kohlhagen d2 term
/ @eg .qf.px.d2[1.10;1.12;0.045;0.02;0.10;0.75]  -> -0.0348547
.qf.px.d2:{[s;k;rd;rf;sigma;t] last .qf.px.d1_d2[s;k;rd;rf;sigma;t]};

/ European call premium, in domestic/quote currency per unit of base notional.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @return the call premium
/ @eg .qf.px.gk_call[1.10;1.12;0.045;0.02;0.10;0.75]  -> 0.03781082
.qf.px.gk_call:{[s;k;rd;rf;sigma;t]
    dd:.qf.px.d1_d2[s;k;rd;rf;sigma;t]; d1v:first dd; d2v:last dd;
    domestic_df:.qf.px.df_cont[rd;t]; foreign_df:.qf.px.df_cont[rf;t];
    call_leg1:s*foreign_df*.qf.math.ncdf[d1v];
    call_leg2:k*domestic_df*.qf.math.ncdf[d2v];
    call_leg1-call_leg2};

/ European put premium, in domestic/quote currency per unit of base notional.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @return the put premium
/ @eg .qf.px.gk_put[1.10;1.12;0.045;0.02;0.10;0.75]  -> 0.03701845
.qf.px.gk_put:{[s;k;rd;rf;sigma;t]
    dd:.qf.px.d1_d2[s;k;rd;rf;sigma;t]; d1v:first dd; d2v:last dd;
    domestic_df:.qf.px.df_cont[rd;t]; foreign_df:.qf.px.df_cont[rf;t];
    put_leg1:k*domestic_df*.qf.math.ncdf[neg d2v];
    put_leg2:s*foreign_df*.qf.math.ncdf[neg d1v];
    put_leg1-put_leg2};

/ Dispatch to gk_call/gk_put by an is_call boolean.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @param is_call 1b for a call, 0b for a put
/ @return the call or put premium
/ @eg .qf.px.gk_price[1.10;1.12;0.045;0.02;0.10;0.75;1b]  -> 0.03781082
/ ? not $: a vector of is_call flags prices calls and puts element by element.
.qf.px.gk_price:{[s;k;rd;rf;sigma;t;is_call] ?[is_call;.qf.px.gk_call[s;k;rd;rf;sigma;t];.qf.px.gk_put[s;k;rd;rf;sigma;t]]};

/ A premium whose expiry and delivery differ: the volatility runs to expiry
/ (t) and the forward and the discounting to delivery (t_delivery), a spot lag
/ after it. Every other GK function here takes one t for both, which is this
/ with t_delivery=t (#3154 QUANT-13). Priced as Black-76 on the delivery
/ forward F = S*DFf(t_delivery)/DFd(t_delivery):
/ DFd(t_delivery)*(F*N(d1) - K*N(d2)) for a call, d1 = (ln(F/K) + sigma^2*t/2)/(sigma*sqrt t).
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @param t_delivery year fraction to delivery, at or after expiry
/ @param is_call 1b for a call, 0b for a put
/ @return the call or put premium, paid at spot
/ @throws options: t_delivery must not be before t - when delivery is before
/   expiry (a null t_delivery is not: it prices null); and d1_d2's refusals of a negative t or sigma
/ @eg .qf.px.gk_price_delivered[1.10;1.12;0.045;0.02;0.10;0.75;0.75;1b]  -> 0.03781082
/ @eg .qf.px.gk_price_delivered[1.10;1.12;0.045;0.02;0.10;0.75;0.7556;1b]  -> 0.03788031
.qf.px.gk_price_delivered:{[s;k;rd;rf;sigma;t;t_delivery;is_call]
    f:.qf.px.delivery_forward[s;rd;rf;t;t_delivery];
    (f`dfd)*.qf.px.gk_price[f`fwd;k;0f;0f;sigma;t;is_call]};

/ Private: the delivery forward and the two delivery discount factors every
/ delivered form prices on: F = S*DFf(t_delivery)/DFd(t_delivery). The one
/ place t_delivery is checked.
/ @param s spot rate
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param t year fraction to expiry
/ @param t_delivery year fraction to delivery, at or after expiry
/ @return dict fwd, dfd (domestic), dff (foreign)
/ @throws options: t_delivery must not be before t - when delivery is before
/   expiry (a null t_delivery is not: it prices null)
/ @private
.qf.px.delivery_forward:{[s;rd;rf;t;t_delivery]
    .qf.util.require_year_fraction[`options;t_delivery];
    / a null delivery is a missing date and prices null, as every null input does; null sorts below every t
    if[any (t_delivery<t) and not null t_delivery; '"options: t_delivery must not be before t"];
    dfd:.qf.px.df_cont[rd;t_delivery];
    dff:.qf.px.df_cont[rf;t_delivery];
    `fwd`dfd`dff!(s*dff%dfd;dfd;dff)}

/ Delta of the delivered premium: dP/dS = DFf(t_delivery)*N(d1) for a call, on
/ the delivery forward. gk_delta with t_delivery=t.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @param t_delivery year fraction to delivery, at or after expiry
/ @param is_call 1b for a call, 0b for a put
/ @return the delta
/ @throws options: t_delivery must not be before t
/ @eg .qf.px.gk_delta_delivered[1.10;1.12;0.045;0.02;0.10;0.75;0.75;1b]  -> 0.512884
.qf.px.gk_delta_delivered:{[s;k;rd;rf;sigma;t;t_delivery;is_call]
    f:.qf.px.delivery_forward[s;rd;rf;t;t_delivery];
    (f`dff)*.qf.px.gk_delta[f`fwd;k;0f;0f;sigma;t;is_call]};

/ Gamma of the delivered premium: DFf(t_delivery)^2/DFd(t_delivery) times the
/ forward's Black gamma. gk_gamma with t_delivery=t.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @param t_delivery year fraction to delivery, at or after expiry
/ @return gamma
/ @throws options: t_delivery must not be before t
/ @eg .qf.px.gk_gamma_delivered[1.10;1.12;0.045;0.02;0.10;0.75;0.75]  -> 4.11994
.qf.px.gk_gamma_delivered:{[s;k;rd;rf;sigma;t;t_delivery]
    f:.qf.px.delivery_forward[s;rd;rf;t;t_delivery];
    scale:(f[`dff]*f`dff)%f`dfd;
    scale*.qf.px.gk_gamma[f`fwd;k;0f;0f;sigma;t]};

/ Vega of the delivered premium: DFd(t_delivery) times the forward's Black
/ vega. gk_vega with t_delivery=t.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @param t_delivery year fraction to delivery, at or after expiry
/ @return vega
/ @throws options: t_delivery must not be before t
/ @eg .qf.px.gk_vega_delivered[1.10;1.12;0.045;0.02;0.10;0.75;0.75]  -> 0.3738845
.qf.px.gk_vega_delivered:{[s;k;rd;rf;sigma;t;t_delivery]
    f:.qf.px.delivery_forward[s;rd;rf;t;t_delivery];
    (f`dfd)*.qf.px.gk_vega[f`fwd;k;0f;0f;sigma;t]};

/ Vanna of the delivered premium: DFf(t_delivery) times the forward's Black
/ vanna. gk_vanna with t_delivery=t.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @param t_delivery year fraction to delivery, at or after expiry
/ @return vanna
/ @throws options: t_delivery must not be before t
/ @eg .qf.px.gk_vanna_delivered[1.10;1.12;0.045;0.02;0.10;0.75;0.75]  -> 0.1367967
.qf.px.gk_vanna_delivered:{[s;k;rd;rf;sigma;t;t_delivery]
    f:.qf.px.delivery_forward[s;rd;rf;t;t_delivery];
    (f`dff)*.qf.px.gk_vanna[f`fwd;k;0f;0f;sigma;t]};

/ Volga of the delivered premium: DFd(t_delivery) times the forward's Black
/ volga. gk_volga with t_delivery=t.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @param t_delivery year fraction to delivery, at or after expiry
/ @return volga
/ @throws options: t_delivery must not be before t
/ @eg .qf.px.gk_volga_delivered[1.10;1.12;0.045;0.02;0.10;0.75;0.75]  -> -0.006743588
.qf.px.gk_volga_delivered:{[s;k;rd;rf;sigma;t;t_delivery]
    f:.qf.px.delivery_forward[s;rd;rf;t;t_delivery];
    (f`dfd)*.qf.px.gk_volga[f`fwd;k;0f;0f;sigma;t]};

/ Call delta: sensitivity of the premium to a change in spot.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @return the call delta, in (0, exp(-rf*t))
/ @eg .qf.px.gk_delta_call[1.10;1.12;0.045;0.02;0.10;0.75]  -> 0.512884
.qf.px.gk_delta_call:{[s;k;rd;rf;sigma;t]
    d1v:.qf.px.d1[s;k;rd;rf;sigma;t];
    foreign_df:.qf.px.df_cont[rf;t];
    foreign_df*.qf.math.ncdf[d1v]};

/ Put delta: sensitivity of the premium to a change in spot.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @return the put delta, in (-exp(-rf*t), 0)
/ @eg .qf.px.gk_delta_put[1.10;1.12;0.045;0.02;0.10;0.75]  -> -0.4722279
.qf.px.gk_delta_put:{[s;k;rd;rf;sigma;t]
    d1v:.qf.px.d1[s;k;rd;rf;sigma;t];
    foreign_df:.qf.px.df_cont[rf;t];
    / N(d1)-1 cancels a small but non-zero put delta in the far tail.
    neg foreign_df*.qf.math.ncdf[neg d1v]};

/ Delta: sensitivity of the premium to a change in spot.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @param is_call 1b for a call, 0b for a put
/ @return the call or put delta
/ @eg .qf.px.gk_delta[1.10;1.12;0.045;0.02;0.10;0.75;1b]  -> 0.512884
/ @eg .qf.px.gk_delta[1.10;1.12;0.045;0.02;0.10;0.75;0b]  -> -0.4722279
.qf.px.gk_delta:{[s;k;rd;rf;sigma;t;is_call] ?[is_call;.qf.px.gk_delta_call[s;k;rd;rf;sigma;t];.qf.px.gk_delta_put[s;k;rd;rf;sigma;t]]};

/ Gamma: sensitivity of delta to a change in spot. Identical for call and put.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @return gamma (always positive)
/ @eg .qf.px.gk_gamma[1.10;1.12;0.045;0.02;0.10;0.75]  -> 4.11994
.qf.px.gk_gamma:{[s;k;rd;rf;sigma;t]
    d1v:.qf.px.d1[s;k;rd;rf;sigma;t];
    foreign_df:.qf.px.df_cont[rf;t];
    numerator:foreign_df*.qf.math.npdf[d1v];
    denominator:s*sigma*sqrt[t];
    numerator%denominator};

/ Vega: sensitivity of the premium to a 1.00 (100%) change in vol.
/ Identical for call and put; divide by 100 for the usual "per vol point"
/ desk convention.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @return vega (always positive)
/ @eg .qf.px.gk_vega[1.10;1.12;0.045;0.02;0.10;0.75]  -> 0.3738845
.qf.px.gk_vega:{[s;k;rd;rf;sigma;t]
    d1v:.qf.px.d1[s;k;rd;rf;sigma;t];
    foreign_df:.qf.px.df_cont[rf;t];
    s*foreign_df*.qf.math.npdf[d1v]*sqrt[t]};

/ Vanna: sensitivity of delta to vol, equivalently of vega to spot
/ (d2V/dS dsigma). Identical for call and put, like gamma and vega - it is a
/ second cross-derivative of the premium and carries no option-type term.
/ Drives risk-reversal hedging, and is one of the two inputs the vanna-volga
/ method needs alongside volga.
/ .
/ Sign: opposite to d2, since vanna is -df*npdf[d1]*d2/sigma and both the
/ discount factor and the density are positive. d2 changes sign at the strike
/ F*exp(-sigma^2*t/2), a little BELOW the forward F, not at the forward: so
/ vanna is negative for strikes below that and positive above it - including
/ the strikes just under the forward, such as 1.12 against a forward of
/ 1.1208 in the example below.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @return vanna
/ @eg .qf.px.gk_vanna[1.10;1.12;0.045;0.02;0.10;0.75]  -> 0.1367967
.qf.px.gk_vanna:{[s;k;rd;rf;sigma;t]
    d1v:.qf.px.d1[s;k;rd;rf;sigma;t];
    d2v:.qf.px.d2[s;k;rd;rf;sigma;t];
    foreign_df:.qf.px.df_cont[rf;t];
    density:foreign_df*.qf.math.npdf[d1v];
    neg density*d2v%sigma};

/ Volga (vomma): sensitivity of vega to vol (d2V/dsigma2). Identical for
/ call and put. Drives butterfly hedging, and is the second vanna-volga
/ input.
/ .
/ Sign follows d1*d2: negative only in the narrow band where d1 and d2
/ straddle zero (close to the vol-maximising strike), positive on both wings.
/ Verified across k=1.00..1.40 at s=1.10: negative at k=1.12 alone, positive
/ either side. That is why a butterfly, long the wings, is long volga.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @return volga
/ @eg .qf.px.gk_volga[1.10;1.12;0.045;0.02;0.10;0.75]  -> -0.006743588
.qf.px.gk_volga:{[s;k;rd;rf;sigma;t]
    d1v:.qf.px.d1[s;k;rd;rf;sigma;t];
    d2v:.qf.px.d2[s;k;rd;rf;sigma;t];
    vega:.qf.px.gk_vega[s;k;rd;rf;sigma;t];
    vega*(d1v*d2v)%sigma};

/ Call theta: time decay per year (-dV/dT); divide by 365 for a
/ per-calendar-day figure.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @return the call's theta
/ @eg .qf.px.gk_theta_call[1.10;1.12;0.045;0.02;0.10;0.75]  -> -0.03732846
.qf.px.gk_theta_call:{[s;k;rd;rf;sigma;t]
    dd:.qf.px.d1_d2[s;k;rd;rf;sigma;t]; d1v:first dd; d2v:last dd;
    domestic_df:.qf.px.df_cont[rd;t]; foreign_df:.qf.px.df_cont[rf;t];
    decay_term:(s*foreign_df*.qf.math.npdf[d1v]*sigma)%(2*sqrt[t]);
    drift_term:(rf*s*foreign_df*.qf.math.ncdf[d1v])-(rd*k*domestic_df*.qf.math.ncdf[d2v]);
    drift_term-decay_term};

/ Put theta: time decay per year (-dV/dT); divide by 365 for a
/ per-calendar-day figure.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @return the put's theta
/ @eg .qf.px.gk_theta_put[1.10;1.12;0.045;0.02;0.10;0.75]  -> -0.01027354
.qf.px.gk_theta_put:{[s;k;rd;rf;sigma;t]
    dd:.qf.px.d1_d2[s;k;rd;rf;sigma;t]; d1v:first dd; d2v:last dd;
    domestic_df:.qf.px.df_cont[rd;t]; foreign_df:.qf.px.df_cont[rf;t];
    decay_term:(s*foreign_df*.qf.math.npdf[d1v]*sigma)%(2*sqrt[t]);
    drift_term:(rd*k*domestic_df*.qf.math.ncdf[neg d2v])-(rf*s*foreign_df*.qf.math.ncdf[neg d1v]);
    drift_term-decay_term};

/ Theta: time decay per year (-dV/dT); divide by 365 for a per-calendar-day figure.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @param is_call 1b for a call, 0b for a put
/ @return the call or put theta
/ @eg .qf.px.gk_theta[1.10;1.12;0.045;0.02;0.10;0.75;1b]  -> -0.03732846
/ @eg .qf.px.gk_theta[1.10;1.12;0.045;0.02;0.10;0.75;0b]  -> -0.01027354
.qf.px.gk_theta:{[s;k;rd;rf;sigma;t;is_call] ?[is_call;.qf.px.gk_theta_call[s;k;rd;rf;sigma;t];.qf.px.gk_theta_put[s;k;rd;rf;sigma;t]]};

/ Call rho: sensitivity to the domestic rate rd.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @return the call's rho
/ @eg .qf.px.gk_rho_call[1.10;1.12;0.045;0.02;0.10;0.75]  -> 0.3947712
.qf.px.gk_rho_call:{[s;k;rd;rf;sigma;t]
    d2v:.qf.px.d2[s;k;rd;rf;sigma;t];
    domestic_df:.qf.px.df_cont[rd;t];
    k*t*domestic_df*.qf.math.ncdf[d2v]};

/ Put rho: sensitivity to the domestic rate rd.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @return the put's rho
/ @eg .qf.px.gk_rho_put[1.10;1.12;0.045;0.02;0.10;0.75]  -> -0.4173519
.qf.px.gk_rho_put:{[s;k;rd;rf;sigma;t]
    d2v:.qf.px.d2[s;k;rd;rf;sigma;t];
    domestic_df:.qf.px.df_cont[rd;t];
    neg (k*t*domestic_df*.qf.math.ncdf[neg d2v])};

/ Rho: sensitivity to the domestic rate rd.
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param sigma volatility, decimal (0.10 = 10%)
/ @param t year fraction to expiry
/ @param is_call 1b for a call, 0b for a put
/ @return the call or put rho
/ @eg .qf.px.gk_rho[1.10;1.12;0.045;0.02;0.10;0.75;1b]  -> 0.3947712
/ @eg .qf.px.gk_rho[1.10;1.12;0.045;0.02;0.10;0.75;0b]  -> -0.4173519
.qf.px.gk_rho:{[s;k;rd;rf;sigma;t;is_call] ?[is_call;.qf.px.gk_rho_call[s;k;rd;rf;sigma;t];.qf.px.gk_rho_put[s;k;rd;rf;sigma;t]]};

/ Configurable search bracket/iteration cap for bisect_vol's fallback
/ search - lo/hi should stay well outside any real-world vol (0.001% to
/ 500%), wide enough that gk_price[lo] < price < gk_price[hi] always
/ holds for a genuine premium. max_iter=200 over that bracket already
/ gets sigma's precision down to (hi-lo)/2^200, far past float64 - the
/ cap exists to bound worst-case work, not because convergence is in
/ doubt. Override before calling if a narrower/wider bracket fits your
/ instrument universe better, e.g. .qf.px.BISECT_VOL_HI:2.0.
.qf.px.BISECT_VOL_LO:0.00001;
.qf.px.BISECT_VOL_HI:5.0;
.qf.px.BISECT_VOL_MAX_ITER:200;

/ Private: bisection search used as a robust fallback for implied_vol when
/ Newton-Raphson stalls (vega ~ 0). gk_price is monotone increasing in
/ sigma, so bisection over a wide bracket always converges.
/ @param price observed option premium
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param t year fraction to expiry
/ @param is_call 1b for a call, 0b for a put
/ @return sigma such that gk_price[...;sigma;...;is_call] ~ price
/ @eg .qf.px.bisect_vol[0.03781082;1.10;1.12;0.045;0.02;0.75;1b]  -> 0.09999999
/   (0.1 to the eye. The residual is the bisection's own stopping point - the
/   bracket BISECT_VOL_LO/HI halved BISECT_VOL_MAX_ITER times - rather than
/   a property of the option)
/ @private
.qf.px.bisect_vol:{[price;s;k;rd;rf;t;is_call]
    .qf.px.require_iv_settings[];
    lo:.qf.px.BISECT_VOL_LO; hi:.qf.px.BISECT_VOL_HI;
    / A price no volatility in [lo;hi] produces - below intrinsic, or above
    / the price at hi - has no implied vol: null, not the nearer bound.
    p_lo:.qf.px.gk_price[s;k;rd;rf;lo;t;is_call];
    p_hi:.qf.px.gk_price[s;k;rd;rf;hi;t;is_call];
    if[(price<p_lo) or price>p_hi; :0n];
    / Nor does a price every vol in the bracket gives - at expiry, intrinsic
    / at any vol: that returned the bracket's midpoint walk, 5 (#2555).
    / Relative to the quote, as in Newton's test, so changing currency
    / units cannot turn a priced interval into a flat one.
    if[p_hi=p_lo; :0n];
    if[(p_hi-p_lo)<.qf.px.IMPLIED_VOL_PRICE_TOL*1&price; :0n];
    i:0;
    while[i<.qf.px.BISECT_VOL_MAX_ITER;
        mid:0.5*(lo+hi);
        mid_price:.qf.px.gk_price[s;k;rd;rf;mid;t;is_call];
        $[mid_price>price;hi:mid;lo:mid];
        i+:1];
    0.5*(lo+hi)};

/ Configurable Newton-Raphson tuning for implied_vol - a 20% initial
/ guess is a reasonable central starting point across FX vol regimes;
/ price_tol/max_iter bound how precisely/how long NR is allowed to
/ chase convergence before accepting whatever it has; vega_floor is the
/ point below which NR's sigma step (diff%vega) would blow up, so it
/ hands off to bisect_vol instead; sigma_floor keeps a single NR step
/ from driving sigma negative or to exactly 0 (where vega is itself 0).
/ Override before calling if your instruments need tighter/looser
/ convergence, e.g. .qf.px.IMPLIED_VOL_PRICE_TOL:1e-6 for faster, coarser fits.
.qf.px.IMPLIED_VOL_INITIAL_SIGMA:0.20;
.qf.px.IMPLIED_VOL_MAX_ITER:100;
.qf.px.IMPLIED_VOL_PRICE_TOL:1e-10;
.qf.px.IMPLIED_VOL_VEGA_FLOOR:1e-12;
.qf.px.IMPLIED_VOL_SIGMA_FLOOR:0.0001;

/ Every implied-vol setting there is. require_iv_settings refuses any other
/ .qf.px.IMPLIED_VOL_* or BISECT_VOL_* name, so a typo is not silently ignored.
.qf.px.iv_settings:`IMPLIED_VOL_INITIAL_SIGMA`IMPLIED_VOL_MAX_ITER`IMPLIED_VOL_PRICE_TOL`IMPLIED_VOL_VEGA_FLOOR`IMPLIED_VOL_SIGMA_FLOOR`BISECT_VOL_LO`BISECT_VOL_HI`BISECT_VOL_MAX_ITER

/ Private: refuse the implied-vol settings as they stand, before a search reads
/ them. They are globals a caller overrides (#3154 QUANT-11): a misspelt one
/ (.qf.px.IMPLIED_VOL_PRICETOL) used to be ignored, and a zero tolerance, a
/ fractional iteration cap or a bracket with LO above HI searched quietly wrong.
/ @return 1b when every setting is a positive finite number, both iteration caps
/   are whole, and BISECT_VOL_LO is below BISECT_VOL_HI
/ @throws implied_vol: unknown setting - naming each misspelt global, and the
/   known ones; implied_vol: .qf.px.<name> must be ... - naming the first bad value
/ @private
.qf.px.require_iv_settings:{[]
    / The namespace's names, spelt as a string so the module graph does not read
    / a reference to the whole of .qf.px as an edge to every file in it.
    names:key `$".qf.px";
    odd:(names where (names like "IMPLIED_VOL_*") or names like "BISECT_VOL_*") except .qf.px.iv_settings;
    if[count odd;
        '"implied_vol: unknown setting ",(", " sv ".qf.px.",/:string odd)," - the settings are ",", " sv string .qf.px.iv_settings];
    vals:(.qf.px.IMPLIED_VOL_INITIAL_SIGMA;.qf.px.IMPLIED_VOL_MAX_ITER;.qf.px.IMPLIED_VOL_PRICE_TOL;
        .qf.px.IMPLIED_VOL_VEGA_FLOOR;.qf.px.IMPLIED_VOL_SIGMA_FLOOR;.qf.px.BISECT_VOL_LO;.qf.px.BISECT_VOL_HI;
        .qf.px.BISECT_VOL_MAX_ITER);
    bad:.qf.px.iv_settings where not {[v] (type[v] in -5 -6 -7 -8 -9h) and (v>0) and v<0w} each vals;
    if[count bad; '"implied_vol: .qf.px.",string[first bad]," must be a positive finite number"];
    bad:`IMPLIED_VOL_MAX_ITER`BISECT_VOL_MAX_ITER where not .qf.util.is_whole[;1] each (.qf.px.IMPLIED_VOL_MAX_ITER;.qf.px.BISECT_VOL_MAX_ITER);
    if[count bad; '"implied_vol: .qf.px.",string[first bad]," must be a whole number of iterations"];
    if[not .qf.px.BISECT_VOL_LO<.qf.px.BISECT_VOL_HI; '"implied_vol: .qf.px.BISECT_VOL_LO must be below .qf.px.BISECT_VOL_HI"];
    1b}

/ Implied volatility via Newton-Raphson (vega as derivative), falling back
/ to bisection if vega collapses. An in-the-money premium is solved as the
/ out-of-the-money option on the other side of put-call parity, so the vol is
/ fitted to the time value rather than lost under the intrinsic value.
/ @param price observed option premium
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param t year fraction to expiry
/ @param is_call 1b for a call, 0b for a put
/ @return sigma such that gk_price[...;sigma;...;is_call] ~ price - null
/   where none does, including for any null input
/ @throws the settings' refusal (require_iv_settings) when a .qf.px.IMPLIED_VOL_*
/   or BISECT_VOL_* global is misspelt or out of range
/ @eg .qf.px.implied_vol[.qf.px.gk_call[1.10;1.12;0.045;0.02;0.12;0.75];1.10;1.12;0.045;0.02;0.75;1b]  -> 0.12
/ @eg .qf.px.implied_vol[0n;1.10;1.12;0.045;0.02;0.75;1b]  -> 0n
/ @eg .qf.px.implied_vol[0f;1.10;1.60;0.045;0.02;0.25;1b]  -> 0n
/ @eg .qf.px.implied_vol[.qf.px.gk_call[1.10;0.90;0.045;0.02;0.10;0.25];1.10;0.90;0.045;0.02;0.25;1b]  -> 0.1
.qf.px.implied_vol:{[price;s;k;rd;rf;t;is_call]
    / A null diff passes the convergence test below (0n<tol is true in q),
    / which returned the initial guess as a vol for a missing quote (#2385).
    .qf.util.require_year_fraction[`implied_vol;t]; .qf.px.require_iv_settings[];
    if[any null (price;s;k;rd;rf;t); :0n];
    / At or past expiry the premium is intrinsic whatever the vol, so no vol
    / is implied - the first iteration matched and returned the guess (#2555).
    if[t<=0; :0n];
    / Solve on the out-of-the-money side. An in-the-money premium is mostly
    / intrinsic, and the tolerance below is relative to the premium, not to
    / the time value that carries the vol: a 0.30 call holding 1e-13 of time
    / value matched at a vol of 0.11 for one priced at 0.05 (#3201). Put-call
    / parity, C - P = S*DFf - K*DFd, turns the premium into the other option's,
    / whose whole premium is time value. The call is in the money when that
    / parity value is positive (the forward above the strike), the put when it
    / is negative.
    spot_pv:s*.qf.px.df_cont[rf;t];
    strike_pv:k*.qf.px.df_cont[rd;t];
    / No finite volatility reaches this upper bound, even if Newton's
    / price tolerance would accept a very large sigma.
    if[price>=$[is_call;spot_pv;strike_pv]; :0n];
    parity:spot_pv-strike_pv;
    if[$[is_call; parity>0; parity<0];
        otm:$[is_call; price-parity; price+parity];
        / Time value under 1e-13 of the premium is below what a float premium
        / resolves - the difference of two nearly equal numbers is rounding,
        / not a price - so no vol is implied rather than one fitted to noise.
        if[otm<price*1e-13; :0n];
        price:otm;
        is_call:not is_call];
    / Nor does a premium of zero or less: a positive vol prices every option
    / above zero, so the search walked to whatever vol the price had flushed to
    / 0 at - 8.8% for a deep out-of-the-money call (#3154).
    if[price<=0; :0n];
    / Relative below a premium of 1: an absolute 1e-10 accepted the 0.20
    / guess for a 9e-11 premium that 0.40 prices (#2555).
    tol:.qf.px.IMPLIED_VOL_PRICE_TOL*1&price;
    sigma:.qf.px.IMPLIED_VOL_INITIAL_SIGMA;
    i:0;
    while[i<.qf.px.IMPLIED_VOL_MAX_ITER;
        diff:.qf.px.gk_price[s;k;rd;rf;sigma;t;is_call]-price;
        if[(abs diff)<tol; :sigma];
        vega_val:.qf.px.gk_vega[s;k;rd;rf;sigma;t];
        if[vega_val<.qf.px.IMPLIED_VOL_VEGA_FLOOR; :.qf.px.bisect_vol[price;s;k;rd;rf;t;is_call]];
        sigma:.qf.px.IMPLIED_VOL_SIGMA_FLOOR|sigma-(diff%vega_val);
        i+:1];
    .qf.px.bisect_vol[price;s;k;rd;rf;t;is_call]};


/ Implied volatility of a delivered premium: the premium divided by
/ DFd(t_delivery) is a zero-rate Black price on the delivery forward, so
/ implied_vol solves it there, with its in-the-money handling, settings and
/ bisection fallback. implied_vol with t_delivery=t.
/ @param price observed option premium, paid at spot
/ @param s spot rate
/ @param k strike
/ @param rd domestic (quote currency) decimal annual rate
/ @param rf foreign (base currency) decimal annual rate
/ @param t year fraction to expiry
/ @param t_delivery year fraction to delivery, at or after expiry
/ @param is_call 1b for a call, 0b for a put
/ @return sigma such that gk_price_delivered[...;sigma;...] ~ price - null where none does
/ @throws options: t_delivery must not be before t; implied_vol's refusals
/ @eg .qf.px.implied_vol_delivered[.qf.px.gk_price_delivered[1.10;1.12;0.045;0.02;0.12;0.75;0.7556;1b];1.10;1.12;0.045;0.02;0.75;0.7556;1b]  -> 0.12
.qf.px.implied_vol_delivered:{[price;s;k;rd;rf;t;t_delivery;is_call]
    f:.qf.px.delivery_forward[s;rd;rf;t;t_delivery];
    .qf.px.implied_vol[price%f`dfd;f`fwd;k;0f;0f;t;is_call]}

\d .
