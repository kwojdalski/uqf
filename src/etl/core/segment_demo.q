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
/ noise that grows with the horizon, scaled by 2 bps. The noise is a tenth of a vol at the first horizon, small beside the gaps between the curves, so that three
/ segments are what the silhouette finds on any draw, not on a lucky one (#3531). A fill_id starts with the behaviour that made the trade (ins_, spk_, noi_), so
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
        grow:0.1*((h%first .qf.demo.flow_horizons) xexp 0.25);
        bps:2f*(((amp[;j]) which)+(grow*noise));
        update horizon:n#h, kind:n#`total, move:(base`price)*bps%10000f, status:n#`ok from base};
    raze leg[base;amp;which] each til count .qf.demo.flow_horizons}

/ Invented books around trades, for the segmentations that read the market (#3051): for each trade, a book every `step` back over `reach`, the
/ last a quarter of a second before the trade, so the book in force at a trade is 250 ms old and every window of the reach holds books.
/ The market is made to tell the behaviours apart a little, as an informed flow's would: an informed trade (fill_id ins_...) meets a book leaning
/ its way, a spike (spk_...) a wide spread, noise an even book. The mid walks from the trade's price by returns of a couple of bps a step, and the
/ five levels step a tick of a bp of the mid. Seeded, so the same arguments give the same market.
/ @param trades a table with sym, venue, fill_id (a string), source_time, side and price (the long markouts have them; duplicate rows are fine)
/ @param reach how far before each trade its books go (a timespan, zero for the book at the trade alone)
/ @param seed the generator's seed
/ @return the tape: the books under market_data's declared names, arranged, with ladders of five levels
/ @eg count .qf.demo.flow_market[.qf.demo.flow_markouts[2;1;2026.09.17D00:00:00];0D00:00:10;3]  ->  18
.qf.demo.flow_market:{[trades;reach;seed]
    system "S ",string seed;
    step:0D00:00:05;
    tr:distinct select sym, venue, fill_id, source_time, side, price from trades;
    n:count tr;
    m:1+`long$(reach%step);
    j:raze m#'til n;
    k:(n*m)#til m;
    t:((tr[`source_time] j)-0D00:00:00.250)-(step*k);
    kind:`$3#'tr[`fill_id] j;
    side:`float$tr[`side] j;
    noise:(n*m)?1f;
    ret:2e-4*(noise-0.5);
    / the mid walks away from the trade's price, a step a book back in time
    walk:{[p;r] p*exp sums r}'[tr`price;m cut ret];
    mid:raze walk;
    spread_bps:2f*(1+(2f*kind=`spk));
    half:0.5*(mid*spread_bps%10000f);
    tick:mid*1e-4;
    lean:(0.6*side*kind=`ins)+(0.2*(n*m)?1f);
    levels:til 5;
    bid_px:(mid-half)-'(tick*\:levels);
    ask_px:(mid+half)+'(tick*\:levels);
    depth:10f*(1+levels);
    bid_sz:(1+lean)*\:depth;
    ask_sz:(1-lean)*\:depth;
    o:.qetl.segment.market.order[];
    tape:flip (o,.qetl.segment.market.ladders)!((tr[`sym] j);(tr[`venue] j);t;bid_px;bid_sz;ask_px;ask_sz);
    .qetl.mapped.arrange[o;distinct tape]}

\d .
