// test_volatility_models.q - tests for src/market_data/volatility_models.q and volatility_forecast.q, measures 37-42 of
// #3064: EWMA, GARCH, GJR-GARCH, HAR-RV, the Kalman stochastic-volatility filter and the Hawkes intensity. A recursion is
// checked against a hand computation (or a plain loop) for given parameters; a fit against data SIMULATED with fixed
// parameters, within a stated tolerance. The simulations draw no `?`: normals come from a Park-Miller generator
// (integer arithmetic, so identical on KDB-X and PeachQ) through the inverse normal CDF, so the data is the same on both
// and the tolerances are about the estimator, not about a seed.

/ n uniforms in (0,1) from the Park-Miller generator x -> 16807 x mod (2^31-1).
.qt.qf.mkt.volatility_models.uniforms:{[n;seed] (1_ {(16807*x) mod 2147483647}\[n;seed])%2147483647f}

/ n standard normals from those uniforms.
.qt.qf.mkt.volatility_models.normals:{[n;seed] .qf.math.inv_ncdf each .qt.qf.mkt.volatility_models.uniforms[n;seed]}

/ A window of mids one second apart whose log returns are r (the first mid is 100).
.qt.qf.mkt.volatility_models.book:{[r]
    ([] time:2026.09.17D10:00:00.000000000+1000000000*til 1+count r; mid:100f*exp 0f,sums r)}

/ The conditional variance after the returns, by an explicit loop: h <- omega + (alpha + gamma [r<0]) r^2 + beta h from the unconditional variance.
.qt.qf.mkt.volatility_models.loop_variance:{[r;omega;alpha;gamma;beta]
    h:omega%(1f-(alpha+beta)+gamma%2f);
    i:0;
    while[i<count r;
        x:r i;
        h:omega+(((alpha+gamma*`float$x<0f)*x*x))+beta*h;
        i+:1];
    h}

/ n returns of a GJR-GARCH(1,1) (GARCH when gamma is 0) driven by the normals z.
.qt.qf.mkt.volatility_models.garch_returns:{[z;omega;alpha;gamma;beta]
    level:omega%(1f-(alpha+beta)+gamma%2f);
    step:{[omega;alpha;gamma;beta;s;e]
        h:omega+((alpha+gamma*`float$(s 1)<0f)*(s 1)*s 1)+beta*s 0;
        (h;(sqrt h)*e)}[omega;alpha;gamma;beta];
    states:step\[(level;(sqrt level)*z 0);1_ z];
    ((sqrt level)*z 0),states[;1]}

/ n returns of a stochastic-volatility model, h_t = mu + phi (h_(t-1)-mu) + sigma z_t, r_t = exp(h_t/2) e_t.
.qt.qf.mkt.volatility_models.sv_returns:{[z;e;mu;phi;sigma]
    first_a:(sigma%sqrt 1f-phi*phi)*z 0;
    a:(enlist first_a),{[phi;sigma;x;y] (phi*x)+sigma*y}[phi;sigma]\[first_a;1_ z];
    (exp 0.5*mu+a)*e}

/ n bucket realised variances of a HAR process: next = (c + bd d + bw mean5 + bm mean22) * lognormal noise of sd sigma.
.qt.qf.mkt.volatility_models.har_series:{[z;c;bd;bw;bm;sigma]
    step:{[c;bd;bw;bm;sigma;rv;e]
        pred:((c+bd*last rv)+bw*avg -5#rv)+bm*avg -22#rv;
        rv,pred*exp (sigma*e)-0.5*sigma*sigma}[c;bd;bw;bm;sigma];
    22_ step/[22#1e-6;z]}

/ The event times, in seconds, of a Hawkes process (baseline mu, branching alpha, decay beta) by Ogata thinning, from uniforms u.
.qt.qf.mkt.volatility_models.hawkes_events:{[u;mu;alpha;beta]
    excite:0f;
    t:0f;
    events:`float$();
    i:0;
    while[i<(count u)-2;
        bound:mu+excite;
        gap:(neg log u i)%bound;
        t+:gap;
        excite*:exp neg beta*gap;
        rate:mu+excite;
        if[((u i+1)*bound)<=rate; events,:t; excite+:alpha*beta];
        i+:2];
    events}

/ A book window whose mid changes at each of the given seconds (one tick a time), from a first row at second 0.
.qt.qf.mkt.volatility_models.event_book:{[seconds]
    ns:`long$(0f,seconds)*1e9;
    ([] time:2026.09.17D10:00:00.000000000+ns; mid:100f+0.01*til count ns)}

/ The params that run each model on the 40-row window of test_volatility.q, whatever its fit: valid, and read at its step.
.qt.qf.mkt.volatility_models.params_for:{[name]
    step:0D00:00:01;
    $[name=`garch; enlist[`params]!enlist `omega`alpha`beta`step!(1e-8;0.1;0.8;step);
      name=`gjr; enlist[`params]!enlist `omega`alpha`gamma`beta`step!(1e-8;0.05;0.1;0.8;step);
      name=`kalman; enlist[`params]!enlist `mu`phi`sigma_eta`offset`step!(-12f;0.9;0.3;1e-9;step);
      name=`har; `bucket`weekly`monthly`params!(step;2;4;`c`b_d`b_w`b_m`step`bucket`weekly`monthly!(1e-8;0.3;0.4;0.2;step;step;2;4));
      name=`hawkes; enlist[`params]!enlist `mu`alpha`beta!(0.5;0.5;1f);
      (::)]}

/ The fixtures of the fitted models for the registry-wide tests of test_volatility.q: the 40-row book and each model's params.
.qt.qf.mkt.volatility_models.fixtures:{[]
    names:`garch`gjr`kalman`har`hawkes;
    names!{[n] (.qt.qf.mkt.volatility.rich_book[]; .qt.qf.mkt.volatility_models.params_for n)} each names}

/ Parameters for the recursions: valid GARCH and GJR dictionaries, read at one second.
.qt.qf.mkt.volatility_models.garch_params:{[] `omega`alpha`beta`step!(2e-6;0.1;0.8;0D00:00:01)}
.qt.qf.mkt.volatility_models.gjr_params:{[] `omega`alpha`gamma`beta`step!(2e-6;0.05;0.2;0.8;0D00:00:01)}

/ A fit's estimate within a tolerance of the truth, with the label naming the parameter.
.qt.qf.mkt.volatility_models.near:{[got;want;tol;label]
    .qunit.assertTrue[tol>=abs got-want;label,": ",string[got]," is not within ",string[tol]," of ",string want]}

/ ---- the registry ----

.qt.qf.mkt.volatility_models.test_the_models_are_registered_with_their_fits_and_ewma_without_one:{[t]
    reg:.qf.mkt.vol_measures;
    .qunit.assertEquals[(reg`ewma)`kind;`estimator;"EWMA needs no fit"];
    .qunit.assertTrue[null (reg`ewma)`fit;"and has none"];
    names:`garch`gjr`har`kalman`hawkes;
    rows:reg each names;
    .qunit.assertEquals[rows[;`kind];5#`model;"the five fitted models are models"];
    .qunit.assertEquals[rows[;`fit];`$".qf.mkt.vol_",/:string[names],\:"_fit";"each holds its fit's name"];
    .qunit.assertEquals[.qf.mkt.vol_problems each `ewma,names;6#enlist();"every row is consistent: the fns and the fits are defined"];
    .qunit.assertEquals[rows[;`unit];`vol`vol`vol`vol`rate_per_s;"the units"];
    .qunit.assertTrue[all `params in/: key each rows[;`defaults];"every model declares the params key"]};

/ ---- EWMA ----

.qt.qf.mkt.volatility_models.test_ewma_is_the_normalised_exponentially_weighted_root_of_squared_returns:{[t]
    / returns 0.002 -0.004 0.001, half-life 1 so lambda = 1/2: weights 1/4 1/2 1: var = (1e-6 + 8e-6 + 1e-6)/1.75
    w:.qt.qf.mkt.volatility_models.book 0.002 -0.004 0.001;
    p:enlist[`halflife]!enlist 1f;
    .qt.support.assertApprox[enlist .qf.mkt.vol_ewma[w;p];enlist sqrt 1e-5%1.75;1e-12;"half-life 1"];
    / the horizon scales the variance: four steps are twice the volatility
    .qt.support.assertApprox[enlist .qf.mkt.vol_ewma[w;p,enlist[`horizon]!enlist 4];enlist 2f*sqrt 1e-5%1.75;1e-12;"four steps"];
    / a very long half-life weighs every return alike: the root mean square, which is vol_rv over root n
    flat:.qt.qf.mkt.volatility_models.book 0.002 -0.004 0.001 0.003;
    long_life:.qf.mkt.vol_ewma[flat;enlist[`halflife]!enlist 1e12];
    .qt.support.assertApprox[enlist long_life;enlist (.qf.mkt.vol_rv[flat;::])%2f;1e-9;"equal weights are rv over root n"];
    / a window that never moves has no volatility; one row has no return
    .qunit.assertEquals[.qf.mkt.vol_ewma[.qt.qf.mkt.volatility_models.book 5#0f;::];0f;"a flat mid"];
    .qunit.assertTrue[null .qf.mkt.vol_ewma[.qt.qf.mkt.volatility_models.book 0#0f;::];"one row"]};

.qt.qf.mkt.volatility_models.test_ewma_refuses_a_nonpositive_halflife_or_a_fractional_horizon_by_name:{[t]
    w:.qt.qf.mkt.volatility_models.book 0.002 -0.004 0.001;
    .qunit.assertThrows[{[w] .qf.mkt.vol_ewma[w;enlist[`halflife]!enlist 0f]};w;"vol_ewma: param halflife must be a positive number*";"a zero half-life"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_ewma[w;enlist[`horizon]!enlist 0]};w;"vol_ewma: param horizon must be a whole number*";"a zero horizon"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_ewma[w;enlist[`horizon]!enlist 1.5]};w;"vol_ewma: param horizon must be a whole number*";"a fractional horizon"]};

/ ---- GARCH and GJR: the recursion ----

.qt.qf.mkt.volatility_models.test_the_garch_path_follows_the_recursion_from_the_unconditional_variance:{[t]
    / omega 2e-6, alpha 0.1, beta 0.8: level 2e-5; returns 0.002 -0.004 0.001
    / h2 = 2e-6 + 0.1*4e-6 + 0.8*2e-5 = 1.84e-5; h3 = 2e-6 + 0.1*1.6e-5 + 0.8*1.84e-5 = 1.832e-5; h4 = 2e-6 + 0.1*1e-6 + 0.8*1.832e-5 = 1.6756e-5
    h:.qf.mkt.vol_garch_path[0.002 -0.004 0.001;2e-6;0.1;0f;0.8];
    .qt.support.assertApprox[1e5*h;1e5*2e-5 1.84e-5 1.832e-5 1.6756e-5;1e-12;"h1..h4"];
    / GJR with gamma 0.2: level 4e-5; only the second return is negative, so it counts alpha + gamma = 0.25
    / h2 = 2e-6 + 0.05*4e-6 + 0.8*4e-5 = 3.42e-5; h3 = 2e-6 + 0.25*1.6e-5 + 0.8*3.42e-5 = 3.336e-5; h4 = 2e-6 + 0.05*1e-6 + 0.8*3.336e-5 = 2.8738e-5
    g:.qf.mkt.vol_garch_path[0.002 -0.004 0.001;2e-6;0.05;0.2;0.8];
    .qt.support.assertApprox[1e5*g;1e5*4e-5 3.42e-5 3.336e-5 2.8738e-5;1e-12;"the asymmetric path"]};

.qt.qf.mkt.volatility_models.test_garch_and_gjr_measures_run_the_recursion_on_the_windows_returns:{[t]
    z:.qt.qf.mkt.volatility_models.normals[60;4711];
    r:0.001*z;
    w:.qt.qf.mkt.volatility_models.book r;
    gp:.qt.qf.mkt.volatility_models.garch_params[];
    want:sqrt .qt.qf.mkt.volatility_models.loop_variance[r;gp`omega;gp`alpha;0f;gp`beta];
    got:.qf.mkt.vol_garch[w;enlist[`params]!enlist gp];
    .qt.support.assertApprox[enlist got%want;enlist 1f;1e-9;"GARCH against a plain loop"];
    jp:.qt.qf.mkt.volatility_models.gjr_params[];
    wantj:sqrt .qt.qf.mkt.volatility_models.loop_variance[r;jp`omega;jp`alpha;jp`gamma;jp`beta];
    gotj:.qf.mkt.vol_gjr[w;enlist[`params]!enlist jp];
    .qt.support.assertApprox[enlist gotj%wantj;enlist 1f;1e-9;"GJR against a plain loop"];
    / identities: a GJR with no asymmetry is the GARCH, and the dispatcher is the direct call
    symmetric:`omega`alpha`gamma`beta`step!(gp`omega;gp`alpha;0f;gp`beta;0D00:00:01);
    .qt.support.assertApprox[enlist .qf.mkt.vol_gjr[w;enlist[`params]!enlist symmetric]%got;enlist 1f;1e-12;"gamma 0 is GARCH"];
    .qunit.assertEquals[.qf.mkt.vol_measure[`garch;w;enlist[`params]!enlist gp];got;"through the dispatcher"]};

.qt.qf.mkt.volatility_models.test_the_horizon_sums_the_forecasts_of_the_next_steps:{[t]
    z:.qt.qf.mkt.volatility_models.normals[50;99];
    w:.qt.qf.mkt.volatility_models.book 0.001*z;
    gp:.qt.qf.mkt.volatility_models.garch_params[];
    / E h(n+k+1) = omega + (alpha+beta) E h(n+k): three steps are h1 + h2 + h3
    h1:.qt.qf.mkt.volatility_models.loop_variance[0.001*z;gp`omega;gp`alpha;0f;gp`beta];
    h2:(gp`omega)+((gp`alpha)+gp`beta)*h1;
    h3:(gp`omega)+((gp`alpha)+gp`beta)*h2;
    got:.qf.mkt.vol_garch[w;`params`horizon!(gp;3)];
    .qt.support.assertApprox[enlist got%sqrt h1+h2+h3;enlist 1f;1e-9;"three steps of GARCH"];
    one:.qf.mkt.vol_garch[w;enlist[`params]!enlist gp];
    .qt.support.assertApprox[enlist one%sqrt h1;enlist 1f;1e-9;"one step"];
    / EWMA is the flat case: persistence 1, so n steps is sqrt n times one
    e1:.qf.mkt.vol_ewma[w;::];
    .qt.support.assertApprox[enlist .qf.mkt.vol_ewma[w;enlist[`horizon]!enlist 9]%e1;enlist 3f;1e-12;"nine EWMA steps"]};

.qt.qf.mkt.volatility_models.test_gjr_reads_a_fall_as_more_volatile_than_the_same_rise:{[t]
    / the same absolute returns in the mirrored order: only the signs differ, and gamma>0 weighs a negative return more
    z:.qt.qf.mkt.volatility_models.normals[60;7];
    r:0.001*z;
    p:enlist[`params]!enlist .qt.qf.mkt.volatility_models.gjr_params[];
    down:.qf.mkt.vol_gjr[.qt.qf.mkt.volatility_models.book neg abs r;p];
    up:.qf.mkt.vol_gjr[.qt.qf.mkt.volatility_models.book abs r;p];
    .qunit.assertTrue[down>up;"a fall raises the next volatility by more than the same rise"];
    g:enlist[`params]!enlist .qt.qf.mkt.volatility_models.garch_params[];
    .qt.support.assertApprox[enlist .qf.mkt.vol_garch[.qt.qf.mkt.volatility_models.book neg abs r;g];enlist .qf.mkt.vol_garch[.qt.qf.mkt.volatility_models.book abs r;g];1e-12;"GARCH cannot tell them apart"]};

/ ---- a fitted model is refused without its fit ----

.qt.qf.mkt.volatility_models.test_a_model_is_refused_by_name_without_params_or_with_unusable_ones:{[t]
    w:.qt.qf.mkt.volatility_models.book 0.001*.qt.qf.mkt.volatility_models.normals[60;5];
    run:{[w;name;p] .qf.mkt.vol_measure[name;w;p]};
    each_model:`garch`gjr`har`kalman`hawkes;
    msgs:{[w;name] .[{[w;name] .qf.mkt.vol_measure[name;w;::]; ""};(w;name);{x}]}[w] each each_model;
    expect:{"vol_",string[x],": param params is required - the dictionary .qf.mkt.vol_",string[x],"_fit returns*"} each each_model;
    .qunit.assertEquals[msgs like' expect;5#1b;"no params: each refuses by name and says which fit makes them"];
    gp:.qt.qf.mkt.volatility_models.garch_params[];
    .qunit.assertThrows[run[w;`garch];enlist[`params]!enlist (`omega`alpha)!(1e-6;0.1);"vol_garch: param params lacks beta";"a missing key"];
    .qunit.assertThrows[run[w;`garch];enlist[`params]!enlist gp,enlist[`alpha]!enlist 0.2 0.3;"vol_garch: param params must be numbers*";"a vector where a number belongs"];
    .qunit.assertThrows[run[w;`garch];enlist[`params]!enlist gp,enlist[`beta]!enlist 0n;"vol_garch: param params must be finite numbers*";"a null parameter"]};

.qt.qf.mkt.volatility_models.test_params_outside_the_constraints_are_refused_not_run:{[t]
    w:.qt.qf.mkt.volatility_models.book 0.001*.qt.qf.mkt.volatility_models.normals[60;5];
    gp:.qt.qf.mkt.volatility_models.garch_params[];
    jp:.qt.qf.mkt.volatility_models.gjr_params[];
    g:{[w;f] .qf.mkt.vol_garch[w;enlist[`params]!enlist f]}[w];
    j:{[w;f] .qf.mkt.vol_gjr[w;enlist[`params]!enlist f]}[w];
    .qunit.assertThrows[g;gp,enlist[`omega]!enlist 0f;"vol_garch: param params is outside the model's constraints - omega must be positive";"omega 0"];
    .qunit.assertThrows[g;gp,enlist[`alpha]!enlist -0.1;"vol_garch: param params is outside the model's constraints - alpha must not be negative";"alpha < 0"];
    .qunit.assertThrows[g;gp,`alpha`beta!(0.2;0.8);"vol_garch: param params is outside the model's constraints - alpha+beta must be below 1*";"alpha+beta = 1"];
    .qunit.assertThrows[j;jp,enlist[`gamma]!enlist -0.1;"vol_gjr: param params is outside the model's constraints - alpha+gamma must not be negative*";"a variance that could go negative"];
    .qunit.assertThrows[j;jp,enlist[`gamma]!enlist 0.9;"vol_gjr: param params is outside the model's constraints - alpha+gamma/2+beta must be below 1*";"persistence above 1"];
    / a fitted dictionary is read at the step it was fitted at
    .qunit.assertThrows[{[w;f] .qf.mkt.vol_garch[w;`params`step!(f;0D00:00:05)]}[w];gp;"vol_garch: param params was fitted at step 0D00:00:01.000000000 but this call reads step 0D00:00:05.000000000";"another step"]};

.qt.qf.mkt.volatility_models.test_every_model_returns_one_float_and_is_null_one_row_below_its_minimum:{[t]
    base:.qt.qf.mkt.volatility.rich_book[];
    names:`ewma`garch`gjr`har`kalman`hawkes;
    p:{[n] .qt.qf.mkt.volatility_models.params_for n} each names;
    got:{[w;n;p] .qf.mkt.vol_measure[n;w;p]}[base]'[names;p];
    .qunit.assertEquals[distinct type each got;enlist -9h;"one float atom each"];
    .qunit.assertEquals[where null got;`long$();"none is null on a window that supports it"];
    thin:{[w;n;p] .qf.mkt.vol_measure[n;((((.qf.mkt.vol_measures n)`min_obs)-1)#w);p]}[base]'[names;p];
    .qunit.assertEquals[where not null thin;`long$();"null one row below each declared minimum"]};

/ ---- fits ----

.qt.qf.mkt.volatility_models.test_garch_fit_recovers_the_simulated_parameters_and_keeps_to_the_constraints:{[t]
    / 4000 returns of a GARCH(1,1): omega 5e-8, alpha 0.10, beta 0.85, so a long-run variance of 1e-6
    r:.qt.qf.mkt.volatility_models.garch_returns[.qt.qf.mkt.volatility_models.normals[4000;12345];5e-8;0.10;0f;0.85];
    w:.qt.qf.mkt.volatility_models.book r;
    f:.qf.mkt.vol_garch_fit[w;::];
    near:.qt.qf.mkt.volatility_models.near;
    near[f`alpha;0.10;0.05;"alpha"];
    near[f`beta;0.85;0.08;"beta"];
    near[(f`alpha)+f`beta;0.95;0.04;"persistence"];
    near[((f`omega)%1f-(f`alpha)+f`beta)%1e-6;1f;0.25;"long-run variance over its truth"];
    / the constraints hold whatever the data
    .qunit.assertTrue[(f`omega)>0f;"omega>0"];
    .qunit.assertTrue[((f`alpha)>=0f) and (f`beta)>=0f;"alpha, beta >= 0"];
    .qunit.assertTrue[((f`alpha)+f`beta)<1f;"alpha+beta<1"];
    .qunit.assertEquals[f`step;0D00:00:01;"the step it was fitted at travels with it"];
    .qunit.assertEquals[f`nobs;4000;"returns used"];
    / the fit is deterministic and its dictionary runs the measure
    .qunit.assertEquals[.qf.mkt.vol_garch_fit[w;::];f;"the same history gives the same fit"];
    v:.qf.mkt.vol_garch[w;enlist[`params]!enlist f];
    near[v%1e-3;1f;1f;"the volatility is of the data's order"];
    .qunit.assertTrue[v>0f;"and positive"];
    / the fitted likelihood beats the truth's only by the noise: it is at least as good
    truth:`omega`alpha`gamma`beta!(5e-8;0.10;0f;0.85);
    ll:{[r;par] h:-1_ .qf.mkt.vol_garch_path[r;par`omega;par`alpha;par`gamma;par`beta]; neg 0.5*sum (log h)+(r*r)%h}[r];
    constant:0.5*(count r)*log 2f*.qf.mkt.vol_pi;
    .qunit.assertTrue[(ll truth)<=((f`loglik)+constant)+1e-3;"the fit's likelihood is no worse than the truth's"]};

.qt.qf.mkt.volatility_models.test_gjr_fit_recovers_the_simulated_asymmetry:{[t]
    / omega 5e-8, alpha 0.04, gamma 0.10, beta 0.85: persistence 0.94
    r:.qt.qf.mkt.volatility_models.garch_returns[.qt.qf.mkt.volatility_models.normals[4000;12345];5e-8;0.04;0.10;0.85];
    f:.qf.mkt.vol_gjr_fit[.qt.qf.mkt.volatility_models.book r;::];
    near:.qt.qf.mkt.volatility_models.near;
    near[f`alpha;0.04;0.05;"alpha"];
    near[f`gamma;0.10;0.06;"gamma"];
    near[f`beta;0.85;0.08;"beta"];
    near[((f`alpha)+(f`beta))+(f`gamma)%2f;0.94;0.05;"persistence"];
    .qunit.assertTrue[(f`gamma)>0f;"the leverage effect has the right sign"];
    .qunit.assertTrue[((f`alpha)+f`gamma)>=0f;"alpha+gamma>=0: the variance stays positive"];
    .qunit.assertTrue[(((f`alpha)+f`beta)+(f`gamma)%2f)<1f;"persistence below 1"];
    .qunit.assertTrue[(f`omega)>0f;"omega>0"];
    .qunit.assertEquals[key f;`omega`alpha`gamma`beta`loglik`nobs`iter`step;"the dictionary the measure reads"]};

.qt.qf.mkt.volatility_models.test_a_fit_on_data_with_no_garch_effect_still_satisfies_the_constraints:{[t]
    / independent returns: alpha has nothing to find and the optimiser may push to the boundary, never past it
    r:0.001*.qt.qf.mkt.volatility_models.normals[1500;31];
    f:.qf.mkt.vol_garch_fit[.qt.qf.mkt.volatility_models.book r;::];
    .qunit.assertTrue[((f`omega)>0f) and ((f`alpha)>=0f) and ((f`beta)>=0f) and ((f`alpha)+f`beta)<1f;"a point inside the constraint region"];
    .qunit.assertTrue[all not null f`omega`alpha`beta;"and a finite one"]};

.qt.qf.mkt.volatility_models.test_a_fit_refuses_a_short_or_motionless_history_and_a_missing_toolkit_by_name:{[t]
    short:.qt.qf.mkt.volatility_models.book 0.001*.qt.qf.mkt.volatility_models.normals[50;3];
    .qunit.assertThrows[{[w] .qf.mkt.vol_garch_fit[w;::]};short;"vol_garch_fit: the history gives 50 returns and a fit needs at least 100";"too short"];
    still:.qt.qf.mkt.volatility_models.book 200#0f;
    .qunit.assertThrows[{[w] .qf.mkt.vol_gjr_fit[w;::]};still;"vol_gjr_fit: the history does not move, there is nothing to fit";"a flat mid"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_garch_fit[w;enlist[`bandwidth]!enlist 3]};short;"vol_garch_fit: unknown option(s) bandwidth*";"an unknown param"];
    / a toolkit that is not there is a refusal that names the files, and the root is put back
    saved:.qf.mkt.vol_ml_root;
    saved_from:.qf.mkt.vol_ml_loaded_from;
    `.qf.mkt.vol_ml_root set "no/such/toolkit";
    r:@[{.qf.mkt.vol_ml_require`vol_garch_fit};::;{x}];
    `.qf.mkt.vol_ml_root set saved;
    `.qf.mkt.vol_ml_loaded_from set saved_from;
    .qunit.assertTrue[r like "*no/such/toolkit/ml/ml.q*";"names the toolkit and what is missing"];
    .qunit.assertTrue[.qf.mkt.vol_ml_require`vol_garch_fit;"and the real one loads"]};

.qt.qf.mkt.volatility_models.test_lib_ml_root_follows_uqf_root_not_the_working_directory:{[t]
    saved:getenv`UQF_ROOT;
    setenv[`UQF_ROOT;"/some/home"];
    r:(.qf.mkt.ml_at "lib/ml";.qf.mkt.ml_at "/abs/ml");
    setenv[`UQF_ROOT;saved];
    .qunit.assertEquals[r 0;"/some/home/lib/ml";"a relative root is read under UQF_ROOT"];
    .qunit.assertEquals[r 1;"/abs/ml";"an absolute root is left alone"]};

/ ---- HAR-RV ----

.qt.qf.mkt.volatility_models.test_har_forecast_is_the_regression_applied_to_the_latest_buckets:{[t]
    / one return per bucket: rv = 1e-6 4e-6 9e-6 4e-6; weekly 2, monthly 3
    / d = 4e-6, w = mean(9e-6, 4e-6) = 6.5e-6, m = mean(4e-6, 9e-6, 4e-6) = 17e-6/3
    / forecast = 1e-7 + 0.3*4e-6 + 0.4*6.5e-6 + 0.2*17e-6/3 = 5.03333e-6
    w:.qt.qf.mkt.volatility_models.book 0.001 0.002 -0.003 0.002;
    f:`c`b_d`b_w`b_m`step`bucket`weekly`monthly!(1e-7;0.3;0.4;0.2;0D00:00:01;0D00:00:01;2;3);
    p:`bucket`weekly`monthly`params!(0D00:00:01;2;3;f);
    want_var:1e-7+(1.2e-6+(2.6e-6+(0.2*(17e-6%3f))));
    .qt.support.assertApprox[enlist (.qf.mkt.vol_har[w;p])%sqrt want_var;enlist 1f;1e-12;"c + b_d d + b_w w + b_m m"];
    / two returns a bucket: the buckets are aligned to the LAST return, so the oldest return is dropped
    w5:.qt.qf.mkt.volatility_models.book 0.009 0.001 0.002 -0.003 0.002 0.001 0.002;
    f2:f,`bucket`weekly`monthly!(0D00:00:02;1;2);
    got:.qf.mkt.vol_har[w5;`bucket`weekly`monthly`params`step!(0D00:00:02;1;2;f2;0D00:00:01)];
    / buckets (0.001,0.002) (-0.003,0.002) (0.001,0.002): rv 5e-6 13e-6 5e-6 (0.009 is dropped); d = 5e-6, w = 5e-6, m = 9e-6
    want:sqrt ((1e-7+(0.3*5e-6))+(0.4*5e-6))+0.2*9e-6;
    .qt.support.assertApprox[enlist got%want;enlist 1f;1e-12;"aligned to the last return"];
    / fewer than `monthly` buckets: null
    .qunit.assertTrue[null .qf.mkt.vol_har[.qt.qf.mkt.volatility_models.book 0.001 0.002;p];"two buckets are fewer than three"];
    / a forecast below zero reads as zero variance
    neg_c:f,enlist[`c]!enlist -1f;
    .qunit.assertEquals[.qf.mkt.vol_har[w;`bucket`weekly`monthly`params!(0D00:00:01;2;3;neg_c)];0f;"floored at zero"]};

.qt.qf.mkt.volatility_models.test_bucket_variances_partition_the_realised_variance:{[t]
    r:0.001*.qt.qf.mkt.volatility_models.normals[40;17];
    rv:.qf.mkt.vol_har_buckets[r;4];
    .qunit.assertEquals[count rv;10;"ten buckets of four"];
    .qt.support.assertApprox[enlist (sum rv)%sum r*r;enlist 1f;1e-12;"the buckets sum to the realised variance"];
    / seven returns in buckets of three: the oldest one is dropped, two buckets
    .qt.support.assertApprox[1e6*.qf.mkt.vol_har_buckets[1 2 3 4 5 6 7f;3];1e6*29 110f;1e-9;"(2,3,4) -> 29 and (5,6,7) -> 110"]};

/ A window of 3000 simulated HAR buckets (one return each, signs from another stream) and the sampling it is read at.
.qt.qf.mkt.volatility_models.har_window:{[]
    / next = (1e-7 + 0.3 d + 0.4 w + 0.2 m) * lognormal noise (sd 0.3)
    rv:.qt.qf.mkt.volatility_models.har_series[.qt.qf.mkt.volatility_models.normals[3000;4242];1e-7;0.3;0.4;0.2;0.3];
    r:(signum .qt.qf.mkt.volatility_models.normals[count rv;99])*sqrt rv;
    .qt.qf.mkt.volatility_models.book r}

.qt.qf.mkt.volatility_models.test_har_fit_recovers_the_simulated_loadings_and_carries_its_sampling:{[t]
    w:.qt.qf.mkt.volatility_models.har_window[];
    sampling:`bucket`weekly`monthly!(0D00:00:01;5;22);
    f:.qf.mkt.vol_har_fit[w;sampling];
    near:.qt.qf.mkt.volatility_models.near;
    near[f`b_d;0.3;0.1;"b_d"];
    near[f`b_w;0.4;0.1;"b_w"];
    near[f`b_m;0.2;0.1;"b_m"];
    near[(f`c)%1e-7;1f;0.4;"the intercept over its truth"];
    near[((f`b_d)+(f`b_w))+f`b_m;0.9;0.1;"the loadings' sum"];
    .qunit.assertTrue[((f`r2)>0f) and (f`r2)<1f;"r2 is a share"];
    .qunit.assertEquals[.qf.mkt.vol_har_fit[w;sampling];f;"deterministic"];
    / the sampling travels with the fit and the measure refuses another
    .qunit.assertEquals[(f`bucket;f`weekly;f`monthly);(0D00:00:01;5;22);"fitted at its sampling"];
    .qunit.assertThrows[{[w;f] .qf.mkt.vol_har[w;`bucket`weekly`monthly`params!(0D00:00:01;5;10;f)]}[w];f;"vol_har: param params was fitted at monthly 22 but this call reads monthly 10";"another look-back"]};

.qt.qf.mkt.volatility_models.test_har_fit_is_the_least_squares_solution_its_residuals_are_orthogonal_to_the_regressors:{[t]
    w:.qt.qf.mkt.volatility_models.har_window[];
    f:.qf.mkt.vol_har_fit[w;`bucket`weekly`monthly!(0D00:00:01;5;22)];
    series:.qf.mkt.vol_har_buckets[.qf.mkt.vol_returns[w;enlist[`step]!enlist 0D00:00:01];1];
    comp:.qf.mkt.vol_har_components[series;5;22];
    y:series 22+til (count series)-22;
    x_d:-1_ comp`d;
    x_w:-1_ comp`w;
    x_m:-1_ comp`m;
    fitted:((f`c)+((f`b_d)*x_d))+(((f`b_w)*x_w)+((f`b_m)*x_m));
    resid:y-fitted;
    scale:avg y;
    n:count y;
    .qt.support.assertApprox[enlist (sum resid)%n*scale;enlist 0f;1e-8;"residuals sum to zero"];
    .qt.support.assertApprox[enlist (sum resid*x_d)%n*scale*scale;enlist 0f;1e-8;"orthogonal to the daily"];
    .qt.support.assertApprox[enlist (sum resid*x_w)%n*scale*scale;enlist 0f;1e-8;"orthogonal to the weekly"];
    .qt.support.assertApprox[enlist (sum resid*x_m)%n*scale*scale;enlist 0f;1e-8;"orthogonal to the monthly"];
    spread:y-avg y;
    .qt.support.assertApprox[enlist 1f-((sum resid*resid)%sum spread*spread);enlist f`r2;1e-9;"r2 from the residuals"]};

.qt.qf.mkt.volatility_models.test_har_refuses_a_sampling_that_is_not_whole_buckets_and_a_history_that_is_too_short:{[t]
    w:.qt.qf.mkt.volatility_models.book 0.001*.qt.qf.mkt.volatility_models.normals[200;8];
    .qunit.assertThrows[{[w] .qf.mkt.vol_har_fit[w;`bucket`weekly`monthly!(0D00:00:02.500000000;2;4)]};w;"vol_har_fit: param bucket must be a whole number of steps, at least one";"2.5 steps a bucket"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_har_fit[w;`bucket`weekly`monthly!(0D00:00:01;6;4)]};w;"vol_har_fit: param monthly must be a whole number, not below weekly (6)";"weekly above monthly"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_har_fit[w;`bucket`weekly`monthly!(0D00:00:10;5;22)]};w;"vol_har_fit: the history gives 20 buckets and a fit needs at least 42";"too few buckets"]};

/ lsq gave nulls for a singular design on KDB-X, finite garbage on PeachQ: the rank is checked, the same on both.
.qt.qf.mkt.volatility_models.test_har_refuses_collinear_components_and_accepts_independent_ones:{[t]
    w:([] time:2026.09.17D10:00:00+1000000000*til 200;mid:100f*exp sums 0.001*(sin 1.7*til 200));
    .qunit.assertThrows[{[w] .qf.mkt.vol_har_fit[w;`bucket`weekly`monthly!(0D00:00:02;2;4)]};w;"vol_har_fit: the regression is singular*";"a periodic series makes the components collinear"];
    .qunit.assertTrue[.qf.mkt.vol_har_collinear (1 2 3f;2 4.000000000000001 6f);"a near-copy row is collinear"];
    .qunit.assertTrue[not .qf.mkt.vol_har_collinear (1 1 1f;1 2 3f;1 4 9f);"independent rows are not"]};

/ ---- Kalman stochastic volatility ----

.qt.qf.mkt.volatility_models.test_kalman_forecast_is_the_filtered_log_variance_carried_one_step:{[t]
    / with phi = 0 the state is independent of the data: m = 0 and P = sigma^2 every step, so the forecast is exp(mu + sigma^2/2)
    r:0.001*.qt.qf.mkt.volatility_models.normals[40;21];
    w:.qt.qf.mkt.volatility_models.book r;
    f:`mu`phi`sigma_eta`offset`step!(-13f;0f;0.4;1e-12;0D00:00:01);
    .qt.support.assertApprox[enlist (.qf.mkt.vol_kalman[w;enlist[`params]!enlist f])%sqrt exp -13f+0.5*0.16;enlist 1f;1e-12;"phi 0"];
    / one observation by hand, phi 0.5, sigma 0.4: P1 = 0.16/(1-0.25) = 0.2133333, F = P1 + pi^2/2, K = P1/F,
    / a1 = K z1, m2 = 0.5 a1, P2 = 0.25 P1 (1-K) + 0.16; the forecast is exp(mu + m2 + P2/2)
    p1:0.16%0.75;
    gain:p1%(p1+((.qf.mkt.vol_pi*.qf.mkt.vol_pi)%2f));
    z1:((log 1e-12+(0.002*0.002))+1.2703628454614782)+13f;
    m2:0.5*(gain*z1);
    p2:(0.25*(p1*(1f-gain)))+0.16;
    / the measure filters every return of its window, so the hand value is the filter's own on one observation
    mp:.qf.mkt.vol_kalman_filter[enlist z1;0.5;0.16;(.qf.mkt.vol_pi*.qf.mkt.vol_pi)%2f];
    .qt.support.assertApprox[enlist mp[0;1];enlist m2;1e-12;"the predicted mean after one observation"];
    .qt.support.assertApprox[enlist mp[1;1];enlist p2;1e-12;"the predicted variance after one observation"];
    .qt.support.assertApprox[enlist mp[1;0];enlist p1;1e-12;"the first predicted variance is the stationary one"]};

.qt.qf.mkt.volatility_models.test_kalman_fit_recovers_the_simulated_log_variance_process:{[t]
    / 6000 returns, mu = ln 1e-6, phi 0.9, sigma_eta 0.5: quasi-likelihood is rough, so the tolerances are wide
    r:.qt.qf.mkt.volatility_models.sv_returns[.qt.qf.mkt.volatility_models.normals[6000;12345];.qt.qf.mkt.volatility_models.normals[6000;777];log 1e-6;0.9;0.5];
    w:.qt.qf.mkt.volatility_models.book r;
    f:.qf.mkt.vol_kalman_fit[w;::];
    near:.qt.qf.mkt.volatility_models.near;
    near[f`mu;log 1e-6;0.3;"mu"];
    near[f`phi;0.9;0.06;"phi"];
    near[f`sigma_eta;0.5;0.2;"sigma_eta"];
    .qunit.assertTrue[((abs f`phi)<1f) and ((f`sigma_eta)>0f) and (f`offset)>0f;"phi inside (-1,1), sigma_eta>0, offset>0"];
    .qunit.assertEquals[.qf.mkt.vol_kalman_fit[w;::];f;"deterministic"];
    v:.qf.mkt.vol_kalman[w;enlist[`params]!enlist f];
    .qunit.assertTrue[(v>1e-4) and v<1e-2;"the next volatility is of the data's order"]};

.qt.qf.mkt.volatility_models.test_kalman_refuses_a_nonstationary_or_degenerate_parameter_set_by_name:{[t]
    w:.qt.qf.mkt.volatility_models.book 0.001*.qt.qf.mkt.volatility_models.normals[60;5];
    good:`mu`phi`sigma_eta`offset`step!(-13f;0.9;0.3;1e-9;0D00:00:01);
    k:{[w;f] .qf.mkt.vol_kalman[w;enlist[`params]!enlist f]}[w];
    .qunit.assertThrows[k;good,enlist[`phi]!enlist 1f;"vol_kalman: param params is outside the model's constraints - phi must be inside (-1,1)*";"phi 1"];
    .qunit.assertThrows[k;good,enlist[`sigma_eta]!enlist 0f;"vol_kalman: param params is outside the model's constraints - sigma_eta must be positive";"sigma 0"];
    .qunit.assertThrows[k;good,enlist[`offset]!enlist 0f;"vol_kalman: param params is outside the model's constraints - offset must be positive";"offset 0"];
    long:.qt.qf.mkt.volatility_models.book 0.001*.qt.qf.mkt.volatility_models.normals[150;5];
    .qunit.assertThrows[{[w] .qf.mkt.vol_kalman_fit[w;enlist[`offset_share]!enlist 0f]};long;"vol_kalman_fit: param offset_share must be a positive number*";"offset share 0"]};

/ ---- Hawkes intensity ----

.qt.qf.mkt.volatility_models.test_hawkes_intensity_is_the_baseline_plus_the_decaying_excitation_of_the_windows_changes:{[t]
    / mid changes at 1 s and 2 s, the window ends at 2 s: mu + alpha beta (exp(-beta) + 1) with mu 0.2, alpha 0.5, beta 1
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*0 1 2;mid:100 101 102f);
    p:enlist[`params]!enlist `mu`alpha`beta!(0.2;0.5;1f);
    .qt.support.assertApprox[enlist .qf.mkt.vol_hawkes[w;p];enlist 0.2+0.5*(exp -1f)+1f;1e-12;"two events"];
    / no change: the baseline alone
    .qunit.assertEquals[.qf.mkt.vol_hawkes[([] time:2026.09.17D10:00:00.000000000+1000000000*0 1 2;mid:100 100 100f);p];0.2;"no events"];
    / a branching ratio of 0 is the Poisson process whatever beta is
    .qunit.assertEquals[.qf.mkt.vol_hawkes[w;enlist[`params]!enlist `mu`alpha`beta!(0.2;0f;7f)];0.2;"alpha 0"];
    / an event right at the window's end contributes alpha beta in full
    near_end:([] time:2026.09.17D10:00:00.000000000+1000000000*0 5;mid:100 101f);
    .qt.support.assertApprox[enlist .qf.mkt.vol_hawkes[near_end;p];enlist 0.2+0.5;1e-12;"an event at the end"]};

.qt.qf.mkt.volatility_models.test_the_hawkes_likelihood_is_the_poisson_one_when_nothing_is_excited:{[t]
    / alpha 0: -(n log mu - mu T)/n for any beta
    tau:0.5 1.2 2.9 3.4;
    got:.qf.mkt.vol_hawkes_nll[tau;5f;0.7;0f;3f];
    .qt.support.assertApprox[enlist got;enlist neg ((4*log 0.7)-0.7*5f)%4f;1e-12;"Poisson"];
    / one event at 1 with T = 2, mu 0.5, alpha 0.5, beta 1: log(mu) - mu T - alpha (1 - exp(-1)) over n = 1
    one:.qf.mkt.vol_hawkes_nll[enlist 1f;2f;0.5;0.5;1f];
    .qt.support.assertApprox[enlist one;enlist neg (log 0.5)-(0.5*2f)+0.5*1f-exp -1f;1e-12;"a single event"]};

.qt.qf.mkt.volatility_models.test_hawkes_fit_recovers_the_simulated_process:{[t]
    / ~3700 events of mu 0.3 /s, alpha 0.5, beta 2 /s by thinning
    events:.qt.qf.mkt.volatility_models.hawkes_events[.qt.qf.mkt.volatility_models.uniforms[12000;31337];0.3;0.5;2f];
    w:.qt.qf.mkt.volatility_models.event_book events;
    f:.qf.mkt.vol_hawkes_fit[w;::];
    near:.qt.qf.mkt.volatility_models.near;
    near[f`mu;0.3;0.05;"mu"];
    near[f`alpha;0.5;0.1;"alpha"];
    near[f`beta;2f;0.4;"beta"];
    .qunit.assertTrue[((f`mu)>0f) and ((f`alpha)>=0f) and ((f`alpha)<1f) and (f`beta)>0f;"inside the constraints"];
    .qunit.assertEquals[.qf.mkt.vol_hawkes_fit[w;::];f;"deterministic"];
    .qunit.assertEquals[f`nobs;count events;"every event used (the mid moved at each)"];
    / the model's stationary rate mu/(1-alpha) is the data's event rate
    rate:(count events)%last events;
    near[rate%((f`mu)%(1f-f`alpha));1f;0.1;"stationary rate over the observed rate"];
    lambda:.qf.mkt.vol_hawkes[w;enlist[`params]!enlist f];
    .qunit.assertTrue[lambda>=f`mu;"the intensity is at least the baseline"]};

.qt.qf.mkt.volatility_models.test_hawkes_refuses_few_events_and_a_branching_ratio_of_one_by_name:{[t]
    few:.qt.qf.mkt.volatility_models.event_book 1 2 3 5 8 13f;
    .qunit.assertThrows[{[w] .qf.mkt.vol_hawkes_fit[w;::]};few;"vol_hawkes_fit: the history has 6 mid changes and a fit needs at least 30";"too few events"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_hawkes[w;enlist[`params]!enlist `mu`alpha`beta!(0.2;1f;1f)]};few;"vol_hawkes: param params is outside the model's constraints - alpha must be in*";"alpha 1"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_hawkes[w;enlist[`params]!enlist `mu`alpha`beta!(0f;0.5;1f)]};few;"vol_hawkes: param params is outside the model's constraints - mu must be positive";"mu 0"]};

/ ---- scale: the next return's volatility (the default) or the window's own ----

/ The sum of the conditional variances h_1 .. h_n the returns are drawn under, by an explicit loop: h_1 the unconditional variance, then
/ h <- omega + (alpha + gamma [r<0]) r^2 + beta h after each return.
.qt.qf.mkt.volatility_models.loop_total:{[r;omega;alpha;gamma;beta]
    h:omega%1f-(alpha+beta)+gamma%2f;
    total:0f;
    i:0;
    while[i<count r;
        total+:h;
        h:omega+((alpha+gamma*r[i]<0f)*r[i]*r[i])+beta*h;
        i+:1];
    total}

.qt.qf.mkt.volatility_models.test_ewma_on_the_window_scale_is_worked_by_hand:{[t]
    / returns .01, -.02, .03 and a half-life of one return (lambda 1/2): v1 = 1e-4, v2 = .5e-4 + .5e-4 = 1e-4, v3 = .5e-4 + .5*4e-4 = 2.5e-4
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*til 4; mid:100f*exp 0 0.01 -0.01 0.02);
    p:`halflife`scale!(1f;`window);
    .qt.support.assertApprox[enlist .qf.mkt.vol_ewma[w;p];enlist sqrt 4.5e-4;1e-12;"the root of v1+v2+v3 = 4.5e-4"];
    .qt.support.assertApprox[enlist .qf.mkt.vol_measure[`ewma;w;p];enlist sqrt 4.5e-4;1e-12;"through the dispatcher"];
    d:.qf.mkt.vol_ewma[w;enlist[`halflife]!enlist 1f];
    .qt.support.assertApprox[enlist d;enlist .qf.mkt.vol_ewma[w;`halflife`scale!(1f;`forecast)];1e-15;"forecast is the default, unchanged"];
    / the forecast is the normalised weighted variance of the three: (4e-4*1+... ) = (1e-4*.25 + 4e-4*.5 + 9e-4)/1.75 with weights .25 .5 1
    .qt.support.assertApprox[enlist d;enlist sqrt ((1e-4*0.25)+(4e-4*0.5)+9e-4)%1.75;1e-12;"and still the next return's volatility"]};

.qt.qf.mkt.volatility_models.test_garch_and_gjr_on_the_window_scale_are_the_root_of_the_summed_conditional_variances:{[t]
    r:0.001*.qt.qf.mkt.volatility_models.normals[60;4711];
    w:.qt.qf.mkt.volatility_models.book r;
    lr:1_deltas log w`mid;
    gp:.qt.qf.mkt.volatility_models.garch_params[];
    got:.qf.mkt.vol_garch[w;`params`scale!(gp;`window)];
    .qt.support.assertApprox[enlist got;enlist sqrt .qt.qf.mkt.volatility_models.loop_total[lr;gp`omega;gp`alpha;0f;gp`beta];1e-9;"GARCH against a plain loop"];
    jp:.qt.qf.mkt.volatility_models.gjr_params[];
    gotj:.qf.mkt.vol_gjr[w;`params`scale!(jp;`window)];
    .qt.support.assertApprox[enlist gotj;enlist sqrt .qt.qf.mkt.volatility_models.loop_total[lr;jp`omega;jp`alpha;jp`gamma;jp`beta];1e-9;"GJR against a plain loop"];
    base:.qf.mkt.vol_garch[w;enlist[`params]!enlist gp];
    .qunit.assertEquals[base;.qf.mkt.vol_garch[w;`params`scale!(gp;`forecast)];"the forecast scale is the default"];
    .qunit.assertTrue[base<>got;"and the two scales answer different questions"]};

.qt.qf.mkt.volatility_models.test_an_unknown_scale_is_refused_and_a_horizon_is_refused_under_the_window_scale:{[t]
    r:0.001*.qt.qf.mkt.volatility_models.normals[60;4711];
    w:.qt.qf.mkt.volatility_models.book r;
    gp:.qt.qf.mkt.volatility_models.garch_params[];
    .qunit.assertThrows[{[a] .qf.mkt.vol_garch[a 0;`params`scale!(a 1;`daily)]};(w;gp);"vol_garch: param scale must be one of forecast, window";"an unknown scale"];
    .qunit.assertThrows[{[a] .qf.mkt.vol_ewma[a 0;enlist[`scale]!enlist `daily]};enlist w;"vol_ewma: param scale must be one of forecast, window";"an unknown scale on ewma"];
    jp:.qt.qf.mkt.volatility_models.gjr_params[];
    .qunit.assertThrows[{[a] .qf.mkt.vol_gjr[a 0;`params`scale`horizon!(a 1;`window;5)]};(w;jp);"vol_gjr: param horizon applies to scale forecast only*";"a horizon under the window scale"];
    .qunit.assertThrows[{[a] .qf.mkt.vol_ewma[a 0;`scale`horizon!(`window;3)]};enlist w;"vol_ewma: param horizon applies to scale forecast only*";"on ewma too"]};

/ ---- params are refused by the measure's name before the null, on a short window ----

.qt.qf.mkt.volatility_models.test_the_models_refuse_a_bad_param_on_a_short_window_in_the_order_scalars_then_params:{[t]
    short:.qt.qf.mkt.volatility_models.book 0.001*.qt.qf.mkt.volatility_models.normals[3;5];
    .qunit.assertThrows[{[w] .qf.mkt.vol_garch[w;enlist[`horizon]!enlist 0]};short;"vol_garch: param horizon must be a whole number, at least 1";"a scalar is checked before the missing params"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_garch[w;::]};short;"vol_garch: param params is required*";"then the fitted dictionary"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_gjr[w;enlist[`scale]!enlist `daily]};short;"vol_gjr: param scale must be one of forecast, window";"an unknown scale"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_ewma[w;enlist[`halflife]!enlist -1f]};short;"vol_ewma: param halflife must be a positive number (a null is refused)";"a negative half-life"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_ewma[w;enlist[`step]!enlist 0D]};short;"vol_ewma: param step must be a positive timespan";"the clock, not vol_grid"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_har[w;enlist[`weekly]!enlist 0]};short;"vol_har: param weekly must be a whole number, at least 1";"weekly 0"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_har[w;enlist[`monthly]!enlist 3]};short;"vol_har: param monthly must be a whole number, not below weekly (5)";"monthly below the default weekly"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_har[w;enlist[`bucket]!enlist 0D00:00:00.500000000]};short;"vol_har: param bucket must be a whole number of steps, at least one";"a bucket under one step"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_garch_fit[w;enlist[`step]!enlist 0D]};short;"vol_garch_fit: param step must be a positive timespan";"a fit names itself too"]};

.qt.qf.mkt.volatility_models.test_the_kalman_measure_has_no_offset_share_and_its_fit_checks_it_before_anything_else:{[t]
    .qunit.assertFalse[`offset_share in key ((.qf.mkt.vol_measures`kalman)`defaults);"the measure does not declare the fit-only param"];
    short:.qt.qf.mkt.volatility_models.book 0.001*.qt.qf.mkt.volatility_models.normals[3;5];
    .qunit.assertThrows[{[w] .qf.mkt.vol_kalman[w;enlist[`offset_share]!enlist 1e-5]};short;"vol_kalman: unknown option(s) offset_share*";"the measure refuses it instead of ignoring it"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_kalman_fit[w;enlist[`offset_share]!enlist 0f]};short;"vol_kalman_fit: param offset_share must be a positive number (a null is refused)";"0, before the history is judged too short"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_kalman_fit[w;enlist[`offset_share]!enlist -1f]};short;"vol_kalman_fit: param offset_share must be a positive number*";"negative"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_kalman_fit[w;enlist[`offset_share]!enlist `a]};short;"vol_kalman_fit: param offset_share must be a positive number*";"not a number"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_kalman_fit[w;enlist[`offsets]!enlist 1e-5]};short;"vol_kalman_fit: unknown option(s) offsets*";"a misspelt key is still unknown"];
    / the fit's result is the same whether the default is stated or not
    long:.qt.qf.mkt.volatility_models.book 0.001*.qt.qf.mkt.volatility_models.normals[150;5];
    .qunit.assertEquals[.qf.mkt.vol_kalman_fit[long;enlist[`offset_share]!enlist 1e-5];.qf.mkt.vol_kalman_fit[long;::];"1e-5 is the default"]};

.qt.qf.mkt.volatility_models.test_hawkes_does_not_read_a_zero_mid_placeholder_as_a_price:{[t]
    / #3265: a withdrawn book's zero mid was two change events, to 0 and back; it is not a priced row.
    tm:2026.09.17D10:00:00.000000000+1000000000*til 6;
    clean:([] time:tm; mid:100 100 100 100 100 100f);
    gap:([] time:tm; mid:100 100 0 100 100 100f);
    .qunit.assertEquals[(.qf.mkt.vol_mid_events gap)`events;`float$();"no change event at the placeholder"];
    f:`mu`alpha`beta!(0.2;0.5;1f);
    .qunit.assertEquals[.qf.mkt.vol_hawkes[gap;enlist[`params]!enlist f];.qf.mkt.vol_hawkes[clean;enlist[`params]!enlist f];"the same intensity as the clean window"]};

.qt.qf.mkt.volatility_models.test_hawkes_intensity_is_taken_at_the_windows_last_row:{[t]
    / #3340: mid changes at 1 s and 2 s, then one-sided books (no mid) at 3 s and 10 s. The window ends at 10 s, so by hand
    / lambda = 0.1 + 0.5*1*(exp -9 + exp -8) = 0.1002294; taken at the last priced row (2 s) it read 0.7839, 7.8x too high.
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*0 1 2 3 10; mid:100 101 102 0n 0n);
    f:`mu`alpha`beta!(0.1;0.5;1f);
    .qt.support.assertApprox[enlist .qf.mkt.vol_hawkes[w;enlist[`params]!enlist f];enlist 0.1+0.5*(exp -9f)+exp -8f;1e-12;"at T = 10 s"];
    .qunit.assertEquals[(.qf.mkt.vol_mid_events w)`span;10f;"the span runs to the last row"]};

.qt.qf.mkt.volatility_models.test_loading_lib_ml_leaves_no_sign_of_a_python_bridge:{[t]
    / ml.q's bridge test is passed by a placeholder; the load left ml.q's
    / .pykx.loaded behind, which tells a later bridge check PyKX was tried (#3154 QUANT-10)
    / with no bridge, a .pykx.loaded already here is an earlier load's leftover in this
    / process (another suite's): taken out first, so this load is the one judged
    .qunit.assertFalse[`e in key `.p;"this process has no python bridge"];
    @[{delete loaded from `.pykx};::;{}];
    saved_from:.qf.mkt.vol_ml_loaded_from;
    `.qf.mkt.vol_ml_loaded_from set "";
    .qf.mkt.vol_ml_require`vol_garch_fit;
    `.qf.mkt.vol_ml_loaded_from set saved_from;
    .qunit.assertFalse[`loaded in key `.pykx;"no .pykx.loaded where there was none"];
    .qunit.assertFalse[`e in key `.p;"and no placeholder .p.e"]};

.qt.qf.mkt.volatility_models.test_har_takes_integral_float_look_backs_as_it_takes_integers:{[t]
    w:([] time:2026.09.17D10:00:00+0D00:00:01*til 600; mid:1.1+sums 1e-5*-1+600?3);
    ints:`bucket`weekly`monthly!(0D00:00:10;5;22);
    floats:`bucket`weekly`monthly!(0D00:00:10;5f;22f);
    fit_int:.qf.mkt.vol_har_fit[w;ints];
    fit_flt:.qf.mkt.vol_har_fit[w;floats];
    .qt.support.assertApprox[fit_flt`b_d`b_w`b_m`c;fit_int`b_d`b_w`b_m`c;1e-12;"the fit is the same"];
    run:`bucket`weekly`monthly`params!(0D00:00:10;5f;22f;fit_flt);
    .qt.support.assertApprox[enlist .qf.mkt.vol_har[w;run];enlist .qf.mkt.vol_har[w;@[run;`weekly`monthly;:;(5;22)]];1e-12;"and so is the forecast"]};

.qt.qf.mkt.volatility_models.test_hawkes_of_a_dead_feed_is_null_not_the_baseline_rate:{[t]
    p:enlist[`params]!enlist `mu`alpha`beta!.5 .3 1f;
    dead:([] time:2026.09.17D10:00:00+0D00:00:01*til 40; mid:40#0n);
    .qunit.assertEquals[.qf.mkt.vol_hawkes[dead;p];0n;"no priced mid"];
    one:update mid:?[i=3;1.1;0n] from dead;
    .qunit.assertEquals[.qf.mkt.vol_hawkes[one;p];0n;"one priced mid"]};
