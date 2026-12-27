/ bounded_conflict.q - which gaps a bounded worker's `fill write patches, and the conflict policy a run records
/ (.qetl.job.bounded.conflict, #3486).
/ .
/ on_conflict `fill replaces a stored row whose key the batch holds when the stored row has a gap the batch fills
/ (.qetl.io's CONFLICTS). Two qualifiers say which gaps count, travelling the way on_conflict does - declared by the
/ worker, outranked by config (UQF_FILL_COLUMNS, UQF_FILL_WHEN) and by the run's own flag (-fill_columns, -fill_when;
/ `uqs job backfill --fill-columns`, `--fill-when`):
/ .
/   fill_columns  the OUTPUT columns whose gaps count, as target_key names them. Empty, the default: every column
/                 fill compares - all but the key and `time.
/   fill_when     `any (a gap in one of them, the default) or `all (every one null in the stored row).
/ .
/ They are consulted only under `fill, as window_column is only under `replace: a worker may declare them for the
/ run that switches to `fill. A run's flag asking for them under another strategy is refused (bounded_flags.q).
/ .
/ Handed the worker's config rather than reading it, so this module stays out of the worker's dependency cycle.

\d .

/ Refuse a fill quantifier that is not one of .qetl.io.fill_whens.
/ @param who what the refusal names, e.g. "define: demo's fill_when"
/ @param w the candidate, a symbol
/ @return w
/ @throws error naming the quantifiers
/ @eg .qetl.job.bounded.conflict.require_when["define: demo's fill_when";`all]  ->  `all
.qetl.job.bounded.conflict.require_when:{[who;w]
    if[not w in .qetl.io.fill_whens;
        'who," must be one of ",(", " sv string .qetl.io.fill_whens)," - not ",string w];
    w}

/ Refuse fill columns that are not columns fill compares: each an output column, none the key or `time.
/ @param who what the refusal names, e.g. "define: demo's fill_columns"
/ @param fc the columns, a symbol vector
/ @param out the transform's output columns
/ @param kc the target key
/ @return fc, each once
/ @throws error naming the first column that is absent, or the key or time
/ @eg .qetl.job.bounded.conflict.require_columns["define: demo's fill_columns";`bid`ask;`id`time`bid`ask;enlist `id]  ->  `bid`ask
.qetl.job.bounded.conflict.require_columns:{[who;fc;out;kc]
    if[count bad:fc except out;
        'who," names ",(", " sv string bad),", not among the output columns (",(", " sv string out),")"];
    if[count bad:fc inter kc,`time;
        'who," names ",(", " sv string bad),": fill never compares the key or time"];
    distinct fc}

/ A declaration's fill_columns and fill_when, checked and defaulted for storage.
/ @param who the caller, for the refusal
/ @param decl the declaration, its target_key resolved
/ @param out the transform's output columns
/ @return decl with fill_columns (a symbol vector, empty for every compared column) and fill_when (`any or `all)
/ @throws error for a malformed or misnamed value
/ @eg .qetl.job.bounded.conflict.declared["define: demo";`target_key`fill_when!(enlist `id;`all);`id`time`v]  ->  `target_key`fill_when`fill_columns!(enlist `id;`all;`symbol$())
.qetl.job.bounded.conflict.declared:{[who;decl;out]
    fc:$[`fill_columns in key decl; decl`fill_columns; `symbol$()];
    if[not 11h=abs type fc; 'who,"'s fill_columns must be a symbol or symbol vector naming output columns"];
    fw:$[`fill_when in key decl; decl`fill_when; `any];
    if[not -11h=type fw; 'who,"'s fill_when must be a symbol, `any or `all"];
    decl,`fill_columns`fill_when!(.qetl.job.bounded.conflict.require_columns[who,"'s fill_columns";(),fc;out;(),decl`target_key];
        .qetl.job.bounded.conflict.require_when[who,"'s fill_when";fw])}

/ Private: the column names a setting holds - words split on commas or spaces.
/ @private
.qetl.job.bounded.conflict.words:{[s] `$w where 0<count each w:" " vs ssr[s;",";" "]}

/ The fill policy a run of a worker writes under: fill_columns and fill_when in config (UQF_FILL_COLUMNS,
/ UQF_FILL_WHEN, or the run's flags) over the worker's declaration - the keys a write's opts carry.
/ @param cfg the worker's config, .qetl.job.bounded.def worker
/ @return `fill_columns`fill_when
/ @throws error for a quantifier in config that is not one, or config's columns not among the output columns
/ @eg .qetl.job.bounded.conflict.fill_of `fill_columns`fill_when!(enlist `bid;`all)  ->  `fill_columns`fill_when!(enlist `bid;`all)
.qetl.job.bounded.conflict.fill_of:{[cfg]
    c:.qetl.cfg.raw `fill_columns; w:.qetl.cfg.raw `fill_when;
    / config's columns are held to the output as the flag's and the declaration's are
    who:.qetl.cfg.env_name[`fill_columns]," (fill_columns)";
    `fill_columns`fill_when!(
        $[count c; .qetl.job.bounded.conflict.require_columns[who;.qetl.job.bounded.conflict.words c;cols (.qetl.transform.require[who;cfg`transform])`output;cfg`target_key];
          (),cfg`fill_columns];
        $[count w; .qetl.job.bounded.conflict.require_when[.qetl.cfg.env_name[`fill_when]," (fill_when)";`$lower w]; cfg`fill_when])}

/ The facts a run records about the conflict policy config gave it: on_conflict, and under `fill its
/ fill_when and fill_columns, so `uqs job runs show`'s re-run line writes the way this run did. What
/ the worker declares is left out: a re-run takes it anyway.
/ @param strategy the strategy the run writes under
/ @return a dict of symbol labels to values, empty when config gave none
/ @eg .qetl.job.bounded.conflict.run_facts `upsert  ->  ()!()
.qetl.job.bounded.conflict.run_facts:{[strategy]
    k:`on_conflict`fill_when`fill_columns;
    k:k where 0<count each .qetl.cfg.raw each k;
    k:$[`fill=strategy; k; k except `fill_when`fill_columns];
    if[0=count k; :()!()];
    k!{$[x=`fill_columns; `$"," sv string .qetl.job.bounded.conflict.words .qetl.cfg.raw x; `$lower .qetl.cfg.raw x]} each k}

/ Private: the column a rebuild worker's whole-date replace spares other workers' partitions by (#3566), or ` - the writer's refusal then
/ stands for it, as for every worker. It needs on_conflict `replace and an output column to name the partition by, and is not a partition itself.
/ @private
.qetl.job.bounded.runtime.require_spare_by:{[worker;decl]
    c:$[`spare_by in key decl; decl`spare_by; `];
    if[not -11h=type c; '"define: ",string[worker],"'s spare_by must be a symbol naming an output column"];
    if[null c; :`];
    if[not $[`on_conflict in key decl; `replace=decl`on_conflict; 0b]; '"define: ",string[worker],"'s spare_by is a replace scope: declare on_conflict `replace"];
    if[not null $[`partition in key decl; decl`partition; `]; '"define: ",string[worker],"'s spare_by is for a worker that replaces a whole date, not one that is a partition"];
    out:cols (.qetl.transform.require["define: ",string worker;decl`transform])`output;
    if[not c in out; '"define: ",string[worker],"'s spare_by ",string[c]," is not among transform ",string[decl`transform],"'s output columns (",(", " sv string out),")"];
    c}

/ ------------------------------------------------------------ WHAT A REPLACE LEAVES (spare_unread)
/ .
/ A rebuild under `replace clears its window and writes what it computed, so a row a correction no longer makes goes: under
/ `upsert, with a key holding a value the rebuild can change (a venue, a final status), the wrong row stayed beside the right
/ one. But a rebuild must never delete a row it cannot make again: it may have read less than the live job did - an hour whose
/ books are gone, a venue never re-imported, a machine without the fitted models. It may leave a wrong row, and says so. So a
/ window whose source had no primary row is written as `upsert, which for no rows changes nothing, and `spare_unread` says how
/ the rows of any other window are told apart:
/ .
/   a subject       one or more symbol output columns naming what a row is about (`sym`venue`measure). A stored row the batch has no
/                   key of goes only when the batch holds the same row under a corrected name - a subject column the source has too -
/                   or, for a worker whose source has no supporting input, so that a window's rows are its own input's and no statistic of
/                   it, when the batch has a row of the same instant and subject: a corrected price (.qetl.io.remade)
/   (began;ended)   two timestamp output columns saying when the row's subject began and ended, for a look-back of many days. A
/                   stored row the batch has no key of goes only when `settled` names its subject - a niladic function giving the
/                   subjects the transform just run saw both begin and end, by columns of the output - it began on a day the run read
/                   rows of, and it did not end before the window (.qetl.io.window_rows)
/ .
/ What was left is logged as a warning. An operator's own --on-conflict replace is obeyed as asked and spares nothing.
/ What a window read is noted, and the strategy chosen by it, in bounded_window.q.

/ Private: a worker's spare_unread, checked: none, two timestamp output columns, or symbol ones.
/ @return a symbol vector, empty for none
/ @throws error when it is none of these, or the worker does not declare `replace
/ @private
.qetl.job.bounded.runtime.require_spare_unread:{[worker;decl]
    c:$[`spare_unread in key decl; (),decl`spare_unread; `symbol$()];
    if[0=count c; :`symbol$()];
    who:"define: ",string[worker],"'s spare_unread ";
    if[not 11h=type c; 'who,"must name output columns, as symbols"];
    if[not $[`on_conflict in key decl; `replace=decl`on_conflict; 0b]; 'who,"is a replace scope: declare on_conflict `replace"];
    kinds:(exec c!t from meta (.qetl.transform.require["define: ",string worker;decl`transform])`output) c;
    if[not (kinds~"pp") or all kinds="s";
        'who,"must be the symbol columns naming what a row is about, or two timestamp columns, of transform ",string[decl`transform],"'s output - not ",", " sv string c];
    c}

/ Private: does a worker spare by its rows' life (two timestamp columns), rather than by subject?
/ @private
.qetl.job.bounded.runtime.spares_by_life:{[cfg] all "p"=(exec c!t from meta (.qetl.transform.def cfg`transform)`output) cfg`spare_unread}

/ Private: a worker's `settled`, checked: a niladic function for a worker that spares by its rows' life, (::) for any other.
/ @private
.qetl.job.bounded.runtime.require_settled:{[worker;decl]
    f:$[`settled in key decl; decl`settled; (::)];
    c:decl`spare_unread;
    life:$[count c; .qetl.job.bounded.runtime.spares_by_life decl; 0b];
    who:"define: ",string[worker],"'s settled ";
    if[life and not .qetl.declared.lambda f; 'who,"must be a niladic function returning the subjects its transform saw begin and end - spare_unread by two timestamp columns judges by it"];
    if[(not life) and not (::)~f; 'who,"is for a worker whose spare_unread is two timestamp columns"];
    f}
