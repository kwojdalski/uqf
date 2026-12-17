/ bounded_flags.q - a bounded run's command line, parsed once (.qetl.job.bounded).
/ Split from bounded_worker.q to keep that file under its line cap (#1865);
/ loaded straight after it. Same namespace, unchanged: version_from_flags calls
/ default_version, resolved at call time.

\d .

/ ------------------------------------------------- A RUN FROM A COMMAND LINE
/ .
/ ONE PARSER FOR EVERY LAUNCHER. scripts/processes/torq_backfill.q (the fleet
/ path, `uqs job backfill`) and scripts/jobs/run_backfill.q (the TorQ-free dev
/ path) each kept their own, and they drifted: the dev one refused a run with
/ no -version while the fleet one fell back to the worker's declared default,
/ so a command line did not move between them unchanged, as run_backfill.q
/ promised it would. Both load the ETL tree, so both call this.

/ The flags a run cannot do without. -version is not among them: a worker
/ that declares a default source_version runs under it (version_from_flags).
.qetl.job.bounded.required_flags:`worker`from`to

/ Refuse unless every required flag has a value, naming all that do not.
/ .
/ .Q.opt keeps each flag's words as a list of strings, so the value is the
/ first of them. Missing is either not given at all, or given with nothing
/ after it - which .Q.opt maps to an empty list - so `-from` with no value is
/ refused here by name rather than failing later as a type error. Presence is
/ tested with `in key` rather than by indexing, because what a dictionary
/ returns for an absent key depends on its value list's prototype.
/ @param opts the parsed command line, as .Q.opt returns it
/ @return flag -> its value, as a string
/ @throws error naming every missing flag, or a flag given more than one word
/ @eg .qetl.job.bounded.require_flags `worker`from`to!(enlist "demo";enlist "2026.09.13";enlist "2026.09.14")  ->  `worker`from`to!("demo";"2026.09.13";"2026.09.14")
.qetl.job.bounded.require_flags:{[opts]
    missing:.qetl.job.bounded.required_flags where not (.qetl.job.bounded.required_flags in key opts) and 0<count each opts .qetl.job.bounded.required_flags;
    if[count missing;
        '"backfill: missing ",(", " sv "-",/:string missing),
         " - a backfill with no range would publish the wrong window and record it as covered"];
    .qetl.job.bounded.one_word["backfill";opts] each .qetl.job.bounded.required_flags;
    .qetl.job.bounded.required_flags!first each opts .qetl.job.bounded.required_flags}

/ A flag's one word, refusing a flag given none or several. .Q.opt splits a
/ command line on spaces and keeps every word after a flag, and a reader that
/ took the first dropped the rest: `-from 2026.09.13 06:00:00` ran from
/ midnight, and `-version v1 rc2` recorded coverage under v1.
/ @param who the refusal's prefix, e.g. "backfill"
/ @param opts the parsed command line, as .Q.opt returns it
/ @param k the flag, which must be in opts
/ @return its value, a string
/ @throws error when the flag has no value, or more than one word
/ @eg .qetl.job.bounded.one_word["backfill";.Q.opt ("-mode";"plan");`mode]  ->  "plan"
.qetl.job.bounded.one_word:{[who;opts;k]
    v:opts k;
    if[0=count v; 'who,": -",string[k]," is given with no value"];
    if[1<count v;
        'who,": -",string[k]," takes one word, not ",string[count v]," (",(" " sv v),
         ") - the rest would be dropped; write it without spaces (a timestamp as 2026.09.13D06:00:00)"];
    first v}

/ The characters a source_version may hold - ONE set, for every place a version
/ is recorded (a worker's declared default, -version) and every place one is
/ reused (`uqs job backfill`, which reads this as q_facts.VERSION_CHARS). It was
/ three sets: q took any symbol, the launcher refused all but letters, digits
/ and `_.:-`, and the replay flags took a third, so a version q had recorded
/ could be refused when someone tried to extend it (#3129). The launcher puts a
/ version on a start line that torq.sh runs through a shell, so the set holds
/ nothing a shell reads as syntax; `@` and `+` are in so a version can carry a
/ release tag or a build suffix.
.qetl.job.bounded.version_chars:.Q.an,".:-@+"

/ Refuse a source_version holding a character outside version_chars, naming the
/ version, the first such character and the allowed set.
/ @param who what names the version to the reader, e.g. "-version" or "demo's source_version"
/ @param v the version, a symbol
/ @return v, when it is allowed
/ @throws error naming the version, the first character outside the set and the set
/ A version ending in the revision tag and digits is refused too: run_version
/ writes `v1@r2` for release v1 at revision 2, so uqs read a release named
/ `v1@r2` back as v1 and re-ran it under the wrong name.
/ @eg .qetl.job.bounded.require_version["-version";`$"v1.2@rc+3"]  ->  `$"v1.2@rc+3"
.qetl.job.bounded.require_version:{[who;v]
    s:string v;
    bad:s where not s in .qetl.job.bounded.version_chars;
    if[count bad;
        '"",who," ",s," holds ",(.Q.s1 first bad),", which a source_version may not - the characters allowed are ",.qetl.job.bounded.version_chars];
    tag:.qetl.job.bounded.runtime.revision_tag;
    rev:$[count i:s ss tag; (2+last i)_s; ""];
    if[(0<count rev) and all rev in .Q.n;
        '"",who," ",s," ends in ",tag,rev,", which is how a run records a worker's output revision - it would be read back as release ",
         ((last i)#s)," - name the release without it"];
    v}

/ The source_version a run records coverage under: -version when given,
/ else the worker's declared default, else a refusal - a worker that declares
/ none is one whose source can be restated, and guessing the release there
/ files a restatement under the old one. A -version given with no value
/ (`-version $V` with V unset) is refused like an empty -from (#2405): only an
/ absent -version falls back to the default.
/ @param opts the parsed command line, as .Q.opt returns it
/ @param worker the worker's name
/ @return the version, a symbol
/ @throws error when neither is there, or -version is given with no value
.qetl.job.bounded.version_from_flags:{[opts;worker]
    if[`version in key opts;
        v:$[count opts`version; `$.qetl.job.bounded.one_word["backfill";opts;`version]; `];
        if[null v;
            '"backfill: -version is given with no value - name the release of the source the run records coverage under, or leave -version out for the worker's default"];
        :.qetl.job.bounded.require_version["-version";v]];
    dv:.qetl.job.bounded.default_version worker;
    if[null dv;
        '"backfill: missing -version - ",string[worker]," declares no default source_version, so a run must say which release of the source it records coverage under"];
    dv}

/ What one window of a worker reads, at most: the widest window the run cuts (the worker's
/ width, or the whole range when that is narrower) plus its source's read_margin - the
/ reference lookback before it and the horizon reach after it.
/ @param cfg the worker's declaration
/ @param range_from inclusive lower bound of the run
/ @param range_to exclusive upper bound of the run
/ @return a timespan
/ @eg .qetl.job.bounded.read_span[.qetl.job.bounded.def `demo_deals_backfill;2026.09.13D00:00;2026.09.13D01:00]  ->  0D01:00:00.000000000
.qetl.job.bounded.read_span:{[cfg;range_from;range_to] ((cfg`width)&range_to-range_from)+.qetl.source.read_margin cfg`source}

/ Refuse a run whose window would read more than -max_read_span allows. Never clips: a window
/ narrowed to fit would be a different run, covered under the same name.
/ @param worker the worker's name
/ @param cfg the worker's declaration
/ @param run_spec the run specification; max_read_span is optional in it
/ @return the run_spec
/ @throws error stating the span, its parts and the cap
/ @eg .qetl.job.bounded.require_read_span[`demo_deals_backfill;.qetl.job.bounded.def `demo_deals_backfill;`range_from`range_to!(2026.09.13D00:00;2026.09.14D00:00)]  ->  `range_from`range_to!(2026.09.13D00:00:00.000000000;2026.09.14D00:00:00.000000000)
.qetl.job.bounded.require_read_span:{[worker;cfg;run_spec]
    if[not `max_read_span in key run_spec; :run_spec];
    cap:run_spec`max_read_span;
    span:.qetl.job.bounded.read_span[cfg;run_spec`range_from;run_spec`range_to];
    if[span>cap;
        / the remedy before the parts: a refusal over 254 bytes is cut, and refuse logs it whole (#3404)
        .qetl.job.bounded.state.refuse "max_read_span: ",string[worker],"'s widest window reads ",string[span],", over -max_read_span ",string[cap],
         " - not clipped: narrow the range or the worker's width, or raise the cap (the window ",string[(cfg`width)&run_spec[`range_to]-run_spec`range_from],
         " plus the source's read margin ",string[.qetl.source.read_margin cfg`source],")"];
    run_spec}

/ One bound of a run's range, from its flag's text: a timestamp through
/ .qetl.coerce.to_timestamp, so a Z or +hh:mm offset is applied, or a date
/ alone through .qetl.coerce.to_date_as_midnight, its midnight (#3195).
/ "P"$ read a compact 20260915 as 10:09:15 on a day in 2000, dropped an offset
/ and rolled an hour of 25 into the next day - a window nobody asked for,
/ published and recorded as covered. Text neither reads is refused by name.
/ @param flag the flag's name, for the refusal: `from or `to
/ @param text the flag's value
/ @return the bound, a timestamp in UTC
/ @throws error naming the flag and its text when it is not a year-first date or timestamp
/ @eg .qetl.job.bounded.bound_from_flag[`from;"2026.09.13"]  ->  2026.09.13D00:00:00.000000000
/ @eg .qetl.job.bounded.bound_from_flag[`to;"2026-09-13T02:00:00+02:00"]  ->  2026.09.13D00:00:00.000000000
.qetl.job.bounded.bound_from_flag:{[flag;text]
    p:$[.qetl.coerce.is_date_only text; .qetl.coerce.to_date_as_midnight text; .qetl.coerce.to_timestamp text];
    if[null p;
        '"backfill: -",string[flag]," is not a timestamp: ",text,
         " - give a year-first date or timestamp, e.g. 2026.09.13, 2026.09.13D06:00:00 or 2026-09-13T06:00:00Z"];
    p}

/ The worker and run specification a command line names, parsed and typed.
/ An empty or reversed range is refused here, before anything is started,
/ rather than at the worker's own validation after init.
/ @param opts the parsed command line, as .Q.opt returns it
/ @return a dict of worker and spec (source_version, range_from, range_to)
/ @throws error when a flag is missing, a bound is not a year-first date or timestamp, or -from is not before -to
.qetl.job.bounded.spec_from_flags:{[opts]
    / the plant's day starts where the stack's calendar says, so it is adopted before -dates is read
    if[(`dates in key opts) and `calendar in key opts; .qetl.io.use_calendar first opts`calendar];
    f:.qetl.job.bounded.require_flags opts:.qetl.job.bounded.days.with_range[opts;.qetl.io.plant_day_start]; / -dates is a range too: the days it spans (bounded_days.q)
    from_ts:.qetl.job.bounded.bound_from_flag[`from;f`from];
    to_ts:.qetl.job.bounded.bound_from_flag[`to;f`to];
    if[to_ts<=from_ts; '"backfill: -from is not before -to"];
    worker:`$f`worker;
    spec:`source_version`range_from`range_to!(.qetl.job.bounded.version_from_flags[opts;worker];from_ts;to_ts);
    `worker`spec!(worker;spec,.qetl.job.bounded.max_read_span_from_flags opts)}

/ Apply -window_order, when given, as this run's order: the window_order config
/ override, which .qetl.window_order.current reads (#3456).
/ @param who the launcher's name, for a refusal
/ @param opts the parsed command line, as .Q.opt returns it
/ @return the order in force
/ @throws error for an unknown order, none or several words, or one an environment variable outranks
/ @eg .qetl.job.bounded.use_window_order["backfill";()!()]  ->  `oldest_first
.qetl.job.bounded.use_window_order:{[who;opts]
    if[not `window_order in key opts; :.qetl.window_order.current[]];
    v:.qetl.job.bounded.one_word[who;opts;`window_order];
    .qetl.window_order.require `$v;
    .qetl.job.bounded.runtime.flag_vs_env[who;`window_order;v];
    .qetl.cfg.set_override[`window_order;v];
    .qetl.window_order.current[]}

/ Apply -date_skew, when given, as this run's date_skew: the days either side of a window its source reads, widened
/ beyond the source's declaration to reach a fill the plant received later than that (#3471). Widening only.
/ @param who the launcher's name, for a refusal
/ @param worker the worker being run
/ @param opts the parsed command line, as .Q.opt returns it
/ @return the days this run widens to, or 0 when -date_skew was not given
/ @throws error for a value that is not a whole number of days, one under the source's declared date_skew, or a source that declares none
/ @eg .qetl.job.bounded.use_date_skew["backfill";`hdb_fx_markouts_backfill;()!()]  ->  0
.qetl.job.bounded.use_date_skew:{[who;worker;opts]
    if[not `date_skew in key opts; :0];
    v:.qetl.job.bounded.one_word[who;opts;`date_skew];
    if[not (0<count v) and all v in .Q.n; 'who,": -date_skew must be a whole number of days, got ",v];
    .qetl.source.widen_skew[(.qetl.job.bounded.def worker)`source;"J"$v]}

/ Apply -fill_when and -fill_columns, when given, as this run's fill policy (bounded_conflict.q, #3486): the
/ config overrides .qetl.job.bounded.conflict.fill_of reads ahead of the worker's declaration. Applied after
/ -on_conflict, and refused unless the run writes under `fill: under any other strategy they would change nothing.
/ @param who the launcher's name, for a refusal
/ @param worker the worker being run
/ @param opts the parsed command line, as .Q.opt returns it; -fill_columns takes words, or one word of commas
/ @return the fill policy in force, `fill_columns`fill_when, or an empty dict when neither flag was given
/ @throws error under another strategy, for a quantifier not `any or `all, a column fill does not compare, or a flag an environment variable outranks
/ @eg .qetl.job.bounded.use_fill["backfill";`demo_deals_backfill;()!()]  ->  ()!()
.qetl.job.bounded.use_fill:{[who;worker;opts]
    if[0=count k:`fill_when`fill_columns inter key opts; :()!()];
    if[not `fill=oc:.qetl.job.bounded.on_conflict worker;
        'who,": -",string[first k]," (uqs --",ssr[string first k;"_";"-"],") applies only under on_conflict fill, and this run writes under ",
         string[oc]," - pass -on_conflict fill (uqs job backfill --on-conflict fill)"];
    cfg:.qetl.job.bounded.def worker;
    if[`fill_when in k;
        v:lower .qetl.job.bounded.one_word[who;opts;`fill_when];
        .qetl.job.bounded.conflict.require_when[who,": -fill_when";`$v];
        .qetl.job.bounded.runtime.flag_vs_env[who;`fill_when;v]; .qetl.cfg.set_override[`fill_when;v]];
    if[`fill_columns in k;
        if[0=count fc:.qetl.job.bounded.conflict.words " " sv opts`fill_columns; 'who,": -fill_columns is given with no value"];
        fc:.qetl.job.bounded.conflict.require_columns[who,": -fill_columns";fc;cols (.qetl.transform.require[who;cfg`transform])`output;cfg`target_key];
        .qetl.job.bounded.runtime.flag_vs_env[who;`fill_columns;v:"," sv string fc]; .qetl.cfg.set_override[`fill_columns;v]];
    .qetl.job.bounded.conflict.fill_of cfg}

/ Refuse newest first for a run whose stored rows would then depend on the order (#3456).
/ .
/ Safe whatever the strategy when the key holds the window's column: two windows never
/ share a key. Otherwise `replace touches only its own window's rows, `append matches none,
/ and `upsert keeps the later row (.qetl.io.without_superseded) given a column to tell it
/ by. `ignore, `fill and `fail act on whichever window came first, so they are refused.
/ @param worker the worker's name
/ @return the worker
/ @throws error naming the worker, its strategy and what would do
/ @private
.qetl.job.bounded.require_orderable:{[worker]
    if[not .qetl.window_order.is_newest_first[]; :worker];
    cfg:.qetl.job.bounded.def worker; c:cfg`window_column; oc:.qetl.job.bounded.on_conflict worker;
    if[(not null c) and c in cfg`target_key; :worker];
    if[oc in `replace`append; :worker];
    if[null c; '"window_order newest_first: ",string[worker],"'s output has no window column, so a later row cannot be told from an earlier one - run it oldest_first"];
    if[not `upsert=oc;
        '"window_order newest_first: ",string[worker]," under on_conflict ",string[oc]," keeps whichever row came first, so the order would change what is stored - use upsert or replace, or run it oldest_first"];
    worker}

/ The -max_read_span flag as a spec entry: the cap on what one window may read, a q timespan
/ (`0D12:00:00`). Absent when not given; given with no value, or not a timespan, is refused -
/ digits alone too (#3195): "N"$"3600" is 36 hours, not 3600 seconds, and "N"$"3600.0" a day
/ and a half, so only a timespan's own spelling is read (.qetl.coerce.to_timespan).
/ @param opts the parsed command line, as .Q.opt returns it
/ @return `max_read_span!enlist the cap, or an empty dict
/ @throws error when -max_read_span has no value, is not a timespan, or is not positive
/ @eg .qetl.job.bounded.max_read_span_from_flags .Q.opt ("-max_read_span";"0D12:00:00")  ->  (enlist `max_read_span)!enlist 0D12:00:00.000000000
.qetl.job.bounded.max_read_span_from_flags:{[opts]
    if[not `max_read_span in key opts; :()!()];
    t:$[1=count opts`max_read_span; .qetl.coerce.to_timespan first opts`max_read_span; 0Nn];
    if[(null t) or t<=0D;
        '"backfill: -max_read_span must be a positive q timespan such as 0D12:00:00, got ",$[count opts`max_read_span; " " sv opts`max_read_span; "nothing"]];
    (enlist `max_read_span)!enlist t}
