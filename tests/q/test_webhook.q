/ test_webhook.q - the outbound HTTP transport's status handling (.qt.qetl.webhook, #987).
/ .
/ The network edge (curl's run) is not exercised: the point of the file is the
/ rule .Q.hp lacks - a response is a delivery only when its status line says
/ 2xx - and the bound on waiting for one (#3432). Responses are written out as
/ raw text, as a server sends them; the child process is a double
/ (.qt.qetl.webhook.fake_run) that answers as curl would.


.qt.qetl.webhook.raw:{[code;reason;body] "HTTP/1.1 ",string[code]," ",reason,"\r\nContent-Length: ",string[count body],"\r\n\r\n",body}

/ #3506: through an https proxy curl -i prints the proxy's CONNECT answer first; the status is the endpoint's.
.qt.qetl.webhook.test_a_proxys_connect_answer_is_not_the_endpoints:{[t]
    tunnel:"HTTP/1.1 200 Connection established\r\n\r\n";
    down:tunnel,"HTTP/1.1 500 Internal Server Error\r\nContent-Length: 12\r\n\r\nwebhook down";
    .qunit.assertEquals[.qetl.webhook.status_of down;500j;"the endpoint's 500, not the tunnel's 200"];
    .qunit.assertThrows[.qetl.webhook.check;down;"webhook: answered 500";"a 500 behind a proxy is not a delivery"];
    ok:tunnel,"HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 201 Created\r\n\r\nsent";
    .qunit.assertEquals[.qetl.webhook.check ok;"sent";"an interim answer too is skipped, and the body is the endpoint's"];
    .qunit.assertEquals[.qetl.webhook.status_of tunnel;200j;"a tunnel with nothing after it is read as it was"]};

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

/ --- the bounded child process (#3432 COREA3-5) ---------------------------
/ .
/ `h req` on an http handle blocked until the server closed: an endpoint that
/ accepted and never answered wedged the whole streaming process. Delivery now
/ runs in curl, bounded by UQF_WEBHOOK_TIMEOUT_MS.

.qt.qetl.webhook.test_the_config_bounds_connecting_and_answering:{[t]
    c:.qetl.webhook.curl_config["http://hook.invalid:8080/t";"";"/d/body";"/d/out";2500];
    .qunit.assertTrue[all ("connect-timeout = 2.500";"max-time = 2.500") in c;"both bounds, in seconds, from the milliseconds given"];
    .qunit.assertTrue[all ("url = \"http://hook.invalid:8080/t\"";"request = \"POST\"";"data-binary = \"@/d/body\"";"output = \"/d/out\"") in c;
        "the URL, a POST of the body file, the response to its file"];
    .qunit.assertTrue[all ("header = \"Content-Type: application/json\"";"header = \"Expect:\"") in c;"JSON, and no 100-continue round trip"]};

.qt.qetl.webhook.test_url_credentials_travel_as_a_basic_header:{[t]
    c:.qetl.webhook.curl_config["http://h/t";.qetl.webhook.auth_header "user:secret";"/d/body";"/d/out";1000];
    .qunit.assertTrue[any c~\:"header = \"Authorization: Basic dXNlcjpzZWNyZXQ=\"";"base64 of user:secret, in the config"];
    .qunit.assertEquals[.qetl.webhook.auth_header "";"";"no credentials, no header"]};

.qt.qetl.webhook.test_a_line_break_in_a_config_value_is_refused:{[t]
    .qunit.assertThrows[.qetl.webhook.quoted;"http://h/t\nheader = x";"webhook: a URL or header holds a line break*";"it would start another curl option"];
    .qunit.assertEquals[.qetl.webhook.quoted "a\"b\\c";"\"a\\\"b\\\\c\"";"a quote and a backslash are escaped"]};

.qt.qetl.webhook.test_the_bound_is_a_setting_with_a_default:{[t]
    / the layers are global: put back what the suite before this one left
    kept:(.qetl.cfg.override_values;.qetl.cfg.yaml_values;.qetl.cfg.default_values);
    .qetl.cfg.set_layers[()!();()!();()!()];
    .qunit.assertEquals[.qetl.webhook.timeout_ms[];10000;"unset: ten seconds"];
    .qetl.cfg.set_layers[()!();()!();(enlist `webhook_timeout_ms)!enlist "2500"];
    .qunit.assertEquals[.qetl.webhook.timeout_ms[];2500;"UQF_WEBHOOK_TIMEOUT_MS sets it"];
    .qetl.cfg.set_layers[()!();()!();(enlist `webhook_timeout_ms)!enlist "0"];
    .qunit.assertThrows[{.qetl.webhook.timeout_ms[]};::;"webhook: UQF_WEBHOOK_TIMEOUT_MS must be a positive whole number of milliseconds, got 0";"no bound at all is refused"];
    .qetl.cfg.set_layers . kept};

.qt.qetl.webhook.test_a_timeout_is_refused_naming_the_bound:{[t]
    .qunit.assertThrows[.qetl.webhook.outcome[28;"";"Operation timed out";"hook.invalid"];2500;
        "webhook: hook.invalid gave no answer within 2500 ms (UQF_WEBHOOK_TIMEOUT_MS) - delivery abandoned";"curl's exit 28"];
    .qunit.assertThrows[.qetl.webhook.outcome[7;"";"Failed to connect";"hook.invalid"];2500;
        "webhook: delivery to hook.invalid failed (curl exit 7): Failed to connect";"any other failure, with curl's own words"];
    .qunit.assertEquals[.qetl.webhook.outcome[0;"HTTP/1.1 204 No Content\r\n\r\n";"";"h";1];"HTTP/1.1 204 No Content\r\n\r\n";"exit 0 is the raw response"]};

/ A double for curl: every command is kept; a curl run writes `answer` where the
/ config's output names and prints `code`, as curl's `; echo $?` would.
.qt.qetl.webhook.fake_run:{[code;answer;cmd]
    .qt.qetl.webhook.seen,:enlist cmd;
    if[not cmd like "curl *"; :system cmd];
    cfg:read0 hsym `$-1_last " -K '" vs first " 2>" vs cmd;
    out:-1_10_first cfg where cfg like "output = *";
    if[count answer; (hsym `$out) 0: enlist answer];
    enlist string code}

.qt.qetl.webhook.exchange_with:{[code;answer;url]
    saved:.qetl.webhook.run;
    .qt.qetl.webhook.seen:();
    .qetl.webhook.run:.qt.qetl.webhook.fake_run[code;answer];
    r:.[.qetl.webhook.exchange;(url;"{}");{[e] (`refused;e)}];
    .qetl.webhook.run:saved;
    r}

.qt.qetl.webhook.test_an_exchange_runs_curl_and_leaves_nothing_behind:{[t]
    r:.qt.qetl.webhook.exchange_with[0;"HTTP/1.1 202 Accepted";"http://user:secret@hook.invalid/t"];
    .qunit.assertTrue[r like "HTTP/1.1 202 Accepted*";"the raw answer curl wrote"];
    cmds:.qt.qetl.webhook.seen;
    .qunit.assertTrue[not any cmds like "*secret*";"no credential on any command line"];
    d:first system "dirname ",.qt.qetl.webhook.dir_of cmds;
    .qunit.assertTrue[()~key hsym `$d;"the private directory is removed"]};

.qt.qetl.webhook.test_an_exchange_that_times_out_is_refused_and_cleaned_up:{[t]
    r:.qt.qetl.webhook.exchange_with[28;"";"http://hook.invalid/t"];
    .qunit.assertEquals[r;(`refused;"webhook: hook.invalid gave no answer within 10000 ms (UQF_WEBHOOK_TIMEOUT_MS) - delivery abandoned");"refused, naming the bound"];
    d:first system "dirname ",.qt.qetl.webhook.dir_of .qt.qetl.webhook.seen;
    .qunit.assertTrue[()~key hsym `$d;"and the private directory removed all the same"]};

/ An endpoint answering with a huge body was read whole into the heap: what curl wrote is
/ read back no further than max_response_bytes, and a delivered 2xx with a big body is a success.
.qt.qetl.webhook.test_a_response_is_bounded:{[t]
    c:.qetl.webhook.curl_config["http://h/t";"";"/d/body";"/d/out";1000];
    .qunit.assertFalse[any c like\:"max-filesize*";"curl is not stopped part way: the post has already gone"];
    ok:"HTTP/1.1 200 OK\r\n\r\n",(2*.qetl.webhook.max_response_bytes)#"x";
    .qunit.assertEquals[10#.qt.qetl.webhook.exchange_with[0;ok;"http://hook.invalid/t"];"HTTP/1.1 2";"a big 2xx is read, status first"];
    big:"HTTP/1.1 500 Internal Server Error\r\n\r\n",(2*.qetl.webhook.max_response_bytes)#"x";
    r:.qt.qetl.webhook.exchange_with[0;big;"http://hook.invalid/t"];
    .qunit.assertEquals[count r;.qetl.webhook.max_response_bytes;"what curl wrote is read back no further than the bound"]};

.qt.qetl.webhook.test_the_child_process_seam_runs_a_command:{[t]
    .qunit.assertEquals[.qetl.webhook.run "echo 0";enlist enlist "0";"its output lines, as curl's exit status is read"]};

/ The config file a run's curl command named.
.qt.qetl.webhook.dir_of:{[cmds] c:first cmds where cmds like "curl *"; -1_last " -K '" vs first " 2>" vs c}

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
    .qunit.assertThrows[f;"hook.invalid/a";"webhook: the URL has no scheme - write http:// or https://";"a URL with no scheme, not quoted: it may be a credential"];
    .qunit.assertTrue[not (string .qetl.webhook.exchange) like "*.Q.hap*";"and the exchange no longer calls .Q.hap"]};

/ #3404 COREA3-6: a query with no path ends the authority, as a "/" does; .Q.hap put it in the host and lost it.
.qt.qetl.webhook.test_a_query_with_no_path_is_kept_on_the_path:{[t]
    f:.qetl.webhook.split_url;
    .qunit.assertEquals[f "http://hook.invalid?token=abc";("http://";"";"hook.invalid";"/?token=abc");"the query is the path's"];
    .qunit.assertEquals[f "http://hook.invalid:8080?k=v";("http://";"";"hook.invalid:8080";"/?k=v");"after a port too"];
    .qunit.assertEquals[f "http://hook.invalid#x";("http://";"";"hook.invalid";"/#x");"a fragment ends the host"];
    .qunit.assertEquals[.qetl.webhook.wire_parts f "http://hook.invalid?token=abc";("/?token=abc";"");"and the request carries the token"]};

/ hunt 1224 #8, #9: custom details lost digits under \P 7, and .j.j wrote a float infinity as the bare token inf.
.qt.qetl.webhook.test_json_keeps_the_digits_and_writes_an_infinity_as_text:{[t]
    was:system "P";
    system "P 7";
    j:.qetl.webhook.json `a`b`c`d!(123456789.25;0w;(1;-0w);`x`y!(0w;1.5));
    p:system "P";
    system "P ",string was;
    .qunit.assertTrue[p=7;"the process's precision is put back"];
    .qunit.assertEquals[.j.k j;`a`b`c`d!(123456789.25;"inf";(1f;"-inf");`x`y!("inf";1.5));"digits kept, infinity as text, at any depth"];
    .qunit.assertEquals[.qetl.webhook.finite 1 2f;1 2f;"a finite vector is untouched"];
    .qunit.assertEquals[.qetl.webhook.finite 1 0w;(1f;"inf");"a vector with an infinity is a list"]};

/ hunt 1225 #11: .j.j writes a symbol's bytes as they are, and an endpoint refuses a body that is not UTF-8.
.qt.qetl.webhook.test_a_symbol_that_is_not_utf8_goes_out_as_valid_text:{[t]
    had:`uqf_utf8 in key `.lg;
    was:$[had; .lg.uqf_utf8; ::];
    text:read0 `:scripts/torqconfig/settings/default.q;
    i:first where text like "uqf_utf8:*";
    `.lg.uqf_utf8 set value "\n" sv {[x] x til 1+first where x like "    o}"} (enlist (count "uqf_utf8:")_text i),(1+i)_text;
    j:.qetl.webhook.json `a`b`c`d!(`$"caf\351";("x\377";1 0w);`$("\351";"ok");`$"caf\303\251");
    k:.qetl.log.utf8 `EURUSD;
    s:.qpipe.job.alert_sink.payload `severity`sym`book`product`metric`observed`cap!(`hard;`$"EU\351";`b;`spot;`net;1f;2f);
    $[had; `.lg.uqf_utf8 set was; ![`.lg;();0b;enlist `uqf_utf8]];
    .qunit.assertEquals[.j.k j;`a`b`c`d!("caf\357\277\275";("x\357\277\275";(1f;"inf"));("\357\277\275";"ok");"caf\303\251");"each bad byte is U+FFFD, at any depth; valid text is kept"];
    .qunit.assertEquals[k;`EURUSD;"a symbol stays a symbol"];
    .qunit.assertTrue[not any "\351" in s;"and an alert's text and breach alike"]};
