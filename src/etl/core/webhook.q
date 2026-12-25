/ webhook.q - the one outbound HTTP transport under src/etl/ (#987, #988).
/ .
/ WHY IT EXISTS. .Q.hp returns the BODY of a non-2xx answer instead of
/ signalling, so a webhook answering 500 "webhook down" looked delivered and
/ the breach was dropped. This file sends the request over a handle and reads
/ the status line, so only a 2xx is a delivery. A job declares what goes out
/ and to whom; it never calls .Q.hp/.Q.hg/.Q.hmb itself, and
/ scripts/gates/check.py etl-layering refuses it (this file is the exception).
/ .
/ BOUNDED (#3432 COREA3-5). The request went over `hopen` on a `:http://`
/ address, and `h req` blocked until the server closed the connection: an
/ endpoint that accepted and never answered wedged the whole streaming
/ process - every batch, every timer, the uptime beat. A q handle has no read
/ timeout, so delivery runs in a child process instead: curl, with
/ --connect-timeout and --max-time both set from UQF_WEBHOOK_TIMEOUT_MS
/ (.qetl.webhook.timeout_ms), its raw response (status line and headers
/ included, -i) read back from a file. The wait is bounded by that setting, and
/ the request is the one this file always sent: the same path, the same Basic
/ header from URL credentials, no redirect followed. The URL and the header
/ (credentials both) travel in a config file in a private mktemp directory,
/ never on curl's command line, where `ps` would show them.
/ .
/ The URL is split here (.qetl.webhook.split_url) into (scheme://;
/ user:password; host[:port]; path), the shape KDB-X's .Q.hap gives, because
/ PeachQ has no .Q.hap (#3262). The status parsing, the config and the outcome
/ below are pure and tested without a network.
/ .
/ Retry and dead-letter policy stays with the caller (alert_sink): this is
/ the transport only, and a second sink reuses it rather than copying it.

\d .

/ The endpoint's own response in the raw text curl -i prints: without the response headers of a proxy's CONNECT
/ tunnel ("HTTP/1.1 200 Connection established") or any interim 1xx answer ahead of it, which curl prints first and
/ which status_of read as the endpoint's answer - a 500 from an https webhook behind https_proxy counted as delivered
/ (#3506). Only a block that another HTTP response follows is skipped.
/ @param raw the response text
/ @return the text from the endpoint's status line on
/ @eg .qetl.webhook.endpoint_response "HTTP/1.1 200 Connection established\r\n\r\nHTTP/1.1 500 X\r\n\r\nb"  ->  "HTTP/1.1 500 X\r\n\r\nb"
.qetl.webhook.endpoint_response:{[raw]
    while[(10h=type raw) and (raw like "HTTP/*") and count i:raw ss "\r\n\r\n";
        line:first "\r\n" vs raw;
        rest:4_(first i)_raw;
        st:"J"$(" " vs line) 1;
        proxy:((st>=100) and st<200) or (st=200) and line like "*Connection established*";
        if[not (proxy and rest like "HTTP/*"); :raw];
        raw:rest];
    raw}

/ A value for `.j.j`, which writes a float infinity as the bare token inf, and that is not JSON (the endpoint
/ refuses the whole body): each float infinity, at any depth of a dictionary or a list, as the text "inf" or "-inf".
/ Text and symbols go out as UTF-8 for the same reason (.qetl.log.utf8).
/ @param x a value
/ @return x with its float infinities as text, and its text valid UTF-8
/ @eg .qetl.webhook.finite `a`b!(0w;1.5)
.qetl.webhook.finite:{[x]
    t:type x;
    $[99h=t; key[x]!.qetl.webhook.finite each value x;
      0h=t; .qetl.webhook.finite each x;
      t in 8 9h; $[any x in 0w -0w; .qetl.webhook.finite each x; x];
      t in -8 -9h; $[x=0w; "inf"; x=-0w; "-inf"; x];
      t in 10 -11 11h; .qetl.log.utf8 x;
      x]}

/ The digits a number in `json` is written with.
.qetl.webhook.precision:15

/ A value as JSON text for an endpoint: floats at full precision (under the process's \P, 7 by default, .j.j rounded 1234567.89
/ to 1234568, #3263), a float infinity as text and bytes that are not UTF-8 replaced (`finite`).
/ @param x a dictionary or a list
/ @return JSON text
/ @eg .qetl.webhook.json `a`b!(123456789.25;0w)
.qetl.webhook.json:{[x]
    was:system "P";
    system "P ",string .qetl.webhook.precision;
    r:@[.j.j;.qetl.webhook.finite x;{[e] (`error;e)}];
    system "P ",string was;
    if[(2=count r) and `error~first r; 'last r];
    r}

/ The HTTP status of a raw response.
/ @param raw the response text, from the status line on
/ @return the status code as a long
/ @throws error when the text does not begin with an HTTP status line
/ @eg .qetl.webhook.status_of "HTTP/1.1 500 Internal Server Error\r\n\r\nwebhook down"
.qetl.webhook.status_of:{[raw]
    if[not 10h=type raw; '"webhook: no HTTP status line in the response"];
    line:first "\r\n" vs .qetl.webhook.endpoint_response raw;
    parts:" " vs line;
    s:$[(2<=count parts) and (first parts) like "HTTP/*"; "J"$parts 1; 0N];
    if[null s; '"webhook: no HTTP status line in the response"];
    s}

/ Pass a response through only if it is a 2xx.
/ @param raw the response text
/ @return the response body, after the blank line
/ @throws error naming the status when it is not 2xx, or when there is none
/ @eg .qetl.webhook.check "HTTP/1.1 204 No Content\r\n\r\n"
.qetl.webhook.check:{[raw]
    s:.qetl.webhook.status_of[raw];
    if[not s within 200 299; '"webhook: answered ",string[s]];
    raw:.qetl.webhook.endpoint_response raw;
    i:raw ss "\r\n\r\n";
    $[count i; 4_(first i)_raw; ""]}

/ A URL split as KDB-X's .Q.hap splits it: (scheme://; user:password; host[:port]; path).
/ .
/ PeachQ has no .Q.hap, so every webhook and alert delivery failed there (#3262).
/ The credentials are what precedes the first `@` of the authority (the part
/ before the first `/`, `?` or `#` after the scheme), "" without one; the path
/ keeps its query and fragment, and is "/" when the URL has none - "/?k=v" for
/ a query with no path, where .Q.hap leaves the query in the host (#3404).
/ @param url the URL, a string
/ @return the four strings
/ @throws error when the URL has no scheme (KDB-X's .Q.hap signals 'domain); the message
/   never quotes the URL, which may be a credential (alert_sink's is)
/ @eg .qetl.webhook.split_url "http://u:p@hook.invalid:8080/a/b"  ->  ("http://";"u:p";"hook.invalid:8080";"/a/b")
/ @eg .qetl.webhook.split_url "http://hook.invalid?token=x"  ->  ("http://";"";"hook.invalid";"/?token=x")
.qetl.webhook.split_url:{[url]
    i:first url ss "://";
    if[null i; '"webhook: the URL has no scheme - write http:// or https://"];
    rest:(i+3)_url;
    auth:(min rest?"/?#")#rest;
    path:(count auth)_rest;
    if[not "/"=first path; path:"/",path];
    k:auth?"@";
    $[k=count auth; ((i+3)#url;"";auth;path); ((i+3)#url;k#auth;(k+1)_auth;path)]}

/ The Authorization header for URL credentials, or nothing without them.
/ ("c"$ keeps PeachQ's .Q.btoa, which is not a plain string there, concatenable.)
/ @param cred the user:password text from the URL, "" when there is none
/ @return the header line with its CRLF, or ""
/ @eg .qetl.webhook.auth_header "user:secret"
.qetl.webhook.auth_header:{[cred] $[count cred; "Authorization: Basic ",("c"$.Q.btoa cred),"\r\n"; ""]}

/ The request path and the credentials of a split URL, as they go on the wire.
/ split_url leaves both as written: the user:password percent-encoded, as a URL
/ must carry `@` or `:` in a password - sent so, Basic auth answered 401 - and
/ the path with any #fragment, which is the client's and never sent (#3259).
/ @param u the split_url result: (scheme://; user:password; host[:port]; path)
/ @return (path, from the slash; user:password decoded)
/ @eg .qetl.webhook.wire_parts ("http://";"bot:p%40ss";"hook.invalid";"/t?x=1#frag")  ->  ("/t?x=1";"bot:p@ss")
.qetl.webhook.wire_parts:{[u]
    path:(u[3]?"#")#u 3;
    ($[count path; path; "/"]; .h.uh u 1)}

/ The most of a response exchange reads back. A webhook answers with a status and
/ a few lines; an endpoint answering with a huge body was read whole into the
/ process's heap. curl is not told to stop (max-filesize): it would stop only after
/ the post was sent, so a delivered 2xx with a big body would read as a failure and be posted again.
.qetl.webhook.max_response_bytes:1048576

/ The default bound on one delivery, in milliseconds: connect and answer.
.qetl.webhook.default_timeout_ms:10000

/ The bound on one delivery: UQF_WEBHOOK_TIMEOUT_MS, else the default.
/ @return milliseconds, a positive long
/ @throws error when the setting is not a positive integer
/ @eg .qetl.webhook.timeout_ms[]  ->  10000
.qetl.webhook.timeout_ms:{[]
    v:.qetl.cfg.raw `webhook_timeout_ms;
    if[0=count v; :.qetl.webhook.default_timeout_ms];
    t:$[.qetl.cfg.is_integer_text v; "J"$v; 0Nj];
    if[(null t) or (t<=0) or 0W=t;
        '"webhook: UQF_WEBHOOK_TIMEOUT_MS must be a positive whole number of milliseconds, got ",v];
    t}

/ Private: one curl config value, quoted: a backslash or a double quote in it
/ escaped, a line break refused - it would end the line and start another option.
/ @private
.qetl.webhook.quoted:{[v]
    if[any v in "\r\n"; '"webhook: a URL or header holds a line break - refused, it would inject a curl option"];
    "\"",ssr[ssr[v;"\\";"\\\\"];"\"";"\\\""],"\""}

/ The curl config for one POST: what curl reads with -K, so no credential is
/ on its command line.
/ @param url scheme://host[:port]/path - no credentials, no fragment
/ @param auth the Authorization header line with its CRLF, or ""
/ @param body the file holding the request body
/ @param out the file the raw response goes to
/ @param ms the bound, in milliseconds, on connecting and on the whole exchange
/ @return the config lines
/ @eg .qetl.webhook.curl_config["http://hook.invalid/t";"";"/tmp/b";"/tmp/r";2500]
.qetl.webhook.curl_config:{[url;auth;body;out;ms]
    / seconds with three decimals, as curl reads them: string 10000%1000 would be "10f"
    s:string[ms div 1000],".",-3#"00",string ms mod 1000;
    h:("Content-Type: application/json";"Expect:"),$[count auth; enlist -2_auth; ()];
    ("url = ",.qetl.webhook.quoted url;
     "request = \"POST\"";
     "data-binary = ",.qetl.webhook.quoted "@",body;
     "output = ",.qetl.webhook.quoted out;
     "connect-timeout = ",s;
     "max-time = ",s),{[q;x] "header = ",q x}[.qetl.webhook.quoted] each h}

/ What one curl run comes to: the raw response, or the refusal it is.
/ @param code curl's exit status
/ @param raw the response file's text, "" when there is none
/ @param err curl's own error text
/ @param host host[:port], for the message
/ @param ms the bound it ran under
/ @return the raw response
/ @throws error naming the bound when curl timed out (exit 28), or curl's error otherwise
/ @eg .qetl.webhook.outcome[0;"HTTP/1.1 204 No Content\r\n\r\n";"";"hook.invalid";10000]
.qetl.webhook.outcome:{[code;raw;err;host;ms]
    if[28=code;
        '"webhook: ",host," gave no answer within ",string[ms]," ms (UQF_WEBHOOK_TIMEOUT_MS) - delivery abandoned"];
    if[not 0=code;
        '"webhook: delivery to ",host," failed (curl exit ",string[code],")",$[count err; ": ",err; ""]];
    raw}

/ The seam a test replaces: run one shell command, returning its output lines.
/ @param cmd the command
/ @return its standard output, a list of strings
/ @eg .qetl.webhook.run "echo 0"  ->  enlist enlist "0"
.qetl.webhook.run:{[cmd] system cmd}

/ POST JSON and return the raw response, whatever its status. For a caller
/ that must tell one non-2xx from another (PagerDuty: 429 and 5xx retry, 400
/ never succeeds) or read a header such as Retry-After; `post` is this plus
/ the 2xx rule. Never waits longer than .qetl.webhook.timeout_ms (#3432).
/ @param target the URL, as a string or a `:http://... symbol
/ @param body the JSON text
/ @return the raw response text, status line and headers included
/ @throws error on a connection failure, or when no answer comes within the bound
/ @eg .qetl.webhook.exchange["http://localhost:9/hook";"{}"]
.qetl.webhook.exchange:{[target;body]
    url:$[-11h=type target; 1_string target; target];
    u:.qetl.webhook.split_url url;
    w:.qetl.webhook.wire_parts u;
    ms:.qetl.webhook.timeout_ms[];
    d:first .qetl.webhook.run "mktemp -d";
    f:{[d;n] d,"/",n}[d] each `cfg`body`out`err!("curl.cfg";"body";"response";"stderr");
    res:.[.qetl.webhook.deliver;(f;u[0],u[2],w 0;.qetl.webhook.auth_header w 1;body;u 2;ms);{[e] (0b;e)}];
    @[.qetl.webhook.run;"rm -rf ",.qetl.job.bounded.state.shell_word d;::];
    if[not first res; 'last res];
    last res}

/ Private: write the request's files under `f`, run curl on them, and read
/ back what it answered; exchange removes the directory, whatever happens.
/ @return (1b; the raw response)
/ @private
.qetl.webhook.deliver:{[f;url;auth;body;host;ms]
    (hsym `$f`body) 1: "x"$body;
    (hsym `$f`cfg) 0: .qetl.webhook.curl_config[url;auth;f`body;f`out;ms];
    sw:.qetl.job.bounded.state.shell_word;
    r:.qetl.webhook.run "curl -q -sS -i --http1.1 -K ",sw[f`cfg]," 2>",sw[f`err],"; echo $?";
    / read back no further than max_response_bytes: curl writes the whole body to disk, the heap gets the bound
    rd:{[p] h:hsym `$p; $[()~key h; ""; "c"$read1 (h;0;.qetl.webhook.max_response_bytes&hcount h)]};
    err:{[t] $[count t; first "\n" vs t; t]} rd f`err;
    (1b;.qetl.webhook.outcome["J"$last r;rd f`out;err;host;ms])}

/ POST JSON and require a 2xx answer. The seam alert_sink's `post` calls.
/ @param target the URL, as a string or a `:http://... symbol
/ @param body the JSON text
/ @return the response body
/ @throws error on a connection failure, or when the status is not 2xx
/ @eg .qetl.webhook.post["http://localhost:9/hook";"{}"]
.qetl.webhook.post:{[target;body] .qetl.webhook.check .qetl.webhook.exchange[target;body]}

\d .
