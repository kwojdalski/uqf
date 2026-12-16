/ tick.q against TorQ's own tickerplant pub/sub, on the same traffic (#3574, ARCH-8).
/ .
/ lib/torq/code/common/u.q is the pub/sub every TorQ tickerplant runs (tickerplant.q's .u.upd ends in .u.pub, and
/ .u.sub is what a subscriber calls), loaded here as it is, with the two names TorQ's process loader would have
/ defined. The subscriber is this process itself, over a real connection: .u.pub sends with `neg h`, so the message
/ that arrives is the one a TorQ subscriber would get. It runs in a fresh q (tests/qrun/test_process_runners.py)
/ because u.q defines the root `.u` and `upd`, which no other suite should meet.
/ .
/ What is pinned, each way round:
/   SAME      a published row reaches a subscriber as (`upd; table; rows), `time` first, the same column types;
/             an unknown table is refused at the subscription.
/   DIFFERS   .u.sub answers (table; empty schema) with `g# on sym, tick.q answers a dictionary table!schema, no
/             attribute; .u.sub takes a sym filter, tick.q's subscribe takes none and every sink gets every row.
/ A change in either that moves one of these fails here, naming which side moved.
\l src/init.q
\l src/etl/init.q

.dotz.set:{[n;f] n set f};
.proc.capabilities:enlist[`broadcast]!enlist 0b;
\l lib/torq/code/common/u.q

checks:0;
assert:{[ok;msg] checks+::1; if[not ok; -2 "tick parity: ",msg; exit 1]};

schema:([] time:`timestamp$(); sym:`g#`symbol$(); px:`float$());
`trade set schema;
.u.t:enlist `trade;
.u.init[];

/ TorQ's side: subscribe (the handle is this process, over a socket), then publish one EURUSD and one GBPUSD row.
system"p 0W";
h:hopen `$":localhost:",string system"p";
subbed:.u.sub[`trade;enlist `EURUSD];
.u.w[`trade;0;0]:h;
unknown:.[.u.sub;(`nosuch;`);{x}];

/ tick.q's side
.qetl.tick.reset[];
.qetl.tick.schema[`trade;([] time:`timestamp$(); sym:`symbol$(); px:`float$())];
ours:();
sink:{[m] `ours set ours,enlist m; 1};
tsub:.qetl.tick.subscribe[`trade;sink];
tunknown:.[.qetl.tick.subscribe;(`nosuch;sink);{x}];
.qetl.tick.publish[`trade;([] sym:`EURUSD`GBPUSD; px:1.1 1.3)];

theirs:();
upd:{[t;x] `theirs set theirs,enlist (`upd;t;x)};
.u.pub[`trade;([] time:2#.z.p; sym:`EURUSD`GBPUSD; px:1.1 1.3)];

/ the message has arrived once the timer has run: a message to ourselves is read between timer ticks
.z.ts:{
    system"t 0";
    / SAME
    assert[(10h=type unknown) and 10h=type tunknown;"an unknown table is refused by both"];
    assert[(1=count ours) and 3=count first ours;"tick.q: one message, three parts"];
    assert[(`upd;`trade)~2#first ours;"tick.q sends (`upd;table;rows)"];
    assert[(`upd;`trade)~2#first theirs;"TorQ sends (`upd;table;rows)"];
    assert[(cols last first ours)~cols last first theirs;"the same columns, `time` first"];
    assert[(type each flip last first ours)~type each flip last first theirs;"the same column types"];
    / DIFFERS
    assert[(`trade;98h)~(first subbed;type last subbed);"TorQ's .u.sub answers (table;schema)"];
    assert[`g=attr (last subbed)`sym;"TorQ's subscription schema carries `g# on sym"];
    assert[(99h=type tsub) and `trade~first key tsub;"tick.q's subscribe answers a dictionary table!schema"];
    assert[` =attr (tsub`trade)`sym;"tick.q hands back the schema as declared, and adds no attribute (TorQ forces `g# on sym)"];
    assert[1=count last first theirs;"TorQ filtered the subscription to EURUSD"];
    assert[2=count last first ours;"tick.q has no sym filter: every sink gets every row"];
    -1 "tick parity: ",string[checks]," checks passed";
    exit 0};
system"t 200";
