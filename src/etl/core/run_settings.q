/ run_settings.q - the process settings one run, or one worker, may set (.qetl.settings, #3480).
/ .
/ A worker run is its own q process, so a setting that suits it - a longer client timeout, a longer wait on
/ the HDB lock - belongs to the run, not to the host: nothing here writes process_overrides.csv, and the
/ process ends with its settings. q owns the vocabulary; `uqs job backfill --set KEY=VALUE` only checks that
/ it is shaped KEY=VALUE and that nothing in it is a shell's syntax.
/ .
/ TWO KINDS of setting, one table (rules):
/   qopt   a q option applied at start with `system`: T (client query timeout, whole seconds, 0 is none),
/          g (garbage-collection mode, 0 or 1). Both work at runtime on KDB-X and PeachQ.
/   cfg    a .qetl.cfg setting, applied with .qetl.cfg.set_override, so everything that reads it through
/          .qetl.cfg sees it: retry_max_attempts, retry_base_delay_ms, retry_max_delay_ms, webhook_timeout_ms
/          and hdb_lock_wait_seconds (whole seconds, the HDB write lock wait).
/ A KEY THAT IS KNOWN BUT REFUSED: w (workspace MB) is a command-line option of q that neither KDB-X ("-w init
/ via cmd line") nor PeachQ ("nyi") sets at runtime - a run that took it would ignore it, so it is refused by name.
/ .
/ ALL OR NOTHING: every given setting is checked before any is applied, so a typo in the third leaves the first
/ unset. An unknown key, a malformed value, a duplicated key and a cfg key an exported UQF_* variable outranks
/ are all refused together, naming each and listing the known keys.
/ .
/ PRECEDENCE: a worker's declared `settings` (checked at define), then the run's -set over them. A declared
/ cfg setting an exported UQF_* variable outranks is left to the variable - the operator's word over the
/ declaration's - where the same key given by -set is refused, because the run asked for something it would not get.
/ .
/ Pure helpers where possible: this module reads no worker and no source, so it sits below both.

\d .

/ key -> (kind; lowest value; highest value; what the value is).
.qetl.settings.rules:(`T`g`retry_max_attempts`retry_base_delay_ms`retry_max_delay_ms`webhook_timeout_ms`hdb_lock_wait_seconds)!(
    (`qopt;0;2147483647;"a whole number of seconds, 0 for none, at most 2147483647 (q takes an int)");
    (`qopt;0;1;"0 or 1");
    (`cfg;1;0W;"a whole number, 1 or more");
    (`cfg;0;0W;"a whole number of milliseconds");
    (`cfg;0;0W;"a whole number of milliseconds");
    (`cfg;1;0W;"a whole number of milliseconds, 1 or more");
    (`cfg;1;31536000;"a whole number of seconds, 1 or more"))

/ Known and refused, with why.
.qetl.settings.refused:(enlist `w)!enlist "w (workspace MB) is a q command-line option that neither KDB-X nor PeachQ sets at runtime, so a run could not honor it"

/ The settings a run was given with -set (not the declared ones): what a re-run replays.
.qetl.settings.given:(`symbol$())!()

/ The settable keys, as symbols.
/ @return the keys, in declaration order
/ @eg .qetl.settings.known[]  ->  `T`g`retry_max_attempts`retry_base_delay_ms`retry_max_delay_ms`webhook_timeout_ms`hdb_lock_wait_seconds
.qetl.settings.known:{[] key .qetl.settings.rules}

/ The problem with one setting's value, or "" when there is none. Pure: no env, no state.
/ @param k a known key
/ @param v the value's text
/ @return "" or the reason
/ @private
.qetl.settings.value_problem:{[k;v]
    r:.qetl.settings.rules k;
    ok:(0<count v) and (19>count v) and (all v in .Q.n) and (r[1]<=j) and (r[2]>=j:"J"$v);
    $[ok; ""; string[k]," ",v," is not ",r 3]}

/ The problems with a set of settings, all of them. Pure when `env` is 0b.
/ @param given dict of key -> value text
/ @param env 1b to refuse a cfg key an exported UQF_* variable outranks
/ @return a list of strings, empty when every setting is sound
/ @private
.qetl.settings.problems:{[given;env]
    ks:key given;
    unknown:ks where not (ks in .qetl.settings.known[]) or ks in key .qetl.settings.refused;
    out:{"unknown setting ",string[x]} each unknown;
    out,:.qetl.settings.refused ks inter key .qetl.settings.refused;
    live:ks inter .qetl.settings.known[];
    out,:raze {[g;k] $[0<count p:.qetl.settings.value_problem[k;g k]; enlist p; ()]}[given] each live;
    if[env;
        c:live where `cfg=first each .qetl.settings.rules live;
        out,:raze {[g;k] n:.qetl.cfg.env_name k; e:getenv `$n;
            $[count[e] and not (lower e)~lower g k; enlist string[k]," ",g[k]," would be ignored - ",n,"=",e," outranks it; unset ",n," and run this again"; ()]}[given] each c];
    out}

/ Refuse unless every setting is sound, naming all that are not and the known keys.
/ @param who the refusal's prefix
/ @param given dict of key -> value text
/ @param env 1b to refuse a cfg key an exported UQF_* variable outranks
/ @return given
/ @throws error listing every problem and the known keys
/ @eg .qetl.settings.require["backfill";(enlist `T)!enlist "30";0b]  ->  (enlist `T)!enlist "30"
.qetl.settings.require:{[who;given;env]
    p:.qetl.settings.problems[given;env];
    if[count p; 'who,": ",("; " sv p)," - the settings are ",", " sv string .qetl.settings.known[]];
    given}

/ The words of -set as a dict of key -> value text: each word KEY=VALUE, a key once.
/ @param who the refusal's prefix
/ @param words the strings after -set
/ @return dict of key -> value text
/ @throws error for no words, a word not shaped KEY=VALUE, or a key given twice
/ @eg .qetl.settings.parse["backfill";("T=30";"hdb_lock_wait_seconds=1800")]  ->  `T`hdb_lock_wait_seconds!("30";"1800")
.qetl.settings.parse:{[who;words]
    if[0=count words; 'who,": -set is given with no value - write -set KEY=VALUE, e.g. -set T=30"];
    bad:words where not {(1=sum x="=") and (0<x?"=") and (0<count (1+x?"=")_x)} each words;
    if[count bad; 'who,": -set takes KEY=VALUE words, not ",(" " sv bad)];
    ks:`$(words?\:"=")#'words;
    if[count dup:{where 1<count each x} group ks; 'who,": -set names ",(", " sv string dup)," more than once"];
    ks!(1+words?\:"=")_'words}

/ Apply settings that are already sound: q options with `system`, the rest as config overrides.
/ @param given dict of key -> value text, checked
/ @return given
/ @private
.qetl.settings.apply:{[given]
    {[k;v] $[`qopt=first .qetl.settings.rules k; system string[k]," ",v; .qetl.cfg.set_override[k;v]]}'[key given;value given];
    given}

/ A value declared in q, as the text -set would carry: a long, a timespan, a symbol or a string.
/ @private
.qetl.settings.as_text:{[v] $[10h=type v; v; -11h=type v; string v; -16h=type v; string v; -7h=type v; string v; "?"]}

/ A worker's declared settings, checked and stored as text; (::) when it declares none.
/ @param who the refusal's prefix, e.g. "define: demo"
/ @param decl the declaration
/ @return dict of key -> value text, empty when none declared
/ @throws error naming every unknown key and malformed value, and the known keys
/ @eg .qetl.settings.require_declared["define: demo";(enlist `settings)!enlist (enlist `T)!enlist 30]  ->  (enlist `T)!enlist "30"
.qetl.settings.require_declared:{[who;decl]
    if[not `settings in key decl; :()!()];
    s:decl`settings;
    if[(s~(::)) or s~()!(); :()!()];
    if[not (99h=type s) and 11h=abs type key s; 'who,"'s settings must be a dictionary of symbol keys to values, e.g. (enlist `T)!enlist 30"];
    .qetl.settings.require[who;(key s)!.qetl.settings.as_text each value s;0b]}

/ Start a run's settings: the worker's declared ones, then -set over them; checked together, applied once.
/ @param who the launcher's name, for a refusal
/ @param declared the worker's declared settings, key -> value text: (.qetl.job.bounded.def worker)`settings. Passed in, so this module reads no worker and stays out of its cycle.
/ @param opts the parsed command line, as .Q.opt returns it
/ @return the settings in force, key -> value text
/ @throws error for any setting that is unknown, malformed, repeated or outranked by an exported variable
/ @eg .qetl.settings.start["backfill";()!();()!()]  ->  ()!()
.qetl.settings.start:{[who;declared;opts]
    given:$[`set in key opts; .qetl.settings.parse[who;opts`set]; ()!()];
    .qetl.settings.require[who;given;1b];
    d:$[declared~(::); ()!(); declared];
    / the operator's exported variable outranks a declaration, quietly
    held:{[k] 0<count getenv `$.qetl.cfg.env_name k};
    d:$[count d; (key[d] where not (`cfg=first each .qetl.settings.rules key d) and held each key d)#d; d];
    all_:d,given;
    .qetl.settings.given::given;
    .qetl.settings.apply all_}

/ The facts a run records about what -set gave it, one per key, labelled set_<key>.
/ @return dict of label -> value text, empty when -set was not given
/ @eg .qetl.settings.run_facts[]  ->  ()!()
.qetl.settings.run_facts:{[]
    $[count .qetl.settings.given; (`$"set_",/:string key .qetl.settings.given)!value .qetl.settings.given; ()!()]}
