/ webhook.q - the one outbound HTTP transport under src/etl/ (#987, #988).
/ .
/ WHY IT EXISTS. .Q.hp returns the BODY of a non-2xx answer instead of
/ signalling, so a webhook answering 500 "webhook down" looked delivered and
/ the breach was dropped. This file sends the request over a handle and reads
/ the status line, so only a 2xx is a delivery. A job declares what goes out
/ and to whom; it never calls .Q.hp/.Q.hg/.Q.hmb itself, and
/ scripts/gates/check.py etl-layering refuses it (this file is the exception).
/ .
/ WHAT THIS RELIES ON (checked against the issue's run on KDB-X, not against
/ q.k, which is not shipped here): hopen on a `:http://host[:port]` or
/ `:https://host` address gives a handle on which a request string returns the
/ whole raw response, status line and headers included. The URL is split here
/ (.qetl.webhook.split_url) into (scheme://; user:password; host[:port]; path),
/ the shape KDB-X's .Q.hap gives, because PeachQ has no .Q.hap (#3262). The
/ status parsing below is pure and tested without a network.
/ .
/ Retry and dead-letter policy stays with the caller (alert_sink): this is
/ the transport only, and a second sink reuses it rather than copying it.

\d .

/ The HTTP status of a raw response.
/ @param raw the response text, from the status line on
/ @return the status code as a long
/ @throws error when the text does not begin with an HTTP status line
/ @eg .qetl.webhook.status_of "HTTP/1.1 500 Internal Server Error\r\n\r\nwebhook down"
.qetl.webhook.status_of:{[raw]
    if[not 10h=type raw; '"webhook: no HTTP status line in the response"];
    line:first "\r\n" vs raw;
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
/ @throws error when the URL has no scheme (KDB-X's .Q.hap signals 'domain)
/ @eg .qetl.webhook.split_url "http://u:p@hook.invalid:8080/a/b"  ->  ("http://";"u:p";"hook.invalid:8080";"/a/b")
/ @eg .qetl.webhook.split_url "http://hook.invalid?token=x"  ->  ("http://";"";"hook.invalid";"/?token=x")
.qetl.webhook.split_url:{[url]
    i:first url ss "://";
    if[null i; '"webhook: ",url," has no scheme - write http:// or https://"];
    rest:(i+3)_url;
    auth:(min rest?"/?#")#rest;
    path:(count auth)_rest;
    if[not "/"=first path; path:"/",path];
    k:auth?"@";
    $[k=count auth; ((i+3)#url;"";auth;path); ((i+3)#url;k#auth;(k+1)_auth;path)]}

/ The handle address for a split URL. split_url's first element already carries
/ the separator ("http://"), and hopen on it names host[:port] only: no
/ credentials, no path (#1269).
/ @param u the split_url result: (scheme://; user:password; host[:port]; path)
/ @return a `:http://host[:port] symbol
/ @eg .qetl.webhook.address ("http://";"";"hook.invalid:8080";"/t")
.qetl.webhook.address:{[u] `$":",u[0],u 2}

/ The Authorization header for URL credentials, or nothing without them.
/ ("c"$ keeps PeachQ's .Q.btoa, which is not a plain string there, concatenable.)
/ @param cred the user:password text from the URL, "" when there is none
/ @return the header line with its CRLF, or ""
/ @eg .qetl.webhook.auth_header "user:secret"
.qetl.webhook.auth_header:{[cred] $[count cred; "Authorization: Basic ",("c"$.Q.btoa cred),"\r\n"; ""]}

/ The HTTP request text for a JSON POST. Connection: close, so one request
/ is one handle.
/ @param host host[:port]
/ @param path the request path, from the slash
/ @param cred the user:password text from the URL, "" when there is none
/ @param body the JSON text
/ @return the request as a string
/ @eg .qetl.webhook.request["hook.invalid";"/t";"";"{}"]
.qetl.webhook.request:{[host;path;cred;body]
    "POST ",path," HTTP/1.1\r\nHost: ",host,"\r\n",.qetl.webhook.auth_header[cred],"Content-Type: application/json\r\nContent-Length: ",
    string[count body],"\r\nConnection: close\r\n\r\n",body}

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

/ POST JSON and return the raw response, whatever its status. For a caller
/ that must tell one non-2xx from another (PagerDuty: 429 and 5xx retry, 400
/ never succeeds) or read a header such as Retry-After; `post` is this plus
/ the 2xx rule.
/ @param target the URL, as a string or a `:http://... symbol
/ @param body the JSON text
/ @return the raw response text, status line and headers included
/ @throws error on a connection failure
/ @eg .qetl.webhook.exchange["http://localhost:9/hook";"{}"]
.qetl.webhook.exchange:{[target;body]
    url:$[-11h=type target; 1_string target; target];
    u:.qetl.webhook.split_url url;
    w:.qetl.webhook.wire_parts u;
    h:hopen .qetl.webhook.address u;
    res:.[{[h;req] (1b;h req)}; (h;.qetl.webhook.request[u 2;w 0;w 1;body]); {[e] (0b;e)}];
    hclose h;
    if[not first res; 'last res];
    last res}

/ POST JSON and require a 2xx answer. The seam alert_sink's `post` calls.
/ @param target the URL, as a string or a `:http://... symbol
/ @param body the JSON text
/ @return the response body
/ @throws error on a connection failure, or when the status is not 2xx
/ @eg .qetl.webhook.post["http://localhost:9/hook";"{}"]
.qetl.webhook.post:{[target;body] .qetl.webhook.check .qetl.webhook.exchange[target;body]}

\d .
