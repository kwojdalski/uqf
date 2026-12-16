/ lock.q - take or give up an HDB root's write lock for a process that is
/ not q (#1168).
/ .
/ Run as:  q scripts/hdb/lock.q acquire|release <hdb root> <holder pid> [<wait seconds>|writer [<operation>]]
/ from a directory holding src/etl/core/backfill_state.q, lock_wait.q, io_hdb.q
/ and io_hdb_claims.q - the repository root. Only those load: the lock protocol,
/ what a wait reports, the lock's path and the claims a holder waits out.
/ .
/ acquire takes the root EXCLUSIVELY (.qetl.io.exclusive_take, #3076): the root
/ lock, then the end of every live scoped claim - a backfill's table, a
/ compression's partition.
/ .
/ Called by uqs.stack.hdb_migrate, which holds the root's lock across its q
/ stage and its own atomic exchange. Python used to take the lock itself, with
/ its own path formula, owner record and no staleness rule: a migration killed
/ mid-way left a lock no q writer would break (its host was gethostname()'s,
/ which on macOS is not .z.h's case), and Python never broke a dead q writer's.
/ Here the lock is q's in every respect - the path is .qetl.io.hdb_lock's, the
/ owner record write_owner's, the wait and the breaking of a dead holder
/ take_lock_file's.
/ .
/ THE HOLDER IS THE CALLER, NOT THIS q. This process exits as soon as it has
/ the lock, and a lock owned by a dead pid is stale by definition - the next
/ writer would break it at once. So the owner recorded is <holder pid>, the
/ migration's own: while it runs, writers wait for it; once it is gone, by a
/ clean release or a kill, the lock is released or broken like any other.
/ .
/ acquire waits for a live holder up to <wait seconds> (default 0), or, given
/ `writer`, as long as a backfill's write waits (.qetl.io.hdb_lock_wait). A migration
/ is run with the stack stopped and waits for nothing: a held lock means
/ something is still writing, and the operator is told so. uqs data compress
/ holds the root this way for its reload alone (compress_plan.py) and waits
/ `writer`, as a backfill's writes do; its partitions are claimed by the
/ compression itself (.qetl.io.claimed). While it waits, take_lock_file's reports go to stderr, one line each,
/ prefixed "hdb_lock: ". A dead holder's lock is broken and taken. A refusal names
/ the lock it could not take: "hdb root lock", "hdb claim" (a live claim is in the
/ way) or "hdb sym mutex".
/ <operation> is recorded as the holder's (`uqs data compress`), so a writer
/ waiting behind it is told what it waits for.
/ Prints LOCKED|<lock path> or RELEASED|<lock path> and exits 0; any refusal
/ goes to stderr with exit status 1.

args:.z.x;
if[not (count args) within 3 5; -2 "hdb_lock: needs acquire|release <hdb root> <holder pid> [<wait seconds>|writer [<operation>]]"; exit 2];
if[not (args 0) in ("acquire";"release"); -2 "hdb_lock: the action is acquire or release"; exit 2];
if[null holder:"J"$args 2; -2 "hdb_lock: the holder pid is not a number"; exit 2];
wait_s:$[3<count args; $["writer"~args 3; 0Wj; "J"$args 3]; 0];
if[(null wait_s) or wait_s<0; -2 "hdb_lock: the wait is writer or a whole number of seconds, 0 or more"; exit 2];

\l src/etl/core/backfill_state.q
\l src/etl/core/lock_wait.q
\l src/etl/core/io_hdb.q
\l src/etl/core/io_hdb_claims.q

if[4<count args; .qetl.job.bounded.state.op:args 4];
/ No log here: a wait's reports go to stderr, where uqs passes them on.
.qetl.job.bounded.state.lock_say:{[text;f]
    -2 "hdb_lock: ",text," at ",f[`path],", held by ",f[`holder],"; waited ",string[`second$f`waited],
        $[f[`event] in `waiting`still_waiting; ", ",string[`second$f`remaining]," left"; ""];}
path:.qetl.io.hdb_lock hsym `$args 1;
refuse:{[e] -2 "hdb_lock: ",e; exit 1};
/ The holder on a line of its own: q cuts an error's text at about 250 characters, and a long root takes up
/ most of them, so the refusal alone can lose who holds the lock (#3076).
if["acquire"~args 0;
    .[.qetl.io.exclusive_take[hsym `$args 1;;];($[0Wj=wait_s; .qetl.io.lock_wait[]; `timespan$1000000000*wait_s];holder);
        {[path;e] -2 "hdb_lock: ",e; -2 "hdb_lock: the lock is held by ",(.qetl.job.bounded.state.owner_desc path); exit 1}[path]];
    -1 "LOCKED|",path];
if["release"~args 0;
    .[.qetl.io.exclusive_give;(hsym `$args 1;holder);refuse];
    -1 "RELEASED|",path];
exit 0
