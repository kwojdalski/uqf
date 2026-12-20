/ volatility_models.q - the conditional-variance models, measures 37-39 of #3064 (.qf.mkt): EWMA, GARCH(1,1) and
/ GJR-GARCH(1,1), and the machinery every FITTED model shares (volatility_forecast.q holds the other three:
/ HAR-RV, the Kalman stochastic-volatility filter and the Hawkes intensity). The contract (w, p, the registry) is
/ volatility.q's.
/ .
/ A FITTED MODEL IS A PAIR. fit[history;p] reads a history window the way its measure reads a window (same
/ vol_returns, same step) and returns the parameter dictionary; the measure vol_<name>[w;p] takes that dictionary
/ as p`params and runs only the cheap recursion over the window's returns. Both are registered together
/ (kind `model, the fit's name in the registry's fit column). The measure REFUSES BY NAME to run without params,
/ with params that are incomplete or outside their constraints, or with params fitted at another sampling
/ (the dictionary carries the step it was fitted at), so a default can never stand in for a fit. Fitting is
/ deterministic per interpreter: the same history and p give the same dictionary on one of KDB-X and PeachQ, and a stored
/ snapshot gives the same value live as in a batch re-derivation. The last bits of log, cor and wsum differ between them,
/ and the BFGS fits can stop at another point of an equally good likelihood, so a snapshot is read on the interpreter that wrote it.
/ .
/ MAXIMUM LIKELIHOOD runs on lib/ml's BFGS (.ml.optimize.BFGS, the vendored KX toolkit) over UNCONSTRAINED
/ parameters; the constraints are held by the map from them to the model's parameters, never by a penalty:
/   GARCH(1,1)   omega = exp(a), rho = alpha+beta = 1/(1+exp(-b)), (alpha,beta) = rho * softmax(c,0)
/                so omega>0, alpha>=0, beta>=0, alpha+beta<1 whatever the optimiser tries;
/   GJR-GARCH    the same with the three weights (alpha/2, (alpha+gamma)/2, beta) = rho * softmax(c,d,0), so
/                alpha>=0, alpha+gamma>=0 (the variance stays positive), beta>=0, and the persistence
/                alpha+gamma/2+beta = rho < 1 (the asymmetry is gamma; a negative gamma is allowed, the leverage
/                effect being gamma>0, and EGARCH's sign effect is this asymmetry parameter).
/ The returns are first divided by their root mean square, so the optimiser works near unit scale whatever the
/ step; omega is scaled back before it is returned. The recursion starts at the unconditional variance, so
/ nothing depends on a pre-sample guess. lib/ml is loaded on first use (vol_ml_require), as the segmentation
/ models load it, and a checkout without it refuses by name.
/ .
/ UNITS. The conditional models return the volatility of the NEXT return - or, with p`horizon n, of the sum of
/ the next n returns - in the unit `vol of the registry: the root of a variance over n steps, so a horizon of the
/ window's own number of returns reads on the scale of vol_rv.
/ .
/ References: Engle (1982), Econometrica 50; Bollerslev (1986), J. Econometrics 31; Glosten, Jagannathan and
/ Runkle (1993), J. Finance 48; J.P. Morgan/Reuters (1996), RiskMetrics Technical Document; Nelson (1991),
/ Econometrica 59 (EGARCH's asymmetry).

\d .

/ Where lib/ml is, relative to the repository root, and the files the optimiser needs, in load order.
.qf.mkt.vol_ml_root:"lib/ml"
.qf.mkt.vol_ml_files:("ml/ml.q";"ml/util/utilities.q";"ml/optimize/utils.q";"ml/optimize/optimize.q")

/ A lib/ml root made independent of the working directory (#3563): under UQF_ROOT, the declared home every uqf process is
/ started with, when that is set and the root is relative; as given otherwise. The shipped-files lists keep the relative
/ names, which are the release's own.
/ @param root the root as declared, e.g. "lib/ml"
/ @return the root to load from
/ @eg .qf.mkt.ml_at "/abs/lib/ml"  -> "/abs/lib/ml"
.qf.mkt.ml_at:{[root] $[(0<count h:getenv`UQF_ROOT) and not "/"=first root; h,"/",root; root]}

/ Where the optimiser was loaded from, so a changed root is looked at again.
.qf.mkt.vol_ml_loaded_from:""

/ Bring in lib/ml's BFGS on first use, through ml_load: ml.q insists on a Python bridge that the optimiser does not use.
/ @param who what needs it, for the message: the fit's name
/ @return 1b once .ml.optimize.BFGS is defined
/ @throws error naming who and the missing files, or when loading fails
/ @eg .qf.mkt.vol_ml_require`vol_garch_fit  -> 1b
.qf.mkt.vol_ml_require:{[who]
    root:.qf.mkt.ml_at .qf.mkt.vol_ml_root;
    if[(.qf.mkt.vol_ml_loaded_from~root) and `BFGS in key `.ml.optimize; :1b];
    paths:(root,"/"),/:.qf.mkt.vol_ml_files;
    miss:paths where {()~key hsym `$x} each paths;
    if[count miss;
        '(string who),": the fit needs lib/ml, the vendored KX ML toolkit, and ",(", " sv miss)," ",$[1=count miss;"is";"are"]," not there"];
    r:.qf.mkt.ml_load paths;
    if[count r; '(string who),": loading lib/ml failed: ",r];
    .qf.mkt.vol_ml_loaded_from:root;
    1b};

/ Load lib/ml files that need no Python bridge, in order. ml.q insists on one (PyKX or embedPy) at load, so without a
/ bridge a placeholder `.p.e` passes its test and is taken out after, and so is ml.q's `.pykx.loaded` flag when the
/ process did not have it before: it told any later bridge check that this process had tried PyKX (#3154 QUANT-10). q
/ cannot drop a namespace, so an empty `.p` and `.pykx` stay, but no name in them says a bridge was there. The
/ volatility fits load through it, and so may any other lib/ml caller.
/ @param paths the files to load, as strings
/ @return "" once they are loaded, or the load's error text
/ @eg .qf.mkt.ml_load ()  -> ""
.qf.mkt.ml_load:{[paths]
    bridge:`e in key `.p;
    had_flag:`loaded in key `.pykx;
    if[not bridge; `.p.e set {'"no python bridge"}];
    r:@[{[ps] {system "l ",x} each ps; ""};paths;{x}];
    if[not bridge;
        @[{delete e from `.p};::;{}];
        if[not had_flag; @[{delete loaded from `.pykx};::;{}]]];
    r}

/ Minimise a function of a parameter vector with lib/ml's BFGS, from a fixed start, and refuse a result that is not
/ a finite point.
/ @param who the fit's name, for the message
/ @param func a function of the parameter vector giving a float
/ @param start the starting parameter vector, floats
/ @return a dictionary xVals (the minimiser), funcRet (the minimum), numIter
/ @throws error naming who when the optimiser returns a null or infinite point
/ @private
.qf.mkt.vol_minimise:{[who;func;start]
    .qf.mkt.vol_ml_require who;
    opts:`gtol`optimIter!(1e-6;300);
    res:.ml.optimize.BFGS[func;start;();opts];
    x:res`xVals;
    if[any (null x) or (abs x)=0w; '(string who),": the optimiser did not reach a finite estimate"];
    if[(null res`funcRet) or 0w=abs res`funcRet; '(string who),": the likelihood is not finite at the estimate"];
    res};

/ The logistic function, clamped so a wild line-search step cannot overflow.
/ @param u an unconstrained number or vector
/ @return 1/(1+exp(-u)) in (0,1)
/ @private
.qf.mkt.vol_sigmoid:{[u] 1f%(1f+exp neg -30f|30f&u)};

/ The weights of a softmax over u followed by a zero, summing to one.
/ @param u the free logits
/ @return one more weight than there are logits
/ @private
.qf.mkt.vol_softmax0:{[u]
    e:exp -30f|30f&u;
    e0:e,1f;
    e0%sum e0};

/ The variance path of a GJR-GARCH(1,1) (GARCH when gamma is 0) over the returns, from the unconditional variance.
/ Formula: h_1 = omega/(1-alpha-beta-gamma/2); h_(t+1) = omega + (alpha + gamma*[r_t<0]) r_t^2 + beta h_t.
/ @param r the returns
/ @param omega the constant
/ @param alpha the symmetric response to the last squared return
/ @param gamma the extra response to a negative return
/ @param beta the weight of the last variance
/ @return n+1 variances: h_1 .. h_n for the returns, and h_(n+1), the forecast of the next
/ @private
.qf.mkt.vol_garch_path:{[r;omega;alpha;gamma;beta]
    lift:alpha+(gamma*`float$r<0f);
    persistence:(alpha+beta)+(gamma%2f);
    level:omega%(1f-persistence);
    shock:omega+(lift*r*r);
    level,{[b;x;y] y+(b*x)}[beta]\[level;shock]};

/ The model's parameters from the optimiser's free vector.
/ @param kind `garch or `gjr
/ @param u the free parameters: log omega, logit of the persistence, and the one or two softmax logits
/ @return a dictionary omega, alpha, gamma, beta
/ @private
.qf.mkt.vol_garch_unpack:{[kind;u]
    omega:exp -30f|30f&u 0;
    rho:.qf.mkt.vol_sigmoid u 1;
    if[kind=`garch;
        w:.qf.mkt.vol_softmax0 enlist u 2;
        :`omega`alpha`gamma`beta!(omega;rho*w 0;0f;rho*w 1)];
    w:.qf.mkt.vol_softmax0 u 2 3;
    alpha:2f*rho*w 0;
    both:2f*rho*w 1;
    `omega`alpha`gamma`beta!(omega;alpha;both-alpha;rho*w 2)};

/ The mean negative Gaussian log-likelihood (up to the constant) of the returns under a parameter set.
/ @param z the returns
/ @param par a dictionary omega, alpha, gamma, beta
/ @return the average of (log h_t + r_t^2/h_t)/2
/ @private
.qf.mkt.vol_garch_nll:{[z;par]
    h:-1_ .qf.mkt.vol_garch_path[z;par`omega;par`alpha;par`gamma;par`beta];
    scaled:(z*z)%h;
    0.5*avg ((log h)+scaled)};

/ The returns of a history window and the merged params, refused when there are too few to fit.
/ @param name the model
/ @param history the window
/ @param p its params
/ @param least the fewest returns a fit may use
/ @return (the merged params; the returns)
/ @throws error naming the fit when the history is too short or does not move
/ @private
.qf.mkt.vol_fit_input:{[name;history;p;least]
    q:.qf.mkt.vol_params_as["vol_",string[name],"_fit";name;history;p];
    .qf.mkt.vol_clock_params[`$string[name],"_fit";q;`calendar];
    r:.qf.mkt.vol_returns_for[history;q;`calendar];
    label:"vol_",string[name],"_fit";
    if[(count r)<least; '(label,": the history gives ",string[count r]," returns and a fit needs at least ",string least)];
    if[not (sum r*r)>0f; '(label,": the history does not move, there is nothing to fit")];
    (q;r)};

/ The unconstrained start of each GARCH family fit, in unit-variance returns: persistence 0.9, alpha 0.1, beta 0.8
/ for GARCH; alpha 0.08, gamma 0.04 and beta 0.8 for GJR, whose persistence alpha+gamma/2+beta is 0.9 too.
/ @param kind `garch or `gjr
/ @return the starting free vector
/ @private
.qf.mkt.vol_garch_start:{[kind]
    if[kind=`garch; :(log 0.1;log 9f;log 0.125)];
    (log 0.1;log 9f;log 0.05;log 0.075)};

/ Fit a GARCH-family model by maximum likelihood: the shared body of vol_garch_fit and vol_gjr_fit.
/ @param kind `garch or `gjr
/ @param history the window
/ @param p the params of the measure (the grid; params, if given, are ignored)
/ @return the fitted dictionary: omega, alpha, [gamma,] beta, loglik, nobs, iter and the step it was read at
/ @private
.qf.mkt.vol_garch_fit_body:{[kind;history;p]
    fit_name:`$"vol_",string[kind],"_fit";
    qr:.qf.mkt.vol_fit_input[kind;history;p;100];
    q:qr 0;
    r:qr 1;
    n:count r;
    var0:(sum r*r)%n;
    z:r%sqrt var0;
    objective:{[kind;z;u] .qf.mkt.vol_garch_nll[z;.qf.mkt.vol_garch_unpack[kind;u]]}[kind;z];
    res:.qf.mkt.vol_minimise[fit_name;objective;.qf.mkt.vol_garch_start kind];
    par:.qf.mkt.vol_garch_unpack[kind;res`xVals];
    per_return:(res`funcRet)+(0.5*log 2f*.qf.mkt.vol_pi);
    loglik:(neg n*per_return)-(0.5*n*log var0);
    omega:var0*par`omega;
    $[kind=`gjr;
        `omega`alpha`gamma`beta`loglik`nobs`iter`step!(omega;par`alpha;par`gamma;par`beta;loglik;n;res`numIter;q`step);
        `omega`alpha`beta`loglik`nobs`iter`step!(omega;par`alpha;par`beta;loglik;n;res`numIter;q`step)]};

/ The checks every fitted parameter dictionary passes before a measure runs on it: the dictionary is there, holds
/ the keys the model needs as finite numbers, satisfies the model's constraints, and was fitted at the sampling the
/ call reads (every sampling key it carries equals the call's).
/ @param name the measure
/ @param valid a function of the dictionary giving "" or the reason it is outside the constraints
/ @param q the measure's merged params
/ @return 1b when the parameters can be used
/ @throws error naming the measure and what is wrong
/ @private
.qf.mkt.vol_model_params:{[name;valid;q]
    label:"vol_",string name;
    f:q`params;
    if[not 99h=type f;
        '(label,": param params is required - the dictionary ",string[(.qf.mkt.vol_measures name)`fit]," returns, fitted on a history; a model is never run on defaults")];
    need:.qf.mkt.vol_model_keys name;
    miss:need except key f;
    if[count miss; '(label,": param params lacks ",", " sv string miss)];
    vals:f need;
    if[not all (type each vals) in -5 -6 -7 -8 -9h; '(label,": param params must be numbers")];
    if[any (null vals) or (abs vals)=0w; '(label,": param params must be finite numbers")];
    why:valid f;
    if[count why; '(label,": param params is outside the model's constraints - ",why)];
    shared:(key f) inter (key q) except `params;
    off:shared where {[f;q;k] (f k)<>q k}[f;q] each shared;
    if[count off;
        k:first off;
        '(label,": param params was fitted at ",string[k]," ",string[f k]," but this call reads ",string[k]," ",string q k)];
    1b};

/ The keys each fitted model needs in its parameter dictionary.
.qf.mkt.vol_model_keys:`garch`gjr`har`kalman`hawkes!(`omega`alpha`beta;`omega`alpha`gamma`beta;`c`b_d`b_w`b_m;`mu`phi`sigma_eta`offset;`mu`alpha`beta)

/ A horizon is a whole number of steps, at least one.
/ @param name the measure
/ @param q its merged params
/ @return 1b
/ @throws error when horizon is not a whole number of at least 1
/ @private
.qf.mkt.vol_check_horizon:{[name;q]
    .qf.util.param_whole[`vol;name;q;`horizon;1];
    1b};

/ The scale a conditional-variance measure answers on, and the horizon that goes with it: `forecast (the default) is the volatility of the
/ next `horizon` returns; `window is the root of the model's conditional variances summed over the window's own returns, which reads on the
/ scale of vol_rv on the same window, and has no horizon - one other than 1 is refused rather than ignored.
/ @param name the measure
/ @param q its merged params
/ @return 1b
/ @throws error when scale is not forecast or window, when the horizon is not a whole number of at least 1, or when it is not 1 under window
/ @private
.qf.mkt.vol_check_scale:{[name;q]
    sc:.qf.util.param_choice[`vol;name;q;`scale;`forecast`window];
    if[sc=`window; if[not 1=q`horizon; '("vol_",string[name],": param horizon applies to scale forecast only - under scale window it must be left at 1")]; :1b];
    .qf.mkt.vol_check_horizon[name;q]};

/ The whole of a fitted-model measure that reads the window's returns: refuse bad params, answer null below the row
/ minimum, run the recursion on the returns.
/ @param name the measure
/ @param w the window
/ @param p the params
/ @param check a function of the merged params that throws when they are unusable
/ @param est a function of the returns and the merged params giving a float
/ @return one float
/ @private
.qf.mkt.vol_model_run:{[name;w;p;check;est]
    q:.qf.mkt.vol_params[name;w;p];
    .qf.mkt.vol_clock_params[name;q;`calendar];
    check q;
    if[.qf.mkt.vol_thin[name;w]; :0n];
    r:.qf.mkt.vol_returns_for[w;q;`calendar];
    if[0=count r; :0n];
    .qf.mkt.vol_finish[name;est[r;q]]};

/ The variance of the sum of the next `horizon` returns of a mean-reverting variance: the next variance h1 decaying
/ to the long-run level at rate rho. Formula: H*level + (h1-level)*(1-rho^H)/(1-rho), H*h1 when rho is 1.
/ @param h1 the next one-step variance
/ @param level the long-run variance
/ @param rho the persistence
/ @param horizon the number of steps
/ @return the variance over the horizon
/ @private
.qf.mkt.vol_horizon_var:{[h1;level;rho;horizon]
    steps:`float$horizon;
    if[(abs 1f-rho)<1e-12; :steps*h1];
    decay:(1f-rho xexp steps)%(1f-rho);
    (steps*level)+((h1-level)*decay)};

/ The conditional volatility of a GJR-GARCH-family recursion on the returns, with the model's horizon.
/ @param r the returns
/ @param q the merged params, p`params holding the fitted dictionary
/ @return the root of the variance over the horizon
/ @private
.qf.mkt.vol_garch_vol:{[r;q]
    f:q`params;
    gamma:$[`gamma in key f; f`gamma; 0f];
    h:.qf.mkt.vol_garch_path[r;f`omega;f`alpha;gamma;f`beta];
    if[`window=q`scale; :.qf.mkt.vol_root sum -1_h];
    rho:((f`alpha)+f`beta)+(gamma%2f);
    level:(f`omega)%(1f-rho);
    .qf.mkt.vol_root .qf.mkt.vol_horizon_var[last h;level;rho;q`horizon]};

/ Constraint check of a GARCH(1,1) dictionary: "" when omega>0, alpha>=0, beta>=0 and alpha+beta<1.
/ @param f the fitted dictionary
/ @return "" or the reason
/ @private
.qf.mkt.vol_garch_valid:{[f]
    if[not (f`omega)>0f; :"omega must be positive"];
    if[(f`alpha)<0f; :"alpha must not be negative"];
    if[(f`beta)<0f; :"beta must not be negative"];
    if[not ((f`alpha)+f`beta)<1f; :"alpha+beta must be below 1 (a variance that does not revert)"];
    ""};

/ Constraint check of a GJR-GARCH(1,1) dictionary: "" when omega>0, alpha>=0, alpha+gamma>=0, beta>=0 and
/ alpha+gamma/2+beta<1.
/ @param f the fitted dictionary
/ @return "" or the reason
/ @private
.qf.mkt.vol_gjr_valid:{[f]
    if[not (f`omega)>0f; :"omega must be positive"];
    if[(f`alpha)<0f; :"alpha must not be negative"];
    if[((f`alpha)+f`gamma)<0f; :"alpha+gamma must not be negative (the variance would go negative)"];
    if[(f`beta)<0f; :"beta must not be negative"];
    if[not (((f`alpha)+f`beta)+((f`gamma)%2f))<1f; :"alpha+gamma/2+beta must be below 1 (a variance that does not revert)"];
    ""};

/ EWMA volatility (RiskMetrics): the exponentially weighted root of the squared returns, the weight of a return
/ halving every `halflife` steps, the latest weighing most. It needs no fit - one number, the half-life, is the whole
/ model - so it is an estimator, not a fitted model. Formula: var = sum_i w_i r_i^2 / sum_i w_i with
/ w_i = lambda^(n-i), lambda = 0.5^(1/halflife) (the weights are normalised, so the start of the window is no seed);
/ the volatility over `horizon` steps is sqrt(horizon * var). Under scale `window the answer is the root of the sum, over the window's
/ returns, of the model's conditional variances v_t (v_1 = r_1^2, v_(t+1) = lambda v_t + (1-lambda) r_t^2), on the scale of vol_rv.
/ @param w a window with time and mid
/ @param p halflife (in returns, 30), scale (`forecast, the default: the next `horizon` returns' vol; or `window: the window's own, comparable to vol_rv), horizon (steps, 1; `forecast only), step, start and end
/ @return one float (scale `forecast: the volatility of the next `horizon` returns; `window: of the window's returns), null with no return
/ @throws error when halflife is not positive, scale is unknown, or horizon is not a whole number of at least 1 (or is not 1 under scale `window)
/ @eg .qf.mkt.vol_ewma[([] time:2026.09.17D10:00:00+1000000000*til 4;mid:100f*exp 0 0.002 -0.002 -0.001);enlist[`halflife]!enlist 1f]  -> 0.002390457
.qf.mkt.vol_ewma:{[w;p]
    .qf.mkt.vol_model_run[`ewma;w;p;{[q]
        .qf.util.param_positive[`vol;`ewma;q;`halflife];
        .qf.mkt.vol_check_scale[`ewma;q]};{[r;q]
        lambda:0.5 xexp 1f%`float$q`halflife;
        if[`window=q`scale;
            v1:(r 0)*r 0;
            later:{[l;x;y] (l*x)+((1f-l)*y*y)}[lambda]\[v1;-1_r];
            :.qf.mkt.vol_root v1+sum later];
        weight:lambda xexp `float$reverse til count r;
        variance:(sum weight*r*r)%sum weight;
        .qf.mkt.vol_root (`float$q`horizon)*variance}]};

/ Fit a GARCH(1,1) by maximum likelihood on the history's returns (lib/ml BFGS, constraints by reparametrisation:
/ omega>0, alpha>=0, beta>=0, alpha+beta<1 always hold). A fit needs at least 100 returns, and a few thousand to be
/ steady. Deterministic per interpreter (BFGS may stop at another point on KDB-X and PeachQ).
/ @param history a window with time and mid
/ @param p step, start and end (the sampling the parameters belong to); a `params` key is ignored
/ @return a dictionary omega, alpha, beta, loglik (Gaussian, of the returns), nobs, iter and step - pass it as p`params
/ @throws error when the history is too short, does not move, or lib/ml is missing
/ @eg .qf.mkt.vol_garch_fit[([] time:2026.09.17D10:00:00+1000000000*til 400;mid:100f*exp sums 0.001*(sin 1.7*til 400)*1f+0.5*cos 0.31*til 400);::]
.qf.mkt.vol_garch_fit:{[history;p] .qf.mkt.vol_garch_fit_body[`garch;history;p]};

/ GARCH(1,1) volatility: the model's conditional volatility of the next return, the recursion run over the window's
/ returns with the fitted parameters in p`params (vol_garch_fit). Formula: h_1 = omega/(1-alpha-beta);
/ h_(t+1) = omega + alpha r_t^2 + beta h_t; the volatility over `horizon` steps is the root of the sum of the next
/ `horizon` forecasts, E h_(n+k) = level + (alpha+beta)^(k-1) (h_(n+1) - level) (Bollerslev 1986).
/ @param w a window with time and mid
/ @param p params (required: the vol_garch_fit dictionary), scale (`forecast, the default: the next `horizon` returns' vol; or `window: the root of the conditional variances h_1..h_n summed over the window's returns, comparable to vol_rv), horizon (steps, 1; `forecast only), step, start and end
/ @return one float (scale `forecast: the volatility of the next `horizon` returns; `window: of the window's own returns), null below its 30 rows
/ @throws error when params is missing, incomplete, outside the constraints or fitted at another step, or scale is unknown, or horizon is not 1 under scale `window
/ @eg .qf.mkt.vol_garch[([] time:2026.09.17D10:00:00+1000000000*til 40;mid:100f*exp 0.002*40#0 1 -1 0 1);enlist[`params]!enlist `omega`alpha`beta`step!(2e-6;0.1;0.8;0D00:00:01)]  -> 0.003625395
.qf.mkt.vol_garch:{[w;p]
    .qf.mkt.vol_model_run[`garch;w;p;{[q]
        .qf.mkt.vol_check_scale[`garch;q];
        .qf.mkt.vol_model_params[`garch;.qf.mkt.vol_garch_valid;q]};.qf.mkt.vol_garch_vol]};

/ Fit a GJR-GARCH(1,1) by maximum likelihood on the history's returns (lib/ml BFGS, constraints by reparametrisation:
/ omega>0, alpha>=0, alpha+gamma>=0, beta>=0, alpha+gamma/2+beta<1 always hold). gamma is the asymmetry: the extra
/ response of the variance to a negative return (EGARCH's sign effect folded into it). At least 100 returns, a few
/ thousand to be steady. Deterministic per interpreter (BFGS may stop at another point on KDB-X and PeachQ).
/ @param history a window with time and mid
/ @param p step, start and end (the sampling the parameters belong to); a `params` key is ignored
/ @return a dictionary omega, alpha, gamma, beta, loglik, nobs, iter and step - pass it as p`params
/ @throws error when the history is too short, does not move, or lib/ml is missing
/ @eg .qf.mkt.vol_gjr_fit[([] time:2026.09.17D10:00:00+1000000000*til 400;mid:100f*exp sums 0.001*(sin 1.7*til 400)*1f+0.5*cos 0.31*til 400);::]
.qf.mkt.vol_gjr_fit:{[history;p] .qf.mkt.vol_garch_fit_body[`gjr;history;p]};

/ GJR-GARCH volatility: the conditional volatility of the next return with the asymmetric recursion, parameters in
/ p`params (vol_gjr_fit). Formula: h_1 = omega/(1-alpha-beta-gamma/2);
/ h_(t+1) = omega + (alpha + gamma*[r_t<0]) r_t^2 + beta h_t (Glosten, Jagannathan, Runkle 1993); the horizon sums
/ the forecasts as GARCH does, with persistence alpha+gamma/2+beta.
/ @param w a window with time and mid
/ @param p params (required: the vol_gjr_fit dictionary), scale (`forecast, the default: the next `horizon` returns' vol; or `window: the root of the conditional variances h_1..h_n summed over the window's returns, comparable to vol_rv), horizon (steps, 1; `forecast only), step, start and end
/ @return one float (scale `forecast: the volatility of the next `horizon` returns; `window: of the window's own returns), null below its 30 rows
/ @throws error when params is missing, incomplete, outside the constraints or fitted at another step, or scale is unknown, or horizon is not 1 under scale `window
/ @eg .qf.mkt.vol_gjr[([] time:2026.09.17D10:00:00+1000000000*til 40;mid:100f*exp 0.002*40#0 1 -1 0 1);enlist[`params]!enlist `omega`alpha`gamma`beta`step!(2e-6;0.05;0.2;0.8;0D00:00:01)]  -> 0.003887011
.qf.mkt.vol_gjr:{[w;p]
    .qf.mkt.vol_model_run[`gjr;w;p;{[q]
        .qf.mkt.vol_check_scale[`gjr;q];
        .qf.mkt.vol_model_params[`gjr;.qf.mkt.vol_gjr_valid;q]};.qf.mkt.vol_garch_vol]};

/ The registry rows of measures 37-39. A model's params default is an empty list: the key is declared so p`params
/ is accepted, and it is refused by name when it is not supplied.
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`ewma;`book;`time`mid;.qf.mkt.vol_grid_defaults,`halflife`horizon`scale!(30f;1;`forecast);2;`vol;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind`fit!(`garch;`book;`time`mid;.qf.mkt.vol_grid_defaults,`params`horizon`scale!(();1;`forecast);30;`vol;`model;`.qf.mkt.vol_garch_fit);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind`fit!(`gjr;`book;`time`mid;.qf.mkt.vol_grid_defaults,`params`horizon`scale!(();1;`forecast);30;`vol;`model;`.qf.mkt.vol_gjr_fit);
