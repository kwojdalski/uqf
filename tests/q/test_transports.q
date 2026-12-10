/ test_transports.q - .qetl.source.transport, the one place a transport is
/ decided (#616): registration, refusal, dispatch, cleanup, metadata shape and
/ the descriptive fields (.qt.qetl.source.transport).
/ .
/ Deterministic: every handle is a controlled resource or a double. An ipc
/ handle is a q function standing in for a remote process, an ODBC
/ connection is a stubbed .qetl.io.odbc.run_sql, and a local root is the
/ temporary HDB .qt.qetl.source.local builds under build/. Reaching a real driver or
/ process is the smoke lane's (tests/q/smoke_external_metadata.q).


/ A complete, valid declaration to vary.
.qt.qetl.source.transport.decl:{[] .qetl.source.transport_fields!(
    {[cred] cred};{[h] (::)};{[h;t] ([] c:enlist `x; t:enlist "j")};
    "what it is";"an example";"/ how to query it")}

/ Run f with one field of a shipped transport replaced, then put it back.
.qt.qetl.source.transport.with_field:{[name;col;v;f]
    keep:.qetl.source.transport_def name;
    .qt.support.set_field[`.qetl.source.transport;name;col;v];
    r:@[f;::;{(`threw;x)}];
    .qt.support.put_row[`.qetl.source.transport;name;keep];
    r}

/ ------------------------------------------------------------ registration

.qt.qetl.source.transport.test_the_built_in_transports_are_registered:{[t]
    .qunit.assertEquals[.qetl.source.transports[];`ipc`odbc`mock`csv`local;"ipc, odbc, mock, csv and local (registered by source_local_hdb.q, loaded after)"];
    .qunit.assertEquals[98h=type key .qetl.source.transport;1b;"in a declared keyed table (#512)"]};

.qt.qetl.source.transport.test_a_mock_credential_is_its_seed:{[t]
    .qunit.assertEquals[.qetl.source.mock_seed "42";42;"the credential is the seed, as a long"];
    .qunit.assertThrows[.qetl.source.mock_seed;"forty-two";"mock: the credential is an integer seed, such as 42";
        "anything else is refused, not opened as a null seed"]};

.qt.qetl.source.transport.test_mock_metadata_comes_from_the_declaring_source:{[t]
    .qunit.assertThrows[.qetl.source.mock_meta;`no_such_table;"mock_meta: no mock source reads no_such_table";
        "a table no mock source reads has no columns to report"]};

.qt.qetl.source.transport.test_every_transport_has_its_operations_and_its_words:{[t]
    rows:.qetl.source.transport_def each .qetl.source.transports[];
    .qunit.assertTrue[all {all (type each x`open`close`metadata) within 100 112h} each rows;
        "open, close and metadata are functions"];
    .qunit.assertTrue[all {all (10h=type each v) and 0<count each v:x`expects`example`query_note} each rows;
        "expects, example and query_note are non-empty strings"]};

.qt.qetl.source.transport.test_a_registration_missing_a_field_is_refused:{[t]
    .qunit.assertThrows[.qetl.source.register_transport[`trtest_tx];`expects _ .qt.qetl.source.transport.decl[];"*missing expects*";
        "a transport with no operator description is refused"];
    .qunit.assertFalse[`trtest_tx in .qetl.source.transports[];"and nothing is registered"]};

.qt.qetl.source.transport.test_a_registration_with_an_unknown_field_is_refused:{[t]
    .qunit.assertThrows[.qetl.source.register_transport[`trtest_tx];.qt.qetl.source.transport.decl[],enlist[`colour]!enlist `red;
        "*declares colour*";"a field no column holds is refused by name"]};

.qt.qetl.source.transport.test_a_registration_whose_operation_is_not_a_function_is_refused:{[t]
    .qunit.assertThrows[.qetl.source.register_transport[`trtest_tx];@[.qt.qetl.source.transport.decl[];`close;:;`hclose];
        "*close must be function*";"close has to be callable"]};

.qt.qetl.source.transport.test_a_registration_whose_description_is_not_a_string_is_refused:{[t]
    .qunit.assertThrows[.qetl.source.register_transport[`trtest_tx];@[.qt.qetl.source.transport.decl[];`example;:;`localhost];
        "*example must be string*";"the words are strings"]};

.qt.qetl.source.transport.test_a_valid_registration_is_dispatched_to_and_removable:{[t]
    .qetl.source.register_transport[`trtest_tx;.qt.qetl.source.transport.decl[]];
    .qunit.assertEquals[(.qetl.source.transport_def `trtest_tx)[`open]"cred";"cred";"its open is the one dispatched"];
    .qt.support.drop_rows[`.qetl.source.transport;`trtest_tx];
    .qunit.assertFalse[`trtest_tx in .qetl.source.transports[];"and it is gone again"]};

/ ---------------------------------------------------------------- unknown

.qt.qetl.source.transport.test_an_unknown_transport_is_refused_before_anything_is_opened:{[t]
    .qunit.assertThrows[.qetl.source.transport_def;`carrier_pigeon;
        "*carrier_pigeon is not registered - the transports are ipc, odbc, mock, csv, local*";
        "an unknown transport is named, with the ones there are"]};

.qt.qetl.source.transport.test_a_source_on_an_unknown_transport_is_refused_at_define:{[t]
    d:`source`table_name`time_column`row_key`columns`types`query`fixture`tz`transport!(
        `trtest_src;`t;`time;`time;enlist `time;enlist "p";{[h;a;b] ()};{[] ([] time:enlist .z.p)};`UTC;`carrier_pigeon);
    .qunit.assertThrows[.qetl.source.define[`trtest_src];d;"*transport must be one of ipc, odbc, mock, csv, local*";
        "the transport is checked when the source is declared"]};

/ ----------------------------------------------------------------- dispatch

.qt.qetl.source.transport.test_a_worker_connects_through_its_transports_open:{[t]
    setenv[`$.qetl.source.credential_var `demo_deals;"stub-credential"];
    r:.qt.qetl.source.transport.with_field[`ipc;`open;{[cred] (`opened;cred)};{.qetl.job.bounded.connect `demo_deals_backfill}];
    setenv[`$.qetl.source.credential_var `demo_deals;""];
    .qunit.assertEquals[r;(`opened;"stub-credential");"connect hands the credential to the ipc row's open"]};

.qt.qetl.source.transport.test_cleanup_closes_through_its_transports_close:{[t]
    `.qt.qetl.source.transport.closed set ();
    .qetl.job.bounded.write_state[`demo_deals_backfill;`handle;42i];
    .qt.qetl.source.transport.with_field[`ipc;`close;{[h] `.qt.qetl.source.transport.closed set h};{.qetl.job.bounded.cleanup `demo_deals_backfill}];
    .qunit.assertEquals[.qt.qetl.source.transport.closed;42i;"cleanup hands the held handle to the ipc row's close"];
    .qunit.assertEquals[.qetl.job.bounded.read_state[`demo_deals_backfill;`handle];0Ni;"and forgets it"]};

.qt.qetl.source.transport.test_a_local_root_closes_to_nothing:{[t]
    .qunit.assertEquals[(.qetl.source.transport_def `local)[`close] hsym `$"build/test-local-hdb";::;
        "a local source's handle is a directory: there is nothing to close"]};

.qt.qetl.source.transport.test_the_credential_hint_comes_from_the_transport:{[t]
    .qunit.assertEquals[(.qetl.source.for_source `hdb_transfer)`expects;
        "the path of an HDB directory on this machine";
        "a local source asks for a directory, not host:port (#615)"];
    .qunit.assertEquals[.qetl.source.credential_example `hdb_transfer;"/data/source_hdb";
        "a source's own credential_example still wins over the transport's"];
    .qunit.assertEquals[.qetl.source.credential_example `demo_deals;"localhost:5010";
        "and one that declares none gets its transport's"]};

/ ------------------------------------------------------------ metadata shape

/ The one documented shape: ([] c:symbols; t:chars).
.qt.qetl.source.transport.is_meta_shape:{[m] (98h=type m) and (`c`t~cols m) and (11h=type m`c) and 10h=type m`t}

.qt.qetl.source.transport.test_ipc_metadata_has_the_documented_shape:{[t]
    `.qt.qetl.source.transport.remote set ([] time:enlist .z.p; px:enlist 1f);
    h:{[msg] (msg 0) msg 1};
    m:(.qetl.source.transport_def `ipc)[`metadata][h;`.qt.qetl.source.transport.remote];
    .qunit.assertTrue[.qt.qetl.source.transport.is_meta_shape[m];"columns and type characters"];
    .qunit.assertEquals[(m`c;m`t);(`time`px;"pf");"of the table the process holds"]};

.qt.qetl.source.transport.test_odbc_metadata_reads_an_empty_select_into_the_same_shape:{[t]
    keep:.qetl.io.odbc.run_sql;
    `.qt.qetl.source.transport.sql set "";
    .qetl.io.odbc.run_sql:{[h;sql] `.qt.qetl.source.transport.sql set sql; ([] deal_time:`timestamp$(); rate:`float$())};
    m:@[{(.qetl.source.transport_def `odbc)[`metadata][`h;`deals]};::;{(`threw;x)}];
    .qetl.io.odbc.run_sql:keep;
    .qunit.assertTrue[.qt.qetl.source.transport.is_meta_shape[m];"the same shape as every other transport"];
    .qunit.assertEquals[(m`c;m`t);(`deal_time`rate;"pf");"typed by the driver's empty result"];
    .qunit.assertEquals[.qt.qetl.source.transport.sql;"SELECT * FROM deals WHERE 1=0";
        "an ODBC handle is asked by SQL, never handed a q lambda"]};

/ #3339: the driver's empty result typed every TIMESTAMP column as a date
/ (.odbc.whole_days over no rows), so a raw contract declaring a timestamp
/ could never pass the live check.
.qt.qetl.source.transport.test_odbc_metadata_reports_a_sql_timestamp_as_a_timestamp:{[t]
    keep:.odbc.natives;
    keep_h:.odbc.handles;
    .odbc.natives:`open`close`eval`tables!({[x;t] 7};{[h] ::};{[h;s;t] ([] trade_time:`datetime$(); day:`date$(); px:`float$())};{[h] `t});
    .odbc.handles:enlist 7;
    m:@[{(.qetl.source.transport_def `odbc)[`metadata][7;`trades]};::;{(`threw;x)}];
    r:@[{.qetl.source.live_check_table[(.qetl.source.transport_def `odbc)[`metadata][7;];"raw input trades";`trades;`trade_time`px;"pf"]};
        ::;{(`threw;x)}];
    .odbc.natives:keep;
    .odbc.handles:keep_h;
    .qunit.assertEquals[(m`c;m`t);(`trade_time`day`px;"pdf");"a TIMESTAMP is a timestamp, a DATE a date"];
    .qunit.assertEquals[r;::;"and a raw contract declaring the timestamp passes the live check"]};

.qt.qetl.source.transport.test_local_metadata_reads_the_hdb_into_the_same_shape:{[t]
    root:.qt.qetl.source.local.build[];
    m:(.qetl.source.transport_def `local)[`metadata][root;`trades];
    .qunit.assertTrue[.qt.qetl.source.transport.is_meta_shape[m];"the same shape as every other transport"];
    .qunit.assertEquals[m`c;`date`time`sym`px;"the HDB table's own columns"]};

/ ------------------------------------------------------------ preflight (#1865)

/ A source whose transport is written ONLY inside its define dict - no
/ `transport:` line anywhere - so a text reader would see the default.
.qt.qetl.source.transport.dict_source:{[] `source`table_name`time_column`row_key`columns`types`query`fixture`tz`transport!
    (`pf_dict;`pf_t;`time;`time;enlist `time;enlist "p";
     {[h;a;b] ([] time:`timestamp$())};
     {[] ([] time:`timestamp$())};
     `UTC;`odbc)}

/ Run f with the interpreter answering whether it can load a shared library.
.qt.qetl.source.transport.with_native:{[native;f]
    keep:.qetl.io.odbc.native_loadable;
    .qetl.io.odbc.native_loadable:{[n;u] n}[native];
    r:@[f;::;{(`threw;x)}];
    .qetl.io.odbc.native_loadable:keep;
    r}

/ The real probe, not the stub with_native puts in its place: it answers for
/ the interpreter running it and never throws (#1891). KDB-X can always load
/ a library; PeachQ can or cannot by build - a static one cannot, a dynamic
/ one can - so there only the shape of the answer is held.
.qt.qetl.source.transport.test_native_loadable_answers_for_this_interpreter:{[t]
    r:@[.qetl.io.odbc.native_loadable;::;{[e] (`threw;e)}];
    $[.qetl.io.on_peachq;
        .qunit.assertEquals[type r;-1h;"a boolean, whichever PeachQ build this is"];
        .qunit.assertEquals[r;1b;"KDB-X loads a shared library"]]};

.qt.qetl.source.transport.test_a_transport_set_only_in_the_define_dict_is_the_sources_transport:{[t]
    .qetl.source.define[`pf_dict;.qt.qetl.source.transport.dict_source[]];
    r:(.qetl.source.def `pf_dict)`transport;
    .qt.support.drop_rows[`.qetl.source.sources;`pf_dict];
    .qunit.assertEquals[r;`odbc;"the registry holds what the dict said, the fact uqs's capability gate reads"]};

.qt.qetl.source.transport.test_a_live_odbc_source_is_refused_when_q_cannot_load_a_library:{[t]
    .qetl.source.define[`pf_dict;.qt.qetl.source.transport.dict_source[]];
    setenv[`UQF_SOURCE_CRED_PF_DICT;"DRIVER=test"];
    r:.qt.qetl.source.transport.with_native[0b;{.qetl.source.preflight `pf_dict}];
    ok:.qt.qetl.source.transport.with_native[1b;{.qetl.source.preflight `pf_dict}];
    .qt.support.drop_rows[`.qetl.source.sources;`pf_dict];
    .qunit.assertEquals[r;(`threw;"qetl.io.odbc: this q cannot load a shared library (2:), so no ODBC driver - run it on a q that can (a KDB-X or -glibc build)");
        "a static build says what it lacks"];
    .qunit.assertEquals[ok;1b;"a q that can load a library goes on to look for the driver"]};

.qt.qetl.source.transport.test_an_odbc_source_with_no_credential_runs_on_its_fixture_anywhere:{[t]
    .qetl.source.define[`pf_dict;.qt.qetl.source.transport.dict_source[]];
    setenv[`UQF_SOURCE_CRED_PF_DICT;""];
    r:.qt.qetl.source.transport.with_native[0b;{.qetl.source.preflight `pf_dict}];
    .qt.support.drop_rows[`.qetl.source.sources;`pf_dict];
    .qunit.assertEquals[r;1b;"nothing is opened, so a static build has nothing to refuse"]};

.qt.qetl.source.transport.test_a_source_on_another_transport_has_nothing_to_refuse:{[t]
    r:.qt.qetl.source.transport.with_native[0b;{.qetl.source.preflight `demo_deals}];
    .qunit.assertEquals[r;1b;"an ipc source needs no shared library"]};

/ ------------------------------------------------------------ the credential's form (accepts)

/ Run f with an odbc source pf_dict declared, the environment credential `cred` and no loaded rows, and put it all back.
.qt.qetl.source.transport.with_odbc_credential:{[cred;f]
    .qetl.source.define[`pf_dict;.qt.qetl.source.transport.dict_source[]];
    setenv[`UQF_SOURCE_CRED_PF_DICT;cred];
    r:@[f;::;{(`threw;x)}];
    setenv[`UQF_SOURCE_CRED_PF_DICT;""];
    .qetl.source.clear_settings[];
    .qt.support.drop_rows[`.qetl.source.sources;`pf_dict];
    r}

.qt.qetl.source.transport.test_an_odbc_credential_that_is_a_path_is_refused_pointing_to_local:{[t]
    want:"pf_dict credential is a filesystem path, but transport odbc expects an ODBC connection string; a path suits transport local - declare the source with transport local to read an HDB directory";
    r:.qt.qetl.source.transport.with_odbc_credential["/data/secret/hdb";{.qetl.source.require_credentials `pf_dict}];
    .qunit.assertEquals[r;(`threw;want);"names the source and the transport, says it is a path and where a path belongs, and never quotes the value"];
    d:first system "mktemp -d";
    r2:.qt.qetl.source.transport.with_odbc_credential[d;{.qetl.source.require_credentials `pf_dict}];
    .qunit.assertEquals[r2;(`threw;want);"a bare name that is an existing directory is a path too"];
    ok:.qt.qetl.source.transport.with_odbc_credential["DRIVER=test;Database=/tmp/x.db";{.qetl.source.require_credentials `pf_dict}];
    .qunit.assertEquals[ok;"DRIVER=test;Database=/tmp/x.db";"a connection string, even one naming a path, goes through"]};

.qt.qetl.source.transport.test_a_settings_row_that_is_a_path_is_refused_for_odbc:{[t]
    .qetl.source.define[`pf_dict;.qt.qetl.source.transport.dict_source[]];
    f:hsym `$(first system "mktemp -d"),"/sources.csv";
    f 0: ("source,transport,setting,secret_env";"pf_dict,odbc,/data/hdb,");
    .qetl.source.load_settings[f;`symbol$()];
    r:@[{.qetl.source.resolve_setting `pf_dict};::;{(`threw;x)}];
    .qetl.source.clear_settings[];
    .qt.support.drop_rows[`.qetl.source.sources;`pf_dict];
    .qunit.assertTrue[(first r)~`threw;"resolve_setting refuses it"];
    .qunit.assertTrue[(last r) like "pf_dict credential is a filesystem path, but transport odbc expects*";"with the same words, naming the source"]};

.qt.qetl.source.transport.test_a_transport_without_accepts_takes_any_credential:{[t]
    .qunit.assertEquals[.qetl.source.require_form[`demo_deals;"/a/path"];"/a/path";"ipc declares no accepts: the check is optional per transport"];
    .qunit.assertEquals[key .qetl.source.transport_accepts;enlist `odbc;"only odbc declares one"]};

/ #3196: a driver's login error quoted the connection string, and connect
/ threw it as it came - the password with it. It is redacted as the live
/ check redacts.
.qt.qetl.source.transport.test_a_connect_error_is_thrown_with_its_secrets_masked:{[t]
    setenv[`$.qetl.source.credential_var `demo_deals;"DRIVER=x;Auth_AccessToken=fake_t0ken"];
    r:.qt.qetl.source.transport.with_field[`ipc;`open;{[cred] '"login failed for ",cred};{@[.qetl.job.bounded.connect;`demo_deals_backfill;{x}]}];
    setenv[`$.qetl.source.credential_var `demo_deals;""];
    .qunit.assertTrue[r like "login failed for DRIVER=x;Auth_AccessToken=<redacted> - connect: demo_deals unreachable*";"the error keeps its text"];
    .qunit.assertFalse[r like "*fake_t0ken*";"but not the secret"]};
