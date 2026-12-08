/ example_defaults.q - shared scaling constants used by scripts/*.q to
/ build synthetic order-book/tick data for worked examples. Nothing in
/ src/*.q consumes these -
/ they exist so every example script that builds a synthetic book (level
/ prices, level sizes) starts from the same baseline instead of each
/ redefining its own copy of the same numbers. A script may still
/ override locally (e.g. scaling pip_size per symbol) without touching
/ these defaults.
/ .
/ It also holds the small order-book window the lob_ features' examples run on
/ (.qf.demo.lob_window), so each @eg names one shared book instead of
/ spelling out its own.
/ .

\d .

/ One pip, in rate terms - the increment example scripts use between
/ adjacent synthetic order book levels (e.g. spot, spot-pip_size,
/ spot-2*pip_size, ...). Not the same thing as pip_factor (the pair's
/ .qf.px.pip_factor: 10000 for EURUSD, 100 for USDJPY), which is the library's caller-
/ supplied scaling parameter for markout/eff_spread/slippage/etc - this
/ is 1%10000 in the same units pip_factor scales, purely for building
/ demo data.
.qf.demo.pip_size:0.0001;

/ One synthetic order-book level's baseline notional, in example scripts'
/ synthetic books - a round, readable size (1 million) that scripts scale
/ up per level to build a depth ladder.
.qf.demo.level_size_unit:1e6;

/ Jitter amount (same units as level_size_unit) example scripts add per row so
/ consecutive synthetic ticks' sizes aren't identical.
.qf.demo.size_row_drift:1e4;


/ The window the lob_ features' examples and tests read: four books of one
/ instrument around 100, the first the OPENING book (stamped before the window).
/ .
/   09:59:58  bid 99.99 1m, 99.98 2m, 99.97 3m   ask 100.01 1m, 100.02 2m, 100.03 3m
/   10:00:03  bid 99.98 2m, 99.97 2m             ask 100.02 1m, 100.04 4m
/   10:00:06  bid 99.99 1m                       ask none (one-sided)
/   10:00:08  bid 99.96 1m, 99.95 1m             ask 99.96 3m, 99.97 1m (locked)
/ .
/ Over .qf.demo.lob_span, 10:00:00 to 10:00:10, each is in force 3, 3, 2 and 2
/ seconds, none older than the 5s max_age.
/ A constant keyed by ladder kind (additive or full_amount): each value is the
/ window, as .qf.mkt.lob_book builds it, with every book of that kind. A
/ constant, not a function: src/init.q loads only .qf.demo's data.
/ @eg count .qf.demo.lob_window`additive  -> 4
.qf.demo.lob_window:{[kind]
    books:([] source_time:2026.09.17D09:59:58 2026.09.17D10:00:03 2026.09.17D10:00:06 2026.09.17D10:00:08;
        bid_prices:(99.99 99.98 99.97;99.98 99.97;enlist 99.99;99.96 99.95);
        bid_sizes:(1e6 2e6 3e6;2e6 2e6;enlist 1e6;1e6 1e6);
        ask_prices:(100.01 100.02 100.03;100.02 100.04;`float$();99.96 99.97);
        ask_sizes:(1e6 2e6 3e6;1e6 4e6;`float$();3e6 1e6);
        ladder:4#kind);
    .qf.mkt.lob_book[books;`source_time;2026.09.17D10:00:00;2026.09.17D10:00:10]} each `additive`full_amount!`additive`full_amount;

/ The bounds of .qf.demo.lob_window, as a lob_ feature's params.
.qf.demo.lob_span:`start`end!2026.09.17D10:00:00 2026.09.17D10:00:10;

\d .
