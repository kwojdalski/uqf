/ sort_lib.q - what a declared sort rule means for a stored partition, and the
/ migration that brings an older one to it (#2288).
/ .
/ Loaded by two scripts and run by neither:
/   hdb/sort_order.q       the DRY report `uqs data check` prints: which partitions
/                          are not in their declared order, with their attribute
/   hdb/fill.q             the migration (`uqs data check --apply`, after asking)
/ .
/ THE RULE. A table that declares a sort rule (src/etl/plant_tables.q `sorting`) is stored
/ sorted by its sort columns, with the declared attribute on each. market_data is sorted by
/ sym, source, source_time with p# on sym, so an as-of join keyed on those three
/ binary-searches the memory-mapped columns instead of copying them. A table that declares a
/ row-number column (`row_ids`) also holds each row's position in that order. This file reads
/ those two declarations from the plant itself: there is no second list of tables here.
/ .
/ SORTING IS A REWRITE, so it is done like every other rewrite of a live partition
/ (io_hdb_staging.q, #2184): on a copy in the staging area beside the root, swapped in with two
/ renames, holding the root's write lock. A kill leaves the old partition or the new one.
/ Never xasc in place: it rewrites one column file at a time, and a kill part way leaves some
/ columns permuted and the rest not, which no length check detects.
/ .
/ WHAT IT COSTS. The sort key columns of ONE partition are read whole to work out the order,
/ then each column is rewritten in that order, so the memory it needs is a partition's three
/ key columns and the permutation - not its ladders. A partition already in order, with its
/ row numbers right, is not touched.

/ The rows of a ladder column read at a time when the flat top of book is derived.
top_chunk:1000000

/ Load what the migration needs of src/etl: the plant's declarations (sort rules, row-number
/ columns) and the HDB writer's staging and swap. Idempotent. Each file is loaded through the
/ caller's load_file (fill.q's, sort_order.q's), which takes a path holding a space (#3392).
/ @param etl the src/etl directory, as a string ending in "/"
load_etl:{[etl]
    if[`order_partition in key `.qetl.io; :(::)];
    needed:etl,/:("core/status.q";"core/backfill_state.q";"core/log.q";"core/io_hdb.q";"core/io_hdb_staging.q";"core/io_hdb_claims.q";"core/mapped_books.q";"core/mapped_pointers.q";"plant_registry.q";"plant_tables.q");
    if[any ()~/:key each hsym each `$needed; '"hdb_sort_lib: no src/etl at ",etl];
    load_file each needed;}

/ The declared sort rules: table -> sort column -> attribute (` for none), for every table that
/ declares one.
/ @return a dictionary of table to a column-to-attribute dictionary
sort_rules:{[]
    t:.qetl.plant.sort_rules;
    tabs:distinct exec table from t;
    tabs!{[t;tb] exec column!att from t where table=tb}[t] each tabs}

/ A column of a table directory, enumerations decoded to symbols.
/ @param dir the table directory
/ @param c the column
/ @return the column's values
decoded_col:{[dir;c] v:get ` sv dir,c; $[type[v] within 20 76h; value v; v]}

/ Does a table directory number its rows right: its row-number column, where the table has one,
/ holds each row's position? Read a chunk at a time.
/ @param dir a table directory that holds a `.d`
/ @param tbl the table
/ @return the empty string when it does or has no such column, else why not
row_ids_reason:{[dir;tbl]
    if[not tbl in key .qetl.plant.row_ids; :""];
    col:.qetl.plant.row_ids tbl;
    have:get ` sv dir,`.d;
    if[not col in have; :""];
    ids:get ` sv dir,col;
    n:count ids;
    starts:top_chunk*til ceiling n%top_chunk;
    ok:all {[ids;n;s] i:s+til top_chunk&n-s; all i=ids i}[ids;n] each starts;
    if[not ok; :string[col]," does not hold each row's position"];
    / the pointer columns of the table's declared conditions (#3000) lie on the same order
    .qetl.mapped.pointers.reason[dir;tbl]}

/ Is the table directory in the order its rule declares, with each column's attribute and its
/ row numbers right? A rule naming a column the partition lacks is not judged.
/ @param dir a table directory that holds a `.d`
/ @param tbl the table
/ @param rule sort column -> attribute, in sort order
/ @return the empty string when it is, else why not
unsorted_reason:{[dir;tbl;rule]
    have:get ` sv dir,`.d;
    if[not all (key rule) in have; :""];
    n:count get ` sv dir,first key rule;
    / nothing to put in order, no attribute worth having: an empty table (the filler writes one into a
    / partition that lacks it) or a single row
    if[n<2; :""];
    kt:flip (key rule)!decoded_col[dir] each key rule;
    / the order is judged on the values: the attribute alone cannot tell sorted from grouped
    if[not (til n)~iasc kt; :"not sorted by ",", " sv string key rule];
    atts:(where not null rule)#rule;
    / an attribute the engine drops from a column file cannot be judged by (io_manager's attr_unkept)
    atts:(key[atts] where not {[f;a] .qetl.io.attr_unkept[f;a]}'[` sv/:dir,/:key atts;value atts])#atts;
    found:attr each get each ` sv/:dir,/:key atts;
    lacks:key[atts] where not (value atts)=found;
    if[count lacks; :"no ",", " sv {string[y],"# on ",string x}'[lacks;atts lacks]];
    row_ids_reason[dir;tbl]}

/ Past this many rows a partition's source_time order is judged on sampled neighbouring pairs, not all of them: reading
/ every row to prove an order is the scan the declared sort exists to avoid (the bound .qetl.mapped uses, restated here
/ because this script loads none of src/etl/core).
stamp_full_rows:1000000

/ How many neighbouring pairs are sampled in a partition past stamp_full_rows.
stamp_sample_pairs:4096

/ How `source_time` runs within each (sym, venue) of a table sorted sym, venue, time (#3006): the order the declaration gives is
/ by plant `time`, and whether the venue's own stamp ascends in it too is a property of the feed, so it is MEASURED. A pair of
/ neighbouring rows is judged when both are in the same (sym, venue) run; a pair with a null source_time (Binance's depth
/ stream has none) is counted apart and never judged. Pairs are read by index, so a mapped column pays only those pages.
/ @param sym the sym column (an enumeration is compared as it is)
/ @param venue the venue column
/ @param st the source_time column
/ @return a dictionary: rows, pairs (neighbours in one run), checked (pairs with both stamps), null_pairs (pairs with a null stamp, not judged), backwards (checked pairs that go backwards)
/ For example, sym `a`a`a`b, venue `x`x`x`x and source_time 2, 1, 3, 0 seconds give 1 backwards pair; this script is loaded
/ only by sort_order.q and fill.q, never by the examples run, so python/uqs/tests/test_data_check_crypto_book_order.py holds it.
stamp_order:{[sym;venue;st]
    n:count sym;
    / dealt, not drawn: drawing with replacement judged some pairs twice and fewer than stamp_sample_pairs in all (GH2-2)
    ix:$[n<=stamp_full_rows+1; til 0|n-1; asc neg[stamp_sample_pairs]?n-1];
    if[0=count ix; :`rows`pairs`checked`null_pairs`backwards!(n;0;0;0;0)];
    same:((sym ix)=sym ix+1)&(venue ix)=venue ix+1;
    a:st ix;
    b:st ix+1;
    gap:same&(null a)|null b;
    judged:same&not gap;
    `rows`pairs`checked`null_pairs`backwards!(n;sum same;sum judged;sum gap;sum judged&b<a)}

/ The stamp order of one table directory of a table sorted sym, venue, time, or an empty dictionary where the rule or the
/ columns are not those.
/ @param dir the table directory
/ @param rule sort column -> attribute, in sort order
/ @return stamp_order's dictionary, or () when this table has no (sym, venue) runs with a source_time
stamp_report:{[dir;rule]
    if[not (key rule)~`sym`venue`time; :()];
    have:get ` sv dir,`.d;
    if[not all `sym`venue`source_time in have; :()];
    stamp_order[get ` sv dir,`sym; get ` sv dir,`venue; get ` sv dir,`source_time]}

/ One row's flat top-of-book side: the first level when it is a price someone could deal at,
/ else null. The rule of .qf.mkt.top_sides / .qf.mkt.level_ok, restated here because this
/ script loads none of the library: a price and its size both positive and finite.
/ @param px a ladder of prices, best first
/ @param sz the ladder of sizes
/ @return a float
top_side:{[px;sz]
    if[0=count px; :0n];
    f:"f"$first px;
    s:"f"$first sz;
    $[(0<f)&(0w>f)&(0<s)&0w>s; f; 0n]}

/ The flat level-0 side of every row of a partition, from its stored ladders, a chunk of
/ rows at a time so the ladders stay mapped.
/ @param dir the table directory
/ @param px_col the price ladder column, e.g. `bid_prices
/ @param sz_col the size ladder column
/ @return a float per row
derived_side:{[dir;px_col;sz_col]
    px:get ` sv dir,px_col;
    sz:get ` sv dir,sz_col;
    n:count px;
    starts:top_chunk*til ceiling n%top_chunk;
    "f"$raze {[px;sz;n;s] i:s+til top_chunk&n-s; top_side'[px i;sz i]}[px;sz;n] each starts}

/ The segments of a segmented HDB (par.txt) that hold a table's partition for a date, other than the one .Q.par names.
/ q maps a partition from whichever segment holds it, but the staged rewrite (io_hdb's swap) writes only where .Q.par
/ puts it (GH2-1). A relative segment is read against the root, as q reads it.
/ @param root the HDB root, a file symbol
/ @param dt the partition's date
/ @param table_name the table
/ @return the table directories found, as file symbols; empty for an HDB with no par.txt
segment_copies:{[root;dt;table_name]
    pt:` sv root,`par.txt;
    if[()~key pt; :`$()];
    segs:{[root;s] hsym `$$["/"=first s; s; (1_string root),"/",s]}[root] each l where 0<count each l:read0 pt;
    dirs:{[dt;t;s] ` sv s,(`$string dt),t}[dt;table_name] each segs;
    (dirs where {not ()~key ` sv x,`.d} each dirs) except .Q.par[root;dt;table_name]}

/ Bring one partition of a table to its declared order, attributes and row numbers, swapped in
/ whole. Needs src/etl loaded (load_etl): the staging area and the swap are io_hdb's own, so a
/ kill is recovered by the same sweep. A partition already as declared is left alone.
/ @param root the HDB root, a file symbol
/ @param dt the partition's date
/ @param table_name the table
/ @param rule sort column -> attribute
/ @return 1b when it rewrote the partition, 0b when it was already as declared
sort_partition:{[root;dt;table_name;rule] in_root[root;sort_partition_here;(root;dt;table_name;rule)]}

/ Run f on args with the process in the HDB root, then back where it was. A relative par.txt segment is
/ resolved by KDB-X's .Q.par against the working directory, by PeachQ's against the root: standing in the
/ root makes both name the partition the root's own par.txt does.
/ @param root the HDB root, a file symbol
/ @param f the function
/ @param args its arguments
/ @return f's result; an error from f is signalled after the directory is restored
in_root:{[root;f;args]
    back:first system "cd";
    system "cd ",1_string root;
    r:.[f;args;{[b;e] system "cd ",b; 'e}[back]];
    system "cd ",back;
    r}

/ sort_partition, run from the HDB root.
/ @private
sort_partition_here:{[root;dt;table_name;rule]
    / a whitespace-only par.txt line is a segment .Q.par resolves to the root itself, where a partition would be swapped in
    if[not ()~key pt:` sv root,`par.txt;
        if[any (0<count each l) and 0=count each trim l:read0 pt;
            '"sort: ",(1_string pt)," holds a blank line, which .Q.par reads as the HDB root - remove it"]];
    dir:.Q.par[root;dt;table_name];
    if[()~key ` sv dir,`.d;
        if[count elsewhere:segment_copies[root;dt;table_name];
            / the paths last: KDB-X cuts an error at 254 characters
            '"sort: ",string[table_name]," ",string[dt]," is not where .Q.par puts it, and the staged rewrite swaps in only there - move ",
             (", " sv 1_'string elsewhere)," to ",1_string dir];
        :0b];
    / enumerated columns are read against the HDB's own sym file
    `sym set get ` sv root,`sym;
    why:unsorted_reason[dir;table_name;rule];
    if[0=count why; :0b];
    resort:why like "not sorted*";
    if[`disturbed=.qetl.io.locked[root;.qetl.io.undisturbed;(root;dt;table_name;{[rule;resort;root;dt;table_name]
        base:.qetl.io.stage_copy[root;dt;table_name];
        part:hsym `$base,"/";
        / the order is worked out on the staged copy and every column rewritten in it; a partition that is
        / in order only has its row numbers rewritten. Attributes ride along with the rewrite.
        $[resort; .qetl.io.order_partition[part;rule;table_name]; [.qetl.io.sort_and_attribute[part;rule]; .qetl.io.assign_row_ids[part;table_name]]];
        / a sort that dropped a row would be swapped in as the partition
        want:count get ` sv .Q.par[root;dt;table_name],first key rule;
        got:count get hsym `$base,"/",string first key rule;
        if[want<>got; '"sort of ",string[table_name]," ",string[dt]," changed its row count"];
        1b}[rule;resort])];
        '"sort: ",string[table_name]," ",string[dt]," was not sorted: another process kept writing to it - it is as that process left it; stop it, then sort again"];
    1b}
