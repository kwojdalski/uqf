// test_torq_loadpassword.q - the outgoing-credential file order
// (.qt.qtorq.loadpassword), scripts/torqcode/handlers/loadpassword.q.
//
// TorQ's own loader read columns `1 0` of .proc.getconfig's paths, which is
// base-then-app only while there are two layers. uqs sets KDBSERVCONFIG, so
// there are three, and the base layer - where every process's credential
// lives - was never read. passwordfiles is the order that replaces it.

\l scripts/torqcode/handlers/loadpassword.q


/ .proc.getconfig[;2]'s shape for one name: most specific layer first.
.qt.qtorq.loadpassword.three:{[name] `$("app/";"serv/";"base/"),\:name}
.qt.qtorq.loadpassword.two:{[name] `$("app/";"base/"),\:name}

.qt.qtorq.loadpassword.test_with_a_service_layer_the_base_files_are_read_first:{[t]
    got:.servers.passwordfiles .qt.qtorq.loadpassword.three each ("default.txt";"rdb.txt");
    .qunit.assertEquals[got;`$("base/default.txt";"base/rdb.txt";"serv/default.txt";"serv/rdb.txt";"app/default.txt";"app/rdb.txt");
        "base, then service, then app - the base layer is no longer dropped"]};

.qt.qtorq.loadpassword.test_without_a_service_layer_the_order_is_torqs_own:{[t]
    got:.servers.passwordfiles .qt.qtorq.loadpassword.two each ("default.txt";"rdb.txt");
    .qunit.assertEquals[got;`$("base/default.txt";"base/rdb.txt";"app/default.txt";"app/rdb.txt");
        "what trackservers.q's columns 1 0 gave for two layers, unchanged"]};

.qt.qtorq.loadpassword.test_a_name_with_no_proctype_contributes_nothing:{[t]
    / .proc.parentproctype is often null; getconfig then gives null paths.
    got:.servers.passwordfiles (.qt.qtorq.loadpassword.three "default.txt";3#`);
    .qunit.assertEquals[got;`$("base/default.txt";"serv/default.txt";"app/default.txt");
        "nulls and duplicates are dropped"]};

.qt.qtorq.loadpassword.test_loading_the_file_outside_torq_does_not_try_to_read_passwords:{[t]
    / The loader sets USERPASS on the first file it finds; no file was read.
    .qunit.assertEquals[@[value;`.servers.USERPASS;{[e] `unset}];`unset;
        "the guard keeps a test process from running the loader"]};

.qt.qtorq.loadpassword.test_under_site_auth_the_sites_own_loader_stands:{[t]
    / #1847: an attached publisher whose site keeps its credentials under
    / KDBSECURE. uqs sets UQF_SITE_AUTH; this file must neither replace the
    / site's loader nor run one over TorQ's demo passwords files.
    before:.servers.loadpassword;
    .servers.loadpassword:{[] `sites};
    setenv[`UQF_SITE_AUTH;enlist"1"];
    flagged:.servers.siteauth[];
    system"l scripts/torqcode/handlers/loadpassword.q";
    kept:.servers.loadpassword;
    setenv[`UQF_SITE_AUTH;""];
    .servers.loadpassword:before;
    .qunit.assertTrue[flagged;"UQF_SITE_AUTH=1 reads as the site's own authentication"];
    .qunit.assertEquals[kept[];`sites;"the site's loader is not redefined"];
    .qunit.assertEquals[@[value;`.servers.USERPASS;{[e] `unset}];`unset;"and no loader ran"]};

.qt.qtorq.loadpassword.test_without_site_auth_uqfs_loader_is_the_one_defined:{[t]
    .qunit.assertEquals[.servers.siteauth[];0b;"UQF_SITE_AUTH unset: not the site's"];
    / string, not -3!: -3! cuts at the console width (\c), so this passed only where an earlier suite widened it
    .qunit.assertTrue[(string .servers.loadpassword) like "*passwordfiles*";
        "the base-first loader this file defines is the one in place"]};
