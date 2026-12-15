/ test_ipc_self_contained.q - a shipped lambda names no global of this tree the receiving process does not load (#3593).
/ .
/ The check is .qetl.source.traced_ipc's, against .qetl.source.far_side, which operational_docs.py generates from the overlay the HDB
/ loads. A real child q that has loaded none of the tree stands in for the HDB.

.qdev.ipc_self_contained.policy:`a`b!2 20f

/ A child q on a free port that has loaded nothing of the tree; its handle, with the pid kept in `pid`.
.qt.qetl.source.ipc_self_contained.start:{[]
    port:.qt.support.free_port[];
    pid:.qt.support.spawn_q["tests/q/ipc_bare_hdb.q";port;"";"/dev/null"];
    if[not .qt.support.wait_listening[port;100]; .qt.support.stop_pid pid; '"ipc_self_contained: the child q did not start"];
    `pid`h!(pid;hopen `$":localhost:",string port)}

.qt.qetl.source.ipc_self_contained.stop:{[c] hclose c`h; .qt.support.stop_pid c`pid}

.qt.qetl.source.ipc_self_contained.test_a_lambda_naming_a_global_of_this_tree_is_refused_before_it_is_sent:{[t]
    c:.qt.qetl.source.ipc_self_contained.start[];
    bad:{[a;b] select from trades where px>=.qdev.ipc_self_contained.policy`a};
    r:.[.qetl.source.ipc;(c`h;bad;1;2);{(`err;x)}];
    .qt.qetl.source.ipc_self_contained.stop c;
    .qunit.assertEquals[first r;`err;"refused"];
    .qunit.assertEquals[last r;"IPC query names .qdev.ipc_self_contained.policy, which the receiving process does not load - pass it as an argument";"naming the global"]};

.qt.qetl.source.ipc_self_contained.test_the_same_query_with_the_value_passed_as_an_argument_matches_the_local_read:{[t]
    c:.qt.qetl.source.ipc_self_contained.start[];
    good:{[pol;a;b] select from trades where px>=pol`a};
    local:([] sym:`a`b`c`a; px:1 2 3 4f);
    mine:select from local where px>=(.qdev.ipc_self_contained.policy)`a;
    r:.qetl.source.ipc_call[c`h;good;(.qdev.ipc_self_contained.policy;1;2)];
    .qt.qetl.source.ipc_self_contained.stop c;
    .qunit.assertEquals[r;mine;"the remote read is the local one, row for row"];
    .qunit.assertEquals[count r;3;"and it selects"]};

.qt.qetl.source.ipc_self_contained.test_a_lambda_naming_only_what_the_far_side_loads_is_allowed:{[t]
    c:.qt.qetl.source.ipc_self_contained.start[];
    r:.qetl.source.ipc_call[c`h;{[a] .qetl.mapped.tob_at a};enlist 21];
    .qt.qetl.source.ipc_self_contained.stop c;
    .qunit.assertEquals[r;42;"an overlay function is named and runs there"]};

.qt.qetl.source.ipc_self_contained.test_a_nested_lambda_and_a_lambda_argument_are_read_too:{[t]
    nest:{[a] {[b] .qpipe.nope.x+b}[a]};
    .qunit.assertThrows[.qetl.source.require_self_contained;nest;"IPC query names .qpipe.nope.x, *";"nested"];
    .qunit.assertThrows[.qetl.source.ipc_call[5i;{[g;a] g a};];({.qetl.nope.y};1);"IPC query names .qetl.nope.y, *";"argument"]};

.qt.qetl.source.ipc_self_contained.test_a_verdict_is_remembered_per_lambda_text:{[t]
    f:{[a] a+1};
    .qetl.source.require_self_contained f;
    .qunit.assertTrue[(`$string f) in key .qetl.source.self_contained;"cached"]};

/ Every source's query, run against a handle that records what it sends: the shipped lambdas are the tree's own.
.qt.qetl.source.ipc_self_contained.test_every_source_query_in_the_tree_is_self_contained:{[t]
    had:.qetl.source.traced_ipc;
    `.qetl.source.traced_ipc set {[h;f;args;shown] .qetl.source.require_self_contained each enlist[f],args; 0#([] x:())};
    refused:{[s]
        r:.[(.qetl.source.def s)`query;(5i;2026.01.02D10:00;2026.01.02D11:00);{(`err;x)}];
        $[(`err~first r) and 10h=type last r; $[(last r) like "IPC query names*"; enlist (s;last r); ()]; ()]} each .qetl.source.defined[];
    `.qetl.source.traced_ipc set had;
    .qunit.assertEquals[raze refused;();"no source's query names a global its far side lacks"]};
