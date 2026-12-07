/ test_webhook.q - the outbound HTTP transport's status handling (.qt.qetl.webhook, #987).
/ .
/ The network edge (hopen and the request) is not exercised: the point of the
/ file is the rule .Q.hp lacks - a response is a delivery only when its status
/ line says 2xx. Responses are written out as raw text, as a server sends them.


.qt.qetl.webhook.raw:{[code;reason;body] "HTTP/1.1 ",string[code]," ",reason,"\r\nContent-Length: ",string[count body],"\r\n\r\n",body}

.qt.qetl.webhook.test_the_status_is_read_from_the_status_line:{[t]
    .qunit.assertEquals[.qetl.webhook.status_of .qt.qetl.webhook.raw[500;"Internal Server Error";"webhook down"];500j;"a 500"];
    .qunit.assertEquals[.qetl.webhook.status_of .qt.qetl.webhook.raw[204;"No Content";""];204j;"a 204 with no body"];
    .qunit.assertEquals[.qetl.webhook.status_of "HTTP/1.0 404 Not Found\r\n\r\n";404j;"a bare response"]};

.qt.qetl.webhook.test_a_2xx_passes_and_returns_the_body:{[t]
    .qunit.assertEquals[.qetl.webhook.check .qt.qetl.webhook.raw[200;"OK";"ok"];"ok";"the body, headers stripped"];
    .qunit.assertEquals[.qetl.webhook.check .qt.qetl.webhook.raw[299;"Edge";""];"";"the top of the range, empty body"]};

.qt.qetl.webhook.test_anything_else_is_refused_naming_the_status:{[t]
    .qunit.assertThrows[.qetl.webhook.check;.qt.qetl.webhook.raw[500;"Internal Server Error";"webhook down"];"webhook: answered 500";"a 500 is not a delivery, though .Q.hp would return its body"];
    .qunit.assertThrows[.qetl.webhook.check;.qt.qetl.webhook.raw[401;"Unauthorized";"no"];"webhook: answered 401";"a 4xx"];
    .qunit.assertThrows[.qetl.webhook.check;.qt.qetl.webhook.raw[199;"Odd";""];"webhook: answered 199";"just below the range"];
    .qunit.assertThrows[.qetl.webhook.check;.qt.qetl.webhook.raw[300;"Moved";""];"webhook: answered 300";"a redirect is not followed, so not delivered"]};

.qt.qetl.webhook.test_a_response_with_no_status_line_is_refused:{[t]
    .qunit.assertThrows[.qetl.webhook.check;"webhook down";"webhook: no HTTP status line*";"a body alone"];
    .qunit.assertThrows[.qetl.webhook.check;"";"webhook: no HTTP status line*";"nothing"];
    .qunit.assertThrows[.qetl.webhook.check;4i;"webhook: no HTTP status line*";"not text at all"]};

.qt.qetl.webhook.test_the_request_carries_the_length_of_the_body:{[t]
    r:.qetl.webhook.request["hook.invalid:8080";"/t";"";"{\"a\":1}"];
    .qunit.assertEquals[first "\r\n" vs r;"POST /t HTTP/1.1";"the request line"];
    .qunit.assertEquals[0<count r ss "Content-Length: 7\r\n";1b;"Content-Length is the body's byte count"];
    .qunit.assertEquals[r like "*Host: hook.invalid:8080\r\n*";1b;"and the Host the URL named"];
    .qunit.assertEquals[(-7#r);"{\"a\":1}";"the body ends it"]};

.qt.qetl.webhook.test_the_address_is_scheme_host_and_port_only:{[t]
    / .Q.hap's scheme element already ends in "://" (#1269: it was doubled)
    .qunit.assertEquals[.qetl.webhook.address ("http://";"";"127.0.0.1:18431";"/hook");`:http://127.0.0.1:18431;"no doubled scheme, no path"];
    .qunit.assertEquals[.qetl.webhook.address ("https://";"u:p";"hook.invalid";"/t");`:https://hook.invalid;"credentials stay out of the address"]};

.qt.qetl.webhook.test_url_credentials_travel_as_a_basic_header:{[t]
    r:.qetl.webhook.request["h";"/t";"user:secret";"{}"];
    .qunit.assertEquals[0<count r ss "Authorization: Basic dXNlcjpzZWNyZXQ=\r\n";1b;"base64 of user:secret"];
    .qunit.assertEquals[.qetl.webhook.auth_header "";"";"no credentials, no header"]};

.qt.qetl.webhook.test_post_is_the_exchange_plus_the_2xx_rule:{[t]
    saved:.qetl.webhook.exchange;
    `.qetl.webhook.exchange set {[target;body] "HTTP/1.1 429 Too Many Requests\r\nRetry-After: 7\r\n\r\nslow down"};
    r:.[.qetl.webhook.post;("http://hook.invalid/t";"{}");{[e] e}];
    raw:.qetl.webhook.exchange["http://hook.invalid/t";"{}"];
    `.qetl.webhook.exchange set saved;
    .qunit.assertEquals[r;"webhook: answered 429";"post refuses what exchange returns when it is not 2xx"];
    .qunit.assertEquals[.qetl.webhook.status_of raw;429j;"while exchange hands the raw answer back to a caller that tells statuses apart"];
    .qunit.assertEquals[0<count raw ss "Retry-After: 7";1b;"headers included"]};

/ #3259: .Q.hap leaves the userinfo percent-encoded and the #fragment on the path, so a
/ password holding @ went out encoded (401), and the fragment into the request line.
.qt.qetl.webhook.test_credentials_are_decoded_and_a_fragment_is_never_sent:{[t]
    .qunit.assertEquals[.qetl.webhook.wire_parts ("http://";"bot:p%40ss";"hook.invalid:8080";"/t?x=1#frag");("/t?x=1";"bot:p@ss");"decoded, and the fragment dropped"];
    .qunit.assertEquals[.qetl.webhook.wire_parts ("http://";"";"hook.invalid";"");("/";"");"no path is the root, no credentials none"];
    .qunit.assertEquals[first .qetl.webhook.wire_parts ("http://";"";"hook.invalid";"#top");"/";"a fragment alone is the root"]};

/ #3262: PeachQ has no .Q.hap, so every webhook and alert delivery failed there; the URL is split in the tree, as KDB-X's .Q.hap splits it.
.qt.qetl.webhook.test_a_url_is_split_without_q_hap:{[t]
    f:.qetl.webhook.split_url;
    .qunit.assertEquals[f "http://u:p@hook.invalid:8080/a/b";("http://";"u:p";"hook.invalid:8080";"/a/b");"scheme, credentials, host and port, path"];
    .qunit.assertEquals[f "https://hook.invalid";("https://";"";"hook.invalid";enlist "/");"no credentials, and no path is the root"];
    .qunit.assertEquals[f "http://bot:p%40ss@h/t?x=1#frag";("http://";"bot:p%40ss";enlist "h";"/t?x=1#frag");"the query and fragment stay on the path, as written"];
    .qunit.assertEquals[f "http://a@b@h:1/x@y";("http://";enlist "a";"b@h:1";"/x@y");"the credentials end at the first @, as .Q.hap's do"];
    .qunit.assertThrows[f;"hook.invalid/a";"webhook: hook.invalid/a has no scheme*";"a URL with no scheme"];
    .qunit.assertTrue[not (string .qetl.webhook.exchange) like "*.Q.hap*";"and the exchange no longer calls .Q.hap"]};

/ #3404 COREA3-6: a query with no path ends the authority, as a "/" does; .Q.hap put it in the host and lost it.
.qt.qetl.webhook.test_a_query_with_no_path_is_kept_on_the_path:{[t]
    f:.qetl.webhook.split_url;
    .qunit.assertEquals[f "http://hook.invalid?token=abc";("http://";"";"hook.invalid";"/?token=abc");"the query is the path's"];
    .qunit.assertEquals[f "http://hook.invalid:8080?k=v";("http://";"";"hook.invalid:8080";"/?k=v");"after a port too"];
    .qunit.assertEquals[f "http://hook.invalid#x";("http://";"";"hook.invalid";"/#x");"a fragment ends the host"];
    .qunit.assertEquals[.qetl.webhook.wire_parts f "http://hook.invalid?token=abc";("/?token=abc";"");"and the request carries the token"]};
