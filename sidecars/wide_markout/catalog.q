.qcat.describe[`wide_book_marks]:
    "Markouts of synthetic crypto fills against the HDB's books in their wide layout: one row per fill and horizon (-500ms, 1s, 10s, 1m), the fill's side and price, the level-0 bid, ask and mid of the book in force at the horizon, and markout_bps, positive in the fill's favour. status is ok, or where no market data was found unpriced (no fresh, two-sided, uncrossed book at the grid point, so no price either), stale (the book at the horizon too old, or none), one_sided or crossed, with a null markout_bps.";
.qcat.unbounded[`wide_book_marks]:
    "four rows per (sym, venue) per minute of books the worker is run over: about 5,800 a day for one pair on one venue, so a day's select is small; nothing is written unless wide_markout_backfill1 is run";
.qcat.describe[`nested_book_marks]:
    "The same markouts as wide_book_marks, computed from crypto_book's level lists as stored instead of the widened columns: one row per synthetic fill and horizon (-500ms, 1s, 10s, 1m), with the same columns and statuses. For one window the two tables hold the same rows.";
.qcat.unbounded[`nested_book_marks]:
    "four rows per (sym, venue) per minute of books the worker is run over: about 5,800 a day for one pair on one venue, so a day's select is small; nothing is written unless nested_markout_backfill1 is run";
.qcat.describe[`book_marks_by_fill]:
    "The markouts of wide_book_marks, one row per synthetic fill: the fill's side and price, then for each horizon in milliseconds (neg_500 - before the fill - 1000, 10000, 60000) the time and level-0 mid of the book in force, markout_<h> in bps and status (ok, unpriced, stale, one_sided or crossed; the markout is null unless ok).";
.qcat.unbounded[`book_marks_by_fill]:
    "one row per (sym, venue) per minute of books the worker is run over: about 1,440 a day for one pair on one venue, so a day's select is small; nothing is written unless book_marks_by_fill_backfill1 is run";
