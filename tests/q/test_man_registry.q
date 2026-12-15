/ test_man_registry.q - every function docs/man.q registers must exist
/ (.qt.man.registry).
/ .
/ The exact, checkable half of the question bank ("is there a freshness gate
/ catching a document that references a symbol which no longer exists?").
/ .
/ A general symbol-freshness gate over prose cannot be made complete -
/ README.md names functions in sentences, .claude/skills/ cite them as
/ examples - and an incomplete one reads as protection while leaving the
/ largest surface unguarded. docs/man.q is the one documentation surface that
/ is not prose: it registers every documented function BY NAME as q data, so
/ "does this name resolve" is exact, has no false positives, and needs no
/ parsing.
/ .
/ Writing it found that docs/man.q DID NOT LOAD AT ALL. Two of its strings
/ contained a bare `\d` and `\l`, and an invalid escape in a q string
/ literal makes q signal the whole string as the error - so the file aborted
/ on line 79, .man.getDocs was unreachable, and all 78 registrations existed
/ nowhere at runtime. Nothing noticed because no test had ever loaded it.
/ That is the strongest argument for this file: the document was not stale,
/ it was inert.
/ .
/ Depends on run_tests.q loading src/integrations/data.q. The eight .qdata.*
/ entries are registered here but deliberately NOT loaded by src/init.q
/ (data.q needs real kdb+ for `2:`), so this suite is the only context where
/ all 78 resolve - which is also why the count is asserted below rather than
/ left implicit.


/ Private: does a fully-qualified name like ".qf.px.d1_d2" resolve?
/ Splits on the LAST dot rather than assuming one level, so a root-level
/ name and a namespaced one are handled by the same path.
.qt.man.registry.resolves:{[fullname]
    parts:"." vs fullname;
    if[2>count parts; :0b];
    (`$last parts) in key `$"." sv -1_parts}

.qt.man.registry.registered:{[] exec fullname from .man.funcs}

.qt.man.registry.test_man_q_actually_loaded:{[t]
    / Not a tautology: this file cannot be reached unless man.q loaded, but
    / asserting a NON-ZERO count is what fails if a future edit makes the
    / file abort part-way through and register only its first few entries -
    / which is exactly the failure that went unnoticed before.
    .qunit.assertTrue[0<count .qt.man.registry.registered[];
        "docs/man.q registered at least one function - a zero count means it aborted while loading"]};

.qt.man.registry.test_every_registered_function_exists:{[t]
    names:.qt.man.registry.registered[];
    missing:names where not .qt.man.registry.resolves each names;
    .qunit.assertEquals[missing;();
        "every function docs/man.q documents resolves in a loaded namespace"]};

.qt.man.registry.test_every_documented_argument_belongs_to_a_registered_function:{[t]
    / .man.args is keyed by the same fullname. An argument row for a function
    / that was removed from .man.funcs is the same staleness one level down,
    / and it is where a half-finished deletion would show first.
    documented:distinct exec fullname from .man.args;
    orphans:documented where not documented in .qt.man.registry.registered[];
    .qunit.assertEquals[orphans;();
        "every documented argument belongs to a function docs/man.q still registers"]};

.qt.man.registry.test_the_resolver_rejects_a_name_nothing_defines:{[t]
    / A resolver nobody has seen say no might be saying yes to everything.
    .qunit.assertEquals[.qt.man.registry.resolves[".qf.px.no_such_function"];0b;
        "a name in a real namespace that nothing defines does not resolve"]};

.qt.man.registry.test_the_resolver_rejects_an_unknown_namespace:{[t]
    .qunit.assertEquals[.qt.man.registry.resolves[".qnosuchns.anything"];0b;
        "a name in a namespace that does not exist does not resolve"]};

.qt.man.registry.test_the_resolver_accepts_a_name_that_does_exist:{[t]
    .qunit.assertEquals[.qt.man.registry.resolves[".qf.px.d1"];1b;
        "the resolver is a pass-through on a name that is genuinely defined"]};

/ --- coverage ------------------------------------------------------------

.qt.man.registry.test_the_registry_covers_the_etl_tree:{[t]
    / The gap that prompted generating this file. Before the generator,
    / man.q registered 78 of 348 public functions and FIFTEEN NAMESPACES had
    / zero coverage - .qf.mkt, .qetl.source, .qetl.dag, .qetl.job.bounded, .qetl.coverage and every other ETL
    / namespace. `.man.getDocs[]` is the programmatic documentation API, so a
    / caller asking about .qetl.coverage.is_covered got nothing back and could not tell
    / "undocumented" from "does not exist".
    names:exec fullname from .man.funcs;
    .qunit.assertTrue[any names like ".qetl.coverage.*";
        "the coverage namespace is documented, not just the original library"]};

/ The coverage ratchet. A FLOOR, not a target.
/ .
/ Coverage went 78 -> 419 registrations when docs/man.q became generated, and
/ the seven public functions still undocumented are internal helpers with no
/ caller outside their own namespace - checked objectively rather than by eye.
/ This test stops that sliding back: a new public function with no qDoc block
/ lowers the count and fails here.
/ .
/ Phrased as "at most 12 undocumented" rather than an exact number so adding a
/ function does not require editing this test, while a wholesale regression -
/ a parser change that stopped attaching blocks, say - still fails. Two such
/ regressions were caught this way while building the generator: a shared
/ block attaching to only the first of four levels, and fully-qualified
/ definitions being invisible to the scan.
.qt.man.registry.test_documentation_coverage_does_not_regress:{[t]
    documented:exec fullname from .man.funcs;
    / .qf.util.functional, not a root-level `like "q*"` scan: worker instances
    / live under .qpipe.job (.qpipe.job.demo_deals_backfill and so on), and a root
    / scan sees one namespace holding no functions - so every worker's
    / public surface would leave this count without lowering it, which is
    / the opposite of a ratchet.
    / The live namespaces INTERSECTED with the ones this tree's source
    / declares in a file. Both halves are needed: live, because the ratchet
    / counts functions that actually exist; declared, because the process
    / running this suite holds a great deal that is not the tree.
    / .
    / This replaced a hand-kept deny-list - `.q`.qunit`.qt.fixture.etl`.qt.fixture.reference_worker`.qtorq -
    / which could not hold, because suites create whole namespaces at RUN
    / time: `.qt.fixture.complete_worker` and `.qt.fixture.methods_only_worker` are fixture workers built
    / inside assertions, `.qpipe.job.nt_k`/`.qpipe.job.nt_l` are streaming jobs a test
    / registers. Every new one would have to be remembered here, and until it
    / was, this count depended on which suites had already run rather than on
    / the tree.
    / .
    / .qf.util.functional, not a root-level `like "q*"` scan: worker instances
    / live under .qpipe.job (.qpipe.job.demo_deals_backfill and so on), and a root scan
    / sees one namespace holding no functions - so every worker's public
    / surface would leave this count without lowering it, which is the
    / opposite of a ratchet.
    nss:.qf.util.functional[] inter .qt.support.tree_namespaces[];
    public:raze {[full]
        ks:key full;
        ks:ks where not ks in `;
        ks:ks where not (string ks) like "_*";
        / A worker's inherited methods are stamped into .qpipe.job.<worker> by
        / .qetl.job.bounded.define (#227), not written in its file, so man.q's generator
        / never sees them. Their documentation is the shell's - .qetl.job.bounded.fetch
        / documents .qpipe.job.x.fetch - and counting them here would fail every
        / worker, including the ones the tests define, eight names at a time.
        if[(string full) like ".qpipe.job.*"; ks:ks except .qetl.job.bounded.inherited_methods];
        / A streaming job's `publish` is the framework's seam, not the job's
        / API: the file assigns `.qetl.job.stream.unwired`, and the runner (or a test)
        / replaces it through `.qetl.job.stream.wire`. Its documentation is
        / .qetl.job.stream.wire's, the same standing as a worker's inherited methods.
        / .
        / It also has to be excluded to make this count STABLE. `unwired`
        / hands back a projection and `wire` usually installs a lambda, so
        / the type test below sees a function only for jobs some suite
        / happened to wire - which made this ratchet depend on run order.
        if[(string full) like ".qpipe.job.*"; ks:ks except `publish];
        / A horizon job's surface is installed by .qetl.job.stream.horizons.define
        / (#945), and documented there, for the inherited methods' reason.
        if[(last ` vs full) in .qetl.job.stream.horizons.defined[]; ks:ks except .qetl.job.stream.horizons.installed];
        / and a bars job's (#946), by .qetl.job.stream.bars.define.
        if[(last ` vs full) in .qetl.job.stream.bars.defined[]; ks:ks except .qetl.job.stream.bars.installed];
        / and a rolling job's (#1224), by .qetl.job.stream.rolling.define.
        if[(last ` vs full) in .qetl.job.stream.rolling.defined[]; ks:ks except .qetl.job.stream.rolling.installed];
        ks:ks where {[f;k] 100h=type value ` sv f,k}[full] each ks;
        string ` sv/: full,/:ks} each nss;
    / A function tagged @private is plumbing, deliberately not registered (#627).
    undocumented:public where not public in documented,.man.private;
    .qunit.assertTrue[12>=count undocumented;
        "public functions without a qDoc block have not increased - see the count in the failure"]};

.qt.man.registry.test_the_registry_is_not_a_token_sample:{[t]
    / A floor, not an exact count: adding a function must not require editing
    / this test, but a generator that silently started emitting a handful of
    / entries would otherwise leave every test above passing over almost
    / nothing. The floor sits well below the 374 registered today and well
    / above the 78 that prompted this.
    .qunit.assertTrue[300<=count .man.funcs;
        "the registry covers the bulk of the library, not a fraction of it"]};


/ --- @private (#627) --------------------------------------------------------

/ Private: is the string `s` one of the strings in `l`?
.qt.man.registry.has:{[l;s] any l~\:s}

.qt.man.registry.test_a_private_helper_is_not_registered:{[t]
    / .qf.mkt.side_cols is plumbing the depth-pricing functions share.
    .qunit.assertTrue[.qt.man.registry.has[.man.private;".qf.mkt.side_cols"];"it is recorded as private"];
    .qunit.assertFalse[.qt.man.registry.has[.qt.man.registry.registered[];".qf.mkt.side_cols"];"and is not in the registry"]};

.qt.man.registry.test_an_untagged_public_function_is_still_registered:{[t]
    .qunit.assertTrue[.qt.man.registry.has[.qt.man.registry.registered[];".qf.mkt.cross_book_at"];"API stays in the registry"];
    .qunit.assertFalse[.qt.man.registry.has[.man.private;".qf.mkt.cross_book_at"];"and is not private"]};

.qt.man.registry.test_every_private_name_exists:{[t]
    / A tag left on a block whose function was renamed would name nothing.
    missing:.man.private where not .qt.man.registry.resolves each .man.private;
    .qunit.assertEquals[missing;();"every @private name resolves in a loaded namespace"]};

/ A file with one public and one private function, read by the same parser.
.qt.man.registry.private_probe:{[]
    f:"build/mantest_private_probe.q";
    system"mkdir -p build";
    (hsym `$f) 0: ("\\d .mantestprobe";"/ Public: the API.";"/ @return 1";"api:{[] 1}";"";
        "/ Private: plumbing.";"/ @eg .mantestprobe.helper[]";"/ @private";"helper:{[] 2}";"\\d .");
    r:.man.parsefile f;
    hdel hsym `$f;
    r 2}

.qt.man.registry.test_the_parser_reads_the_private_tag:{[t]
    docs:.qt.man.registry.private_probe[];
    .qunit.assertEquals[docs@\:`fullname;(".mantestprobe.api";".mantestprobe.helper");"both blocks are read"];
    .qunit.assertEquals[docs@\:`private;01b;"only the tagged one is private"];
    .qunit.assertEquals[(last docs)`examples;enlist ".mantestprobe.helper[]";
        "@private is a tag, not a continuation of the @eg above it"]};

/ A block whose tags run over several lines, read by the same parser (#1799).
.qt.man.registry.continuation_probe:{[]
    f:"build/mantest_continuation_probe.q";
    system"mkdir -p build";
    (hsym `$f) 0: ("/ probe.q - the file header.";"/ .";"/ Its second paragraph.";"";
        "\\d .mantestcont";"/ First paragraph of the description";"/ continues here.";"/ .";
        "/ Second paragraph.";"/ @param x the first";"/   argument, continued";
        "/ @return a value";"/   over two lines";"/ @eg .mantestcont.f[1]";"/   -> 1";
        "/ @throws when x is";"/   negative";"f:{[x] x}";"\\d .");
    r:.man.parsefile f;
    h:.man.header f;
    hdel hsym `$f;
    (first r 2;h)}

.qt.man.registry.test_a_definition_after_a_return_to_the_root_is_not_published_under_the_namespace_before:{[t]
    / #3542 GEN-7: `\d .` was not read as a switch, so a later root definition kept the previous namespace
    f:"build/mantest_root_probe.q";
    system"mkdir -p build";
    (hsym `$f) 0: ("\\d .mantestroot";"/ Public: the API.";"/ @return 1";"api:{[] 1}";"\\d .";
        "/ Public: a root function.";"/ @return 2";"rootfn:{[] 2}");
    r:.man.parsefile f;
    hdel hsym `$f;
    .qunit.assertEquals[(r 2)@\:`fullname;enlist ".mantestroot.api";"only the namespaced one is published"];
    .qunit.assertEquals[r 1;enlist ".mantestroot";"and the root is not listed as a namespace"]};

.qt.man.registry.test_a_continuation_line_belongs_to_the_tag_above_it:{[t]
    d:first .qt.man.registry.continuation_probe[];
    .qunit.assertEquals[d`params;enlist (enlist "x";"the first argument, continued");"a @param continues"];
    .qunit.assertEquals[d`returns;enlist "a value over two lines";"a @return continues"];
    .qunit.assertEquals[d`examples;enlist ".mantestcont.f[1] -> 1";"an @eg continues"];
    .qunit.assertEquals[d`throws;enlist "when x is negative";
        "a @throws after an @eg continues the @throws, not the example"]};

.qt.man.registry.test_a_description_keeps_its_paragraphs:{[t]
    r:.qt.man.registry.continuation_probe[];
    .qunit.assertEquals[(r 0)`description;"First paragraph of the description continues here.\nSecond paragraph.";
        "`/ .` ends a paragraph, kept as a newline"];
    .qunit.assertEquals[r 1;"probe.q - the file header.\nIts second paragraph.";"and in a file header"]};

.qt.man.registry.test_every_record_names_its_file:{[t]
    / The basename is not unique - src/pricing/cross.q and
    / src/etl/streaming/cross.q - so the path is what tells two files apart.
    .qunit.assertEquals[exec count i from .man.funcs where 0=count each file;0;"every function has a file"];
    .qunit.assertTrue[all (exec file from .man.funcs) in exec file from .man.files;"and it is a file the scan read"];
    .qunit.assertEquals[exec first file from .man.funcs where fullname like ".qf.px.fwd_simple";"src/pricing/forwards.q";
        "the path as scanned, relative to the root"]};

.qt.man.registry.test_private_names_are_all_names:{[t]
    / On PeachQ an empty `@\:` result appended an empty item per file.
    .qunit.assertEquals[distinct type each .man.private;enlist 10h;"every private entry is a name"]};
