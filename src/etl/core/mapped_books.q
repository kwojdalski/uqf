/ mapped_books.q - top-of-book reads against memory-mapped market_data (.qetl.mapped, #2288).
/ .
/ THE RULE. Market data can run to tens of terabytes. A markout run must never copy it into a process heap: the as-of join runs against the
/ MEMORY-MAPPED HDB partition and touches only the pages it needs. Executions are small, so they are the side that lives in memory. What a
/ markout's memory grows with is the number of executions, never the size of the market.
/ .
/ WHAT KEEPS A COLUMN MAPPED. `select cols from market_data where date=d` - the date and nothing else in the where clause - hands back the
/ columns as memory-mapped vectors. ANY other where clause (a sym, a time range) materialises a copy of every column it names. So nothing
/ here, and nothing a markout calls, selects market_data with a where beyond the date (scripts/gates/policy/markout_mapped.py refuses one),
/ and none touches a ladder: bid_prices and the other depth columns are never read by a markout. The level-0 top is stored FLAT (bid, ask),
/ beside a row number (rid) that lets a consumer that does want a depth read only the matched rows' pages.
/ .
/ THE LAYOUT IT RELIES ON. A table's layout is its DECLARED SORT (`.qetl.plant.sorting`, src/etl/plant_tables.q): the columns it is sorted by,
/ in order, the first with p#. Nothing here names those columns. The rule read from the declaration: every sort column but the last is an
/ EQUALITY KEY - the first parted, so a (key; key; ...) is one contiguous run of rows, found by galloping - and the LAST sort column is the
/ AS-OF column, ascending inside each run, which the search bisects. market_data is sorted by sym, venue, source_time with p# on sym, so its
/ runs are (sym; venue) and its as-of column is source_time; a table declared with another order (sym, venue, time) is searched by the same
/ code. The functions below take the order as their first argument: a table name (read from the declaration where it is loaded) or the order
/ itself (what a process that maps the partitions but never loaded the plant - the HDB - is handed). This module never sorts or copies a
/ partition: the storage layer's job is to write it in that order, and `require_arranged` refuses a table that is not.
/ .
/ THE TOP-OF-BOOK TABLE (the markout core's input): sym, venue, source_time, bid, ask, clock - the book's own: a source on the venue's clock
/ files a book that came without a stamp on the `receipt clock (#2883), so one run can hold both. A read that wants one clock says so
/ (tob_at's `clock`).
/ .
/ LOGICAL VALUES, WHATEVER THE TRANSPORT (#3556). A mapped symbol column is an ENUMERATION: positions in a domain file. Through the local
/ transport (.qetl.source.hdb_call) a column comes back as the file maps it - enumerated, and against any domain, not only `sym` - and over
/ IPC the HDB decodes it. The contract that makes the two the same: what these functions COMPARE and what they RETURN are logical values.
/ Nothing here compares a probe with an enumeration (that throws on one engine and mis-compares on another), and nothing decodes a column to
/ compare it: a search reads the scalar at the index it probes and decodes THAT (`plain`), or compares two enumerations of one domain (`runs`'
/ find of a column's own distinct values). A probe the data lacks, or a null, matches nothing, throws nothing and grows no domain - there is
/ no `sym$probe and no ? that extends one. `part` and `part_of` (the same read for any table, #3553) hand back the columns as mapped
/ (enumerated: decoding them is the copy this module refuses); every SEARCH result (runs, keys_for, asof, tob_at, the window readers) holds
/ decoded symbols, so a result and its meta are identical locally and over IPC. For the call alone, the local transport lends this process
/ each domain a column names (.qetl.source.lend), so `plain` decodes a second domain as it does `sym`.
/ .
/ WHERE THINGS RUN. `tob_at` is run by the process that MAPS the partitions (the HDB, over IPC, or this process when it loaded one): it
/ returns one row per distinct book the probes matched - memory proportional to the probes, whatever the market's size. It calls only this
/ namespace, which the HDB process loads (VENDORED_LOAD_OVERLAY).

\d .

/ WHERE THE BOOKS ARE (#3488). Every read of market_data in these files goes through dates, part and market_columns below, so one search
/ runs where an HDB process has the table loaded - the default, the global `market_data` - and in a worker reading the HDB's files
/ (the local transport, .qetl.source.hdb_call). .qetl.mapped.store is () for the global table, or the three functions that read
/ an HDB's directory instead (.qetl.source.local_store), which hdb_call sets for the call alone, holding a read claim on the table
/ and the HDB's sym file as `sym`. A partition read either way is a date-only read of the columns asked for: every column stays
/ memory-mapped.
.qetl.mapped.store:()

/ The dates in [lo;hi] holding market_data, ascending.
/ @param lo the first date
/ @param hi the last date, inclusive
/ @return a date list
/ @eg {`market_data set ([] date:2026.01.01 2026.01.03; sym:`a`b); r:.qetl.mapped.dates[2026.01.01;2026.01.02]; delete market_data from `.; r}[]  ->  `s#enlist 2026.01.01
.qetl.mapped.dates:{[lo;hi]
    if[()~.qetl.mapped.store; :asc exec distinct date from select date from `market_data where date within (lo;hi)];
    .qetl.mapped.store[`dates][lo;hi]}

/ One date's partition of market_data: its columns `value sel` under the names `key sel`, as a date-only select gives them.
/ @param sel a dictionary: name -> column
/ @param d the date
/ @return a table, its columns memory-mapped
/ @throws the missing column's name, as a select would, when the partition lacks one
/ @eg {`market_data set ([] date:2026.01.01 2026.01.03; sym:`a`b; bid:1 2f); r:.qetl.mapped.part[`s`b!`sym`bid;2026.01.03]; delete market_data from `.; r}[]  ->  ([] s:enlist `b; b:enlist 2f)
.qetl.mapped.part:{[sel;d]
    if[()~.qetl.mapped.store; :.qetl.query.local[`storage;{[sel;d] ?[`market_data;enlist (=;`date;d);0b;sel]};(sel;d)]];
    .qetl.query.local[`storage;.qetl.mapped.store`part;(sel;d)]}

/ Private: an HDB's files (.qetl.mapped.store) map market_data only.
/ @private
.qetl.mapped.require_market:{[t] if[not t=`market_data; '"mapped: the HDB's files are mapped for market_data only, not ",string t]}

/ The dates in [lo;hi] holding a table, ascending: `dates` for any table (#3553).
/ @param t the table's name
/ @param lo the first date
/ @param hi the last date, inclusive
/ @return a date list
/ @eg {`demo_t set ([] date:2026.01.01 2026.01.03; sym:`a`b); r:.qetl.mapped.dates_of[`demo_t;2026.01.01;2026.01.02]; delete demo_t from `.; r}[]  ->  `s#enlist 2026.01.01
.qetl.mapped.dates_of:{[t;lo;hi]
    if[()~.qetl.mapped.store; :asc exec distinct date from .qetl.query.local[`storage;{[t;lo;hi] ?[t;enlist (within;`date;(lo;hi));0b;enlist[`date]!enlist `date]};(t;lo;hi)]];
    .qetl.mapped.require_market[t];
    .qetl.mapped.store[`dates][lo;hi]}

/ One date's partition of any table, as `part` gives market_data's: a date-only select, every column mapped.
/ @param t the table's name
/ @param sel a dictionary: name -> column
/ @param d the date
/ @return a table, its columns memory-mapped
/ @eg {`demo_t set ([] date:2026.01.01 2026.01.03; sym:`a`b; bid:1 2f); r:.qetl.mapped.part_of[`demo_t;`s`b!`sym`bid;2026.01.03]; delete demo_t from `.; r}[]  ->  ([] s:enlist `b; b:enlist 2f)
.qetl.mapped.part_of:{[t;sel;d]
    if[()~.qetl.mapped.store; :.qetl.query.local[`storage;{[t;sel;d] ?[t;enlist (=;`date;d);0b;sel]};(t;sel;d)]];
    .qetl.mapped.require_market[t];
    .qetl.query.local[`storage;.qetl.mapped.store`part;(sel;d)]}

/ market_data's columns: the global table's, or the newest partition's under the HDB's directory.
/ @return a symbol list
/ @eg {`market_data set ([] date:enlist 2026.01.01; sym:enlist `a); r:.qetl.mapped.market_columns[]; delete market_data from `.; r}[]  ->  `date`sym
.qetl.mapped.market_columns:{[] $[()~.qetl.mapped.store; cols `market_data; .qetl.mapped.store[`columns][]]}

/ The columns of a top-of-book table, and of its input contract.
.qetl.mapped.columns:`sym`venue`source_time`bid`ask`clock

/ The order a table is arranged in, from its declared sort. An atom names a table, read from `.qetl.plant.sorting` (the process
/ must have loaded the plant); a list is the order itself, which a process without the plant (the HDB) is handed.
/ @param x a table name, or the sort columns in order
/ @return the sort columns in order: at least two - an equality key and the as-of column - and no repeats
/ @throws error when a table declares no sort, or the order is not two or more distinct columns
/ @eg .qetl.mapped.order_of `sym`venue`source_time  ->  `sym`venue`source_time
.qetl.mapped.order_of:{[x]
    o:$[-11h=type x;
        $[`sort_rules in key `.qetl.plant; exec column from .qetl.plant.sort_rules where table=x; `symbol$()];
        x];
    if[not (11h=type o) and (2<=count o) and (count o)=count distinct o;
        '"mapped: ",$[-11h=type x; string[x]," declares no sort order (.qetl.plant.sorting): an equality key and the as-of column are the least"; "an order is two or more distinct columns: the equality keys, then the as-of column"]];
    o}

/ A table up to this many rows has its order checked in full; a larger one (a mapped partition) is checked by its attribute and by sampled
/ neighbours, because reading every row to prove an order is the scan this module exists to avoid.
.qetl.mapped.full_check_rows:1000000

/ How many neighbouring pairs are sampled in a table past full_check_rows.
.qetl.mapped.sample_pairs:2048

/ A column value as plain symbols/values: an enumeration (a mapped partition's sym) is decoded by `value`; anything else is returned as it is.
/ `value` of a plain SYMBOL would evaluate a variable, which is why this checks the type first.
/ @param x a vector or an atom
/ @return x with its enumeration, if any, resolved
/ @eg .qetl.mapped.plain `a`b  ->  `a`b
.qetl.mapped.plain:{[x] $[(abs type x) within 20 76h; value x; x]}

/ The tables `checking` has found arranged in this scope, or (::) when none is open.
.qetl.mapped.checked:(::)

/ Private: run f (a function of one argument, called with ::) with every table found arranged remembered, so a calculation that
/ asks the same question of one table in every leg and every instant reads it once. Closed on the way out, error or not; a scope
/ opened inside another shares its list.
/ @private
.qetl.mapped.checking:{[f]
    was:.qetl.mapped.checked;
    `.qetl.mapped.checked set $[(::)~was; (); was];
    r:@[f;::;{[w;e] `.qetl.mapped.checked set w; 'e}[was]];
    `.qetl.mapped.checked set was;
    r}

/ Why a table is not in the order the search needs, or "" when it is.
/ .
/ Checks the first sort column carries p#, and that the rows are ascending by the order's columns: all of them for a small table,
/ and a sample of neighbouring pairs for a mapped one (past full_check_rows). The attribute is O(1) either way.
/ @param order the table's declared sort (a table name, or the columns)
/ @param tob the table (it needs the order's columns)
/ @return "" when arranged, else the reason
/ @eg .qetl.mapped.arranged[`sym`venue`source_time;0#([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$())]  ->  ""
.qetl.mapped.arranged:{[order;tob]
    / inside `checking` a table already found arranged is not read again (the same object: the match is a pointer test)
    if[(not (::)~.qetl.mapped.checked) and any {[o;t;e] (o;t)~e}[order;tob] each .qetl.mapped.checked; :""];
    why:.qetl.mapped.arranged_run[order;tob];
    if[(0=count why) and not (::)~.qetl.mapped.checked; `.qetl.mapped.checked set .qetl.mapped.checked,enlist (order;tob)];
    why}

/ Private: arranged's check itself, whatever was checked before.
/ @private
.qetl.mapped.arranged_run:{[order;tob]
    cs:.qetl.mapped.order_of order;
    if[not all cs in cols tob; :"lacks ",", " sv string cs except cols tob];
    n:count tob;
    if[n<2; :""];
    if[not `p=attr tob first cs; :(string first cs)," carries no p# attribute"];
    ix:$[n<=.qetl.mapped.full_check_rows; til n-1;
        asc .qetl.mapped.sample_pairs?n-1];
    / both rows of each pair, read by index: a mapped column pays only those pages
    pairs:{[tob;ix;c] ((tob c) ix; (tob c) ix+1)}[tob;ix] each cs;
    before:pairs[;0];
    after:pairs[;1];
    lt:after<'before;
    gt:after>'before;
    undecided:count[ix]#1b;
    bad:count[ix]#0b;
    i:0;
    while[i<count cs;
        bad:bad | undecided & lt i;
        undecided:undecided & not (lt i) | gt i;
        i+:1];
    $[any bad; "not ascending by ",", " sv string cs; ""]}

/ Refuse a table that is not in the order the search needs. The core calls this on its input instead of sorting it: sorting
/ is the storage layer's job, and a sort here would copy a mapped partition into the heap.
/ @param who the caller, for the message
/ @param order the table's declared sort (a table name, or the columns)
/ @param tob the table
/ @return tob, unchanged
/ @throws error naming the caller and what is wrong
/ @eg .qetl.mapped.require_arranged[`eg;`sym`venue`source_time;0#([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$())]  ->  0#([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$())
.qetl.mapped.require_arranged:{[who;order;tob]
    why:.qetl.mapped.arranged[order;tob];
    if[count why; '(string who),": input is not arranged for an as-of join (",why,") - sort it by ",(", " sv string .qetl.mapped.order_of order)," and put p# on ",string[first .qetl.mapped.order_of order]," where it is written; the core never sorts or copies it"];
    tob}

/ Sort a SMALL in-memory table into its declared order and put p# on the first sort column: for the live buffer and for
/ fixtures, whose rows arrive in time order. Never for a mapped partition, which is written in order and must not be copied.
/ @param order the table's declared sort (a table name, or the columns)
/ @param tob a table
/ @return the same rows, sorted by the order, with p# on its first column
/ @eg attr (.qetl.mapped.arrange[`sym`venue`source_time;([] sym:`b`a; venue:`x`x; source_time:2#2026.09.17D10:00:00)])`sym  ->  `p
.qetl.mapped.arrange:{[order;tob]
    o:.qetl.mapped.order_of order;
    if[0=count tob; :@[tob;first o;`p#]];
    @[o xasc tob;first o;`p#]}

/ The first index past a value in a sorted column: a binary search, reading O(log n) elements of a (possibly mapped) column.
/ @param col a column ascending within [lo;hi)
/ @param v the value
/ @param lo the first index to consider
/ @param hi one past the last
/ @return the first index in [lo;hi) whose element is greater than v
/ @private
.qetl.mapped.upper:{[col;v;lo;hi]
    while[lo<hi;
        mid:(lo+hi) div 2;
        $[v<.qetl.mapped.plain col mid; hi:mid; lo:mid+1]];
    lo}

/ The rows [lo;hi) of every run below one prefix of equality keys: the next key's runs inside it, found by galloping, and so on down to the
/ last equality key.
/ @param tob an arranged table
/ @param rest the equality keys still to split by
/ @param prefix the key values fixed so far
/ @param lo the first row of the prefix's run
/ @param hi one past its last
/ @return a list of rows (key values..., lo, hi)
/ @private
.qetl.mapped.split:{[tob;rest;prefix;lo;hi]
    if[0=count rest; :enlist prefix,(lo;hi)];
    c:first rest;
    out:();
    pos:lo;
    while[pos<hi;
        v:.qetl.mapped.plain (tob c) pos;
        end:.qetl.mapped.upper[tob c;v;pos;hi];
        out,:.qetl.mapped.split[tob;1_rest;prefix,enlist v;pos;end];
        pos:end];
    out}

/ The runs of a sorted, p#-attributed table: every combination of the order's equality keys (all its columns but the last) is one
/ contiguous run of rows, found by galloping - the first key's run from the p# attribute, then each next key's by binary search
/ inside it. Reads O(runs * log rows) elements, never a column.
/ @param order the table's declared sort (a table name, or the columns)
/ @param tob a table, arranged
/ @param firsts the values of the FIRST key to look for, or ` for every one
/ @return table of the equality keys, lo, hi: the rows [lo;hi) of each run
/ @eg .qetl.mapped.runs[`sym`venue`source_time;.qetl.mapped.arrange[`sym`venue`source_time;([] sym:`a`a`b; venue:`x`y`x; source_time:3#2026.09.17D10:00:00)];`]`hi  ->  1 2 3
.qetl.mapped.runs:{[order;tob;firsts]
    o:.qetl.mapped.order_of order;
    ks:-1_o;
    empty:flip (ks,`lo`hi)!({[tob;k] .qetl.mapped.plain 0#tob k}[tob] each ks),(`long$();`long$());
    if[0=count tob; :empty];
    k1:first ks;
    / the distinct first keys stay in the column's own representation to find where each starts (an enumeration is found
    / against the same domain, never against decoded symbols), and are decoded after: one value per distinct key
    own:distinct tob k1;
    all_firsts:.qetl.mapped.plain own;
    / a first key's run: from where it first appears to where the next first appears
    starts:(tob k1)?own;
    ends:(1_starts),count tob;
    keep:$[(` ~ firsts) or (::) ~ firsts; til count all_firsts; where all_firsts in firsts];
    rows:raze {[tob;rest;v;lo;hi] .qetl.mapped.split[tob;rest;enlist v;lo;hi]}[tob;1_ks]'[all_firsts keep;starts keep;ends keep];
    if[0=count rows; :empty];
    flip (ks,`lo`hi)!{[rows;i] rows[;i]}[rows] each til 2+count ks}

/ The equality keys a table has, for the first-key values given: each key combination once.
/ @param order the table's declared sort (a table name, or the columns)
/ @param tob a table, arranged
/ @param firsts the values of the first key to look for
/ @return table of the equality keys: one row per run
/ @eg .qetl.mapped.keys_for[`sym`venue`source_time;.qetl.mapped.arrange[`sym`venue`source_time;([] sym:`a`a`b; venue:`x`y`x; source_time:3#2026.09.17D10:00:00)];enlist `a]`venue  ->  `x`y
.qetl.mapped.keys_for:{[order;tob;firsts]
    (-1_.qetl.mapped.order_of order)#.qetl.mapped.runs[order;tob;distinct firsts]}

/ THE LAST-RESORT FALLBACK (#3553). The mapped search runs on HDB files too (.qetl.source.hdb_call, #3488) and on the HDB over IPC,
/ so a book lookup never needs the whole window in the heap. A deployment that still wants it - to compare, or on an HDB whose
/ partitions are not arranged - opts in, and this is the ONLY place a markout or book lookup may do a whole-window read and an
/ `aj` on it (scripts/gates/policy/markout_mapped.py refuses a direct local_read there). The opt-in is the declared option
/ `allow_window_fallback` (env UQF_ALLOW_WINDOW_FALLBACK, default off) and the cap `window_fallback_max_rows`
/ (UQF_WINDOW_FALLBACK_MAX_ROWS, optional: no cap when unset): .qetl.cfg.window_fallback reads both, a source may pass its own.

/ The latest row at or before each probe, by reading the whole window and `aj` - opt-in only.
/ .
/ Refuses without the opt-in, naming the mapped route. Counts the window's rows from the mapped partitions BEFORE reading any
/ (one mapped column's count per date) and refuses past the cap when one is set. When it runs it logs a WARNING naming the dataset, the dates
/ and the candidate rows.
/ @param arg a dictionary: table, order (the table's declared sort), probes (its keys and as-of column), lo and hi (the dates the
/   window spans), read (a function of (lo;hi) returning the window's rows - the caller's whole-window read), allow (bool) and max_rows
/ @return the probes with the latest row's other columns, as aj gives them
/ @throws error naming the mapped route when not opted in, or the counts when the window is over the cap
/ @eg @[{.qetl.mapped.window_fallback`allow`max_rows!(0b;10)};::;{[e] e like "window_fallback: refused*"}]  ->  1b
.qetl.mapped.window_fallback:{[arg]
    if[not 1b~arg`allow; '"window_fallback: refused - run the .qetl.mapped search where the partitions are mapped (through .qetl.source.hdb_call locally, or on the HDB over IPC); set allow_window_fallback to opt in to a whole-window read as a last resort"];
    t:arg`table;
    o:.qetl.mapped.order_of arg`order;
    ds:.qetl.mapped.dates_of[t;arg`lo;arg`hi];
    k:first o;
    n:sum {[t;k;d] count (.qetl.mapped.part_of[t;enlist[k]!enlist k;d]) k}[t;k] each ds;
    cap:$[`max_rows in key arg; arg`max_rows; 0W];
    if[(not null cap) and n>cap; '"window_fallback: refused - the window of ",string[t]," holds ",string[n]," rows over ",string[count ds]," dates, past window_fallback_max_rows ",string[cap]," - use the mapped search"];
    .qetl.log.line[`WARNING;`source;"window_fallback: reading the whole window of ",string[t]," into the heap";`dataset`dates`rows!(t;count ds;n)];
    cand:.qetl.mapped.arrange[o;(arg`read)[arg`lo;arg`hi]];
    aj[o;arg`probes;cand]}

/ The first index in [lo;hi) whose element of an ascending column is after a value, for every probe at once: the bisections run
/ in lockstep, one gather per round.
/ @param col a column ascending within each [lo;hi)
/ @param lo the first index of each probe's run
/ @param hi one past its last
/ @param t each probe's value
/ @return an index per probe: hi where nothing is after
/ @private
.qetl.mapped.after:{[col;lo;hi;t]
    low:lo;
    h:hi;
    while[any low<h;
        act:where low<h;
        mid:((low act)+h act) div 2;
        go:(col mid)<=t act;
        low[act]:?[go;mid+1;low act];
        h[act]:?[go;h act;mid]];
    low}

/ Does each value meet a key condition? An atom (equal to it), or a list (one of them).
/ @param v a vector of values
/ @param s the condition
/ @return a boolean per value
/ @private
.qetl.mapped.test:{[v;s] $[0>type s; v=s; v in s]}

/ The POINTER of a condition: for each row of a table sorted by its declared order, the position of the latest row of the SAME RUN
/ (the same equality keys) at or before it that passes the condition, null when none does. Two vectorised passes over the rows, no
/ loop: a running maximum of the passing positions, and a running maximum of where each run starts to cut it off.
/ @param keycols the equality-key columns of the rows, in order, as stored (a list of vectors; an enumeration stays one: only each row's equality with its neighbour is read, so nothing is decoded)
/ @param ok a boolean per row: does it pass
/ @return a long per row
/ @eg .qetl.mapped.pointer[enlist `a`a`a`b`b;11010b]  ->  0 1 1 3 3
.qetl.mapped.pointer:{[keycols;ok]
    n:count ok;
    if[0=n; :`long$()];
    first_of_run:n#0b;
    first_of_run[0]:1b;
    i:0;
    while[i<count keycols;
        c:keycols i;
        first_of_run:first_of_run | 0b,(1_c)<>-1_c;
        i+:1];
    begins:maxs ?[first_of_run;til n;0];
    latest:maxs ?[ok;til n;-1];
    ?[latest>=begins;latest;0N]}

/ Check a variant's match against what a table can answer. A match is a dictionary column -> condition, of two kinds only:
/ an EQUALITY KEY of the declared order (a value, or a list of them), which picks the runs searched and reads nothing; and a
/ DECLARED CONDITION of the table (.qetl.plant.condition) with the value 1b, answered by the condition's pointer column. Anything
/ else - another stored column, a comparison, the as-of column - is refused, by name: a condition that is not declared has
/ no pointer, and answering it would be a scan of the window per probe. At most one condition per match: the pointers are
/ one per condition, and the latest row passing two of them is not derivable from either.
/ @param who the caller, for the message
/ @param order the table's declared sort (a table name, or the columns)
/ @param types dictionary column -> the absolute type of its values
/ @param conditions the names of the table's declared conditions
/ @param match column -> value, or an empty dictionary
/ @return the match, with its columns sorted
/ @throws error naming the column or condition: undeclared, not an equality key, an operand of the wrong type, or a second condition
/ @eg .qetl.mapped.require_match[`eg;`sym`venue`source_time;`sym`venue`source_time!11 11 12h;enlist `two_sided;enlist[`two_sided]!enlist 1b]  ->  enlist[`two_sided]!enlist 1b
.qetl.mapped.require_match:{[who;order;types;conditions;match]
    if[0=count match; :(`symbol$())!()];
    o:.qetl.mapped.order_of order;
    if[not (99h=type match) and 11h=abs type key match; '(string who),": match must be a dictionary of column to condition"];
    ks:-1_o;
    cs:(key match) inter conditions;
    if[1<count cs; '(string who),": match names the conditions ",(", " sv string cs)," - one condition per match: declare their conjunction as a condition of its own (.qetl.plant.condition)"];
    other:(key match) except conditions;
    if[count bad:other where not other in ks;
        '(string who),": match on ",(", " sv string bad),", which is neither a declared condition (",$[count conditions; ", " sv string conditions; "the table declares none"],") nor an equality key (",(", " sv string ks),") - declare it with .qetl.plant.condition so the writer stores its pointer"];
    if[count cs; if[not 1b~match first cs; '(string who),": match on condition ",string[first cs]," must be 1b: the latest book that passes it"]];
    if[count bad:other where not (abs types other)=abs type each match other; '(string who),": match on ",(", " sv string bad)," must hold a value of the key's own type"];
    / sorted from a copy (indexing): asc sorts a short key vector in place on PeachQ, iasc marks a sorted one `s# on KDB-X, and `s# keys make a step dictionary on PeachQ (#3319)
    (k iasc k:key[match] til count match)#match}

/ The as-of join of probes against ONE table in the order a declared sort gives, mapped or not: for each probe (its equality keys;
/ the as-of value), the latest row of that run at or before it - no where clause, no copy of a column - and, with a match, the
/ latest that also meets it.
/ .
/ THE ORDER is the table's declared sort (.qetl.plant.sorting): the equality keys are every column but the last, and the last is
/ the as-of column. For market_data the runs are (sym; venue) and the as-of column is source_time; the probes carry the same
/ column names. The matched row's own as-of value comes back as `quoted`, as aj's does not (aj returns the probe's).
/ .
/ WHY NOT aj. aj is this join, and keyed on three columns against a table sorted and parted as ours it returns the same
/ books - but it first groups the right table by its equality keys inside each parted first key, and does that by copying the
/ first key's columns into the heap for the call: at 100 million rows a day the heap's high-water mark jumped from 64MB to 192MB
/ around one aj of 200 probes (tests/q/run_mapped_heap.q), and it grows with the first key's rows - the market. A two-key aj
/ (one key, time) does not copy, but is wrong for several runs. So the search is done here, where it can be held to touching
/ only what it needs: the runs are found by galloping (`runs`), and every probe's binary search over its run's as-of column
/ runs in lockstep with all the others - about log2(longest run) rounds of one gather each, reading O(log n) elements per probe
/ and nothing else. tests/q/test_mapped_books.q holds it equal to aj over the whole table.
/ .
/ THE MATCH is a dictionary column -> value (see require_match). An equality key picks the runs searched. A DECLARED CONDITION
/ (value 1b) is answered by its pointer column `<name>_rid`, which the partition writer stored: the row the bisection found has
/ the position of the latest row of its run at or before it that passes, so the condition costs ONE indexed read of the pointer
/ and ONE of the as-of column at the pointer, for the staleness bound (the probe's `oldest`: no row older may be taken) - however
/ long the stretch of failing rows. There is no scan and no loop over the window anywhere.
/ @param order the table's declared sort (a table name, or the columns)
/ @param tob a table (arranged); rid and w (a promoted variant's stored weight, variant_run.q), when it has them, come back too
/ @param probes table of the order's equality keys and its as-of column - and `oldest`, with a condition in the match
/ @param extra further flat columns to bring back for each matched row, beside bid, ask, clock, rid and w
/ @param match column -> value, or an empty dictionary
/ @return the probes with quoted, bid, ask, clock (rid, w, and extra) of the latest row at or before each that meets the match; null where none
/ @throws error naming a column the table lacks (a condition's pointer included), or a probe set without oldest
/ @eg .qetl.mapped.asof_where[`sym`venue`source_time;.qetl.mapped.arrange[`sym`venue`source_time;([] sym:2#`a; venue:2#`x; source_time:2026.09.17D10:00:00 2026.09.17D10:00:03; bid:1 0n; ask:2 3f; clock:2#`venue; ok_rid:0 0)];([] sym:enlist `a; venue:enlist `x; source_time:enlist 2026.09.17D10:00:05; oldest:enlist 2026.09.17D10:00:00);`symbol$();enlist[`ok]!enlist 1b]`bid  ->  enlist 1f
.qetl.mapped.asof_where:{[order;tob;probes;extra;match]
    .qetl.mapped.asof_in[order;tob;probes;extra;match;::;`]}

/ Private: asof_where over runs the caller has already found - `rn`, what `runs` returns for a set of first-key values that
/ includes every probe's - or (::) to find them here. A caller that needed the runs for something else (reference_variant's
/ `chosen` reads the sources a sym has) passes them on, so the galloping is done once per call (#3102). `ck` is the clock a book
/ found by a condition must be on, ` for any: a book on another is passed over for the one before it that meets the condition,
/ one indexed read a step, never past the probe's `oldest`.
/ @private
.qetl.mapped.asof_in:{[order;tob;probes;extra;match;rn;ck]
    o:.qetl.mapped.order_of order;
    ks:-1_o;
    ac:last o;
    n:count probes;
    / the match by what answers it: an equality key picks the runs, a condition's pointer column the book
    kmatch:(key match) where (key match) in ks;
    cond:(key match) except ks;
    pcs:{`$string[x],"_rid"} each cond;
    if[count miss:(extra,pcs) except cols tob; '"mapped: the table lacks ",", " sv string miss];
    carry:distinct (`bid`ask`clock),((`rid`w) inter cols tob),extra;
    none:probes,'flip (`quoted,carry)!enlist[n#0Np],{[tob;n;c] n#first 0#tob c}[tob;n] each carry;
    if[(0=n) or 0=count tob; :none];
    if[count cond; if[not `oldest in cols probes; '"mapped: a match on ",(", " sv string cond)," needs the probes' oldest: how far back a row may be"]];
    r:$[(::)~rn; .qetl.mapped.runs[o;tob;distinct probes first ks]; rn];
    if[count kmatch; r:r where {[r;m;k] ok:(count r)#1b; i:0; while[i<count k; ok:ok & .qetl.mapped.test[r k i;m k i]; i+:1]; ok}[r;match;kmatch]];
    / each probe's run: [lo;hi) of its keys, empty when the table has none
    run:(ks xkey r) ks#probes;
    lo:0^run`lo;
    hi:0^run`hi;
    t:probes ac;
    col:tob ac;
    / lockstep bisection: the first index in [lo;hi) whose time is after the probe's
    idx:(.qetl.mapped.after[col;lo;hi;t])-1;
    / a null time sorts first: a run whose latest time at or before the probe is null has no book
    ok:(idx>=lo) & hi>lo;
    at:where ok;
    ok[at]:not null col idx at;
    if[count cond;
        / the row found, then the latest row of its run that passes: its pointer, and that row's own time against the oldest allowed
        at:where ok;
        ptr:n#0N;
        ptr[at]:(tob first pcs) idx at;
        ok:ok & not null ptr;
        at:where ok;
        back:col ptr at;
        fine:(back>=(probes`oldest) at) & ptr[at]>=lo at;
        ok[at]:fine;
        at:where ok;
        idx:@[idx;at;:;ptr at];
        off:$[null ck; 0#at; at where not ck=.qetl.mapped.plain (tob`clock) idx at]; tries:0;
        while[count off;
            / a long stretch on another clock (a source that never stamps) is read as blocks of rows after 8 steps, not a row a step
            if[8=tries+:1; idx[off]:.qetl.mapped.last_on[tob;ck;first pcs;idx off;.qetl.mapped.after[col;lo off;1+idx off;((probes`oldest) off)-1]];
                ok[off]:not null idx off; off:0#off];
            / the row before, then the latest at or before THAT which passes, if any
            p:(tob first pcs) idx[off]-1;
            found:(idx[off]>lo off) & (p>=lo off) & (col p)>=(probes`oldest) off;
            ok[off where not found]:0b; idx[off where found]:p where found;
            off@:where found; off@:where not ck=.qetl.mapped.plain (tob`clock) idx off]];
    at:where ok;
    plain:{[x] $[(abs type x) within 20 76h; value x; x]};
    got:{[tob;n;at;idx;c] @[n#first 0#tob c;at;:;(tob c) idx at]}[tob;n;at;idx];
    quoted:@[n#0Np;at;:;col idx at];
    probes,'flip (`quoted,carry)!enlist[quoted],{[plain;got;c] plain got c}[plain;got] each carry}

/ The as-of join of probes against ONE table in the order a declared sort gives, with no condition and nothing extra: for each probe,
/ the latest row of its run at or before it. See asof_where.
/ @param order the table's declared sort (a table name, or the columns)
/ @param tob a table (arranged); rid and w, when it has them, come back too
/ @param probes table of the order's equality keys and its as-of column
/ @return the probes with quoted, bid, ask, clock (and rid) of the latest row at or before each; null where none
/ @eg .qetl.mapped.asof[`sym`venue`source_time;.qetl.mapped.arrange[`sym`venue`source_time;([] sym:enlist `a; venue:enlist `x; source_time:enlist 2026.09.17D10:00:00; bid:enlist 1f; ask:enlist 2f; clock:enlist `venue)];([] sym:enlist `a; venue:enlist `x; source_time:enlist 2026.09.17D10:00:05)]`bid  ->  enlist 1f
.qetl.mapped.asof:{[order;tob;probes]
    .qetl.mapped.asof_where[order;tob;probes;`symbol$();(`symbol$())!()]}

/ What tob_at, last_tops and newest call the three columns of a market's order while they work: the instrument, the venue and the
/ as-of column. Their declared names (the order the caller passes) are what the books come back under.
.qetl.mapped.roles:`sym`venue`source_time

/ Private: the books a read returns, under the declared order's own column names (the first three columns are the roles').
/ @private
.qetl.mapped.declared:{[o;b] (o,3_cols b) xcol b}

/ The books a set of probes is priced against, read from the partitions of the global `market_data`
/ one date at a time, each by a DATE-ONLY select so every column stays memory-mapped.
/ .
/ Run in the process that maps market_data (the HDB, or this one). For each probe (sym; time) and each source the sym has, the latest book at
/ or before the time - from the partitions within `skew` days of the time's date (the partition is the plant's receipt date, the time the
/ source's stamp), else from the earlier partitions back to `read_from`, one date-only read each, never a scan of a day. Returns the DISTINCT
/ books matched, so the memory it needs is the probes' and the answer's, not the market's.
/ .
/ The search takes market_data's declared sort as `order` (the caller reads it from .qetl.plant.sorting; the HDB never loaded the
/ plant): its first column is the instrument, its second the venue the probes are expanded over, its last the as-of column.
/ .
/ arg is a dictionary:
/   order      market_data's declared sort, three columns
/   probes     table sym, time - the instants to price (any order, duplicates welcome)
/   read_from  the oldest source_time a book may have
/   skew       how many days either side of a time's date its books may be stored
/   venues     `all, or the sources that count
/   match      optional: an equality key's value, or a declared condition -> 1b (asof_where); with it,
/   limit      how far back a book may be from its probe: the staleness bound a condition's pointer is held to; and optionally
/   clock      the clock the book must be on, as the live buffer that keeps one clock's books answers
/ @param arg the dictionary above
/ @return a top-of-book table: sym, venue, source_time, bid, ask, clock, rid, date - arranged; named as the order names its columns
/ @throws error when the partitions lack the flat columns (run `uqs data check --apply`), or the order is not three columns
/ @eg count .qetl.mapped.tob_at[`order`probes`read_from`skew`venues!(`sym`venue`source_time;0#([] sym:`symbol$(); time:`timestamp$());2026.09.17D00:00:00;1;`all)]  ->  0
.qetl.mapped.tob_at:{[arg]
    / logged as ONE query when .qetl.log.queries is on: what was asked, and (the line's rows) how many books it matched
    .qetl.query.run[`channel`transport`target`describe!(`storage;`local;`local;.qetl.mapped.asof_describe arg);{[arg;u] .qetl.mapped.tob_search arg}[arg]]}

/ The description of one as-of search, for the query log: the table, the keys it is searched by, the as-of column, the match, and how many probes.
/ Matched is the log line's own rows. Built only when a line will be written.
/ @param arg tob_at's argument
/ @return the form and the text, as a query's describe
/ @eg first .qetl.mapped.asof_describe `order`probes!(`sym`venue`source_time;([] sym:enlist `a; time:enlist 2026.09.17D10:00:00))  ->  `asof
.qetl.mapped.asof_describe:{[arg]
    o:.qetl.mapped.order_of arg`order;
    m:$[`match in key arg; key arg`match; `symbol$()];
    (`asof;"as-of search of market_data: keys ",(", " sv string -1_o),"; as-of column ",string[last o],"; match ",$[count m; ", " sv string m; "none"],"; probes ",string count arg`probes)}

/ Private: one partition as a search reads it (part): a missing column names its fix, any other error its partition (#3262).
/ @private
.qetl.mapped.search_part:{[sel;d]
    .[.qetl.mapped.part;(sel;d);{[d;cs;e] $[(`$e) in cs; '"mapped: the partition of ",string[d]," lacks the column ",e,", which the search reads - run `uqs data check --apply`";
            '"mapped: reading the partition of ",string[d]," failed: ",e]}[d;distinct value sel]]}

/ Private: the as-of search itself (tob_at logs it).
/ @private
.qetl.mapped.tob_search:{[arg]
    o:.qetl.mapped.order_of arg`order;
    if[3<>count o; '"mapped: tob_at reads books by an instrument, a venue and an as-of column, so the order must be three columns, not ",string count o];
    co:.qetl.mapped.roles;
    match:$[`match in key arg; arg`match; (`symbol$())!()];
    / the match speaks in the table's own column names; in here the three roles have theirs, and a condition is its pointer column
    rn:o!co;
    mk:`symbol$ {[rn;k] $[k in key rn; rn k; k]}[rn] each key match;
    cmatch:mk!value match;
    pcs:{`$string[x],"_rid"} each (key match) except o;
    sel:(co,`quoted,`bid`ask`clock`rid,pcs)!(o,(last o),`bid`ask`clock`rid,pcs);
    p:distinct arg`probes;
    empty:flip (co,`bid`ask`clock`rid`date)!(`symbol$();`symbol$();`timestamp$();`float$();`float$();`symbol$();`long$();`date$());
    if[0=count p; :.qetl.mapped.declared[o;.qetl.mapped.arrange[co;empty]]];
    skew:arg`skew;
    lo:(`date$arg`read_from)-skew;
    hi:(`date$max p`time)+skew;
    / `market_data, quoted: the coverage tool re-evaluates a function in its own namespace, where a bare name is not the global
    have:.qetl.mapped.dates[lo;hi];
    if[0=count have; :.qetl.mapped.declared[o;.qetl.mapped.arrange[co;empty]]];
    part:.qetl.mapped.search_part[sel];
    pairs:distinct raze {[part;co;syms;d] .qetl.mapped.keys_for[co;part d;syms]}[part;co;distinct p`sym] each have;
    if[not `all~arg`venues; pairs:select from pairs where venue in arg`venues];
    sp:exec venue by sym from pairs;
    f:update pid:i from ungroup update venue:sp sym from update source_time:time from p;
    if[0=count f; :.qetl.mapped.declared[o;.qetl.mapped.arrange[co;empty]]];
    / with a condition the search is bounded by the staleness: no row older than limit may be taken in place of a newer one that fails it
    if[count cmatch; f:update oldest:?[(source_time-arg`limit)>source_time; -0Wp; source_time-arg`limit] from f];
    dt:`date$f`time;
    one:{[part;co;cmatch;ck;f;d;rows] j:.qetl.mapped.asof_in[co;part d;f rows;`symbol$();cmatch;::;ck]; update date:d from select pid, quoted, bid, ask, clock, rid from j where not null quoted}[part;co;cmatch;$[`clock in key arg; arg`clock; `];f];
    near:raze {[one;dt;skew;d] one[d;where (abs dt-d)<=skew]}[one;dt;skew] each have;
    got:select last quoted, last bid, last ask, last clock, last rid, last date by pid from `pid`quoted`date xasc near;
    left:(exec pid from f) except exec pid from got;
    back:desc have;
    while[count[left] and count back;
        d:first back;
        back:1_back;
        rows:left where ((dt left)-d)>skew;
        if[count rows;
            m:one[d;rows];
            got,:select last quoted, last bid, last ask, last clock, last rid, last date by pid from m;
            left:left except exec pid from m]];
    / Partitions are by receipt date (.qetl.mapped.receipt_skew): a book stamped before midnight and stored the next day is in a
    / newer partition than a book stamped later. So a pid found in a partition is priced in the skew partitions before it too,
    / and the later stamp stands - bounded: one more asof of the found pids per such partition, never a scan.
    found:got;
    back:desc have;
    while[count back;
        d:first back;
        back:1_back;
        rows:exec pid from found where date>d, (date-d)<=skew;
        if[count rows;
            c:0!select last quoted, last bid, last ask, last clock, last rid, last date by pid from one[d;rows];
            g:0!got;
            c:select from c where quoted>(g`quoted) (g`pid)?pid;
            if[count c; got,:1!c]]];
    books:select distinct sym, venue, source_time:quoted, bid, ask, clock, rid, date from (f lj got) where not null quoted, quoted>=arg`read_from;
    .qetl.mapped.declared[o;.qetl.mapped.arrange[co;books]]}

/ The latest top of book of every (sym; venue) strictly before an instant, with its market: what a job that
/ restarts needs to know of the market as it stood at the close of the previous day, without reading the market.
/ .
/ Run in the process that maps market_data, like tob_at. The partitions are walked newest first from the one holding `before`, each by a
/ DATE-ONLY select (every column stays memory-mapped), the (sym; venue) runs found by galloping and priced by `asof` at the instant: a few
/ elements per run, never a scan of a day. A (sym; venue) already found in a newer partition is not looked for in an older one, except in one
/ within .qetl.mapped.receipt_skew days of it - a book stamped before midnight and stored the next day sits in a newer partition than a
/ later-stamped one - so the walk back over a weekend or a holiday reads only what is still missing, down to `read_from`.
/ .
/ The latest BOOK is returned, one-sided or not - or, with `two_sided`, the latest quoted on both sides (one read of the stored pointer per run).
/ A partition older than the pointer is read without it, and gives its latest book only where that quotes both: it costs its own answer alone.
/ @param arg a dictionary: order (market_data's declared sort, three columns), before (the exclusive instant), read_from (the oldest source_time a book may have), and optionally two_sided (1b)
/ @return table sym, venue, market, source_time, bid, ask, clock, time (the plant's stamp, which orders books of one source_time): one row per (sym; venue) that has a book in range - under the order's own names for the first, second and last
/ @eg count .qetl.mapped.last_tops[`order`before`read_from!(`sym`venue`source_time;2026.09.17D00:00:00;2026.09.10D00:00:00)]
.qetl.mapped.last_tops:{[arg]
    o:.qetl.mapped.order_of arg`order;
    if[3<>count o; '"mapped: last_tops reads books by an instrument, a venue and an as-of column, so the order must be three columns, not ",string count o];
    co:.qetl.mapped.roles; before:arg`before;
    empty:0#([] sym:`symbol$(); venue:`symbol$(); market:`symbol$(); source_time:`timestamp$(); bid:`float$(); ask:`float$(); clock:`symbol$(); time:`timestamp$());
    sel:(co,own)!o,own:`market`bid`ask`clock`time;
    both:$[`two_sided in key arg; arg`two_sided; 0b];
    / `market_data, quoted: as in tob_at, a bare name is not the global under the coverage tool
    have:desc .qetl.mapped.dates[`date$arg`read_from;`date$before];
    got:update fd:`date$() from empty;
    while[count have;
        d:first have; have:1_have;
        part:$[both; @[.qetl.mapped.search_part[sel,(1#`two_sided_rid)!1#`two_sided_rid];d;{[e] ()}]; ()];
        if[not pointed:98h=type part; part:.qetl.mapped.search_part[sel;d]];
        r:.qetl.mapped.runs[co;part;`];
        if[count r;
            r:update market:`symbol$.qetl.mapped.plain (part`market) lo from r;
            / the (sym; venue) pairs a newer partition has not answered, and those it answered from a date within the receipt skew of
            / this one: a book stamped before midnight and stored the next day is in a newer partition than a later-stamped one
            gk:(got`sym),'(got`venue);
            k:(r`sym),'(r`venue);
            known:k in gk;
            recent:known and ((got[`fd] gk?k)-d)<=.qetl.mapped.receipt_skew;
            r:r where (not known) or recent;
            if[count r;
                j:.qetl.mapped.asof_where[co;part;select sym, venue, source_time:before-1, oldest:arg`read_from from r;enlist `time;$[pointed; (1#`two_sided)!1#1b; (`symbol$())!()]];
                if[both and not pointed; j:select from j where not null bid, not null ask];
                j:select sym, venue, source_time:quoted, bid, ask, clock, time from j where not null quoted, quoted>=arg`read_from;
                new:select sym, venue, market, source_time, bid, ask, clock, time, fd:d from (j lj `sym`venue xkey select sym, venue, market from r);
                / the later stamp stands; at the same stamp, the newer partition's
                got:0!select last market, last source_time, last bid, last ask, last clock, last time, max fd by sym, venue from `source_time xasc new,got]]];
    (o 0;o 1;`market;o 2;`bid;`ask;`clock;`time) xcol delete fd from got}

/ The newest source_time among the books of one market in the newest partition of the global `market_data` that holds any, read from the END
/ of each (sym; venue) run - the run is ascending, so its last row is its newest - and the market from the run's first. No where clause, no
/ scan of a column: a few elements per run.
/ .
/ Partitions are walked newest first and the walk stops at the first holding the market: the newest day can hold only
/ another market's books (a Saturday holds crypto alone), and reading it alone answered -0Wp for FX (#2571).
/ Run in the process that maps market_data, like tob_at.
/ .
/ CAPPED BY THE RECEIPT DATE (#3342 TIME3-4). What the hooks ask is how far the books are COMPLETE, and partitions are by receipt date: a
/ venue's book stamped 23:59:59.7 and received after midnight is in the next date's partition, still in the RDB. The answer is no later than
/ `.qetl.mapped.held_cap` of the newest partition holding any book.
/ @param arg a dictionary: order (market_data's declared sort, three columns), market (a symbol, or ` for every market)
/ @return the newest source_time, capped by the newest partition's held_cap; -0Wp when no partition holds the market
/ @eg .qetl.mapped.newest[`order`market!(`sym`venue`source_time;`crypto)]
.qetl.mapped.newest:{[arg]
    o:.qetl.mapped.order_of arg`order;
    if[3<>count o; '"mapped: newest reads books by an instrument, a venue and an as-of column, so the order must be three columns, not ",string count o];
    ds:desc .qetl.mapped.dates[0Nd;0Wd];
    if[0=count ds; :-0Wp];
    cap:.qetl.mapped.held_cap first ds;
    n:-0Wp;
    while[(n=-0Wp) and count ds; n:.qetl.mapped.newest_on[o;arg`market;first ds]; ds:1_ds];
    $[n=-0Wp; n; n&cap]}

/ How many days after its source date a row can be stored. Partitions are by the plant's receipt date (#3197), and the
/ readers read this many days either side of a window's dates (.qetl.reference.skew, a source's date_skew).
.qetl.mapped.receipt_skew:1

/ The instant before which a date-partitioned table is complete, given the newest date partition that holds a row (#3342 TIME3-4). A row not
/ yet held is in a later partition, so it was received on day+1 or after, and its source stamp is on day+1-receipt_skew or after: everything
/ stamped before that midnight is held. The newest stamp held is NOT such a bound: with venues' receipt latencies different, a row stamped
/ before it can still be in the RDB.
/ @param day the newest date partition holding a row of the table
/ @return the exclusive instant through which every row is held
/ @eg .qetl.mapped.held_cap 2026.12.05  ->  2026.12.05D00:00:00.000000000
.qetl.mapped.held_cap:{[day] `timestamp$day+1-.qetl.mapped.receipt_skew}

/ The newest value of a time column in a date-partitioned table, walking the partitions newest first and stopping at the first that holds a
/ row: the newest partition can be empty (a day's directory made, nothing landed), and answering -0Wp from it alone would say nothing is
/ complete (#2571). Reads with a functional select, one partition at a time - KDB-X refuses `exec` on a partitioned table with 'nyi, and a
/ select over the whole table would scan every partition.
/ .
/ For a table with no declared book order (executions, trades) - market_data's own newest is `.qetl.mapped.newest`.
/ Run in the process that maps the table. Capped like `.qetl.mapped.newest`: what is asked is how far the table is
/ complete, and a row stamped before the newest can still be in the next date's partition (#3342 TIME3-4).
/ @param tbl the partitioned table's name, a symbol
/ @param col the timestamp column to take the newest of, a symbol
/ @return the newest value, capped by .qetl.mapped.held_cap of the newest partition holding a row; -0Wp when none does
/ @eg .qetl.mapped.newest_stamp[`executions;`source_time]
.qetl.mapped.newest_stamp:{[tbl;col] .qetl.mapped.newest_stamp_where[tbl;col;()]}

/ newest_stamp over the rows that meet some conditions: the newest stamp of one market's executions, when the table holds every
/ market's (#3147). A partition holding rows but none that meet the conditions is passed over like an empty one. Not for
/ market_data, whose where must stay the date alone (the header): its newest is `.qetl.mapped.newest`.
/ Run in the process that maps the table.
/ @param tbl the partitioned table's name, a symbol
/ @param col the timestamp column to take the newest of, a symbol
/ @param conditions a list of functional where conditions on the table's own columns, () for none
/ @return the newest value among the rows that meet the conditions, capped by .qetl.mapped.held_cap of the newest partition
/ holding ANY row (another venue's row there proves that day's receipts are in); -0Wp when no partition holds one
/ @eg .qetl.mapped.newest_stamp_where[`market_data;`source_time;enlist (=;`sym;enlist `X)]  ->  throws
.qetl.mapped.newest_stamp_where:{[tbl;col;conditions]
    if[(tbl~`market_data) and 0<count conditions; '"mapped: newest_stamp_where would select market_data with a where beyond the date - use .qetl.mapped.newest"];
    ds:desc exec date from .qetl.query.local[`storage;{[t] ?[t;();1b;enlist[`date]!enlist `date]};enlist tbl];
    if[0=count ds; :-0Wp];
    cap:.qetl.mapped.held_cap first ds;
    n:-0Wp;
    while[(n=-0Wp) and count ds;
        r:.qetl.query.local[`storage;{[t;c;w;d] ?[t;(enlist (=;`date;d)),w;0b;enlist[`m]!enlist (max;c)]};(tbl;col;conditions;first ds)];
        if[not null m:first r`m; n:m];
        ds:1_ds];
    $[n=-0Wp; n; n&cap]}

/ Private: newest's read of one partition, -0Wp when it holds no book of the market.
/ @private
.qetl.mapped.newest_on:{[o;mkt;d]
    co:.qetl.mapped.roles;
    sel:$[null mkt; co!o; (co,`market)!o,`market];
    t:.qetl.mapped.part[sel;d];
    r:.qetl.mapped.runs[co;t;`];
    if[0=count r; :-0Wp];
    if[not null mkt; r:r where (.qetl.mapped.plain (t`market) r`lo)=mkt];
    $[count r; max .qetl.mapped.plain (t`source_time) (r`hi)-1; -0Wp]}

/ The instants a markout asks the market about, one per (sym; time): for each execution, each of its legs at the execution's own instant and
/ at every horizon from it. The ONLY thing a twin's source needs to know about scoring to read the books that answer it; the core asks for
/ exactly these (sym; instant) pairs and no others.
/ @param legs the market_data syms each execution is priced from, a symbol list per execution
/ @param t0 each execution's instant
/ @param horizons the spec's horizons, signed timespans
/ @return table sym, time, distinct
/ @eg .qetl.mapped.probes[enlist `EURUSD`USDJPY;enlist 2026.09.17D10:00:00;enlist 0D00:00:10]`time  ->  2026.09.17D10:00:00 2026.09.17D10:00:10 2026.09.17D10:00:00 2026.09.17D10:00:10
.qetl.mapped.probes:{[legs;t0;horizons]
    per:ungroup ([] sym:legs; t0:t0);
    if[0=count per; :([] sym:`symbol$(); time:`timestamp$())];
    steps:(enlist 0D),horizons;
    distinct ungroup `sym`time#update time:{[t;h] t+\:h}[t0;steps] from per}

/ Refuse a spec whose reference the twin's probes cannot price (#3147). The twin reads, for each probe, the latest top of
/ book at or before the instant and nothing else (probes, read_books): a variant that shifts the instant (offset), that may
/ pass over the latest book for an older one meeting a condition (match), whose transform reads a column the read does not
/ return, or whose combine reads ladders, would find its books absent, score every row unavailable, and replace the live
/ job's priced rows under the same key. A reference policy chooses such a variant per instant, so it is refused too. Every
/ other variant - any venue set, any staleness, a plain combine over the flat top - is priced exactly as the live job prices it.
/ @param who the source refusing, for the message
/ @param spec the job's spec; a spec without `reference uses .qetl.reference.default
/ @return spec
/ @throws error naming the reference and what about it the twin cannot read
/ @eg (.qetl.mapped.require_probed_reference[`eg;enlist[`reference]!enlist `best_top])`reference  ->  `best_top
.qetl.mapped.require_probed_reference:{[who;spec]
    rf:$[`reference in key spec; spec`reference; .qetl.reference.default];
    pre:string[who],": the HDB twin reads the latest top of book at each instant it probes, so it cannot price reference ",string[rf]," - ";
    if[.qetl.reference.policy.is rf; '(pre,"a reference policy chooses its variant per instant")];
    d:.qetl.reference.def rf;
    if[0D<d`offset; '(pre,"its offset of ",string[d`offset]," reads a book from before the instant")];
    if[count d`match; '(pre,"its match on ",(", " sv string key d`match)," may take an older book than the latest")];
    if[count bad:(d`needs) except .qetl.mapped.columns; '(pre,"its transform reads ",(", " sv string bad),", which the twin does not read")];
    if[(d`combine) in key .qetl.reference.ladder_combines; '(pre,"its combine reads the ladders")];
    spec}

/ The books a window's probes are priced against, read where the market is mapped (the HDB, over `h`) by tob_at, and returned as the
/ top-of-book table the core takes: sym, venue, source_time, bid, ask and clock, arranged. rid and date, which tob_at also returns, stay
/ behind: a markout reads no depth.
/ @param h the handle to the process that maps market_data
/ @param probes table sym, time (probes)
/ @param read_from the oldest source_time a book may have
/ @param skew days either side of a time's date its books may be stored
/ @param venues `all, or the sources that count
/ @return the top-of-book table, memory proportional to the probes
/ @eg count .qetl.mapped.read_books[{value x};0#([] sym:`symbol$(); time:`timestamp$());2026.09.17D00:00:00;1;`all]  ->  0
.qetl.mapped.read_books:{[h;probes;read_from;skew;venues]
    .qetl.mapped.read_books_where[h;probes;read_from;skew;venues;(`symbol$())!();0D;`]}

/ read_books, where a book counts only if it meets a match: for each probe and venue, the latest book at or before the probe that passes a
/ declared condition (tob_at's `match`), no older than `limit` before the probe. A venue whose latest book fails the condition (a withdrawn
/ side) is read through its last book that passes, as a live buffer that keeps only the books it can use answers it.
/ @param h the handle to the process that maps market_data
/ @param probes table sym, time (probes)
/ @param read_from the oldest source_time a book may have
/ @param skew days either side of a time's date its books may be stored
/ @param venues `all, or the sources that count
/ @param match a declared condition -> 1b, or an empty dictionary for the latest book whatever it holds
/ @param limit how far before its probe a book that meets the match may be (ignored without a match)
/ @param clock the clock a book that meets the match must be on, or ` for any (ignored without a match)
/ @return the top-of-book table, memory proportional to the probes
/ @eg count .qetl.mapped.read_books_where[{value x};0#([] sym:`symbol$(); time:`timestamp$());2026.09.17D00:00:00;1;`all;enlist[`two_sided]!enlist 1b;0D00:00:05;`venue]  ->  0
.qetl.mapped.read_books_where:{[h;probes;read_from;skew;venues;match;limit;clock]
    arg:`order`probes`read_from`skew`venues!(.qetl.mapped.order_of `market_data;probes;read_from;skew;venues);
    if[count match; arg:arg,`match`limit`clock!(match;limit;clock)];
    b:.qetl.source.ipc_call[h;{[a] .qetl.mapped.tob_at a};enlist arg];
    .qetl.mapped.columns#b}
