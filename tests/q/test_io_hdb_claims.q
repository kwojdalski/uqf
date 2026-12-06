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
    e:.qetl.io.claim_record[.qetl.io.hdb_claims r;(`$"trade/*");.qt.qetl.io.claims.other[]];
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
    .qetl.job.bounded.state.take_lock_at[p;0D;.qt.qetl.io.claims.other[]];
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
    {.qetl.job.bounded.state.take_lock_at[x;0D;y]}[;other] each (.qetl.io.hdb_lock r;.qetl.io.hdb_sym_lock r;ledger);
    refused:{@[{.qetl.job.bounded.state.take_lock_at[x;0D;.z.i]; ""};x;{x}]} each (.qetl.io.hdb_lock r;.qetl.io.hdb_sym_lock r;ledger);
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
    .qetl.job.bounded.state.take_lock_at[g;0D;.qt.qetl.io.claims.other[]];
    .qetl.io.gate_give[g;.z.i];
    .qunit.assertTrue[not ()~key hsym `$g;"another process's root lock is left in place"];
    .qetl.job.bounded.state.rm_lock g;
    .qunit.assertEquals[.qetl.io.gate_give[g;.z.i];0b;"a gate already gone is not an error"];
    .qetl.job.bounded.state.take_lock_at[g;0D;.z.i];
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
    .qetl.job.bounded.state.take_lock_at[p;0D;.qt.qetl.io.claims.other[]];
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
        .qetl.job.bounded.state.take_lock_at[g;0D;.qt.qetl.io.claims.other[]];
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
    e:.qetl.io.claim_record[.qetl.io.hdb_claims r;(`$"trade/*");.z.i];
    .qetl.job.bounded.state.pid_space:"boot-a/pid:[1]";
    blockers:@[.qetl.io.claim_blockers[r;;.z.i];enlist `$"trade/*";{[e] `error}];
    .qetl.job.bounded.state.pid_space:was;
    .qunit.assertEquals[blockers;enlist e;"the other container's live claim blocks this process"];
    system"rm -rf ",e};
