/ io_hdb_claims.q - one coordinator for an HDB root's maintenance: exclusive holds and scoped claims (#3076).
/ .
/ Every uqf writer of a root used to take the whole root (.qetl.io.hdb_lock) for each call, so a
/ compression of one partition held off a backfill of another table, and two backfills of different
/ tables queued behind each other. Only the root lock knew who was where. Here one coordinator has two
/ modes:
/ .
/   EXCLUSIVE  the root's write lock, <root>.write.lock, exactly as before: held for the whole operation,
/              and taken only once no scoped claim is live. Schema changes, migrations, alter, sample,
/              recovery, a writer's finish and flush (.Q.chk and sorting reach every partition) and
/              anything not listed below take it. A tool that knows only the root lock still excludes
/              everything that takes this one.
/   SCOPED     a claim on named resources, recorded in the register beside it, <root>.write.claims.
/              Claims that share no resource run at once.
/ .
/ RESOURCES. `table/date` (one table's partition - a date, or a month as a compression names it) and
/ `table/*` (every date of one table). Two overlap when they name the same table on dates that meet (`*`
/ meets every date). A claim whose resources cannot be read is taken to hold everything.
/ .
/   - A writer's write and keyed write claim `table/*` for the call: the staging area is swept per table,
/     across every date (sweep_staging), so two writers of one table must not interleave.
/   - A compression claims `table/date` for each table it compresses in a partition.
/ .
/ THE SYM FILE is not a claim but a mutex of its own, <root>.write.sym, taken only around .Q.en and only
/ by a process that already holds a claim (sym_locked). It is a LEAF: nothing is taken while it is held.
/ Were it a claim, a writer holding its table's claim would need the root lock to claim sym, while an
/ exclusive taker held the root lock waiting for that very claim to end - a deadlock. As a leaf it needs
/ no root lock, and an exclusive holder, which waits out every claim, finds it free. Compression never
/ touches sym.
/ .
/ THE PROTOCOL. Every decision is made holding the root lock, which is the one mutex, so a claim is all or
/ nothing and no ordering between resources is needed:
/ .
/   claim       take the root lock (waiting, with take_lock_at's reports, while an exclusive holder has
/               it); remove dead claims; if no live claim of another holder overlaps, record this one and
/               give the root lock back. Otherwise give it back, and try again until the wait runs out,
/               reporting the wait as lock_wait.q does.
/   exclusive   take the root lock and KEEP it, then wait for every live claim of another holder to end,
/               then take the sym mutex, which TorQ's savedowns hold without any claim. Holding the root lock
/               while it waits stops new claims, so an exclusive holder is never starved by a stream of
/               them. The three share ONE deadline, the wait it was given.
/   release     a claim removes its own register entry; an exclusive holder removes the root lock.
/ .
/ A claim's entry is a lock directory in the register, made with its owner record in one atomic step
/ (try_take). A holder that died is found by the same staleness rule as a dead root-lock holder, and its
/ claim is removed by the next process to decide under the root lock.
/ .
/ A PROCESS THAT HOLDS A CLAIM TAKES NOTHING ELSE ON THAT ROOT (#3106). Its own claims are not counted against
/ it, which is all "never blocks itself" means: another claim of its own is not held off by the first. But an
/ exclusive taker that is waiting for the first claim to end KEEPS the root lock while it waits, and a second
/ claim, `locked` or `locked_within` needs that lock to begin: the holder is then waiting on the taker, which
/ waits on the holder, until the shorter of their waits runs out and one is refused. So a writer claims every
/ resource it needs in one claim, takes no exclusive hold inside one, and calls nothing that does; nothing in
/ this tree nests today. The sym mutex is the one thing taken inside a claim, because it is a leaf that needs no
/ root lock.
/ .
/ TorQ's own writes in a stack uqs runs are fenced in by scripts/processes/uqs_hdb_fence.q: a WDB savedown
/ holds the sym mutex, and the end-of-day sort, merge and reload hold the root exclusively.

\d .

/ The roots this process holds exclusively, by root-lock path: within one, a claim is already had, and
/ another exclusive take runs at once.
.qetl.io.holding:`symbol$()

/ The register of a root's scoped claims, beside its write lock.
/ @param root the HDB root, a file symbol
/ @return the register directory's path, absolute
/ @eg .qetl.io.hdb_claims `:/data/hdb  ->  "/data/hdb.write.claims"
.qetl.io.hdb_claims:{[root] (-4_.qetl.io.hdb_lock root),"claims"}

/ Refuse a resource list that is not one: each is `table/date` or `table/*`.
/ @param res a symbol list
/ @return res
/ @throws error naming the first that is not a resource
/ @eg .qetl.io.claim_check `$("trade/2026.01.02";"quote/*")  ->  `$("trade/2026.01.02";"quote/*")
.qetl.io.claim_check:{[res]
    res:(),res;
    if[not 11h=type res; '"hdb claim: resources are symbols - `table/date or `table/*"];
    if[0=count res; '"hdb claim: name at least one resource; a hold of the whole root is exclusive"];
    bad:res where not {[r]
        p:"/" vs string r;
        $[2<>count p; 0b; (`$p 0) in `$("";"*";"sym"); 0b; 0<count p 1]} each res;
    if[count bad; '"hdb claim: ",string[first bad]," is not a resource - `table/date or `table/*"];
    res}

/ Do two resource lists share a resource? `*` alone, a claim whose resources were never written, meets
/ everything.
/ @param a a resource list
/ @param b another
/ @return 1b when some resource of one overlaps some resource of the other
/ @eg .qetl.io.claims_overlap[`$"trade/2026.01.02";`$"trade/*"]  ->  1b
/ @eg .qetl.io.claims_overlap[`$"trade/2026.01.02";`$("quote/2026.01.02";"trade/2026.01.03")]  ->  0b
.qetl.io.claims_overlap:{[a;b] any raze .qetl.io.resource_overlap/:\:[(),a;(),b]}

/ Private: do two resources overlap?
/ @private
.qetl.io.resource_overlap:{[x;y]
    if[(x=`$"*") or y=`$"*"; :1b];
    px:"/" vs string x; py:"/" vs string y;
    / each part is a string: a one-character one is enlisted, so `*` is (enlist "*"), never "*"
    (px[0]~py 0) and ((enlist "*")~px 1) or ((enlist "*")~py 1) or px[1]~py 1}

/ Private: the resources a claim entry records; `* when none were written (a claimant killed between
/ making the entry and writing them), which overlaps everything until the entry is found dead.
/ @private
.qetl.io.claim_resources:{[e]
    r:@[read0;hsym `$e,"/resources";{[x] ()}];
    $[count r; `$r; enlist `$"*"]}

/ Private: the entries of a register - c.<pid>.<n> - leaving out the scratch names try_take and a breaker
/ make beside them.
/ @private
.qetl.io.claim_entries:{[reg]
    if[()~key hsym `$reg; :()];
    n:key hsym `$reg;
    n:n where {[n] p:"." vs string n; (3=count p) and (enlist "c")~first p} each n;
    {[reg;n] reg,"/",string n}[reg] each n}

/ Private: the live claims of other holders that overlap res, removing dead ones on the way. Called only
/ holding the root lock. `pid` is this caller's holder: its own claims never count against it.
/ @private
.qetl.io.claim_blockers:{[root;res;pid]
    es:.qetl.io.claim_entries .qetl.io.hdb_claims root;
    es:es where not .qetl.job.bounded.state.remove_if_stale each es;
    mine:{[pid;e] .qetl.job.bounded.state.owned_by[.qetl.job.bounded.state.read_owner e;pid]}[pid] each es;
    es:es where not mine;
    es where {[res;e] .qetl.io.claims_overlap[res;.qetl.io.claim_resources e]}[res] each es}

/ Private: give the root lock back that this process took for pid - its own, and no one else's (#3106). The root
/ lock is a take-and-give of an instant, but a holder slow enough to be judged dead has it broken and taken by
/ another, and a plain removal would take that one's. Already gone, or someone else's, is left alone.
/ @private
.qetl.io.gate_give:{[gate;pid] @[.qetl.job.bounded.state.release_lock_at[gate;];pid;{0b}]}

/ Claim resources of a root for a holder, waiting up to `wait` while another holds an overlapping claim or
/ the root lock.
/ @param root the HDB root, a file symbol
/ @param res the resources (claim_check)
/ @param wait the longest to wait, a timespan
/ @param pid the holder: .z.i, or the process this one claims for
/ @return the claim's entry, for claim_give; "" when this process already holds the root exclusively
/   (nothing to record, and claim_give "" is a no-op). exclusive_take returns the lock's path instead:
/   a claim is one of many on a root and is given back by its entry, the exclusive hold is one per root
/   and is given back by (root;pid)
/ @throws error when the claim cannot be made within the wait, naming the holder in the way
/ @eg .qetl.io.claim_give .qetl.io.claim_take[`:/tmp/uqf_eg_claims/hdb;`$"trade/2026.01.02";0D;.z.i]  ->  1b
.qetl.io.claim_take:{[root;res;wait;pid]
    res:.qetl.io.claim_check res;
    gate:.qetl.io.hdb_lock root;
    / Already this process's exclusively (.qetl.io.locked): everything in it is, and there is nothing to record.
    if[(`$gate) in .qetl.io.holding; :""];
    reg:.qetl.io.hdb_claims root;
    w:(.z.p;.z.p+wait;0Np);
    / The gate is held only for the length of this call, by the process making it - .z.i, not `pid`,
    / which names whose claim is recorded. exclusive_take holds it for `pid`, across calls.
    while[1b;
        .qetl.job.bounded.state.take_lock_at[gate;0D|(w 1)-.z.p;.z.i];
        in_way:@[.qetl.io.claim_blockers[root;res;];pid;{[g;e] .qetl.io.gate_give[g;.z.i]; 'e}[gate]];
        if[0=count in_way;
            e:@[.qetl.io.claim_record[reg;res;];pid;{[g;e] .qetl.io.gate_give[g;.z.i]; 'e}[gate]];
            .qetl.io.gate_give[gate;.z.i];
            .[{.qetl.job.bounded.state.lock_wait[x;y;z]};(`took;reg;w);::];
            :e];
        .qetl.io.gate_give[gate;.z.i];
        if[.z.p>w 1;
            .[{.qetl.job.bounded.state.lock_wait[x;y;z]};(`timed_out;first in_way;w);::];
            '"hdb claim: could not claim ",(", " sv string res)," within ",string[wait],
             " - held by ",(.qetl.job.bounded.state.owner_desc first in_way)];
        w:.[{.qetl.job.bounded.state.lock_wait[x;y;z]};(`waiting;first in_way;w);w];
        system"sleep 0.05"]}

/ Private: write a claim's entry - its owner, atomically with the directory, then its resources.
/ @private
.qetl.io.claim_record:{[reg;res;pid]
    e:reg,"/c.",string[pid],".",string "j"$.z.p;
    / twice: the last claim's give may remove the register between the make and the take (claim_give)
    if[0<>{[reg;e;pid] .qetl.job.bounded.state.ensure_dir reg; .qetl.job.bounded.state.try_take[e;pid]}[reg;e;pid];
        .qetl.job.bounded.state.ensure_dir reg;
        if[0<>.qetl.job.bounded.state.try_take[e;pid]; '"hdb claim: could not record a claim at ",e]];
    (hsym `$e,"/resources") 0: string (),res;
    e}

/ Give up a claim claim_take made. A claim already gone (found dead and removed) is not an error. The
/ register goes with its last claim, so nothing is left beside the root while none is held: rmdir removes
/ only an empty directory, atomically, so one a claimant is writing into stays (claim_record retries the
/ one it removes between its make and its take).
/ @param e the claim's entry
/ @return 1b when this call removed it
/ @eg .qetl.io.claim_give "/tmp/uqf_eg_claims/hdb.write.claims/c.0.0"  ->  0b
.qetl.io.claim_give:{[e]
    if[(""~e) or ()~key hsym `$e; :0b];
    .qetl.job.bounded.state.rm_lock e;
    @[system;"rmdir ",.qetl.job.bounded.state.shell_word[(neg 1+count last "/" vs e)_e]," 2>/dev/null";::];
    1b}

/ Run f . args holding a claim on res, giving it up however f ends - waiting up to the writers' wait,
/ .qetl.io.hdb_lock_wait (claimed_within for another). With locks lifted (lift_locks) it runs f at once.
/ @param root the HDB root
/ @param res the resources
/ @param f the function
/ @param args its arguments, a list
/ @return what f returns
/ @throws what f throws, after the claim is given up; or the claim's own error after the wait
/ @eg .qetl.io.claimed[`:/tmp/uqf_eg_claims/hdb;`$"trade/2026.01.02";{x+1};enlist 1]  ->  2
.qetl.io.claimed:{[root;res;f;args] .qetl.io.claimed_within[root;res;.qetl.io.lock_wait[];f;args]}

/ claimed, waiting up to `wait` for the claim.
/ @param root the HDB root
/ @param res the resources
/ @param wait the longest to wait for the claim, a timespan
/ @param f the function
/ @param args its arguments, a list
/ @return what f returns
/ @throws what f throws, after the claim is given up; or the claim's own error after the wait
/ @eg .qetl.io.claimed_within[`:/tmp/uqf_eg_claims/hdb;`$"trade/2026.01.02";0D;{x+1};enlist 1]  ->  2
.qetl.io.claimed_within:{[root;res;wait;f;args]
    if[.qetl.io.locks_lifted[]; .qetl.io.claim_check res; :f . args];
    e:.qetl.io.claim_take[root;res;wait;.z.i];
    r:@[{[fa] (1b;(fa 0) . fa 1)};(f;args);{[e] (0b;e)}];
    .qetl.io.claim_give e;
    if[not first r; 'last r];
    last r}

/ Take a root exclusively for a holder: its write lock, then the end of every other holder's claim, then
/ the sym mutex - which TorQ's WDB takes for its savedowns without any claim (uqs_hdb_fence.q).
/ @param root the HDB root, a file symbol
/ @param wait the longest to wait for all three, a timespan: one deadline, so the sym mutex gets what the root lock
/   and the claims left of it
/ @param pid the holder
/ @return the root lock's path
/ @throws error when one is not had within the wait, naming the holder in the way; what was taken is given
/   back first
/ @eg {[r] .qetl.io.exclusive_take[r;0D;.z.i]; .qetl.io.exclusive_give[r;.z.i]} `:/tmp/uqf_eg_excl  ->  1b
.qetl.io.exclusive_take:{[root;wait;pid]
    gate:.qetl.io.hdb_lock root;
    w:(.z.p;.z.p+wait;0Np);
    .qetl.job.bounded.state.take_lock_at[gate;wait;pid];
    while[count in_way:@[.qetl.io.claim_blockers[root;`$"*";];pid;{[g;p;e] .qetl.io.gate_give[g;p]; 'e}[gate;pid]];
        if[.z.p>w 1;
            .qetl.io.gate_give[gate;pid];
            .[{.qetl.job.bounded.state.lock_wait[x;y;z]};(`timed_out;first in_way;w);::];
            '"hdb claim: could not take ",gate," within ",string[wait]," - a claim is held by ",
             (.qetl.job.bounded.state.owner_desc first in_way)];
        w:.[{.qetl.job.bounded.state.lock_wait[x;y;z]};(`waiting;first in_way;w);w];
        system"sleep 0.05"];
    .[{.qetl.job.bounded.state.lock_wait[x;y;z]};(`took;gate;w);::];
    / the sym mutex shares the one deadline: it gets what is left of `wait`, and a refusal says the whole of it
    @[.qetl.job.bounded.state.take_lock_at[.qetl.io.hdb_sym_lock root;;pid];0D|(w 1)-.z.p;
        {[g;p;sym;wait;e]
            .qetl.io.gate_give[g;p];
            if[e like "hdb sym mutex: could not take the lock*";
                e:"hdb sym mutex: could not take ",sym," within ",string[wait]," (shared with the root lock and the claims) - held by ",
                    .qetl.job.bounded.state.owner_desc sym];
            'e}[gate;pid;.qetl.io.hdb_sym_lock root;wait]];
    gate}

/ Give up what exclusive_take took for pid: the sym mutex, then the root lock. Either already gone is not
/ an error; either held by another is, and is left in place.
/ @param root the HDB root
/ @param pid the holder it was taken for
/ @return 1b when the root lock was removed by this call
/ @eg .qetl.io.exclusive_give[`:/tmp/uqf_eg_claims/nothing_held;.z.i]  ->  0b
.qetl.io.exclusive_give:{[root;pid]
    .qetl.job.bounded.state.release_lock_at[.qetl.io.hdb_sym_lock root;pid];
    .qetl.job.bounded.state.release_lock_at[.qetl.io.hdb_lock root;pid]}

/ Run f . args holding the root exclusively, waiting up to `wait` - at once when this process already does.
/ @param root the HDB root
/ @param wait the longest to wait, a timespan
/ @param f the function
/ @param args its arguments, a list
/ @return what f returns
/ @throws what f throws, after the hold is given up; or the hold's own error after the wait
/ @eg .qetl.io.locked_within[`:/tmp/uqf_eg_claims/hdb;0D;{x+1};enlist 1]  ->  2
.qetl.io.locked_within:{[root;wait;f;args]
    if[.qetl.io.locks_lifted[]; :f . args];
    if[(g:`$.qetl.io.hdb_lock root) in .qetl.io.holding; :f . args];
    .qetl.io.exclusive_take[root;wait;.z.i];
    .qetl.io.holding,:g;
    r:@[{[fa] (1b;(fa 0) . fa 1)};(f;args);{[e] (0b;e)}];
    .qetl.io.holding:.qetl.io.holding except g;
    .qetl.io.exclusive_give[root;.z.i];
    if[not first r; 'last r];
    last r}

/ The pid of this process's parent, as the system reports it.
/ @return the parent's pid, a long
/ @eg .qetl.io.parent_pid[] > 0  ->  1b
.qetl.io.parent_pid:{[] "J"$first system"ps -o ppid= -p ",.qetl.job.bounded.state.shell_word string .z.i}

/ Adopt a hold the parent process took for this one: a uqs command takes a root exclusively through
/ scripts/hdb/lock.q, so the owner the lock records is that command's pid, not the q child's it then runs
/ (#3106). Reentrancy is by process (.qetl.io.holding), so the child would find a root it works under held by
/ "someone else" and refuse itself. Here it registers the root's gate as its own hold, which makes its locked,
/ claimed and sym_locked calls run at once - and gives nothing back: the parent holds, and the parent gives.
/ .
/ Only the parent is believed. The holder named must be this process's parent, and the lock's own owner record
/ must name that pid on this host, so a flag naming some other process, or a root nobody holds, adopts nothing.
/ @param root the HDB root, a file symbol
/ @param holder the parent's pid, as passed to the child, e.g. `-holder <pid>`
/ @return the root lock's path
/ @throws error when holder is not this process's parent, or the root lock is not recorded as its hold
/ @eg {[r] g:`$.qetl.io.hdb_lock r; .qetl.io.holding,:g; a:.qetl.io.adopt_hold[r;0]; .qetl.io.holding:.qetl.io.holding except g; a} `:/tmp/uqf_eg_adopt  ->  "/tmp/uqf_eg_adopt.write.lock"
.qetl.io.adopt_hold:{[root;holder]
    gate:.qetl.io.hdb_lock root;
    if[(`$gate) in .qetl.io.holding; :gate];
    if[holder<>.qetl.io.parent_pid[]; '"hdb hold: pid ",string[holder]," is not this process's parent, so it cannot hold ",gate," for it"];
    o:.qetl.job.bounded.state.read_owner gate;
    mine:.qetl.job.bounded.state.owned_by[o;holder];
    if[not mine; '"hdb hold: ",gate," is not held by pid ",string[holder]," on ",string[.z.h],": ",.qetl.job.bounded.state.owner_desc gate];
    .qetl.io.holding,:`$gate;
    gate}

/ The sym file's mutex, beside the root lock.
/ @param root the HDB root, a file symbol
/ @return its path, absolute
/ @eg .qetl.io.hdb_sym_lock `:/data/hdb  ->  "/data/hdb.write.sym"
.qetl.io.hdb_sym_lock:{[root] (-4_.qetl.io.hdb_lock root),"sym"}

/ Run f . args holding the root's sym mutex - at once when this process holds the root exclusively, as no
/ claim, and so no other enumeration, is live then. Called inside a claim; takes nothing else.
/ @param root the HDB root
/ @param f the function, .Q.en for a writer
/ @param args its arguments, a list
/ @return what f returns
/ @throws what f throws, after the mutex is given up; or the mutex's error after .qetl.io.hdb_lock_wait
/ @eg .qetl.io.sym_locked[`:/tmp/uqf_eg_claims/hdb;{x+1};enlist 1]  ->  2
.qetl.io.sym_locked:{[root;f;args] .qetl.io.sym_locked_within[root;.qetl.io.lock_wait[];f;args]}

/ sym_locked, waiting up to `wait`: for TorQ's savedowns (uqs_hdb_fence.q), which wait longer than a uqf
/ writer before they fail.
/ @param root the HDB root
/ @param wait the longest to wait, a timespan
/ @param f the function
/ @param args its arguments, a list
/ @return what f returns
/ @eg .qetl.io.sym_locked_within[`:/tmp/uqf_eg_claims/hdb;0D;{x+1};enlist 1]  ->  2
.qetl.io.sym_locked_within:{[root;wait;f;args]
    if[.qetl.io.locks_lifted[]; :f . args];
    if[(`$.qetl.io.hdb_lock root) in .qetl.io.holding; :f . args];
    .qetl.job.bounded.state.with_lock_within[.qetl.io.hdb_sym_lock root;wait;f;args]}

/ THE OPT-OUT. A run may lift every lock this coordinator and the worker's instance lock take, for itself alone: a
/ process-global switch (.qetl.job.bounded.state.locks_lifted) that the three entry points above and
/ acquire_lock/release_lock read. The claim and exclusive-take primitives stay as they are, so a tool that
/ takes a hold directly (`uqs data` commands, through scripts/hdb/lock.q) is never lifted. A process that goes
/ through the three entry points - a pipeline, a stream, uqs_hdb_fence.q's savedowns and end of day, a compression - lifts
/ them with its own -no_lock (`uqs start --no-lock`, `uqs job backfill --no-lock`), and only the process
/ that asked skips what it would have taken. A ledger's own brief mutex (with_file_lock) is kept: it protects the
/ worker's own files, not the HDB. Arguments are still validated, so a typo in a resource fails as it would locked.

/ Is this process running with locks lifted?
/ @return 1b when lift_locks has been called
/ @eg .qetl.io.locks_lifted[]  ->  0b
.qetl.io.locks_lifted:{[] .qetl.job.bounded.state.locks_lifted}

/ Why locks are lifted, "" when no reason was given or they are not lifted.
.qetl.io.lift_reason:""

/ Lift this process's locks for the rest of its run (see THE OPT-OUT), saying so once, at WARN, with the reason
/ when there is one.
/ @param reason why, a string; "" for none
/ @return the log line
/ @eg .qetl.io.restore_locks[]; .qetl.io.lift_locks "rerun beside the end of day"  ->  "locks lifted for this run: rerun beside the end of day"
.qetl.io.lift_locks:{[reason]
    .qetl.job.bounded.state.locks_lifted:1b;
    .qetl.io.lift_reason:reason;
    msg:"locks lifted for this run",$[count reason; ": ",reason; ""];
    .[{.qetl.log.ch.warn[`lifecycle;x;()!()]};enlist msg;::];
    msg}

/ Put the locks back: what a test, or a process that goes on to other work, calls after lift_locks.
/ @return 1b
/ @eg .qetl.io.restore_locks[]  ->  1b
.qetl.io.restore_locks:{[]
    .qetl.job.bounded.state.locks_lifted:0b;
    .qetl.io.lift_reason:"";
    1b}

/ Apply a launcher's -no_lock, with an optional -lock_reason, as this run's setting. The reason travels hex-encoded
/ (`uqs` hands it over on a shell start line, which a free text would break).
/ @param opts the parsed command line, as .Q.opt returns it
/ @return 1b when the run's locks are lifted
/ @throws error when -lock_reason is not hex
/ @eg .qetl.io.restore_locks[]; .qetl.io.use_no_lock[`no_lock`lock_reason!(enlist"";enlist"6162")]; r:.qetl.io.lift_reason; .qetl.io.restore_locks[]; r  ->  "ab"
.qetl.io.use_no_lock:{[opts]
    if[not `no_lock in key opts; :0b];
    h:$[`lock_reason in key opts; first opts`lock_reason; ""];
    if[count[h] and not all h in "0123456789abcdefABCDEF"; '"-lock_reason is not hex text: `uqs job backfill` encodes it"];
    if[count[h] mod 2; '"-lock_reason is not hex text: `uqs job backfill` encodes it"];
    .qetl.io.lift_locks $[count h; "c"$"X"$2 cut h; ""];
    1b}
