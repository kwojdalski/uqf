// test_worker_config.q - tests for src/etl/core/worker_config.q (.qetl.cfg),
// the typed configuration layer and its precedence. Load tests/lib/qunit.q,
// tests/lib/support.q and src/etl/core/worker_config.q before this file.


/ Every test starts from a known set of layers. The env layer is NOT set
/ here - it is read live from the process environment, so each test that
/ cares about it sets and unsets its own variable.
.qt.qetl.cfg.setUp_layers:{[]
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[
        `shared`only_override!("from-override";"ov"); / overrides
        `shared`only_yaml!("from-yaml";"ya");         / yaml
        `shared`only_default!("from-default";"de")];  / defaults
    setenv[`UQF_SHARED;""];
    }

/ --- precedence -------------------------------------

/ The whole reason this file exists. An unstated precedence's failure mode is
/ "works on my machine", so it is asserted rather than documented - and
/ asserted by setting the SAME key in two layers, which is the only way the
/ order is observable at all.
.qt.qetl.cfg.test_overrides_beat_yaml:{[t]
    .qunit.assertEquals[.qetl.cfg.raw `shared;"from-override";"process_overrides.csv outranks backfill.yaml"]};

.qt.qetl.cfg.test_yaml_beats_the_code_default:{[t]
    .qetl.cfg.set_layers[()!();(enlist `shared)!enlist "from-yaml";(enlist `shared)!enlist "from-default"];
    .qunit.assertEquals[.qetl.cfg.raw `shared;"from-yaml";"tracked config outranks a code fallback"]};

.qt.qetl.cfg.test_the_environment_beats_every_file_layer:{[t]
    setenv[`UQF_SHARED;"from-env"];
    got:.qetl.cfg.raw `shared;
    setenv[`UQF_SHARED;""];
    .qunit.assertEquals[got;"from-env";"an operator can override tracked config without editing it"]};

/ Provenance, not just the value: "where did this come from" is the question
/ actually asked when a worker misbehaves.
.qt.qetl.cfg.test_explain_names_the_winning_layer:{[t]
    .qunit.assertEquals[first .qetl.cfg.explain `only_yaml;`yaml;"explain reports the source, not only the value"]};

.qt.qetl.cfg.test_an_absent_key_explains_as_none:{[t]
    .qunit.assertEquals[first .qetl.cfg.explain `nothing_sets_this;`none;"an unset key is reported as unset rather than as an empty value from some layer"]};

.qt.qetl.cfg.test_each_layer_is_reachable_on_its_own:{[t]
    .qunit.assertEquals[
        (.qetl.cfg.raw `only_override;.qetl.cfg.raw `only_yaml;.qetl.cfg.raw `only_default);
        ("ov";"ya";"de");
        "a key present in exactly one layer resolves from that layer"]};

/ --- setting one override in a running process ---------------------------

.qt.qetl.cfg.test_set_override_takes_effect_and_says_where_from:{[t]
    .qt.qetl.cfg.setUp_layers[];
    .qunit.assertEquals[.qetl.cfg.set_override[`only_yaml;"now-set"];(`overrides;"now-set");"the override outranks yaml, and the answer names the layer"]};

/ The frontend's old program rebuilt the layers from names that do not exist.
/ The other overrides and the lower layers must survive a single write.
.qt.qetl.cfg.test_set_override_keeps_every_other_layer:{[t]
    .qt.qetl.cfg.setUp_layers[];
    .qetl.cfg.set_override[`added;"x"];
    .qunit.assertEquals[
        (.qetl.cfg.raw `only_override;.qetl.cfg.raw `only_yaml;.qetl.cfg.raw `only_default;.qetl.cfg.raw `added);
        ("ov";"ya";"de";enlist "x");
        "one write adds one key and leaves the rest of every layer alone"]};

/ kola sends a Python str as a symbol. Stored as a symbol, get_flag would
/ compare a symbol list against strings and read "true" as off.
.qt.qetl.cfg.test_set_override_stores_a_symbol_value_as_a_string:{[t]
    .qt.qetl.cfg.setUp_layers[];
    .qetl.cfg.set_override[`flag_from_ipc;`true];
    .qunit.assertEquals[.qetl.cfg.get_flag `flag_from_ipc;1b;"a symbol value is stored as the string every layer holds"]};

.qt.qetl.cfg.test_set_override_accepts_a_string_key:{[t]
    .qt.qetl.cfg.setUp_layers[];
    .qunit.assertEquals[last .qetl.cfg.set_override["string_key";"v"];enlist "v";"a key sent as a char vector is cast to a symbol"]};

.qt.qetl.cfg.test_set_override_refuses_a_key_that_is_not_a_name:{[t]
    .qunit.assertThrows[.qetl.cfg.set_override[;"v"];42;"qetl.cfg.set_override: the key must be*";"a numeric key is refused by name, not stored"]};

.qt.qetl.cfg.test_set_override_refuses_a_value_that_is_not_text:{[t]
    .qunit.assertThrows[.qetl.cfg.set_override[`k;];42;"qetl.cfg.set_override: the value must be*";"a numeric value is refused rather than stored in a string layer"]};

/ --- the environment variable mapping ------------------------------------

.qt.qetl.cfg.test_the_env_name_is_mechanical:{[t]
    .qunit.assertEquals[.qetl.cfg.env_name `backfill_from;"UQF_BACKFILL_FROM";"an operator can guess the variable name without reading the source"]};

/ --- typed getters -------------------------------------------------------

.qt.qetl.cfg.test_a_long_parses:{[t]
    .qetl.cfg.set_layers[()!();()!();(enlist `n)!enlist "500"];
    .qunit.assertEquals[.qetl.cfg.get_long[`n;3j];500j;"a configured count round-trips"]};

.qt.qetl.cfg.test_an_absent_long_is_its_default:{[t]
    .qetl.cfg.set_layers[()!();()!();()!()];
    .qunit.assertEquals[.qetl.cfg.get_long[`n;3j];3j;"an unset optional count is the default"];
    .qunit.assertEquals[count .qetl.cfg.errors;0;"and is not an error"]};

.qt.qetl.cfg.test_a_flag_accepts_the_usual_spellings:{[t]
    .qetl.cfg.set_layers[()!();()!();`a`b`c`d!("true";"1";"YES";"off")];
    .qunit.assertEquals[.qetl.cfg.get_flag each `a`b`c`d;1110b;"true/1/yes are on, off is off, case-insensitively"]};

.qt.qetl.cfg.test_a_flag_is_trimmed_like_a_long:{[t]
    .qetl.cfg.set_layers[()!();()!();`a`b!("true ";" 3")];
    .qunit.assertEquals[(.qetl.cfg.get_flag `a;.qetl.cfg.get_long[`b;0j]);(1b;3j);"surrounding blanks are not a spelling"];
    .qunit.assertEquals[count .qetl.cfg.errors;0;"and not an error"]};

/ Absent means false, so a flag is opt-in. This matters most for dry_run:
/ defaulting it to true would make a misconfigured worker silently do
/ nothing while reporting success.
.qt.qetl.cfg.test_an_absent_flag_is_false_not_an_error:{[t]
    .qunit.assertEquals[.qetl.cfg.get_flag `never_set;0b;"an unset flag is off, so a misconfigured worker does real work rather than none"]};

/ --- accumulated validation ---------------------------------------

/ Reporting one error at a time means finding out over N restarts that a
/ worker was never configured.
.qt.qetl.cfg.test_every_bad_setting_is_reported_at_once:{[t]
    .qetl.cfg.set_layers[()!();()!();`x`y`z!("thre";"maybe";"5")];
    .qetl.cfg.get_long[`x;3j];
    .qetl.cfg.get_flag `y;
    .qetl.cfg.get_long[`z;3j];
    .qunit.assertEquals[count .qetl.cfg.errors;2;"two bad settings produce two messages, not one"]};

.qt.qetl.cfg.test_a_valid_configuration_passes:{[t]
    .qetl.cfg.set_layers[()!();()!();(enlist `n)!enlist "7"];
    .qetl.cfg.get_long[`n;3j];
    .qunit.assertEquals[.qetl.cfg.require_valid[];1b;"nothing wrong, nothing thrown"]};

.qt.qetl.cfg.test_an_invalid_configuration_refuses_to_start:{[t]
    .qetl.cfg.set_layers[()!();()!();(enlist `n)!enlist "thre"];
    .qetl.cfg.get_long[`n;3j];
    .qunit.assertThrows[.qetl.cfg.require_valid;::;"worker config invalid (1 problem(s)): setting n (from the default layer) is not an integer: thre";"refusing to start beats starting with the default silently substituted"]};

/ #3152: "J"$"0W" is 0W, not null, so an infinity read as a real setting -
/ UQF_RETRY_MAX_ATTEMPTS=0W meant retry forever.
.qt.qetl.cfg.test_an_infinite_long_is_malformed:{[t]
    / PeachQ reads "0W" as null (not an integer), KDB-X as 0W (not finite): refused either way.
    / The largest long's spelling is 0W on both.
    .qetl.cfg.set_layers[()!();()!();`a`b`c!("0W";"-0W";"9223372036854775807")];
    .qunit.assertEquals[.qetl.cfg.get_long[;3j] each `a`b`c;3 3 3j;"an infinity is not a count: the default is returned"];
    e:@[.qetl.cfg.require_valid;::;{[e] ssr[e;"not an integer";"not a finite integer"]}];
    .qunit.assertEquals[e;
        "worker config invalid (3 problem(s)): setting a (from the default layer) is not a finite integer: 0W; setting b (from the default layer) is not a finite integer: -0W; setting c (from the default layer) is not a finite integer: 9223372036854775807";
        "and the start is refused, naming each"]};

/ #3259: "J"$ reads "--5" as 5 and "3.7" as 3, so a malformed setting passed as a number.
.qt.qetl.cfg.test_a_long_must_be_written_as_an_integer:{[t]
    .qetl.cfg.set_layers[()!();()!();`a`b`c`d!("--5";"3.7";"+7";" -2 ")];
    .qunit.assertEquals[.qetl.cfg.get_long[;3j] each `a`b`c`d;3 3 7 -2j;"a doubled sign and a fraction are malformed; a sign and digits are not"];
    .qunit.assertEquals[.qetl.cfg.errors;("setting a (from the default layer) is not an integer: --5";"setting b (from the default layer) is not an integer: 3.7");
        "each malformed one is noted, naming its key"]};

/ #3259: a refusal named the environment variable for a value set in another layer,
/ sending an operator to unset a variable that was never set.
.qt.qetl.cfg.test_a_setting_is_named_by_the_layer_that_answers:{[t]
    .qunit.assertEquals[.qetl.cfg.setting_name`only_override;"only_override (from the overrides layer)";"an override"];
    setenv[`UQF_SHARED;"xx"];
    n:.qetl.cfg.setting_name`shared;
    setenv[`UQF_SHARED;""];
    .qunit.assertEquals[n;"shared (UQF_SHARED)";"the variable, when the environment answers"]};
