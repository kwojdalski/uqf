/ config_snapshot.q - write-once configuration snapshots (.qetl.snapshot, #1999).
/ .
/ WHAT WAS MISSING. A materialised row said which window and which run produced it
/ (.qetl.coverage, .qetl.run) but not under WHAT CONFIGURATION: the horizons, the
/ reference-age limit, the reporting currency, the declared rates, the revision of
/ the rules that price an instrument. A markout row repeated three of those
/ (contract_version, rate_timing, report_ccy), which did not identify the rest, so a
/ historical result could not be tied back to the conditions that made it - least of
/ all one a partial backfill had since replaced. A snapshot is that record, and a
/ result row carries ONE compact reference to it (the dataset's `config_id`).
/ .
/ WHY HERE AND NOT A NEW REGISTRY. A snapshot is run metadata of the same kind as
/ etl_runs and etl_run_meta, and it is kept the same way: a table in the status
/ directory, written under a named file lock through durable_set, reloaded and
/ shape-checked by attach, read by a short-lived q from `uqs`.
/ .
/ TWO FILES, SO A RECORD NEVER REWRITES THE WHOLE STORE (#3374). The store is a base
/ file and a tail beside it (`<base>.tail`), both written by durable_set (tmp, .bak,
/ rename) and read by durable_get_exact. record_as appends to the tail, and only when
/ the tail reaches tail_max rows folds base and tail into a new base and empties the
/ tail; so a record costs the tail's size, and the whole store is rewritten once
/ every tail_max records. A store from before has no tail and reads as it did. A
/ reader takes the tail first, then the base: a fold writes the base before it empties
/ the tail, so a row is in one or the other, and one in both (a fold stopped half-way)
/ is one row. The base is read again only when its bytes differ from what this
/ process last read (read_base) - comparing bytes costs a tenth of deserialising
/ them, and any edit, of any size, still makes a difference. What it is NOT is a
/ schema registry: q stays authoritative for the domain's rules, and a snapshot
/ only RECORDS the parameters and the rules' revision a producer ran under. The
/ producer builds the content (markout_config.q); this file knows nothing of
/ markouts, only that a snapshot has a kind, content and a digest.
/ .
/ WRITE-ONCE, AT THE APPLICATION LEVEL. q has no immutable table, so the guarantee
/ is the interface's:
/ .
/   - a new configuration is a new snapshot; recording the same one again returns
/     the same id and changes nothing (the first actor, time and reason stand);
/   - an id that exists with different content is REFUSED, never overwritten;
/   - nothing here updates or deletes a row: `record_as` appends, and that is the
/     only writer (tests/q/test_config_snapshot.q holds the public surface to it);
/   - every load checks each stored row against its digest, so a file edited by
/     hand, or damaged, is refused by id instead of being believed (a row identical
/     to one this process already verified is not rendered again, #3341);
/   - a writer refuses to append to a store it cannot verify.
/ .
/ This is not tamper-resistance: someone who can write the status directory can
/ rewrite the file, and the digest then says so on the next load, which is the most
/ q can promise. External, tamper-proof storage is out of scope (#1999).
/ .
/ THE ID IS THE CONTENT'S. An id is `<kind>_<first 16 hex of the digest>`, so two
/ producers that ran the same configuration agree on it without talking, and the
/ calculation can stamp it on a row as a pure function of its inputs - it never
/ reads this store. Only the PUBLISH path does (require_pinned): a row naming a
/ snapshot nobody persisted is refused, so a result cannot become visible before
/ the configuration that explains it.

\d .

/ ---------------------------------------------------------------- SCHEMA

/ The store's columns, in order. One constant in one place: a change is an edit
/ here, in empty, and in the writer - the same discipline as .qetl.run.run_schema.
/ content is the snapshot's parameters, a dictionary of symbol to value, SERIALISED (-8!): a
/ column of dictionaries is not a column q keeps as one - a list of dictionaries with the
/ same keys becomes a table, and a row of different keys then fails to insert on PeachQ - so
/ the cell is the bytes and `decode` is the one way back, with horizons still timespans.
/ reason is a string.
.qetl.snapshot.schema:`snapshot_id`kind`digest`content`created_at`actor`reason

/ The store's shape, typed and empty.
/ @return the empty table
/ @eg cols .qetl.snapshot.empty[]
.qetl.snapshot.empty:{[] ([] snapshot_id:`symbol$(); kind:`symbol$(); digest:`symbol$(); content:(); created_at:`timestamp$(); actor:`symbol$(); reason:())}

/ How many hex digits of the digest an id carries: enough that two different
/ configurations never share one in practice, and record_as refuses it if they do.
.qetl.snapshot.id_digits:16

/ The ids this process has verified are in the store. Positive answers only, and
/ safe to cache because nothing here ever removes a snapshot.
.qetl.snapshot.verified:`symbol$()

/ The root table, so no read names `etl_config_snapshots` bare (a bare name inside
/ \d .qetl.snapshot would resolve to a variable that does not exist).
/ @return the in-memory store
.qetl.snapshot.store:{[] value `etl_config_snapshots}

/ A value with every attribute taken off: dictionary keys, vectors and table columns, at
/ any depth. An `s# on a dictionary's KEYS makes it a step dictionary on PeachQ, which
/ answers an absent key with its neighbour's value and refuses an amend ('step), and a
/ row recorded before #3319 was serialised after render had sorted its keys in place.
/ Attributes are not configuration: `~` ignores them, and render never prints them.
/ @param v any value
/ @return v without attributes
/ @eg attr key .qetl.snapshot.plain (`s#`a`b)!1 2  ->  `
.qetl.snapshot.plain:{[v]
    t:type v;
    $[99h=t; (.qetl.snapshot.plain key v)!.qetl.snapshot.plain value v;
      98h=t; flip .qetl.snapshot.plain flip v;
      0h=t; .qetl.snapshot.plain each v;
      t within 1 19h; `#v;
      v]}

/ A stored content, read back as the dictionary it was, without attributes (plain).
/ @param cell a content cell of the store
/ @return the content dictionary
/ @throws error when the bytes are not a serialised value
/ @eg .qetl.snapshot.decode[-8!enlist[`a]!enlist 1]  ->  enlist[`a]!enlist 1
.qetl.snapshot.decode:{[cell] .qetl.snapshot.plain -9!cell}

/ ------------------------------------------------------------------ DIGEST

/ Private: a float or real (atom or list) as text at the console precision p, whatever
/ the precision is now. The previous precision is put back even on a throw.
/ @private
.qetl.snapshot.text_at:{[n;f]
    p:@[system;"P";{[e] 7}];
    @[system;"P ",string n;::];
    r:@[{$[0>type x; string x; "," sv string x]};f;{[e] "?"}];
    @[system;"P ",string p;::];
    r}

/ Private: a float with enough digits to tell two declared values apart, whatever
/ the console precision is.
/ @private
.qetl.snapshot.float_text:{[f] .qetl.snapshot.text_at[17;f]}

/ Private: a float or real with -0 made 0, so two values that compare equal render
/ alike: `string -0f` is "-0" on KDB-X and "0" on PeachQ (#3319). An infinity or a
/ null is unchanged by adding zero.
/ @private
.qetl.snapshot.zero_text:{[f] .qetl.snapshot.float_text f+(abs type f)$0}

/ Private: the positive infinity of each integral and temporal type, written as a
/ literal, which both interpreters read alike, where `string` does not: KDB-X spells
/ 0Wp "0W" and PeachQ "2292.04.10D23:47:16.854775807" (#3319). A datetime (15h) is a
/ float, and its infinity is the float's, 0w (spell).
/ @private
.qetl.snapshot.infinity:5 6 7 12 13 14 16 17 18 19h!(0Wh;0Wi;0Wj;0Wp;0Wm;0Wd;0Wn;0Wu;0Wv;0Wt)

/ Private: an integral or temporal atom or vector as text that both interpreters
/ spell alike: an infinity is 0W or -0W (0w or -0w for a datetime, which is a float),
/ as KDB-X's `string` writes it, a null is empty (a null GUID the zero GUID), and every other value is its
/ `string`. A vector's items are joined by commas.
/ @private
.qetl.snapshot.spell:{[v]
    t:abs type v;
    s:string (),v;
    put:{[s;b;r] @[s;where b;:;(sum b)#enlist r]};
    / `string 0Ng is the zero GUID on KDB-X and empty on PeachQ: spelled out, as KDB-X writes it.
    if[2h=t; s:put[s;null (),v;"00000000-0000-0000-0000-000000000000"]];
    if[t in 15h,key .qetl.snapshot.infinity;
        w:$[15h=t; 0w; .qetl.snapshot.infinity t];
        hi:$[15h=t; "0w"; "0W"];
        s:put[put[s;((),v)=w;hi];((),v)=neg w;"-",hi]];
    $[0>type v; first s; "," sv s]}

/ Private: the text of `string`, as every rendering before #3319 spelled an integral
/ or temporal value - which differs by interpreter. Kept ONLY so digest_ok can verify
/ the rows recorded under it.
/ @private
.qetl.snapshot.legacy_text:{[v] $[0>type v; string v; "," sv string v]}

/ Private: how each rendering spells reals, floats and other integral and temporal
/ values. `current is the only one anything new is digested with; the others are what
/ earlier rows were digested with, and digest_ok still accepts them: `v3 before #3319
/ (interpreter-dependent infinities and -0), `v2 before #3262 (reals at the default
/ console precision, 7).
/ @private
.qetl.snapshot.styles:{[]
    `current`v3`v2!(
        `real`float`plain!(.qetl.snapshot.zero_text;.qetl.snapshot.zero_text;.qetl.snapshot.spell);
        `real`float`plain!(.qetl.snapshot.float_text;.qetl.snapshot.float_text;.qetl.snapshot.legacy_text);
        `real`float`plain!(.qetl.snapshot.text_at[7];.qetl.snapshot.float_text;.qetl.snapshot.legacy_text))}

/ Private: a dictionary's keys in order, as a NEW vector, leaving the dictionary as it
/ was. `asc key d` sorts d's own key vector in place on PeachQ when it has 0 or 1
/ items, and `iasc key d` marks an already sorted one `s# in place on KDB-X; either
/ way d gains `s# keys, which PeachQ reads as a step dictionary (#3319). Indexing
/ copies first, so the sort never touches d.
/ @private
.qetl.snapshot.sorted_keys:{[d] k iasc k:key[d] til count d}

/ Private: text that cannot run into what follows it - its length, a colon, then the
/ text - so no character inside a string or symbol can pass for the punctuation
/ around it (#2421).
/ @private
.qetl.snapshot.counted:{[s] (string count s),":",s}

/ Private: one value as text that tells it from every other: its signed type tag (an
/ atom is not its one-item list), a vector's count, then its digits. Strings, symbols
/ and dictionary keys are length-prefixed and a vector's items are counted, so no two
/ values render alike (#2421: a raw string could impersonate the dictionary around
/ it, and `a`b rendered as the one symbol `$"a,b"). A dictionary is rendered in key
/ order, so the order a producer built it in does not change the digest; a general
/ list renders item by item; a float at full precision. Anything else (a function)
/ is not a configuration value. The text is the same on KDB-X and PeachQ (#3319):
/ infinities are spelled out, -0 is 0, and the value given is never changed - its
/ keys are sorted into a copy, not in place (sorted_keys).
/ @private
.qetl.snapshot.render:{[v] .qetl.snapshot.render_by[.qetl.snapshot.styles[]`current;v]}

/ Private: render, with the text of reals, floats and other integral and temporal
/ values given by the style st (one of .qetl.snapshot.styles).
/ @private
.qetl.snapshot.render_by:{[st;v]
    t:type v;
    tag:(string t),":";
    r:.qetl.snapshot.render_by[st];
    $[98h=t; tag,r flip v;
      99h=t; $[98h=type key v; tag,"keyed",r 0!v;
          tag,"{",(";" sv {[r;d;k] (r k),"=",r d k}[r;v;] each .qetl.snapshot.sorted_keys v),"}"];
      0h=t; tag,"(",(";" sv r each v),")";
      10h=t; tag,.qetl.snapshot.counted v;
      -11h=t; tag,.qetl.snapshot.counted string v;
      11h=t; tag,(string count v),":","," sv .qetl.snapshot.counted each string v;
      t in -9 9h; tag,$[t<0; ""; (string count v),":"],st[`float] v;
      t in -8 8h; tag,$[t<0; ""; (string count v),":"],st[`real] v;
      (t within -19 19h) and t<>0h; tag,$[t<0; ""; (string count v),":"],st[`plain] v;
      '"render: a snapshot holds atoms, lists, dictionaries and tables, not a value of type ",string t]}

/ Private: the first rendering, before #2421, which let two configurations share
/ text. Kept ONLY so digest_ok can still verify the rows recorded under it; nothing
/ new is digested with it.
/ @private
.qetl.snapshot.render_v1:{[v]
    t:type v;
    tag:(string abs t),":";
    $[98h=t; tag,.qetl.snapshot.render_v1 flip v;
      99h=t; $[98h=type key v; tag,"keyed",.qetl.snapshot.render_v1 0!v;
          tag,"{",(";" sv {[d;k] (string k),"=",.qetl.snapshot.render_v1 d k}[v;] each .qetl.snapshot.sorted_keys v),"}"];
      0h=t; tag,"(",(";" sv .qetl.snapshot.render_v1 each v),")";
      10h=t; tag,v;
      t in -9 9h; tag,.qetl.snapshot.float_text v;
      (t within -19 19h) and t<>0h; $[t<0; tag,string v; tag,"," sv string v];
      '"render: a snapshot holds atoms, lists, dictionaries and tables, not a value of type ",string t]}

/ The digest of a snapshot's kind and content.
/ .
/ Pure: a function of its arguments, so a calculation can compute the id it will
/ stamp without touching the store. The creation time, actor and reason are NOT in
/ it: they say who recorded the configuration, not what it is, and the same
/ configuration recorded twice must be one snapshot.
/ @param kind the snapshot kind, e.g. `markout
/ @param content a dictionary of symbol to value
/ @return the md5 digest, as a symbol of 32 hex digits
/ @throws error when the content is not a symbol-keyed dictionary or holds an unsupported value
/ @eg count string .qetl.snapshot.digest[`markout;enlist[`a]!enlist 1]  ->  32
.qetl.snapshot.digest:{[kind;content]
    if[not (-11h=type kind) and not null kind; '"snapshot: kind must be a non-null symbol"];
    if[not (99h=type content) and 11h=type key content; '"snapshot: content must be a dictionary of symbol to value"];
    `$raze string md5 (string kind),"|",.qetl.snapshot.render content}

/ The id a content has: its kind and the first digits of its digest.
/ @param kind the snapshot kind
/ @param content a dictionary of symbol to value
/ @return the snapshot id, a symbol
/ @throws error as digest does
/ @eg .qetl.snapshot.id_of[`markout;enlist[`a]!enlist 1] like "markout_*"  ->  1b
.qetl.snapshot.id_of:{[kind;content]
    `$(string kind),"_",.qetl.snapshot.id_digits#string .qetl.snapshot.digest[kind;content]}

/ ------------------------------------------------------------ PERSISTENCE

/ Where the store lives between processes: the status directory, beside the run
/ ledger and the coverage ledger, for the reason they share it.
/ @return the file path, a string
/ @eg .qetl.snapshot.path[] like "*etl_config_snapshots"  ->  1b
.qetl.snapshot.path:{[] (.qetl.job.bounded.state.lock_dir[]),"/etl_config_snapshots"}

/ Where the tail lives: beside the base, which `path` names.
/ @return the file path, a string
/ @eg .qetl.snapshot.tail_path[] like "*etl_config_snapshots.tail"  ->  1b
.qetl.snapshot.tail_path:{[] .qetl.snapshot.path[],".tail"}

/ How many rows the tail holds before record_as folds it into the base: the record
/ that would make it this many writes the base instead. Larger makes a fold rarer and
/ each record's tail write longer.
.qetl.snapshot.tail_max:256

/ The base as this process last read it: its path, its bytes and its rows (each with
/ digest_ok), so an unchanged base is neither deserialised nor verified again.
.qetl.snapshot.base_cache:`path`bytes`rows!("";0#0x00;())

/ Private: the rows a store file holds, refusing a different shape.
/ @private
.qetl.snapshot.require_shape:{[t]
    if[not 98h=type t; '"snapshot: etl_config_snapshots is not a table"];
    want:.qetl.snapshot.schema;
    absent:want where not want in cols t;
    extra:(cols t) where not (cols t) in want;
    if[count absent; '"snapshot: etl_config_snapshots is missing ",(", " sv string absent)];
    if[count extra; '"snapshot: etl_config_snapshots has unexpected ",", " sv string extra];
    .qetl.job.bounded.state.require_types[`etl_config_snapshots;t;.qetl.snapshot.empty[]];
    t}

/ The rows this process has verified, exactly as they were stored: id -> kind,
/ digest and content bytes. A row is write-once, so a stored row identical to one
/ verified before has the same answer, and digest_ok renders only the rest (#3341):
/ verifying every row on every load cost three renders and an md5 a row, so a live
/ job reading a growing store every few minutes spent longer each time. A row edited
/ by hand differs from what was verified - its kind, digest or bytes - and is
/ rendered again, so it is still refused.
.qetl.snapshot.checked:([snapshot_id:`symbol$()] kind:`symbol$(); digest:`symbol$(); content:())

/ Private: a boolean per row, whether its stored digest is the digest of its stored
/ kind and content - under today's rendering, or for a row recorded before #2421,
/ under the first one (render_v1), or under an earlier style of .qetl.snapshot.styles:
/ before #3319 (`v3, infinities and -0 as this interpreter's `string` spells them) or
/ before #3262 (`v2, reals at the default precision 7). A row whose content cannot be
/ rendered is not ok. An old row holding an infinity or -0 therefore verifies on the
/ interpreter that wrote it; only rows recorded since #3319 verify on both. A row
/ identical to one this process verified already (.qetl.snapshot.checked) is not
/ rendered again; every other row is, and those that verify join it.
/ @private
.qetl.snapshot.digest_ok:{[t]
    ck:0!.qetl.snapshot.checked;
    j:(ck`snapshot_id)?t`snapshot_id;
    known:j<count ck;
    ki:where known;
    m:ck j ki;
    seen:known;
    seen[ki]:((t[`kind] ki)=m`kind) and ((t[`digest] ki)=m`digest) and (t[`content] ki)~'m`content;
    ok:seen;
    if[count todo:where not seen;
        ok[todo]:.qetl.snapshot.digest_rendered t todo;
        if[count new:todo where ok todo;
            `.qetl.snapshot.checked set .qetl.snapshot.checked,1!select snapshot_id, kind, digest, content from t new]];
    ok}

/ Private: digest_ok for every row given, rendering each.
/ @private
.qetl.snapshot.digest_rendered:{[t]
    st:.qetl.snapshot.styles[];
    by:{[st;k;c] `$raze string md5 (string k),"|",.qetl.snapshot.render_by[st;c]};
    v1:{[k;c] `$raze string md5 (string k),"|",.qetl.snapshot.render_v1 c};
    v3:by st`v3;
    v2:by st`v2;
    {[v1;v3;v2;k;b;d] d in @[{[v1;v3;v2;k;b] c:.qetl.snapshot.decode b; (.qetl.snapshot.digest[k;c];v1[k;c];v3[k;c];v2[k;c])}[v1;v3;v2;k;];b;{[e] `symbol$()}]}[v1;v3;v2]'[t`kind;t`content;t`digest]}

/ Private: the base file's rows, each with digest_ok - from base_cache when the file's
/ bytes are what this process last read, else read (its newest generation only: its
/ .bak lacks the latest snapshot, and the next record would write that loss over the
/ file for good, #3196), shape-checked and verified.
/ @private
.qetl.snapshot.read_base:{[]
    p:.qetl.snapshot.path[];
    f:hsym `$p;
    if[()~key f; :update digest_ok:`boolean$() from .qetl.snapshot.empty[]];
    b:@[read1;f;{[e] 0#0x00}];
    c:.qetl.snapshot.base_cache;
    if[(0<count b) and (p~c`path) and b~c`bytes; :c`rows];
    t:.qetl.snapshot.require_shape .qetl.job.bounded.state.durable_get_exact["etl_config_snapshots";p];
    t:update digest_ok:.qetl.snapshot.digest_ok t from t;
    `.qetl.snapshot.base_cache set `path`bytes`rows!(p;b;t);
    t}

/ Private: the tail file's rows, shape-checked, from its newest generation only, as
/ read_base reads the base; empty when there is no tail.
/ @private
.qetl.snapshot.read_tail:{[]
    p:.qetl.snapshot.tail_path[];
    if[()~key hsym `$p; :.qetl.snapshot.empty[]];
    .qetl.snapshot.require_shape .qetl.job.bounded.state.durable_get_exact["etl_config_snapshots";p]}

/ Every snapshot in the store, with a digest_ok column, and no throw over a bad
/ digest: for a reader that must SHOW a damaged store (`uqs data snapshot list`),
/ not trust it. A shape it cannot read at all is still refused.
/ .
/ The base's rows, then the tail's. The tail is read first: a fold writes the base
/ before it empties the tail, so a tail read before the base is still in the tail or
/ already in the base. A tail row identical to a base row is that row once (a fold
/ stopped before it emptied the tail); an id held twice with different rows, which
/ only an edit makes, is not ok in its second place.
/ @return the stored rows, each with digest_ok
/ @throws error when a file exists but is not a snapshot table
/ @eg count .qetl.snapshot.audit[]
.qetl.snapshot.audit:{[]
    tail:.qetl.snapshot.read_tail[];
    base:.qetl.snapshot.read_base[];
    sc:.qetl.snapshot.schema;
    j:(base`snapshot_id)?tail`snapshot_id;
    tail:tail where not (j<count base) and (sc#base j)~'sc#tail;
    tail:update digest_ok:.qetl.snapshot.digest_ok tail from tail;
    t:base,tail;
    dup:(til count t)<>(t`snapshot_id)?t`snapshot_id;
    update digest_ok:digest_ok and not dup from t}

/ Replace the in-memory store with what is on disk, verifying every digest.
/ .
/ A file that does not hold the digest of what it says it holds is REFUSED by id,
/ whole: the alternative, serving the rows that are fine, would let a reader trust
/ a store known to be damaged. No file is not an error - nothing is recorded yet.
/ @return the table name
/ @throws error naming each snapshot whose digest does not match its content
/ @eg .qetl.snapshot.reload[]
.qetl.snapshot.reload:{[]
    a:.qetl.snapshot.audit[];
    if[count bad:distinct exec snapshot_id from a where not digest_ok;
        '"snapshot: the digest of ",(", " sv string bad)," does not match its content - the store was changed outside the interface"];
    `etl_config_snapshots set .qetl.snapshot.schema#a;
    `etl_config_snapshots}

/ Create the store if absent, and load what earlier processes recorded.
/ .
/ Niladic and idempotent: scripts/generate/export_contract_surface.q discovers
/ this tree's tables by calling every niladic `attach` in an owned namespace.
/ @return the table name
/ @eg .qetl.snapshot.attach[]
.qetl.snapshot.attach:{[]
    if[not `etl_config_snapshots in tables `.; `etl_config_snapshots set .qetl.snapshot.empty[]];
    .qetl.snapshot.reload[]}

/ ----------------------------------------------------------------- WRITING

/ Private: write a new row to disk, under the store's lock, after attach: to the tail,
/ or - when there is no base yet, or the tail would reach tail_max - into a new base
/ holding every stored row and it, and then an empty tail. The base is written before
/ the tail is emptied, so a crash between the two leaves the tail's rows in both,
/ which audit reads as one. The new base is what base_cache holds after: every row
/ in it was verified by the attach before, or digested from its content here.
/ @private
.qetl.snapshot.append:{[row]
    p:.qetl.snapshot.path[];
    tp:.qetl.snapshot.tail_path[];
    tail:.qetl.snapshot.read_tail[];
    if[(not ()~key hsym `$p) and .qetl.snapshot.tail_max>1+count tail;
        :.qetl.job.bounded.state.durable_set[tp;tail,row]];
    t:.qetl.snapshot.store[],row;
    .qetl.job.bounded.state.durable_set[p;t];
    `.qetl.snapshot.base_cache set `path`bytes`rows!(p;read1 hsym `$p;update digest_ok:1b from t);
    if[not ()~key hsym `$tp; .qetl.job.bounded.state.durable_set[tp;.qetl.snapshot.empty[]]];
    p}

/ Record a snapshot under an id the caller names, or confirm it is already there.
/ .
/ THE WRITE-ONCE RULE. Under the store's lock, after reloading what other
/ processes wrote: an id that is absent is appended (to the tail, or folded into
/ the base with it - append); an id present with the same
/ digest is returned unchanged; an id present with another digest is refused.
/ Nothing is ever updated, so the first actor, time and reason stand.
/ @param id the snapshot id
/ @param kind the snapshot kind
/ @param content a dictionary of symbol to value
/ @param actor who is recording it, a symbol
/ @param reason why, a non-empty string
/ @return the id
/ @throws error for an id in use with different content, an empty reason, a content that cannot be rendered, or a store that fails verification
/ @eg .qetl.snapshot.record_as[`markout_eg;`markout;enlist[`a]!enlist 1;`eg;"example"]
.qetl.snapshot.record_as:{[id;kind;content;actor;reason]
    if[not (-11h=type id) and not null id; '"snapshot: id must be a non-null symbol"];
    reason:(),reason;
    if[not (10h=type reason) and 0<count reason; '"snapshot: a reason is required - say why this configuration was recorded"];
    if[not (-11h=type actor) and not null actor; '"snapshot: actor must be a non-null symbol"];
    dg:.qetl.snapshot.digest[kind;content];
    / one row as a table: a row given as a list reads a vector in it as several rows
    row:([] snapshot_id:enlist id; kind:enlist kind; digest:enlist dg; content:enlist -8!content;
        created_at:enlist .z.p; actor:enlist actor; reason:enlist reason);
    .qetl.job.bounded.state.with_file_lock[`etl_config_snapshots;{[row]
        .qetl.snapshot.attach[];
        id:first row`snapshot_id;
        held:select from .qetl.snapshot.store[] where snapshot_id=id;
        if[count held;
            if[not (first held`digest)~first row`digest;
                '"snapshot: ",string[id]," already exists with a different configuration (digest ",string[first held`digest]," against ",string[first row`digest],") - a snapshot is write-once; a changed configuration is a new snapshot"];
            :id];
        .qetl.snapshot.append row;
        `etl_config_snapshots insert row;
        / its digest was just computed from its content: verified as it is written
        `.qetl.snapshot.checked set .qetl.snapshot.checked,1!select snapshot_id, kind, digest, content from row;
        id};enlist row];
    .qetl.snapshot.verified::distinct .qetl.snapshot.verified,id;
    id}

/ Record a configuration under the id its content gives it.
/ @param kind the snapshot kind
/ @param content a dictionary of symbol to value
/ @param reason why it is being recorded, a non-empty string
/ @return the id
/ @throws error as record_as does
/ @eg .qetl.snapshot.record[`markout;enlist[`a]!enlist 1;"example"] like "markout_*"  ->  1b
.qetl.snapshot.record:{[kind;content;reason]
    .qetl.snapshot.record_as[.qetl.snapshot.id_of[kind;content];kind;content;.z.u;reason]}

/ ----------------------------------------------------------------- READING

/ Several snapshots, digest checked, in the order asked.
/ .
/ Reads the file, not memory, so a snapshot another process recorded is seen, and
/ it reads it ONCE however many ids are asked for. It never falls back to another
/ snapshot: an unknown id is an error, because a lookup that substituted the latest
/ configuration would answer for the wrong conditions and look right.
/ @param ids the snapshot ids
/ @return the snapshots, one row per id, in the order of ids (the schema's columns)
/ @throws error when an id is null, not recorded, or its digest does not match its content
/ @eg count .qetl.snapshot.require_many `symbol$()
.qetl.snapshot.require_many:{[ids]
    if[any null ids; '"snapshot: a result row names no configuration (null config_id)"];
    a:.qetl.snapshot.audit[];
    if[count gone:ids where not ids in a`snapshot_id;
        '"snapshot: ",(", " sv string distinct gone)," is not recorded - a result must name the configuration that produced it; there is no default to fall back to"];
    r:a ((a`snapshot_id)?ids);
    if[count bad:r[`snapshot_id] where not r`digest_ok;
        '"snapshot: the digest of ",(", " sv string distinct bad)," does not match its content - the store was changed outside the interface"];
    .qetl.snapshot.verified::distinct .qetl.snapshot.verified,ids;
    .qetl.snapshot.schema#r}

/ One snapshot, digest checked: require_many for a single id.
/ @param id the snapshot id
/ @return a one-row table of the snapshot
/ @throws error when the id is null, not recorded, or its digest does not match its content
/ @eg .qetl.snapshot.require .qetl.snapshot.record[`markout;enlist[`a]!enlist 1;"example"]
.qetl.snapshot.require:{[id] .qetl.snapshot.require_many enlist id}

/ A snapshot's content.
/ @param id the snapshot id
/ @return the content dictionary
/ @throws error as require does
/ @eg .qetl.snapshot.content_of .qetl.snapshot.record[`markout;enlist[`a]!enlist 1;"example"]
.qetl.snapshot.content_of:{[id] .qetl.snapshot.decode first (.qetl.snapshot.require id)`content}

/ Refuse ids that are not durably recorded: the publish path's guard.
/ .
/ A result must not become visible before the snapshot that explains it is on disk.
/ An id this process has already verified is trusted (nothing removes a snapshot);
/ any other is looked up in the file, digest checked.
/ @param ids the snapshot ids the rows about to be published name
/ @return the distinct ids
/ @throws error naming an id that is null, not recorded, or whose digest fails
/ @eg .qetl.snapshot.require_pinned `symbol$()  ->  `symbol$()
.qetl.snapshot.require_pinned:{[ids]
    ids:distinct ids;
    if[any null ids; '"snapshot: a result row names no configuration (null config_id)"];
    if[count todo:ids where not ids in .qetl.snapshot.verified; .qetl.snapshot.require_many todo];
    ids}

/ The kind of a record that an older snapshot was chosen again (choose).
.qetl.snapshot.choice_kind:`snapshot_choice

/ When each snapshot was last the one chosen: when it was stored, or when choose last recorded it chosen again.
/ @param a rows of audit, all of them: the choices are among them
/ @return a timestamp per row
/ @eg .qetl.snapshot.chosen_at 0#.qetl.snapshot.audit[]  ->  `timestamp$()
.qetl.snapshot.chosen_at:{[a]
    c:select content, created_at from a where kind=.qetl.snapshot.choice_kind, digest_ok;
    if[0=count c; :a`created_at];
    last_at:exec max at by id from ([] id:{[x] (.qetl.snapshot.decode x)`chosen} each c`content; at:c`created_at);
    (a`created_at)|last_at a`snapshot_id}

/ Record that these fitted snapshots are the ones in use, where another of the same key was chosen since. A snapshot is write-once, so a fit
/ that comes out as an older one did (A, then B, then A again) stores nothing, and a reader that breaks a tie by the time stored went on with
/ B while the fits table named A. The choice is a snapshot of its own, in the same store: a reader needs no table, and a store that is
/ copied or read elsewhere carries it.
/ @param fits every stored fit: model_id, recorded (chosen_at) and the key's columns
/ @param ks the key's columns, which two fits of the same thing share
/ @param ids the snapshots now in use
/ @return ids
/ @eg .qetl.snapshot.choose[([] sym:`symbol$(); model_id:`symbol$(); recorded:`timestamp$());enlist `sym;`symbol$()]  ->  `symbol$()
.qetl.snapshot.choose:{[fits;ks;ids]
    {[fits;ks;r]
        same:fits where (ks#fits)~\:ks#r;
        if[any (not same[`model_id]=r`model_id) and same[`recorded]>=r`recorded;
            c:`chosen`at!(r`model_id;.z.p);
            .qetl.snapshot.record_as[.qetl.snapshot.id_of[.qetl.snapshot.choice_kind;c];.qetl.snapshot.choice_kind;c;.z.u;"an older fit is the one in use again"]]}[fits;ks] each fits where (fits`model_id) in ids;
    ids}

/ Every snapshot, oldest first, without its content - what a listing shows.
/ .
/ `datasets` is the datasets a snapshot's content says it configures (its `datasets`
/ field, empty when it names none), so a reader can ask "the snapshots of fx_markout"
/ without knowing what a kind's content looks like.
/ @param kind a kind to keep, or ` for all
/ @return snapshot_id, kind, datasets, digest, created_at, actor, reason, digest_ok
/ @throws error when the file is not a snapshot table
/ @eg count .qetl.snapshot.list[`]
.qetl.snapshot.list:{[kind]
    a:.qetl.snapshot.audit[];
    a:`created_at xasc a;
    k:kind;
    a:$[null k; a; select from a where kind=k];
    / a damaged row is listed (digest_ok false, no datasets), not a crash of the whole listing (#3262)
    a:update datasets:{[b] @[{[b] c:.qetl.snapshot.decode b; $[(99h=type c) and `datasets in key c; `symbol$c`datasets; `symbol$()]};b;{[e] `symbol$()}]} each content from a;
    `snapshot_id`kind`datasets`digest`created_at`actor`reason`digest_ok#a}

/ A snapshot as a reader shows it: one row per recorded field, then one per parameter.
/ .
/ Digest checked, so a snapshot whose content no longer matches its digest is an
/ error here rather than a display of values nobody can vouch for.
/ @param id the snapshot id
/ @return field, text: snapshot_id, kind, digest, created_at, actor, reason, then each content key
/ @throws error when the id is not recorded or its digest does not match its content
/ @eg count .qetl.snapshot.show .qetl.snapshot.record[`markout;enlist[`a]!enlist 1;"example"]
.qetl.snapshot.show:{[id]
    s:.qetl.snapshot.require id;
    own:`snapshot_id`kind`digest`created_at`actor`reason!first each (s`snapshot_id;s`kind;s`digest;s`created_at;s`actor;s`reason);
    all_:own,.qetl.snapshot.decode first s`content;
    ([] field:key all_; text:{$[10h=type x; x; -11h=type x; string x; .qf.util.full x]} each value all_)}

\d .
