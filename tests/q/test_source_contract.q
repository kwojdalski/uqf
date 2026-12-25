// test_source_contract.q - tests for src/etl/core/source_contract.q (.qetl.source)
// and the demo source's own declaration. Implements the deterministic half
// of the source contract; the live half is in the `smoke` lane.
//
// Load src/etl/core/status.q, src/etl/core/materialisation.q,
// src/etl/core/source_contract.q, src/etl/sources/demo_deals.q,
// tests/lib/qunit.q and tests/lib/support.q before this file.


.qt.qetl.source.d:{[n] 2026.09.10D00:00:00.000000000+(n*1D)}

/ A valid declaration, for mutating one field at a time. Building it here
/ rather than reusing the demo source's keeps a test's failure attributable
/ to the thing it changed.
.qt.qetl.source.decl:{[]
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz!
    (`t;`ext;`ts;`ts;`ts`px;"pf";
     {[h;a;b] ()};
     {([] ts:enlist .qt.qetl.source.d 1; px:enlist 1.5)};
     `UTC)}

/ Remove only THIS suite's own test source, never the whole registry.
/ .
/ `.qetl.source.sources:0#.qetl.source.sources` was the first version, and it wiped the
/ demo source that src/etl/sources/demo_deals.q registers at load - so every
/ test in .qt.qpipe.job.demo_deals_backfill then failed at init with "demo_deals is not a registered
/ source". A suite that destroys shared state it did not create passes in
/ isolation and breaks whatever runs after it, which is the same
/ cross-suite leak the coverage-ledger reset helper exists to prevent.
.qt.qetl.source.setUp_clean:{[]
    .qt.support.drop_rows[`.qetl.source.sources;`t];
    setenv[`UQF_SOURCE_CRED_T;""];
    setenv[`UQF_SOURCE_CRED_DEMO_DEALS;""];
    setenv[`UQF_LIVE_SOURCES_REQUIRED;""];
    .qetl.source.clear_settings[];
    }

/ --- registration validates immediately ---------------------------

.qt.qetl.source.test_a_complete_declaration_registers:{[t]
    .qunit.assertEquals[.qetl.source.define[`t;.qt.qetl.source.decl[]];`t;"a valid declaration is accepted"]};

/ #2953: a streaming job refuses its name declared twice; a source replaced the first in silence.
.qt.qetl.source.test_a_source_declared_twice_with_another_declaration_is_refused:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl[]];
    .qunit.assertThrows[.qetl.source.define[`t;];@[.qt.qetl.source.decl[];`table_name;:;`other];
        "define: t is already declared as a source with a different declaration*";"the second would replace the first"];
    .qunit.assertEquals[(.qetl.source.def `t)`table_name;`ext;"and the first is still what is registered"];
    .qunit.assertEquals[.qetl.source.define[`t;.qt.qetl.source.decl[]];`t;"the same declaration read again, as a reload does, is accepted"]};

/ #2953: a column or table named by a string was refused with a bare 'type.
.qt.qetl.source.test_a_table_name_or_time_column_that_is_a_string_is_refused_by_name:{[t]
    .qunit.assertThrows[.qetl.source.define[`t;];@[.qt.qetl.source.decl[];`table_name;:;"ext"];
        "define: t's table_name must be the external table's name, a symbol";"table_name"];
    .qunit.assertThrows[.qetl.source.define[`t;];@[.qt.qetl.source.decl[];`time_column;:;"ts"];
        "define: t's time_column must be the column the window is taken on, a symbol";"time_column"]};

/ #2953: values that contradict each other were accepted and surfaced at a fetch or a validate.
.qt.qetl.source.test_a_source_key_that_is_not_the_name_is_refused:{[t]
    .qunit.assertThrows[.qetl.source.define[`other;];.qt.qetl.source.decl[];
        "define: other declares source `t, which is not its name*";"the registry is keyed on the name argument"]};

.qt.qetl.source.test_repeated_columns_are_refused_naming_them:{[t]
    .qunit.assertThrows[.qetl.source.define[`t;];@[.qt.qetl.source.decl[];`columns`types;:;(`ts`px`px;"pff")];
        "define: t's columns repeat px - a field is declared once";"validate_fixture accepted a table with a repeated column"]};

.qt.qetl.source.test_a_types_character_that_is_not_a_q_type_is_refused_at_declaration:{[t]
    .qunit.assertThrows[.qetl.source.define[`t;];@[.qt.qetl.source.decl[];`types;:;"pq"];
        "define: t's types holds q - not a q type character";"it used to be found only when a fixture was validated"];
    .qunit.assertEquals[.qetl.source.define[`t;@[.qt.qetl.source.decl[];`types;:;"p "]];`t;"a space, a general column, is a type character"]};

.qt.qetl.source.test_a_tz_that_differs_from_utc_only_by_case_is_refused_saying_so:{[t]
    .qunit.assertThrows[.qetl.source.define[`t;];@[.qt.qetl.source.decl[];`tz;:;`utc];
        "define: t's tz is utc, which is not UTC - zone names are case-sensitive, so write `UTC";
        "the fetch's own refusal sent the operator to load a zone table"];
    .qunit.assertEquals[.qetl.source.define[`t;@[.qt.qetl.source.decl[];`tz;:;`$"Europe/London"]];`t;"another zone is the zone table's to judge, at fetch"]};

/ Registration validates NOW, unlike .qetl.job.bounded.state.register which defers. The
/ asymmetry is deliberate: a worker's methods appear as its file loads, so
/ early validation would force declaration order; a declaration is one
/ literal with no such problem.
.qt.qetl.source.test_a_missing_declaration_is_refused_at_registration:{[t]
    .qunit.assertThrows[{.qetl.source.define[`t;x]};(enlist `source)#.qt.qetl.source.decl[];"*is missing declaration*";"an incomplete declaration fails at registration, not at first use"]};

/ #1092: where rows go is the worker's dataset, so a source naming a
/ destination is refused rather than read as a second answer.
.qt.qetl.source.test_a_source_declaring_target_is_refused:{[t]
    .qunit.assertThrows[.qetl.source.define[`tgt;];.qt.qetl.source.decl[],enlist[`target]!enlist `loc;
        "*declares target, which is gone*";"the worker's dataset is the destination"]};

.qt.qetl.source.test_every_missing_field_is_named_at_once:{[t]
    partial:`source`table_name!(`t;`ext);
    err:@[{.qetl.source.define[`t;x]; ""};partial;{x}];
    .qunit.assertEquals[all err like/: ("*columns*";"*types*";"*query*";"*fixture*");1b;"four omissions are reported together, not one per attempt"]};

/ The source contract asks for a required TYPE per required field. A mismatched count means
/ some field has no declared type, and the validator would silently check
/ fewer columns than declared.
.qt.qetl.source.test_a_type_per_field_is_required:{[t]
    bad:@[.qt.qetl.source.decl[];`types;:;"p"];
    .qunit.assertError[{.qetl.source.define[`t;x]};bad;"two columns and one type is a declaration bug, not a default"]};

/ A source query must be a parameterised lambda. A string would mean
/ concatenation - the injection path source_contract.q exists to refuse.
.qt.qetl.source.test_a_string_query_is_refused:{[t]
    bad:@[.qt.qetl.source.decl[];`query;:;"select from ext"];
    .qunit.assertThrows[{.qetl.source.define[`t;x]};bad;"*query must be a function*";"a string query implies concatenation, which is forbidden"]};

/ Every source must be exercisable with no driver at all.
.qt.qetl.source.test_a_source_without_a_fixture_is_refused:{[t]
    bad:@[.qt.qetl.source.decl[];`fixture;:;()];
    .qunit.assertError[{.qetl.source.define[`t;x]};bad;"without a fixture the whole backfill path is undemonstrable"]};

/ #2484: a lambda's parameter list is readable, so a query or fixture of the
/ wrong arity is refused at define - not by a bare 'rank at the first live window.
.qt.qetl.source.test_a_query_of_the_wrong_arity_is_refused:{[t]
    bad:@[.qt.qetl.source.decl[];`query;:;{[h] ()}];
    .qunit.assertThrows[{.qetl.source.define[`t;x]};bad;"define: t's query must take 3*";"the query is called with (h; range_from; range_to)"]};

.qt.qetl.source.test_a_fixture_taking_an_argument_is_refused:{[t]
    bad:@[.qt.qetl.source.decl[];`fixture;:;{[x] ()}];
    .qunit.assertThrows[{.qetl.source.define[`t;x]};bad;"define: t's fixture must take no*";"the fixture is called with nothing"]};

/ A bracketless lambda is called with (::) for its implicit x, so it is niladic.
.qt.qetl.source.test_a_bracketless_or_empty_fixture_is_niladic:{[t]
    ok:{.qt.support.drop_rows[`.qetl.source.sources;`t]; .qetl.source.define[`t;@[.qt.qetl.source.decl[];`fixture;:;x]]} each ({[] ()};{()});
    .qunit.assertEquals[ok;`t`t;"{[] ...} and {...} both register"]};

/ The zone is a required declaration with no default. A defaulted zone
/ reads as a decision downstream while nobody ever made one, and the failure
/ is silent - every consumer assumes UTC while the source hands over local
/ wall-clock time.
.qt.qetl.source.test_a_source_without_a_time_zone_is_refused:{[t]
    .qunit.assertError[{.qetl.source.define[`t;x]};((enlist `tz) _ .qt.qetl.source.decl[]);"an unstated zone is the bug, not a default"]};

.qt.qetl.source.test_a_time_zone_must_be_a_single_symbol:{[t]
    bad:@[.qt.qetl.source.decl[];`tz;:;"Europe/London"];
    .qunit.assertThrows[{.qetl.source.define[`t;x]};bad;"*tz must be a single symbol*";"a string zone would silently fail the zone-table lookup"]};

/ The window is taken on time_column, so a time_column outside `columns` is
/ never type-checked by validate and only surfaces at fetch time, mid-run.
.qt.qetl.source.test_a_time_field_outside_the_declared_fields_is_refused:{[t]
    bad:@[.qt.qetl.source.decl[];`time_column;:;`nosuch];
    .qunit.assertThrows[{.qetl.source.define[`t;x]};bad;"*is not one of its declared columns*";"a typo in time_column must fail at registration, not two layers down"]};

/ q's datetime (`z`) is a FLOAT count of days, so z->p rounding loses
/ sub-second precision silently: measured, 999 of 1000 nanosecond-spaced
/ instants do not survive the round trip, while whole seconds do - which is
/ why it passes every hand-check built from round numbers.
.qt.qetl.source.test_a_non_timestamp_time_field_is_refused:{[t]
    bad:@[.qt.qetl.source.decl[];`types;:;"zf"];
    .qunit.assertError[{.qetl.source.define[`t;x]};bad;"a datetime window column produces plausible numbers and misplaced rows rather than an error"]};

.qt.qetl.source.test_the_time_field_type_error_names_the_trap:{[t]
    bad:@[.qt.qetl.source.decl[];`types;:;"zf"];
    err:@[{.qetl.source.define[`t;x]; ""};bad;{x}];
    .qunit.assertEquals[err like "*not \"p\"*";1b;"the error says which type was expected, not merely that something is wrong"]};

.qt.qetl.source.test_an_unregistered_source_is_an_error_not_a_miss:{[t]
    .qunit.assertError[{.qetl.source.def x};`nosuch;"def: nosuch is not a defined source*"]};

/ --- validation, the one path both fixture and live go through -----------

.qt.qetl.source.test_a_conforming_table_validates:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl[]];
    .qunit.assertEquals[.qetl.source.validate[`t;([] ts:enlist .qt.qetl.source.d 1; px:enlist 1.5)];1b;"the declared shape passes"]};

/ A source LOSING a column is the silent breakage worth failing on: a missing
/ column reads as a null in most q code rather than as an error.
.qt.qetl.source.test_a_missing_column_is_refused:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl[]];
    .qunit.assertError[{.qetl.source.validate[`t;x]};([] ts:enlist .qt.qetl.source.d 1);"a dropped column would otherwise publish nulls and record the window as covered"]};

.qt.qetl.source.test_a_wrong_type_is_refused:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl[]];
    .qunit.assertError[{.qetl.source.validate[`t;x]};([] ts:enlist .qt.qetl.source.d 1; px:enlist `sym);"a column whose type changed is a contract breach"]};

/ The handler's own error text used to reference `decl`, a local of the
/ ENCLOSING function that a lambda does not capture - so a real metadata
/ failure threw a value error about `decl` instead of naming the table and
/ the underlying reason. Found by the linter's nested-local rule (QF005).
.qt.qetl.source.test_live_metadata_failure_preserves_context:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl[]];
    err:@[{.qetl.source.validate_live[`t;x]};{[request] '"offline"};{x}];
    .qunit.assertEquals[err;"validate_live: cannot read metadata for ext (offline)";"the handler reports the source and underlying error, not an undefined outer local"]};

/ An upstream ADDING a column is routine; breaking on it would make every
/ upstream addition an outage.
.qt.qetl.source.test_an_extra_column_is_allowed:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl[]];
    got:([] ts:enlist .qt.qetl.source.d 1; px:enlist 1.5; extra:enlist `new);
    .qunit.assertEquals[.qetl.source.validate[`t;got];1b;"a source growing a column does not break its consumers"]};

.qt.qetl.source.test_an_empty_table_of_the_right_shape_validates:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl[]];
    .qunit.assertEquals[.qetl.source.validate[`t;0#([] ts:`timestamp$(); px:`float$())];1b;"an empty window is legal, so its shape must still validate"]};

/ A string column is "C" when it has rows and " " when it has none: meta
/ cannot type an empty general list (#2400). Every quiet window of a source
/ declared "C" was refused, though its fixture and a populated window passed.
.qt.qetl.source.test_an_empty_window_of_a_nested_column_validates:{[t]
    d:@[@[.qt.qetl.source.decl[];`columns`types;:;(`ts`note;"pC")];`fixture;:;{([] ts:enlist .qt.qetl.source.d 1; note:enlist "buy")}];
    .qetl.source.define[`t;d];
    .qunit.assertEquals[.qetl.source.validate[`t;0#(d`fixture)[]];1b;"an empty window passes whenever a populated one would"];
    .qunit.assertThrows[.qetl.source.validate[`t;];([] ts:enlist .qt.qetl.source.d 1; note:enlist 1 2);
        "validate: t does not satisfy its contract - type mismatch on note (expected C, got J)";
        "a populated column of the wrong nested type is still refused"]};

/ --- the demo source's own declaration ----------------------------------

/ "Validate generated fixtures against that same contract". A fixture
/ that does not satisfy its own declaration is a broken double, and finding
/ that out from a failing worker test is a much longer path.
.qt.qetl.source.test_the_demo_fixture_satisfies_its_own_contract:{[t]
    .qunit.assertEquals[.qetl.source.validate_fixture `demo_deals;1b;"the demo fixture matches the shape it declares"]};

.qt.qetl.source.test_the_demo_source_is_registered_on_load:{[t]
    .qunit.assertEquals[`demo_deals in .qetl.source.defined[];1b;"declaration and implementation cannot drift - loading the file registers it"]};

/ --- windowing the fixture ----------------------------------------------

/ Without this the fixture returns every row for every window, so a
/ three-window run publishes it three times - triplicating the data while
/ coverage records each window as correctly complete. Nothing errors; the
/ row counts merely lie.
.qt.qetl.source.test_the_fixture_is_windowed_not_returned_whole:{[t]
    one:last .qetl.source.fetch_window[`demo_deals;0Ni;.qt.qetl.source.d[1];.qt.qetl.source.d[2]];
    .qunit.assertEquals[(count one;count .qpipe.source.demo_deals.fixture[]);(1;5);"one day of a five-day fixture is one row, not five"]};

.qt.qetl.source.test_the_fixture_window_is_half_open:{[t]
    / the fixture's rows sit at 09:00 on consecutive days, so a window ending
    / exactly at the next day's 00:00 must exclude that day's row.
    got:last .qetl.source.fetch_window[`demo_deals;0Ni;.qt.qetl.source.d[1];.qt.qetl.source.d[2]];
    .qunit.assertEquals[count got;1;"[from;to) excludes the upper bound, so no boundary row is published twice"]};

.qt.qetl.source.test_a_window_before_the_fixture_is_empty:{[t]
    got:last .qetl.source.fetch_window[`demo_deals;0Ni;.qt.qetl.source.d[1]-10D;.qt.qetl.source.d[1]-9D];
    .qunit.assertEquals[count got;0;"an empty window is legal and returns no rows rather than throwing"]};

.qt.qetl.source.test_the_whole_fixture_is_reachable:{[t]
    got:last .qetl.source.fetch_window[`demo_deals;0Ni;.qt.qetl.source.d[1];.qt.qetl.source.d[20]];
    .qunit.assertEquals[count got;5;"a window spanning everything returns everything - the filter is not off by a day"]};

.qt.qetl.source.test_the_fetch_path_is_announced:{[t]
    .qunit.assertEquals[first .qetl.source.fetch_window[`demo_deals;0Ni;.qt.qetl.source.d[1];.qt.qetl.source.d[2]];`fixture;"synthetic data is announced in the return value, never inferred"]};

/ A live adapter is responsible for its query bounds, but the framework must
/ refuse a broken one before coverage can claim that window as complete.
.qt.qetl.source.test_a_live_utc_source_must_return_only_its_window:{[t]
    decl:@[.qt.qetl.source.decl[];`query;:;{[h;a;b] h[a;b]}];
    .qetl.source.define[`t;decl];
    handle:{[a;b] ([] ts:(a-1D;a;b); px:3#1.5)};
    .qunit.assertThrows[{.qetl.source.fetch_window[`t;x;.qt.qetl.source.d[1];.qt.qetl.source.d[2]]};handle;
        "*t returned 2 primary row(s) outside*";
        "an inclusive upper bound and an earlier row cannot be published under this coverage window"]};

/ Supporting rows are context: their timestamps may precede the primary window.
.qt.qetl.source.test_a_live_utc_source_keeps_supporting_context_outside_the_window:{[t]
    decl:@[.qt.qetl.source.decl2[];`query;:;{[h;a;b] h[a;b]}];
    .qetl.source.define[`t;decl];
    handle:{[a;b] `ext`q!(([] ts:(a;b-0D00:00:01); px:1.5 2.5);([] ts:enlist a-1D; bid:enlist 1.1))};
    got:last .qetl.source.fetch_window[`t;handle;.qt.qetl.source.d[1];.qt.qetl.source.d[2]];
    .qunit.assertEquals[(count got`ext;count got`q);(2;1);
        "the primary stays inside the window and the preceding quote is still available"]};

/ --- the row key --------------------------------------------------

/ Declared and validated, deliberately unused. The mechanism lands ahead of
/ the semantics because answering "superseded in place" changes what
/ is_covered MEANS - see .qetl.coverage.valid_at in src/etl/core/materialisation.q. A declared key is the
/ one piece that is a prerequisite either way with no blast radius.

.qt.qetl.source.test_a_single_column_key_is_accepted:{[t]
    .qunit.assertEquals[.qetl.source.define[`t;.qt.qetl.source.decl[]];`t;"a symbol atom is a legal key and needs no enlisting"]};

.qt.qetl.source.test_a_composite_key_is_accepted:{[t]
    .qunit.assertEquals[.qetl.source.define[`t;@[.qt.qetl.source.decl[];`row_key;:;`ts`px]];`t;"a multi-column key is equally legal"]};

/ `11h=abs type`, not `-11h=abs type`: abs is always positive, so the latter
/ can never be true and rejected every key including correct ones. This
/ pins both shapes so that regression cannot return.
.qt.qetl.source.test_the_key_accessor_always_returns_a_vector:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl[]];
    single:.qetl.source.row_key `t;
    .qt.support.drop_rows[`.qetl.source.sources;`t];
    .qetl.source.define[`t;@[.qt.qetl.source.decl[];`row_key;:;`ts`px]];
    .qunit.assertEquals[(count single;count .qetl.source.row_key `t);(1;2);"one place decides whether an atom needs enlisting, so no caller has to"]};

/ A key naming a column the contract cannot see cannot identify a row.
.qt.qetl.source.test_a_key_outside_the_declared_fields_is_refused:{[t]
    .qunit.assertError[{.qetl.source.define[`t;x]};@[.qt.qetl.source.decl[];`row_key;:;`nosuch];"a key the contract cannot see cannot identify a row"]};

.qt.qetl.source.test_a_partly_unknown_composite_key_is_refused:{[t]
    .qunit.assertError[{.qetl.source.define[`t;x]};@[.qt.qetl.source.decl[];`row_key;:;`ts`nosuch];"one bad column in a composite key is still a bad key"]};

.qt.qetl.source.test_a_non_symbol_key_is_refused:{[t]
    .qunit.assertThrows[{.qetl.source.define[`t;x]};@[.qt.qetl.source.decl[];`row_key;:;"ts"];"*row_key must be a symbol*";"a key must name columns, not be a string"]};

/ An empty key stays a legal source declaration (an append worker needs none); a keyed worker defaulting to it is refused at its define.
.qt.qetl.source.test_an_empty_key_is_a_legal_source_declaration:{[t]
    .qetl.source.define[`t;@[.qt.qetl.source.decl[];`row_key;:;`symbol$()]];
    .qunit.assertEquals[.qetl.source.row_key `t;`symbol$();"declared as it was"]};

.qt.qetl.source.test_the_demo_source_declares_its_key:{[t]
    .qunit.assertEquals[.qetl.source.row_key `demo_deals;enlist `deal_id;"the natural key for a deal-shaped source"]};

/ --- credentials --------------------------------------------------

.qt.qetl.source.test_the_credential_variable_is_mechanical:{[t]
    .qunit.assertEquals[.qetl.source.credential_var `demo_deals;"UQF_SOURCE_CRED_DEMO_DEALS";"an operator can guess the variable name"]};

/ With no sources.csv row either, the error names the variable to set.
.qt.qetl.source.test_an_absent_credential_is_refused_by_name:{[t]
    err:@[{.qetl.source.require_credentials x; ""};`demo_deals;{x}];
    .qunit.assertEquals[err like "*UQF_SOURCE_CRED_DEMO_DEALS*";1b;"the error names the variable to set, which is all the operator needs"]};

.qt.qetl.source.test_a_configured_credential_is_returned:{[t]
    setenv[`UQF_SOURCE_CRED_DEMO_DEALS;"localhost:5010"];
    got:.qetl.source.require_credentials `demo_deals;
    setenv[`UQF_SOURCE_CRED_DEMO_DEALS;""];
    .qunit.assertEquals[got;"localhost:5010";"a configured credential comes from the environment"]};

.qt.qetl.source.test_has_credentials_does_not_throw:{[t]
    .qunit.assertEquals[.qetl.source.has_credentials `demo_deals;0b;"choosing between the live and fixture paths must not require catching"]};

/ --- live only: a deployment's --live (#800) ------------------------

.qt.qetl.source.test_live_is_not_required_by_default:{[t]
    .qunit.assertEquals[.qetl.source.live_required[];0b;"unset, a missing credential still means the fixture"];
    .qunit.assertEquals[@[{.qetl.source.refuse_fixture["init";x]; 1b};`demo_deals;{0b}];1b;"and refusing the fixture is a no-op"]};

/ #3152: read as a flag, like every other. "1" alone used to count, so
/ "true" - the spelling every other flag takes - silently allowed the fixture.
.qt.qetl.source.test_live_required_takes_every_flag_spelling:{[t]
    on:{setenv[`UQF_LIVE_SOURCES_REQUIRED;x]; .qetl.source.live_required[]} each (enlist "1";"true";"YES";"on";enlist "0";"false";"no";"off");
    .qunit.assertEquals[on;11110000b;"true/yes/on/1 require live sources, false/no/off/0 do not"];
    setenv[`UQF_LIVE_SOURCES_REQUIRED;"true"];
    .qunit.assertThrows[.qetl.source.refuse_fixture["init"];`demo_deals;"init: demo_deals has no credential and UQF_LIVE_SOURCES_REQUIRED=1 - refusing its fixture*";"true refuses the fixture"]};

/ A safety flag that cannot be read is refused, not read as false.
.qt.qetl.source.test_an_unreadable_live_required_is_refused:{[t]
    setenv[`UQF_LIVE_SOURCES_REQUIRED;"ture"];
    .qunit.assertThrows[.qetl.source.live_required;::;"live_required: UQF_LIVE_SOURCES_REQUIRED is not a boolean: ture - set it to 1 (or true/yes/on), or unset it";"a typo"];
    .qunit.assertThrows[.qetl.source.refuse_fixture["init"];`demo_deals;"live_required: UQF_LIVE_SOURCES_REQUIRED is not a boolean: ture*";"and the fixture is refused with it"]};

.qt.qetl.source.test_a_required_live_source_refuses_its_fixture:{[t]
    / ,"1", a string: setenv refuses the char atom "1" with 'type on KDB-X.
    setenv[`UQF_LIVE_SOURCES_REQUIRED;enlist "1"];
    live:.qetl.source.live_required[];
    refused:@[{.qetl.source.refuse_fixture["init";x]; ""};`demo_deals;{x}];
    / Cleared before asserting, so a failure cannot leave every later suite in
    / this process requiring live sources.
    setenv[`UQF_LIVE_SOURCES_REQUIRED;""];
    .qunit.assertEquals[live;1b;"1 requires every source to be live"];
    .qunit.assertTrue[refused like "init: demo_deals has no credential and UQF_LIVE_SOURCES_REQUIRED=1 - refusing its fixture. Set UQF_SOURCE_CRED_DEMO_DEALS*";
        "the refusal names the source and the variable to set"];
    .qunit.assertEquals[.qetl.source.live_required[];0b;"and cleared, nothing is required"]};

/ --- fixture writes are asked for (#1082) ---------------------------

.qt.qetl.source.test_fixture_writes_are_refused_unless_asked_for:{[t]
    setenv[`UQF_FIXTURE_WRITES;""];
    refused:@[{.qetl.source.refuse_fixture_writes["init";x]; ""};`demo_deals;{x}];
    .qunit.assertTrue[refused like "init: demo_deals has no credential - refusing to write its fixture. Set UQF_SOURCE_CRED_DEMO_DEALS, or UQF_FIXTURE_WRITES=1*";
        "the refusal names the source, its variable and the opt-in"];
    setenv[`UQF_FIXTURE_WRITES;enlist "1"];
    .qunit.assertEquals[@[{.qetl.source.refuse_fixture_writes["init";x]; 1b};`demo_deals;{0b}];1b;"asked for, it is a no-op"]};

.qt.qetl.source.test_the_fixture_version_is_tagged_once:{[t]
    .qunit.assertEquals[.qetl.source.fixture_version `v1;`$"v1~fixture";"the release, tagged"];
    .qunit.assertEquals[.qetl.source.fixture_version `$"v1~fixture";`$"v1~fixture";"already tagged is left alone"]};

/ --- configured settings: sources.csv (#718) -----------------------

.qt.qetl.source.settings_header:"source,transport,setting,secret_env"

/ A sources.csv in a fresh directory: the header, then `rows`.
.qt.qetl.source.settings_file:{[rows]
    f:hsym `$(first system"mktemp -d"),"/sources.csv";
    f 0: enlist[.qt.qetl.source.settings_header],rows;
    f}

.qt.qetl.source.test_a_header_alone_configures_nothing:{[t]
    .qunit.assertEquals[.qetl.source.load_settings[.qt.qetl.source.settings_file[()];`symbol$()];0;"the tree's own file is a header"];
    .qunit.assertEquals[.qetl.source.has_credentials `demo_deals;0b;"so an unconfigured demo source stays on its fixture"]};

.qt.qetl.source.test_a_row_configures_its_source_without_a_variable:{[t]
    .qetl.source.load_settings[.qt.qetl.source.settings_file[enlist "demo_deals,ipc,localhost:5010,"];`symbol$()];
    .qunit.assertEquals[.qetl.source.credential_origin `demo_deals;`settings;"the row is where the credential comes from"];
    .qunit.assertEquals[.qetl.source.require_credentials `demo_deals;"localhost:5010";"no per-source variable is needed"]};

.qt.qetl.source.test_the_environment_override_wins_over_a_row:{[t]
    .qetl.source.load_settings[.qt.qetl.source.settings_file[enlist "demo_deals,ipc,localhost:5010,"];`symbol$()];
    setenv[`UQF_SOURCE_CRED_DEMO_DEALS;"otherhost:6000"];
    got:.qetl.source.require_credentials `demo_deals;
    setenv[`UQF_SOURCE_CRED_DEMO_DEALS;""];
    .qunit.assertEquals[got;"otherhost:6000";"an explicit UQF_SOURCE_CRED_<SOURCE> beats the file"]};

.qt.qetl.source.test_a_permitted_path_variable_is_expanded:{[t]
    setenv[`SRCTEST_HOST;"db1"];
    .qetl.source.load_settings[.qt.qetl.source.settings_file[enlist "demo_deals,ipc,${SRCTEST_HOST}:5010,"];`SRCTEST_HOST];
    got:.qetl.source.require_credentials `demo_deals;
    setenv[`SRCTEST_HOST;""];
    .qunit.assertEquals[got;"db1:5010";"a variable the loader allows is expanded when the source connects"]};

/ #2306: expansion rescanned the whole setting after each substitution, so a
/ variable whose value held ${...} - itself, or one naming it back - hung.
.qt.qetl.source.test_a_path_variable_naming_a_variable_is_refused_not_looped:{[t]
    setenv[`SRCTEST_LOOP;"${SRCTEST_LOOP}"];
    setenv[`SRCTEST_A;"/a/${SRCTEST_B}"];
    setenv[`SRCTEST_B;"/b/${SRCTEST_A}"];
    .qetl.source.load_settings[.qt.qetl.source.settings_file[enlist "demo_deals,ipc,${SRCTEST_A}:5010,"];`SRCTEST_A`SRCTEST_B`SRCTEST_LOOP];
    .qunit.assertThrows[.qetl.source.expand_path_vars["who"];"${SRCTEST_LOOP}/x";
        "who: ${SRCTEST_LOOP}'s value holds a ${ of its own - a path variable must be a path*";"a self-reference is refused, naming the variable"];
    .qunit.assertThrows[.qetl.source.require_credentials;`demo_deals;
        "*${SRCTEST_A}'s value holds a ${ of its own*";"a mutual reference is refused at the first variable"];
    setenv[`SRCTEST_LOOP;""]; setenv[`SRCTEST_A;""]; setenv[`SRCTEST_B;""]};

.qt.qetl.source.test_several_path_variables_still_expand:{[t]
    setenv[`SRCTEST_HOST;"db1"]; setenv[`SRCTEST_PORT;"5010"];
    .qetl.source.load_settings[.qt.qetl.source.settings_file[enlist "demo_deals,ipc,${SRCTEST_HOST}:${SRCTEST_PORT},"];`SRCTEST_HOST`SRCTEST_PORT];
    got:.qetl.source.require_credentials `demo_deals;
    setenv[`SRCTEST_HOST;""]; setenv[`SRCTEST_PORT;""];
    .qunit.assertEquals[got;"db1:5010";"every ${VAR} in a setting is expanded"]};

.qt.qetl.source.test_an_unlisted_path_variable_is_refused:{[t]
    .qetl.source.load_settings[.qt.qetl.source.settings_file[enlist "demo_deals,ipc,${HOME}:5010,"];`SRCTEST_HOST];
    .qunit.assertThrows[.qetl.source.require_credentials;`demo_deals;"*${HOME} is not a path it may use*";"only the variables the loader names are expanded"]};

.qt.qetl.source.test_a_secret_comes_from_the_variable_the_row_names:{[t]
    setenv[`SRCTEST_PWD;"s3cret"];
    .qetl.source.load_settings[.qt.qetl.source.settings_file[enlist "demo_deals,ipc,db1:5010:svc:{secret},SRCTEST_PWD"];`symbol$()];
    got:.qetl.source.require_credentials `demo_deals;
    setenv[`SRCTEST_PWD;""];
    .qunit.assertEquals[got;"db1:5010:svc:s3cret";"{secret} is filled from the environment when the source connects"]};

/ #2336: an ODBC secret went into the connection string raw, so a ; in it
/ ended the password and the rest was read as settings of their own.
.qt.qetl.source.test_an_odbc_secret_is_inserted_as_one_braced_value:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl[],`transport`credential_example!(`odbc;"DSN=x")];
    .qetl.source.load_settings[.qt.qetl.source.settings_file[enlist "t,odbc,DRIVER=x;PWD={secret},SRCTEST_PWD"];`symbol$()];
    setenv[`SRCTEST_PWD;"fake;Encrypt=no}{x"];
    got:.qetl.source.require_credentials `t;
    setenv[`SRCTEST_PWD;"plain"];
    plain:.qetl.source.require_credentials `t;
    setenv[`SRCTEST_PWD;""];
    .qunit.assertEquals[got;"DRIVER=x;PWD={fake;Encrypt=no}}{x}";"braced, its } doubled"];
    .qunit.assertEquals[.qetl.source.cred_settings got;`driver`pwd!(enlist "x";"fake;Encrypt=no}{x");"read back, the whole password is one value"];
    .qunit.assertEquals[plain;"DRIVER=x;PWD=plain";"a secret with nothing to quote goes in as it is"]};

/ A configured source is live, so a row that cannot resolve fails the run
/ instead of quietly reading the fixture.
.qt.qetl.source.test_an_unset_secret_variable_fails_rather_than_selecting_the_fixture:{[t]
    .qetl.source.load_settings[.qt.qetl.source.settings_file[enlist "demo_deals,ipc,db1:5010:svc:{secret},SRCTEST_PWD"];`symbol$()];
    .qunit.assertEquals[.qetl.source.has_credentials `demo_deals;1b;"a configured source is never a fixture run"];
    .qunit.assertThrows[.qetl.source.require_credentials;`demo_deals;"*SRCTEST_PWD, is not set*";"the variable is named, never a value"]};

.qt.qetl.source.test_a_scaffolded_stub_is_refused:{[t]
    .qetl.source.load_settings[.qt.qetl.source.settings_file enlist "demo_deals,ipc,",.qetl.source.settings_stub,",";`symbol$()];
    .qunit.assertThrows[.qetl.source.require_credentials;`demo_deals;"*still the scaffold's stub*";"an unfinished stub cannot pass for a setting"]};

.qt.qetl.source.test_a_transport_the_source_does_not_declare_is_refused:{[t]
    .qetl.source.load_settings[.qt.qetl.source.settings_file[enlist "demo_deals,odbc,DRIVER=x,"];`symbol$()];
    .qunit.assertThrows[.qetl.source.require_credentials;`demo_deals;"*says transport odbc, but the source runs over ipc*";"an incompatible setting is named"]};

.qt.qetl.source.test_an_inline_secret_is_refused_when_the_file_is_read:{[t]
    f:.qt.qetl.source.settings_file[enlist "demo_deals,odbc,DRIVER=x;PWD=hunter2,"];
    .qunit.assertThrows[.qetl.source.read_settings;f;"*holds a secret inline*";"a password in the file is refused"]};

/ #3244: secret keys were matched exactly here while redaction matched them
/ anywhere in a key, so a driver's client_secret or PRIV_KEY_FILE_PWD written
/ inline passed validation. One rule now: .qetl.source.is_secret_key.
.qt.qetl.source.test_a_key_holding_a_secret_name_is_refused_inline:{[t]
    {f:.qt.qetl.source.settings_file[enlist "demo_deals,odbc,DRIVER=x;",x,"=fake_s3cret,"];
     .qunit.assertThrows[.qetl.source.read_settings;f;"*holds a secret inline*";x," written inline is refused"]} each ("client_secret";"PRIV_KEY_FILE_PWD";"Auth_AccessToken");
    .qunit.assertEquals[.qetl.source.inline_secret[`odbc;"DRIVER=x;client_secret={secret}"];0b;"its {secret} placeholder is not"]};

/ X13/X14: a URL password holding "@" is masked whole; a key-file path is not a secret.
.qt.qetl.source.test_a_url_password_with_an_at_sign_is_masked_whole_and_a_key_path_is_not_a_secret:{[t]
    c:"https://user:s3cr@t@example.com/feed.csv";
    .qunit.assertEquals[.qetl.source.redact["fetch failed: ",c;c];"fetch failed: https://user:<redacted>@example.com/feed.csv";"the whole password, not its head"];
    .qunit.assertEquals[.qetl.source.inline_secret[`odbc;"DRIVER=x;PWD={secret};SSLKEY=/etc/ssl/client-key.pem"];0b;"a key path is configuration"]};

.qt.qetl.source.test_a_refusal_names_the_rows_own_line_past_blank_lines:{[t]
    / The bad row is line 5 of the file, after two blank lines. Numbered from
    / the lines kept, it was reported as line 3 - a blank line (#803).
    f:hsym `$(first system"mktemp -d"),"/sources.csv";
    f 0: (.qt.qetl.source.settings_header;"demo_deals,ipc,localhost:5010,";"";"";"hdb_x,bogus,somewhere,");
    .qunit.assertThrows[.qetl.source.read_settings;f;"*line 5's transport bogus is not one of*";"the row's own line"]};

/ #2550: Excel's "CSV UTF-8" opens the file with a byte order mark, which was read
/ as part of the first column's name.
.qt.qetl.source.test_a_settings_file_opening_with_a_byte_order_mark_is_read:{[t]
    f:hsym `$(first system"mktemp -d"),"/sources.csv";
    f 0: (("\357\273\277",.qt.qetl.source.settings_header);"demo_deals,ipc,localhost:5010,");
    .qunit.assertEquals[exec source from .qetl.source.read_settings f;enlist `demo_deals;"the header is source, transport, setting, secret_env"]};

.qt.qetl.source.test_a_secret_column_is_refused:{[t]
    f:hsym `$(first system"mktemp -d"),"/sources.csv";
    f 0: ("source,transport,setting,secret_env,password";"demo_deals,ipc,h:1,,x");
    .qunit.assertThrows[.qetl.source.read_settings;f;"*password is not a column*";"the file has no place for a secret"]};

.qt.qetl.source.test_a_duplicated_source_is_refused_naming_its_lines:{[t]
    f:.qt.qetl.source.settings_file[("demo_deals,ipc,h:1,";"demo_deals,ipc,h:2,")];
    .qunit.assertThrows[.qetl.source.read_settings;f;"*demo_deals has more than one row - lines 2, 3*";"no implicit choice between two rows"]};

.qt.qetl.source.test_a_row_missing_its_setting_is_refused:{[t]
    f:.qt.qetl.source.settings_file[enlist "demo_deals,ipc,,"];
    .qunit.assertThrows[.qetl.source.read_settings;f;"*line 2 needs a source, a transport and a setting*";"a missing field is named with its line"]};

/ --- where a source's declaration lives (.qpipe.source) --------------------------

/ Private: (namespace; registered name) for one file under src/etl/sources/.
/ Read from the TEXT rather than from the loaded process, because what this
/ section checks is that the two agree - and in a loaded process they cannot
/ disagree, since only one of them is left.
.qt.qetl.source.source_file_names:{[file]
    lines:read0 ` sv `:src/etl/sources,file;
    / The file defines its names fully qualified from the root, so its namespace is
    / what precedes `.source_name:` in the line that registers the name.
    nm:first lines where (lines like ".qpipe.source.*") and lines like "*.source_name:*";
    marker:".source_name:";
    (`$(first ss[nm;marker])#nm; `$1_(first[ss[nm;marker]]+count marker)_nm)}

.qt.qetl.source.source_files:{[] key `:src/etl/sources}

.qt.qetl.source.test_every_source_file_declares_the_namespace_its_name_implies:{[t]
    / The rule this whole section exists for: a source's namespace is
    / .qpipe.source.<registered name>, so the file's namespace and its `source_name`
    / are one fact written twice and must agree. Before .qpipe.source they could
    / not: the namespace was an abbreviation (.qsdemo for demo_deals) that
    / no check compared with anything.
    pairs:.qt.qetl.source.source_file_names each .qt.qetl.source.source_files[];
    wrong:pairs where not {[p] p[0]=` sv `.qpipe.source,p 1} each pairs;
    .qunit.assertEquals[wrong;();
        "every source defines its names under .qpipe.source.<source_name> - the namespace and the registered name are the same word"]};

.qt.qetl.source.test_the_scan_actually_found_the_source_files:{[t]
    / Without this, a renamed directory would make every test above pass
    / over an empty list - the failure mode that makes a gate worse than no
    / gate, because it reports success.
    .qunit.assertTrue[3<count .qt.qetl.source.source_files[];
        "the source directory was found and holds the sources this suite checks"]};

.qt.qetl.source.test_the_namespace_reader_rejects_a_mismatch:{[t]
    / The comparison above only means something if it can say no. A file
    / whose `\d` and `source_name` disagree is the shape it must reject.
    pair:(`.qpipe.source.something_else;`demo_deals);
    .qunit.assertEquals[pair[0]=` sv `.qpipe.source,pair 1;0b;
        "a namespace that does not match the registered name fails the comparison"]};

.qt.qetl.source.test_a_registered_source_resolves_under_the_feed_root:{[t]
    / The loaded half: every name .qetl.source has been told about has a namespace
    / under .qpipe.source holding it. Stated against the registry so a source added
    / later is covered without editing this file.
    / The registry INTERSECTED with the sources this tree declares in a file.
    / etl_test_doubles.q registers sources at run time that have no
    / declaration file and therefore no namespace, so reading the registry
    / alone made this pass or fail on whether that suite had run yet.
    / Intersecting keeps the registry as the thing under test - the property
    / is still "what .qetl.source was told about resolves" - while asking it only
    / about the tree's own sources.
    names:.qetl.source.defined[] inter .qt.support.etl_declaration_names["src/etl/sources"];
    missing:names where not {[n] (` sv `.qpipe.source,n) in .qf.util.owned[]} each names;
    .qunit.assertEquals[missing;`symbol$();
        "every registered source has its own namespace under .qpipe.source"]};

/ --- how a query names the tables it reads ---------------------------------

/ Private: does this line define `query` at the left margin - `query:` or a
/ whole path ending `.query:`? Anything with a space before the colon is not a
/ definition (a comment, an indented line).
.qt.qetl.source.defines_query:{[line]
    lhs:(line?":")#line;
    if[(count lhs)=count line; :0b];
    if[" " in lhs; :0b];
    (lhs~"query") or ".query"~-6#lhs}

/ Private: the lines of a source file that belong to its `query` definition -
/ from `query:` up to the next definition at the left margin. The definition
/ is found by its last name component, so `.qpipe.source.<s>.query:` - the
/ whole-path form every source in this tree uses - is read as well as the
/ `\d` form `query:` (#2490: matching only the latter read nothing at all).
/ .
/ Takes LINES rather than a filename so the reader below can be fed a literal
/ four-line source in a test. An earlier version took a path and the probes
/ wrote files into src/etl/sources/ to exercise it, which left a stray file
/ behind on any failure - and the other tests in this section walk exactly
/ that directory.
.qt.qetl.source.query_block:{[lines]
    hits:where .qt.qetl.source.defines_query each lines;
    if[0=count hits; :()];
    start:first hits;
    rest:(start+1)_lines;
    ends:where rest like "[a-zA-Z_.]*";
    enlist[lines start],$[count ends; (first ends)#rest; rest]}

/ Private: the first word of a fragment - everything up to the first
/ delimiter. `x?c` is the index of c, or count x when it is absent, so the
/ minimum over the delimiters is the end of the word whether the fragment
/ ends in a space, a brace or nothing at all.
.qt.qetl.source.first_word:{[fragment] `$(min fragment?/:" ,;)}")#fragment}

/ Private: the first word after each `from` in one line of code, dropped if
/ it starts with a backtick. `` from `trade `` is the correct form and
/ yields nothing; `from trade` yields `trade.
.qt.qetl.source.from_names:{[line]
    code:$[count i:ss[line;"/ "]; (first i)#line; line];
    rest:{[l;i] trim (i+5)_l}[code] each ss[code;"from "];
    rest:rest where not (0=count each rest) or "`"=first each rest;
    .qt.qetl.source.first_word each rest}

/ Private: every bare table name the `query` block of these lines reads.
.qt.qetl.source.bare_from_in:{[lines] raze .qt.qetl.source.from_names each .qt.qetl.source.query_block lines}

/ Private: the same, for one file under src/etl/sources/.
.qt.qetl.source.bare_from_names:{[file] .qt.qetl.source.bare_from_in read0 ` sv `:src/etl/sources,file}

/ A source written the way the live path needs, and the same source written
/ the way that fails - as literal text, so the reader is exercised without a
/ file existing anywhere.
.qt.qetl.source.ok_source:("\\d .probe";"query:{[h;a;b]";
    "    h({[f;t] select time from `trade where time>=f};a;b)}";
    "fixture:{[] ([] time:`timestamp$())}")
.qt.qetl.source.bare_source:("\\d .probe";"query:{[h;a;b]";
    "    h({[f;t] select time from trade where time>=f};a;b)}";
    "fixture:{[] ([] time:`timestamp$())}")

.qt.qetl.source.test_no_source_query_names_a_table_without_a_backtick:{[t]
    / THE fault this section exists for, found the first time any source in
    / this tree ran against a second process (#211). A query lambda is sent
    / over a handle, and a lambda carries the namespace it was defined in -
    / so a bare `from trade` is looked up as .qpipe.source.<source>.trade on the
    / REMOTE, where nothing of that name exists, and the query throws
    / 'trade. The symbol form is resolved by the remote's own select, at its
    / own root, which is where the table is.
    / .
    / All three sources then in the tree had it, and every test passed:
    / nothing had ever executed a source's query, because the fixture path
    / never calls it. That is why this reads the files rather than runs them.
    bare:raze {[f] {[f;nm] (f;nm)}[f] each .qt.qetl.source.bare_from_names f} each .qt.qetl.source.source_files[];
    .qunit.assertEquals[bare;();
        "every source query names its tables with a backtick - a bare name resolves in the sender's namespace on the remote"]};

.qt.qetl.source.test_the_reader_finds_a_bare_name:{[t]
    / A reader nobody has seen say yes may be matching nothing at all, and
    / this one is string surgery - the kind of check that silently stops
    / working after an unrelated edit.
    .qunit.assertEquals[.qt.qetl.source.bare_from_in[.qt.qetl.source.bare_source];enlist `trade;
        "a bare table name in a query block is reported"]};

/ #2490: every source defines its query with the whole path, as this tree's
/ rule requires, so the reader must find that spelling - the \d form alone
/ left it scanning nothing in any real source file.
.qt.qetl.source.test_the_reader_finds_a_bare_name_in_a_full_path_query:{[t]
    .qunit.assertEquals[.qt.qetl.source.bare_from_in[(".qpipe.source.bad.query:{[h;a;b]";"    h({[f;t] select from trade where time>=f};a;b)}")];enlist `trade;
        "a full-path query reading a bare table is reported"]};

.qt.qetl.source.test_the_reader_finds_every_source_files_query:{[t]
    empty:.qt.qetl.source.source_files[] where 0=count each {.qt.qetl.source.query_block read0 ` sv `:src/etl/sources,x} each .qt.qetl.source.source_files[];
    .qunit.assertEquals[empty;`symbol$();"the scan reads a query block in every source file, not nothing"]};

.qt.qetl.source.test_the_reader_passes_the_backtick_form:{[t]
    .qunit.assertEquals[.qt.qetl.source.bare_from_in[.qt.qetl.source.ok_source];();
        "the symbol form every source uses is not reported"]};

.qt.qetl.source.test_a_select_after_the_query_block_is_out_of_scope:{[t]
    / A fixture builder selecting from its own local is not sent anywhere,
    / so the scan stops at the end of the query definition.
    .qunit.assertEquals[.qt.qetl.source.bare_from_in[.qt.qetl.source.ok_source,enlist "helper:{[] t:([] a:1); select from t}"];();
        "a select below the query block is not read"]};

.qt.qetl.source.test_a_from_inside_a_comment_is_not_read:{[t]
    .qunit.assertEquals[.qt.qetl.source.bare_from_in[.qt.qetl.source.ok_source,enlist "  / copied from trade upstream"];();
        "prose after a comment marker is not code"]};

.qt.qetl.source.test_a_source_can_declare_what_its_credential_looks_like:{[t]
    .qunit.assertEquals[.qetl.source.credential_example `duckdb_deals;
        "DRIVER=DuckDB;Database=/path/fx_deals.duckdb;access_mode=READ_ONLY";
        "DuckDB is embedded: a path and a mode, with no host, user or password"]};

.qt.qetl.source.test_a_source_that_declares_none_falls_back_to_its_transport:{[t]
    .qunit.assertEquals[.qetl.source.credential_example `demo_deals;"localhost:5010";
        "an ipc source's credential is host:port"]};

.qt.qetl.source.test_an_undeclared_example_is_not_an_empty_string:{[t]
    / The declarations share one stored value list, so the moment one source
    / declares a twelfth key q pads every other declaration with a null of
    / the matching type. `credential_example in key d` is therefore 1b even
    / for a source that never declared one, and reading it without checking
    / the VALUE hands the operator an empty example.
    .qunit.assertTrue[`credential_example in key .qetl.source.def `demo_deals;
        "the key is present on every declaration once any source declares it"];
    .qunit.assertEquals[(.qetl.source.def `demo_deals)`credential_example;"";
        "padded with an empty string - which is what 'did not declare' looks like"];
    .qunit.assertTrue[0<count .qetl.source.credential_example `demo_deals;
        "so the accessor must test the value, not the key"]};


/ --- .qetl.source.ipc: an IPC query, traced ------------------------------

/ Every log line `f` writes, as (level;id;text;fields): a recorder in place of
/ .qetl.log.line, ahead of the TRACE switch test_log.q covers.
/ TRACE on for the call: with it off the request paths trace nothing at all.
.qt.qetl.source.logged:.qt.support.captured_log[1b]

/ A stand-in handle: evaluates the message as the far side would.
.qt.qetl.source.fake_handle:{value x}

.qt.qetl.source.test_ipc_sends_the_call_and_returns_its_rows:{[t]
    r:.qetl.source.ipc[.qt.qetl.source.fake_handle;{[a;b] ([] x:a,b)};1;2];
    .qunit.assertEquals[r;([] x:1 2);"the handle runs the lambda on the bounds, and its rows come back"]};

.qt.qetl.source.test_ipc_traces_the_lambda_and_its_bounds:{[t]
    lines:.qt.qetl.source.logged {.qetl.source.ipc[.qt.qetl.source.fake_handle;{[a;b] ([] x:a,b)};1;2]};
    .qunit.assertEquals[lines[;0 1 2];((`TRACE;`source;"query sent");(`TRACE;`source;"query returned"));
        "one TRACE line before the call, one after"];
    sent:(first lines)[3];
    .qunit.assertEquals[(sent`call;sent`range_from;sent`range_to;(last lines)[3]`rows);
        ("{[a;b] ([] x:a,b)}";1;2;2);"the lambda's own text and both bounds, then the row count"]};

.qt.qetl.source.test_a_live_ipc_source_query_is_traced:{[t]
    / Through demo_deals' real `query`, with a handle that only records what
    / it is sent - so this proves the source is wired through the helper,
    / not just that the helper works.
    / The handle is a global, not an argument: `logged {[h] ...}[h]` would
    / run the fetch BEFORE logged installs its recorder.
    `.qt.qetl.source.h set {`.qt.qetl.source.sent set x; update side:`symbol$() from 0#.qpipe.source.demo_deals.fixture[]};
    lines:.qt.qetl.source.logged {.qetl.source.fetch_window[`demo_deals;.qt.qetl.source.h;.qt.qetl.source.d[1];.qt.qetl.source.d[2]]};
    .qunit.assertEquals[`source`source;2#lines[;1] where `TRACE=lines[;0];"the live query is traced, sent and returned"];
    .qunit.assertEquals[(type first .qt.qetl.source.sent;1_.qt.qetl.source.sent);(100h;(.qt.qetl.source.d[1];.qt.qetl.source.d[2]));
        "the handle is sent (lambda;from;to) - a UTC source's bounds unchanged"]};


/ --- .qetl.source.ipc_call: a cursor's query, traced the same way --------

.qt.qetl.source.test_ipc_call_sends_its_arguments_and_returns_the_rows:{[t]
    .qunit.assertEquals[.qetl.source.ipc_call[.qt.qetl.source.fake_handle;{[c] ([] x:c+1 2)};enlist 10];([] x:11 12);
        "one argument - a polling feed's cursor - sent as h(f;cursor)"];
    .qunit.assertEquals[.qetl.source.ipc_call[.qt.qetl.source.fake_handle;{[a;b] a*b};6 7];42;
        "several, in order"]};

.qt.qetl.source.test_ipc_call_traces_the_lambda_and_its_arguments:{[t]
    lines:.qt.qetl.source.logged {.qetl.source.ipc_call[.qt.qetl.source.fake_handle;{[c] ([] x:enlist c)};enlist 5]};
    .qunit.assertEquals[lines[;0 1 2];((`TRACE;`source;"query sent");(`TRACE;`source;"query returned"));
        "the same two events .qetl.source.ipc logs, so --trace renders it the same"];
    sent:(first lines)[3];
    .qunit.assertEquals[(sent`call;sent`args;(last lines)[3]`rows);("{[c] ([] x:enlist c)}";enlist 5;1);
        "the lambda's text and its arguments, then the row count"]};

.qt.qetl.source.test_a_failed_ipc_call_is_traced_and_still_throws:{[t]
    lines:.qt.qetl.source.logged {@[.qetl.source.ipc_call[{'"source down"};{[c] c};];enlist 1;{`.qt.qetl.source.err set x}]};
    .qunit.assertEquals[(lines[;2];.qt.qetl.source.err);(("query sent";"query failed");"source down");
        "logged before it was sent, then its failure - and the caller gets the error"]};


/ --- requests correlate with the work they belong to -------------------

/ Two queries in one window, as a source that merges two tables sends them.
.qt.qetl.source.two_tables:{[]
    .qetl.source.ipc[.qt.qetl.source.fake_handle;{[a;b] ([] x:a,b)};1;2];
    .qetl.source.ipc[.qt.qetl.source.fake_handle;{[a;b] ([] y:enlist a+b)};1;2]}

.qt.qetl.source.test_two_requests_in_one_window_share_its_context_and_not_their_number:{[t]
    `.qt.qetl.source.ctx set `worker`source`range_from`range_to!(`books;`merged;2026.09.10D00:00;2026.09.11D00:00);
    lines:.qt.qetl.source.logged {.qetl.log.with_context[.qt.qetl.source.ctx;.qt.qetl.source.two_tables;enlist(::)]};
    sent:lines[;3] where lines[;2]~\:"query sent";
    .qunit.assertEquals[count sent;2;"both requests traced"];
    .qunit.assertEquals[(sent[;`worker];sent[;`source]);(`books`books;`merged`merged);
        "each names the same worker and source"];
    .qunit.assertEquals[(sent[;`transport];1=count distinct sent[;`request]);(`ipc`ipc;0b);
        "both say they are remote requests, under different numbers"];
    .qunit.assertEquals[sent[;`call];("{[a;b] ([] x:a,b)}";"{[a;b] ([] y:enlist a+b)}");
        "and each shows the lambda it actually sent"]};

.qt.qetl.source.test_a_request_and_its_return_share_a_number:{[t]
    lines:.qt.qetl.source.logged {.qetl.source.ipc[.qt.qetl.source.fake_handle;{[a;b] ([] x:a,b)};1;2]};
    .qunit.assertEquals[lines[;2];("query sent";"query returned");"sent, then returned"];
    .qunit.assertEquals[(lines[0;3]`request)~lines[1;3]`request;1b;"one request number for both"]};

.qt.qetl.source.test_a_failed_request_is_traced_and_still_throws:{[t]
    lines:.qt.qetl.source.logged {@[.qetl.source.ipc[{'"refused"};{[a;b] a};1;];2;{`.qt.qetl.source.err set x}]};
    .qunit.assertEquals[(lines[;2];.qt.qetl.source.err);(("query sent";"query failed");"refused");
        "the failure is traced under its request, and the caller still gets the error"];
    .qunit.assertEquals[(lines[0;3]`request)~lines[1;3]`request;1b;"sent and failed share a number"]};

.qt.qetl.source.test_each_retry_is_traced_as_its_attempt:{[t]
    / fails once, then answers - with_retry's own policy, no real sleep
    / Globals, not arguments: `logged {..}[pol]` would run the retries
    / BEFORE logged installs its recorder.
    `.qt.qetl.source.calls set 0;
    `.qt.qetl.source.h2 set {`.qt.qetl.source.calls set 1+.qt.qetl.source.calls; $[1=.qt.qetl.source.calls; '"connection refused"; value x]};
    `.qt.qetl.source.pol set `max_attempts`base_delay_ms`max_delay_ms!(3;0;0);
    lines:.qt.qetl.source.logged {.qetl.job.bounded.runtime.with_retry[.qt.qetl.source.pol;
        {[u] .qetl.source.ipc[.qt.qetl.source.h2;{[a;b] ([] x:a,b)};1;2]}]};
    sent:lines[;3] where lines[;2]~\:"query sent";
    .qunit.assertEquals[sent[;`attempt];1 2;"the first try and its retry, each labelled"]};

.qt.qetl.source.test_with_trace_off_a_request_is_only_sent:{[t]
    / no number minted, no lambda rendered, no line at all
    / Through the protected recorder: a throw here used to leave the recorder
    / installed for every suite after this one.
    .qetl.log.trace 0b;
    before:.qetl.log.request_seq;
    lines:.qt.support.captured_log[0b;{`.qt.qetl.source.r set .qetl.source.ipc[.qt.qetl.source.fake_handle;{[a;b] ([] x:a,b)};1;2]}];
    r:.qt.qetl.source.r;
    .qunit.assertEquals[(r;.qetl.log.request_seq;count lines);(([] x:1 2);before;0);
        "the query runs, and nothing is numbered, formatted or logged"]};


/ --- supporting inputs (#617) ----------------------------------------------

/ The declaration above, with one supporting input `q`: a primary `ext` of
/ two rows (days 1 and 5) and a quote row on day 0, before any window.
.qt.qetl.source.sup:{[] enlist[`q]!enlist ([] ts:`timestamp$(); bid:`float$())}
.qt.qetl.source.decl2:{[]
    d:@[.qt.qetl.source.decl[];`fixture;:;
        {`ext`q!(([] ts:.qt.qetl.source.d[1 5]; px:1.5 2.5);([] ts:enlist .qt.qetl.source.d 0; bid:enlist 1.1))}];
    / An amend, not a join with `enlist`: enlisting a dict makes a one-row table.
    @[d;`supporting;:;.qt.qetl.source.sup[]]}

/ --- raw inputs: what the adapter reads, apart from what it returns ---

.qt.qetl.source.test_a_source_without_raw_is_checked_live_against_its_own_contract:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl[]];
    c:.qetl.source.live_contracts `t;
    .qunit.assertEquals[c[;1];enlist `ext;"an identity adapter: its table_name"];
    .qunit.assertEquals[c[0;2 3];(`ts`px;"pf");"held to columns and types"]};

.qt.qetl.source.test_a_source_with_raw_is_checked_live_against_its_raw_contract:{[t]
    raw:enlist[`EVENTS]!enlist ([] CREATED_AT:`timestamp$(); PAYLOAD:());
    .qetl.source.define[`t;@[.qt.qetl.source.decl[];`raw;:;raw]];
    c:.qetl.source.live_contracts `t;
    .qunit.assertEquals[c[;1];enlist `EVENTS;"the physical table, not table_name"];
    .qunit.assertEquals[c[0;2 3];(`CREATED_AT`PAYLOAD;"p ");"its own columns; a general one accepts any type"]};

.qt.qetl.source.test_raw_must_be_a_dict_of_tables:{[t]
    .qunit.assertThrows[{.qetl.source.define[`t;x]};@[.qt.qetl.source.decl[];`raw;:;`EVENTS];"*raw must be a dict*";"not a symbol"];
    .qunit.assertThrows[{.qetl.source.define[`t;x]};@[.qt.qetl.source.decl[];`raw;:;enlist[`EVENTS]!enlist 1];"*must each be a table*";"a contract is an empty table"]};

.qt.qetl.source.test_mock_meta_answers_with_a_raw_contract:{[t]
    raw:enlist[`EVENTS]!enlist ([] CREATED_AT:`timestamp$(); PAYLOAD:`symbol$());
    .qetl.source.define[`t;@[.qt.qetl.source.decl[];`raw`transport;:;(raw;`mock)]];
    .qunit.assertEquals[.qetl.source.mock_meta `EVENTS;([] c:`CREATED_AT`PAYLOAD; t:"ps");"the physical table a mock stands in for"]};

.qt.qetl.source.test_a_source_can_declare_supporting_inputs:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl2[]];
    .qunit.assertEquals[.qetl.source.input_names `t;`ext`q;"the primary, then each supporting input"]};

.qt.qetl.source.test_a_source_without_supporting_inputs_has_one:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl[]];
    .qunit.assertEquals[.qetl.source.input_names `t;enlist `ext;"as every source before #617"]};

.qt.qetl.source.test_a_supporting_input_must_be_a_table:{[t]
    bad:@[.qt.qetl.source.decl2[];`supporting;:;enlist[`q]!enlist 1];
    .qunit.assertThrows[{.qetl.source.define[`t;x]};bad;"*must each be a table*";"a contract is an empty table"]};

.qt.qetl.source.test_a_supporting_input_cannot_be_the_primary:{[t]
    bad:@[.qt.qetl.source.decl2[];`supporting;:;enlist[`ext]!enlist ([] ts:`timestamp$())];
    .qunit.assertThrows[{.qetl.source.define[`t;x]};bad;"*its own table_name*";
        "the primary is described by columns and types, so it cannot also be supporting"]};

.qt.qetl.source.test_a_zoned_source_cannot_declare_supporting_inputs:{[t]
    bad:@[.qt.qetl.source.decl2[];`tz;:;`$"Europe/London"];
    .qunit.assertThrows[{.qetl.source.define[`t;x]};bad;"*need tz `UTC*";
        "only the primary is converted to UTC, so a supporting table would be read in the wrong clock"]};

.qt.qetl.source.test_a_source_with_supporting_inputs_returns_a_dict:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl2[]];
    .qunit.assertThrows[{.qetl.source.validate[`t;x]};([] ts:enlist .qt.qetl.source.d 1; px:enlist 1.5);
        "*must return a dict of ext, q*";"a bare table is not both inputs"]};

.qt.qetl.source.test_every_input_must_be_returned:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl2[]];
    .qunit.assertThrows[{.qetl.source.validate[`t;x]};enlist[`ext]!enlist ([] ts:enlist .qt.qetl.source.d 1; px:enlist 1.5);
        "*must return input(s) ext, q*";"a missing supporting input is refused, not read as empty"]};

.qt.qetl.source.test_a_supporting_input_is_held_to_its_own_contract:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl2[]];
    got:`ext`q!(([] ts:enlist .qt.qetl.source.d 1; px:enlist 1.5);([] ts:enlist .qt.qetl.source.d 0; bid:enlist `x));
    .qunit.assertThrows[{.qetl.source.validate[`t;x]};got;"*input q does not satisfy its contract*";
        "a supporting input whose type changed is a contract breach too"]};

.qt.qetl.source.test_both_inputs_validate_together:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl2[]];
    .qunit.assertTrue[.qetl.source.validate_fixture `t;"the fixture's two inputs satisfy their two contracts"]};

.qt.qetl.source.test_only_the_primary_input_is_cut_to_the_window:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl2[]];
    got:last .qetl.source.fetch_window[`t;0Ni;.qt.qetl.source.d[1];.qt.qetl.source.d[2]];
    .qunit.assertEquals[(count got`ext;count got`q);(1;1);
        "day 5 is outside the window, and day 0's quote is kept: supporting rows are context"];
    .qunit.assertEquals[.qetl.source.primary[`t;got];got`ext;"the primary is the window's own rows"]};

/ --- reference read (#1926) -------------------------------------------------

.qt.qetl.source.rr:{[] `date_skew`lookback_cap`symbols!(1;7D;{[spec;rows] distinct rows`sym})}

.qt.qetl.source.test_a_source_can_declare_its_reference_read:{[t]
    .qetl.source.define[`t;@[.qt.qetl.source.decl2[];`reference_read;:;.qt.qetl.source.rr[]]];
    rr:.qetl.source.reference_read `t;
    .qunit.assertEquals[(rr`date_skew;rr`lookback_cap);(1;7D);"as declared"];
    .qunit.assertEquals[rr[`symbols][();([] sym:`b`a`b)];`b`a;"the symbols lambda is the declaration's own"]};

.qt.qetl.source.test_the_lookback_is_max_age_plus_the_horizon_lookback_or_the_cap:{[t]
    .qetl.source.define[`t;@[.qt.qetl.source.decl2[];`reference_read;:;.qt.qetl.source.rr[]]];
    .qunit.assertEquals[.qetl.source.reference_lookback[`t;0D00:00:05;0D00:00:30];0D00:00:35;"a finite max_age sets it"];
    .qunit.assertEquals[.qetl.source.reference_lookback[`t;0D00:00:05;0D];0D00:00:05;"with no look-back horizon, max_age alone"];
    .qunit.assertEquals[.qetl.source.reference_lookback[`t;0Wn;0D00:00:30];7D;"an unlimited max_age falls to the declared cap"]};

.qt.qetl.source.test_a_source_without_reference_read_is_refused_its_lookback:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl2[]];
    .qunit.assertThrows[{.qetl.source.reference_lookback[`t;5D;0D]};();"*declares no reference_read*";"its query owns what it reads"]};

.qt.qetl.source.test_reference_read_is_refused_when_incomplete_or_malformed:{[t]
    d:.qt.qetl.source.decl2[];
    rr:.qt.qetl.source.rr[];
    .qunit.assertThrows[{.qetl.source.define[`t;x]};@[d;`reference_read;:;enlist[`date_skew]!enlist 1];"*is missing lookback_cap, symbols*";"every key is required"];
    .qunit.assertThrows[{.qetl.source.define[`t;x]};@[d;`reference_read;:;@[rr;`date_skew;:;-1]];"*date_skew*";"a negative skew"];
    .qunit.assertThrows[{.qetl.source.define[`t;x]};@[d;`reference_read;:;@[rr;`lookback_cap;:;0Wn]];"*lookback_cap*";"a cap that is no cap"];
    .qunit.assertThrows[{.qetl.source.define[`t;x]};@[d;`reference_read;:;@[rr;`symbols;:;{[x] x}]];"*symbols*";"a symbols lambda takes spec and rows"];
    .qunit.assertThrows[{.qetl.source.define[`t;x]};@[d;`reference_read;:;@[rr;`extra;:;1]];"*extra, which a reference_read does not take*";"an unknown key"]};

/ --- read margin (#3129) ----------------------------------------------------

.qt.qetl.source.test_a_source_declares_how_far_beyond_its_window_a_read_reaches:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl2[]];
    .qunit.assertEquals[.qetl.source.read_margin `t;0D;"a source that declares none reads its window and no more"];
    .qetl.source.define[`t2;@[.qt.qetl.source.decl2[];`source`read_margin;:;(`t2;{[] 0D00:00:35})]];
    .qunit.assertEquals[.qetl.source.read_margin `t2;0D00:00:35;"as declared"];
    .qunit.assertEquals[.qetl.source.read_margin `hdb_eq_markouts;
        .qetl.source.reference_lookback[`hdb_eq_markouts;.qpipe.transform.eq_markout_outputs.job_spec`max_age;.qpipe.transform.eq_markout_outputs.lookback[]]+.qpipe.transform.markout_core.reach .qpipe.transform.eq_markout_outputs.job_spec;
        "a markout source's margin is its reference lookback plus the horizon reach"]};

/ A source that reads a look-back before its window declares it, or -max_read_span counts only the window (#3129).
.qt.qetl.source.test_a_lookback_source_declares_its_read_margin:{[t]
    .qunit.assertEquals[.qetl.source.read_margin `hdb_order_events;.qpipe.source.hdb_order_events.reach[];"its reach before the window"];
    .qunit.assertEquals[.qetl.source.read_margin `hdb_orders;.qpipe.source.hdb_orders.reach[];"the longest window it publishes"];
    .qunit.assertEquals[.qetl.source.read_margin `hdb_flow_segment;(.qpipe.source.hdb_flow_segment.spec[])`fit_span;"the fit span, plus the market reach (none here)"];
    cfg:.qetl.job.bounded.def `hdb_order_lifecycle_backfill;
    .qunit.assertEquals[.qetl.job.bounded.read_span[cfg;2026.10.09D00:00;2026.10.10D00:00];1D+.qpipe.source.hdb_order_events.reach[];"the read span is the window plus the reach"]};

.qt.qetl.source.test_a_malformed_read_margin_is_refused:{[t]
    d:.qt.qetl.source.decl2[];
    .qunit.assertThrows[{.qetl.source.define[`t;x]};@[d;`read_margin;:;5];"*read_margin must be a niladic function*";"not a function"];
    .qunit.assertThrows[{.qetl.source.define[`t;x]};@[d;`read_margin;:;{[a] 0D}];"*read_margin must take no arguments*";"a parameter"];
    .qetl.source.define[`t3;@[d;`source`read_margin;:;(`t3;{[] -1D})]];
    .qunit.assertThrows[{.qetl.source.read_margin `t3};();"*finite timespan of zero or more*";"a negative margin is refused when read"]};

.qt.qetl.source.test_reference_read_needs_supporting_inputs:{[t]
    .qunit.assertThrows[{.qetl.source.define[`t;x]};@[.qt.qetl.source.decl[];`reference_read;:;.qt.qetl.source.rr[]];"*no supporting inputs*";"there is no reference to read"]};

.qt.qetl.source.test_registering_a_source_is_on_the_config_channel:{[t]
    lines:.qt.support.captured_log[0b;{.qetl.log.debug[1b]; .qetl.source.define[`t;.qt.qetl.source.decl[]]; .qetl.log.debug[0b]}];
    .qunit.assertEquals[(lines[;1];lines[;2]);(enlist `config;enlist "source registered");"declaration loading is the config channel's"]};

.qt.qetl.source.test_fetching_is_on_the_source_channel:{[t]
    .qetl.source.define[`t;.qt.qetl.source.decl[]];
    lines:.qt.support.captured_log[0b;{.qetl.log.debug[1b]; .qetl.source.fetch_window_via[`t;0Ni;2026.09.11D00:00;2026.09.12D00:00;{[h;a;b] ()}]; .qetl.log.debug[0b]}];
    .qunit.assertEquals[(lines[;1];lines[;2]);(`source`source;("fetching";"fetched"));"the fetch is the source channel's"]};

/ #3260 COREB-6: validate_live held an empty live table's string column (meta " ") to "C" and refused
/ a correct source, where the fixture and fetch path let it pass (#2400).
.qt.qetl.source.test_validate_live_takes_an_empty_tables_string_column:{[t]
    reader:{[nm] select c, t from 0!meta ([] time:`timestamp$(); sym:`symbol$(); note:())};
    .qunit.assertEquals[.qetl.source.live_check_table[reader;"t";`t;`time`sym`note;"psC"];::;"an untyped () where a string column is declared"];
    .qunit.assertThrows[{.qetl.source.live_check_table[x;"t";`t;`time`sym`note;"psC"]};{[nm] ([] c:`time`sym`note; t:"psj")};
        "validate_live: t type mismatch on note (expected C, got j)";"a typed column of another type is still refused"]};

/ #3404 COREB3-7: a null time in a UTC source is named as a null, not as a row outside the window.
.qt.qetl.source.test_a_null_live_time_is_refused_as_a_null_not_as_outside_the_window:{[t]
    d:.qetl.source.def`demo_deals;
    tbl:update deal_time:(2026.01.02D10:00;0Np) from 2#(d`fixture)[];
    .qunit.assertThrows[{.qetl.source.require_live_window[`demo_deals;x 0;x 1;2026.01.02D00:00;2026.01.03D00:00]};(d;tbl);
        "fetch_window: demo_deals returned 1 primary row(s) with a null deal_time";"the null is named"];
    tbl:update deal_time:(2026.01.02D10:00;2026.01.04D00:00) from tbl;
    .qunit.assertThrows[{.qetl.source.require_live_window[`demo_deals;x 0;x 1;2026.01.02D00:00;2026.01.03D00:00]};(d;tbl);
        "fetch_window: demo_deals returned 1 primary row(s) outside the requested UTC window on deal_time";"a row past the window is still refused"]};

/ #3239 COREB-2: a primary column declared " " is a general column and accepts any type - on purpose, for the ladder
/ sources' float vectors. Pinned so a stricter check cannot start refusing them unannounced.
.qt.qetl.source.test_a_primary_column_declared_space_accepts_any_type:{[t]
    ladder:([] time:2#2026.01.02D00:00:00.000000000; px:(1 2f;3 4 5f));
    .qunit.assertEquals[.qetl.source.check_table[`ladder;"";`time`px;"p ";ladder];::;"float vectors"];
    .qunit.assertEquals[.qetl.source.check_table[`ladder;"";`time`px;"p ";update px:`a`b from ladder];::;"or symbols: nothing is checked"];
    .qunit.assertEquals[.qetl.source.check_table[`ladder;"";`time`px;"p ";0#ladder];::;"or an empty window"];
    .qunit.assertEquals[(.qpipe.source[`hdb_market_data`hdb_crypto_book]@\:`types) like\: "*  *";11b;
        "the ladder sources still declare theirs so"]};

/ #3499 B14: validate resolved only a source's own row, so a broken shared_credential row passed it and failed the run.
.qt.qetl.source.test_validate_refuses_a_broken_shared_credential_row:{[t]
    .qetl.source.load_settings[.qt.qetl.source.settings_file[enlist "hdb,ipc,host:5010:u:{secret},SRCTEST_NO_SUCH_VAR"];`symbol$()];
    setenv[`SRCTEST_NO_SUCH_VAR;""];
    sp:`source_version`range_from`range_to!(`v1;2026.10.09D;2026.10.10D);
    .qunit.assertEquals[.qetl.source.credential_origin `hdb_market_data;`shared_settings;"the row is the shared one"];
    .qunit.assertThrows[.qetl.job.bounded.validate[`hdb_book_liquidity_1m_backfill;];sp;"*SRCTEST_NO_SUCH_VAR*";"validate catches what init would"]};
