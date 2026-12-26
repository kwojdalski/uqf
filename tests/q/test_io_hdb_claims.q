/ test_io_hdb_claims.q - one coordinator for an HDB root's maintenance: exclusive holds and scoped claims
/ (src/etl/core/io_hdb_claims.q, #3076).
/ .
/ A claim of ANOTHER holder is planted by passing another live pid (the test runner's parent shell, which
/ outlives every test) as the holder: this process's own claims never block it, which is a rule under test
/ here too. A dead holder is pid 99999999, above every system's pid_max.

/ A scratch root of its own, made afresh.
.qt.qetl.io.claims.beforeNamespace_scratch:{[]
    system"rm -rf build/test-claims";
    system"mkdir -p build/test-claims/hdb"};

.qt.qetl.io.claims.root:hsym `$"build/test-claims/hdb"

/ A live pid that is not this process: its parent's.
.qt.qetl.io.claims.other:{[] "J"$first system"ps -o ppid= -p ",string .z.i}

.qt.qetl.io.claims.dead:99999999

/ Leave the root with no lock and no claims.
.qt.qetl.io.claims.clear:{[]
    r:.qt.qetl.io.claims.root;
    system"rm -rf ",.qetl.io.hdb_claims[r]," ",.qetl.io.hdb_lock[r]," ",.qetl.io.hdb_sym_lock[r];
    .qetl.io.holding:`symbol$()}

/ --- resources -----------------------------------------------------------------------------------------

.qt.qetl.io.claims.test_resources_overlap_by_table_and_date:{[t]
    o:.qetl.io.claims_overlap;
    .qunit.assertTrue[o[(`$"trade/2026.01.02");(`$"trade/2026.01.02")];"one table's one partition"];
    .qunit.assertTrue[o[(`$"trade/2026.01.02");(`$"trade/*")];"a table's every date meets each of its partitions"];
    .qunit.assertTrue[not o[(`$"trade/2026.01.02");(`$"trade/2026.01.03")];"another date of the table does not"];
    .qunit.assertTrue[not o[(`$"trade/*");(`$"quote/*")];"nor does another table"];
    .qunit.assertTrue[o[`$"*";(`$"quote/2026.01.02")];"a claim whose resources were never written meets everything"];
    .qunit.assertTrue[o[`$("otrades/2026.01.03";"trade/2026.01.02");`$("quote/*";"trade/*")];"any pair is enough"]};

.qt.qetl.io.claims.test_a_resource_that_is_not_one_is_refused_by_name:{[t]
    .qunit.assertThrows[.qetl.io.claim_check;`trade;"*trade is not a resource*";"a table without a date"];
    .qunit.assertThrows[.qetl.io.claim_check;`$"*/2026.01.02";"*is not a resource*";"no table at all"];
    .qunit.assertThrows[.qetl.io.claim_check;`symbol$();"*name at least one resource*";"nothing is not a claim"];
    .qunit.assertThrows[.qetl.io.claim_check;`sym;"*sym is not a resource*";"the sym file is a mutex, not a claim"];
    .qunit.assertEquals[.qetl.io.claim_check (`$"trade/2026.01m");enlist (`$"trade/2026.01m");"a month partition, as a compression names one"]};

/ --- scoped claims ---------------------------------------------------------------------------------------

.qt.qetl.io.claims.test_disjoint_claims_are_held_at_once:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    a:.qetl.io.claim_take[r;(`$"trade/*");0D;.qt.qetl.io.claims.other[]];
    b:.qetl.io.claim_take[r;(`$"quote/2026.01.02");0D;.z.i];
    c:.qetl.io.claim_take[r;(`$"ctrades/2026.01.02");0D;.z.i];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;3;"three claims are recorded"];
    .qunit.assertTrue[()~key hsym `$.qetl.io.hdb_lock r;"and the root lock is free between them"];
    .qetl.io.claim_give each (a;b;c);
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;0;"each is given up"]};

.qt.qetl.io.claims.test_an_overlapping_claim_is_refused_after_its_wait_naming_the_holder:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    other:.qt.qetl.io.claims.other[];
    a:.qetl.io.claim_take[r;(`$"trade/*");0D;other];
    t0:.z.p;
    got:@[.qetl.io.claim_take[r;;0D00:00:00.2;other+1];(`$"trade/2026.01.02");{x}];
    .qunit.assertTrue[got like "hdb claim: could not claim trade/2026.01.02 within*";"another holder's overlapping claim is waited for, then refused"];
    .qunit.assertTrue[0<count got ss "held by pid ",string other;"naming it"];
    .qunit.assertTrue[(.z.p-t0)>=0D00:00:00.2;"after the wait, not before"];
    .qunit.assertTrue[()~key hsym `$.qetl.io.hdb_lock r;"and the root lock is given back"];
    .qetl.io.claim_give a};

.qt.qetl.io.claims.test_a_processs_own_claim_never_blocks_it:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    a:.qetl.io.claim_take[r;(`$"trade/*");0D;.z.i];
    b:.qetl.io.claim_take[r;(`$"trade/2026.01.02");0D;.z.i];
    .qunit.assertTrue[0<count b;"the second is recorded"];
    .qetl.io.claim_give each (a;b)};

.qt.qetl.io.claims.test_a_dead_holders_claim_is_removed_by_the_next_claimant:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    dead:.qetl.io.claim_take[r;(`$"trade/*");0D;.qt.qetl.io.claims.dead];
    e:.qetl.io.claim_take[r;(`$"trade/2026.01.02");0D;.qt.qetl.io.claims.other[]];
    .qunit.assertTrue[()~key hsym `$dead;"the dead holder's claim is gone"];
    .qunit.assertTrue[not ()~key hsym `$e;"and the new one is held"];
    .qetl.io.claim_give e};

.qt.qetl.io.claims.test_a_claim_with_no_resources_written_blocks_everything_until_its_holder_dies:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    / a claimant killed between making its entry and writing what it claims
    e:.qetl.io.claim_record[.qetl.io.hdb_claims r;(`$"trade/*");`write;"c";.qt.qetl.io.claims.other[]];
    hdel hsym `$e,"/resources";
    .qunit.assertThrows[.qetl.io.claim_take[r;;0D;.z.i];(`$"quote/2026.01.02");"hdb claim: could not claim*";
        "an entry with no resources is taken to hold everything"];
    .qetl.io.claim_give e};

.qt.qetl.io.claims.test_claimed_gives_the_claim_up_when_the_function_throws:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    .qunit.assertThrows[.qetl.io.claimed[r;(`$"trade/*");{'"deliberate"};];enlist 1;"deliberate";"the function's error"];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;0;"and nothing is left claimed"]};

.qt.qetl.io.claims.test_claimed_within_waits_as_long_as_it_is_told:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    a:.qetl.io.claim_take[r;(`$"trade/2026.01.02");0D;.qt.qetl.io.claims.other[]];
    t0:.z.p;
    got:@[.qetl.io.claimed_within[r;`$"trade/*";0D00:00:00.3;{x};];1;{x}];
    .qunit.assertTrue[0<count got ss "within 0D00:00:00.300000000";"refused after the wait it was given, not the writers' ten minutes"];
    .qunit.assertTrue[(.z.p-t0)<0D00:00:05;"and no longer"];
    .qetl.io.claim_give a;
    .qunit.assertEquals[.qetl.io.claimed_within[r;`$"trade/*";0D;{x+1};enlist 1];2;"free, it runs the function"];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;0;"and gives its claim up"]};

/ --- exclusive holds -------------------------------------------------------------------------------------

.qt.qetl.io.claims.test_an_exclusive_take_waits_for_live_claims_and_keeps_new_ones_out:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    other:.qt.qetl.io.claims.other[];
    a:.qetl.io.claim_take[r;(`$"trade/2026.01.02");0D;other];
    got:@[.qetl.io.exclusive_take[r;;.z.i];0D00:00:00.2;{x}];
    .qunit.assertTrue[got like "hdb claim: could not take*";"a live claim of another holder keeps the root from an exclusive take"];
    .qunit.assertTrue[0<count got ss "a claim is held by pid ",string other;"naming it"];
    .qunit.assertTrue[()~key hsym `$.qetl.io.hdb_lock r;"which gives the root lock back when it gives up"];
    .qetl.io.claim_give a;
    g:.qetl.io.exclusive_take[r;0D;.z.i];
    .qunit.assertThrows[.qetl.io.claim_take[r;;0D;other];(`$"quote/2026.01.02");"hdb root lock: could not take the lock within*";
        "while it is held, no claim of anyone else is made"];
    .qunit.assertTrue[not ()~key hsym `$.qetl.io.hdb_sym_lock r;"and the sym mutex is held too, for TorQ's savedowns take no claim"];
    .qunit.assertTrue[.qetl.io.exclusive_give[r;.z.i];"giving it up"];
    .qunit.assertTrue[(()~key hsym `$g) and ()~key hsym `$.qetl.io.hdb_sym_lock r;"gives up both"]};

.qt.qetl.io.claims.test_an_exclusive_take_waits_for_a_savedown_holding_sym:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    p:.qetl.io.hdb_sym_lock r;
    .qetl.job.bounded.state.take_lock_file[p;0D;.qt.qetl.io.claims.other[]];
    got:@[.qetl.io.exclusive_take[r;;.z.i];0D00:00:00.2;{x}];
    .qunit.assertTrue[got like "hdb sym mutex: could not take*";"a WDB mid-savedown holds an exclusive take off, the refusal naming the sym mutex"];
    .qunit.assertTrue[0<count got ss "within 0D00:00:00.200000000 (shared with the root lock and the claims) - held by pid ";"and the whole wait, not what was left of it"];
    .qunit.assertTrue[()~key hsym `$.qetl.io.hdb_lock r;"which gives the root lock back when it gives up"];
    .qetl.job.bounded.state.rm_lock p};

.qt.qetl.io.claims.test_within_an_exclusive_hold_a_claim_is_already_had:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    got:.qetl.io.locked[r;{[r] .qetl.io.claimed[r;`$"trade/*";{[r] .qetl.io.sym_locked[r;{x};enlist 7]};enlist r]};enlist r];
    .qunit.assertEquals[got;7;"a write's claim and its sym mutex, inside an exclusive caller, run at once"];
    .qunit.assertTrue[()~key hsym `$.qetl.io.hdb_sym_lock r;"taking no mutex"];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;0;"recording nothing"];
    .qunit.assertTrue[()~key hsym `$.qetl.io.hdb_lock r;"and the hold ends with the call"];
    .qunit.assertEquals[.qetl.io.holding;`symbol$();"leaving nothing held"]};

.qt.qetl.io.claims.test_an_exclusive_hold_ends_when_its_function_throws:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    .qunit.assertThrows[.qetl.io.locked[r;{'"deliberate"};];enlist 1;"deliberate";"the function's error"];
    .qunit.assertTrue[()~key hsym `$.qetl.io.hdb_lock r;"and the root lock is given back"];
    .qunit.assertEquals[.qetl.io.holding;`symbol$();"and nothing is recorded as held"]};

/ --- what each refusal calls its lock (#3106) -------------------------------------------------------

.qt.qetl.io.claims.test_each_kind_of_lock_names_itself_in_its_refusal:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    other:.qt.qetl.io.claims.other[];
    k:.qetl.job.bounded.state.lock_kind;
    .qunit.assertEquals[(k .qetl.io.hdb_lock r;k .qetl.io.hdb_sym_lock r;k "/tmp/etl_coverage.lock");("hdb root lock";"hdb sym mutex";"ledger lock");"the coordinator's paths and any other"];
    / each taken by a live holder, then asked for with no wait
    ledger:(first system"pwd"),"/build/test-claims/kind_probe.lock";
    {.qetl.job.bounded.state.take_lock_file[x;0D;y]}[;other] each (.qetl.io.hdb_lock r;.qetl.io.hdb_sym_lock r;ledger);
    refused:{@[{.qetl.job.bounded.state.take_lock_file[x;0D;.z.i]; ""};x;{x}]} each (.qetl.io.hdb_lock r;.qetl.io.hdb_sym_lock r;ledger);
    .qetl.job.bounded.state.rm_lock each (.qetl.io.hdb_lock r;.qetl.io.hdb_sym_lock r;ledger);
    .qunit.assertEquals[{x like y} ' [refused;("hdb root lock: could not take the lock within*";"hdb sym mutex: could not take the lock within*";"ledger lock: could not take the lock within*")];111b;"the root lock, the sym mutex and a ledger's mutex each say which they are"];
    / and a claim's own refusal, a third thing
    a:.qetl.io.claim_take[r;(`$"trade/2026.01.02");0D;other];
    got:@[.qetl.io.exclusive_take[r;;.z.i];0D;{x}];
    .qetl.io.claim_give a;
    .qunit.assertTrue[got like "hdb claim: could not take*";"a live claim in the way of an exclusive take says so"]};

/ --- the claim gate is given back by its own taker only (#3106) -----------------------------------------

.qt.qetl.io.claims.test_a_gate_is_given_back_only_by_the_process_that_took_it:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    g:.qetl.io.hdb_lock r;
    / a take slow enough to be broken as stale: another live process has the root lock now
    .qetl.job.bounded.state.take_lock_file[g;0D;.qt.qetl.io.claims.other[]];
    .qetl.io.gate_give[g;.z.i];
    .qunit.assertTrue[not ()~key hsym `$g;"another process's root lock is left in place"];
    .qetl.job.bounded.state.rm_lock g;
    .qunit.assertEquals[.qetl.io.gate_give[g;.z.i];0b;"a gate already gone is not an error"];
    .qetl.job.bounded.state.take_lock_file[g;0D;.z.i];
    .qunit.assertEquals[.qetl.io.gate_give[g;.z.i];1b;"its own is removed"];
    .qunit.assertTrue[()~key hsym `$g;"leaving nothing"]};

/ --- the writer and compression -------------------------------------------------------------------------

.qt.qetl.io.claims.test_a_write_claims_its_table_and_leaves_other_tables_free:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    other:.qt.qetl.io.claims.other[];
    / another table's backfill is mid-write, and a compression holds another table's partition
    a:.qetl.io.claim_take[r;(`$"quote/*");0D;other];
    b:.qetl.io.claim_take[r;(`$"otrades/2026.01.02");0D;other];
    m:.qetl.io.hdb[r;`deal_time];
    n:m[`write][`ctrades;([] deal_time:2026.01.02D10:00:00 2026.01.02D11:00:00; sym:`A`B; px:1 2f)];
    .qunit.assertEquals[n;2;"the write goes ahead beside both"];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;2;"and gives its own claims up"];
    .qetl.io.claim_give each (a;b)};

.qt.qetl.io.claims.test_a_write_waits_out_a_claim_on_its_own_table:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    a:.qetl.io.claim_take[r;(`$"ctrades/2026.01.02");0D;.qt.qetl.io.claims.other[]];
    saved:.qetl.io.hdb_lock_wait;
    .qetl.io.hdb_lock_wait:0D00:00:00.2;
    m:.qetl.io.hdb[r;`deal_time];
    got:.[m`write;(`ctrades;([] deal_time:enlist 2026.01.02D12:00:00; sym:`C; px:enlist 3f));{x}];
    .qetl.io.hdb_lock_wait:saved;
    .qunit.assertTrue[got like "hdb claim: could not claim ctrades/*";"a compression of its table's partition holds it off"];
    .qetl.io.claim_give a};

.qt.qetl.io.claims.test_a_writer_holding_sym_holds_off_another_tables_enumeration:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    / another writer is mid-enumeration: its sym mutex, held by a live pid
    p:.qetl.io.hdb_sym_lock r;
    .qetl.job.bounded.state.take_lock_file[p;0D;.qt.qetl.io.claims.other[]];
    saved:.qetl.io.hdb_lock_wait;
    .qetl.io.hdb_lock_wait:0D00:00:00.2;
    m:.qetl.io.hdb[r;`deal_time];
    got:.[m`write;(`otrades;([] deal_time:enlist 2026.01.02D12:00:00; sym:`D; px:enlist 4f));{x}];
    .qetl.io.hdb_lock_wait:saved;
    .qunit.assertTrue[(got like "hdb sym mutex: could not take the lock within*") and 0<count got ss ".write.sym";"the sym file is enumerated against by one writer at a time"];
    .qunit.assertTrue[()~key hsym `$(1_string r),"/2026.01.02/otrades";"and nothing of the table was written"];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;0;"and its claim was given up"];
    .qetl.job.bounded.state.rm_lock p};

/ The deadlock a sym CLAIM would have made: an exclusive taker holds the root lock waiting for a writer's
/ claim to end, while that writer still has to enumerate. The sym mutex needs no root lock, so the writer
/ finishes. Played in one process: the root lock is planted for another live pid mid-write.
.qt.qetl.io.claims.test_a_writer_enumerates_while_an_exclusive_taker_waits_for_its_claim:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    g:.qetl.io.hdb_lock r;
    got:.qetl.io.claimed[r;`$"ptrades/*";{[r;g]
        .qetl.job.bounded.state.take_lock_file[g;0D;.qt.qetl.io.claims.other[]];
        .qetl.io.sym_locked[r;{x};enlist `done]}[r];enlist g];
    .qunit.assertEquals[got;`done;"the enumeration is not held off by the root lock"];
    .qetl.job.bounded.state.rm_lock g};

/ --- the pid space (#3151) ----------------------------------------------------------------------------

.qt.qetl.io.claims.test_a_claim_of_this_pid_in_another_pid_space_is_not_this_processs:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    was:.qetl.job.bounded.state.pid_space;
    / another container sharing this hostname, whose holder has this process's pid number
    .qetl.job.bounded.state.pid_space:"boot-b/pid:[2]";
    e:.qetl.io.claim_record[.qetl.io.hdb_claims r;(`$"trade/*");`write;"c";.z.i];
    .qetl.job.bounded.state.pid_space:"boot-a/pid:[1]";
    blockers:@[.qetl.io.claim_blockers[r;;`write;.z.i];enlist `$"trade/*";{[e] `error}];
    .qetl.job.bounded.state.pid_space:was;
    .qunit.assertEquals[blockers;enlist e;"the other container's live claim blocks this process"];
    system"rm -rf ",e};

/ claim_record's second try: try_take THROWS when its owner write fails, so a register the last claim_give removed
/ between the make and the take must be made again, and one that really cannot be written must be named at once.
.qt.qetl.io.claims.test_a_register_removed_between_its_make_and_its_take_is_made_again:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    reg:.qetl.io.hdb_claims r;
    `.qt.qetl.io.claims.was_take set .qetl.job.bounded.state.try_take;
    `.qt.qetl.io.claims.tries set 0;
    / the first take meets the register gone and throws, as a failed owner write does
    `.qetl.job.bounded.state.try_take set {[path;pid]
        .qt.qetl.io.claims.tries+:1;
        if[1=.qt.qetl.io.claims.tries; system "rmdir ",.qetl.job.bounded.state.shell_word "/" sv -1_"/" vs path; 'path];
        .qt.qetl.io.claims.was_take[path;pid]};
    e:@[.qetl.io.claim_record[reg;`$"trade/*";`write;"c";];.z.i;{[e] "failed: ",e}];
    `.qetl.job.bounded.state.try_take set .qt.qetl.io.claims.was_take;
    .qunit.assertTrue[not "failed: "~8#e;"the claim was recorded"];
    .qunit.assertEquals[.qt.qetl.io.claims.tries;2;"after one more try"];
    .qetl.io.claim_give e};

/ A take that answers 1 (interrupted, or lost the rename) is tried again, as it always was.
.qt.qetl.io.claims.test_a_take_answering_one_is_tried_again:{[t]
    .qt.qetl.io.claims.clear[];
    reg:.qetl.io.hdb_claims .qt.qetl.io.claims.root;
    `.qt.qetl.io.claims.was_take set .qetl.job.bounded.state.try_take;
    `.qt.qetl.io.claims.tries set 0;
    `.qetl.job.bounded.state.try_take set {[path;pid]
        .qt.qetl.io.claims.tries+:1;
        $[1=.qt.qetl.io.claims.tries; 1; .qt.qetl.io.claims.was_take[path;pid]]};
    e:@[.qetl.io.claim_record[reg;`$"trade/*";`write;"c";];.z.i;{[e] "failed: ",e}];
    `.qetl.job.bounded.state.try_take set .qt.qetl.io.claims.was_take;
    .qunit.assertEquals[(.qt.qetl.io.claims.tries;"failed: "~8#e);(2;0b);"recorded on the second take"];
    .qetl.io.claim_give e};

.qt.qetl.io.claims.test_a_register_that_cannot_be_written_is_reported:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    reg:.qetl.io.hdb_claims r;
    `.qt.qetl.io.claims.was_take set .qetl.job.bounded.state.try_take;
    `.qt.qetl.io.claims.tries set 0;
    / the register is there and every take fails: it is tried again, for it may have gone and come back meanwhile
    `.qetl.job.bounded.state.try_take set {[path;pid] .qt.qetl.io.claims.tries+:1; '"lock: cannot create a lock - is its directory writable? ",path};
    got:@[.qetl.io.claim_record[reg;`$"trade/*";`write;"c";];.z.i;{[e] "failed: ",e}];
    `.qetl.job.bounded.state.try_take set .qt.qetl.io.claims.was_take;
    .qunit.assertTrue[got like "failed: lock: cannot create a lock - is its directory writable? *";"today's message"];
    .qunit.assertEquals[.qt.qetl.io.claims.tries;10;"after a few tries, with no wait between them"]};

/ --- read claims (#3488) ---------------------------------------------------------------------------------

/ A second live pid that is neither this process nor `other`: its parent's.
.qt.qetl.io.claims.another:{[] "J"$first system"ps -o ppid= -p ",string .qt.qetl.io.claims.other[]}

.qt.qetl.io.claims.day:`$"trade/2026.01.02"

.qt.qetl.io.claims.pending:{[r] .qetl.io.register_entries[.qetl.io.hdb_claims r;"p"]}

.qt.qetl.io.claims.test_reads_of_one_resource_are_held_at_once:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    a:.qetl.io.claim_take_as[r;.qt.qetl.io.claims.day;`read;0D;.qt.qetl.io.claims.other[]];
    b:.qetl.io.claim_take_as[r;`$("trade/*";"quote/2026.01.02");`read;0D;.qt.qetl.io.claims.another[]];
    c:.qetl.io.claim_take_as[r;.qt.qetl.io.claims.day;`read;0D;.z.i];
    .qunit.assertEquals[.qetl.io.claim_mode each (a;b;c);`read`read`read;"three readers of trade's 2nd, each recorded as a read"];
    .qetl.io.claim_give each (a;b;c)};

.qt.qetl.io.claims.test_a_read_waits_for_an_overlapping_write_and_a_write_for_an_overlapping_read:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    other:.qt.qetl.io.claims.other[];
    w:.qetl.io.claim_take[r;`$"trade/*";0D;other];
    got:@[.qetl.io.claim_take_as[r;;`read;0D00:00:00.2;.z.i];.qt.qetl.io.claims.day;{x}];
    .qunit.assertTrue[0<count got ss "hdb claim: could not claim trade/2026.01.02 to read within 0D00:00:00.200000000";"a read waits for the write"];
    .qunit.assertTrue[0<count got ss "held by pid ",string other;"naming its holder"];
    .qetl.io.claim_give w;
    rd:.qetl.io.claim_take_as[r;.qt.qetl.io.claims.day;`read;0D;other];
    got:@[.qetl.io.claim_take[r;;0D00:00:00.2;.z.i];`$"trade/*";{x}];
    .qunit.assertTrue[got like "hdb claim: could not claim trade/[*] within*";"a write waits for the read"];
    .qetl.io.claim_give rd;
    .qunit.assertEquals[.qetl.io.claim_mode .qetl.io.claim_take_as[r;`$"quote/2026.01.02";`read;0D;other];`read;"a read of another table is not in the way"]};

.qt.qetl.io.claims.test_a_claim_entry_without_a_mode_is_a_write:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    / as a process from before modes records it: no mode file
    e:.qetl.io.claim_record[.qetl.io.hdb_claims r;.qt.qetl.io.claims.day;`write;"c";.qt.qetl.io.claims.other[]];
    .qunit.assertTrue[()~key hsym `$e,"/mode";"a write writes no mode"];
    .qunit.assertEquals[.qetl.io.claim_mode e;`write;"and reads as one"];
    .qunit.assertThrows[.qetl.io.claim_take_as[r;;`read;0D;.z.i];.qt.qetl.io.claims.day;"hdb claim: could not claim trade/2026.01.02 to read*";
        "so a read waits for it"];
    .qetl.io.claim_give e};

.qt.qetl.io.claims.test_a_waiting_writer_holds_new_reads_back:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    other:.qt.qetl.io.claims.other[];
    / a writer of trade waiting, as claim_take_as marks it while reads are in its way
    p:.qetl.io.claim_record[.qetl.io.hdb_claims r;`$"trade/*";`write;"p";other];
    got:@[.qetl.io.claim_take_as[r;;`read;0D00:00:00.2;.z.i];.qt.qetl.io.claims.day;{x}];
    .qunit.assertTrue[0<count got ss "to read within";"a new read waits behind the writer"];
    .qunit.assertTrue[0<count got ss "a writer waiting for it is pid ",string other;"and says so"];
    e:.qetl.io.claim_take[r;.qt.qetl.io.claims.day;0D;.z.i];
    .qunit.assertTrue[0<count e;"another write is not held back by the marker: it is for reads"];
    .qetl.io.claim_give e;
    .qunit.assertEquals[.qetl.io.claim_mode .qetl.io.claim_take_as[r;`$"quote/2026.01.02";`read;0D;.z.i];`read;"nor is a read of another table"];
    .qetl.io.claim_give p};

.qt.qetl.io.claims.test_a_write_that_waits_marks_itself_and_gives_the_mark_up_however_it_ends:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    rd:.qetl.io.claim_take_as[r;.qt.qetl.io.claims.day;`read;0D;.qt.qetl.io.claims.other[]];
    .qt.qetl.io.claims.seen:();
    / watch the register while the write waits: the lock_wait report is called on every wait
    lw:.qetl.job.bounded.state.lock_wait;
    .qetl.job.bounded.state.lock_wait:{[r;k;e;w] .qt.qetl.io.claims.seen,:count .qt.qetl.io.claims.pending r; w}[r];
    got:@[.qetl.io.claim_take[r;;0D00:00:00.3;.z.i];`$"trade/*";{x}];
    .qetl.job.bounded.state.lock_wait:lw;
    .qunit.assertTrue[got like "hdb claim: could not claim trade/[*] within*";"refused: the read is still held"];
    .qunit.assertTrue[any 0<.qt.qetl.io.claims.seen;"while it waited, it was marked"];
    .qunit.assertEquals[count .qt.qetl.io.claims.pending r;0;"and the mark went with the refusal"];
    .qetl.io.claim_give rd;
    e:.qetl.io.claim_take[r;`$"trade/*";0D;.z.i];
    .qunit.assertEquals[count .qt.qetl.io.claims.pending r;0;"a write taken at once leaves no mark"];
    .qetl.io.claim_give e};

.qt.qetl.io.claims.test_a_dead_writers_mark_is_removed_by_the_next_reader:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    p:.qetl.io.claim_record[.qetl.io.hdb_claims r;`$"trade/*";`write;"p";.qt.qetl.io.claims.dead];
    e:.qetl.io.claim_take_as[r;.qt.qetl.io.claims.day;`read;0D;.z.i];
    .qunit.assertTrue[()~key hsym `$p;"the dead writer's mark is gone"];
    .qetl.io.claim_give e};

.qt.qetl.io.claims.test_an_exclusive_take_waits_for_read_claims_too:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    rd:.qetl.io.claim_take_as[r;.qt.qetl.io.claims.day;`read;0D;.qt.qetl.io.claims.other[]];
    got:@[.qetl.io.exclusive_take[r;;.z.i];0D00:00:00.2;{x}];
    .qunit.assertTrue[0<count got ss "a claim is held by pid ",string .qt.qetl.io.claims.other[];"a read is a claim an exclusive holder waits out"];
    .qetl.io.claim_give rd};

.qt.qetl.io.claims.test_read_claimed_gives_the_claim_up_however_its_function_ends:{[t]
    .qt.qetl.io.claims.clear[];
    r:.qt.qetl.io.claims.root;
    .qunit.assertEquals[.qetl.io.read_claimed[r;.qt.qetl.io.claims.day;{count .qetl.io.claim_entries .qetl.io.hdb_claims x};enlist r];1;
        "one claim held while the function runs"];
    .qunit.assertThrows[.qetl.io.read_claimed[r;.qt.qetl.io.claims.day;{'"boom"};];enlist 0;"boom";"its error comes out"];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;0;"and no claim is left either way"]};

.qt.qetl.io.claims.test_a_mode_that_is_not_one_is_refused_by_name:{[t]
    .qunit.assertThrows[.qetl.io.claim_take_as[.qt.qetl.io.claims.root;.qt.qetl.io.claims.day;`share;0D;];.z.i;
        "hdb claim: the mode is read or write - not share";"named"];
    .qetl.io.lift_locks "";
    .qunit.assertThrows[.qetl.io.read_claimed_within[.qt.qetl.io.claims.root;`$"trade";0D;{x};];enlist 1;
        "hdb claim: trade is not a resource*";"lifted, a read still checks what it names"];
    .qetl.io.restore_locks[]};

/ `f x` with this machine's pid space set to `space`, restoring it after.
.qt.qetl.io.claims.in_space:{[space;f;x]
    was:.qetl.job.bounded.state.pid_space;
    .qetl.job.bounded.state.pid_space:space;
    r:@[f;x;{[was;e] .qetl.job.bounded.state.pid_space:was; 'e}[was]];
    .qetl.job.bounded.state.pid_space:was;
    r}

.qt.qetl.io.claims.test_data_locks_calls_a_holder_in_another_pid_space_other_host_not_live:{[t]
    / `uqs data locks`' judgment (locks.q): the header's "live" is a holder running HERE
    o:`pid`started`host`pid_space!(.z.i;string .z.p;string .z.h;"boot-b/pid:[2]");
    .qunit.assertEquals[.qt.qetl.io.claims.in_space["boot-a/pid:[1]";.qetl.io.owner_state;o];"other-host";
        "a same-host holder in another pid space is not live here"];
    .qunit.assertEquals[.qt.qetl.io.claims.in_space["boot-b/pid:[2]";.qetl.io.owner_state;o];"live";
        "the same one in this pid space is live"]};

/ The register goes with its last claim, and PeachQ's `key` of a directory on its way out throws 'io: a claim was refused at
/ once with that one word, where it should have been taken.
.qt.qetl.io.claims.test_a_register_that_comes_and_goes_refuses_no_claim:{[t]
    root:`$":",(first system"mktemp -d"),"/hdb"; reg:.qetl.io.hdb_claims root; w:.qetl.job.bounded.state.shell_word reg;
    system "(end=$(($(date +%s)+4)); while [ $(date +%s) -lt $end ]; do for i in 1 2 3 4 5 6 7 8 9; do mkdir -p ",w,"; rmdir ",w,"; done; done) >/dev/null 2>&1 &";
    until:.z.p+0D00:00:03;
    r:(); while[.z.p<until; r,:enlist @[{[root;u] .qetl.io.claimed[root;`$"tk/2026.01.02";{"taken"};enlist 0]}[root];0;{[e] e}]];
    / no claimant churns like this: one in ten may run out of tries, naming the lock
    .qunit.assertEquals[(any r~\:"io";(sum r~\:"taken")>0.9*count r);01b;"a register that went refuses none"]};

/ One that is there and cannot be read may hold a claim: it is not read as none.
.qt.qetl.io.claims.test_a_register_that_cannot_be_read_is_refused:{[t]
    root:`$":",(first system"mktemp -d"),"/hdb"; reg:.qetl.io.hdb_claims root; w:.qetl.job.bounded.state.shell_word reg;
    system "mkdir -p ",w,"; chmod 000 ",w;
    r:@[.qetl.io.register_entries[;"c"];reg;{[e] e}];
    at:.z.p; r2:@[.qetl.io.claim_record[reg;`$"tk/*";`write;"c"];.z.i;{[e] e}]; took:.z.p-at;
    system "chmod 755 ",w;
    .qunit.assertEquals[(r;r2) like\: "cannot list *";11b;"refused, naming it"];
    .qunit.assertTrue[took<0D00:00:02;"after one look of a second, not ten"]};

/ --- a sym file that lost entries --------------------------------------------------------------------------

/ A root of its own with a stored partition: `A`B`C enumerated, its sym file whole and its size recorded.
.qt.qetl.io.claims.sym_root:{[]
    r:hsym `$(first system"mktemp -d"),"/hdb";
    (` sv r,`2026.01.02`trade`) set .qetl.io.sym_locked[r;.qetl.io.enum_rows;(r;([] time:2026.01.02D10+til 3; sym:`A`B`C; px:1 2 3f))];
    r}

.qt.qetl.io.claims.write:{[r;s] .qetl.io.sym_locked[r;.qetl.io.enum_rows;(r;([] sym:(),s))]}

/ With the file gone or cut short the next batch was enumerated at positions the stored rows use, and those read as its symbols.
.qt.qetl.io.claims.test_a_sym_file_the_partitions_outgrow_is_refused_before_it_is_extended:{[t]
    r:.qt.qetl.io.claims.sym_root[]; f:` sv r,`sym; k:get f;
    hdel f;
    .qunit.assertThrows[.qt.qetl.io.claims.write[r];`Z;"hdb: the sym file holds 0 entries and hdb/2026.01.02/trade.sym *";"missing"];
    .qunit.assertTrue[()~key f;"and no new one was made"];
    f set -1_k;
    hdel .qetl.io.domain_record r;
    .qunit.assertThrows[.qt.qetl.io.claims.write[r];`Z;"hdb: the sym file holds ",string[count[k]-1]," entries*";"short, on a root with no record"];
    .qunit.assertEquals[get f;-1_k;"left as it was"];
    .qetl.io.holding,:`$.qetl.io.hdb_lock r;
    e:.[.qt.qetl.io.claims.write;(r;`Z);{[e] e}];
    .qetl.io.holding:`symbol$();
    .qunit.assertTrue[e like "hdb: the sym file holds *";"under an exclusive hold too"];
    f set k;
    .qt.qetl.io.claims.write[r;`Z];
    .qunit.assertEquals[get f;k,`Z;"its own file back, it is extended"];
    .qunit.assertEquals["J"$first read0 .qetl.io.domain_record r;hcount f;"and its size recorded"]};

/ The record is no authority: what it says is smaller is judged by the partitions, so nothing whole is refused.
.qt.qetl.io.claims.test_a_smaller_sym_file_that_holds_what_is_stored_is_not_refused:{[t]
    r:.qt.qetl.io.claims.sym_root[]; f:` sv r,`sym;
    rec:.qetl.io.domain_record r;
    rec 0: enlist "100000";
    .qt.qetl.io.claims.write[r;`D];
    .qunit.assertEquals["J"$first read0 rec;hcount f;"a compacted one: the record is made again"];
    rec 0: enlist "garbage";
    .qt.qetl.io.claims.write[r;`E];
    .qunit.assertEquals["J"$first read0 rec;hcount f;"a record that is not one"];
    system "rm -rf ",.qetl.job.bounded.state.shell_word 1_string r;
    .qt.qetl.io.claims.write[r;`Q];
    .qunit.assertEquals[last get f;`Q;"an HDB emptied and started again under the old record"];
    / a column enumerated against another domain is not this file's to judge
    (` sv r,`venue) set `x`y`z;
    `venue set `x`y`z;
    (` sv r,`2026.01.02`other`) set ([] v:`venue$`z`z);
    delete venue from `.;
    hdel ` sv r,`sym;
    .qunit.assertEquals[.qetl.io.domain_past[r;0;(`2026.01.02;` sv r,`2026.01.02)];();"another domain's positions are not read against sym"]};

/ An empty record, or a garbled one, gave 'type and refused every write for good.
.qt.qetl.io.claims.test_a_record_that_is_no_size_is_no_record:{[t]
    r:.qt.qetl.io.claims.sym_root[]; rec:.qetl.io.domain_record r;
    {[r;rec;ln] rec 0: ln;
        .qunit.assertEquals[.qetl.io.domain_known rec;(0N;"");"no record: ",.Q.s1 ln];
        .qt.qetl.io.claims.write[r;`A];
        .qunit.assertEquals[.qetl.io.domain_known rec;(hcount ` sv r,`sym;"");"the write went through and made it again"]}[r;rec] each (();enlist "";enlist "garbage";enlist "-1");
    system "mv ",(1_string rec)," ",(1_string rec),".was && mkdir ",1_string rec;
    .qunit.assertEquals[count .qt.qetl.io.claims.write[r;`A];1;"one that cannot be written stops no write"];
    .qunit.assertEquals[key rec;`symbol$();"and nothing is left in its place"]};

/ Only what q maps is judged: a directory of the root holding another HDB, with a sym of its own, blocked every write.
.qt.qetl.io.claims.test_a_foreign_directory_in_the_root_is_not_judged:{[t]
    r:.qt.qetl.io.claims.sym_root[];
    old:` sv r,`old; wide:([] s:`$"Z",/:string til 50);
    (` sv old,`big`) set .Q.en[old;wide];
    (` sv old,`2025.01.01`big`) set .Q.en[old;wide];
    hdel .qetl.io.domain_record r;
    .qunit.assertEquals[.qetl.io.require_domain r;"";"another HDB's splays are not this one's"];
    (` sv r,`ref`) set .Q.en[old;wide];
    .qetl.io.domain_judged:(`symbol$())!();
    .qunit.assertThrows[.qetl.io.require_domain;r;"*hdb/ref.s needs 50:*";"a splayed table at the root is"]};

/ What q cannot map either is passed over and named once; it refused every write with an error that named nothing, or ended the process.
.qt.qetl.io.claims.test_what_the_scan_cannot_read_is_passed_over_and_named:{[t]
    r:.qt.qetl.io.claims.sym_root[]; d:` sv r,`2026.01.02;
    (` sv d,`cut`) set .Q.en[r;([] s:3#`A)]; f:` sv d,`cut`s; f 1: 100#read1 f;
    (` sv d,`nod`.d) set 1 2 3;
    system "mkdir ",(1_string d),"/shut && chmod 000 ",(1_string d),"/shut";
    hdel .qetl.io.domain_record r;
    said:.qt.support.captured_log[0b;{[r;u] .qetl.io.require_domain r}[r]];
    system "chmod 755 ",(1_string d),"/shut";
    .qunit.assertEquals[count where said[;2] like "the check of the sym file passed over 2 file(s) or directories*";1;"both, in one line"];
    hdel ` sv r,`sym;
    .qunit.assertThrows[.qetl.io.require_domain;r;"hdb: the sym file holds 0 entries and hdb/2026.01.02/trade.sym*";"and the rest is judged"]};

/ A column is read a chunk at a time: whole, it was copied, 8 bytes a row.
.qt.qetl.io.claims.test_a_long_column_is_judged_in_chunks:{[t]
    r:.qt.qetl.io.claims.sym_root[];
    `sym set get ` sv r,`sym;
    f:` sv r,`2026.01.02`long`s; f set `sym$@[2500000#`A;2400000;:;`C];
    .qunit.assertEquals[.qetl.io.domain_top f;2;"the position in the last chunk"];
    .qt.qetl.io.claims.long:f;
    if[not .qetl.io.on_peachq; .qunit.assertTrue[(last system "ts .qetl.io.domain_top .qt.qetl.io.claims.long")<20*1024*1024;"one chunk's memory, not the column's 20 MB and more"]]};

/ The scan runs before the sym mutex is taken: a writer with a short wait was refused while another judged the root.
.qt.qetl.io.claims.test_the_scan_holds_no_mutex:{[t]
    r:.qt.qetl.io.claims.sym_root[];
    hdel .qetl.io.domain_record r;
    .qetl.io.domain_judged:(`symbol$())!();
    real:.qetl.io.domain_scan; .qt.qetl.io.claims.scans:();
    `.qetl.io.domain_scan set {[real;root;from;until] .qt.qetl.io.claims.scans,:not ()~key hsym `$.qetl.io.hdb_sym_lock root; real[root;from;until]}[real];
    .[.qt.qetl.io.claims.write;(r;`A);{[e] e}];
    `.qetl.io.domain_scan set real;
    .qunit.assertEquals[.qt.qetl.io.claims.scans;enlist 0b;"one scan, with the mutex free"]};

/ A scan cut short is not done for good: the record names where it stopped, this process does not scan again, the next goes on.
.qt.qetl.io.claims.test_a_scan_cut_short_is_continued_by_the_next_process:{[t]
    r:.qt.qetl.io.claims.sym_root[]; rec:.qetl.io.domain_record r;
    {[r;d] (` sv r,d,`trade`) set select from get ` sv r,`2026.01.02`trade`}[r] each `2026.01.03`2026.01.04;
    fresh:{[] .qetl.io.domain_judged:(`symbol$())!()};
    was:.qetl.io.domain_budget; .qetl.io.domain_budget:neg 0D00:00:01;
    hdel rec; fresh[];
    seen:{[r;rec;fresh;x] .qt.qetl.io.claims.write[r;`A]; .qt.qetl.io.claims.write[r;`A]; fresh[]; last .qetl.io.domain_known rec}[r;rec;fresh] each til 3;
    .qetl.io.domain_budget:was;
    .qunit.assertEquals[seen;("2026.01.03";"2026.01.02";"");"a partition a process, down to the end"];
    / a sym file that shrank is judged to the end whatever the budget
    rec 0: enlist "100000"; fresh[]; .qetl.io.domain_budget:neg 0D00:00:01;
    f:` sv r,`sym; k:get f; f set -1_k;
    e:@[.qetl.io.require_domain;r;{[e] e}];
    .qetl.io.domain_budget:was;
    .qunit.assertTrue[e like "hdb: the sym file holds 2 entries*";"refused"]};

/ A process that lives on wrote the partition its own scan stopped at back over what the others had judged since, a finished scan too.
.qt.qetl.io.claims.test_a_record_never_goes_back:{[t]
    r:.qt.qetl.io.claims.sym_root[]; rec:.qetl.io.domain_record r; n:string .qetl.io.domain_size r;
    after:{[r;rec;was;stopped] rec 0: enlist was; .qetl.io.record_domain[r;stopped]; last .qetl.io.domain_known rec}[r;rec];
    .qunit.assertEquals[after[n," 2026.01.02";"2026.01.04"];"2026.01.02";"another got further"];
    .qunit.assertEquals[after[n," 2026.01.04";"2026.01.02"];"2026.01.02";"this one did"];
    .qunit.assertEquals[after[n;"2026.01.02"];"";"a finished scan stays finished"];
    .qunit.assertEquals[after[enlist "1";"2026.01.02"];"";"and of a file that has grown since"];
    .qunit.assertEquals[after["100000";"2026.01.02"];"2026.01.02";"a larger file's record is not this one's"];
    / the whole way: a WDB that judged a part, a process that finished, the WDB's next savedown
    (` sv r,`2026.01.03`trade`) set select from get ` sv r,`2026.01.02`trade`;
    hdel rec; .qetl.io.domain_judged:(`symbol$())!();
    was:.qetl.io.domain_budget; .qetl.io.domain_budget:neg 0D00:00:01;
    .qt.qetl.io.claims.write[r;`A]; wdb:.qetl.io.domain_judged;
    .qetl.io.domain_budget:was;
    part:last .qetl.io.domain_known rec;
    .qetl.io.domain_judged:(`symbol$())!(); .qt.qetl.io.claims.write[r;`A];
    .qetl.io.domain_judged:wdb; .qt.qetl.io.claims.write[r;`A];
    .qunit.assertEquals[(part;last .qetl.io.domain_known rec);("2026.01.02";"");"finished, and still so"]};
