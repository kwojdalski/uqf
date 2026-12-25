/ torq_compress_survey.q - what `uqs data compress` asks of TorQ's .cmp (#2147, #2148).
/ .
/ No compression here. Every file is planned by TorQ's .cmp.showcomp
/ (.qtorq.compress.plan), compressed, verified and swapped by .cmp.compressfromtable,
/ and checked after by .qtorq.compress.apply_plan (torq_compress.q). What this adds is
/ the SELECTION of one run - which rows of .cmp's plan it takes - so that the plan a
/ person reads and the run that follows are the same rows:
/ .
/   --table T       every table that is not T gets a minage no partition reaches, in
/                   the config .cmp plans from
/   --older-than D  every row's minage is at least D days, likewise
/   --date / --from / --to / --last
/                   the partitions within those days, planned with the policy's
/                   minage set aside (to D, else 0): naming a day compresses it on
/                   demand, and each row says when that is younger than the policy
/   --algo / --blocksize / --level
/                   the rows' calgo, cblocksize and clevel - the columns of .cmp's
/                   own plan table that compressfromtable reads - after .cmp.checkcsv
/                   has accepted them
/   being written   a partition the coverage ledger says is still being written
/                   (.qetl.coverage.unreleased: rows written that its readers have
/                   not been released to see) is held, and never run
/ .
/ A table without a `default` column row of its own - one that takes the stack's
/ `default` row, for all its columns or for those it does not name - is given a copy
/ of that row under its own name before a scope shuts the default, so it is not shut
/ with it. .cmp reads the two the same way.
/ .
/ survey adds the estimate: the newest selected partition of each table, its first
/ `n` rows of each column copied (uncompressed) into a temporary directory, and the
/ same rows, pointed at the copy, run through .qtorq.compress.apply_plan - so the
/ ratio is the one .cmp itself reaches, not one predicted here.
/ .
/ WHERE IT RUNS. housekeeping1 - TorQ's own HDB-maintenance process, which loads
/ .cmp with the rest of TorQ's common code - loads it after torq_compress.q
/ (VENDORED_LOAD_OVERLAY in python/uqs/src/uqs/stack/procs.py), and `uqs data
/ compress` calls it over IPC, and housekeeping's hdbcompress rule calls run_held. It
/ needs .qetl.coverage (src/etl/core/materialisation.q and what it loads) for the hold,
/ and .qetl.io.claimed (src/etl/core/io_hdb_claims.q) for each partition's claim.

\d .

/ `uqs start housekeeping1 --no-lock` (#3484): -no_lock lifts this process's claims and holds, so a compression
/ takes no partition claim and no root hold for its reload. Never saved: the next start is locked again.
/ housekeeping1 loads this after io_hdb_claims.q (CMP_PROCESS_LOAD); the plain-q loaders of the tests and docs
/ load it before the ETL tree, and take no flag.
if[`use_no_lock in key `.qetl.io; .qetl.io.use_no_lock .Q.opt .z.x];

/ A minage no partition reaches: the age of a partition 2,700 years old.
.qtorq.compress.never:1000000i

/ Private: TorQ's config, read and checked by .cmp itself (.cmp.loadcsv).
/ @private
.qtorq.compress.config:{[conf]
    .qtorq.compress.require_cmp[];
    .cmp.loadcsv $[10h=type conf; hsym `$conf; hsym conf];
    .cmp.compressioncsv}

/ Private: a partition named as text (a date or a month, q's or ISO's spelling) as
/ .cmp.hdbstructure types it.
/ @private
.qtorq.compress.partition_of:{[s]
    s:$[10h=type s; s; string s];
    if[not null d:"D"$s; :d];
    if[not null m:"M"$s; :m];
    '"qtorq.compress: ",s," is not a date or month partition"}

/ TorQ's config rows scoped to one run: only `only`'s tables (all when empty), only
/ partitions at least `older` days old - on top of each row's own minage, unless the
/ run names its days (`explicit`), when `older` replaces it.
/ @param c TorQ's config rows (.qtorq.compress.config)
/ @param only the tables to reach, or () for all
/ @param older the least age, in days
/ @param explicit 1b when the run names its days, which set the policy's minage aside
/ @return the config rows, in .cmp's columns
.qtorq.compress.scope:{[c;only;older;explicit]
    only:(),only;
    own:exec distinct table from c where table<>`default, column=`default;
    d:select from c where table=`default, column=`default;
    if[count add:(only except own) except `default;
        c:c,raze {[d;t] update table:t from d}[d] each add];
    if[count only; c:update minage:.qtorq.compress.never from c where not table in only];
    $[explicit;
        update minage:`int$older from c where minage<.qtorq.compress.never;
        update minage:minage|`int$older from c]}

/ The policy row one table's column takes: its own row, else its table's, else the
/ stack's `default` - the order .cmp.showcomp joins them in, the most specific row
/ giving every field. `uqs data compress --offline` reads its codec here too
/ (scripts/hdb/compress_offline.q, #3374), so the two read one policy one way.
/ @param c TorQ's config rows
/ @param t the table
/ @param col the column
/ @return the row as a dictionary (table, minage, column, calgo, cblocksize, clevel); an
/   empty table's first row - every field null - when no row reaches it
/ @eg .qtorq.compress.policy_row[([] table:`default`q; minage:7 9i; column:`default`time; calgo:2 0i; cblocksize:16 0i; clevel:6 0i);`q;`time]`calgo  ->  0i
.qtorq.compress.policy_row:{[c;t;col]
    r:select from c where table=t, column=col;
    if[0=count r; r:select from c where table=t, column=`default];
    if[0=count r; r:select from c where table=`default, column=`default];
    first r}

/ The minage the policy gives one table's column (policy_row).
/ @param c TorQ's config rows
/ @param t the table
/ @param col the column
/ @return the minage, in days; null when no row reaches it
.qtorq.compress.policy_minage:{[c;t;col] .qtorq.compress.policy_row[c;t;col]`minage}

/ Private: refuse an algorithm, block size or level .cmp would refuse in its config,
/ by .cmp.checkcsv itself, before it reaches a plan row.
/ @private
.qtorq.compress.check_change:{[change]
    if[not all (key change) in `calgo`cblocksize`clevel;
        '"qtorq.compress: a change sets calgo, cblocksize or clevel, not ",", " sv string (key change) except `calgo`cblocksize`clevel];
    r:`table`minage`column`calgo`cblocksize`clevel!(`one_off;0i;`default;2i;17i;6i);
    r[key change]:`int$value change;
    if[0=r`calgo; r[`cblocksize`clevel]:0 0i];
    .cmp.checkcsv enlist r;
    }

/ The rows of .cmp's plan one run selects: planned over every partition (maxage 0W)
/ with the scoped config, narrowed to `days`, given `change`, each row with the
/ minage its policy gives it. .qtorq.compress.selected_to, with no bound on age.
/ @param hdb the HDB root, a file symbol
/ @param conf the compression config, a file symbol or string path (.cmp.inputcsv)
/ @param only the tables to reach, or () for all
/ @param older the least age, in days
/ @param days (first;last) partitions, inclusive, either null for open; () for the policy's
/ @param change dict of calgo, cblocksize, clevel overriding the policy's, or ()!()
/ @return the plan's rows, with policy_minage
/ @throws error when .cmp is not loaded, or checkcsv refuses the config or the change
.qtorq.compress.selected:{[hdb;conf;only;older;days;change]
    .qtorq.compress.selected_to[hdb;conf;only;older;days;change;0W]}

/ The rows of .cmp's plan one run selects, as .qtorq.compress.selected, planned only
/ over partitions at most `maxage` old: .cmp.showcomp neither lists the size of nor
/ reads the header of a file in an older one.
/ @param hdb the HDB root, a file symbol
/ @param conf the compression config, a file symbol or string path (.cmp.inputcsv)
/ @param only the tables to reach, or () for all
/ @param older the least age, in days
/ @param days (first;last) partitions, inclusive, either null for open; () for the policy's
/ @param change dict of calgo, cblocksize, clevel overriding the policy's, or ()!()
/ @param maxage the oldest partition planned, in days (0W for all)
/ @return the plan's rows, with policy_minage
/ @throws error when .cmp is not loaded, or checkcsv refuses the config or the change
.qtorq.compress.selected_to:{[hdb;conf;only;older;days;change;maxage]
    c:.qtorq.compress.config[conf];
    explicit:0<count days;
    sc:.qtorq.compress.scope[c;only;older;explicit];
    p:.qtorq.compress.in_tmp {[hdb;sc;maxage;dir] .qtorq.compress.plan[hdb;.qtorq.compress.write_conf[dir;sc];maxage]}[hdb;sc;maxage];
    if[explicit; if[not null days 0; p:select from p where partition>=days 0]];
    if[explicit; if[not null days 1; p:select from p where partition<=days 1]];
    if[count change;
        .qtorq.compress.check_change[change];
        old:p`calgo;
        / a row the policy leaves uncompressed stays so: its block size and level are 0, which no
        / algorithm accepts (H3, as the offline run holds it)
        p:![p;enlist (<>;`calgo;0i);0b;key[change]!{[v] $[-6h=type v; v; `int$v]} each value change];
        / a level is its algorithm's: a row moved to gzip has no level of its own, so takes
        / .cmp's default 6, not the 0 (stored) of a qipc row (H2)
        if[(`calgo in key change) and not `clevel in key change;
            lvl:`int$$[2=`int$ change `calgo; 6; 0];
            p:update clevel:?[old=calgo; clevel; lvl] from p]];
    p:.qtorq.compress.with_action p;
    update policy_minage:.qtorq.compress.policy_minage[c]'[table;column] from p}

/ Private: write config rows where .cmp reads them, in a directory of their own.
/ @private
.qtorq.compress.write_conf:{[dir;c]
    f:` sv dir,`compressionconfig.csv;
    f 0: csv 0: `table`minage`column`calgo`cblocksize`clevel#c;
    f}

/ Private: a temporary directory, as a file symbol.
/ @private
.qtorq.compress.tmpdir:{[] hsym `$first system "mktemp -d"}

/ Private: remove a temporary directory made by tmpdir.
/ @private
.qtorq.compress.rmdir:{[dir] system "rm -rf '",(1_string dir),"'"; }

/ Private: f[dir] in a fresh temporary directory, removed whether or not f throws.
/ @private
.qtorq.compress.in_tmp:{[f]
    dir:.qtorq.compress.tmpdir[];
    r:@[{[f;dir] (`ok;f dir)}[f];dir;{[e] (`err;e)}];
    .qtorq.compress.rmdir[dir];
    if[`err~first r; 'last r];
    last r}

/ Private: copy the first n rows of one table partition's planned columns into
/ root, uncompressed whatever .z.zd says, with a .d naming them; the rows, pointed
/ at the copies.
/ @private
.qtorq.compress.copy_sample:{[root;n;rows]
    d:` sv root,(`$string first rows`partition),first rows`table;
    to:{[d;c] ` sv d,c}[d] each rows`column;
    {[n;f;t] (t;17;0;0) set n sublist get f}[n]'[rows`fullpath;to];
    (` sv d,`.d) set rows`column;
    update fullpath:to, currentsize:hcount each to from rows}

/ Private: the compression .cmp reaches on a sample of each table: its newest
/ selected partition with a column to compress, n rows of each, the same rows run
/ through .qtorq.compress.apply_plan against the copy.
/ @private
.qtorq.compress.estimate:{[todo;n]
    empty:([] table:`symbol$(); column:`symbol$(); bytes_before:`long$(); bytes_after:`long$());
    todo:select from todo where action=`compress;
    if[0=count todo; :(empty;([] table:`symbol$(); partition:(); rows:`long$()))];
    newest:select from todo where age=(min;age) fby table;
    .qtorq.compress.in_tmp {[n;newest;dir]
        root:` sv dir,`hdb;
        parts:0!select by table, partition from newest;
        rows:raze {[root;n;newest;t;p] .qtorq.compress.copy_sample[root;n;select from newest where table=t, partition=p]}[root;n;newest]'[parts`table;parts`partition];
        r:.qtorq.compress.apply_plan rows;
        per:select bytes_before:sum bytes_before, bytes_after:sum bytes_after by table, column from r;
        counts:exec n&count get first fullpath by table, partition from rows;
        (0!per;([] table:parts`table; partition:parts`partition; rows:"j"$value counts))
        }[n;newest]}

/ Private: a file's bytes once uncompressed, from its -21! header.
/ @private
.qtorq.compress.plain_bytes:{[f] h:-21!f; $[count h; h`uncompressedLength; hcount f]}

/ The hold, and the one place it is written: each row of a selection given its status,
/ `held where the coverage ledger says its table's partition is still being written
/ (`u`, .qetl.coverage.unreleased's dataset and date), else `act. The survey shows it;
/ every run reads the ledger again and applies it as it reaches each partition
/ (.qtorq.compress.apply_held), the hand-run and the scheduled alike.
/ @param u table dataset, date: what is being written
/ @param p rows of .qtorq.compress.selected
/ @return p, with status
.qtorq.compress.hold:{[u;p] update status:?[([] dataset:table; date:partition) in u;`held;`act] from p}

/ Run rows of a selection through .qtorq.compress.apply_plan, less every row the hold
/ keeps back, the ledger read now - as a run reaches the rows, not when it planned them,
/ so a partition a writer claimed since is left for a later run.
/ @param p rows of .qtorq.compress.selected
/ @return what .qtorq.compress.apply_plan returns: one row per file changed
/ @throws what .qtorq.compress.apply_plan throws, and the ledger's read
.qtorq.compress.apply_held:{[p]
    .qtorq.compress.apply_plan delete status from select from .qtorq.compress.hold[.qetl.coverage.unreleased[.z.p];p] where status=`act}

/ Everything `uqs data compress` shows before it changes anything: TorQ's config,
/ what the coverage ledger holds back, and per table partition the columns .cmp
/ would compress, decompress or leave, with today's bytes and the estimate.
/ @param hdb the HDB root, a file symbol
/ @param conf the compression config, a file symbol or string path (.cmp.inputcsv)
/ @param only the tables to reach, or () for all
/ @param older the least age, in days
/ @param days (first;last) partitions, inclusive, either null for open; () for the policy's
/ @param change dict of calgo, cblocksize, clevel overriding the policy's, or ()!()
/ @param n the rows of each column the estimate compresses
/ @return dict: config (TorQ's rows), held (dataset, date still being written),
/   partitions (table, partition, age, status - `act, or `held while being written -
/   policy_minage, the youngest age the policy compresses at, early: 1b when the
/   run reaches it younger than that, dir, compress, decompress, skip, compressed, kept (.qtorq.compress.kept):
/   column lists, files, bytes_now, bytes_after: today's and the estimate,
/   bytes_written: the estimate of the files .cmp writes anew), and
/   sample (table, partition, rows) and ratios (table, column, bytes_before,
/   bytes_after) the estimate came from
/ @throws error when .cmp is not loaded or refuses the config, or the ledger cannot be read
.qtorq.compress.survey:{[hdb;conf;only;older;days;change;n]
    p:.qtorq.compress.selected[hdb;conf;only;older;days;change];
    u:.qetl.coverage.unreleased[.z.p];
    p:.qtorq.compress.hold[u;p];
    est:.qtorq.compress.estimate[select from p where status=`act;n];
    p:p lj `table`column xkey select table, column, r:bytes_after%bytes_before from est 0;
    p:p lj select tr:(sum bytes_after)%sum bytes_before by table from est 0;
    p:update after:currentsize from p;
    p:update after:"j"$currentsize*1f^tr^r from p where action=`compress;
    p:update after:.qtorq.compress.plain_bytes each fullpath from p where action=`decompress;
    parts:0!select policy_minage:min policy_minage, dir:{"/" sv -1_"/" vs 1_string first x} fullpath,
        compress:column where action=`compress, decompress:column where action=`decompress,
        skip:column where action=`skip, compressed:column where compressed,
        kept:column where (action=`skip) and (calgo>0) and not compressed,
        files:count i, bytes_now:sum currentsize, bytes_after:sum after,
        bytes_written:sum after where action<>`skip
        by table, partition, age, status from p;
    parts:update early:age<policy_minage from parts;
    / the policy as it is written, not .cmp.compressioncsv: that holds this run's scoped copy, whose rows and minages answer for the scope
    `config`held`partitions`sample`ratios!(.qtorq.compress.config conf;u;`partition xasc parts;est 1;est 0)}

/ Run one partition of a selection: its rows of .qtorq.compress.selected through
/ .qtorq.compress.apply_held - less any table whose partition is still being written,
/ then .cmp.compressfromtable and the read-back check. The HDB is not reloaded here: the
/ caller reloads once, after the last partition (.qtorq.reload_hdb). `uqs data compress
/ --apply` calls it per partition; the partition's claim is taken here (.qtorq.compress.claimed).
/ .cmp plans only partitions of this one's age (GH2-6): the walk of the directory tree is still
/ TorQ's whole one, but no file of another age is sized or has its header read.
/ @param hdb the HDB root, a file symbol
/ @param conf the compression config, a file symbol or string path
/ @param only the tables to reach, or () for all
/ @param older the least age, in days
/ @param days as survey's
/ @param change as survey's
/ @param part the partition, a date or month as text
/ @return what .qtorq.compress.apply_plan returns: one row per file changed
/ @throws what .qtorq.compress.apply_plan throws - a named error when a file did not reach its target state
.qtorq.compress.apply_partition:{[hdb;conf;only;older;days;change;part]
    pt:.qtorq.compress.partition_of[part];
    a:.qtorq.compress.age_of pt;
    / GH2-6: plan only partitions of this one's age (a day of margin for a midnight roll), not the
    / whole HDB. Raising `older` to the age keeps every row the full plan gave this partition: a row
    / reaches it exactly when its scoped minage is at most its age.
    p:.qtorq.compress.selected_to[hdb;conf;only;older|a;days;change;a+1];
    .qtorq.compress.claimed[hdb;select from p where partition=pt]}

/ Private: a partition's age as .cmp.hdbstructure counts it - days for a date, months for a month.
/ @private
.qtorq.compress.age_of:{[pt] $[-14h=type pt; .z.D-pt; (`month$.z.D)-pt]}

/ Run one partition's rows of a selection through apply_held, holding a scoped claim on exactly the
/ tables it compresses in that partition (`table/partition`, io_hdb_claims.q, #3076): a backfill of
/ another table, or of this table on another date, runs beside it, and one writing this table waits for
/ the partition. Compression never touches sym, so it never claims it.
/ @param hdb the HDB root, a file symbol
/ @param p one partition's rows of .qtorq.compress.selected
/ @return what apply_held returns
/ @throws what apply_held throws, after the claim is given up; or the claim's error after its wait
.qtorq.compress.claimed:{[hdb;p]
    ts:distinct exec table from p where action<>`skip;
    if[0=count ts; :.qtorq.compress.apply_held p];
    .qetl.io.claimed[hdb;`$(string ts),\:"/",string first p`partition;.qtorq.compress.apply_held;enlist p]}

/ Days beyond the policy's largest minage the scheduled run plans, and how far back it
/ reads the coverage ledger for a partition written into the past:
/ UQF_COMPRESS_REPLAN_DAYS, else 7. Unreadable or negative is the default.
/ @return the days, a long
/ @eg .qtorq.compress.replan_days[]  ->  7
.qtorq.compress.replan_days:{[] .qtorq.compress.days_of[getenv`UQF_COMPRESS_REPLAN_DAYS;7]}

/ How often the scheduled run plans every partition, whatever its age: one day in
/ UQF_COMPRESS_FULL_SWEEP_DAYS, else 7; 1 plans every partition on every run. What
/ catches a partition no ledger saw written, and a policy changed for old partitions.
/ @return the days, a long, at least 1
/ @eg .qtorq.compress.full_sweep_days[]  ->  7
.qtorq.compress.full_sweep_days:{[] 1|.qtorq.compress.days_of[getenv`UQF_COMPRESS_FULL_SWEEP_DAYS;7]}

/ Private: a count of days read from an environment variable's text, `default` when it
/ is empty, unreadable or negative.
/ @private
.qtorq.compress.days_of:{[v;default]
    $[0=count v; default; null j:"J"$v; default; j<0; default; j]}

/ The oldest day the coverage ledger saw written in the last replan_days: the first day
/ of every claim recorded since. Null when nothing was, or there is no ledger.
/ @return a date, or 0Nd
.qtorq.compress.written_since:{[]
    if[()~key hsym `$.qetl.coverage.ledger_path[]; :0Nd];
    since:.z.p-(.qtorq.compress.replan_days[]*1D);
    exec min `date$range_from from .qetl.coverage.read_disk[] where recorded_at>=since}

/ Has this process's scheduled run planned every partition once? Its first run always
/ does, so a stack that has just started, or just been given a policy, is brought to it.
.qtorq.compress.swept:0b

/ How old a partition the scheduled run plans (GROWTH3-9). A partition past the policy's
/ largest minage was brought to it when it passed that age, so planning it again each
/ day re-reads every file of the HDB to change nothing. The run plans back to that
/ minage plus replan_days - the margin for days housekeeping did not run - and further,
/ to the oldest day the ledger saw written lately, so a backfill into the past is still
/ compressed the next day. It plans everything on its process's first run, and on one
/ day in full_sweep_days.
/ @param c TorQ's config rows (.qtorq.compress.config)
/ @param written the oldest day written lately (written_since), or 0Nd
/ @param today the day of the run
/ @param swept 1b when this process has already planned every partition once
/ @return the maxage to plan with, in days; 0W on a full sweep
/ @eg .qtorq.compress.reach[([] table:enlist `default; minage:enlist 10i; column:`default; calgo:2i; cblocksize:17i; clevel:6i);0Nd;2026.12.08;1b]  ->  17
.qtorq.compress.reach:{[c;written;today;swept]
    if[(not swept) or 0=(today-2000.01.01) mod .qtorq.compress.full_sweep_days[]; :0W];
    m:0^exec max minage from c where minage<.qtorq.compress.never;
    (`long$m+.qtorq.compress.replan_days[])|$[null written; 0; `long$today-written]}

/ The scheduled run (housekeeping1's hdbcompress, #2150): the selection `uqs data compress
/ --apply` makes with no scope given - .qtorq.compress.selected over the whole policy,
/ planned back only as far as .qtorq.compress.reach (GROWTH3-9) - run as that command
/ runs it, partition by partition, oldest first, each through .qtorq.compress.apply_held,
/ so the hold is read again as each partition is reached (#2176). Each partition is run holding a scoped claim on the tables it compresses there
/ (.qtorq.compress.claimed, #3076), the claim a writer of those tables waits out: no
/ backfill appends to a partition while .cmp swaps its files, which is what would put a
/ column's older contents back, and a backfill of anything else runs beside it. A claim
/ held past .qetl.io.hdb_lock_wait fails the run, which a later run continues. Then the
/ HDB reload, once, if a file changed - holding the root exclusively (.qtorq.reload_hdb_held, #3106).
/ .
/ END OF DAY. TorQ's end-of-day sort and reload hold the root exclusively in a stack uqs
/ runs (uqs_hdb_fence.q), so they wait for a partition's claim and it for them. A writer
/ that takes neither is not seen until its claim is in the ledger.
/ @param hdb the HDB root, a file symbol
/ @param conf the compression config, a file symbol or string path (.cmp.inputcsv)
/ @return what .qtorq.compress.apply_plan returns, over every partition: one row per file changed
/ @throws what apply_held throws - a named error when a file did not reach its target
/   state, every partition before it done and valid - and the lock's error after its wait
.qtorq.compress.run_held:{[hdb;conf]
    / .z.D, not .z.d: .cmp.hdbstructure ages partitions by the local day, and the bound must agree
    m:.qtorq.compress.reach[.qtorq.compress.config conf;.qtorq.compress.written_since[];.z.D;.qtorq.compress.swept];
    p:.qtorq.compress.selected_to[hdb;conf;();0;();()!();m];
    if[count k:.qtorq.compress.kept p;
        .lg.w[`compression;string[count k]," nested column file(s) left uncompressed: TorQ's .cmp would make them unreadable (`uqs data compress --offline` compresses them): ",
            ", " sv distinct string[k`table],'".",/:string k`column]];
    p:select from p where action<>`skip;
    r:.qtorq.compress.apply_plan 0#p;
    r:r,raze {[hdb;p;pt] .qtorq.compress.claimed[hdb;select from p where partition=pt]}[hdb;p] each asc distinct p`partition;
    / only a run that reached every partition counts as the sweep: one that threw is tried again
    if[0W=m; `.qtorq.compress.swept set 1b];
    if[count r; .qtorq.reload_hdb_held hdb];
    r}

\d .
