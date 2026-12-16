/ normalizer.q - the job kind that takes many differently-shaped sources and
/ publishes one canonical table (.qetl.job.stream.normalizer).
/ .
/ WHY A KIND, AND NOT JUST A JOB THAT SUBSCRIBES TO TWO TABLES. A streaming
/ job could always subscribe to `trades` and `crypto_trades` and branch on
/ the table name in its handler. Two jobs did exactly that - posbook and
/ crypto_posbook - and the branch was the whole difference between them:
/ the same transform, two subscriptions, two ways of reading a mid. A
/ third venue would have meant a third job, or a third branch in a handler
/ that by then knows about three tape formats.
/ .
/ The thing they had in common is worth naming: N tables carrying the same
/ FACT in different SHAPES, and one shape everything downstream should see.
/ That is what a normalizer is. The shell here owns the dispatch (which
/ source arrived), the validation (does every mapping produce the one
/ shape) and the publish; an instance declares its output and one mapping
/ per source, and nothing else.
/ .
/ EVERY MAPPING IS A DECLARED .qetl.transform TRANSFORM. Not a bare function, for the
/ reason every job's computation is one: a transform carries its input
/ schema, its output schema and worked examples, and tests/q/test_transform.q
/ verifies every registered transform on every run of the suite. So a
/ normalizer's mappings are tested before the normalizer exists, and define
/ below has one more thing to check that nothing else can: that every
/ mapping's declared OUTPUT is the canonical table, column for column and
/ type for type. A mapping that drifts fails at load.
/ .
/ WHAT THE SHELL DOES WITH A BATCH. Looks the source up, projects the
/ batch onto the columns that source's transform declares (the wire carries
/ `time` and whatever else the plant stamps; the mapping reads what it
/ said it reads), applies the transform, and publishes the rows onto the
/ canonical table. The instance's file never sees a batch.
/ .
/ REGISTERED AS A STREAMING JOB, because it is one: the runner subscribes,
/ wires publish and installs upd exactly as for any other job. define
/ performs the .qetl.job.stream.define itself - subscribe_to is the source list,
/ outputs is the one table it is named for, on_batch is the dispatcher - so an instance
/ cannot declare its edges differently from its mappings.

\d .

/ name -> its declaration, ENLISTED, for the reason .qetl.job.stream.jobs enlists:
/ same-keyed dicts collapse into a table and a later, differently-keyed
/ declaration is then refused with a bare 'mismatch.
.qetl.job.stream.normalizer.registry:(`symbol$())!();

.qetl.job.stream.registries:distinct .qetl.job.stream.registries,`.qetl.job.stream.normalizer.registry;

/ What every normalizer must declare.
.qetl.job.stream.normalizer.required_keys:`output`input

/ Declare a normalizer: its canonical output and one transform per source.
/ .
/ Refuses, by name, a source whose transform is not registered, takes
/ more than one input, or produces anything but the canonical table. The
/ last is the check this kind exists for - and it is exact, not "has the
/ same columns": type and order too, because the output is published
/ positionally and a mapping that emits size before price lands as a
/ table whose sizes are prices.
/ @param name the normalizer's name, e.g. `executions - also its output table and its .qpipe.job namespace
/ @param decl dict of procname, output (an empty unkeyed table, no `time`), input (source table -> transform name), and optionally the passthrough options of .qetl.job.stream.define (.qetl.job.stream.passthrough_keys: start_with_all, note, on_start, check with on_fail)
/ @return the name
/ @throws error naming every problem it finds first
.qetl.job.stream.normalizer.define:{[name;decl]
    .qetl.declared.require_form["normalizer";name;decl];
    who:"define: normalizer ",string[name];
    .qetl.job.refuse_name[who;name];
    .qetl.job.stream.normalizer.refuse_replay[who;decl];
    .qetl.declared.refuse_unknown[who;"a normalizer";decl;.qetl.job.stream.normalizer.required_keys,`procname,.qetl.job.stream.passthrough_keys];
    missing:.qetl.job.stream.normalizer.required_keys where not .qetl.job.stream.normalizer.required_keys in key decl;
    if[count missing; 'who," is missing ",", " sv string missing];
    out:decl`output;
    if[not 98h=type out; 'who,"'s output must be an unkeyed table - it is published, and a keyed table cannot be"];
    if[0=count cols out; 'who,"'s output has no columns"];
    if[`time in cols out;
        'who,"'s output carries `time` - the plant stamps its own, and a source's own stamp belongs in a column named for what it is"];
    srcs:decl`input;
    if[not $[99h=type srcs; (11h=type key srcs) and 11h=type value srcs; 0b];
        'who,"'s input must be a dictionary of source table -> transform name, symbols both"];
    if[0=count srcs; 'who," has no input - a normalizer of nothing normalizes nothing"];
    / a dictionary looks up the first of a repeated key, so a second mapping for the same source would never run (#3261)
    if[count dup:where 1<count each group key srcs;
        'who,"'s input names ",(", " sv string dup)," more than once - one source has one mapping"];
    .qetl.job.stream.normalizer.check_source[who;out]'[key srcs;value srcs];
    .qetl.job.stream.refuse_output_mismatch[who;enlist name;out];
    / before the handler is written: a refused re-declaration of a live job must leave its on_batch as it was (#2953)
    .qetl.job.stream.refuse_taken[who;name;decl];
    / The dispatcher is ALSO set as .qpipe.job.<name>.on_batch, so a normalizer
    / instance has the same surface as every other job - a reader, a test
    / or the runner reaching for a job's handler finds it in the one place.
    handler:.qetl.job.stream.normalizer.dispatch[name;;];
    (` sv (.qetl.job.stream.namespace name),`on_batch) set handler;
    / The passthrough options (start_with_all, note, on_start, check, on_fail)
    / go straight to define, which validates them once (#1232).
    / a refused passthrough option must not leave the handler behind for a job that was never registered (#3261)
    ok:.[{[name;sd] .qetl.job.stream.define[name;sd]; 1b};(name;(`procname`subscribe_to`outputs`on_batch!(
        .qetl.job.procname_of[name;decl]; key srcs; enlist name; handler)),.qetl.job.stream.passthrough decl);{[e] e}];
    if[10h=type ok; ![.qetl.job.stream.namespace name;();0b;enlist `on_batch]; 'ok];  / not a query: drops the handler name from the namespace
    / registered only once the streaming job is, as horizon does
    .qetl.job.stream.normalizer.registry[name]:enlist decl;
    name}

/ The declarations that would have a normalizer replay or restore anything: none is taken.
.qetl.job.stream.normalizer.replay_keys:`replay`restore_from`carry`on_replayed`state

/ Refuse, by name, a normalizer declaring a replay (STREAM-5). A normalizer starts from
/ the plant's next message: what its sources published while it was down is never
/ normalized, and no rebuild worker refills the canonical table yet. Replaying the
/ day's log at start is not the fix - its publish is muted during a replay, and
/ unmuted it would publish again every row already on the canonical table.
/ @param who the message prefix
/ @param decl the normalizer's declaration
/ @return nothing - it throws when a replay key is declared
/ @throws error naming the keys and why
/ @eg .qetl.job.stream.normalizer.refuse_replay["define: normalizer x";enlist[`output]!enlist ([] a:`long$())]
.qetl.job.stream.normalizer.refuse_replay:{[who;decl]
    if[count bad:.qetl.job.stream.normalizer.replay_keys inter key decl;
        'who," declares ",(", " sv string bad)," - a normalizer does not replay: its canonical table holds every row it published, so a replay would publish them again or publish nothing; what its sources sent while it was down is refilled, a date at a time, by hdb_<name>_rebuild_backfill (#3566)"];
    }

/ Private: one source's transform, held to the canonical output.
/ @private
.qetl.job.stream.normalizer.check_source:{[who;out;src;xf]
    d:.qetl.transform.require[who,": source ",string[src];xf];
    if[1<>count d`inputs;
        'who,": source ",string[src],"'s transform ",string[xf]," takes ",string[count d`inputs]," inputs - a mapping reads one source"];
    p:.qetl.transform.problems[out;d`output;1b];
    if[count p;
        'who,": source ",string[src],"'s transform ",string[xf]," does not produce the canonical table: ","; " sv p];
    1b}

/ One normalizer's declaration, or a refusal naming it.
/ @param name the normalizer
/ @return the declaration dict
/ @throws error when nothing was defined under that name
/ @eg .qetl.job.stream.normalizer.def[`executions]`input
.qetl.job.stream.normalizer.def:{[name]
    .qetl.declared.require_defined["normalizer";name;key .qetl.job.stream.normalizer.registry];
    first .qetl.job.stream.normalizer.registry name}

/ Every defined normalizer.
/ @return a symbol vector
/ @eg `executions in .qetl.job.stream.normalizer.defined[] -> 1b
.qetl.job.stream.normalizer.defined:{[] key .qetl.job.stream.normalizer.registry}

/ The canonical rows for one source batch: the pure half, with no publish.
/ .
/ The batch is PROJECTED onto the columns the source's transform declares
/ before the transform sees it. A subscriber's batch carries `time` and
/ any attribute the plant applied; a mapping declares what it reads, and
/ the shell hands it exactly that - so the same mapping serves a replayed
/ batch, a live one and a hand-built one in a test.
/ @param name the normalizer
/ @param src the source table the batch arrived on
/ @param batch the rows, as a table
/ @return the canonical rows
/ @throws error when src is not one of the normalizer's sources, or the batch lacks a declared column
/ @eg cols .qetl.job.stream.normalizer.normalize[`executions;`trades;([] time:enlist 2026.09.17D10:00:00; sym:enlist `EURUSD; side:enlist 1; trade_price:enlist 1.085; size:enlist 1e6; pip_factor:enlist 10000; fill_id:enlist "f1")]
.qetl.job.stream.normalizer.normalize:{[name;src;batch]
    d:.qetl.job.stream.normalizer.def[name];
    srcs:d`input;
    if[not src in key srcs;
        '"normalize: ",string[src]," is not a source of ",string[name]," - its sources are ",", " sv string key srcs];
    xf:srcs src;
    ins:.qetl.transform.require["normalizer";xf]`inputs;
    want:cols first value ins;
    .qf.util.require_cols[`normalize;`$(string src)," batch for ",string name;batch;want];
    .qetl.transform.apply[xf;(enlist first key ins)!enlist want#batch]}

/ Private: the dispatcher every normalizer registers as its on_batch -
/ normalize, then publish through the instance's own wired seam.
/ .
/ A batch on a table that is not a source is dropped rather than refused:
/ the plant delivers only what was subscribed to, so this can only happen
/ from a test or a hand call, and neither should take the job down.
/ @private
.qetl.job.stream.normalizer.dispatch:{[name;t;x]
    if[not t in key .qetl.job.stream.normalizer.def[name]`input; :()];
    if[0=count x; :()];
    rows:.qetl.job.stream.normalizer.normalize[name;t;x];
    if[0=count rows; :()];
    (get ` sv (.qetl.job.stream.namespace name),`publish)[name;rows];
    }

\d .

/ Declare a streaming normalizer with one canonical output and a mapping per source.
/ @param name the job name and output table
/ @param decl output schema, input mappings and process declaration
/ @return the registered streaming job name
/ @throws error when a mapping does not produce the canonical schema
.qetl.job.stream.normalize:{[name;decl] .qetl.job.stream.normalizer.define[name;decl]}

\d .
