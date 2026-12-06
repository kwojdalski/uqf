// test_torq_deployment.q - which process.csv rows TorQ registers
// (.qt.qtorq.deployment), scripts/torqcode/handlers/deployment.q (#1207).
//
// Under the `essential` profile sort1 was handed sortworker2 by discovery -
// a process.csv row nothing started - and retried its port forever. The
// handler drops the rows outside the deployment set uqs writes. These are its
// pure halves against a stand-in connection table; the wrapper on TorQ's own
// .servers.register, run against the vendored trackservers.q, is
// python/uqs/tests/test_deployment.py.

\l scripts/torqcode/handlers/deployment.q


/ discovery's answer to sort1: both workers, a DISCOVERY host:port with no
/ name, and a process process.csv does not declare.
.qt.qtorq.deployment.conns:([]procname:`sortworker1`sortworker2``outside1;proctype:`sortworker`sortworker`discovery`other)
.qt.qtorq.deployment.declared:`sort1`sortworker1`sortworker2
.qt.qtorq.deployment.essential:`sort1`sortworker1

.qt.qtorq.deployment.test_an_unselected_worker_is_dropped:{[t]
    got:.servers.indeployment[.qt.qtorq.deployment.essential;.qt.qtorq.deployment.declared;.qt.qtorq.deployment.conns];
    .qunit.assertEquals[exec procname from got;`sortworker1``outside1;
        "sortworker2 is declared and not deployed; the rest are kept"]};

.qt.qtorq.deployment.test_a_refresh_with_the_same_answer_drops_it_again:{[t]
    once:.servers.indeployment[.qt.qtorq.deployment.essential;.qt.qtorq.deployment.declared;.qt.qtorq.deployment.conns];
    .qunit.assertEquals[.servers.indeployment[.qt.qtorq.deployment.essential;.qt.qtorq.deployment.declared;.qt.qtorq.deployment.conns,once];once,once;
        "nothing a second answer carries brings sortworker2 back"]};

.qt.qtorq.deployment.test_a_worker_started_later_is_kept:{[t]
    got:.servers.indeployment[.qt.qtorq.deployment.essential,`sortworker2;.qt.qtorq.deployment.declared;.qt.qtorq.deployment.conns];
    .qunit.assertEquals[got;.qt.qtorq.deployment.conns;"once uqs adds it to the set, every row passes"]};

.qt.qtorq.deployment.test_no_deployment_set_filters_nothing:{[t]
    .qunit.assertEquals[.servers.indeployment[`symbol$();.qt.qtorq.deployment.declared;.qt.qtorq.deployment.conns];.qt.qtorq.deployment.conns;
        "a stack started without a profile discovers as TorQ always has"]};

.qt.qtorq.deployment.test_the_set_is_read_from_the_file_uqs_writes:{[t]
    f:"/tmp/uqf_test_deployment_",string[.z.i],".txt";
    (hsym`$f) 0: ("sort1";"";"sortworker1");
    got:.servers.deploymentset f;
    hdel hsym`$f;
    .qunit.assertEquals[got;`sort1`sortworker1;"one procname a line, blank lines skipped"]};

.qt.qtorq.deployment.test_a_missing_file_is_an_empty_set:{[t]
    .qunit.assertEquals[.servers.deploymentset "/tmp/uqf_test_deployment_absent.txt";`symbol$();
        "no file: nothing to filter by"];
    .qunit.assertEquals[.servers.deploymentset "";`symbol$();"no variable: the same"]};

.qt.qtorq.deployment.test_loading_the_file_outside_torq_wraps_nothing:{[t]
    .qunit.assertEquals[`registerall in key `.servers;0b;
        "no trackservers.q register here, so none is wrapped"]};

/ OPSSCR-9: TorQ's addprocs calls register once per proctype with the whole answer.
/ Filtering the whole answer on each call named sortworker2 once per proctype on
/ every refresh; filtering that call's proctype names it once, in its own call.
.qt.qtorq.deployment.test_an_excluded_process_is_named_once_per_refresh:{[t]
    f:"/tmp/uqf_test_deployment_once_",string[.z.i],".txt";
    (hsym`$f) 0: string .qt.qtorq.deployment.essential;
    answer:([]procname:`sort1`sortworker1`sortworker2`rdb1;proctype:`sort`sortworker`sortworker`rdb);
    saved:(getenv`UQF_DEPLOYMENT_FILE;@[value;`.lg.o;{[e] ::}];@[value;`.servers.procstab;{[e] ::}]);
    setenv[`UQF_DEPLOYMENT_FILE;f];
    `.qt.qtorq.deployment.said set ();
    `.lg.o set {[c;m] `.qt.qtorq.deployment.said set .qt.qtorq.deployment.said,enlist m};
    `.servers.procstab set ([]procname:.qt.qtorq.deployment.declared);
    kept:raze {[a;p] exec procname from .servers.forproctype[a;p]}[answer] each exec distinct proctype from answer;
    said:.qt.qtorq.deployment.said;
    setenv[`UQF_DEPLOYMENT_FILE;saved 0];
    $[(::)~saved 1; ![`.lg;();0b;enlist `o]; `.lg.o set saved 1];
    $[(::)~saved 2; ![`.servers;();0b;enlist `procstab]; `.servers.procstab set saved 2];
    ![`.qt.qtorq.deployment;();0b;enlist `said];
    hdel hsym`$f;
    .qunit.assertEquals[kept;`sort1`sortworker1`rdb1;"each call registers its own proctype's rows that may be registered"];
    .qunit.assertEquals[count said;1;"one refresh names the excluded process once"];
    .qunit.assertTrue[0<count first[said] ss "not registering sortworker2";"and names it"]};
