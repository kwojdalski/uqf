/ declaration_load.q - which declaration files a process loads (.qetl.load, #902).
/ .
/ A declaration asks the plant for its tables AT LOAD TIME - market_data.q
/ takes `.qetl.plant.columns[`quote;...]` - so a process that loads every
/ declaration fails on the first one whose table its schema lacks, whether or
/ not it runs that job. A sidecar deployed against a managed TorQ schema
/ without `quote` could not start because the demo's market_data needed it.
/ .
/ So a process may set .qetl.load.only BEFORE loading src/etl/init.q, to the
/ procnames or job names it runs, and loads only their closure: their own
/ declarations and every source, transform, peer job and reaction those
/ reach. An empty symbol list is the infrastructure-only selection - no
/ declarations at all. Unset, the whole tree loads, as tests and the docs
/ tooling want.
/ .
/ .qetl.load.only_sources does the same for source names: a source's file and
/ what it reaches, and no job - what `uqs config sources check` loads, so a
/ demo job whose plant table a site lacks cannot stop a check of its source.
/ Set with .qetl.load.only too, a process loads both selections.
/ .
/ The closure is not computed here. Resolving it in q would mean loading the
/ declarations whose failure this avoids, so python/uqs/src/uqs/model/
/ load_plan.py reads them as text and src/etl/generated/load_plan.q writes the
/ result down - .qetl.load.order, .jobs, .procs and .declares, which init.q
/ loads before this file's functions are called.

\d .

/ The declaration files `names` select, in init.q's load order.
/ @param names procnames or job names, as a symbol list; empty selects none
/ @return the files' paths, relative to the repository root
/ @throws error naming every name the plan does not know: with the jobs it
/   does know for a typo, or the regenerate command when a declaration file
/   names it and the plan is stale (#3324)
/ @eg .qetl.load.files `symbol$()  ->  ()
.qetl.load.files:{[names]
    names:(),names;
    if[count bad:names where not names in key[.qetl.load.procs],key .qetl.load.jobs;
        '"etl load: no declared process or job named ",(", " sv string bad)," - ",
            $[any .qetl.load.on_disk each bad;
                "a declaration names it, so the load plan is stale: uv run python scripts/generate/derive.py operational-docs";
                "not a job or process the plan knows (`uqs job list` names them)",.qetl.load.near bad]];
    want:raze {[n] $[n in key .qetl.load.procs; .qetl.load.procs n; .qetl.load.jobs n]} each names;
    .qetl.load.order where .qetl.load.order in want}

/ Whether a declaration file on disk names `n` as a symbol - so a name the
/ plan lacks is a stale plan to regenerate, not a typo (#3324). Reads every
/ .q file under the plan's directories, the ones the plan omits included;
/ only a refused load asks, so the read costs nothing on the way up.
/ @param n a job or process name, as a symbol
/ @return 1b when some declaration file holds `n followed by a non-name character
/ @eg .qetl.load.on_disk `no_such_job_anywhere  ->  0b
.qetl.load.on_disk:{[n]
    dirs:distinct {(last where x="/")#x} each .qetl.load.order;
    files:raze {[d] f:key hsym `$d; (d,"/"),/:string f where (f like "*.q") and not (first each string f) in ".#"} each dirs;
    t:"`",string n;
    any {[t;f] s:"\n" sv read0 hsym `$f; i:ss[s;t]; any not s[i+count t] in .Q.an}[t] each files}

/ The known jobs and processes that start like `names`, as the tail of a
/ refusal - a q error is cut short, so it names the near ones, not all (#3324).
/ @param names the names the plan did not know, as a symbol vector
/ @return "" when none is near, else " - did you mean ..."
/ @eg .qetl.load.near enlist `zzzz_nothing  ->  ""
.qetl.load.near:{[names]
    known:asc distinct key[.qetl.load.jobs],key .qetl.load.procs;
    hit:distinct raze {[known;n] p:4 sublist string n; known where (4 sublist/:string known)~\:p}[known] each names;
    $[count hit; " - did you mean ",", " sv string 5 sublist hit; ""]}

/ The jobs the plan declares in src/etl/streaming/ - every streaming job,
/ loaded or not, for a process to name when it is asked for one it lacks.
/ @return the job names, as a symbol vector
/ @eg `superbook in .qetl.load.streaming_jobs[]  ->  1b
.qetl.load.streaming_jobs:{[]
    f:k where (string k:key .qetl.load.declares) like "src/etl/streaming/*";
    asc distinct raze .qetl.load.declares f}

/ The declaration files the sources `names` select: each source's file and
/ what it reaches, in init.q's load order.
/ @param names source names, as a symbol list; empty selects none
/ @return the files' paths, relative to the repository root
/ @throws error naming every source the plan does not know
/ @eg .qetl.load.source_files `symbol$()  ->  ()
.qetl.load.source_files:{[names]
    names:(),names;
    if[count bad:names where not names in key .qetl.load.sources;
        '"etl load: no declared source named ",(", " sv string bad),
            " - src/etl/generated/load_plan.q is regenerated by",
            " uv run python scripts/generate/derive.py operational-docs"];
    want:raze .qetl.load.sources names;
    .qetl.load.order where .qetl.load.order in want}

/ Load one declaration file, or fail naming it and the jobs it declares.
/ q's own error says what went wrong but not where, and a process that loads
/ thirty declarations cannot otherwise say which one stopped it.
/ @param f the file's path, relative to the repository root
/ @return the file's path
/ @throws error naming the file and its jobs, then q's own message; or naming a file whose name holds a space
.qetl.load.one:{[f]
    / \l splits its argument on a space, so a file manager's "my_job copy.q" failed as a bare nyi (#2954)
    if[" " in f; '"etl load: ",f," has a space in its name - a declaration file is loaded with \\l, which cannot take one; rename or remove it"];
    @[system;"l ",f;{[f;e]
        js:$[(`$f) in key .qetl.load.declares; .qetl.load.declares `$f; `symbol$()];
        '"etl load: ",f,$[count js;" (job ",(", " sv string js),")";""]," failed: ",e}[f]];
    f}

/ The files a process selected - jobs and processes through .qetl.load.only,
/ sources through .qetl.load.only_sources, both when both are set - or every
/ declaration when it selected none.
/ @param dirs the declaration directories, in load order, for the full load
/ @return the files' paths, in init.q's load order
.qetl.load.selected:{[dirs]
    sel:`only`only_sources inter key `.qetl.load;
    if[0=count sel; :raze .qetl.load.sort each .qetl.load.dir_files each dirs];
    want:$[`only in sel; .qetl.load.files[.qetl.load.only]; ()],$[`only_sources in sel; .qetl.load.source_files[.qetl.load.only_sources]; ()];
    files:.qetl.load.plain_q_only .qetl.load.order where .qetl.load.order in want;
    / one directory at a time, in the order the plan lists them: only a directory's own files are reordered
    raze .qetl.load.sort each files value group {(last where x="/")#x} each files}

/ `files` less the ones only plain q may load, when this is a TorQ process.
/ .
/ A file in .qetl.load.plain_q registers an `on_worker` reaction, which runs a
/ worker inside the publishing worker's process and so refuses to register
/ under TorQ, where a process belongs to one worker (.qetl.reaction.on_worker).
/ The plan puts it in its publisher's closure, which a plain-q run of that
/ worker (scripts/jobs/attached_backfill.q) loads and fires; loaded in the
/ publisher's TorQ process, its refusal stopped the publisher (#3324). So a
/ TorQ process leaves it out and says so: run the downstream worker as its own
/ process there.
/ @param files declaration files' paths, relative to the repository root
/ @return `files`, less .qetl.load.plain_q's under TorQ
/ @eg .qetl.load.plain_q_only enlist "src/etl/workers/demo_deals_backfill.q"  ->  enlist "src/etl/workers/demo_deals_backfill.q"
.qetl.load.plain_q_only:{[files]
    if[null .qetl.run.proc_name[]; :files];
    if[0=count skip:files inter .qetl.load.plain_q; :files];
    .qetl.log.ch.warn[`config;"on_worker reactions run in plain q only - left out of this TorQ process's load";
        `procname`files!(.qetl.run.proc_name[];skip)];
    files except skip}

/ The declaration files holding an `on_worker` reaction, which only plain q
/ loads (.qetl.load.plain_q_only); src/etl/generated/load_plan.q sets it.
.qetl.load.plain_q:()

/ The peers each declaration file needs loaded BEFORE it, inside its own
/ directory (#3155): repository-relative path to the paths it needs, both as
/ symbols. init.q sets it before it loads the declarations. A file that reads a
/ peer's namespace at load time - markout_core.q builds its fixture domain
/ through config_markout.q's table_revision - is listed here, so the order is
/ declared rather than an accident of the alphabet: renaming either file can no
/ longer break the load. tests/q/run_declaration_load_order.q loads the tree
/ with every tie broken in REVERSE, so a dependency missing from this map fails
/ the suite instead of waiting for a rename.
.qetl.load.after:(`symbol$())!()

/ `files`, one directory's declarations, in their load order: each after the
/ peers .qetl.load.after names for it, and otherwise alphabetically - or in
/ reverse when .qetl.load.reverse is 1b, which only the order gate sets.
/ @param files the files' paths, relative to the repository root, as strings
/ @return the same paths, ordered
/ @throws error naming the files when .qetl.load.after orders them in a cycle
/ @eg .qetl.load.sort ("src/etl/transforms/b.q";"src/etl/transforms/a.q")  ->  ("src/etl/transforms/a.q";"src/etl/transforms/b.q")
.qetl.load.sort:{[files]
    rev:$[`reverse in key `.qetl.load; .qetl.load.reverse~1b; 0b];
    todo:$[rev; desc; asc] files;
    out:();
    while[count todo;
        free:todo where {[todo;f] not any .qetl.load.needs[f] in todo}[todo] each todo;
        if[0=count free; '"etl load: .qetl.load.after orders ",(", " sv todo)," in a cycle - none of them can load first"];
        out,:1#free;
        todo:todo except 1#free];
    out}

/ The peers .qetl.load.after says `f` needs loaded before it.
/ @param f a file's path, relative to the repository root, as a string
/ @return the peers' paths, as strings; empty when it names none
/ @eg .qetl.load.needs "src/etl/sources/nosuch.q"  ->  ()
.qetl.load.needs:{[f] k:`$f; $[k in key .qetl.load.after; string (),.qetl.load.after k; ()]}

/ Load what a process selected, or every declaration when it selected none.
/ @param dirs the declaration directories, in load order, for the full load
/ @return the files loaded
.qetl.load.declarations:{[dirs] .qetl.load.one each .qetl.load.selected dirs}

/ Every .q file under `dir`, alphabetically - the full load's order. A name
/ starting with a dot or # is skipped: an editor's lock file (.#job.q, a
/ dangling link) or a hidden copy sorts first and broke the whole load.
/ @param dir a directory relative to the repository root
/ @return the files' paths
/ @throws error when a required directory holds none
.qetl.load.dir_files:{[dir]
    found:key hsym `$dir;
    found:asc found where (found like "*.q") and not (first each string found) in ".#";
    / Reactions may be absent or empty - a tree need have none.
    if[(0=count found) and not dir like "*reactions"; '"etl load: no .q files under ",dir];
    (dir,"/"),/:string found}

/ The files under lib/ the loaded tree needs at run time, which a release must therefore carry (#3042). Of lib/, a release ships
/ dbmaint whole (scripts/hdb loads it) and otherwise only these (python/uqs/src/uqs/deploy/payload.py): a part of the tree that loads a vendored file appends that file here as it
/ loads - flow segmentation's clustering does, from lib/ml (segment_ml.q) - and payload.py reads this list through the q facts
/ (scripts/generate/q_facts.py, VENDORED_LIB_FILES), so removing the part takes its files out of a release with nothing else
/ to edit. Paths relative to the repository root, as strings, licences and notices included.
.qetl.load.vendored:()

/ Register vendored files a part of the tree loads, so a release carries them (.qetl.load.vendored).
/ @param files paths relative to the repository root, as strings
/ @return the vendored files registered so far, the given ones included once
/ @eg .qetl.load.add_vendored[()]~.qetl.load.vendored  ->  1b
.qetl.load.add_vendored:{[files] `.qetl.load.vendored set distinct .qetl.load.vendored,files; .qetl.load.vendored}

\d .
