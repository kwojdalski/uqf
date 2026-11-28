/ public_trade_curve.q - the shipped flow segmentation: trades grouped by the shape of their markout curve (.qetl.segment, #3014).
/ .
/ ONE TRADE is the entity. Its features are the markout curve at every horizon the markouts carry (bps over a volatility estimate from the same
/ data), the size of the trade (log notional), its aggressor side and its time of day on a circle, with the venue and sym carried and never measured
/ (src/etl/core/segment_library.q says why). The model is k-means, k chosen by silhouette from 2 to 5 and recorded in the fitted model; each
/ segment is named by the shape of its centroid curve (informed, uninformed, fast_reverting, noise, mixed) at the thresholds below.
/ .
/ The input is the long markout layout of crypto_trade_markout (#3013): the markouts of PUBLIC trades, the market's flow, which is what a flow
/ segmentation is first applied to. crypto_markout - our own fills - has the same layout and is a second segmentation with another `input`, not a
/ change to this one: this one's config_id is its own.
/ .
/ WHERE IT LIVES. Declared with the core, like a reference variant (src/etl/core/variants): a source and a worker name it, and a source loads before
/ the declarations a transforms file would make. Every .q file here registers one segmentation on load, and nothing else needs adding.
/ .
/ WHAT EACH CHOICE IS FOR, because each is part of the config_id and a changed one is a new segmentation:
/   k 2..5, seed 7   flow worth segmenting has a handful of behaviours; the silhouette says how many this window supports
/   weights          the curve counts six times what size, aggressor and time of day do (3 against 0.5): flow is segmented above all by its
/                    curve, and with those three at full weight the spike and the noise flows merge into one segment on invented flow
/                    that has them apart - the silhouette then prefers two segments to three
/   noise_below 0.5  a centroid that never moves more than half the short-horizon dispersion is noise, not a pattern
/   retain 0.8/0.5   a curve that keeps four fifths of its peak to the last horizon has persisted; one that keeps less than half has reverted
/   fit_span 7D      the model is fitted on the week before the window it assigns
/   min_fit 30       and refuses to be fitted on fewer trades than that

\d .

.qetl.segment.define[`public_trade_curve;`entity`features`window`model`label`input`weights`fit_span`min_fit!(
    `trade;
    `markout_curve`size`aggressor`time_of_day`venue`sym;
    `single;
    `name`params!(`kmeans;`k`seed!(2 3 4 5;7));
    `name`params!(`curve_shape;`noise_below`retain_min`revert_max!(0.5;0.8;0.5));
    `crypto_trade_markout;
    `markout_curve`size`aggressor`time_of_day!3 0.5 0.5 0.5f;
    7D;
    30)];

\d .
