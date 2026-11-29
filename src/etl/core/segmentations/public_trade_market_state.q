/ public_trade_market_state.q - the second shipped flow segmentation: public_trade_curve's trades, grouped by their curve AND the market they were made into (.qetl.segment, #3051).
/ .
/ The same entity (one trade), input, window, model and label as public_trade_curve, with six more features that describe the market at the
/ instant of the trade (src/etl/core/segment_market.q): the five-level book imbalance, the quoted spread in bps, the trade's price against the
/ microprice in bps, the realised volatility of the mid over the previous 30 seconds and 5 minutes, and the order flow imbalance over the previous
/ 10 seconds. public_trade_curve's config_id is its own and unchanged: this is a second segmentation, opt-in, and not a change to the first.
/ .
/ WHAT IT COSTS. It reads the market. A run gathers the books of each trade's (instrument; venue) over the longest reach of its features - five minutes
/ - once, and a trade that has no book no older than 10 seconds at its instant is set aside as incomplete. Run it over a source whose `segmentation`
/ is this (src/etl/sources/hdb_flow_segment.q); the live job takes it by its `segmentation` too, and subscribes to market_data when it does.
/ .
/ THE WEIGHTS count a market feature for what the other trade descriptors count (0.5), with the curve at 3: a segment is still above all a shape of
/ curve, and the market says what kind of moment it was made in. They are the starting point the first run shows, not a result: a weight is part of
/ the config_id, and a changed one is a new segmentation.
/ .
/ Declared with the core, like public_trade_curve: every .q file here registers one segmentation on load, and nothing else needs adding.

\d .

.qetl.segment.define[`public_trade_market_state;`entity`features`window`model`label`input`weights`fit_span`min_fit!(
    `trade;
    `markout_curve`size`aggressor`time_of_day`book_imbalance`spread_bps`microprice_gap`realised_vol_30s`realised_vol_5m`ofi_10s`venue`sym;
    `single;
    `name`params!(`kmeans;`k`seed!(2 3 4 5;7));
    `name`params!(`curve_shape;`noise_below`retain_min`revert_max!(0.5;0.8;0.5));
    `crypto_trade_markout;
    `markout_curve`size`aggressor`time_of_day`book_imbalance`spread_bps`microprice_gap`realised_vol_30s`realised_vol_5m`ofi_10s!3 0.5 0.5 0.5 0.5 0.5 0.5 0.5 0.5 0.5f;
    7D;
    30)];

\d .
