/ segment_library.q - the entities, features, windows, models and labels flow segmentation is built from (.qetl.segment, #3014).
/ .
/ Registered here, declared in segment_registry.q's terms. Every function is pure: the trades it reads are its arguments.
/ .
/ THE TRADE TABLE the features read has one row per trade and the columns venue, fill_id, sym, source_time, side, size, price,
/ notional (size x price) and bps - the trade's markout at each horizon of the grid, a float vector in basis points (segment_run.q
/ builds it from the long markout layout). `ctx` is the grid (the horizons), grp (each trade's entity, 0..m-1), m (the entity
/ count) and as_of.
/ .
/ ENTITIES    trade (one trade), venue, sym (many trades each)
/ FEATURES    markout_curve  the curve at EVERY horizon present, in bps divided by a volatility estimate from the same data
/             size           log notional
/             aggressor      the trade's side, +1 or -1
/             time_of_day    the time of day on a circle (sin and cos, so 23:59 is next to 00:01)
/             venue, sym     where it happened and what it was - DESCRIBE, never measured (see below)
/             burstiness     how clustered the entity's trades are in time; needs an entity of many trades
/ WINDOWS     single, trailing[span], exp_decay[halflife]
/ MODELS      tiers[column, edges] by rule; kmeans[k, seed] by fit, k chosen by silhouette when given several
/ LABELS      curve_shape[noise_below, retain_min, revert_max] from the centroid's curve; named[names] declared
/ .
/ WHY VENUE IS NOT MEASURED. One-hot, it adds a dimension per venue that jumps between 0 and 1: Euclidean k-means then clusters by
/ venue first and by behaviour second, which is the opposite of what a segment is for. Where a venue's flow behaves differently the
/ curve already shows it, and a venue segment is `venue` as an ENTITY. It stays a describing feature, so a segment's venue mix is
/ reported and the key carries it, never the distance.
/ .
/ WHY THE CURVE'S COLUMNS SHARE ONE SCALE. Standardising each horizon on its own would blow a quiet short horizon up to the size of a
/ loud long one and flatten the curve's shape, which is what a segment is made of. The curve's columns are one pooled quantity
/ (.qf.math.zscore_fit's pool) and keep their relative size.

\d .

/ Entities: the key columns of the trade table that identify one, and whether it is made of many trades.
.qetl.segment.add_entity[`trade;`keys`many`revision!(`venue`sym`fill_id;0b;1)];
.qetl.segment.add_entity[`venue;`keys`many`revision!(enlist `venue;1b;1)];
.qetl.segment.add_entity[`sym;`keys`many`revision!(enlist `sym;1b;1)];

/ The name of the column holding a horizon's curve value: in whole milliseconds, and in microseconds (or nanoseconds)
/ for a horizon that is not a whole number of them. Rounding a sub-millisecond horizon to milliseconds gave two
/ horizons one column (1.5ms and 2ms were both curve_2ms), and which ones collided differed between interpreters,
/ since `long$ rounds 2.5 to 3 on KDB-X and to 2 on PeachQ (#3265).
/ @param horizon a horizon, a timespan
/ @return the column name: curve_<milliseconds>ms, else curve_<microseconds>us, else curve_<nanoseconds>ns
/ @eg .qetl.segment.curve_column 0D00:00:10  ->  `curve_10000ms
/ @eg .qetl.segment.curve_column 0D00:00:00.0025  ->  `curve_2500us
.qetl.segment.curve_column:{[horizon]
    ns:`long$horizon;
    $[0=ns mod 1000000; `$"curve_",(string ns div 1000000),"ms";
      0=ns mod 1000; `$"curve_",(string ns div 1000),"us";
      `$"curve_",(string ns),"ns"]}

/ The spread of a set of markouts: the robust standard deviation, and the plain standard deviation only where the median absolute deviation is zero.
/ More than half of a short horizon's markouts are often exactly zero (the mid has not moved), which makes the MAD zero though the markouts plainly
/ spread; a figure of zero would then be replaced by 1 and the curve would stay in raw bps, losing the scale invariance the division is for. The
/ fallback is used ONLY then, so the robust estimator stays the default and a few wild markouts still do not set the scale of an ordinary set.
/ @param x a float vector with no nulls
/ @return the robust standard deviation; its standard deviation when that is zero; null for no observations, and zero for a set that does not vary
/ @eg .qetl.segment.spread (60#0f),(20#5f),20#-5f  ->  3.162278
.qetl.segment.spread:{[x]
    m:.qf.math.robust_std x;
    $[(null m) or m<=0f; $[(1<count x) and .qf.math.is_constant x; 0f; dev x]; m]}

/ The volatility each trade's curve is divided by: the robust standard deviation of the first horizon's markout across the sym's trades,
/ shrunk toward the market's by the sym's sample size, so a sym with few trades borrows from the market. A figure that is zero or unknown
/ falls back to the market's BEFORE it is shrunk (a sym whose own spread is zero is the market's, not a sliver of it), and the market's to
/ 1 (the curve then stays in bps). A trade with no first-horizon markout (null: not in yet, or unpriced) is no observation: it is in neither
/ the spread nor the sample size, and is divided by its sym's figure like every other. Where the median absolute deviation is zero (most markouts
/ at a short horizon are exactly 0) the standard deviation stands in for it, so the figure is not 1 for a set that plainly spreads (.qetl.segment.spread).
/ @param sym each trade's sym
/ @param first_bps each trade's markout at the shortest horizon, in bps
/ @param strength the prior's strength, in trades
/ @return a float per trade
/ @eg .qetl.segment.volatility[`a`a`a`b`b`b;1 2 3 10 20 30f;0f]  ->  1.4826 1.4826 1.4826 14.826 14.826 14.826
.qetl.segment.volatility:{[sym;first_bps;strength] .qetl.segment.volatility_anchored[sym;first_bps;strength;0n]}

/ The market's volatility of a set of trades: the spread (.qetl.segment.spread) of their first-horizon markouts, those that are priced. What a model stores
/ as `vol_anchor`, and what a sym with no spread of its own is given.
/ @param first_bps each trade's markout at the shortest horizon, in bps; null where it is not priced
/ @return the figure, null where there are no priced trades or they have no spread
/ @eg .qetl.segment.market_volatility 1 2 3 4 100 0n  ->  1.4826
.qetl.segment.market_volatility:{[first_bps]
    m:.qetl.segment.spread first_bps where not null first_bps;
    $[(null m) or m<=0f; 0n; m]}

/ volatility, with the market's figure given: what a window of few trades is shrunk toward, in place of the spread of its own few trades.
/ A model stores the market's figure of the window it was fitted on (`vol_anchor`), and the window it assigns leans on that, so a trade's
/ coordinates do not depend on how many other trades share its window.
/ @param sym each trade's sym
/ @param first_bps each trade's markout at the shortest horizon, in bps
/ @param strength the prior's strength, in trades
/ @param anchor the market's volatility to shrink toward; null for the market of these very trades
/ @return a float per trade
/ @eg .qetl.segment.volatility_anchored[`a`a;0 0f;0f;2f]  ->  2 2f
.qetl.segment.volatility_anchored:{[sym;first_bps;strength;anchor]
    ok:not null first_bps;
    own_market:.qetl.segment.market_volatility first_bps;
    market:$[(not null anchor) and anchor>0f; anchor; not null own_market; own_market; 1f];
    g:group sym;
    ks:key g;
    seen:{[ok;i] i where ok i}[ok] each value g;
    n:count each seen;
    own:{[b;i] .qetl.segment.spread b i}[first_bps] each seen;
    own:?[(null own) or own<=0f; market; own];
    shrunk:.qf.math.shrink[n;strength;own;market];
    shrunk:?[shrunk>0f;shrunk;market];
    shrunk ks?sym}

.qetl.segment.add_feature[`markout_curve;`needs`defaults`role`level`many`revision`check`fn!(
    `sym`bps;enlist[`vol_shrink]!enlist 20f;`distance;`trade;0b;1;
    {[p] $[0f>p`vol_shrink; "vol_shrink must be zero or more"; ""]};
    {[t;ctx;p]
        / a model's stored market volatility, when the window is assigned by one (null where the window is fitted, or a live ctx has none)
        anchor:$[`anchor in key ctx; ctx`anchor; 0n];
        vol:.qetl.segment.volatility_anchored[t`sym;first each t`bps;p`vol_shrink;anchor];
        by_horizon:flip t`bps;
        cols_:.qetl.segment.curve_column each ctx`grid;
        if[not (count cols_)=count distinct cols_; '"markout_curve: two horizons of the grid are within a millisecond of each other"];
        flip cols_!{[v;b] b%v}[vol] each by_horizon})];

.qetl.segment.add_feature[`size;`needs`defaults`role`level`many`revision`check`fn!(
    enlist `notional;(`symbol$())!();`distance;`trade;0b;1;(::);
    {[t;ctx;p] ([] size_log:log t`notional)})]; / noqa: QF016 a feature's fixed signature

.qetl.segment.add_feature[`aggressor;`needs`defaults`role`level`many`revision`check`fn!(
    enlist `side;(`symbol$())!();`distance;`trade;0b;1;(::);
    {[t;ctx;p] ([] aggressor:"f"$t`side)})]; / noqa: QF016 a feature's fixed signature

.qetl.segment.add_feature[`time_of_day;`needs`defaults`role`level`many`revision`check`fn!(
    enlist `source_time;(`symbol$())!();`distance;`trade;0b;1;(::);
    {[t;ctx;p] / noqa: QF016 a feature's fixed signature
        day:86400000000000;
        frac:((`long$t`source_time) mod day)%`float$day;
        angle:2f*.qf.math.PI*frac;
        ([] tod_sin:sin angle; tod_cos:cos angle)})];

.qetl.segment.add_feature[`venue;`needs`defaults`role`level`many`revision`check`fn!(
    enlist `venue;(`symbol$())!();`describe;`trade;0b;1;(::);
    {[t;ctx;p] ([] venue:t`venue)})]; / noqa: QF016 a feature's fixed signature

.qetl.segment.add_feature[`sym;`needs`defaults`role`level`many`revision`check`fn!(
    enlist `sym;(`symbol$())!();`describe;`trade;0b;1;(::);
    {[t;ctx;p] ([] sym:t`sym)})]; / noqa: QF016 a feature's fixed signature

.qetl.segment.add_feature[`burstiness;`needs`defaults`role`level`many`revision`check`fn!(
    enlist `source_time;(`symbol$())!();`distance;`entity;1b;1;(::);
    {[t;ctx;p] / noqa: QF016 a feature's fixed signature
        / the window's weights are not the entity's: a trade outside the window (weight 0) is not one of its arrivals
        inwin:$[`inwin in key ctx; ctx`inwin; (count t)#1b];
        idx:value group ctx`grp;
        gaps:{[ts;w;i] (1_deltas `float$asc ts i where w i)%1e9}[t`source_time;inwin] each idx;
        b:.qf.math.burstiness each gaps;
        / an entity with too few trades to have gaps is no evidence either way: it takes the population's burstiness
        ([] burstiness:(avg b)^b)})];

/ Windows: the weight of a trade by how long before the as-of instant it was made. A one-trade entity has the single window.
/ The reach is the history the segmentation's fit_span must cover: the whole span, and for a decay, which never ends, one half-life.
.qetl.segment.add_window[`single;`many`defaults`revision`check`fn!(0b;(`symbol$())!();1;(::);{[age;p] (count age)#1f})]; / noqa: QF016 a window's fixed signature

.qetl.segment.add_window[`trailing;`many`defaults`revision`check`fn`reach!(
    1b;enlist[`span]!enlist 1D;1;
    {[p] $[p[`span]>0D; ""; "span must be a positive timespan"]};
    {[age;p] `float$(age>=0D) and age<=p`span};
    {[p] p`span})];

.qetl.segment.add_window[`exp_decay;`many`defaults`revision`check`fn`reach!(
    1b;enlist[`halflife]!enlist 1D;1;
    {[p] $[p[`halflife]>0D; ""; "halflife must be a positive timespan"]};
    {[age;p] (`float$age>=0D)*0.5 xexp (`float$age)%`float$p`halflife};
    {[p] p`halflife})];

/ Models.
/ .
/ tiers[column; edges; softness]: by rule. The model's one column is cut at the ascending edges: a value below the first edge is
/ segment 0, and one at or above edge i is segment i+1, each half-open as everything here is. It fits nothing. A tier's margin is how
/ far the value is from the nearest edge, in the column's own units, and its confidence is margin / (margin + softness), so a value
/ one softness from an edge is 0.5 sure. A tier has no centroid, so distance is null.
.qetl.segment.add_model[`tiers;`defaults`revision`centroids`needs_ml`check`segments`rows`fit`assign!(
    `column`edges`softness!(`;`float$();1f);1;0b;0b;
    {[p]
        $[null p`column; "column must name the feature column to cut";
          0>type p`edges; "edges must be a list of thresholds, not a single value";
          0=count p`edges; "edges must hold at least one threshold";
          any null p`edges; "edges must not hold a null";
          not (p`edges)~asc distinct p`edges; "edges must be ascending and distinct";
          not (p[`softness]>0f) and p[`softness]<0w; "softness must be positive and finite";
          ""]};
    {[p] 1+count p`edges};
    {[p] 1};
    {[ctx;p]
        if[not (p`column) in ctx`columns; '"tiers: column ",string[p`column]," is not one of the model's columns ",", " sv string ctx`columns];
        `k`centroids`column`edges`softness!(1+count p`edges;();p`column;p`edges;p`softness)};
    {[model;ctx]
        v:(ctx`raw)(ctx`columns)?model`column;
        e:model`edges;
        margin:{[e;x] min abs x-e}[e] each v;
        ([] segment:1+e bin v; distance:(count v)#0n; margin:margin; confidence:margin%(margin+model`softness))}
    )];

/ The least a k-means fit needs: one more entity than the largest k asked of it.
/ @param p the model's params
/ @return the entity count
/ @eg .qetl.segment.kmeans_rows `k`seed`max_silhouette!(2 3 4;7;2000)  ->  5
.qetl.segment.kmeans_rows:{[p] 1+max (),p`k}

/ How many starts one k gets: k-means++ can start two centroids in one cluster and settle there, and the silhouette then holds a good k to be a poor
/ one (three well-separated behaviours came out as two segments for a quarter of the draws, #3531). The best of these starts is the fit.
.qetl.segment.kmeans_starts:8

/ One k-means start, and how well it separates: the centroids (k vectors) and the mean silhouette of a sample of its entities. A point alone in
/ its cluster scores 0, as Rousseeuw defines it and sklearn does: lib/ml leaves it null, which `avg` would skip, and a k that split one outlier
/ off would gain silhouette for free.
/ @param x the standardised, weighted matrix: d vectors
/ @param cap the most entities the silhouette is computed over (it is quadratic); the sample is every n-th
/ @param k the number of segments asked
/ @return the list (k; centroids; silhouette), k being the number of centroids the fit came to
/ @throws error when lib/ml is absent
/ @eg first .qetl.segment.kmeans_start[(1 1.1 9 9.1f;1 1.2 9 9.2f);100;2]  ->  2
.qetl.segment.kmeans_start:{[x;cap;k]
    .qetl.segment.ml.require `kmeans;
    r:.ml.clust.kmeans.fit[x;`e2dist;k;::];
    info:r`modelInfo;
    n:count first x;
    step:ceiling n%cap;
    pick:(til n) where 0=(til n) mod step;
    clust:(info`clust) pick;
    sil:$[2>count distinct clust; -1f; avg 0f^.ml.clust.silhouette[x[;pick];`edist;clust;0b]];
    (count info`repPts;info`repPts;sil)}

/ One k-means fit: the best by silhouette of `.qetl.segment.kmeans_starts` starts. A start that leaves a cluster empty (lib/ml's bare 'length) is
/ passed over; where every start does, the error is the first one's.
/ @param x the standardised, weighted matrix: d vectors
/ @param cap the most entities the silhouette is computed over
/ @param k the number of segments asked
/ @return the list (k; centroids; silhouette) of the best start
/ @throws error when lib/ml is absent, or 'length when no start gave clusters that each hold a point
/ @eg first .qetl.segment.kmeans_one[(1 1.1 9 9.1f;1 1.2 9 9.2f);100;2]  ->  2
.qetl.segment.kmeans_one:{[x;cap;k]
    / the same k, started again each time: lib/ml draws every start's centroids from q's generator, which has moved on
    fits:{[x;cap;k] @[.qetl.segment.kmeans_start[x;cap];k;{[e] $[e~"length"; (); 'e]}]}[x;cap] each .qetl.segment.kmeans_starts#k;
    fits:fits where 0<count each fits;
    if[0=count fits; '"length"];
    sils:fits[;2];
    fits first where sils=max sils}

.qetl.segment.add_model[`kmeans;`defaults`revision`centroids`needs_ml`check`segments`rows`fit`assign!(
    `k`seed`max_silhouette!(3;7;2000);2;1b;1b;
    {[p]
        $[not (type p`k) in -7 7h; "k must be a long, or a list of the candidates the silhouette chooses between";
          0=count p`k; "k must name at least one candidate";
          any 2>p`k; "k must be 2 or more";
          not -7h=type p`seed; "seed must be a long";
          0=p`seed; "seed must not be zero (q's generator refuses it)";
          not p[`max_silhouette]>=10; "max_silhouette must be at least 10";
          ""]};
    {[p] asc distinct (),p`k};
    .qetl.segment.kmeans_rows;
    {[ctx;p]
        x:ctx`x;
        ks:asc distinct (),p`k;
        n:count first x;
        if[n<=max ks; '"kmeans: ",string[n]," entities cannot form ",string[max ks]," segments"];
        / k-means cannot make more segments than there are distinct points: it re-picks a duplicate, and a centroid that wins nothing is dropped
        distinct_points:count distinct flip x;
        ks:ks where ks<=distinct_points;
        if[0=count ks; '"kmeans: ",string[n]," entities hold only ",string[distinct_points]," distinct points, so cannot form ",string[min (),p`k]," segments"];
        / seeded, so a refit of the same data gives the same segments; ml draws its start from q's generator
        system "S ",string p`seed;
        / lib/ml signals a cluster that won nothing with a bare 'length; that k alone is skipped, anything else is not this check's to hide
        fits:{[x;cap;k] @[.qetl.segment.kmeans_one[x;cap];k;{[e] $[e~"length"; (); 'e]}]}[x;p`max_silhouette] each ks;
        made:0<count each fits;
        if[not any made; '"kmeans: no k of ",(", " sv string ks)," gave clusters that each hold a point, over ",string[n]," entities of ",string[distinct_points]," distinct points"];
        ks:ks where made;
        fits:fits where made;
        sils:fits[;2];
        best:fits first where sils=max sils;
        cents:best 1;
        / segment numbers are arbitrary to the fit; ordering by the distance from the origin makes a refit's numbers comparable
        cents:cents iasc {sqrt sum x*x} each cents;
        `k`centroids`ks`silhouettes`silhouette`seed!(best 0;cents;ks;sils;max sils;p`seed)};
    {[model;ctx] .qf.math.nearest[model`centroids;ctx`x]})];

/ Labels.
/ .
/ curve_shape: the name each centroid's CURVE earns (.qf.exec.curve_label), read in the curve's own units - bps over volatility -
/ so noise_below is in multiples of the short-horizon dispersion. retain_min and revert_max are shares of the curve's peak that
/ is still there at the last horizon.
.qetl.segment.add_label[`curve_shape;`defaults`revision`needs_curve`needs_centroids`check`segments`fn!(
    `noise_below`retain_min`revert_max!(0.5;0.8;0.5);1;1b;1b;
    {[p]
        $[not p[`noise_below]>=0f; "noise_below must be zero or more";
          any null p`retain_min`revert_max; "retain_min and revert_max must not be null";
          p[`revert_max]>p`retain_min; "revert_max must not exceed retain_min";
          ""]};
    {[p] 0N};
    {[model;p]
        curves:{[ix;c] c ix}[model`curve_idx] each model`centroids_raw;
        .qf.exec.curve_label[p`noise_below;p`retain_min;p`revert_max;model`grid] each curves})];

/ named: a name declared for each segment, in the order the model numbers them. For a rule-based model whose tiers have declared names.
.qetl.segment.add_label[`named;`defaults`revision`needs_curve`needs_centroids`check`segments`fn!(
    enlist[`names]!enlist `symbol$();1;0b;0b;
    {[p] $[0=count p`names; "names must hold a name per segment"; any null p`names; "names must not hold a null - every run would withhold the batch as unlabelled"; ""]};
    {[p] count p`names};
    {[model;p] p`names})]; / noqa: QF016 a label's fixed signature

\d .
