/ io_fill.q - which gaps an on_conflict `fill counts: the columns it compares and the policy a write's opts
/ give (.qetl.io, #3486). The rest of fill - the plan, the counts - is io_manager.q's CONFLICTS.
/ .
/ A leaf of its own so the job layer's declaration and flag checks (bounded_conflict.q) read the same
/ quantifiers the write does without depending on the writer itself.

\d .

/ Private: the columns `fill compares - every one but the key and `time. The key
/ is equal by definition of a match. `time is stamped by the plant when it
/ receives a row, so it differs between two computations of the same row and
/ says nothing about missing data. Every other column, the window column
/ included, is data: a null there is a value a fresh row may supply.
/ @private
.qetl.io.fill_cols:{[t;kc] (cols t) except kc,`time}

/ What `fill_when takes: patch on a gap in any checked column, or only when all are null.
.qetl.io.fill_whens:`any`all

/ The fill policy a write's opts give over `t`'s columns: the columns whose gaps
/ count and the quantifier, defaulted to every compared column and `any.
/ @param t the stored table, for its columns
/ @param opts row_key, and optionally fill_columns and fill_when
/ @return `columns`when
/ @throws error naming a column `t` lacks, a key or `time, or a quantifier not in fill_whens
/ @eg .qetl.io.fill_policy[([] id:1 2; bid:1 0n; ask:1 2f);`row_key`fill_columns!(`id;`bid)]  ->  `columns`when!(enlist `bid;`any)
.qetl.io.fill_policy:{[t;opts]
    kc:(),opts`row_key; all_cols:.qetl.io.fill_cols[t;kc];
    fc:$[`fill_columns in key opts; (),opts`fill_columns; `symbol$()];
    fc:$[count fc; fc; all_cols];
    if[count bad:fc except all_cols;
        '"on_conflict fill: fill_columns ",(", " sv string bad)," - ",
         $[any bad in kc,`time; "not the key or time, which fill never compares"; "not a column of the target"]];
    w:$[`fill_when in key opts; opts`fill_when; `];
    w:$[null w; `any; w];
    if[not w in .qetl.io.fill_whens;
        '"on_conflict fill: fill_when must be one of ",(", " sv string .qetl.io.fill_whens)," - not ",string w];
    `columns`when!(fc;w)}
