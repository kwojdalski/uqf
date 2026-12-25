/ torq_compress.q - a thin uqf wrapper over TorQ's own HDB compression, `.cmp` (#2146).
/ .
/ REUSE DECISION. uqf does not implement compression. TorQ's .cmp
/ (lib/torq/code/common/compress.q, run by its `compression` process) already
/ reads the age-based per-table, per-column compressionconfig.csv with defaults,
/ walks partitioned, splayed and par.txt HDBs, leaves .d, *.q, *.k and the
/ hash files alone, compresses each file to <file>_kdbtempzip with -19!, checks
/ `get` of the two for equality before renaming, moves a nested column's #
/ files, skips what is already in the target state, decompresses with algo 0
/ and keeps .cmp.statstab. All of that runs here unchanged; nothing in
/ lib/torq is edited and .cmp's checkcsv limits (algos 0 to 3, block sizes 12
/ to 19) stand. Its sibling in KX's whitepaper (https://code.kx.com/q/wp/compress/),
/ simongarland/compress, was investigated and cannot be vendored: it carries no licence.
/ .
/ WHAT THIS ADDS, and only this:
/ .
/   plan    .cmp.showcomp's table, with each file's current state and the action
/           TorQ would take on it (compress, decompress or skip). Read-only.
/   apply   .cmp.compressmaxage, then a check TorQ does not make. TorQ LOGS a file
/           whose read-back did not match and keeps the original; it neither
/           raises nor says so in a return value, so a run that failed looked
/           the same as one that worked. apply reads -21! on every file it
/           planned to change, and on its # hash files, and refuses with a named
/           error listing each one that is not in its target state.
/   run     apply, then TorQ's HDB reload (.qtorq.reload_hdb, which already
/           exists in torq_pipeline.q: the (`reload;date) message to every hdb
/           found through .servers) only if something changed.
/   report  what the HDB holds now, per table and column: the algorithm, block
/           size and ratio -21! reads, the largest uncompressed partitions, and
/           the partitions that are not sorted, or lack the attribute, that
/           TorQ's sort.csv declares (the order and attribute the wdb gives a
/           partition at end of day; KX's whitepaper measures sorted data
/           compressing 669x against 10x unsorted). It walks the HDB with
/           .cmp.hdbstructure, as plan does. Reads only: it never sorts.
/ .
/ WHAT STAYS TORQ'S, and is worth knowing: .cmp swaps file by file as each one
/ verifies, so a refused run may have converted some files before the one that
/ failed. Every file is valid at every moment (same values), and a second run
/ continues from where this stopped. A file already compressed with another
/ algorithm is skipped, not recompressed; to change algorithm, decompress (algo
/ 0) and compress again. TorQ ages partitions from today's date (.z.D), so plan
/ takes no as-of.
/ .
/ WHERE IT RUNS. .cmp lives in the process TorQ's compression.q starts (or any
/ process that loads common/compress.q); this file is loaded after it there, as
/ torq_pipeline.q is loaded after TorQ's own code, and needs .cmp,
/ .lg and (for run) .qtorq.reload_hdb. Nothing under src/ calls it. The conf is the
/ one .cmp.inputcsv names; #2152 generates it.

\d .

/ Private: refuse to run where TorQ's compression code is not loaded.
/ @private
.qtorq.compress.require_cmp:{[]
    if[not all `showcomp`compressmaxage in key `.cmp;
        '"qtorq.compress: TorQ's .cmp is not loaded - load lib/torq/code/common/compress.q (TorQ's compression process does) first"]}

/ Private: a file's bytes on disk, its nested column's hash files included - the compressed length when compressed.
/ @private
.qtorq.compress.disk_bytes:{[f] (.qtorq.compress.file_state f)`bytes}

/ Private: is a file compressed, as -21! says.
/ @private
.qtorq.compress.is_compressed:{[f] 0<count -21!f}

/ Private: would .cmp destroy this uncompressed column? It renames the compressed file over the original and then moves
/ the hash file (col#), but only for a mapped nested column of type 77h (.cmp.hashfilecheck). KDB-X writes no other;
/ the plain ones PeachQ writes of one simple type - strings, float ladders - are 77h plus that type, on either q. There
/ the new file was left beside the old hash file, and nothing reads the pair. A flat column is swapped whole, whatever
/ hash file an earlier nested one of its name left behind.
/ @private
.qtorq.compress.strands:{[f] $[()~key `$string[f],"#"; 0b; @[{[f] type get f};f;77h] within 78 97h]}

/ Private: a plan's rows, each with what is to be done to its file: compress, decompress, or skip where it is in its
/ target state already or .cmp would destroy it (strands).
/ @private
.qtorq.compress.with_action:{[p]
    p:update action:?[calgo=0; ?[compressed;`decompress;`skip]; ?[compressed;`skip;`compress]] from p;
    / files first: a hash file is looked for, and a type read, only where a file is to be compressed
    bad:f where .qtorq.compress.strands each f:exec fullpath from p where action=`compress;
    update action:`skip from p where fullpath in bad}

/ The rows of a plan left uncompressed although the config compresses them, because .cmp would destroy the
/ column: a nested one of one simple type that PeachQ wrote. `uqs data compress --offline` does such a column.
/ @param p rows of a plan (.qtorq.compress.plan)
/ @return those rows
/ @eg count .qtorq.compress.kept ([] action:`skip`compress; calgo:2 2i; compressed:10b)  ->  0
.qtorq.compress.kept:{[p] select from p where action=`skip, calgo>0, not compressed}

/ What TorQ's age-based config would do to every file under an HDB, as data. Reads
/ directory listings and file headers and writes nothing (.cmp.showcomp's own
/ side effect is loading the csv into .cmp.compressioncsv).
/ @param hdb the HDB root, a file symbol
/ @param conf the compression config, a file symbol or string path (.cmp.inputcsv's file)
/ @param maxage the oldest partition to consider, in days (0W for all)
/ @return table fullpath, table, partition, column, age, calgo, cblocksize, clevel,
/   compressage, currentsize (all from .cmp.showcomp), plus compressed (the file's state
/   now) and action: compress, decompress, or skip where it is already in the target state,
/   or (.qtorq.compress.kept) where .cmp would destroy the column
/ @throws error when .cmp is not loaded, or its checkcsv refuses the config
/ @eg .qtorq.compress.plan[`:/data/hdb;`:/data/config/compressionconfig.csv;365]
.qtorq.compress.plan:{[hdb;conf;maxage]
    .qtorq.compress.require_cmp[];
    t:.cmp.showcomp[hdb;conf;maxage];
    / Nothing old enough, or a config that holds every table out of the age pass (a
    / `write table, #2151): the ?[] below is 'type on zero rows, so the answer is
    / given with its two columns typed.
    if[0=count t; :update compressed:`boolean$(), action:`symbol$() from t];
    t:update compressed:.qtorq.compress.is_compressed each fullpath from t;
    .qtorq.compress.with_action t}

/ Private: the hash files (col#, col##) a column has, as a list of file symbols.
/ @private
.qtorq.compress.companions:{[f]
    c:`$string[f],/:("#";"##");
    c where not ()~/:key each c}

/ The rows of a nested column digests reads at a time.
.qtorq.compress.digest_rows:10000

/ Private: an md5 of the values of each run of digest_rows rows of a nested column, and its row count: what
/ apply_plan holds to check .cmp left the column as it was. Empty for a column with no hash files. Of the values,
/ not the hash file's bytes: -19! lays that file out anew where rows shared one copy of a string, and the same
/ values then read as a corruption. A few rows at a time, and a digest of each: neither a whole column nor
/ a plan's worth of them is held (GH2-14). A column that cannot be read has the error for its digest, with a
/ guid of its own, so it equals nothing.
/ @private
.qtorq.compress.digests:{[f]
    if[0=count .qtorq.compress.companions f; :()];
    @[{[f] v:get f; n:.qtorq.compress.digest_rows; k:count v;
        / indexed, not `sublist`: PeachQ's reads a mapped column from its start for every run
        enlist[k],{[v;n;k;i] md5 "c"$-8!v i+til n&k-i}[v;n;k] each n*til ceiling k%n};f;{[e] (e;first 1?0Ng)}]}

/ Bring an HDB to the state TorQ's config asks for, with TorQ's own code, then check what
/ TorQ only logs. Files already in their target state are not touched. Nothing is
/ called when there is nothing to change.
/ @param hdb the HDB root, a file symbol
/ @param conf the compression config, a file symbol or string path
/ @param maxage the oldest partition to consider, in days (0W for all)
/ @return table fullpath, table, partition, column, action, bytes_before, bytes_after - one row
/   per file changed; empty when the HDB was already as configured
/ @throws "qtorq.compress: n file(s) were not brought to their target state ..." listing them,
/   with each such original kept by TorQ; also what .cmp throws
/ @eg .qtorq.compress.apply[`:/data/hdb;`:/data/config/compressionconfig.csv;365]
.qtorq.compress.apply:{[hdb;conf;maxage] .qtorq.compress.apply_plan .qtorq.compress.plan[hdb;conf;maxage]}

/ apply, over a plan the caller chose rows of: TorQ's .cmp.compressfromtable - the
/ function .cmp.compressmaxage hands .cmp.showcomp's table to - over the rows that change,
/ then the same read-back check. So a run can be narrowed to some partitions or tables,
/ or given another algorithm, by filtering or updating the plan's rows (`uqs data
/ compress --date`, #2147): .cmp compresses, verifies and swaps exactly as it would.
/ @param p rows of a plan (.qtorq.compress.plan), in its columns; `action` is recomputed
/   from calgo and the file's state, so a row whose calgo was changed is planned anew
/ @return what apply returns
/ @throws what apply throws
/ @eg .qtorq.compress.apply_plan select from .qtorq.compress.plan[`:/data/hdb;`:/data/config/compressionconfig.csv;0W] where partition=2026.11.02
.qtorq.compress.apply_plan:{[p]
    .qtorq.compress.require_cmp[];
    out:{[t] select fullpath, table, partition, column, action from t};
    if[0=count p; :update bytes_before:`long$(), bytes_after:`long$() from out update action:`symbol$() from p];
    p:update compressed:.qtorq.compress.is_compressed each fullpath from p;
    p:.qtorq.compress.with_action p;
    todo:select from p where action<>`skip;
    if[0=count todo; :update bytes_before:`long$(), bytes_after:`long$() from out todo];
    hashes:(todo`fullpath)!.qtorq.compress.digests each todo`fullpath;
    before:.qtorq.compress.disk_bytes each todo`fullpath;
    .cmp.compressfromtable `fullpath`table`partition`column`age`compressage`calgo`cblocksize`clevel`currentsize#todo;
    .cmp.summarystats[];
    after:.qtorq.compress.disk_bytes each todo`fullpath;
    ok:(.qtorq.compress.is_compressed each todo`fullpath)=todo[`calgo]>0;
    hashes_ok:{[f;h] .qtorq.compress.digests[f]~h}'[todo`fullpath;value hashes];
    bad:todo[`fullpath] where not ok & hashes_ok;
    / .cmp keeps the original only where its own read-back failed: a column that does not read as it did was swapped, and the
    / hash file .cmp did not move into place then holds its only good copy. Refused first and shortly: q cuts an error at 255 bytes
    broken:todo[`fullpath] where not hashes_ok;
    halves:h where not ()~/:key each h:`$string[broken],\:"_kdbtempzip#";
    if[count broken;
        '"qtorq.compress: ",string[count broken]," file(s) were not brought to their target state and do not read: delete nothing, see compression-policy.md - ",
            ", " sv string $[count halves; halves; broken]];
    leftover:`$string[todo`fullpath],\:"_kdbtempzip";
    left:leftover where not ()~/:key each leftover;
    if[count bad,left;
        '"qtorq.compress: ",string[count bad]," file(s) were not brought to their target state (TorQ logged the failed read-back and kept the original): ",
            (", " sv string bad),$[count left;"; temp file(s) left behind: ",", " sv string left;""],
            "; files converted before them are valid, and a second run continues"];
    update bytes_before:before, bytes_after:after from out todo}

/ apply, then ask every running HDB to reload (.qtorq.reload_hdb - TorQ's own
/ (`reload;date) message found through .servers, which logs a refusal and does not
/ raise) if, and only if, a file changed. It holds nothing back and takes no lock:
/ a running stack's HDB is compressed through .qtorq.compress.run_held
/ (torq_compress_survey.q), which leaves a partition still being written alone.
/ @param hdb the HDB root, a file symbol
/ @param conf the compression config
/ @param maxage the oldest partition to consider, in days
/ @return what apply returns; the reload's own counts are in .qtorq.reload_hdb's log line
/ @throws what apply or reload throws
/ @eg .qtorq.compress.run[`:/data/hdb;`:/data/config/compressionconfig.csv;365]
.qtorq.compress.run:{[hdb;conf;maxage]
    r:.qtorq.compress.apply[hdb;conf;maxage];
    if[count r; .qtorq.reload_hdb[]];
    r}

/ ------------------------------------------------------------------ REPORT

/ Private: one file's (bytes on disk; raw bytes) as -21! reads it; a file it says
/ nothing of is uncompressed, both its size.
/ @private
.qtorq.compress.sizes:{[f] h:-21!f; $[count h; (h`compressedLength;h`uncompressedLength); 2#hcount f]}

/ Private: one column's compression as -21! reads its file. A file -21! says nothing of is
/ uncompressed: algorithm 0, and its bytes on disk are its raw bytes. The bytes count the
/ column's hash files too (col#, col##): a nested column's values live in col#, its file
/ holding only the offsets, and .cmp compresses and swaps the two together (OPSSCR-2).
/ @private
.qtorq.compress.file_state:{[f]
    h:-21!f;
    k:`compressed`algo`blocksize`level`bytes`raw_bytes;
    s:sum .qtorq.compress.sizes each f,.qtorq.compress.companions f;
    $[count h;
        k!(1b;`int$h`algorithm;`int$h`logicalBlockSize;`int$h`zipLevel;s 0;s 1);
        k!(0b;0i;0Ni;0Ni;s 0;s 1)]}

/ Every column file under an HDB with its compression state, walked by TorQ's own
/ .cmp.hdbstructure (each par.txt segment, as .cmp.showcomp walks it), so the report
/ sees exactly the files plan and apply would: no .d, no hash files, no root sym.
/ @param hdb the HDB root, a file symbol
/ @return table fullpath, table, partition, column, compressed, algo, blocksize (log2, as
/   compressionconfig.csv's cblocksize), level, bytes (on disk), raw_bytes (uncompressed), ratio
/ @throws error when .cmp is not loaded
/ @eg .qtorq.compress.files `:/data/hdb
.qtorq.compress.files:{[hdb]
    .qtorq.compress.require_cmp[];
    pt:` sv hdb,`par.txt;
    / a relative segment is read against the root, as q reads it - never against this process's directory (GH2-5)
    roots:$[count key pt; {[hdb;s] hsym `$$["/"=first s; s; (1_string hdb),"/",s]}[hdb] each l where 0<count each l:read0 pt; enlist hdb];
    t:select fullpath, table, partition, column from (raze .cmp.hdbstructure each roots) where not null table;
    st:$[count t; .qtorq.compress.file_state each t`fullpath;
        ([] compressed:`boolean$(); algo:`int$(); blocksize:`int$(); level:`int$(); bytes:`long$(); raw_bytes:`long$())];
    t:flip flip[t],flip st;
    update ratio:raw_bytes%bytes from t}

/ Private: the sort.csv rows that apply to a table - its own, else the default ones -
/ by the rule TorQ's .sort.sorttab uses at end of day.
/ @private
.qtorq.compress.sort_rows:{[params;t]
    $[count r:select from params where tabname=t; r; select from params where tabname=`default]}

/ Private: one table directory (a partition's, or a splayed table's) judged against
/ its sort.csv rows: is it in the declared order, and does each column carry its
/ declared attribute. Rows naming a column the table lacks are not judged here.
/ @private
.qtorq.compress.judge:{[params;dir;t;p]
    sp:.qtorq.compress.sort_rows[params;t];
    have:get ` sv dir,`.d;
    sort_cols:exec column from sp where sort, not null column, column in have;
    atts:exec column!att from sp where not null att, column in have;
    d:get ` sv dir,`;
    found:{[d;c] attr d c}[d] each key atts;
    ([] table:enlist t; partition:enlist p; rows:count d; sort_by:enlist sort_cols;
        sorted:$[count sort_cols; (til count d)~iasc sort_cols#d; 1b];
        missing_attr:enlist (key atts) where not found=value atts;
        declared_attr:enlist atts)}

/ What an HDB's storage looks like now, per table and column: how each is compressed,
/ where the uncompressed bytes are, and which partitions are out of the order or lack
/ the attribute TorQ's sort.csv declares - unsorted data compresses tens of times worse.
/ Reads file headers and the sort columns; writes nothing and re-sorts nothing.
/ Symbol columns are judged in their enumeration's order, so the HDB's domain (its
/ sym file) must be loaded, as in any process that has loaded the HDB.
/ @param hdb the HDB root, a file symbol
/ @param params sort.csv's rows as TorQ's .sort.getsortcsv loads them into .sort.params:
/   tabname, att, column, sort
/ @param n how many of the largest uncompressed partitions to list
/ @return dictionary of three tables -
/   columns: table, column, files, compressed (count), algos, blocksizes, bytes, raw_bytes, ratio
/   (over every file) and compressed_ratio (over the compressed files only, null when none is);
/   largest_uncompressed: table, partition, files, bytes, the n largest, largest first;
/   unsorted: table, partition, rows, sort_by, sorted, missing_attr, declared_attr - only the
/   table directories not sorted by their sort columns or missing a declared attribute
/ @throws error when .cmp is not loaded
/ @eg .qtorq.compress.report[`:/data/hdb;.sort.params;10]
.qtorq.compress.report:{[hdb;params;n]
    f:.qtorq.compress.files[hdb];
    cs:0!select files:count i, compressed:sum compressed, algos:distinct algo,
        blocksizes:distinct blocksize where not null blocksize, bytes:sum bytes,
        raw_bytes:sum raw_bytes, ratio:(sum raw_bytes)%sum bytes,
        compressed_ratio:(sum raw_bytes where compressed)%sum bytes where compressed by table, column from f;
    big:n sublist `bytes xdesc 0!select files:count i, bytes:sum bytes by table, partition from f where not compressed;
    dirs:0!select first table, first partition by dir from update dir:{` sv -1_` vs x} each fullpath from f;
    dirs:select from dirs where {[d] not ()~key ` sv d,`.d} each dir;
    j:$[count dirs;
        raze {[params;r] .qtorq.compress.judge[params;r`dir;r`table;r`partition]}[params] each dirs;
        ([] table:`symbol$(); partition:(); rows:`long$(); sort_by:(); sorted:`boolean$(); missing_attr:(); declared_attr:())];
    `columns`largest_uncompressed`unsorted!(cs;big;select from j where (not sorted) or 0<count each missing_attr)}

\d .
