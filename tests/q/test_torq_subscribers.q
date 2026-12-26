// test_torq_subscribers.q - what an outside real-time subscriber may run on the
// chained tickerplant (.qt.qtorq.subscribers), scripts/torqcode/handlers/subscribers.q.
//
// sctp1 runs no .pm, so a subscriber login from subscriber_users.csv got q's
// default .z.pg: any expression, `system` included. TorQ is not loaded here, so
// the file installs nothing; the checks it installs are tested directly.

\l scripts/torqcode/common/querypolicy_file.q
\l scripts/torqcode/handlers/subscribers.q

/ The full logins, as sctp1 reads them from the starter pack's access list, and the tables open to anyone else.
.uqf.subscriber.full:``admin`discovery
.uqf.subscriber.tables:`crypto_markout`last_value
.stpps.t:`executions`crypto_markout`client_flow

/ What rts gets for message m from a handler that answers with the message it was given.
.qt.qtorq.subscribers.asked:{[m] .uqf.subscriber.call[{x};`rts;m]}

.qt.qtorq.subscribers.test_a_subscriber_cannot_run_arbitrary_q:{[t]
    .qunit.assertThrows[.uqf.subscriber.call[value;`rts];"system\"id -un\"";
        "subscriber: rts may only subscribe - .u.sub, tablelist or subdetails with symbol arguments";"a string query"];
    .qunit.assertThrows[.uqf.subscriber.call[value;`rts];(`system;"id -un");
        "subscriber: rts may only subscribe*";"a call that is not an entry point"];
    .qunit.assertThrows[.uqf.subscriber.call[value;`rts];({system x};"id -un");
        "subscriber: rts may only subscribe*";"a lambda"]};

.qt.qtorq.subscribers.test_a_subscription_argument_must_be_symbols:{[t]
    / a filtered subscription's filters are q text the tickerplant parses
    .qunit.assertThrows[.uqf.subscriber.call[value;`rts];(".u.sub";`crypto_markout;([] tabname:enlist`crypto_markout;filters:enlist"system\"id\"";columns:enlist""));
        "subscriber: rts may only subscribe*";"no table of filters"]};

.qt.qtorq.subscribers.test_a_subscriber_may_subscribe_through_both_paths:{[t]
    .qunit.assertEquals[.qt.qtorq.subscribers.asked (".u.sub";`crypto_markout;`);`.u.sub`crypto_markout`;".u.sub as the guide documents it"];
    .qunit.assertEquals[.qt.qtorq.subscribers.asked (`.u.sub;`crypto_markout;`BTCUSD`ETHUSD);(`.u.sub;`crypto_markout;`BTCUSD`ETHUSD);"with syms"];
    .qunit.assertEquals[.uqf.subscriber.call[{x};`admin;(`subdetails;`executions;`)];`subdetails`executions`;"a full login's call reaches the handler as sent"];
    .qunit.assertEquals[.qt.qtorq.subscribers.asked ({@[value;`tptype;`standard]};`);({@[value;`tptype;`standard]};`);"TorQ's tptype probe, matched by its text"];
    .qunit.assertThrows[.qt.qtorq.subscribers.asked;({system"id"};`);"subscriber: rts may only subscribe*";"any other lambda is not"]};

/ cryptorust's kdb subscriber, and pykx or kxkdb text, send the call as a string: judged by its parse, never run.
.qt.qtorq.subscribers.test_a_subscription_sent_as_text_is_judged_by_its_parse:{[t]
    .qunit.assertEquals[.qt.qtorq.subscribers.asked ".u.sub[`crypto_markout;`BTCUSD`ETHUSD]";(`.u.sub;`crypto_markout;`BTCUSD`ETHUSD);"what runs is the call that was judged, not the text"];
    {[m] .qunit.assertThrows[.qt.qtorq.subscribers.asked;m;"subscriber: rts may only subscribe - *";"refused before it runs: ",m]} each
        (".u.sub[`crypto_markout;x]";".u.sub[`crypto_markout;system\"id\"]";".u.sub[`crypto_markout]";"system\"id\"";"`crypto_markout";"tablelist[]";"(";"")};

/ sctp1 carries every plant table: an outside login got our executions and client flow by asking for them.
.qt.qtorq.subscribers.test_a_table_without_a_policy_is_refused_in_every_spelling:{[t]
    {[m] .qunit.assertThrows[.qt.qtorq.subscribers.asked;m;"subscriber: rts may not subscribe to executions - it needs a description in uqs_catalog.q, a raw, no-role row in querypolicy.csv and a restart of this process. Open now: *";"refused, naming the table and what to do: ",-3!m]} each
        ((".u.sub";`executions;`);(`.u.sub;`executions;`BTCUSD);".u.sub[`executions;`]";".u.sub[`crypto_markout`executions;`]";(".u.sub";`crypto_markout`executions;`);
        `.u.sub`executions`;(`subdetails;`executions;`);(`subdetails;`crypto_markout`executions;`);"subdetails[`crypto_markout`executions;`]");
    .qunit.assertThrows[.qt.qtorq.subscribers.asked;(".u.sub";`nosuch;`);"subscriber: rts may not subscribe to nosuch - *";"a table that does not exist reads the same"]};

.qt.qtorq.subscribers.test_every_table_means_every_open_one:{[t]
    .qunit.assertEquals[.qt.qtorq.subscribers.asked (".u.sub";`;`);enlist `.u.sub`crypto_markout`;"only the open tables this plant publishes"];
    .qunit.assertEquals[.qt.qtorq.subscribers.asked (".u.sub";``executions;`);enlist `.u.sub`crypto_markout`;"a null in a list asks for every table too"];
    .qunit.assertEquals[.uqf.subscriber.call[{[m] `executions`crypto_markout`client_flow};`rts;(`tablelist;`)];enlist `crypto_markout;"tablelist names no other table"];
    got:.uqf.subscriber.call[{[m] `asked`logfilelist`logdir!(m;enlist (5;`$":tplogs/stp1");`tplogs)};`rts;(`subdetails;`;`)];
    .qunit.assertEquals[got`asked;(`subdetails;enlist `crypto_markout;`);"nor does subdetails"];
    .qunit.assertEquals[got`logfilelist`logdir;(();`);"and no log file is named: each holds every table's rows"]};

.qt.qtorq.subscribers.test_no_table_is_open_when_the_declarations_cannot_be_read:{[t]
    was:.uqf.subscriber.tables;
    .uqf.subscriber.tables:`symbol$();
    said:{[m] @[.qt.qtorq.subscribers.asked;m;{x}]} each ((".u.sub";`crypto_markout;`);(".u.sub";`;`);(`subdetails;`;`));
    .uqf.subscriber.tables:was;
    .qunit.assertTrue[all said like\:"subscriber: rts may not subscribe: no table is open*";"refused, never open"];
    catalog:"scripts/processes/uqs_catalog.q"; policy:"scripts/torqconfig/dataaccess/querypolicy.csv";
    .qunit.assertTrue[@[{.uqf.subscriber.declared . x; 0b};("scripts/processes/nosuch.q";policy);1b];"a missing catalog throws"];
    .qunit.assertTrue[@[{.uqf.subscriber.declared . x; 0b};(catalog;"scripts/torqconfig/nosuch.csv");1b];"and a missing policy file"];
    .qunit.assertTrue[@[{.uqf.subscriber.declared . x; 0b};(catalog;"scripts/torqconfig/permissions/subscriber_users.csv");1b];"and a file that is not one"]};

/ Adding a policy row for gateway users also publishes the table, live, to every outside login.
.qt.qtorq.subscribers.test_the_open_tables_are_the_ones_meant_to_be_open:{[t]
    .qunit.assertEquals[asc .uqf.subscriber.declared["scripts/processes/uqs_catalog.q";"scripts/torqconfig/dataaccess/querypolicy.csv"];`crypto_markout`duckdb_deals`last_value`mkt_orderbook;
        "a catalogued table with a raw, no-role row in querypolicy.csv is published live to every outside subscriber on sctp1, unfiltered: if that is meant, add it here and to real-time-subscribers.md; if not, take the row out"]};

.qt.qtorq.subscribers.test_a_table_needs_a_description_and_a_raw_row_for_every_role:{[t]
    f:"/tmp/uqf_subscriber_policy_",string[.z.i],".csv";
    head:first read0 `:scripts/torqconfig/dataaccess/querypolicy.csv;
    (hsym `$f) 0: enlist[head],("crypto_markout,,1D,,raw,,1,1,1D,x";"executions,quant,1D,,raw,,1,1,1D,x";"undescribed_t,,1D,,raw,,1,1,1D,x";"kafka_message,,1D,,raw,,1,1,1D,x";"trades,,1D,,aggregate,,1,1,1D,totals only";"");
    open:.uqf.subscriber.declared["scripts/processes/uqs_catalog.q";f];
    / a file the gateway refuses whole opens nothing here either
    refused:{[f;head;row] (hsym `$f) 0: (head;"crypto_markout,,1D,,raw,,1,1,1D,x";row); @[{.uqf.subscriber.declared["scripts/processes/uqs_catalog.q";x]};f;{x}]}[f;head] each
        ("executions,,1D,,,,1,1,1D,operations blank";"crypto_markout,,1D,,raw,,1,1,1D,twice");
    hdel hsym `$f;
    .qunit.assertEquals[open;enlist `crypto_markout;"not one role's exception, an undescribed table, a hidden one or one with totals only"];
    .qunit.assertTrue[all refused like\:"querypolicy: *";"blank operations, and two rows for one table and role"]};

/ Start one plant of the test below and wait until it serves. sctp2 is an sctp1 with no policy file.
/ @return its pid
.qt.qtorq.subscribers.start:{[dir;port;ty;nm;extras]
    root:first system"pwd";
    env:`KDBSERVCODE`KDBSERVCONFIG!(root,"/scripts/torqcode";$[nm=`sctp2; dir,"/noconfig"; root,"/scripts/torqconfig"]);
    pid:.qt.support.note_pid[dir;.qt.support.spawn_torq`proctype`procname`port`dir`extras`env`load!(ty;nm;port;dir;extras;env;"lib/torq/code/processes/segmentedtickerplant.q")];
    .qt.support.await_serving[port;90;string nm;dir,"/",string[nm],".out"];
    pid}

/ Start the three plants, and what rts (on sctp1 and sctp2) and admin (on sctp1) are answered.
.qt.qtorq.subscribers.answers:{[dir;ports;types;names;extras]
    pids:.qt.qtorq.subscribers.start[dir]'[ports;types;names;extras];
    h:{hopen (`$":localhost:",string[x],":",y;5000)}'[ports 1 1 2;("rts:rts";"admin:admin";"rts:rts")];
    ask:{[h;m] @[h;m;{x}]};
    forms:((".u.sub";`executions;`);".u.sub[`client_flow;`]";(`subdetails;`crypto_markout`executions;`));
    res:`pids`refused`all`tables`details`admin`closed!(pids;ask[h 0] each forms;ask[h 0;(".u.sub";`;`)];ask[h 0;(`tablelist;`)];ask[h 0;(`subdetails;enlist `crypto_markout;`)];
        ask[h 1;(".u.sub";`;`)];ask[h 2] each ((".u.sub";`crypto_markout;`);(".u.sub";`;`)));
    hclose each h;
    res}

/ The handler installed: a real stp1 and sctp1, and rts on it over IPC.
.qt.qtorq.subscribers.test_the_chained_tickerplant_serves_rts_the_open_tables_alone:{[t]
    dir:first system"mktemp -d /tmp/subscribers.XXXXXX";
    pids:.qt.support.watchdog[dir;300];
    ports:(p:.qt.support.free_port[])+0 1 2;
    (hsym `$dir,"/schema.q") 0: ("\\l src/etl/plant_registry.q";"\\l src/etl/plant_tables.q";"{x set .qetl.plant x} each `executions`client_flow`crypto_markout;");
    names:`stp1`sctp1`sctp2; types:`segmentedtickerplant`segmentedchainedtickerplant`segmentedchainedtickerplant;
    (hsym `$dir,"/process.csv") 0: enlist["host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd"],{"localhost,",string[x],",",string[y],",",string[z],",,1,0,,,,1,,q"}'[ports;types;names];
    chained:"-parentproctype segmentedtickerplant -.sctp.tpconnsleep 1 -.servers.CONNECTIONSFROMDISCOVERY 0b -.servers.DISCOVERYREGISTER 0b";
    r:.[.qt.qtorq.subscribers.answers;(dir;ports;types;names;("-schemafile ",dir,"/schema.q";chained;chained));{(`threw;x)}];
    .qt.support.stop_pid each pids,$[99h=type r; r`pids; .qt.support.watched `$dir];
    system"rm -rf ",dir;
    if[`threw~first r; 'last r];
    .qunit.assertTrue[all r[`refused] like\:"subscriber: rts may not subscribe to *";"executions and client_flow are refused"];
    .qunit.assertEquals[(first each r`all;r`tables);2#enlist enlist `crypto_markout;"every table is the one open table"];
    .qunit.assertEquals[(first each r[`details]`schemalist;r[`details]`logfilelist`logdir);(enlist `crypto_markout;(();`));"TorQ's subscription details, with no log"];
    .qunit.assertEquals[asc first each r`admin;asc `executions`client_flow`crypto_markout;"a process login still takes all"];
    .qunit.assertTrue[all r[`closed] like\:"subscriber: rts may not subscribe: no table is open*";"and with no policy file nothing is open"]};

.qt.qtorq.subscribers.test_process_logins_are_untouched:{[t]
    .qunit.assertEquals[.uqf.subscriber.call[{x};`discovery;"system\"id\""];"system\"id\"";"a process login is passed through"];
    .qunit.assertEquals[.uqf.subscriber.call[{x};`;(`.u.upd;`trade;())];(`.u.upd;`trade;());"so are messages on handles sctp1 opened"]};

.qt.qtorq.subscribers.test_a_subscriber_may_only_use_ipc:{[t]
    .qunit.assertThrows[.uqf.subscriber.ipconly[{x};`rts];("?system\"id\"";()!());
        "subscriber: rts may only use IPC, not HTTP, websockets or the console";"HTTP"];
    .qunit.assertEquals[.uqf.subscriber.ipconly[{`ok};`admin;("?x";()!())];`ok;"admin keeps HTTP"]};
