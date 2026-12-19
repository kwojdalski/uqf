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

.qt.qtorq.subscribers.test_process_logins_are_untouched:{[t]
    .qunit.assertEquals[.uqf.subscriber.call[{x};`discovery;"system\"id\""];"system\"id\"";"a process login is passed through"];
    .qunit.assertEquals[.uqf.subscriber.call[{x};`;(`.u.upd;`trade;())];(`.u.upd;`trade;());"so are messages on handles sctp1 opened"]};

.qt.qtorq.subscribers.test_a_subscriber_may_not_use_http:{[t]
    .qunit.assertThrows[.uqf.subscriber.nohttp[{x};`rts];("?system\"id\"";()!());
        "subscriber: rts may not use HTTP or websockets";"HTTP"];
    .qunit.assertEquals[.uqf.subscriber.nohttp[{`ok};`admin;("?x";()!())];`ok;"admin keeps HTTP"]};
