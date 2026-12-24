/ clusters.q - the numerical primitives behind segmenting observations by their features (#3014).
/ .
/ Everything here is a pure function of its arguments: standardise a feature matrix, shrink a small sample
/ toward the population, assign points to their nearest centroid with a margin, and the dispersion measures
/ the features use. They know nothing of trades, markouts or the ETL, which is why they live in `.qf.math`
/ beside the other numerical primitives and not in src/etl/: a function that touches no ETL concept belongs
/ where a pricing or risk function can call it too, and where it is tested without loading a pipeline.
/ One user is flow segmentation in the ETL tree, an optional feature: removing it leaves these as they are (#3042).
/ .
/ LAYOUT. A feature matrix is a LIST OF d FLOAT VECTORS, one per feature, each n long: the layout
/ lib/ml's clustering reads ("each column of the data is an individual datapoint"), so a matrix goes to
/ k-means without a transpose. A set of k centroids is the other way up - a list of k vectors of d - because
/ a centroid is a thing one reads whole.

\d .

/ The 1.4826 that makes the median absolute deviation estimate a normal's standard deviation.
.qf.math.MAD_SCALE:1.4826

/ A robust standard deviation: 1.4826 x the median absolute deviation, so a few wild markouts do not set the scale.
/ Nulls are not observations and are dropped first: `med` sorts them below every number and took one as the centre
/ (#3154).
/ @param x a float vector
/ @return the robust standard deviation, null for no observations
/ @eg .qf.math.robust_std 1 2 3 4 100f  ->  1.4826
/ @eg .qf.math.robust_std 1 2 3 4 100 0n 0n 0n  ->  1.4826
.qf.math.robust_std:{[x]
    x:x where not null x;
    centre:med x;
    .qf.math.MAD_SCALE*med abs (x-centre)}

/ Shrink an estimate from a small sample toward a prior: the sample counts for n observations and the prior for k.
/ n=0 gives the prior, k=0 gives the estimate untouched, and the weight on the estimate is n%(n+k). A null estimate
/ gives the prior.
/ @param n the number of observations behind the estimate
/ @param k the prior's strength, in observations; zero for none
/ @param x the sample estimate
/ @param baseline the population value to shrink toward
/ @return the shrunk estimate, the prior where there is neither sample nor strength
/ @eg .qf.math.shrink[3;1;10f;2f]  ->  8f
.qf.math.shrink:{[n;k;x;baseline]
    denom:n+k;
    / Zero strength needs no prior, even when the prior is missing.
    weighted_prior:?[(k=0) and null baseline;0f;("f"$k)*baseline];
    / 0%0 is a null, and a null estimate is no estimate: the prior stands
    baseline^(((n*x)+weighted_prior)%denom)}

/ Fit a standardisation: each feature's mean, and the scale it is divided by. Features that share a pool name are one
/ quantity measured several times (a markout at each horizon) and share ONE scale - the root of their mean
/ variance - so the shape across them survives standardising; a feature on its own is a group of one. A feature
/ with no spread is given the scale 1, so it standardises to zero rather than to a null.
/ @param x the feature matrix: a list of d float vectors, each n long
/ @param pool a d-long vector naming each feature's group (the features of one group share a scale)
/ @return a dictionary of mean and scale, each a d-long float vector
/ @throws error when pool does not name every feature
/ @eg .qf.math.zscore_fit[(1 3f;10 30f);`a`b]`scale  ->  1 10f
.qf.math.zscore_fit:{[x;pool]
    if[not (count x)=count pool; '"zscore_fit: pool must name each of the ",string[count x]," features"];
    mu:avg each x;
    / is_constant: a constant feature's variance is float noise (5e-33), and sqrt of it passed sd>0 as a scale of 1e-17 (#3265)
    v:?[.qf.math.is_constant each x;0f;var each x];
    names:distinct pool;
    pooled:names!{[v;pool;g] avg v where pool=g}[v;pool] each names;
    sd:sqrt pooled pool;
    `mean`scale!(mu;?[sd>0;sd;1f])}

/ Standardise a feature matrix by a fit: subtract each feature's mean, divide by its scale.
/ @param fit a zscore_fit result
/ @param x a feature matrix, d vectors
/ @return the standardised matrix
/ @eg .qf.math.zscore_apply[`mean`scale!(2 20f;1 10f);(1 3f;10 30f)]  ->  (-1 1f;-1 1f)
.qf.math.zscore_apply:{[fit;x] (x-fit`mean)%fit`scale}

/ The inverse of zscore_apply: standardised values back to the units they were fitted in.
/ @param fit a zscore_fit result
/ @param z a standardised matrix, d vectors
/ @return the matrix in the original units
/ @eg .qf.math.zscore_invert[`mean`scale!(2 20f;1 10f);(-1 1f;-1 1f)]  ->  (1 3f;10 30f)
.qf.math.zscore_invert:{[fit;z] (z*fit`scale)+fit`mean}

/ Assign points to their nearest centroid, with how sure that is.
/ .
/ distance is the Euclidean distance to the nearest centroid, margin how much nearer it is than the second nearest,
/ and confidence is 1 - nearest/second: 1 for a point on its centroid, 0 for a point equally far from two. With
/ one centroid there is no second, the margin is null and the confidence 1. A point on two coincident centroids is
/ equally far from both, so 0 too - it read 1, the surest answer for a tie (#3266).
/ .
/ A null is not a coordinate (#3201). A point with a null feature has no distance to anything, so its row is null
/ throughout - segment 0N, not centroid 0 with confidence 1. A centroid with a null coordinate is refused: it is
/ no distance from every point, and q's min and asc rank that null below every real distance.
/ @param centroids k centroids, each a d-vector
/ @param z the points: a list of d float vectors, each n long
/ @return a table of segment (the centroid's index), distance, margin and confidence, one row per point - empty
/   for no points, and null in every column for a point with a null feature
/ @throws error when there are no centroids, a centroid has a null coordinate, or their width is not the points'
/ @eg .qf.math.nearest[(0 0f;10 10f);(1 9f;1 9f)]`segment  ->  0 1
/ @eg .qf.math.nearest[(0 0f;10 10f);(1 0n;1 9f)]`segment  ->  0 0N
.qf.math.nearest:{[centroids;z]
    if[0=count centroids; '"nearest: no centroids"];
    if[not (count z)=count first centroids; '"nearest: the points have ",string[count z]," features and the centroids ",string count first centroids];
    if[any any each null centroids; '"nearest: a centroid has a null coordinate"];
    n:count first z;
    / no points: flip of k empty distance lists is not a table of rows, and asc each of it 'typed
    if[0=n; :([] segment:`long$(); distance:`float$(); margin:`float$(); confidence:`float$())];
    / Scale each displacement before squaring: a norm can be representable
    / even when its square overflows or underflows. Leave zero vectors zero.
    dist:{[z;c]
        gap:z-c;
        scale:max abs gap;
        unit:gap%\:?[scale=0;1f;scale];
        scale*sqrt sum unit*unit}[z] each centroids;
    by_point:flip dist;
    d1:min dist;
    second:$[1<count centroids; (asc each by_point)[;1]; n#0n];
    / second is 0 only when d1 is too: a tie at zero margin, no confidence at all
    conf:$[1<count centroids; ?[second>0;1f-(d1%second);0f]; n#1f];
    / a point with a null feature is null at every centroid, so d1 is null
    seen:not null d1;
    ([] segment:?[seen;by_point?'d1;0N]; distance:d1; margin:second-d1; confidence:?[seen;conf;0n])}

/ The burstiness of an arrival process: (s - m)/(s + m) of its gaps, -1 for a metronome, 0 for a Poisson process,
/ toward 1 for clusters separated by silences.
/ Nulls are not gaps and are dropped first (#3201): `dev` and `avg` skip them but `count` did not, so one gap and three
/ nulls passed the two-gap test and came back as a metronome.
/ @param gaps the times between successive events, floats
/ @return the burstiness in [-1,1], null for fewer than two non-null gaps or no spread to measure
/ @eg .qf.math.burstiness 5 5 5 5f  ->  -1f
/ @eg .qf.math.burstiness 1 0n 0n 0n  ->  0n
.qf.math.burstiness:{[gaps]
    gaps:gaps where not null gaps;
    if[2>count gaps; :0n];
    s:dev gaps;
    m:avg gaps;
    $[0=s+m; 0n; (s-m)%(s+m)]}

\d .
