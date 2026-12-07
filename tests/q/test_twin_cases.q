// test_twin_cases.q - the q side of rules uqs writes again in Python, each held to
// one shared case table under tests/lib that python/uqs/tests/test_twin_cases.py
// reads too (#3305). tests/lib/twins.tsv lists the pairs; the Python gate fails
// when a pair's table is missing, empty or not read by both sides.
//
// A row both sides must pass is what keeps the copies together: a disagreement a
// new row exposes is fixed in the side that is wrong, never allowed for here.
//
// Load src/etl/core/source_credentials.q, src/etl/core/bounded_flags.q,
// src/etl/core/worker_runtime.q, tests/lib/qunit.q and tests/lib/support.q
// before this file.


/ --- .qetl.source: inline secrets, redaction, sources.csv ------------------------

.qt.qetl.source.twins.test_inline_secret_answers_the_shared_cases:{[t]
    c:.qt.support.cases "inline_secret_cases.tsv";
    got:.qetl.source.inline_secret'[`$c`transport;c`setting];
    .qunit.assertEquals[c[`setting]!got;c[`setting]!"1"=first each c`inline;"every case, as the table says"]};

.qt.qetl.source.twins.test_redact_answers_the_shared_cases:{[t]
    c:.qt.support.cases "redaction_cases.tsv";
    out:.qetl.source.redact'[c`text;c`cred];
    hidden:{[o;h] $[count h; 0=count o ss h; 1b]}'[out;c`hidden];
    kept:{[o;k] 0<count o ss k}'[out;c`kept];
    .qunit.assertEquals[c[`text]!hidden;c[`text]!(count c)#1b;"no secret survives"];
    .qunit.assertEquals[c[`text]!kept;c[`text]!(count c)#1b;"and what makes the message actionable does"]};

/ One case of the sources.csv table: what reading it as a file gives.
/ Every row whole - source|transport|setting|secret_env, one per line - not only
/ the last row's setting, which let the two readers disagree on the rest (#3389).
/ @param dir a scratch directory, as a string
/ @param txt the file's content
/ @return (1b; the rows as the table writes them, "" for none) when read, (0b; the error) when refused
.qt.qetl.source.twins.read_case:{[dir;txt]
    f:hsym `$dir,"/sources.csv";
    f 1: `byte$txt;
    @[{t:0!.qetl.source.read_settings x;
        (1b;"\n" sv {[r] "|" sv (string r`source;string r`transport;r`setting;string r`secret_env)} each t)};f;{(0b;x)}]}

.qt.qetl.source.twins.test_read_settings_answers_the_shared_cases:{[t]
    c:.qt.support.cases "sources_csv_cases.tsv";
    dir:first system "mktemp -d";
    r:.qt.qetl.source.twins.read_case[dir] each c`text;
    / a refusal names the file, then what is wrong: "source settings <path>: <outcome>"
    ok:{[r;s;o] $["accepted"~o; r~(1b;s); (not r 0) and 0<count r[1] ss ": ",o]}'[r;c`rows;c`outcome];
    .qunit.assertEquals[c[`case]!ok;c[`case]!(count c)#1b;"every case, as the table says"]};

/ --- .qetl.job.bounded: the version a run records ----------------------------------

.qt.qetl.job.bounded.twins.test_run_version_answers_the_shared_cases:{[t]
    c:.qt.support.cases "run_version_cases.tsv";
    allowed:@[{.qetl.job.bounded.require_version["-version";x]; 1b};;0b] each `$c`version;
    .qunit.assertEquals[c[`version]!allowed;c[`version]!"1"=first each c`allowed;"q refuses what uqs would read back as another release"];
    ok:c where "1"=first each c`allowed;
    tag:{[v;rev;fix]
        / a synthetic source: on the fixture exactly when its credential is unset
        setenv[`UQF_SOURCE_CRED_TWIN_SRC;$["1"=first fix; ""; "set"]];
        .qetl.job.bounded.runtime.run_version[`source`revision!(`twin_src;"J"$rev);`$v]};
    got:tag'[ok`version;ok`revision;ok`fixture];
    setenv[`UQF_SOURCE_CRED_TWIN_SRC;""];
    .qunit.assertEquals[ok[`version]!got;ok[`version]!`$ok`tagged;"and records the rest as the table says"]};
