/ test_pagerduty.q - the pagerduty bundle's job (.qt.qpipe.job.pagerduty).
/ .
/ The job's one edge to the world is `post`, replaced here by a fake poster that
/ records every request and answers from a script of raw HTTP responses. The
/ ledger's `publish` is a recorder. Rules, dedup, collapse, retry and the
/ clearing sweep run as shipped. No network.

.qt.qpipe.job.pagerduty.t0:2026.10.09D09:00:00

/ Every (target; body) the fake poster was asked to POST, in order.
.qt.qpipe.job.pagerduty.calls:()

/ The answers it gives, one per POST; the last repeats. A string is a raw response, a symbol a connection failure.
.qt.qpipe.job.pagerduty.script:()

/ The ledger rows published, as one table.
.qt.qpipe.job.pagerduty.ledger:()

/ The ledger as one table.
.qt.qpipe.job.pagerduty.rows:{[] raze .qt.qpipe.job.pagerduty.ledger}

.qt.qpipe.job.pagerduty.raw:{[code;extra;body] "HTTP/1.1 ",string[code]," Reason\r\n",extra,"\r\n",body}

.qt.qpipe.job.pagerduty.fake_post:{[target;body]
    `.qt.qpipe.job.pagerduty.calls set .qt.qpipe.job.pagerduty.calls,enlist (target;body);
    n:count .qt.qpipe.job.pagerduty.calls;
    s:.qt.qpipe.job.pagerduty.script;
    a:s (n-1)&(count s)-1;
    if[-11h=type a; '"connection refused"];
    a}

.qt.qpipe.job.pagerduty.fake_publish:{[t;x]
    `.qt.qpipe.job.pagerduty.ledger set .qt.qpipe.job.pagerduty.ledger,enlist x;}

.qt.qpipe.job.pagerduty.key:"R0UTINGKEY0123456789"

/ Fresh state, the fakes wired in, a key configured, answering 202 to everything.
.qt.qpipe.job.pagerduty.ready:{[]
    `.qt.qpipe.job.pagerduty.calls set ();
    `.qt.qpipe.job.pagerduty.ledger set ();
    `.qt.qpipe.job.pagerduty.script set enlist .qt.qpipe.job.pagerduty.raw[202;"";"{\"status\":\"success\"}"];
    .qetl.job.stream.reset `pagerduty;
    `.qpipe.job.pagerduty.post set .qt.qpipe.job.pagerduty.fake_post;
    `.qpipe.job.pagerduty.publish set .qt.qpipe.job.pagerduty.fake_publish;
    setenv[`UQF_SOURCE_CRED_PAGERDUTY;.qt.qpipe.job.pagerduty.key];
    setenv[`UQF_PAGERDUTY_DRY_RUN;""];}

.qt.qpipe.job.pagerduty.beforeNamespace_load:{[] `.qt.qpipe.job.pagerduty.saved set (.qpipe.job.pagerduty.post;.qpipe.job.pagerduty.publish);}
.qt.qpipe.job.pagerduty.afterNamespace_restore:{[]
    `.qpipe.job.pagerduty.post set first .qt.qpipe.job.pagerduty.saved;
    `.qpipe.job.pagerduty.publish set last .qt.qpipe.job.pagerduty.saved;
    setenv[`UQF_SOURCE_CRED_PAGERDUTY;""];
    setenv[`UQF_PAGERDUTY_DRY_RUN;""];}

/ fx_limit_breach rows as the plant delivers them.
.qt.qpipe.job.pagerduty.breach:{[syms;sev;tm]
    n:count syms;
    ([] time:n#tm; sym:syms; book:n#`london; product:n#`spot; metric:n#`base_qty; observed:n#2e6; cap:n#1e6; severity:n#sev; utilisation:n#2f)}

/ connections rows.
.qt.qpipe.job.pagerduty.link:{[st;tm]
    ([] time:enlist tm; venue:enlist `LMAX; host:enlist `lmax.invalid; port:enlist 443j; status:enlist st; last_heartbeat:enlist tm)}

/ Does the text hold the routing key?
.qt.qpipe.job.pagerduty.holds:{[txt] 0<count txt ss .qt.qpipe.job.pagerduty.key}

/ The JSON a POST carried, as a dictionary.
.qt.qpipe.job.pagerduty.sent:{[i] .j.k last .qt.qpipe.job.pagerduty.calls i}

.qt.qpipe.job.pagerduty.test_a_breach_becomes_an_events_api_trigger:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    .qpipe.job.pagerduty.on_batch[`fx_limit_breach;.qt.qpipe.job.pagerduty.breach[enlist `EURUSD;`hard;.qt.qpipe.job.pagerduty.t0]];
    .qunit.assertEquals[count .qt.qpipe.job.pagerduty.calls;1;"one POST"];
    .qunit.assertEquals[first first .qt.qpipe.job.pagerduty.calls;.qpipe.job.pagerduty.endpoint;"to the Events API v2 endpoint"];
    .qunit.assertEquals[.qpipe.job.pagerduty.endpoint;"https://events.pagerduty.com/v2/enqueue";"which is PagerDuty's"];
    e:.qt.qpipe.job.pagerduty.sent 0;
    .qunit.assertEquals[e`routing_key;.qt.qpipe.job.pagerduty.key;"the routing key travels in the body"];
    .qunit.assertEquals[e`event_action;"trigger";"a trigger"];
    .qunit.assertEquals[e`dedup_key;"pagerduty:fx_limit_breach:EURUSD/london/spot/base_qty/hard";"the key is the rule and the identity"];
    p:e`payload;
    .qunit.assertEquals[p`severity;"critical";"hard maps to critical"];
    .qunit.assertEquals[p`timestamp;"2026-10-09T09:00:00.000Z";"ISO-8601 from the plant's time"];
    .qunit.assertEquals[p`summary;"FX limit breach (hard): EURUSD london spot base_qty 2000000 against cap 1000000";"the summary"];
    .qunit.assertEquals[(p`source;p`component;p`group;p`class);("uqf fx_positions";"EURUSD";"london";"base_qty");"source, component, group, class"];
    .qunit.assertEquals[(p`custom_details)`observed;2e6;"custom details carry the row's columns"];
    .qunit.assertEquals[(p`custom_details)`cap;1e6;"including the cap"]};

.qt.qpipe.job.pagerduty.test_severity_follows_the_breachs_own:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    sev:{[s] .qpipe.job.pagerduty.rules[`fx_limit_breach;`severity] `severity`sym!(s;`X)};
    .qunit.assertEquals[(sev `hard;sev `soft;sev `other);`critical`warning`error;"hard, soft, anything else"]};

.qt.qpipe.job.pagerduty.test_the_dedup_key_is_stable_and_names_the_incident:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    a:.qpipe.job.pagerduty.dedup_key[`fx_limit_breach;first .qt.qpipe.job.pagerduty.breach[enlist `EURUSD;`hard;.qt.qpipe.job.pagerduty.t0]];
    b:.qpipe.job.pagerduty.dedup_key[`fx_limit_breach;first .qt.qpipe.job.pagerduty.breach[enlist `EURUSD;`soft;.qt.qpipe.job.pagerduty.t0+0D01]];
    c:.qpipe.job.pagerduty.dedup_key[`fx_limit_breach;first .qt.qpipe.job.pagerduty.breach[enlist `GBPUSD;`hard;.qt.qpipe.job.pagerduty.t0]];
    .qunit.assertTrue[not a=b;"a soft and a hard breach on one scope are two incidents, or their reminders flip one incident's severity (#3543)"];
    .qunit.assertEquals[a;.qpipe.job.pagerduty.dedup_key[`fx_limit_breach;first .qt.qpipe.job.pagerduty.breach[enlist `EURUSD;`hard;.qt.qpipe.job.pagerduty.t0+0D01]];"time is not part of the identity"];
    .qunit.assertTrue[not a=c;"another pair is another incident"];
    .qunit.assertEquals[.qpipe.job.pagerduty.dedup_key[`connections;first .qt.qpipe.job.pagerduty.link[`down;.qt.qpipe.job.pagerduty.t0]];`$"pagerduty:connections:LMAX";"a link is its venue"]};

.qt.qpipe.job.pagerduty.test_a_link_going_down_triggers_and_coming_back_resolves_the_same_incident:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    t0:.qt.qpipe.job.pagerduty.t0;
    .qpipe.job.pagerduty.on_batch[`connections;.qt.qpipe.job.pagerduty.link[`down;t0]];
    .qpipe.job.pagerduty.on_batch[`connections;.qt.qpipe.job.pagerduty.link[`up;t0+0D00:01]];
    .qunit.assertEquals[count .qt.qpipe.job.pagerduty.calls;2;"a trigger and a resolve"];
    d:.qt.qpipe.job.pagerduty.sent 0;
    u:.qt.qpipe.job.pagerduty.sent 1;
    .qunit.assertEquals[(d`event_action;u`event_action);("trigger";"resolve");"in that order"];
    .qunit.assertEquals[d`dedup_key;u`dedup_key;"on one dedup_key, so the resolve closes the trigger's incident"];
    .qunit.assertEquals[(d`payload)`severity;"error";"a down link is an error"];
    .qunit.assertEquals[(d`payload)`summary;"Venue connection LMAX is down (lmax.invalid:443)";"summary"];
    .qunit.assertEquals[key u;`routing_key`event_action`dedup_key;"a resolve carries only what PagerDuty reads of one"];
    .qunit.assertEquals[count .qpipe.job.pagerduty.incidents;0;"and nothing stays open"]};

.qt.qpipe.job.pagerduty.test_other_statuses_are_ignored:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    .qpipe.job.pagerduty.on_batch[`connections;.qt.qpipe.job.pagerduty.link[`connecting;.qt.qpipe.job.pagerduty.t0]];
    .qunit.assertEquals[count .qt.qpipe.job.pagerduty.calls;0;"a status that is neither down nor up sends nothing"]};

.qt.qpipe.job.pagerduty.test_a_breach_that_stops_being_reported_is_resolved_by_silence:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    t0:.z.p;
    .qpipe.job.pagerduty.ingest[`fx_limit_breach;.qt.qpipe.job.pagerduty.breach[enlist `EURUSD;`hard;t0];t0];
    .qpipe.job.pagerduty.flush t0;
    / the publisher's reminder one period later keeps it open
    r:t0+0D00:05;
    .qpipe.job.pagerduty.ingest[`fx_limit_breach;.qt.qpipe.job.pagerduty.breach[enlist `EURUSD;`hard;r];r];
    .qunit.assertEquals[.qpipe.job.pagerduty.sweep t0+0D00:10;0;"ten minutes in, five after the reminder: still open"];
    .qunit.assertEquals[.qpipe.job.pagerduty.sweep r+0D00:10;0;"just under clear_after after the last report"];
    .qunit.assertEquals[.qpipe.job.pagerduty.sweep r+0D00:11;1;"clear_after of silence resolves it"];
    .qpipe.job.pagerduty.flush r+0D00:11;
    last_call:.qt.qpipe.job.pagerduty.sent -1+count .qt.qpipe.job.pagerduty.calls;
    .qunit.assertEquals[(last_call`event_action;last_call`dedup_key);("resolve";"pagerduty:fx_limit_breach:EURUSD/london/spot/base_qty/hard");"a resolve for the breach's own key"];
    .qunit.assertEquals[.qpipe.job.pagerduty.sweep r+0D01;0;"and it is resolved once"]};

.qt.qpipe.job.pagerduty.test_the_clear_window_covers_the_publishers_reminder_period:{[t]
    c:.qpipe.job.pagerduty.rules[`fx_limit_breach;`clear_after];
    .qunit.assertTrue[c>.qpipe.job.fx_positions.alert_period;"longer than fx_positions' reminder, or a live breach would be resolved between reminders"];
    .qunit.assertTrue[null .qpipe.job.pagerduty.rules[`connections;`clear_after];"connections never clears by silence"]};

.qt.qpipe.job.pagerduty.test_a_429_or_5xx_is_retried_with_backoff_then_delivered:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    t0:.qt.qpipe.job.pagerduty.t0;
    `.qt.qpipe.job.pagerduty.script set (.qt.qpipe.job.pagerduty.raw[429;"";"slow"];.qt.qpipe.job.pagerduty.raw[503;"";"down"];.qt.qpipe.job.pagerduty.raw[202;"";"{}"]);
    .qpipe.job.pagerduty.ingest[`connections;.qt.qpipe.job.pagerduty.link[`down;t0];t0];
    .qunit.assertEquals[.qpipe.job.pagerduty.flush[t0]`retry;1;"a 429 is kept"];
    .qunit.assertEquals[.qpipe.job.pagerduty.flush[t0+0D00:00:05]`held;1;"and not tried again before its backoff"];
    .qunit.assertEquals[count .qt.qpipe.job.pagerduty.calls;1;"no POST in between"];
    .qunit.assertEquals[.qpipe.job.pagerduty.flush[t0+0D00:00:10]`retry;1;"a 503 after the base backoff, and kept"];
    .qunit.assertEquals[.qpipe.job.pagerduty.flush[t0+0D00:00:29]`held;1;"the backoff doubled to twenty seconds"];
    .qunit.assertEquals[.qpipe.job.pagerduty.flush[t0+0D00:00:30]`sent;1;"then the 202 delivers it"];
    .qunit.assertEquals[count .qpipe.job.pagerduty.pending;0;"the queue is empty"];
    led:.qt.qpipe.job.pagerduty.rows[];
    .qunit.assertEquals[count led;1;"one ledger row, for the final outcome"];
    .qunit.assertEquals[((first led)`status;(first led)`attempts;(first led)`http_status);(`sent;3j;202j);"sent on its third attempt with PagerDuty's status"]};

.qt.qpipe.job.pagerduty.test_retry_after_is_honored_when_longer_than_the_backoff:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    t0:.qt.qpipe.job.pagerduty.t0;
    `.qt.qpipe.job.pagerduty.script set (.qt.qpipe.job.pagerduty.raw[429;"Retry-After: 120\r\n";""];.qt.qpipe.job.pagerduty.raw[202;"";"{}"]);
    .qpipe.job.pagerduty.ingest[`connections;.qt.qpipe.job.pagerduty.link[`down;t0];t0];
    .qpipe.job.pagerduty.flush t0;
    .qunit.assertEquals[.qpipe.job.pagerduty.flush[t0+0D00:01:59]`held;1;"held for the two minutes PagerDuty asked"];
    .qunit.assertEquals[.qpipe.job.pagerduty.flush[t0+0D00:02]`sent;1;"then sent"]};

.qt.qpipe.job.pagerduty.test_a_connection_failure_is_retried_then_recorded_failed:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    t0:.qt.qpipe.job.pagerduty.t0;
    `.qt.qpipe.job.pagerduty.script set enlist `refused;
    .qpipe.job.pagerduty.ingest[`connections;.qt.qpipe.job.pagerduty.link[`down;t0];t0];
    {[t0;i] .qpipe.job.pagerduty.flush t0+(0D01*i)}[t0] each 1+til .qpipe.job.pagerduty.max_attempts;
    .qunit.assertEquals[count .qt.qpipe.job.pagerduty.calls;.qpipe.job.pagerduty.max_attempts;"exactly max_attempts POSTs, no more"];
    .qunit.assertEquals[count .qpipe.job.pagerduty.pending;0;"given up on"];
    row:first .qt.qpipe.job.pagerduty.rows[];
    .qunit.assertEquals[(row`status;row`attempts);(`failed;`long$.qpipe.job.pagerduty.max_attempts);"recorded as failed with its attempts"];
    .qunit.assertEquals[row`response;"connection refused";"and the last error"]};

.qt.qpipe.job.pagerduty.test_a_400_is_dropped_at_once_and_recorded:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    t0:.qt.qpipe.job.pagerduty.t0;
    `.qt.qpipe.job.pagerduty.script set enlist .qt.qpipe.job.pagerduty.raw[400;"";"{\"status\":\"invalid event\"}"];
    .qpipe.job.pagerduty.ingest[`connections;.qt.qpipe.job.pagerduty.link[`down;t0];t0];
    .qunit.assertEquals[.qpipe.job.pagerduty.flush[t0]`dropped;1;"dropped"];
    .qunit.assertEquals[count .qt.qpipe.job.pagerduty.calls;1;"after one POST"];
    .qunit.assertEquals[count .qpipe.job.pagerduty.pending;0;"never queued again"];
    row:first .qt.qpipe.job.pagerduty.rows[];
    .qunit.assertEquals[(row`status;row`http_status;row`attempts);(`dropped;400j;1j);"recorded as dropped with the 400"];
    .qunit.assertEquals[row`response;"{\"status\":\"invalid event\"}";"and PagerDuty's explanation"]};

.qt.qpipe.job.pagerduty.test_a_resolve_waits_behind_a_trigger_still_being_retried:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    t0:.qt.qpipe.job.pagerduty.t0;
    `.qt.qpipe.job.pagerduty.script set (.qt.qpipe.job.pagerduty.raw[500;"";""];.qt.qpipe.job.pagerduty.raw[202;"";"{}"]);
    .qpipe.job.pagerduty.ingest[`connections;.qt.qpipe.job.pagerduty.link[`down;t0];t0];
    .qpipe.job.pagerduty.ingest[`connections;.qt.qpipe.job.pagerduty.link[`up;t0];t0];
    r:.qpipe.job.pagerduty.flush t0;
    .qunit.assertEquals[(r`retry;r`held;count .qt.qpipe.job.pagerduty.calls);(1;1;1);"the failed trigger holds back the resolve of its incident"];
    r2:.qpipe.job.pagerduty.flush t0+0D00:00:10;
    .qunit.assertEquals[r2`sent;2;"then both go, trigger first"];
    .qunit.assertEquals[((.qt.qpipe.job.pagerduty.sent 1)`event_action;(.qt.qpipe.job.pagerduty.sent 2)`event_action);("trigger";"resolve");"in order"]};

.qt.qpipe.job.pagerduty.test_a_storm_of_one_trigger_collapses_into_one_event:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    t0:.qt.qpipe.job.pagerduty.t0;
    n:.qpipe.job.pagerduty.ingest[`connections;.qt.qpipe.job.pagerduty.link[`down;t0];t0];
    m:sum {[t0;i] .qpipe.job.pagerduty.ingest[`connections;.qt.qpipe.job.pagerduty.link[`down;t0];t0+(0D00:00:01*i)]}[t0] each 1+til 50;
    .qunit.assertEquals[(n;m);(1;0);"fifty more down rows inside the interval queue nothing"];
    .qpipe.job.pagerduty.flush t0;
    .qunit.assertEquals[count .qt.qpipe.job.pagerduty.calls;1;"one POST for the storm"];
    later:t0+.qpipe.job.pagerduty.collapse_interval;
    .qunit.assertEquals[.qpipe.job.pagerduty.ingest[`connections;.qt.qpipe.job.pagerduty.link[`down;later];later];1;"a repeat after the interval goes through"]};

.qt.qpipe.job.pagerduty.test_trigger_resolve_trigger_inside_the_interval_reopens_the_incident:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    t0:.qt.qpipe.job.pagerduty.t0;
    s:{[t0;st;s] .qpipe.job.pagerduty.ingest[`connections;.qt.qpipe.job.pagerduty.link[st;t0+(0D00:00:01*s)];t0+(0D00:00:01*s)]}[t0];
    a:s[`down;0];
    b:s[`up;1];
    c:s[`down;2];
    .qunit.assertEquals[(a;b;c);(1;1;1);"all three queued: the resolve forgot the earlier trigger"]};

.qt.qpipe.job.pagerduty.test_an_escalation_is_not_collapsed:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    t0:.qt.qpipe.job.pagerduty.t0;
    a:.qpipe.job.pagerduty.ingest[`fx_limit_breach;.qt.qpipe.job.pagerduty.breach[enlist `EURUSD;`soft;t0];t0];
    b:.qpipe.job.pagerduty.ingest[`fx_limit_breach;.qt.qpipe.job.pagerduty.breach[enlist `EURUSD;`soft;t0+0D00:01];t0+0D00:01];
    c:.qpipe.job.pagerduty.ingest[`fx_limit_breach;.qt.qpipe.job.pagerduty.breach[enlist `EURUSD;`hard;t0+0D00:02];t0+0D00:02];
    .qunit.assertEquals[(a;b;c);(1;0;1);"the soft repeat collapses, the move to hard (critical) is sent"]};

.qt.qpipe.job.pagerduty.test_a_collapsed_reminder_still_keeps_the_incident_alive:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    t0:.qt.qpipe.job.pagerduty.t0;
    .qpipe.job.pagerduty.ingest[`fx_limit_breach;.qt.qpipe.job.pagerduty.breach[enlist `EURUSD;`hard;t0];t0];
    r:t0+0D00:05;
    .qpipe.job.pagerduty.ingest[`fx_limit_breach;.qt.qpipe.job.pagerduty.breach[enlist `EURUSD;`hard;r];r];
    .qunit.assertEquals[first exec last_seen from .qpipe.job.pagerduty.incidents;r;"the collapsed reminder moved last_seen"];
    .qunit.assertEquals[count .qpipe.job.pagerduty.pending;1;"though only one event is queued"]};

.qt.qpipe.job.pagerduty.test_without_a_routing_key_the_job_refuses_naming_the_variable:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    setenv[`UQF_SOURCE_CRED_PAGERDUTY;""];
    .qunit.assertThrows[.qpipe.job.pagerduty.ready;::;"pagerduty: UQF_SOURCE_CRED_PAGERDUTY is not set*";"the start check names the variable"];
    .qunit.assertThrows[{.qpipe.job.pagerduty.on_batch[`connections;x]};.qt.qpipe.job.pagerduty.link[`down;.qt.qpipe.job.pagerduty.t0];"pagerduty: UQF_SOURCE_CRED_PAGERDUTY is not set*";"and so does a batch"];
    .qunit.assertEquals[count .qpipe.job.pagerduty.incidents;0;"marking nothing triggered"];
    .qunit.assertEquals[count .qt.qpipe.job.pagerduty.calls;0;"and posting nothing"]};

.qt.qpipe.job.pagerduty.test_the_job_declares_its_start_check:{[t]
    d:.qetl.job.stream.def `pagerduty;
    .qunit.assertEquals[d`on_start;.qpipe.job.pagerduty.ready;"started through the check that refuses without a key"];
    .qunit.assertEquals[asc d`subscribe_to;asc `fx_limit_breach`connections;"it subscribes to the tables its rules name"];
    .qunit.assertEquals[d`procname;`pagerduty1;"as pagerduty1"]};

.qt.qpipe.job.pagerduty.test_a_dry_run_records_the_event_and_posts_nothing:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    setenv[`UQF_SOURCE_CRED_PAGERDUTY;""];
    setenv[`UQF_PAGERDUTY_DRY_RUN;enlist "1"];
    .qpipe.job.pagerduty.ready[];
    .qpipe.job.pagerduty.on_batch[`fx_limit_breach;.qt.qpipe.job.pagerduty.breach[enlist `EURUSD;`hard;.qt.qpipe.job.pagerduty.t0]];
    .qunit.assertEquals[count .qt.qpipe.job.pagerduty.calls;0;"no POST, and no key needed"];
    row:first .qt.qpipe.job.pagerduty.rows[];
    .qunit.assertEquals[row`status;`dry_run;"recorded as a dry run"];
    e:.j.k row`event;
    .qunit.assertEquals[(e`event_action;e`dedup_key);("trigger";"pagerduty:fx_limit_breach:EURUSD/london/spot/base_qty/hard");"with the event it would send"];
    .qunit.assertEquals[(e`payload)`severity;"critical";"payload included"];
    .qunit.assertTrue[not `routing_key in key e;"and never a routing key"]};

.qt.qpipe.job.pagerduty.test_the_routing_key_is_never_recorded_or_queued:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    `.qt.qpipe.job.pagerduty.script set enlist .qt.qpipe.job.pagerduty.raw[500;"";""];
    .qpipe.job.pagerduty.on_batch[`connections;.qt.qpipe.job.pagerduty.link[`down;.z.p]];
    .qunit.assertEquals[0<sum .qt.qpipe.job.pagerduty.holds each .qpipe.job.pagerduty.pending`body;0b;"not in the queue"];
    `.qt.qpipe.job.pagerduty.script set enlist .qt.qpipe.job.pagerduty.raw[400;"";""];
    .qpipe.job.pagerduty.flush .z.p+0D01;
    .qunit.assertEquals[0<sum .qt.qpipe.job.pagerduty.holds each (.qt.qpipe.job.pagerduty.rows[])`event;0b;"nor in the ledger"]};

.qt.qpipe.job.pagerduty.test_a_rule_missing_a_key_is_refused_naming_it:{[t]
    .qunit.assertThrows[{.qpipe.job.pagerduty.define_rule[`x;x]};`identity`decide!(`a;{[r] `trigger});"pagerduty rule x: missing severity*";"an incomplete rule"]};

.qt.qpipe.job.pagerduty.test_a_severity_outside_the_api_is_refused:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    saved:.qpipe.job.pagerduty.rules[`connections;`severity];
    .[`.qpipe.job.pagerduty.rules;(`connections;`severity);:;{[row] `fatal}];
    r:.[.qpipe.job.pagerduty.event;(`connections;first .qt.qpipe.job.pagerduty.link[`down;.qt.qpipe.job.pagerduty.t0];`trigger;.z.p);{[e] e}];
    .[`.qpipe.job.pagerduty.rules;(`connections;`severity);:;saved];
    .qunit.assertEquals[r;"pagerduty rule connections: severity fatal is not one of critical, error, warning, info";"the Events API would answer 400, so the rule is refused"]};

/ --- the tree's suites, which hold every job to a contract ----------------

/ What test_job_output_contracts.q drives the job with: a hard breach in dry run, then the timer that sends it, so the
/ pagerduty_event row it publishes is held to its plant table's shape. Dry run posts nothing.
.qt.qpipe.job.pagerduty.contract_driver:{[]
    .qetl.job.stream.reset `pagerduty;
    setenv[`UQF_PAGERDUTY_DRY_RUN;enlist "1"];
    .qpipe.job.pagerduty.on_batch[`fx_limit_breach;.qt.qpipe.job.pagerduty.breach[enlist `EURUSD;`hard;.z.p]];
    .qpipe.job.pagerduty.on_timer[];
    setenv[`UQF_PAGERDUTY_DRY_RUN;""];}

.qt.qpipe.job.pagerduty.test_a_slash_in_an_identity_value_cannot_collide_with_the_separator:{[t]
    f:{[sym;book] .qpipe.job.pagerduty.dedup_key[`fx_limit_breach;(first .qt.qpipe.job.pagerduty.breach[enlist `X;`hard;.qt.qpipe.job.pagerduty.t0]),`sym`book!(sym;book)]};
    .qunit.assertTrue[not (f[`$"EUR/USD";`london])=f[`EUR;`$"USD/london"];"EUR/USD+london is not EUR+USD/london (#3543)"]};

.qt.qpipe.job.pagerduty.test_a_large_number_keeps_its_digits:{[t]
    .qunit.assertEquals[.qpipe.job.pagerduty.num 123456789.12;"123456789.12";"not 1.234568e+08 (#3543)"];
    .qunit.assertEquals[.qpipe.job.pagerduty.num 2000000f;"2000000";"a whole float"]};

.qt.qpipe.job.pagerduty.test_a_long_summary_is_never_cut_inside_a_character:{[t]
    s:1023#"a",(`char$195 169);  / 1023 bytes, then a 2-byte character that would straddle the 1024 limit
    c:.qpipe.job.pagerduty.clip s;
    .qunit.assertEquals[count c;1023;"the straddling character is dropped whole (#3543)"];
    .qunit.assertEquals[count .qpipe.job.pagerduty.clip 2000#"a";1024;"plain text is cut at 1024"]};

.qt.qpipe.job.pagerduty.test_a_dropped_alert_does_not_suppress_the_next_try:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    t0:.qt.qpipe.job.pagerduty.t0;
    .qt.qpipe.job.pagerduty.script:enlist "HTTP/1.1 400 Bad Request\r\n\r\n{}";
    .qpipe.job.pagerduty.on_batch[`connections;.qt.qpipe.job.pagerduty.link[`down;t0]];
    .qunit.assertEquals[count .qpipe.job.pagerduty.pending;0;"the 400 was dropped"];
    .qunit.assertEquals[.qpipe.job.pagerduty.ingest[`connections;.qt.qpipe.job.pagerduty.link[`down;t0+0D00:01];t0+0D00:01];1;"and the same trigger a minute later is queued, not collapsed (#3543)"]};

/ hunt 1224 #3: behind https_proxy the raw answer opens with the proxy's CONNECT answer, whose headers are not PagerDuty's.
.qt.qpipe.job.pagerduty.test_retry_after_is_read_from_the_endpoint_not_the_proxys_connect_answer:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    t0:.qt.qpipe.job.pagerduty.t0;
    tunnel:"HTTP/1.1 200 Connection established\r\n\r\n";
    `.qt.qpipe.job.pagerduty.script set (tunnel,.qt.qpipe.job.pagerduty.raw[429;"Retry-After: 120\r\n";"{\"status\":\"throttle exceeded\"}"];.qt.qpipe.job.pagerduty.raw[202;"";"{}"]);
    .qpipe.job.pagerduty.ingest[`connections;.qt.qpipe.job.pagerduty.link[`down;t0];t0];
    .qpipe.job.pagerduty.flush t0;
    .qunit.assertEquals[.qpipe.job.pagerduty.flush[t0+0D00:01:59]`held;1;"held for the two minutes PagerDuty asked"];
    .qunit.assertEquals[.qpipe.job.pagerduty.flush[t0+0D00:02]`sent;1;"then sent"];
    .qunit.assertEquals[(first .qt.qpipe.job.pagerduty.rows[])`response;"{}";"the ledger holds PagerDuty's answer"]}

/ hunt 1224 #8, #9: custom_details at full precision, an infinity as text (the bare token inf is not JSON).
.qt.qpipe.job.pagerduty.test_custom_details_keep_their_digits_and_an_infinity_is_valid_json:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    b:.qt.qpipe.job.pagerduty.breach[enlist `EURUSD;`hard;.qt.qpipe.job.pagerduty.t0];
    b:update observed:123456789.25, cap:0w from b;
    .qpipe.job.pagerduty.on_batch[`fx_limit_breach;b];
    d:((.qt.qpipe.job.pagerduty.sent 0)`payload)`custom_details;
    .qunit.assertEquals[(d`observed;d`cap);(123456789.25;"inf");"the float keeps its digits and the infinity is text"]}

/ A number as text: the type suffix goes, an infinity's f does not ("inf" was cut to "in" on PeachQ).
.qt.qpipe.job.pagerduty.test_num_keeps_an_infinity_whole:{[t]
    .qunit.assertTrue[(.qpipe.job.pagerduty.num -0w) in ("-0w";"-inf");"a negative infinity is not cut to -in"];
    .qunit.assertTrue[(.qpipe.job.pagerduty.num 0w) in ("0w";"inf");"nor a positive one"];
    .qunit.assertEquals[.qpipe.job.pagerduty.num each (1.5;2000000f);("1.5";"2000000");"a number still loses its suffix"]}

/ hunt 1224 #10: payload.source is required by the Events API; a row with no host is sent from this host.
.qt.qpipe.job.pagerduty.test_a_row_with_no_host_still_has_a_source:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    t0:.qt.qpipe.job.pagerduty.t0;
    .qpipe.job.pagerduty.ingest[`connections;update host:` from .qt.qpipe.job.pagerduty.link[`down;t0];t0];
    .qpipe.job.pagerduty.flush t0;
    .qunit.assertEquals[(((.qt.qpipe.job.pagerduty.sent 0)`payload)`source);string .z.h;"the source is this host's"]}

/ Events PagerDuty never took left the job healthy in `uqs status`.
.qt.qpipe.job.pagerduty.test_undelivered_events_read_failing_until_one_is_delivered:{[t]
    .qt.qpipe.job.pagerduty.ready[];
    `.qt.qpipe.job.pagerduty.script set (.qt.qpipe.job.pagerduty.raw[400;"";"bad"];.qt.qpipe.job.pagerduty.raw[400;"";"bad"];.qt.qpipe.job.pagerduty.raw[202;"";"ok"]);
    batch:{[syms] .qpipe.job.pagerduty.on_batch[`fx_limit_breach;.qt.qpipe.job.pagerduty.breach[syms;`hard;.qt.qpipe.job.pagerduty.t0]]};
    batch `EURUSD`GBPUSD;
    during:$[`pagerduty in key .qetl.stream_health.standing; 2#first .qetl.stream_health.standing `pagerduty; ()];
    batch enlist `USDJPY;
    .qunit.assertEquals[during;(2;"2 event(s) not delivered, the last dropped: answered 400");"how many, and why"];
    .qunit.assertEquals[`pagerduty in key .qetl.stream_health.standing;0b;"over with the next delivery"]};
