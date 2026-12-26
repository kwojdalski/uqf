/ pagerduty.q - plant rows to PagerDuty Events API v2 events (.qpipe.job.pagerduty, #3103).
/ .
/ A declared RULE per source table says how a row becomes an event: whether it
/ opens an incident (trigger) or closes one (resolve), at what severity, with
/ what summary/source/component/group/class/custom_details, and which columns
/ identify the incident. Two ship: fx_limit_breach and connections. Another
/ table is one more .qpipe.job.pagerduty.define_rule call BEFORE the job
/ declaration at the bottom (subscribe_to is read from the rules).
/ .
/ THE DEDUP KEY is "pagerduty:<table>:<identity values joined with />", each value with \ and / escaped (#3543), pure in
/ the row, so a re-sent trigger lands on the incident it already opened and a
/ resolve closes that one. Nothing random or time-based goes into it.
/ .
/ HOW A BREACH CLEARS. fx_limit_breach has no "cleared" row: fx_positions
/ publishes a standing breach again once per alert_period (5 minutes) and
/ stops publishing it when the book is back inside its cap. So silence IS the
/ signal: the rule carries clear_after (11 minutes, two periods and a minute),
/ every re-publication refreshes the incident's last_seen, and the timer
/ resolves an incident not seen for clear_after. connections has an explicit
/ up row, so its rule resolves on it and has no clear_after.
/ .
/ DELIVERY is at least once, as far as this process lives, through the
/ transport alert_sink uses (.qetl.webhook). 2xx is a delivery; 429, 5xx and a
/ connection failure are retried with exponential backoff (honoring
/ Retry-After) up to max_attempts, then recorded as failed; any other 4xx
/ (PagerDuty answers 400 for a malformed event) can never succeed and is
/ dropped and logged at once. Either way the job reads failing in `uqs status`,
/ with how many events and the last answer, until one is delivered. A later action on an incident never overtakes an
/ earlier one still waiting to be retried. pending and the dedup state are in
/ memory: a restart loses what was queued, as alert_sink's does.
/ .
/ STORM COLLAPSE. The same dedup_key and action is not queued again within
/ collapse_interval, unless its severity changed (an escalation is news). The
/ opposite action forgets the entry, so trigger, resolve, trigger inside the
/ interval still reopens the incident. A collapsed trigger still refreshes the
/ incident's last_seen, or a standing breach would be resolved while alive.
/ .
/ THE ROUTING KEY is a credential: UQF_SOURCE_CRED_PAGERDUTY only, never a
/ file in the tree, never logged and never recorded in pagerduty_event. The
/ job refuses to start without it. UQF_PAGERDUTY_DRY_RUN=1 records the events
/ it would send (status dry_run) and posts nothing; it needs no key.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.

\d .

/ Where events go, and how a storm and a failure are handled.
.qpipe.job.pagerduty.endpoint:"https://events.pagerduty.com/v2/enqueue"
.qpipe.job.pagerduty.collapse_interval:0D00:10
.qpipe.job.pagerduty.max_attempts:6
.qpipe.job.pagerduty.backoff_base:0D00:00:10
.qpipe.job.pagerduty.backoff_cap:0D00:05

/ The severities the Events API accepts.
.qpipe.job.pagerduty.severities:`critical`error`warning`info

/ A connection status that opens an incident, and one that closes it.
.qpipe.job.pagerduty.connection_down:`down`disconnected`failed
.qpipe.job.pagerduty.connection_up:`up`connected`ok

/ table -> its rule: a table keyed on `name, declared rather than a dictionary of
/ dictionaries that q would collapse into a table on the second rule.
/ Built from dictionaries: `group` is a q keyword, which a table literal cannot name as a column.
.qpipe.job.pagerduty.rules:(flip (enlist `name)!enlist `symbol$())!flip `identity`decide`severity`summary`source`component`group`class`details`clear_after!10#enlist ()

/ Incidents this job has triggered and not resolved: dedup_key -> its rule, when a
/ row last confirmed it, and how long without one clears it (null: never by silence).
.qpipe.job.pagerduty.incidents:([dedup_key:`symbol$()] rule:`symbol$(); last_seen:`timestamp$(); clear_after:`timespan$())

/ (dedup_key; action) -> when it was last queued and at what severity.
.qpipe.job.pagerduty.last_sent:([dedup_key:`symbol$(); action:`symbol$()] sent_at:`timestamp$(); severity:`symbol$())

/ Events awaiting delivery. `body` is the event as JSON WITHOUT the routing key,
/ which is added at send so it is never held or recorded.
.qpipe.job.pagerduty.pending:([] id:`long$(); dedup_key:`symbol$(); action:`symbol$(); rule:`symbol$(); body:(); attempts:`long$(); next_try:`timestamp$(); error:())

/ How many events were given up on since the last one delivered.
.qpipe.job.pagerduty.undelivered:0

/ The next pending id.
.qpipe.job.pagerduty.next_id:0j

/ Where ledger rows go: a stub until the runner wires it to the tickerplant.
.qpipe.job.pagerduty.publish:.qetl.job.stream.unwired `pagerduty

/ Does the environment ask for a dry run?
/ @return a boolean
/ @eg .qpipe.job.pagerduty.dry_run[]
.qpipe.job.pagerduty.dry_run:{[] (`$lower getenv `UQF_PAGERDUTY_DRY_RUN) in `1`true`yes`on}

/ The routing key, from the environment.
/ @return the key as a string - a credential, so never log it
/ @throws error naming UQF_SOURCE_CRED_PAGERDUTY when it is unset
/ @eg .qpipe.job.pagerduty.routing_key[]
.qpipe.job.pagerduty.routing_key:{[]
    env_var:.qetl.source.credential_var[`pagerduty];
    v:getenv `$env_var;
    if[0=count v;
        '"pagerduty: ",env_var," is not set - the job refuses to run without a routing key (UQF_PAGERDUTY_DRY_RUN=1 records events instead of sending them)"];
    v}

/ The start check, and the guard before any state is touched: a key, unless a dry run.
/ @return nothing
/ @throws error naming UQF_SOURCE_CRED_PAGERDUTY when there is no key and no dry run
/ @eg .qpipe.job.pagerduty.ready[]
.qpipe.job.pagerduty.ready:{[] if[not .qpipe.job.pagerduty.dry_run[]; .qpipe.job.pagerduty.routing_key[]]; (::)}

/ The HTTP exchange, and the seam a test replaces with a fake poster.
/ @param target the URL
/ @param body the JSON text
/ @return the raw response, status line and headers included
/ @throws error on a connection failure; the example names localhost:9, where nothing listens, so a sweep reaches no network
/ @eg .qpipe.job.pagerduty.post["http://localhost:9/v2/enqueue";"{}"]  ->  throws
.qpipe.job.pagerduty.post:{[target;body] .qetl.webhook.exchange[target;body]}

.qpipe.job.pagerduty.rule_keys:`identity`decide`severity`summary`source`component`group`class`details`clear_after

/ Declare the rule for a table.
/ @param table the plant table the rule reads, also the rule's name
/ @param spec a dictionary of rule_keys: identity (columns), decide (row -> `trigger`resolve`ignore), severity/summary/source/component/group/class (row -> text), details (columns), clear_after (timespan, or 0Nn)
/ @return the table name
/ @throws error naming the missing keys
/ @eg .qpipe.job.pagerduty.define_rule[`connections;spec]
.qpipe.job.pagerduty.define_rule:{[table;spec]
    missing:.qpipe.job.pagerduty.rule_keys where not .qpipe.job.pagerduty.rule_keys in key spec;
    if[count missing; '"pagerduty rule ",string[table],": missing ",", " sv string missing];
    .[`.qpipe.job.pagerduty.rules;enlist table;:;.qpipe.job.pagerduty.rule_keys#spec];
    table}

/ A value as text.
/ @private
.qpipe.job.pagerduty.text:{[v] $[10h=type v; v; string v]}

/ The incident's dedup key, deterministic from the rule and the identity columns.
/ @param table the rule's table
/ @param row the row as a dictionary
/ @return the key as a symbol
/ @eg .qpipe.job.pagerduty.dedup_key[`connections;`venue`status!`LMAX`down]
.qpipe.job.pagerduty.dedup_key:{[table;row]
    ident:.qpipe.job.pagerduty.rules[table;`identity];
    esc:{[v] ssr[ssr[v;"\\";"\\\\"];"/";"\\/"]};
    `$"pagerduty:",string[table],":","/" sv esc each .qpipe.job.pagerduty.text each row ident}

/ An ISO-8601 UTC timestamp, to the millisecond.
/ @param t a timestamp
/ @return text such as "2026-10-09T09:00:00.000Z"
/ @eg .qpipe.job.pagerduty.iso8601 2026.10.09D09:00:00
.qpipe.job.pagerduty.iso8601:{[t] s:string t; (ssr[10#s;".";"-"]),"T",(12#11_s),"Z"}

/ The part of an event every action carries.
/ @param action `trigger, `acknowledge or `resolve
/ @param k the dedup key
/ @return a dictionary of event_action and dedup_key
/ @eg .qpipe.job.pagerduty.action_event[`resolve;`$"pagerduty:connections:LMAX"]
.qpipe.job.pagerduty.action_event:{[action;k] `event_action`dedup_key!(string action;string k)}

/ Text cut to at most 1024 bytes without splitting a UTF-8 character (a half character is invalid JSON).
/ @param s the text
/ @return s, or its longest whole-character prefix of 1024 bytes
/ @eg .qpipe.job.pagerduty.clip 2000#"a"
.qpipe.job.pagerduty.clip:{[s]
    if[1024>=count s; :s];
    n:1024;
    while[(n>0) and (`int$s n) within 128 191; n-:1];
    n#s}

/ The event a row becomes, without the routing key. A resolve carries only what
/ PagerDuty reads of one: the action and the dedup_key.
/ @param table the rule's table
/ @param row the row as a dictionary
/ @param action `trigger or `resolve
/ @param now stands in for the row's time when it has none
/ @return the event as a dictionary
/ @throws error when the rule's severity is not one the Events API accepts
/ @eg .qpipe.job.pagerduty.event[`connections;`venue`status!`LMAX`down;`trigger;.z.p]
.qpipe.job.pagerduty.event:{[table;row;action;now]
    r:.qpipe.job.pagerduty.rules table;
    base:.qpipe.job.pagerduty.action_event[action;.qpipe.job.pagerduty.dedup_key[table;row]];
    if[action=`resolve; :base];
    sev:`$.qpipe.job.pagerduty.text r[`severity] row;
    if[not sev in .qpipe.job.pagerduty.severities;
        '"pagerduty rule ",string[table],": severity ",string[sev]," is not one of ",", " sv string .qpipe.job.pagerduty.severities];
    tm:$[(`time in key row) and not null row`time; row`time; now];
    txt:.qpipe.job.pagerduty.text;
    / the Events API requires payload.source (400 without it, which is dropped for good): a row with no host is this host's
    src:txt r[`source] row;
    if[0=count src; src:string .z.h];
    payload:`summary`source`severity`timestamp`component`group`class!(
        .qpipe.job.pagerduty.clip txt r[`summary] row; src; string sev; .qpipe.job.pagerduty.iso8601 tm;
        txt r[`component] row; txt r[`group] row; txt r[`class] row);
    payload:(where 0<count each payload)#payload;
    payload[`custom_details]:r[`details]!row r`details;
    base,enlist[`payload]!enlist payload}

/ The request body: the event with the routing key first.
/ @param event_json the event as JSON text
/ @param routing the routing key
/ @return JSON text
/ @private
.qpipe.job.pagerduty.with_key:{[event_json;routing] "{\"routing_key\":",(.j.j routing),",",1_event_json}

/ One ledger row to the tickerplant. The plant stamps `time`.
/ @private
.qpipe.job.pagerduty.record:{[k;action;rule;status;attempts;http;resp;body]
    .qpipe.job.pagerduty.publish[`pagerduty_event;
        ([] dedup_key:enlist k; action:enlist action; rule:enlist rule; status:enlist status; attempts:enlist attempts;
            http_status:enlist http; response:enlist resp; event:enlist body)]}

/ A number as text, without q's type suffix.
/ @private
.qpipe.job.pagerduty.num:{[v] s:$[(type v) in -9 9h; $[1000<=abs v; $[v=`float$`long$v; string `long$v; .Q.f[2;v]]; string v]; string v]; $[("f"=last s) and (last -1_s) in .Q.n; -1_s; s]}

/ The body of an HTTP answer.
/ @private
.qpipe.job.pagerduty.answer_body:{[raw] i:raw ss "\r\n\r\n"; $[count i; 4_(first i)_raw; ""]}

/ The seconds a Retry-After header asks for.
/ @param raw the raw response
/ @return a timespan, 0D when the answer has no such header
/ @eg .qpipe.job.pagerduty.retry_after "HTTP/1.1 429 Too Many Requests\r\nRetry-After: 30\r\n\r\n"
.qpipe.job.pagerduty.retry_after:{[raw]
    head:first "\r\n\r\n" vs raw;
    lines:"\r\n" vs head;
    hit:lines where (lower each 12#'lines) like "retry-after:";
    secs:$[count hit; "J"$trim 12_first hit; 0Nj];
    $[null secs; 0D; 0D00:00:01*secs]}

/ Queue an event unless it collapses into one sent recently.
/ @param k the dedup key
/ @param act `trigger or `resolve
/ @param event the event as a dictionary
/ @param now the clock
/ @return 1b when queued, 0b when collapsed
/ @private
.qpipe.job.pagerduty.queue:{[k;act;event;now]
    sev:$[`payload in key event; `$event[`payload;`severity]; `];
    last_at:exec first sent_at from .qpipe.job.pagerduty.last_sent where dedup_key=k, action=act;
    last_sev:exec first severity from .qpipe.job.pagerduty.last_sent where dedup_key=k, action=act;
    recent:(not null last_at) and (now-last_at)<.qpipe.job.pagerduty.collapse_interval;
    if[recent and sev=last_sev; :0b];
    `.qpipe.job.pagerduty.last_sent upsert ([dedup_key:enlist k; action:enlist act] sent_at:enlist now; severity:enlist sev);
    / the opposite action is news again, even inside the interval
    `.qpipe.job.pagerduty.last_sent set delete from .qpipe.job.pagerduty.last_sent where dedup_key=k, not action=act;
    1b}

/ Queue an event, or log that it collapsed.
/ @return 1b when queued
/ @private
.qpipe.job.pagerduty.enqueue:{[t;k;act;ev;now]
    if[not .qpipe.job.pagerduty.queue[k;act;ev;now];
        .qetl.log.ch.info[`ipc;"pagerduty event collapsed";`job`dedup_key`action!(`pagerduty;k;act)];
        :0b];
    id:.qpipe.job.pagerduty.next_id;
    `.qpipe.job.pagerduty.next_id set id+1;
    `.qpipe.job.pagerduty.pending upsert ([] id:enlist id; dedup_key:enlist k; action:enlist act; rule:enlist t;
        body:enlist .qetl.webhook.json ev; attempts:enlist 0j; next_try:enlist now; error:enlist "");
    1b}

/ One row through its rule.
/ @return 1b when an event was queued
/ @private
.qpipe.job.pagerduty.row_in:{[t;r;now;row]
    act:r[`decide] row;
    if[not act in `trigger`resolve; :0b];
    k:.qpipe.job.pagerduty.dedup_key[t;row];
    ev:.qpipe.job.pagerduty.event[t;row;act;now];
    $[act=`trigger;
        `.qpipe.job.pagerduty.incidents upsert ([dedup_key:enlist k] rule:enlist t; last_seen:enlist now; clear_after:enlist r`clear_after);
        `.qpipe.job.pagerduty.incidents set delete from .qpipe.job.pagerduty.incidents where dedup_key=k];
    .qpipe.job.pagerduty.enqueue[t;k;act;ev;now]}

/ Turn a batch of rows into queued events.
/ @param t the table
/ @param x its rows
/ @param now the clock
/ @return how many events were queued
/ @eg .qpipe.job.pagerduty.ingest[`connections;([] time:enlist .z.p; venue:enlist `LMAX; host:enlist `h; port:enlist 1j; status:enlist `down; last_heartbeat:enlist .z.p);.z.p]
.qpipe.job.pagerduty.ingest:{[t;x;now]
    r:.qpipe.job.pagerduty.rules t;
    sum `long$.qpipe.job.pagerduty.row_in[t;r;now] each x}

/ Resolve the incidents nothing has confirmed for their rule's clear_after.
/ @param now the clock
/ @return how many were resolved
/ @eg .qpipe.job.pagerduty.sweep .z.p
.qpipe.job.pagerduty.sweep:{[now]
    due:select dedup_key, rule from .qpipe.job.pagerduty.incidents where not null clear_after, (now-last_seen)>=clear_after;
    `.qpipe.job.pagerduty.incidents set delete from .qpipe.job.pagerduty.incidents where not null clear_after, (now-last_seen)>=clear_after;
    {[now;k;t] .qpipe.job.pagerduty.enqueue[t;k;`resolve;.qpipe.job.pagerduty.action_event[`resolve;k];now]}[now]'[due`dedup_key;due`rule];
    count due}

/ Take an event out of the queue and record how it ended.
/ @private
.qpipe.job.pagerduty.settle:{[r;status;n;http;resp]
    this:r`id;
    `.qpipe.job.pagerduty.pending set delete from .qpipe.job.pagerduty.pending where id=this;
    .qpipe.job.pagerduty.record[r`dedup_key;r`action;r`rule;status;n;http;resp;r`body]}

/ Put a failed attempt back in the queue after its backoff, or Retry-After if longer.
/ @private
.qpipe.job.pagerduty.reschedule:{[r;now;n;http;got;raw;resp]
    backoff:.qpipe.job.pagerduty.backoff_cap & (.qpipe.job.pagerduty.backoff_base*(`long$2 xexp n-1));
    ask:$[got; .qpipe.job.pagerduty.retry_after raw; 0D];
    delay:(0D01:00 & ask) | backoff;
    why:$[null http; resp; "answered ",string http];
    this:r`id;
    `.qpipe.job.pagerduty.pending set update attempts:n, next_try:now+delay, error:enlist why from .qpipe.job.pagerduty.pending where id=this;
    }

/ Record an event that will not be delivered, and say so in the log.
/ @return the status
/ @private
.qpipe.job.pagerduty.give_up:{[r;status;n;http;resp]
    .qpipe.job.pagerduty.settle[r;status;n;http;resp];
    fields:`job`dedup_key`action`http_status`attempts!(`pagerduty;r`dedup_key;r`action;http;n);
    / a failed alert must not suppress the next try of the same trigger (#3543)
    `.qpipe.job.pagerduty.last_sent set delete from .qpipe.job.pagerduty.last_sent where dedup_key=r`dedup_key, action=r`action;
    $[status=`dropped;
        .qetl.log.ch.warn[`ipc;"pagerduty event dropped - PagerDuty refused it and a retry cannot succeed";fields];
        .qetl.log.ch.err[`ipc;"pagerduty event not delivered - recorded as failed";fields]];
    `.qpipe.job.pagerduty.undelivered set k:1+.qpipe.job.pagerduty.undelivered;
    .qetl.stream_health.stand[`pagerduty;k;string[k]," event(s) not delivered, the last ",string[status],": ",$[null http; resp; "answered ",string http]];
    status}

/ Attempt one pending event: send it, or record what a dry run would send.
/ @param r the pending row as a dictionary
/ @param now the clock
/ @return `held (not due), `dry_run, `sent, `dropped, `failed or `retry
/ @private
.qpipe.job.pagerduty.step:{[r;now]
    if[r[`next_try]>now; :`held];
    n:1+r`attempts;
    if[.qpipe.job.pagerduty.dry_run[];
        .qpipe.job.pagerduty.settle[r;`dry_run;n;0Nj;"not sent: dry run"];
        :`dry_run];
    body:.qpipe.job.pagerduty.with_key[r`body;.qpipe.job.pagerduty.routing_key[]];
    ans:.[{[b] (1b;.qpipe.job.pagerduty.post[.qpipe.job.pagerduty.endpoint;b])};enlist body;{[e] (0b;e)}];
    got:first ans;
    raw:.qetl.webhook.endpoint_response last ans;
    http:$[got; @[.qetl.webhook.status_of;raw;{0Nj}]; 0Nj];
    resp:$[got; .qpipe.job.pagerduty.answer_body raw; raw];
    if[$[null http; 0b; http within 200 299];
        .qpipe.job.pagerduty.settle[r;`sent;n;http;resp];
        `.qpipe.job.pagerduty.undelivered set 0;
        .qetl.stream_health.clear `pagerduty;
        :`sent];
    / 429, 5xx and a connection failure can succeed later; any other answer never will
    again:$[null http; 1b; (http=429) or http>=500];
    if[not again; :.qpipe.job.pagerduty.give_up[r;`dropped;n;http;resp]];
    if[n>=.qpipe.job.pagerduty.max_attempts; :.qpipe.job.pagerduty.give_up[r;`failed;n;http;resp]];
    .qpipe.job.pagerduty.reschedule[r;now;n;http;got;raw;resp];
    :`retry}

/ Attempt every pending event that is due, in the order queued. An event whose
/ incident has an earlier one still waiting holds back, so a resolve never
/ overtakes the trigger it closes.
/ @param now the clock
/ @return a dictionary of how many ended each way
/ @throws error naming UQF_SOURCE_CRED_PAGERDUTY when there is no key and no dry run
/ @eg .qpipe.job.pagerduty.flush .z.p
.qpipe.job.pagerduty.flush:{[now]
    out:`sent`dry_run`retry`dropped`failed`held!6#0;
    if[0=count .qpipe.job.pagerduty.pending; :out];
    .qpipe.job.pagerduty.ready[];
    blocked:`symbol$();
    ids:exec id from .qpipe.job.pagerduty.pending;
    i:0;
    while[i<count ids;
        want:ids i;
        r:first select from .qpipe.job.pagerduty.pending where id=want;
        o:$[r[`dedup_key] in blocked; `held; .qpipe.job.pagerduty.step[r;now]];
        if[o in `held`retry; blocked,:r`dedup_key];
        out[o]+:1;
        i+:1];
    out}

/ A batch of rows from a rule's table: queue what they mean and try to deliver.
/ @param t the table the batch arrived on
/ @param x the rows, as a table
/ @return nothing
.qpipe.job.pagerduty.on_batch:{[t;x]
    if[not t in exec name from key .qpipe.job.pagerduty.rules; :()];
    if[0=count x; :()];
    / Before any state is touched: a refusal must not mark anything triggered.
    .qpipe.job.pagerduty.ready[];
    now:.z.p;
    .qpipe.job.pagerduty.ingest[t;x;now];
    .qpipe.job.pagerduty.flush now;
    }

/ The tick: resolve what has gone quiet, and retry what is due.
.qpipe.job.pagerduty.on_timer:{[]
    .qpipe.job.pagerduty.sweep .z.p;
    .qpipe.job.pagerduty.flush .z.p;
    }

/ The rules that ship. fx_limit_breach clears by silence (see the header); the
/ clear_after is two of fx_positions' alert_periods and a minute, and a test
/ pins the relation.
.qpipe.job.pagerduty.define_rule[`fx_limit_breach;`identity`decide`severity`summary`source`component`group`class`details`clear_after!(
    `sym`book`product`metric`severity;
    {[row] `trigger};
    {[row] $[row[`severity]=`hard; `critical; row[`severity]=`soft; `warning; `error]};
    {[row] "FX limit breach (",string[row`severity],"): ",string[row`sym]," ",string[row`book]," ",string[row`product]," ",
        string[row`metric]," ",.qpipe.job.pagerduty.num[row`observed]," against cap ",.qpipe.job.pagerduty.num row`cap};
    {[row] "uqf fx_positions"};
    {[row] row`sym};
    {[row] row`book};
    {[row] row`metric};
    `sym`book`product`metric`observed`cap`severity`utilisation;
    0D00:11)];

/ connections has an explicit up row, so it resolves on it and never by silence.
.qpipe.job.pagerduty.define_rule[`connections;`identity`decide`severity`summary`source`component`group`class`details`clear_after!(
    enlist `venue;
    {[row] $[row[`status] in .qpipe.job.pagerduty.connection_down; `trigger; row[`status] in .qpipe.job.pagerduty.connection_up; `resolve; `ignore]};
    {[row] `error};
    {[row] "Venue connection ",string[row`venue]," is ",string[row`status]," (",string[row`host],":",string[row`port],")"};
    {[row] row`host};
    {[row] row`venue};
    {[row] "connections"};
    {[row] "connection down"};
    `venue`host`port`status`last_heartbeat;
    0Nn)];

\d .

/ The process registry is read from this declaration: `procname` is the process
/ that runs it. On demand: it needs a routing key (or a dry run) to be useful.
.qetl.job.stream.define[`pagerduty;`procname`subscribe_to`outputs`on_batch`period`on_timer`on_start`note`state`ephemeral!(
    `pagerduty1;
    exec name from key .qpipe.job.pagerduty.rules;
    enlist `pagerduty_event;
    .qpipe.job.pagerduty.on_batch;
    0D00:00:10;
    .qpipe.job.pagerduty.on_timer;
    .qpipe.job.pagerduty.ready;
    "PagerDuty Events API v2 events from fx_limit_breach and connections, by declared rules; at least once; refuses to start without UQF_SOURCE_CRED_PAGERDUTY (UQF_PAGERDUTY_DRY_RUN=1 records instead of sending). On demand: it needs a routing key";
    `incidents`last_sent`pending`next_id`undelivered;
    "a restart loses the open incidents and events still pending - an incident whose resolve was lost is closed in PagerDuty by hand or by its next trigger/resolve; replaying the day would re-send every event, and delivery is at-least-once by design (see the header)")];
