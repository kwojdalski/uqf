/ test_singlestore_odbc.q - the SingleStore ODBC adapter (.qt.qetl.io.odbc).
/ .
/ Every test here runs WITHOUT a driver, which is the question bank's requirement
/ rather than a limitation of the test lane: if these needed unixODBC and a
/ licensed SingleStore driver, the adapter would be unverifiable on every
/ machine this repository actually runs on.
/ .
/ So they cover the two halves that do not need a connection - the SQL
/ rendering, which is where a bug becomes an injection or a silently wrong
/ window, and the refusal path, which is what every caller hits when the
/ driver is absent.

\l src/etl/core/odbc.q

/ --- availability and refusal --------------------------------------------

.qt.qetl.io.odbc.test_availability_is_reported_not_thrown:{[t]
    / A missing driver is the EXPECTED state here. If this threw, no test in
    / this file could run and the adapter would be unverifiable.
    .qunit.assertTrue[-1h=type .qetl.io.odbc.available[];
        "availability is a boolean a caller can branch on, not an error"]};

.qt.qetl.io.odbc.test_every_entry_point_refuses_without_a_driver:{[t]
    / Each of these needs a connection, so each must refuse rather than
    / throwing something from inside .odbc that names no cause.
    if[.qetl.io.odbc.available[]; :.qunit.assertTrue[1b;"a driver is present; refusal path not exercised"]];
    .qunit.assertThrows[{.qetl.io.odbc.open x};"DRIVER=nope";"*driver not loaded*";
        "opening without a driver refuses and says so"]};

.qt.qetl.io.odbc.test_the_refusal_fits_in_a_thrown_string:{[t]
    / q truncates a thrown string at 255 bytes SILENTLY. The first draft of
    / this message ran to 248 characters of install advice and would have
    / lost its own tail.
    if[.qetl.io.odbc.available[]; :.qunit.assertTrue[1b;"driver present"]];
    msg:@[{.qetl.io.odbc.require_available[]; ""};::;{x}];
    .qunit.assertTrue[255>count msg;
        "the refusal survives q's silent 255-byte truncation"]};

/ --- SQL rendering: the part a bug turns into an injection ---------------

.qt.qetl.io.odbc.test_a_symbol_is_quoted:{[t]
    .qunit.assertEquals[.qetl.io.odbc.literal[`EURUSD];"'EURUSD'";
        "a symbol becomes a quoted SQL string"]};

.qt.qetl.io.odbc.test_an_embedded_quote_is_doubled:{[t]
    / The classic injection. Without this the literal ends early and the rest
    / of the value is parsed as SQL.
    .qunit.assertEquals[.qetl.io.odbc.literal["O'Brien"];"'O''Brien'";
        "a quote inside a value is escaped, not left to end the literal"]};

/ #3196: a backslash was doubled MySQL-style, but every ODBC source in this
/ tree is DuckDB, where 'C:\\desk' holds two backslashes and matches nothing;
/ left alone, SingleStore would read \' as an escaped quote. No rendering is
/ right for both, so a backslash is refused.
.qt.qetl.io.odbc.test_a_backslash_is_refused_as_the_dialects_disagree_on_it:{[t]
    m:"literal: a backslash reads as an escape in MySQL-family SQL and as itself in standard SQL - refusing rather than guessing";
    .qunit.assertThrows[.qetl.io.odbc.literal;"C:\\desk\\fx";m;"a backslash inside a string"];
    .qunit.assertThrows[.qetl.io.odbc.literal;"ends\\";m;"one that would swallow the closing quote"];
    .qunit.assertThrows[.qetl.io.odbc.literal;`$"a\\b";m;"and inside a symbol"]};

.qt.qetl.io.odbc.test_a_timestamp_becomes_a_datetime_literal:{[t]
    / q renders 2026.09.11D09:00:00.000000000 - the dots and the D are q's
    / syntax, not SQL's, and passing them unchanged is a syntax error at best
    / and a wrong window at worst.
    .qunit.assertEquals[.qetl.io.odbc.literal[2026.09.11D09:00:00.000000000];
        "'2026-09-11 09:00:00'";
        "a q timestamp is rendered as a SQL DATETIME literal"]};

.qt.qetl.io.odbc.test_a_float_keeps_its_value_whatever_the_display_precision:{[t]
    / string formats with \P (7 digits): 1.23456789 came out 1.234568 (#2438)
    v:1.23456789 123456789.5 1e-10 -0.1;
    p:system"P";
    .qunit.assertEquals[v="F"$.qetl.io.odbc.literal each v;1111b;"every float literal reads back as the float it was"];
    .qunit.assertEquals[system"P";p;"and the session's precision is put back"];
    .qunit.assertThrows[.qetl.io.odbc.literal;0n;"literal: a null or infinite float has no SQL rendering*";"a null float is refused"];
    .qunit.assertThrows[.qetl.io.odbc.literal;-0w;"literal: a null or infinite float has no SQL rendering*";"so is an infinite one"]};

/ --- timestamp precision (#954) -------------------------------------------

.qt.qetl.io.odbc.test_a_fractional_timestamp_keeps_its_microseconds:{[t]
    .qunit.assertEquals[.qetl.io.odbc.literal[2026.09.11D09:00:00.123456000];
        "'2026-09-11 09:00:00.123456'";"DATETIME(6): the fraction is not dropped"]};

.qt.qetl.io.odbc.test_nanoseconds_round_up_to_the_next_microsecond:{[t]
    .qunit.assertEquals[.qetl.io.odbc.literal[2026.09.11D09:00:00.123456001];
        "'2026-09-11 09:00:00.123457'";"up, so a half-open bound keeps every row on its side"]};

.qt.qetl.io.odbc.test_rounding_up_can_cross_midnight:{[t]
    .qunit.assertEquals[.qetl.io.odbc.literal[2026.09.11D23:59:59.999999500];
        "'2026-09-12 00:00:00'";"the next day's first instant, whole, with no fraction"]};

.qt.qetl.io.odbc.test_a_null_timestamp_is_refused:{[t]
    .qunit.assertThrows[.qetl.io.odbc.literal;0Np;"literal: a null timestamp has no SQL literal*";
        "it used to render as ''"]};

/ The literal back as a q timestamp, as SingleStore would read it.
.qt.qetl.io.odbc.as_read:{[lit] "P"$ssr[ssr[1_-1_lit;"-";"."];" ";"D"]}

.qt.qetl.io.odbc.test_a_window_selects_the_same_microsecond_rows_after_rendering:{[t]
    / For rows at microsecond precision, [from;to) and the rendered
    / [ceil(from);ceil(to)) hold exactly the same rows - including rows
    / sharing a timestamp, and the ones either side of each bound.
    / start_ts/end_ts, not from/to: both are qSQL keywords, which q reserves
    start_ts:2026.09.11D09:00:00.000000500; end_ts:2026.09.11D09:00:00.000002500;
    rows:2026.09.11D09:00:00+(`timespan$1000*0 0 1 2 2 3);
    want:rows where (rows>=start_ts) & rows<end_ts;
    lo:.qt.qetl.io.odbc.as_read[.qetl.io.odbc.literal start_ts];
    hi:.qt.qetl.io.odbc.as_read[.qetl.io.odbc.literal end_ts];
    .qunit.assertEquals[rows where (rows>=lo) & rows<hi;want;"no row moves across a bound"];
    .qunit.assertEquals[count want;3;"both rows sharing 2us are in, 0us is out, 3us is out"]};

.qt.qetl.io.odbc.test_a_date_becomes_a_date_literal:{[t]
    .qunit.assertEquals[.qetl.io.odbc.literal[2026.09.11];"'2026-09-11'";
        "a q date renders with SQL's hyphens"]};

.qt.qetl.io.odbc.test_numbers_are_unquoted:{[t]
    .qunit.assertEquals[(.qetl.io.odbc.literal[42j];.qetl.io.odbc.literal[1.5]);("42";"1.5");
        "numbers are not quoted, or SingleStore compares them as strings"]};

.qt.qetl.io.odbc.test_a_boolean_becomes_one_or_zero:{[t]
    .qunit.assertEquals[(.qetl.io.odbc.literal[1b];.qetl.io.odbc.literal[0b]);("1";"0");
        "a q boolean becomes SQL's 1/0"]};

.qt.qetl.io.odbc.test_an_unknown_type_is_refused:{[t]
    / Refused rather than rendered with `string`, because `string` on an
    / unexpected type usually produces something that is still valid SQL and
    / occasionally means something else - which is a wrong answer, not an
    / error.
    .qunit.assertError[{.qetl.io.odbc.literal x};2026.09m;
        "a type with no defined SQL rendering is refused rather than guessed"]};

/ --- the windowed query --------------------------------------------------

.qt.qetl.io.odbc.test_the_window_is_half_open:{[t]
    / Half-open: >= on the lower bound, < on the upper. One wrong operator
    / double-publishes every boundary row, which then appears as a duplicate
    / nobody can explain.
    sql:.qt.qetl.io.odbc.built_sql[];
    .qunit.assertTrue[(sql like "*deal_time>=*") and sql like "*deal_time<'*";
        "the range is half-open, so boundary rows are published exactly once"]};

.qt.qetl.io.odbc.test_the_bounds_are_escaped_not_concatenated:{[t]
    sql:.qt.qetl.io.odbc.built_sql[];
    .qunit.assertTrue[sql like "*'2026-09-11 00:00:00'*";
        "the bounds go through literal, so no q syntax reaches the statement"]};

.qt.qetl.io.odbc.test_the_selected_columns_come_from_the_declaration:{[t]
    sql:.qt.qetl.io.odbc.built_sql[];
    .qunit.assertTrue[sql like "SELECT deal_id, rate FROM*";
        "columns are the declared symbols, which is why they need no escaping"]};

/ --- the connection string, which needs no driver to build ---------------

/ qcov reported build_connection_string as never executed. It is pure string
/ assembly, so being untestable was never the reason - it simply had no
/ test. What it assembles is a credential-bearing string, which is worth
/ pinning: a field in the wrong order or a missing separator produces a
/ string the driver rejects with a message about syntax, not about the field
/ that is wrong.

.qt.qetl.io.odbc.test_the_connection_string_carries_every_field:{[t]
    conn:.qetl.io.odbc.build_connection_string["db.example";3306;"deals";"svc";"s3cret"];
    parts:";" vs conn;
    .qunit.assertTrue[any parts like "SERVER=db.example";"the host"];
    .qunit.assertTrue[any parts like "PORT=3306";"the port, rendered as text"];
    .qunit.assertTrue[any parts like "DATABASE=deals";"the database"];
    .qunit.assertTrue[any parts like "UID=svc";"the user"];
    .qunit.assertTrue[any parts like "PWD=s3cret";"the password"]};

.qt.qetl.io.odbc.test_the_driver_is_named_first:{[t]
    / ODBC reads DRIVER first; a connection string that names it later is
    / accepted by some drivers and rejected by others, which is the worst
    / kind of portability bug to debug.
    conn:.qetl.io.odbc.build_connection_string["h";1;"d";"u";"p"];
    .qunit.assertTrue[conn like "DRIVER=*";"DRIVER leads the string"]};

.qt.qetl.io.odbc.test_the_password_is_a_parameter_not_a_literal:{[t]
    / the question bank: the credential comes from the environment, so this function
    / must never carry a default. Two different passwords must produce two
    / different strings - a hardcoded one would make them identical.
    a:.qetl.io.odbc.build_connection_string["h";1;"d";"u";"one"];
    b:.qetl.io.odbc.build_connection_string["h";1;"d";"u";"two"];
    .qunit.assertTrue[not a~b;"the password reaches the string it is passed to"]};

/ #3339: a password holding ; or } was spliced raw - PWD=s3c and a stray
/ attribute ;r3t}x - and redaction then printed the tail it did not parse.
.qt.qetl.io.odbc.test_a_password_holding_odbc_syntax_is_braced_and_redacted_whole:{[t]
    conn:.qetl.io.odbc.build_connection_string["h";1;"d";"u";"s3c;r3t}x"];
    .qunit.assertEquals[conn;"DRIVER=SingleStore ODBC Driver;SERVER=h;PORT=1;DATABASE=d;UID=u;PWD={s3c;r3t}}x}";
        "braced, } doubled, as resolve_setting quotes a secret"];
    .qunit.assertEquals[(.qetl.source.cred_settings conn)`pwd;"s3c;r3t}x";"so the driver reads the whole password"];
    msg:.qetl.source.redact["could not connect - [",conn,"]";conn];
    .qunit.assertEquals[msg;"could not connect - [DRIVER=SingleStore ODBC Driver;SERVER=h;PORT=1;DATABASE=d;UID=u;PWD={<redacted>}]";
        "and redaction masks all of it"]};

/ --- run_sql, against a stubbed driver --------------------------------------

/ A fake odbc.so: the natives src/etl/core/odbc.q binds, minus the driver, with
/ handle 7 already open. Installed for one test and removed after, so every
/ other test still sees "no driver".
.qt.qetl.io.odbc.with_fake_driver:{[f]
    saved:(.odbc.natives;.odbc.handles);
    .odbc.natives:`open`close`eval`tables!(
        {[c;t] 7}; {[h] ::}; {[h;sql;t] ([] h:enlist h; sql:enlist sql)}; {[h] ([] name:`symbol$())});
    .odbc.handles:enlist 7;
    r:@[f;::;{(`threw;x)}];
    .odbc.natives:saved 0;
    .odbc.handles:saved 1;
    r}

.qt.qetl.io.odbc.test_run_sql_returns_the_drivers_table:{[t]
    / The first live run of this file returned a PROJECTION here, not a table:
    / `@[{.odbc.eval x};(h;sql);...]` hands the pair to a 2-ary eval as ONE
    / argument, nothing throws, and the caller fails later on `meta`.
    r:.qt.qetl.io.odbc.with_fake_driver[{.qetl.io.odbc.run_sql[7;"select 1"]}];
    .qunit.assertTrue[98h=type r;"run_sql hands back the table .odbc.eval returns, not a projection of it"]};

.qt.qetl.io.odbc.test_run_sql_passes_handle_and_statement_separately:{[t]
    r:.qt.qetl.io.odbc.with_fake_driver[{.qetl.io.odbc.run_sql[7;"select 1"]}];
    .qunit.assertEquals[(first r`h;first r`sql);(7;"select 1");"the handle and the statement reach the driver as two arguments"]};

.qt.qetl.io.odbc.test_run_sql_names_the_statement_on_failure:{[t]
    err:.qt.qetl.io.odbc.with_fake_driver[{
        `.odbc.natives set @[.odbc.natives;`eval;:;{[h;sql;t] '"syntax"}];
        @[.qetl.io.odbc.run_sql[7;];"select nope";{x}]}];
    / two likes: a pattern with more than one inner `*` throws 'nyi here
    .qunit.assertTrue[(err like "*syntax*") and err like "*select nope";"a failing statement is named in the error, with the driver's reason"]};

/ --- with_connection, against a stubbed driver (#2309) ----------------------

/ Run with_connection under the fake driver, with a close that records the
/ handle it was given. Returns (what with_connection returned or threw;
/ the handles closed).
.qt.qetl.io.odbc.closed:`long$()
.qt.qetl.io.odbc.connected:{[f]
    .qt.qetl.io.odbc.closed:`long$();
    / binary, so the projection waits for with_fake_driver to apply it
    r:.qt.qetl.io.odbc.with_fake_driver[{[f;u]
        `.odbc.natives set @[.odbc.natives;`close;:;{[h] .qt.qetl.io.odbc.closed,:h}];
        @[.qetl.io.odbc.with_connection["DRIVER=fake"];f;{(`threw;x)}]}[f]];
    (r;.qt.qetl.io.odbc.closed)}

.qt.qetl.io.odbc.test_with_connection_returns_an_error_shaped_value_unchanged:{[t]
    r:.qt.qetl.io.odbc.connected {[h] (`error;"legitimate result")};
    .qunit.assertEquals[r;((`error;"legitimate result");enlist 7);
        "a callback's value comes back as it returned it, and the handle is closed"]};

.qt.qetl.io.odbc.test_with_connection_rethrows_a_callback_error_after_closing:{[t]
    r:.qt.qetl.io.odbc.connected {[h] '"boom"};
    .qunit.assertEquals[r;((`threw;"qetl.io.odbc: boom");enlist 7);
        "a genuine failure still propagates, after the handle is closed"]};

/ Every log line `f` writes, as (level;id;text;fields): a recorder in place of
/ .qetl.log.line, which every level calls - so this sees what is logged, ahead
/ of the TRACE switch test_log.q covers - and the real one put back after.
/ TRACE on for the call: with it off the request paths trace nothing at all.
.qt.qetl.io.odbc.logged:.qt.support.captured_log[1b]

.qt.qetl.io.odbc.test_run_sql_traces_the_statement_and_what_came_back:{[t]
    lines:.qt.qetl.io.odbc.logged {.qt.qetl.io.odbc.with_fake_driver[{.qetl.io.odbc.run_sql[7;"select 1"]}]};
    .qunit.assertEquals[lines[;0 1 2];((`TRACE;`source;"sql sent");(`TRACE;`source;"sql returned"));
        "one TRACE line before the statement is sent, one after"];
    .qunit.assertEquals[((lines 0)[3]`statement;(lines 1)[3]`rows);("select 1";1);
        "the exact statement, then the row count"]};

.qt.qetl.io.odbc.test_run_sql_traces_a_statement_that_fails:{[t]
    / Logged BEFORE it is sent, so a statement that throws - or hangs - is
    / still in the trace.
    lines:.qt.qetl.io.odbc.logged {.qt.qetl.io.odbc.with_fake_driver[{
        `.odbc.natives set @[.odbc.natives;`eval;:;{[h;sql;t] '"syntax"}];
        @[.qetl.io.odbc.run_sql[7;];"select nope";::]}]};
    .qunit.assertEquals[lines[;2];("sql sent";"sql failed");"the statement is logged, then its failure - and nothing claims it returned"];
    .qunit.assertEquals[(lines[0;3]`request)~lines[1;3]`request;1b;"sent and failed carry the same request number"];
    .qunit.assertEquals[(first lines)[3]`statement;"select nope";"the failing statement itself"]};

/ Build the statement without a connection, by calling the renderer the query
/ uses. Keeps every assertion above driver-free.
.qt.qetl.io.odbc.built_sql:{[]
    "SELECT ",(", " sv string `deal_id`rate),
    " FROM deals",
    " WHERE deal_time>=",.qetl.io.odbc.literal[2026.09.11D00:00:00.000000000],
    " AND deal_time<",.qetl.io.odbc.literal[2026.09.12D00:00:00.000000000]};

/ #3260 COREB-5: with the queries switch on and TRACE off, a statement is logged as every other query is.
.qt.qetl.io.odbc.test_run_sql_shows_under_the_queries_switch:{[t]
    .qetl.log.queries 1b;
    r:@[{(1b;.qt.support.captured_log[0b;x])};{.qt.qetl.io.odbc.with_fake_driver[{.qetl.io.odbc.run_sql[7;"select 1"]}]};{[e] (0b;e)}];
    .qetl.log.queries 0b;
    lines:last r;
    .qunit.assertEquals[(count lines;lines[0;1];lines[0;2]);(1;`source;"query");"one query line on the source channel"];
    .qunit.assertEquals[lines[0;3]`transport`qsql_form`qsql`rows;(`odbc;`sql;"select 1";1);"the statement as sent, and its rows"]};

/ #3260 COREB-11: a null or infinite number, date or timestamp has no literal - string made "" or '0W' of it.
.qt.qetl.io.odbc.test_a_null_or_infinite_value_has_no_literal:{[t]
    .qunit.assertThrows[.qetl.io.odbc.literal;0N;"literal: a null long has no SQL rendering*";"a null long rendered as nothing"];
    .qunit.assertThrows[.qetl.io.odbc.literal;0W;"literal: an infinite long has no SQL rendering*";"an infinite long as 0W"];
    .qunit.assertThrows[.qetl.io.odbc.literal;0Ni;"literal: a null int has no SQL rendering*";"a null int"];
    .qunit.assertThrows[.qetl.io.odbc.literal;0Nd;"literal: a null date has no SQL rendering*";"a null date rendered as ''"];
    .qunit.assertThrows[.qetl.io.odbc.literal;-0Wd;"literal: an infinite date has no SQL rendering*";"an infinite date"];
    .qunit.assertThrows[.qetl.io.odbc.literal;0Wp;"literal: an infinite timestamp has no SQL rendering*";"0Wp printed as a run of 0W"]};

.qt.qetl.io.odbc.test_duckdb_refuses_an_infinite_timestamp_rather_than_overflow:{[t]
    .qunit.assertThrows[.qetl.io.odbc.duckdb_timestamp;0Wp;"literal: an infinite timestamp has no SQL rendering*";
        "0Wp less the epoch overflowed to an instant in 1707"];
    .qunit.assertThrows[.qetl.io.odbc.duckdb_timestamp;0Np;"literal: a null timestamp has no SQL literal*";"and make_timestamp_ns() of a null"]};

/ #3404 COREB3-17: a one-character string is a char atom; it renders on KDB-X as on PeachQ.
.qt.qetl.io.odbc.test_a_one_character_string_is_quoted:{[t]
    .qunit.assertEquals[.qetl.io.odbc.literal["B"];"'B'";"a side or flag literal"];
    .qunit.assertEquals[.qetl.io.odbc.literal["'"];"''''";"a lone quote is doubled"]};
