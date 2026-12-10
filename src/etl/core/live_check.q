/ live_check.q - is a source reachable, authorised and the shape it is
/ declared, right now? (.qetl.livecheck, #840)
/ .
/ A source's fixture tests prove the adapter's logic; they say nothing about
/ whether a server can load the driver, authenticate, or read what the
/ declaration expects. This asks, through the SAME code a worker reads with -
/ the source's transport, .qetl.source.validate_live and
/ .qetl.source.fetch_window - never a second connection path.
/ .
/ ONE SOURCE, IN STAGES, each named in the result when it fails:
/ .
/   credential  the source's credential, from its variable or sources.csv.
/               Missing is a FAILURE here, never the fixture: a check that
/               read the fixture would pass while proving nothing.
/   tls         the credential does not turn certificate verification off.
/   connect     the transport opens it - for ODBC, the driver loads and the
/               server accepts the login.
/   schema      validate_live: every physical table and column the adapter
/               reads, with its type - its raw contract when it declares one,
/               else its own columns and types.
/   read        fetch_window over the last `window`: the adapter's query ran.
/   output      the rows it returned satisfy the declared columns and types -
/               what the adapter promises its worker. A valid read of no rows
/               is `empty`, not a failure: the source answered correctly and
/               has nothing in that span.
/ .
/ THE CONNECTION IS CLOSED whatever happened. The check publishes nothing,
/ moves no cursor and records no coverage: it calls none of those paths.
/ .
/ EVERY DIAGNOSTIC IS REDACTED before it leaves: the credential itself, and
/ the value of any secret-shaped setting in it, are masked wherever an error
/ message repeats them - a driver's login error often quotes the connection
/ string it was given.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.

\d .

/ Which settings are secrets, and how a diagnostic is masked, is
/ .qetl.source.redact in source_credentials.q - the list sources.csv is
/ validated with, not a copy here (#2334), and below the bounded worker, whose
/ connect error it masks too (#3196).

/ Settings that turn certificate verification off, lower case: key -> the
/ values that do it. A credential carrying one is refused.
.qetl.livecheck.tls_off:(!) . flip (
    (`sslverify;`0`false`no`off);
    (`ssl_verify;`0`false`no`off);
    (`sslverifyservercert;`0`false`no);
    (`trustservercertificate;`yes`true`1);
    / require encrypts but verifies no certificate: only verify-ca and verify-full do;
    / the past-tense spellings are other drivers' (#3262)
    (`sslmode;`disable`disabled`allow`prefer`preferred`require`required);
    (`ssl_mode;`disable`disabled`allow`prefer`preferred`require`required);
    / SQL Server's Encrypt=no sends the session in the clear
    (`encrypt;`0`false`no`off`optional);
    (`tlsverify;`0`false`no);
    (`verifyservercertificate;`0`false`no))

/ Private: is `x` a trapped failure, (`error;message)?
/ @private
.qetl.livecheck.failed:{[x] (0h=type x) and (2=count x) and `error~first x}

/ Private: the first setting in `cred` that turns TLS verification off, or "".
/ @private
.qetl.livecheck.tls_disabled:{[cred]
    s:.qetl.source.cred_settings[cred];
    / $[], not `and`: q's `and` evaluates both sides, and `s k` of a key the
    / credential lacks is not a string
    bad:{[s;k] $[k in key s; (`$lower s k) in .qetl.livecheck.tls_off k; 0b]}[s] each key .qetl.livecheck.tls_off;
    $[any bad; (string k),"=",s k:first key[.qetl.livecheck.tls_off] where bad; ""]}

/ Private: the (start;end) a window reads, end excluded: a timespan back from
/ now, or the two timestamps of a past window (#2249). A timespan that is not
/ positive is refused like an empty window (#3195): 0D read nothing and passed.
/ @private
/ @param window a timespan, or (start;end) timestamps
/ @return (start;end) timestamps
/ @eg .qetl.livecheck.bounds[(2026.09.13D00:00;2026.09.14D00:00)]  ->  2026.09.13D00:00:00.000000000 2026.09.14D00:00:00.000000000
.qetl.livecheck.bounds:{[window]
    if[-16h=type window;
        if[not window>0D; '"livecheck: the window is empty - a timespan back from now must be positive, not ",string window];
        if[0Wn=window; '"livecheck: the window must be finite, not 0Wn"];
        n:.z.p; :(n-window;n)];
    if[not (12h=type window) and 2=count window;
        '"livecheck: window is a timespan or (start;end) timestamps, not type ",string type window];
    / a null start compared below every end, and an infinite one read everything (#3262)
    if[any (null window) or window in (-0Wp;0Wp); '"livecheck: the window's start and end must be finite timestamps"];
    if[not window[0]<window 1; '"livecheck: the window is empty - its start is not before its end"];
    window}

/ Private: a window as a diagnostic says it: "last 0D01:00:00.000000000", or
/ "window [start, end)".
/ @private
/ @eg .qetl.livecheck.said[0D01]  ->  "last 0D01:00:00.000000000"
.qetl.livecheck.said:{[window]
    $[-16h=type window; "last ",string window;
        "window [",string[window 0],", ",string[window 1],")"]}

/ Check one source, live.
/ @param source a registered source
/ @param window what the bounded read reaches: a timespan, up to now; or the
/        (start;end) timestamps of a past window, end excluded (#2249)
/ @return dict source, transport, status (`ok`empty`failed), stage, rows, elapsed_ms, diagnostic
.qetl.livecheck.check:{[source;window]
    t0:.z.p;
    r:`source`transport`status`stage`rows`elapsed_ms`diagnostic!(source;`;`failed;`credential;0N;0N;"");
    finish:{[t0;r] r[`elapsed_ms]:`long$(.z.p-t0)%1000000; r}[t0];
    decl:@[.qetl.source.def;source;{(`error;x)}];
    if[.qetl.livecheck.failed[decl]; :finish r,`stage`diagnostic!(`declaration;last decl)];
    / a row naming a transport the source does not run over is reported by the credential stage below
    r[`transport]:@[.qetl.source.transport_of;source;{[e] `}];
    if[not .qetl.source.has_credentials source;
        :finish r,enlist[`diagnostic]!enlist
            string[source]," has no credential - set ",.qetl.source.credential_var[source],
            ", or give it a row in sources.csv. The live check never reads a fixture"];
    cred:@[.qetl.source.require_credentials;source;{(`error;x)}];
    if[.qetl.livecheck.failed[cred]; :finish r,enlist[`diagnostic]!enlist last cred];
    cred:$[10h=type cred; cred; string cred];
    off:.qetl.livecheck.tls_disabled[cred];
    if[count off;
        :finish r,`stage`diagnostic!(`tls;"the credential turns certificate verification off (",
            .qetl.source.redact[off;cred],") - the live check refuses it; verify the server's certificate instead")];
    tr:.qetl.source.transport_def r`transport;
    h:@[tr`open;cred;{(`error;x)}];
    if[.qetl.livecheck.failed[h];
        :finish r,`stage`diagnostic!(`connect;.qetl.source.redact[last h;cred])];
    / From here the handle is open: every path below closes it.
    outcome:@[{[source;window;h]
        .qetl.source.validate_live[source;h];
        span:.qetl.livecheck.bounds[window];
        got:.qetl.source.fetch_window[source;h;span 0;span 1];
        / The whole read is the contract - a dict of every input for a source
        / with supporting ones (#1078) - and its primary table the row count.
        .qetl.source.validate[source;got 1];
        (`ok;count .qetl.source.primary[source;got 1])}[source;window];h;{(`error;x)}];
    @[tr`close;h;{[e] (::)}];
    if[.qetl.livecheck.failed[outcome];
        e:last outcome;
        stage:$[e like "validate_live*"; `schema; e like "validate:*"; `output; `read];
        why:$[stage=`schema; e;
            stage=`output; "the read of the ",.qetl.livecheck.said[window]," ran, but its rows break the adapter's declared output: ",e;
            "the bounded read of the ",.qetl.livecheck.said[window]," failed: ",e];
        :finish r,`stage`diagnostic!(stage;.qetl.source.redact[why;cred])];
    finish r,`status`stage`rows!($[0=last outcome; `empty; `ok];`done;last outcome)}

\d .
