/ io_manager.q - where a worker's output goes, as a declaration rather than a
/ hardcoded table insert (.qetl.io).
/ .
/ Before this, .qetl.job.bounded.publish was four lines and they decided everything:
/ .
/     t:.qetl.source.def[(.qetl.job.bounded.def worker)`source]`target;
/     if[not t in tables `.; t set 0#batch];
/     t insert batch;
/ .
/ Every worker wrote to an in-process table named by its source declaration,
/ and that was the only thing it could do. (Today the table is the worker's
/ output dataset: a source declares no `target`, and declaring one is refused.) There was no way to capture a
/ worker's output in a test without touching a table, to write the same asset
/ somewhere else, or to change where an asset lands without editing the
/ shell. Compute and storage change for different reasons and at different
/ times, which is the whole argument for separating them.
/ .
/ WHAT A MANAGER IS. A dictionary carrying a `write` function - the same
/ shape .qetl.source already uses for a source, and for the same reason: a dict of
/ functions is a first-class value in q, so a pluggable component needs no
/ new language mechanism, only a second instance of a pattern already
/ shipped here.
/ .
/ WHY THERE IS NO `read` OR `exists`. A general IO manager has both. Nothing
/ in this framework reads a target back through an abstraction - downstream
/ workers read the q table directly, in-process - so a `read` here would be a
/ capability reached from no live path. This repository has found four of
/ those in as many days (docs/man.q, .qetl.coverage.require_schema, .qetl.cfg.set_layers,
/ .qf.mkt), and each read as protection it was not providing. They go in when
/ something calls them.

\d .

/ The keys a manager must carry. One, for now, and the list exists so that
/ adding a second is a change to this line rather than to every validator.
.qetl.io.required:enlist `write

/ A manager MAY also carry `finish`, a niladic function the bounded-worker
/ shell calls once, after a run's last window. It exists for a store whose
/ appended windows are not finished data until something runs over all of
/ them - the HDB writer below sorts and applies attributes there. A manager
/ without one needs nothing at the end, which is every in-memory one.
/ `stream` is a dictionary of functions that write one date a sym at a time and swap it in once (io_hdb_stream.q): the HDB writer's, for a rebuild.
.qetl.io.optional:`write_keyed`finish`flush`recover`on_ready`eod_waiting`missed`days_of`partition_column`holds`stream`held

/ `write_keyed` takes (target;batch;opts) and honours opts`on_conflict - what to
/ do when an incoming row's row_key is already in the target. See CONFLICTS.

/ `flush` takes a timestamp and finishes only what lies wholly before it - the
/ shell calls it after every window with the window's end, so a store can
/ make finished parts of a run usable before the run ends. It returns
/ `finished`pending: how many parts it finished, and how many are still open.
/ .
/ `recover` takes (target;range_from;range_to) and queues for the next
/ finish whatever of `target` in that range a previous run wrote and never
/ finished - a run killed between recording a window's coverage and
/ finishing its partition. It returns how many parts it queued. The shell
/ calls it at the start of every run, because coverage already calls those
/ windows done, so no later run writes them again and nothing else would.
/ .
/ `on_ready` is the deployment's hook, not the store's: called after every
/ flush and finish with `finished`pending`final, it decides what to do now
/ that more is finished - a TorQ runner asks the HDB to reload. Kept off the
/ store so the store stays TorQ-free (scripts/gates/check.py etl-layering).

/ `eod_waiting` takes a list of dates and returns the ones end of day has not
/ yet handed over (the plan reads it, #2186); `missed` takes one of them and returns why
/ end of day never will hand it over, "" when it may; `days_of` takes timestamps and
/ returns the dates they fall on in the store's own calendar (#2193); `holds`
/ takes (target;batch;opts) and returns one symbol per partition the batch falls on:
/ are `all, `part or `none of its rows still there (a remote receiver asks, #2845). The HDB manager carries
/ them all, and its `partition_column` (the column it partitions by when a batch has no `time`); a manager without them is taken as having nothing waiting, calendar days,
/ and rows always held.
/ .
/ `held` takes (target;batch;opts) and returns the rows the target holds in the window opts name (time_column, range_from, range_to,
/ and partition_column and partition for a worker that shares the dataset), in the batch's columns: what a reaction is handed (handed)
/ for every strategy but `replace. The memory and HDB
/ managers carry it; one without it hands over the batch as the write folded it, as before.
/ .
/ Any other key is refused: a misspelt `flush` used to be dropped, and the
/ worker then ran with no flush and said nothing.

/ Refuse a manager that is not one, naming what is wrong.
/ .
/ Checked at DECLARATION rather than at first write, because a worker with a
/ malformed io manager should fail at define time - not halfway through a
/ backfill, having already fetched a window it is now unable to store.
/ @param mgr the candidate manager
/ @return 1b when acceptable
/ @throws error naming the missing key, or the key whose value is not a function
.qetl.io.require_manager:{[mgr]
    if[not 99h=type mgr;
        '"require_manager: an io manager must be a dictionary carrying ",
         ", " sv string .qetl.io.required];
    missing:.qetl.io.required where not .qetl.io.required in key mgr;
    if[count missing;
        '"require_manager: io manager is missing ",", " sv string missing];
    if[not .qetl.declared.callable mgr`write;
        '"require_manager: an io manager's write must be a function taking (target;batch)"];
    if[(`finish in key mgr) and not .qetl.declared.callable mgr`finish;
        '"require_manager: an io manager's finish must be a niladic function"];
    if[(`write_keyed in key mgr) and not .qetl.declared.callable mgr`write_keyed;
        '"require_manager: an io manager's write_keyed must be a function taking (target;batch;opts)"];
    if[(`flush in key mgr) and not .qetl.declared.callable mgr`flush;
        '"require_manager: an io manager's flush must be a function taking a timestamp"];
    if[(`recover in key mgr) and not .qetl.declared.callable mgr`recover;
        '"require_manager: an io manager's recover must be a function taking (target;range_from;range_to)"];
    if[(`on_ready in key mgr) and not .qetl.declared.callable mgr`on_ready;
        '"require_manager: an io manager's on_ready must be a function taking a dictionary"];
    if[(`eod_waiting in key mgr) and not .qetl.declared.callable mgr`eod_waiting;
        '"require_manager: an io manager's eod_waiting must be a function taking a list of dates"];
    if[(`missed in key mgr) and not .qetl.declared.callable mgr`missed;
        '"require_manager: an io manager's missed must be a function taking a date"];
    if[(`days_of in key mgr) and not .qetl.declared.callable mgr`days_of;
        '"require_manager: an io manager's days_of must be a function taking timestamps"];
    if[(`holds in key mgr) and not .qetl.declared.callable mgr`holds;
        '"require_manager: an io manager's holds must be a function taking (target;batch;opts)"];
    if[`stream in key mgr;
        if[not $[99h=type mgr`stream; all `open`append`commit`abort`spared`spared_syms`held in key mgr`stream; 0b];
            '"require_manager: an io manager's stream must be a dictionary of open, append, commit, abort, spared, spared_syms and held (io_hdb_stream.q)"]];
    unknown:(key mgr) except .qetl.io.required,.qetl.io.optional;
    if[count unknown;
        '"require_manager: unknown key(s) ",(", " sv string unknown)," - an io manager carries ",", " sv string .qetl.io.required,.qetl.io.optional];
    1b}

/ ------------------------------------------------------------ CONFLICTS
/ .
/ WHAT TO DO WHEN A ROW IS ALREADY THERE. A source declares a row_key - the
/ column(s) naming a row - and until this section nothing used it: every
/ write appended. Coverage stops a same-version re-run fetching a window
/ twice, but a restatement under a new source_version fetches it again, and
/ appending then doubled every row in the HDB. So a write says how to treat
/ an incoming row whose key the target already holds:
/ .
/   upsert   the incoming row replaces it; new keys are added. The default:
/            a restatement corrects what was there.
/   replace  the target's rows inside this window's range go, then the batch
/            is written - for a source that can also REMOVE rows, which an
/            upsert never would.
/   ignore   the row already there stays; the incoming one is dropped.
/   fill     row by row: a new key is added; a stored row with a null where the
/            incoming row has a value is replaced WHOLE by it; every other
/            stored row stays as stored. Nothing is deleted. For data that
/            was missing when a window was first computed: a restatement
/            patches the gaps and leaves what was complete untouched. Whole
/            row, not the null cells: a fresh value beside a stale status is
/            a row that contradicts itself (#3087).
/   append   no check - the old behaviour, for data with no real key.
/   fail     refuse, writing nothing, naming how many rows clash.
/ .
/ Under fill, a cell is null when it is an atom null or an empty list (a general
/ or nested column), and a null in the batch never overwrites a value. Only the
/ key and `time are not compared (fill_cols). A kept row whose batch row differs
/ in a column both hold is counted (kept_different), not acted on.
/ .
/ Which gaps patch a row is the write's to say (#3486): opts`fill_columns names
/ the columns whose gaps count (default every compared column), and
/ opts`fill_when is `any (a gap in one of them, the default) or `all (every one
/ of them null in the stored row, and the batch supplying at least one). The
/ row is still replaced whole, so the no-loss check stays over every compared
/ column: a selected column never lets a null elsewhere erase a value.
/ .
/ Keys are matched within what one write sees - for the HDB writer, one date
/ partition. Within one batch the LAST row of a key wins (the FIRST, for
/ ignore), so a batch that repeats itself writes each key once.

/ The strategies, and the one a worker gets when it declares none.
.qetl.io.strategies:`upsert`replace`ignore`fill`append`fail
.qetl.io.default_strategy:`upsert

/ Refuse what is not a strategy, naming the ones that are.
/ @param strategy the candidate, a symbol
/ @return the strategy
/ @eg .qetl.io.require_strategy `upsert  ->  `upsert
.qetl.io.require_strategy:{[strategy]
    if[not strategy in .qetl.io.strategies;
        '"on_conflict must be one of ",(", " sv string asc .qetl.io.strategies)," - not ",string strategy];
    strategy}

/ Private: true at the first occurrence of each row of `k`, a table of keys.
/ @private
.qetl.io.first_seen:{[k] (til count k)=k?k}

/ Private: refuse a batch with a null guid in a row_key column. PeachQ's `?`
/ and `in` never find 0Ng in a guid column (`=` does), so a stored null key was
/ never matched and `ignore appended its twin where KDB-X ignored it (#3388).
/ A null guid identifies nothing, so it is refused at write, the same on every q.
/ @private
.qetl.io.require_guid_keys:{[target;batch;kc]
    g:kc where {[batch;c] 2h=type batch c}[batch] each kc;
    n:{[batch;c] sum null batch c}[batch] each g;
    if[any n>0;
        '"on_conflict: ",string[target],"'s row_key ",(", " sv string g where n>0)," holds a null guid in ",
         string[sum n]," row(s) - a null guid identifies no row, so it cannot be a key"]}

/ Private: true at the last occurrence of each row of `k`.
/ @private
.qetl.io.last_seen:{[k] n:count k; (til n)=(n-1)-(reverse k)?k}

/ Private: the attributes off every column, so a table built from pieces of
/ a p#sym partition can be written back - finish sorts it and puts p# back.
/ @private
.qetl.io.plain:{[t] c:cols t; a:c where not null attr each t c; $[count a; @[t;a;`#]; t]}

/ What `existing` becomes when `batch` is written into it under `strategy`.
/ .
/ Pure: no table is read or written here, so every strategy is tested on
/ two literals. The writers below call it once per target - per partition,
/ for the HDB.
/ @param strategy one of `strategies`
/ @param existing the rows the target holds, 0# when it holds none
/ @param batch the rows being written, the same columns as `existing`
/ @param opts row_key, target (for messages), and for replace time_column,
/   range_from and range_to - the window, end exclusive - and, when several
/   workers fill the dataset, partition_column and partition: the column that
/   holds a worker's partition and its value, which confine the clear to that
/   worker's rows (#1476) - and life_columns with read_spans, which spare the
/   rows the writer could not have made again (window_rows) - or subject,
/   names and in_place, which do so by what it made (remade)
/ @return the table the target should hold afterwards
/ @throws error when the columns differ, or under `fail when a key clashes
/ @eg .qetl.io.resolve[`upsert;([] id:1 2; v:10 20);([] id:2 3; v:21 30);`row_key`target!(`id;`t)]  ->  ([] id:1 2 3; v:10 21 30)
.qetl.io.resolve:{[strategy;existing;batch;opts]
    .qetl.io.require_strategy strategy;
    kc:(),opts`row_key;
    if[not (asc cols existing)~asc cols batch;
        '"on_conflict: ",string[opts`target]," holds ",(" " sv string cols existing),
         " but the batch has ",(" " sv string cols batch)];
    batch:(cols existing)#batch;
    / Same names, same types: joined, two types would make a mixed column,
    / and that is what would be written to disk. An empty batch adds no
    / values to mix, and its nested columns are untyped `()` (meta says " "),
    / so comparing it would refuse an empty window for nothing.
    if[(count existing) and count batch;
        if[not (exec t from meta existing)~exec t from meta batch;
            '"on_conflict: ",string[opts`target],"'s batch types differ from what it holds"]];
    if[`append=strategy; :existing,batch];
    .qetl.io.require_guid_keys[opts`target;batch;kc];
    if[`ignore=strategy;
        fresh:batch where .qetl.io.first_seen kc#batch;
        :existing,fresh where not (kc#fresh) in kc#existing];
    fresh:batch where .qetl.io.last_seen kc#batch;
    if[`fill=strategy;
        if[0=count existing; :fresh];
        p:.qetl.io.fill_plan[existing;batch;opts];
        / A stored row is replaced when patched; its fresh twin is then written
        / once, wherever it came from. Rows the batch does not touch stay as stored.
        take:(til count p`fresh) in (p`j) where p`patch;
        new:not (kc#p`fresh) in kc#existing;
        :(existing where not p`patch),(p`fresh) where take or new];
    clash:(kc#fresh) in kc#existing;
    if[(`fail=strategy) and any clash;
        '"on_conflict fail: ",string[sum clash]," row(s) of ",string[opts`target],
         " already there by ",", " sv string kc];
    hit:(kc#existing) in kc#fresh;
    if[not `replace=strategy; :(existing where not hit),fresh];
    / A replace clears a WINDOW, judged by the rows' own time column. With
    / none to judge by, the only thing left is the key, which reaches rows
    / outside the window (#2197) - so refuse rather than guess.
    tcol:$[`time_column in key opts; opts`time_column; `];
    if[(null tcol) or not tcol in cols existing;
        '"on_conflict replace: ",string[opts`target]," has no time column to bound the window by (time_column ",
         $[null tcol; "unset"; string tcol]," is not one of ",(" " sv string cols existing),
         ") - replace clears a window, never a key across the table"];
    own:.qetl.io.window_rows[existing;opts];
    inside:own 0;
    / A partitioned worker clears its own rows only: the window holds its
    / siblings' rows too, and they are not this batch's to withdraw (#1476).
    / Absent for a dataset one worker fills, where the window is all its own.
    / Before the key match is confined to the window, not after: a sibling's
    / row sharing a key that omits the partition column was otherwise
    / withdrawn as a key hit (#3196).
    if[(`partition_column in key opts) and not null opts`partition_column;
        own:own and\: (existing opts`partition_column)=opts`partition;
        inside:own 0];
    / A key match outside the window is another window's row, kept: by key
    / alone a key without time took the earlier windows' rows with it (#2595).
    hit:hit and own 1;
    / a row the batch makes nothing in place of goes only when the run could have made it (remade)
    if[`subject in key opts;
        if[count i:where inside and not hit;
            inside[i]:.qetl.io.remade[existing i;fresh;opts,enlist[`names_held]!enlist distinct (opts`names)#existing where own 0]]];
    (existing where not hit or inside),fresh}

/ Private: which stored rows of a `replace window may be cleared though nothing in the batch says they are wrong: `spare_unread`'s rule
/ (bounded_conflict.q).
/ .
/ A rebuild that read less than the live job did cannot make every row the job made, and nothing in its batch says so. So a stored row
/ goes when the batch holds its key, and otherwise only
/ .  when it was made again under another name: one of `names` differs, the old names have no row in the batch, the new ones none in
/    the store, and every row the two have a key in common for is the same row (floats to 1e-9: the live job sums in another order). That
/    is a feed refiled under a corrected venue; a venue whose input is gone while another arrived is not the same rows;
/ .  or, with `in_place` (an import, whose rows are the source's own), when the batch has a row of the same instant and `subject`: a
/    corrected price. A row that merely vanished may be of an answer cut short.
/ Everything else stays, and is logged (log_spared).
/ @param held the stored rows in question, all of the window
/ @param fresh the batch, one row per key
/ @param opts as resolve takes them, with subject, names and in_place; names_held (the names the store holds in the window) to look for
/   rows made again under another name
/ @return a boolean per held row
/ @private
.qetl.io.remade:{[held;fresh;opts]
    plain:.qetl.io.unenumerated;
    held:plain held; fresh:plain fresh;
    kc:(),opts`row_key; sj:opts`subject; nm:opts`names;
    ok:(kc#held) in kc#fresh;
    if[opts`in_place; at:distinct (opts`time_column),sj; ok:ok or (at#held) in at#fresh];
    if[(0=count fresh) or not `names_held in key opts; :ok];
    new:fresh where not (nm#fresh) in plain opts`names_held;
    gone:where not (nm#held) in nm#fresh;
    / one new name at a time: a sym's venues all have a row under the rest of the key
    one:{[h;new;kc;nm;c] {[h;new;kc;nm;c;v] .qetl.io.renamed[h;new where v=new c;kc except c;nm]}[h;new;kc;nm;c] each distinct new c}[held gone;new;kc;nm];
    @[ok;gone;or;(|/) (enlist count[gone]#0b),raze one each nm inter kc]}

/ Private: which rows were made again as `new` under one other name: those with a row of the rest of the key there, of a name none of
/ whose rows differs from its own.
/ @private
.qetl.io.renamed:{[held;new;rest;nm]
    j:(rest#new)?rest#held;
    at:where j<count new;
    if[0=count at; :count[held]#0b];
    alike:{[a;b] $[9h=type a; (a=b) or ((null a) and null b) or 1e-9>=abs (a-b)%1e-300|abs a; a~'b]};
    cs:(cols held) except `time,nm;
    same:(&/) alike'[(held at) cs;(new j at) cs];
    t:nm#held at;
    @[count[held]#0b;at;:;not t in t where not same]}

/ Private: WARN, on the storage channel, of the window's rows a sparing `replace left: how many, on which date (none for a manager without
/ partitions), of what, why, and how to clear them.
/ @private
.qetl.io.log_spared:{[target;held;batch;opts;dt]
    if[not any `subject`life_columns in key opts; :()];
    inside:first .qetl.io.window_rows[held;`life_columns _ opts];
    if[(`partition_column in key opts) and not null opts`partition_column; inside:inside and (held opts`partition_column)=opts`partition];
    kc:(),opts`row_key;
    left:held where inside;
    left:left where not (kc#left) in kc#batch;
    early:$[`life_columns in key opts; {[f;e] (not null e) and e<f}[opts`range_from;left last opts`life_columns]; count[left]#0b];
    by_cols:$[`subject in key opts; opts`subject; kc where 11h=abs type each .qetl.io.unenumerated[0#left] kc];
    say:{[target;opts;dt;by_cols;left;why]
        if[0=count left; :()];
        what:5 sublist desc count each group `$"|" sv/: flip string left by_cols;
        .[{.qetl.log.ch.warn[`storage;x;y]};(why;(`target`range_from`range_to!(target;opts`range_from;opts`range_to)),($[null dt; ()!(); enlist[`date]!enlist dt]),`rows`of!(count left;what));::];}[target;opts;dt;by_cols];
    say[left where not early;"replace: rows of the window were left as they were - this run read nothing it could make them again from (missing input, a missing fit, a name no longer there), so they may be right or stale; to remove them on purpose, run the window again with --on-conflict replace"];
    say[left where early;"replace: rows that ended before the window were left as they were - the window before owns them; if they are stale, rebuild that window too, or run this one again with --on-conflict replace"];}

/ Which stored rows a `replace of a window may clear: those it owns, and those it clears only when the batch holds their key.
/ .
/ Both are the rows whose time column lies inside the window - unless the write names `life_columns`, the columns saying when a
/ row's subject began and ended (an order's created_time and done_time; the end is null while it is open). Then a row in the
/ window the writer could not have made again is not its own to clear: one whose subject began on an instant outside `read_spans`,
/ what the writer read (an order older than the source's reach, or created on a day whose partition is gone), one whose
/ subject ended before the window (the day before's, stamped just after its end), and one whose subject the writer did not see
/ both begin and end (`settled`): what it did not see may be missing. Such a row goes only when the batch holds its key; so
/ does a row whose subject ended inside the window, wherever its own stamp fell.
/ @param existing the stored rows, or a mapped table with these columns
/ @param opts as resolve takes them; life_columns, read_spans (table range_from, range_to, ascending) and settled (a table naming subjects) together, or none
/ @return two booleans per row, as two vectors: owned; clearable by key
/ @eg .qetl.io.window_rows[([] t:2026.01.02D09:00 2026.01.02D00:00:01; born:2#2026.01.01D10:00; done:0Np,2026.01.01D23:59);`time_column`range_from`range_to`life_columns`read_spans`settled!(`t;2026.01.02D00:00;2026.01.03D00:00;`born`done;([] range_from:enlist 2026.01.01D00:00; range_to:enlist 2026.01.03D00:00);([] born:enlist 2026.01.01D10:00))]  ->  (10b;11b)
.qetl.io.window_rows:{[existing;opts]
    in_window:{[o;x] (x>=o`range_from) and x<o`range_to}[opts];
    inside:in_window existing opts`time_column;
    if[not `life_columns in key opts; :(inside;inside)];
    born:existing first opts`life_columns;
    ended:existing last opts`life_columns;
    s:opts`read_spans;
    i:(s`range_from) bin born;
    read:(i>=0) and born<(s`range_to) i;
    own:inside and read and (null ended) or ended>=opts`range_from;
    if[count i:where own; st:opts`settled; own[i]:.qetl.io.unenumerated[((cols st)#existing) i] in st];
    (own;inside or in_window ended)}

/ Private: a table's rows with the symbols its enumerations stand for.
/ @private
.qetl.io.unenumerated:{[t] flip {$[20<=abs type x; value x; x]} each flip t}

/ The batch without the rows a LATER one already holds the key of, for a run that goes newest first (#3456).
/ .
/ An upsert keeps the row written last. Going forward that is the later row, so a correction wins; going back
/ it is the EARLIER one, which would put the corrected value back. So there, a stored row whose time column is
/ at or after the window's end stays, and the batch's row of that key is dropped - provided a window this
/ source_version already did holds it. A later-stamped row from an older version is stale, and the restated
/ row replaces it (#3537 ETL-2). A stored row inside the window or before it is replaced as ever.
/ @param existing the rows the target holds
/ @param batch the rows being written
/ @param opts as resolve takes them; keep_later, present, asks for this: the intervals (range_from, range_to) the source_version has done; judged by time_column and range_to
/ @return the rows still to write - the batch itself when keep_later is not asked for
/ @eg .qetl.io.without_superseded[([] id:1 2; t:2026.01.01D20:00 2026.01.01D09:00);([] id:1 2; t:2#2026.01.01D10:00);`row_key`time_column`range_to`keep_later!(`id;`t;2026.01.01D12:00;([] range_from:enlist 2026.01.01D12:00; range_to:enlist 2026.01.02D00:00))]  ->  ([] id:enlist 2; t:enlist 2026.01.01D10:00)
.qetl.io.without_superseded:{[existing;batch;opts]
    if[not `keep_later in key opts; :batch];
    kc:(),opts`row_key; tc:opts`time_column;
    / a column missing from either side is resolve's to refuse, by name
    if[not all ((kc,tc) in cols existing),kc in cols batch; :batch];
    ts:`timestamp$existing tc;
    iv:opts`keep_later;
    i:(iv`range_from) bin ts;
    done:(i>=0) and ts<(iv`range_to) i;
    later:(kc#existing) where (ts>=opts`range_to) and done;
    batch where not (kc#batch) in later}

/ Private: one cell of a general column is null: an atom null, or an empty list.
/ @private
.qetl.io.empty_cell:{[x] $[0>type x; null x; 0=count x]}

/ Private: per column, one boolean per row: is the cell null - an atom null, or
/ an empty list in a general or nested column (a string, a vector per row).
/ @private
.qetl.io.null_cells:{[t;cs]
    cs!{[c] $[0h=type c; "b"$.qetl.io.empty_cell each c; "b"$null c]} each t cs}

/ Private: how a `fill write splits the stored rows. `fresh is the batch folded to
/ the last row per key; `j is each stored row's index in it (count fresh when
/ its key is absent); `hit the stored rows whose key the batch holds; `patch those
/ replaced (a gap the batch fills in the policy's columns, as its `when asks, and
/ no value it would lose in any column); `drift the kept ones whose fresh row
/ differs in some column where both hold a value. Needs a non-empty `existing.
/ @private
.qetl.io.fill_plan:{[existing;batch;opts]
    kc:(),opts`row_key;
    fresh:batch where .qetl.io.last_seen kc#batch;
    j:(kc#fresh)?kc#existing;
    hit:j<count fresh;
    vc:.qetl.io.fill_cols[existing;kc];
    pol:.qetl.io.fill_policy[existing;opts];
    ne:.qetl.io.null_cells[existing;vc];
    nf:.qetl.io.null_cells[fresh;vc];
    none:count[existing]#0b;
    / a fresh cell at j; an absent key (j past the end) indexes to false, and hit masks it
    gap:{[ne;nf;j;c] (ne c) and not (nf c) j}[ne;nf;j] each pol`columns;
    / `all: every checked column is null in the stored row, as well as one the batch fills
    empty:$[`all=pol`when; all ne pol`columns; not none];
    / A null in the batch never overwrites a value, and a whole-row replace would
    / carry that null in: a row the batch is emptier than, in any column, is kept.
    loss:{[ne;nf;j;c] (not ne c) and (nf c) j}[ne;nf;j] each vc;
    patch:(hit and empty and $[count gap; any gap; none]) and not $[count loss; any loss; none];
    both:{[existing;fresh;ne;nf;j;c] (not ne c) and (not (nf c) j) and not (existing c)~'(fresh c) j}[existing;fresh;ne;nf;j] each vc;
    drift:(hit and not patch) and $[count both; any both; count[existing]#0b];
    `fresh`j`hit`patch`drift!(fresh;j;hit;patch;drift)}

/ How a `fill write treats a batch: rows appended, stored rows patched and kept,
/ and how many kept rows differ from the batch in a column where both hold a
/ value (counted, never acted on).
/ @param existing what the target holds
/ @param batch the rows written, the same columns
/ @param opts row_key, and optionally fill_columns and fill_when (see fill_policy)
/ @return a dictionary of counts: appended, patched, kept, kept_different
/ @eg .qetl.io.fill_counts[([] id:1 2; v:1 0N);([] id:2 3; v:5 6);enlist[`row_key]!enlist `id]  ->  `appended`patched`kept`kept_different!1 1 0 0
.qetl.io.fill_counts:{[existing;batch;opts]
    kc:(),opts`row_key;
    batch:(cols existing)#batch;
    if[0=count existing; :`appended`patched`kept`kept_different!("j"$count batch where .qetl.io.last_seen kc#batch;0;0;0)];
    p:.qetl.io.fill_plan[existing;batch;opts];
    `appended`patched`kept`kept_different!"j"$(
        sum not (kc#p`fresh) in kc#existing; sum p`patch; sum (p`hit) and not p`patch; sum p`drift)}

/ Private: log what a `fill write did, on the storage channel.
/ @private
.qetl.io.log_fill:{[target;existing;batch;opts]
    c:.qetl.io.fill_counts[existing;batch;opts];
    .[{.qetl.log.ch.info[`storage;"fill: rows appended, patched, kept and kept but different";x]};
      enlist (enlist[`target]!enlist target),c;::]}

/ The key a keyed write folds a batch by: the key columns, and - where the manager partitions by time (an HDB keeps a key
/ once per date partition, #2197) - the partition each row falls in, so a key repeated across midnight stays two rows.
/ @private
.qetl.io.fold_key:{[mgr;batch;row_key]
    kt:(),row_key; kt:kt#batch;
    / the column the writer partitions by: time, else the manager's partition_column (hdb_rows)
    tc:$[`time in cols batch; `time; `partition_column in key mgr; mgr`partition_column; `];
    $[(`days_of in key mgr) and tc in cols batch; flip (enlist[`pday]!enlist (mgr`days_of) batch tc),flip kt; kt]}

/ The batch as a keyed write folds it: one row per key, the last - the first
/ under `ignore - as resolve keeps them; `append keeps every row. What a
/ reaction is handed as published, so it sees the rows the target holds and
/ not the ones the fold took away (#2879). A manager with days_of folds per
/ partition, as its writer does.
/ @param mgr the io manager the batch is written through
/ @param strategy one of `strategies`
/ @param batch the rows
/ @param row_key the key columns
/ @return the rows that are written
/ @eg .qetl.io.kept[.qetl.io.memory;`upsert;([] id:1 1 2; v:1 2 3);`id]  ->  ([] id:1 2; v:2 3)
.qetl.io.kept:{[mgr;strategy;batch;row_key]
    if[`append=strategy; :batch];
    batch where $[`ignore=strategy; .qetl.io.first_seen; .qetl.io.last_seen] .qetl.io.fold_key[mgr;batch;row_key]}

/ The rows a reaction is handed: what the target holds for the window when the manager can read it back (`held`), else the batch as the
/ write folded it (kept). Every strategy but `replace leaves the window holding rows the batch does not carry - `upsert, `fail, `ignore and
/ `fill keep rows of the dataset's own, `append adds to them - so a reaction handed the batch would derive from other rows than the
/ dataset has. `replace leaves the window as the fold, so it reads nothing. Called when a reaction runs (.qetl.job.bounded.reaction_rows),
/ never during the write, so a failed read leaves the reaction owed and not the window unpublished.
/ @param mgr the io manager the batch was written through
/ @param target the table written
/ @param strategy one of `strategies`
/ @param batch the rows
/ @param opts the write's opts: row_key, and for held time_column, range_from and range_to, and the worker's output_reach as reach
/ @return the rows to hand to reactions
/ @eg .qetl.io.handed[.qetl.io.memory;`ioh_eg;`replace;([] id:1 1 2; v:1 2 3);enlist[`row_key]!enlist `id]  ->  ([] id:1 2; v:2 3)
.qetl.io.handed:{[mgr;target;strategy;batch;opts]
    $[(not `replace=strategy) and `held in key mgr; (mgr`held)[target;batch;opts]; .qetl.io.kept[mgr;strategy;batch;opts`row_key]]}

/ Private: the rows of a table inside a window, as the write's opts name it - a worker that shares the dataset with others owns its
/ partition's rows only (as without_superseded).
/ @private
.qetl.io.in_window:{[t;opts]
    if[not opts[`time_column] in cols t; :t];
    w:((>=;opts`time_column;opts`range_from);(<;opts`time_column;opts`range_to));
    if[(`partition_column in key opts) and not null opts`partition_column; w,:enlist (=;opts`partition_column;enlist opts`partition)];
    .qetl.query.local[`storage;{[t;w] ?[t;w;0b;()]};(t;w)]}

/ Private: the memory manager's held - its table's rows in the window, in the batch's columns.
/ @private
.qetl.io.held_memory:{[target;batch;opts]
    if[not target in tables `.; :0#batch];
    t:value target;
    / no window column to cut on: the batch, as the write folded it - the whole table would be every window's rows
    if[not opts[`time_column] in cols t; :batch];
    (cols[batch] inter cols t)#.qetl.io.in_window[t;opts]}

/ Private: how many rows of `batch` a keyed write put in the target - what
/ write_keyed returns, recorded as rows_published (#2870). Not count batch: a
/ key the batch repeats folds to one row, and under `ignore a key the target
/ already held writes nothing.
/ @param strategy the strategy written under
/ @param existing what the target held before
/ @param batch the rows written
/ @param resolved what resolve made of them
/ @param opts the write's opts: row_key, and fill's fill_columns and fill_when
/ @private
.qetl.io.written:{[strategy;existing;batch;resolved;opts]
    $[`append=strategy; count batch;
      `ignore=strategy; count[resolved]-count existing;
      `fill=strategy; sum (.qetl.io.fill_counts[existing;batch;opts]) `appended`patched;
      count .qetl.io.kept[()!();strategy;batch;opts`row_key]]}

/ ------------------------------------------------------------- MANAGERS

/ Private: append a batch to a root table, creating it from the batch's own
/ shape when absent.
/ .
/ Backtick form (`target set / insert), because inside \d .qetl.io a bare name
/ resolves to .qetl.io.<name> rather than the root table - the trap materialisation.q
/ documents at length, and the reason every write here is explicit.
/ @private
.qetl.io.write_memory:{[target;batch]
    if[not target in tables `.; target set 0#batch];
    target insert batch;
    count batch}

/ Private: write a batch under opts`on_conflict - the table as resolve says.
/ @private
.qetl.io.write_memory_keyed:{[target;batch;opts]
    existing:$[target in tables `.; value target; 0#batch];
    / The range is the window's, and opts`time_column is the column the window
    / was cut on, as the batch holds it (#972) - not `time, which a transform
    / may have moved.
    batch:.qetl.io.without_superseded[existing;batch;opts];
    target set r:.qetl.io.resolve[opts`on_conflict;existing;batch;opts,enlist[`target]!enlist target];
    if[`fill=opts`on_conflict; .qetl.io.log_fill[target;existing;batch;opts]];
    if[`replace=opts`on_conflict; .qetl.io.log_spared[target;r;batch;opts;0Nd]];
    .qetl.io.written[opts`on_conflict;existing;batch;r;opts]}

/ The default: an in-process table, which is exactly what every worker did
/ before this file existed. Named so a worker can declare it explicitly and
/ read the same as one that says nothing.
/ (enlist `write), not `write: a symbol ATOM keying a one-element list is a
/ type error in q, and the two forms look identical at a glance. Same trap
/ the shipped sources hit with row_key, and it fails loudly rather than
/ building a dictionary of the wrong shape.
.qetl.io.memory:`write`write_keyed`held!(.qetl.io.write_memory;.qetl.io.write_memory_keyed;.qetl.io.held_memory)

/ Private: count the rows and write nothing.
/ @private
.qetl.io.write_discard:{[target;batch] count batch} / noqa: QF016 IO manager write signature

/ Writes nothing, reports what it would have written.
/ .
/ Distinct from the dry-run gate, and the difference matters: dry run
/ suppresses publication, coverage AND the checkpoint together, so a dry run
/ makes no progress. This suppresses only the STORE, so a pipeline still
/ plans, fetches, checks, records coverage and advances its cursor. That is
/ what makes it useful for exercising a pipeline end to end, or for measuring
/ fetch cost without paying storage cost - neither of which a dry run can do.
/ .
/ Named `discard`, not `null` or `noop`: `null` is a q builtin, and a manager
/ called noop reads as "does nothing", which would be a fair description of
/ the dry-run gate and a wrong one for this.
.qetl.io.discard:`write`write_keyed!(.qetl.io.write_discard;{[target;batch;opts] count batch}) / noqa: QF016 IO manager write_keyed signature

/ ---------------------------------------------------------------- USE

/ The manager used when a worker's declaration names none.
/ .
/ `memory` unless something that knows the deployment says otherwise:
/ scripts/processes/torq_backfill.q sets it to an HDB writer, because where a
/ backfill's rows belong is a fact about the stack it runs in, not about the
/ worker - the same split as a streaming job's publish, which the runner
/ wires. Tests, and anything that loads the tree in plain q, keep memory.
.qetl.io.default:.qetl.io.memory

/ Make `manager` the one a worker that names none writes through, returning the one it replaces.
/ The one writer of `default` outside a deployment's own wiring: the sandbox runs of
/ verify_behaviour_bounded.q go through here, so that file does not assign a name this one defines.
/ @param manager an io manager dict (.qetl.io.memory, .qetl.io.discard or an HDB writer)
/ @return the manager that was the default before
/ @eg .qetl.io.use_default[.qetl.io.default]  ->  .qetl.io.default
.qetl.io.use_default:{[manager] was:.qetl.io.default; `.qetl.io.default set manager; was}

/ The manager a worker's declaration asks for, else `default`.
/ .
/ Defaulting rather than requiring keeps every existing worker working
/ unchanged, which is what makes this seam safe to introduce: a declaration
/ that says nothing about io gets exactly the behaviour it had before.
/ @param cfg a worker's configuration dictionary
/ @return the manager dict
/ @throws error, via require_manager, when a declared manager is malformed
/ @eg .qetl.io.for_cfg[`source`dataset`width!(`s;`d;1D)]  ->  .qetl.io.memory
.qetl.io.for_cfg:{[cfg]
    if[not `io in key cfg; :.qetl.io.default];
    m:cfg`io;
    if[(::)~m; :.qetl.io.default];
    .qetl.io.require_manager[m];
    m}

/ Do this manager's writes become queryable only when its deployment releases them?
/ .
/ True exactly when it has an on_ready hook: the hook is what asks the readers to
/ reload and calls .qetl.coverage.release_ready, so a manager with one must hold
/ readiness until then (#1094), and one without it has nothing to release it (#2658).
/ @param mgr the manager
/ @return 1b when readiness is deferred to the manager's on_ready
/ @eg .qetl.io.defers_ready .qetl.io.memory  ->  0b
.qetl.io.defers_ready:{[mgr] `on_ready in key mgr}

/ Write one batch through a manager.
/ @param mgr the manager
/ @param target the table symbol the source declaration names
/ @param batch the rows to store
/ @return the number of rows written, as the manager reports them
/ @eg .qetl.io.write[.qetl.io.memory;`demo_deals;.qpipe.source.demo_deals.fixture[]]
.qetl.io.write:{[mgr;target;batch] (mgr`write)[target;batch]}

/ How many rows of a batch share a key with another row of it - the rows a
/ keyed write folds away - logged as a WARNING when there are any (#1089).
/ @param mgr the io manager the batch is written through
/ @param target the target table, for the message
/ @param batch the rows
/ @param row_key the key columns
/ @return how many rows fold away
/ @eg .qetl.io.folded[.qetl.io.memory;`t;([] id:1 1 2; v:1 2 3);`id]  ->  1
.qetl.io.folded:{[mgr;target;batch;row_key]
    if[0=count batch; :0];
    k:(),row_key;
    n:count[batch]-count distinct .qetl.io.fold_key[mgr;batch;row_key];
    if[n>0;
        .[{.qetl.log.ch.warn[x;y;z]};(`storage;"a batch repeats a key - folded to one row per key";
            `target`row_key`rows`folded!(target;k;count batch;n));::]];
    n}

/ Write a batch under a conflict strategy (CONFLICTS above).
/ .
/ A manager without write_keyed can only append, so anything else is
/ refused for it rather than quietly appended - an upsert that silently
/ appended is the duplication this exists to stop.
/ @param mgr the manager
/ @param target the target table
/ @param batch the rows
/ @param opts on_conflict and row_key, and for `replace time_column, range_from
/   and range_to
/ @return the rows written
/ @eg .qetl.io.write_keyed[.qetl.io.discard;`t;([] id:1 2);`on_conflict`row_key!(`upsert;`id)]  ->  2
.qetl.io.write_keyed:{[mgr;target;batch;opts]
    strategy:.qetl.io.require_strategy[opts`on_conflict];
    / A key a batch repeats is folded to one row - the last, or the first
    / under `ignore (resolve). Deliberate - a later row corrects an earlier
    / one - but not silent (#1089): several sources' keys are unique only in
    / the captures sampled, and a key that stops being unique would otherwise
    / collapse rows with no trace.
    / an empty key matches no row: a bare 'rank would be all a run-time on_conflict override over an append worker's no key said
    if[(not `append=strategy) and 0=count (),opts`row_key;
        '"write_keyed: on_conflict ",string[strategy]," matches rows by a row_key and ",string[target]," was given none - declare a target_key, or use `append"];
    if[not `append=strategy; .qetl.io.folded[mgr;target;batch;opts`row_key]];
    $[`write_keyed in key mgr; (mgr`write_keyed)[target;batch;opts];
      `append=strategy; (mgr`write)[target;batch];
      '"write_keyed: this io manager can only append - declare on_conflict `append, or give it a write_keyed"]}

/ Queue what an earlier, interrupted run left unfinished, when the manager can.
/ @param mgr the manager
/ @param target the table, as a symbol
/ @param range_from inclusive lower bound to look in
/ @param range_to exclusive upper bound
/ @return how many parts were queued for the next finish; 0 for a manager
/   without recover
/ @eg .qetl.io.recover[.qetl.io.memory;`t;2026.01.01D00:00;2026.01.03D00:00]  ->  0
.qetl.io.recover:{[mgr;target;range_from;range_to]
    if[not `recover in key mgr; :0];
    (mgr`recover)[target;range_from;range_to]}

/ Run a manager's end-of-run step, when it has one.
/ @param mgr the manager
/ @return the manager's finish result, or (::) when it has none
/ @eg .qetl.io.finish .qetl.io.memory
.qetl.io.finish:{[mgr]
    if[not `finish in key mgr; :(::)];
    n:(mgr`finish)[];
    .qetl.io.ready[mgr;`finished`pending`final!(n;0;1b)];
    n}

/ Finish what lies wholly before `upto`, for a manager that can.
/ .
/ A manager without flush finishes nothing early and reports nothing open.
/ @param mgr the manager
/ @param upto a timestamp - the end of the window just written, or 0Wp to finish everything written so far
/ @return `finished`pending
/ @eg .qetl.io.flush[.qetl.io.memory;2026.01.03D00:00]  ->  `finished`pending!0 0
.qetl.io.flush:{[mgr;upto]
    r:$[`flush in key mgr; (mgr`flush)[upto]; `finished`pending!0 0];
    .qetl.io.ready[mgr;r,enlist[`final]!enlist 0b];
    r}

/ Should a deployment that exposes finished work - a TorQ HDB reload - do
/ it now? The decision an on_ready makes, kept here, pure and TorQ-free, so
/ it is tested without a stack; the deployment holds the state and acts.
/ .
/ Three rules, in order. Nothing finished since the last time: no. A part
/ still open: no - for the HDB writer that is a partition being appended to,
/ unsorted, which a reload would map half-written. Mid-run within `interval`
/ of the last time: no - an HDB reload re-maps the whole database, and a fast
/ run over many small days would otherwise ask once per day. The run's final
/ call ignores the interval, so nothing finished is left unshown.
/ @param state `dirty`last - finished-but-not-shown, and the last time it acted
/ @param status `finished`pending`final, as on_ready receives it
/ @param now the current time
/ @param interval the least time between two mid-run actions, a timespan
/ @return `act`state - whether to act, and the state to keep
/ @eg .qetl.io.due[`dirty`last!(0b;0Np);`finished`pending`final!(1;0;0b);2026.01.02D00:00;0D00:00:30]`act  ->  1b
.qetl.io.due:{[state;status;now;interval]
    dirty:state[`dirty] or 0<status`finished;
    soon:(not status`final) and (not null state`last) and now<state[`last]+interval;
    act:dirty and (0=status`pending) and not soon;
    `act`state!(act;$[act; `dirty`last!(0b;now); `dirty`last!(dirty;state`last)])}

/ What is still owed after a deployment acted on `due`: the debt `due`
/ cleared stays cleared only when every target acknowledged it (#1084). A
/ TorQ HDB reload that some HDB refused or failed leaves it owed, so the next
/ on_ready tries again rather than the run ending with a running HDB
/ serving the map from before its rows - silently, with coverage recorded.
/ @param state `dirty`last, as `due` returned it
/ @param result `registered`reloaded - how many targets there are, and how
/   many acknowledged
/ @return the state to keep
/ @eg .qetl.io.acknowledged[`dirty`last!(0b;2026.01.02D12:00);`registered`reloaded!2 1]`dirty  ->  1b
.qetl.io.acknowledged:{[state;result]
    @[state;`dirty;:;result[`reloaded]<result`registered]}

/ Private: tell the deployment what is finished. Its failure is logged and
/ swallowed: the rows are already written, and a reload that failed is no
/ reason to fail the run that wrote them.
/ @private
.qetl.io.ready:{[mgr;status]
    if[not `on_ready in key mgr; :(::)];
    @[mgr`on_ready;status;{[e] .[{.qetl.log.ch.err[x;y;z]};(`storage;"on_ready failed";enlist[`error]!enlist e);::]}]}

\d .
