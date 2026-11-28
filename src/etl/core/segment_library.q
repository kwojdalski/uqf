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
.qetl.segment.add_entity[`trade;`keys`many`revision!(`venue`fill_id;0b;1)];
.qetl.segment.add_entity[`venue;`keys`many`revision!(enlist `venue;1b;1)];
.qetl.segment.add_entity[`sym;`keys`many`revision!(enlist `sym;1b;1)];

/ The name of the column holding a horizon's curve value.
/ @param horizon a horizon, a timespan
/ @return the column name, curve_<milliseconds>ms
/ @eg .qetl.segment.curve_column 0D00:00:10  ->  `curve_10000ms
.qetl.segment.curve_column:{[horizon] `$"curve_",(string `long$horizon%1000000),"ms"}

/ The volatility each trade's curve is divided by: the robust standard deviation of the first horizon's markout across the sym's trades,
/ shrunk toward the same over all the data by the sym's sample size, so a sym with few trades borrows from the market. A figure that
/ is zero or unknown falls back to the market's, and that to 1 (the curve then stays in bps).
/ @param sym each trade's sym
/ @param first_bps each trade's markout at the shortest horizon, in bps
/ @param strength the prior's strength, in trades
/ @return a float per trade
/ @eg .qetl.segment.volatility[`a`a`a`b`b`b;1 2 3 10 20 30f;0f]  ->  1.4826 1.4826 1.4826 14.826 14.826 14.826
.qetl.segment.volatility:{[sym;first_bps;strength]
    market:.qf.math.robust_std first_bps;
    market:$[(null market) or market<=0f; 1f; market];
    g:group sym;
    ks:key g;
    n:value count each g;
    own:value {[b;i] .qf.math.robust_std b i}[first_bps] each g;
    shrunk:.qf.math.shrink[n;strength;own;market];
    shrunk:?[shrunk>0f;shrunk;market];
    shrunk ks?sym}

.qetl.segment.add_feature[`markout_curve;`needs`defaults`role`level`many`revision`check`fn!(
    `sym`bps;enlist[`vol_shrink]!enlist 20f;`distance;`trade;0b;1;
    {[p] $[0f>p`vol_shrink; "vol_shrink must be zero or more"; ""]};
    {[t;ctx;p]
        vol:.qetl.segment.volatility[t`sym;first each t`bps;p`vol_shrink];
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
        idx:value group ctx`grp;
        gaps:{[ts;i] (1_deltas `float$asc ts i)%1e9}[t`source_time] each idx;
        b:.qf.math.burstiness each gaps;
        / an entity with too few trades to have gaps is no evidence either way: it takes the population's burstiness
        ([] burstiness:(avg b)^b)})];

/ Windows: the weight of a trade by how long before the as-of instant it was made. A one-trade entity has the single window.
.qetl.segment.add_window[`single;`many`defaults`revision`check`fn!(0b;(`symbol$())!();1;(::);{[age;p] (count age)#1f})]; / noqa: QF016 a window's fixed signature

.qetl.segment.add_window[`trailing;`many`defaults`revision`check`fn!(
    1b;enlist[`span]!enlist 1D;1;
    {[p] $[p[`span]>0D; ""; "span must be a positive timespan"]};
    {[age;p] `float$(age>=0D) and age<=p`span})];

.qetl.segment.add_window[`exp_decay;`many`defaults`revision`check`fn!(
    1b;enlist[`halflife]!enlist 1D;1;
    {[p] $[p[`halflife]>0D; ""; "halflife must be a positive timespan"]};
    {[age;p] (`float$age>=0D)*0.5 xexp (`float$age)%`float$p`halflife})];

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
          0=count p`edges; "edges must hold at least one threshold";
          not (p`edges)~asc distinct p`edges; "edges must be ascending and distinct";
          not p[`softness]>0f; "softness must be positive";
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

/ One k-means fit, and how well it separates: the centroids (k vectors) and the mean silhouette of a sample of its entities.
/ @param x the standardised, weighted matrix: d vectors
/ @param cap the most entities the silhouette is computed over (it is quadratic); the sample is every n-th
/ @param k the number of segments
/ @return the list (k; centroids; silhouette)
/ @throws error when lib/ml is absent
/ @eg first .qetl.segment.kmeans_one[(1 1.1 9 9.1f;1 1.2 9 9.2f);100;2]  ->  2
.qetl.segment.kmeans_one:{[x;cap;k]
    .qetl.segment.ml.require `kmeans;
    r:.ml.clust.kmeans.fit[x;`e2dist;k;::];
    info:r`modelInfo;
    n:count first x;
    step:ceiling n%cap;
    pick:(til n) where 0=(til n) mod step;
    clust:(info`clust) pick;
    sil:$[2>count distinct clust; -1f; .ml.clust.silhouette[x[;pick];`edist;clust;1b]];
    (k;info`repPts;sil)}

.qetl.segment.add_model[`kmeans;`defaults`revision`centroids`needs_ml`check`segments`rows`fit`assign!(
    `k`seed`max_silhouette!(3;7;2000);1;1b;1b;
    {[p]
        $[not (type p`k) in -7 7h; "k must be a long, or a list of the candidates the silhouette chooses between";
          any 2>p`k; "k must be 2 or more";
          not -7h=type p`seed; "seed must be a long";
          not p[`max_silhouette]>=10; "max_silhouette must be at least 10";
          ""]};
    {[p] $[1=count distinct (),p`k; first p`k; 0N]};
    .qetl.segment.kmeans_rows;
    {[ctx;p]
        x:ctx`x;
        ks:asc distinct (),p`k;
        n:count first x;
        if[n<=max ks; '"kmeans: ",string[n]," entities cannot form ",string[max ks]," segments"];
        / seeded, so a refit of the same data gives the same segments; ml draws its start from q's generator
        system "S ",string p`seed;
        fits:.qetl.segment.kmeans_one[x;p`max_silhouette] each ks;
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
          p[`revert_max]>p`retain_min; "revert_max must not exceed retain_min";
          ""]};
    {[p] 0N};
    {[model;p]
        curves:{[ix;c] c ix}[model`curve_idx] each model`centroids_raw;
        .qf.exec.curve_label[p`noise_below;p`retain_min;p`revert_max;model`grid] each curves})];

/ named: a name declared for each segment, in the order the model numbers them. For a rule-based model whose tiers have declared names.
.qetl.segment.add_label[`named;`defaults`revision`needs_curve`needs_centroids`check`segments`fn!(
    enlist[`names]!enlist `symbol$();1;0b;0b;
    {[p] $[0=count p`names; "names must hold a name per segment"; ""]};
    {[p] count p`names};
    {[model;p] p`names})]; / noqa: QF016 a label's fixed signature

\d .
