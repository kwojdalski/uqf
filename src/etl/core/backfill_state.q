/ backfill_state.q - a bounded worker's state on disk (.qetl.job.bounded.state): its single-instance lock and who holds it,
/ the shared ledger lock, durable state files and the checkpoint. The contract a worker implements is bounded_contract.q's.

\d .

/ -------------------------------------------------------------------- LOCK

/ Did this run ask for no locks (.qetl.io.lift_locks)? A process global, never config: an exported
/ environment variable must not lift every lock of every process that reads it.
.qetl.job.bounded.state.locks_lifted:0b

/ Where lock files live: the status directory, one per deployment, as is a lock's runtime state.
.qetl.job.bounded.state.lock_dir:{[] .qetl.status.status_dir[]}

.qetl.job.bounded.state.lock_path:{[worker] (.qetl.job.bounded.state.lock_dir[]),"/",string[worker],".lock"}

/ A path as ONE shell word, whatever it holds. Unquoted, a lock under a path with a space split `mkdir` into three: it
/ made junk directories, failed, and the failure read as "held" until the wait ran out (#1168).
/ @param path a filesystem path
/ @return it single-quoted for sh, any single quote in it escaped
/ @eg .qetl.job.bounded.state.shell_word "/a b/c.lock"  ->  "'/a b/c.lock'"
.qetl.job.bounded.state.shell_word:{[path] "'",ssr[path;"'";"'\\''"],"'"}

/ Private: `key` of a directory that another process may remove: () once it is gone, which PeachQ's `key` throws 'io over as
/ it goes. One that is there and cannot be read is an error, never "nothing in it".
/ @private
.qetl.job.bounded.state.listed:{[dir] w:.z.p+0D00:00:01; while[10h=type r:@[{key hsym `$x};dir;{[e] e}]; if[.z.p>w; '"cannot list ",dir," (",r,")"]; @[system;"sleep 0.02";::]]; r}

/ mkdir -p, unless `key` finds the directory: each `system` forks this process (#2729).
/ @return dir, a directory as a string
/ @eg .qetl.job.bounded.state.ensure_dir "/tmp/uqf_ensure_dir_eg"  ->  "/tmp/uqf_ensure_dir_eg"
.qetl.job.bounded.state.ensure_dir:{[dir] if[()~.qetl.job.bounded.state.listed dir; system"mkdir -p ",.qetl.job.bounded.state.shell_word dir]; dir}

/ Private: take one lock directory, atomically WITH its owner record - 0 when
/ this call made the lock, 1 when it exists already (or another took it first).
/ A lock that cannot be made at all - its directory is not writable - throws:
/ read as 1 it was reported as held by "an unrecorded holder" and waited on.
/ .
/ THE OWNER IS NEVER ABSENT. A lock made by `mkdir` and then given its owner
/ is two steps, and a process stopped between them (KDB-X turns SIGTERM into
/ an 'os in whatever system call is in flight) left an ownerless lock - which
/ is read as live, so it wedged the destination for every later run (#2679).
/ The owner is written inside a fresh sibling directory, which is then
/ renamed into the lock path: rename is atomic, so the lock exists complete or
/ not at all. An interrupt before the rename leaves only the sibling
/ (`<lock>.<pid>.<n>`), which is not a lock and which nothing reads.
/ Only the rename (move_lock) forks (#2729): the owner write makes the
/ sibling, and a refused one is removed in-process, as nothing reads it.
/ @private
.qetl.job.bounded.state.try_take:{[path;pid]
    tmp:path,".",string[.z.i],".",string "j"$.z.p;
    made:@[{[tmp;pid] .qetl.job.bounded.state.write_owner_as[tmp;pid]; ""}[tmp];pid;{[e] $[count e; e; "os"]}];
    / an interrupt mid-write ('os, as SIGTERM gives) is a lock not taken (1, below); any other failed
    / write is an error, named: a full disk read as 1 was "already running" and waited on (#3389)
    if[count[made] and not (made~"os") or made like "*nterrupted*";
        dir:$[not any path="/"; "."; 0=i:last where path="/"; "/"; i#path];
        .qetl.job.bounded.state.refuse[$[@[{system"test -w ",.qetl.job.bounded.state.shell_word x; 1b};dir;{[e] 0b}];
            "lock: cannot write a lock's owner record - is the disk full? ";
            "lock: cannot create a lock - is its directory writable? "],path," (",made,")"]];
    rc:$[count made; 1; .qetl.job.bounded.state.move_lock[tmp;path]];
    if[rc<>0; {@[hdel;x;{[e] ::}]} each hsym `$(.qetl.job.bounded.state.owner_file tmp;tmp)];
    rc}

/ Private: throw msg, logging it whole first. q keeps 254 characters of a thrown
/ string, and a lock's path and holder ran past that: the hint after them was cut
/ off. So each refusal puts what to do before the path, and the log has the rest.
/ @private
.qetl.job.bounded.state.refuse:{[msg]
    if[254<count msg; .[{.qetl.log.ch.err[x;y;z]};(`storage;"refused";enlist[`error]!enlist msg);::]];
    'msg}

/ Private: wait for done . args, a second at most: a SIGTERM fails q's call ('os), not the command it started. Believed, a
/ lock removed was kept and one taken disowned. An error is another look: PeachQ's `key` throws 'io as a directory goes.
/ @private
.qetl.job.bounded.state.settled:{[done;args] w:.z.p+0D00:00:01; while[(not r:.[done;args;{[e] 0b}]) and .z.p<w]; r}

/ Private: remove a lock directory and everything in it - again, if a call that failed left it there with its owner.
/ @private
.qetl.job.bounded.state.rm_lock:{[path]
    o:.qetl.job.bounded.state.read_owner path; cmd:"rm -rf ",.qetl.job.bounded.state.shell_word[path];
    if[not @[{system x; 1b};cmd;{[e] 0b}];
        if[not .qetl.job.bounded.state.settled[{[p;o] (()~key hsym `$p) or not o~.qetl.job.bounded.state.read_owner p};(path;o)]; system cmd]];}

/ Private: rename `from` to `to`, a name nobody else makes, unless something is there already (perl checks first: a
/ rename onto an EMPTY directory, an older version's lock, would succeed). 0 when moved, 1 otherwise.
/ @private
.qetl.job.bounded.state.move_lock:{[from;to]
    out:@[system;"(perl -e 'exit 1 if -e $ARGV[1]; rename($ARGV[0],$ARGV[1]) or exit 1' ",(" " sv .qetl.job.bounded.state.shell_word each (from;to))," 2>/dev/null; echo $?)";{[e] ()}];
    $[count out; `long$not (enlist "0")~last out; `long$not .qetl.job.bounded.state.settled[{[f] ()~key hsym `$f};enlist from]]}

/ ------------------------------------------------- LOCK OWNERSHIP
/ .
/ A lock records WHO holds it, and these are the functions that read that
/ back. Until #490 the record was written and never read by anything but a
/ test: there is no .z.exit handler anywhere in this tree, so nothing
/ released a lock when a process ended, and a worker that finished cleanly -
/ or was killed, or threw - blocked every later run of itself until an
/ operator found the directory and removed it by hand. The refusal they got
/ meanwhile said the worker "is already running", which the code had never
/ checked.

/ The file inside a lock directory that names its holder.
/ @param path the lock directory
/ @return the path of the owner file inside it
/ @eg .qetl.job.bounded.state.owner_file["/tmp/x.lock"]  ->  "/tmp/x.lock/owner"
.qetl.job.bounded.state.owner_file:{[path] path,"/owner"}

/ Record who holds a lock.
/ .
/ HOST as well as pid, because a pid means nothing off the machine that
/ issued it. Without the host a lock left on a shared status directory by
/ another box could be broken here on the strength of a number that happens
/ to match some unrelated local process. And the PID SPACE beside the host,
/ because a hostname is not a machine: two containers or cloned VMs can share
/ one, and a status directory, with separate pid numbering (#2986).
/ @param path the lock directory
/ @return the owner file's path
/ @eg .qetl.job.bounded.state.write_owner["/tmp/x.lock"]
.qetl.job.bounded.state.write_owner:{[path] .qetl.job.bounded.state.write_owner_as[path;.z.i]}

/ write_owner, naming another process on this host as the holder: for a lock
/ taken on behalf of a process that is not q - uqs data migrate holds an HDB
/ root's lock across several q calls and its own exchange (#1168), so the
/ holder whose death makes the lock stale is the migration, not the short-
/ lived q that took it.
/ @param path the lock directory
/ @param pid the holder's process id on this host
/ @return the owner file's path
/ @eg .qetl.job.bounded.state.write_owner_as["/tmp/x.lock";.z.i]
.qetl.job.bounded.state.write_owner_as:{[path;pid]
    (hsym `$.qetl.job.bounded.state.owner_file[path]) 0: enlist .j.j `pid`started`host`pid_space`op!("j"$pid;.z.p;string .z.h;.qetl.job.bounded.state.pid_space;@[{.qetl.job.bounded.state.holder_op[]};::;""]);
    .qetl.job.bounded.state.owner_file[path]}

/ The holder recorded inside a lock, or () when there is none to read.
/ .
/ AN UNREADABLE OWNER IS NOT AN ABSENT ONE. try_take makes the lock and its
/ owner in one atomic rename, so a lock with no owner file is one an older
/ version made between its mkdir and its owner write - or a foreign directory -
/ and it is live, not stale (remove it by hand if its writer is known dead).
/ Every caller here treats () as "assume held".
/ @param path the lock directory
/ @return the parsed owner dictionary, or ()
/ @eg .qetl.job.bounded.state.read_owner["/tmp/nonexistent.lock"]  ->  ()
.qetl.job.bounded.state.read_owner:{[path] @[{.j.k first read0 hsym `$x};.qetl.job.bounded.state.owner_file[path];{[e] ()}]}

/ Is a process with this id running on this host?
/ .
/ `ps -p` rather than `kill -0`: kill reports EPERM for a live process owned
/ by another user, which arrives here looking exactly like "no such process".
/ ANYTHING UNREADABLE COUNTS AS ALIVE - breaking a live lock lets two instances
/ advance one checkpoint, failing to break a stale one costs an `rm -rf` - so
/ only `ps`'s own exit 1 is dead, never a shell's 127 for no `ps` (#3151). A
/ zombie (state Z) has exited, only unreaped, so it is dead, as in uqs.liveness.
/ @param pid the process id
/ @return 1b when a process with that id runs here
/ @eg .qetl.job.bounded.state.pid_alive .z.i  ->  1b
.qetl.job.bounded.state.pid_alive:{[pid]
    out:@[system;"(ps -o stat= -p ",string["j"$pid]," 2>/dev/null; echo $?)";{[e] ()}];  / one subshell: q reads only the last command's output
    $[0=count out; 1b; (enlist "1")~last out; 0b; not (enlist "0")~last out; 1b; not "Z"=first (trim first out),"?"]}

/ The space this machine's pids are numbered in: its boot id and pid namespace,
/ `<boot id>/pid:[<inode>]`, read from Linux's /proc once, at load - or "" where
/ there is no /proc (macOS), and the host alone names the machine, as it did
/ before (#2986). The q side of `uqs.liveness.local_pid_space`.
/ @private
.qetl.job.bounded.state.pid_space:{[]
    if[()~key `:/proc/sys/kernel/random/boot_id; :""];
    out:@[system;"cat /proc/sys/kernel/random/boot_id 2>/dev/null; readlink /proc/self/ns/pid 2>/dev/null";{[e] ()}];
    $[(2=count out) and all 0<count each out; out[0],"/",out 1; ""]}[]

/ Private: was a lock owner written in this machine's pid space - or does
/ either side have none (an older version's owner, or macOS), so the host
/ alone decides, as before (#2986)?
/ @private
.qetl.job.bounded.state.same_pid_space:{[o]
    rec:$[`pid_space in key o; o`pid_space; ""];
    here:.qetl.job.bounded.state.pid_space;
    $[(rec~"") or (rec~0n) or here~""; 1b; rec~here]}

/ Private: an owner on this host but in another pid space - was it recorded
/ before this pid space began, the start of its pid 1? Then it is this
/ machine before a reboot or this container before its restart, and gone
/ (#2497). Recorded since, or either time unreadable: another machine sharing
/ the hostname, live (#2986). The q side of `uqs.liveness.predates_pid_space`.
/ @private
.qetl.job.bounded.state.predates_pid_space:{[o]
    recorded:$[`started in key o; @["P"$;o`started;{[e] 0Np}]; 0Np];
    if[null recorded; :0b];
    began:.qetl.job.bounded.state.pid_started 1;
    $[null began; 0b; recorded<began]}

/ Private: an owner on this host in another, live pid space? Said in a
/ refusal, since its pid may look dead here and yet it is not broken.
/ @private
.qetl.job.bounded.state.foreign_pid_space:{[o]
    if[not all `host`pid_space in key o; :0b];
    if[not 10h=type o`pid_space; :0b];
    (lower[o`host]~lower string .z.h) and not .qetl.job.bounded.state.same_pid_space[o]}

/ When this process first loaded this file: a lock owner naming this pid but
/ started earlier was written by a predecessor whose number this process now
/ has (#2497). Kept across a reload, since a later value would make a lock
/ this process took in between look like a predecessor's.
/ @private
.qetl.job.bounded.state.loaded_at:@[get;`.qetl.job.bounded.state.loaded_at;{[e] .z.p}]

/ Private: does a lock owner name THIS pid on this host, recorded before this
/ process began? That holder is gone - only its number lives on, in the
/ process asking - which a restarted container makes the usual case: its
/ worker is pid 1 again (#2497). An owner without a readable `started`
/ is not judged here.
/ @private
.qetl.job.bounded.state.held_by_predecessor:{[o]
    if[not ("j"$o`pid)=.z.i; :0b];
    if[not `started in key o; :0b];
    started:@["P"$;o`started;{[e] 0Np}];
    $[null started; 0b; started<.qetl.job.bounded.state.loaded_at]}

/ Private: when the process now numbered `pid` started, in UTC, or 0Np when
/ that cannot be read - no `ps`, a `ps` without `lstart`, or no such process.
/ `ps` rather than /proc so it reads the same on macOS. `lstart` is local
/ time truncated to the second, so never later than the real start: compared
/ with a lock's `started` it can only err towards "the same process". The
/ q side of `uqs.liveness.process_started`.
/ @private
.qetl.job.bounded.state.pid_started:{[pid]
    out:@[system;"LC_ALL=C ps -o lstart= -p ",string["j"$pid]," 2>/dev/null";{[e] ()}];
    w:{x where 0<count each x} " " vs " " sv out;
    if[5<>count w; :0Np];
    m:1+("Jan";"Feb";"Mar";"Apr";"May";"Jun";"Jul";"Aug";"Sep";"Oct";"Nov";"Dec")?w 1;
    if[12<m; :0Np];
    local:"P"$w[4],".",(-2#"0",string m),".",(-2#"0",w 2),"D",w 3;
    / an ambiguous fall-back span (an hour, or Lord Howe's half): the earliest reading, `lstart` may only err early
    $[null local; 0Np; [g:gtime local; c:g-0D00:30 0D01; min g,c where local=ltime each c]]}

/ Private: does a lock owner name a live pid on this host that started AFTER
/ the owner was recorded? A newcomer given the dead holder's number (#2692) -
/ `held_by_predecessor` where it is another process, read from `ps` as
/ `uqs.liveness.process_gone` does. Either time unreadable: live.
/ @private
.qetl.job.bounded.state.held_by_newcomer:{[o]
    if[not `started in key o; :0b];
    recorded:@["P"$;o`started;{[e] 0Np}];
    if[null recorded; :0b];
    began:.qetl.job.bounded.state.pid_started[o`pid];
    $[null began; 0b; began>recorded]}

/ Private: does an owner record name `pid` here - this host AND pid space? A
/ container sharing the hostname numbers its own pids (#3151).
/ @private
.qetl.job.bounded.state.owned_by:{[o;pid]
    $[()~o; 0b; not all `pid`host in key o; 0b;
      (("j"$pid)="j"$o`pid) and (lower[o`host]~lower string .z.h) and .qetl.job.bounded.state.same_pid_space o]}

/ Is this lock left behind by a process that is gone?
/ .
/ Four ways to answer no, and every one of them is the safe direction:
/ .
/   no owner file       the holder is mid-acquire - mkdir and the owner write
/                       are two steps - so the lock is live
/   no pid or host      written by a version that recorded neither; not ours
/                       to judge
/   another host        a pid is meaningless off the machine that issued it;
/                       compared without case, since .z.h is lower-case on
/                       macOS and a non-q writer's hostname need not be (#726);
/                       so is a recorded pid space not this one's, unless it
/                       was recorded before this pid space's pid 1 began -
/                       this host before a reboot, a container before its
/                       restart - when it is stale (#2986); once another
/                       machine's holder is known dead, remove the lock by hand
/   the pid is running  it holds the lock - unless the process now carrying
/                       that number began after the lock was taken, when the
/                       holder is gone and only its number was reused: this
/                       process's own (#2497), or any other (#2692)
/ @param path the lock directory
/ @return 1b when the recorded holder is gone from this host
/ @eg .qetl.job.bounded.state.lock_is_stale["/tmp/nonexistent.lock"]  ->  0b
.qetl.job.bounded.state.lock_is_stale:{[path] .qetl.job.bounded.state.owner_is_stale .qetl.job.bounded.state.read_owner[path]}

/ Private: lock_is_stale, for an owner record already read.
/ @private
.qetl.job.bounded.state.owner_is_stale:{[o]
    $[()~o;                          0b;
      not all `pid`host in key o;    0b;
      not lower[o`host]~lower string .z.h; 0b;
      not .qetl.job.bounded.state.same_pid_space[o]; .qetl.job.bounded.state.predates_pid_space[o];
      .qetl.job.bounded.state.held_by_predecessor[o]; 1b;
      not .qetl.job.bounded.state.pid_alive o`pid; 1b;
      .qetl.job.bounded.state.held_by_newcomer[o]]}

/ Private: remove the lock at `path` if its holder is gone - by moving it aside
/ to a name of this process's own first, then removing it only if the owner it
/ carries is the one judged dead, and putting it back otherwise. Between a
/ judgement and an `rm` the lock can be removed by another breaker and taken
/ afresh; an `rm` acting on the old judgement then removed a LIVE lock (#2986).
/ The move is atomic, and what it moved is re-read where nobody else looks.
/ If the put-back finds the path taken meanwhile, the moved lock is dropped:
/ its holder had already lost it to the breaker that moved it.
/ @private
/ @return 1b when this call removed the lock
.qetl.job.bounded.state.remove_if_stale:{[path]
    o:.qetl.job.bounded.state.read_owner path;
    if[not .qetl.job.bounded.state.owner_is_stale o; :0b];
    tomb:path,".tomb.",string[.z.i],".",string "j"$.z.p;
    if[0<>.qetl.job.bounded.state.move_lock[path;tomb]; :0b];
    if[o~.qetl.job.bounded.state.read_owner tomb; .qetl.job.bounded.state.rm_lock tomb; :1b];
    if[0<>.qetl.job.bounded.state.move_lock[tomb;path]; .qetl.job.bounded.state.rm_lock tomb];
    0b}

/ Break a stale lock, if it is still stale - without ever removing a live one.
/ .
/ THE RACE THIS CLOSES. Two waiters read the same dead owner and both decide
/ to break. The first removes it and takes the lock afresh; the second, acting
/ on what it read before, then removed the FIRST one's live lock - two holders.
/ Breaking is therefore serialised behind its own mutex, `<lock>.break`, and
/ staleness is re-read while holding it. That re-read cannot go stale before
/ the removal: a lock directory with a dead owner cannot be taken by anyone
/ (mkdir fails while it exists), and no one else can be breaking it.
/ .
/ A breaker that dies while holding `.break` leaves it behind; it records an
/ owner like any lock, so the next breaker clears it when that owner is gone.
/ Two breakers can judge that dead `.break` together, so it - and the lock -
/ is removed through remove_if_stale, which never removes one taken afresh
/ since it was judged (#2986).
/ @param path the lock directory
/ @return 1b when this call removed the lock
/ @eg .qetl.job.bounded.state.break_stale "/tmp/nonexistent.lock"  ->  0b
.qetl.job.bounded.state.break_stale:{[path]
    b:path,".break";
    / a dead breaker's `.break` is cleared and then taken here, so the break goes on now:
    / giving up after clearing it refused this run as "already running" a dead pid (#3389)
    if[0<>.qetl.job.bounded.state.try_take[b;.z.i];
        if[not .qetl.job.bounded.state.remove_if_stale[b]; :0b];
        if[0<>.qetl.job.bounded.state.try_take[b;.z.i]; :0b]];
    broke:.qetl.job.bounded.state.remove_if_stale[path];
    .qetl.job.bounded.state.rm_lock[b];
    broke}

/ How a refusal or a timeout describes the holder it found.
/ .
/ PARENTHESISE THE CALL at every use site - `" by ",(owner_desc path),"..."`.
/ q evaluates right to left, so the obvious spelling without them reads as
/ owner_desc[path,"..."], which looks up the owner of a path with the rest of
/ the error message glued onto it, reports "an unrecorded holder", and eats
/ the remainder of the message. It throws nothing and fails no parse.
/ @param path the lock directory
/ @return a phrase naming the holder, for an error message
/ @eg .qetl.job.bounded.state.owner_desc["/tmp/nonexistent.lock"]  ->  "an unrecorded holder (no owner file; if no process uses it, remove /tmp/nonexistent.lock)"
.qetl.job.bounded.state.owner_desc:{[path]
    o:.qetl.job.bounded.state.read_owner[path];
    / mid-acquire for a moment; one that stays ownerless was left by an older version or is a
    / foreign directory, and never clears by itself - so the way out is named, not "wait" (#3404)
    if[()~o; :"an unrecorded holder (no owner file; if no process uses it, remove ",path,")"];
    "pid ",string["j"$o`pid],
        $[`host in key o; " on ",o`host; ""],
        $[.qetl.job.bounded.state.foreign_pid_space[o]; " in another pid space (",o[`pid_space],")"; ""],
        $[`started in key o; ", started ",o`started; ""],$[`op in key o; $[count o`op; " (",o[`op],")"; ""]; ""]}

/ What a refused wait says of the holder (#3506): running only for a live pid in this host and pid space.
/ @private
.qetl.job.bounded.state.holder_word:{[path] o:.qetl.job.bounded.state.read_owner[path]; $[()~o; "its holder is not recorded";
    .qetl.job.bounded.state.owned_by[o;o`pid] and .qetl.job.bounded.state.pid_alive o`pid; "its holder is still running"; "its holder cannot be shown to be gone from here"]}

/ Take an exclusive single-instance lock, or refuse to start
/ .
/ .
/ One instance per worker keeps the checkpoint PRIVATE to it: no shared cursor, no claim
/ expiry for dead instances, and double-processing impossible rather than unlikely.
/ .
/ try_take's rename is the atomic step, not `if[not exists; create]`, a race
/ two workers starting together could both win: exactly one rename succeeds.
/ With locks lifted (.qetl.io.lift_locks) nothing is taken: the path comes back.
/ @param worker the worker's name
/ @return the lock path
/ @throws error if another instance already holds the lock
/ @eg .qetl.job.bounded.state.acquire_lock[`markout_backfill]
.qetl.job.bounded.state.acquire_lock:{[worker]
    if[.qetl.job.bounded.state.locks_lifted; :.qetl.job.bounded.state.lock_path worker];
    dir:.qetl.job.bounded.state.lock_dir[];
    .qetl.job.bounded.state.ensure_dir dir;
    path:.qetl.job.bounded.state.lock_path[worker];
    rc:.qetl.job.bounded.state.try_take[path;.z.i];
    / A lock whose holder is gone from this host is BROKEN AND RETAKEN rather than reported (#490):
    / nothing releases a lock when a process ends, so an exit, a kill or a throw each left one behind.
    if[rc<>0;
        if[.qetl.job.bounded.state.lock_is_stale[path];
            .[{.qetl.log.ch.info[`lifecycle;y;(enlist[`worker]!enlist x),z]};
                (worker;"breaking a stale lock - its holder is gone";
                 `path`holder!(path;.qetl.job.bounded.state.owner_desc[path]));::];
            .qetl.job.bounded.state.break_stale[path];
            / Retake it through the same atomic take. Losing THIS race means
            / another process got in first, and the refusal below - now
            / describing that live holder - is the right answer.
            rc:.qetl.job.bounded.state.try_take[path;.z.i]]];
    if[rc<>0;
        .qetl.job.bounded.state.refuse["acquire_lock: ",string[worker]," is already running - refusing a second instance, ",
         "as two would advance one private checkpoint; held by ",(.qetl.job.bounded.state.owner_desc[path])," at ",path]];
    / The owner went in with the lock (try_take), so the next process can tell
    / a live lock from one this process left behind. READ BACK by
    / lock_is_stale above; it was write-only until #490.
    .[{.qetl.log.ch.dbg[`lifecycle;y;(enlist[`worker]!enlist x),z]};(worker;"lock acquired";enlist[`path]!enlist path);::];
    path}

/ Release the lock. Safe when not held, so cleanup after a refusal is safe: only this process's own is removed (#3106).
.qetl.job.bounded.state.release_lock:{[worker]
    if[.qetl.job.bounded.state.locks_lifted; :.qetl.job.bounded.state.lock_path worker];
    path:.qetl.job.bounded.state.lock_path[worker];
    @[.qetl.job.bounded.state.release_lock_file[path;];.z.i;{0b}];
    .[{.qetl.log.ch.dbg[`lifecycle;y;(enlist[`worker]!enlist x),z]};(worker;"lock released";enlist[`path]!enlist path);::];
    path}

/ Is the lock currently held? For diagnostics and tests, not for gating -
/ gating on this would reintroduce the race acquire_lock avoids.
.qetl.job.bounded.state.lock_held:{[worker] not () ~ @[{key hsym `$x};.qetl.job.bounded.state.lock_path[worker];{()}]}

/ ------------------------------------------------------------ LEDGER LOCK

/ How long to wait for another process to finish its write before giving up.
/ .
/ Bounded rather than indefinite: a lock left behind by a process that died
/ mid-write would otherwise wedge every worker on the host forever, and a
/ loud failure after five seconds beats a silent hang.
.qetl.job.bounded.state.file_lock_wait:0D00:00:05

/ Where a named ledger's mutex lives.
/ @param name the ledger's name, e.g. `etl_coverage
/ @return the lock directory path
/ @eg .qetl.job.bounded.state.file_lock_path `etl_coverage
.qetl.job.bounded.state.file_lock_path:{[name] (.qetl.job.bounded.state.lock_dir[]),"/",string[name],".lock"}

/ Run `f . args` holding a named ledger's mutex, releasing it however f ends.
/ .
/ DISTINCT FROM acquire_lock above, which guards one INSTANCE of one worker
/ and deliberately REFUSES when the lock is held - the right answer when a
/ second instance would corrupt a private checkpoint. This is a short
/ critical section that several processes legitimately contend for, so it
/ WAITS instead.
/ .
/ try_take is the atomic step here for the same reason it is there.
/ .
/ ARGS ARE A SEPARATE PARAMETER, and that is not stylistic. The obvious
/ spelling - with_file_lock[name] {[x] ...}[value] - defers nothing: a
/ fully-applied projection in q is a CALL, so the body would run BEFORE this
/ function is entered and the lock would protect nothing. The first version
/ of the coverage ledger made exactly that mistake, and it was invisible
/ from outside because the writes still happened and still persisted; only
/ the mutual exclusion was missing.
/ .
/ The result is captured as (ok; value) so a throw inside f still releases
/ the lock before being re-thrown. An error path that skips the release is
/ how one failed write wedges every later one.
/ @param name the ledger to lock, e.g. `etl_coverage
/ @param f the function to run under the lock
/ @param args its arguments, as a list
/ @return whatever f returns
/ @throws error when the lock cannot be taken within file_lock_wait
/ @eg .qetl.job.bounded.state.with_file_lock[`etl_coverage;{[n] n};enlist 1]
.qetl.job.bounded.state.with_file_lock:{[name;f;args]
    .qetl.job.bounded.state.ensure_dir .qetl.job.bounded.state.lock_dir[];
    .qetl.job.bounded.state.with_lock_within[.qetl.job.bounded.state.file_lock_path[name];.qetl.job.bounded.state.file_lock_wait;f;args]}

/ What a refusal calls the lock it could not take (#3106): an HDB root's write lock, its sym mutex, or - any
/ other path - a ledger's mutex, told by the names .qetl.io.hdb_lock and .qetl.io.hdb_sym_lock give them.
/ @param path the lock directory
/ @return "hdb root lock", "hdb sym mutex" or "ledger lock"
/ @eg .qetl.job.bounded.state.lock_kind "/data/hdb.write.sym"  ->  "hdb sym mutex"
.qetl.job.bounded.state.lock_kind:{[path]
    $[path like "*.write.lock"; "hdb root lock"; path like "*.write.sym"; "hdb sym mutex"; "ledger lock"]}

/ Take the lock at path for a holder, waiting up to wait while a live one
/ has it and breaking a dead one at once: with_lock_within's acquisition on its
/ own, for a holder that keeps the lock beyond one q call. uqs data migrate
/ holds an HDB root's across its q stage and its own exchange (#1168) by
/ having q take it here, naming the migration as the holder - so the path,
/ the owner record and the staleness rule are q's, and a migration killed
/ mid-way leaves a lock the next q writer breaks.
/ @param path the lock directory; its parent must exist
/ @param wait the longest to wait for it, a timespan
/ @param pid the holder's process id on this host: .z.i, or the process
/   this one takes it for
/ @return path
/ @throws error when the lock cannot be taken within wait
/ @eg .qetl.job.bounded.state.release_lock_file[;.z.i] .qetl.job.bounded.state.take_lock_file["/tmp/uqf_eg_take.lock";0D00:00:01;.z.i]  ->  1b
.qetl.job.bounded.state.take_lock_file:{[path;wait;pid]
    w:(.z.p;.z.p+wait;0Np); / started, deadline, last report: a wait is reported by lock_wait.q, when loaded (#3076)
    / Each pass forks (try_take's rename, lock_is_stale's two ps, the sleep), so the
    / sleep doubles from 10ms to a twentieth of the wait, at most 250ms: a backfill
    / waiting minutes behind a compression no longer forks ~100 times a second (#3404).
    nap:0.01;
    top:0.01|0.25&(`long$wait)%20*1e9;
    while[0<>.qetl.job.bounded.state.try_take[path;pid];
        / Same staleness rule as acquire_lock, and it matters MORE here: this mutex is SHARED, so one
        / process dying mid-write used to wedge the ledger for every worker on the host. Breaking it
        / turns that into a pause and a log line.
        stale:.qetl.job.bounded.state.lock_is_stale[path];
        broke:$[stale; .qetl.job.bounded.state.break_stale[path]; 0b];
        / The deadline and the sleep hold on every pass that did not just break
        / the lock, stale or not: a break that cannot proceed - an ownerless
        / `.break` left by a breaker killed between its mkdir and its owner
        / write - otherwise spun here forever at full CPU, ignoring wait (#2434).
        if[not broke;
            if[.z.p>w 1; .[{.qetl.job.bounded.state.lock_wait[x;y;z]};(`timed_out;path;w);::];
                .qetl.job.bounded.state.refuse[.qetl.job.bounded.state.lock_kind[path],": could not take the lock within ",string[wait],
                 $[stale; " - its holder is gone but it could not be broken (remove ",path,".break if left behind)";
                     " - ",.qetl.job.bounded.state.holder_word[path],": ",path],"; held by ",.qetl.job.bounded.state.owner_desc[path]]];
            w:.[{.qetl.job.bounded.state.lock_wait[x;y;z]};(`waiting;path;w);w];
            @[system;"sleep ",.qetl.job.bounded.state.shell_word string nap;::];
            nap:top&2*nap]];
    .[{.qetl.job.bounded.state.lock_wait[x;y;z]};(`took;path;w);::];
    / the holder went in with the lock (try_take), so a dead one's is broken, never waited on (#2679)
    path}

/ Give up a lock take_lock_file took for pid - and only that one. A lock
/ already gone is not an error (a holder that died was broken, and is not
/ this caller); a lock held by anyone else is, and is left in place.
/ @param path the lock directory
/ @param pid the holder it was taken for
/ @return 1b when this call removed it, 0b when it was already gone
/ @throws error when the lock is held by another process or host
/ @eg .qetl.job.bounded.state.release_lock_file["/tmp/uqf_eg_nonexistent.lock";.z.i]  ->  0b
.qetl.job.bounded.state.release_lock_file:{[path;pid]
    if[()~key hsym `$path; :0b];
    if[not .qetl.job.bounded.state.owned_by[.qetl.job.bounded.state.read_owner path;pid];
        .qetl.job.bounded.state.refuse["release_lock_file: left in place - held by ",(.qetl.job.bounded.state.owner_desc[path]),
         ", not pid ",string["j"$pid]," on ",string[.z.h],", at ",path]];
    .qetl.job.bounded.state.rm_lock[path];
    1b}

/ with_file_lock's critical section, at any lock path and with any wait: for
/ a lock that belongs beside the thing it guards rather than in this
/ deployment's status directory - an HDB root's (#1083), which every process
/ writing that root must share whatever its own status directory - and
/ whose holder may be busy, not stuck, for more than seconds.
/ @param path the lock directory; its parent must exist
/ @param wait the longest to wait for it, a timespan
/ @param f the function to run under the lock
/ @param args its arguments, as a list
/ @return whatever f returns
/ @throws error when the lock cannot be taken within wait
/ @eg .qetl.job.bounded.state.with_lock_within["/tmp/uqf_eg.lock";0D00:00:01;{[n] n};enlist 1]  ->  1
.qetl.job.bounded.state.with_lock_within:{[path;wait;f;args]
    .qetl.job.bounded.state.take_lock_file[path;wait;.z.i];
    r:@[{[fa] (1b; (fa 0) . fa 1)};(f;args);{[e] (0b;e)}];
    / only this call's own lock: one broken as stale and taken by another meanwhile is theirs (#3106). f's own
    / error comes first; a lock lost under a body that finished is an error of its own
    g:@[{(1b;.qetl.job.bounded.state.release_lock_file[x;.z.i])};path;{(0b;x)}];
    if[not first r; 'last r];
    if[not first g; 'last g];
    last r}

/ Refuse a durable table whose columns have the expected names but not the
/ expected types (#1101), naming each. A general column (" ") in `want`, or
/ an empty general one read back, is not compared: it has no single type.
/ A POPULATED general one read back is: it was not checked for emptiness, so
/ a column mixing longs and symbols passed for a long one (#2308).
/ @param name the table, for the message
/ @param got the table read from disk
/ @param want its typed empty shape
/ @return 1b
/ @throws error naming each column whose type differs, with both types
/ @eg .qetl.job.bounded.state.require_types[`t;([] a:enlist 1);([] a:`long$())]  ->  1b
.qetl.job.bounded.state.require_types:{[name;got;want]
    w:exec c!t from 0!meta want;
    g:exec c!t from 0!meta got;
    c:(key w) where (key w) in key g;
    c:c where (" "<>w c) and ((" "<>g c) or 0<count got) and w[c]<>g c;
    if[count c;
        '"require_types: ",string[name]," has ",(", " sv {[w;g;x] string[x]," as ",$[" "=g x;"general";g x],", not ",w x}[w;g] each c),
         " - written by another version; migrate it or move it aside"];
    1b}

/ -------------------------------------------------- DURABLE STATE FILES

/ Write `v` to `path` so that a crash at any moment leaves a readable file.
/ .
/ `set` straight onto a ledger truncated it first, so a kill mid-write left a
/ file `get` refuses with 'parse. Here the new value is written beside it, the
/ current file is kept as `<path>.bak` (a hard link), and an atomic rename puts
/ the new one in place. Call under the ledger's lock, as the writers do.
/ @param path the file, as a string
/ @param v the value to write
/ @return path
/ @eg .qetl.job.bounded.state.durable_set["/tmp/durable_eg";([] a:1 2)]
.qetl.job.bounded.state.durable_set:{[path;v] .qetl.job.bounded.state.durable_replace[path;{[v;tmp] (hsym `$tmp) set v}[v]]}

/ durable_set for a text file: `lines` written with 0:, through the same rename. For state kept as JSON - cursors,
/ checkpoints - so a crash mid-write cannot leave half a line that reads back as "never ran".
/ @param path the file, as a string
/ @param lines the file's lines, a list of strings
/ @return path
/ @eg .qetl.job.bounded.state.durable_lines["/tmp/durable_lines_eg";enlist "{}"]
.qetl.job.bounded.state.durable_lines:{[path;lines] .qetl.job.bounded.state.durable_replace[path;{[lines;tmp] (hsym `$tmp) 0: lines}[lines]]}

/ Whether durable_replace fsyncs: on Linux (`sync <path>`, GNU/busybox) the temp file first and the directory after, as
/ unsynced a power loss can land the rename before the data. macOS's sync takes no paths and flushes the whole system: no.
.qetl.job.bounded.state.fsyncs:"l"=first string .z.o
/ Private: durable_set's protocol: write through `write[tmp]`, keep the current file as `<path>.bak`, rename the new one in,
/ synced as fsyncs says - a directory sync that fails (overlay, NFS) is logged, as the write landed. One shell (#2729).
/ @private
.qetl.job.bounded.state.durable_replace:{[path;write]
    write tmp:path,".tmp";
    w:.qetl.job.bounded.state.shell_word; on:.qetl.job.bounded.state.fsyncs;
    bak:$[()~key hsym `$path; ""; "ln -f ",w[path]," ",w[path,".bak"]," && "]; dir:$[not "/" in path; enlist "."; 0=i:last where path="/"; enlist "/"; i#path];
    r:system $[on; "sync ",w[tmp]," && "; ""],bak,"mv -f ",w[tmp]," ",w[path],$[on; " && { sync ",w[dir]," || echo unsynced; }"; ""];
    if[count r; .[{.qetl.log.ch.warn[`storage;x;y]};("durable write: its directory could not be synced - the write landed";enlist[`path]!enlist path);::]];
    path}

/ Delete a durably written file AND its previous generation: removing only
/ `path` left a .bak from before the reset for a reader to fall back to.
/ @param path the file, as a string
/ @return path
/ @eg .qetl.job.bounded.state.durable_remove "/tmp/durable_remove_eg"
.qetl.job.bounded.state.durable_remove:{[path] {if[not ()~key f:hsym `$x; hdel f]} each path,/:("";".bak";".tmp"); path}

/ Read a file durable_set wrote, falling back to the previous generation. A
/ file that will not parse - a disk that filled, a hand edit - is replaced
/ by `<path>.bak`, with a warning, losing at most the last write. Safe only for
/ a file whose writes only add: a lost write that WITHDREW a claim would come
/ back as true, so the coverage ledger uses durable_get_exact (#3150) - and a
/ write-once store too, whose next write would make the lost one permanent.
/ @param path the file, as a string
/ @return the value
/ @throws error when neither the file nor its .bak can be read
/ @eg .qetl.job.bounded.state.durable_get "/tmp/durable_eg"
.qetl.job.bounded.state.durable_get:{[path] .qetl.job.bounded.state.durable_read["durable_get";path;{get hsym `$x}]}

/ Read a file durable_set wrote - its newest generation only, never the .bak,
/ which may hold a claim withdrawn since (#3150), or lack a record written
/ since that the next write would then lose for good (#3196). Refusing stops readers until
/ an operator restores the file: the price of never reporting it as covered.
/ @param who the caller, prefixed to the refusal
/ @param path the file, as a string
/ @return the value read from `path`
/ @throws error when `path` cannot be read, naming the .bak without reading it
/ @eg .qetl.job.bounded.state.durable_get_exact["eg";"/tmp/durable_eg"]
.qetl.job.bounded.state.durable_get_exact:{[who;path]
    r:@[{(1b;get hsym `$x)};path;{(0b;x)}];
    if[first r; :last r];
    .qetl.job.bounded.state.refuse[who,": unreadable - restore it; its .bak is not used, as it may lack a later write or hold a withdrawn claim: ",path," (",(last r),")"]}

/ durable_get for any format: `reader[path]` reads one generation, and throws
/ when it cannot (a default would hide the crash this exists to survive).
/ Callers check for an absent `path` first; here it is one more unreadable.
/ @param who the caller, prefixed to the refusal
/ @param path the file, as a string
/ @param reader [path] -> the value, throwing when the file is not readable
/ @return the value, from `path` or else from `<path>.bak`
/ @throws error naming both when neither the file nor its .bak can be read
/ @eg .qetl.job.bounded.state.durable_read["eg";"/tmp/durable_eg";{get hsym `$x}]
.qetl.job.bounded.state.durable_read:{[who;path;reader]
    r:@[{(1b;x y)}[reader];path;{(0b;x)}];
    if[first r; :last r];
    bak:path,".bak";
    b:@[{(1b;x y)}[reader];bak;{(0b;x)}];
    if[not first b;
        .qetl.job.bounded.state.refuse who,": ",path," is unreadable (",(last r),") and so is its .bak (",(last b),")"];
    .[{.qetl.log.ch.warn[x;y;z]};(`storage;"state file unreadable - using the previous generation";
        `path`error!(path;last r));::];
    last b}

/ Private: a JSON object file as a dictionary, throwing on anything else -
/ an empty file, half an object, or valid JSON that is not an object. A
/ durable_read reader: the old readers returned ()!() here, which every
/ caller then read as "nothing saved".
/ @private
.qetl.job.bounded.state.read_json_dict:{[path]
    raw:raze read0 hsym `$path;
    if[0=count raw; '"empty file"];
    d:.j.k raw;
    if[not 99h=type d; '"not a JSON object"];
    d}

/ -------------------------------------------------------- CHECKPOINT

/ Where a worker's private state file lives. PRIVATE is the operative word
/: one worker's checkpoint is never evidence that a dataset is
/ complete, and no other worker may read it. Cross-process completeness has
/ exactly one channel, the append-only etl_coverage ledger, and
/ conflating the two is how a dataset gets declared complete because some
/ unrelated worker happened to get far enough.
.qetl.job.bounded.state.checkpoint_path:{[worker] (.qetl.job.bounded.state.lock_dir[]),"/",string[worker],".checkpoint"}

/ Save a cursor together with the FULL run specification that produced it
/.
/ .
/ The specification is stored, not just the cursor, because a cursor is only
/ meaningful relative to the run that produced it. A cursor from a [Sep 1;
/ Sep 5) run at source_version v1 says nothing about a [Sep 1; Sep 30) run
/ at v2, and resuming from it would skip most of the second run's range
/ while reporting progress.
/ The cursor never loses ground within one run (#3197): a window refilled behind
/ it - a gap coverage planned - does not make the run less far on. A run stamped
/ newest_first (window_order.q, #3456) goes back, so its furthest is its earliest.
/ @param worker the worker's name
/ @param spec the run specification - source_version, range_from, range_to, and window_order when stamped
/ @param cursor how far the run has got: the EXCLUSIVE END of the furthest completed
/   window, range_to of [from;to) - not the last event seen (#2055). A row timed
/   exactly at the cursor is the next window's. Newest first, that window's range_from
/ @return the path written
.qetl.job.bounded.state.save_checkpoint:{[worker;spec;cursor]
    .qetl.job.bounded.state.ensure_dir .qetl.job.bounded.state.lock_dir[];
    path:.qetl.job.bounded.state.checkpoint_path[worker];
    saved:$[()~key hsym `$path; ()!(); @[.qetl.job.bounded.state.read_json_dict;path;{[e] ()!()}]];
    if[$[0=count saved; 0b; .qetl.job.bounded.state.same_run[saved;spec]]; cursor:{[back;a;b] $[back; a&b; a|b]}[`window_order in key spec;cursor;cursor^"P"$saved`cursor]];
    payload:`source_version`range_from`range_to`cursor`saved_at!
            (spec`source_version;spec`range_from;spec`range_to;cursor;.z.p);
    if[`window_order in key spec; payload,:enlist[`window_order]!enlist spec`window_order];
    .qetl.job.bounded.state.durable_lines[path;enlist .j.j payload];
    .[{.qetl.log.ch.dbg[`coverage;y;(enlist[`worker]!enlist x),z]};(worker;"checkpoint saved";enlist[`cursor]!enlist cursor);::];
    path}

/ Load a cursor, but only if it belongs to THIS run specification.
/ .
/ Returns the saved cursor when the specification matches, and a null
/ timestamp when there is no checkpoint or the specification differs -
/ "discard saved state when the current specification differs", which is the
/ requirement's own wording. Discarding is the safe direction: re-running a
/ window that was already done is idempotent under the retry-safe
/ publication, whereas resuming from a foreign cursor silently skips data.
/ @param worker the worker's name
/ @param spec the CURRENT run specification
/ @return the cursor the run has reached, or 0Np when there is none for this run
.qetl.job.bounded.state.load_checkpoint:{[worker;spec]
    path:.qetl.job.bounded.state.checkpoint_path[worker];
    if[()~key hsym `$path;
        .[{.qetl.log.ch.dbg[`coverage;y;(enlist[`worker]!enlist x),z]};(worker;"no checkpoint - no progress to report yet";enlist[`path]!enlist path);::];
        :0Np];
    / An unreadable checkpoint is NOT "no checkpoint". It falls back to the
    / previous generation - an earlier cursor of the same run, so a window is
    / redone rather than skipped - and is refused when that fails too, naming
    / how to start over, rather than quietly restarting from the beginning.
    saved:@[.qetl.job.bounded.state.durable_read["load_checkpoint";path;];.qetl.job.bounded.state.read_json_dict;
        / the remedy first: a refusal over 254 bytes is cut, and both paths come before it (#3404)
        {[w;e] .qetl.job.bounded.state.refuse "load_checkpoint: `uqs job checkpoint remove ",string[w],"` starts the run over - ",$[e like "load_checkpoint: *"; 17_e; e]}[worker]];
    / At INFO, saying only what is true (#3197): the plan never reads the checkpoint
    / (coverage decides, #1648), so the cursor is progress reported, not a start.
    if[not .qetl.job.bounded.state.same_run[saved;spec];
        .[{.qetl.log.ch.info[`coverage;y;(enlist[`worker]!enlist x),z]};(worker;"checkpoint is for another run - its cursor is not reported, and coverage plans the windows";
            `saved_version`saved_from`saved_to!(saved`source_version;saved`range_from;saved`range_to));::];
        :0Np];
    cursor:"P"$saved`cursor;
    .[{.qetl.log.ch.info[`coverage;y;(enlist[`worker]!enlist x),z]};(worker;"checkpoint found - progress reported from its cursor, and coverage plans the windows";enlist[`cursor]!enlist cursor);::];
    cursor}

/ The cursor a run REPORTS, for a caller that never plans from it - a run and
/ its plan, where coverage decides the windows (#1648, #3197). load_checkpoint
/ refuses an unreadable checkpoint; that refusal aborted the whole run and the
/ plan over a progress hint (#3389), so here it is a warning and a null cursor.
/ @param worker the worker's name
/ @param spec the CURRENT run specification
/ @return load_checkpoint's cursor, or 0Np when it has none or cannot read one
/ @eg .qetl.job.bounded.state.checkpoint_hint[`nonexistent_eg;`source_version`range_from`range_to!(`v1;0Np;0Np)]  ->  0Np
.qetl.job.bounded.state.checkpoint_hint:{[worker;spec]
    @[.qetl.job.bounded.state.load_checkpoint[worker;];spec;{[w;e]
        .[{.qetl.log.ch.warn[`coverage;y;(enlist[`worker]!enlist x),z]};(w;"checkpoint unreadable - no progress reported, and coverage plans the windows";
            enlist[`error]!enlist e);::];
        0Np}[worker]]}

/ Private: is a parsed checkpoint for this run - version and both ends equal, compared PARSED (.j.j writes ISO
/ timestamps, so strings never match), since a narrowed or widened range is another run? So is one in the other order.
/ @private
.qetl.job.bounded.state.same_run:{[saved;spec] ((`window_order in key saved)=`window_order in key spec) and all ((`$saved`source_version;"P"$saved`range_from;"P"$saved`range_to)~'spec`source_version`range_from`range_to)}

/ Remove a worker's checkpoint, for a deliberate restart from the beginning.
.qetl.job.bounded.state.clear_checkpoint:{[worker] .qetl.job.bounded.state.durable_remove .qetl.job.bounded.state.checkpoint_path worker}

/ Clear a worker's checkpoint from outside it - under the worker's own lock.
/ .
/ A run that starts between "nobody holds the lock" and the delete would load
/ the old cursor and rewrite it, so the clear would silently not have happened.
/ Taking the lock the run takes closes that: either this call holds it, and a
/ run that starts meanwhile is refused, or a run holds it and this call refuses.
/ A stale lock is broken and retaken by acquire_lock exactly as a run's start
/ would. With `dry`, nothing is acquired or deleted: the same answer, and a
/ live lock is only looked at.
/ @param worker the worker's name
/ @param dry 1b to report what would happen and change nothing
/ @return a dictionary: status (`cleared`, `none` when there was nothing to clear,
/         `would_clear`, or `held` when a live lock refused it), path (the
/         checkpoint), lock (the lock directory) and holder (a phrase naming
/         who holds a live lock, empty otherwise)
/ @throws the clear's own error, after the lock has been released
/ @eg .qetl.job.bounded.state.clear_checkpoint_locked[`demo_deals_backfill;0b]
.qetl.job.bounded.state.clear_checkpoint_locked:{[worker;dry]
    path:.qetl.job.bounded.state.checkpoint_path worker;
    lock:.qetl.job.bounded.state.lock_path worker;
    has:not ()~key hsym `$path;
    mk:{[st;path;lock;holder] `status`path`lock`holder!(st;`$path;`$lock;`$holder)};
    if[dry;
        live:.qetl.job.bounded.state.lock_held[worker] & not .qetl.job.bounded.state.lock_is_stale lock;
        if[live; :mk[`held;path;lock;.qetl.job.bounded.state.owner_desc lock]];
        :mk[$[has;`would_clear;`none];path;lock;""]];
    got:@[{.qetl.job.bounded.state.acquire_lock x; ""};worker;{[e] $[count e; e; "failed"]}];
    if[count got; $[got like "acquire_lock: *"; :mk[`held;path;lock;.qetl.job.bounded.state.owner_desc lock]; 'got]];
    err:@[{.qetl.job.bounded.state.clear_checkpoint x; ""};worker;{[e] e}];
    .qetl.job.bounded.state.release_lock worker;
    if[count err; 'err];
    mk[$[has;`cleared;`none];path;lock;""]}

\d .
