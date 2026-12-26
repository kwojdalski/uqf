/ test_kafka_feed.q - the native q Kafka feed (.qt.qpipe.job.kafka_feed) over a
/ fake kfk api: configuration, optional loading, the callback inbox and the
/ transport the cycle drives. No broker, no native library.
/ .
/ The real library is exercised by tests/q/smoke_kafka_feed.q, which needs
/ UQF_KFK_HOME and UQF_KAFKA_BROKERS and says so when it skips.

.qt.qpipe.job.kafka_feed.calls:()

.qt.qpipe.job.kafka_feed.fake:{[]
    `consumer`subscribe`poll`commit`assignment`close`on_error!(
        {[cfg] `.qt.qpipe.job.kafka_feed.calls set .qt.qpipe.job.kafka_feed.calls,enlist (`consumer;cfg); 7i};
        {[c;topics;cb] `.qt.qpipe.job.kafka_feed.calls set .qt.qpipe.job.kafka_feed.calls,enlist (`subscribe;c;topics); };
        {[c;ms;n] `.qt.qpipe.job.kafka_feed.calls set .qt.qpipe.job.kafka_feed.calls,enlist (`poll;c;ms;n); 0};
        {[c;t;o] `.qt.qpipe.job.kafka_feed.calls set .qt.qpipe.job.kafka_feed.calls,enlist (`commit;c;t;o); };
        {[c] ([] topic:enlist `uqf.client.flow; partition:enlist 0i)};
        {[c] `.qt.qpipe.job.kafka_feed.calls set .qt.qpipe.job.kafka_feed.calls,enlist (`close;c); };
        {[c;cb] })}

.qt.qpipe.job.kafka_feed.saved:()
.qt.qpipe.job.kafka_feed.beforeNamespace_load:{[] `.qt.qpipe.job.kafka_feed.saved set (.qpipe.job.kafka_feed.api;.qpipe.job.kafka_feed.state;.qpipe.job.kafka_feed.client;.qpipe.job.kafka_feed.inbox);}
.qt.qpipe.job.kafka_feed.afterNamespace_restore:{[]
    s:.qt.qpipe.job.kafka_feed.saved;
    `.qpipe.job.kafka_feed.api set s 0; `.qpipe.job.kafka_feed.state set s 1;
    `.qpipe.job.kafka_feed.client set s 2; `.qpipe.job.kafka_feed.inbox set s 3;}

.qt.qpipe.job.kafka_feed.msg:{[off]
    `mtype`topic`client`partition`offset`msgtime`data`key`headers!(`;`uqf.client.flow;7i;0i;off;2026.10.20D09:00:00.000000000;"x"$"{}";"x"$"k1";()!())}

.qt.qpipe.job.kafka_feed.test_config_maps_the_settings_to_librdkafka_properties:{[t]
    c:.qpipe.job.kafka_feed.config_from `BROKERS`GROUP`OFFSET_RESET`SECURITY_PROTOCOL`SASL_MECHANISM`SASL_USERNAME`SSL_CA_LOCATION!("b1:9092,b2:9092";"g1";"latest";"SASL_SSL";"PLAIN";"svc";"/etc/ca.pem");
    .qunit.assertEquals[c`metadata.broker.list;`$"b1:9092,b2:9092";"brokers"];
    .qunit.assertEquals[(c`group.id;c`auto.offset.reset;c`security.protocol);(`g1;`latest;`SASL_SSL);"group, offset policy, protocol"];
    .qunit.assertEquals[(c`sasl.mechanism;c`sasl.username;c`ssl.ca.location);(`PLAIN;`svc;`$"/etc/ca.pem");"sasl and tls settings"]};

.qt.qpipe.job.kafka_feed.test_defaults_replay_the_backlog_in_a_group_of_its_own:{[t]
    c:.qpipe.job.kafka_feed.config_from (enlist `BROKERS)!enlist "b:9092";
    .qunit.assertEquals[(c`group.id;c`auto.offset.reset);(`$"uqf-kafka-q";`earliest);"the Python consumer's group is uqf-kafka-flow; a pilot group is never defaulted to"]};

.qt.qpipe.job.kafka_feed.test_auto_commit_is_always_off:{[t]
    c:.qpipe.job.kafka_feed.config_from (enlist `BROKERS)!enlist "b:9092";
    .qunit.assertEquals[c`$"enable.auto.commit";`false;"or the commit order becomes a race"]};

.qt.qpipe.job.kafka_feed.test_config_refuses_a_missing_broker_and_an_unset_password:{[t]
    .qunit.assertThrows[.qpipe.job.kafka_feed.config_from;()!();"*UQF_KAFKA_BROKERS is not set*";"no brokers"];
    .qunit.assertThrows[.qpipe.job.kafka_feed.config_from;`BROKERS`SASL_PASSWORD_ENV`PASSWORD!("b:1";"MY_PW";"");"*MY_PW, which is not set*";"a named password that is not there"]};

.qt.qpipe.job.kafka_feed.test_the_password_comes_from_the_named_variable_only:{[t]
    c:.qpipe.job.kafka_feed.config_from `BROKERS`SASL_PASSWORD_ENV`PASSWORD!("b:1";"MY_PW";"s3cret");
    .qunit.assertEquals[c`sasl.password;`s3cret;"read from the variable the setting names"]};

.qt.qpipe.job.kafka_feed.test_topics_default_to_every_declared_topic_and_refuse_an_undeclared_one:{[t]
    .qunit.assertEquals[.qpipe.job.kafka_feed.topics_from ()!();.qetl.kafka.topic.known[];"all declared"];
    .qunit.assertEquals[.qpipe.job.kafka_feed.topics_from (enlist `TOPICS)!enlist " uqf.client.flow ";enlist `uqf.client.flow;"trimmed"];
    .qunit.assertThrows[.qpipe.job.kafka_feed.topics_from;(enlist `TOPICS)!enlist "nope.topic";"*nope.topic*";"a topic nothing would decode"]};

.qt.qpipe.job.kafka_feed.test_the_library_is_not_loaded_at_load_time_and_start_refuses_without_it:{[t]
    .qunit.assertEquals[0;count (.qt.qpipe.job.kafka_feed.saved) 0;"loading the tree touched no kfk"];
    / a namespace q cannot drop once made: empty is what a test that loads a stub leaves
    .qunit.assertTrue[0=count (key `.kfk) except `;"and defined nothing in .kfk"];
    if[0=count getenv `UQF_KFK_HOME;
        .qunit.assertThrows[.qpipe.job.kafka_feed.load_library;::;"*UQF_KFK_HOME is not set*";"a missing library is a clear start-up error"]]};

.qt.qpipe.job.kafka_feed.test_the_transport_polls_the_inbox_and_the_cycle_publishes_then_commits:{[t]
    `.qpipe.job.kafka_feed.api set .qt.qpipe.job.kafka_feed.fake[];
    `.qpipe.job.kafka_feed.client set 7i;
    `.qpipe.job.kafka_feed.state set .qetl.kafka.state_new[];
    `.qpipe.job.kafka_feed.publish set {[t;x] `.qt.qpipe.job.kafka_feed.pub set .qt.qpipe.job.kafka_feed.pub,enlist (t;x); count x};
    `.qt.qpipe.job.kafka_feed.pub set ();
    `.qt.qpipe.job.kafka_feed.calls set ();
    .qpipe.job.kafka_feed.on_message each .qt.qpipe.job.kafka_feed.msg each 4 5j;
    .qpipe.job.kafka_feed.on_timer[];
    p:.qt.qpipe.job.kafka_feed.pub;
    .qunit.assertEquals[(count p;first first p);(1;`kafka_message);"one publish onto kafka_message"];
    e:last first p;
    .qunit.assertEquals[(e`topic;e`partition;e`offset);(2#`uqf.client.flow;0 0j;4 5j);"coordinates from the message"];
    .qunit.assertEquals[(e`payload;e`msg_key);(2#enlist "{}";2#enlist "k1");"payload and key as received"];
    c:.qt.qpipe.job.kafka_feed.calls;
    cm:c where `commit=first each c;
    .qunit.assertEquals[(count cm;(first cm) 2;(first cm) 3);(1;`uqf.client.flow;(enlist 0i)!enlist 6j);"the offset to resume at, committed after the publish"];
    .qunit.assertEquals[count .qpipe.job.kafka_feed.inbox;0;"the inbox was drained"];
    `.qpipe.job.kafka_feed.publish set .qetl.job.stream.unwired `kafka_feed};

.qt.qpipe.job.kafka_feed.test_shutdown_flushes_and_closes_the_client:{[t]
    `.qpipe.job.kafka_feed.api set .qt.qpipe.job.kafka_feed.fake[];
    `.qpipe.job.kafka_feed.client set 7i;
    `.qpipe.job.kafka_feed.state set .qetl.kafka.state_new[];
    `.qt.qpipe.job.kafka_feed.pub set ();
    `.qpipe.job.kafka_feed.publish set {[t;x] `.qt.qpipe.job.kafka_feed.pub set .qt.qpipe.job.kafka_feed.pub,enlist (t;x); count x};
    `.qt.qpipe.job.kafka_feed.calls set ();
    st:.qetl.kafka.state_new[];
    st[`backlog]:.qetl.kafka.from_messages .qpipe.job.kafka_feed.messages_table enlist .qt.qpipe.job.kafka_feed.msg 9j;
    `.qpipe.job.kafka_feed.state set st;
    .qpipe.job.kafka_feed.shutdown[];
    k:first each .qt.qpipe.job.kafka_feed.calls;
    .qunit.assertEquals[k;`commit`close;"commit what was published, then close, in that order"];
    .qunit.assertTrue[null .qpipe.job.kafka_feed.client;"and forget the client"];
    `.qpipe.job.kafka_feed.publish set .qetl.job.stream.unwired `kafka_feed};

.qt.qpipe.job.kafka_feed.test_the_feed_is_a_feed_that_is_not_in_the_default_start:{[t]
    d:.qetl.job.stream.def `kafka_feed;
    .qunit.assertEquals[(d`subscribe_to;d`outputs;d`procname);(`symbol$();enlist `kafka_message;`kafka_feed1);"publishes the envelope, subscribes to nothing"];
    .qunit.assertFalse[$[`start_with_all in key d; d`start_with_all; 0b];"it needs a broker, so it is on demand"]};

.qt.qpipe.job.kafka_feed.test_read_env_reads_every_setting_and_the_password_by_reference:{[t]
    e:.qpipe.job.kafka_feed.read_env[];
    .qunit.assertTrue[all .qpipe.job.kafka_feed.suffixes in key e;"every UQF_KAFKA_<SETTING> is read"];
    .qunit.assertTrue[`PASSWORD in key e;"and the password variable's value, when one is named"]};

.qt.qpipe.job.kafka_feed.test_the_real_api_names_every_call_the_feed_makes:{[t]
    a:.qpipe.job.kafka_feed.real_api[];
    .qunit.assertEquals[asc key a;asc `consumer`subscribe`poll`commit`assignment`close`on_error;"bound late, so building it needs no library"];
    .qunit.assertTrue[all 100h=type each value a;"all functions"]};

.qt.qpipe.job.kafka_feed.test_on_error_logs_and_never_throws:{[t]
    / The log line is what is asserted (#3270): a callback that logged nothing passed before.
    .qt.qpipe.job.kafka_feed.with_log {
        .qpipe.job.kafka_feed.on_error[7i;-195i;"broker transport failure"];
        .qpipe.job.kafka_feed.on_error[7i;-195i;"broker transport failure"];
        .qunit.assertEquals[count .qt.qpipe.job.kafka_feed.lines;1;"a client error is logged, once per cause"];
        .qunit.assertTrue[(last first .qt.qpipe.job.kafka_feed.lines) like "*stage failed*";"as the stage that failed"]};
    report:.qetl.kafka.diag.report;
    `.qetl.kafka.diag.report set {[code;reason] '"diagnostics broke"};
    r:@[{.qpipe.job.kafka_feed.on_error[7i;-195i;"broker transport failure"]; `returned};::;{[e] `$e}];
    `.qetl.kafka.diag.report set report;
    .qunit.assertEquals[r;`returned;"a client error callback that threw would be swallowed by librdkafka's thread, not logged"]};

.qt.qpipe.job.kafka_feed.test_open_subscribes_and_chains_the_exit_handler:{[t]
    `.qpipe.job.kafka_feed.api set .qt.qpipe.job.kafka_feed.fake[];
    `.qt.qpipe.job.kafka_feed.calls set ();
    older:@[value;`.z.exit;{(::)}];
    .qpipe.job.kafka_feed.open[(enlist `group.id)!enlist `g;enlist `uqf.client.flow];
    k:first each .qt.qpipe.job.kafka_feed.calls;
    `.z.exit set older;
    .qunit.assertEquals[k;`consumer`subscribe;"created, then subscribed"];
    .qunit.assertEquals[.qpipe.job.kafka_feed.client;7i;"the client id is kept"]};

/ The .z.exit open installs runs what was there before it, with the same code,
/ and closes the client (#2653).
.qt.qpipe.job.kafka_feed.test_the_exit_handler_composes_with_an_existing_one:{[t]
    `.qpipe.job.kafka_feed.api set .qt.qpipe.job.kafka_feed.fake[];
    `.qt.qpipe.job.kafka_feed.calls set ();
    `.qt.qpipe.job.kafka_feed.exits set ();
    older:@[value;`.z.exit;{(::)}];
    `.z.exit set {[code] `.qt.qpipe.job.kafka_feed.exits set .qt.qpipe.job.kafka_feed.exits,code};
    .qpipe.job.kafka_feed.open[(enlist `group.id)!enlist `g;enlist `uqf.client.flow];
    r:@[{.z.exit 3; `ok};::;{(`failed;x)}];
    `.z.exit set older;
    .qunit.assertEquals[r;`ok;"the composed handler does not throw"];
    .qunit.assertEquals[.qt.qpipe.job.kafka_feed.exits;enlist 3;"the earlier handler still ran, with the exit code"];
    .qunit.assertTrue[`close in first each .qt.qpipe.job.kafka_feed.calls;"and the client was closed"];
    .qunit.assertTrue[null .qpipe.job.kafka_feed.client;"so the client is gone"]};

.qt.qpipe.job.kafka_feed.exits:()

.qt.qpipe.job.kafka_feed.test_pin_library_names_libkfk_absolutely:{[t]
    got:.qpipe.job.kafka_feed.pin_library["/opt/kfk";("f:`:libkfk 2:(`a;1)";"g:`libkfk 2:(`b;1)";"h:1")];
    .qunit.assertEquals[got;("f:(`$\":/opt/kfk/libkfk\") 2:(`a;1)";"g:(`$\":/opt/kfk/libkfk\") 2:(`b;1)";"h:1");"both spellings, other lines untouched"]};

.qt.qpipe.job.kafka_feed.test_load_library_leaves_the_working_directory_alone:{[t]
    cwd:first system "pwd";
    seen:.qt.qpipe.job.kafka_feed.with_stub_kfk {(first system "pwd";string .kfk.libfile)};
    .qunit.assertEquals[first seen;cwd;"the load did not cd"];
    .qunit.assertEquals[first system "pwd";cwd;"and left it where it was"];
    .qunit.assertTrue[(last seen) like ":/*/libkfk";"kfk.q was given the library by absolute path: ",last seen]};

/ --- readiness and diagnostics (#1492) --------------------------------------

.qt.qpipe.job.kafka_feed.lines:()

/ Run f with the log captured and the diagnostics empty, then put everything back.
.qt.qpipe.job.kafka_feed.with_log:{[f]
    emit:.qetl.log.emit; ctx:.qetl.kafka.diag.context; causes:.qetl.kafka.diag.causes; last_r:.qpipe.job.kafka_feed.last_readiness; seen:.qpipe.job.kafka_feed.last_seen;
    `.qt.qpipe.job.kafka_feed.lines set ();
    delete from `.qetl.kafka.diag.causes;
    `.qpipe.job.kafka_feed.last_readiness set "";
    `.qpipe.job.kafka_feed.last_seen set `assigned`polled!0 0;
    `.qetl.log.emit set {[level;id;msg] `.qt.qpipe.job.kafka_feed.lines set .qt.qpipe.job.kafka_feed.lines,enlist (level;msg)};
    r:@[f;::;{[e] (`failed;e)}];
    `.qetl.log.emit set emit; `.qetl.kafka.diag.context set ctx; `.qetl.kafka.diag.causes set causes; `.qpipe.job.kafka_feed.last_readiness set last_r; `.qpipe.job.kafka_feed.last_seen set seen;
    if[(2=count r) and `failed~first r; 'last r];
    r}

.qt.qpipe.job.kafka_feed.test_open_tells_the_diagnostics_what_it_connects_to:{[t]
    `.qpipe.job.kafka_feed.api set .qt.qpipe.job.kafka_feed.fake[];
    older:@[value;`.z.exit;{(::)}];
    ctx:.qetl.kafka.diag.context;
    .qpipe.job.kafka_feed.open[`metadata.broker.list`group.id!(`$"b1:9092, b2:9092";`g1);enlist `uqf.client.flow];
    got:.qetl.kafka.diag.context;
    `.qetl.kafka.diag.context set ctx; `.z.exit set older;
    .qunit.assertEquals[got`bootstrap;("b1:9092";"b2:9092");"the bootstrap list, trimmed, so an endpoint can be told from an advertised one"];
    .qunit.assertEquals[got`group;"g1";"and the group, for the remedy"]};

.qt.qpipe.job.kafka_feed.test_readiness_is_not_ready_until_it_is_proved:{[t]
    `.qpipe.job.kafka_feed.api set .qt.qpipe.job.kafka_feed.fake[];
    `.qpipe.job.kafka_feed.client set 7i;
    `.qpipe.job.kafka_feed.state set .qetl.kafka.state_new[];
    / with_log empties the causes first: other suites' polled events leave some behind.
    r:.qt.qpipe.job.kafka_feed.with_log {.qpipe.job.kafka_feed.readiness[]};
    .qunit.assertEquals[exec stage from r;`library`bootstrap`advertised`group`consume`published`committed;"every stage named"];
    .qunit.assertEquals[(exec status from r where stage=`library);enlist `ok;"the fake library is loaded"];
    .qunit.assertEquals[(exec status from r where stage=`consume);enlist `pending;"and nothing has been polled: not ready, whatever was logged"]};

.qt.qpipe.job.kafka_feed.test_the_readiness_line_is_logged_when_it_changes_and_not_otherwise:{[t]
    `.qpipe.job.kafka_feed.api set .qt.qpipe.job.kafka_feed.fake[];
    `.qpipe.job.kafka_feed.client set 7i;
    `.qpipe.job.kafka_feed.state set .qetl.kafka.state_new[];
    .qt.qpipe.job.kafka_feed.with_log {
        do[5; .qpipe.job.kafka_feed.report_readiness[]];
        .qunit.assertEquals[count .qt.qpipe.job.kafka_feed.lines;1;"five identical turns, one line"];
        st:.qpipe.job.kafka_feed.state; st[`stats;`polled]:3; `.qpipe.job.kafka_feed.state set st;
        .qpipe.job.kafka_feed.report_readiness[];
        .qunit.assertEquals[count .qt.qpipe.job.kafka_feed.lines;2;"a stage turning ok is a new line"];
        m:last last .qt.qpipe.job.kafka_feed.lines;
        .qunit.assertTrue[(m like "*group=ok*") and m like "*consume=ok*";"an assignment and a polled record: group and consume ok"]}}

/ The timer is what runs in kafka_feed1, so the line must come from on_timer, not
/ only from report_readiness called by hand: on_timer's trap was `.[f;();e]`,
/ which never calls a niladic f, and the real feed logged no readiness at all.
.qt.qpipe.job.kafka_feed.test_the_timer_turn_logs_the_readiness_line:{[t]
    `.qpipe.job.kafka_feed.api set .qt.qpipe.job.kafka_feed.fake[];
    `.qpipe.job.kafka_feed.client set 7i;
    `.qpipe.job.kafka_feed.state set .qetl.kafka.state_new[];
    .qt.qpipe.job.kafka_feed.with_log {
        do[3; .qpipe.job.kafka_feed.on_timer[]];
        m:(last each .qt.qpipe.job.kafka_feed.lines) where (last each .qt.qpipe.job.kafka_feed.lines) like "*readiness*";
        .qunit.assertEquals[count m;1;"three turns of the feed's own timer: one readiness line"];
        .qunit.assertTrue[all (first m) like/: ("*library=ok*";"*group=ok*";"*consume=pending*");"from the stages the turn saw"]}}

/ Load a stub kfk.q through load_library - the callbacks the feed rebinds, with
/ kfk.q v1.6.6's dispatch rule (a topic with no callback goes to the one under
/ the null key), written without its `consumetopic.:` form, which PeachQ lacks -
/ and run f with the fake api, then put it all back.
.qt.qpipe.job.kafka_feed.with_stub_kfk:{[f]
    home:getenv `UQF_KFK_HOME;
    api:.qpipe.job.kafka_feed.api;
    / mktemp, not a guid: `1?0Ng` is seeded, so every run used the same path and two at once collided (#3270)
    dir:first system "mktemp -d /tmp/uqf_test_kfk_XXXXXX";
    (hsym `$dir,"/kfk.q") 0: ("\\d .kfk";"logcb:{[level;fac;buf] show -3!(level;fac;buf);}";"consumetopic:(enlist `)!enlist {[msg]}";"consumecb:{[msg] $[(t:msg`topic) in key consumetopic; consumetopic t; consumetopic`] msg}";"libfile:`:libkfk";"libfile:`:libkfk";"\\d .");
    `UQF_KFK_HOME setenv dir;
    r:@[{[f] .qpipe.job.kafka_feed.load_library[]; `.qpipe.job.kafka_feed.api set .qt.qpipe.job.kafka_feed.fake[]; f[]};f;{[e] (`failed;e)}];
    `UQF_KFK_HOME setenv home;
    `.qpipe.job.kafka_feed.api set api;
    delete logcb, consumetopic, consumecb, libfile from `.kfk;
    hdel hsym `$dir,"/kfk.q"; hdel hsym `$dir;
    if[(2=count r) and `failed~first r; 'last r];
    r}

.qt.qpipe.job.kafka_feed.test_each_stub_kfk_gets_its_own_directory:{[t]
    / from the same seed, as two fresh runs start: a seeded guid named the same directory both times (#3270)
    system"S ",string .qt.support.seed;
    a:.qt.qpipe.job.kafka_feed.with_stub_kfk {getenv `UQF_KFK_HOME};
    system"S ",string .qt.support.seed;
    b:.qt.qpipe.job.kafka_feed.with_stub_kfk {getenv `UQF_KFK_HOME};
    .qunit.assertFalse[a~b;"two runs from one seed do not share a stub directory"];
    .qunit.assertEquals[(key hsym `$a;key hsym `$b);(();());"and each is removed after"]};

/ kfk.q's own log callback `show`s every librdkafka log line, so against an
/ unresolvable advertised host the real feed's stdout log got ten "FAIL" lines
/ a second beside the one ERROR the diagnostics wrote (#1492). Loading the
/ library rebinds .kfk.logcb to on_log, which logs at DEBUG only.
.qt.qpipe.job.kafka_feed.test_loading_the_library_keeps_librdkafkas_log_lines_out_of_the_log:{[t]
    .qt.qpipe.job.kafka_feed.with_stub_kfk {
        .qunit.assertTrue[.kfk.logcb~.qpipe.job.kafka_feed.on_log;"kfk's show-everything log callback is replaced"];
        .qt.qpipe.job.kafka_feed.with_log {
            do[100; .qpipe.job.kafka_feed.on_log[3i;"FAIL";"b:1/1: Failed to resolve 'b:1'"]];
            .qunit.assertEquals[count .qt.qpipe.job.kafka_feed.lines where not (first each .qt.qpipe.job.kafka_feed.lines) in `DEBUG`TRACE;0;"a hundred librdkafka log lines: nothing above DEBUG"]}}}

/ A group refusal reaches q as a consumer message with an mtype and NO topic, and
/ kfk.q hands a message whose topic has no subscribed callback to
/ consumetopic[`] - a no-op. A principal with no group permission was a feed
/ that logged nothing at all, for ever (#1492). Loading the library routes
/ those to on_message, so the cycle reports them.
.qt.qpipe.job.kafka_feed.test_a_group_refusal_with_no_topic_is_reported_at_the_group_stage:{[t]
    .qt.qpipe.job.kafka_feed.with_stub_kfk {
        `.qpipe.job.kafka_feed.api set (.qt.qpipe.job.kafka_feed.fake[]),(enlist `assignment)!enlist {[c] ()};
        `.qpipe.job.kafka_feed.client set 7i;
        `.qpipe.job.kafka_feed.state set .qetl.kafka.state_new[];
        `.qpipe.job.kafka_feed.inbox set ();
        .qt.qpipe.job.kafka_feed.with_log {
            m:`mtype`topic`client`partition`offset`msgtime`data`key`headers!(`GROUP_AUTHORIZATION_FAILED;`;7i;-1i;-1001;0Np;"x"$"FindCoordinator response error: Group authorization failed.";`byte$();()!());
            do[3; .kfk.consumecb m; @[.qpipe.job.kafka_feed.on_timer;::;::]];
            errs:.qt.qpipe.job.kafka_feed.lines where `ERROR=first each .qt.qpipe.job.kafka_feed.lines;
            .qunit.assertEquals[count errs;1;"three refusals: one ERROR"];
            .qunit.assertTrue[(last first errs) like "*group stage failed*";"naming the group stage"];
            r:.qpipe.job.kafka_feed.readiness[];
            .qunit.assertEquals[(exec status from r where stage=`group);enlist `failed;"readiness says group failed"]}}}

.qt.qpipe.job.kafka_feed.test_an_unresolvable_advertised_host_across_many_turns_logs_one_error_and_the_stage:{[t]
    `.qpipe.job.kafka_feed.api set (.qt.qpipe.job.kafka_feed.fake[]),(enlist `assignment)!enlist {[c] ()};
    `.qpipe.job.kafka_feed.client set 7i;
    `.qpipe.job.kafka_feed.state set .qetl.kafka.state_new[];
    .qt.qpipe.job.kafka_feed.with_log {
        `.qetl.kafka.diag.context set `bootstrap`group!(enlist "127.0.0.1:9092";"g1");
        reason:"broker-unresolvable.invalid:43687/1: Failed to resolve 'broker-unresolvable.invalid:43687': Name or service not known (after 1ms in state CONNECT)";
        do[60;
            .qpipe.job.kafka_feed.on_error[7i;-193i;reason];
            .qpipe.job.kafka_feed.on_error[7i;-187i;"1/1 brokers are down"];
            .qpipe.job.kafka_feed.on_timer[]];
        errs:.qt.qpipe.job.kafka_feed.lines where `ERROR=first each .qt.qpipe.job.kafka_feed.lines;
        .qunit.assertEquals[count errs;1;"120 client errors over 60 timer turns: one ERROR line"];
        .qunit.assertEquals[count .qt.qpipe.job.kafka_feed.lines where `WARNING=first each .qt.qpipe.job.kafka_feed.lines;0;"and no WARNING repeated every second"];
        m:last first errs;
        .qunit.assertTrue[(m like "*advertised stage failed*") and (m like "*broker-unresolvable.invalid:43687*") and m like "*Name or service not known*";"naming the stage, the host:port and the resolver's error"];
        r:.qpipe.job.kafka_feed.readiness[];
        .qunit.assertEquals[(exec status from r where stage=`advertised);enlist `failed;"readiness says advertised failed"];
        .qunit.assertEquals[(exec status from r where stage=`group);enlist `pending;"and the group is merely pending: nothing else is blamed"]}}

.qt.qpipe.job.kafka_feed.test_start_stops_before_connecting_when_kafka_is_not_set_up:{[t]
    if[0=count getenv `UQF_KAFKA_BROKERS;
        .qunit.assertThrows[.qpipe.job.kafka_feed.on_start;::;"*UQF_KAFKA_BROKERS is not set*";"no brokers: the process does not start"]]};

/ What test_job_output_contracts.q drives kafka_feed with: a feed has no batch to
/ push, so the driver puts two messages in the inbox over the fake api and runs
/ one timer turn. Everything it touches is put back.
.qt.qpipe.job.kafka_feed.contract_driver:{[]
    s:(.qpipe.job.kafka_feed.api;.qpipe.job.kafka_feed.state;.qpipe.job.kafka_feed.client;.qpipe.job.kafka_feed.inbox);
    `.qpipe.job.kafka_feed.api set .qt.qpipe.job.kafka_feed.fake[];
    `.qpipe.job.kafka_feed.client set 7i;
    `.qpipe.job.kafka_feed.state set .qetl.kafka.state_new[];
    .qpipe.job.kafka_feed.on_message each .qt.qpipe.job.kafka_feed.msg each 0 1j;
    r:@[{.qpipe.job.kafka_feed.on_timer[]; 1b};::;{[e] e}];
    `.qpipe.job.kafka_feed.api set s 0; `.qpipe.job.kafka_feed.state set s 1;
    `.qpipe.job.kafka_feed.client set s 2; `.qpipe.job.kafka_feed.inbox set s 3;
    if[not r~1b; 'r];
    }

/ --- once-per-cause diagnostics stay cleared (#1500) ------------------------

/ A feed that has polled before and holds an assignment through a broker outage,
/ then hears the same refusal five times.
.qt.qpipe.job.kafka_feed.test_a_held_assignment_and_an_old_poll_do_not_clear_an_ongoing_cause:{[t]
    `.qpipe.job.kafka_feed.api set (.qt.qpipe.job.kafka_feed.fake[]),(enlist `assignment)!enlist {[c] enlist `topic`partition!(`t;0i)};
    `.qpipe.job.kafka_feed.client set 7i;
    st:.qetl.kafka.state_new[]; st[`stats;`polled]:10; `.qpipe.job.kafka_feed.state set st;
    .qt.qpipe.job.kafka_feed.with_log {
        .qpipe.job.kafka_feed.report_readiness[];
        `.qetl.kafka.diag.context set `bootstrap`group!(enlist "b:9092";"g1");
        do[5;
            .qetl.kafka.diag.report[`TOPIC_AUTHORIZATION_FAILED;"Topic authorization failed"];
            .qpipe.job.kafka_feed.report_readiness[]];
        errs:.qt.qpipe.job.kafka_feed.lines where `ERROR=first each .qt.qpipe.job.kafka_feed.lines;
        .qunit.assertEquals[count errs;1;"five identical refusals, one ERROR"];
        .qunit.assertEquals[count .qt.qpipe.job.kafka_feed.lines where (last each .qt.qpipe.job.kafka_feed.lines) like "*recovered*";0;"and no recovery claimed"];
        .qunit.assertEquals[exec status from .qpipe.job.kafka_feed.readiness[] where stage=`consume;enlist `failed;"consume reads failed, not ok"];
        st:.qpipe.job.kafka_feed.state; st[`stats;`polled]:11; `.qpipe.job.kafka_feed.state set st;
        .qpipe.job.kafka_feed.report_readiness[];
        .qunit.assertEquals[exec status from .qpipe.job.kafka_feed.readiness[] where stage=`consume;enlist `failed;"a record polled in a tick the cause was reported in does not clear it (#1521)"];
        / the cause stops: after the quiet period, a record polled does clear it
        q:.qetl.kafka.diag.quiet;
        `.qetl.kafka.diag.quiet set 0D;
        st:.qpipe.job.kafka_feed.state; st[`stats;`polled]:12; `.qpipe.job.kafka_feed.state set st;
        .qpipe.job.kafka_feed.report_readiness[];
        `.qetl.kafka.diag.quiet set q;
        .qunit.assertEquals[exec status from .qpipe.job.kafka_feed.readiness[] where stage=`consume;enlist `ok;"a record polled after the cause went quiet does clear it"]}}

/ --- another topic or broker delivering retires nothing of its own (#1521) ----

.qt.qpipe.job.kafka_feed.polled:{[n] st:.qpipe.job.kafka_feed.state; st[`stats;`polled]:n; `.qpipe.job.kafka_feed.state set st;}

.qt.qpipe.job.kafka_feed.with_two_topics:{[f]
    `.qpipe.job.kafka_feed.api set (.qt.qpipe.job.kafka_feed.fake[]),(enlist `assignment)!enlist {[c] enlist `topic`partition!(`topic_a;0i)};
    `.qpipe.job.kafka_feed.client set 7i;
    `.qpipe.job.kafka_feed.state set .qetl.kafka.state_new[];
    q:.qetl.kafka.diag.quiet; dl:.qetl.kafka.diag.delivered;
    r:.qt.qpipe.job.kafka_feed.with_log {[f;u]
        `.qetl.kafka.diag.context set `bootstrap`group`topics!(enlist "b:9092";"g1";`topic_a`topic_b);
        `.qetl.kafka.diag.delivered set `symbol$();
        .qpipe.job.kafka_feed.report_readiness[];
        f[]}[f];
    `.qetl.kafka.diag.quiet set q; `.qetl.kafka.diag.delivered set dl;
    r}

/ Topic A delivers every turn, topic B is refused every turn, and the report names B.
.qt.qpipe.job.kafka_feed.test_a_refused_topic_stays_failed_while_another_topic_delivers:{[t]
    .qt.qpipe.job.kafka_feed.with_two_topics {
        k:0;
        do[5;
            .qetl.kafka.diag.report[`TOPIC_AUTHORIZATION_FAILED;"Subscribed topic not available: topic_b: Broker: Topic authorization failed"];
            .qetl.kafka.diag.note_delivered enlist `topic_a;
            k+:3;
            .qt.qpipe.job.kafka_feed.polled[k];
            .qpipe.job.kafka_feed.report_readiness[]];
        errs:.qt.qpipe.job.kafka_feed.lines where `ERROR=first each .qt.qpipe.job.kafka_feed.lines;
        .qunit.assertEquals[count errs;1;"five refusals of topic_b: one ERROR"];
        .qunit.assertTrue[(last first errs) like "*consume stage failed*";"naming the consume stage"];
        .qunit.assertEquals[count .qt.qpipe.job.kafka_feed.lines where (last each .qt.qpipe.job.kafka_feed.lines) like "*recovered*";0;"and no recovery claimed while it persists"];
        .qunit.assertEquals[exec subject from .qetl.kafka.diag.causes;enlist `topic_b;"the cause is about topic_b"];
        .qunit.assertEquals[exec status from .qpipe.job.kafka_feed.readiness[] where stage=`consume;enlist `failed;"readiness says consume failed, not ok"];
        / only topic_b delivering is evidence about topic_b
        .qetl.kafka.diag.note_delivered enlist `topic_b;
        .qpipe.job.kafka_feed.report_readiness[];
        .qunit.assertEquals[exec status from .qpipe.job.kafka_feed.readiness[] where stage=`consume;enlist `ok;"a record from the refused topic retires its cause"];
        .qunit.assertEquals[count .qt.qpipe.job.kafka_feed.lines where (last each .qt.qpipe.job.kafka_feed.lines) like "*consume stage recovered*";1;"and logs the recovery once"]}}

/ The same, when the report names no topic: the exact repro of #1521.
.qt.qpipe.job.kafka_feed.test_an_unattributed_refusal_is_not_retired_by_records_polled_in_the_turns_it_recurs:{[t]
    .qt.qpipe.job.kafka_feed.with_two_topics {
        k:0;
        do[5;
            .qetl.kafka.diag.report[`TOPIC_AUTHORIZATION_FAILED;"Topic authorization failed"];
            k+:3;
            .qt.qpipe.job.kafka_feed.polled[k];
            .qpipe.job.kafka_feed.report_readiness[]];
        errs:.qt.qpipe.job.kafka_feed.lines where `ERROR=first each .qt.qpipe.job.kafka_feed.lines;
        .qunit.assertEquals[count errs;1;"five rounds: one ERROR"];
        .qunit.assertEquals[count .qt.qpipe.job.kafka_feed.lines where (last each .qt.qpipe.job.kafka_feed.lines) like "*recovered*";0;"no recovery"];
        .qunit.assertEquals[exec status from .qpipe.job.kafka_feed.readiness[] where stage=`consume;enlist `failed;"consume stays failed"]}}

/ One unreachable broker among several: the others delivering says nothing about it.
.qt.qpipe.job.kafka_feed.test_an_unreachable_broker_stays_failed_while_another_broker_delivers:{[t]
    .qt.qpipe.job.kafka_feed.with_two_topics {
        k:0;
        do[5;
            .qetl.kafka.diag.report[-193i;"broker-2.invalid:9093/2: Failed to resolve 'broker-2.invalid:9093': Name or service not known"];
            k+:3;
            .qt.qpipe.job.kafka_feed.polled[k];
            .qpipe.job.kafka_feed.report_readiness[]];
        errs:.qt.qpipe.job.kafka_feed.lines where `ERROR=first each .qt.qpipe.job.kafka_feed.lines;
        .qunit.assertEquals[count errs;1;"five reports across five turns of other brokers delivering: one ERROR"];
        .qunit.assertEquals[count .qt.qpipe.job.kafka_feed.lines where (last each .qt.qpipe.job.kafka_feed.lines) like "*recovered*";0;"and no recovery claimed"];
        .qunit.assertEquals[exec status from .qpipe.job.kafka_feed.readiness[] where stage=`advertised;enlist `failed;"advertised stays failed"];
        / the broker stops being reported: the stage is proved by the assignment, and the cause retires
        `.qetl.kafka.diag.quiet set 0D;
        .qpipe.job.kafka_feed.report_readiness[];
        .qunit.assertEquals[exec status from .qpipe.job.kafka_feed.readiness[] where stage=`advertised;enlist `ok;"a cause that has gone quiet retires"]}}

/ --- the exit handler is chained whatever its type (#1505) ------------------

.qt.qpipe.job.kafka_feed.exit_called:()

.qt.qpipe.job.kafka_feed.test_open_chains_a_projection_as_the_previous_exit_handler:{[t]
    `.qpipe.job.kafka_feed.api set .qt.qpipe.job.kafka_feed.fake[];
    older:@[value;`.z.exit;{(::)}];
    ctx:.qetl.kafka.diag.context;
    `.qt.qpipe.job.kafka_feed.exit_called set ();
    / TorQ's logusage leaves .z.exit a projection (104h)
    `.z.exit set {[tag;x] `.qt.qpipe.job.kafka_feed.exit_called set .qt.qpipe.job.kafka_feed.exit_called,tag;}[`torq;];
    .qpipe.job.kafka_feed.open[(enlist `group.id)!enlist `g;enlist `uqf.client.flow];
    h:.z.exit;
    `.qetl.kafka.diag.context set ctx;
    `.qpipe.job.kafka_feed.client set 0Ni;
    @[h;0;{(`failed;x)}];
    `.z.exit set older;
    .qunit.assertEquals[.qt.qpipe.job.kafka_feed.exit_called;enlist `torq;"the previous projection ran on exit"]};

/ #3263 ETLINST-14: a trailing comma was refused as an empty topic no decoder declares,
/ a topic named twice was subscribed twice, and a blank group was a group.id of spaces.
.qt.qpipe.job.kafka_feed.test_the_topic_list_drops_empty_entries_and_repeats:{[t]
    .qunit.assertEquals[.qpipe.job.kafka_feed.topics_from (enlist `TOPICS)!enlist "uqf.client.flow,";enlist `uqf.client.flow;"a trailing comma is no topic"];
    .qunit.assertEquals[.qpipe.job.kafka_feed.topics_from (enlist `TOPICS)!enlist "uqf.client.flow, ,uqf.client.flow";enlist `uqf.client.flow;"a blank entry is none and a repeat is one"]};

.qt.qpipe.job.kafka_feed.test_a_blank_setting_is_unset:{[t]
    c:.qpipe.job.kafka_feed.config_from `BROKERS`GROUP`SASL_USERNAME!("b:9092";"  ";"   ");
    .qunit.assertEquals[c`group.id;`$"uqf-kafka-q";"a blank group takes the default, not a group.id of spaces"];
    .qunit.assertFalse[`sasl.username in key c;"and a blank username is not sent"];
    .qunit.assertEquals[(.qpipe.job.kafka_feed.config_from (enlist `BROKERS)!enlist " b:9092 ")`metadata.broker.list;`b:9092;"a padded value is trimmed"]};

/ #3263 GROWTH-4: the callback appends to the inbox in place (it copied the whole inbox
/ per message); what it holds is unchanged - every message, in arrival order.
.qt.qpipe.job.kafka_feed.test_the_inbox_holds_every_message_in_order:{[t]
    `.qpipe.job.kafka_feed.inbox set ();
    .qpipe.job.kafka_feed.on_message each .qt.qpipe.job.kafka_feed.msg each 1 2 3j;
    .qunit.assertEquals[(.qpipe.job.kafka_feed.inbox)[;`offset];1 2 3j;"three messages, in order"];
    `.qpipe.job.kafka_feed.inbox set ()};

/ #3352 UQSMISC3-7: "," split to no topic, so kafka_feed1 started subscribed to none
/ while uqs's consumer refused it. Both sides answer tests/lib/kafka_topics_cases.tsv
/ (python/uqs/tests/test_twin_cases.py reads it too).
.qt.qpipe.job.kafka_feed.test_the_topic_list_answers_the_shared_cases:{[t]
    c:.qt.support.cases "kafka_topics_cases.tsv";
    got:{@[{",",/:string .qpipe.job.kafka_feed.topics_from (enlist `TOPICS)!enlist x};x;{`refused}]} each c`topics;
    got:{$[`refused~x; "refused"; 1_raze x]} each got;
    want:{$["every"~x; 1_raze ",",/:string .qetl.kafka.topic.known[]; x]} each c`subscribes;
    .qunit.assertEquals[c[`topics]!got;c[`topics]!want;"every case, as the table says"];
    .qunit.assertThrows[.qpipe.job.kafka_feed.topics_from;(enlist `TOPICS)!enlist enlist ",";"*names no topic*";"the refusal says why"]};

/ A group that takes three polls to assign a partition, and then holds one message.
.qt.qpipe.job.kafka_feed.turns:0
.qt.qpipe.job.kafka_feed.joining:{[]
    (.qt.qpipe.job.kafka_feed.fake[]),`poll`assignment!(
        {[c;ms;n] `.qt.qpipe.job.kafka_feed.turns set 1+.qt.qpipe.job.kafka_feed.turns;
            if[4=.qt.qpipe.job.kafka_feed.turns; .qpipe.job.kafka_feed.on_message .qt.qpipe.job.kafka_feed.msg 0j]; 0};
        {[c] $[2<.qt.qpipe.job.kafka_feed.turns; ([] topic:enlist `uqf.client.flow; partition:enlist 0i); ()]})}

/ Run the feed with --once over an api: the outcome, and the rows that reached the plant.
.qt.qpipe.job.kafka_feed.once:{[api]
    s:(.qetl.once.exit;.qpipe.job.kafka_feed.load_library;.qpipe.job.kafka_feed.read_env;.qpipe.job.kafka_feed.publish;@[value;`.z.exit;{(::)}];.qpipe.job.kafka_feed.state;getenv `UQF_STATUS_DIR);
    setenv[`UQF_STATUS_DIR;first system "mktemp -d"];
    `.qt.qpipe.job.kafka_feed.turns set 0;
    `.qt.qpipe.job.kafka_feed.calls set ();
    `.qpipe.job.kafka_feed.inbox set ();
    `.qpipe.job.kafka_feed.state set .qetl.kafka.state_new[];
    `.qpipe.job.kafka_feed.api set api;
    `.qetl.once.exit set {[c] };
    `.qpipe.job.kafka_feed.load_library set {[] };
    `.qpipe.job.kafka_feed.read_env set {[] enlist[`BROKERS]!enlist "127.0.0.1:1"};
    r:@[.qetl.job.stream.once.run[`kafka_feed;;0D00:01];
        `connect`publisher`subscribe`timer!({[] };{[u] {[t;x] count x}};{[a;h;c] };{[a;b;c] });{[e] e}];
    system "rm -rf '",getenv[`UQF_STATUS_DIR],"'";
    `.qetl.once.exit`.qpipe.job.kafka_feed.load_library`.qpipe.job.kafka_feed.read_env`.qpipe.job.kafka_feed.publish`.z.exit`.qpipe.job.kafka_feed.state set' 6#s;
    setenv[`UQF_STATUS_DIR;last s];
    `.qetl.job.stream.running set .qetl.job.stream.running except `kafka_feed;
    r}

/ A consumer that has just subscribed holds no partition until its group settles: the one poll of a --once run came
/ before that, so every run was `done with 0 rows however full the topic.
.qt.qpipe.job.kafka_feed.test_a_once_run_waits_for_its_partition_and_the_first_record:{[t]
    r:.qt.qpipe.job.kafka_feed.once .qt.qpipe.job.kafka_feed.joining[];
    .qunit.assertEquals[r`outcome`rows;(`done;1);"the record on the topic is published"]};

/ An empty topic ends the wait too, and a group that gives nothing is a failure that says so.
.qt.qpipe.job.kafka_feed.test_a_once_run_that_gets_no_partition_says_so:{[t]
    w:(.qpipe.job.kafka_feed.join_wait;.qpipe.job.kafka_feed.fetch_wait);
    `.qpipe.job.kafka_feed.join_wait`.qpipe.job.kafka_feed.fetch_wait set' 2#0D00:00:00.05;
    quiet:.qt.qpipe.job.kafka_feed.once .qt.qpipe.job.kafka_feed.fake[];
    none:.qt.qpipe.job.kafka_feed.once (.qt.qpipe.job.kafka_feed.fake[]),enlist[`assignment]!enlist {[c] ()};
    `.qpipe.job.kafka_feed.join_wait`.qpipe.job.kafka_feed.fetch_wait set' w;
    .qunit.assertEquals[quiet`outcome`rows;(`done;0);"a partition with nothing on it: one turn that found nothing"];
    .qunit.assertEquals[none`outcome;`failed;"no partition: nothing was consumed, and that is not done"];
    .qunit.assertTrue[none[`reason] like "*the consumer group assigned no partition within*";"the outcome says why"]};

/ --- a feed nothing gets through reads as failing -------------------------------
/ The cycle traps what fails and the client only calls back, so no turn threw: brokers down, credentials refused, no
/ such topic or every publish refused by the plant left the job's health at `failed 0`.

/ Run n turns as the shell does over the fake api with `patch` laid on it and `pub` as the plant.
/ @return `failed`why`raised: the failed turns counted, the last error, and how many turns threw (each is a log line)
.qt.qpipe.job.kafka_feed.turns_of:{[n;patch;pub]
    `.qpipe.job.kafka_feed.api set (.qt.qpipe.job.kafka_feed.fake[]),patch;
    `.qpipe.job.kafka_feed.publish set pub;
    was:.qetl.stream_health.of[`kafka_feed]`failed;
    f:.qetl.job.stream.timed[`kafka_feed;.qpipe.job.kafka_feed.on_timer];
    raised:sum {[f;i] @[{[f;i] f i; 0}[f];i;{[e] 1}]}[f] each til n;
    h:.qetl.stream_health.of`kafka_feed;
    `failed`why`raised!((h`failed)-was;h`last_error;raised)}

/ Run f with a fresh consumer, and put back what it changed.
.qt.qpipe.job.kafka_feed.fresh:{[f]
    names:`.qpipe.job.kafka_feed.api`.qpipe.job.kafka_feed.state`.qpipe.job.kafka_feed.publish`.qpipe.job.kafka_feed.held`.qpipe.job.kafka_feed.raised_at`.qpipe.job.kafka_feed.inbox`.qpipe.job.kafka_feed.client`.qpipe.job.kafka_feed.delivered_at`.qetl.kafka.diag.all_down_at;
    s:get each names;
    `.qpipe.job.kafka_feed.delivered_at`.qetl.kafka.diag.all_down_at set\: 0Np;
    `.qpipe.job.kafka_feed.state set .qetl.kafka.state_new[];
    `.qpipe.job.kafka_feed.held set (`symbol$())!`timestamp$();
    `.qpipe.job.kafka_feed.raised_at set 0Np;
    `.qpipe.job.kafka_feed.inbox set ();
    `.qpipe.job.kafka_feed.client set 7i;
    r:@[.qt.qpipe.job.kafka_feed.with_log;f;{(`threw;x)}];
    names set' s;
    if[`threw~first r; 'last r];
    r}

/ What the client says on every poll, with no partition held.
.qt.qpipe.job.kafka_feed.said:{[code;reason]
    `poll`assignment!({[code;reason;c;ms;n] .qpipe.job.kafka_feed.on_error[c;code;reason]; 0}[code;reason];{[c] ()})}
.qt.qpipe.job.kafka_feed.taken:{[t;x] count x}

.qt.qpipe.job.kafka_feed.test_a_feed_that_cannot_reach_its_records_is_failing_until_it_can:{[t]
    r:{[u] .qt.qpipe.job.kafka_feed.fresh {[u]
        down:.qt.qpipe.job.kafka_feed.turns_of[5;.qt.qpipe.job.kafka_feed.said[-187i;"4/4 brokers are down"];.qt.qpipe.job.kafka_feed.taken];
        / the brokers are back, the cause still open: an idle topic, then a record
        idle:.qt.qpipe.job.kafka_feed.turns_of[3;()!();.qt.qpipe.job.kafka_feed.taken];
        .qpipe.job.kafka_feed.on_message .qt.qpipe.job.kafka_feed.msg 0j;
        got:.qt.qpipe.job.kafka_feed.turns_of[1;()!();.qt.qpipe.job.kafka_feed.taken];
        `down`idle`got!(down;idle;got)}}[];
    .qunit.assertEquals[r[`down]`failed`raised;5 1;"every turn is counted, one of them logged"];
    .qunit.assertTrue[(r[`down]`why) like "bootstrap stage failed: all_down (4/4 brokers are down)";"with the client's words"];
    .qunit.assertEquals[(r[`idle]`failed;r[`got]`failed);0 0;"healthy once a partition is held, with nothing on the topic or something"]};

.qt.qpipe.job.kafka_feed.test_refused_credentials_an_unknown_topic_and_a_refusing_plant_are_failing:{[t]
    sasl:.qt.qpipe.job.kafka_feed.fresh {.qt.qpipe.job.kafka_feed.turns_of[2;.qt.qpipe.job.kafka_feed.said[-169i;"sasl_plain://b:9092/bootstrap: SASL authentication error"];.qt.qpipe.job.kafka_feed.taken]};
    / the topic is not there, while a partition of another one is held
    gone:.qt.qpipe.job.kafka_feed.fresh {.qt.qpipe.job.kafka_feed.turns_of[2;enlist[`poll]!enlist {[c;ms;n]
        .qpipe.job.kafka_feed.on_message @[.qt.qpipe.job.kafka_feed.msg 0j;`mtype`topic`data;:;(`UNKNOWN_TOPIC_OR_PART;`uqf.gone;"x"$"no such topic")]; 1};.qt.qpipe.job.kafka_feed.taken]};
    refused:.qt.qpipe.job.kafka_feed.fresh {
        .qpipe.job.kafka_feed.on_message .qt.qpipe.job.kafka_feed.msg 0j;
        bad:.qt.qpipe.job.kafka_feed.turns_of[3;()!();{[t;x] '"the tickerplant refused a batch"}];
        (bad;.qt.qpipe.job.kafka_feed.turns_of[1;()!();.qt.qpipe.job.kafka_feed.taken])};
    .qunit.assertEquals[(sasl`failed;gone`failed;refused[0]`failed);2 2 3;"each turn is counted as failed"];
    .qunit.assertTrue[(sasl`why) like "bootstrap stage failed: sasl at b:9092*";"the credentials"];
    .qunit.assertTrue[(gone`why) like "consume stage failed: unknown_topic, topic uqf.gone*";"the topic"];
    .qunit.assertEquals[refused[0]`why`raised;("publish failed: the tickerplant refused a batch";1);"the plant's refusal, raised once"];
    .qunit.assertEquals[refused[1]`failed;0;"and healthy once the plant takes the batch it kept"]};

/ What the client reports and gets over by itself is not a failure.
.qt.qpipe.job.kafka_feed.test_trouble_waits_for_a_connection_that_settles:{[t]
    r:.qt.qpipe.job.kafka_feed.fresh {
        n:.z.p; none:(`symbol$())!`timestamp$();
        .qetl.kafka.diag.context[`bootstrap]:enlist "localhost:9092";
        say:{.qetl.kafka.diag.report[-195i;"localhost:9092/bootstrap: Connect to ipv6#[::1]:9092 failed: Connection refused"]};
        say[]; once:.qetl.kafka.diag.trouble[none;0Np;n+0D00:01];
        say[]; early:.qetl.kafka.diag.trouble[none;0Np;n+0D00:00:01];
        late:.qetl.kafka.diag.trouble[none;0Np;n+0D00:01];
        gone_quiet:.qetl.kafka.diag.trouble[none;0Np;n+0D05];
        (once;early;gone_quiet;late)};
    .qunit.assertEquals[3#r;("";"";"");"refused once, still starting, or not said again for hours"];
    .qunit.assertTrue[(last r) like "bootstrap stage failed: connect at localhost:9092*";"but not when it goes on with no partition held"]};

/ One broker of three down, its partitions led by the others: the feed read failing at every turn that found nothing new.
.qt.qpipe.job.kafka_feed.test_one_broker_down_is_no_failure_and_all_of_them_is:{[t]
    down:{[said;c;ms;n] {[c;m] .qpipe.job.kafka_feed.on_error[c] . m}[c] each said; 0};
    two:enlist (-195i;"b2:9092/2: Connect to ipv4#10.0.0.2:9092 failed: Connection refused");
    r:.qt.qpipe.job.kafka_feed.fresh {[down;two;u]
        one:.qt.qpipe.job.kafka_feed.turns_of[20;enlist[`poll]!enlist down two;.qt.qpipe.job.kafka_feed.taken];
        every:.qt.qpipe.job.kafka_feed.turns_of[3;enlist[`poll]!enlist down two,enlist (-187i;"3/3 brokers are down");.qt.qpipe.job.kafka_feed.taken];
        / the others are back, and deliver
        .qpipe.job.kafka_feed.on_message .qt.qpipe.job.kafka_feed.msg 0j;
        .qt.qpipe.job.kafka_feed.turns_of[1;()!();.qt.qpipe.job.kafka_feed.taken];
        back:.qt.qpipe.job.kafka_feed.turns_of[20;enlist[`poll]!enlist down two;.qt.qpipe.job.kafka_feed.taken];
        (one`failed;every`failed;back`failed)}[down;two];
    .qunit.assertEquals[r;0 3 0;"failed turns with one broker down, with every one, and with one again once a record came"]};

/ A spare member of the group holds no partition, for good: two refusals of a broker restarted hours ago kept it failing.
.qt.qpipe.job.kafka_feed.test_a_spare_member_forgets_an_old_failure:{[t]
    r:.qt.qpipe.job.kafka_feed.fresh {
        spare:enlist[`assignment]!enlist {[c] ()};
        .qt.qpipe.job.kafka_feed.turns_of[3;.qt.qpipe.job.kafka_feed.said[-195i;"b:9092/bootstrap: Connect to ipv4#10.0.0.1:9092 failed: Connection refused"];.qt.qpipe.job.kafka_feed.taken];
        update first_seen:first_seen-0D05, touched:touched-0D05 from `.qetl.kafka.diag.causes;
        .qt.qpipe.job.kafka_feed.turns_of[5;spare;.qt.qpipe.job.kafka_feed.taken]`failed};
    .qunit.assertEquals[r;0;"nothing reported since: it is a spare, not a failure"]};

/ One turn is all a --once run has: what the cycle trapped ends it as failed, not done.
.qt.qpipe.job.kafka_feed.test_a_once_run_whose_turn_fails_is_not_done:{[t]
    `.qpipe.job.kafka_feed.raised_at set 0Np;
    w:.qpipe.job.kafka_feed.fetch_wait; `.qpipe.job.kafka_feed.fetch_wait set 0D00:00:00.05;
    api:(.qt.qpipe.job.kafka_feed.fake[]),enlist[`commit]!enlist {[c;t;o] '"broker went away"};
    r:.qt.qpipe.job.kafka_feed.once api,enlist[`poll]!enlist {[c;ms;n] .qpipe.job.kafka_feed.on_message .qt.qpipe.job.kafka_feed.msg 0j; 0};
    `.qpipe.job.kafka_feed.fetch_wait set w; `.qpipe.job.kafka_feed.raised_at set 0Np;
    .qunit.assertEquals[r`outcome;`failed;"the turn did not work"];
    .qunit.assertTrue[(r`reason) like "offset commit failed: broker went away";"and says why"]};
