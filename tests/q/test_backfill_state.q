// test_backfill_state.q - tests for src/etl/core/backfill_state.q (the
// bounded worker lifecycle contract). Load src/etl/core/status.q,
// src/etl/core/backfill_state.q, tests/lib/qunit.q and tests/lib/support.q
// before this file.


/ Points UQF_STATUS_DIR at a scratch directory, because the lock and
/ status tests write files. Without this the suite inherits whatever the
/ environment happens to hold - and under the pre-commit hook that is
/ nothing, so lock_dir falls back to "/status", which is not writable and
/ errored 8 tests. A suite that only passes when a variable happens to be
/ set is not deterministic, which this suite requires.
.qt.qetl.job.bounded.state.beforeNamespace_status_dir:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"rm -rf build/test-status";
    system"mkdir -p build/test-status";
    }

/ --- the single-instance lock ------------------------

.qt.qetl.job.bounded.state.test_a_lock_is_exclusive:{[t]
    .qetl.job.bounded.state.release_lock[`lock_excl];
    .qetl.job.bounded.state.acquire_lock[`lock_excl];
    .qunit.assertError[{.qetl.job.bounded.state.acquire_lock[x]};`lock_excl;"a second acquire is refused, so two instances cannot both advance one private checkpoint"];
    .qetl.job.bounded.state.release_lock[`lock_excl]};

.qt.qetl.job.bounded.state.test_a_released_lock_can_be_retaken:{[t]
    .qetl.job.bounded.state.release_lock[`lock_cycle];
    .qetl.job.bounded.state.acquire_lock[`lock_cycle];
    .qetl.job.bounded.state.release_lock[`lock_cycle];
    .qunit.assertTrue[0<count .qetl.job.bounded.state.acquire_lock[`lock_cycle];"a clean release leaves the worker startable"];
    .qetl.job.bounded.state.release_lock[`lock_cycle]};

.qt.qetl.job.bounded.state.test_lock_held_reports_the_state:{[t]
    .qetl.job.bounded.state.release_lock[`lock_state];
    .qunit.assertTrue[not .qetl.job.bounded.state.lock_held[`lock_state];"not held before acquiring"];
    .qetl.job.bounded.state.acquire_lock[`lock_state];
    .qunit.assertTrue[.qetl.job.bounded.state.lock_held[`lock_state];"held after acquiring"];
    .qetl.job.bounded.state.release_lock[`lock_state];
    .qunit.assertTrue[not .qetl.job.bounded.state.lock_held[`lock_state];"not held after releasing"]};

/ Releasing an unheld lock must be safe, so it can sit in a cleanup path
/ that also runs on the failure branch.
.qt.qetl.job.bounded.state.test_releasing_an_unheld_lock_is_safe:{[t]
    .qetl.job.bounded.state.release_lock[`never_held];
    .qunit.assertTrue[not .qetl.job.bounded.state.lock_held[`never_held];"releasing an unheld lock is a no-op, not an error"]};

.qt.qetl.job.bounded.state.test_the_lock_records_its_owner:{[t]
    .qetl.job.bounded.state.release_lock[`lock_owner];
    path:.qetl.job.bounded.state.acquire_lock[`lock_owner];
    owner:.j.k first read0 hsym `$path,"/owner";
    .qunit.assertTrue[`pid in key owner;"the lock records the holding pid, so a stale lock can be broken rather than waited on"];
    .qunit.assertTrue[`host in key owner;"and the host, because a pid means nothing off the machine that issued it"];
    .qetl.job.bounded.state.release_lock[`lock_owner]};

/ --- breaking a stale lock (#490) -----------------------------------------
/ .
/ Nothing in this tree releases a lock when a process ends - there is no
/ .z.exit handler - so the ONLY way a worker recovers from its own clean
/ exit, kill or throw is by breaking the lock the dead process left. Each
/ test below plants a lock by hand, because the leak it stands for cannot be
/ produced from inside one q session.

/ Plant a lock directory owned by the given pid/host, as acquire_lock would.
.qt.qetl.job.bounded.state.plant_lock:{[worker;pid;host]
    path:.qetl.job.bounded.state.lock_path worker;
    .qetl.job.bounded.state.rm_lock path;
    system"mkdir -p ",path;
    / this process records its own start with its locks: without it, Linux takes the record for an older uqf's
    start:$[pid=.z.i; .qetl.job.bounded.state.proc_start pid; ""];
    (hsym `$path,"/owner") 0: enlist .j.j `pid`started`host`proc_start!(pid;.z.p;host;start);
    path}

/ A pid that is certainly not running. 99999999 is above every system's
/ pid_max, so it cannot be a live process and cannot be recycled into one.
.qt.qetl.job.bounded.state.dead_pid:99999999

.qt.qetl.job.bounded.state.test_a_lock_left_by_a_dead_process_is_broken:{[t]
    .qt.qetl.job.bounded.state.plant_lock[`lock_stale;.qt.qetl.job.bounded.state.dead_pid;string .z.h];
    .qunit.assertTrue[0<count .qetl.job.bounded.state.acquire_lock[`lock_stale];
        "a lock whose holder has exited is broken and retaken, because nothing released it on the way out"];
    .qetl.job.bounded.state.release_lock[`lock_stale]};

.qt.qetl.job.bounded.state.test_the_broken_lock_is_retaken_by_this_process:{[t]
    .qt.qetl.job.bounded.state.plant_lock[`lock_retaken;.qt.qetl.job.bounded.state.dead_pid;string .z.h];
    path:.qetl.job.bounded.state.acquire_lock[`lock_retaken];
    owner:.j.k first read0 hsym `$path,"/owner";
    .qunit.assertEquals["j"$owner`pid;"j"$.z.i;
        "breaking a stale lock leaves US recorded as the holder, not the corpse"];
    .qetl.job.bounded.state.release_lock[`lock_retaken]};

.qt.qetl.job.bounded.state.test_a_live_holder_is_never_broken:{[t]
    / Our own pid IS alive, so this stands for the case the lock exists for.
    .qt.qetl.job.bounded.state.plant_lock[`lock_live;.z.i;string .z.h];
    .qunit.assertThrows[{.qetl.job.bounded.state.acquire_lock[x]};`lock_live;"*is already running*";
        "a lock held by a RUNNING process is refused - breaking it would let two instances advance one checkpoint"];
    .qetl.job.bounded.state.release_lock[`lock_live]};

/ #2497: a restarted container gives its worker the same pid (often 1), so a
/ lock its killed predecessor left names a pid that is alive - this process.
/ One recorded before this process began cannot be this process's own.
.qt.qetl.job.bounded.state.test_a_lock_naming_this_pid_from_before_this_process_began_is_broken:{[t]
    path:.qt.qetl.job.bounded.state.plant_lock[`lock_reused;.z.i;string .z.h];
    (hsym `$path,"/owner") 0: enlist .j.j `pid`started`host!(.z.i;2000.01.01D00:00:00;string .z.h);
    .qunit.assertTrue[0<count .qetl.job.bounded.state.acquire_lock[`lock_reused];
        "its holder is a predecessor whose pid was reused by this process, so the lock is broken and retaken"];
    .qetl.job.bounded.state.release_lock[`lock_reused]};

/ #2692: the reused number can belong to any process, not only this one - a
/ sibling worker, a shell. pid 1 is alive and began after 2000, so a lock it
/ "holds" from 2000 is a dead holder's; one recorded now is pid 1's own.
/ Its owner records no proc_start, so this is the rule where a process's start is not the clock's to move: no /proc.
.qt.qetl.job.bounded.state.test_a_lock_naming_another_live_pid_that_began_after_it_is_broken:{[t]
    .qt.qetl.job.bounded.state.in_proc["/nonexistent";"";.qt.qetl.job.bounded.state.check_newcomer;::]};
.qt.qetl.job.bounded.state.check_newcomer:{[t]
    path:.qt.qetl.job.bounded.state.plant_lock[`lock_newcomer;1;string .z.h];
    .qunit.assertFalse[.qetl.job.bounded.state.lock_is_stale[path];
        "recorded after pid 1 began: pid 1 is the holder, alive, so the lock is live"];
    (hsym `$path,"/owner") 0: enlist .j.j `pid`started`host!(1;2000.01.01D00:00:00;string .z.h);
    .qunit.assertTrue[.qetl.job.bounded.state.lock_is_stale[path];
        "recorded before pid 1 began: the holder is gone and pid 1 only has its number"];
    .qetl.job.bounded.state.release_lock[`lock_newcomer]};

/ `f x` on a machine whose /proc is `dir` ("/nonexistent": macOS), in pid space `space`, putting all back after.
.qt.qetl.job.bounded.state.in_proc:{[dir;space;f;x]
    names:`.qetl.job.bounded.state.proc_dir`.qetl.job.bounded.state.pid_space`.qetl.job.bounded.state.own_start;
    was:get each names;
    names set' (dir;space;"");
    r:.[{[f;x] (1b;f x)};(f;x);{[e] (0b;e)}];
    names set' was;
    $[first r; last r; 'last r]}

/ A Linux /proc for pid 1 (begun 5 ticks after boot) and this process (900), in a new directory. Command names
/ hold ") " as a real one may.
.qt.qetl.job.bounded.state.fake_proc:{[]
    d:first system "mktemp -d";
    stat:{[d;pid;ticks] system "mkdir -p ",d,"/",string pid;
        (hsym `$d,"/",string[pid],"/stat") 0: enlist string[pid]," (a) b) S ",(" " sv 18#enlist enlist "0")," ",string[ticks]," 0 0"};
    stat[d]'[1,.z.i;5 900];
    system "mkdir -p ",d,"/sys/kernel/random";
    (hsym `$d,"/sys/kernel/random/boot_id") 0: enlist "boot-a";
    d}

/ On Linux ps's lstart is a boot time that moves with the wall clock, plus the ticks: a clock stepped forward made every
/ live holder "started after" its own lock, another process broke it, and 3,000,000 rows were lost. pid_started here is
/ that ps, an hour ahead. The recorded proc_start decides: the same process is the holder, whatever the clock.
.qt.qetl.job.bounded.state.test_a_clock_step_never_makes_a_live_lock_stale:{[t]
    d:.qt.qetl.job.bounded.state.fake_proc[];
    was:.qetl.job.bounded.state.pid_started;
    .qetl.job.bounded.state.pid_started:{[pid] .z.p+0D01};
    r:@[.qt.qetl.job.bounded.state.in_proc[d;"boot-a/pid:[1]";{[d]
        p:.qetl.job.bounded.state.lock_path `stepped; .qetl.job.bounded.state.ensure_dir p;
        .qetl.job.bounded.state.write_owner p; o:.qetl.job.bounded.state.read_owner p;
        old:`proc_start _ o; stale:.qetl.job.bounded.state.owner_is_stale;
        / the holder; an older release's record of it; a dead process whose number it now has, in this container or one
        / started before it; another container's holder, begun after our pid 1 did
        (o`proc_start;stale o;stale old;stale @[o;`proc_start;:;"boot-a/899"];stale @[o;`proc_start;:;"boot-z/900"];
            stale @[o;`pid_space;:;"boot-a/pid:[2]"];
            stale @[o;`pid_space`proc_start;:;("boot-a/pid:[2]";"boot-a/4")])}];d;{[e] e}];
    .qetl.job.bounded.state.pid_started:was;
    .qetl.job.bounded.state.release_lock `stepped;
    system "command rm -rf ",d;
    .qunit.assertEquals[r;("boot-a/900";0b;0b;1b;1b;0b;1b);"the kernel's own start tells the holder from a newcomer"]};

/ An older release's lock whose pid is another process's now stopped the stack, saying "its holder is still running" and no
/ way out. Nothing here can prove it stale, so it stays, and every refusal says what to do.
.qt.qetl.job.bounded.state.test_an_older_uqf_s_unprovable_lock_names_the_way_out:{[t]
    d:.qt.qetl.job.bounded.state.fake_proc[];
    r:@[.qt.qetl.job.bounded.state.in_proc[d;"boot-a/pid:[1]";{[d]
        p:.qetl.job.bounded.state.lock_path `older; .qetl.job.bounded.state.ensure_dir p;
        own:{[p;pid;x] (hsym `$p,"/owner") 0: enlist .j.j x,`pid`started`host`pid_space!(pid;.z.p-1D;string .z.h;"boot-a/pid:[1]")}[p];
        own[1;()!()];
        said:(@[.qetl.job.bounded.state.acquire_lock;`older;{[e] e}];.qetl.job.bounded.state.holder_word p;.qetl.job.bounded.state.holder_desc p);
        own[1;enlist[`proc_start]!enlist "boot-a/5"]; proven:.qetl.job.bounded.state.unproven_word p;
        own[.qt.qetl.job.bounded.state.dead_pid;()!()]; dead:.qetl.job.bounded.state.unproven_word p;
        .qetl.job.bounded.state.rm_lock p;
        (said;proven;dead;"recorded by an older uqf: if pid 1 is not a uqs process, `rm -r '",p,"'`")}];d;{[e] e}];
    system "command rm -rf ",d;
    .qunit.assertEquals[{[said;way] 0<count said ss way}[;r 3] each r 0;111b;"the worker's, the ledger's and HDB's, and a claim's refusal"];
    .qunit.assertEquals[r 1 2;("";"");"not a holder its start proves, nor a dead one, which is broken"]};

/ Without /proc (macOS) proc_start is ps's stored start, in UTC whatever TZ is, and tells a newcomer the same way.
.qt.qetl.job.bounded.state.test_proc_start_without_proc_is_ps_s_stored_start:{[t]
    r:.qt.qetl.job.bounded.state.in_proc["/nonexistent";"";{[x]
        s:.qetl.job.bounded.state.proc_start .z.i;
        o:`pid`host`started`proc_start!(.z.i;string .z.h;.z.p-1D;s);
        (s~.qetl.job.bounded.state.read_proc_start .z.i;count s;.qetl.job.bounded.state.owner_is_stale o;
            .qetl.job.bounded.state.owner_is_stale @[o;`proc_start;:;"Sat Jan 1 00:00:00 2000"];
            .qetl.job.bounded.state.proc_start .qt.qetl.job.bounded.state.dead_pid)};::];
    .qunit.assertEquals[@[r;1;0<];(1b;1b;0b;1b;"");"this process is the holder by its start, not by the times"]};

.qt.qetl.job.bounded.state.test_pid_started_reads_a_live_process_and_not_a_dead_one:{[t]
    began:.qetl.job.bounded.state.pid_started[.z.i];
    .qunit.assertTrue[(not null began) and began<=.z.p;"this process began, in UTC, no later than now"];
    .qunit.assertTrue[null .qetl.job.bounded.state.pid_started[.qt.qetl.job.bounded.state.dead_pid];
        "a pid with no process has no start, so nothing is judged from it"]};

/ X4: lstart in an ambiguous fall-back hour reads as the EARLIER instant, as uqs.liveness does. A fresh
/ q under TZ=Europe/London with a ps that answers 01:30 on the fall-back day (00:30Z or 01:30Z).
.qt.qetl.job.bounded.state.test_an_ambiguous_fall_back_lstart_reads_as_the_earlier_instant:{[t]
    d:first system "mktemp -d";
    (hsym `$d,"/ps") 0: ("#!/bin/sh";"echo \"Sun Oct 25 01:30:00 2026\"");
    system "chmod +x ",d,"/ps";
    (hsym `$d,"/t.q") 0: ("\\l src/etl/core/backfill_state.q";"-1 string .qetl.job.bounded.state.pid_started 1;";"exit 0");
    out:system "TZ=Europe/London PATH=",d,":$PATH ",(first .z.X)," ",d,"/t.q </dev/null 2>&1";
    system "command rm -rf ",d;
    .qunit.assertEquals[last out;"2026.10.25D00:30:00.000000000";"the first occurrence of the hour"]};

/ Australia/Lord_Howe goes back HALF an hour (02:00 +11 to 01:30 +10:30): 01:40 is 14:40Z or 15:10Z. The later reading
/ made a process started at 14:40Z "newer" than its own lock written at 14:45Z, so the lock read stale while it lived.
.qt.qetl.job.bounded.state.test_a_half_hour_fall_back_reads_as_the_earlier_instant:{[t]
    d:first system "mktemp -d";
    (hsym `$d,"/ps") 0: ("#!/bin/sh";"echo \"Sun Apr  5 01:40:00 2026\"");
    system "chmod +x ",d,"/ps";
    (hsym `$d,"/t.q") 0: ("\\l src/etl/core/backfill_state.q";"-1 string .qetl.job.bounded.state.pid_started 1;";
        ".qetl.job.bounded.state.proc_dir:\"/nonexistent\"";"-1 string .qetl.job.bounded.state.held_by_newcomer `pid`started!(1;\"2026-04-04T14:45:00.000000000\");";"exit 0");
    out:system "TZ=Australia/Lord_Howe PATH=",d,":$PATH ",(first .z.X)," ",d,"/t.q </dev/null 2>&1";
    / a recycled pid, started well after the lock was written, is still found stale
    (hsym `$d,"/ps") 0: ("#!/bin/sh";"echo \"Sun Apr  5 02:30:00 2026\"");
    later:system "TZ=Australia/Lord_Howe PATH=",d,":$PATH ",(first .z.X)," ",d,"/t.q </dev/null 2>&1";
    system "command rm -rf ",d;
    .qunit.assertEquals[out;("2026.04.04D14:40:00.000000000";enlist "0");"the first occurrence, so the live holder is not a newcomer"];
    .qunit.assertEquals[last later;enlist "1";"a process begun after the lock was written is"]};

.qt.qetl.job.bounded.state.test_a_lock_from_another_host_is_never_broken:{[t]
    / A dead pid, but not ours to judge: pids are meaningless across hosts.
    .qt.qetl.job.bounded.state.plant_lock[`lock_otherhost;.qt.qetl.job.bounded.state.dead_pid;"some-other-host"];
    .qunit.assertThrows[{.qetl.job.bounded.state.acquire_lock[x]};`lock_otherhost;"*is already running*";
        "a lock from another host is refused however dead its pid looks here"];
    .qetl.job.bounded.state.release_lock[`lock_otherhost]};

/ --- the pid space beside the host (#2986) ---------------------------------
/ .
/ Two containers or cloned VMs can share a hostname and a status directory
/ with separate pid numbering, so each saw the other's live holder as dead. A
/ recorded pid space that is not this machine's is another machine's. Each
/ test sets this machine's to a fixed value, so it reads the same on macOS,
/ where there is no /proc and the real value is "".

/ Plant a lock whose owner records `space` as its pid space.
.qt.qetl.job.bounded.state.plant_spaced:{[worker;pid;space]
    .qt.qetl.job.bounded.state.plant_spaced_at[worker;pid;space;.z.p]}

/ ...and `started` as the time it was taken.
.qt.qetl.job.bounded.state.plant_spaced_at:{[worker;pid;space;started]
    path:.qt.qetl.job.bounded.state.plant_lock[worker;pid;string .z.h];
    (hsym `$path,"/owner") 0: enlist .j.j `pid`started`host`pid_space!(pid;started;string .z.h;space);
    path}

/ `f x` with this machine's pid space set to `space`, restoring it after.
.qt.qetl.job.bounded.state.in_space:{[space;f;x]
    was:.qetl.job.bounded.state.pid_space;
    .qetl.job.bounded.state.pid_space:space;
    r:@[f;x;{[was;e] .qetl.job.bounded.state.pid_space:was; 'e}[was]];
    .qetl.job.bounded.state.pid_space:was;
    r}

.qt.qetl.job.bounded.state.test_a_dead_pid_in_another_pid_space_recorded_since_it_began_is_live:{[t]
    path:.qt.qetl.job.bounded.state.plant_spaced[`space_other;.qt.qetl.job.bounded.state.dead_pid;"boot-b/pid:[2]"];
    .qunit.assertFalse[.qt.qetl.job.bounded.state.in_space["boot-a/pid:[1]";.qetl.job.bounded.state.lock_is_stale;path];
        "a holder in another container sharing this hostname cannot be proven dead by a pid lookup here"];
    .qunit.assertTrue[.qt.qetl.job.bounded.state.in_space["boot-a/pid:[1]";.qetl.job.bounded.state.owner_desc;path] like "*another pid space (boot-b/pid:[[]2[]])*";
        "and the refusal says why a pid that looks dead is not broken"];
    .qetl.job.bounded.state.release_lock[`space_other]};

/ This machine before a reboot, or this container before its restart: another
/ pid space, recorded before this one's pid 1 began. Its holder is gone, so the
/ lock still clears itself, as #2497 made it (pid 1 began after 2000).
.qt.qetl.job.bounded.state.test_a_lock_from_before_this_pid_space_began_is_stale:{[t]
    path:.qt.qetl.job.bounded.state.plant_spaced_at[`space_reboot;.z.i;"boot-b/pid:[2]";2000.01.01D];
    .qunit.assertTrue[.qt.qetl.job.bounded.state.in_space["boot-a/pid:[1]";.qetl.job.bounded.state.lock_is_stale;path];
        "recorded before this pid space's pid 1 began: a previous incarnation of this machine"];
    .qetl.job.bounded.state.release_lock[`space_reboot]};

.qt.qetl.job.bounded.state.test_another_pid_space_is_live_when_pid_1_s_start_is_unreadable:{[t]
    path:.qt.qetl.job.bounded.state.plant_spaced_at[`space_noclock;.z.i;"boot-b/pid:[2]";2000.01.01D];
    was:.qetl.job.bounded.state.pid_started;
    .qetl.job.bounded.state.pid_started:{[pid] 0Np};
    stale:@[.qt.qetl.job.bounded.state.in_space["boot-a/pid:[1]";.qetl.job.bounded.state.lock_is_stale];path;{[e] e}];
    .qetl.job.bounded.state.pid_started:was;
    .qunit.assertEquals[stale;0b;"when this pid space began cannot be read, the holder is another machine's, live"];
    .qetl.job.bounded.state.release_lock[`space_noclock]};

.qt.qetl.job.bounded.state.test_a_dead_pid_in_this_pid_space_is_stale:{[t]
    path:.qt.qetl.job.bounded.state.plant_spaced[`space_same;.qt.qetl.job.bounded.state.dead_pid;"boot-a/pid:[1]"];
    .qunit.assertTrue[.qt.qetl.job.bounded.state.in_space["boot-a/pid:[1]";.qetl.job.bounded.state.lock_is_stale;path];
        "the same pid space: the pid lookup is good, and the holder is gone"];
    .qetl.job.bounded.state.release_lock[`space_same]};

/ An owner written by a version that recorded no pid space, or written on
/ macOS, is judged by its host alone, as it always was.
.qt.qetl.job.bounded.state.test_an_owner_without_a_pid_space_is_judged_by_host_alone:{[t]
    path:.qt.qetl.job.bounded.state.plant_lock[`space_none;.qt.qetl.job.bounded.state.dead_pid;string .z.h];
    .qunit.assertTrue[.qt.qetl.job.bounded.state.in_space["boot-a/pid:[1]";.qetl.job.bounded.state.lock_is_stale;path];
        "an older record lacks the field; it is not made unbreakable by lacking it"];
    path:.qt.qetl.job.bounded.state.plant_spaced[`space_none;.qt.qetl.job.bounded.state.dead_pid;""];
    .qunit.assertTrue[.qt.qetl.job.bounded.state.in_space["boot-a/pid:[1]";.qetl.job.bounded.state.lock_is_stale;path];
        "nor is one written where there was no pid space to read"];
    path:.qt.qetl.job.bounded.state.plant_spaced[`space_none;.qt.qetl.job.bounded.state.dead_pid;"boot-b/pid:[2]"];
    .qunit.assertTrue[.qt.qetl.job.bounded.state.in_space["";.qetl.job.bounded.state.lock_is_stale;path];
        "and where this machine has none (macOS), the host alone decides, as before"];
    .qetl.job.bounded.state.release_lock[`space_none]};

.qt.qetl.job.bounded.state.test_a_lock_records_this_machine_s_pid_space:{[t]
    .qetl.job.bounded.state.release_lock[`space_rec];
    path:.qetl.job.bounded.state.acquire_lock[`space_rec];
    .qunit.assertEquals[.qetl.job.bounded.state.read_owner[path]`pid_space;.qetl.job.bounded.state.pid_space;
        "the owner carries the pid space it was written in"];
    .qetl.job.bounded.state.release_lock[`space_rec]};

/ --- removing a stale lock never removes one taken since (#2986) ----------
/ .
/ Two breakers both judged a dead `.break` stale; one removed it and a third
/ process took it afresh; the other, acting on its old judgement, then removed
/ that live one. Standing in for the interleaving: a judgement that, as it is
/ made, sees the lock replaced by a live holder's.
.qt.qetl.job.bounded.state.test_a_lock_retaken_after_it_was_judged_stale_is_put_back:{[t]
    path:.qt.qetl.job.bounded.state.plant_lock[`tomb_raced;.qt.qetl.job.bounded.state.dead_pid;string .z.h];
    judge:.qetl.job.bounded.state.owner_is_stale;
    .qetl.job.bounded.state.owner_is_stale:{[path;judge;o]
        r:judge o;
        system"rm -rf ",path;
        .qetl.job.bounded.state.try_take[path;.z.i];
        r}[path;judge];
    removed:@[.qetl.job.bounded.state.remove_if_stale;path;{[e] e}];
    .qetl.job.bounded.state.owner_is_stale:judge;
    .qunit.assertEquals[removed;0b;"what it would have removed is no longer what it judged dead"];
    .qunit.assertEquals["j"$.qetl.job.bounded.state.read_owner[path]`pid;"j"$.z.i;"so the live holder's lock is back in place"];
    .qunit.assertTrue[0=sum (string key hsym `$.qetl.job.bounded.state.lock_dir[]) like "tomb_raced.lock.tomb.*";"and no tombstone is left behind"];
    .qetl.job.bounded.state.release_lock[`tomb_raced]};

.qt.qetl.job.bounded.state.test_removing_a_stale_lock_leaves_no_tombstone:{[t]
    path:.qt.qetl.job.bounded.state.plant_lock[`tomb_clean;.qt.qetl.job.bounded.state.dead_pid;string .z.h];
    .qunit.assertEquals[.qetl.job.bounded.state.remove_if_stale path;1b;"the dead holder's lock is removed"];
    .qunit.assertTrue[()~key hsym `$path;"gone from its path"];
    .qunit.assertTrue[0=sum (string key hsym `$.qetl.job.bounded.state.lock_dir[]) like "tomb_clean.lock.tomb.*";"and from its tombstone"]};

/ --- break_stale: one breaker, re-checked, never a live lock ---------------

/ The race: two waiters judged the same dead owner stale; the first broke the
/ lock and took it afresh, the second then removed that LIVE lock. Standing
/ in for the second waiter: a lock that is live by the time it acts.
.qt.qetl.job.bounded.state.test_break_stale_never_removes_a_lock_that_is_live_when_it_acts:{[t]
    path:.qt.qetl.job.bounded.state.plant_lock[`brk_live;.z.i;string .z.h];
    .qunit.assertEquals[.qetl.job.bounded.state.break_stale path;0b;"re-checked under the break mutex: live, so left alone"];
    .qunit.assertTrue[not ()~key hsym `$path;"the live lock is still there"];
    .qetl.job.bounded.state.release_lock[`brk_live]};

.qt.qetl.job.bounded.state.test_break_stale_removes_a_dead_holders_lock:{[t]
    path:.qt.qetl.job.bounded.state.plant_lock[`brk_dead;.qt.qetl.job.bounded.state.dead_pid;string .z.h];
    .qunit.assertEquals[.qetl.job.bounded.state.break_stale path;1b;"stale when re-checked, so removed"];
    .qunit.assertTrue[()~key hsym `$path;"and gone"];
    .qunit.assertTrue[()~key hsym `$path,".break";"the break mutex is released"]};

.qt.qetl.job.bounded.state.test_a_breaker_that_finds_another_at_work_stands_down:{[t]
    path:.qt.qetl.job.bounded.state.plant_lock[`brk_busy;.qt.qetl.job.bounded.state.dead_pid;string .z.h];
    system"mkdir -p ",path,".break";
    (hsym `$path,".break/owner") 0: enlist .j.j `pid`started`host!(.z.i;.z.p;string .z.h);
    .qunit.assertEquals[.qetl.job.bounded.state.break_stale path;0b;"someone live is breaking it"];
    .qunit.assertTrue[not ()~key hsym `$path;"so this call removed nothing"];
    system"rm -rf ",path,".break";
    .qetl.job.bounded.state.release_lock[`brk_busy]};

.qt.qetl.job.bounded.state.test_a_break_mutex_left_by_a_dead_breaker_is_cleared:{[t]
    path:.qt.qetl.job.bounded.state.plant_lock[`brk_orphan;.qt.qetl.job.bounded.state.dead_pid;string .z.h];
    system"mkdir -p ",path,".break";
    (hsym `$path,".break/owner") 0: enlist .j.j `pid`started`host!(.qt.qetl.job.bounded.state.dead_pid;.z.p;string .z.h);
    first_try:.qetl.job.bounded.state.break_stale path;
    second_try:.qetl.job.bounded.state.break_stale path;
    .qunit.assertEquals[(first_try;second_try);10b;"the dead breaker's marker is cleared and the lock broken in one call (#3389)"]};

/ A breaker killed between its mkdir of `.break` and its owner write leaves a
/ `.break` nobody can judge stale, so the dead holder's lock cannot be broken.
/ The waiter must still give up at its wait instead of spinning forever (#2434).
.qt.qetl.job.bounded.state.test_an_unbreakable_dead_lock_is_refused_within_the_wait:{[t]
    path:.qt.qetl.job.bounded.state.plant_lock[`brk_noowner;.qt.qetl.job.bounded.state.dead_pid;string .z.h];
    system"mkdir -p ",path,".break";
    t0:.z.p;
    .qunit.assertThrows[.qetl.job.bounded.state.with_lock_within[;0D00:00:01;{x};enlist 1];path;
        "ledger lock: could not take the lock*";"the dead holder's lock cannot be broken, so the wait ends in the refusal"];
    .qunit.assertTrue[(.z.p-t0)<0D00:00:03;"and it gives up at the wait, not never"];
    system"rm -rf ",path,".break";
    .qetl.job.bounded.state.release_lock[`brk_noowner]};

.qt.qetl.job.bounded.state.test_with_file_lock_still_takes_a_mutex_a_dead_process_left:{[t]
    path:.qetl.job.bounded.state.file_lock_path `brk_ledger;
    system"rm -rf ",path;
    system"mkdir -p ",path;
    (hsym `$path,"/owner") 0: enlist .j.j `pid`started`host!(.qt.qetl.job.bounded.state.dead_pid;.z.p;string .z.h);
    .qunit.assertEquals[.qetl.job.bounded.state.with_file_lock[`brk_ledger;{x+1};enlist 41];42;
        "the stale mutex is broken through break_stale and the section runs"]};

/ --- a lock held for another process (#1168) ------------------------------
/ .
/ uqs data migrate takes an HDB root's lock through a short-lived q that
/ names the migration's own pid as the holder, so its liveness - not that q's
/ - decides whether the lock is stale. pid 1 stands for a live holder that
/ is not this process: it is always running.

/ A fresh lock path in the test status directory.
.qt.qetl.job.bounded.state.held_for:{[nm] p:.qetl.job.bounded.state.file_lock_path nm; system"rm -rf ",p; p}

.qt.qetl.job.bounded.state.test_a_lock_taken_for_a_live_process_blocks_a_writer:{[t]
    p:.qetl.job.bounded.state.take_lock_file[.qt.qetl.job.bounded.state.held_for[`for_live];0D;1];
    .qunit.assertEquals["j"$(.qetl.job.bounded.state.read_owner p)`pid;1;"the owner is the process it was taken for"];
    .qunit.assertThrows[.qetl.job.bounded.state.with_lock_within[;0D00:00:00.05;{x};enlist 1];p;
        "*held by pid 1 on*";"its holder is alive, so a writer waits and gives up"];
    .qunit.assertEquals[.qetl.job.bounded.state.release_lock_file[p;1];1b;"and its holder releases it"]};

.qt.qetl.job.bounded.state.test_a_lock_taken_for_a_process_that_died_is_broken:{[t]
    p:.qetl.job.bounded.state.take_lock_file[.qt.qetl.job.bounded.state.held_for[`for_dead];0D;.qt.qetl.job.bounded.state.dead_pid];
    .qunit.assertEquals[.qetl.job.bounded.state.with_lock_within[p;0D00:00:01;{x+1};enlist 41];42;
        "a migration killed while holding the root's lock does not wedge the next writer"];
    .qunit.assertTrue[()~key hsym `$p;"and the writer released it"]};

.qt.qetl.job.bounded.state.test_release_lock_file_leaves_another_holders_lock:{[t]
    p:.qetl.job.bounded.state.take_lock_file[.qt.qetl.job.bounded.state.held_for[`for_other];0D;1];
    .qunit.assertThrows[.qetl.job.bounded.state.release_lock_file[;.z.i];p;
        "release_lock_file: left in place - held by*";"releasing for the wrong pid is refused"];
    .qunit.assertTrue[not ()~key hsym `$p;"and the holder's lock is left in place"];
    .qetl.job.bounded.state.release_lock_file[p;1]};

.qt.qetl.job.bounded.state.test_releasing_a_lock_already_gone_is_not_an_error:{[t]
    .qunit.assertEquals[.qetl.job.bounded.state.release_lock_file[.qt.qetl.job.bounded.state.held_for[`for_gone];.z.i];0b;"nothing to release"]};

.qt.qetl.job.bounded.state.test_a_dead_holder_named_in_another_case_of_this_host_is_broken:{[t]
    / .z.h is lower-case on macOS, gethostname() need not be (#726): a
    / holder recorded either way is on this host.
    .qt.qetl.job.bounded.state.plant_lock[`lock_hostcase;.qt.qetl.job.bounded.state.dead_pid;upper string .z.h];
    .qunit.assertTrue[0<count .qetl.job.bounded.state.acquire_lock[`lock_hostcase];
        "the host is compared without case, so the dead holder's lock is broken"];
    .qetl.job.bounded.state.release_lock[`lock_hostcase]};

/ --- a release removes only the caller's own lock (#3106) ------------------------------------------

.qt.qetl.job.bounded.state.test_release_lock_leaves_another_instances_lock_in_place:{[t]
    / the cleanup of a second instance that acquire_lock refused must not remove the first's lock
    path:.qt.qetl.job.bounded.state.plant_lock[`lock_other;.z.i+0;string .z.h];
    (hsym `$path,"/owner") 0: enlist .j.j `pid`started`host!(1;.z.p;string .z.h);
    .qetl.job.bounded.state.release_lock[`lock_other];
    .qunit.assertTrue[not ()~key hsym `$path;"another process's lock is still there"];
    .qetl.job.bounded.state.rm_lock path;
    / its own is removed, and releasing what is not held is still quiet
    .qetl.job.bounded.state.acquire_lock[`lock_own];
    .qetl.job.bounded.state.release_lock[`lock_own];
    .qunit.assertTrue[()~key hsym `$.qetl.job.bounded.state.lock_path`lock_own;"this process's own lock is removed"];
    .qetl.job.bounded.state.release_lock[`lock_own]};

.qt.qetl.job.bounded.state.test_with_lock_within_does_not_remove_a_lock_another_process_took_meanwhile:{[t]
    path:.qetl.job.bounded.state.lock_dir[],"/lost.lock";
    .qetl.job.bounded.state.rm_lock path;
    / the body outlives its lock: broken as stale, and taken by a live other
    other:"J"$first system"ps -o ppid= -p ",string .z.i;
    f:{[path;other;x] .qetl.job.bounded.state.rm_lock path; .qetl.job.bounded.state.take_lock_file[path;0D;other]; `done}[path;other];
    .qunit.assertThrows[.qetl.job.bounded.state.with_lock_within[path;0D00:00:01;f;];enlist 0;"release_lock_file: left in place - held by*";"a lock lost under a finished body is an error of its own"];
    .qunit.assertTrue[not ()~key hsym `$path;"and the other process's lock is left in place"];
    .qetl.job.bounded.state.rm_lock path;
    / the body's own error comes first
    g:{[path;other;x] .qetl.job.bounded.state.rm_lock path; .qetl.job.bounded.state.take_lock_file[path;0D;other]; '"body failed"}[path;other];
    .qunit.assertThrows[.qetl.job.bounded.state.with_lock_within[path;0D00:00:01;g;];enlist 0;"body failed";"the body's error is the one thrown"];
    .qunit.assertTrue[not ()~key hsym `$path;"and still the other's lock stays"];
    .qetl.job.bounded.state.rm_lock path;
    .qunit.assertEquals[.qetl.job.bounded.state.with_lock_within[path;0D00:00:01;{x+1};enlist 1];2;"an ordinary run is unchanged"];
    .qunit.assertTrue[()~key hsym `$path;"and releases its lock"]};

.qt.qetl.job.bounded.state.test_a_lock_path_with_a_space_is_one_directory:{[t]
    d:.qetl.job.bounded.state.lock_dir[],"/with space";
    system"rm -rf ",.qetl.job.bounded.state.shell_word d;
    system"mkdir -p ",.qetl.job.bounded.state.shell_word d;
    .qunit.assertEquals[.qetl.job.bounded.state.with_lock_within[d,"/hdb.write.lock";0D00:00:01;{x+1};enlist 1];2;
        "taken and released, quoted as one shell word"];
    .qunit.assertEquals[key hsym `$d;`symbol$();"leaving nothing behind"];
    system"rm -rf ",.qetl.job.bounded.state.shell_word d};

/ --- durable ledger files ------------------------------------------------

.qt.qetl.job.bounded.state.durable_path:{[nm] "build/test-status/",nm}

.qt.qetl.job.bounded.state.test_durable_set_round_trips_exact_types:{[t]
    p:.qt.qetl.job.bounded.state.durable_path["dur_roundtrip"];
    v:([] a:1 2j; ts:(.z.p;0Wp); g:2?0Ng);
    .qetl.job.bounded.state.durable_set[p;v];
    .qunit.assertEquals[.qetl.job.bounded.state.durable_get p;v;"types, the 0Wp sentinel and guids survive"];
    .qunit.assertTrue[()~key hsym `$p,".tmp";"no temporary file is left behind"]};

/ durable_replace syncs the new file and its directory: a bare name's directory is "." (a char
/ atom there was refused by shell_word).
.qt.qetl.job.bounded.state.test_durable_set_syncs_a_bare_name:{[t]
    p:"dur_synced_bare";
    .qetl.job.bounded.state.durable_set[p;([] a:enlist 1)];
    r:.qetl.job.bounded.state.durable_get_exact["t";p];
    .qetl.job.bounded.state.durable_remove p;
    .qunit.assertEquals[r;([] a:enlist 1);"the synced write reads back"]}

/ Where sync takes paths it syncs the file and its directory; a directory that cannot be synced (overlay, NFS) is logged,
/ not raised - the write landed. A stand-in sync on PATH records its arguments and refuses a directory.
/ The stand-in lives outside the status dir, which other suites list file by file, and is removed after.
.qt.qetl.job.bounded.state.test_a_synced_write_logs_a_directory_it_cannot_sync:{[t]
    fb:"build/fakesync_",string .z.i; system "command rm -rf ",fb,"; mkdir -p ",fb;
    lf:fb,"/args";
    (hsym `$fb,"/sync") 0: ("#!/bin/sh";"echo \"$1\" >> ",lf;"[ -d \"$1\" ] && exit 1";"exit 0");
    system "chmod +x ",fb,"/sync";
    was:getenv`PATH; fs:.qetl.job.bounded.state.fsyncs;
    setenv[`PATH;(first system "pwd"),"/",fb,":",was]; `.qetl.job.bounded.state.fsyncs set 1b;
    p:.qt.qetl.job.bounded.state.durable_path["dur_fsync"];
    got:.qt.support.captured_log[0b] {[p;unused] .qetl.job.bounded.state.durable_set[p;([] a:enlist 1)]}[p];
    setenv[`PATH;was]; `.qetl.job.bounded.state.fsyncs set fs;
    args:read0 hsym `$lf; system "command rm -rf ",fb;
    .qunit.assertEquals[args;(p,".tmp";"build/test-status");"the file, then its directory"];
    .qunit.assertEquals[.qetl.job.bounded.state.durable_get_exact["t";p];([] a:enlist 1);"the write landed"];
    .qunit.assertTrue[any (got[;2] where `WARNING=got[;0]) like "*could not be synced*";"and the directory is logged"]};

.qt.qetl.job.bounded.state.test_durable_set_keeps_the_previous_generation:{[t]
    p:.qt.qetl.job.bounded.state.durable_path["dur_generations"];
    system"rm -f ",p," ",p,".bak";
    .qetl.job.bounded.state.durable_set[p;([] a:enlist 1)];
    .qetl.job.bounded.state.durable_set[p;([] a:1 2)];
    .qunit.assertEquals[get hsym `$p,".bak";([] a:enlist 1);".bak is the file as it was before the last write"]};

/ What `set` straight onto the ledger used to leave after a crash mid-write.
.qt.qetl.job.bounded.state.test_a_truncated_file_falls_back_to_its_previous_generation:{[t]
    p:.qt.qetl.job.bounded.state.durable_path["dur_truncated"];
    .qetl.job.bounded.state.durable_set[p;([] a:enlist 1)];
    .qetl.job.bounded.state.durable_set[p;([] a:1 2 3)];
    system"printf 'garbage' > ",p;
    .qunit.assertEquals[.qetl.job.bounded.state.durable_get p;([] a:enlist 1);
        "an unreadable file is replaced by the last good generation, not an error for every reader"]};

.qt.qetl.job.bounded.state.test_neither_readable_is_refused_naming_both:{[t]
    p:.qt.qetl.job.bounded.state.durable_path["dur_both_bad"];
    system"printf 'garbage' > ",p,"; printf 'garbage' > ",p,".bak";
    e:.qunit.assertThrows[.qetl.job.bounded.state.durable_get;p;"durable_get: *";"no silent empty ledger"];
    .qunit.assertTrue[e like "*and so is its .bak*";"and it says the fallback failed too"]};

/ #3150: for a file whose writes also withdraw, the .bak is not a safe
/ fallback - durable_get_exact reads the newest generation or refuses.
.qt.qetl.job.bounded.state.test_durable_get_exact_never_reads_the_bak:{[t]
    p:.qt.qetl.job.bounded.state.durable_path["dur_exact"];
    .qetl.job.bounded.state.durable_set[p;([] a:enlist 1)];
    .qetl.job.bounded.state.durable_set[p;([] a:1 2)];
    .qunit.assertEquals[.qetl.job.bounded.state.durable_get_exact["who";p];([] a:1 2);"the newest generation, when it reads"];
    system"printf 'garbage' > ",p;
    .qunit.assertThrows[.qetl.job.bounded.state.durable_get_exact["who";];p;"who: unreadable - restore it; its .bak is not used*";
        "an unreadable file is refused, not replaced by the generation before"]};

.qt.qetl.job.bounded.state.test_durable_lines_keeps_text_and_the_previous_generation:{[t]
    p:.qt.qetl.job.bounded.state.durable_path["dur_lines"];
    .qetl.job.bounded.state.durable_remove p;
    .qetl.job.bounded.state.durable_lines[p;enlist "first"];
    .qetl.job.bounded.state.durable_lines[p;("second";"line")];
    .qunit.assertEquals[(read0 hsym `$p;read0 hsym `$p,".bak");(("second";"line");enlist "first");
        "the file holds the new lines and .bak the old ones"];
    .qunit.assertTrue[()~key hsym `$p,".tmp";"no temporary file is left behind"]};

.qt.qetl.job.bounded.state.test_durable_remove_takes_the_previous_generation_with_it:{[t]
    p:.qt.qetl.job.bounded.state.durable_path["dur_remove"];
    .qetl.job.bounded.state.durable_set[p;1];
    .qetl.job.bounded.state.durable_set[p;2];
    .qetl.job.bounded.state.durable_remove p;
    .qunit.assertEquals[{()~key hsym `$x} each p,/:("";".bak";".tmp");111b;
        "nothing is left for a later reader to fall back to"]};

/ Durable writes under a status directory whose path is several shell words
/ with metacharacters in them (#2324). Unquoted, `mkdir -p`, `ln`, `mv` and
/ `rm -f` split it: the write threw 'os with only the .tmp on disk, and the
/ rm removed `<root>/state`, the path's first word.
.qt.qetl.job.bounded.state.test_durable_writes_hold_under_a_path_of_several_shell_words:{[t]
    root:"build/test-status/odd";
    system"rm -rf ",.qetl.job.bounded.state.shell_word root;
    system"mkdir -p ",.qetl.job.bounded.state.shell_word root;
    (hsym `$root,"/state") 0: enlist "keep";
    setenv[`UQF_STATUS_DIR;root,"/state with spaces;$HOME 'q'"];
    w:`odd_paths;
    r:@[{[w]
        .qetl.job.bounded.state.save_checkpoint[w;.qt.qetl.job.bounded.state.ckpt_spec;2026.09.02D00:00:00.000000000];
        .qetl.job.bounded.state.save_checkpoint[w;.qt.qetl.job.bounded.state.ckpt_spec;2026.09.03D00:00:00.000000000];
        p:.qetl.job.bounded.state.checkpoint_path w;
        got:.qetl.job.bounded.state.load_checkpoint[w;.qt.qetl.job.bounded.state.ckpt_spec];
        bak:not ()~key hsym `$p,".bak";
        .qetl.job.bounded.state.clear_checkpoint w;
        (got;bak;{()~key hsym `$x} each p,/:("";".bak";".tmp"))};w;{[e] e}];
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    kept:@[read0;hsym `$root,"/state";{[e] ()}];
    system"rm -rf ",.qetl.job.bounded.state.shell_word root;
    .qunit.assertEquals[r;(2026.09.03D00:00:00.000000000;1b;111b);
        "saved twice keeping a .bak, read back, then removed with every generation"];
    .qunit.assertEquals[kept;enlist "keep";"and nothing outside the state directory was touched"]};

/ --- checkpoints survive a crash mid-write (#633) -----------------------

.qt.qetl.job.bounded.state.ckpt_spec:`source_version`range_from`range_to!(`v1;2026.09.01D00:00:00.000000000;2026.09.05D00:00:00.000000000)

/ What 0: onto the checkpoint used to leave after a kill mid-write.
.qt.qetl.job.bounded.state.truncate_checkpoint:{[w] system"printf '{\"source_version\":\"v1\",\"ra' > ",.qetl.job.bounded.state.checkpoint_path w}

.qt.qetl.job.bounded.state.test_a_truncated_checkpoint_resumes_from_the_previous_one:{[t]
    w:`ckpt_truncated;
    .qetl.job.bounded.state.clear_checkpoint w;
    .qetl.job.bounded.state.save_checkpoint[w;.qt.qetl.job.bounded.state.ckpt_spec;2026.09.02D00:00:00.000000000];
    .qetl.job.bounded.state.save_checkpoint[w;.qt.qetl.job.bounded.state.ckpt_spec;2026.09.03D00:00:00.000000000];
    .qt.qetl.job.bounded.state.truncate_checkpoint[w];
    .qunit.assertEquals[.qetl.job.bounded.state.load_checkpoint[w;.qt.qetl.job.bounded.state.ckpt_spec];2026.09.02D00:00:00.000000000;
        "an earlier cursor of the same run: one window done again, not the whole run"]};

.qt.qetl.job.bounded.state.test_an_unreadable_checkpoint_with_nothing_before_it_is_refused:{[t]
    w:`ckpt_unreadable;
    .qetl.job.bounded.state.clear_checkpoint w;
    .qetl.job.bounded.state.save_checkpoint[w;.qt.qetl.job.bounded.state.ckpt_spec;2026.09.02D00:00:00.000000000];
    .qt.qetl.job.bounded.state.truncate_checkpoint[w];
    e:.qunit.assertThrows[.qetl.job.bounded.state.load_checkpoint[w;];.qt.qetl.job.bounded.state.ckpt_spec;"load_checkpoint: *";
        "refused, never a quiet restart from the beginning"];
    .qunit.assertTrue[e like "*uqs job checkpoint remove ckpt_unreadable*";"and it says how to start over"]};

/ A window refilled behind the cursor - a gap coverage planned - does not move the run's cursor back (#3197).
.qt.qetl.job.bounded.state.test_a_checkpoint_never_moves_back_within_one_run:{[t]
    w:`ckpt_monotone;
    .qetl.job.bounded.state.clear_checkpoint w;
    .qetl.job.bounded.state.save_checkpoint[w;.qt.qetl.job.bounded.state.ckpt_spec;2026.09.04D00:00:00.000000000];
    .qetl.job.bounded.state.save_checkpoint[w;.qt.qetl.job.bounded.state.ckpt_spec;2026.09.02D00:00:00.000000000];
    got:.qetl.job.bounded.state.load_checkpoint[w;.qt.qetl.job.bounded.state.ckpt_spec];
    other:@[.qt.qetl.job.bounded.state.ckpt_spec;`source_version;:;`v2];
    .qetl.job.bounded.state.save_checkpoint[w;other;2026.09.02D00:00:00.000000000];
    fresh:.qetl.job.bounded.state.load_checkpoint[w;other];
    .qetl.job.bounded.state.clear_checkpoint w;
    .qunit.assertEquals[(got;fresh);2026.09.04D00:00:00.000000000 2026.09.02D00:00:00.000000000;
        "the furthest window of the same run stands; another run's cursor is its own"]};

.qt.qetl.job.bounded.state.test_clearing_a_checkpoint_removes_its_previous_generation:{[t]
    w:`ckpt_cleared;
    .qetl.job.bounded.state.save_checkpoint[w;.qt.qetl.job.bounded.state.ckpt_spec;2026.09.02D00:00:00.000000000];
    .qetl.job.bounded.state.save_checkpoint[w;.qt.qetl.job.bounded.state.ckpt_spec;2026.09.03D00:00:00.000000000];
    p:.qetl.job.bounded.state.clear_checkpoint w;
    .qunit.assertEquals[{()~key hsym `$x} each p,/:("";".bak";".tmp");111b;
        "a cleared checkpoint cannot come back through its .bak"]};

.qt.qetl.job.bounded.state.test_a_lock_still_being_acquired_is_never_broken:{[t]
    / mkdir and the owner write are two steps. A competitor looking in
    / between sees no owner file, and that lock is live, not stale.
    .qetl.job.bounded.state.release_lock[`lock_midacquire];
    system"mkdir -p ",.qetl.job.bounded.state.lock_path[`lock_midacquire];
    .qunit.assertThrows[{.qetl.job.bounded.state.acquire_lock[x]};`lock_midacquire;"*is already running*";
        "an ownerless lock is mid-acquire, not abandoned"];
    .qetl.job.bounded.state.release_lock[`lock_midacquire]};

/ --- a call that fails while the command it started goes on ------------------
/ .
/ What a SIGTERM does to KDB-X: `system` throws 'os, and the child it forked finishes by itself. Here a command of the
/ same name earlier on PATH does that - it hands the work to a process of its own and fails - so PeachQ, which a SIGTERM
/ ends, runs the test too.

/ Run f . args with `name` replaced by a shell script.
.qt.qetl.job.bounded.state.shimmed:{[name;script;f;args]
    d:first system"mktemp -d"; path:getenv`PATH;
    (hsym `$d,"/",name) 0: ("#!/bin/sh";script); system"chmod +x ",d,"/",name;
    setenv[`PATH;d,":",path];
    r:@[{[fa] (1b;(fa 0) . fa 1)};(f;args);{[e] (0b;e)}];
    setenv[`PATH;path]; system"rm -rf ",d;
    $[first r; last r; 'last r]}

/ The root lock was left behind, held by the process itself, which then waited ten minutes for it.
.qt.qetl.job.bounded.state.test_a_lock_is_given_up_although_the_removal_reports_failure:{[t]
    late:"(sleep 0.2; exec /bin/rm \"$@\") >/dev/null 2>&1 & exit 1";
    / fails the first time and does nothing: the call was cut short before its command began
    never:"[ -e \"$0.once\" ] && exec /bin/rm \"$@\"; : > \"$0.once\"; exit 1";
    {[s]
        path:(first system"mktemp -d"),"/x.write.lock";
        .qetl.job.bounded.state.take_lock_file[path;0D00:00:01;.z.i];
        r:.qt.qetl.job.bounded.state.shimmed["rm";s;.qetl.job.bounded.state.release_lock_file;(path;.z.i)];
        .qunit.assertEquals[(r;()~key hsym `$path);11b;"released, and gone"];
        .qunit.assertEquals[.qetl.job.bounded.state.take_lock_file[path;0D;.z.i];path;"so it can be taken again at once"]} each (late;never);};

/ The rename landed after the call had failed: the lock was the process's own, and it waited for its holder to finish.
.qt.qetl.job.bounded.state.test_a_lock_taken_although_the_rename_reports_failure_is_had:{[t]
    path:(first system"mktemp -d"),"/x.write.lock";
    / the shell that would report the status is killed, so the call returns nothing
    late:"(sleep 0.2; exec /usr/bin/perl \"$@\") >/dev/null 2>&1 & kill -9 $PPID";
    r:.qt.qetl.job.bounded.state.shimmed["perl";late;.qetl.job.bounded.state.try_take;(path;.z.i)];
    .qunit.assertEquals[r;0;"taken"];
    .qunit.assertEquals[.qetl.job.bounded.state.owned_by[.qetl.job.bounded.state.read_owner path;.z.i];1b;"by this process"];
    never:.qt.qetl.job.bounded.state.shimmed["perl";"kill -9 $PPID";.qetl.job.bounded.state.try_take;(path,"2";.z.i)];
    .qunit.assertEquals[(never;()~key hsym `$path,"2");(1;1b);"and one whose rename never ran is not"];
    .qunit.assertEquals[.qetl.job.bounded.state.try_take[path;.z.i];1;"one already there is refused as before"]};

/ A process stopped while it takes the lock (#2679). The owner is written
/ before the lock exists, so an interrupt anywhere before the rename leaves no
/ lock at all - not an ownerless one that reads as live forever.
.qt.qetl.job.bounded.state.test_an_interrupt_while_taking_the_lock_leaves_no_ownerless_lock:{[t]
    path:.qetl.job.bounded.state.file_lock_path[`ledger_crash];
    system"rm -rf ",path," ",path,".*";
    / The interrupt: the owner write throws, as 'os does when SIGTERM lands in it.
    real:.qetl.job.bounded.state.write_owner_as;
    `.qetl.job.bounded.state.write_owner_as set {[p;i] '"os"};
    r:@[{.qetl.job.bounded.state.try_take[x;.z.i]};path;{[e] `thrown}];
    `.qetl.job.bounded.state.write_owner_as set real;
    .qunit.assertEquals[r;1;"the interrupted take reports that it did not get the lock"];
    .qunit.assertEquals[key hsym `$path;();"and there is no lock directory, ownerless or otherwise"];
    .qunit.assertEquals[count system"ls -d ",path,".* 2>/dev/null || true";0;"and no half-made sibling is left"];
    .qunit.assertEquals[.qetl.job.bounded.state.with_file_lock[`ledger_crash;{[n] n};enlist 7];7;
        "the next run takes the lock"];
    .qunit.assertEquals[key hsym `$path;();"and releases it"]};

.qt.qetl.job.bounded.state.test_a_sibling_left_by_a_killed_take_is_not_a_lock:{[t]
    / SIGKILL between the owner write and the rename leaves the sibling.
    path:.qetl.job.bounded.state.file_lock_path[`ledger_sibling];
    system"rm -rf ",path," ",path,".*";
    sib:path,".AbCdEf";
    system"mkdir -p ",sib;
    .qetl.job.bounded.state.write_owner_as[sib;.z.i];
    .qunit.assertEquals[.qetl.job.bounded.state.with_file_lock[`ledger_sibling;{[n] n};enlist 9];9;
        "a leftover sibling, even with a live owner in it, does not hold the lock"];
    system"rm -rf ",sib};

.qt.qetl.job.bounded.state.test_a_taken_lock_always_names_its_holder:{[t]
    path:.qetl.job.bounded.state.file_lock_path[`ledger_owned];
    system"rm -rf ",path;
    .qunit.assertEquals[.qetl.job.bounded.state.try_take[path;.z.i];0;"the lock is made"];
    o:.qetl.job.bounded.state.read_owner[path];
    .qunit.assertEquals["j"$o`pid;"j"$.z.i;"with its holder already recorded"];
    .qunit.assertEquals[.qetl.job.bounded.state.try_take[path;.z.i];1;"a second take is refused, as mkdir refused it"];
    .qunit.assertEquals[.qetl.job.bounded.state.read_owner[path]~o;1b;"and leaves the holder's record as it was"];
    .qunit.assertEquals[count system"ls -d ",path,".* 2>/dev/null || true";0;"the refused take cleans up its sibling"];
    system"rm -rf ",path};

.qt.qetl.job.bounded.state.test_the_refusal_names_the_holder_it_found:{[t]
    .qt.qetl.job.bounded.state.plant_lock[`lock_named;.z.i;string .z.h];
    .qunit.assertThrows[{.qetl.job.bounded.state.acquire_lock[x]};`lock_named;"*pid ",string[.z.i],"*";
        "the refusal prints the pid it checked, so 'is already running' is a finding rather than an assumption"];
    .qetl.job.bounded.state.release_lock[`lock_named]};

.qt.qetl.job.bounded.state.test_a_dead_holder_does_not_wedge_the_shared_ledger_mutex:{[t]
    / The per-worker lock refuses; this one WAITS, so a dead holder used to
    / cost every worker on the host five seconds and then a hard error,
    / forever. It must break the lock and proceed instead.
    path:.qetl.job.bounded.state.file_lock_path[`ledger_stale];
    system"rm -rf ",path;
    system"mkdir -p ",path;
    (hsym `$path,"/owner") 0: enlist .j.j `pid`started`host!(.qt.qetl.job.bounded.state.dead_pid;.z.p;string .z.h);
    .qunit.assertEquals[.qetl.job.bounded.state.with_file_lock[`ledger_stale;{[n] n};enlist 7];7;
        "the ledger mutex breaks a dead holder's lock rather than timing out behind it"];
    system"rm -rf ",path};

/ --- clearing a checkpoint under the worker's lock (#1863) --------------

.qt.qetl.job.bounded.state.plant_ckpt:{[w]
    p:.qetl.job.bounded.state.checkpoint_path w;
    {(hsym `$x) 0: enlist "{}"} each p,/:("";".bak";".tmp");
    p}

.qt.qetl.job.bounded.state.gone:{[p] {()~key hsym `$x} each p,/:("";".bak";".tmp")}

.qt.qetl.job.bounded.state.test_a_clear_under_a_live_lock_refuses_and_touches_nothing:{[t]
    w:`clr_live;
    p:.qt.qetl.job.bounded.state.plant_ckpt w;
    .qt.qetl.job.bounded.state.plant_lock[w;.z.i;string .z.h];
    r:.qetl.job.bounded.state.clear_checkpoint_locked[w;0b];
    .qunit.assertEquals[r`status;`held;"a live holder refuses the clear"];
    .qunit.assertTrue[(string r`holder) like "pid ",(string .z.i),"*";"and the answer names the holder"];
    .qunit.assertEquals[.qt.qetl.job.bounded.state.gone p;000b;"no generation is deleted, so nothing can be resurrected"];
    .qunit.assertTrue[.qetl.job.bounded.state.lock_held w;"the holder's lock is untouched"];
    .qetl.job.bounded.state.release_lock w;
    .qetl.job.bounded.state.durable_remove p};

.qt.qetl.job.bounded.state.test_a_clear_under_a_stale_lock_clears_every_generation:{[t]
    w:`clr_stale;
    p:.qt.qetl.job.bounded.state.plant_ckpt w;
    .qt.qetl.job.bounded.state.plant_lock[w;.qt.qetl.job.bounded.state.dead_pid;string .z.h];
    r:.qetl.job.bounded.state.clear_checkpoint_locked[w;0b];
    .qunit.assertEquals[r`status;`cleared;"a dead holder's lock does not block"];
    .qunit.assertEquals[.qt.qetl.job.bounded.state.gone p;111b;"path, .bak and .tmp are all gone"];
    .qunit.assertTrue[not .qetl.job.bounded.state.lock_held w;"and the lock taken for the clear is released"]};

.qt.qetl.job.bounded.state.test_a_clear_with_no_lock_clears_and_with_nothing_reports_none:{[t]
    w:`clr_none;
    p:.qt.qetl.job.bounded.state.plant_ckpt w;
    .qetl.job.bounded.state.release_lock w;
    .qunit.assertEquals[(.qetl.job.bounded.state.clear_checkpoint_locked[w;0b])`status;`cleared;"cleared"];
    .qunit.assertEquals[.qt.qetl.job.bounded.state.gone p;111b;"every generation"];
    r:.qetl.job.bounded.state.clear_checkpoint_locked[w;0b];
    .qunit.assertEquals[r`status;`none;"nothing left to clear"];
    .qunit.assertEquals[`$.qetl.job.bounded.state.checkpoint_path w;r`path;"the answer names q's own checkpoint path"]};

.qt.qetl.job.bounded.state.test_a_dry_clear_deletes_nothing_and_takes_no_lock:{[t]
    w:`clr_dry;
    p:.qt.qetl.job.bounded.state.plant_ckpt w;
    .qetl.job.bounded.state.release_lock w;
    r:.qetl.job.bounded.state.clear_checkpoint_locked[w;1b];
    .qunit.assertEquals[r`status;`would_clear;"reports what it would do"];
    .qunit.assertEquals[.qt.qetl.job.bounded.state.gone p;000b;"deletes nothing"];
    .qunit.assertTrue[not .qetl.job.bounded.state.lock_held w;"and leaves no lock"];
    .qt.qetl.job.bounded.state.plant_lock[w;.z.i;string .z.h];
    .qunit.assertEquals[(.qetl.job.bounded.state.clear_checkpoint_locked[w;1b])`status;`held;"a live lock is refused on a dry run too"];
    .qetl.job.bounded.state.release_lock w;
    .qetl.job.bounded.state.durable_remove p};

/ The generation list is durable_remove's alone. A file it learns to remove
/ is removed by the locked clear with no other edit - which is the point of
/ the clear running in q.
.qt.qetl.job.bounded.state.test_a_generation_added_to_durable_remove_is_cleared_too:{[t]
    w:`clr_generation;
    p:.qt.qetl.job.bounded.state.plant_ckpt w;
    (hsym `$p,".old") 0: enlist "{}";
    original:.qetl.job.bounded.state.durable_remove;
    .qetl.job.bounded.state.durable_remove:{[path] system"rm -f ",path," ",path,".bak ",path,".tmp ",path,".old"; path};
    r:@[.qetl.job.bounded.state.clear_checkpoint_locked[w];0b;{[e] e}];
    .qetl.job.bounded.state.durable_remove:original;
    .qunit.assertEquals[r`status;`cleared;"cleared"];
    .qunit.assertTrue[()~key hsym `$p,".old";"the extra generation went with it"]};

/ --- pid liveness and ownership (#3151) -------------------------------------------------------------

/ `f x` with no `ps` on the PATH, as in a slim container image without procps, restoring it after.
.qt.qetl.job.bounded.state.without_ps:{[f;x]
    was:getenv`PATH;
    empty:first system"mktemp -d";
    `PATH setenv empty;
    r:@[f;x;{[was;e] `PATH setenv was; 'e}[was]];
    `PATH setenv was;
    r}

.qt.qetl.job.bounded.state.test_a_live_pid_is_alive_when_ps_cannot_be_run:{[t]
    / the shell answers 127, which once read as "no such process" and broke every live lock
    .qunit.assertTrue[.qt.qetl.job.bounded.state.without_ps[.qetl.job.bounded.state.pid_alive;.z.i];
        "with no ps, a pid cannot be proven dead, so it counts as alive"];
    path:.qt.qetl.job.bounded.state.plant_lock[`lock_nops;.z.i;string .z.h];
    .qunit.assertFalse[.qt.qetl.job.bounded.state.without_ps[.qetl.job.bounded.state.break_stale;path];
        "and a live holder's lock is not broken"];
    .qunit.assertTrue[.qetl.job.bounded.state.lock_held`lock_nops;"it is still there"];
    .qetl.job.bounded.state.release_lock[`lock_nops]};

/ A zombie and the parent that will never reap it: `zombie pid;parent pid`.
/ The parent forks a child, then execs into a `sleep` that never waits; the
/ child exits only once ps shows its parent IS that sleep, so it cannot have
/ been reaped by the shell first (#3304: a `sleep 0` could exit and be reaped
/ before the exec, and a probe bounded by a count of polls gave up under load).
/ Kill the parent when done: init then reaps the zombie.
.qt.qetl.job.bounded.state.zombie:{[]
    dir:first system"mktemp -d";
    script:dir,"/zombie.sh"; f:dir,"/pids";
    (hsym `$script) 0: (
        "( while :; do c=$(ps -o comm= -p $$); case \"$c\" in *sleep|'') exit 0;; esac; sleep 0.01; done ) &";
        "echo \"$! $$\" > \"$1.tmp\"; mv \"$1.tmp\" \"$1\"";
        "exec sleep 60");
    system"sh ",script," ",f," > /dev/null 2>&1 &";
    deadline:.z.p+0D00:00:30;
    while[.z.p<deadline;
        pids:@[{"J"$" " vs first read0 hsym `$x};f;{[e] 0N 0N}];
        / the state as one string, "" when ps printed nothing or failed: a char atom here once reached trim, which KDB-X refuses with 'type
        st:$[(2=count pids) and not null first pids; raze @[system;"ps -o stat= -p ",string first pids;{[e] ""}]; ""];
        if[(0<count st) and "Z"=first trim st; :pids];
        system"sleep 0.05"];
    '"the probe made no zombie in 30s"}

.qt.qetl.job.bounded.state.test_a_zombie_is_not_alive_and_its_lock_is_broken:{[t]
    / a crashed worker its parent has not reaped: ps still lists it, with state Z
    pids:.qt.qetl.job.bounded.state.zombie[]; z:first pids;
    alive:.qetl.job.bounded.state.pid_alive z;
    .qt.qetl.job.bounded.state.plant_lock[`lock_zombie;z;string .z.h];
    taken:0<count .qetl.job.bounded.state.acquire_lock`lock_zombie;
    .qetl.job.bounded.state.release_lock`lock_zombie;
    system"kill ",string last pids;
    .qunit.assertFalse[alive;"a zombie has exited: it runs nothing and holds nothing"];
    .qunit.assertTrue[taken;"so the lock it left is broken and retaken"]};

.qt.qetl.job.bounded.state.test_release_lock_file_leaves_a_lock_of_this_pid_in_another_pid_space:{[t]
    / another container on this hostname whose worker has this process's pid number
    path:.qt.qetl.job.bounded.state.plant_spaced[`lock_twin;.z.i;"boot-b/pid:[2]"];
    .qunit.assertThrows[.qt.qetl.job.bounded.state.in_space["boot-a/pid:[1]";.qetl.job.bounded.state.release_lock_file[;.z.i]];path;
        "*in another pid space (boot-b*";"its lock is not this process's to remove"];
    .qunit.assertTrue[not ()~key hsym `$path;"and it is left in place"];
    .qetl.job.bounded.state.rm_lock path};

.qt.qetl.job.bounded.state.test_owned_by_needs_the_pid_the_host_and_the_pid_space:{[t]
    o:`pid`host`pid_space!(.z.i;string .z.h;"boot-a/pid:[1]");
    own:.qt.qetl.job.bounded.state.in_space["boot-a/pid:[1]";.qetl.job.bounded.state.owned_by[;.z.i]];
    .qunit.assertTrue[own o;"this pid, here, in this pid space"];
    .qunit.assertFalse[own @[o;`pid_space;:;"boot-b/pid:[2]"];"not in another pid space"];
    .qunit.assertTrue[own `pid`host#o;"an owner recording no pid space is judged by host alone"];
    .qunit.assertFalse[own @[o;`host;:;"elsewhere.example"];"not on another host"];
    .qunit.assertFalse[own ();"not an unrecorded holder"]};

/ --- #3259 ----------------------------------------------------------------

/ A lock that cannot be made at all - its directory is not writable - was read as one
/ that exists: reported as "already running" by an unrecorded holder, or waited on.
.qt.qetl.job.bounded.state.test_a_lock_that_cannot_be_made_is_an_error_not_a_holder:{[t]
    d:"build/test-status/readonly";
    system"rm -rf ",d; system"mkdir -p ",d; system"chmod 555 ",d;
    take:@[.qetl.job.bounded.state.take_lock_file[;0D00:00:01;.z.i];d,"/ro.lock";{[e] e}];
    held:@[{setenv[`UQF_STATUS_DIR;x]; r:.qetl.job.bounded.state.clear_checkpoint_locked[`ro_worker;0b]; setenv[`UQF_STATUS_DIR;"build/test-status"]; r};
        d;{[e] setenv[`UQF_STATUS_DIR;"build/test-status"]; e}];
    system"chmod 755 ",d; system"rm -rf ",d;
    .qunit.assertTrue[take like "lock: cannot create a lock - is its directory writable?*";"refused at once, by name, not after the wait"];
    .qunit.assertTrue[(10h=type held) and held like "lock: cannot create a lock*";"and a clear is refused, not answered as held"]};

/ q keeps 254 characters of a thrown string; a lock's path and holder came first and the
/ hint after them was cut off. What to do comes before the path now.
.qt.qetl.job.bounded.state.test_a_long_lock_refusal_keeps_its_hint:{[t]
    w:`$"lock_long_",120#"x";
    .qt.qetl.job.bounded.state.plant_lock[w;.z.i;string .z.h];
    e:@[.qetl.job.bounded.state.acquire_lock;w;{[e] e}];
    .qetl.job.bounded.state.rm_lock .qetl.job.bounded.state.lock_path w;
    .qunit.assertTrue[e like "acquire_lock: *";"the refusal"];
    .qunit.assertTrue[0<count e ss "refusing a second instance";"its hint survives the cut, though the worker's name is long"]};

/ #3404 COREA3-12: an ownerless lock may be one an older version left; the refusal names the way out.
.qt.qetl.job.bounded.state.test_an_ownerless_lock_names_how_to_remove_it:{[t]
    .qetl.job.bounded.state.release_lock[`lock_ownerless];
    p:.qetl.job.bounded.state.lock_path[`lock_ownerless];
    system"mkdir -p ",p;
    e:.qunit.assertThrows[{.qetl.job.bounded.state.acquire_lock[x]};`lock_ownerless;"acquire_lock: lock_ownerless is already running*";"refused"];
    .qunit.assertTrue[e like "*if no process uses it, remove ",p,")*";"the remedy is named, not a wait"];
    .qetl.job.bounded.state.release_lock[`lock_ownerless]};

/ #3506: a timed-out wait said "its holder is still running" of every lock it could not judge stale, an ownerless
/ lock or one a process on another host holds included - and, for the first, contradicted its own hint.
.qt.qetl.job.bounded.state.test_a_timed_out_wait_says_of_the_holder_only_what_is_known:{[t]
    wait:{[w;plant] p:.qetl.job.bounded.state.lock_path w; .qetl.job.bounded.state.rm_lock p; plant[w];
        e:@[.qetl.job.bounded.state.take_lock_file[;0D00:00:00.05;.z.i];p;{[e] e}];
        .qetl.job.bounded.state.rm_lock p; e};
    ownerless:wait[`lock_wait_none;{[w] system"mkdir -p ",.qetl.job.bounded.state.lock_path w}];
    foreign:wait[`lock_wait_far;{[w] .qt.qetl.job.bounded.state.plant_lock[w;999999;"some-other-host"]}];
    live:wait[`lock_wait_live;{[w] .qt.qetl.job.bounded.state.plant_lock[w;.z.i;string .z.h]}];
    .qunit.assertTrue[ownerless like "*its holder is not recorded: *";"an ownerless lock has no holder to call running"];
    .qunit.assertTrue[foreign like "*its holder cannot be shown to be gone from here: *";"a holder on another host cannot be judged from here"];
    .qunit.assertTrue[live like "*its holder is still running: *";"a live local pid is running"];
    .qunit.assertFalse[any (ownerless;foreign) like "*still running*";"and neither of the others says it"]};

/ #3404 COREA3-16: a checkpoint refusal puts its remedy before the two paths, so a cut at 254 bytes keeps it.
.qt.qetl.job.bounded.state.test_an_unreadable_checkpoint_names_the_remedy_first:{[t]
    p:.qetl.job.bounded.state.checkpoint_path`ck_remedy;
    (hsym `$p) 0: enlist "{\"source_version\":\"v1~fix";
    (hsym `$p,".bak") 0: enlist "{\"source_ver";
    e:.qunit.assertThrows[.qetl.job.bounded.state.load_checkpoint[`ck_remedy;];()!();
        "load_checkpoint: `uqs job checkpoint remove ck_remedy` starts the run over - *";"the remedy first"];
    .qunit.assertTrue[e like "*and so is its .bak*";"then the paths"];
    system"rm -f ",p," ",p,".bak"};

/ --- #3389 ----------------------------------------------------------------

/ COREA3-3: a breaker that died left `<lock>.break` beside the stale lock. The
/ next acquire cleared that dead `.break` and gave up, refusing as "already
/ running" a dead pid; only the attempt after succeeded.
.qt.qetl.job.bounded.state.test_a_dead_breakers_mutex_does_not_refuse_the_next_run:{[t]
    path:.qt.qetl.job.bounded.state.plant_lock[`lock_dead_break;.qt.qetl.job.bounded.state.dead_pid;string .z.h];
    b:path,".break";
    .qetl.job.bounded.state.rm_lock b;
    system"mkdir -p ",b;
    (hsym `$b,"/owner") 0: enlist .j.j `pid`started`host!(.qt.qetl.job.bounded.state.dead_pid;.z.p;string .z.h);
    r:@[.qetl.job.bounded.state.acquire_lock;`lock_dead_break;{[e] "REFUSED: ",e}];
    .qetl.job.bounded.state.release_lock[`lock_dead_break];
    .qetl.job.bounded.state.rm_lock b;
    .qunit.assertEquals[r;path;"the first acquire breaks the stale lock past the dead breaker's mutex"]};

/ COREA3-14: a writable directory where the owner write still fails (a full
/ disk) was reported as an existing holder and waited on. It is an error, named.
.qt.qetl.job.bounded.state.test_a_failed_owner_write_is_an_error_not_a_holder:{[t]
    real:.qetl.job.bounded.state.write_owner_as;
    `.qetl.job.bounded.state.write_owner_as set {[p;i] '"/x/owner. OS reports: No space left on device"};
    take:@[.qetl.job.bounded.state.take_lock_file[;0D00:00:01;.z.i];.qetl.job.bounded.state.file_lock_path[`ledger_full];{[e] e}];
    `.qetl.job.bounded.state.write_owner_as set real;
    .qunit.assertTrue[take like "lock: cannot write a lock's owner record - is the disk full?*";
        "refused at once, by name, not waited on as a live holder"];
    .qunit.assertTrue[take like "*No space left on device*";"and the OS error is kept"]};
