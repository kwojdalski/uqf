/ settle.q - put back, or clear away, what killed uqf writes left in an HDB root's staging area, for a uqs command that holds
/ the root: a replay (stack/replay.py) writes a table that has no partition empty, and a migration (stack/hdb_migrate.py)
/ gives the live directory another inode, by which its replacement is known. Either made a second copy nobody can tell from it.
/ .
/ Run as:  q scripts/hdb/settle.q <hdb root> <holder pid>   from the repository root.
/ Prints SETTLED|<tables put back>. A date in two copies is named on stderr and left as it is; an error exits 1.
if[2<>count .z.x; -2 "hdb_settle: needs <hdb root> <holder pid>"; exit 2];
\l src/etl/core/backfill_state.q
\l src/etl/core/lock_wait.q
\l src/etl/core/io_hdb.q
\l src/etl/core/io_hdb_staging.q
\l src/etl/core/io_hdb_claims.q
r:@[{[root;holder]
    if[not .qetl.job.bounded.state.owned_by[.qetl.job.bounded.state.read_owner .qetl.io.hdb_lock root;holder];
        '"the root is not held by pid ",string holder];
    .qetl.io.restore_every_retired root}[hsym `$.z.x 0];"J"$.z.x 1;{[e] -2 "hdb_settle: ",e; exit 1}];
-1 "SETTLED|",string r;
exit 0
