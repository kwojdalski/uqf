/ source_credentials.q - credentials, and the sources.csv settings that say what a source connects to.
/ .
/ Part of the external-source contract (.qetl.source): one namespace spread over
/ several files, loaded in order by src/etl/init.q after source_contract.q, which
/ carries the design record. Public names are unchanged by the split (#970).

\d .

/ ---------------------------------------------------------- CREDENTIALS

/ What every source'"'"'s credential variable starts with; uqs reads it from the
/ generated python facts (#1368).
.qetl.source.credential_prefix:"UQF_SOURCE_CRED_"

/ What fixture_version appends to a release, so a fixture'"'"'s coverage is never
/ mistaken for a live run'"'"'s. uqs strips it again from the ledger (#1368).
.qetl.source.fixture_tag:"~fixture"

/ The environment variable holding a source's credential.
/ .
/ Mechanical from the source name, so an operator can guess it. Deliberately
/ a separate prefix from .qetl.cfg's UQF_: a credential is not configuration,
/ and keeping the namespaces apart means a credential can never arrive
/ through the YAML or overrides layer by accident.
.qetl.source.credential_var:{[source] .qetl.source.credential_prefix,upper string source}

/ --------------------------------------------------- CONFIGURED SETTINGS
/ .
/ What a source connects to, from a CSV rather than a per-source variable
/ (#718). One row per source: its transport, the setting that transport's
/ `open` takes - an HDB path, a host:port, an ODBC connection template - and,
/ when that setting needs a secret, the NAME of the environment variable
/ holding it. The secret itself never enters the file: a `{secret}` in the
/ setting is replaced by that variable's value when the source connects, and
/ an inline password is refused when the file is read.
/ .
/ WHICH FILE is not this file's business. The core only reads the one it is
/ handed: inside TorQ, .qtorq.load_source_settings picks it from TorQ's own
/ config layers (scripts/processes/torq_pipeline.q), and a plain q process
/ that loads none simply has no settings - every source then runs exactly as
/ before, on UQF_SOURCE_CRED_<SOURCE> or its fixture.
/ .
/ PRECEDENCE. UQF_SOURCE_CRED_<SOURCE>, when set, wins over a row: it is the
/ explicit per-run override for CI, Airflow and containers. A row that is
/ there but wrong - a stub, a transport the source does not declare, a
/ secret variable that is unset - FAILS the run. It never falls back to the
/ fixture: a configured source that cannot connect is an outage, and the
/ fixture would turn it into synthetic data that coverage records as real.

/ The columns of a settings file, in order. Exactly these: an extra column is
/ refused, because a `password` column is the obvious way to get it wrong.
.qetl.source.settings_cols:`source`transport`setting`secret_env

/ The loaded settings, one row per source, with the file each came from.
.qetl.source.settings:([source:`symbol$()] transport:`symbol$(); setting:(); secret_env:`symbol$(); origin:())

/ The environment variables a setting may name as ${VAR}: runtime-derived
/ directories, set by whoever loads the file. Empty until then.
.qetl.source.settings_path_vars:`symbol$()

/ What `uqs config sources stub` writes for a source nobody has configured
/ yet. Refused when the source connects, so a stub cannot pass for a setting.
/ Built rather than spelled: test_no_scaffold_left.py fails on the marker
/ anywhere under src/, and this is the one place that must hold it.
.qetl.source.settings_stub:upper "scaffolded"

/ Where a setting takes its secret.
.qetl.source.secret_placeholder:"{secret}"

/ Keys of a key=value setting whose value is a secret, lowercased. The one
/ list: the live check redacts these same keys, so a key refused inline here
/ is also masked in its diagnostics (#2334 - two lists, each missing a key
/ the other had).
.qetl.source.secret_keys:("pwd";"password";"passwd";"secret";"token";"apikey";"api_key";"accesskey";"access_key";"key")

/ Keys that hold a file path although they name a key: the path is not the secret,
/ and refusing it inline made a TLS client key unconfigurable.
.qetl.source.path_keys:("sslkey";"ssl_key";"keyfile";"key_file")

/ Is a setting's key a secret one - does it hold any of secret_keys anywhere,
/ ignoring case? Not only an exact match: drivers name their secrets
/ Auth_AccessToken, client_secret or PRIV_KEY_FILE_PWD, and an exact match let
/ each one reach a diagnostic unmasked. Masking a value that was not secret
/ costs a less specific message; missing one leaks it.
/ @param k the key, a string
/ @return 1b when its value is to be treated as a secret
/ @eg .qetl.source.is_secret_key "Auth_AccessToken"  ->  1b
/ @eg .qetl.source.is_secret_key "Server"  ->  0b
.qetl.source.is_secret_key:{[k] $[(lower k) in .qetl.source.path_keys; 0b; any lower[k] like/: {"*",x,"*"} each .qetl.source.secret_keys]}

/ ------------------------------------------------------------- REDACTION
/ Masking a credential's secrets in a diagnostic: the live check's and the
/ bounded worker's connect error alike (#840, #3196). Here, beside the list of
/ secret keys, rather than in live_check.q, which the worker cannot call
/ without joining a dependency cycle.

/ Private: a credential cut at every ";" outside ODBC {} quoting. A value
/ that opens with { runs to its closing }: inside it ";" is data and "}}" an
/ escaped "}" (#1270 - cut at every ";", a quoted password leaked its tail).
/ @private
.qetl.source.cred_parts:{[cred]
    r:(); cur:""; quoted:0b; i:0;
    while[i<count cred;
        c:cred i;
        $[quoted;
            [cur,:c; if[c="}"; $["}"=cred i+1; [cur,:"}"; i+:1]; quoted:0b]]];
          c=";"; [r,:enlist cur; cur:""];
          [if[(c="{") and "="=last trim cur; quoted:1b]; cur,:c]];
        i+:1];
    r,enlist cur}

/ Private: a value as the driver reads it - an ODBC {}-quoted one without its
/ braces and with "}}" read as "}"; any other value as it is.
/ @private
.qetl.source.cred_unquote:{[v]
    if[not "{"~first v; :v];
    v:1_v;
    if["}"~last v; v:-1_v];
    ssr[v;"}}";"}"]}

/ Private: a credential's `key=value` parts as lower-case key symbol -> value.
/ Symbols, not strings: a dictionary looked up with a string indexes it by
/ each character.
/ @private
.qetl.source.cred_settings:{[cred]
    parts:{x where 0<count each x} .qetl.source.cred_parts[cred];
    parts:parts where "=" in/: parts;
    (`$lower {trim (x?"=")#x} each parts)!{.qetl.source.cred_unquote[trim (1+x?"=")_x]} each parts}

/ Private: `s` as an ssr search string that matches only itself. ssr reads
/ [ ? * as pattern syntax, so a password Xk[9]q!7 searched as it is matches
/ Xk9q!7 and never its own text (#1270); each is bracketed to stand for itself.
/ @private
.qetl.source.ssr_literal:{[s] raze {$[x in "[?*"; "[",x,"]"; enlist x]} each s}

/ Mask every secret value in the credential wherever `text` repeats it. The
/ rest stays: a host, a path or a user name is what makes the message
/ actionable, and is not a secret.
/ @param text a diagnostic
/ @param cred the credential, "" when none was read
/ @return the text, safe to print or log
/ @eg .qetl.source.redact["login failed for DRIVER=x;PWD=hunter2";"DRIVER=x;PWD=hunter2"]  ->  "login failed for DRIVER=x;PWD=<redacted>"
.qetl.source.redact:{[text;cred]
    if[0=count cred; :text];
    s:.qetl.source.cred_settings[cred];
    / any key holding a secret name, not only one spelled exactly as it is
    secrets:value[s] where .qetl.source.is_secret_key each string key s;
    / a quoted secret also as it was written, }} and all
    secrets,:{ssr[x;"}";"}}"]} each secrets;
    / an ipc credential host:port:user:password: the password is everything after the third
    / colon, since q accepts one that holds colons - not the last segment, which left its
    / start in the message (#2330). An ODBC string can hold colons too (SERVER=tcp:h:1433),
    / but its first segment carries an "=", which no ipc host does.
    url:0<count cred ss "://";
    if[(not url) and (3<=sum cred=":") and not "=" in (cred?":")#cred; secrets,:enlist (1+(where cred=":") 2)_cred];
    / a URL's //user:password@, as stack/redact.py masks it (#3389)
    if[url;
        a:(3+first cred ss "://")_cred;
        a:(a?"/")#a;
        i:last where a="@";   / the last "@": a password may hold one
        j:a?":";
        if[(not null i) and j<i; secrets,:enlist (j+1)_i#a]];
    hide:distinct secrets where 0<count each secrets;
    / longest first, so one secret inside another is masked whole
    hide:hide idesc count each hide;
    {ssr[x;.qetl.source.ssr_literal[y];"<redacted>"]}/[text;hide]}

/ Does a setting carry a secret inline? A key=value pair (an ODBC string)
/ whose key holds a secret name (is_secret_key, the rule redaction masks by:
/ client_secret and PRIV_KEY_FILE_PWD too, #3244) and whose value is not
/ {secret}, or an IPC host:port:user:password whose password is not.
/ @param tr the row's transport
/ @param setting the row's setting
/ @return 1b when the setting holds a secret it should be referencing
/ @eg .qetl.source.inline_secret[`odbc;"DRIVER=x;PWD=hunter2"]  ->  1b
/ @eg .qetl.source.inline_secret[`odbc;"DRIVER=x;PWD={secret}"]  ->  0b
/ @eg .qetl.source.inline_secret[`ipc;"db1:5010:svc:hunter2"]  ->  1b
/ @eg .qetl.source.inline_secret[`odbc;"DRIVER=x;client_secret=hunter2"]  ->  1b
.qetl.source.inline_secret:{[tr;setting]
    pairs:{x where "="in/:x} ";" vs setting;
    ks:{lower trim (x?"=")#x} each pairs;
    vals:{trim (1+x?"=")_x} each pairs;
    kv:any (.qetl.source.is_secret_key each ks) and not vals~\:.qetl.source.secret_placeholder;
    parts:":" vs setting;
    ipc:(`ipc~tr) and (4<=count parts) and not .qetl.source.secret_placeholder~last parts;
    kv or ipc}

/ Private: does a settings line hold text after a quoted field's closing
/ quote, or a quote it never closes? The two interpreters read such a field
/ differently - KDB-X keeps the quote and what follows in the value, PeachQ
/ drops the quote - and uqs refuses it (#3305), so it is refused here too.
/ A quote inside an unquoted field is data, as it is to both.
/ @param line one line of the file
/ @return 1b when the line is malformed so
/ @private
.qetl.source.after_quote:{[line]
    / 0 a field's start, 1 an unquoted field, 2 inside quotes, 3 just after a quote in them
    st:0; i:0;
    while[i<count line;
        ch:line i;
        st:$[st=0; $[ch="\""; 2; ch=","; 0; 1];
             st=1; $[ch=","; 0; 1];
             st=2; $[ch="\""; 3; 2];
             $[ch="\""; 2; ch=","; 0; -1]];
        if[st<0; :1b];
        i+:1];
    st=2}

/ Read a settings file into the shape of `settings`, or refuse naming the
/ file, the line and what is wrong with it. Reads only: nothing is loaded.
/ @param path the file, as a symbol (hsym or not) or a string
/ @return a table keyed on source, one row per line of the file
/ @throws error on a missing header column, an extra one, a row missing its
/   source, transport or setting, an unknown transport, a duplicated source,
/   a secret written inline, or text after a quoted field's closing quote
.qetl.source.read_settings:{[path]
    p:hsym $[10h=type path; `$path; path];
    src_file:1_string p;
    who:"source settings ",src_file;
    if[()~key p; 'who,": no such file"];
    raw:.qetl.source.unbom read0 p;
    / Blank lines are skipped, but every message names the row's line IN THE
    / FILE: numbering what was kept put each row after a blank line one line
    / early, so an error pointed at the blank line itself (#803).
    keep:where 0<count each trim each raw;
    lines:raw keep;
    if[0=count lines; 'who,": empty - it needs a header, ",", " sv string .qetl.source.settings_cols];
    hdr:`$trim each "," vs first lines;
    if[count missing:.qetl.source.settings_cols except hdr; 'who,": its header lacks ",", " sv string missing];
    if[count extra:hdr except .qetl.source.settings_cols;
        'who,": ",(", " sv string extra)," is not a column. A secret goes in an environment variable named by secret_env"];
    if[not hdr~.qetl.source.settings_cols; 'who,": its columns must be in the order ",", " sv string .qetl.source.settings_cols];
    line_no:1+1_keep;
    if[count bad:where .qetl.source.after_quote each 1_lines;
        'who,": line ",(string line_no first bad)," has text after a quoted field's closing quote"];
    / Every field as text, then trimmed, so " ipc" is ipc - as uqs reads it.
    t:$[1=count lines; flip .qetl.source.settings_cols!(`symbol$();`symbol$();();`symbol$());
        [cells:("****";",") 0: 1 _ lines;
         flip .qetl.source.settings_cols!(`$trim each cells 0;`$trim each cells 1;trim each cells 2;`$trim each cells 3)]];
    t:update origin:(count t)#enlist src_file from t;
    if[count bad:where (null t`source) or (null t`transport) or 0=count each t`setting;
        'who,": line ",(string line_no first bad)," needs a source, a transport and a setting"];
    if[count bad:where not (t`transport) in .qetl.source.transports[];
        'who,": line ",(string line_no first bad),"'s transport ",(string t[`transport] first bad),
         " is not one of ",", " sv string .qetl.source.transports[]];
    if[count dup:where 1<count each group t`source;
        'who,": ",(string first dup)," has more than one row - lines ",", " sv string line_no (group t`source) first dup];
    if[count bad:where .qetl.source.inline_secret'[t`transport;t`setting];
        'who,": line ",(string line_no first bad)," holds a secret inline - write {secret} and name its variable in secret_env"];
    `source xkey t}

/ Load a settings file, replacing whatever was loaded before.
/ @param path the file, as read_settings takes it
/ @param path_vars the environment variables a setting may use as ${VAR}
/ @return how many sources it configures
/ @throws whatever read_settings throws
.qetl.source.load_settings:{[path;path_vars]
    t:.qetl.source.read_settings[path];
    `.qetl.source.settings set t;
    `.qetl.source.settings_path_vars set (),path_vars;
    .[{.qetl.log.ch.dbg[x;y;z]};(`source;"settings loaded";`file`sources!(first exec origin from 0!t;count t));::];
    count t}

/ Forget every loaded setting, so sources fall back to the environment and
/ their fixtures. For tests and for a process that reloads.
.qetl.source.clear_settings:{[]
    `.qetl.source.settings set 0#.qetl.source.settings;
    `.qetl.source.settings_path_vars set `symbol$();}

/ The sources the loaded settings configure.
.qetl.source.configured:{[] exec source from 0!.qetl.source.settings}

/ The shared credential a source takes when it has none of its own (its
/ declared shared_credential), ` for none or for a name no source is defined under.
/ @param source a source name
/ @return a symbol
/ @eg .qetl.source.shared_of `no_such_source  ->  `
.qetl.source.shared_of:{[source] $[source in .qetl.source.defined[]; (.qetl.source.def source)`shared_credential; `]}

/ Where a source's credential would come from now: `env when its variable is
/ set, `settings when a loaded row configures it; failing both, when it
/ declares a shared_credential, `shared_env when the shared name's variable is
/ set and `shared_settings when a row configures the shared name; `none
/ otherwise. Never the value. A source's own setting always wins over the
/ shared one, so one source can be pointed elsewhere.
/ @param source a source name
/ @return `env, `settings, `shared_env, `shared_settings or `none
/ @eg .qetl.source.credential_origin `no_such_source  ->  `none
.qetl.source.credential_origin:{[source]
    sh:.qetl.source.shared_of source;
    $[0<count getenv `$.qetl.source.credential_var[source]; `env;
      source in .qetl.source.configured[]; `settings;
      null sh; `none;
      0<count getenv `$.qetl.source.credential_var[sh]; `shared_env;
      sh in .qetl.source.configured[]; `shared_settings;
      `none]}

/ The name a source's credential is read under: its own, or its shared_credential's when that is where
/ credential_origin finds it.
/ @param source a source name
/ @return a symbol: the source, or the shared name
/ @eg .qetl.source.credential_key `no_such_source  ->  `no_such_source
.qetl.source.credential_key:{[source]
    $[(.qetl.source.credential_origin source) in `shared_env`shared_settings; .qetl.source.shared_of source; source]}

/ The transport a source runs over in this deployment (#3488). A source declares the transports its
/ query runs over (`transports`, its declared `transport` among them); its credential picks one: a
/ sources.csv row by its transport column, and a credential variable by its form - a filesystem path
/ is `local, anything else the declared transport - when the source runs over `local and another.
/ Without a credential it is the declared transport. Every runtime choice of a transport goes through
/ here: connect, preflight, the live check and its metadata read.
/ @param source a registered source
/ @return the transport, a symbol
/ @throws error when a row names a transport the source does not run over
/ @eg .qetl.source.transport_of `demo_deals  ->  `ipc
.qetl.source.transport_of:{[source]
    d:.qetl.source.def source;
    ts:d`transports;
    o:.qetl.source.credential_origin source;
    if[o in `settings`shared_settings;
        r:.qetl.source.settings k:.qetl.source.credential_key source;
        if[not r[`transport] in ts;
            '"source ",string[source],$[k~source; ""; " (shared ",string[k],")"]," in ",r[`origin]," says transport ",
             string[r`transport],", but the source runs over ",", " sv string ts];
        :r`transport];
    if[(o in `env`shared_env) and (`local in ts) and 1<count ts;
        :$[.qetl.source.is_path getenv `$.qetl.source.credential_var .qetl.source.credential_key source;
            `local; first ts except `local]];
    d`transport}

/ Replace each ${VAR} in a setting with that variable's value, when VAR is
/ one of settings_path_vars and is set; refuse any other.
/ @param who the prefix for an error
/ @param txt the setting
/ @return the setting with every ${VAR} expanded
.qetl.source.expand_path_vars:{[who;txt]
    while[0<count hits:txt ss "${";
        b:first hits;
        e:b+(b _ txt)?"}";
        if[e>=count txt; 'who,": an unclosed ${ in its setting"];
        nm:`$(b+2)_e#txt;
        if[not nm in .qetl.source.settings_path_vars;
            'who,": ${",(string nm),"} is not a path it may use - only ",", " sv string .qetl.source.settings_path_vars];
        v:getenv nm;
        if[0=count v; 'who,": ${",(string nm),"} is not set in this process"];
        / Each pass rescans from the start, so a value holding ${ - itself, or
        / a variable naming it back - never finished (#2306). Refused instead:
        / every ${ expanded removes one and adds none, so the loop ends.
        if[0<count v ss "${"; 'who,": ${",(string nm),"}'s value holds a ${ of its own - a path variable must be a path, not name another"];
        txt:(b#txt),v,(e+1)_txt];
    txt}

/ A configured source's setting, ready for its transport's `open`: ${VAR}s
/ expanded and {secret} replaced from secret_env. The row is the source's own,
/ or its shared_credential's (credential_key). Refuses a stub, a transport the
/ source does not run over (transport_of), and a secret that is not there.
/ @param source a source the loaded settings configure, itself or through its shared credential
/ @return the setting, as a string - which may now hold a secret, so never log it
/ @throws error naming the source, what is wrong, and the file it came from
.qetl.source.resolve_setting:{[source]
    k:.qetl.source.credential_key source;
    r:.qetl.source.settings k;
    who:"source ",(string source),$[k~source; ""; " (shared ",string[k],")"]," in ",r`origin;
    if[.qetl.source.settings_stub~r`setting; 'who," is still the scaffold's stub - write its setting, or delete the row to run on the fixture"];
    tr:.qetl.source.transport_of source;
    txt:.qetl.source.expand_path_vars[who;r`setting];
    uses:0<count txt ss .qetl.source.secret_placeholder;
    if[uses and null r`secret_env; 'who,": its setting has {secret}, but secret_env names no variable"];
    if[(not uses) and not null r`secret_env; 'who,": secret_env is set, but its setting has no {secret} to put it in"];
    if[not uses; :.qetl.source.require_form[source;txt]];
    v:getenv r`secret_env;
    if[0=count v; 'who,": its secret_env, ",(string r`secret_env),", is not set"];
    / An ODBC secret holding ; { or } goes in as a braced value, } doubled.
    / Raw, PWD=fake;Encrypt=no became a password and a setting (#2336).
    if[(`odbc~tr) and any v in ";{}"; v:"{",ssr[v;"}";"}}"],"}"];
    .qetl.source.require_form[source;ssr[txt;.qetl.source.secret_placeholder;v]]}

/ Refuse a credential of the wrong form for its source's transport, before a
/ driver sees it. A transport may declare `accepts` (.qetl.source.transport_accepts):
/ a function of the credential returning "" when its form is acceptable, else what
/ it looks like. An ODBC source handed a directory used to reach the driver, which
/ answered with a misleading DSN error. The value is never in the message - it may
/ be a secret - only the source, the transport and what the value looks like.
/ @param source a registered source
/ @param cred the credential as it will be handed to the transport, a string
/ @return cred
/ @throws error naming the source, what the credential looks like and what the transport expects
/ @eg .qetl.source.require_form[`demo_deals;"localhost:5010"]  ->  "localhost:5010"
.qetl.source.require_form:{[source;cred]
    tr:.qetl.source.transport_of source;
    seen:$[tr in key .qetl.source.transport_accepts; .qetl.source.transport_accepts[tr] cred; ""];
    if[count seen;
        want:(.qetl.source.transport_def[tr])`expects;
        'string[source]," credential is ",seen,", but transport ",string[tr]," expects ",want,
         "; a path suits transport local - declare the source with transport local to read an HDB directory"];
    cred}

/ Read a source's credential, or refuse.
/ .
/ UQF_SOURCE_CRED_<SOURCE> first, then a loaded settings row (see
/ CONFIGURED SETTINGS above). Nothing secret is ever read from a file: a row
/ only names the environment variable a secret is in. The error names both
/ ways to configure the source, since that is all the operator needs.
/ @throws error when neither configures the source, or its row is wrong
/ `env_var`, not `var`: var is a q BUILTIN (variance), so assigning it as a
/ lambda LOCAL throws `assign at load time and aborts the rest of the file.
/ Sixth reserved-name collision here, and the first as a local rather than a
/ parameter - the q-traps check now covers both.
.qetl.source.require_credentials:{[source]
    .qetl.source.def source;
    env_var:.qetl.source.credential_var[source];
    v:getenv `$env_var;
    origin:.qetl.source.credential_origin[source];
    / Where it came from - never the value, which may be a credential.
    .[{.qetl.log.ch.dbg[`source;y;(enlist[`source]!enlist x),z]};(source;"credential lookup";`var`present`origin!(env_var;0<count v;origin));::];
    if[`env~origin; :.qetl.source.require_form[source;v]];
    if[`shared_env~origin; :.qetl.source.require_form[source;getenv `$.qetl.source.credential_var .qetl.source.shared_of source]];
    if[origin in `settings`shared_settings; :.qetl.source.resolve_setting[source]];
    sh:.qetl.source.shared_of source;
    '"require_credentials: ",string[source]," has no credential - set ",env_var,
     $[null sh; ""; ", or ",.qetl.source.credential_var[sh]," (its shared credential, ",string[sh],")"],
     ", or give it a row in sources.csv. Nothing secret lives in this repository"}

/ Is a credential available? For deciding between the live and fixture paths
/ without throwing. A configured row counts even if it is wrong: that run
/ must fail on it, not quietly read the fixture.
.qetl.source.has_credentials:{[source] not `none~.qetl.source.credential_origin[source]}

/ Must every source be live? UQF_LIVE_SOURCES_REQUIRED=1 - what a deployment's
/ --live writes into its deploy.env (#800) - turns a missing credential from
/ the declared way to run on the fixture into a refusal: a server meant to
/ read real data must never publish synthetic rows, or record their windows
/ as covered, because one credential was not provisioned.
/ .
/ Read through .qetl.cfg.get_flag like every other flag, so true/yes/on/1
/ require it and false/no/off/0 do not (#3152). It used to accept "1" alone,
/ so "true" - the spelling every other flag takes - silently allowed the
/ fixture. Any other value is REFUSED rather than read as false: this is a
/ safety flag, and a typo must not be how a live server reads synthetic data.
/ @return 1b when UQF_LIVE_SOURCES_REQUIRED is set true, else 0b
/ @throws error naming the variable and the value, when it is not a boolean
/ @eg .qetl.source.live_required[]  ->  0b
.qetl.source.live_required:{[]
    v:lower .qetl.cfg.raw `live_sources_required;
    if[count v; if[not any v~/:.qetl.cfg.truthy,.qetl.cfg.falsy;
        '"live_required: UQF_LIVE_SOURCES_REQUIRED is not a boolean: ",v," - set it to 1 (or true/yes/on), or unset it"]];
    .qetl.cfg.get_flag `live_sources_required}

/ Refuse to read `source`'s fixture when every source must be live; return
/ quietly otherwise. Called where a missing credential would select the
/ fixture: a bounded worker's init, and a polling feed's tick.
/ @param who the caller, leading the message
/ @param source the source that has no credential
/ @throws error naming the source and its variable, when live_required[]
.qetl.source.refuse_fixture:{[who;source]
    if[.qetl.source.live_required[];
        'who,": ",string[source]," has no credential and UQF_LIVE_SOURCES_REQUIRED=1 - refusing its fixture. Set ",
         .qetl.source.credential_var[source],", or give it a row in sources.csv"]}

/ May a bounded worker WRITE its source's fixture (#1082)? The fixture_writes
/ flag - UQF_FIXTURE_WRITES, or `uqs job backfill --fixture` - and off by
/ default. A run with no credential used to publish synthetic rows into the
/ dataset and record their windows as covered whenever a credential was
/ simply missing, so the first live run after one was provisioned found the
/ range done and fetched nothing. Writing a fixture is now something asked
/ for. validate, plan and dry_run read it freely: they write nothing.
/ @return 1b when fixture writes were asked for, else 0b
/ @eg .qetl.source.fixture_writes_allowed[]
.qetl.source.fixture_writes_allowed:{[] .qetl.cfg.get_flag `fixture_writes}

/ Refuse a run that would write `source`'s fixture unless that was asked for.
/ @param who the caller, leading the message
/ @param source the source that has no credential
/ @throws error naming the source, its variable and the opt-in
.qetl.source.refuse_fixture_writes:{[who;source]
    if[not .qetl.source.fixture_writes_allowed[];
        'who,": ",string[source]," has no credential - refusing to write its fixture. Set ",
         .qetl.source.credential_var[source],", or UQF_FIXTURE_WRITES=1 (uqs job backfill --fixture) for a demo"]}

/ The source_version a run on the fixture records coverage under: the
/ release asked for, tagged. A fixture's coverage is a claim about the
/ fixture, not about the source, so it must never answer "is this window
/ done?" for a live run of the same release (#1082). Already-tagged is left
/ as it is.
/ @param v the release asked for
/ @return v with ~fixture appended
/ @eg .qetl.source.fixture_version `v1  ->  `$"v1~fixture"
.qetl.source.fixture_version:{[v]
    s:string v;
    $[s like "*",.qetl.source.fixture_tag; v; `$s,.qetl.source.fixture_tag]}

/ What this source's credential looks like, for an operator who has not set
/ one. The source's own `credential_example` when it declared one, and
/ otherwise the most that can be said from its transport alone.
/ @param source a registered source
/ @return the example, as a string
/ @eg .qetl.source.credential_example `duckdb_deals  ->  "DRIVER=DuckDB;Database=/path/fx_deals.duckdb;access_mode=READ_ONLY"
/ @eg .qetl.source.credential_example `demo_deals  ->  "localhost:5010"
/ .
/ Tests the VALUE, not `in key d`, and that is not defensive coding. The
/ declarations share one stored value list - see `store row_key NORMALISED`
/ in define - so the moment ONE source declares a twelfth key, q pads every
/ other declaration with a null of the matching type. `credential_example in
/ key d` is therefore 1b for every source in the tree, including the ones
/ that never declared it, and an empty string is what "did not declare" looks
/ like from here.
.qetl.source.credential_example:{[source]
    d:.qetl.source.def[source];
    ex:$[`credential_example in key d; d`credential_example; ""];
    if[0<count ex; :ex];
    (.qetl.source.transport_def[d`transport])`example}

\d .
