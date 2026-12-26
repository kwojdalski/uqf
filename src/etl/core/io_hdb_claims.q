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
/   - A reader of the partitions' files (the local transport) claims `table/date` for each date it reads,
/     in READ mode (below).
/ .
/ MODES (#3488). A claim is a WRITE (every claim above but a reader's) or a READ. Two reads of one resource
/ run at once; a write overlapping anything waits, and so does a read overlapping a write. A claim entry
/ says `read in a `mode` file; one without (a claim recorded before modes existed, or one whose mode is
/ not written yet) is a write - the reading that excludes more, so an old process never mistakes a write
/ for something it may share.
/ .
/ WRITERS GO FIRST. A write waiting behind reads would otherwise wait for as long as new reads kept
/ arriving, until its wait ran out. So a write that has to wait leaves a PENDING marker in the register
/ (p.<pid>.<n>, owned and with its resources, as a claim's entry is), and a new read overlapping it waits
/ behind it. The marker goes when the write is taken or gives up, and a dead writer's is removed as a dead
/ claim is. An exclusive taker needs none: it keeps the root lock while it waits, so no claim of either
/ mode begins.
/ .
/ A READER TAKES THE CLAIM FOR THE READ ALONE. A file it has taken out as a vector is its own from then on
/ (a writer's rename or new file leaves the vector as it was), so it gives the claim back before it
/ writes anything - holding it across its own write would be a second claim inside the first, below.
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
/   claim       take the root lock (waiting, with take_lock_file's reports, while an exclusive holder has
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
/ resource it needs in one claim, takes no exclusive hold inside one, and calls nothing that does. The one thing
/ that holds a claim across calls is an open stream (io_hdb_stream.q), and it does not nest either: its publish is a keyed write of
/ the same table, which claimed_as runs under the stream's claim (stream_covers) instead of taking another, and a writer's flush is
/ refused, and its finish first aborts the streams, rather than take the root inside one. The sym mutex is the one thing taken inside a claim, because it is a leaf that needs no
/ root lock.
/ .
/ A STOPPED SYM COMPACTION STOPS EVERY WRITER (#3498). `uqs data sym compact --apply` renames side files over live
/ columns and a new sym file, and records them first in <root>.sym-compact.json. Killed between the renames, the
/ root is half old and half new: a column enumerated against the old domain beside a domain that is the new one.
/ Any write, from any process, would then enumerate against a domain that does not match the columns it appends
/ to, and the compaction's own finish would rename over what that write put there. So while the journal exists
/ a claim, an exclusive take and the sym mutex are all REFUSED, naming the journal, except for the process that
/ declared itself the compaction (.qetl.io.compacting) - which is the one that finishes it. The check is made
/ holding the root lock (a claim, an exclusive take), so no write begins between the check and the hold.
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

/ Private: the entries of a register of one kind - c.<pid>.<n> for claims, p.<pid>.<n> for writers
/ waiting (pending) - leaving out the scratch names try_take and a breaker make beside them.
/ @private
.qetl.io.register_entries:{[reg;kind]
    / its last claim's give removes the register: gone, nobody holds one
    if[()~n:.qetl.job.bounded.state.listed reg; :()];
    n:n where {[kind;n] p:"." vs string n; (3=count p) and (enlist kind)~first p}[kind] each n;
    {[reg;n] reg,"/",string n}[reg] each n}

/ Private: a register's claim entries.
/ @private
.qetl.io.claim_entries:{[reg] .qetl.io.register_entries[reg;"c"]}

/ The modes a claim is taken in: a `read shares a resource with other reads, a `write with nothing.
.qetl.io.claim_modes:`read`write

/ Refuse what is not a claim mode.
/ @param mode the candidate, a symbol
/ @return mode
/ @throws error naming the modes
/ @eg .qetl.io.claim_mode_check `read  ->  `read
.qetl.io.claim_mode_check:{[mode]
    if[not mode in .qetl.io.claim_modes;
        '"hdb claim: the mode is ",(" or " sv string .qetl.io.claim_modes)," - not ",string mode];
    mode}

/ Private: a claim entry's mode: `read when its entry says so, else `write (see MODES).
/ @private
.qetl.io.claim_mode:{[e] $[(enlist "read")~@[read0;hsym `$e,"/mode";{[x] ()}]; `read; `write]}

/ The journal a sym compaction leaves while it is part way (scripts/hdb/sym.q), beside the root as its lock is.
/ @param root the HDB root, a file symbol
/ @return its path, absolute
/ @eg .qetl.io.compaction_journal `:/data/hdb  ->  "/data/hdb.sym-compact.json"
.qetl.io.compaction_journal:{[root] (neg[count ".write.lock"]_.qetl.io.hdb_lock root),".sym-compact.json"}

/ The journals of the compactions this process is itself, which it may pass: only scripts/hdb/sym.q adds one.
.qetl.io.compacting:`symbol$()

/ Why a root may not be written or claimed now: a sym compaction was stopped part way and is not this process's.
/ @param root the HDB root, a file symbol
/ @return "" when nothing stops a write, else the refusal naming the journal and how to finish it
/ @eg .qetl.io.compaction_refusal `:/tmp/uqf_eg_claims/no_compaction  ->  ""
.qetl.io.compaction_refusal:{[root]
    j:.qetl.io.compaction_journal root;
    if[(()~key hsym `$j) or (`$j) in .qetl.io.compacting; :""];
    "hdb claim: a sym compaction of ",.qetl.io.hdb_lock[root]," was stopped part way - ",j," lists the renames left, and every ",
        "write waits for it: run `uqs data sym compact --apply` to finish it"}

/ Private: the live entries of one kind in root's register held by others than pid that overlap res,
/ removing dead ones on the way.
/ @private
.qetl.io.live_overlapping:{[root;res;kind;pid]
    es:.qetl.io.register_entries[.qetl.io.hdb_claims root;kind];
    es:es where not .qetl.job.bounded.state.remove_if_stale each es;
    mine:{[pid;e] .qetl.job.bounded.state.owned_by[.qetl.job.bounded.state.read_owner e;pid]}[pid] each es;
    es:es where not mine;
    es where {[res;e] .qetl.io.claims_overlap[res;.qetl.io.claim_resources e]}[res] each es}

/ Private: what keeps a claim of `mode` on res from being taken: the live claims of other holders that
/ overlap it - for a read only their writes - and, for a read, the writers waiting on an overlapping
/ resource (WRITERS GO FIRST). Removes dead entries on the way. Called only holding the root lock. `pid`
/ is this caller's holder: its own entries never count against it.
/ @private
.qetl.io.claim_blockers:{[root;res;mode;pid]
    es:.qetl.io.live_overlapping[root;res;"c";pid];
    if[`write=mode; :es];
    (es where `write=.qetl.io.claim_mode each es),.qetl.io.live_overlapping[root;res;"p";pid]}

/ Private: give the root lock back that this process took for pid - its own, and no one else's (#3106). The root
/ lock is a take-and-give of an instant, but a holder slow enough to be judged dead has it broken and taken by
/ another, and a plain removal would take that one's. Already gone, or someone else's, is left alone.
/ @private
.qetl.io.gate_give:{[gate;pid] @[.qetl.job.bounded.state.release_lock_file[gate;];pid;{0b}]}

/ Claim resources of a root for a holder, to write, waiting up to `wait` while another holds an overlapping
/ claim or the root lock: claim_take_as for a `write.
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
.qetl.io.claim_take:{[root;res;wait;pid] .qetl.io.claim_take_as[root;res;`write;wait;pid]}

/ Claim resources of a root for a holder in a mode (MODES), waiting up to `wait` while what claim_blockers
/ names is in the way or another holds the root lock. A write that waits leaves a pending marker, which
/ holds new reads back until it is taken or gives up (WRITERS GO FIRST).
/ @param root the HDB root, a file symbol
/ @param res the resources (claim_check)
/ @param mode `read or `write
/ @param wait the longest to wait, a timespan
/ @param pid the holder: .z.i, or the process this one claims for
/ @return the claim's entry, for claim_give; "" when this process already holds the root exclusively
/ @throws error when the claim cannot be made within the wait, naming the holder in the way
/ @eg .qetl.io.claim_give .qetl.io.claim_take_as[`:/tmp/uqf_eg_claims/hdb;`$"trade/2026.01.02";`read;0D;.z.i]  ->  1b
.qetl.io.claim_take_as:{[root;res;mode;wait;pid]
    res:.qetl.io.claim_check res;
    mode:.qetl.io.claim_mode_check mode;
    gate:.qetl.io.hdb_lock root;
    / Already this process's exclusively (.qetl.io.locked): everything in it is, and there is nothing to record.
    if[(`$gate) in .qetl.io.holding; :""];
    reg:.qetl.io.hdb_claims root;
    w:(t;(t:.z.p)+wait;0Np);
    / a write's pending marker, "" until it first has to wait; given up however this call ends
    r:.qetl.io.claim_attempts[root;res;mode;pid;gate;reg;w];
    .qetl.io.claim_give r 2;
    if[not first r; 'r 1];
    r 1}

/ Private: claim_take_as's loop: (1b;entry;marker) once taken, (0b;error;marker) when refused - never a
/ throw, so the caller always learns the marker it must give up. The gate is held only for the length of
/ one attempt, by the process making it - .z.i, not `pid`, which names whose claim is recorded.
/ exclusive_take holds it for `pid`, across calls.
/ @private
.qetl.io.claim_attempts:{[root;res;mode;pid;gate;reg;w]
    marker:"";
    while[1b;
        took:.[{[gate;w] .qetl.job.bounded.state.take_lock_file[gate;0D|(w 1)-.z.p;.z.i]; 1b};(gate;w);{[e] e}];
        if[not 1b~took; :(0b;took;marker)];
        / decided holding the gate: no claim begins between this check and the record below
        if[count why:.qetl.io.compaction_refusal root; .qetl.io.gate_give[gate;.z.i]; :(0b;why;marker)];
        in_way:@[.qetl.io.claim_blockers[root;res;mode;];pid;{[e] (`err;e)}];
        if[(2=count in_way) and `err~first in_way; .qetl.io.gate_give[gate;.z.i]; :(0b;last in_way;marker)];
        if[0=count in_way;
            e:@[.qetl.io.claim_record[reg;res;mode;"c";];pid;{[e] (`err;e)}];
            .qetl.io.gate_give[gate;.z.i];
            if[`err~first e; :(0b;last e;marker)];
            .[{.qetl.job.bounded.state.lock_wait[x;y;z]};(`took;reg;w);::];
            :(1b;e;marker)];
        / a write that waits says so while it holds the gate, so no read decided after this one passes it
        if[(`write=mode) and ""~marker;
            m:@[.qetl.io.claim_record[reg;res;mode;"p";];pid;{[e] (`err;e)}];
            if[`err~first m; .qetl.io.gate_give[gate;.z.i]; :(0b;last m;marker)];
            marker:m];
        .qetl.io.gate_give[gate;.z.i];
        if[.z.p>w 1;
            .[{.qetl.job.bounded.state.lock_wait[x;y;z]};(`timed_out;first in_way;w);::];
            who:$[(enlist "p")~first "." vs last "/" vs first in_way; "a writer waiting for it is "; "held by "];
            msg:"hdb claim: could not claim ",(", " sv string res),$[`read=mode; " to read"; ""]," within ",string[(w 1)-w 0];
            :(0b;msg," - ",who,.qetl.job.bounded.state.owner_desc first in_way;marker)];
        w:.[{.qetl.job.bounded.state.lock_wait[x;y;z]};(`waiting;first in_way;w);w];
        @[system;"sleep 0.05";::]]}

/ Private: write a register entry - a claim (kind "c") or a writer's pending marker ("p"): its owner,
/ atomically with the directory, then a read's mode, then its resources. Until they are written the entry
/ reads as a write of everything (claim_mode, claim_resources): the reading that excludes more.
/ @private
.qetl.io.claim_record:{[reg;res;mode;kind;pid]
    e:reg,"/",kind,".",string[pid],".",string "j"$.z.p;
    / again: the last claim's give may remove the register between the make and the take (claim_give), and another claimant
    / have brought it back by now, so that it is there does not say the error is another. One that is stands after ten tries,
    / and one that cannot be listed at once: that was looked at again already (listed).
    i:0;
    while[not 0~r:.[{[reg;e;pid] .qetl.job.bounded.state.ensure_dir reg; .qetl.job.bounded.state.try_take[e;pid]};(reg;e;pid);{[e] e}];
        if[(10<=i+:1) or $[10h=type r; r like "cannot list *"; 0b]; '$[10h=type r; r; "hdb claim: could not record a claim at ",e]]];
    if[`read=mode; (hsym `$e,"/mode") 0: enlist "read"];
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

/ id -> an open stream's state: root, target, day, claim entry, staged path, rows so far, the largest chunk, the last sym
/ (io_hdb_stream.q). Here because stream_covers reads it, and a tool that loads only the claims has none open.
.qetl.io.streams:(`symbol$())!()

/ Is every resource under a table this process has a stream open on, on the root? The stream's claim (`table/*`) covers
/ them, so claimed_as runs the call under it rather than take a second claim inside the first: the publish of an open
/ stream is write_keyed, which claims its table.
/ @param root the HDB root
/ @param res a resource list
/ @return 1b when each names a table with an open stream holding a claim
/ @eg .qetl.io.stream_covers[`:/tmp/uqf_eg_stream;enlist `$"market_data/*"]  ->  0b
.qetl.io.stream_covers:{[root;res]
    held:{[r;i] s:first .qetl.io.streams i; $[(r~s`root) and 0<count s`claim; s`target; `]}[root] each key .qetl.io.streams;
    (0<count held) and all (`$first each "/" vs' string (),res) in held}

/ Run f . args holding a write claim on res, giving it up however f ends - waiting up to the writers' wait,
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
.qetl.io.claimed_within:{[root;res;wait;f;args] .qetl.io.claimed_as[root;res;`write;wait;f;args]}

/ Run f . args holding a READ claim on res (MODES), giving it up however f ends - waiting up to the
/ writers' wait, .qetl.io.lock_wait. What f returns must not reach back into the files: take each column
/ out as a vector inside f (A READER TAKES THE CLAIM FOR THE READ ALONE).
/ @param root the HDB root
/ @param res the resources
/ @param f the function
/ @param args its arguments, a list
/ @return what f returns
/ @throws what f throws, after the claim is given up; or the claim's own error after the wait
/ @eg .qetl.io.read_claimed[`:/tmp/uqf_eg_claims/hdb;`$"trade/2026.01.02";{x+1};enlist 1]  ->  2
.qetl.io.read_claimed:{[root;res;f;args] .qetl.io.read_claimed_within[root;res;.qetl.io.lock_wait[];f;args]}

/ read_claimed, waiting up to `wait` for the claim.
/ @param root the HDB root
/ @param res the resources
/ @param wait the longest to wait for the claim, a timespan
/ @param f the function
/ @param args its arguments, a list
/ @return what f returns
/ @throws what f throws, after the claim is given up; or the claim's own error after the wait
/ @eg .qetl.io.read_claimed_within[`:/tmp/uqf_eg_claims/hdb;`$"trade/2026.01.02";0D;{x+1};enlist 1]  ->  2
.qetl.io.read_claimed_within:{[root;res;wait;f;args] .qetl.io.claimed_as[root;res;`read;wait;f;args]}

/ Private: claimed_within or read_claimed_within, by mode.
/ @private
.qetl.io.claimed_as:{[root;res;mode;wait;f;args]
    if[.qetl.io.locks_lifted[]; .qetl.io.claim_check res; .qetl.io.claim_mode_check mode; :f . args];
    / an open stream of the table holds its claim until its publish: the publish runs under it, never a second claim inside it
    if[.qetl.io.stream_covers[root;res]; :f . args];
    e:.qetl.io.claim_take_as[root;res;mode;wait;.z.i];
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
    .qetl.job.bounded.state.take_lock_file[gate;wait;pid];
    if[count why:.qetl.io.compaction_refusal root; .qetl.io.gate_give[gate;pid]; 'why];
    while[count in_way:@[.qetl.io.claim_blockers[root;`$"*";`write;];pid;{[g;p;e] .qetl.io.gate_give[g;p]; 'e}[gate;pid]];
        if[.z.p>w 1;
            .qetl.io.gate_give[gate;pid];
            .[{.qetl.job.bounded.state.lock_wait[x;y;z]};(`timed_out;first in_way;w);::];
            '"hdb claim: could not take ",gate," within ",string[wait]," - a claim is held by ",
             (.qetl.job.bounded.state.owner_desc first in_way)];
        w:.[{.qetl.job.bounded.state.lock_wait[x;y;z]};(`waiting;first in_way;w);w];
        @[system;"sleep 0.05";::]];
    .[{.qetl.job.bounded.state.lock_wait[x;y;z]};(`took;gate;w);::];
    / the sym mutex shares the one deadline: it gets what is left of `wait`, and a refusal says the whole of it
    @[.qetl.job.bounded.state.take_lock_file[.qetl.io.hdb_sym_lock root;;pid];0D|(w 1)-.z.p;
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
    .qetl.job.bounded.state.release_lock_file[.qetl.io.hdb_sym_lock root;pid];
    .qetl.job.bounded.state.release_lock_file[.qetl.io.hdb_lock root;pid]}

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

/ The state of a lock or claim owner record as `uqs data locks` names it (scripts/hdb/locks.q): stale (its holder is
/ gone from this host), live (running here, in this pid space), other-host (another machine's, or another pid space on
/ this hostname: a pid means nothing here, whatever it looks like), unreadable (no owner record to judge).
/ @param o the owner record, as read_owner returns it
/ @return "stale", "live", "other-host" or "unreadable"
/ @eg .qetl.io.owner_state ()  ->  "unreadable"
.qetl.io.owner_state:{[o]
    $[()~o; "unreadable";
      not all `pid`host in key o; "unreadable";
      .qetl.job.bounded.state.owner_is_stale o; "stale";
      not lower[o`host]~lower string .z.h; "other-host";
      .qetl.job.bounded.state.foreign_pid_space o; "other-host";
      "live"]}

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

/ Private: .Q.en as a writer needs it. PeachQ's splayed set stores a nested symbol-list column (a route, a list of sources)
/ plain where .Q.en enumerated it, so the next batch, enumerated, would differ from what the partition holds
/ ('nyi on an append, "batch types differ" on a keyed write): there it is written plain every time.
/ @param root the HDB root
/ @param t the table
/ @return the table enumerated against the root's sym file
/ @private
.qetl.io.enum_rows:{[root;t]
    t:.Q.en[root;t];
    if[not .qetl.io.on_peachq; :t];
    c:where {(0h=type x) and (0<count x) and all (type each x) within 20 76h} each flip t;
    @[t;c;{value each x}]}

/ sym_locked, waiting up to `wait`: for TorQ's savedowns (uqs_hdb_fence.q), which wait longer than a uqf
/ writer before they fail.
/ @param root the HDB root
/ @param wait the longest to wait, a timespan
/ @param f the function
/ @param args its arguments, a list
/ @return what f returns
/ @eg .qetl.io.sym_locked_within[`:/tmp/uqf_eg_claims/hdb;0D;{x+1};enlist 1]  ->  2
.qetl.io.sym_locked_within:{[root;wait;f;args]
    if[.qetl.io.locks_lifted[] or (`$.qetl.io.hdb_lock root) in .qetl.io.holding; :.qetl.io.sym_judged[root;f;args]];
    if[count why:.qetl.io.compaction_refusal root; 'why];
    .qetl.job.bounded.state.with_lock_within[.qetl.io.hdb_sym_lock root;wait;.qetl.io.sym_guarded;(root;f;args)]}

/ Private: f, refused when a compaction journal exists once the sym mutex is held. The check before the wait
/ cannot see a journal written while this process waited (a compaction that took the mutex first and then died or
/ failed with its journal left), and enumerating into that half-renamed root is what the journal forbids (#3498).
/ @private
.qetl.io.sym_guarded:{[root;f;args]
    if[count why:.qetl.io.compaction_refusal root; 'why];
    .qetl.io.sym_judged[root;f;args]}

/ A SYM FILE THAT LOST ENTRIES GETS NO NEW ONES. A position names its symbol only while the sym file keeps every entry it had.
/ With the file missing, or an earlier and shorter copy, q enumerates the next batch into it at positions the stored partitions
/ already use, and every one of them then reads as other symbols, with no error anywhere. So whoever holds the sym mutex to
/ enumerate judges the file first (require_domain), a uqf write and a TorQ savedown alike.
/ .
/ The file only grows, so its size when it was last extended here, kept beside the root (<root>.write.size), is the proof
/ in the ordinary case: a size and one short read per enumeration. Only a file smaller than that, or a root with no
/ record yet, is judged by the partitions themselves (domain_past): a compaction, an emptied HDB and a restored one are smaller
/ and right. Without the mutex's holder writing it (a sym file extended by another tool, then cut back to no less than the record)
/ a loss is not seen; nor is another file of the same length or more: `uqs data sym check` and backups are for those.

/ How long the scan of a root's stored positions may take: it runs holding the sym mutex, on the first enumeration into a root with no
/ record. Past it the rest is taken as whole, said at WARN.
.qetl.io.domain_budget:0D00:01

/ Private: root's record -> the size it says, for a root whose record cannot be written.
/ @private
.qetl.io.domain_sizes:(`symbol$())!`long$()

/ Private: the size in bytes of a root's sym file, 0 when there is none.
/ @private
.qetl.io.domain_size:{[root] $[()~key f:` sv root,`sym; 0; hcount f]}

/ Private: the record beside the root, as a file symbol.
/ @private
.qetl.io.domain_record:{[root] hsym `$(-4_.qetl.io.hdb_lock root),"size"}

/ Private: f . args between the check of the sym file and the record of its new size.
/ @private
.qetl.io.sym_judged:{[root;f;args]
    .qetl.io.require_domain root;
    r:f . args;
    .qetl.io.record_domain root;
    r}

/ Refuse a root whose sym file holds fewer entries than its stored partitions need. Called holding the sym mutex, or the root.
/ Writes nothing, so a dry run may ask.
/ @param root the HDB root, a file symbol
/ @return ()
/ @throws error naming a column and what it needs
/ @eg .qetl.io.require_domain `:/no/such/hdb  ->  ()
.qetl.io.require_domain:{[root]
    size:.qetl.io.domain_size root;
    rec:.qetl.io.domain_record root;
    if[size>=0W^@[{"J"$first read0 x};rec;.qetl.io.domain_sizes rec]; :()];
    n:@[{count get x};` sv root,`sym;{[e] 0}];
    past:.qetl.io.domain_past[root;n];
    if[count past;
        '"hdb: the sym file holds ",string[n]," entries and ",past[0]," needs ",string[1+past 1],
            ": writing now would make stored symbols read as others. Put the HDB's own sym file back from a backup (`uqs data sym check` names what needs it): ",1_string root];
    ()}

/ Private: record the size of the root's sym file, when it is not the one recorded. A record that cannot be written is kept in this process.
/ @private
.qetl.io.record_domain:{[root]
    size:.qetl.io.domain_size root;
    rec:.qetl.io.domain_record root;
    if[size~@[{"J"$first read0 x};rec;{[e] 0N}]; :()];
    if[()~key root; :()];
    .qetl.io.domain_sizes[rec]:size;
    @[{[rec;size] rec 0: enlist string size}[rec];size;{[e] ()}];}

/ Private: the first stored position found at or past `n` of the root's sym domain, newest partition first, as (its table and
/ column; the position), or () when there is none. Splayed tables and flat columns only: a nested column is not opened, since one a
/ kill left torn crashes KDB-X when read. A column that cannot be read is another check's.
/ @private
.qetl.io.domain_past:{[root;n]
    until:.z.p+.qetl.io.domain_budget;
    par:` sv root,`par.txt;
    segs:root,$[()~key par; (); {[root;l] hsym `$$["/"=first l; l; (1_string root),"/",l]}[root] each l where 0<count each l:trim each read0 par];
    listed:{[p] k:key p; $[11h=type k; ` sv/:p,/:k where not k like ".*"; ()]};
    dirs:desc distinct raze listed each segs;
    i:0; past:();
    while[(i<count dirs) and 0=count past;
        if[.z.p>until;
            msg:"checked the sym file against ",string[i]," of ",string[count dirs]," partitions only: run `uqs data sym check` for the rest";
            .[{[m;d] .qetl.log.ch.warn[`storage;m;d]};(msg;enlist[`root]!enlist root);{[m;e] -2 m," (not logged: ",e,")";}[msg]];
            :()];
        d:dirs i;
        ts:$[()~key ` sv d,`.d; listed d; enlist d];
        past:raze 1 sublist p where 0<count each p:.qetl.io.table_past[n] each ts;
        i+:1];
    past}

/ Private: domain_past over one table directory.
/ @private
.qetl.io.table_past:{[n;dir]
    k:key dir;
    if[not 11h=type k; :()];
    cs:@[get;` sv dir,`.d;{[e] `symbol$()}];
    cs:cs where not (`$string[cs],\:"#") in k;
    tops:{[dir;c]
        v:@[get;` sv dir,c;{[e] ()}];
        if[not (type v) within 20 76h; :-1];
        if[not `sym~key v; :-1];
        / a parted column's distinct values come from its attribute, not its rows
        max "j"$$[`p=attr v; distinct v; v]}[dir] each cs;
    $[count w:where tops>=n; (("/" sv -2 sublist "/" vs string dir),".",string cs first w;tops first w); ()]}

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

/ Private: where the offline compression leaves its marker while it installs a column: a file beside the staging area, never in
/ the table directory (a stray file there made KDB-X refuse it). Its content is the path of the journal entry, which names the
/ backup holding the original. It is dropped once the install is verified, or when the entry is gone (compress_pending).
/ @private
.qetl.io.compress_marker:{[root;d;t] (neg[count ".write.lock"]_.qetl.io.hdb_lock root),".staging/compress/",string[d],".",string t}

/ Private: the journal entry of an unfinished offline compression of this table in this date, "" when none. The marker
/ is beside the staging area, never in the table directory: a stray file there made KDB-X refuse the directory ('parse).
/ Writes nothing, for a plan or a check; compress_pending also clears a marker that is stale.
/ @private
.qetl.io.compress_unfinished:{[root;d;t]
    m:.qetl.io.compress_marker[root;d;t];
    if[()~key hsym `$m; :""];
    j:first read0 hsym `$m;
    / an entry that says installed is a finished install whose marker a kill left (the compressor journals installed, then drops it)
    gone:$[()~key hsym `$j; 1b; 0<count ss[raze read0 hsym `$j;"\"state\":\"installed\""]];
    $[gone; ""; j]}
