/ test_run_settings.q - the settings one run or one worker may set (.qetl.settings, #3480).
/ .
/ q owns the vocabulary: every refusal names the key and lists the known ones, and nothing is applied
/ unless everything given is sound. A worker's declared settings come first and -set outranks them.

.qt.qetl.settings.beforeNamespace_define:{[]
    .qetl.source.define[`rs_src;
        `source`table_name`time_column`row_key`columns`types`query`fixture`tz`transport!
        (`rs_src;`trades;`time;`id;`time`id;"pj";{[h;f;t] ([] time:`timestamp$(); id:`long$())};
         {[] ([] time:enlist 2026.10.09D10:00; id:enlist 1)};`UTC;`local)];
    shape:([] time:`timestamp$(); id:`long$());
    .qetl.transform.define[`rs_passthrough;`inputs`output`fn`examples!(
        enlist[`batch]!enlist shape;shape;{[batch] batch};
        enlist `inputs`expected!(enlist[`batch]!enlist ([] time:enlist 2026.10.09D10:00; id:enlist 1);
            ([] time:enlist 2026.10.09D10:00; id:enlist 1)))];
    .qetl.job.bounded.define[`rs_plain;`source`outputs`width`transform!(`rs_src;enlist `rs_plain_out;0D06:00;`rs_passthrough)];
    .qetl.job.bounded.define[`rs_declares;`source`outputs`width`transform`settings!
        (`rs_src;enlist `rs_declares_out;0D06:00;`rs_passthrough;`retry_max_attempts`hdb_lock_wait_seconds`T!(7;1200;45))];
    }

.qt.qetl.settings.setUp_fresh:{[]
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    {setenv[x;""]} each `UQF_RETRY_MAX_ATTEMPTS`UQF_HDB_LOCK_WAIT_SECONDS`UQF_RETRY_BASE_DELAY_MS;
    .qetl.settings.given:(`symbol$())!();
    .qt.qetl.settings.t0:system "T";
    .qt.qetl.settings.g0:system "g";
    }

.qt.qetl.settings.tearDown_restore:{[]
    system "T ",string .qt.qetl.settings.t0;
    system "g ",string .qt.qetl.settings.g0;
    .qetl.cfg.reset[];
    {setenv[x;""]} each `UQF_RETRY_MAX_ATTEMPTS`UQF_HDB_LOCK_WAIT_SECONDS`UQF_RETRY_BASE_DELAY_MS;
    }

.qt.qetl.settings.test_parse_reads_key_value_words:{[]
    .qunit.assertEquals[.qetl.settings.parse["t";("T=30";"hdb_lock_wait_seconds=1800")];`T`hdb_lock_wait_seconds!("30";"1800");"each word is a key and its text"];
    .qunit.assertThrows[{.qetl.settings.parse["t";x]};("T30";"=5";"g=");"t: -set takes KEY=VALUE words, not T30 =5 g=";"words that are not KEY=VALUE are all named"];
    .qunit.assertThrows[{.qetl.settings.parse["t";x]};("T=1";"T=2");"t: -set names T more than once";"a repeated key is refused"];
    .qunit.assertThrows[{.qetl.settings.parse["t";x]};();"t: -set is given with no value*";"no words"]};

.qt.qetl.settings.test_unknown_key_names_it_and_lists_the_known:{[]
    .qunit.assertThrows[{.qetl.settings.require["t";x;0b]};(enlist `tmo)!enlist "5";"t: unknown setting tmo - the settings are T, g, retry_max_attempts, *";"typo named, known keys listed"]};

.qt.qetl.settings.test_workspace_is_refused_as_a_command_line_option:{[]
    .qunit.assertThrows[{.qetl.settings.require["t";x;0b]};(enlist `w)!enlist "512";"t: w (workspace MB) is a q command-line option that neither KDB-X nor PeachQ sets at runtime*";"w cannot be set at runtime"]};

.qt.qetl.settings.test_each_kind_of_value_is_checked:{[]
    bad:{(enlist x)!enlist y};
    .qunit.assertThrows[{.qetl.settings.require["t";x;0b]};bad[`T;"-1"];"t: T -1 is not a whole number of seconds, 0 for none*";"negative timeout"];
    .qunit.assertThrows[{.qetl.settings.require["t";x;0b]};bad[`T;"1.5"];"t: T 1.5 is not*";"fractional timeout"];
    .qunit.assertThrows[{.qetl.settings.require["t";x;0b]};bad[`g;"2"];"t: g 2 is not 0 or 1*";"gc mode out of range"];
    .qunit.assertThrows[{.qetl.settings.require["t";x;0b]};bad[`retry_max_attempts;"0"];"t: retry_max_attempts 0 is not a whole number, 1 or more*";"zero attempts"];
    .qunit.assertThrows[{.qetl.settings.require["t";x;0b]};bad[`hdb_lock_wait_seconds;"0D00:30:00"];"t: hdb_lock_wait_seconds 0D00:30:00 is not a whole number of seconds, 1 or more*";"a timespan is not seconds"];
    .qunit.assertThrows[{.qetl.settings.require["t";x;0b]};bad[`hdb_lock_wait_seconds;"0"];"t: hdb_lock_wait_seconds 0 is not a whole number of seconds, 1 or more*";"zero wait"]};

.qt.qetl.settings.test_every_problem_is_reported_together:{[]
    .qunit.assertThrows[{.qetl.settings.require["t";x;0b]};`T`nope`g!("x";"1";"9");"t: unknown setting nope; T x is not*";"the refusal starts with the unknown key"];
    p:.qetl.settings.problems[`T`nope`g!("x";"1";"9");0b];
    .qunit.assertEquals[(count p;first each 2#1_p);(3;"Tg");"three problems, one refusal"]};

.qt.qetl.settings.test_nothing_is_applied_when_one_is_refused:{[]
    .qunit.assertThrows[{.qetl.settings.start["t";(.qetl.job.bounded.def `rs_plain)`settings;enlist[`set]!enlist ("T=77";"retry_max_attempts=0")]};();"t: retry_max_attempts 0 is not*";"the second is bad"];
    .qunit.assertEquals[system "T";.qt.qetl.settings.t0;"the first, sound one was not applied"];
    .qunit.assertEquals[.qetl.cfg.raw `retry_max_attempts;"";"nor was a config key"]};

.qt.qetl.settings.test_a_run_applies_q_options_and_config:{[]
    r:.qetl.settings.start["t";(.qetl.job.bounded.def `rs_plain)`settings;enlist[`set]!enlist ("T=77";"g=1";"retry_max_attempts=9";"hdb_lock_wait_seconds=1800")];
    .qunit.assertEquals[(system "T";system "g");(77i;1i);"the q options are in force"];
    .qunit.assertEquals[.qetl.cfg.get_long[`retry_max_attempts;3j];9j;"the config setting is read through .qetl.cfg"];
    .qunit.assertEquals[.qetl.io.lock_wait[];0D00:30:00;"the HDB lock wait follows hdb_lock_wait_seconds"];
    .qunit.assertEquals[r`T;"77";"and the settings in force are returned"]};

.qt.qetl.settings.test_hdb_lock_wait_defaults_to_the_constant:{[]
    .qunit.assertEquals[.qetl.io.lock_wait[];.qetl.io.hdb_lock_wait;"no setting: the constant"];
    saved:.qetl.io.hdb_lock_wait;
    .qetl.io.hdb_lock_wait:0D00:00:02;
    w:.qetl.io.lock_wait[];
    .qetl.io.hdb_lock_wait:saved;
    .qunit.assertEquals[w;0D00:00:02;"the constant stays the default and stays assignable"];
    .qetl.cfg.set_override[`hdb_lock_wait_seconds;"soon"];
    .qunit.assertThrows[{.qetl.io.lock_wait[]};();"hdb_lock_wait_seconds must be a whole number of seconds, 1 or more, got soon";"a malformed setting is refused, not ignored"];
    .qetl.cfg.set_override[`hdb_lock_wait_seconds;"9999999999"];
    .qunit.assertThrows[{.qetl.io.lock_wait[]};();"hdb_lock_wait_seconds is at most 31536000 (a year), got 9999999999";"a wait whose deadline would wrap to the 1700s is refused"]};

.qt.qetl.settings.test_declared_settings_apply_and_the_run_outranks_them:{[]
    .qetl.settings.start["t";(.qetl.job.bounded.def `rs_declares)`settings;()!()];
    .qunit.assertEquals[(.qetl.cfg.get_long[`retry_max_attempts;3j];.qetl.io.lock_wait[];system "T");(7j;0D00:20:00;45i);"declared settings alone"];
    .qunit.assertEquals[.qetl.settings.run_facts[];()!();"declared settings are not run facts: a re-run gets them back by itself"];
    .qetl.settings.start["t";(.qetl.job.bounded.def `rs_declares)`settings;enlist[`set]!enlist enlist "retry_max_attempts=2"];
    .qunit.assertEquals[(.qetl.cfg.get_long[`retry_max_attempts;3j];.qetl.io.lock_wait[]);(2j;0D00:20:00);"-set outranks the declaration, the rest of it stays"]};

.qt.qetl.settings.test_run_facts_record_what_set_gave:{[]
    .qetl.settings.start["t";(.qetl.job.bounded.def `rs_declares)`settings;enlist[`set]!enlist ("T=5";"retry_max_attempts=2")];
    .qunit.assertEquals[.qetl.settings.run_facts[];(`set_T`set_retry_max_attempts)!(enlist "5";enlist "2");"one fact per key, labelled set_<key>"]};

.qt.qetl.settings.test_an_exported_variable_outranks_a_run_setting:{[]
    setenv[`UQF_RETRY_MAX_ATTEMPTS;enlist "4"];
    .qunit.assertThrows[{.qetl.settings.start["t";(.qetl.job.bounded.def `rs_plain)`settings;enlist[`set]!enlist enlist "retry_max_attempts=2"]};();"t: retry_max_attempts 2 would be ignored - UQF_RETRY_MAX_ATTEMPTS=4 outranks it; unset UQF_RETRY_MAX_ATTEMPTS and run this again*";"the flag would be ignored"];
    .qetl.settings.start["t";(.qetl.job.bounded.def `rs_plain)`settings;enlist[`set]!enlist enlist "retry_max_attempts=4"];
    .qunit.assertEquals[.qetl.cfg.get_long[`retry_max_attempts;3j];4j;"the same value is no conflict"]};

.qt.qetl.settings.test_a_declared_setting_yields_to_an_exported_variable:{[]
    setenv[`UQF_RETRY_MAX_ATTEMPTS;enlist "4"];
    .qetl.settings.start["t";(.qetl.job.bounded.def `rs_declares)`settings;()!()];
    .qunit.assertEquals[.qetl.cfg.get_long[`retry_max_attempts;3j];4j;"the operator's variable outranks the declaration, without a refusal"]};

.qt.qetl.settings.test_define_refuses_bad_declared_settings:{[]
    .qunit.assertThrows[{.qetl.job.bounded.define[`rs_bad;`source`outputs`width`transform`settings!(`rs_src;enlist `rs_bad_out;0D06:00;`rs_passthrough;(enlist `T)!enlist -3)]};();"define: rs_bad: T -3 is not a whole number of seconds*";"a malformed declared value"];
    .qunit.assertThrows[{.qetl.job.bounded.define[`rs_bad;`source`outputs`width`transform`settings!(`rs_src;enlist `rs_bad_out;0D06:00;`rs_passthrough;(enlist `nope)!enlist 1)]};();"define: rs_bad: unknown setting nope*";"an unknown declared key"];
    .qunit.assertTrue[not `rs_bad in .qetl.job.bounded.defined[];"and nothing was registered"]};

.qt.qetl.settings.test_no_declared_settings_is_an_empty_dict:{[]
    .qunit.assertEquals[.qetl.settings.require_declared["t";()!()];()!();"nothing declared"];
    .qunit.assertEquals[.qetl.settings.require_declared["t";(enlist `settings)!enlist ()!()];()!();"an empty dict, as a stored declaration reads back"];
    .qunit.assertEquals[.qetl.settings.require_declared["t";(enlist `settings)!enlist (::)];()!();"(::)"]};

/ q's T takes an int: a larger number passed the range and then died with a bare 'domain naming no setting.
.qt.qetl.settings.test_a_timeout_beyond_an_int_is_refused_by_name:{[]
    .qunit.assertThrows[{.qetl.settings.require["t";x;0b]};(enlist `T)!enlist "3000000000";"t: T 3000000000 is not a whole number of seconds, 0 for none, at most 2147483647*";"too large for q"];
    .qunit.assertEquals[.qetl.settings.value_problem[`T;"2147483647"];"";"the largest int is accepted"]};
