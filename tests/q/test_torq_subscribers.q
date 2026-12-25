// test_torq_subscribers.q - what an outside real-time subscriber may run on the
// chained tickerplant (.qt.qtorq.subscribers), scripts/torqcode/handlers/subscribers.q.
//
// sctp1 runs no .pm, so a subscriber login from subscriber_users.csv got q's
// default .z.pg: any expression, `system` included. TorQ is not loaded here, so
// the file installs nothing; the checks it installs are tested directly.

\l scripts/torqcode/handlers/subscribers.q

/ The full logins, as sctp1 reads them from the starter pack's access list.
.uqf.subscriber.full:``admin`discovery

.qt.qtorq.subscribers.test_a_subscriber_cannot_run_arbitrary_q:{[t]
    .qunit.assertThrows[.uqf.subscriber.call[value;`rts];"system\"id -un\"";
        "subscriber: rts may only subscribe - .u.sub, tablelist or subdetails with symbol arguments";"a string query"];
    .qunit.assertThrows[.uqf.subscriber.call[value;`rts];(`system;"id -un");
        "subscriber: rts may only subscribe*";"a call that is not an entry point"];
    .qunit.assertThrows[.uqf.subscriber.call[value;`rts];({system x};"id -un");
        "subscriber: rts may only subscribe*";"a lambda"]};

.qt.qtorq.subscribers.test_a_subscription_argument_must_be_symbols:{[t]
    / a filtered subscription's filters are q text the tickerplant parses
    .qunit.assertThrows[.uqf.subscriber.call[value;`rts];(".u.sub";`trade;([] tabname:enlist`trade;filters:enlist"system\"id\"";columns:enlist""));
        "subscriber: rts may only subscribe*";"no table of filters"]};

.qt.qtorq.subscribers.test_a_subscriber_may_subscribe_through_both_paths:{[t]
    .qunit.assertTrue[all .uqf.subscriber.permitted each ((".u.sub";`trade;`);(`.u.sub;`trade;`EURUSD`GBPUSD);(`tablelist;`);(`subdetails;`trade`quote;`));
        ".u.sub as the guide documents it, and TorQ's .sub.subscribe calls"];
    .qunit.assertTrue[.uqf.subscriber.permitted ({@[value;`tptype;`standard]};`);"TorQ's tptype probe, matched by its text"];
    .qunit.assertFalse[.uqf.subscriber.permitted ({system"id"};`);"any other lambda is not"]};

/ cryptorust's kdb subscriber, and pykx or kxkdb text, send the call as a string: judged by its parse, never run.
.qt.qtorq.subscribers.test_a_subscription_sent_as_text_is_judged_by_its_parse:{[t]
    .qunit.assertTrue[all .uqf.subscriber.permitted each (".u.sub[`trade;`]";".u.sub[`trade;`EURUSD`GBPUSD]");"text subscriptions with symbol constants"];
    .qunit.assertFalse[any .uqf.subscriber.permitted each (".u.sub[`trade;x]";".u.sub[`trade;system\"id\"]";"system\"id\"";"`trade";"tablelist[]";"(";"");
        "a variable, an expression, another call, a bare symbol, no arguments, or text that does not parse"];
    .qunit.assertThrows[.uqf.subscriber.call[value;`rts];".u.sub[`trade;system\"id\"]";"subscriber: rts may only subscribe*";"refused before it runs"]};

.qt.qtorq.subscribers.test_process_logins_are_untouched:{[t]
    .qunit.assertEquals[.uqf.subscriber.call[{x};`discovery;"system\"id\""];"system\"id\"";"a process login is passed through"];
    .qunit.assertEquals[.uqf.subscriber.call[{x};`;(`.u.upd;`trade;())];(`.u.upd;`trade;());"so are messages on handles sctp1 opened"]};

.qt.qtorq.subscribers.test_a_subscriber_may_only_use_ipc:{[t]
    .qunit.assertThrows[.uqf.subscriber.ipconly[{x};`rts];("?system\"id\"";()!());
        "subscriber: rts may only use IPC, not HTTP, websockets or the console";"HTTP"];
    .qunit.assertEquals[.uqf.subscriber.ipconly[{`ok};`admin;("?x";()!())];`ok;"admin keeps HTTP"]};
