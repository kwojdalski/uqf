/ scripts/torqconfig/settings/default.q - one log-level vocabulary for the
/ whole fleet.
/ .
/ uqs points KDBSERVCONFIG at scripts/torqconfig (uqs.stack.env.build_env),
/ and torq.q loads <that>/settings/default.q into EVERY process it starts,
/ vendored ones included, after its logging functions are defined. Beside
/ it, gateway.q holds the query policy's settings for every gateway. TorQ
/ looks a config FILE up in KDBAPPCONFIG first, so these add settings
/ without shadowing any of the starter pack's files.
/ .
/ WHAT IT CHANGES. TorQ's logger writes INF, WARN and ERR; .qetl.log writes
/ INFO, WARNING, ERROR, DEBUG and TRACE. A log read across both - and every
/ uqf process logs through both - carried two names for the same level.
/ This renames TorQ's three as each line is written, so a file and `uqs logs`
/ read TRACE, DEBUG, INFO, WARNING or ERROR.
/ .
/ A PUBLISHED logmsg row goes the other way: it carries TorQ's names, INF,
/ WARN and ERR, .qetl.log's lines included. TorQ's monitor (monitor1) counts a
/ row as an error only when it reads `ERR (monitor.q lmchart), so a renamed
/ row left its error chart empty. uqs's own subscriber reads both
/ (python/uqs/src/uqs/stack/channel.py).
/ .
/ WHY .lg.format AND .lg.publish, and not .lg.o, .lg.w and .lg.e. Those
/ three are projections of .lg.l made when torq.q loads, so they hold the
/ level as an argument already bound; redefining them would miss every
/ caller that uses .lg.l directly. .lg.l itself looks .lg.format and
/ .lg.publish up by name on every call, so wrapping those two catches every
/ line. outmap and pubmap are still consulted with TorQ's own names, before
/ the rename, so routing is unchanged; the new names are added beside them
/ for .qetl.log's lines. publish is given TorQ's names, already in pubmap.

\d .lg

/ TorQ's level name -> the one written. ERROR is TorQ's too and unchanged.
uqf_names:`INF`WARN`ERR!`INFO`WARNING`ERROR

/ Private: a level as it is written. A name not in the map passes through.
uqf_level:{[level] level^uqf_names level}

format:{[f;loglevel;proctype;proc;id;message] f[uqf_level[loglevel];proctype;proc;id;message]}[format]

/ Private: a level as it is published - TorQ's name for it, ERROR included. A name not in the map passes through.
torq_level:{[level] level^(value[uqf_names]!key uqf_names) level}

/ Private: a string with each byte that is not UTF-8 as U+FFFD. A subscriber that is kola (`uqs logs --subscribe`) aborts
/ the whole process on one such byte (a Rust panic nothing can catch), so the row is made safe where it is published.
/ Valid UTF-8 is kept as it is.
uqf_utf8:{[x]
    / a char atom (one byte) is a string of one for this
    if[-10h=type x; r:.z.s enlist x; :$[1=count r; first r; r]];
    if[not 10h=type x; :x];
    if[not any 127<"i"$x; :x];
    b:"i"$x; n:count b; i:0; o:"";
    while[i<n;
        c:b i;
        m:$[c<128;1;c<194;0;c<224;2;c<240;3;c<245;4;0];
        ok:(m>0) and (i+m)<=n;
        if[ok and m>1;
            t:b i+1+til m-1;
            ok:all t within 128 191;
            if[ok;$[c=224;ok:160<=t 0;c=237;ok:160>t 0;c=240;ok:144<=t 0;c=244;ok:144>t 0;::]]];
        $[ok;[o,:x i+til m;i+:m];[o,:"\357\277\275";i+:1]]];
    o}

publish:{[f;loglevel;proctype;proc;id;message] f[torq_level[loglevel];proctype;proc;id;uqf_utf8 message]}[publish]

outmap,:(value[uqf_names] except key outmap)#(value uqf_names)!outmap key uqf_names

\d .

/ A subscriber resubscribes to a tickerplant that restarts. TorQ's own default
/ file turns this off, so after `uqs restart stp1` the RDB and WDB kept every
/ .sub.SUBSCRIPTIONS row inactive for good while the plant took rows again:
/ nothing reached the RDB or, at the next end of day, the HDB. On, .servers
/ reopens the handle on its RETRY tick and .sub.autoreconnect subscribes the
/ inactive rows again.
\d .sub
AUTORECONNECT:1b

\d .

/ A live schema change (uqs table apply --experimental) writes `(`uqf_schema; table; columns; types)` into the day's log. A process that
/ replays the log and has no code of ours for it - a vendored subscriber started without the overlay - would fail on the undefined name and
/ abandon the replay. This no-op lets it read past the marker; the processes that take the notice (scripts/processes/uqs_replay_pad.q,
/ torq_pipeline.q) define their own and replace it. A later row of the log is wider than such a process's table: that, it cannot take.
if[not `uqf_schema in key `.; uqf_schema:{[t;nm;ty] ()}];
