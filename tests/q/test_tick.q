// test_tick.q - tests for src/etl/core/tick.q. Load src/etl/core/tick.q,
// tests/lib/qunit.q and tests/lib/support.q before this file.


/ Where a recorder puts what it received. Reset per test, because the
/ plant is process-global state and a test that inherited the last one's
/ subscriptions would pass for the wrong reason.
.qt.qetl.tick.received:();

/ A sink that records instead of sending. This is the whole reason the
/ plant takes a callable rather than a raw handle: the tested path and the
/ shipped path are the same line of code.
.qt.qetl.tick.recorder:{[m] `.qt.qetl.tick.received set .qt.qetl.tick.received,enlist m; count m};

/ A fresh plant with two declared tables.
.qt.qetl.tick.setup:{[]
    .qetl.tick.reset[];
    `.qt.qetl.tick.received set ();
    .qetl.tick.schema[`tt_trade;([] time:`timestamp$(); sym:`symbol$(); px:`float$())];
    .qetl.tick.schema[`tt_quote;([] time:`timestamp$(); sym:`symbol$(); bid:`float$())];
    };

/ ---------------------------------------------------------------- SCHEMAS

.qt.qetl.tick.test_a_schema_must_lead_with_time:{[t]
    .qetl.tick.reset[];
    .qunit.assertThrows[.qetl.tick.schema[`tt_x;];([] sym:`symbol$(); px:`float$());
        "*first column must be `time*";
        "the plant stamps time at the front, so a schema without it describes rows nobody will receive"]};

.qt.qetl.tick.test_a_schema_must_be_an_empty_unkeyed_table:{[t]
    .qetl.tick.reset[];
    .qunit.assertThrows[.qetl.tick.schema[`tt_x;];([] time:enlist .z.p; sym:enlist `EURUSD);
        "*must be EMPTY*";"a schema declares a shape, not data"];
    .qunit.assertThrows[.qetl.tick.schema[`tt_x;];([sym:`symbol$()] time:`timestamp$());
        "*unkeyed*";"a tickerplant appends, so it has no use for a key"]};

/ ----------------------------------------------------------- SUBSCRIPTION

.qt.qetl.tick.test_subscribing_returns_the_schemas:{[t]
    .qt.qetl.tick.setup[];
    r:.qetl.tick.subscribe[`tt_trade;.qt.qetl.tick.recorder];
    .qunit.assertEquals[key r;enlist `tt_trade;"the tables subscribed to"];
    .qunit.assertEquals[cols r`tt_trade;`time`sym`px;
        "with their shapes, so a subscriber can build its own tables without a second round trip racing the first batch"]};

.qt.qetl.tick.test_subscribing_to_everything:{[t]
    .qt.qetl.tick.setup[];
    .qunit.assertEquals[asc key .qetl.tick.subscribe[`;.qt.qetl.tick.recorder];`s#`tt_quote`tt_trade;
        "a lone backtick means every table the plant knows"]};

.qt.qetl.tick.test_a_batch_reaches_only_its_own_subscribers:{[t]
    / The bug this guards is a one-character one: `where tbl=tbl` inside a
    / qSQL clause compares the COLUMN with itself, is true for every row,
    / and sends every table to every subscriber.
    .qt.qetl.tick.setup[];
    .qetl.tick.subscribe[`tt_trade;.qt.qetl.tick.recorder];
    .qetl.tick.publish[`tt_trade;([] sym:enlist `EURUSD; px:enlist 1.085)];
    .qetl.tick.publish[`tt_quote;([] sym:enlist `EURUSD; bid:enlist 1.0849)];
    .qunit.assertEquals[count .qt.qetl.tick.received;1;"the quote was published but nobody had asked for it"];
    .qunit.assertEquals[.qt.qetl.tick.received[0;1];`tt_trade;"and what arrived is the table that was subscribed to"]};

.qt.qetl.tick.test_subscribing_to_an_undeclared_table_is_refused:{[t]
    .qt.qetl.tick.setup[];
    .qunit.assertThrows[.qetl.tick.subscribe[;.qt.qetl.tick.recorder];`tt_nope;
        "*no schema for tt_nope*";
        "otherwise a typo in a table name is a subscriber that waits forever and reports healthy"]};

.qt.qetl.tick.test_a_sink_must_be_callable:{[t]
    .qt.qetl.tick.setup[];
    .qunit.assertThrows[.qetl.tick.subscribe[`tt_trade;];`notafunction;
        "*must be callable*";"a symbol cannot receive a batch"]};

.qt.qetl.tick.test_unsubscribing_stops_delivery:{[t]
    .qt.qetl.tick.setup[];
    .qetl.tick.subscribe[`tt_trade`tt_quote;.qt.qetl.tick.recorder];
    .qunit.assertEquals[.qetl.tick.unsubscribe .qt.qetl.tick.recorder;2;"both subscriptions went"];
    .qetl.tick.publish[`tt_trade;([] sym:enlist `EURUSD; px:enlist 1.085)];
    .qunit.assertEmpty[.qt.qetl.tick.received;"and nothing arrives afterwards"]};

/ #2491: two jobs in one process subscribe it to a table they share; the
/ plant kept a row per call, so the process got every batch twice.
.qt.qetl.tick.test_a_sink_subscribed_twice_to_a_table_receives_each_batch_once:{[t]
    .qt.qetl.tick.setup[];
    .qetl.tick.subscribe[`tt_trade;.qt.qetl.tick.recorder];
    .qetl.tick.subscribe[`tt_trade`tt_quote;.qt.qetl.tick.recorder];
    .qetl.tick.publish[`tt_trade;([] sym:enlist `EURUSD; px:enlist 1.085)];
    .qunit.assertEquals[count .qt.qetl.tick.received;1;"one batch, delivered once"];
    .qunit.assertEquals[asc exec tbl from .qetl.tick.subscribers;`s#`tt_quote`tt_trade;"one row per table it asked for"]};

/ ------------------------------------------------------------- PUBLISHING

.qt.qetl.tick.test_the_plant_stamps_time_at_the_front:{[t]
    .qt.qetl.tick.setup[];
    .qetl.tick.subscribe[`tt_trade;.qt.qetl.tick.recorder];
    .qetl.tick.publish[`tt_trade;([] sym:`EURUSD`GBPUSD; px:1.085 1.265)];
    batch:.qt.qetl.tick.received[0;2];
    .qunit.assertEquals[first cols batch;`time;
        "time leads, matching every schema in src/etl/plant_tables.q"];
    .qunit.assertEquals[count distinct exec time from batch;1;
        "one stamp for the batch, not one per row - the rows arrived together"]};

.qt.qetl.tick.test_a_publishers_own_time_is_stripped_and_replaced:{[t]
    / Stripped, not refused - matching .qtorq.publish, which strips before
    / forwarding to TorQ's stp1. The two paths must treat the same mistake
    / the same way, or a job developed against the TorQ stack fails on
    / first contact with this plant.
    .qt.qetl.tick.setup[];
    .qetl.tick.subscribe[`tt_trade;.qt.qetl.tick.recorder];
    theirs:2020.01.01D00:00:00;
    .qetl.tick.publish[`tt_trade;([] time:enlist theirs; sym:enlist `EURUSD; px:enlist 1.085)];
    batch:.qt.qetl.tick.received[0;2];
    .qunit.assertEquals[cols batch;`time`sym`px;"the batch still has exactly its declared columns"];
    .qunit.assertTrue[theirs<first exec time from batch;
        "and `time` holds the plant's stamp, not the publisher's - the value is REPLACED, which is why a source's own event time must never be called `time`"]};

.qt.qetl.tick.test_a_column_list_batch_is_not_searched_for_a_time_column:{[t]
    / The strip must not evaluate `cols` on a list-of-columns batch. q's
    / `and` does not short-circuit, so the one-line spelling of this check
    / threw `type` on every feed in the tree - found live, not in review.
    .qt.qetl.tick.setup[];
    .qetl.tick.subscribe[`tt_trade;.qt.qetl.tick.recorder];
    .qunit.assertEquals[.qetl.tick.publish[`tt_trade;(enlist `EURUSD;enlist 1.085)];1;
        "a batch with no column names publishes without the strip looking for one"]};

.qt.qetl.tick.test_a_keyed_batch_is_refused:{[t]
    .qt.qetl.tick.setup[];
    .qunit.assertThrows[.qetl.tick.publish[`tt_trade;];([sym:enlist `EURUSD] px:enlist 1.085);
        "*KEYED table*";
        "a tickerplant appends - upserting by key would silently drop the ticks that make a log a log"]};

.qt.qetl.tick.test_an_atom_column_is_refused:{[t]
    / The most common way a feed written against this shape goes wrong:
    / the row count comes from column length, so a one-row batch of atoms
    / reads as a one-COLUMN batch.
    .qt.qetl.tick.setup[];
    .qunit.assertThrows[.qetl.tick.publish[`tt_trade;];(`EURUSD;1.085);
        "*is an ATOM*";"and it is caught at the door rather than landing sideways"]};

.qt.qetl.tick.test_columns_may_be_published_as_a_list:{[t]
    .qt.qetl.tick.setup[];
    .qetl.tick.subscribe[`tt_trade;.qt.qetl.tick.recorder];
    .qunit.assertEquals[.qetl.tick.publish[`tt_trade;(enlist `EURUSD;enlist 1.085)];1;"one row went"];
    .qunit.assertEquals[.qt.qetl.tick.received[0;2];
        ([] time:1#first exec time from .qt.qetl.tick.received[0;2]; sym:enlist `EURUSD; px:enlist 1.085);
        "and it arrives as a TABLE - a subscriber should not have to know how its upstream spelled the batch"]};

.qt.qetl.tick.test_a_column_list_needs_a_declared_schema:{[t]
    .qetl.tick.reset[];
    .qunit.assertThrows[.qetl.tick.publish[`tt_unknown;];(enlist `EURUSD;enlist 1.085);
        "*cannot name them*";
        "the plant has no way to name unlabelled columns for a table it was never told about"]};

.qt.qetl.tick.test_publishing_returns_the_row_count:{[t]
    .qt.qetl.tick.setup[];
    .qunit.assertEquals[.qetl.tick.publish[`tt_trade;([] sym:`EURUSD`GBPUSD`USDJPY; px:1.085 1.265 149.5)];3;
        "three rows in, three reported"]};

/ #2326: a declared schema was learned but never compared, so a batch of
/ any shape was logged and sent under a schema that said otherwise.
.qt.qetl.tick.test_a_batch_that_is_not_its_schema_is_refused_before_delivery:{[t]
    .qt.qetl.tick.setup[];
    .qetl.tick.subscribe[`tt_trade;.qt.qetl.tick.recorder];
    .qunit.assertThrows[.qetl.tick.publish[`tt_trade;];([] wrong:enlist `EURUSD);
        "*tt_trade does not match its schema - missing sym, px; unexpected wrong;*";
        "a batch with other columns is refused, naming them"];
    .qunit.assertThrows[.qetl.tick.publish[`tt_trade;];([] sym:enlist `EURUSD; px:enlist 1);
        "*px is type 7h, the schema's is 9h;*";"and so is one whose column has another type"];
    .qunit.assertThrows[.qetl.tick.publish[`tt_trade;];(enlist `EURUSD;enlist 1);
        "*px is type 7h*";"in the list-of-columns form too"];
    .qunit.assertEquals[count .qt.qetl.tick.received;0;"nothing reached the subscriber"];
    .qunit.assertEquals[.qetl.tick.publish[`tt_trade;([] sym:enlist `EURUSD; px:enlist 1.085)];1;
        "a batch of the schema's shape still publishes"];
    .qunit.assertEquals[count .qt.qetl.tick.received;1;"and is delivered"]};

/ #2492: fan_out applied each sink untrapped, so one that threw stopped
/ delivery to every later subscriber and reached the publisher as a refusal
/ of a batch the log already held - and its retry logged it again.
.qt.qetl.tick.test_a_sink_that_throws_costs_no_other_subscriber_the_batch:{[t]
    .qt.qetl.tick.fresh_log[];
    .qetl.tick.subscribe[`tt_trade;{[m] '"sink exploded"}];
    .qetl.tick.subscribe[`tt_trade;.qt.qetl.tick.recorder];
    .qunit.assertEquals[.qetl.tick.publish[`tt_trade;([] sym:enlist `EURUSD; px:enlist 1.085)];1;
        "the batch is logged, so the plant has accepted it and says so"];
    .qunit.assertEquals[count .qt.qetl.tick.received;1;"the subscriber after the failing one still gets it"];
    .qunit.assertEquals[.qetl.tick.msg_count;1;"and the log holds it once"]};

.qt.qetl.tick.test_a_learned_schema_refuses_a_later_batch_of_another_shape:{[t]
    .qetl.tick.reset[];
    .qetl.tick.publish[`tt_new;([] sym:enlist `EURUSD; px:enlist 1.085)];
    .qunit.assertThrows[.qetl.tick.publish[`tt_new;];([] sym:enlist `EURUSD);
        "*tt_new does not match its schema - missing px;*";
        "the first batch's shape is the schema subscribers were given"]};

/ ------------------------------------------------------------------- LOG

/ A log directory of this test's own, removed and recreated per test so a
/ previous test's messages cannot be counted as this one's. Named for this
/ process (#1012): sessions and worktrees run the suite at once, and two runs
/ sharing one directory truncated or appended to each other's logs.
.qt.qetl.tick.log_dir:{[] "/tmp/uqf_ticktest_",string .z.i};

.qt.qetl.tick.afterNamespace_remove_the_log_dir:{[] system "rm -rf ",.qt.qetl.tick.log_dir[];}

.qt.qetl.tick.fresh_log:{[]
    system "rm -rf ",.qt.qetl.tick.log_dir[];
    .qetl.tick.reset[];
    `.qt.qetl.tick.received set ();
    .qetl.tick.schema[`tt_trade;([] time:`timestamp$(); sym:`symbol$(); px:`float$())];
    .qetl.tick.open_log[.qt.qetl.tick.log_dir[];`tt;2026.01.01];
    };

.qt.qetl.tick.test_a_new_log_starts_empty_and_counts_what_goes_in:{[t]
    .qt.qetl.tick.fresh_log[];
    .qetl.tick.publish[`tt_trade;([] sym:`EURUSD`GBPUSD; px:1.085 1.265)];
    .qetl.tick.publish[`tt_trade;([] sym:enlist `USDJPY; px:enlist 149.5)];
    .qunit.assertEquals[.qetl.tick.msg_count;2;"two messages, not three rows - a message is a batch"]};

.qt.qetl.tick.test_reopening_a_log_sees_what_is_already_in_it:{[t]
    / The property that makes a restart mid-day recoverable: the messages
    / already written are the ones replay will hand back.
    .qt.qetl.tick.fresh_log[];
    .qetl.tick.publish[`tt_trade;([] sym:enlist `EURUSD; px:enlist 1.085)];
    p:.qetl.tick.log_path;
    .qetl.tick.reset[];
    .qetl.tick.schema[`tt_trade;([] time:`timestamp$(); sym:`symbol$(); px:`float$())];
    .qunit.assertEquals[.qetl.tick.open_log[.qt.qetl.tick.log_dir[];`tt;2026.01.01];1;
        "reopening finds the message already there rather than truncating it"];
    .qunit.assertEquals[.qetl.tick.log_path;p;"and it is the same file"]};

.qt.qetl.tick.test_a_plant_with_no_log_still_publishes:{[t]
    / A service that genuinely does not need recovery should be able to
    / say so by not opening a log, rather than by writing to /dev/null.
    .qt.qetl.tick.setup[];
    .qetl.tick.subscribe[`tt_trade;.qt.qetl.tick.recorder];
    .qunit.assertEquals[.qetl.tick.publish[`tt_trade;([] sym:enlist `EURUSD; px:enlist 1.085)];1;
        "no log, and the batch still goes out"];
    .qunit.assertEquals[count .qt.qetl.tick.received;1;"to the subscriber that wanted it"]};

/ ---------------------------------------------------------------- REPLAY

.qt.qetl.tick.test_replay_hands_back_every_message_in_order:{[t]
    .qt.qetl.tick.fresh_log[];
    .qetl.tick.publish[`tt_trade;([] sym:`EURUSD`GBPUSD; px:1.085 1.265)];
    .qetl.tick.publish[`tt_trade;([] sym:enlist `USDJPY; px:enlist 149.5)];
    `.qt.qetl.tick.seen set ();
    n:.qetl.tick.replay[.qetl.tick.log_path;{[t;r] `.qt.qetl.tick.seen set .qt.qetl.tick.seen,enlist (t;count r);}];
    .qunit.assertEquals[n;2;"both messages replayed"];
    .qunit.assertEquals[.qt.qetl.tick.seen;((`tt_trade;2);(`tt_trade;1));
        "in the order they were published, with their original batching"]};

.qt.qetl.tick.test_a_replayed_batch_is_a_table_like_a_live_one:{[t]
    / The bug this guards is subtle and only ever shows up after a
    / restart: if the log kept the raw column-list form a feed published
    / while subscribers received a table, a job's live path and its
    / recovery path would receive different shapes.
    .qt.qetl.tick.fresh_log[];
    .qetl.tick.publish[`tt_trade;(enlist `EURUSD;enlist 1.085)];
    `.qt.qetl.tick.shapes set ();
    .qetl.tick.replay[.qetl.tick.log_path;{[t;r] `.qt.qetl.tick.shapes set .qt.qetl.tick.shapes,type r;}];
    .qunit.assertEquals[.qt.qetl.tick.shapes;enlist 98h;
        "published as columns, replayed as a table - the same thing a subscriber saw live"]};

/ #1071: the plant's half of a remote replay. Only the wanted tables come
/ back, in log order, and the caller is subscribed in the same call, so a
/ publish after it reaches the caller live and is not in what came back.
.qt.qetl.tick.test_replay_then_subscribe_hands_back_the_log_and_subscribes_in_one_call:{[t]
    .qt.qetl.tick.fresh_log[];
    .qetl.tick.publish[`tt_trade;([] sym:`EURUSD`GBPUSD; px:1.085 1.265)];
    .qetl.tick.publish[`tt_quote;([] sym:enlist `EURUSD; bid:enlist 1.084)];
    .qetl.tick.publish[`tt_trade;([] sym:enlist `USDJPY; px:enlist 149.5)];
    m:.qetl.tick.replay_then_subscribe[`tt_trade;.qt.qetl.tick.recorder];
    .qunit.assertEquals[(first each m;count each last each m);(`tt_trade`tt_trade;2 1);
        "the wanted table's messages, in the order published, and no other table's"];
    .qetl.tick.publish[`tt_trade;([] sym:enlist `AUDUSD; px:enlist 0.66)];
    .qunit.assertEquals[count .qt.qetl.tick.received;1;"and the caller now receives what is published live"]};

.qt.qetl.tick.test_replay_then_subscribe_with_no_log_only_subscribes:{[t]
    .qt.qetl.tick.setup[];
    .qunit.assertEquals[.qetl.tick.replay_then_subscribe[`tt_trade;.qt.qetl.tick.recorder];();"nothing to replay"];
    .qetl.tick.publish[`tt_trade;([] sym:enlist `EURUSD; px:enlist 1.085)];
    .qunit.assertEquals[count .qt.qetl.tick.received;1;"subscribed all the same"]};

.qt.qetl.tick.test_replaying_a_log_that_is_not_there_is_not_an_error:{[t]
    .qunit.assertEquals[.qetl.tick.replay[hsym `$"/tmp/uqf_ticktest_nonexistent";{[t;r] r}];0;
        "a first start has no log to replay, which is ordinary rather than exceptional"]};

.qt.qetl.tick.test_replay_restores_the_root_upd_it_found:{[t]
    / q's -11! calls `upd` at root by name, so replay has to install one.
    / Leaving it installed would send live traffic into recovery code.
    .qt.qetl.tick.fresh_log[];
    .qetl.tick.publish[`tt_trade;([] sym:enlist `EURUSD; px:enlist 1.085)];
    `upd set {[tb;r] `.qt.qetl.tick.marker set `live};
    .qetl.tick.replay[.qetl.tick.log_path;{[tb;r] }];
    / `key `.`, not `key ` ` - the latter lists NAMESPACES, so it answers
    / 0b for a root variable that is sitting right there.
    .qunit.assertTrue[`upd in key `.;"the root upd is still there"];
    / `(get `upd)`, not a bare `upd`: this file used to run inside a `\d` block,
    / where an unqualified name resolves against .qt.qetl.tick first.
    (get `upd)[`x;()];
    .qunit.assertEquals[.qt.qetl.tick.marker;`live;"and it is the one that was there before, not the replay handler"];
    ![`.;();0b;enlist `upd]};

.qt.qetl.tick.test_replay_leaves_no_upd_behind_when_there_was_none:{[t]
    .qt.qetl.tick.fresh_log[];
    .qetl.tick.publish[`tt_trade;([] sym:enlist `EURUSD; px:enlist 1.085)];
    if[`upd in key `.; ![`.;();0b;enlist `upd]];
    .qetl.tick.replay[.qetl.tick.log_path;{[tb;r] }];
    .qunit.assertFalse[`upd in key `.;
        "a process that had no root upd should not acquire one by replaying"]};

/ A log with two whole messages and then the start of a third that a crash
/ cut off mid-write (#1048). Closes the plant's handle first, so the junk is
/ appended to a file nothing else is writing to. Returns the log's path and
/ how many bytes the two whole messages take.
.qt.qetl.tick.torn_log:{[]
    .qt.qetl.tick.fresh_log[];
    .qetl.tick.publish[`tt_trade;([] sym:`EURUSD`GBPUSD; px:1.085 1.265)];
    .qetl.tick.publish[`tt_trade;([] sym:enlist `USDJPY; px:enlist 149.5)];
    p:.qetl.tick.log_path;
    good:hcount p;
    .qetl.tick.reset[];
    p 1: (read1 p),0x01020304050607;
    .qetl.tick.schema[`tt_trade;([] time:`timestamp$(); sym:`symbol$(); px:`float$())];
    (p;good)};

.qt.qetl.tick.test_reopening_a_torn_log_cuts_it_back_to_its_whole_messages:{[t]
    / -11!(-2) answers a torn log with (messages;valid bytes), not a count.
    / Storing that pair as msg_count and appending after the torn bytes put
    / every later message where no replay could reach it.
    pg:.qt.qetl.tick.torn_log[];
    n:.qetl.tick.open_log[.qt.qetl.tick.log_dir[];`tt;2026.01.01];
    .qunit.assertEquals[n;2;"the two whole messages, as a count rather than a (count;bytes) pair"];
    .qunit.assertEquals[.qetl.tick.msg_count;2;"msg_count is the count too"];
    .qunit.assertEquals[hcount first pg;last pg;"the torn bytes are cut off"]};

.qt.qetl.tick.test_a_log_with_a_torn_header_is_started_again:{[t]
    {[k]
        .qt.qetl.tick.fresh_log[];
        .qetl.tick.publish[`tt_trade;([] sym:enlist `EURUSD; px:enlist 1.085)];
        p:.qetl.tick.log_path;
        full:read1 p;
        .qetl.tick.reset[];
        p 1: k#full;
        n:.qetl.tick.open_log[.qt.qetl.tick.log_dir[];`tt;2026.01.01];
        .qetl.tick.schema[`tt_trade;([] time:`timestamp$(); sym:`symbol$(); px:`float$())];
        .qetl.tick.publish[`tt_trade;([] sym:enlist `AUDUSD; px:enlist 0.66)];
        .qunit.assertEquals[(n;-11!(-2;p));(0;1);"a header of ",string[k]," bytes holds no message: the log starts again and the next one replays"]} each 0 4 7;
    }

.qt.qetl.tick.test_messages_published_after_a_torn_log_is_reopened_replay:{[t]
    pg:.qt.qetl.tick.torn_log[];
    .qetl.tick.open_log[.qt.qetl.tick.log_dir[];`tt;2026.01.01];
    .qetl.tick.publish[`tt_trade;([] sym:enlist `AUDUSD; px:enlist 0.66)];
    .qetl.tick.publish[`tt_trade;([] sym:enlist `NZDUSD; px:enlist 0.60)];
    .qunit.assertEquals[-11!(-2;first pg);4;"the log is whole again: four messages, no torn tail"];
    `.qt.qetl.tick.seen set ();
    n:.qetl.tick.replay[first pg;{[t;r] `.qt.qetl.tick.seen set .qt.qetl.tick.seen,enlist exec sym from r;}];
    .qunit.assertEquals[n;4;"all four replay"];
    .qunit.assertEquals[.qt.qetl.tick.seen;(`EURUSD`GBPUSD;enlist `USDJPY;enlist `AUDUSD;enlist `NZDUSD);
        "including the two written after the repair, in order"]};

.qt.qetl.tick.test_replaying_a_torn_log_hands_back_its_whole_messages:{[t]
    / A replaying job can start before the plant has reopened (and so
    / repaired) the log. It used to die with a bare 'type; it now gets the
    / whole messages, and leaves the file for the plant to repair.
    pg:.qt.qetl.tick.torn_log[];
    `.qt.qetl.tick.seen set ();
    n:.qetl.tick.replay[first pg;{[t;r] `.qt.qetl.tick.seen set .qt.qetl.tick.seen,enlist count r;}];
    .qunit.assertEquals[n;2;"the two whole messages"];
    .qunit.assertEquals[.qt.qetl.tick.seen;2 1;"replayed in order"];
    .qunit.assertEquals[-11!(-2;first pg);2,last pg;"replay reads the log; it does not rewrite it"]};

/ A disk that was full for a moment left half a message in the log, and every later batch was accepted after it, where no
/ replay read it. `append` is what a full disk fails: here it writes the half and throws.
.qt.qetl.tick.on_a_full_disk:{[f]
    saved:.qetl.tick.append;
    `.qetl.tick.append set {[msg] p:.qetl.tick.log_path; p 1: (read1 p),0x0102030405; '"No space left on device"};
    r:@[f;::;{[e] (`threw;e)}];
    `.qetl.tick.append set saved;
    r}

.qt.qetl.tick.test_a_batch_a_full_disk_refused_leaves_a_log_that_replays_the_later_ones:{[t]
    .qt.qetl.tick.fresh_log[];
    .qetl.tick.subscribe[`tt_trade;.qt.qetl.tick.recorder];
    pub:{[s] .qetl.tick.publish[`tt_trade;([] sym:enlist s; px:enlist 1.1)]};
    pub `EURUSD;
    r:.qt.qetl.tick.on_a_full_disk[{[pub;x] @[pub;`USDJPY;{[e] e}]}[pub]];
    .qunit.assertEquals[r;"No space left on device";"refused with the reason"];
    pub `AUDUSD;
    `.qt.qetl.tick.seen set ();
    n:.qetl.tick.replay[.qetl.tick.log_path;{[t;r] `.qt.qetl.tick.seen set .qt.qetl.tick.seen,exec sym from r;}];
    .qunit.assertEquals[(n;.qt.qetl.tick.seen);(2;`EURUSD`AUDUSD);"both accepted batches replay, the refused one does not"];
    .qunit.assertEquals[raze {exec sym from x 2} each .qt.qetl.tick.received;`EURUSD`AUDUSD;"nor was it delivered"];
    / a log that cannot be cut back refuses by name, until it can be
    real:.qetl.logtail.cut;
    `.qetl.logtail.cut set {[path;n] '"read-only"};
    r:.qt.qetl.tick.on_a_full_disk[{[pub;x] @[pub;`USDJPY;{[e] e}]}[pub]];
    after:@[pub;`NZDUSD;{[e] e}];
    `.qetl.logtail.cut set real;
    .qunit.assertTrue[all (r;after) like\: "publish: no batch is accepted - the log ends in half a message*";"by name, the next batch too"];
    pub `GBPUSD;
    .qunit.assertEquals[-11!(-2;.qetl.tick.log_path);3;"and it is mended as soon as it can be"]};

/ A release before this one appended after the tear: what is cut off when its log is opened again is kept, or it is not cut.
.qt.qetl.tick.test_what_follows_a_torn_log_is_kept_or_the_log_is_not_opened:{[t]
    pg:.qt.qetl.tick.torn_log[];
    was:read1 first pg;
    open:{[u] @[{.qetl.tick.open_log[.qt.qetl.tick.log_dir[];`tt;2026.01.01]};::;{[e] e}]};
    real:.qetl.tick.keep_tail;
    / a file that cannot be written: here, one inside a file
    `.qetl.tick.keep_tail set {[real;path;from;n] real[`$":tests/run_tests.q/log";from;n]}[real];
    r:open[];
    `.qetl.tick.keep_tail set real;
    .qunit.assertTrue[all r like/: ("open_log: the log ends in half a message, and *";"*Free the disk and start again, or move the log away*");"refused, with both ways on"];
    .qunit.assertEquals[read1 first pg;was;"and the log is as it was"];
    .qunit.assertEquals[open[];2;"opened once it can be"];
    d:hsym `$.qt.qetl.tick.log_dir[]; aside:(k where (k:key d) like "*.torn.*");
    kept:read1 each {` sv x,y}[d] each aside;
    {hdel ` sv x,y}[d] each aside;
    .qunit.assertEquals[kept;enlist 0x01020304050607;"the bytes after the last whole message are beside it"];};

/ hcount before every append took a one-row batch from 6 us to 20. The file is looked at when an append has failed, once until
/ one goes through, however many batches the full disk refuses.
.qt.qetl.tick.test_the_log_is_looked_at_only_when_an_append_failed:{[t]
    .qt.qetl.tick.fresh_log[];
    real:.qetl.logtail.ended; `.qt.qetl.tick.looks set 0;
    `.qetl.logtail.ended set {[real;p;m] `.qt.qetl.tick.looks set 1+.qt.qetl.tick.looks; real[p;m]}[real];
    pub:{[u] @[.qetl.tick.publish[`tt_trade;];([] sym:enlist `EURUSD; px:enlist 1.1);{[e] e}]};
    do[5;pub[]]; a:.qt.qetl.tick.looks;
    .qt.qetl.tick.on_a_full_disk[{[pub;x] do[5;pub[]]}[pub]]; b:.qt.qetl.tick.looks;
    do[5;pub[]];
    .qt.qetl.tick.on_a_full_disk[{[pub;x] pub[]}[pub]]; c:.qt.qetl.tick.looks;
    `.qetl.logtail.ended set real;
    .qunit.assertEquals[(a;b;c);0 1 2;"not for a batch that is logged, once for a full disk"];
    .qunit.assertEquals[-11!(-2;.qetl.tick.log_path);10;"and every accepted batch replays"]};

/ Where the whole messages end is read off the bytes a failed append left, and off the whole log when those are too few to know.
.qt.qetl.tick.test_the_end_of_the_whole_messages_is_found_from_what_a_failed_append_left:{[t]
    .qt.qetl.tick.fresh_log[];
    m:{[n] (`upd;`tt_trade;([] time:n#.z.p; sym:n#`EURUSD`GBPUSD; px:n#0f))};
    do[3;.qetl.tick.append m 2];
    p:.qetl.tick.log_path; whole:read1 p; n:count whole;
    next_one:m 50; b:8_-8!next_one;
    / a message that holds another's bytes, as a string column may
    nested:(`upd;`tt_trade;enlist enlist "c"$b); nb:8_-8!nested;
    walk:.qetl.logtail.walk; `.qt.qetl.tick.walks set 0;
    `.qetl.logtail.walk set {[walk;p] `.qt.qetl.tick.walks set 1+.qt.qetl.tick.walks; walk p}[walk];
    ends:{[p;whole;msg;b;k] p 1: whole,k#b; .qetl.logtail.ended[p;msg]}[p;whole];
    long_:ends[next_one;b] each 16 17 100,-1+count b; w0:.qt.qetl.tick.walks;
    held:ends[nested;nb] each 40 200,-1+count nb; w1:.qt.qetl.tick.walks;
    short:ends[next_one;b] each 0 1 2 5 15; w2:.qt.qetl.tick.walks;
    `.qetl.logtail.walk set walk; p 1: whole;
    .qunit.assertEquals[(long_;held;short);(4#n;3#n;5#n);"the same end, however much of the message was written"];
    .qunit.assertEquals[(w0;w1;w2);0 0 5;"the whole log is read only for a scrap shorter than what tells a message"]};

/ A new day's log that cannot be made left the plant with a closed handle, and no roll after it could work.
.qt.qetl.tick.test_a_roll_that_cannot_open_the_new_log_keeps_the_open_one:{[t]
    .qt.qetl.tick.fresh_log[];
    real:.qetl.tick.open_log;
    `.qetl.tick.open_log set {[d;n;dt] '"No space left on device"};
    r:@[.qetl.tick.roll;2026.01.02;{[e] e}];
    `.qetl.tick.open_log set real;
    .qunit.assertEquals[r;"No space left on device";"refused"];
    .qunit.assertEquals[.qetl.tick.publish[`tt_trade;([] sym:enlist `EURUSD; px:enlist 1.1)];1;"and the day's log still takes a batch"];
    .qunit.assertEquals[.qetl.tick.roll 2026.01.02;2026.01.01;"the next roll works"];
    .qetl.tick.reset[]};

/ ----------------------------------------------------------------- RESET

.qt.qetl.tick.test_reset_forgets_everything:{[t]
    .qt.qetl.tick.setup[];
    .qetl.tick.subscribe[`tt_trade;.qt.qetl.tick.recorder];
    .qetl.tick.reset[];
    .qunit.assertEmpty[.qetl.tick.subscribers;"no subscriptions"];
    .qunit.assertEmpty[.qetl.tick.schemas;"no schemas"];
    .qunit.assertEquals[.qetl.tick.msg_count;0;"and no message count carried over"]};

.qt.qetl.tick.test_reset_forgets_which_day_the_closed_log_was_for:{[t]
    .qt.qetl.tick.fresh_log[];
    .qunit.assertEquals[.qetl.tick.plant_day[];2026.01.01;"an open log names its day"];
    .qetl.tick.reset[];
    .qunit.assertEquals[.qetl.tick.plant_day[];0Nd;"a reset plant has no day"];
    .qunit.assertEquals[.qetl.tick.day_log 2026.01.01;`;"and no log file for the day it had"];
    .qunit.assertFalse[.qetl.tick.has_log 2026.01.01;"and holds no log for it"]};

/ --- #3259 ----------------------------------------------------------------

/ enlist ` subscribed to every table and replayed none: the replay read it as one table named `.
.qt.qetl.tick.test_enlist_null_replays_every_table_as_it_subscribes_to_every_one:{[t]
    .qt.qetl.tick.fresh_log[];
    .qetl.tick.publish[`tt_trade;([] sym:`EURUSD`GBPUSD; px:1.085 1.265)];
    r:.qetl.tick.replay_then_subscribe[enlist `;.qt.qetl.tick.recorder];
    .qunit.assertEquals[count r;1;"the one message replayed"];
    .qunit.assertEquals[exec tbl from .qetl.tick.subscribers;enlist `tt_trade;"and the table subscribed to"];
    .qunit.assertEquals[.qetl.tick.wanted enlist `;.qetl.tick.wanted `;"the two spellings name the same tables"]};

/ An unquoted mkdir -p made one directory per word of a spaced log directory.
.qt.qetl.tick.test_a_log_directory_with_a_space_is_one_directory:{[t]
    d:.qt.qetl.tick.log_dir[],"/with space";
    .qt.qetl.tick.fresh_log[];
    .qetl.tick.reset[];
    .qetl.tick.open_log[d;`tt;2026.01.01];
    .qunit.assertEquals[key hsym `$d;enlist `tt20260101;"the log is inside the spaced directory"];
    .qunit.assertEquals[`with in key hsym `$.qt.qetl.tick.log_dir[];0b;"and no directory named for its first word"];
    .qetl.tick.reset[]};

/ Rows stamped just after local midnight went into yesterday's log until the timer rolled it.
.qt.qetl.tick.test_a_batch_on_a_later_day_rolls_the_log_first_when_the_process_owns_its_day:{[t]
    .qt.qetl.tick.fresh_log[];
    .qetl.tick.reset[];
    .qetl.tick.schema[`tt_trade;([] time:`timestamp$(); sym:`symbol$(); px:`float$())];
    .qetl.tick.open_log[.qt.qetl.tick.log_dir[];`tt;.z.D-1];
    saved:.qetl.tick.on_new_day;
    `.qetl.tick.on_new_day set {[dt] .qetl.tick.roll dt};
    r:@[.qetl.tick.publish[`tt_trade;];([] sym:enlist `EURUSD; px:enlist 1.085);{[e] e}];
    `.qetl.tick.on_new_day set saved;
    .qunit.assertEquals[r;1;"published"];
    .qunit.assertEquals[.qetl.tick.log_date;.z.D;"into today's log, rolled first"];
    .qunit.assertEquals[first -11!(-2;.qetl.tick.day_log .z.D-1);0;"and none into yesterday's"];
    .qetl.tick.reset[]};

/ #3404 COREA3-11: a dictionary is not a keyed table, and a list of columns that does not fit the schema is named.
.qt.qetl.tick.test_a_dictionary_and_a_misshapen_list_of_columns_are_named:{[t]
    .qt.qetl.tick.setup[];
    .qunit.assertThrows[.qetl.tick.publish[`tt_trade;];`sym`px!(`EURUSD;1.085);
        "publish: tt_trade was given a dictionary - publish a table (enlist a one-row dictionary) or a list of column vectors";"a one-row dictionary"];
    .qunit.assertThrows[.qetl.tick.publish[`tt_trade;];(2#.z.p;`a`b;1 2f);
        "publish: tt_trade was given 3 column(s) and its schema has 2 besides time - the plant stamps time, so leave it out of a list of columns";"time in the list"];
    .qunit.assertThrows[.qetl.tick.publish[`tt_trade;];(`a`b;1 2 3f);"publish: tt_trade's columns have different lengths (2 3)";"ragged columns"]};
