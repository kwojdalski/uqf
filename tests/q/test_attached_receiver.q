// test_attached_receiver.q - the dates attached_receiver.q asks its readers to serve
// (.qdev.receiver.written_dates, scripts/jobs/attached_lib.q). Load qunit.q and support.q first.

system "l scripts/jobs/attached_lib.q";

/ A fresh HDB root holding fx_markout in each of the given date partitions.
/ @param days the partitions
/ @return the root, a file symbol
.qt.qetl.attached_receiver.root:{[days]
    root:`$":",first system"mktemp -d";
    {[root;d] (` sv .Q.par[root;d;`fx_markout],`) set ([] time:enlist `timestamp$d)}[root] each days;
    root}

/ Run f with a journal of committed windows and the calendar given ("" for UTC midnight), then put
/ back the journal, the dataset and the calendar.
/ @param cal the calendar, as -calendar gives it
/ @param root the HDB root the receiver writes
/ @param ranges a list of (from; to) windows, to exclusive
/ @return the dates
.qt.qetl.attached_receiver.dates_in:{[cal;root;ranges]
    was:(.qetl.io.remote.journal;.qdev.attached.dataset);
    .qetl.io.use_calendar cal;
    `.qdev.attached.dataset set `fx_markout;
    `.qetl.io.remote.journal set .qetl.io.remote.empty_journal[] upsert
        {[r] `dataset`state`rows`range_from`range_to!(`fx_markout;`committed;10;r 0;r 1)} each ranges;
    r:@[{(1b;.qdev.receiver.written_dates x)};root;{[e] (0b;e)}];
    .qetl.io.use_calendar "";
    `.qetl.io.remote.journal set was 0;
    `.qdev.attached.dataset set was 1;
    if[not first r; 'last r];
    last r}

/ One committed window, into an HDB holding every date the stack files it under.
.qt.qetl.attached_receiver.dates:{[cal;lo;hi]
    .qt.qetl.attached_receiver.dates_in[cal;.qt.qetl.attached_receiver.root (`date$lo)+til 3;enlist (lo;hi)]}

/ GH2-10: a stack that rolls at 17:00 New York files a 22:00 UTC row in the next day's partition, so
/ that is the date the readers must serve - the writer's, not UTC midnight's.
.qt.qetl.attached_receiver.test_the_dates_are_the_partitions_the_stack_files_the_rows_in:{[t]
    cal:"off=",string[`long$-0D07:00],",adj=",string `long$-0D05:00;
    .qunit.assertEquals[.qt.qetl.attached_receiver.dates[cal;2026.01.05D22:00;2026.01.05D23:00];enlist 2026.01.06;
        "the roll calendar's date"]};

.qt.qetl.attached_receiver.test_without_a_calendar_the_dates_are_utc_days_and_midnight_is_excluded:{[t]
    .qunit.assertEquals[.qt.qetl.attached_receiver.dates["";2026.01.05D22:00;2026.01.07D00:00];2026.01.05 2026.01.06;
        "[from; to) is half-open: a window ending at midnight does not name the next day"]};

/ #3249: the journal keeps every window ever committed and retention removes old partitions. A date whose
/ partition is gone is not one a reader can serve: asking for it failed every later reload, forever.
.qt.qetl.attached_receiver.test_a_retired_partition_is_not_asked_for:{[t]
    root:.qt.qetl.attached_receiver.root enlist 2026.12.01;
    got:.qt.qetl.attached_receiver.dates_in["";root;(2025.01.01D00:00 2025.01.02D00:00;2026.12.01D00:00 2026.12.02D00:00)];
    .qunit.assertEquals[got;enlist 2026.12.01;"the January 2025 partition was retired: only the live date is owed"]};

/ #3249: -max_staged_rows is read at startup; 0N or a limit under one chunk refused every chunked window later.
.qt.qetl.attached_receiver.test_max_staged_rows_is_refused_at_startup_by_name:{[t]
    .qunit.assertEquals[.qdev.receiver.staged_limit "5000000";5000000;"a whole number of rows is the limit"];
    .qunit.assertThrows[.qdev.receiver.staged_limit;"abc";"-max_staged_rows abc is not a whole number of rows of at least ",string[.qetl.io.remote.chunk_rows],"*";"not a number"];
    .qunit.assertThrows[.qdev.receiver.staged_limit;"10";"-max_staged_rows 10 is not a whole number of rows of at least*";"under one chunk"]};

/ #3249: the owner record's `started` is ISO 8601, which Python's fromisoformat reads; q's string is not.
.qt.qetl.attached_receiver.test_the_owner_record_time_is_iso:{[t]
    .qunit.assertEquals[.qdev.attached.iso 2026.03.08D07:05:09.123456789;"2026-03-08T07:05:09.123456789";"dashes and a T"]};

/ #3392 (ATTACH4-5): the runner's owner record carries the pid space its pid is numbered in, as
/ backfill_owner.claim's does: without it a container sharing the hostname judged a live run dead.
.qt.qetl.attached_receiver.test_the_owner_record_keeps_the_pid_space:{[t]
    path:first[system"mktemp -d"],"/w.owner.json";
    opts:`owner`worker`attachment`destid!(enlist path;enlist "w";enlist "a";enlist "abcdef012345");
    .qunit.assertEquals[.qdev.attached.claim opts;path;"the record's path"];
    r:.j.k first read0 hsym `$path;
    .qunit.assertTrue[`pid_space in key r;"pid_space is recorded"];
    .qunit.assertEquals[r`pid_space;.qetl.job.bounded.state.pid_space;"this process's pid space"];
    .qunit.assertEquals[r`pid;"f"$.z.i;"and its pid"];
    .qdev.attached.release opts;
    .qunit.assertTrue[()~key hsym `$path;"release drops it"]};

/ A partition still there without the dataset is not retired: a reader that cannot serve it is the failure the
/ check is for (#1773), so the date stays owed.
.qt.qetl.attached_receiver.test_a_partition_without_the_dataset_is_still_asked_for:{[t]
    root:.qt.qetl.attached_receiver.root enlist 2026.12.01;
    system "mkdir -p ",1_string[root],"/2026.11.30";
    got:.qt.qetl.attached_receiver.dates_in["";root;enlist 2026.11.30D00:00 2026.12.02D00:00];
    .qunit.assertEquals[got;2026.11.30 2026.12.01;"the 30th's partition is there: its missing table is a reader's problem to report"]};
