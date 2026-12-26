/ source_local_hdb.q - the local transport: reading an HDB directory straight from its files.
/ .
/ Part of the external-source contract (.qetl.source): one namespace spread over
/ several files, loaded in order by src/etl/init.q after source_contract.q, which
/ carries the design record. Public names are unchanged by the split (#970).

\d .

/ ---------------------------------------------------------------- LOCAL
/ .
/ A `local source reads a kdb+ HDB directory on this machine straight from
/ its files: no process serves it, so no IPC and no credential beyond the
/ path. For an HDB that is not running, or one too large to be worth a
/ process, or a deployment that ships the files alone.
/ .
/ NOTHING IS LOADED GLOBALLY. `\l` would map the whole database at this
/ process's root and change its working directory, and a backfill writing
/ its own HDB cannot afford either. Tables are read one date partition at a
/ time, column by column.
/ .
/ EACH ENUMERATION IS DECODED AGAINST THE HDB'S OWN DOMAIN FILE. A plain
/ `get` of an enumerated column resolves it against whatever domain of that
/ name THIS process has loaded - for `sym`, the one .qetl.io.hdb keeps for
/ the HDB it writes - so reading another HDB that way silently returns the
/ wrong symbols. Each enumerated column is decoded by its positions against
/ the file named after ITS domain (`key` of the column: usually `sym`, but
/ a column can be enumerated against any domain), and a missing or too-short
/ domain file is refused rather than decoded to blanks.

/ ATTRIBUTES ARE NOT KEPT. What a read returns is decoded and razed from
/ partitions, so a p#, s# or g# on disk is gone from it. Filtering does not
/ need them; a caller that relies on one re-applies it. The reader itself uses
/ them while it selects: an s# window column is searched, not scanned.
/ .
/ MAPPED, NOT COPIED (#3488). A column file is mapped (`get` of the file), which
/ reads nothing until it is indexed; only the rows a read selects are taken out
/ of it, and an enumeration is decoded after that, against the HDB's own domain
/ file, by position. So a read's heap is the rows it returns. Naming the window
/ column (`time`) selects [from;to) inside the reader: by binary search when the
/ column is s#, else by one pass over that column's pages, and naming symbols
/ (`syms`) keeps only their rows, compared by their positions in the domain file,
/ never through this process's own `sym`. Without `time`, a read takes whole
/ partitions, as it always did. A compressed column is decompressed into this
/ process's memory when mapped, and on PeachQ a nested column is read whole.
/ .
/ CLAIMED (#3488). Every read takes a READ claim on each `table/date` it touches,
/ in one claim, from the coordinator of the HDB it reads (io_hdb_claims.q), and
/ takes its rows out under it: a writer rewriting one of those partitions waits
/ for the read, and a read waits for the writer, so a read never sees torn
/ columns, a vanished file or a sym file shorter than a column. What a read
/ returns is copied out and stays as it was whatever a writer does next; it
/ gives the claim back as it returns, so the query that called it writes
/ nothing while claiming. A process running with its locks lifted (-no_lock)
/ reads unclaimed. The claim is recorded beside the root, so reading an HDB
/ needs write access to its parent directory.
/ .
/ FINISHED (#3488). The claim guards the files, not their content: a backfill appends
/ to a partition window by window and sorts it only when it finishes, so between
/ its windows a partition holds part of a run, unsorted, without p#. A read asked
/ for `finished` refuses such a partition, judged from its files as the writer
/ judges it (.qetl.io.is_finished: the declared sort's attributes, else p# on sym
/ or s# on time). For the stack's own HDB; an HDB other tools write, whose
/ partitions carry no attributes, is read without it.
/ .
/ WHAT LAYOUTS IT READS. Date partitions, directly under the root or across the
/ segments a par.txt names (a segmented HDB), with the sym file at the root -
/ native kdb+ layout. Month, year and int partitions are refused by name
/ rather than read as no data.

/ The directory a `local credential names, validated: a directory, holding a
/ sym file, a par.txt or at least one date partition, every segment present,
/ and partitioned by date. Called by .qetl.job.bounded.connect, so a
/ configured path that is wrong FAILS - it never falls back to the fixture,
/ which only an unset credential selects.
/ @param path the credential: an absolute path, as a string
/ @return the directory, as a file symbol - the source's "handle"
/ @throws error naming the path and what is wrong with it
/ @eg @[.qetl.source.local_root;"/no/such/hdb";{x}] like "*does not exist*"  ->  1b
.qetl.source.local_root:{[path]
    if[0=count path; '"local: the credential is empty - set it to the HDB directory's path"];
    root:hsym `$path;
    k:key root;
    if[()~k; '"local: ",path," does not exist"];
    if[-11h=type k; '"local: ",path," is a file, not an HDB directory"];
    / Every segment and the layout are checked here, at connect, rather than
    / on the first window that happens to need them.
    ds:.qetl.source.local_dates[root;-0Wd;0Wd];
    if[not (`sym in k) or (`par.txt in k) or 0<count ds;
        '"local: ",path," holds no sym file, no par.txt and no date partition - is it an HDB root?"];
    root}

/ The directories that hold `root`'s partitions: the root itself, or, for a
/ segmented HDB, every directory its par.txt names. A relative segment is
/ taken from the root, as kdb+ resolves it once \l has made the root the
/ working directory.
/ @param root the HDB directory, as a file symbol
/ @return the segment directories, as file symbols
/ @throws error naming a segment that is missing, unreadable or a file
.qetl.source.local_segments:{[root]
    p:` sv root,`par.txt;
    if[()~key p; :enlist root];
    lines:{x where 0<count each x} trim each read0 p;
    if[0=count lines; '"local: ",(1_string p)," names no segments"];
    segs:{[root;l] hsym `$($["/"=first l; l; (1_string root),"/",l])}[root] each lines;
    {[p;s]
        k:key s;
        if[()~k; '"local: segment ",(1_string s)," named in ",(1_string p)," does not exist or cannot be read"];
        if[-11h=type k; '"local: segment ",(1_string s)," named in ",(1_string p)," is a file, not a directory"];
      }[p] each segs;
    segs}

/ Private: refuse a segment partitioned by month, year or int. Their
/ directories are not dates, so before this they were skipped in silence and
/ every window read as empty.
/ @private
.qetl.source.local_check_layout:{[seg]
    ns:string key seg;
    cand:ns where {all x in "0123456789."} each ns;
    bad:cand where null "D"$cand;
    if[count bad;
        '"local: ",(1_string seg)," is partitioned by ",$[(first bad) like "????.??"; "month"; "year or int"],
         " (",first[bad],") - only date-partitioned HDBs are read; serve it and use an ipc source"];
    }

/ Every date partition of `root` within [d0;d1], across its segments: one row
/ per (date; directory), by date and then segment order. A date found in two
/ segments is two rows, and a read takes both, as a mapped HDB does.
/ @param root the HDB directory, as a file symbol
/ @param d0 first date, inclusive
/ @param d1 last date, inclusive
/ @return a table of date and dir, the partition directory as a file symbol
.qetl.source.local_parts:{[root;d0;d1]
    segs:.qetl.source.local_segments[root];
    .qetl.source.local_check_layout each segs;
    t:raze {[seg]
        k:key seg;
        ds:"D"$string k;
        ok:where not null ds;
        ([] date:ds ok; dir:{` sv x,y}[seg] each k ok)} each segs;
    `date xasc select from t where date within (d0;d1)}

/ The date partitions present under `root`, within [d0;d1], in order - every
/ segment's, once each.
/ @param root the HDB directory, as a file symbol
/ @param d0 first date, inclusive
/ @param d1 last date, inclusive
/ @return the dates, ascending
.qetl.source.local_dates:{[root;d0;d1] distinct exec date from .qetl.source.local_parts[root;d0;d1]}

/ Private: domain file -> (its size in bytes; its symbols), as local_domain last read it.
/ @private
.qetl.source.local_domains:(`symbol$())!()

/ Private: the symbols of the domain file `f`, read once while its size stays
/ the same (#3432 GROWTH3-7). Every enumerated column of every partition used to
/ get the whole file again, so a window's cost grew with the source's sym file
/ rather than its rows. A domain file is appended to, never rewritten in place,
/ so an unchanged size is an unchanged file; local_read also starts each read
/ afresh, which bounds what a same-size rewrite could leave stale to one window.
/ Refuses a file that is not a symbol list, which is never kept.
/ @param f the domain file, as a file symbol
/ @return its symbols
/ @private
.qetl.source.local_domain:{[f]
    n:hcount f;
    c:.qetl.source.local_domains;
    / nested, not `and`: q evaluates both sides, and a missing key reads ()
    if[f in key c; if[n=first c f; :last c f]];
    vals:get f;
    if[11h<>type vals; '"local: ",(1_string f)," is not a symbol list - not a domain file"];
    .qetl.source.local_domains[f]:(n;vals);
    vals}

/ Private: an enumerated column, decoded against its own domain's file under
/ `root`. Refuses a domain file that is missing, or too short for the
/ positions the column holds - either would decode to blank symbols.
/ @param root the HDB directory, as a file symbol
/ @param c the column's name, for the error
/ @param v the column as read: an enumeration
/ @return the column as plain symbols
/ @private
.qetl.source.local_decode:{[root;c;v]
    dom:key v;
    f:` sv root,dom;
    if[()~key f; '"local: column ",string[c]," is enumerated against `",string[dom],", but ",(1_string f)," does not exist"];
    vals:.qetl.source.local_domain f;
    .qetl.io.require_positions["local: column ",string c;f;vals;v];
    vals "j"$v}

/ Private: the rows `idx` of one column as its file maps it, every enumeration decoded against its own
/ domain's file. A nested column of enumeration vectors is decoded razed, in one read of its domain, and
/ cut back into rows: row by row it read the whole domain file once per row (#3390). Anything else nested
/ is decoded row by row.
/ @private
.qetl.source.local_take:{[root;c;v;idx]
    x:v idx;
    dec:{[root;c;x] $[(type x) within 20 76h; .qetl.source.local_decode[root;c;x]; x]}[root;c];
    if[not (type x) in 0 77h; :dec x];
    r:raze x;
    $[(count x) and (all (type each x) within 20 76h) and (type r) within 20 76h;
        (0,-1_sums count each x) _ dec r;
        dec each x]}

/ Private: the rows of a mapped window column in [a;b): by binary search when it is s#, else one pass. The bounds are finite timestamps on
/ a timestamp column: `within (a;b-1)` takes b-1 as the last instant, so a null bound or a date bound would lose the last day.
/ @private
.qetl.source.local_within:{[t;a;b] $[`s=attr t; i+til (t binr b)-i:t binr a; (type t) in 5 6 7 12 14 16h; where t within (a;b-1); where (t>=a)&t<b]}

/ Private: the positions of `syms` in the domain file the enumerated column `v` names - those it holds.
/ @private
.qetl.source.local_positions:{[root;c;v;syms]
    f:` sv root,key v;
    if[()~key f; '"local: column ",string[c]," is enumerated against `",string[key v],", but ",(1_string f)," does not exist"];
    vals:.qetl.source.local_domain f;
    p:"j"$vals?syms;
    / a row holding the null symbol stores the enum null, 0N - or, where the file holds ` as an entry (PeachQ's), that index
    (p where p<count vals),$[any null syms; 0N; ()]}

/ What a read asks for, as a dictionary with every key: table, columns (every one when empty), time (the
/ window column, ` for whole partitions), syms and sym_column (` and empty for every row), finished,
/ date_skew and limit (0N for all). A table name alone, or (name;columns), are whole partitions. The one
/ vocabulary of a read, whichever transport serves it (.qetl.source.hdb_read).
/ @param spec a table name, (name;columns), or a dictionary of some of those keys
/ @return the dictionary, every key present
/ @throws error naming a key that is not one, or a value of the wrong kind
/ @eg (.qetl.source.read_spec `table`time!(`trades;`time))`columns`time`date_skew  ->  (`symbol$();`time;0)
.qetl.source.read_spec:{[spec]
    d:`table`columns`time`syms`sym_column`finished`date_skew`limit!(`;`symbol$();`;`symbol$();`;0b;0;0N);
    if[-11h=type spec; :@[d;`table;:;spec]];
    if[(2=count spec) and (type spec) in 0 11h; :d,`table`columns!(first spec;(),spec 1)];
    if[not 99h=type spec; '"local: read takes a table name, (name;columns) or a dictionary of table, columns, time, syms, sym_column"];
    if[count bad:key[spec] except key d;
        '"local: read takes table, columns, time, syms, sym_column, finished, date_skew - not ",", " sv string bad];
    d:d,spec;
    if[not -11h=type d`table; '"local: read's table is a symbol, the table's name"];
    if[not -1h=type d`finished; '"local: read's finished is a boolean"];
    if[not (type d`date_skew) in -5 -6 -7h; '"local: read's date_skew is a whole number of days"];
    if[0>d`date_skew; '"local: read's date_skew is 0 or more"];
    d[`columns`syms]:(),/:d`columns`syms;
    if[(count d`syms) and null d`sym_column; d[`sym_column]:`sym];
    d}

/ Private: does a partition hold a table? Refused when a killed write parked it in the HDB's staging area: read as
/ absent, the date's rows were left out of the window with no word. The caller holds a read claim, so no live
/ writer is between its two renames. Refused too when the table's directory is there without its .d: that is no day without
/ the table, and claiming it would lose the day.
/ @private
.qetl.source.local_has:{[root;table;part]
    if[not ()~key hsym `$(string ` sv part[`dir],table),"/.d"; :1b];
    if[.qetl.io.parked[root;part`date;table];
        '"local: ",string[table]," on ",string[part`date]," is only in ",.qetl.io.staging[root],"/old - a killed write left it there; the next write or recover of the table, or `uqs data check --apply`, puts it back"];
    if[not ()~key ` sv part[`dir],table;
        '"local: ",string[table]," on ",string[part`date]," is a directory with no .d, so its rows cannot be read - restore its .d, or remove the directory if it is no table: ",1_string ` sv part[`dir],table];
    0b}

/ Private: one partition of one table, the rows a read selects, with the partition's `date` first (as a
/ select from a mapped HDB has it). Each column it needs is mapped, the rows found on the window and
/ symbol columns, and only those rows taken out. Empty list when that partition has no such table (local_has).
/ @private
.qetl.source.local_window:{[root;s;range_from;range_to;part]
    base:string ` sv part[`dir],s`table;
    if[not .qetl.source.local_has[root;s`table;part]; :()];
    cs:get hsym `$base,"/.d";
    want:$[count s`columns; s[`columns] except `date; cs];
    absent:(distinct (s`columns),(s`time),s`sym_column) except cs,``date;
    if[count absent;
        '"local: ",string[s`table]," in ",(1_base)," has no column(s) ",(", " sv string absent),"; `uqs data check --apply` adds a declared column to the partitions that lack it"];
    / `date is virtual, so a date-only request maps the first physical column to count the rows (#2318)
    need:distinct ((want,s`time),s`sym_column) except `;
    need:$[count need; need; 1#cs];
    m:need!{[base;c] get hsym `$base,"/",string c}[base] each need;
    / refused, never trimmed: that is the writer's (trim_ragged), which has the ledger to judge by. A limited read is of the
    / table's shape alone, which a torn newest partition still gives
    if[null s`limit; if[count why:.qetl.io.uneven[1_base;m];
        '"local: ",string[s`table]," on ",string[part`date]," has columns of different lengths (",why,"): a killed append or a cut file. Rerun the worker that writes it, which repairs or explains it, or restore it, then read again: ",1_base]];
    if[(s`finished) and not .qetl.io.is_finished_in[root;base];
        '"local: ",string[s`table]," on ",string[part`date]," is written but not finished - a writer appended to it and has not sorted it yet; read it once it has"];
    idx:$[null s`time; til count m first need; .qetl.source.local_within[m s`time;range_from;range_to]];
    if[count s`syms;
        v:(m s`sym_column) idx;
        idx:idx where $[(type v) within 20 76h; ("j"$v) in .qetl.source.local_positions[root;s`sym_column;v;s`syms]; v in s`syms]];
    if[not null s`limit; idx:(s`limit) sublist idx];
    if[0=count want; :([] date:(count idx)#part`date)];
    / not a qSQL update: a column named like a local (`part`, say) would be read in the local's place ('type)
    `date xcols flip (enlist[`date]!enlist (count idx)#part`date),want!.qetl.source.local_take[root;;;idx]'[want;m want]}

/ Private: local_window for one partition of a read. A date outside the window proper (one only date_skew reaches) that lacks a column the
/ read names is skipped when it holds no row of the window: its other rows are not this read's. A date that does hold rows of the window,
/ the window proper, and any other refusal stand - a neighbor that cannot be read is an error, not an empty one.
/ @param span the window's own dates, as partition_span gives them
/ @private
.qetl.source.local_neighbor:{[root;s;range_from;range_to;span;part]
    if[(null s`time) or part[`date] within (first span;last span); :.qetl.source.local_window[root;s;range_from;range_to;part]];
    .[.qetl.source.local_window;(root;s;range_from;range_to;part);{[root;s;a;b;part;e]
        if[not e like "*has no column(s)*"; 'e];
        / only the window column asked for: if that is what is missing, or the date holds rows of the window, the refusal stands
        if[count .qetl.source.local_window[root;@[s;`columns`limit;:;(enlist s`time;0N)];a;b;part]; 'e];
        ()}[root;s;range_from;range_to;part]]}

/ Private: run f . args holding a read claim on `table/date` for each of `dates` (CLAIMED), with the
/ domain cache started afresh. A root whose claims cannot be recorded beside it is refused by name.
/ @private
.qetl.source.local_claimed:{[root;table;dates;f;args]
    .qetl.source.local_domains:(`symbol$())!();
    if[0=count dates; :f . args];
    .qetl.source.local_claimed_res[root;`$(string[table],"/"),/:string distinct dates;f;args]}

/ Private: local_claimed over named resources (`table/date` or `table/*`), refusing a root whose claims cannot be recorded by name.
/ @private
.qetl.source.local_claimed_res:{[root;res;f;args]
    .[.qetl.io.read_claimed;(root;res;f;args);{[root;e]
        if[(e like "hdb claim: could not record a claim*") or e like "lock: cannot create a lock*";
            / short, the remedy first: q cuts a signalled error at 255 characters
            '"local: cannot claim the partitions of ",(1_string root)," to read them (--no-lock reads unclaimed): ",
             .qetl.io.hdb_claims[root]," cannot be written"];
        'e}[root]]}

/ Private: one partition of one table, its first `n` rows (0N for all), claimed and as local_window reads it.
/ @private
.qetl.source.local_partition:{[root;table;want;n;part]
    s:@[.qetl.source.read_spec (table;want);`limit;:;n];
    .qetl.source.local_claimed[root;table;enlist part`date;.qetl.source.local_window;(root;s;0Np;0Np;part)]}

/ The rows of `table` from every date partition that [range_from;range_to) touches, mapped and claimed
/ (MAPPED, NOT COPIED; CLAIMED).
/ @param root the HDB directory, as a file symbol
/ @param spec the table's name; or (name; the columns to read); or a dictionary: table, and optionally
/   columns, time (the window column: only the rows in [range_from;range_to)), syms (only the rows of
/   these symbols), sym_column (the column they are in, `sym by default), finished (1b refuses a
/   partition a writer has not finished - FINISHED) and date_skew (days either side to read too: a
/   window column on another clock than the partitions' reaches the neighbouring dates)
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return a plain table, attributes not kept: whole partitions without `time`, else the window's rows;
/   empty, in the table's shape, when no partition in range holds it
/ @throws error when no partition anywhere in the HDB holds the table, a requested column is not in it,
/   or the partitions cannot be claimed
.qetl.source.local_read:{[root;spec;range_from;range_to]
    s:.qetl.source.read_spec spec;
    / range_to is EXCLUSIVE: a window ending at midnight touches no part of the
    / next day, so its partition is not read.
    / date_skew reaches the dates either side: rows stamped by another clock than the partition's
    k:"j"$s`date_skew;
    span:.qetl.io.partition_span[range_from;range_to]; / the stack's calendar, not UTC midnight (#3550)
    ps:.qetl.source.local_parts[root;(first span)-k;k+last span];
    parts:.qetl.source.local_claimed[root;s`table;ps`date;{[root;s;a;b;span;ps] .qetl.source.local_neighbor[root;s;a;b;span] each ps};
        (root;s;range_from;range_to;span;ps)];
    keep:where 0<count each parts;
    if[0=count keep;
        / an empty partition's shape is still what the read would have returned
        shape:{[root;s;part] 0#.qetl.source.local_window[root;@[s;`limit`finished;:;(0;0b)];0Np;0Np;part]};
        :0#raze parts,enlist .qetl.source.local_claimed[root;s`table;enlist l`date;shape;(root;s;l:.qetl.source.local_latest_part[root;s`table])]];
    / Partitions with different columns cannot be one table - a mapped HDB
    / refuses them too - and razing them would hand the query a list of
    / dicts that fails somewhere far from here.
    shapes:cols each parts keep;
    if[1<count distinct shapes;
        '"local: ",string[s`table],"'s columns differ between partitions ",
         (", " sv string ps[`date] keep where not shapes~\:first shapes)," and ",string first ps[`date] keep];
    raze parts keep}

/ Private: the newest partition holding `table`, as a row of local_parts.
/ @private
.qetl.source.local_latest_part:{[root;table]
    ps:reverse .qetl.source.local_parts[root;-0Wd;0Wd];
    hit:ps where {[table;p] not ()~key hsym `$(string ` sv p[`dir],table),"/.d"}[table] each ps;
    if[0=count hit; '"local: no partition of ",string[table]," under ",1_string root];
    first hit}

/ The most recent partition of `table`, read as local_read reads one.
/ @param root the HDB directory, as a file symbol
/ @param table the table's name
/ @return that partition's rows
/ @throws error when no partition holds the table
.qetl.source.local_latest:{[root;table] .qetl.source.local_partition[root;table;`symbol$();0N;.qetl.source.local_latest_part[root;table]]}

/ The columns and types of `table`, as `meta` gives them, without reading a
/ partition: the newest partition's .d file and the first row of each column
/ - one row decoded, not the partition. What validate_live checks a local
/ source's declaration against.
/ @param root the HDB directory, as a file symbol
/ @param table the table's name
/ @return a table of c and t
/ @throws error when no partition holds the table

.qetl.source.local_meta:{[root;table]
    select c, t from 0!meta .qetl.source.local_partition[root;table;`symbol$();1;.qetl.source.local_latest_part[root;table]]}

/ Run a local source's query: call `f` with a table reader over the HDB and
/ the window's bounds, traced as .qetl.source.ipc traces an IPC query - the
/ lambda's text and bounds at TRACE before, rows and ms after, a `failed line
/ that shares the request number when it throws, and the error rethrown.
/ With TRACE off it only calls.
/ .
/ `f` takes (read;range_from;range_to), where read[spec;range_from;range_to] is
/ local_read over this HDB: so a query reads
/ `read[`table`time!(`trades;`time);range_from;range_to]` - the window's rows,
/ mapped and claimed - where an IPC one selects from `trades on the far side.
/ @param root the HDB directory, as a file symbol - the source's handle
/ @param f the query, taking (read;range_from;range_to)
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return what `f` returns
/ @eg count .qetl.source.local[`:/no/such/hdb;{[read;a;b] ([] x:a,b)};1;2]  ->  2
.qetl.source.local:{[root;f;range_from;range_to]
    read:.qetl.source.local_read[root];
    / the line names the HDB, the bounds and the query, not the reader projection's body (#3260 COREB-8)
    say:{[root;f;a;b] (`local;(last "/" vs 1_string root)," [",string[a],"; ",string[b],") through ",.qetl.query.call_text f)}[root;f;range_from;range_to];
    .qetl.query.run[`channel`transport`target`f`args`describe`shown!(`source;`local;`local;f;(read;range_from;range_to);say;`range_from`range_to!(range_from;range_to));
        {[f;a;unused_u] .[f;a]}[f;(read;range_from;range_to)]]}

/ The mapped readers' provider over an HDB's directory (mapped_books.q's WHERE THE BOOKS ARE): the dates holding market_data,
/ one date's partition with each column file mapped, and the newest partition's columns. A date held in two segments is refused:
/ joining them would copy every column.
/ @param root the HDB directory, as a file symbol
/ @return the dictionary of three functions .qetl.mapped.store holds
/ @eg key .qetl.source.local_store `:/no/such/hdb  ->  `dates`part`columns
.qetl.source.local_store:{[root]
    t:`market_data;
    parts:{[root;t;lo;hi]
        ps:.qetl.source.local_parts[root;lo;hi];
        / the newest partition's columns are asked over every date: one parked elsewhere is not this read's
        ps where $[null lo; {[t;p] not ()~key hsym `$(string ` sv p[`dir],t),"/.d"}[t]; .qetl.source.local_has[root;t]] each ps}[root;t];
    part:{[root;parts;t;sel;d]
        ps:parts[d;d];
        if[0=count ps; :flip (key sel)!(count sel)#enlist ()];
        if[1<count ps; '"local: ",string[t]," on ",string[d]," is in ",string[count ps]," segments - read it through an HDB process"];
        base:string ` sv (first ps)[`dir],t;
        cs:get hsym `$base,"/.d";
        if[count miss:(value sel) except cs; 'string first miss];
        got:{[base;c] get hsym `$base,"/",string c}[base] each value sel;
        / each enumeration the columns carry resolves against its own domain for the call (#3556)
        .qetl.source.lend[root] each distinct key each got where (type each got) within 20 76h;
        flip (key sel)!got}[root;parts;t];
    columns:{[parts;t] ps:parts[0Nd;0Wd]; $[count ps; get hsym `$(string ` sv (last ps)[`dir],t),"/.d"; `symbol$()]}[parts;t];
    `dates`part`columns!({[parts;lo;hi] asc distinct (parts[lo;hi])`date}[parts];part;columns)}

/ Private: the domains lent for the call in progress: name -> (was one set before; its value), put back by at_root.
/ @private
.qetl.source.lent:()!()

/ Private: lend the domain `dom` of an enumerated column to this process for the call in progress: a mapped column resolves
/ its symbols against the variable of its domain's name, and only `sym` is set from the HDB's root, so a column enumerated
/ against another domain decoded to its positions (#3556). The domain file is read once while its size stays (local_domain);
/ a domain already lent, or `sym` (at_root's), is left alone. at_root puts every lent name back.
/ @param root the HDB directory, as a file symbol
/ @param dom the domain's name
/ @return () when lent or already held
/ @throws error when the domain's file does not exist under root
/ @private
.qetl.source.lend:{[root;dom]
    if[(dom=`sym) or dom in key .qetl.source.lent; :()];
    f:` sv root,dom;
    if[()~key f; '"local: an enumerated column names the domain `",string[dom],", but ",(1_string f)," does not exist"];
    .qetl.source.lent[dom]:$[dom in key `.; (1b;get dom); (0b;::)];
    dom set .qetl.source.local_domain f;
    ()}

/ Private: f . args with the mapped readers on root's files and root's sym file as `sym`, both put back however f ends. Both
/ are set through a computed name: written as `sym set or `.qetl.mapped.store set, the dependency graph takes this file for a
/ second definition of each, and every file that reads a sym column or the store for one that depends on it (core_cycles.py).
/ The store is mapped_books.q's, and `sym the domain every enumerated column resolves against: this file only lends them.
/ @private
.qetl.source.at_root:{[root;f;args]
    dom:`$"sym"; store:`$".qetl.mapped.store";
    had:$[dom in key `.; (1b;get dom); (0b;::)];
    was:get store;
    f_sym:` sv root,dom;
    dom set $[()~key f_sym; `symbol$(); get f_sym];
    store set .qetl.source.local_store root;
    outer:.qetl.source.lent;
    .qetl.source.lent:()!();
    r:.[{[f;args] (1b;f . args)};(f;args);{[e] (0b;e)}];
    {[d;e] $[first e; d set last e; ![`.;();0b;enlist d]]}'[key .qetl.source.lent;value .qetl.source.lent];  / not a query: removes the domains this call lent
    .qetl.source.lent:outer;
    store set was;
    $[first had; dom set last had; ![`.;();0b;enlist dom]];  / not a query: removes the sym this call set
    if[not first r; 'last r];
    last r}

/ How the local transport runs a function where the HDB is (.qetl.source.hdb_call): here, under a read claim on every date of
/ the tables it reads, traced as a local query.
/ Registered by name, as a hook: source_fetch.q owns the registry and must not depend on this file.
@[`.qetl.source.hdb_callers;`local;:;enlist {[h;reads;f;args]
    res:`$((string (),reads),\:"/*");
    say:{[h;f] (`local;(last "/" vs 1_string h)," through ",.qetl.query.call_text f)}[h;f];
    .qetl.query.run[`channel`transport`target`f`args`describe!(`source;`local;`local;f;args;say);
        {[h;res;f;args;unused_u] .qetl.source.local_claimed_res[h;res;.qetl.source.at_root;(h;f;args)]}[h;res;f;args]]}];

/ The `local` transport (source_transports.q), registered here rather than there: the reader takes claims
/ from the HDB coordinator (io_hdb_claims.q), so a registration in source_transports.q would pull this file
/ into the core's dependency cycle through it (core_cycles.py).
.qetl.source.register_transport[`local;.qetl.source.transport_fields!(
    {[cred] .qetl.source.local_root cred};
    {[h] (::)};
    {[h;table_name] .qetl.source.local_meta[h;table_name]};
    "the path of an HDB directory on this machine";
    "/path/to/hdb";
    "/ `h` is the HDB directory, read from its files with no process in between.\n/ Send the query with .qetl.source.local[h;{[read;from_ts;to_ts] ...};range_from;range_to]:\n/ read[`table`columns`time!(`table;`col1`col2;`time);from_ts;to_ts] returns the\n/ rows of [from_ts;to_ts) on the `time` column, only those columns, symbols decoded\n/ against the HDB's own sym file: mapped, so only those rows are copied, and read\n/ under a read claim on each partition. Add syms (and sym_column) to keep only\n/ those symbols' rows. read[`table;from_ts;to_ts] alone returns whole partitions.")];

\d .

/ Private: the rows an HDB root holds in a window, in the batch's columns (the manager's `held`, io_manager.q): the local transport's read
/ (.qetl.source.local_read) - claimed for reading, so a writer's swap is never seen half done; a table a killed write parked refused, not read
/ as empty; mapped, only the window's rows taken out and decoded - over the dates the window's rows can be filed under, out to opts`reach
/ (the worker's output_reach), cut on the window column, or on `time` where the batch holds none. Nothing is written.
/ @private
.qetl.io.held_hdb:{[root;target;batch;opts]
    tc:$[opts[`time_column] in cols batch; opts`time_column; `time];
    k:"j"$ceiling (`long$$[`reach in key opts; opts`reach; 0D])%`long$1D;
    s:`table`columns`time`date_skew!(target;cols batch;tc;k);
    / a worker that shares the dataset reads its own partition's rows only (the write's confinement)
    if[(`partition_column in key opts) and not null opts`partition_column; s:@[s;`syms`sym_column;:;(enlist opts`partition;opts`partition_column)]];
    r:.[.qetl.source.local_read;(root;s;opts`range_from;opts`range_to);{[root;target;b;opts;k;e]
        if[not e like "local: no partition of*"; 'e];
        / no date holds the table: empty - unless a killed write parked it, which is not having none
        d0:.qetl.io.days_of[root;opts`range_from];
        ds:(d0-k)+til 1+(2*k)+.qetl.io.days_of[root;opts[`range_to]-1]-d0;
        if[any .qetl.io.parked[root;;target] each ds; '"local: ",string[target]," is only in ",.qetl.io.staging[root],"/old - a killed write left it there"];
        0#b}[root;target;batch;opts;k]];
    (cols batch)#r}
.qetl.io.readers[`held]:.qetl.io.held_hdb
