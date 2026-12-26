/ locks.q - list an HDB root's lock register, and with -break free the stale entries (and only those).
/ .
/ Run as:  q scripts/hdb/locks.q -hdb DIR [-break] -q      (prints one JSON document)
/ .
/ The entries are the root lock (<root>.write.lock), the claims (c.*) and pending markers (p.*) of the register
/ (<root>.write.claims), and the sym mutex (<root>.write.sym) - io_hdb_claims.q. The state of each is the
/ coordinator's own rule (.qetl.job.bounded.state.owner_is_stale), never restated here:
/   stale       the holder is gone from this host
/   live        the holder is running here
/   other-host  held from another machine - or, on this hostname, another pid space (a container), whose pid
/               means nothing here: never broken
/   unreadable  no readable owner record - a holder being made, or not ours to judge: never broken
/ `note` of a live one an older version recorded, whose pid may be another process's now, says how to tell and to end it.
/ -break removes each stale entry through the race-safe removal (break_stale for the two lock files,
/ remove_if_stale for register entries), which re-reads the owner and never removes a live one.
/ Exit 0 when no entry is left; 1 when any remains (live, other-host, unreadable, or taken afresh meanwhile).

opts:.Q.opt .z.x;
breaking:`break in key opts;
script_dir:{[f] $[count w:where "/"=f; (1+last w)#f; ""]} string .z.f;
die:{[msg] -1 .j.j `ok`error!(0b;msg); exit 2}
if[not `hdb in key opts; die "name the HDB: -hdb DIR"];
root_text:" " sv opts`hdb;
root:hsym `$root_text;
if[not 11h=type key root; die root_text," is not a directory"];
/ Load a q file. `\l` refuses a path holding a space ('nyi on KDB-X), even a
/ relative one, so q changes into the file's directory, loads it by name and
/ changes back (OPSSCR-3); only a file whose own name holds a space is refused.
/ @param f the file, a path string
load_file:{[f]
    i:last where "/"=f;
    if[null i; :system "l ",f];
    if[" " in name:(1+i)_f; '"cannot load ",f,": q's \\l refuses a file name holding a space"];
    here:system "cd";
    system "cd ",$[i=0; "/"; i#f];
    r:@[{[n] system "l ",n; ""};name;{[e] e}];
    system "cd ",here;
    if[count r; 'r];}

{[f] load_file f} each script_dir,/:("../../src/etl/core/backfill_state.q";"../../src/etl/core/io_hdb.q";"../../src/etl/core/io_hdb_staging.q";"../../src/etl/core/io_hdb_claims.q");

/ (kind;path) of every entry present, in the order a holder takes them
reg:.qetl.io.hdb_claims root;
cand:(enlist ("root";.qetl.io.hdb_lock root)),(enlist ("sym";.qetl.io.hdb_sym_lock root)),
    {("claim";x)} each .qetl.io.register_entries[reg;"c"];
cand,:{("pending";x)} each .qetl.io.register_entries[reg;"p"];
cand:cand where not ()~/:key each hsym each `$last each cand;

judge:.qetl.io.owner_state
/ an owner field as text: pid arrives as a float from JSON, the rest as strings
field:{[o;k] $[()~o; ""; not k in key o; ""; 9h=type v:o k; string "j"$v; 10h=type v; v; string v]}
row:{[c]
    kind:first c; path:last c; o:.qetl.job.bounded.state.read_owner path;
    `kind`path`pid`host`started`mode`resources`state`note!(kind; path; field[o;`pid]; field[o;`host]; field[o;`started];
        $[kind~"claim"; string .qetl.io.claim_mode path; ""];
        $[kind in ("claim";"pending"); string .qetl.io.claim_resources path; ()];
        judge o; .qetl.job.bounded.state.unproven_word path)}
free:{[r] $[r[`kind] in ("root";"sym"); .qetl.job.bounded.state.break_stale r`path; .qetl.job.bounded.state.remove_if_stale r`path]}

rows:row each cand;
freed:$[breaking; {[r] $[r[`state]~"stale"; free r; 0b]} each rows; (count rows)#0b];
rows:{[r;f] r,(enlist `freed)!enlist f}'[rows;freed];
left:sum not freed;
-1 .j.j `ok`hdb`entries`broke`left!(1b;root_text;rows;breaking;left);
exit $[breaking and left>0; 1; 0]
