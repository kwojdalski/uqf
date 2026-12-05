// test_attached_receiver.q - the dates attached_receiver.q asks its readers to serve
// (.qdev.receiver.written_dates, scripts/jobs/attached_lib.q). Load qunit.q and support.q first.

system "l scripts/jobs/attached_lib.q";

/ Run f with a journal of one committed window and the calendar given ("" for UTC midnight), then put
/ back the journal, the dataset and the calendar.
/ @param cal the calendar, as -calendar gives it
/ @param lo the window's start
/ @param hi the window's end, exclusive
/ @return the dates
.qt.qetl.attached_receiver.dates:{[cal;lo;hi]
    was:(.qetl.io.remote.journal;.qdev.attached.dataset);
    .qetl.io.use_calendar cal;
    `.qdev.attached.dataset set `fx_markout;
    `.qetl.io.remote.journal set .qetl.io.remote.empty_journal[] upsert
        `dataset`state`rows`range_from`range_to!(`fx_markout;`committed;10;lo;hi);
    r:@[{(1b;.qdev.receiver.written_dates[])};::;{[e] (0b;e)}];
    .qetl.io.use_calendar "";
    `.qetl.io.remote.journal set was 0;
    `.qdev.attached.dataset set was 1;
    if[not first r; 'last r];
    last r}

/ GH2-10: a stack that rolls at 17:00 New York files a 22:00 UTC row in the next day's partition, so
/ that is the date the readers must serve - the writer's, not UTC midnight's.
.qt.qetl.attached_receiver.test_the_dates_are_the_partitions_the_stack_files_the_rows_in:{[t]
    cal:"off=",string[`long$-0D07:00],",adj=",string `long$-0D05:00;
    .qunit.assertEquals[.qt.qetl.attached_receiver.dates[cal;2026.01.05D22:00;2026.01.05D23:00];enlist 2026.01.06;
        "the roll calendar's date"]};

.qt.qetl.attached_receiver.test_without_a_calendar_the_dates_are_utc_days_and_midnight_is_excluded:{[t]
    .qunit.assertEquals[.qt.qetl.attached_receiver.dates["";2026.01.05D22:00;2026.01.07D00:00];2026.01.05 2026.01.06;
        "[from; to) is half-open: a window ending at midnight does not name the next day"]};
