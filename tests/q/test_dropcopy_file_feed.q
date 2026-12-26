/ test_dropcopy_file_feed.q - the drop-copy log tail (.qt.qpipe.job.dropcopy_file_feed, #3091).
/ .
/ The tail's one job is to lose nothing and repeat nothing: a line is published when it ends, once, with the
/ next offset, and a line a writer has not finished is held rather than published half. The cases here are the
/ ways a tail goes wrong: a write that stops mid-line, a file that is rotated, a publish that throws, a log with
/ blank lines and carriage returns. The last case runs a log through the tail AND the decoder and requires the rows
/ the synthetic source's own reports describe.

.qt.qpipe.job.dropcopy_file_feed.dir:""
/ The status directory is the suite's own: on_start saves the read position there (#3263), never in a real one.
.qt.qpipe.job.dropcopy_file_feed.beforeNamespace_dir:{[]
    `.qt.qpipe.job.dropcopy_file_feed.dir set first system "mktemp -d";
    system "mkdir -p '",.qt.qpipe.job.dropcopy_file_feed.dir,"/status'";
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.dropcopy_file_feed.dir,"/status"];}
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

/ #3506: lines read again after a publish that threw are the SAME records: a later broker time made the decoder
/ take them for a restarted partition and decode every one a second time.
.qt.qpipe.job.dropcopy_file_feed.test_the_lines_read_again_keep_the_instant_of_the_poll_that_threw:{[t]
    .qt.qpipe.job.dropcopy_file_feed.ready[];
    .qt.qpipe.job.dropcopy_file_feed.put "a\nb\n";
    keep:.qpipe.job.dropcopy_file_feed.publish;
    .qpipe.job.dropcopy_file_feed.publish:{[t;x] '"handle closed"};
    @[.qpipe.job.dropcopy_file_feed.poll;::;{x}];
    .qpipe.job.dropcopy_file_feed.publish:keep;
    .qpipe.job.dropcopy_file_feed.clock:2026.10.09D12:00:07;
    .qpipe.job.dropcopy_file_feed.poll[];
    .qunit.assertEquals[distinct .qt.fixture.dropcopy.rows_of[`kafka_message]`broker_time;enlist 2026.10.09D12:00:00;"the re-read lines carry the instant they were first read"];
    .qt.qpipe.job.dropcopy_file_feed.put "a\nb\nc\n";
    .qpipe.job.dropcopy_file_feed.poll[];
    .qunit.assertEquals[last .qt.fixture.dropcopy.rows_of[`kafka_message]`broker_time;2026.10.09D12:00:07;"and once a publish returned, the next poll is read at its own instant"]};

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

/ #3462: a log emptied by rotation is said once; until it grows, later polls are quiet
/ and the position is reset, not left at the old size.
.qt.qpipe.job.dropcopy_file_feed.test_an_emptied_log_warns_once:{[t]
    .qt.qpipe.job.dropcopy_file_feed.ready[];
    .qt.qpipe.job.dropcopy_file_feed.put "a\nb\n";
    .qpipe.job.dropcopy_file_feed.poll[];
    .qt.qpipe.job.dropcopy_file_feed.put "";
    l1:.qt.support.captured_log[0b;.qpipe.job.dropcopy_file_feed.poll];
    l2:.qt.support.captured_log[0b;.qpipe.job.dropcopy_file_feed.poll];
    warned:{any (x[;0]=`WARNING) and x[;2] like "drop-copy log was rotated*"};
    .qunit.assertEquals[(warned l1;warned l2;.qpipe.job.dropcopy_file_feed.pos);(1b;0b;0);"one warning, then quiet, at position 0"];
    .qt.qpipe.job.dropcopy_file_feed.put "c\n";
    .qpipe.job.dropcopy_file_feed.poll[];
    r:.qt.fixture.dropcopy.rows_of `kafka_message;
    .qunit.assertEquals[(last r`payload;last r`offset);(enlist "c";2j);"the regrown file is read, offsets running on"]};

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
    .qt.qpipe.job.dropcopy_file_feed.forget[];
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
    .qt.qpipe.job.dropcopy_file_feed.forget[];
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
    .qunit.assertEquals[(cols ref`events) except `topic`broker_time`receipt_time;(cols d`events) except `topic`broker_time`receipt_time;"the same columns"];
    cs:(cols d`events) except `topic`broker_time`receipt_time;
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

/ Start the tail on the log, as a running process would.
.qt.qpipe.job.dropcopy_file_feed.start:{[from]
    setenv[`UQF_DROPCOPY_FILE;.qt.qpipe.job.dropcopy_file_feed.path[]];
    setenv[`UQF_DROPCOPY_FROM;from];
    .qpipe.job.dropcopy_file_feed.on_start[];}

/ Remove the saved read position.
.qt.qpipe.job.dropcopy_file_feed.forget:{[] system "rm -f '",.qt.qpipe.job.dropcopy_file_feed.dir,"/status/dropcopy_file_feed.position'*";}

/ A restart: the process's state is gone, the files are not.
.qt.qpipe.job.dropcopy_file_feed.restart:{[from]
    .qetl.job.stream.reset `dropcopy_file_feed;
    .qt.qpipe.job.dropcopy_file_feed.ready[];
    .qt.qpipe.job.dropcopy_file_feed.start from;}

/ #3263 ETLINST-6: a restart started again at the end of the log, losing every line written
/ while the feed was down, with no gap to see; offsets started again at 0.
.qt.qpipe.job.dropcopy_file_feed.test_a_restart_resumes_where_the_last_run_stopped:{[t]
    .qt.qpipe.job.dropcopy_file_feed.forget[];
    .qt.qpipe.job.dropcopy_file_feed.put "one\ntwo\n";
    .qt.qpipe.job.dropcopy_file_feed.restart "start";
    .qpipe.job.dropcopy_file_feed.poll[];
    .qt.qpipe.job.dropcopy_file_feed.put "one\ntwo\nthree\nfour\nfi";
    .qt.qpipe.job.dropcopy_file_feed.restart "end";
    .qunit.assertEquals[.qpipe.job.dropcopy_file_feed.pos;8;"the position the last run reached, not the end of the log"];
    .qpipe.job.dropcopy_file_feed.poll[];
    m:.qt.fixture.dropcopy.rows_of `kafka_message;
    .qunit.assertEquals[m`payload;("three";"four");"the lines written while it was down are published"];
    .qunit.assertEquals[m`offset;2 3j;"with the offsets running on from the last run's"];
    .qt.qpipe.job.dropcopy_file_feed.put "one\ntwo\nthree\nfour\nfive\n";
    .qt.qpipe.job.dropcopy_file_feed.restart "start";
    .qpipe.job.dropcopy_file_feed.poll[];
    m:.qt.fixture.dropcopy.rows_of `kafka_message;
    .qunit.assertEquals[(m`payload;m`offset);(enlist "five";enlist 4j);"a line being written at the stop is read whole, and from=start does not publish the log again"];
    .qt.qpipe.job.dropcopy_file_feed.forget[]};

/ #3263 ETLINST-6: the saved position is for one file. A rotated log - new first bytes - is
/ read from where UQF_DROPCOPY_FROM says, not from a position in a file that is gone.
.qt.qpipe.job.dropcopy_file_feed.test_a_saved_position_is_not_used_for_a_rotated_log:{[t]
    .qt.qpipe.job.dropcopy_file_feed.forget[];
    .qt.qpipe.job.dropcopy_file_feed.put "one\ntwo\n";
    .qt.qpipe.job.dropcopy_file_feed.restart "start";
    .qpipe.job.dropcopy_file_feed.poll[];
    .qt.qpipe.job.dropcopy_file_feed.put "new one\nnew two\nnew three\n";
    .qt.qpipe.job.dropcopy_file_feed.restart "start";
    .qunit.assertEquals[(.qpipe.job.dropcopy_file_feed.pos;.qpipe.job.dropcopy_file_feed.offset);(0;0);"the new file is read from its start"];
    .qt.qpipe.job.dropcopy_file_feed.forget[]};

/ A restart from a position that lags the publish (the process stopped between the publish and the save after it)
/ re-read the lines at a NEW instant, which the decoder takes for a restarted partition and decodes again: the
/ instant is saved with the position before the publish.
.qt.qpipe.job.dropcopy_file_feed.test_a_restart_before_the_position_was_saved_rereads_at_the_same_instant:{[t]
    .qt.qpipe.job.dropcopy_file_feed.forget[];
    .qt.qpipe.job.dropcopy_file_feed.put "one\ntwo\n";
    .qt.qpipe.job.dropcopy_file_feed.restart "start";
    .qpipe.job.dropcopy_file_feed.poll[];
    .qt.qpipe.job.dropcopy_file_feed.put "one\ntwo\nthree\n";
    .qpipe.job.dropcopy_file_feed.clock:2026.10.09D12:00:01;
    / the process stops inside the publish: the save after it never runs
    .qpipe.job.dropcopy_file_feed.publish:{[t;x] '"stopped"};
    @[.qpipe.job.dropcopy_file_feed.poll;::;{x}];
    .qt.qpipe.job.dropcopy_file_feed.restart "start";
    .qpipe.job.dropcopy_file_feed.clock:2026.10.09D12:05:00;
    .qpipe.job.dropcopy_file_feed.poll[];
    m:.qt.fixture.dropcopy.rows_of `kafka_message;
    .qunit.assertEquals[(m`offset;m`broker_time);(enlist 2j;enlist 2026.10.09D12:00:01);"the line is read again with its offset and the instant of the publish in flight"];
    .qt.qpipe.job.dropcopy_file_feed.forget[]};

/ The save before a publish wrote the OLD file's head after a rotation: a publish that threw, then a restart, found
/ the head changed, fell back to UQF_DROPCOPY_FROM=end and skipped the new log's lines for good.
.qt.qpipe.job.dropcopy_file_feed.test_a_restart_after_a_rotation_whose_publish_threw_reads_the_new_log:{[t]
    .qt.qpipe.job.dropcopy_file_feed.forget[];
    .qt.qpipe.job.dropcopy_file_feed.put "old one\nold two\n";
    .qt.qpipe.job.dropcopy_file_feed.restart "start";
    .qpipe.job.dropcopy_file_feed.poll[];
    .qt.qpipe.job.dropcopy_file_feed.put "new A\nnew B\n";
    .qpipe.job.dropcopy_file_feed.publish:{[t;x] '"plant down"};
    @[.qpipe.job.dropcopy_file_feed.poll;::;{x}];
    .qt.qpipe.job.dropcopy_file_feed.restart "end";
    .qpipe.job.dropcopy_file_feed.poll[];
    m:.qt.fixture.dropcopy.rows_of `kafka_message;
    .qunit.assertEquals[(m`payload;m`offset);(("new A";"new B");2 3j);"the rotated log's lines are published, offsets running on"];
    .qt.qpipe.job.dropcopy_file_feed.forget[]};

/ hunt 1225 #8: every carriage return in the line was dropped, so a message with one in a free-text field failed its
/ own BodyLength and CheckSum. Those at its ends are the terminator, however many and on whichever side of the LF.
.qt.qpipe.job.dropcopy_file_feed.test_a_carriage_return_inside_a_line_is_the_message_s:{[t]
    f:.qpipe.job.dropcopy_file_feed.split;
    .qunit.assertEquals[f["";"58=a\rb|\r\nplain\n\r\nrest"];`lines`pending!(("58=a\rb|";"plain");"rest");"one inside stays"];
    .qunit.assertEquals[f["";"one\r\r\ntwo\r\r\n"]`lines;("one";"two");"CR CR LF"];
    .qunit.assertEquals[f["";"one\n\rtwo\n\rthree\n\r"]`lines;("one";"two";"three");"LF CR"];
    .qunit.assertEquals[f["";"\r\r\none\n\r\n"]`lines;enlist "one";"a line of only CRs is no line"]};

/ Whatever terminates the lines and wherever the reads fall, each comes out as written.
.qt.qpipe.job.dropcopy_file_feed.test_random_terminators_and_read_bounds_leave_the_lines_alone:{[t]
    system "S 1225";
    one:{[i]
        lines:{[k] "m",(rand[6]?"ab\r|"),"z"} each til 1+rand 5;
        text:raze {[l] (rand[3]#"\r"),l,(rand[3]#"\r"),"\n"} each lines;
        at:0,asc distinct 1+rand[4]?-1+count text;
        s:{[s;x] r:.qpipe.job.dropcopy_file_feed.split[s 1;x]; (s[0],r`lines;r`pending)}/[(();"");at cut text];
        (lines;"")~s};
    .qunit.assertTrue[all one each til 500;"every line, once"]};

/ A first start began at the log's end and saved nothing until a line was published: every restart before that began at
/ the end the log had by then, so lines written while the feed was down were never published, with no gap to see.
.qt.qpipe.job.dropcopy_file_feed.test_a_restart_before_the_first_line_resumes_where_the_first_start_began:{[t]
    after:{[was;now]
        .qt.qpipe.job.dropcopy_file_feed.forget[];
        system "rm -f '",.qt.qpipe.job.dropcopy_file_feed.path[],"'";
        if[10h=type was; .qt.qpipe.job.dropcopy_file_feed.put was];
        .qt.qpipe.job.dropcopy_file_feed.restart "end";
        .qpipe.job.dropcopy_file_feed.poll[];
        .qt.qpipe.job.dropcopy_file_feed.put now;
        .qt.qpipe.job.dropcopy_file_feed.restart "end";
        .qpipe.job.dropcopy_file_feed.poll[];
        m:.qt.fixture.dropcopy.rows_of `kafka_message;
        .qt.qpipe.job.dropcopy_file_feed.forget[];
        $[count m; (m`payload;m`offset); `nothing_published]};
    .qunit.assertEquals[after["old\n";"old\nnew\n"];(enlist "new";enlist 0j);"the line written between the two starts, and not the log before them"];
    .qunit.assertEquals[after["old\nha";"old\nhalf\n"];(enlist "half";enlist 0j);"a line half written at the first start is read whole"];
    .qunit.assertEquals[after["";"new\n"];(enlist "new";enlist 0j);"an empty log"];
    .qunit.assertEquals[after[0N;"new\n"];(enlist "new";enlist 0j);"a log that was not there yet"]};

/ A start while the log is missing (mid-rotation, an unmounted disk) keeps the position it has of it: saved over with 0,
/ the next start would publish the whole log again.
.qt.qpipe.job.dropcopy_file_feed.test_a_start_without_the_log_keeps_the_saved_position:{[t]
    .qt.qpipe.job.dropcopy_file_feed.forget[];
    .qt.qpipe.job.dropcopy_file_feed.put "one\ntwo\n";
    .qt.qpipe.job.dropcopy_file_feed.restart "start";
    .qpipe.job.dropcopy_file_feed.poll[];
    system "rm -f '",.qt.qpipe.job.dropcopy_file_feed.path[],"'";
    .qt.qpipe.job.dropcopy_file_feed.restart "end";
    .qt.qpipe.job.dropcopy_file_feed.put "one\ntwo\nthree\n";
    .qt.qpipe.job.dropcopy_file_feed.restart "end";
    .qpipe.job.dropcopy_file_feed.poll[];
    m:.qt.fixture.dropcopy.rows_of `kafka_message;
    .qt.qpipe.job.dropcopy_file_feed.forget[];
    .qunit.assertEquals[(m`payload;m`offset);(enlist "three";enlist 2j);"only the new line, its offset running on"]};

/ UQF_DROPCOPY_FROM=start is still honored while nothing was published from the saved position, and not after.
.qt.qpipe.job.dropcopy_file_feed.test_from_start_loads_the_log_until_a_line_was_published:{[t]
    .qt.qpipe.job.dropcopy_file_feed.forget[];
    .qt.qpipe.job.dropcopy_file_feed.put "one\ntwo\n";
    .qt.qpipe.job.dropcopy_file_feed.restart "end";
    .qt.qpipe.job.dropcopy_file_feed.restart "start";
    whole:.qpipe.job.dropcopy_file_feed.poll[];
    .qt.qpipe.job.dropcopy_file_feed.restart "start";
    again:.qpipe.job.dropcopy_file_feed.poll[];
    .qt.qpipe.job.dropcopy_file_feed.forget[];
    .qunit.assertEquals[(whole;again);2 0j;"the whole log once, and not again"]};

/ One start on another log - a mistyped path, or a second quiet one - wrote its beginning over the first log's place: back on
/ that log, the lines written meanwhile were lost and the offsets began again. The file keeps a place per path.
.qt.qpipe.job.dropcopy_file_feed.test_a_start_on_another_log_keeps_this_ones_place:{[t]
    other:.qt.qpipe.job.dropcopy_file_feed.dir,"/other.log";
    back:{[other]
        .qt.qpipe.job.dropcopy_file_feed.forget[];
        .qt.qpipe.job.dropcopy_file_feed.put "one\ntwo\n";
        .qt.qpipe.job.dropcopy_file_feed.restart "start";
        .qpipe.job.dropcopy_file_feed.poll[];
        setenv[`UQF_DROPCOPY_FILE;other];
        .qpipe.job.dropcopy_file_feed.on_start[];
        .qpipe.job.dropcopy_file_feed.poll[];
        .qt.qpipe.job.dropcopy_file_feed.put "one\ntwo\nthree\n";
        .qt.qpipe.job.dropcopy_file_feed.restart "end";
        .qpipe.job.dropcopy_file_feed.poll[];
        m:.qt.fixture.dropcopy.rows_of `kafka_message;
        $[count m; (m`payload;m`offset); `nothing_published]};
    .qunit.assertEquals[back other,".typo";(enlist "three";enlist 2j);"a path with no log at it"];
    (hsym `$other) 0: enlist "b0";
    .qunit.assertEquals[back other;(enlist "three";enlist 2j);"another log, quiet"];
    / the other log's own place, saved before its first line, is there as well
    h:hopen hsym `$other; h "b1\n"; hclose h;
    setenv[`UQF_DROPCOPY_FILE;other];
    .qpipe.job.dropcopy_file_feed.on_start[];
    n:.qpipe.job.dropcopy_file_feed.poll[];
    .qt.qpipe.job.dropcopy_file_feed.forget[];
    .qunit.assertEquals[n;1;"and it resumes from its own place too"]};

/ A save replaces the file whole, never writing into it: the copy it replaced is complete beside it. The place of the log
/ it held goes to the others' file.
.qt.qpipe.job.dropcopy_file_feed.test_a_save_replaces_the_position_file_and_never_writes_into_it:{[t]
    was:.qpipe.job.dropcopy_file_feed.position_file;
    f:"/tmp/uqf_dropcopy_replace_",string .z.i;
    `.qpipe.job.dropcopy_file_feed.position_file set f;
    .qpipe.job.dropcopy_file_feed.save_position["/a.log";3;1;"";0Np];
    before:read0 hsym `$f;
    .qpipe.job.dropcopy_file_feed.save_position["/b.log";5;2;"";0Np];
    kept:@[read0;hsym `$f,".bak";{[e] ()}];
    held:.qpipe.job.dropcopy_file_feed.position_lines[f]`path;
    .qetl.job.bounded.state.durable_remove each (f;.qpipe.job.dropcopy_file_feed.others_file f);
    `.qpipe.job.dropcopy_file_feed.position_file set was;
    .qunit.assertEquals[kept;before;"the file as it was before the save is whole"];
    .qunit.assertEquals[held;("/a.log";"/b.log");"and both logs keep their places"]}

/ Every release before 2026-12-26 reads the whole position file as ONE object, the place of the log being tailed. With a
/ line per log in it, a rollback found none there: the feed began at the log's end and lost what was written while it was down.
/ @param f the position file
/ @return the object such a release reads
.qt.qpipe.job.dropcopy_file_feed.read_as_one:{[f] .j.k raze read0 hsym `$f}

.qt.qpipe.job.dropcopy_file_feed.test_an_earlier_release_reads_the_place_of_the_log_being_tailed:{[t]
    was:.qpipe.job.dropcopy_file_feed.position_file;
    f:.qt.qpipe.job.dropcopy_file_feed.dir,"/rollback.position";
    `.qpipe.job.dropcopy_file_feed.position_file set f;
    line:{[path;pos] .j.j `path`pos`offset`head`at!(path;pos;1;"";"")};
    / the file as the releases of 2026-12-26 left it: read once, then in the form every release reads
    (hsym `$f) 0: line'[("/day1";"/day2");3 5];
    .qpipe.job.dropcopy_file_feed.save_position["/day2";7;2;"";0Np];
    second:.qt.qpipe.job.dropcopy_file_feed.read_as_one f;
    .qpipe.job.dropcopy_file_feed.save_position["/day3";9;1;"";0Np];
    third:.qt.qpipe.job.dropcopy_file_feed.read_as_one f;
    held:.qpipe.job.dropcopy_file_feed.position_lines f;
    .qetl.job.bounded.state.durable_remove each (f;.qpipe.job.dropcopy_file_feed.others_file f);
    `.qpipe.job.dropcopy_file_feed.position_file set was;
    .qunit.assertEquals[(second`path;"j"$second`pos);("/day2";7);"the log being tailed, alone"];
    .qunit.assertEquals[(third`path;"j"$third`pos);("/day3";9);"and the next day's"];
    .qunit.assertEquals[held[`path],'" ",'{string "j"$(.j.k x)`pos} each held`line;("/day1 3";"/day2 7";"/day3 9");"with every log's newest place kept"]};

/ A log named by its date is a new path every day: the newest kept_paths of them are kept.
.qt.qpipe.job.dropcopy_file_feed.test_the_position_file_is_bounded:{[t]
    .qt.qpipe.job.dropcopy_file_feed.forget[];
    was:.qpipe.job.dropcopy_file_feed.kept_paths;
    .qpipe.job.dropcopy_file_feed.kept_paths:2;
    f:.qpipe.job.dropcopy_file_feed.position_path[];
    .qpipe.job.dropcopy_file_feed.position_file:f;
    .qpipe.job.dropcopy_file_feed.save_position[;1;1;"h";0Np] each ("/day1";"/day2";"/day3");
    .qpipe.job.dropcopy_file_feed.save_position["/day2";2;2;"h";0Np];
    r:.qpipe.job.dropcopy_file_feed.position_lines f;
    .qpipe.job.dropcopy_file_feed.kept_paths:was;
    .qt.qpipe.job.dropcopy_file_feed.forget[];
    .qunit.assertEquals[r`path;("/day3";"/day2");"the newest two, each once"]};

/ A log out of sight for one poll - a share unmounted - and back unchanged was read again from its start: every message of it
/ published twice, under new offsets. Absent is not rotated.
.qt.qpipe.job.dropcopy_file_feed.test_a_log_out_of_sight_keeps_its_place_and_a_rotated_one_does_not:{[t]
    away:{[back]
        .qt.qpipe.job.dropcopy_file_feed.forget[];
        .qt.qpipe.job.dropcopy_file_feed.put "one\ntwo\nth";
        .qt.qpipe.job.dropcopy_file_feed.restart "start";
        .qpipe.job.dropcopy_file_feed.poll[];
        system "rm -f '",.qt.qpipe.job.dropcopy_file_feed.path[],"'";
        n:.qpipe.job.dropcopy_file_feed.poll[]; .qpipe.job.dropcopy_file_feed.poll[];
        .qetl.stream_health.write[`dropcopy_file_feed;0b];
        said:.j.k first read0 hsym `$.qetl.status.status_dir[],"/stream_health_dropcopy_file_feed.txt";
        .qt.qpipe.job.dropcopy_file_feed.put back;
        .qpipe.job.dropcopy_file_feed.poll[];
        m:.qt.fixture.dropcopy.rows_of `kafka_message;
        .qt.qpipe.job.dropcopy_file_feed.forget[];
        (n;said`failing;said[`last_error] like "*dropcopy.log is not there*";`dropcopy_file_feed in key .qetl.stream_health.standing;m`payload;m`offset)};
    .qunit.assertEquals[away "one\ntwo\nth";(0;1b;1b;0b;("one";"two");0 1j);"unchanged: nothing published again; failing while it was away, and not after"];
    .qunit.assertEquals[(away "one\ntwo\nthree\n") 4 5;(("one";"two";"three");0 1 2j);"grown meanwhile: only what is new, the held half line whole"];
    .qunit.assertEquals[(away "new\n") 4 5;(("one";"two";"new");0 1 2j);"a shorter file is a rotated one"];
    .qunit.assertEquals[(away "a new and longer log\nmore\n") 4 5;(("one";"two";"a new and longer log";"more");0 1 2 3j);"and so is one with other first bytes"]};

/ A start while the share was away began at 0 and stayed there: once back, the whole log was published again.
.qt.qpipe.job.dropcopy_file_feed.test_a_log_that_comes_back_after_the_start_is_read_from_its_saved_place:{[t]
    .qt.qpipe.job.dropcopy_file_feed.forget[];
    .qt.qpipe.job.dropcopy_file_feed.put "one\ntwo\n";
    .qt.qpipe.job.dropcopy_file_feed.restart "start";
    .qpipe.job.dropcopy_file_feed.poll[];
    system "rm -f '",.qt.qpipe.job.dropcopy_file_feed.path[],"'";
    .qt.qpipe.job.dropcopy_file_feed.restart "end";
    .qt.qpipe.job.dropcopy_file_feed.put "one\ntwo\nthree\n";
    .qpipe.job.dropcopy_file_feed.poll[];
    m:.qt.fixture.dropcopy.rows_of `kafka_message;
    .qt.qpipe.job.dropcopy_file_feed.forget[];
    .qunit.assertEquals[(m`payload;m`offset);(enlist "three";enlist 2j);"only the new line, its offset running on"]};
