/ test_book_levels_mock.q - the level-per-row LP feed the book_levels mock publishes (#3581): the plant table's own
/ columns, and a mock batch through marketdata1's normalizer.

.qt.qpipe.job.book_levels_mock.test_a_tick_is_the_plant_tables_columns_a_level_a_row:{[t]
    r:.qpipe.job.book_levels_mock.level_rows[.qf.demo.spot;2026.09.17D10:00:00];
    p:.qetl.plant.problems[`book_levels;flip (cols .qetl.plant.published `book_levels)!r];
    .qunit.assertEquals[count p;0;"the plant table's own columns, order and types, with no time: the plant stamps it"];
    .qunit.assertEquals[count first r;60;"two feeds, five pairs, three levels a side"];
    .qunit.assertEquals[distinct r 2;`LPA`LPB;"both feeds declared full_amount"]};

.qt.qpipe.job.book_levels_mock.test_a_mock_batch_through_the_normalizer_is_the_adapters_rows:{[t]
    b:update time:ts from flip (cols .qetl.plant.published `book_levels)!.qpipe.job.book_levels_mock.level_rows[.qf.demo.spot;2026.09.17D10:00:00];
    r:.qetl.job.stream.normalizer.normalize[`market_data;`book_levels;b];
    .qunit.assertEquals[count r;10;"a snapshot per feed and pair"];
    .qunit.assertEquals[asc distinct r`venue;`LPA`LPB;"feeds are the venues"];
    .qunit.assertEquals[asc distinct r`sym;asc .qf.demo.pairs;"the pairs, EUR/USD read as EURUSD"];
    .qunit.assertEquals[distinct count each r`bid_prices;enlist 3;"three bid levels"];
    .qunit.assertTrue[all (first each r`bid_prices)<first each r`ask_prices;"best bid below best ask"];
    .qunit.assertThrows[.qetl.job.stream.normalizer.normalize[`market_data;`book_levels;];update venue:`NOTDECLARED from b;"book_levels: venue NOTDECLARED is not declared full_amount*";"an undeclared feed is refused"]};
