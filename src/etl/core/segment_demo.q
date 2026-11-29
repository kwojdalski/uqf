/ segment_demo.q - invented flow for flow segmentation's examples, tests and notebook (.qf.demo.flow_*, #3014).
/ .
/ Three behaviours, each a markout curve its trades follow, so a test can tell whether a segmentation recovered them. In
/ .qf.demo with the rest of the invented market (src/etl/synthetic_market.q), but here, beside the code that is its only user,
/ so that removing flow segmentation (src/etl/core/segment.q) takes it too (#3042).

\d .

/ The horizons the invented flow is marked out at: 1s, 5s, 30s and 2m.
.qf.demo.flow_horizons:0D00:00:01 0D00:00:05 0D00:00:30 0D00:02:00

/ The three behaviours an invented flow is built from, as the markout curve each one's trades follow, in multiples of the flow's
/ short-horizon dispersion at .qf.demo.flow_horizons: INFORMED drifts on (0.5, 1.5, 3, 5), SPIKE jumps and gives it all back
/ (3, 2, 0.5, 0), NOISE goes nowhere (0, 0, 0, 0).
.qf.demo.flow_patterns:`informed`spike`noise!(0.5 1.5 3 5f;3 2 0.5 0f;0 0 0 0f)

/ Invented crypto flow, marked out: `per` trades of EACH behaviour in .qf.demo.flow_patterns, spread over the day from t0, as the
/ long markout layout crypto_markout has (a `total row per trade and horizon). Each trade's markout is its behaviour's curve plus
/ noise that grows with the horizon, scaled by 2 bps. A fill_id starts with the behaviour that made the trade (ins_, spk_, noi_), so
/ a test can tell whether a method recovered them. The random generator is seeded, so the same arguments give the same flow.
/ @param per trades of each behaviour
/ @param seed the generator's seed
/ @param t0 the start of the day the trades are spread over
/ @return a table of source_time, venue, fill_id, sym, side, size, price, horizon, kind, move and status, a row per trade and horizon
/ @eg count .qf.demo.flow_markouts[10;1;2026.09.17D00:00:00]  ->  120
.qf.demo.flow_markouts:{[per;seed;t0]
    system "S ",string seed;
    n:3*per;
    which:((til n) mod 3) (neg n)?n;
    fill_id:(("ins_";"spk_";"noi_") which),'string til n;
    times:t0+asc n?86400000000000;
    venue:`a`b n?2;
    side:-1+(2*n?2);
    size:0.05*(1+n?20);
    price:60000f+(n?200f);
    base:([] source_time:times; venue:venue; fill_id:fill_id; sym:n#`$"BTC-USDT"; side:side; size:size; price:price);
    amp:value .qf.demo.flow_patterns;
    leg:{[base;amp;which;j]
        n:count base;
        h:.qf.demo.flow_horizons j;
        noise:(sum (12,n)#(12*n)?1f)-6f;
        grow:0.25*((h%first .qf.demo.flow_horizons) xexp 0.25);
        bps:2f*(((amp[;j]) which)+(grow*noise));
        update horizon:n#h, kind:n#`total, move:(base`price)*bps%10000f, status:n#`ok from base};
    raze leg[base;amp;which] each til count .qf.demo.flow_horizons}

\d .
