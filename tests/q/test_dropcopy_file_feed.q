/ test_dropcopy_file_feed.q - the drop-copy log tail (.qt.qpipe.job.dropcopy_file_feed, #3091).
/ .
/ The tail's one job is to lose nothing and repeat nothing: a line is published when it ends, once, with the
/ next offset, and a line a writer has not finished is held rather than published half. The cases here are the
/ ways a tail goes wrong: a write that stops mid-line, a file that is rotated, a publish that throws, a log with
/ blank lines and carriage returns. The last case runs a log through the tail AND the decoder and requires the rows
/ the synthetic source's own reports describe.

.qt.qpipe.job.dropcopy_file_feed.dir:""
.qt.qpipe.job.dropcopy_file_feed.beforeNamespace_dir:{[] `.qt.qpipe.job.dropcopy_file_feed.dir set first system "mktemp -d";}
.qt.qpipe.job.dropcopy_file_feed.afterNamespace_clean:{[]
    system "rm -rf '",.qt.qpipe.job.dropcopy_file_feed.dir,"'";
    .qetl.job.stream.reset `dropcopy_file_feed;
    .qt.fixture.dropcopy.restore[];}

.qt.qpipe.job.dropcopy_file_feed.path:{[] .qt.qpipe.job.dropcopy_file_feed.dir,"/dropcopy.log"}

/ Write text to the log exactly as given, replacing what was there.
.qt.qpipe.job.dropcopy_file_feed.put:{[text] (hsym `$.qt.qpipe.job.dropcopy_file_feed.path[]) 1: `byte$text;}

/ A tail pointed at the log, from its start, with a recorder for its publish and a fixed clock.
.qt.qpipe.job.dropcopy_file_feed.ready:{[]
    .qt.fixture.dropcopy.ready `dropcopy_file_feed;
    .qpipe.job.dropcopy_file_feed.path:.qt.qpipe.job.dropcopy_file_feed.path[];
    .qpipe.job.dropcopy_file_feed.clock:2026.10.09D12:00:00;}

.qt.qpipe.job.dropcopy_file_feed.test_a_line_is_held_until_it_ends:{[t]
    .qt.qpipe.job.dropcopy_file_feed.ready[];
    .qt.qpipe.job.dropcopy_file_feed.put "one\ntw";
    .qunit.assertEquals[.qpipe.job.dropcopy_file_feed.poll[];1;"the finished line is published"];
    .qunit.assertEquals[.qt.fixture.dropcopy.rows_of[`kafka_message]`payload;enlist "one";"and the half line is not"];
    .qt.qpipe.job.dropcopy_file_feed.put "one\ntwo\nthree\n";
    .qunit.assertEquals[.qpipe.job.dropcopy_file_feed.poll[];2;"the writer finishes it: two more lines"];
    r:.qt.fixture.dropcopy.rows_of `kafka_message;
    .qunit.assertEquals[r`payload;("one";"two";"three");"each once, in order, with the held half joined to its rest"];
    .qunit.assertEquals[r`offset;0 1 2j;"offsets count lines: no gap"];
    .qunit.assertEquals[.qpipe.job.dropcopy_file_feed.poll[];0;"nothing new, nothing published"]};

.qt.qpipe.job.dropcopy_file_feed.test_the_clock_is_the_read_time:{[t]
    .qetl.job.stream.reset `dropcopy_file_feed;
    a:.z.p;
    t1:.qpipe.job.dropcopy_file_feed.now[];
    .qunit.assertTrue[(t1>=a) and t1<=.z.p;"a record's broker time is the instant it was read"]};

.qt.qpipe.job.dropcopy_file_feed.test_the_timer_polls_the_log:{[t]
    .qt.qpipe.job.dropcopy_file_feed.ready[];
    .qt.qpipe.job.dropcopy_file_feed.put "a\nb\n";
    .qpipe.job.dropcopy_file_feed.on_timer[];
    .qunit.assertEquals[.qt.fixture.dropcopy.rows_of[`kafka_message]`payload;(enlist "a";enlist "b");"each tick of the feed's timer publishes what the log gained"]};

.qt.qpipe.job.dropcopy_file_feed.test_the_rows_are_kafka_records_of_the_file_topic:{[t]
    .qt.qpipe.job.dropcopy_file_feed.ready[];
    .qt.qpipe.job.dropcopy_file_feed.put "a\nb\n";
    .qpipe.job.dropcopy_file_feed.poll[];
    r:.qt.fixture.dropcopy.rows_of `kafka_message;
    .qunit.assertEquals[(distinct r`topic;distinct r`partition;distinct r`broker_time);(enlist `uqf.dropcopy.file;enlist 0j;enlist 2026.10.09D12:00:00);"topic, partition and the time the line was read"];
    .qunit.assertEquals[cols r;`topic`partition`offset`msg_key`broker_time`payload;"kafka_message's columns, `time` left to the plant"]};

.qt.qpipe.job.dropcopy_file_feed.test_blank_lines_and_carriage_returns_are_not_records:{[t]
    .qt.qpipe.job.dropcopy_file_feed.ready[];
    .qt.qpipe.job.dropcopy_file_feed.put "a\r\n\r\nb\n\n";
    .qpipe.job.dropcopy_file_feed.poll[];
    r:.qt.fixture.dropcopy.rows_of `kafka_message;
    .qunit.assertEquals[(r`payload;r`offset);((enlist "a";enlist "b");0 1j);"two records, with no gap for the blank lines"]};

.qt.qpipe.job.dropcopy_file_feed.test_a_log_that_is_not_there_yet_publishes_nothing:{[t]
    .qt.qpipe.job.dropcopy_file_feed.ready[];
    system "rm -f '",.qt.qpipe.job.dropcopy_file_feed.path[],"'";
    .qunit.assertEquals[(.qpipe.job.dropcopy_file_feed.size .qt.qpipe.job.dropcopy_file_feed.path[];.qpipe.job.dropcopy_file_feed.poll[]);0 0;"no file, no records, no error"]};

.qt.qpipe.job.dropcopy_file_feed.test_a_publish_that_throws_is_read_again_not_lost:{[t]
    .qt.qpipe.job.dropcopy_file_feed.ready[];
    .qt.qpipe.job.dropcopy_file_feed.put "a\nb\n";
    keep:.qpipe.job.dropcopy_file_feed.publish;
    .qpipe.job.dropcopy_file_feed.publish:{[t;x] '"tickerplant down"};
    r:@[.qpipe.job.dropcopy_file_feed.poll;::;{x}];
    .qpipe.job.dropcopy_file_feed.publish:keep;
    .qunit.assertEquals[r;"tickerplant down";"the publish failure reaches the caller"];
    .qunit.assertEquals[(.qpipe.job.dropcopy_file_feed.pos;.qpipe.job.dropcopy_file_feed.offset);0 0;"neither the position nor the offset moved past lines nobody has"];
    .qunit.assertEquals[.qpipe.job.dropcopy_file_feed.poll[];2;"the next poll publishes them"];
    .qunit.assertEquals[.qt.fixture.dropcopy.rows_of[`kafka_message]`offset;0 1j;"with the offsets they would have had"]};

.qt.qpipe.job.dropcopy_file_feed.test_a_rotated_log_is_read_from_its_start:{[t]
    .qt.qpipe.job.dropcopy_file_feed.ready[];
    .qt.qpipe.job.dropcopy_file_feed.put "first line\nsecond line\n";
    .qpipe.job.dropcopy_file_feed.poll[];
    .qt.qpipe.job.dropcopy_file_feed.put "new\n";
    lines:.qt.support.captured_log[0b;.qpipe.job.dropcopy_file_feed.poll];
    r:.qt.fixture.dropcopy.rows_of `kafka_message;
    .qunit.assertEquals[last r`payload;"new";"the shorter file is read from the top"];
    .qunit.assertEquals[last r`offset;2j;"and the offsets go on, so a decoder never sees one twice"];
    .qunit.assertTrue[any (lines[;0]=`WARNING) and lines[;2] like "drop-copy log was rotated*";"the rotation is said out loud"]};

/ A rotated log already longer than the old read position is caught by its first bytes,
/ not missed by its size: before #3199 its first lines were skipped for good.
.qt.qpipe.job.dropcopy_file_feed.test_a_rotated_log_longer_than_the_old_one_is_read_from_its_start:{[t]
    .qt.qpipe.job.dropcopy_file_feed.ready[];
    .qt.qpipe.job.dropcopy_file_feed.put "old one\n";
    .qpipe.job.dropcopy_file_feed.poll[];
    .qt.qpipe.job.dropcopy_file_feed.put "new one\nnew two\nnew three\n";
    .qpipe.job.dropcopy_file_feed.poll[];
    .qunit.assertEquals[(.qt.fixture.dropcopy.rows_of `kafka_message)`payload;("old one";"new one";"new two";"new three");"every line of the new file, its first included"]};

/ Started at the end while the venue is half-way through a line, the line is read whole
/ once it ends - never its tail alone as a record (#3199).
.qt.qpipe.job.dropcopy_file_feed.test_starting_at_the_end_mid_line_publishes_the_line_whole:{[t]
    .qt.qpipe.job.dropcopy_file_feed.ready[];
    .qt.qpipe.job.dropcopy_file_feed.put "done\nhalf";
    setenv[`UQF_DROPCOPY_FILE;.qt.qpipe.job.dropcopy_file_feed.path[]];
    setenv[`UQF_DROPCOPY_FROM;"end"];
    .qpipe.job.dropcopy_file_feed.on_start[];
    setenv[`UQF_DROPCOPY_FROM;""];
    .qunit.assertEquals[.qpipe.job.dropcopy_file_feed.pos;5;"the end of the last complete line"];
    .qt.qpipe.job.dropcopy_file_feed.put "done\nhalf way\n";
    .qpipe.job.dropcopy_file_feed.poll[];
    .qunit.assertEquals[(.qt.fixture.dropcopy.rows_of `kafka_message)`payload;enlist "half way";"the line being written at start, whole"]};

.qt.qpipe.job.dropcopy_file_feed.test_on_start_reads_the_environment_and_refuses_what_is_wrong:{[t]
    .qt.qpipe.job.dropcopy_file_feed.ready[];
    .qt.qpipe.job.dropcopy_file_feed.put "a\nb\n";
    setenv[`UQF_DROPCOPY_FILE;""];
    .qunit.assertThrows[.qpipe.job.dropcopy_file_feed.on_start;::;"dropcopy_file_feed: UQF_DROPCOPY_FILE is not set - the drop-copy log to tail";"no file named"];
    setenv[`UQF_DROPCOPY_FILE;.qt.qpipe.job.dropcopy_file_feed.path[]];
    setenv[`UQF_DROPCOPY_FROM;"sideways"];
    .qunit.assertThrows[.qpipe.job.dropcopy_file_feed.on_start;::;"dropcopy_file_feed: UQF_DROPCOPY_FROM must be start or end, not sideways";"a mode that is neither"];
    setenv[`UQF_DROPCOPY_FROM;""];
    .qpipe.job.dropcopy_file_feed.on_start[];
    .qunit.assertEquals[.qpipe.job.dropcopy_file_feed.pos;4;"by default it starts at the end: a restart does not replay the log"];
    setenv[`UQF_DROPCOPY_FROM;"start"];
    .qpipe.job.dropcopy_file_feed.on_start[];
    .qunit.assertEquals[.qpipe.job.dropcopy_file_feed.pos;0;"from=start reads it whole"]};

.qt.qpipe.job.dropcopy_file_feed.test_a_log_of_reports_becomes_the_rows_the_source_reported:{[t]
    m:.qt.fixture.dropcopy.messages 2;
    .qt.qpipe.job.dropcopy_file_feed.ready[];
    .qt.qpipe.job.dropcopy_file_feed.put "\n" sv (m`payload),enlist "";
    .qpipe.job.dropcopy_file_feed.poll[];
    env:update time:broker_time+0D00:00:00.002 from .qt.fixture.dropcopy.rows_of `kafka_message;
    d:.qt.fixture.dropcopy.decode env;
    ref:.qt.fixture.dropcopy.decode m;
    .qunit.assertEquals[count d`events;count m;"every line of the log is a row"];
    .qunit.assertEquals[(cols ref`events) except `topic`broker_time;(cols d`events) except `topic`broker_time;"the same columns"];
    cs:(cols d`events) except `topic`broker_time;
    .qunit.assertEquals[cs#d`events;cs#ref`events;"the same rows as the source's own messages decode to"];
    .qunit.assertEquals[distinct (d`events)`topic;enlist `uqf.dropcopy.file;"under the file's topic"]};

/ What tests/q/test_job_output_contracts.q drives: a log of two lines, polled once, so the records are published onto kafka_message, held to the plant's shape. A feed with nothing to tail publishes nothing, so the suite's fifty ticks would see none.
.qt.qpipe.job.dropcopy_file_feed.contract_driver:{[]
    dir:first system "mktemp -d";
    f:dir,"/dropcopy.log";
    (hsym `$f) 1: `byte$"one\ntwo\n";
    .qetl.job.stream.reset `dropcopy_file_feed;
    .qpipe.job.dropcopy_file_feed.path:f;
    .qpipe.job.dropcopy_file_feed.poll[];
    system "rm -rf '",dir,"'";
    .qetl.job.stream.reset `dropcopy_file_feed}
